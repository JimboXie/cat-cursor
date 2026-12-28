import AppKit
import Foundation
import os

/// 应用界面主题模式（跟随系统 / 浅色 / 暗黑）
enum AppTheme: String, CaseIterable {
    case system
    case light
    case dark

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light:  return NSAppearance(named: .aqua)
        case .dark:   return NSAppearance(named: .darkAqua)
        }
    }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light:  return "浅色模式"
        case .dark:   return "暗黑模式"
        }
    }
}

/// 用户偏好持久化（使用 OSAllocatedUnfairLock 固定地址锁 + 支持滑块内存暂存防抖落盘）
final class Preferences: OverlayPreferencesProviding {
    static let shared = Preferences()

    private struct State {
        var enabled: Bool
        var coat: CoatId
        var hideNativeCursor: Bool
        var hideTyping: Bool
        var shrinkOnMenu: Bool
        var soundEnabled: Bool
        var volume: Float
        var scale: Float
        var pauseInFullscreen: Bool
        var theme: AppTheme
    }

    private enum Key {
        static let enabled = "catcursor.enabled"
        static let coat = "catcursor.coat"
        static let hideNativeCursor = "catcursor.hideNativeCursor"
        static let hideTyping = "catcursor.hideTyping"
        static let shrinkOnMenu = "catcursor.shrinkOnMenu"
        static let soundEnabled = "catcursor.soundEnabled"
        static let volume = "catcursor.volume"
        static let scale = "catcursor.scale"
        static let pauseInFullscreen = "catcursor.pauseInFullscreen"
        static let theme = "catcursor.theme"
    }

    private let defaults: UserDefaults
    private let state: OSAllocatedUnfairLock<State>

    var enabled: Bool {
        get { state.withLock { $0.enabled } }
        set {
            state.withLock { $0.enabled = newValue }
            defaults.set(newValue, forKey: Key.enabled)
        }
    }

    var coat: CoatId {
        get { state.withLock { $0.coat } }
        set {
            state.withLock { $0.coat = newValue }
            defaults.set(newValue.rawValue, forKey: Key.coat)
        }
    }

    var hideNativeCursor: Bool {
        get { state.withLock { $0.hideNativeCursor } }
        set {
            state.withLock { $0.hideNativeCursor = newValue }
            defaults.set(newValue, forKey: Key.hideNativeCursor)
        }
    }

    var hideTyping: Bool {
        get { state.withLock { $0.hideTyping } }
        set {
            state.withLock { $0.hideTyping = newValue }
            defaults.set(newValue, forKey: Key.hideTyping)
        }
    }

    var shrinkOnMenu: Bool {
        get { state.withLock { $0.shrinkOnMenu } }
        set {
            state.withLock { $0.shrinkOnMenu = newValue }
            defaults.set(newValue, forKey: Key.shrinkOnMenu)
        }
    }

    var soundEnabled: Bool {
        get { state.withLock { $0.soundEnabled } }
        set {
            state.withLock { $0.soundEnabled = newValue }
            defaults.set(newValue, forKey: Key.soundEnabled)
        }
    }

    var volume: Float {
        get { state.withLock { $0.volume } }
        set { setVolume(newValue, persist: true) }
    }

    func setVolume(_ newValue: Float, persist: Bool) {
        let clamped = CatMath.clamp(newValue, 0.0, 1.0)
        state.withLock { $0.volume = clamped }
        if persist {
            defaults.set(clamped, forKey: Key.volume)
        }
    }

    var scale: Float {
        get { state.withLock { $0.scale } }
        set { setScale(newValue, persist: true) }
    }

    func setScale(_ newValue: Float, persist: Bool) {
        let clamped = CatMath.clamp(newValue, 0.5, 1.5)
        state.withLock { $0.scale = clamped }
        if persist {
            defaults.set(clamped, forKey: Key.scale)
        }
    }

    var pauseInFullscreen: Bool {
        get { state.withLock { $0.pauseInFullscreen } }
        set {
            state.withLock { $0.pauseInFullscreen = newValue }
            defaults.set(newValue, forKey: Key.pauseInFullscreen)
        }
    }

    var theme: AppTheme {
        get { state.withLock { $0.theme } }
        set {
            state.withLock { $0.theme = newValue }
            defaults.set(newValue.rawValue, forKey: Key.theme)
        }
    }

    var audioSnapshot: AudioSettingsSnapshot {
        state.withLock { AudioSettingsSnapshot(soundEnabled: $0.soundEnabled, volume: $0.volume) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func readBool(_ key: String, default defaultValue: Bool) -> Bool {
            defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : defaultValue
        }
        func readFloat(_ key: String, default defaultValue: Float) -> Float {
            guard let raw = defaults.object(forKey: key) else { return defaultValue }
            if let num = raw as? NSNumber { return num.floatValue }
            if let str = raw as? String { return Float(str) ?? defaultValue }
            return defaultValue
        }
        let initialCoat = defaults.string(forKey: Key.coat).flatMap(CoatId.init(rawValue:)) ?? .black
        let initialTheme = defaults.string(forKey: Key.theme).flatMap(AppTheme.init(rawValue:)) ?? .system
        let initial = State(
            enabled: readBool(Key.enabled, default: true),
            coat: initialCoat,
            hideNativeCursor: readBool(Key.hideNativeCursor, default: true),
            hideTyping: readBool(Key.hideTyping, default: true),
            shrinkOnMenu: readBool(Key.shrinkOnMenu, default: true),
            soundEnabled: readBool(Key.soundEnabled, default: true),
            volume: CatMath.clamp(readFloat(Key.volume, default: 0.8), 0.0, 1.0),
            scale: CatMath.clamp(readFloat(Key.scale, default: 1.16), 0.5, 1.5),
            pauseInFullscreen: readBool(Key.pauseInFullscreen, default: false),
            theme: initialTheme
        )
        self.state = OSAllocatedUnfairLock(initialState: initial)
    }
}
