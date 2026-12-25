import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// Metal 2-Pass GPU SDF + 矢量 FX 渲染器
/// - 复用 3 槽位共享环形 MTLBuffer，热路径零堆分配
/// - 复用 2 张 256×256 RGBA16Float + 1 张 256×256 R16Float 离屏纹理（总 ~1.125 MB）
final class CatRenderer {
    static let shared = CatRenderer()

    private let ctx = MetalContext.shared
    private let gridRes = 256
    private let inflightCount = 3
    private let semaphore = DispatchSemaphore(value: 2)
    private var slotIndex = 0

    // 复用离屏 SDF 与内轮廓掩码纹理
    private let texA: MTLTexture
    private let texB: MTLTexture
    private let texRim: MTLTexture

    // 3 槽位共享环形缓冲（按实际峰值紧致预分配，显著压低 IOAccelerator 显存）
    private let maxEllipsoids = SkeletonSolver.maxEllipsoids
    private let maxSegments = 200
    private let maxStripeVerts = 8192
    private let maxFaceVerts = 3072

    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufStripes: [MTLBuffer]
    private let bufFaces: [MTLBuffer]

    private init() {
        let dev = MetalContext.shared.device
        let res = gridRes
        let ring = inflightCount
        let mEl = maxEllipsoids
        let mSeg = maxSegments
        let mStripe = maxStripeVerts
        let mFace = maxFaceVerts

        func makeTex(_ format: MTLPixelFormat) -> MTLTexture {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: res, height: res, mipmapped: false)
            td.usage = [.shaderRead, .shaderWrite]
            td.storageMode = .private
            guard let t = dev.makeTexture(descriptor: td) else {
                fatalError("无法创建 SDF 离屏纹理")
            }
            return t
        }
        self.texA = makeTex(.rgba16Float)
        self.texB = makeTex(.rgba16Float)
        self.texRim = makeTex(.r16Float)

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
        self.bufStripes = makeRing(mStripe, MemoryLayout<VectorVertex>.stride)
        self.bufFaces = makeRing(mFace, MemoryLayout<VectorVertex>.stride)
    }

    private func encodeAll(_ frame: SolvedCatFrame, to target: MTLTexture, clearColor: MTLClearColor) -> MTLCommandBuffer? {
        let slot = slotIndex
        slotIndex = (slotIndex + 1) % inflightCount

        let elCount = min(frame.ellipsoids.count, maxEllipsoids)
        let segCount = min(frame.segments.count, maxSegments)
        let stripeCount = min(frame.stripeVertices.count, maxStripeVerts)
        let faceCount = min(frame.faceVertices.count, maxFaceVerts)

        guard elCount > 0, segCount > 0 else { return nil }

        // 零分配直接 memcpy 写入统一内存共享槽位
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
        if stripeCount > 0 {
            frame.stripeVertices.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(bufStripes[slot].contents(), base, stripeCount * MemoryLayout<VectorVertex>.stride)
                }
            }
        }
        if faceCount > 0 {
            frame.faceVertices.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(bufFaces[slot].contents(), base, faceCount * MemoryLayout<VectorVertex>.stride)
                }
            }
        }

        var uniforms = frame.uniforms
        uniforms.counts.x = Int32(elCount)
        uniforms.counts.y = Int32(segCount)

        guard let cb = ctx.commandQueue.makeCommandBuffer() else { return nil }

        // Pass 1-3: Compute SDF + 可分离平滑 + 耳尖恢复与尾巴合并
        if let ce = cb.makeComputeCommandEncoder() {
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let grid = MTLSize(width: gridRes, height: gridRes, depth: 1)

            // 1. 构建 9 部位 SDF、地面阴影与内轮廓边掩码
            ce.setComputePipelineState(ctx.psoBuildParts)
            ce.setTexture(texA, index: 0)
            ce.setTexture(texRim, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(bufEllipsoids[slot], offset: 0, index: 1)
            ce.setBuffer(bufSegments[slot], offset: 0, index: 2)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            // 2. 两次可分离平滑卷积 [1,2,1]/4（texA -> texB -> texA）
            for _ in 0..<2 {
                ce.setComputePipelineState(ctx.psoBlurH)
                ce.setTexture(texA, index: 0)
                ce.setTexture(texB, index: 1)
                ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
                ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

                ce.setComputePipelineState(ctx.psoBlurV)
                ce.setTexture(texB, index: 0)
                ce.setTexture(texA, index: 1)
                ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
                ce.dispatchThreads(grid, threadsPerThreadgroup: tg)
            }

            // 3. 耳尖锐利恢复 + 尾巴平滑并集（texA -> texB），再轻微平滑 1 次写回 texA
            ce.setComputePipelineState(ctx.psoMergeTail)
            ce.setTexture(texA, index: 0)
            ce.setTexture(texB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.setComputePipelineState(ctx.psoBlurH)
            ce.setTexture(texB, index: 0)
            ce.setTexture(texA, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.setComputePipelineState(ctx.psoBlurV)
            ce.setTexture(texA, index: 0)
            ce.setTexture(texB, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg)

            ce.endEncoding()
        }

        // Render Pass: 贴纸与本体合成（采样最终结果 texB）+ 条纹 + 眼睛/五官 + 内轮廓边
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = clearColor

        if let re = cb.makeRenderCommandEncoder(descriptor: rpd) {
            // (a) 地面阴影 + 外晕 + 纯白贴纸边 + 猫本体填色
            re.setRenderPipelineState(ctx.psoComposite)
            re.setVertexBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(texB, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (b) 橘猫条纹（clipToBody = 1，裁剪于猫本体 SDF 内）
            if stripeCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(bufStripes[slot], offset: 0, index: 0)
                re.setVertexBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(texB, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: stripeCount)
            }

            // (c) 眼睛、瞳孔、口腔与加载圈
            if faceCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(bufFaces[slot], offset: 0, index: 0)
                re.setVertexBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(texB, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: faceCount)
            }

            // (d) 内轮廓边遮挡描边
            re.setRenderPipelineState(ctx.psoRim)
            re.setVertexBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(texB, index: 0)
            re.setFragmentTexture(texRim, index: 1)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            re.endEncoding()
        }

        return cb
    }

    /// 实时渲染到 CAMetalLayer（双缓冲 + 信号量防堆积）
    func draw(_ frame: SolvedCatFrame, in layer: CAMetalLayer) {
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

    /// 离线渲染单帧为 CGImage（用于 `--sheet-dump` 8 方向视觉验收图）
    func renderToCGImage(_ frame: SolvedCatFrame, pixelSize: Int, background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)) -> CGImage? {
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
