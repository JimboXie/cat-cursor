import AppKit

/// 集中管理桌面浮窗层级常量（确保毛线球与猫本体严格同层 2001，动态 order(.above/.below) 才能生效）
enum OverlayWindowLevel {
    static let appBoundary: Int = 2000
    static let catAndYarn: Int = 2001
    static let pointer: Int = 2002

    static let catAndYarnLevel = NSWindow.Level(rawValue: catAndYarn)
    static let pointerLevel = NSWindow.Level(rawValue: pointer)
}
