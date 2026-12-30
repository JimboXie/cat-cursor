import CoreGraphics
import Foundation

/// 毛线球物理仿真（含 15 节拖尾、地面阻尼、多屏弹性反弹与拍击冲量）
final class YarnPhysics {
    static let tailCount = 15
    static let maxSpeed: Float = 1500.0
    static let gravity: Float = 1500.0
    static let wallBounce: Float = 0.72
    static let floorBounce: Float = 0.42
    static let frictionExp: Float = 1.05
    static let groundDrag: Float = 46.0
    static let grabMoveThresholdPt: Float = 5.0
    static let grabHoldThresholdSec: Double = 0.14
    static let shortTapMaxSec: Double = 0.16
    static let pawHitCooldownSec: Double = 0.12

    var active = false
    var center = CGPoint.zero       // 屏幕坐标（Cocoa Y 向上）
    var velocity = CGVector.zero    // pt/s
    var height: Float = 0           // 离地高度 (>= 0)
    var vy: Float = 0               // 垂直速度
    var spin: Float = 0
    var scale: Float = 1.16
    var grabbed = false
    var tail: [CGPoint] = []
    var onShortTap: ((CGPoint) -> Void)?
    private(set) var justHitByPaw = false
    var isPointerInteracting: Bool { grabbed || pendingGrab }

    private var lastPointer: CGPoint?
    private var clockSec: Double = 0
    private var lastPawHitClock: Double = -10
    private var pendingGrab = false
    private var pendingGrabClock: Double = 0
    private var pendingPressPos = CGPoint.zero
    private var grabOffset = CGVector.zero

    var radius: Float { 17.0 * scale }
    var moving: Bool {
        active && (grabbed || height > 0.5 || abs(vy) > 1.0 || hypot(Float(velocity.dx), Float(velocity.dy)) > 3.0)
    }

    func spawn(at pos: CGPoint, scale: Float) {
        self.scale = scale
        active = true
        center = pos
        let dirX: CGFloat = Bool.random() ? 1 : -1
        velocity = CGVector(dx: dirX * CGFloat.random(in: 380...620), dy: CGFloat.random(in: -220...260))
        height = 18
        vy = 220
        grabbed = false
        spin = 0
        lastPointer = nil
        pendingGrab = false
        pendingGrabClock = 0
        pendingPressPos = .zero
        grabOffset = .zero
        justHitByPaw = false
        lastPawHitClock = -10
        resetTail()
    }

    func dismiss() {
        active = false
        grabbed = false
        velocity = .zero
        height = 0
        vy = 0
        pendingGrab = false
        pendingGrabClock = 0
        pendingPressPos = .zero
        grabOffset = .zero
        justHitByPaw = false
        lastPawHitClock = -10
        tail.removeAll()
    }

    /// 记录左键按下但不立即抓起，避免短促单击被误判为抓取并把刚拍飞的球拉回
    func beginPointerPress(at screenPos: CGPoint) {
        guard active else { return }
        let speed = hypot(Float(velocity.dx), Float(velocity.dy))
        if (clockSec - lastPawHitClock) < Self.pawHitCooldownSec || speed > 260.0 {
            pendingGrab = false
            return
        }
        pendingGrab = true
        pendingGrabClock = clockSec
        pendingPressPos = screenPos
        grabOffset = CGVector(dx: center.x - screenPos.x, dy: center.y - screenPos.y)
    }

    func endPointerPress(at screenPos: CGPoint? = nil) {
        guard pendingGrab else { return }
        let held = clockSec - pendingGrabClock
        let targetPos = screenPos ?? pendingPressPos
        let moved = hypot(Float(targetPos.x - pendingPressPos.x), Float(targetPos.y - pendingPressPos.y))
        pendingGrab = false
        if held < Self.shortTapMaxSec && moved < Self.grabMoveThresholdPt {
            onShortTap?(targetPos)
        }
    }

    func consumeJustHitByPaw() -> Bool {
        guard justHitByPaw else { return false }
        justHitByPaw = false
        return true
    }

    private func resetTail() {
        let r = CGFloat(radius)
        tail = (0..<Self.tailCount).map { i in
            CGPoint(x: center.x + r * 0.6 + CGFloat(i) * r * 0.24, y: center.y - r * 0.45)
        }
    }

    func hitByPaw(side: PawSide, from catPos: CGPoint, catHeading: Float) -> Bool {
        guard active && !grabbed && !pendingGrab else { return false }
        guard (clockSec - lastPawHitClock) >= Self.pawHitCooldownSec else { return false }
        let dist = Float(hypot(center.x - catPos.x, center.y - catPos.y))
        let hitRad = radius + 26.0 * scale + 28.0 * scale
        guard dist <= hitRad else { return false }
        pendingGrab = false
        lastPawHitClock = clockSec
        justHitByPaw = true
        let both = (side == .both)
        let impulse = (760.0 + 160.0 * scale) * (both ? 1.4 : 1.0)
        var dx = Float(center.x - catPos.x)
        var dy = Float(center.y - catPos.y)
        let l = hypot(dx, dy)
        if l < 2.0 {
            dx = sin(catHeading)
            dy = -cos(catHeading)
        } else {
            dx /= l; dy /= l
        }
        velocity.dx = CGFloat(dx * impulse)
        velocity.dy = CGFloat(dy * impulse)
        vy = 210.0
        clampSpeed()
        return true
    }

    private func clampSpeed() {
        let sp = Float(hypot(velocity.dx, velocity.dy))
        if sp > Self.maxSpeed {
            let k = CGFloat(Self.maxSpeed / sp)
            velocity.dx *= k
            velocity.dy *= k
        }
    }

    /// 计算点到矩形边界的 clamped 最短距离（消除大小错位屏越界按中心距错选邻屏传送）
    private static func distanceToRect(_ pt: CGPoint, _ rect: CGRect) -> CGFloat {
        let cx = min(max(pt.x, rect.minX), rect.maxX)
        let cy = min(max(pt.y, rect.minY), rect.maxY)
        return hypot(pt.x - cx, pt.y - cy)
    }

    func step(dt rawDt: Double, pointer: CGPoint, leftHeld: Bool, screens: [CGRect]) {
        step(dt: rawDt, pointer: pointer, leftHeld: leftHeld, screenBounds: screens.map { (frame: $0, visibleFrame: $0) })
    }

    func step(dt rawDt: Double, pointer: CGPoint, leftHeld: Bool, screenBounds: [(frame: CGRect, visibleFrame: CGRect)]) {
        guard active else { return }
        let dt = Float(min(0.05, max(0.001, rawDt)))
        let d = CGFloat(dt)
        clockSec += Double(dt)

        let pv: CGVector
        if let lp = lastPointer {
            pv = CGVector(dx: (pointer.x - lp.x) / d, dy: (pointer.y - lp.y) / d)
        } else {
            pv = .zero
        }
        lastPointer = pointer

        if pendingGrab {
            if !leftHeld {
                let held = clockSec - pendingGrabClock
                let moved = hypot(Float(pointer.x - pendingPressPos.x), Float(pointer.y - pendingPressPos.y))
                pendingGrab = false
                if held < Self.shortTapMaxSec && moved < Self.grabMoveThresholdPt {
                    onShortTap?(pointer)
                }
            } else {
                let moved = hypot(Float(pointer.x - pendingPressPos.x), Float(pointer.y - pendingPressPos.y))
                if moved >= Self.grabMoveThresholdPt || (clockSec - pendingGrabClock) >= Self.grabHoldThresholdSec {
                    pendingGrab = false
                    grabbed = true
                    velocity = .zero
                    var ox = center.x - pointer.x
                    var oy = center.y - pointer.y
                    let cap = CGFloat(radius * 1.2)
                    let ol = hypot(ox, oy)
                    if ol > cap && ol > 0.001 {
                        ox *= cap / ol
                        oy *= cap / ol
                    }
                    grabOffset = CGVector(dx: ox, dy: oy)
                }
            }
        }

        if grabbed {
            if leftHeld {
                let smoothAlpha = CGFloat(1.0 - exp(-26.0 * dt))
                velocity.dx += (pv.dx - velocity.dx) * smoothAlpha
                velocity.dy += (pv.dy - velocity.dy) * smoothAlpha
                let offDecay = CGFloat(exp(-18.0 * dt))
                grabOffset.dx *= offDecay
                grabOffset.dy *= offDecay
                let targetCenter = CGPoint(x: pointer.x + grabOffset.dx, y: pointer.y + grabOffset.dy)
                spin -= Float(targetCenter.x - center.x) / max(radius, 1.0)
                center = targetCenter
                height += (24.0 - height) * (1.0 - exp(-12.0 * dt))
                vy = 0
            } else {
                grabbed = false
                grabOffset = .zero
                vy = max(120, Float(hypot(velocity.dx, velocity.dy)) * 0.15)
                clampSpeed()
            }
        } else {
            // 光标高速划过推撞毛线球
            let ox = Float(center.x - pointer.x)
            let oy = Float(center.y - pointer.y)
            let dd = hypot(ox, oy)
            let sp = Float(hypot(pv.dx, pv.dy))
            if !leftHeld && dd < radius + 8.0 && sp > 360.0 {
                let n = max(dd, 1.0)
                let push = min(900.0, sp * 1.12 * 0.55)
                velocity.dx = CGFloat(ox / n * push * 0.45 + Float(pv.dx) / sp * push * 0.75)
                velocity.dy = CGFloat(oy / n * push * 0.45 + Float(pv.dy) / sp * push * 0.75)
                if sp > 500.0 { vy = max(vy, 90.0) }
                clampSpeed()
            }

            // 垂直重力与地面弹跳
            if height > 0 || vy > 0 {
                vy -= Self.gravity * dt
                height += vy * dt
                if height <= 0 {
                    height = 0
                    if vy < -90.0 {
                        vy = -vy * Self.floorBounce
                    } else {
                        vy = 0
                    }
                }
            }

            // 水平移动与地面阻尼
            center.x += velocity.dx * d
            center.y += velocity.dy * d
            spin -= Float(velocity.dx) * dt / max(radius, 1.0)

            let curSp = Float(hypot(velocity.dx, velocity.dy))
            if curSp > 0.1 {
                let damp = curSp * exp(-Self.frictionExp * dt) - Self.groundDrag * dt
                if damp <= 2.5 && height == 0 {
                    velocity = .zero
                } else {
                    let k = CGFloat(max(0, damp) / curSp)
                    velocity.dx *= k
                    velocity.dy *= k
                }
            }

            // 多屏物理接缝穿透 + 可见区弹性反弹（以物理 frame 判共享边，免疫菜单栏/Dock 间隙）
            if let cur = screenBounds.first(where: { $0.frame.contains(center) })
                ?? screenBounds.min(by: { Self.distanceToRect(center, $0.frame) < Self.distanceToRect(center, $1.frame) }) {
                let rCG = CGFloat(radius)
                let b = cur.visibleFrame.insetBy(dx: rCG, dy: rCG)
                let hasLeftNeighbor = screenBounds.contains { other in
                    other.frame != cur.frame
                        && abs(other.frame.maxX - cur.frame.minX) <= 4.0
                        && center.y >= other.visibleFrame.minY + rCG
                        && center.y <= other.visibleFrame.maxY - rCG
                }
                let hasRightNeighbor = screenBounds.contains { other in
                    other.frame != cur.frame
                        && abs(other.frame.minX - cur.frame.maxX) <= 4.0
                        && center.y >= other.visibleFrame.minY + rCG
                        && center.y <= other.visibleFrame.maxY - rCG
                }
                let hasBottomNeighbor = screenBounds.contains { other in
                    other.frame != cur.frame
                        && abs(other.frame.maxY - cur.frame.minY) <= 4.0
                        && center.x >= other.visibleFrame.minX + rCG
                        && center.x <= other.visibleFrame.maxX - rCG
                }
                let hasTopNeighbor = screenBounds.contains { other in
                    other.frame != cur.frame
                        && abs(other.frame.minY - cur.frame.maxY) <= 4.0
                        && center.x >= other.visibleFrame.minX + rCG
                        && center.x <= other.visibleFrame.maxX - rCG
                }
                if center.x < b.minX && !hasLeftNeighbor { center.x = b.minX; velocity.dx = abs(velocity.dx) * CGFloat(Self.wallBounce) }
                if center.x > b.maxX && !hasRightNeighbor { center.x = b.maxX; velocity.dx = -abs(velocity.dx) * CGFloat(Self.wallBounce) }
                if center.y < b.minY && !hasBottomNeighbor { center.y = b.minY; velocity.dy = abs(velocity.dy) * CGFloat(Self.wallBounce) }
                if center.y > b.maxY && !hasTopNeighbor { center.y = b.maxY; velocity.dy = -abs(velocity.dy) * CGFloat(Self.wallBounce) }
            }
        }

        // 15 节毛线拖尾距离约束（首段 0.55r，其余 0.24r）
        if tail.count != Self.tailCount { resetTail() }
        let rCG = CGFloat(radius)
        let anchor = CGPoint(x: center.x + cos(CGFloat(spin)) * rCG * 0.65, y: center.y + CGFloat(height) * 0.3 + sin(CGFloat(spin)) * rCG * 0.25 - rCG * 0.55)
        tail[0] = anchor
        for i in 1..<Self.tailCount {
            let segLen = (i == 1) ? rCG * 0.55 : rCG * 0.24
            let pPrev = tail[i - 1]
            var pCur = tail[i]
            // 拖尾轻微下垂重力
            pCur.y -= CGFloat(120.0 * dt) * 0.08
            let dx = pCur.x - pPrev.x
            let dy = pCur.y - pPrev.y
            let dist = hypot(dx, dy)
            if dist > 0.001 {
                pCur.x = pPrev.x + dx / dist * segLen
                pCur.y = pPrev.y + dy / dist * segLen
            }
            tail[i] = pCur
        }
    }
}
