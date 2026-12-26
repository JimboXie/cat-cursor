import AppKit
import Metal
import ServiceManagement

/// 纯 AppKit 卡片式设置面板（macOS 极简圆角分组风格，遮挡自动 0Hz 停帧，关闭即销毁释放显存）
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    var onToggleEnabled: ((Bool) -> Void)?
    var onCoatChanged: (() -> Void)?
    var onScaleChanged: (() -> Void)?
    var onCursorHideChanged: (() -> Void)?
    var onPauseFullscreenChanged: (() -> Void)?
    var onThemeChanged: ((AppTheme) -> Void)?

    private let preferences: Preferences
    private let soundEngine: SoundEngine
    private let renderer: CatRenderer

    private weak var rootSurfaceView: DynamicSurfaceView?
    private var tabButtons: [HeaderTabButton] = []
    private var tabViews: [NSView] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var currentTab = 0

    // 通用 tab 控件
    private var enabledSwitch: NSSwitch?
    private var loginItemSwitch: NSSwitch?
    private var loginItemSubtitle: NSTextField?
    private var themeControl: ThemeSegmentedControl?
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

    // 关于 tab 控件
    private weak var aboutIconView: NSImageView?

    init(
        preferences: Preferences = .shared,
        soundEngine: SoundEngine = .shared,
        renderer: CatRenderer = .shared
    ) {
        self.preferences = preferences
        self.soundEngine = soundEngine
        self.renderer = renderer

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
        removeWindowObservers()
        previewView?.stop()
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
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for obs in windowObservers {
            nc.removeObserver(obs)
        }
        windowObservers.removeAll()
    }

    /// 仅当位于「外观」Tab 且窗口可见未被其他应用完全遮挡时才运行 60Hz 预览，否则立刻 0Hz 停帧释放显存
    private func updatePreviewPlaybackState() {
        guard let pv = previewView else { return }
        let canPlay: Bool
        if let win = window {
            canPlay = (currentTab == 1) && win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
        } else {
            canPlay = false
        }
        if canPlay {
            pv.coat = preferences.coat
            pv.start()
        } else {
            pv.stop()
        }
    }

    func windowWillClose(_ notification: Notification) {
        removeWindowObservers()
        previewView?.stop()
        soundEngine.stopPreview()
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

    private func selectTab(_ index: Int) {
        guard index >= 0 && index < tabViews.count else { return }
        currentTab = index
        for (i, b) in tabButtons.enumerated() { b.setSelected(i == index) }
        for (i, v) in tabViews.enumerated() { v.isHidden = (i != index) }
        updatePreviewPlaybackState()
        if index != 2 && playingPreviewKind != nil {
            soundEngine.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
        }
    }

    // MARK: - 通用 Tab

    private func buildGeneralTab() -> NSView {
        let stack = SettingsUI.makePageStack()

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("启动与快捷操作"))
        let enSw = SettingsUI.makeSwitch(preferences.enabled, target: self, action: #selector(onEnabledSwitch(_:)))
        enabledSwitch = enSw

        let loginAvailable = (SMAppService.mainApp.status == .enabled)
        let loginSw = SettingsUI.makeSwitch(loginAvailable, target: self, action: #selector(onLoginItemSwitch(_:)))
        loginItemSwitch = loginSw
        let loginRow = SettingsUI.makeRow(title: "开机自启动", subtitle: "登录 macOS 后自动在菜单栏运行", right: loginSw)
        loginItemSubtitle = loginRow.subtitleLabel

        let keyBadge = SettingsUI.makeShortcutBadge("⌃⌥⌘C")
        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "启用猫咪", subtitle: "暂停时隐藏猫咪并恢复原生光标", right: enSw).view,
            loginRow.view,
            SettingsUI.makeRow(title: "全局快捷键", subtitle: "随时快速暂停或启用猫咪", right: keyBadge).view,
        ]))

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("界面外观"))
        let tc = ThemeSegmentedControl(initial: preferences.theme)
        tc.onChange = { [weak self] theme in
            self?.applyTheme(theme)
        }
        themeControl = tc
        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "主题", subtitle: "跟随系统自动切换，或手动固定浅色 / 暗黑模式", right: tc).view,
        ]))

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("桌面交互"))
        let hideSw = SettingsUI.makeSwitch(preferences.hideNativeCursor && SystemPointer.isAvailable, target: self, action: #selector(onHideCursorSwitch(_:)))
        hideSw.isEnabled = SystemPointer.isAvailable
        hideCursorSwitch = hideSw
        let hideSub = SystemPointer.isAvailable ? "遇输入/链接/缩放等语义光标时自动回显" : "当前系统私有光标接口不可用"
        let typingSw = SettingsUI.makeSwitch(preferences.hideTyping, target: self, action: #selector(onHideTypingSwitch(_:)))
        let fsSw = SettingsUI.makeSwitch(preferences.pauseInFullscreen, target: self, action: #selector(onPauseFullscreenSwitch(_:)))
        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "隐藏原生鼠标箭头", subtitle: hideSub, right: hideSw).view,
            SettingsUI.makeRow(title: "打字时自动隐藏", subtitle: "检测键盘敲击计数，绝不读取按键内容", right: typingSw).view,
            SettingsUI.makeRow(title: "全屏应用时自动暂停", subtitle: "看全屏视频或游戏时彻底停帧（0 Hz）", right: fsSw).view,
        ]))

        return makeScrollContainer(stack)
    }

    // MARK: - 外观 Tab

    private func buildAppearanceTab() -> NSView {
        let stack = SettingsUI.makePageStack()

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("实时动作展示"))

        let showcaseCard = DynamicSurfaceView()
        showcaseCard.translatesAutoresizingMaskIntoConstraints = false
        showcaseCard.fillColor = SettingsTheme.cardColor
        showcaseCard.borderColor = SettingsTheme.cardBorderColor
        showcaseCard.borderWidth = 1
        showcaseCard.cornerRadius = 14
        showcaseCard.clipsContent = true

        let stage = DynamicSurfaceView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.fillColor = SettingsTheme.stageBgColor

        let pv = CatPreviewMetalView(frame: NSRect(x: 0, y: 0, width: 452, height: 192), initialCoat: preferences.coat)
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

        let stageLine = SettingsUI.makeHairline()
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

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("全部动作（点击立即切换，每个固定演示 30s）"))
        let gridCard = DynamicSurfaceView()
        gridCard.translatesAutoresizingMaskIntoConstraints = false
        gridCard.fillColor = SettingsTheme.cardColor
        gridCard.borderColor = SettingsTheme.cardBorderColor
        gridCard.borderWidth = 0.75
        gridCard.cornerRadius = 12
        gridCard.clipsContent = true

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

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("外观选择"))
        let bCard = CoatChoiceCard(coat: .black, subtitle: "金黄眼瞳 · 音调 1.06x")
        let oCard = CoatChoiceCard(coat: .orange, subtitle: "橘色虎斑 · 音调 0.88x")
        bCard.onSelect = { [weak self] c in self?.applyCoat(c) }
        oCard.onSelect = { [weak self] c in self?.applyCoat(c) }
        bCard.setSelected(preferences.coat == .black)
        oCard.setSelected(preferences.coat == .orange)
        blackCard = bCard
        orangeCard = oCard

        let coatRow = NSStackView(views: [bCard, oCard])
        coatRow.orientation = .horizontal
        coatRow.distribution = .fillEqually
        coatRow.spacing = 12
        coatRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(coatRow)

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("尺寸缩放"))
        let pct = Int((preferences.scale * 100).rounded())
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
            SettingsUI.makeTick("50%"),
            SettingsUI.makeTick("100%"),
            SettingsUI.makeTick("150%"),
        ])
        ticks.orientation = .horizontal
        ticks.distribution = .equalSpacing

        let sliderBox = NSStackView(views: [slider, ticks])
        sliderBox.orientation = .vertical
        sliderBox.spacing = 4
        sliderBox.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalTo: sliderBox.widthAnchor).isActive = true
        ticks.widthAnchor.constraint(equalTo: sliderBox.widthAnchor).isActive = true

        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "缩放大小", subtitle: "支持拖动滑块或悬停滚轮微调（50% ~ 150%）", right: rightTop).view,
            SettingsUI.wrapPadding(sliderBox, inset: NSEdgeInsets(top: 10, left: 14, bottom: 12, right: 14)),
        ]))

        return makeScrollContainer(stack)
    }

    private func refreshActionPillSelection(active: ClipId) {
        let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            for (clip, btn) in actionPillButtons {
                let selected = (clip == active)
                if selected {
                    btn.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
                    btn.attributedTitle = NSAttributedString(
                        string: PreviewActionSequencer.chineseName(for: clip),
                        attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 11.8, weight: .semibold)]
                    )
                } else {
                    btn.layer?.backgroundColor = SettingsTheme.pillNormalBgColor.cgColor
                    btn.attributedTitle = NSAttributedString(
                        string: PreviewActionSequencer.chineseName(for: clip),
                        attributes: [.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 11.8, weight: .medium)]
                    )
                }
            }
        }
    }

    private func handleAppearanceDidChange() {
        for (i, b) in tabButtons.enumerated() { b.setSelected(i == currentTab) }
        blackCard?.setSelected(preferences.coat == .black)
        orangeCard?.setSelected(preferences.coat == .orange)
        themeControl?.refreshAppearance()
        if let active = previewView?.sequencer.currentClip {
            refreshActionPillSelection(active: active)
        }
    }

    func applyTheme(_ theme: AppTheme) {
        preferences.theme = theme
        themeControl?.setSelectedTheme(theme)
        window?.appearance = theme.nsAppearance
        onThemeChanged?(theme)
        rootSurfaceView?.needsDisplay = true
        rootSurfaceView?.updateLayer()
        handleAppearanceDidChange()
    }

    /// 供自检校验根动态表面在当前外观下的实际背景 CGColor
    var rootBackgroundColorForTest: CGColor? {
        rootSurfaceView?.updateLayer()
        return rootSurfaceView?.layer?.backgroundColor
    }

    @objc private func onActionPillClicked(_ sender: NSButton) {
        let all = ClipId.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        previewView?.selectClip(all[sender.tag])
    }

    // MARK: - 音效 Tab

    private func buildSoundTab() -> NSView {
        let stack = SettingsUI.makePageStack()

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("音量控制"))
        let sSw = SettingsUI.makeSwitch(preferences.soundEnabled, target: self, action: #selector(onSoundSwitch(_:)))
        soundSwitch = sSw

        let volPct = Int((preferences.volume * 100).rounded())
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

        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "启用音效", subtitle: "采用 22.05kHz 单声道懒加载，空闲 10s 自动释放内存并 0Hz 挂起", right: sSw).view,
            SettingsUI.makeRow(title: "播放音量", subtitle: "支持悬停滚轮微调（0% ~ 100%）", right: volRight).view,
        ]))

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("触发场景与试听（跟随当前猫外观音调）"))
        let soundRows: [NSView] = [
            SettingsUI.makeRow(title: "大声喵叫 (meow1~4)", subtitle: "调节系统音量时随机播放（4 段变化）", right: makePreviewBtn("试听", kind: .meowLoud)).view,
            SettingsUI.makeRow(title: "轻声咪叫 (mew1~2)", subtitle: "开启音效等轻提醒时随机播放", right: makePreviewBtn("试听", kind: .meowSoft)).view,
            SettingsUI.makeRow(title: "拍爪声 (pat / pats)", subtitle: "左/右键单爪拍击，中键双爪齐拍", right: makeBtnPair([("单爪", .pat), ("双爪", .pats)])).view,
            SettingsUI.makeRow(title: "开心打呼噜 (purr 循环)", subtitle: "轻柔往复晃动鼠标转圈撒娇时循环播放", right: makePreviewBtn("试听", kind: .purr)).view,
            SettingsUI.makeRow(title: "翻滚滚动声 (roll 循环)", subtitle: "滑动鼠标滚轮或触控板翻滚时循环播放", right: makePreviewBtn("试听", kind: .roll)).view,
            SettingsUI.makeRow(title: "打盹呼噜 (sleep 循环)", subtitle: "静止超 2.2s 入睡后的前 14 秒轻柔播放", right: makePreviewBtn("试听", kind: .sleep)).view,
            SettingsUI.makeRow(title: "拖拽 / 落地 / 晕倒", subtitle: "长按左键拖拽 (rub)、松开 (drop)、剧烈摇晃 (fall)", right: makeBtnPair([("伸展", .rub), ("落地", .drop), ("晕倒", .fall)])).view,
        ]
        stack.addArrangedSubview(SettingsUI.makeCard(rows: soundRows))

        return makeScrollContainer(stack)
    }

    // MARK: - 关于 Tab

    private func buildAboutTab() -> NSView {
        let stack = SettingsUI.makePageStack()
        stack.alignment = .centerX
        stack.spacing = 14

        let iconImgView = NSImageView()
        iconImgView.translatesAutoresizingMaskIntoConstraints = false
        iconImgView.widthAnchor.constraint(equalToConstant: 88).isActive = true
        iconImgView.heightAnchor.constraint(equalToConstant: 88).isActive = true
        aboutIconView = iconImgView
        if let cg = renderer.renderAvatarIcon(coat: preferences.coat, pixelSize: 176, highDetail: true, viewScale: V4(46, 46, 0, -48)) {
            iconImgView.image = NSImage(cgImage: cg, size: NSSize(width: 88, height: 88))
        }
        let nameLbl = NSTextField(labelWithString: "Cat Cursor")
        nameLbl.font = .systemFont(ofSize: 22, weight: .bold)
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.2"
        let verLbl = NSTextField(labelWithString: "版本 \(ver) · Universal (arm64 + x86_64)")
        verLbl.font = .systemFont(ofSize: 12.5)
        verLbl.textColor = .secondaryLabelColor

        let hero = NSStackView(views: [iconImgView, nameLbl, verLbl])
        hero.orientation = .vertical
        hero.alignment = .centerX
        hero.spacing = 6
        stack.addArrangedSubview(SettingsUI.wrapPadding(hero, inset: NSEdgeInsets(top: 22, left: 0, bottom: 8, right: 0)))

        let infoCard = SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "渲染架构", subtitle: "纯 Swift + AppKit + Metal GPU SDF（零 SwiftUI/WebKit）", right: NSView()).view,
            SettingsUI.makeRow(title: "隐私与权限", subtitle: "完全离线零网络请求，无需辅助功能或输入监控权限", right: NSView()).view,
            SettingsUI.makeRow(title: "全局快捷键", subtitle: "⌃⌥⌘C 快速暂停或启用猫咪", right: NSView()).view,
            SettingsUI.makeRow(title: "核心特性", subtitle: "多屏无缝切换、16 种动作、毛线球互动与 14 段动态音效", right: NSView()).view,
        ])
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return SettingsUI.wrapPage(stack)
    }

    // MARK: - 局部辅助

    private func makeScrollContainer(_ stack: NSStackView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let doc = SettingsUI.wrapPage(stack)
        scroll.documentView = doc
        doc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        return scroll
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
        preferences.hideNativeCursor = (sender.state == .on)
        onCursorHideChanged?()
    }

    @objc private func onHideTypingSwitch(_ sender: NSSwitch) {
        preferences.hideTyping = (sender.state == .on)
    }

    @objc private func onPauseFullscreenSwitch(_ sender: NSSwitch) {
        preferences.pauseInFullscreen = (sender.state == .on)
        onPauseFullscreenChanged?()
    }

    private func applyCoat(_ coat: CoatId) {
        preferences.coat = coat
        blackCard?.setSelected(coat == .black)
        orangeCard?.setSelected(coat == .orange)
        previewView?.coat = coat
        if let iv = aboutIconView,
           let cg = renderer.renderAvatarIcon(coat: coat, pixelSize: 176, highDetail: true, viewScale: V4(46, 46, 0, -48)) {
            iv.image = NSImage(cgImage: cg, size: NSSize(width: 88, height: 88))
        }
        onCoatChanged?()
    }

    @objc private func onScaleSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        scaleValueLabel?.stringValue = "\(pct)%"
        preferences.scale = Float(pct) / 100.0
        onScaleChanged?()
    }

    @objc private func onResetScale() {
        scaleSlider?.doubleValue = 116
        scaleValueLabel?.stringValue = "116%"
        preferences.scale = 1.16
        onScaleChanged?()
    }

    @objc private func onSoundSwitch(_ sender: NSSwitch) {
        let enabled = (sender.state == .on)
        preferences.soundEnabled = enabled
        soundEngine.applyConfig(enabled: enabled, volume: preferences.volume)
        if enabled {
            soundEngine.playMeow(loud: 0.4, coat: preferences.coat)
        }
    }

    @objc private func onVolumeSlider(_ sender: NSSlider) {
        let pct = Int(sender.doubleValue.rounded())
        let vol = Float(pct) / 100.0
        volumeValueLabel?.stringValue = "\(pct)%"
        preferences.volume = vol
        soundEngine.applyConfig(enabled: preferences.soundEnabled, volume: vol)
    }

    @objc private func onPreviewButton(_ sender: NSButton) {
        let kind = Self.kind(for: sender.tag)
        let isLoop = (kind == .purr || kind == .roll || kind == .sleep)
        if isLoop && playingPreviewKind == kind {
            soundEngine.stopPreview()
            playingPreviewKind = nil
            refreshPreviewButtons()
            return
        }
        playingPreviewKind = kind
        refreshPreviewButtons()
        soundEngine.previewSound(kind, coat: preferences.coat) { [weak self] in
            guard let self, self.playingPreviewKind == kind else { return }
            self.playingPreviewKind = nil
            self.refreshPreviewButtons()
        }
    }
}
