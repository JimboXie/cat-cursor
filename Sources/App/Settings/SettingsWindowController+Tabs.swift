import AppKit
import ServiceManagement

/// 设置面板各 Tab 页面构建扩展（拆分视图构造，保持主控制器高内聚简洁）
extension SettingsWindowController {
    func buildGeneralTab() -> NSView {
        let stack = SettingsUI.makePageStack()

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("启动与快捷操作"))
        let enSw = SettingsUI.makeSwitch(preferences.enabled, target: self, action: #selector(onEnabledSwitch(_:)))
        enabledSwitch = enSw

        let loginSw = SettingsUI.makeSwitch(false, target: self, action: #selector(onLoginItemSwitch(_:)))
        loginItemSwitch = loginSw
        let loginRow = SettingsUI.makeRow(title: "开机自启动", subtitle: "登录 macOS 后自动在菜单栏运行", right: loginSw)
        loginItemSubtitle = loginRow.subtitleLabel
        refreshLoginItemStatus()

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
        let typingCtrl = TypingAvoidanceSegmentedControl(initial: preferences.typingAvoidance)
        typingCtrl.onChange = { [weak self] mode in
            self?.applyTypingAvoidance(mode)
        }
        typingAvoidanceControl = typingCtrl

        let fsSw = SettingsUI.makeSwitch(preferences.pauseInFullscreen, target: self, action: #selector(onPauseFullscreenSwitch(_:)))
        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "隐藏原生鼠标箭头", subtitle: hideSub, right: hideSw).view,
            SettingsUI.makeRow(title: "打字时避让", subtitle: "打字时原地平滑淡至 45% 半透明并放行原生光标，动鼠标平滑恢复；绝不读取按键内容", right: typingCtrl).view,
            SettingsUI.makeRow(title: "全屏应用时自动暂停", subtitle: "看全屏视频或游戏时彻底停帧（0 Hz）", right: fsSw).view,
        ]))

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("挂机与作息"))
        let actionSec = Int(preferences.idleActionDelay.rounded())
        let sleepSec = Int(preferences.idleSleepDelay.rounded())
        let minSleepSec = actionSec + Int(Preferences.minSleepGapAfterAction)
        lastAppliedIdleActionSec = actionSec
        lastAppliedIdleSleepSec = sleepSec

        let actionValLbl = NSTextField(labelWithString: "\(actionSec)s")
        actionValLbl.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        actionValLbl.alignment = .right
        actionValLbl.widthAnchor.constraint(equalToConstant: 36).isActive = true
        idleActionValueLabel = actionValLbl

        let resetIdleBtn = NSButton(title: "重置", target: self, action: #selector(onResetIdleTimers))
        resetIdleBtn.bezelStyle = .rounded
        resetIdleBtn.controlSize = .small
        let actionRight = NSStackView(views: [actionValLbl, resetIdleBtn])
        actionRight.orientation = .horizontal
        actionRight.spacing = 8

        let actionSlider = ScrollableSlider(value: Double(actionSec), minValue: Preferences.minIdleActionDelay, maxValue: Preferences.maxIdleActionDelay, target: self, action: #selector(onIdleActionSlider(_:)))
        actionSlider.isContinuous = true
        actionSlider.scrollStep = 1.0
        actionSlider.translatesAutoresizingMaskIntoConstraints = false
        idleActionSlider = actionSlider

        let actionTicks = NSStackView(views: [
            SettingsUI.makeTick("2s"),
            SettingsUI.makeTick("6s"),
            SettingsUI.makeTick("10s"),
        ])
        actionTicks.orientation = .horizontal
        actionTicks.distribution = .equalSpacing

        let actionSliderBox = NSStackView(views: [actionSlider, actionTicks])
        actionSliderBox.orientation = .vertical
        actionSliderBox.spacing = 4
        actionSliderBox.translatesAutoresizingMaskIntoConstraints = false
        actionSlider.widthAnchor.constraint(equalTo: actionSliderBox.widthAnchor).isActive = true
        actionTicks.widthAnchor.constraint(equalTo: actionSliderBox.widthAnchor).isActive = true

        let sleepValLbl = NSTextField(labelWithString: "\(sleepSec)s")
        sleepValLbl.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        sleepValLbl.alignment = .right
        sleepValLbl.widthAnchor.constraint(equalToConstant: 36).isActive = true
        idleSleepValueLabel = sleepValLbl

        let sleepRow = SettingsUI.makeRow(
            title: "静置入睡时长",
            subtitle: "最低 \(minSleepSec)s（不小于互动时长 + 10s），到点柔和收起玩具并入睡",
            right: sleepValLbl
        )
        idleSleepSubtitle = sleepRow.subtitleLabel

        let sleepSlider = ScrollableSlider(value: Double(sleepSec), minValue: Double(minSleepSec), maxValue: Preferences.maxIdleSleepDelay, target: self, action: #selector(onIdleSleepSlider(_:)))
        sleepSlider.isContinuous = true
        sleepSlider.scrollStep = 1.0
        sleepSlider.translatesAutoresizingMaskIntoConstraints = false
        idleSleepSlider = sleepSlider

        let sleepMinTick = SettingsUI.makeTick("\(minSleepSec)s")
        let sleepMidTick = SettingsUI.makeTick("\((minSleepSec + Int(Preferences.maxIdleSleepDelay)) / 2)s")
        idleSleepMinTickLabel = sleepMinTick
        idleSleepMidTickLabel = sleepMidTick
        let sleepTicks = NSStackView(views: [sleepMinTick, sleepMidTick, SettingsUI.makeTick("60s")])
        sleepTicks.orientation = .horizontal
        sleepTicks.distribution = .equalSpacing

        let sleepSliderBox = NSStackView(views: [sleepSlider, sleepTicks])
        sleepSliderBox.orientation = .vertical
        sleepSliderBox.spacing = 4
        sleepSliderBox.translatesAutoresizingMaskIntoConstraints = false
        sleepSlider.widthAnchor.constraint(equalTo: sleepSliderBox.widthAnchor).isActive = true
        sleepTicks.widthAnchor.constraint(equalTo: sleepSliderBox.widthAnchor).isActive = true

        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.makeRow(title: "静置互动时长", subtitle: "静止多久后先伸懒腰再玩玩具（2s ~ 10s）", right: actionRight).view,
            SettingsUI.wrapPadding(actionSliderBox, inset: NSEdgeInsets(top: 8, left: 14, bottom: 10, right: 14)),
            sleepRow.view,
            SettingsUI.wrapPadding(sleepSliderBox, inset: NSEdgeInsets(top: 8, left: 14, bottom: 12, right: 14)),
        ]))

        return makeScrollContainer(stack)
    }

    func buildAppearanceTab() -> NSView {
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
        previewStageView = stage

        let badge = NSView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 10
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        let initAnimal = preferences.coat.speciesId
        let badgeTxt = NSTextField(labelWithString: "\(PreviewActionSequencer.chineseName(for: selectedPreviewClip, animal: initAnimal)) · \(selectedPreviewClip.englishName(for: initAnimal))")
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

        stage.addSubview(badge)
        stage.addSubview(countdownTxt)

        let stageLine = SettingsUI.makeHairline()
        let triggerTag = NSTextField(labelWithString: "触发条件：")
        triggerTag.font = .systemFont(ofSize: 11.5, weight: .semibold)
        triggerTag.textColor = .labelColor
        triggerTag.setContentHuggingPriority(.required, for: .horizontal)
        triggerTag.setContentCompressionResistancePriority(.required, for: .horizontal)
        triggerTag.translatesAutoresizingMaskIntoConstraints = false

        let triggerLbl = NSTextField(wrappingLabelWithString: PreviewActionSequencer.triggerDescription(for: selectedPreviewClip, animal: initAnimal))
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
        let rowCount = (allClips.count + 3) / 4
        actionPillButtons.removeAll()
        for rowIdx in 0..<rowCount {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 6
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            for colIdx in 0..<4 {
                let idx = rowIdx * 4 + colIdx
                if idx < allClips.count {
                    let clip = allClips[idx]
                    let btn = NSButton(title: PreviewActionSequencer.chineseName(for: clip, animal: preferences.coat.speciesId), target: self, action: #selector(onActionPillClicked(_:)))
                    btn.isBordered = false
                    btn.wantsLayer = true
                    btn.layer?.cornerRadius = 7
                    btn.font = .systemFont(ofSize: 11.8, weight: .medium)
                    btn.tag = idx
                    btn.heightAnchor.constraint(equalToConstant: 28).isActive = true
                    actionPillButtons[clip] = btn
                    rowStack.addArrangedSubview(btn)
                } else {
                    let spacer = NSView()
                    spacer.heightAnchor.constraint(equalToConstant: 28).isActive = true
                    rowStack.addArrangedSubview(spacer)
                }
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
        refreshActionPillSelection(active: selectedPreviewClip)
        stack.addArrangedSubview(gridCard)

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("外观选择（8 款原版萌宠，切换同步声音与专属动作）"))
        coatCards.removeAll()
        let allCoats = CoatId.allCases
        let coatGrid = NSStackView()
        coatGrid.orientation = .vertical
        coatGrid.spacing = 10
        coatGrid.translatesAutoresizingMaskIntoConstraints = false
        for rowIdx in 0..<2 {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = 10
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            for colIdx in 0..<4 {
                let idx = rowIdx * 4 + colIdx
                guard idx < allCoats.count else { continue }
                let c = allCoats[idx]
                let card = CoatChoiceCard(coat: c)
                card.onSelect = { [weak self] picked in self?.applyCoat(picked) }
                card.setSelected(preferences.coat == c)
                coatCards[c] = card
                rowStack.addArrangedSubview(card)
            }
            coatGrid.addArrangedSubview(rowStack)
            rowStack.widthAnchor.constraint(equalTo: coatGrid.widthAnchor).isActive = true
        }
        stack.addArrangedSubview(coatGrid)

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("动作特效（默认关闭，奔跑 / 拍爪 / 叫声 / 摔倒触发元素粒子）"))
        let fxPicker = ElementFXThemePicker(initial: preferences.elementFX)
        fxPicker.onSelect = { [weak self] picked in
            self?.applyElementFX(picked)
        }
        elementFXPicker = fxPicker
        stack.addArrangedSubview(SettingsUI.makeCard(rows: [
            SettingsUI.wrapPadding(fxPicker, inset: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)),
        ]))

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("尺寸缩放"))
        let pct = Int((preferences.scale * 100).rounded())
        lastAppliedScalePct = pct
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

    func buildSoundTab() -> NSView {
        let stack = SettingsUI.makePageStack()

        stack.addArrangedSubview(SettingsUI.makeSectionHeader("音量控制"))
        let sSw = SettingsUI.makeSwitch(preferences.soundEnabled, target: self, action: #selector(onSoundSwitch(_:)))
        soundSwitch = sSw
        let idlePlaySw = SettingsUI.makeSwitch(preferences.idlePlaySoundEnabled, target: self, action: #selector(onIdlePlaySoundSwitch(_:)))

        let volPct = Int((preferences.volume * 100).rounded())
        lastAppliedVolumePct = volPct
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
            SettingsUI.makeRow(title: "挂机玩耍音效", subtitle: "自主玩玩具扑跳与轻拍时播放轻柔节拍音，默认关闭避免专注被打扰", right: idlePlaySw).view,
        ]))

        let soundHdrWrap = SettingsUI.makeSectionHeader("触发场景与试听（跟随当前外观原声）")
        soundHeaderLabel = soundHdrWrap.subviews.first as? NSTextField
        stack.addArrangedSubview(soundHdrWrap)

        func makeLabeledSoundRow(_ title: String, subtitle: String, right: NSView) -> (NSView, NSTextField?) {
            let r = SettingsUI.makeRow(title: title, subtitle: subtitle, right: right)
            let titleLbl = (r.view.subviews.first as? NSStackView)?.arrangedSubviews.first as? NSTextField
            return (r.view, titleLbl)
        }
        let rLoud = makeLabeledSoundRow("大声叫声", subtitle: "调高系统音量时随机播放（连叫/变体）", right: makePreviewBtn("试听", kind: .meowLoud))
        let rSoft = makeLabeledSoundRow("轻声回应", subtitle: "调低系统音量或开启音效时随机播放", right: makePreviewBtn("试听", kind: .meowSoft))
        let rHappy = makeLabeledSoundRow("开心循环音", subtitle: "轻柔往复晃动鼠标触发开心专属动作时循环播放", right: makePreviewBtn("试听", kind: .purr))
        let rSleep = makeLabeledSoundRow("打盹睡眠音", subtitle: "静止玩耍或端坐片刻入睡后的前 14 秒轻柔播放", right: makePreviewBtn("试听", kind: .sleep))
        soundLoudTitleLabel = rLoud.1
        soundSoftTitleLabel = rSoft.1
        soundHappyTitleLabel = rHappy.1
        soundSleepTitleLabel = rSleep.1

        let soundRows: [NSView] = [
            rLoud.0,
            rSoft.0,
            SettingsUI.makeRow(title: "拍爪声 (pat / pats)", subtitle: "左/右键单爪拍击，中键双爪齐拍", right: makeBtnPair([("单爪", .pat), ("双爪", .pats)])).view,
            rHappy.0,
            SettingsUI.makeRow(title: "翻滚滚动声 (roll 循环)", subtitle: "滑动鼠标滚轮或触控板翻滚时循环播放", right: makePreviewBtn("试听", kind: .roll)).view,
            rSleep.0,
            SettingsUI.makeRow(title: "拖拽 / 落地 / 晕倒", subtitle: "长按左键拖拽 (rub)、松开 (drop)、剧烈摇晃 (fall)", right: makeBtnPair([("拖拽", .rub), ("落地", .drop), ("晕倒", .fall)])).view,
        ]
        stack.addArrangedSubview(SettingsUI.makeCard(rows: soundRows))
        refreshSpeciesLabels()

        return makeScrollContainer(stack)
    }

    func buildAboutTab() -> NSView {
        let stack = SettingsUI.makePageStack()
        stack.alignment = .centerX
        stack.spacing = 14

        let iconImgView = NSImageView()
        iconImgView.translatesAutoresizingMaskIntoConstraints = false
        iconImgView.widthAnchor.constraint(equalToConstant: Self.aboutAvatarSize).isActive = true
        iconImgView.heightAnchor.constraint(equalToConstant: Self.aboutAvatarSize).isActive = true
        aboutIconView = iconImgView

        let nameLbl = NSTextField(labelWithString: "Cat Cursor")
        nameLbl.font = .systemFont(ofSize: 22, weight: .bold)
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.1"
        #if arch(arm64)
        let archStr = "arm64"
        #elseif arch(x86_64)
        let archStr = "x86_64"
        #else
        let archStr = "native"
        #endif
        let verLbl = NSTextField(labelWithString: "版本 \(ver) · \(archStr)")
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
            SettingsUI.makeRow(title: "核心特性", subtitle: "8 款萌宠、多屏无缝切换、\(ClipId.allCases.count) 种专属动作、毛线球互动与 46 段原声音效", right: NSView()).view,
        ])
        stack.addArrangedSubview(infoCard)
        infoCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return SettingsUI.wrapPage(stack)
    }

    func makeScrollContainer(_ stack: NSStackView) -> NSScrollView {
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
}
