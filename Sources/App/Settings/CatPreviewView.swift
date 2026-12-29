import AppKit
import QuartzCore

/// 外观预览舞台的随机动作洗牌调度器（覆盖全部 16 个动作，每个固定演示 30s 且相邻不重复）
final class PreviewActionSequencer {
    static let fixedDemoDuration: Float = 30.0

    var animal: AnimalSpeciesId = .cat
    private(set) var currentClip: ClipId = .idle
    private(set) var clipTime: Float = 0
    private(set) var elapsedInClip: Float = 0
    private(set) var targetDuration: Float = PreviewActionSequencer.fixedDemoDuration
    private var bag: [ClipId] = []
    private var lastPose: CatPose = CatClips.idle(0)
    private var hasStepped = false
    private var blendFromPose: CatPose?
    private var blendTimer: Float = 0
    private let blendDuration: Float = 0.18

    var remainingSeconds: Int {
        max(0, Int(ceil(targetDuration - elapsedInClip)))
    }

    var chineseName: String {
        Self.chineseName(for: currentClip, animal: animal)
    }

    var triggerDescription: String {
        Self.triggerDescription(for: currentClip, animal: animal)
    }

    static func chineseName(for clip: ClipId, animal: AnimalSpeciesId = .cat) -> String {
        if clip == .purr360 {
            if animal.isCanine { return "摇尾转圈" }
            if animal == .hamster { return "直立洗脸" }
            if animal == .rabbit { return "欢乐兔跳" }
        } else if clip == .meow {
            if animal.isCanine { return "汪汪叫" }
            if animal == .hamster { return "吱吱叫" }
            if animal == .rabbit { return "后腿跺脚" }
        }
        switch clip {
        case .idle: return "站立呼吸"
        case .walk: return "散步"
        case .run: return "奔跑"
        case .sit: return "端坐"
        case .loading: return "加载中"
        case .lieDown: return "趴下"
        case .sleep: return "打盹睡觉"
        case .wake: return "唤醒起身"
        case .pawLeft: return "拍左爪"
        case .pawRight: return "拍右爪"
        case .pawBoth: return "双爪齐拍"
        case .spinFall: return "晕倒摔翻"
        case .purr360: return "打呼噜转圈"
        case .stretch: return "伸懒腰"
        case .meow: return "喵叫"
        case .roll: return "翻滚"
        }
    }

    static func triggerDescription(for clip: ClipId, animal: AnimalSpeciesId = .cat) -> String {
        if clip == .purr360 {
            if animal.isCanine { return "轻柔往复晃动鼠标触发开心摇尾转圈与吐舌喘气" }
            if animal == .hamster { return "轻柔往复晃动鼠标触发直立起来双爪洗脸" }
            if animal == .rabbit { return "轻柔往复晃动鼠标触发两次 180° 腾空欢乐跳" }
        } else if clip == .meow {
            if animal == .pug { return "调节系统音量变化时，冒出 ARF! 气泡并短促吠叫" }
            if animal.isCanine { return "调节系统音量变化时，冒出 WOOF! 气泡并汪汪叫" }
            if animal == .hamster { return "调节系统音量变化时，冒出 SQUEAK! 气泡并吱吱叫" }
            if animal == .rabbit { return "调节系统音量变化时，冒出 THUMP! 气泡并重跺后腿" }
        }
        switch clip {
        case .idle: return "鼠标停下片刻未进入端坐时，站立呼吸、轻摆尾巴并偶尔眨眼"
        case .walk: return "缓慢或常规速度移动鼠标时，四足交替跟步行走"
        case .run: return "快速甩动鼠标或眩晕起身后远距追回时，四腿疾驰奔跑"
        case .sit: return "鼠标静止超过 1.0 秒时，自动端坐下来休息"
        case .loading: return "启动其他应用且系统处于加载忙碌状态时触发"
        case .lieDown: return "端坐静止超过 2.2 秒时，自动蜷缩趴下准备入睡"
        case .sleep: return "趴下后进入闭眼沉睡，飘起 Z z 并在前 14 秒播放对应睡眠音"
        case .wake: return "趴下或沉睡时，移动鼠标超过 5pt 或点击即可唤醒起身"
        case .pawLeft: return "点击鼠标左键（或触控板轻点）时，挥动左爪快速拍击"
        case .pawRight: return "点击鼠标右键时，挥动右爪快速拍击"
        case .pawBoth: return "点击鼠标中键时，双前爪同时高抬齐拍"
        case .spinFall: return "剧烈往复摇晃鼠标触发原地转圈仰摔并头顶冒金星"
        case .purr360: return "轻柔往复晃动鼠标触发开心转圈、呼噜波纹与爱心"
        case .stretch: return "长按鼠标左键并拖拽时触发伸懒腰拉伸姿态"
        case .meow: return "调节系统音量变化时，抬头张嘴冒出 MEOW! 气泡并喵叫"
        case .roll: return "滑动鼠标滚轮或触控板双指滚动时，团成一球随方向翻滚"
        }
    }

    init(initialClip: ClipId = .purr360) {
        self.currentClip = initialClip
        self.targetDuration = Self.fixedDemoDuration
        refillBag(excluding: initialClip)
    }

    private func refillBag(excluding prev: ClipId) {
        var list = ClipId.allCases.shuffled()
        if list.first == prev, list.count > 1 {
            list.swapAt(0, list.count - 1)
        }
        bag = list
    }

    @discardableResult
    func selectClip(_ clip: ClipId) -> ClipId {
        blendFromPose = hasStepped ? lastPose : nil
        blendTimer = 0
        currentClip = clip
        clipTime = 0
        elapsedInClip = 0
        targetDuration = Self.fixedDemoDuration
        refillBag(excluding: clip)
        return clip
    }

    @discardableResult
    func advanceToNext() -> ClipId {
        if bag.isEmpty {
            refillBag(excluding: currentClip)
        }
        var next = bag.removeFirst()
        if next == currentClip, !bag.isEmpty {
            let swap = bag.removeFirst()
            bag.append(next)
            next = swap
        }
        blendFromPose = hasStepped ? lastPose : nil
        blendTimer = 0
        currentClip = next
        clipTime = 0
        elapsedInClip = 0
        targetDuration = Self.fixedDemoDuration
        return next
    }

    func step(dt rawDt: Double, heading: Float) -> (pose: CatPose, hitRings: [HitRingEffect], changed: Bool) {
        let dt = Float(min(0.05, max(0.001, rawDt)))
        elapsedInClip += dt

        var changed = false
        if elapsedInClip >= targetDuration {
            advanceToNext()
            changed = true
        }

        let activeInfo = CatClips.clipInfo(for: currentClip)
        // 单次动作在 30s 展示期内每隔 0.35s 呼吸间隔自动循环重播，避免定格在末帧
        let sampleT: Float
        if activeInfo.loop {
            sampleT = elapsedInClip / activeInfo.duration
        } else {
            let cycleDur = activeInfo.duration + 0.35
            let inCycle = elapsedInClip.truncatingRemainder(dividingBy: cycleDur)
            sampleT = min(1.0, inCycle / activeInfo.duration)
        }
        clipTime = sampleT

        var pose = CatClips.sample(currentClip, t: sampleT, animal: animal, heading: heading)
        if currentClip != .purr360 && currentClip != .spinFall {
            pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + heading)
        } else {
            pose.root.yaw = CatMath.wrapAngle(pose.root.yaw - 18.0 * CatMath.deg)
        }
        if let from = blendFromPose {
            blendTimer += dt
            let u = CatMath.smoothstep(0, blendDuration, blendTimer)
            pose = CatPose.lerp(from, pose, u)
            if blendTimer >= blendDuration { blendFromPose = nil }
        }
        lastPose = pose
        hasStepped = true

        var rings: [HitRingEffect] = []
        if (currentClip == .pawLeft || currentClip == .pawRight || currentClip == .pawBoth), sampleT >= CatClips.pawHit, sampleT <= 0.85 {
            let p = CatMath.clamp((sampleT - CatClips.pawHit) / 0.45, 0, 1)
            let xOff: Float = currentClip == .pawLeft ? -16 : (currentClip == .pawRight ? 16 : 0)
            rings.append(HitRingEffect(localPos: V2(xOff, 18), progress: p, radiusScale: 0.9))
        }
        return (pose, rings, changed)
    }
}

/// 独立渲染实例的 60Hz Metal 实时预览画布（绝不与桌面 120Hz 抢占 semaphore，停帧即释放 IOSurface 与峰值缓冲）
final class CatPreviewMetalView: NSView {
    let metalLayer = CAMetalLayer()
    let sequencer = PreviewActionSequencer(initialClip: .purr360)

    var coat: CoatId {
        didSet {
            sequencer.animal = coat.speciesId
            if isRunning { renderStep(dt: 0.001) }
        }
    }
    var onClipChanged: ((ClipId, String, String) -> Void)?
    var onCountdownChanged: ((Int) -> Void)?
    var isRunning: Bool { displayLink != nil }

    private let previewRenderer = CatRenderer(inflightCount: 1)
    private let solver = SkeletonSolver()
    private let frameData = SolvedCatFrame()
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var lastCountdownSec: Int = -1
    private var lastPose: CatPose = CatClips.idle(0)
    private var lastRings: [HitRingEffect] = []
    private let renderGate = RenderGate(false)

    init(frame: NSRect, initialCoat: CoatId = .black) {
        self.coat = initialCoat
        super.init(frame: frame)
        sequencer.animal = initialCoat.speciesId
        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.displaySyncEnabled = false
        // Apple 官方文档：true 为最多等 1s 超时返回 nil，false 为无限死等
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stop()
    }

    override func makeBackingLayer() -> CALayer { metalLayer }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stop()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if isRunning { syncDrawable() }
    }

    override func layout() {
        super.layout()
        if isRunning { syncDrawable() }
    }

    override func mouseDown(with event: NSEvent) {
        let clip = sequencer.advanceToNext()
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(clip, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        if isRunning { renderStep(dt: 0.016) }
    }

    func selectClip(_ clip: ClipId) {
        let next = sequencer.selectClip(clip)
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(next, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        if isRunning { renderStep(dt: 0.016) }
    }

    func start() {
        guard displayLink == nil else { return }
        syncDrawable()
        renderGate.set(true)
        previewRenderer.setPurgeable(empty: false)
        lastTimestamp = 0
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(sequencer.currentClip, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        renderStep(dt: 0.016)
        let proxy = WeakDisplayLinkProxy { [weak self] link in
            self?.onTick(link)
        }
        let dl = self.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    func stop() {
        renderGate.set(false)
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
        // 立刻缩回 1×1 并清空 contents 释放预览层 IOSurface 显存与峰值顶点缓冲
        let minSize = CGSize(width: 1, height: 1)
        if metalLayer.drawableSize != minSize || metalLayer.contents != nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.contents = nil
            metalLayer.drawableSize = minSize
            CATransaction.commit()
        }
        frameData.shrinkToBaseline()
        previewRenderer.setPurgeable(empty: true)
    }

    private func syncDrawable() {
        let bs = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let target = CGSize(width: max(1, (bounds.width * bs).rounded()), height: max(1, (bounds.height * bs).rounded()))
        guard metalLayer.contentsScale != bs || metalLayer.drawableSize != target || metalLayer.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        metalLayer.contentsScale = bs
        metalLayer.drawableSize = target
        CATransaction.commit()
    }

    private func onTick(_ link: CADisplayLink) {
        let dt = lastTimestamp == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, link.timestamp - lastTimestamp))
        lastTimestamp = link.timestamp
        renderStep(dt: dt)
    }

    private func renderStep(dt: Double) {
        autoreleasepool {
            let res = sequencer.step(dt: dt, heading: -32.0 * CatMath.deg)
            lastPose = res.pose
            lastRings = res.hitRings
            if res.changed {
                onClipChanged?(sequencer.currentClip, sequencer.chineseName, sequencer.triggerDescription)
            }
            let sec = sequencer.remainingSeconds
            if sec != lastCountdownSec {
                lastCountdownSec = sec
                onCountdownChanged?(sec)
            }
            renderNow()
        }
    }

    private func renderNow() {
        autoreleasepool {
            guard bounds.width > 4, bounds.height > 4 else { return }
            syncDrawable()
            let room = coat.spec.roomScale
            let halfH: Float = 86.0 * max(1.0, room * 0.92)
            let aspect = Float(bounds.width / max(1.0, bounds.height))
            solver.solve(
                pose: lastPose,
                coat: coat.config,
                renderScale: 1.25 / max(1.0, room * 0.92),
                highDetail: false,
                gridRes: CatRenderer.liveGridRes,
                viewScale: V4(halfH * aspect, halfH, 0, -36),
                hitRings: lastRings,
                out: frameData
            )
            previewRenderer.draw(frameData, in: metalLayer, renderGate: renderGate)
        }
    }
}
