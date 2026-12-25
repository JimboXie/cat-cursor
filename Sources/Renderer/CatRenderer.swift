import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// Metal 2-Pass GPU SDF + 全套前后层矢量 FX 渲染器
/// - 实时默认 160×160 SDF 网格（双缓冲 2 槽离屏纹理，与 maximumDrawableCount = 2 严格 1:1 匹配）
/// - 单根统一矢量顶点环形 MTLBuffer（每槽 10,240 顶点，较 4 组独立 3 槽缓冲直省 ~2.55 MB）
/// - 复用预分配 MTLRenderPassDescriptor，热路径包裹 autoreleasepool
final class CatRenderer {
    static let shared = CatRenderer()

    private let ctx = MetalContext.shared
    /// 常驻 SDF 纹理固定 160×160（Compute 线程数较 256×256 减少 61% 且零越界脏像素）
    static let liveGridRes = 160
    /// 统一矢量顶点环形缓冲单槽上限
    static let maxUnifiedVerts = 10240

    private let gridRes = liveGridRes
    private let inflightCount = 2
    private let semaphore = DispatchSemaphore(value: 2)
    private var slotIndex = 0

    // 2 槽位离屏 SDF 与内轮廓掩码纹理（与 semaphore = 2 和 maximumDrawableCount = 2 严格 1:1 匹配）
    private let texSlots = 2
    private let texA: [MTLTexture]
    private let texB: [MTLTexture]
    private let texRim: [MTLTexture]
    private var texSlotIndex = 0

    // 2 槽位共享环形缓冲
    private let maxEllipsoids = SkeletonSolver.maxEllipsoids
    private let maxSegments = 200
    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufVertices: [MTLBuffer]

    // 复用 RenderPassDescriptor（使用完立即清空 texture，严禁跨帧持有 Drawable 纹理）
    private let renderPassDesc: MTLRenderPassDescriptor

    private init() {
        let dev = MetalContext.shared.device
        let res = gridRes
        let ring = inflightCount
        let mEl = maxEllipsoids
        let mSeg = maxSegments
        let mVerts = Self.maxUnifiedVerts

        let tSlots = texSlots
        func makeTexRing(_ format: MTLPixelFormat) -> [MTLTexture] {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: res, height: res, mipmapped: false)
            td.usage = [.shaderRead, .shaderWrite]
            td.storageMode = .private
            return (0..<tSlots).map { _ in
                guard let t = dev.makeTexture(descriptor: td) else {
                    fatalError("无法创建 SDF 离屏纹理")
                }
                return t
            }
        }
        self.texA = makeTexRing(.rgba16Float)
        self.texB = makeTexRing(.rgba16Float)
        self.texRim = makeTexRing(.r16Float)

        func makeRing(_ count: Int, _ stride: Int) -> [MTLBuffer] {
            let bytes = max(256, count * stride)
            return (0..<ring).map { _ in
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

    private func encodeAll(_ frame: SolvedCatFrame, to target: MTLTexture, clearColor: MTLClearColor) -> MTLCommandBuffer? {
        let slot = slotIndex
        slotIndex = (slotIndex + 1) % inflightCount
        let tSlot = texSlotIndex
        texSlotIndex = (texSlotIndex + 1) % texSlots
        let curTexA = texA[tSlot]
        let curTexB = texB[tSlot]
        let curTexRim = texRim[tSlot]

        let elCount = min(frame.ellipsoids.count, maxEllipsoids)
        let segCount = min(frame.segments.count, maxSegments)
        guard elCount > 0, segCount > 0 else { return nil }

        let vStride = MemoryLayout<VectorVertex>.stride
        let vBase = bufVertices[slot].contents()
        var vCursor = 0
        func packVerts(_ src: [VectorVertex]) -> (offset: Int, count: Int) {
            let avail = max(0, Self.maxUnifiedVerts - vCursor)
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
                memcpy(bufEllipsoids[slot].contents(), base, elCount * MemoryLayout<EllipsoidGPU>.stride)
            }
        }
        frame.segments.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(bufSegments[slot].contents(), base, segCount * MemoryLayout<SegmentGPU>.stride)
            }
        }

        var uniforms = frame.uniforms
        let res = gridRes
        uniforms.counts.x = Int32(elCount)
        uniforms.counts.y = Int32(segCount)
        uniforms.counts.z = Int32(res)
        uniforms.counts.w = Int32(res)

        guard let cb = ctx.commandQueue.makeCommandBuffer() else { return nil }

        // Pass 1-3: Compute SDF
        if let ce = cb.makeComputeCommandEncoder() {
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let grid = MTLSize(width: res, height: res, depth: 1)

            ce.setComputePipelineState(ctx.psoBuildParts)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexRim, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(bufEllipsoids[slot], offset: 0, index: 1)
            ce.setBuffer(bufSegments[slot], offset: 0, index: 2)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            for _ in 0..<2 {
                ce.setComputePipelineState(ctx.psoBlurH)
                ce.setTexture(curTexA, index: 0)
                ce.setTexture(curTexB, index: 1)
                ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
                ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

                ce.setComputePipelineState(ctx.psoBlurV)
                ce.setTexture(curTexB, index: 0)
                ce.setTexture(curTexA, index: 1)
                ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
                ce.dispatchThreads(grid, threadsPerThreadgroup: tg)
            }

            ce.setComputePipelineState(ctx.psoMergeTail)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.setComputePipelineState(ctx.psoBlurH)
            ce.setTexture(curTexB, index: 0)
            ce.setTexture(curTexA, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.setComputePipelineState(ctx.psoBlurV)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.endEncoding()
        }

        var sampleUniforms = uniforms
        renderPassDesc.colorAttachments[0].texture = target
        renderPassDesc.colorAttachments[0].clearColor = clearColor
        defer { renderPassDesc.colorAttachments[0].texture = nil }

        if let re = cb.makeRenderCommandEncoder(descriptor: renderPassDesc) {
            let vBuf = bufVertices[slot]

            // (a) 地面阴影 + 外晕
            re.setRenderPipelineState(ctx.psoShadow)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexB, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (b) 后景特效（背面黄星、呼噜波纹、背面拍击、点击扩散环）
            if backSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: backSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexB, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: backSlice.count)
            }

            // (c) 纯白贴纸边 + 猫本体毛色
            re.setRenderPipelineState(ctx.psoBody)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexB, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (d) 橘猫条纹（受猫本体 SDF 裁剪）
            if stripeSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: stripeSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexB, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: stripeSlice.count)
            }

            // (e) 眼睛、瞳孔、口腔与加载圈
            if faceSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: faceSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexB, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: faceSlice.count)
            }

            // (f) 内轮廓边遮挡描边
            re.setRenderPipelineState(ctx.psoRim)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexB, index: 0)
            re.setFragmentTexture(curTexRim, index: 1)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (g) 前景特效（前面黄星、Z z、爱心、拍击放射线、MEOW! 手绘气泡）
            if frontSlice.count > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: frontSlice.offset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexB, index: 0)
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
            guard let drawable = layer.nextDrawable(),
                  let cb = encodeAll(frame, to: drawable.texture, clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) else {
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

    func renderToCGImage(_ frame: SolvedCatFrame, pixelSize: Int, background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)) -> CGImage? {
        autoreleasepool {
            let dev = ctx.device
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixelSize, height: pixelSize, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = dev.hasUnifiedMemory ? .shared : .managed
            guard let tex = dev.makeTexture(descriptor: td),
                  let cb = encodeAll(frame, to: tex, clearColor: background) else { return nil }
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
