import AppKit
import CoreGraphics

/// 按需创建的独立毛线球透明浮窗（仅命中球体区域接管左键拖拽/右键收起，静止时 0 重绘）
final class YarnPanel {
    let physics = YarnPhysics()
    private var panel: NSPanel?
    private var view: YarnView?
    private let panelSize: CGFloat = 180.0
    private var lastOrderedAboveCat: Bool?
    private var lastRelativeWindowNumber = 0

    var isPresent: Bool { panel != nil }
    var isMoving: Bool { physics.moving }

    func toggle(at pos: CGPoint, scale: Float) {
        if isPresent {
            dismiss()
        } else {
            spawn(at: pos, scale: scale)
        }
    }

    func spawn(at pos: CGPoint, scale: Float) {
        if panel == nil {
            let sz = CGSize(width: panelSize, height: panelSize)
            let w = NSPanel(
                contentRect: CGRect(origin: .zero, size: sz),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = false
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            w.animationBehavior = .none
            w.sharingType = .none
            w.level = NSWindow.Level(rawValue: 2000)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

            let yv = YarnView(frame: CGRect(origin: .zero, size: sz))
            yv.owner = self
            w.contentView = yv
            panel = w
            view = yv
        }
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        physics.spawn(at: pos, scale: scale)
        placeWindow()
        panel?.orderFrontRegardless()
        view?.needsDisplay = true
    }

    func dismiss() {
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        physics.dismiss()
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }

    func step(dt: Double, pointer: CGPoint, leftHeld: Bool, scale: Float, catPos: CGPoint, catWindowNumber: Int, visibleScreenFrames: [CGRect]) {
        guard let panel, let view else { return }
        physics.scale = scale
        let wasMoving = physics.moving
        physics.step(dt: dt, pointer: pointer, leftHeld: leftHeld, screens: visibleScreenFrames)

        if wasMoving || physics.moving {
            placeWindow()
            view.needsDisplay = true
        }
        // 按 Y（地面深度）动态排序毛线球与猫的前后遮挡，仅在相对关系变化时调用 WindowServer order
        let shouldBeAbove = physics.center.y < catPos.y
        if lastOrderedAboveCat != shouldBeAbove || lastRelativeWindowNumber != catWindowNumber {
            lastOrderedAboveCat = shouldBeAbove
            lastRelativeWindowNumber = catWindowNumber
            panel.order(shouldBeAbove ? .above : .below, relativeTo: catWindowNumber)
        }
    }

    private func placeWindow() {
        guard let panel else { return }
        panel.setFrameOrigin(CGPoint(
            x: physics.center.x - panelSize * 0.5,
            y: physics.center.y - panelSize * 0.5
        ))
    }
}

private final class YarnView: NSView {
    weak var owner: YarnPanel?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let owner else { return nil }
        let r = CGFloat(owner.physics.radius) + 8.0
        let cx = bounds.midX
        let cy = bounds.midY + CGFloat(owner.physics.height) * 0.35
        return hypot(point.x - cx, point.y - cy) <= r ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        owner?.physics.grabbed = true
        owner?.physics.velocity = .zero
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

        let stickerCol = NSColor(red: 0xF6 / 255.0, green: 0xF6 / 255.0, blue: 0xF3 / 255.0, alpha: 1).cgColor
        let yarnGold = NSColor(red: 0xE9 / 255.0, green: 0xB5 / 255.0, blue: 0x3A / 255.0, alpha: 1).cgColor
        let yarnDark = NSColor(red: 0xB9 / 255.0, green: 0x87 / 255.0, blue: 0x17 / 255.0, alpha: 1).cgColor

        // 1. 6 层叠加柔和椭圆地面投影
        let shadowScale = max(0.55, 1.0 - CGFloat(ph.height) / 160.0)
        for i in 0..<6 {
            let spread = CGFloat(i) * 2.2
            let w = (r * 2.0 + spread) * shadowScale
            let h = (r * 0.65 + spread * 0.4) * shadowScale
            ctx.setFillColor(NSColor(white: 0, alpha: 0.03).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - w * 0.5 + 2, y: bounds.midY - r - h * 0.35, width: w, height: h))
        }

        // 2. 15 节拖尾毛线（白粗底 + 黄线）
        if ph.tail.count >= 2 {
            let tailPath = CGMutablePath()
            let ox = cx - ph.center.x
            let oy = bounds.midY - ph.center.y
            let pts = ph.tail.map { CGPoint(x: $0.x + ox, y: $0.y + oy) }
            tailPath.move(to: pts[0])
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                tailPath.addQuadCurve(to: mid, control: pts[i])
            }
            if let last = pts.last { tailPath.addLine(to: last) }

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(tailPath)
            ctx.setStrokeColor(stickerCol)
            ctx.setLineWidth(7.0)
            ctx.strokePath()

            ctx.addPath(tailPath)
            ctx.setStrokeColor(yarnGold)
            ctx.setLineWidth(2.2)
            ctx.strokePath()
        }

        // 3. 贴纸白底球体 + 金黄毛线球 + 3D 缠绕纹
        let whiteR = r + 3.4
        ctx.setFillColor(stickerCol)
        ctx.fillEllipse(in: CGRect(x: cx - whiteR, y: cy - whiteR, width: whiteR * 2, height: whiteR * 2))

        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy)
        ctx.rotate(by: CGFloat(ph.spin))
        ctx.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ctx.clip()
        ctx.setFillColor(yarnGold)
        ctx.fill(CGRect(x: -r, y: -r, width: r * 2, height: r * 2))

        ctx.setStrokeColor(yarnDark)
        ctx.setLineWidth(1.2)
        for (ang, count) in [(0.5, 5), (-1.0, 4), (2.2, 4)] as [(CGFloat, Int)] {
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
