import AppKit
import CoreGraphics

/// 按需创建的独立毛线球透明浮窗（继承 OverlayPanelBase，与猫同层 2001，收起即脱离视图树销毁）
final class YarnPanel {
    static let maxRenderInterval: Double = 1.0 / 60.0

    let physics = YarnPhysics()
    var onShortTap: ((CGPoint) -> Void)?
    private var panel: OverlayPanelBase?
    private var view: YarnView?
    private var panelSize: CGFloat = 180.0
    private var lastOrderedAboveCat: Bool?
    private var lastRelativeWindowNumber = 0
    private var lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var pendingOrigin: CGPoint?
    private var lastScale: CGFloat = 0
    private var renderAccum: Double = 0
    private var lastWasMoving = false
    private(set) var renderCountForTest: Int = 0

    private static func targetPanelSide(for scale: Float) -> CGFloat {
        max(180.0, (250.0 * CGFloat(scale / 1.16)).rounded(.up))
    }

    init() {
        physics.onShortTap = { [weak self] pos in
            self?.onShortTap?(pos)
        }
    }

    var isPresent: Bool { panel != nil }
    var isMoving: Bool { physics.moving }
    var windowLevelRawForTest: Int { panel?.level.rawValue ?? OverlayWindowLevel.catAndYarn }
    var windowOriginForTest: CGPoint { lastOrigin }
    var panelSizeForTest: CGFloat { panelSize }
    var hasPendingPlacementForTest: Bool { pendingOrigin != nil }

    /// 供全局点击拦截判定是否按在毛线球热区内（防止左键按下瞬间提前触发宠物拍球截胡长按）
    func hitTestsScreenPoint(_ screenPt: CGPoint) -> Bool {
        guard isPresent, physics.active else { return false }
        let r = CGFloat(physics.radius) + 8.0
        let cx = physics.center.x
        let cy = physics.center.y + CGFloat(physics.height) * 0.35
        return hypot(screenPt.x - cx, screenPt.y - cy) <= r
    }

    func toggle(at pos: CGPoint, scale: Float, screenScale: CGFloat = 2.0) {
        if isPresent {
            dismiss()
        } else {
            spawn(at: pos, scale: scale, screenScale: screenScale)
        }
    }

    func spawn(at pos: CGPoint, scale: Float, screenScale: CGFloat = 2.0) {
        let side = Self.targetPanelSide(for: scale)
        panelSize = side
        let sz = CGSize(width: side, height: side)
        if panel == nil {
            let w = OverlayPanelBase(size: sz, level: OverlayWindowLevel.catAndYarnLevel, ignoresMouseEvents: false)
            let yv = YarnView(frame: CGRect(origin: .zero, size: sz))
            yv.wantsLayer = true
            yv.owner = self
            w.contentView = yv
            panel = w
            view = yv
        } else {
            panel?.setContentSize(sz)
            view?.frame = CGRect(origin: .zero, size: sz)
        }
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        pendingOrigin = nil
        lastScale = max(1.0, screenScale)
        renderAccum = 0
        renderCountForTest = 0
        view?.layer?.contentsScale = lastScale
        physics.spawn(at: pos, scale: scale)
        lastWasMoving = physics.moving
        placeWindow(screenScale: lastScale)
        panel?.orderFrontRegardless()
        view?.needsDisplay = true
    }

    func dismiss() {
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        pendingOrigin = nil
        renderAccum = 0
        lastWasMoving = false
        renderCountForTest = 0
        physics.dismiss()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        view = nil
    }

    func step(dt: Double, pointer: CGPoint, leftHeld: Bool, scale: Float, screenScale: CGFloat, catPos: CGPoint, catWindowNumber: Int, screenBounds: [(frame: CGRect, visibleFrame: CGRect)], deferDepthOrder: Bool = false, deferPlacement: Bool = false) {
        guard let panel, let view else { return }
        physics.scale = scale
        let side = Self.targetPanelSide(for: scale)
        var needsPlace = false
        if abs(side - panelSize) > 0.5 {
            panelSize = side
            let sz = CGSize(width: side, height: side)
            panel.setContentSize(sz)
            view.frame = CGRect(origin: .zero, size: sz)
            lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
            pendingOrigin = nil
            needsPlace = true
        }
        let bs = max(1.0, screenScale)
        let scaleChanged = abs(bs - lastScale) >= 0.01
        if scaleChanged {
            lastScale = bs
            view.layer?.contentsScale = bs
        }
        let wasMoving = physics.moving
        physics.step(dt: dt, pointer: pointer, leftHeld: leftHeld, screenBounds: screenBounds)
        let nowMoving = physics.moving
        let justStarted = !lastWasMoving && nowMoving
        let justStopped = (lastWasMoving || wasMoving) && !nowMoving
        lastWasMoving = nowMoving
        if nowMoving || wasMoving {
            renderAccum += dt
        } else {
            renderAccum = 0
        }
        let throttleDue = (wasMoving || nowMoving) && renderAccum >= Self.maxRenderInterval * 0.92
        let hitImmediate = physics.consumeJustHitByPaw()
        let needDraw = needsPlace || scaleChanged || justStarted || justStopped || throttleDue || hitImmediate
        let needMove = needDraw || physics.grabbed
        if needMove {
            let next = computedOrigin(screenScale: bs)
            if deferPlacement {
                pendingOrigin = next
            } else {
                pendingOrigin = nil
                applyWindowOrigin(next)
            }
        }
        if needDraw {
            renderAccum = 0
            view.needsDisplay = true
            renderCountForTest += 1
        }
        if !deferDepthOrder {
            syncDepthOrder(catPos: catPos, catWindowNumber: catWindowNumber)
        }
    }

    /// 必须在禁用隐式动画的 `CATransaction` 内调用（与 `CatPanel` 同帧原子提交球窗位置）
    func commitPendingPlacement() {
        guard let next = pendingOrigin else { return }
        pendingOrigin = nil
        applyWindowOrigin(next)
    }

    func commitPendingPlacementIfNeeded() {
        guard pendingOrigin != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        commitPendingPlacement()
        CATransaction.commit()
    }

    func syncDepthOrder(catPos: CGPoint, catWindowNumber: Int) {
        guard let panel else { return }
        let shouldBeAbove = physics.center.y < catPos.y
        if lastOrderedAboveCat != shouldBeAbove || lastRelativeWindowNumber != catWindowNumber {
            lastOrderedAboveCat = shouldBeAbove
            lastRelativeWindowNumber = catWindowNumber
            panel.order(shouldBeAbove ? .above : .below, relativeTo: catWindowNumber)
        }
    }

    private func computedOrigin(screenScale: CGFloat) -> CGPoint {
        let bs = max(1.0, screenScale)
        let nx = ((physics.center.x - panelSize * 0.5) * bs).rounded() / bs
        let ny = ((physics.center.y - panelSize * 0.5) * bs).rounded() / bs
        return CGPoint(x: nx, y: ny)
    }

    private func applyWindowOrigin(_ next: CGPoint) {
        guard let panel, next != lastOrigin else { return }
        lastOrigin = next
        panel.setFrameOrigin(next)
    }

    private func placeWindow(screenScale: CGFloat) {
        applyWindowOrigin(computedOrigin(screenScale: screenScale))
    }
}

private final class YarnView: NSView {
    weak var owner: YarnPanel?

    private static let stickerCol = NSColor(red: 0xF6 / 255.0, green: 0xF6 / 255.0, blue: 0xF3 / 255.0, alpha: 1).cgColor
    private static let yarnGold = NSColor(red: 0xE9 / 255.0, green: 0xB5 / 255.0, blue: 0x3A / 255.0, alpha: 1).cgColor
    private static let yarnDark = NSColor(red: 0xB9 / 255.0, green: 0x87 / 255.0, blue: 0x17 / 255.0, alpha: 1).cgColor
    private static let shadowCol = NSColor(white: 0, alpha: 0.03).cgColor
    private static let stripeGroups: [(CGFloat, Int)] = [(0.5, 5), (-1.0, 4), (2.2, 4)]

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let owner else { return nil }
        let r = CGFloat(owner.physics.radius) + 8.0
        let cx = bounds.midX
        let cy = bounds.midY + CGFloat(owner.physics.height) * 0.35
        return hypot(point.x - cx, point.y - cy) <= r ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        owner?.physics.beginPointerPress(at: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        owner?.physics.endPointerPress(at: NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) {
        owner?.dismiss()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner, owner.physics.active,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let ph = owner.physics
        let r = CGFloat(ph.radius)
        let cx = bounds.midX
        let cy = bounds.midY + CGFloat(ph.height) * 0.35

        let shadowScale = max(0.55, 1.0 - CGFloat(ph.height) / 160.0)
        ctx.setFillColor(Self.shadowCol)
        for i in 0..<6 {
            let spread = CGFloat(i) * 2.2
            let w = (r * 2.0 + spread) * shadowScale
            let h = (r * 0.65 + spread * 0.4) * shadowScale
            ctx.fillEllipse(in: CGRect(x: cx - w * 0.5 + 2, y: bounds.midY - r - h * 0.35, width: w, height: h))
        }

        let tCount = ph.tail.count
        if tCount >= 2 {
            let tailPath = CGMutablePath()
            let ox = cx - ph.center.x
            let oy = bounds.midY - ph.center.y
            tailPath.move(to: CGPoint(x: ph.tail[0].x + ox, y: ph.tail[0].y + oy))
            for i in 1..<(tCount - 1) {
                let p1x = ph.tail[i].x + ox, p1y = ph.tail[i].y + oy
                let p2x = ph.tail[i + 1].x + ox, p2y = ph.tail[i + 1].y + oy
                tailPath.addQuadCurve(to: CGPoint(x: (p1x + p2x) * 0.5, y: (p1y + p2y) * 0.5), control: CGPoint(x: p1x, y: p1y))
            }
            let last = ph.tail[tCount - 1]
            tailPath.addLine(to: CGPoint(x: last.x + ox, y: last.y + oy))

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(tailPath)
            ctx.setStrokeColor(Self.stickerCol)
            ctx.setLineWidth(7.0)
            ctx.strokePath()

            ctx.addPath(tailPath)
            ctx.setStrokeColor(Self.yarnGold)
            ctx.setLineWidth(2.2)
            ctx.strokePath()
        }

        let whiteR = r + 3.4
        ctx.setFillColor(Self.stickerCol)
        ctx.fillEllipse(in: CGRect(x: cx - whiteR, y: cy - whiteR, width: whiteR * 2, height: whiteR * 2))

        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: CGFloat(ph.spin))
        ctx.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ctx.clip()
        ctx.setFillColor(Self.yarnGold)
        ctx.fill(CGRect(x: -r, y: -r, width: r * 2, height: r * 2))

        ctx.setStrokeColor(Self.yarnDark)
        ctx.setLineWidth(1.2)
        for (ang, count) in Self.stripeGroups {
            ctx.saveGState()
            ctx.rotate(by: ang)
            for i in 0..<count {
                let y = -r * 0.45 + CGFloat(i) * (r * 0.22)
                ctx.move(to: CGPoint(x: -r, y: y - 3))
                ctx.addQuadCurve(to: CGPoint(x: r, y: y - 2), control: CGPoint(x: 0, y: y + 7))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}
