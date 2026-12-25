import Foundation

/// 用户偏好持久化（纯 UserDefaults，无重型依赖）
final class Preferences {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard

    private enum Key {
        static let enabled = "catcursor.enabled"
        static let coat = "catcursor.coat"
        static let hideNativeCursor = "catcursor.hideNativeCursor"
        static let hideTyping = "catcursor.hideTyping"
        static let soundEnabled = "catcursor.soundEnabled"
        static let volume = "catcursor.volume"
        static let scale = "catcursor.scale"
        static let pauseInFullscreen = "catcursor.pauseInFullscreen"
    }

    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Key.enabled) }
    }

    var coat: CoatId {
        didSet { defaults.set(coat.rawValue, forKey: Key.coat) }
    }

    /// 私有 CGS 隐藏系统默认箭头开关（默认开启，可随时切回原生光标）
    var hideNativeCursor: Bool {
        didSet { defaults.set(hideNativeCursor, forKey: Key.hideNativeCursor) }
    }

    /// 打字时自动淡出避让开关
    var hideTyping: Bool {
        didSet { defaults.set(hideTyping, forKey: Key.hideTyping) }
    }

    var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: Key.soundEnabled) }
    }

    var volume: Float {
        didSet { defaults.set(CatMath.clamp(volume, 0.0, 1.0), forKey: Key.volume) }
    }

    /// 默认缩放 1.16（116%），支持滑块/滚轮调节 50% ~ 150%
    var scale: Float {
        didSet { defaults.set(CatMath.clamp(scale, 0.5, 1.5), forKey: Key.scale) }
    }

    /// 前台全屏应用/视频时自动 0Hz 暂停（默认关闭）
    var pauseInFullscreen: Bool {
        didSet { defaults.set(pauseInFullscreen, forKey: Key.pauseInFullscreen) }
    }

    private init() {
        enabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
        if let raw = defaults.string(forKey: Key.coat), let c = CoatId(rawValue: raw) {
            coat = c
        } else {
            coat = .black
        }
        hideNativeCursor = defaults.object(forKey: Key.hideNativeCursor) as? Bool ?? true
        hideTyping = defaults.object(forKey: Key.hideTyping) as? Bool ?? true
        soundEnabled = defaults.object(forKey: Key.soundEnabled) as? Bool ?? true
        volume = defaults.object(forKey: Key.volume) as? Float ?? 0.8
        scale = CatMath.clamp(defaults.object(forKey: Key.scale) as? Float ?? 1.16, 0.5, 1.5)
        pauseInFullscreen = defaults.object(forKey: Key.pauseInFullscreen) as? Bool ?? false
    }
}
