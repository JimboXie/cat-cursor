import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// Metal 5-Pass GPU SDF + 全套前后层矢量 FX 渲染器
/// - 支持独立实例化：桌面默认 `CatRenderer.shared`（双缓冲），设置预览持有独立 1 槽实例，互不抢占 semaphore
/// - Compute 合并为 3×3 threadgroup 共享内存卷积（8 Pass → 5 Pass），最终 SDF 输出在 texA
/// - 离屏 `renderToCGImage` 使用局部临时纹理/缓冲/RenderPassDescriptor，彻底消除与在飞桌面帧的竞态
final class CatRenderer {
    static let shared = CatRenderer(inflightCount: 2)

    private let ctx = MetalContext.shared
    /// 常驻 SDF 纹理固定 160×160（Compute 线程数较 256×256 减少 61% 且零越界脏像素）
    static let liveGridRes = 160
    /// 统一矢量顶点环形缓冲单槽上限
    static let maxUnifiedVerts = 10240

    private let gridRes = liveGridRes
    private let inflightCount: Int
    private let semaphore: DispatchSemaphore
    private var slotIndex = 0

    // 离屏 SDF 与内轮廓掩码纹理槽位（与 semaphore 及 maximumDrawableCount 严格 1:1 匹配）
    private let texSlots: Int
    private let texA: [MTLTexture]
    private let texB: [MTLTexture]
    private let texRim: [MTLTexture]
    private var texSlotIndex = 0

    // 共享环形缓冲
    private let maxEllipsoids = SkeletonSolver.maxEllipsoids
    private let maxSegments = 200
    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufVertices: [MTLBuffer]

    // 仅在主线程实时 `draw` 路径中复用（使用完立即清空 texture，严禁跨帧持有 Drawable 纹理）
    private let renderPassDesc: MTLRenderPassDescriptor

    init(inflightCount: Int = 2) {
        let slots = max(1, inflightCount)
        self.inflightCount = slots
        self.texSlots = slots
        self.semaphore = DispatchSemaphore(value: slots)

        let dev = MetalContext.shared.device
        let res = gridRes
        let mEl = maxEllipsoids
        let mSeg = maxSegments
        let mVerts = Self.maxUnifiedVerts

        self.texA = Self.makeSDFTextureArray(device: dev, format: .rgba16Float, res: res, count: slots)
        self.texB = Self.makeSDFTextureArray(device: dev, format: .rgba16Float, res: res, count: slots)
        self.texRim = Self.makeSDFTextureArray(device: dev, format: .r16Float, res: res, count: slots)

        func makeRing(_ count: Int, _ stride: Int) -> [MTLBuffer] {
            let bytes = max(256, count * stride)
            return (0..<slots).map { _ in
                guard let b = dev.makeBuffer(length: bytes, options: .storageModeShared) else {
                    fatalError("无法分配环形 MTLBuffer")
                }
                return b
            }
        }
        self.bufEllipsoids = makeRing(mEl, MemoryLayout<EllipsoidGPU>.stride)
        self.bufSegments = makeRing(mSeg, MemoryLayout<SegmentGPU>.stride)
        self.bufVertices = makeRing(mVerts, MemoryLayout<VectorVertex>.stride)

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        self.renderPassDesc = rpd
    }

    private static func makeSDFTexture(device: MTLDevice, format: MTLPixelFormat, res: Int) -> MTLTexture {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: res, height: res, mipmapped: false)
        td.usage = [.shaderRead, .shaderWrite]
        td.storageMode = .private
        guard let t = device.makeTexture(descriptor: td) else {
            fatalError("无法创建 SDF 离屏纹理")
        }
        return t
    }

    private static func makeSDFTextureArray(device: MTLDevice, format: MTLPixelFormat, res: Int, count: Int) -> [MTLTexture] {
        (0..<count).map { _ in makeSDFTexture(device: device, format: format, res: res) }
    }

    private func encodeAll(
        _ frame: SolvedCatFrame,
        to target: MTLTexture,
        clearColor: MTLClearColor,
        curTexA: MTLTexture,
        curTexB: MTLTexture,
        curTexRim: MTLTexture,
        elBuf: MTLBuffer,
        segBuf: MTLBuffer,
        vBuf: MTLBuffer,
        vertCapacity: Int,
        rpd: MTLRenderPassDescriptor
    ) -> MTLCommandBuffer? {
        let elCount = min(frame.ellipsoids.count, maxEllipsoids)
        let segCount = min(frame.segments.count, maxSegments)
        guard elCount > 0, segCount > 0 else { return nil }

        let vStride = MemoryLayout<VectorVertex>.stride
        let vBase = vBuf.contents()
        var vCursor = 0
        func packVerts(_ src: [VectorVertex]) -> (offset: Int, count: Int) {
            let avail = max(0, vertCapacity - vCursor)
            let cnt = min(src.count, avail)
            let offset = vCursor * vStride
            if cnt > 0 {
                src.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(vBase.advanced(by: offset), base, cnt * vStride)
                    }
                }
                vCursor += cnt
            }
            return (offset, cnt)
        }

        let backSlice = packVerts(frame.backFXVertices)
        let stripeSlice = packVerts(frame.stripeVertices)
        let faceSlice = packVerts(frame.faceVertices)
        let frontSlice = packVerts(frame.frontFXVertices)

        frame.ellipsoids.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(elBuf.contents(), base, elCount * MemoryLayout<EllipsoidGPU>.stride)
            }
        }
        frame.segments.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(segBuf.contents(), base, segCount * MemoryLayout<SegmentGPU>.stride)
            }
        }

        var uniforms = frame.uniforms
        let res = gridRes
        uniforms.counts.x = Int32(elCount)
        uniforms.counts.y = Int32(segCount)
        uniforms.counts.z = Int32(res)
        uniforms.counts.w = Int32(res)

        guard let cb = ctx.commandQueue.makeCommandBuffer() else { return nil }

        // Compute 5-Pass 乒乓路径：buildParts -> A, blur1 -> B, blur2 -> A, mergeTail -> B, blur3 -> A
        if let ce = cb.makeComputeCommandEncoder() {
            let tg8 = MTLSize(width: 8, height: 8, depth: 1)
            let tg16 = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: res, height: res, depth: 1)

            ce.setComputePipelineState(ctx.psoBuildParts)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexRim, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(elBuf, offset: 0, index: 1)
            ce.setBuffer(segBuf, offset: 0, index: 2)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg8)

            ce.setComputePipelineState(ctx.psoBlur3x3)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg16)

            ce.setTexture(curTexB, index: 0)
            ce.setTexture(curTexA, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg16)

            ce.setComputePipelineState(ctx.psoMergeTail)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg8)

            ce.setComputePipelineState(ctx.psoBlur3x3)
            ce.setTexture(curTexB, index: 0)
            ce.setTexture(curTexA, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg16)

            ce.endEncoding()
        }

        // 最终平滑 SDF 输出位于 curTexA
        var sampleUniforms = uniforms
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].clearColor = clearColor
        defer { rpd.colorAttachments[0].texture = nil }

        if let re = cb.makeRenderCommandEncoder(descriptor: rpd) {
            // (a) 地面阴影 + 外晕
            re.setRenderPipelineState(ctx.psoShadow)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexA, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (b) 后景特效（背面黄星、呼噜波纹、背面拍击、点击扩散环）
            if backSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: backSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: backSlice.count)
            }

            // (c) 纯白贴纸边 + 猫本体毛色
            re.setRenderPipelineState(ctx.psoBody)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexA, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (d) 橘猫条纹（受猫本体 SDF 裁剪）
            if stripeSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: stripeSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: stripeSlice.count)
            }

            // (e) 眼睛、瞳孔、口腔与加载圈
            if faceSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: faceSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: faceSlice.count)
            }

            // (f) 内轮廓边遮挡描边
            re.setRenderPipelineState(ctx.psoRim)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexA, index: 0)
            re.setFragmentTexture(curTexRim, index: 1)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (g) 前景特效（前面黄星、Z z、爱心、拍击放射线、MEOW! 手绘气泡）
            if frontSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: frontSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: frontSlice.count)
            }

            re.endEncoding()
        }

        return cb
    }

    func draw(_ frame: SolvedCatFrame, in layer: CAMetalLayer) {
        autoreleasepool {
            guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else { return }
            guard semaphore.wait(timeout: .now()) == .success else { return }
            let slot = slotIndex
            slotIndex = (slotIndex + 1) % inflightCount
            let tSlot = texSlotIndex
            texSlotIndex = (texSlotIndex + 1) % texSlots
            guard let drawable = layer.nextDrawable(),
                  let cb = encodeAll(
                      frame,
                      to: drawable.texture,
                      clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                      curTexA: texA[tSlot],
                      curTexB: texB[tSlot],
                      curTexRim: texRim[tSlot],
                      elBuf: bufEllipsoids[slot],
                      segBuf: bufSegments[slot],
                      vBuf: bufVertices[slot],
                      vertCapacity: Self.maxUnifiedVerts,
                      rpd: renderPassDesc
                  ) else {
                semaphore.signal()
                return
            }
            cb.addCompletedHandler { [weak self] _ in
                self?.semaphore.signal()
            }
            cb.present(drawable)
            cb.commit()
        }
    }

    /// 线程安全的离屏导出（使用一次性局部临时纹理/缓冲，绝不与实时渲染槽位竞态）
    func renderToCGImage(_ frame: SolvedCatFrame, pixelSize: Int, background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)) -> CGImage? {
        autoreleasepool {
            let dev = ctx.device
            let elCount = min(frame.ellipsoids.count, maxEllipsoids)
            let segCount = min(frame.segments.count, maxSegments)
            guard elCount > 0, segCount > 0 else { return nil }

            let totalVerts = max(
                1,
                frame.backFXVertices.count + frame.stripeVertices.count + frame.faceVertices.count + frame.frontFXVertices.count
            )
            let tmpTexA = Self.makeSDFTexture(device: dev, format: .rgba16Float, res: gridRes)
            let tmpTexB = Self.makeSDFTexture(device: dev, format: .rgba16Float, res: gridRes)
            let tmpTexRim = Self.makeSDFTexture(device: dev, format: .r16Float, res: gridRes)
            guard let tmpEl = dev.makeBuffer(length: max(256, elCount * MemoryLayout<EllipsoidGPU>.stride), options: .storageModeShared),
                  let tmpSeg = dev.makeBuffer(length: max(256, segCount * MemoryLayout<SegmentGPU>.stride), options: .storageModeShared),
                  let tmpVerts = dev.makeBuffer(length: max(256, totalVerts * MemoryLayout<VectorVertex>.stride), options: .storageModeShared) else {
                return nil
            }

            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixelSize, height: pixelSize, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = dev.hasUnifiedMemory ? .shared : .managed

            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store

            guard let tex = dev.makeTexture(descriptor: td),
                  let cb = encodeAll(
                      frame,
                      to: tex,
                      clearColor: background,
                      curTexA: tmpTexA,
                      curTexB: tmpTexB,
                      curTexRim: tmpTexRim,
                      elBuf: tmpEl,
                      segBuf: tmpSeg,
                      vBuf: tmpVerts,
                      vertCapacity: totalVerts,
                      rpd: rpd
                  ) else { return nil }
            if td.storageMode == .managed, let blit = cb.makeBlitCommandEncoder() {
                blit.synchronize(resource: tex)
                blit.endEncoding()
            }
            cb.commit()
            cb.waitUntilCompleted()

            var data = [UInt8](repeating: 0, count: pixelSize * pixelSize * 4)
            tex.getBytes(&data, bytesPerRow: pixelSize * 4, from: MTLRegionMake2D(0, 0, pixelSize, pixelSize), mipmapLevel: 0)
            guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            return CGImage(
                width: pixelSize, height: pixelSize,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: pixelSize * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: info, provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        }
    }
}
