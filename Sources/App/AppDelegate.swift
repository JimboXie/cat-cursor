import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var isDuplicateInstance = false
    private lazy var preferences = Preferences.shared
    private lazy var soundEngine = SoundEngine.shared
    private var coordinatorStorage: OverlayCoordinator?
    private var cachedStatusIcon: (coat: CoatId, image: NSImage)?
    private var settingsController: SettingsWindowController?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    private func ensureCoordinator() -> OverlayCoordinator {
        if let existing = coordinatorStorage {
            return existing
        }
        let created = OverlayCoordinator(
            preferences: preferences,
            soundEngine: soundEngine,
            renderer: CatRenderer.shared
        )
        coordinatorStorage = created
        return created
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).count > 1 {
            isDuplicateInstance = true
            NSApp.terminate(nil)
            return
        }
        installSignalHandlers()
        soundEngine.applyConfig(enabled: preferences.soundEnabled, volume: preferences.volume)
        NSApp.appearance = preferences.theme.nsAppearance
        setupStatusItem()
        registerHotKey()
        if preferences.enabled {
            ensureCoordinator().start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
        guard !isDuplicateInstance else { return }
        settingsController?.flushPendingPreferences()
        coordinatorStorage?.stop(waitAudio: true)
        SystemPointer.show()
    }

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
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.target = self
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        refreshStatusIcon()
    }

    private func statusIcon(for coat: CoatId) -> NSImage? {
        if let cached = cachedStatusIcon, cached.coat == coat {
            return cached.image
        }
        guard let img = CatAvatarRenderer.loadBundledOrRender(
            kind: "status",
            coat: coat,
            pixelSize: 44,
            pointSize: NSSize(width: 22, height: 22),
            highDetail: false
        ) else {
            return nil
        }
        cachedStatusIcon = (coat, img)
        return img
    }

    private func refreshStatusIcon() {
        autoreleasepool {
            guard let btn = statusItem?.button else { return }
            let coat = preferences.coat
            if let img = statusIcon(for: coat) {
                btn.image = img
                btn.title = ""
            } else {
                btn.image = nil
                btn.title = String(coat.chineseName.prefix(1))
            }
            btn.alphaValue = preferences.enabled ? 1.0 : 0.45
            btn.toolTip = preferences.enabled
                ? "Cat Cursor（\(coat.chineseName)）· 左击暂停 · 右击菜单"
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
        addItem((coordinatorStorage?.isYarnPresent ?? false) ? "收起毛线球" : "扔出毛线球", #selector(toggleYarn))
        menu.addItem(.separator())
        addItem("设置…", #selector(openSettings), key: ",", mods: [.command])
        menu.addItem(.separator())
        addItem("退出 Cat Cursor", #selector(quitApp), key: "q", mods: [.command])

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    private func setEnabled(_ enabled: Bool) {
        preferences.enabled = enabled
        if enabled {
            ensureCoordinator().start()
        } else {
            coordinatorStorage?.stop(waitAudio: false)
        }
        refreshStatusIcon()
        settingsController?.syncEnabledState(enabled)
    }

    @objc private func toggleEnabled() {
        setEnabled(!preferences.enabled)
    }

    @objc private func toggleYarn() {
        if !preferences.enabled {
            setEnabled(true)
        }
        ensureCoordinator().toggleYarn()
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
            self?.coordinatorStorage?.refreshCoat()
        }
        sc.onScaleChanged = { [weak self] in
            self?.coordinatorStorage?.refreshScale()
        }
        sc.onCursorHideChanged = { [weak self] in
            self?.coordinatorStorage?.refreshCursorHide()
        }
        sc.onHideTypingChanged = { [weak self] in
            self?.coordinatorStorage?.refreshHideTyping()
        }
        sc.onShrinkOnMenuChanged = { [weak self] in
            self?.coordinatorStorage?.refreshShrinkOnMenu()
        }
        sc.onPauseFullscreenChanged = { [weak self] in
            self?.coordinatorStorage?.refreshFullscreenPause()
        }
        sc.onSoundEnabledChanged = { [weak self] enabled in
            if enabled {
                self?.coordinatorStorage?.resetLoopSync()
            }
        }
        sc.onThemeChanged = { theme in
            NSApp.appearance = theme.nsAppearance
        }
        sc.onElementFXChanged = { [weak self] in
            self?.coordinatorStorage?.refreshElementFX()
        }
        settingsController = sc
        NSApp.activate(ignoringOtherApps: true)
        sc.showWindow(nil)
        sc.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        settingsController?.flushPendingPreferences()
        coordinatorStorage?.stop(waitAudio: true)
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
            &hotKeyHandlerRef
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
