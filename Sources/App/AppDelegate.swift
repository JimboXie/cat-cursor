import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let preferences = Preferences.shared
    private let soundEngine = SoundEngine.shared
    private let renderer = CatRenderer.shared
    private lazy var coordinator = OverlayCoordinator(
        preferences: preferences,
        soundEngine: soundEngine,
        renderer: renderer
    )
    private var settingsController: SettingsWindowController?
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
        if preferences.enabled {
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
        if let btn = statusItem.button {
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        refreshStatusIcon()
    }

    private func refreshStatusIcon() {
        autoreleasepool {
            guard let btn = statusItem.button else { return }
            let coat = preferences.coat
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
            if let cg = renderer.renderToCGImage(iconFrame, pixelSize: 44, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
                let img = NSImage(cgImage: cg, size: NSSize(width: 22, height: 22))
                img.isTemplate = false
                btn.image = img
                btn.title = ""
            } else {
                btn.image = nil
                btn.title = coat == .orange ? "橘" : "猫"
            }
            btn.alphaValue = preferences.enabled ? 1.0 : 0.45
            btn.toolTip = preferences.enabled
                ? "Cat Cursor（\(coat.displayName)）· 左击暂停 · 右击菜单"
                : "Cat Cursor（已暂停）· 左击启用 · 右击菜单"
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        let isRight = (ev?.type == .rightMouseUp) || (ev?.modifierFlags.contains(.control) == true)
        if isRight {
            popupContextMenu(from: sender)
        } else {
            toggleEnabled()
        }
    }

    /// 右击弹出精简 4 项菜单：暂停猫咪 / 扔出毛线球 / 设置 / 退出
    private func popupContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let prefs = preferences

        func addItem(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = []) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = mods
            menu.addItem(item)
        }

        addItem(prefs.enabled ? "暂停猫咪" : "启用猫咪", #selector(toggleEnabled), key: "c", mods: [.control, .option, .command])
        addItem(coordinator.yarnPanel.isPresent ? "收起毛线球" : "扔出毛线球", #selector(toggleYarn))
        menu.addItem(.separator())
        addItem("设置…", #selector(openSettings), key: ",", mods: [.command])
        menu.addItem(.separator())
        addItem("退出 Cat Cursor", #selector(quitApp), key: "q", mods: [.command])

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func setEnabled(_ enabled: Bool) {
        preferences.enabled = enabled
        if enabled { coordinator.start() } else { coordinator.stop() }
        refreshStatusIcon()
        settingsController?.syncEnabledState(enabled)
    }

    @objc private func toggleEnabled() {
        setEnabled(!preferences.enabled)
    }

    @objc private func toggleYarn() {
        coordinator.toggleYarn()
    }

    @objc private func openSettings() {
        if let existing = settingsController {
            NSApp.activate(ignoringOtherApps: true)
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let sc = SettingsWindowController(preferences: preferences, soundEngine: soundEngine)
        sc.onClose = { [weak self] in
            self?.settingsController = nil
        }
        sc.onToggleEnabled = { [weak self] enabled in
            self?.setEnabled(enabled)
        }
        sc.onCoatChanged = { [weak self] in
            self?.refreshStatusIcon()
            self?.coordinator.refreshCoat()
        }
        sc.onScaleChanged = { [weak self] in
            self?.coordinator.refreshScale()
        }
        sc.onCursorHideChanged = { [weak self] in
            guard let self else { return }
            if !self.preferences.hideNativeCursor {
                self.coordinator.pointerOverlay.restore()
            }
        }
        sc.onPauseFullscreenChanged = { [weak self] in
            self?.coordinator.refreshFullscreenPause()
        }
        settingsController = sc
        NSApp.activate(ignoringOtherApps: true)
        sc.showWindow(nil)
        sc.window?.makeKeyAndOrderFront(nil)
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
