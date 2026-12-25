import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// 受 os_unfair_lock 保护的精确空闲槽位池（防 Ring Buffer 乱序早退踩踏在飞 GPU 槽位）
final class RenderSlotPool {
    private let semaphore: DispatchSemaphore
    private var lock = os_unfair_lock()
    private var freeSlots: [Int]

    init(count: Int) {
        let n = max(1, count)
        self.semaphore = DispatchSemaphore(value: n)
        self.freeSlots = Array((0..<n).reversed())
    }

    func tryAcquire() -> Int? {
        guard semaphore.wait(timeout: .now()) == .success else { return nil }
        os_unfair_lock_lock(&lock)
        let slot = freeSlots.popLast()
        os_unfair_lock_unlock(&lock)
        if let slot { return slot }
        semaphore.signal()
        return nil
    }

    func release(_ slot: Int) {
        // 必须先归还槽位再 signal 信号量，否则被唤醒线程可能读到空栈
        os_unfair_lock_lock(&lock)
        freeSlots.append(slot)
        os_unfair_lock_unlock(&lock)
        semaphore.signal()
    }
}

/// Metal 5-Pass GPU SDF + 全套前后层矢量 FX 渲染器
/// - 支持独立实例化：桌面默认 `CatRenderer.shared`（双缓冲），设置预览持有独立 1 槽实例，互不抢占 slotPool
/// - Compute 合并为 3×3 threadgroup 共享内存卷积（8 Pass → 5 Pass），最终 SDF 输出在 texA
/// - 离屏 `renderToCGImage` 使用局部临时纹理/缓冲/RenderPassDescriptor，彻底消除与在飞桌面帧的竞态
final class CatRenderer {
    static let shared = CatRenderer(inflightCount: 2)

    private let ctx = MetalContext.shared
    /// 常驻 SDF 纹理固定 160×160（Compute 线程数较 256×256 减少 61% 且零越界脏像素）
    static let liveGridRes = 160
    /// 统一矢量顶点环形缓冲单槽上限（实测全 16 动作最重橘猫帧 6,564，收紧至 8,192 省共享显存）
    static let maxUnifiedVerts = 8192

    private let gridRes = liveGridRes
    private let inflightCount: Int
    private let slotPool: RenderSlotPool
    private let renderQueue = DispatchQueue(label: "catcursor.metal.render", qos: .userInteractive)

    private struct PackedDrawJob {
        var uniforms: SDFUniforms
        var elCount: Int
        var segCount: Int
        var backOffset: Int, backCount: Int
        var stripeOffset: Int, stripeCount: Int
        var faceOffset: Int, faceCount: Int
        var frontOffset: Int, frontCount: Int
    }

    // 离屏 SDF 与内轮廓掩码纹理槽位（与缓冲严格共用同一个借出 slot）
    private let texA: [MTLTexture]
    private let texB: [MTLTexture]
    private let texRim: [MTLTexture]

    // 共享环形缓冲 + GPU 私有预计算支撑表（每线段 24 方向 float）
    private let maxEllipsoids = SkeletonSolver.maxEllipsoids
    private let maxSegments = 200
    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufVertices: [MTLBuffer]
    private let bufSegSupports: [MTLBuffer]

    // 仅在 renderQueue 串行实时 `draw` 路径中复用（使用完立即清空 texture，严禁跨帧持有 Drawable 纹理）
    private let renderPassDesc: MTLRenderPassDescriptor

    init(inflightCount: Int = 2) {
        let slots = max(1, inflightCount)
        self.inflightCount = slots
        self.slotPool = RenderSlotPool(count: slots)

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
        let supBytes = max(256, mSeg * 24 * MemoryLayout<Float>.stride)
        self.bufSegSupports = (0..<slots).map { _ in
            guard let b = dev.makeBuffer(length: supBytes, options: .storageModePrivate) else {
                fatalError("无法分配私有支撑表 MTLBuffer")
            }
            return b
        }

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

    private func packFrame(
        _ frame: SolvedCatFrame,
        elBuf: MTLBuffer,
        segBuf: MTLBuffer,
        vBuf: MTLBuffer,
        vertCapacity: Int
    ) -> PackedDrawJob? {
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
        uniforms.counts.x = Int32(elCount)
        uniforms.counts.y = Int32(segCount)
        uniforms.counts.z = Int32(gridRes)
        uniforms.counts.w = Int32(gridRes)

        return PackedDrawJob(
            uniforms: uniforms,
            elCount: elCount,
            segCount: segCount,
            backOffset: backSlice.offset, backCount: backSlice.count,
            stripeOffset: stripeSlice.offset, stripeCount: stripeSlice.count,
            faceOffset: faceSlice.offset, faceCount: faceSlice.count,
            frontOffset: frontSlice.offset, frontCount: frontSlice.count
        )
    }

    private func encodePacked(
        _ job: PackedDrawJob,
        to target: MTLTexture,
        clearColor: MTLClearColor,
        curTexA: MTLTexture,
        curTexB: MTLTexture,
        curTexRim: MTLTexture,
        elBuf: MTLBuffer,
        segBuf: MTLBuffer,
        vBuf: MTLBuffer,
        segSupBuf: MTLBuffer,
        rpd: MTLRenderPassDescriptor
    ) -> MTLCommandBuffer? {
        var uniforms = job.uniforms
        let res = gridRes
        guard let cb = ctx.commandQueue.makeCommandBuffer() else { return nil }

        // Compute 管线：预计算支撑表(0次像素sqrt) -> buildParts(A) -> blur3x3(B) -> blur3x3(A) -> mergeTail(B) -> blur3x3(A)
        if let ce = cb.makeComputeCommandEncoder() {
            let tg8 = MTLSize(width: 8, height: 8, depth: 1)
            let tg16 = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: res, height: res, depth: 1)

            ce.setComputePipelineState(ctx.psoPrecomputeSupports)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(elBuf, offset: 0, index: 1)
            ce.setBuffer(segBuf, offset: 0, index: 2)
            ce.setBuffer(segSupBuf, offset: 0, index: 3)
            ce.dispatchThreads(MTLSize(width: job.segCount, height: 24, depth: 1), threadsPerThreadgroup: tg8)
            ce.memoryBarrier(scope: .buffers)

            ce.setComputePipelineState(ctx.psoBuildParts)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexRim, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(elBuf, offset: 0, index: 1)
            ce.setBuffer(segBuf, offset: 0, index: 2)
            ce.setBuffer(segSupBuf, offset: 0, index: 3)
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
            if job.backCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.backOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.backCount)
            }

            // (c) 纯白贴纸边 + 猫本体毛色
            re.setRenderPipelineState(ctx.psoBody)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexA, index: 0)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (d) 橘猫条纹（受猫本体 SDF 裁剪）
            if job.stripeCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.stripeOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.stripeCount)
            }

            // (e) 眼睛、瞳孔、口腔与加载圈
            if job.faceCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.faceOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.faceCount)
            }

            // (f) 内轮廓边遮挡描边
            re.setRenderPipelineState(ctx.psoRim)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexA, index: 0)
            re.setFragmentTexture(curTexRim, index: 1)
            re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

            // (g) 前景特效（前面黄星、Z z、爱心、拍击放射线、MEOW! 手绘气泡）
            if job.frontCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.frontOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexA, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.frontCount)
            }

            re.endEncoding()
        }

        return cb
    }

    /// 主线程仅做非阻塞槽位获取与 <0.02ms 内存打包；nextDrawable()、编码与 present 全移至后台串行队列
    func draw(_ frame: SolvedCatFrame, in layer: CAMetalLayer) {
        guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else { return }
        guard let slot = slotPool.tryAcquire() else { return }
        guard let job = packFrame(
            frame,
            elBuf: bufEllipsoids[slot],
            segBuf: bufSegments[slot],
            vBuf: bufVertices[slot],
            vertCapacity: Self.maxUnifiedVerts
        ) else {
            slotPool.release(slot)
            return
        }

        // 强捕获 self 与 layer，保证信号量归还前不提前 deinit 触发 libdispatch 崩溃
        renderQueue.async {
            autoreleasepool {
                guard layer.drawableSize.width > 1, layer.drawableSize.height > 1,
                      let drawable = layer.nextDrawable(),
                      drawable.texture.width > 1, drawable.texture.height > 1,
                      let cb = self.encodePacked(
                          job,
                          to: drawable.texture,
                          clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                          curTexA: self.texA[slot],
                          curTexB: self.texB[slot],
                          curTexRim: self.texRim[slot],
                          elBuf: self.bufEllipsoids[slot],
                          segBuf: self.bufSegments[slot],
                          vBuf: self.bufVertices[slot],
                          segSupBuf: self.bufSegSupports[slot],
                          rpd: self.renderPassDesc
                      ) else {
                    self.slotPool.release(slot)
                    return
                }
                cb.addCompletedHandler { _ in
                    self.slotPool.release(slot)
                }
                cb.present(drawable)
                cb.commit()
            }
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
                  let tmpVerts = dev.makeBuffer(length: max(256, totalVerts * MemoryLayout<VectorVertex>.stride), options: .storageModeShared),
                  let tmpSegSup = dev.makeBuffer(length: max(256, segCount * 24 * MemoryLayout<Float>.stride), options: .storageModePrivate),
                  let job = packFrame(frame, elBuf: tmpEl, segBuf: tmpSeg, vBuf: tmpVerts, vertCapacity: totalVerts) else {
                return nil
            }

            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixelSize, height: pixelSize, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = dev.hasUnifiedMemory ? .shared : .managed

            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store

            guard let tex = dev.makeTexture(descriptor: td),
                  let cb = encodePacked(
                      job,
                      to: tex,
                      clearColor: background,
                      curTexA: tmpTexA,
                      curTexB: tmpTexB,
                      curTexRim: tmpTexRim,
                      elBuf: tmpEl,
                      segBuf: tmpSeg,
                      vBuf: tmpVerts,
                      segSupBuf: tmpSegSup,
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

    /// 复用离屏端坐小猫头像渲染（供菜单栏图标与设置关于页共用，避免重复构建求解器样板代码）
    func renderAvatarIcon(coat: CoatId, pixelSize: Int, highDetail: Bool, viewScale: V4) -> CGImage? {
        autoreleasepool {
            let solver = SkeletonSolver()
            let frame = SolvedCatFrame()
            solver.solve(
                pose: CatClips.sit(0),
                coat: coat.config,
                renderScale: 1.0,
                highDetail: highDetail,
                gridRes: Self.liveGridRes,
                viewScale: viewScale,
                out: frame
            )
            return renderToCGImage(frame, pixelSize: pixelSize, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0))
        }
    }
}
