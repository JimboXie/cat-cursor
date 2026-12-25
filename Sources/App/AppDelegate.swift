import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let coordinator = OverlayCoordinator()
    private var hotKeyRef: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bid = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bid).count > 1 {
            NSApp.terminate(nil)
            return
        }
        setupStatusItem()
        registerHotKey()
        if Preferences.shared.enabled {
            coordinator.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshStatusIcon()
    }

    private func refreshStatusIcon() {
        guard let btn = statusItem.button else { return }
        btn.title = Preferences.shared.coat == .orange ? "橘" : "猫"
        btn.toolTip = "Cat Cursor (\(Preferences.shared.coat.displayName))"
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
        menu.addItem(.separator())

        let coatItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        let coatMenu = NSMenu()
        for (idx, c) in CoatId.allCases.enumerated() {
            let ci = NSMenuItem(title: c.displayName, action: #selector(selectCoat(_:)), keyEquivalent: "")
            ci.target = self
            ci.tag = idx
            ci.state = (c == prefs.coat) ? .on : .off
            coatMenu.addItem(ci)
        }
        coatItem.submenu = coatMenu
        menu.addItem(coatItem)

        let scaleItem = NSMenuItem(title: "缩放大小", action: nil, keyEquivalent: "")
        let scaleMenu = NSMenu()
        let presets: [(String, Int)] = [("小 (0.9x)", 90), ("标准 (1.16x)", 116), ("大 (1.45x)", 145)]
        for (label, pct) in presets {
            let si = NSMenuItem(title: label, action: #selector(selectScale(_:)), keyEquivalent: "")
            si.target = self
            si.tag = pct
            si.state = abs(Int((prefs.scale * 100).rounded()) - pct) <= 2 ? .on : .off
            scaleMenu.addItem(si)
        }
        scaleItem.submenu = scaleMenu
        menu.addItem(scaleItem)

        addItem("隐藏原生箭头（Phase 4 启用）", #selector(toggleCursorHide), checked: prefs.hideNativeCursor, enabled: false)
        addItem("音效开关（Phase 4 启用）", #selector(toggleSound), checked: prefs.soundEnabled, enabled: false)

        menu.addItem(.separator())
        addItem("退出 Cat Cursor", #selector(quitApp), key: "q", mods: [.command])
        menu.autoenablesItems = false
    }

    @objc private func toggleEnabled() {
        Preferences.shared.enabled.toggle()
        if Preferences.shared.enabled { coordinator.start() } else { coordinator.stop() }
    }

    @objc private func selectCoat(_ sender: NSMenuItem) {
        let all = CoatId.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        Preferences.shared.coat = all[sender.tag]
        refreshStatusIcon()
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        Preferences.shared.scale = Float(sender.tag) / 100.0
        coordinator.refreshScale()
    }

    @objc private func toggleCursorHide() {
        Preferences.shared.hideNativeCursor.toggle()
    }

    @objc private func toggleSound() {
        Preferences.shared.soundEnabled.toggle()
    }

    @objc private func quitApp() {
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
