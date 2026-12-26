import AppKit
import CoreGraphics
import QuartzCore

/// 私有 CGS API 全局光标隐藏器（指数退避防远控/游戏抢夺抖动，退出必恢复）
enum SystemPointer {
    #if !APP_STORE_BUILD
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias VisibleFn = @convention(c) () -> UInt32

    private static var hidden = false
    private static var forceShowBurstCount = 0
    private static var forceShowWindowStart: CFTimeInterval = 0
    private static var backoffUntil: CFTimeInterval = 0
    private static var backoffSeconds: CFTimeInterval = 1.5
    private static var lastStableTime: CFTimeInterval = 0
    private static let handle = dlopen(nil, RTLD_NOW)

    private static let isReady: Bool = {
        guard let h = handle,
              let connSym = dlsym(h, "_CGSDefaultConnection") ?? dlsym(h, "CGSMainConnectionID"),
              let setPropSym = dlsym(h, "CGSSetConnectionProperty") else {
            return false
        }
        let conn = unsafeBitCast(connSym, to: ConnFn.self)()
        let status = unsafeBitCast(setPropSym, to: SetPropFn.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        return status == 0
    }()

    private static let visibleFn: VisibleFn? = {
        guard let h = handle, let sym = dlsym(h, "CGCursorIsVisible") else { return nil }
        return unsafeBitCast(sym, to: VisibleFn.self)
    }()

    private typealias SeedFn = @convention(c) () -> Int32
    private static let seedFn: SeedFn? = {
        guard let h = handle, let sym = dlsym(h, "CGSCurrentCursorSeed") ?? dlsym(h, "SLSCurrentCursorSeed") else {
            return nil
        }
        return unsafeBitCast(sym, to: SeedFn.self)
    }()

    static var isAvailable: Bool { isReady }
    static var isVisible: Bool { (visibleFn?() ?? 1) != 0 }
    static var cursorSeed: Int32? { seedFn?() }

    static func hide() {
        guard isReady else { return }
        let now = CACurrentMediaTime()
        if !hidden {
            if CGDisplayHideCursor(CGMainDisplayID()) == .success {
                hidden = true
                lastStableTime = now
            }
        } else if isVisible {
            if now < backoffUntil { return }
            if now - forceShowWindowStart > 1.0 {
                forceShowWindowStart = now
                forceShowBurstCount = 1
            } else {
                forceShowBurstCount += 1
            }
            if forceShowBurstCount >= 5 {
                backoffUntil = now + backoffSeconds
                backoffSeconds = min(6.0, backoffSeconds * 2.0)
                forceShowBurstCount = 0
                return
            }
            CGDisplayShowCursor(CGMainDisplayID())
            CGDisplayHideCursor(CGMainDisplayID())
            lastStableTime = now
        } else if now - lastStableTime > 5.0 {
            backoffSeconds = 1.5
        }
    }

    static func show() {
        forceShowBurstCount = 0
        backoffUntil = 0
        backoffSeconds = 1.5
        if hidden {
            CGDisplayShowCursor(CGMainDisplayID())
            hidden = false
        }
    }
    #else
    static var isAvailable: Bool { false }
    static var isVisible: Bool { true }
    static var cursorSeed: Int32? { nil }
    static func hide() {}
    static func show() {}
    #endif
}

private final class UnconstrainedOverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 按需懒创建/销毁的 96×96 pt 光标点与语义光标回显窗（level 2002，隐藏时释放窗口与位图 contents）
final class PointerOverlay {
    private var panel: NSPanel?
    private var dotLayer: CALayer?
    private var glyphLayer: CALayer?

    private let arrowSignature: String
    private var lastSignature = ""
    private var lastScale: CGFloat = 0
    private var lastCursorSeed: Int32 = Int32.min
    private var lastCursorRefreshTime: CFTimeInterval = -10
    private var rapidSeedBurstCount = 0
    private var rapidSeedWindowStart: CFTimeInterval = 0
    private var pollAccum: Double = 0
    private var tick = 0
    private var shown = false
    private var lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastAlpha: CGFloat = -1

    init() {
        arrowSignature = Self.signature(NSCursor.arrow)
    }

    private func ensurePanel() -> (NSPanel, CALayer, CALayer) {
        if let p = panel, let d = dotLayer, let g = glyphLayer {
            return (p, d, g)
        }
        let size = CGSize(width: 96, height: 96)
        let p = UnconstrainedOverlayPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.sharingType = .none
        p.level = OverlayWindowLevel.pointerLevel
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        p.contentView = view

        let d = CALayer()
        d.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        d.cornerRadius = 4.5
        d.position = CGPoint(x: 48, y: 48)
        d.borderWidth = 1.5
        d.borderColor = NSColor.white.cgColor
        d.backgroundColor = NSColor(white: 0.25, alpha: 0.95).cgColor
        d.shadowOpacity = 0.3
        d.shadowRadius = 1.5
        d.shadowOffset = .zero
        d.actions = ["hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]

        let g = CALayer()
        g.actions = ["hidden": NSNull(), "contents": NSNull(), "frame": NSNull()]
        g.isHidden = true

        view.layer?.addSublayer(d)
        view.layer?.addSublayer(g)

        panel = p
        dotLayer = d
        glyphLayer = g
        lastSignature = ""
        lastScale = 0
        lastCursorSeed = Int32.min
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastAlpha = -1
        return (p, d, g)
    }

    private static func signature(_ c: NSCursor) -> String {
        "\(Int(c.image.size.width))x\(Int(c.image.size.height))@\(Int(c.hotSpot.x)),\(Int(c.hotSpot.y))"
    }

    func update(dt: Double, pointer: CGPoint, screenScale: CGFloat, hideRequested: Bool, typingHidden: Bool) {
        let shouldHide = hideRequested && SystemPointer.isAvailable
        if shouldHide {
            let (p, _, _) = ensurePanel()
            tick += 1
            if tick % 12 == 0 || !shown {
                SystemPointer.hide()
            }
            if !shown {
                p.orderFrontRegardless()
                shown = true
            }
            let bs = max(1.0, screenScale)
            let ox = ((pointer.x - 48) * bs).rounded() / bs
            let oy = ((pointer.y - 48) * bs).rounded() / bs
            let newOrigin = CGPoint(x: ox, y: oy)
            if newOrigin != lastOrigin {
                lastOrigin = newOrigin
                p.setFrameOrigin(newOrigin)
            }
            let targetAlpha: CGFloat = typingHidden ? 0.0 : 1.0
            if targetAlpha != lastAlpha {
                lastAlpha = targetAlpha
                p.alphaValue = targetAlpha
            }

            if let seed = SystemPointer.cursorSeed {
                if seed != lastCursorSeed || abs(screenScale - lastScale) >= 0.01 {
                    let now = CACurrentMediaTime()
                    if seed != lastCursorSeed {
                        if now - rapidSeedWindowStart > 0.25 {
                            rapidSeedWindowStart = now
                            rapidSeedBurstCount = 1
                        } else {
                            rapidSeedBurstCount += 1
                        }
                    }
                    let minInterval: CFTimeInterval = rapidSeedBurstCount >= 4 ? 0.25 : 0.04
                    if (now - lastCursorRefreshTime) >= minInterval || abs(screenScale - lastScale) >= 0.01 {
                        lastCursorSeed = seed
                        lastCursorRefreshTime = now
                        refreshSemanticCursor(scale: screenScale)
                    }
                }
            } else {
                pollAccum += dt
                if pollAccum >= 0.12 {
                    pollAccum = 0
                    refreshSemanticCursor(scale: screenScale)
                }
            }
        } else {
            restore()
        }
    }

    private func refreshSemanticCursor(scale: CGFloat) {
        guard let dotLayer, let glyphLayer else { return }
        autoreleasepool {
            guard let cur = NSCursor.currentSystem else { return }
            let sz = cur.image.size
            let isMagnifiedArrow = (sz.width > 42.0 || sz.height > 42.0)
            let sig = isMagnifiedArrow ? arrowSignature : Self.signature(cur)
            guard sig != lastSignature || scale != lastScale else { return }
            lastSignature = sig
            lastScale = scale

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if sig == arrowSignature {
                glyphLayer.contents = nil
                glyphLayer.isHidden = true
                dotLayer.isHidden = false
            } else {
                var rect = CGRect(origin: .zero, size: sz)
                let hints: [NSImageRep.HintKey: Any] = [
                    .ctm: NSAffineTransform(transform: AffineTransform(scale: scale))
                ]
                glyphLayer.contents = cur.image.cgImage(forProposedRect: &rect, context: nil, hints: hints)
                glyphLayer.contentsScale = scale
                glyphLayer.frame = CGRect(
                    x: 48 - cur.hotSpot.x,
                    y: 48 - (sz.height - cur.hotSpot.y),
                    width: sz.width,
                    height: sz.height
                )
                glyphLayer.isHidden = false
                dotLayer.isHidden = true
            }
            CATransaction.commit()
        }
    }

    func restore() {
        SystemPointer.show()
        if let g = glyphLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            g.contents = nil
            CATransaction.commit()
        }
        if let p = panel {
            p.orderOut(nil)
        }
        panel = nil
        dotLayer = nil
        glyphLayer = nil
        shown = false
        lastSignature = ""
        lastScale = 0
        lastCursorSeed = Int32.min
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastAlpha = -1
    }
}
