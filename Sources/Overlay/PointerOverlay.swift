import AppKit
import CoreGraphics
import QuartzCore

/// 私有 CGS API 全局光标隐藏器（集中隔离于此文件，支持编译开关与运行时开关，退出必恢复）
enum SystemPointer {
    #if !APP_STORE_BUILD
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias VisibleFn = @convention(c) () -> UInt32

    private static var hidden = false
    private static var forceShowBurstCount = 0
    private static var forceShowWindowStart: CFTimeInterval = 0
    private static var backoffUntil: CFTimeInterval = 0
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
        if !hidden {
            if CGDisplayHideCursor(CGMainDisplayID()) == .success {
                hidden = true
            }
        } else if isVisible {
            // 若第三方应用（远控/游戏）持续抢夺光标，1s 内超过 5 次强制回显则退避 1.5s 避免 IPC 抖动与闪烁
            let now = CACurrentMediaTime()
            if now < backoffUntil { return }
            if now - forceShowWindowStart > 1.0 {
                forceShowWindowStart = now
                forceShowBurstCount = 1
            } else {
                forceShowBurstCount += 1
            }
            if forceShowBurstCount >= 5 {
                backoffUntil = now + 1.5
                forceShowBurstCount = 0
                return
            }
            // macOS 切换前台应用时会重新显示箭头，先释放再压制
            CGDisplayShowCursor(CGMainDisplayID())
            CGDisplayHideCursor(CGMainDisplayID())
        }
    }

    static func show() {
        forceShowBurstCount = 0
        backoffUntil = 0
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

/// 阻止 AppKit 在菜单栏区域推回透明光标回显层
private final class UnconstrainedOverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 独立 96×96 pt 光标点 / 语义光标（I-beam / 手型 / 缩放）回显窗
/// 抓取语义光标时使用窗口真实 `backingScaleFactor`，配合 CursorSeed 变化节流刷新
final class PointerOverlay {
    private let panel: NSPanel
    private let dotLayer = CALayer()
    private let glyphLayer = CALayer()

    private var arrowSignature = ""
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
        let size = CGSize(width: 96, height: 96)
        panel = UnconstrainedOverlayPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.sharingType = .none
        panel.level = NSWindow.Level(rawValue: 2002)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let view = NSView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        panel.contentView = view

        dotLayer.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        dotLayer.cornerRadius = 4.5
        dotLayer.position = CGPoint(x: 48, y: 48)
        dotLayer.borderWidth = 1.5
        dotLayer.borderColor = NSColor.white.cgColor
        dotLayer.backgroundColor = NSColor(white: 0.25, alpha: 0.95).cgColor
        dotLayer.shadowOpacity = 0.3
        dotLayer.shadowRadius = 1.5
        dotLayer.shadowOffset = .zero
        dotLayer.actions = ["hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]

        glyphLayer.actions = ["hidden": NSNull(), "contents": NSNull(), "frame": NSNull()]
        glyphLayer.isHidden = true

        view.layer?.addSublayer(dotLayer)
        view.layer?.addSublayer(glyphLayer)
        arrowSignature = Self.signature(NSCursor.arrow)
    }

    private static func signature(_ c: NSCursor) -> String {
        "\(Int(c.image.size.width))x\(Int(c.image.size.height))@\(Int(c.hotSpot.x)),\(Int(c.hotSpot.y))"
    }

    func update(dt: Double, pointer: CGPoint, screenScale: CGFloat, hideRequested: Bool, typingHidden: Bool) {
        let shouldHide = hideRequested && SystemPointer.isAvailable
        if shouldHide {
            tick += 1
            if tick % 12 == 0 || !shown {
                SystemPointer.hide()
            }
            if !shown {
                panel.orderFrontRegardless()
                shown = true
            }
            let bs = max(1.0, screenScale)
            let ox = ((pointer.x - 48) * bs).rounded() / bs
            let oy = ((pointer.y - 48) * bs).rounded() / bs
            let newOrigin = CGPoint(x: ox, y: oy)
            if newOrigin != lastOrigin {
                lastOrigin = newOrigin
                panel.setFrameOrigin(newOrigin)
            }
            let targetAlpha: CGFloat = typingHidden ? 0.0 : 1.0
            if targetAlpha != lastAlpha {
                lastAlpha = targetAlpha
                panel.alphaValue = targetAlpha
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
                    // 正常光标切换仅需 0.04s 响应；macOS 摇鼠放大动画（0.25s 内 seed 变化 >= 4 次）拉长至 0.25s 节流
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
        autoreleasepool {
            guard let cur = NSCursor.currentSystem else { return }
            let sz = cur.image.size
            // 超过 42pt 的系统光标为 macOS「摇动鼠标指针以定位」放大箭头，按默认箭头显示圆点以防闪现与大位图拷贝
            let isMagnifiedArrow = (sz.width > 42.0 || sz.height > 42.0)
            let sig = isMagnifiedArrow ? arrowSignature : Self.signature(cur)
            guard sig != lastSignature || scale != lastScale else { return }
            lastSignature = sig
            lastScale = scale

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if sig == arrowSignature {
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
        if shown {
            panel.orderOut(nil)
            shown = false
        }
        lastAlpha = -1
    }
}
