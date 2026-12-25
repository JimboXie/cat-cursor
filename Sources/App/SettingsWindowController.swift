import AppKit
import Metal
import QuartzCore
import ServiceManagement

/// 外观预览舞台的随机动作洗牌调度器（覆盖全部 16 个动作，每个固定演示 30s 且相邻不重复）
final class PreviewActionSequencer {
    static let fixedDemoDuration: Float = 30.0

    private(set) var currentClip: ClipId = .idle
    private(set) var clipTime: Float = 0
    private(set) var elapsedInClip: Float = 0
    private(set) var targetDuration: Float = PreviewActionSequencer.fixedDemoDuration
    private var bag: [ClipId] = []
    private var lastPose: CatPose = CatClips.idle(0)
    private var blendFromPose: CatPose?
    private var blendTimer: Float = 0
    private let blendDuration: Float = 0.18

    var remainingSeconds: Int {
        max(0, Int(ceil(targetDuration - elapsedInClip)))
    }

    var chineseName: String {
        Self.chineseName(for: currentClip)
    }

    var triggerDescription: String {
        Self.triggerDescription(for: currentClip)
    }

    static func chineseName(for clip: ClipId) -> String {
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

    static func triggerDescription(for clip: ClipId) -> String {
        switch clip {
        case .idle: return "鼠标停下片刻未进入端坐时，站立呼吸、轻摆尾巴并偶尔眨眼"
        case .walk: return "缓慢或常规速度移动鼠标时，四足交替跟步行走"
        case .run: return "快速甩动鼠标或眩晕起身后远距追回时，四腿疾驰奔跑"
        case .sit: return "鼠标静止超过 1.0 秒时，自动端坐下来休息"
        case .loading: return "启动其他应用且系统处于加载忙碌状态时触发"
        case .lieDown: return "端坐静止超过 2.2 秒时，自动蜷缩趴下准备入睡"
        case .sleep: return "趴下后进入闭眼沉睡，飘起 Z z 并在前 14 秒轻打呼噜"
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
        blendFromPose = lastPose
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
        blendFromPose = lastPose
        blendTimer = 0
        currentClip = next
        clipTime = 0
        elapsedInClip = 0
        targetDuration = Self.fixedDemoDuration
        return next
    }

    func step(dt rawDt: Double, heading: Float) -> (pose: CatPose, hitRings: [HitRingEffect], changed: Bool) {
        let dt = Float(min(0.05, max(0.001, rawDt)))
        let info = CatClips.info[currentClip]!
        elapsedInClip += dt

        var changed = false
        if elapsedInClip >= targetDuration {
            advanceToNext()
            changed = true
        }

        let activeInfo = CatClips.info[currentClip]!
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
        _ = info

        var pose = CatClips.sample(currentClip, t: sampleT, heading: heading)
        if let from = blendFromPose {
            blendTimer += dt
            let u = CatMath.smoothstep(0, blendDuration, blendTimer)
            pose = CatPose.lerp(from, pose, u)
            if blendTimer >= blendDuration { blendFromPose = nil }
        }
        if currentClip != .purr360 && currentClip != .spinFall {
            pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + heading)
        } else {
            pose.root.yaw = CatMath.wrapAngle(pose.root.yaw - 18.0 * CatMath.deg)
        }
        lastPose = pose

        var rings: [HitRingEffect] = []
        if (currentClip == .pawLeft || currentClip == .pawRight || currentClip == .pawBoth), sampleT >= CatClips.pawHit, sampleT <= 0.85 {
            let p = CatMath.clamp((sampleT - CatClips.pawHit) / 0.45, 0, 1)
            let xOff: Float = currentClip == .pawLeft ? -16 : (currentClip == .pawRight ? 16 : 0)
            rings.append(HitRingEffect(localPos: V2(xOff, 18), progress: p, radiusScale: 0.9))
        }
        return (pose, rings, changed)
    }
}

/// 支持鼠标拖动与滚轮/触控板微调的滑块
private final class ScrollableSlider: NSSlider {
    var scrollStep: Double = 2.0

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled else {
            super.scrollWheel(with: event)
            return
        }
        let raw = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard abs(raw) > 0.01 else { return }
        let delta: Double
        if event.hasPreciseScrollingDeltas {
            delta = Double(raw) * 0.35
        } else {
            delta = raw > 0 ? scrollStep : -scrollStep
        }
        let next = min(maxValue, max(minValue, doubleValue + delta))
        if abs(next - doubleValue) > 0.001 {
            doubleValue = next
            if let action, let target {
                NSApp.sendAction(action, to: target, from: self)
            }
        }
    }
}

/// 复用 CatRenderer.shared 的 60Hz Metal 实时预览画布（支持点击立即随机切换下一个动作）
private final class CatPreviewMetalView: NSView {
    let metalLayer = CAMetalLayer()
    let sequencer = PreviewActionSequencer(initialClip: .purr360)

    var coat: CoatId = Preferences.shared.coat {
        didSet { renderNow() }
    }
    var onClipChanged: ((ClipId, String, String) -> Void)?
    var onCountdownChanged: ((Int) -> Void)?

    private let solver = SkeletonSolver()
    private let frameData = SolvedCatFrame()
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var lastCountdownSec: Int = -1
    private var lastPose: CatPose = CatClips.idle(0)
    private var lastRings: [HitRingEffect] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.displaySyncEnabled = false
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { metalLayer }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawable()
    }

    override func layout() {
        super.layout()
        syncDrawable()
    }

    override func mouseDown(with event: NSEvent) {
        let clip = sequencer.advanceToNext()
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(clip, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        renderStep(dt: 0.016)
    }

    func selectClip(_ clip: ClipId) {
        let next = sequencer.selectClip(clip)
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(next, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        renderStep(dt: 0.016)
    }

    func start() {
        guard displayLink == nil else { return }
        syncDrawable()
        lastTimestamp = 0
        lastCountdownSec = sequencer.remainingSeconds
        onClipChanged?(sequencer.currentClip, sequencer.chineseName, sequencer.triggerDescription)
        onCountdownChanged?(lastCountdownSec)
        renderStep(dt: 0.016)
        let dl = self.displayLink(target: self, selector: #selector(onTick(_:)))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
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

    @objc private func onTick(_ link: CADisplayLink) {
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
            let halfH: Float = 86.0
            let aspect = Float(bounds.width / max(1.0, bounds.height))
            solver.solve(
                pose: lastPose,
                coat: coat.config,
                renderScale: 1.25,
                highDetail: false,
                gridRes: CatRenderer.liveGridRes,
                viewScale: V4(halfH * aspect, halfH, 0, -36),
                hitRings: lastRings,
                out: frameData
            )
            CatRenderer.shared.draw(frameData, in: metalLayer)
        }
    }
}

/// 可点击的外观选择卡片（黑猫 / 橘猫）
private final class CoatChoiceCard: NSView {
    let coat: CoatId
    var onSelect: ((CoatId) -> Void)?
    private let checkView = NSImageView()
    private var isSelected = false

    init(coat: CoatId, subtitle: String) {
        self.coat = coat
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12

        let swatch = NSView()
        swatch.translatesAutoresizingMaskIntoConstraints = false
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 15
        swatch.layer?.borderWidth = 2.0
        if coat == .black {
            swatch.layer?.backgroundColor = NSColor(srgbRed: 0.06, green: 0.06, blue: 0.06, alpha: 1).cgColor
            swatch.layer?.borderColor = NSColor(srgbRed: 0xEA/255, green: 0xB7/255, blue: 0x3C/255, alpha: 1).cgColor
        } else {
            swatch.layer?.backgroundColor = NSColor(srgbRed: 0xEE/255, green: 0x8E/255, blue: 0x35/255, alpha: 1).cgColor
            swatch.layer?.borderColor = NSColor(srgbRed: 0xB4/255, green: 0x52/255, blue: 0x0F/255, alpha: 1).cgColor
        }

        let titleLabel = NSTextField(labelWithString: coat == .black ? "黑猫" : "橘猫")
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleLabel, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        checkView.translatesAutoresizingMaskIntoConstraints = false
        checkView.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        checkView.contentTintColor = .controlAccentColor

        addSubview(swatch)
        addSubview(textStack)
        addSubview(checkView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 58),
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 30),
            swatch.heightAnchor.constraint(equalToConstant: 30),
            textStack.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            checkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.widthAnchor.constraint(equalToConstant: 18),
            checkView.heightAnchor.constraint(equalToConstant: 18),
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onSelect?(coat)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(isSelected)
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        checkView.isHidden = !selected
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderWidth = selected ? 2.0 : 1.0
        if selected {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.16 : 0.08).cgColor
        } else {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)).cgColor
        }
    }
}

/// 顶部图标 + 文字 Tab 按钮（1:1 呼应参考图顶部导航栏）
private final class HeaderTabButton: NSView {
    let tabIndex: Int
    var onClick: ((Int) -> Void)?
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    init(index: Int, title: String, symbol: String) {
        self.tabIndex = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 78),
            heightAnchor.constraint(equalToConstant: 52),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 3),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onClick?(tabIndex)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(selected)
    }

    func setSelected(_ active: Bool) {
        selected = active
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if active {
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor(srgbRed: 0.945, green: 0.948, blue: 0.956, alpha: 1)).cgColor
            iconView.contentTintColor = .systemBlue
            label.textColor = .systemBlue
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconView.contentTintColor = .secondaryLabelColor
            label.textColor = .secondaryLabelColor
        }
    }
}

/// 纯 AppKit 卡片式设置面板（参考 macOS 极简圆角分组风格，关闭即销毁释放内存）
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onToggleEnabled: ((Bool) -> Void)?
    var onCoatChanged: (() -> Void)?
    var onScaleChanged: (() -> Void)?
    var onCursorHideChanged: (() -> Void)?
    var onPauseFullscreenChanged: (() -> Void)?

    private let bgColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
            : NSColor.white
    }
    private let cardColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor(srgbRed: 0.962, green: 0.962, blue: 0.968, alpha: 1)
    }
    private let stageBgColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.155, green: 0.155, blue: 0.148, alpha: 1)
            : NSColor(srgbRed: 0.935, green: 0.935, blue: 0.924, alpha: 1)
    }

    private var tabButtons: [HeaderTabButton] = []
    private var tabViews: [NSView] = []
    private var currentTab = 0

    // 通用 tab 控件
    private var enabledSwitch: NSSwitch?
    private var loginItemSwitch: NSSwitch?
    private var loginItemSubtitle: NSTextField?
    private var hideCursorSwitch: NSSwitch?

    // 外观 tab 控件
    private var previewView: CatPreviewMetalView?
    private var previewBadgeLabel: NSTextField?
    private var previewCountdownLabel: NSTextField?
    private var previewTriggerLabel: NSTextField?
    private var actionPillButtons: [ClipId: NSButton] = [:]
    private var blackCard: CoatChoiceCard?
    private var orangeCard: CoatChoiceCard?
    private var scaleSlider: ScrollableSlider?
    private var scaleValueLabel: NSTextField?

    // 音效 tab 控件
    private var soundSwitch: NSSwitch?
    private var volumeSlider: ScrollableSlider?
    private var volumeValueLabel: NSTextField?
    private var previewButtons: [SoundPreviewKind: NSButton] = [:]
    private var playingPreviewKind: SoundPreviewKind?

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 650),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Cat Cursor 设置"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.center()
        super.init(window: win)
        win.delegate = self
        buildUI(in: win)
        selectTab(0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        previewView?.stop()
        SoundEngine.shared.stopPreview()
        onClose?()
    }

    func syncEnabledState(_ enabled: Bool) {
        enabledSwitch?.state = enabled ? .on : .off
    }

    // MARK: - 界面搭建

    private func buildUI(in win: NSWindow) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 650))
        root.wantsLayer = true
        root.layer?.backgroundColor = bgColor.cgColor
        win.contentView = root

        // 顶部 Tab 导航栏（留出左上关闭红点空间）
        let tabs: [(String, String)] = [
            ("通用", "gearshape"),
            ("外观", "pawprint"),
            ("音效", "speaker.wave.2"),
            ("关于", "info.circle"),
        ]
        let tabStack = NSStackView()
        tabStack.orientation = .horizontal
        tabStack.distribution = .equalSpacing
        tabStack.spacing = 12
        tabStack.translatesAutoresizingMaskIntoConstraints = false
        for (idx, t) in tabs.enumerated() {
            let btn = HeaderTabButton(index: idx, title: t.0, symbol: t.1)
            btn.onClick = { [weak self] i in self?.selectTab(i) }
            tabButtons.append(btn)
            tabStack.addArrangedSubview(btn)
        }
        root.addSubview(tabStack)

        let divider = makeHairline()
        root.addSubview(divider)

        let body = NSView()
        body.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(body)

        NSLayoutConstraint.activate([
            tabStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            tabStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            divider.topAnchor.constraint(equalTo: tabStack.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),
            body.topAnchor.constraint(equalTo: divider.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let pages = [buildGeneralTab(), buildAppearanceTab(), buildSoundTab(), buildAboutTab()]
        for p in pages {
            p.translatesAutoresizingMaskIntoConstraints = false
            p.isHidden = true
            body.addSubview(p)
            NSLayoutConstraint.activate([
                p.topAnchor.constraint(equalTo: body.topAnchor),
                p.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                p.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                p.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            ])
            tabViews.append(p)
        }
    }

    private func selectTab(_ index: Int) {
        guard index >= 0 && index < tabViews.count else { return }
        currentTab = index
        for (i, b) in tabButtons.enumerated() { b.setSelected(i == index) }
        for (i, v) in tabViews.enumerated() { v.isHidden = (i != index) }
        if index == 1 {
            previewView?.coat = Preferences.shared.coat
            previewView?.start()
        } else {
            previewView?.stop()
        }
        if index != 2 && playingPreviewKind != nil {
            SoundEngine.shared.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
        }
    }

    // MARK: - 通用 Tab

    private func buildGeneralTab() -> NSView {
        let prefs = Preferences.shared
        let stack = makePageStack()

        stack.addArrangedSubview(makeSectionHeader("启动与快捷操作"))
        let enSw = makeSwitch(prefs.enabled, action: #selector(onEnabledSwitch(_:)))
        enabledSwitch = enSw

        let loginAvailable = (SMAppService.mainApp.status == .enabled)
        let loginSw = makeSwitch(loginAvailable, action: #selector(onLoginItemSwitch(_:)))
        loginItemSwitch = loginSw
        let loginRow = makeRow(title: "开机自启动", subtitle: "登录 macOS 后自动在菜单栏运行", right: loginSw)
        loginItemSubtitle = loginRow.subtitleLabel

        let keyBadge = makeShortcutBadge("⌃⌥⌘C")
        stack.addArrangedSubview(makeCard(rows: [
            makeRow(title: "启用猫咪", subtitle: "暂停时隐藏猫咪并恢复原生光标", right: enSw).view,
            loginRow.view,
            makeRow(title: "全局快捷键", subtitle: "随时快速暂停或启用猫咪", right: keyBadge).view,
        ]))

        stack.addArrangedSubview(makeSectionHeader("桌面交互"))
        let hideSw = makeSwitch(prefs.hideNativeCursor && SystemPointer.isAvailable, action: #selector(onHideCursorSwitch(_:)))
        hideSw.isEnabled = SystemPointer.isAvailable
        hideCursorSwitch = hideSw
        let hideSub = SystemPointer.isAvailable ? "遇输入/链接/缩放等语义光标时自动回显" : "当前系统私有光标接口不可用"
        let typingSw = makeSwitch(prefs.hideTyping, action: #selector(onHideTypingSwitch(_:)))
        let fsSw = makeSwitch(prefs.pauseInFullscreen, action: #selector(onPauseFullscreenSwitch(_:)))
        stack.addArrangedSubview(makeCard(rows: [
            makeRow(title: "隐藏原生鼠标箭头", subtitle: hideSub, right: hideSw).view,
            makeRow(title: "打字时自动隐藏", subtitle: "检测键盘敲击计数，绝不读取按键内容", right: typingSw).view,
            makeRow(title: "全屏应用时自动暂停", subtitle: "看全屏视频或游戏时彻底停帧（0 Hz）", right: fsSw).view,
        ]))

        return wrapPage(stack)
    }

    // MARK: - 外观 Tab（实时 30s 展示 + 触发说明 + 16 动作点击切换 + 外观选择 + 50%~150% 滑轮/滑块缩放）

    private func buildAppearanceTab() -> NSView {
        let prefs = Preferences.shared
        let stack = makePageStack()

        stack.addArrangedSubview(makeSectionHeader("实时动作展示"))

        // 展示卡片：上方 Metal 舞台 + 下方「触发条件说明」条
        let showcaseCard = NSView()
        showcaseCard.translatesAutoresizingMaskIntoConstraints = false
        showcaseCard.wantsLayer = true
        showcaseCard.layer?.cornerRadius = 14
        showcaseCard.layer?.masksToBounds = true
        showcaseCard.layer?.backgroundColor = cardColor.cgColor
        showcaseCard.layer?.borderWidth = 1
        showcaseCard.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.22).cgColor

        let stage = NSView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.wantsLayer = true
        stage.layer?.backgroundColor = stageBgColor.cgColor

        let pv = CatPreviewMetalView(frame: NSRect(x: 0, y: 0, width: 452, height: 192))
        pv.translatesAutoresizingMaskIntoConstraints = false
        pv.onClipChanged = { [weak self] clip, cn, trigger in
            self?.previewBadgeLabel?.stringValue = "\(cn) · \(clip.displayName)"
            self?.previewTriggerLabel?.stringValue = trigger
            self?.refreshActionPillSelection(active: clip)
        }
        pv.onCountdownChanged = { [weak self] sec in
            self?.previewCountdownLabel?.stringValue = "\(sec)s 后随机切换 · 点击画布切换"
        }
        previewView = pv

        let badge = NSView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 10
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        let badgeTxt = NSTextField(labelWithString: "打呼噜转圈 · Purr and turn")
        badgeTxt.font = .systemFont(ofSize: 11.5, weight: .medium)
        badgeTxt.textColor = .white
        badgeTxt.translatesAutoresizingMaskIntoConstraints = false
        previewBadgeLabel = badgeTxt
        badge.addSubview(badgeTxt)

        let countdownTxt = NSTextField(labelWithString: "30s 后随机切换 · 点击画布切换")
        countdownTxt.font = .monospacedDigitSystemFont(ofSize: 10.8, weight: .regular)
        countdownTxt.textColor = .secondaryLabelColor
        countdownTxt.translatesAutoresizingMaskIntoConstraints = false
        previewCountdownLabel = countdownTxt

        stage.addSubview(pv)
        stage.addSubview(badge)
        stage.addSubview(countdownTxt)

        let stageLine = makeHairline()
        let triggerTag = NSTextField(labelWithString: "触发条件：")
        triggerTag.font = .systemFont(ofSize: 11.5, weight: .semibold)
        triggerTag.textColor = .labelColor
        triggerTag.setContentHuggingPriority(.required, for: .horizontal)
        triggerTag.setContentCompressionResistancePriority(.required, for: .horizontal)
        triggerTag.translatesAutoresizingMaskIntoConstraints = false

        let triggerLbl = NSTextField(wrappingLabelWithString: PreviewActionSequencer.triggerDescription(for: .purr360))
        triggerLbl.font = .systemFont(ofSize: 11.5)
        triggerLbl.textColor = .secondaryLabelColor
        triggerLbl.translatesAutoresizingMaskIntoConstraints = false
        previewTriggerLabel = triggerLbl

        let triggerBar = NSView()
        triggerBar.translatesAutoresizingMaskIntoConstraints = false
        triggerBar.addSubview(triggerTag)
        triggerBar.addSubview(triggerLbl)

        showcaseCard.addSubview(stage)
        showcaseCard.addSubview(stageLine)
        showcaseCard.addSubview(triggerBar)

        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: showcaseCard.topAnchor),
            stage.leadingAnchor.constraint(equalTo: showcaseCard.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: showcaseCard.trailingAnchor),
            stage.heightAnchor.constraint(equalToConstant: 192),
            pv.topAnchor.constraint(equalTo: stage.topAnchor),
            pv.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pv.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            pv.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            badge.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 12),
            badge.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -10),
            badgeTxt.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 9),
            badgeTxt.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -9),
            badgeTxt.topAnchor.constraint(equalTo: badge.topAnchor, constant: 3),
            badgeTxt.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -3),
            countdownTxt.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -12),
            countdownTxt.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -13),

            stageLine.topAnchor.constraint(equalTo: stage.bottomAnchor),
            stageLine.leadingAnchor.constraint(equalTo: showcaseCard.leadingAnchor),
            stageLine.trailingAnchor.constraint(equalTo: showcaseCard.trailingAnchor),
            stageLine.heightAnchor.constraint(equalToConstant: 1),

            triggerBar.topAnchor.constraint(equalTo: stageLine.bottomAnchor),
            triggerBar.leadingAnchor.constraint(equalTo: showcaseCard.leadingAnchor),
            triggerBar.trailingAnchor.constraint(equalTo: showcaseCard.trailingAnchor),
            triggerBar.bottomAnchor.constraint(equalTo: showcaseCard.bottomAnchor),
            triggerTag.leadingAnchor.constraint(equalTo: triggerBar.leadingAnchor, constant: 14),
            triggerTag.topAnchor.constraint(equalTo: triggerBar.topAnchor, constant: 9),
            triggerLbl.leadingAnchor.constraint(equalTo: triggerTag.trailingAnchor, constant: 2),
            triggerLbl.trailingAnchor.constraint(equalTo: triggerBar.trailingAnchor, constant: -14),
            triggerLbl.topAnchor.constraint(equalTo: triggerBar.topAnchor, constant: 9),
            triggerLbl.bottomAnchor.constraint(equalTo: triggerBar.bottomAnchor, constant: -9),
        ])
        stack.addArrangedSubview(showcaseCard)

        // 全部 16 个动作 4x4 点击切换按钮矩阵
        stack.addArrangedSubview(makeSectionHeader("全部动作（点击立即切换，每个固定演示 30s）"))
        let gridCard = NSView()
        gridCard.translatesAutoresizingMaskIntoConstraints = false
        gridCard.wantsLayer = true
        gridCard.layer?.cornerRadius = 12
        gridCard.layer?.backgroundColor = cardColor.cgColor

        let gridRowsStack = NSStackView()
        gridRowsStack.orientation = .vertical
        gridRowsStack.spacing = 6
        gridRowsStack.translatesAutoresizingMaskIntoConstraints = false

        let allClips = ClipId.allCases
        actionPillButtons.removeAll()
        for rowIdx in 0..<4 {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 6
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            for colIdx in 0..<4 {
                let idx = rowIdx * 4 + colIdx
                guard idx < allClips.count else { continue }
                let clip = allClips[idx]
                let btn = NSButton(title: PreviewActionSequencer.chineseName(for: clip), target: self, action: #selector(onActionPillClicked(_:)))
                btn.isBordered = false
                btn.wantsLayer = true
                btn.layer?.cornerRadius = 7
                btn.font = .systemFont(ofSize: 11.8, weight: .medium)
                btn.tag = idx
                btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
                actionPillButtons[clip] = btn
                rowStack.addArrangedSubview(btn)
            }
            gridRowsStack.addArrangedSubview(rowStack)
            rowStack.widthAnchor.constraint(equalTo: gridRowsStack.widthAnchor).isActive = true
        }
        gridCard.addSubview(gridRowsStack)
        NSLayoutConstraint.activate([
            gridRowsStack.topAnchor.constraint(equalTo: gridCard.topAnchor, constant: 10),
            gridRowsStack.leadingAnchor.constraint(equalTo: gridCard.leadingAnchor, constant: 10),
            gridRowsStack.trailingAnchor.constraint(equalTo: gridCard.trailingAnchor, constant: -10),
            gridRowsStack.bottomAnchor.constraint(equalTo: gridCard.bottomAnchor, constant: -10),
        ])
        refreshActionPillSelection(active: pv.sequencer.currentClip)
        stack.addArrangedSubview(gridCard)

        stack.addArrangedSubview(makeSectionHeader("外观选择"))
        let bCard = CoatChoiceCard(coat: .black, subtitle: "金黄眼瞳 · 音调 1.06x")
        let oCard = CoatChoiceCard(coat: .orange, subtitle: "橘色虎斑 · 音调 0.88x")
        bCard.onSelect = { [weak self] c in self?.applyCoat(c) }
        oCard.onSelect = { [weak self] c in self?.applyCoat(c) }
        bCard.setSelected(prefs.coat == .black)
        oCard.setSelected(prefs.coat == .orange)
        blackCard = bCard
        orangeCard = oCard

        let coatRow = NSStackView(views: [bCard, oCard])
        coatRow.orientation = .horizontal
        coatRow.distribution = .fillEqually
        coatRow.spacing = 12
        coatRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(coatRow)

        stack.addArrangedSubview(makeSectionHeader("尺寸缩放"))
        let pct = Int((prefs.scale * 100).rounded())
        let valLbl = NSTextField(labelWithString: "\(pct)%")
        valLbl.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        valLbl.textColor = .labelColor
        valLbl.alignment = .right
        valLbl.widthAnchor.constraint(equalToConstant: 46).isActive = true
        scaleValueLabel = valLbl

        let resetBtn = NSButton(title: "重置", target: self, action: #selector(onResetScale))
        resetBtn.bezelStyle = .rounded
        resetBtn.controlSize = .small

        let rightTop = NSStackView(views: [valLbl, resetBtn])
        rightTop.orientation = .horizontal
        rightTop.spacing = 8

        let slider = ScrollableSlider(value: Double(pct), minValue: 50, maxValue: 150, target: self, action: #selector(onScaleSlider(_:)))
        slider.isContinuous = true
        slider.scrollStep = 2.0
        slider.translatesAutoresizingMaskIntoConstraints = false
        scaleSlider = slider

        let ticks = NSStackView(views: [
            makeTick("50%"),
            makeTick("100%"),
            makeTick("150%"),
        ])
        ticks.orientation = .horizontal
        ticks.distribution = .equalSpacing

        let sliderBox = NSStackView(views: [slider, ticks])
        sliderBox.orientation = .vertical
        sliderBox.spacing = 4
        sliderBox.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalTo: sliderBox.widthAnchor).isActive = true
        ticks.widthAnchor.constraint(equalTo: sliderBox.widthAnchor).isActive = true

        stack.addArrangedSubview(makeCard(rows: [
            makeRow(title: "缩放大小", subtitle: "支持拖动滑块或悬停滚轮微调（50% ~ 150%）", right: rightTop).view,
            wrapPadding(sliderBox, inset: NSEdgeInsets(top: 10, left: 14, bottom: 12, right: 14)),
        ]))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = wrapPage(stack)
        scroll.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        return scroll
    }

    private func refreshActionPillSelection(active: ClipId) {
        let isDark = (window?.effectiveAppearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for (clip, btn) in actionPillButtons {
            let selected = (clip == active)
            if selected {
                btn.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                btn.attributedTitle = NSAttributedString(
                    string: PreviewActionSequencer.chineseName(for: clip),
                    attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11.8, weight: .semibold)]
                )
            } else {
                btn.layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.05)).cgColor
                btn.attributedTitle = NSAttributedString(
                    string: PreviewActionSequencer.chineseName(for: clip),
                    attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11.8, weight: .medium)]
                )
            }
        }
    }

    @objc private func onActionPillClicked(_ sender: NSButton) {
        let all = ClipId.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        let clip = all[sender.tag]
        previewView?.selectClip(clip)
    }

    // MARK: - 音效 Tab（说明全部触发场景 + 实时试听）

    private func buildSoundTab() -> NSView {
        let prefs = Preferences.shared
        let stack = makePageStack()

        stack.addArrangedSubview(makeSectionHeader("音量控制"))
        let sSw = makeSwitch(prefs.soundEnabled, action: #selector(onSoundSwitch(_:)))
        soundSwitch = sSw

        let volPct = Int((prefs.volume * 100).rounded())
        let volLbl = NSTextField(labelWithString: "\(volPct)%")
        volLbl.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        volLbl.widthAnchor.constraint(equalToConstant: 44).isActive = true
        volLbl.alignment = .right
        volumeValueLabel = volLbl

        let volSlider = ScrollableSlider(value: Double(volPct), minValue: 0, maxValue: 100, target: self, action: #selector(onVolumeSlider(_:)))
        volSlider.isContinuous = true
        volSlider.scrollStep = 5.0
        volSlider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        volumeSlider = volSlider

        let volRight = NSStackView(views: [volSlider, volLbl])
        volRight.orientation = .horizontal
        volRight.spacing = 8

        stack.addArrangedSubview(makeCard(rows: [
            makeRow(title: "启用音效", subtitle: "采用 22.05kHz 单声道懒加载，空闲 10s 自动释放内存", right: sSw).view,
            makeRow(title: "播放音量", subtitle: "支持悬停滚轮微调（0% ~ 100%）", right: volRight).view,
        ]))

        stack.addArrangedSubview(makeSectionHeader("触发场景与试听（跟随当前猫外观音调）"))
        let soundRows: [NSView] = [
            makeRow(title: "大声喵叫 (meow1~4)", subtitle: "调节系统音量时随机播放（4 段变化）", right: makePreviewBtn("试听", kind: .meowLoud)).view,
            makeRow(title: "轻声咪叫 (mew1~2)", subtitle: "开启音效等轻提醒时随机播放", right: makePreviewBtn("试听", kind: .meowSoft)).view,
            makeRow(title: "拍爪声 (pat / pats)", subtitle: "左/右键单爪拍击，中键双爪齐拍", right: makeBtnPair([("单爪", .pat), ("双爪", .pats)])).view,
            makeRow(title: "开心打呼噜 (purr 循环)", subtitle: "轻柔往复晃动鼠标转圈撒娇时循环播放", right: makePreviewBtn("试听", kind: .purr)).view,
            makeRow(title: "翻滚滚动声 (roll 循环)", subtitle: "滑动鼠标滚轮或触控板翻滚时循环播放", right: makePreviewBtn("试听", kind: .roll)).view,
            makeRow(title: "打盹呼噜 (sleep 循环)", subtitle: "静止超 2.2s 入睡后的前 14 秒轻柔播放", right: makePreviewBtn("试听", kind: .sleep)).view,
            makeRow(title: "拖拽 / 落地 / 晕倒", subtitle: "长按左键拖拽 (rub)、松开 (drop)、剧烈摇晃 (fall)", right: makeBtnPair([("伸展", .rub), ("落地", .drop), ("晕倒", .fall)])).view,
        ]
        stack.addArrangedSubview(makeCard(rows: soundRows))

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = wrapPage(stack)
        scroll.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        return scroll
    }

    // MARK: - 关于 Tab

    private func buildAboutTab() -> NSView {
        let stack = makePageStack()
        stack.alignment = .centerX
        stack.spacing = 14

        let iconImgView = NSImageView()
        iconImgView.translatesAutoresizingMaskIntoConstraints = false
        iconImgView.widthAnchor.constraint(equalToConstant: 88).isActive = true
        iconImgView.heightAnchor.constraint(equalToConstant: 88).isActive = true
        autoreleasepool {
            let s = SkeletonSolver()
            let f = SolvedCatFrame()
            s.solve(pose: CatClips.sit(0), coat: Preferences.shared.coat.config, renderScale: 1.0, highDetail: true, gridRes: CatRenderer.liveGridRes, viewScale: V4(46, 46, 0, -48), out: f)
            if let cg = CatRenderer.shared.renderToCGImage(f, pixelSize: 176, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
                iconImgView.image = NSImage(cgImage: cg, size: NSSize(width: 88, height: 88))
            }
        }
        let nameLbl = NSTextField(labelWithString: "Cat Cursor")
        nameLbl.font = .systemFont(ofSize: 22, weight: .bold)
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let verLbl = NSTextField(labelWithString: "版本 \(ver) · Universal (arm64 + x86_64)")
        verLbl.font = .systemFont(ofSize: 12.5)
        verLbl.textColor = .secondaryLabelColor

        let hero = NSStackView(views: [iconImgView, nameLbl, verLbl])
        hero.orientation = .vertical
        hero.alignment = .centerX
        hero.spacing = 6
        stack.addArrangedSubview(wrapPadding(hero, inset: NSEdgeInsets(top: 22, left: 0, bottom: 8, right: 0)))

        let infoCard = makeCard(rows: [
            makeRow(title: "渲染架构", subtitle: "纯 Swift + AppKit + Metal 2-Pass GPU SDF（零 SwiftUI/WebKit）", right: NSView()).view,
            makeRow(title: "隐私与权限", subtitle: "完全离线零网络请求，无需辅助功能或输入监控权限", right: NSView()).view,
            makeRow(title: "全局快捷键", subtitle: "⌃⌥⌘C 快速暂停或启用猫咪", right: NSView()).view,
            makeRow(title: "视觉与音频基准", subtitle: "cat-cursor-xi.vercel.app（参考 brocketdesign/cat-cursor）", right: NSView()).view,
        ])
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return wrapPage(stack)
    }

    // MARK: - 控件工厂

    private func makePageStack() -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 10
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func wrapPage(_ stack: NSStackView) -> NSView {
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -18),
        ])
        for v in stack.arrangedSubviews where !(v is NSTextField) && stack.alignment != .centerX {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return container
    }

    private func makeSectionHeader(_ text: String) -> NSView {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12.5, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return wrapPadding(l, inset: NSEdgeInsets(top: 6, left: 6, bottom: 0, right: 0))
    }

    private func makeCard(rows: [NSView]) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.backgroundColor = cardColor.cgColor

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.spacing = 0
        inner.translatesAutoresizingMaskIntoConstraints = false
        for (i, r) in rows.enumerated() {
            inner.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            if i < rows.count - 1 {
                let lineWrap = NSView()
                lineWrap.translatesAutoresizingMaskIntoConstraints = false
                let line = makeHairline()
                lineWrap.addSubview(line)
                NSLayoutConstraint.activate([
                    lineWrap.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: lineWrap.leadingAnchor, constant: 14),
                    line.trailingAnchor.constraint(equalTo: lineWrap.trailingAnchor, constant: -14),
                    line.centerYAnchor.constraint(equalTo: lineWrap.centerYAnchor),
                    line.heightAnchor.constraint(equalToConstant: 0.75),
                ])
                inner.addArrangedSubview(lineWrap)
                lineWrap.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }
        }
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        return card
    }

    private func makeRow(title: String, subtitle: String?, right: NSView) -> (view: NSView, subtitleLabel: NSTextField?) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        tLbl.textColor = .labelColor

        let textStack = NSStackView(views: [tLbl])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        var subLbl: NSTextField?
        if let subtitle, !subtitle.isEmpty {
            let s = NSTextField(wrappingLabelWithString: subtitle)
            s.font = .systemFont(ofSize: 11.2)
            s.textColor = .secondaryLabelColor
            textStack.addArrangedSubview(s)
            subLbl = s
        }

        right.translatesAutoresizingMaskIntoConstraints = false
        right.setContentHuggingPriority(.required, for: .horizontal)
        right.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textStack)
        row.addSubview(right)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            textStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            right.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: subtitle == nil ? 44 : 52),
        ])
        return (row, subLbl)
    }

    private func makeSwitch(_ on: Bool, action: Selector) -> NSSwitch {
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.controlSize = .small
        sw.target = self
        sw.action = action
        return sw
    }

    private func makeShortcutBadge(_ text: String) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 7
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        box.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedSystemFont(ofSize: 12.5, weight: .medium)
        l.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            l.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
        ])
        return box
    }

    private func makePreviewBtn(_ title: String, kind: SoundPreviewKind) -> NSButton {
        let btn = NSButton(title: title, target: self, action: #selector(onPreviewButton(_:)))
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.tag = Self.tag(for: kind)
        previewButtons[kind] = btn
        return btn
    }

    private func makeBtnPair(_ items: [(String, SoundPreviewKind)]) -> NSView {
        let st = NSStackView(views: items.map { makePreviewBtn($0.0, kind: $0.1) })
        st.orientation = .horizontal
        st.spacing = 4
        return st
    }

    private func makeHairline() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
        return v
    }

    private func makeTick(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        l.textColor = .tertiaryLabelColor
        return l
    }

    private func wrapPadding(_ child: NSView, inset: NSEdgeInsets) -> NSView {
        let w = NSView()
        w.translatesAutoresizingMaskIntoConstraints = false
        child.translatesAutoresizingMaskIntoConstraints = false
        w.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: w.topAnchor, constant: inset.top),
            child.leadingAnchor.constraint(equalTo: w.leadingAnchor, constant: inset.left),
            child.trailingAnchor.constraint(equalTo: w.trailingAnchor, constant: -inset.right),
            child.bottomAnchor.constraint(equalTo: w.bottomAnchor, constant: -inset.bottom),
        ])
        return w
    }

    private static let allKinds: [SoundPreviewKind] = [.meowLoud, .meowSoft, .pat, .pats, .purr, .roll, .sleep, .rub, .drop, .fall]
    private static func tag(for kind: SoundPreviewKind) -> Int { allKinds.firstIndex(of: kind) ?? 0 }
    private static func kind(for tag: Int) -> SoundPreviewKind { allKinds.indices.contains(tag) ? allKinds[tag] : .meowLoud }

    private func refreshPreviewButtons() {
        for (kind, btn) in previewButtons {
            let isLoop = (kind == .purr || kind == .roll || kind == .sleep)
            if playingPreviewKind == kind && isLoop {
                btn.title = "停止"
                btn.contentTintColor = .systemBlue
            } else {
                btn.title = Self.defaultTitle(for: kind)
                btn.contentTintColor = nil
            }
        }
    }

    private static func defaultTitle(for kind: SoundPreviewKind) -> String {
        switch kind {
        case .pat: return "单爪"
        case .pats: return "双爪"
        case .rub: return "伸展"
        case .drop: return "落地"
        case .fall: return "晕倒"
        default: return "试听"
        }
    }

    // MARK: - 交互回调

    @objc private func onEnabledSwitch(_ sender: NSSwitch) {
        onToggleEnabled?(sender.state == .on)
    }

    @objc private func onLoginItemSwitch(_ sender: NSSwitch) {
        do {
            if sender.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemSubtitle?.stringValue = "登录 macOS 后自动在菜单栏运行"
            loginItemSubtitle?.textColor = .secondaryLabelColor
        } catch {
            sender.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            loginItemSubtitle?.stringValue = "需放入 /Applications 目录后才能注册开机启动"
            loginItemSubtitle?.textColor = .systemOrange
        }
    }

    @objc private func onHideCursorSwitch(_ sender: NSSwitch) {
        Preferences.shared.hideNativeCursor = (sender.state == .on)
        onCursorHideChanged?()
    }

    @objc private func onHideTypingSwitch(_ sender: NSSwitch) {
        Preferences.shared.hideTyping = (sender.state == .on)
    }

    @objc private func onPauseFullscreenSwitch(_ sender: NSSwitch) {
        Preferences.shared.pauseInFullscreen = (sender.state == .on)
        onPauseFullscreenChanged?()
    }

    private func applyCoat(_ coat: CoatId) {
        Preferences.shared.coat = coat
        blackCard?.setSelected(coat == .black)
        orangeCard?.setSelected(coat == .orange)
        previewView?.coat = coat
        onCoatChanged?()
    }

    @objc private func onScaleSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        scaleValueLabel?.stringValue = "\(pct)%"
        Preferences.shared.scale = Float(pct) / 100.0
        onScaleChanged?()
    }

    @objc private func onResetScale() {
        scaleSlider?.doubleValue = 116
        scaleValueLabel?.stringValue = "116%"
        Preferences.shared.scale = 1.16
        onScaleChanged?()
    }

    @objc private func onSoundSwitch(_ sender: NSSwitch) {
        Preferences.shared.soundEnabled = (sender.state == .on)
        SoundEngine.shared.updateVolume()
        if Preferences.shared.soundEnabled {
            SoundEngine.shared.playMeow(loud: 0.4, coat: Preferences.shared.coat)
        }
    }

    @objc private func onVolumeSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        volumeValueLabel?.stringValue = "\(pct)%"
        Preferences.shared.volume = Float(pct) / 100.0
        SoundEngine.shared.updateVolume()
    }

    @objc private func onPreviewButton(_ sender: NSButton) {
        let kind = Self.kind(for: sender.tag)
        let isLoop = (kind == .purr || kind == .roll || kind == .sleep)
        if isLoop && playingPreviewKind == kind {
            SoundEngine.shared.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
            return
        }
        playingPreviewKind = kind
        refreshPreviewButtons()
        SoundEngine.shared.previewSound(kind, coat: Preferences.shared.coat) { [weak self] in
            guard let self, self.playingPreviewKind == kind else { return }
            self.playingPreviewKind = nil
            self.refreshPreviewButtons()
        }
    }
}
