import CoreGraphics
import Metal
import os
import QuartzCore

/// 受 OSAllocatedUnfairLock 保护的精确空闲槽位池（无地址偏移 UB、支持 O(1) 非阻塞查询）
final class RenderSlotPool {
    private let totalCount: Int
    private let state: OSAllocatedUnfairLock<[Int]>

    init(count: Int) {
        let n = max(1, count)
        self.totalCount = n
        self.state = OSAllocatedUnfairLock(initialState: Array((0..<n).reversed()))
    }

    var hasAvailableSlot: Bool {
        state.withLock { !$0.isEmpty }
    }

    var isAllFree: Bool {
        state.withLock { $0.count == totalCount }
    }

    func tryAcquire() -> Int? {
        state.withLock { $0.popLast() }
    }

    /// 归还槽位并返回当前是否已全部空闲
    @discardableResult
    func release(_ slot: Int) -> Bool {
        state.withLock { slots in
            slots.append(slot)
            return slots.count == totalCount
        }
    }
}

/// Metal 3-Compute-Pass GPU SDF + 紧致 AABB Quad 矢量 FX 渲染器
/// - 支持独立实例化：桌面默认 `CatRenderer.shared`（2 槽上传缓冲配 3 缓冲 `CAMetalLayer`，预留 1 块 Drawable 给 Display Engine 扫描显示，防止主线程 `nextDrawable()` 同步等 VSync 阻塞），预览持有独立 1 槽实例
/// - 暂停/隐藏时将私有纹理与共享上传缓冲全部标为 `.empty` 退页；恢复时按严格顺序切回 `.nonVolatile`
/// - `renderToCGImage` 为纯静态无状态方法，暂停启动菜单栏头像绝不拉起 `CatRenderer.shared`
final class CatRenderer {
    static let shared = CatRenderer(inflightCount: 2)

    static let liveGridRes = 160
    static let maxUnifiedVerts = 24576
    static let maxEllipsoids = SkeletonSolver.maxEllipsoids
    static let maxSegments = 260
    static let gpuCongestionThresholdSec: CFTimeInterval = 0.032
    static let gpuCongestionBackoffSec: CFTimeInterval = 0.045

    static func resolveCongestionBackoff(
        elapsedSec: CFTimeInterval,
        drawableNil: Bool,
        now: CFTimeInterval,
        currentBackoffUntil: CFTimeInterval
    ) -> CFTimeInterval {
        if drawableNil || elapsedSec >= gpuCongestionThresholdSec {
            return max(currentBackoffUntil, now + gpuCongestionBackoffSec)
        }
        return 0
    }

    private let ctx = MetalContext.shared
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

    private let texA: MTLTexture
    private let texOut: MTLTexture
    private let texRim: MTLTexture
    private let bufSegSupports: MTLBuffer

    private let bufEllipsoids: [MTLBuffer]
    private let bufSegments: [MTLBuffer]
    private let bufVertices: [MTLBuffer]
    private let renderPassDesc: MTLRenderPassDescriptor

    private struct PurgeState {
        /// 仅由外部 `setPurgeable(empty:)` 修改，绝不在在飞旧帧内被覆写
        var wantPurged = false
        var privatePurged = false
        var sharedPurged = false
        /// 重 GPU 负载阻塞保护退避截止时间（`CACurrentMediaTime()` 基准，0 表示正常）
        var congestionBackoffUntil: CFTimeInterval = 0
    }

    private let purgeState = OSAllocatedUnfairLock(initialState: PurgeState())

    var hasAvailableSlot: Bool { slotPool.hasAvailableSlot }

    init(inflightCount: Int = 2) {
        let slots = max(1, inflightCount)
        self.inflightCount = slots
        self.slotPool = RenderSlotPool(count: slots)

        let dev = MetalContext.shared.device
        let res = gridRes
        let mEl = Self.maxEllipsoids
        let mSeg = Self.maxSegments
        let mVerts = Self.maxUnifiedVerts

        guard let tA = Self.makeSDFTexture(device: dev, format: .rgba16Float, res: res),
              let tOut = Self.makeSDFTexture(device: dev, format: .rg16Float, res: res),
              let tRim = Self.makeSDFTexture(device: dev, format: .r8Unorm, res: res) else {
            fatalError("无法创建 SDF 离屏纹理")
        }
        self.texA = tA
        self.texOut = tOut
        self.texRim = tRim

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

    deinit {
        _ = texA.setPurgeableState(.empty)
        _ = texOut.setPurgeableState(.empty)
        _ = texRim.setPurgeableState(.empty)
        _ = bufSegSupports.setPurgeableState(.empty)
        for b in bufEllipsoids { _ = b.setPurgeableState(.empty) }
        for b in bufSegments { _ = b.setPurgeableState(.empty) }
        for b in bufVertices { _ = b.setPurgeableState(.empty) }
    }

    private static func makeSDFTexture(device: MTLDevice, format: MTLPixelFormat, res: Int) -> MTLTexture? {
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: res, height: res, mipmapped: false)
        td.usage = [.shaderRead, .shaderWrite]
        td.storageMode = .private
        return device.makeTexture(descriptor: td)
    }

    private func setSharedBuffersPurgeableLocked(_ mode: MTLPurgeableState) {
        for b in bufEllipsoids { _ = b.setPurgeableState(mode) }
        for b in bufSegments { _ = b.setPurgeableState(mode) }
        for b in bufVertices { _ = b.setPurgeableState(mode) }
    }

    private func setPrivateResourcesPurgeableLocked(_ mode: MTLPurgeableState) {
        _ = texA.setPurgeableState(mode)
        _ = texOut.setPurgeableState(mode)
        _ = texRim.setPurgeableState(mode)
        _ = bufSegSupports.setPurgeableState(mode)
    }

    /// 暂停/隐藏时请求将全部私有纹理与共享缓冲标为 `.empty` 退页；恢复时锁内原子切回 `.nonVolatile`
    func setPurgeable(empty: Bool) {
        purgeState.withLock { st in
            st.wantPurged = empty
            if !empty {
                st.congestionBackoffUntil = 0
                if st.sharedPurged {
                    setSharedBuffersPurgeableLocked(.nonVolatile)
                    st.sharedPurged = false
                }
                if st.privatePurged {
                    setPrivateResourcesPurgeableLocked(.nonVolatile)
                    st.privatePurged = false
                }
            } else if slotPool.isAllFree {
                if !st.sharedPurged {
                    setSharedBuffersPurgeableLocked(.empty)
                    st.sharedPurged = true
                }
                if !st.privatePurged {
                    setPrivateResourcesPurgeableLocked(.empty)
                    st.privatePurged = true
                }
            }
        }
        renderQueue.async {
            self.applyPurgeIfIdleOnRenderQueue()
        }
    }

    /// 原子化校验未暂停、非拥堵退避态、恢复共享缓冲 `.nonVolatile` 并借出上传槽位（消除跨线程 .empty/memcpy 踩踏）
    private func acquireSlotAndEnsureSharedNonVolatile(now: CFTimeInterval = 0, allowCongestionSkip: Bool = false) -> Int? {
        purgeState.withLock { st in
            guard !st.wantPurged else { return nil }
            if allowCongestionSkip && now < st.congestionBackoffUntil {
                return nil
            }
            if st.sharedPurged {
                setSharedBuffersPurgeableLocked(.nonVolatile)
                st.sharedPurged = false
            }
            return slotPool.tryAcquire()
        }
    }

    private func updateCongestionBackoff(elapsed: CFTimeInterval, drawableNil: Bool, now: CFTimeInterval) {
        purgeState.withLock { st in
            st.congestionBackoffUntil = Self.resolveCongestionBackoff(
                elapsedSec: elapsed,
                drawableNil: drawableNil,
                now: now,
                currentBackoffUntil: st.congestionBackoffUntil
            )
        }
    }

    /// 私有资源退页/恢复全部收敛在 `purgeState.withLock` 内原子执行，消除主线程与 renderQueue 的 TOCTOU 竞态
    private func ensurePrivateNonVolatile() -> Bool {
        purgeState.withLock { st in
            guard !st.wantPurged else { return false }
            if st.privatePurged {
                setPrivateResourcesPurgeableLocked(.nonVolatile)
                st.privatePurged = false
            }
            return true
        }
    }

    private func applyPurgeIfIdleOnRenderQueue() {
        purgeState.withLock { st in
            if !st.wantPurged {
                if st.privatePurged {
                    setPrivateResourcesPurgeableLocked(.nonVolatile)
                    st.privatePurged = false
                }
                return
            }
            guard slotPool.isAllFree else { return }
            if !st.sharedPurged {
                setSharedBuffersPurgeableLocked(.empty)
                st.sharedPurged = true
            }
            if !st.privatePurged {
                setPrivateResourcesPurgeableLocked(.empty)
                st.privatePurged = true
            }
        }
    }

    private func releaseSlotAndPurgeIfNeededOnRenderQueue(_ slot: Int) {
        let allFree = slotPool.release(slot)
        if allFree {
            let needPurge = purgeState.withLock { $0.wantPurged && (!$0.privatePurged || !$0.sharedPurged) }
            if needPurge {
                applyPurgeIfIdleOnRenderQueue()
            }
        }
    }

    private static func packFrame(
        _ frame: SolvedCatFrame,
        gridRes: Int,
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

    private static func encodePacked(
        _ job: PackedDrawJob,
        ctx: MetalContext,
        gridRes: Int,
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

        // 3-Pass Compute：默认串行 encoder 自动维护缓冲与纹理依赖屏障
        if let ce = cb.makeComputeCommandEncoder() {
            let tg8 = MTLSize(width: 8, height: 8, depth: 1)
            let tg16 = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: res, height: res, depth: 1)
            let tgCount16 = MTLSize(width: (res + 15) / 16, height: (res + 15) / 16, depth: 1)

            ce.setComputePipelineState(ctx.psoPrecomputeSupports)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(elBuf, offset: 0, index: 1)
            ce.setBuffer(segBuf, offset: 0, index: 2)
            ce.setBuffer(segSupBuf, offset: 0, index: 3)
            ce.dispatchThreads(MTLSize(width: job.segCount, height: 24, depth: 1), threadsPerThreadgroup: tg8)

            ce.setComputePipelineState(ctx.psoBuildParts)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexRim, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.setBuffer(elBuf, offset: 0, index: 1)
            ce.setBuffer(segBuf, offset: 0, index: 2)
            ce.setBuffer(segSupBuf, offset: 0, index: 3)
            ce.dispatchThreads(grid, threadsPerThreadgroup: tg8)

            // 强制完整 16×16 线程组派发，避免非 16 倍数网格导致未初始化共享内存 UB
            ce.setComputePipelineState(ctx.psoPostprocessFused)
            ce.setTexture(curTexA, index: 0)
            ce.setTexture(curTexOut, index: 1)
            ce.setBytes(&uniforms, length: MemoryLayout<SDFUniforms>.stride, index: 0)
            ce.dispatchThreadgroups(tgCount16, threadsPerThreadgroup: tg16)

            ce.endEncoding()
        }

        var sampleUniforms = uniforms
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].clearColor = clearColor
        defer { rpd.colorAttachments[0].texture = nil }

        if let re = cb.makeRenderCommandEncoder(descriptor: rpd) {
            let uniformLen = MemoryLayout<SDFUniforms>.stride
            // 顶部单次绑定共享 Uniform 与主 SDF 纹理，消除 Encoder 内重复绑定开销
            re.setVertexBytes(&sampleUniforms, length: uniformLen, index: 0)
            re.setVertexBytes(&sampleUniforms, length: uniformLen, index: 1)
            re.setFragmentBytes(&sampleUniforms, length: uniformLen, index: 0)
            re.setFragmentTexture(curTexOut, index: 0)

            re.setRenderPipelineState(ctx.psoShadow)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            if job.backCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.backOffset, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.backCount)
                re.setVertexBytes(&sampleUniforms, length: uniformLen, index: 0)
            }

            re.setRenderPipelineState(ctx.psoBody)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            if job.stripeCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFX)
                re.setVertexBuffer(vBuf, offset: job.stripeOffset, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.stripeCount)
            }

            if job.faceCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.faceOffset, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.faceCount)
            }

            re.setRenderPipelineState(ctx.psoRim)
            if job.stripeCount > 0 || job.faceCount > 0 {
                re.setVertexBytes(&sampleUniforms, length: uniformLen, index: 0)
            }
            re.setFragmentTexture(curTexRim, index: 1)
            re.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

            if job.frontCount > 0 {
                re.setRenderPipelineState(ctx.psoVectorFXPlain)
                re.setVertexBuffer(vBuf, offset: job.frontOffset, index: 0)
                re.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: job.frontCount)
            }

            re.endEncoding()
        }

        return cb
    }

    func draw(_ frame: SolvedCatFrame, in layer: CAMetalLayer, renderGate: RenderGate? = nil) {
        guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else { return }
        guard let slot = acquireSlotAndEnsureSharedNonVolatile() else { return }
        guard let job = Self.packFrame(
            frame,
            gridRes: gridRes,
            elBuf: bufEllipsoids[slot],
            segBuf: bufSegments[slot],
            vBuf: bufVertices[slot],
            vertCapacity: Self.maxUnifiedVerts
        ) else {
            let allFree = slotPool.release(slot)
            if allFree && purgeState.withLock({ $0.wantPurged }) {
                renderQueue.async { self.applyPurgeIfIdleOnRenderQueue() }
            }
            return
        }

        renderQueue.async {
            autoreleasepool {
                if let renderGate, !renderGate.isOpen {
                    self.releaseSlotAndPurgeIfNeededOnRenderQueue(slot)
                    return
                }
                guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else {
                    self.releaseSlotAndPurgeIfNeededOnRenderQueue(slot)
                    return
                }
                guard self.ensurePrivateNonVolatile(),
                      let drawable = layer.nextDrawable(),
                      drawable.texture.width > 1, drawable.texture.height > 1,
                      let cb = Self.encodePacked(
                          job,
                          ctx: self.ctx,
                          gridRes: self.gridRes,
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
                    self.releaseSlotAndPurgeIfNeededOnRenderQueue(slot)
                    return
                }
                cb.addCompletedHandler { _ in
                    let allFree = self.slotPool.release(slot)
                    // 仅当确实存在待执行的 `.empty` 回收请求且全槽空闲时才唤醒 renderQueue（消 120Hz 每帧白派发）
                    if allFree {
                        let needPurge = self.purgeState.withLock { $0.wantPurged && (!$0.privatePurged || !$0.sharedPurged) }
                        if needPurge {
                            self.renderQueue.async {
                                self.applyPurgeIfIdleOnRenderQueue()
                            }
                        }
                    }
                }
                cb.present(drawable)
                cb.commit()
            }
        }
    }

    /// 主线程同帧原子事务呈递（配合 `presentsWithTransaction = true`，确保位置更新与新帧纹理 100% 锁定在同一 WindowServer 帧）
    /// 若槽位耗尽或无法获取 drawable，立即返回 `false` 且不执行 `applyLayout`，彻底杜绝“漏帧却先挪走旧图”。
    @discardableResult
    func drawInTransaction(
        _ frame: SolvedCatFrame,
        in layer: CAMetalLayer,
        allowCongestionSkip: Bool = true,
        applyLayout: () -> Void
    ) -> Bool {
        guard layer.drawableSize.width > 1, layer.drawableSize.height > 1 else { return false }
        let entryNow = CACurrentMediaTime()
        guard let slot = acquireSlotAndEnsureSharedNonVolatile(now: entryNow, allowCongestionSkip: allowCongestionSkip) else { return false }

        let releaseOnFailure: () -> Void = {
            let allFree = self.slotPool.release(slot)
            if allFree && self.purgeState.withLock({ $0.wantPurged }) {
                self.renderQueue.async { self.applyPurgeIfIdleOnRenderQueue() }
            }
        }

        guard let job = Self.packFrame(
            frame,
            gridRes: gridRes,
            elBuf: bufEllipsoids[slot],
            segBuf: bufSegments[slot],
            vBuf: bufVertices[slot],
            vertCapacity: Self.maxUnifiedVerts
        ) else {
            releaseOnFailure()
            return false
        }
        guard ensurePrivateNonVolatile() else {
            releaseOnFailure()
            return false
        }
        let gpuWaitStart = CACurrentMediaTime()
        guard let drawable = layer.nextDrawable(),
              drawable.texture.width > 1, drawable.texture.height > 1 else {
            let end = CACurrentMediaTime()
            updateCongestionBackoff(elapsed: end - gpuWaitStart, drawableNil: true, now: end)
            releaseOnFailure()
            return false
        }
        guard let cb = Self.encodePacked(
                  job,
                  ctx: ctx,
                  gridRes: gridRes,
                  to: drawable.texture,
                  clearColor: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                  curTexA: texA,
                  curTexOut: texOut,
                  curTexRim: texRim,
                  elBuf: bufEllipsoids[slot],
                  segBuf: bufSegments[slot],
                  vBuf: bufVertices[slot],
                  segSupBuf: bufSegSupports,
                  rpd: renderPassDesc
              ) else {
            releaseOnFailure()
            return false
        }
        cb.addCompletedHandler { _ in
            let allFree = self.slotPool.release(slot)
            if allFree {
                let needPurge = self.purgeState.withLock { $0.wantPurged && (!$0.privatePurged || !$0.sharedPurged) }
                if needPurge {
                    self.renderQueue.async {
                        self.applyPurgeIfIdleOnRenderQueue()
                    }
                }
            }
        }
        cb.commit()
        cb.waitUntilScheduled()
        let gpuWaitEnd = CACurrentMediaTime()
        updateCongestionBackoff(elapsed: gpuWaitEnd - gpuWaitStart, drawableNil: false, now: gpuWaitEnd)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyLayout()
        drawable.present()
        CATransaction.commit()
        return true
    }

    /// 静态无状态离屏导出（暂停启动不触发 `CatRenderer.shared`，完成后全部临时资源显式标 `.empty` 防滞留 AGX 池）
    static func renderToCGImage(
        _ frame: SolvedCatFrame,
        pixelSize: Int,
        background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)
    ) -> CGImage? {
        autoreleasepool {
            guard pixelSize > 0 else { return nil }
            let ctx = MetalContext.shared
            let dev = ctx.device
            let res = liveGridRes
            let elCount = min(frame.ellipsoids.count, maxEllipsoids)
            let segCount = min(frame.segments.count, maxSegments)
            guard elCount > 0, segCount > 0 else { return nil }

            let totalVerts = max(
                1,
                frame.backFXVertices.count + frame.stripeVertices.count + frame.faceVertices.count + frame.frontFXVertices.count
            )
            guard let tmpTexA = makeSDFTexture(device: dev, format: .rgba16Float, res: res),
                  let tmpTexOut = makeSDFTexture(device: dev, format: .rg16Float, res: res),
                  let tmpTexRim = makeSDFTexture(device: dev, format: .r8Unorm, res: res),
                  let tmpEl = dev.makeBuffer(length: max(256, elCount * MemoryLayout<EllipsoidGPU>.stride), options: .storageModeShared),
                  let tmpSeg = dev.makeBuffer(length: max(256, segCount * MemoryLayout<SegmentGPU>.stride), options: .storageModeShared),
                  let tmpVerts = dev.makeBuffer(length: max(256, totalVerts * MemoryLayout<VectorVertex>.stride), options: .storageModeShared),
                  let tmpSegSup = dev.makeBuffer(length: max(256, segCount * 24 * MemoryLayout<Float>.stride), options: .storageModePrivate),
                  let job = packFrame(frame, gridRes: res, elBuf: tmpEl, segBuf: tmpSeg, vBuf: tmpVerts, vertCapacity: totalVerts) else {
                return nil
            }

            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixelSize, height: pixelSize, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = dev.hasUnifiedMemory ? .shared : .managed
            guard let tex = dev.makeTexture(descriptor: td) else {
                _ = tmpTexA.setPurgeableState(.empty)
                _ = tmpTexOut.setPurgeableState(.empty)
                _ = tmpTexRim.setPurgeableState(.empty)
                _ = tmpSegSup.setPurgeableState(.empty)
                _ = tmpEl.setPurgeableState(.empty)
                _ = tmpSeg.setPurgeableState(.empty)
                _ = tmpVerts.setPurgeableState(.empty)
                return nil
            }

            defer {
                _ = tmpTexA.setPurgeableState(.empty)
                _ = tmpTexOut.setPurgeableState(.empty)
                _ = tmpTexRim.setPurgeableState(.empty)
                _ = tmpSegSup.setPurgeableState(.empty)
                _ = tmpEl.setPurgeableState(.empty)
                _ = tmpSeg.setPurgeableState(.empty)
                _ = tmpVerts.setPurgeableState(.empty)
                _ = tex.setPurgeableState(.empty)
            }

            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store

            guard let cb = encodePacked(
                job,
                ctx: ctx,
                gridRes: res,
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

    func renderToCGImage(_ frame: SolvedCatFrame, pixelSize: Int, background: MTLClearColor = MTLClearColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)) -> CGImage? {
        Self.renderToCGImage(frame, pixelSize: pixelSize, background: background)
    }

    /// 供回归测试检查回收意图标志与已回收态
    var purgeFlagsForTest: (wantPurged: Bool, privatePurged: Bool, sharedPurged: Bool) {
        purgeState.withLock { ($0.wantPurged, $0.privatePurged, $0.sharedPurged) }
    }

    /// 供回归测试核验 Metal 共享缓冲底层页状态是否与 `sharedPurged` 严格一致
    /// （注：Apple Silicon 16KB 页下 < 16384B 的共享缓冲由 sub-pool 分配，忽略 .empty；bufVertices 为 131072B 独立页）
    var actualSharedPurgeableForTest: Bool {
        purgeState.withLock { _ in
            bufVertices[0].setPurgeableState(.keepCurrent) == .empty
        }
    }

    /// 供回归测试核验私有 SDF 纹理与支撑表底层状态是否与 `privatePurged` 严格一致
    var actualPrivatePurgeableForTest: Bool {
        purgeState.withLock { _ in
            texA.setPurgeableState(.keepCurrent) == .empty
                && texOut.setPurgeableState(.keepCurrent) == .empty
                && texRim.setPurgeableState(.keepCurrent) == .empty
                && bufSegSupports.setPurgeableState(.keepCurrent) == .empty
        }
    }
}
