import AppKit

/// 无边框透明无约束浮窗公共基类（统一 constrainFrameRect 与浮窗属性，消除三处重复样板）
class OverlayPanelBase: NSPanel {
    init(size: CGSize, level: NSWindow.Level, ignoresMouseEvents: Bool) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.ignoresMouseEvents = ignoresMouseEvents
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        sharingType = .none
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
