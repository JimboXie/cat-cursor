import AppKit
import ServiceManagement

/// 纯 AppKit 卡片式设置面板（预览与关于头像按 Tab 懒创建、离页/遮挡/关窗销毁释放，滑块仅改内存并防抖落盘）
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let aboutAvatarSize: CGFloat = 88
    static let aboutAvatarPixelSize: Int = 176

    var onClose: (() -> Void)?
    var onToggleEnabled: ((Bool) -> Void)?
    var onCoatChanged: (() -> Void)?
    var onScaleChanged: (() -> Void)?
    var onCursorHideChanged: (() -> Void)?
    var onHideTypingChanged: (() -> Void)?
    var onPauseFullscreenChanged: (() -> Void)?
    var onSoundEnabledChanged: ((Bool) -> Void)?
    var onThemeChanged: ((AppTheme) -> Void)?
    var onElementFXChanged: (() -> Void)?

    let preferences: Preferences
    let soundEngine: SoundEngine

    private weak var rootSurfaceView: DynamicSurfaceView?
    private var tabButtons: [HeaderTabButton] = []
    private var tabViews: [NSView] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var currentTab = 0

    // 通用 tab 控件
    var enabledSwitch: NSSwitch?
    var loginItemSwitch: NSSwitch?
    var loginItemSubtitle: NSTextField?
    var idleActionSlider: ScrollableSlider?
    var idleActionValueLabel: NSTextField?
    var idleSleepSlider: ScrollableSlider?
    var idleSleepValueLabel: NSTextField?
    var idleSleepSubtitle: NSTextField?
    var idleSleepMinTickLabel: NSTextField?
    var idleSleepMidTickLabel: NSTextField?
    var themeControl: ThemeSegmentedControl?
    var typingAvoidanceControl: TypingAvoidanceSegmentedControl?
    var hideCursorSwitch: NSSwitch?

    // 外观 tab 控件（previewView 按 Tab 懒创建、离页即销毁）
    weak var previewStageView: DynamicSurfaceView?
    var previewView: CatPreviewMetalView?
    var previewBadgeLabel: NSTextField?
    var previewCountdownLabel: NSTextField?
    var previewTriggerLabel: NSTextField?
    var actionPillButtons: [ClipId: NSButton] = [:]
    var coatCards: [CoatId: CoatChoiceCard] = [:]
    var elementFXPicker: ElementFXThemePicker?
    var scaleSlider: ScrollableSlider?
    var scaleValueLabel: NSTextField?
    var selectedPreviewClip: ClipId = .purr360

    // 音效 tab 控件
    var soundSwitch: NSSwitch?
    var volumeSlider: ScrollableSlider?
    var volumeValueLabel: NSTextField?
    var previewButtons: [SoundPreviewKind: NSButton] = [:]
    var playingPreviewKind: SoundPreviewKind?
    var soundLoudTitleLabel: NSTextField?
    var soundSoftTitleLabel: NSTextField?
    var soundHappyTitleLabel: NSTextField?
    var soundSleepTitleLabel: NSTextField?
    var soundHeaderLabel: NSTextField?

    // 关于 tab 控件（离页释放位图）
    weak var aboutIconView: NSImageView?

    // 滑块防抖持久化任务
    private var scalePersistWork: DispatchWorkItem?
    private var volumePersistWork: DispatchWorkItem?
    private var idleTimerPersistWork: DispatchWorkItem?
    private var pendingScaleValue: Float?
    private var pendingVolumeValue: Float?
    private var pendingIdleActionValue: Double?
    private var pendingIdleSleepValue: Double?
    var lastAppliedScalePct: Int = -1
    var lastAppliedVolumePct: Int = -1
    var lastAppliedIdleActionSec: Int = -1
    var lastAppliedIdleSleepSec: Int = -1
    // 递增试听会话令牌，防止旧试听延迟回调误复位新按钮状态
    private var previewSessionToken: UInt64 = 0

    /// 供回归测试检查按 Tab 懒加载与关音效复位状态
    var isPreviewLoadedForTest: Bool { previewView != nil }
    var isAboutIconLoadedForTest: Bool { aboutIconView?.image != nil }
    var loadedCoatCardAvatarCountForTest: Int {
        coatCards.values.reduce(0) { $0 + ($1.hasLoadedAvatar ? 1 : 0) }
    }
    var playingPreviewKindForTest: SoundPreviewKind? { playingPreviewKind }
    var previewSessionTokenForTest: UInt64 { previewSessionToken }
    var windowObserverCountForTest: Int { windowObservers.count }
    var actionPillCountForTest: Int { actionPillButtons.count }
    var previewBadgeTextForTest: String? { previewBadgeLabel?.stringValue }
    func actionPillTitleForTest(_ clip: ClipId) -> String? { actionPillButtons[clip]?.attributedTitle.string }

    func beginPreviewSessionForTest(_ kind: SoundPreviewKind) -> UInt64 {
        previewSessionToken &+= 1
        playingPreviewKind = kind
        refreshPreviewButtons()
        return previewSessionToken
    }

    func completePreviewSessionForTest(token: UInt64, kind: SoundPreviewKind) {
        guard previewSessionToken == token, playingPreviewKind == kind else { return }
        playingPreviewKind = nil
        refreshPreviewButtons()
    }

    init(
        preferences: Preferences = .shared,
        soundEngine: SoundEngine = .shared
    ) {
        self.preferences = preferences
        self.soundEngine = soundEngine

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
        win.appearance = preferences.theme.nsAppearance
        win.center()
        super.init(window: win)
        win.delegate = self
        buildUI(in: win)
        registerWindowObservers(for: win)
        selectTab(0)
        handleAppearanceDidChange()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        flushPendingPreferences()
        removeWindowObservers()
        teardownPreviewView()
    }

    func flushPendingPreferences() {
        scalePersistWork?.cancel()
        scalePersistWork = nil
        if let s = pendingScaleValue {
            preferences.setScale(s, persist: true)
            pendingScaleValue = nil
        }
        volumePersistWork?.cancel()
        volumePersistWork = nil
        if let v = pendingVolumeValue {
            preferences.setVolume(v, persist: true)
            pendingVolumeValue = nil
        }
        idleTimerPersistWork?.cancel()
        idleTimerPersistWork = nil
        if let a = pendingIdleActionValue {
            preferences.setIdleActionDelay(a, persist: true)
            pendingIdleActionValue = nil
        }
        if let s = pendingIdleSleepValue {
            preferences.setIdleSleepDelay(s, persist: true)
            pendingIdleSleepValue = nil
        }
    }

    private func registerWindowObservers(for win: NSWindow) {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in names {
            let obs = nc.addObserver(forName: name, object: win, queue: .main) { [weak self] _ in
                self?.updatePreviewPlaybackState()
            }
            windowObservers.append(obs)
        }
        windowObservers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main) { [weak self] _ in
            self?.refreshLoginItemStatus()
        })
        windowObservers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshLoginItemStatus()
        })
    }

    func refreshIdleTimerUI() {
        let actionSec = Int(preferences.idleActionDelay.rounded())
        let sleepSec = Int(preferences.idleSleepDelay.rounded())
        let minSleepSec = actionSec + Int(Preferences.minSleepGapAfterAction)
        lastAppliedIdleActionSec = actionSec
        lastAppliedIdleSleepSec = sleepSec
        idleActionSlider?.doubleValue = Double(actionSec)
        idleActionValueLabel?.stringValue = "\(actionSec)s"
        idleSleepSlider?.minValue = Double(minSleepSec)
        idleSleepSlider?.maxValue = Preferences.maxIdleSleepDelay
        idleSleepSlider?.doubleValue = Double(sleepSec)
        idleSleepValueLabel?.stringValue = "\(sleepSec)s"
        idleSleepSubtitle?.stringValue = "最低 \(minSleepSec)s（不小于互动时长 + 10s），到点柔和收起玩具并入睡"
        idleSleepMinTickLabel?.stringValue = "\(minSleepSec)s"
        let midSec = (minSleepSec + Int(Preferences.maxIdleSleepDelay)) / 2
        idleSleepMidTickLabel?.stringValue = "\(midSec)s"
    }

    private func scheduleIdleTimerPersist() {
        idleTimerPersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let a = self.pendingIdleActionValue {
                self.preferences.setIdleActionDelay(a, persist: true)
                self.pendingIdleActionValue = nil
            }
            if let s = self.pendingIdleSleepValue {
                self.preferences.setIdleSleepDelay(s, persist: true)
                self.pendingIdleSleepValue = nil
            }
        }
        idleTimerPersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        loginItemSwitch?.state = (status == .enabled) ? .on : .off
        if status == .requiresApproval {
            loginItemSubtitle?.stringValue = "请在「系统设置 → 登录项」中允许 Cat Cursor"
            loginItemSubtitle?.textColor = .systemOrange
        } else {
            loginItemSubtitle?.stringValue = "登录 macOS 后自动在菜单栏运行"
            loginItemSubtitle?.textColor = .secondaryLabelColor
        }
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for obs in windowObservers {
            nc.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    private func ensurePreviewView() -> CatPreviewMetalView? {
        if let pv = previewView { return pv }
        guard let stage = previewStageView else { return nil }
        let pv = CatPreviewMetalView(frame: stage.bounds, initialCoat: preferences.coat, initialElementFX: preferences.elementFX)
        pv.translatesAutoresizingMaskIntoConstraints = false
        pv.sequencer.selectClip(selectedPreviewClip)
        pv.onClipChanged = { [weak self] clip, cn, trigger in
            guard let self else { return }
            self.selectedPreviewClip = clip
            if clip == .play {
                self.previewBadgeLabel?.stringValue = cn
            } else {
                self.previewBadgeLabel?.stringValue = "\(cn) · \(clip.englishName(for: self.preferences.coat.speciesId))"
            }
            self.previewTriggerLabel?.stringValue = trigger
            self.refreshActionPillSelection(active: clip)
        }
        pv.onCountdownChanged = { [weak self] sec in
            self?.previewCountdownLabel?.stringValue = "\(sec)s 后随机切换 · 点击画布切换"
        }
        stage.addSubview(pv, positioned: .below, relativeTo: stage.subviews.first)
        NSLayoutConstraint.activate([
            pv.topAnchor.constraint(equalTo: stage.topAnchor),
            pv.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pv.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            pv.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        previewView = pv
        return pv
    }

    private func teardownPreviewView() {
        guard let pv = previewView else { return }
        pv.stop()
        pv.removeFromSuperview()
        previewView = nil
    }

    private func updateCoatCardAvatarsState() {
        if currentTab == 1 {
            for card in coatCards.values { card.loadAvatarIfNeeded() }
        } else {
            for card in coatCards.values { card.releaseAvatar() }
        }
    }

    private func updateAboutIconState() {
        guard let iv = aboutIconView else { return }
        if currentTab == 3 {
            if iv.image == nil {
                iv.image = CatAvatarRenderer.loadBundledOrRender(
                    kind: "about",
                    coat: preferences.coat,
                    pixelSize: Self.aboutAvatarPixelSize,
                    pointSize: NSSize(width: Self.aboutAvatarSize, height: Self.aboutAvatarSize),
                    highDetail: true
                )
            }
        } else {
            iv.image = nil
        }
    }

    private func updatePreviewPlaybackState() {
        guard currentTab == 1 else {
            teardownPreviewView()
            return
        }
        let canPlay: Bool
        if let win = window {
            canPlay = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
        } else {
            canPlay = false
        }
        if canPlay, let pv = ensurePreviewView() {
            pv.coat = preferences.coat
            pv.start()
        } else {
            teardownPreviewView()
        }
    }

    func windowWillClose(_ notification: Notification) {
        flushPendingPreferences()
        removeWindowObservers()
        teardownPreviewView()
        for card in coatCards.values { card.releaseAvatar() }
        aboutIconView?.image = nil
        previewSessionToken &+= 1
        soundEngine.stopPreview()
        playingPreviewKind = nil
        onClose?()
    }

    func syncEnabledState(_ enabled: Bool) {
        enabledSwitch?.state = enabled ? .on : .off
    }

    // MARK: - 界面搭建

    private func buildUI(in win: NSWindow) {
        let root = DynamicSurfaceView(frame: NSRect(x: 0, y: 0, width: 500, height: 650))
        root.fillColor = SettingsTheme.bgColor
        root.onAppearanceChange = { [weak self] in
            self?.handleAppearanceDidChange()
        }
        rootSurfaceView = root
        win.contentView = root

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

        let divider = SettingsUI.makeHairline()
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

    func selectTab(_ index: Int) {
        guard index >= 0 && index < tabViews.count else { return }
        currentTab = index
        for (i, b) in tabButtons.enumerated() { b.setSelected(i == index) }
        for (i, v) in tabViews.enumerated() { v.isHidden = (i != index) }
        updatePreviewPlaybackState()
        updateCoatCardAvatarsState()
        updateAboutIconState()
        if index != 2 && playingPreviewKind != nil {
            previewSessionToken &+= 1
            soundEngine.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
        }
    }

    /// 供回归测试强制触发预览创建/销毁（无屏环境不依赖 occlusionState）
    func forceLoadPreviewForTest(_ load: Bool) {
        if load {
            currentTab = 1
            _ = ensurePreviewView()
        } else {
            currentTab = 0
            teardownPreviewView()
        }
    }

    func refreshActionPillSelection(active: ClipId) {
        let animal = preferences.coat.speciesId
        let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            for (clip, btn) in actionPillButtons {
                let selected = (clip == active)
                let title = PreviewActionSequencer.chineseName(for: clip, animal: animal)
                if selected {
                    btn.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    btn.attributedTitle = NSAttributedString(
                        string: title,
                        attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11.8, weight: .semibold)]
                    )
                } else {
                    btn.layer?.backgroundColor = SettingsTheme.pillNormalBgColor.cgColor
                    btn.attributedTitle = NSAttributedString(
                        string: title,
                        attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11.8, weight: .medium)]
                    )
                }
            }
        }
    }

    private func handleAppearanceDidChange() {
        for (i, b) in tabButtons.enumerated() { b.setSelected(i == currentTab) }
        for (c, card) in coatCards { card.setSelected(preferences.coat == c) }
        themeControl?.refreshAppearance()
        refreshActionPillSelection(active: selectedPreviewClip)
    }

    func refreshSpeciesLabels() {
        let animal = preferences.coat.speciesId
        refreshActionPillSelection(active: selectedPreviewClip)
        if selectedPreviewClip == .play {
            let badge = previewView?.sequencer.badgeTitle ?? "自主玩耍 · \(PlayToyKind.pounce.chineseName(for: animal))"
            previewBadgeLabel?.stringValue = badge
        } else {
            previewBadgeLabel?.stringValue = "\(PreviewActionSequencer.chineseName(for: selectedPreviewClip, animal: animal)) · \(selectedPreviewClip.englishName(for: animal))"
        }
        previewTriggerLabel?.stringValue = PreviewActionSequencer.triggerDescription(for: selectedPreviewClip, animal: animal)
        soundHeaderLabel?.stringValue = "触发场景与试听（当前：\(preferences.coat.chineseName)原声）"
        let labels = SoundEngine.speciesLabels(for: animal)
        soundLoudTitleLabel?.stringValue = labels.loud
        soundSoftTitleLabel?.stringValue = labels.soft
        soundHappyTitleLabel?.stringValue = labels.happy
        soundSleepTitleLabel?.stringValue = labels.sleep
    }

    func applyTheme(_ theme: AppTheme) {
        preferences.theme = theme
        themeControl?.setSelectedTheme(theme)
        onThemeChanged?(theme)
        window?.appearance = theme.nsAppearance
        rootSurfaceView?.needsDisplay = true
        handleAppearanceDidChange()
    }

    var rootBackgroundColorForTest: CGColor? {
        rootSurfaceView?.displayIfNeeded()
        return rootSurfaceView?.layer?.backgroundColor
    }

    // MARK: - 试听按钮工厂

    func makePreviewBtn(_ title: String, kind: SoundPreviewKind) -> NSButton {
        let btn = NSButton(title: title, target: self, action: #selector(onPreviewButton(_:)))
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.tag = Self.tag(for: kind)
        previewButtons[kind] = btn
        return btn
    }

    func makeBtnPair(_ items: [(String, SoundPreviewKind)]) -> NSView {
        let st = NSStackView(views: items.map { makePreviewBtn($0.0, kind: $0.1) })
        st.orientation = .horizontal
        st.spacing = 4
        return st
    }

    private static let allKinds: [SoundPreviewKind] = [.meowLoud, .meowSoft, .pat, .pats, .purr, .roll, .sleep, .rub, .drop, .fall]
    private static func tag(for kind: SoundPreviewKind) -> Int { allKinds.firstIndex(of: kind) ?? 0 }
    private static func kind(for tag: Int) -> SoundPreviewKind { allKinds.indices.contains(tag) ? allKinds[tag] : .meowLoud }

    func refreshPreviewButtons() {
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
        case .rub: return "拖拽"
        case .drop: return "落地"
        case .fall: return "晕倒"
        default: return "试听"
        }
    }

    // MARK: - 交互回调

    @objc func onActionPillClicked(_ sender: NSButton) {
        let all = ClipId.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        let clip = all[sender.tag]
        selectedPreviewClip = clip
        if let pv = ensurePreviewView() {
            pv.selectClip(clip)
        } else {
            let animal = preferences.coat.speciesId
            if clip == .play {
                let toyName = PlayToyKind.pounce.chineseName(for: animal)
                previewBadgeLabel?.stringValue = "自主玩耍 · \(toyName)"
            } else {
                previewBadgeLabel?.stringValue = "\(PreviewActionSequencer.chineseName(for: clip, animal: animal)) · \(clip.englishName(for: animal))"
            }
            previewTriggerLabel?.stringValue = PreviewActionSequencer.triggerDescription(for: clip, animal: animal)
            refreshActionPillSelection(active: clip)
        }
    }

    @objc func onEnabledSwitch(_ sender: NSSwitch) {
        onToggleEnabled?(sender.state == .on)
    }

    @objc func onLoginItemSwitch(_ sender: NSSwitch) {
        let service = SMAppService.mainApp
        do {
            if sender.state == .on {
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                    refreshLoginItemStatus()
                    return
                }
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                    refreshLoginItemStatus()
                    return
                }
            } else {
                try service.unregister()
            }
            refreshLoginItemStatus()
        } catch {
            sender.state = (service.status == .enabled) ? .on : .off
            loginItemSubtitle?.stringValue = "需放入 /Applications 目录后才能注册开机启动"
            loginItemSubtitle?.textColor = .systemOrange
        }
    }

    @objc func onHideCursorSwitch(_ sender: NSSwitch) {
        preferences.hideNativeCursor = (sender.state == .on)
        onCursorHideChanged?()
    }

    func applyTypingAvoidance(_ mode: TypingAvoidanceMode) {
        preferences.typingAvoidance = mode
        typingAvoidanceControl?.setSelectedMode(mode)
        onHideTypingChanged?()
    }

    @objc func onIdleActionSlider(_ sender: NSSlider) {
        let sec = Int(sender.doubleValue.rounded())
        guard sec != lastAppliedIdleActionSec else { return }
        let updated = preferences.setIdleActionDelay(Double(sec), persist: false)
        pendingIdleActionValue = updated.actionDelay
        if updated.sleepBumped {
            pendingIdleSleepValue = updated.sleepDelay
        }
        refreshIdleTimerUI()
        scheduleIdleTimerPersist()
    }

    @objc func onIdleSleepSlider(_ sender: NSSlider) {
        let sec = Int(sender.doubleValue.rounded())
        guard sec != lastAppliedIdleSleepSec else { return }
        let clamped = preferences.setIdleSleepDelay(Double(sec), persist: false)
        pendingIdleSleepValue = clamped
        refreshIdleTimerUI()
        scheduleIdleTimerPersist()
    }

    @objc func onResetIdleTimers() {
        idleTimerPersistWork?.cancel()
        idleTimerPersistWork = nil
        pendingIdleActionValue = nil
        pendingIdleSleepValue = nil
        preferences.resetIdleTimers()
        refreshIdleTimerUI()
    }

    @objc func onPauseFullscreenSwitch(_ sender: NSSwitch) {
        preferences.pauseInFullscreen = (sender.state == .on)
        onPauseFullscreenChanged?()
    }

    func applyCoat(_ coat: CoatId) {
        preferences.coat = coat
        for (c, card) in coatCards { card.setSelected(c == coat) }
        previewView?.coat = coat
        refreshSpeciesLabels()
        if currentTab == 3, let iv = aboutIconView {
            iv.image = CatAvatarRenderer.loadBundledOrRender(
                kind: "about",
                coat: coat,
                pixelSize: Self.aboutAvatarPixelSize,
                pointSize: NSSize(width: Self.aboutAvatarSize, height: Self.aboutAvatarSize),
                highDetail: true
            )
        }
        onCoatChanged?()
    }

    func applyElementFX(_ theme: ElementFXTheme) {
        preferences.elementFX = theme
        elementFXPicker?.setSelectedTheme(theme)
        previewView?.elementFX = theme
        onElementFXChanged?()
    }

    @objc func onScaleSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        guard pct != lastAppliedScalePct else { return }
        lastAppliedScalePct = pct
        let scale = Float(pct) / 100.0
        scaleValueLabel?.stringValue = "\(pct)%"
        pendingScaleValue = scale
        preferences.setScale(scale, persist: false)
        onScaleChanged?()
        // 滑块拖动期间仅更新内存，停止 150ms 后统一落盘 UserDefaults
        scalePersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let val = self.pendingScaleValue else { return }
            self.preferences.setScale(val, persist: true)
            self.pendingScaleValue = nil
        }
        scalePersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc func onResetScale() {
        scalePersistWork?.cancel()
        scalePersistWork = nil
        pendingScaleValue = nil
        lastAppliedScalePct = 116
        scaleSlider?.doubleValue = 116
        scaleValueLabel?.stringValue = "116%"
        preferences.setScale(1.16, persist: true)
        onScaleChanged?()
    }

    @objc func onSoundSwitch(_ sender: NSSwitch) {
        let enabled = (sender.state == .on)
        preferences.soundEnabled = enabled
        soundEngine.applyConfig(enabled: enabled, volume: preferences.volume, idlePlaySoundEnabled: preferences.idlePlaySoundEnabled)
        if !enabled {
            previewSessionToken &+= 1
            soundEngine.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
        } else {
            soundEngine.playMeow(loud: 0.4, coat: preferences.coat)
        }
        onSoundEnabledChanged?(enabled)
    }

    @objc func onIdlePlaySoundSwitch(_ sender: NSSwitch) {
        let enabled = (sender.state == .on)
        preferences.idlePlaySoundEnabled = enabled
        soundEngine.applyConfig(enabled: preferences.soundEnabled, volume: preferences.volume, idlePlaySoundEnabled: enabled)
    }

    /// 供回归测试模拟触发音效开关
    func toggleSoundForTest(_ enabled: Bool) {
        soundSwitch?.state = enabled ? .on : .off
        if let sw = soundSwitch {
            onSoundSwitch(sw)
        }
    }

    func setPlayingPreviewForTest(_ kind: SoundPreviewKind?) {
        previewSessionToken &+= 1
        playingPreviewKind = kind
        refreshPreviewButtons()
    }

    @objc func onVolumeSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        guard pct != lastAppliedVolumePct else { return }
        lastAppliedVolumePct = pct
        let vol = Float(pct) / 100.0
        volumeValueLabel?.stringValue = "\(pct)%"
        preferences.setVolume(vol, persist: false)
        soundEngine.applyConfig(enabled: preferences.soundEnabled, volume: vol)
        pendingVolumeValue = vol
        volumePersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let val = self.pendingVolumeValue else { return }
            self.preferences.setVolume(val, persist: true)
            self.pendingVolumeValue = nil
        }
        volumePersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @objc func onPreviewButton(_ sender: NSButton) {
        let kind = Self.kind(for: sender.tag)
        let isLoop = (kind == .purr || kind == .roll || kind == .sleep)
        if isLoop && playingPreviewKind == kind {
            previewSessionToken &+= 1
            soundEngine.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
            return
        }
        previewSessionToken &+= 1
        let token = previewSessionToken
        playingPreviewKind = kind
        refreshPreviewButtons()
        soundEngine.previewSound(kind, coat: preferences.coat) { [weak self] in
            guard let self, self.previewSessionToken == token, self.playingPreviewKind == kind else { return }
            self.playingPreviewKind = nil
            self.refreshPreviewButtons()
        }
    }
}
