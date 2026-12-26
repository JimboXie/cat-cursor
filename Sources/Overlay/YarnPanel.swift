import AppKit
import CoreGraphics

/// 阻止 AppKit 将毛线球推离菜单栏或边缘
private final class UnconstrainedYarnPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// 按需创建的独立毛线球透明浮窗（与猫本体同层 2001，仅命中球体区域接管左键拖拽/右键收起，静止时 0 重绘）
final class YarnPanel {
    let physics = YarnPhysics()
    private var panel: NSPanel?
    private var view: YarnView?
    private let panelSize: CGFloat = 180.0
    private var lastOrderedAboveCat: Bool?
    private var lastRelativeWindowNumber = 0
    private var lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastScale: CGFloat = 0

    var isPresent: Bool { panel != nil }
    var isMoving: Bool { physics.moving }
    var windowLevelRawForTest: Int { panel?.level.rawValue ?? OverlayWindowLevel.catAndYarn }

    func toggle(at pos: CGPoint, scale: Float, screenScale: CGFloat = 2.0) {
        if isPresent {
            dismiss()
        } else {
            spawn(at: pos, scale: scale, screenScale: screenScale)
        }
    }

    func spawn(at pos: CGPoint, scale: Float, screenScale: CGFloat = 2.0) {
        if panel == nil {
            let sz = CGSize(width: panelSize, height: panelSize)
            let w = UnconstrainedYarnPanel(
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
            w.level = OverlayWindowLevel.catAndYarnLevel
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

            let yv = YarnView(frame: CGRect(origin: .zero, size: sz))
            yv.wantsLayer = true
            yv.owner = self
            w.contentView = yv
            panel = w
            view = yv
        }
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastScale = max(1.0, screenScale)
        view?.layer?.contentsScale = lastScale
        physics.spawn(at: pos, scale: scale)
        placeWindow(screenScale: lastScale)
        panel?.orderFrontRegardless()
        view?.needsDisplay = true
    }

    func dismiss() {
        lastOrderedAboveCat = nil
        lastRelativeWindowNumber = 0
        lastOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        physics.dismiss()
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }

    func step(dt: Double, pointer: CGPoint, leftHeld: Bool, scale: Float, screenScale: CGFloat, catPos: CGPoint, catWindowNumber: Int, visibleScreenFrames: [CGRect]) {
        guard let panel, let view else { return }
        physics.scale = scale
        let bs = max(1.0, screenScale)
        if abs(bs - lastScale) >= 0.01 {
            lastScale = bs
            view.layer?.contentsScale = bs
            view.needsDisplay = true
        }
        let wasMoving = physics.moving
        physics.step(dt: dt, pointer: pointer, leftHeld: leftHeld, screens: visibleScreenFrames)

        if wasMoving || physics.moving {
            placeWindow(screenScale: bs)
            view.needsDisplay = true
        }
        // 按 Y（地面深度）动态排序毛线球与猫的前后遮挡（同属 level 2001）
        let shouldBeAbove = physics.center.y < catPos.y
        if lastOrderedAboveCat != shouldBeAbove || lastRelativeWindowNumber != catWindowNumber {
            lastOrderedAboveCat = shouldBeAbove
            lastRelativeWindowNumber = catWindowNumber
            panel.order(shouldBeAbove ? .above : .below, relativeTo: catWindowNumber)
        }
    }

    private func placeWindow(screenScale: CGFloat) {
        guard let panel else { return }
        let bs = max(1.0, screenScale)
        let nx = ((physics.center.x - panelSize * 0.5) * bs).rounded() / bs
        let ny = ((physics.center.y - panelSize * 0.5) * bs).rounded() / bs
        let next = CGPoint(x: nx, y: ny)
        guard next != lastOrigin else { return }
        lastOrigin = next
        panel.setFrameOrigin(next)
    }
}

private final class YarnView: NSView {
    weak var owner: YarnPanel?

    // 静态缓存配色与路径容器，消除每次重绘的 NSColor 与 tail.map 堆分配
    private static let stickerCol = NSColor(red: 0xF6 / 255.0, green: 0xF6 / 255.0, blue: 0xF3 / 255.0, alpha: 1).cgColor
    private static let yarnGold = NSColor(red: 0xE9 / 255.0, green: 0xB5 / 255.0, blue: 0x3A / 255.0, alpha: 1).cgColor
    private static let yarnDark = NSColor(red: 0xB9 / 255.0, green: 0x87 / 255.0, blue: 0x17 / 255.0, alpha: 1).cgColor
    private static let shadowCol = NSColor(white: 0, alpha: 0.03).cgColor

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

        // 1. 6 层叠加柔和椭圆地面投影
        let shadowScale = max(0.55, 1.0 - CGFloat(ph.height) / 160.0)
        ctx.setFillColor(Self.shadowCol)
        for i in 0..<6 {
            let spread = CGFloat(i) * 2.2
            let w = (r * 2.0 + spread) * shadowScale
            let h = (r * 0.65 + spread * 0.4) * shadowScale
            ctx.fillEllipse(in: CGRect(x: cx - w * 0.5 + 2, y: bounds.midY - r - h * 0.35, width: w, height: h))
        }

        // 2. 15 节拖尾毛线（直接遍历坐标写入路径，零临时数组分配）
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

        // 3. 贴纸白底球体 + 金黄毛线球 + 3D 缠绕纹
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
