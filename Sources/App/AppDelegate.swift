import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let coordinator = OverlayCoordinator()
    private var hotKeyRef: EventHotKeyRef?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).count > 1 {
            NSApp.terminate(nil)
            return
        }
        installSignalHandlers()
        setupStatusItem()
        registerHotKey()
        if Preferences.shared.enabled {
            coordinator.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
        SystemPointer.show()
    }

    /// 捕获 SIGTERM / SIGINT 确保任何优雅中止都能恢复系统光标
    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let s1 = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        s1.setEventHandler { SystemPointer.show(); NSApp.terminate(nil) }
        s1.resume()
        sigTermSource = s1

        let s2 = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        s2.setEventHandler { SystemPointer.show(); NSApp.terminate(nil) }
        s2.resume()
        sigIntSource = s2
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshStatusIcon()
    }

    private func refreshStatusIcon() {
        autoreleasepool {
            guard let btn = statusItem.button else { return }
            let coat = Preferences.shared.coat
            let pose = CatClips.sit(0)
            let iconSolver = SkeletonSolver()
            let iconFrame = SolvedCatFrame()
            iconSolver.solve(
                pose: pose,
                coat: coat.config,
                renderScale: 1.0,
                highDetail: false,
                gridRes: CatRenderer.liveGridRes,
                viewScale: V4(42, 42, 0, -48),
                out: iconFrame
            )
            if let cg = CatRenderer.shared.renderToCGImage(iconFrame, pixelSize: 44, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
                let img = NSImage(cgImage: cg, size: NSSize(width: 22, height: 22))
                img.isTemplate = false
                btn.image = img
                btn.title = ""
            } else {
                btn.image = nil
                btn.title = coat == .orange ? "橘" : "猫"
            }
            btn.toolTip = "Cat Cursor (\(coat.displayName))"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let prefs = Preferences.shared

        func addItem(_ title: String, _ action: Selector, checked: Bool = false, key: String = "", mods: NSEvent.ModifierFlags = [], tag: Int = 0, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.state = checked ? .on : .off
            item.keyEquivalentModifierMask = mods
            item.tag = tag
            item.isEnabled = enabled
            menu.addItem(item)
        }

        addItem(prefs.enabled ? "暂停猫咪" : "启用猫咪", #selector(toggleEnabled), key: "c", mods: [.control, .option, .command])
        addItem(coordinator.yarnPanel.isPresent ? "收起毛线球" : "扔出毛线球", #selector(toggleYarn))
        menu.addItem(.separator())

        // 外观子菜单
        let coatItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let coatMenu = NSMenu()
        for (idx, c) in CoatId.allCases.enumerated() {
            let ci = NSMenuItem(title: c.displayName, action: #selector(selectCoat(_:)), keyEquivalent: "")
            ci.target = self; ci.tag = idx; ci.state = (c == prefs.coat) ? .on : .off
            coatMenu.addItem(ci)
        }
        coatItem.submenu = coatMenu
        menu.addItem(coatItem)

        // 动作演示子菜单
        let demoItem = NSMenuItem(title: "动作演示", action: nil, keyEquivalent: "")
        let demoMenu = NSMenu()
        let demos: [(String, ClipId)] = [
            ("喵叫 (Meow)", .meow),
            ("加载中 (Loading)", .loading),
            ("打呼噜转圈 (Purr)", .purr360),
            ("晕倒摔翻 (Spin & Fall)", .spinFall),
            ("翻滚 (Roll)", .roll),
            ("伸懒腰 (Stretch)", .stretch),
            ("睡觉 (Sleep)", .sleep),
        ]
        for (idx, pair) in demos.enumerated() {
            let di = NSMenuItem(title: pair.0, action: #selector(playDemo(_:)), keyEquivalent: "")
            di.target = self; di.tag = idx
            demoMenu.addItem(di)
        }
        demoItem.submenu = demoMenu
        menu.addItem(demoItem)

        // 缩放子菜单
        let scaleItem = NSMenuItem(title: "缩放大小", action: nil, keyEquivalent: "")
        let scaleMenu = NSMenu()
        for (label, pct) in [("小 (0.9x)", 90), ("标准 (1.16x)", 116), ("大 (1.45x)", 145)] {
            let si = NSMenuItem(title: label, action: #selector(selectScale(_:)), keyEquivalent: "")
            si.target = self; si.tag = pct
            si.state = abs(Int((prefs.scale * 100).rounded()) - pct) <= 2 ? .on : .off
            scaleMenu.addItem(si)
        }
        scaleItem.submenu = scaleMenu
        menu.addItem(scaleItem)

        menu.addItem(.separator())

        let cursorTitle = SystemPointer.isAvailable ? "隐藏原生鼠标箭头" : "隐藏原生箭头（当前系统不可用）"
        addItem(cursorTitle, #selector(toggleCursorHide), checked: prefs.hideNativeCursor && SystemPointer.isAvailable, enabled: SystemPointer.isAvailable)
        addItem("打字时自动隐藏", #selector(toggleHideTyping), checked: prefs.hideTyping)
        addItem("全屏应用时自动暂停", #selector(togglePauseFullscreen), checked: prefs.pauseInFullscreen)
        addItem("音效开关", #selector(toggleSound), checked: prefs.soundEnabled)

        let volItem = NSMenuItem(title: "音量", action: nil, keyEquivalent: "")
        let volMenu = NSMenu()
        for pct in [25, 50, 80, 100] {
            let vi = NSMenuItem(title: "\(pct)%", action: #selector(selectVolume(_:)), keyEquivalent: "")
            vi.target = self; vi.tag = pct
            vi.state = abs(Int((prefs.volume * 100).rounded()) - pct) <= 5 ? .on : .off
            volMenu.addItem(vi)
        }
        volItem.submenu = volMenu
        menu.addItem(volItem)

        menu.addItem(.separator())
        addItem("退出 Cat Cursor", #selector(quitApp), key: "q", mods: [.command])
        menu.autoenablesItems = false
    }

    @objc private func toggleEnabled() {
        Preferences.shared.enabled.toggle()
        if Preferences.shared.enabled { coordinator.start() } else { coordinator.stop() }
    }

    @objc private func toggleYarn() {
        coordinator.toggleYarn()
    }

    @objc private func selectCoat(_ sender: NSMenuItem) {
        let all = CoatId.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        Preferences.shared.coat = all[sender.tag]
        refreshStatusIcon()
    }

    @objc private func playDemo(_ sender: NSMenuItem) {
        let demos: [ClipId] = [.meow, .loading, .purr360, .spinFall, .roll, .stretch, .sleep]
        guard sender.tag >= 0 && sender.tag < demos.count else { return }
        coordinator.triggerDemo(demos[sender.tag])
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        Preferences.shared.scale = Float(sender.tag) / 100.0
        coordinator.refreshScale()
    }

    @objc private func toggleCursorHide() {
        Preferences.shared.hideNativeCursor.toggle()
        if !Preferences.shared.hideNativeCursor {
            coordinator.pointerOverlay.restore()
        }
    }

    @objc private func toggleHideTyping() {
        Preferences.shared.hideTyping.toggle()
    }

    @objc private func togglePauseFullscreen() {
        Preferences.shared.pauseInFullscreen.toggle()
        coordinator.refreshFullscreenPause()
    }

    @objc private func toggleSound() {
        Preferences.shared.soundEnabled.toggle()
        SoundEngine.shared.updateVolume()
        if Preferences.shared.soundEnabled {
            SoundEngine.shared.playMeow(loud: 0.4, coat: Preferences.shared.coat)
        }
    }

    @objc private func selectVolume(_ sender: NSMenuItem) {
        Preferences.shared.volume = Float(sender.tag) / 100.0
        SoundEngine.shared.updateVolume()
        coordinator.triggerDemo(.meow)
    }

    @objc private func quitApp() {
        coordinator.stop()
        SystemPointer.show()
        NSApp.terminate(nil)
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, ptr in
                guard let ptr else { return noErr }
                Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue().toggleEnabled()
                return noErr
            },
            1, &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            nil
        )
        RegisterEventHotKey(
            UInt32(kVK_ANSI_C),
            UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: 0x43415443, id: 1),
            GetApplicationEventTarget(),
            0, &hotKeyRef
        )
    }
}
