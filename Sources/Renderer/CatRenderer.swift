import AppKit
import CoreGraphics
import Metal
import QuartzCore

/// 受 os_unfair_lock 保护的精确空闲槽位池（无 DispatchSemaphore 析构崩溃风险，支持 O(1) 非阻塞查询）
final class RenderSlotPool {
    private var lock = os_unfair_lock()
    private let totalCount: Int
    private var freeSlots: [Int]

    init(count: Int) {
        let n = max(1, count)
        self.totalCount = n
        self.freeSlots = Array((0..<n).reversed())
    }

    var hasAvailableSlot: Bool {
        os_unfair_lock_lock(&lock)
        let ok = !freeSlots.isEmpty
        os_unfair_lock_unlock(&lock)
        return ok
    }

    var isAllFree: Bool {
        os_unfair_lock_lock(&lock)
        let allFree = freeSlots.count == totalCount
        os_unfair_lock_unlock(&lock)
        return allFree
    }

    func tryAcquire() -> Int? {
        os_unfair_lock_lock(&lock)
        let slot = freeSlots.popLast()
        os_unfair_lock_unlock(&lock)
        return slot
    }

    func release(_ slot: Int) {
        os_unfair_lock_lock(&lock)
        freeSlots.append(slot)
        os_unfair_lock_unlock(&lock)
    }
}

/// Metal 3-Compute-Pass GPU SDF + 紧致 AABB Quad 矢量 FX 渲染器
/// - 支持独立实例化：桌面默认 `CatRenderer.shared`（2 槽 CPU/共享缓冲），设置预览持有独立 1 槽实例
/// - GPU-private 纹理与支撑表按 Metal 队列 FIFO 顺序单槽化，`texOut` 使用 `rg16Float`、`texRim` 使用 `r8Unorm`
/// - 暂停/隐藏时可将 GPU-private 资源标为 `.volatile` 供系统按需回收显存
final class CatRenderer {
    static let shared = CatRenderer(inflightCount: 2)

    private let ctx = MetalContext.shared
    /// 常驻 SDF 纹理固定 160×160
    static let liveGridRes = 160
    /// 统一矢量顶点环形缓冲单槽上限（16B/顶点 -> 128 KB/槽）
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

    // 单槽 GPU-private 离屏 SDF 与支撑表（同队列 FIFO 串行提交，Metal 自动插入跨 CB 读写屏障）
    private let texA: MTLTexture
    private let texOut: MTLTexture
    private let texRim: MTLTexture
    private let bufSegSupports: MTLBuffer

    // 多槽共享上传环形缓冲（防 CPU 覆写在飞帧数据）
    private let maxEllipsoids = SkeletonSolver.maxEllipsoids
    private let maxSegments = 200
    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufVertices: [MTLBuffer]

    // 仅在 renderQueue 串行实时 `draw` 路径复用
    private let renderPassDesc: MTLRenderPassDescriptor
    private var purgeLock = os_unfair_lock()
    private var wantVolatile = false
    private var isPurgeableVolatile = false

    var hasAvailableSlot: Bool { slotPool.hasAvailableSlot }

    init(inflightCount: Int = 2) {
        let slots = max(1, inflightCount)
        self.inflightCount = slots
        self.slotPool = RenderSlotPool(count: slots)

        let dev = MetalContext.shared.device
        let res = gridRes
        let mEl = maxEllipsoids
        let mSeg = maxSegments
        let mVerts = Self.maxUnifiedVerts

        self.texA = Self.makeSDFTexture(device: dev, format: .rgba16Float, res: res)
        self.texOut = Self.makeSDFTexture(device: dev, format: .rg16Float, res: res)
        self.texRim = Self.makeSDFTexture(device: dev, format: .r8Unorm, res: res)

        let supBytes = max(256, mSeg * 24 * MemoryLayout<Float>.stride)
        guard let supBuf = dev.makeBuffer(length: supBytes, options: .storageModePrivate) else {
            fatalError("无法分配私有支撑表 MTLBuffer")
        }
        self.bufSegSupports = supBuf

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

    /// 暂停/隐藏时请求将 GPU-private 资源标为可回收（仅当全部在飞 CB 完成释放后才真正标 `.volatile`）
    func setPurgeable(empty: Bool) {
        os_unfair_lock_lock(&purgeLock)
        wantVolatile = empty
        os_unfair_lock_unlock(&purgeLock)
        renderQueue.async {
            self.applyPurgeableIfIdleOnRenderQueue()
        }
    }

    private func applyPurgeableIfIdleOnRenderQueue() {
        os_unfair_lock_lock(&purgeLock)
        let targetVolatile = wantVolatile
        let currentVolatile = isPurgeableVolatile
        if !targetVolatile {
            guard currentVolatile else {
                os_unfair_lock_unlock(&purgeLock)
                return
            }
            isPurgeableVolatile = false
            os_unfair_lock_unlock(&purgeLock)
            _ = texA.setPurgeableState(.nonVolatile)
            _ = texOut.setPurgeableState(.nonVolatile)
            _ = texRim.setPurgeableState(.nonVolatile)
            _ = bufSegSupports.setPurgeableState(.nonVolatile)
            return
        }
        guard !currentVolatile, slotPool.isAllFree else {
            os_unfair_lock_unlock(&purgeLock)
            return
        }
        isPurgeableVolatile = true
        os_unfair_lock_unlock(&purgeLock)
        _ = texA.setPurgeableState(.volatile)
        _ = texOut.setPurgeableState(.volatile)
        _ = texRim.setPurgeableState(.volatile)
        _ = bufSegSupports.setPurgeableState(.volatile)
    }

    private func ensureNonVolatileOnRenderQueue() {
        os_unfair_lock_lock(&purgeLock)
        wantVolatile = false
        let wasVolatile = isPurgeableVolatile
        isPurgeableVolatile = false
        os_unfair_lock_unlock(&purgeLock)
        guard wasVolatile else { return }
        _ = texA.setPurgeableState(.nonVolatile)
        _ = texOut.setPurgeableState(.nonVolatile)
        _ = texRim.setPurgeableState(.nonVolatile)
        _ = bufSegSupports.setPurgeableState(.nonVolatile)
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
        curTexOut: MTLTexture,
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

        // 3-Pass Compute：precomputeSupports -> buildParts -> postprocessFused（输出 rg16Float 到 curTexOut）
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

            ce.setComputePipelineState(ctx.psoPostprocessFused)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexOut, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg16)

            ce.endEncoding()
        }

        var sampleUniforms = uniforms
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].clearColor = clearColor
        defer { rpd.colorAttachments[0].texture = nil }

        if let re = cb.makeRenderCommandEncoder(descriptor: rpd) {
            // (a) 柔和地面阴影 + 外晕（紧致 Quad + 预乘混合 + discard）
            re.setRenderPipelineState(ctx.psoShadow)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexOut, index: 0)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // (b) 后景特效（无裁剪极简 PSO）
            if job.backCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.backOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.backCount)
            }

            // (c) 纯白贴纸边 + 猫本体毛色（紧致 Quad + discard）
            re.setRenderPipelineState(ctx.psoBody)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexOut, index: 0)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // (d) 橘猫条纹（受猫本体 SDF 裁剪）
            if job.stripeCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.stripeOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.setFragmentTexture(curTexOut, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.stripeCount)
            }

            // (e) 眼睛、瞳孔、口腔与加载圈（无裁剪极简 PSO）
            if job.faceCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.faceOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.faceCount)
            }

            // (f) 内轮廓边遮挡描边（紧致 Quad + 先采 r8Unorm rimTex 早退）
            re.setRenderPipelineState(ctx.psoRim)
            re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            re.setFragmentTexture(curTexOut, index: 0)
            re.setFragmentTexture(curTexRim, index: 1)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            // (g) 前景特效（无裁剪极简 PSO）
            if job.frontCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.frontOffset, index: 0)
                re.setVertexBytes(&sampleUniforms, length: MemoryLayout<SDFUniforms>.stride, index: 1)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.frontCount)
            }

            re.endEncoding()
        }

        return cb
    }

    /// 主线程仅做非阻塞槽位获取与内存打包；`nextDrawable()`、编码与 `present` 均在串行 `renderQueue`
    /// 若提供 `canRender` 回调，在 `renderQueue` 实际调 `nextDrawable()` 前再次校验窗口仍可渲染（避免拔屏/隐藏卡住 1s）
    func draw(_ frame: SolvedCatFrame, in layer: CAMetalLayer, canRender: (() -> Bool)? = nil) {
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

        // 强捕获 self 与 layer，保证在飞 CB 安全完成
        renderQueue.async {
            autoreleasepool {
                if let canRender, !canRender() {
                    self.slotPool.release(slot)
                    return
                }
                guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else {
                    self.slotPool.release(slot)
                    return
                }
                self.ensureNonVolatileOnRenderQueue()
                guard let drawable = layer.nextDrawable(),
                      drawable.texture.width > 1, drawable.texture.height > 1,
                      let cb = self.encodePacked(
                          job,
                          to: drawable.texture,
                          clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                          curTexA: self.texA,
                          curTexOut: self.texOut,
                          curTexRim: self.texRim,
                          elBuf: self.bufEllipsoids[slot],
                          segBuf: self.bufSegments[slot],
                          vBuf: self.bufVertices[slot],
                          segSupBuf: self.bufSegSupports,
                          rpd: self.renderPassDesc
                      ) else {
                    self.slotPool.release(slot)
                    return
                }
                cb.addCompletedHandler { _ in
                    self.slotPool.release(slot)
                    if self.slotPool.isAllFree {
                        self.renderQueue.async {
                            self.applyPurgeableIfIdleOnRenderQueue()
                        }
                    }
                }
                cb.present(drawable)
                cb.commit()
            }
        }
    }

    /// 线程安全的离屏导出（零二次拷贝，无 `fatalError`）
    func renderToCGImage(_ frame: SolvedCatFrame, pixelSize: Int, background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)) -> CGImage? {
        autoreleasepool {
            guard pixelSize > 0 else { return nil }
            let dev = ctx.device
            let elCount = min(frame.ellipsoids.count, maxEllipsoids)
            let segCount = min(frame.segments.count, maxSegments)
            guard elCount > 0, segCount > 0 else { return nil }

            let totalVerts = max(
                1,
                frame.backFXVertices.count + frame.stripeVertices.count + frame.faceVertices.count + frame.frontFXVertices.count
            )
            let tmpTexA = Self.makeSDFTexture(device: dev, format: .rgba16Float, res: gridRes)
            let tmpTexOut = Self.makeSDFTexture(device: dev, format: .rg16Float, res: gridRes)
            let tmpTexRim = Self.makeSDFTexture(device: dev, format: .r8Unorm, res: gridRes)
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
                      curTexOut: tmpTexOut,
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

            let rowBytes = pixelSize * 4
            var data = Data(count: rowBytes * pixelSize)
            let copied = data.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                tex.getBytes(base, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, pixelSize, pixelSize), mipmapLevel: 0)
                return true
            }
            guard copied,
                  let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: data as CFData) else {
                return nil
            }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            return CGImage(
                width: pixelSize, height: pixelSize,
                bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: rowBytes,
                space: srgb,
                bitmapInfo: info, provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        }
    }
}
