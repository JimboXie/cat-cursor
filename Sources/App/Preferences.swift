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

/// 跨线程只读音频偏好快照（值类型，避免后台线程与主线程竞争）
struct AudioSettingsSnapshot: Equatable {
    let soundEnabled: Bool
    let volume: Float
}

/// 用户偏好持久化（纯 UserDefaults + os_unfair_lock 线程安全读写，无重型依赖）
final class Preferences {
    static let shared = Preferences()

    private let defaults: UserDefaults
    private var lock = os_unfair_lock()

    private enum Key {
        static let enabled = "catcursor.enabled"
        static let coat = "catcursor.coat"
        static let hideNativeCursor = "catcursor.hideNativeCursor"
        static let hideTyping = "catcursor.hideTyping"
        static let soundEnabled = "catcursor.soundEnabled"
        static let volume = "catcursor.volume"
        static let scale = "catcursor.scale"
        static let pauseInFullscreen = "catcursor.pauseInFullscreen"
        static let theme = "catcursor.theme"
    }

    private var _enabled: Bool
    private var _coat: CoatId
    private var _hideNativeCursor: Bool
    private var _hideTyping: Bool
    private var _soundEnabled: Bool
    private var _volume: Float
    private var _scale: Float
    private var _pauseInFullscreen: Bool
    private var _theme: AppTheme

    var enabled: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _enabled
        }
        set {
            os_unfair_lock_lock(&lock)
            _enabled = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue, forKey: Key.enabled)
        }
    }

    var coat: CoatId {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _coat
        }
        set {
            os_unfair_lock_lock(&lock)
            _coat = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue.rawValue, forKey: Key.coat)
        }
    }

    /// 私有 CGS 隐藏系统默认箭头开关（默认开启，可随时切回原生光标）
    var hideNativeCursor: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _hideNativeCursor
        }
        set {
            os_unfair_lock_lock(&lock)
            _hideNativeCursor = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue, forKey: Key.hideNativeCursor)
        }
    }

    /// 打字时自动淡出避让开关
    var hideTyping: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _hideTyping
        }
        set {
            os_unfair_lock_lock(&lock)
            _hideTyping = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue, forKey: Key.hideTyping)
        }
    }

    var soundEnabled: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _soundEnabled
        }
        set {
            os_unfair_lock_lock(&lock)
            _soundEnabled = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue, forKey: Key.soundEnabled)
        }
    }

    var volume: Float {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _volume
        }
        set {
            let clamped = CatMath.clamp(newValue, 0.0, 1.0)
            os_unfair_lock_lock(&lock)
            _volume = clamped
            os_unfair_lock_unlock(&lock)
            defaults.set(clamped, forKey: Key.volume)
        }
    }

    /// 默认缩放 1.16（116%），支持滑块/滚轮调节 50% ~ 150%
    var scale: Float {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _scale
        }
        set {
            let clamped = CatMath.clamp(newValue, 0.5, 1.5)
            os_unfair_lock_lock(&lock)
            _scale = clamped
            os_unfair_lock_unlock(&lock)
            defaults.set(clamped, forKey: Key.scale)
        }
    }

    /// 前台全屏应用/视频时自动 0Hz 暂停（默认关闭）
    var pauseInFullscreen: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _pauseInFullscreen
        }
        set {
            os_unfair_lock_lock(&lock)
            _pauseInFullscreen = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue, forKey: Key.pauseInFullscreen)
        }
    }

    /// 应用界面主题模式（默认跟随系统）
    var theme: AppTheme {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _theme
        }
        set {
            os_unfair_lock_lock(&lock)
            _theme = newValue
            os_unfair_lock_unlock(&lock)
            defaults.set(newValue.rawValue, forKey: Key.theme)
        }
    }

    /// 原子读取音频开关与音量快照
    var audioSnapshot: AudioSettingsSnapshot {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return AudioSettingsSnapshot(soundEnabled: _soundEnabled, volume: _volume)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _enabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        if let raw = defaults.string(forKey: Key.coat), let c = CoatId(rawValue: raw) {
            _coat = c
        } else {
            _coat = .black
        }
        _hideNativeCursor = defaults.object(forKey: Key.hideNativeCursor) as? Bool ?? true
        _hideTyping = defaults.object(forKey: Key.hideTyping) as? Bool ?? true
        _soundEnabled = defaults.object(forKey: Key.soundEnabled) as? Bool ?? true
        _volume = CatMath.clamp(defaults.object(forKey: Key.volume) as? Float ?? 0.8, 0.0, 1.0)
        _scale = CatMath.clamp(defaults.object(forKey: Key.scale) as? Float ?? 1.16, 0.5, 1.5)
        _pauseInFullscreen = defaults.object(forKey: Key.pauseInFullscreen) as? Bool ?? false
        if let rawTheme = defaults.string(forKey: Key.theme), let t = AppTheme(rawValue: rawTheme) {
            _theme = t
        } else {
            _theme = .system
        }
    }
}
