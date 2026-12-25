import Foundation
import CoreGraphics

enum PawSide {
    case left, right, both
}

/// 摇晃识别器（1:1 移植 app.js `Wq`，通过点积 < -0.78 折返链区分轻摇 purr 与重摇 spinFall）
final class ShakeDetector {
    enum Kind { case none, soft, hard }

    private struct Stroke {
        var len: Float
        var dur: Float
        var path: Float
        var ux: Float
        var uy: Float
        var t0: Double
        var t1: Double
        var mx: Float
        var my: Float
    }

    private var strokes: [Stroke] = []
    private var lastX: Float = 0, lastY: Float = 0, hasLast = false
    private var px: Float = 0, py: Float = 0, pt: Double = 0
    private var ex: Float = 0, ey: Float = 0, et: Double = 0
    private var path: Float = 0, pathE: Float = 0

    func reset() {
        strokes.removeAll(keepingCapacity: true)
        hasLast = false
    }

    func add(x: Float, y: Float, timeMs: Double) -> Bool {
        if !hasLast {
            hasLast = true
            lastX = x; lastY = y
            px = x; py = y; pt = timeMs
            ex = x; ey = y; et = timeMs
            path = 0; pathE = 0
            return false
        }
        let stepDist = hypot(x - lastX, y - lastY)
        if stepDist < 2.5 {
            if hypot(ex - px, ey - py) < 4 { pt = timeMs }
            return false
        }
        lastX = x; lastY = y
        path += stepDist

        let dx = ex - px, dy = ey - py
        let segLen = hypot(dx, dy)
        if segLen < 4 {
            ex = x; ey = y; et = timeMs; pathE = path
            return false
        }
        let proj = ((x - ex) * dx + (y - ey) * dy) / segLen
        if proj >= 0 {
            ex = x; ey = y; et = timeMs; pathE = path
            return false
        }
        if -proj < max(5.0, 0.1 * segLen) {
            return false
        }
        let dur = max(0.004, Float((et - pt) / 1000.0))
        strokes.append(Stroke(
            len: segLen, dur: dur, path: pathE,
            ux: dx / segLen, uy: dy / segLen,
            t0: pt, t1: et,
            mx: (ex + px) * 0.5, my: (ey + py) * 0.5
        ))
        if strokes.count > 24 { strokes.removeFirst() }
        px = ex; py = ey; pt = et
        ex = x; ey = y; et = timeMs
        let d = hypot(x - ex, y - ey)
        path = d; pathE = d
        return true
    }

    private func chain(minLen: Float, maxDur: Float) -> [Stroke] {
        var out: [Stroke] = []
        for s in strokes.reversed() {
            if s.len < minLen || s.dur > maxDur { break }
            if s.path / s.len > 1.27 + (s.len < 32 ? 4.5 : 1.5) / s.len { break }
            if let prev = out.last {
                if s.ux * prev.ux + s.uy * prev.uy > -0.78 { break }
                if prev.t0 - s.t1 > 60 { break }
            }
            out.append(s)
        }
        return out
    }

    func read(nowMs: Double) -> Kind {
        let c = chain(minLen: 7, maxDur: 0.6)
        guard let first = c.first, nowMs - first.t1 < 420 else { return .none }

        func evenness(_ list: ArraySlice<Stroke>) -> Float {
            guard let mn = list.map(\.len).min(), let mx = list.map(\.len).max(), mx > 0 else { return 0 }
            return mn / mx
        }

        // 重摇 hard: 4 次折返, within 1.0s, 单段 >= 55px, 总速 >= 1100px/s, 单段 >= 420px/s, even >= 0.25
        if c.count >= 4 {
            let sub = c.prefix(4)
            let sumLen = sub.reduce(0) { $0 + $1.len }
            let sumDur = sub.reduce(0) { $0 + $1.dur }
            if sumDur <= 1.0,
               sumLen / 4.0 >= 55.0,
               sumLen / max(sumDur, 0.001) >= 1100.0,
               sub.allSatisfy({ $0.len / max($0.dur, 0.001) >= 420.0 }),
               evenness(sub) >= 0.25 {
                return .hard
            }
        }

        // 轻摇 soft: 3 次折返, 0.45..2.6s, len 7..200, dur 0.06..0.36, 速度 40..1100px/s, even >= 0.3
        var soft: [Stroke] = []
        for s in c {
            if nowMs - s.t0 < 2600 && s.len <= 200 && s.dur >= 0.06 {
                soft.append(s)
            } else {
                break
            }
        }
        if soft.count >= 3 {
            let sumLen = soft.reduce(0) { $0 + $1.len }
            let sumDur = soft.reduce(0) { $0 + $1.dur }
            let avgSpeed = sumLen / max(sumDur, 0.001)
            let firstTwo = soft.prefix(2)
            let twoSpeed = firstTwo.reduce(0) { $0 + $1.len } / max(firstTwo.reduce(0) { $0 + $1.dur }, 0.001)
            let spanSec = (nowMs - soft.last!.t0) / 1000.0
            let drift = hypot(soft[0].mx - soft[2].mx, soft[0].my - soft[2].my)
            if spanSec >= 0.45,
               sumDur / Float(soft.count) <= 0.36,
               avgSpeed >= 40.0 && avgSpeed < 1100.0,
               twoSpeed < 1100.0,
               evenness(soft.prefix(3)) >= 0.3,
               drift < 1.1 * (sumLen / Float(soft.count)) {
                return .soft
            }
        }
        return .none
    }
}

/// 完整 16 动作追踪物理与交互状态机（对应 app.js `CatController` + `wA` 全部阈值）
final class Follower {
    // 核心阈值（严格对齐 docs/ASSET_SPEC.md 第 4.1 节）
    static let reach: Float = 41.8
    static let walkOn: Float = 20.0
    static let walkOff: Float = 9.0
    static let runOn: Float = 185.0
    static let runOff: Float = 130.0
    static let jumpPx: Float = 150.0
    static let faceAfter: Double = 0.5
    static let sitAfter: Double = 1.0
    static let sleepAfter: Double = 2.2
    static let wakePx: Float = 5.0
    static let runWakePx: Float = 26.0
    static let cooldownSec: Double = 1.2

    // 输出状态
    private(set) var catPos: CGPoint = .zero         // 脚底屏幕坐标（Cocoa Y 向上）
    private(set) var heading: Float = -45 * CatMath.deg // 朝向角（0=+X右，+pi/2=远离，-pi/2=朝前）
    private(set) var state: ClipId = .idle
    private(set) var prevState: ClipId = .idle
    private(set) var clipTime: Float = 0             // 归一化进度
    private(set) var currentPose: CatPose = CatClips.idle(0)
    private(set) var idleDuration: Double = 0
    private(set) var shrinkFactor: Float = 1.0
    private(set) var typingHidden: Bool = false
    private(set) var typingAlpha: Float = 1.0
    private(set) var hitRings: [HitRingEffect] = []

    var onHit: ((PawSide, CGPoint) -> Void)?
    var onMeow: ((Float) -> Void)?
    var onStateChange: ((ClipId, ClipId) -> Void)?

    // 内部物理
    private var yawVel: Float = 0
    private var desiredHeading: Float = -45 * CatMath.deg
    private var trailPos: CGPoint = .zero
    private var lastMousePos: CGPoint?
    private var smoothSpeed: Float = 0
    private var dashTimer: Double = 0
    private var scrollUntil: Double = 0
    private var scrollRate: Float = 0
    private var scrollDir: Float = 1
    private var scrollAccum: Float = 0
    private var rollAccum: Float = 0

    // 过渡混合（五次 smoothstep）
    private var blendFromPose: CatPose?
    private var blendTimer: Float = 0
    private var blendDuration: Float = 0.14

    // 点击/拖拽/摇晃/喵叫叠加
    private var hitFired = false
    private var leftDownTime: Double = -1
    private var leftDownPos: CGPoint = .zero
    private var isDragging = false
    private var demoHoldUntil: Double = -1
    private var meowTimer: Float = -1
    private var meowLoud: Float = 1.0
    private var shake = ShakeDetector()
    private var shakeCooldownUntil: Double = 0
    private var clockSec: Double = 0
    private var hitRingWorld: [(pos: CGPoint, age: Float)] = []

    func reset(at pointer: CGPoint, scale: Float) {
        let k = CGFloat(scale)
        catPos = CGPoint(x: pointer.x + 48 * k, y: pointer.y - 20 * k)
        trailPos = pointer
        lastMousePos = pointer
        heading = -45 * CatMath.deg
        desiredHeading = heading
        yawVel = 0
        state = .idle
        prevState = .idle
        clipTime = 0
        idleDuration = 0
        currentPose = CatClips.idle(0)
        blendFromPose = nil
        shake.reset()
        hitRingWorld.removeAll()
        hitRings.removeAll()
    }

    private func transition(to next: ClipId, blend: Float = 0.14, startNorm: Float = 0) {
        guard next != state || next == .pawLeft || next == .pawRight || next == .pawBoth || next == .spinFall || next == .purr360 else { return }
        blendFromPose = currentPose
        blendDuration = max(0.05, blend)
        blendTimer = 0
        prevState = state
        state = next
        clipTime = startNorm
        hitFired = false
        if next == .roll { rollAccum = 0 }
        onStateChange?(next, prevState)
    }

    func triggerMeow(loud: Float = 1.0) {
        meowTimer = 0
        meowLoud = CatMath.clamp(loud, 0, 1)
        onMeow?(meowLoud)
    }

    func triggerDemo(_ clip: ClipId, duration: Double = 2.6) {
        if clip == .meow {
            triggerMeow(loud: 1.0)
            return
        }
        demoHoldUntil = clockSec + duration
        idleDuration = 0
        switch clip {
        case .roll:
            scrollUntil = clockSec + 1.6
            scrollRate = 2.0
            scrollDir = 1
            transition(to: .roll, blend: 0.14)
        case .sleep:
            demoHoldUntil = -1
            idleDuration = Self.sleepAfter + 1.0
            transition(to: .lieDown, blend: 0.14, startNorm: 0)
        case .loading:
            transition(to: .loading, blend: 0.18)
        default:
            transition(to: clip, blend: 0.14)
        }
    }

    func step(dt rawDt: Double, sample s: MouseSample, scale: Float, hideTyping: Bool) {
        let dt = min(0.05, max(0.0005, rawDt))
        let dtF = Float(dt)
        clockSec += dt
        let k = max(0.5, scale)

        // 菜单栏弹出时缩身至 0.58（传给 Shader 内部缩放，绝不重建窗口纹理）
        let targetShrink: Float = s.menuOpen ? 0.58 : 1.0
        shrinkFactor += (targetShrink - shrinkFactor) * (1.0 - exp(-12.0 * dtF))

        let effScale = k * shrinkFactor
        let prevM = lastMousePos ?? s.position
        lastMousePos = s.position
        let mdx = Float(s.position.x - prevM.x)
        let mdy = Float(s.position.y - prevM.y)
        let movePx = hypot(mdx, mdy)

        // 摇晃识别
        if movePx > 0.5 && shake.add(x: Float(s.position.x), y: Float(s.position.y), timeMs: clockSec * 1000.0) {
            if clockSec >= shakeCooldownUntil && !s.leftHeld {
                let kind = shake.read(nowMs: clockSec * 1000.0)
                if kind == .hard && state != .spinFall {
                    shake.reset()
                    shakeCooldownUntil = clockSec + Self.cooldownSec
                    idleDuration = 0
                    transition(to: .spinFall, blend: 0.12)
                } else if kind == .soft && state != .spinFall && state != .purr360 {
                    shake.reset()
                    shakeCooldownUntil = clockSec + Self.cooldownSec
                    idleDuration = 0
                    transition(to: .purr360, blend: 0.12)
                }
            }
        }

        // 打字自动淡出避让
        if s.keyPresses > 0 && hideTyping && idleDuration > 0.3 {
            typingHidden = true
        }
        if movePx > 1.5 || s.leftClicks > 0 || s.rightClicks > 0 || s.otherClicks > 0 || abs(s.scrollDelta) > 0.5 {
            typingHidden = false
        }
        typingAlpha += ((typingHidden ? 0.0 : 1.0) - typingAlpha) * (1.0 - exp(-10.0 * dtF))

        // 滚轮滚动检测
        if abs(s.scrollDelta) > 0.5 {
            scrollUntil = clockSec + 0.16
            scrollDir = s.scrollDelta >= 0 ? 1.0 : -1.0
            scrollAccum += abs(s.scrollDelta)
            idleDuration = 0
        }
        let instScrollRate = scrollAccum / dtF
        scrollAccum = 0
        let targetRollRate = CatMath.lerp(1.15, 3.0, CatMath.smoothstep(250, 4500, instScrollRate))
        scrollRate += (targetRollRate - scrollRate) * (1.0 - exp(-8.0 * dtF))

        // 音量变化触发喵叫
        if let _ = s.volumeChanged {
            triggerMeow(loud: 0.9)
        }

        // 鼠标左键拖拽检测（长按 > 220ms 或移动 > 4px）
        if s.leftHeld {
            if leftDownTime < 0 {
                leftDownTime = clockSec
                leftDownPos = s.position
            }
            let dragDist = hypot(Float(s.position.x - leftDownPos.x), Float(s.position.y - leftDownPos.y))
            if !isDragging && ((clockSec - leftDownTime) > 0.22 || dragDist > 4.0) {
                isDragging = true
            }
        } else {
            if isDragging && state == .stretch {
                transition(to: .idle, blend: 0.16)
            }
            leftDownTime = -1
            isDragging = false
        }

        // 点击触发拍击（左/右/中键）
        let anyClick = (s.leftClicks + s.rightClicks + s.otherClicks) > 0
        if s.otherClicks > 0 && state != .spinFall {
            idleDuration = 0
            hitRingWorld.append((s.position, 0))
            transition(to: .pawBoth, blend: 0.08)
        } else if s.rightClicks > 0 && state != .spinFall {
            idleDuration = 0
            hitRingWorld.append((s.position, 0))
            transition(to: .pawRight, blend: 0.08)
        } else if s.leftClicks > 0 && state != .spinFall {
            idleDuration = 0
            hitRingWorld.append((s.position, 0))
            transition(to: .pawLeft, blend: 0.08)
        }

        // 更新闲置时间
        let hadInput = movePx > 0.5 || anyClick || abs(s.scrollDelta) > 0.5 || s.leftHeld || clockSec < demoHoldUntil
        if hadInput {
            idleDuration = 0
        } else {
            idleDuration += dt
        }

        // 瞬移冲刺与水平拉拽
        if movePx > Self.jumpPx && dt < 0.07 {
            dashTimer = 0.3
        }
        if dashTimer > 0 { dashTimer = max(0, dashTimer - dt) }

        let leashDx = Float(s.position.x - trailPos.x)
        let leashDy = Float(s.position.y - trailPos.y)
        let leashDist = hypot(leashDx, leashDy)
        let leashMax: Float = 12.0 * effScale
        if leashDist > leashMax {
            trailPos.x = s.position.x - CGFloat(leashDx / leashDist * leashMax)
            trailPos.y = s.position.y - CGFloat(leashDy / leashDist * leashMax)
            // 朝向（屏幕 Y 向上 -> 地面 Z = -dy / sinElev）
            desiredHeading = atan2(leashDx, leashDy / max(0.25, CatMath.sinElev))
        } else if idleDuration > Self.faceAfter && !s.leftHeld && state != .spinFall && state != .purr360 {
            desiredHeading = sin(desiredHeading) <= 0 ? (-35 * CatMath.deg) : (35 * CatMath.deg)
        }

        let locked = (state == .spinFall || state == .purr360)
        if !locked {
            var diff = CatMath.wrapAngle(desiredHeading - heading)
            if abs(diff) > 2.2 && cos(desiredHeading) < 0.4 {
                diff -= diff > 0 ? CatMath.tau : -CatMath.tau
            }
            let omega: Float = 21.0
            yawVel = CatMath.clamp(yawVel + (omega * omega * diff - 2.0 * omega * yawVel) * dtF, -17.0, 17.0)
            heading = CatMath.wrapAngle(heading + yawVel * dtF)
        } else {
            yawVel = 0
        }

        // 猫脚底追随目标保持在光标后方 `reach` 处
        let offX = sin(heading) * Self.reach * effScale
        let offY = cos(heading) * Self.reach * CatMath.sinElev * effScale
        let goalX = s.position.x - CGFloat(offX)
        let goalY = s.position.y - CGFloat(offY)
        let ex = Float(goalX - catPos.x)
        let ey = Float(goalY - catPos.y)
        let err = hypot(ex, ey)

        var instSpeed: Float = 0
        if !locked || err > 260 {
            let decay = err > 34 ? exp(-dtF / 0.026) : exp(-11.0 * dtF)
            let stepDist = min(34.0 * effScale, err * (1.0 - decay))
            if err > 0.01 {
                let mx = ex / err * stepDist
                let my = ey / err * stepDist
                catPos.x += CGFloat(mx)
                catPos.y += CGFloat(my)
                instSpeed = hypot(mx, my / max(0.25, CatMath.sinElev)) / dtF
            }
        }
        smoothSpeed += (instSpeed - smoothSpeed) * (1.0 - exp(-10.0 * dtF))

        // 状态机主跳转逻辑
        let info = CatClips.info[state]!
        if state == .roll {
            let rate = (clockSec < scrollUntil) ? scrollRate : 2.6
            clipTime += (dtF * rate / info.duration) * scrollDir
            rollAccum += dtF * rate
            if clockSec >= scrollUntil && rollAccum > 0.55 {
                let f = clipTime - floor(clipTime)
                if f < 0.12 || f > 0.88 {
                    transition(to: .idle, blend: 0.22)
                }
            }
        } else if clockSec < scrollUntil && state != .spinFall {
            transition(to: .roll, blend: 0.14)
        } else if state == .spinFall || state == .purr360 {
            clipTime += dtF / info.duration
            if clipTime >= 1.0 {
                transition(to: .idle, blend: 0.14)
            }
        } else if state == .pawLeft || state == .pawRight || state == .pawBoth {
            clipTime += dtF / info.duration
            if !hitFired && clipTime >= CatClips.pawHit {
                hitFired = true
                let side: PawSide = state == .pawLeft ? .left : (state == .pawRight ? .right : .both)
                onHit?(side, s.position)
            }
            if clipTime >= 1.0 {
                transition(to: isDragging ? .stretch : .idle, blend: 0.12)
            }
        } else if state == .wake {
            let fast = movePx > Self.runWakePx
            clipTime += dtF / (fast ? 0.26 / CatClips.riseAt : info.duration)
            if (fast && clipTime >= CatClips.riseAt) || clipTime >= 1.0 {
                transition(to: .idle, blend: 0.14)
            }
        } else if state == .lieDown {
            clipTime += dtF / info.duration
            if movePx > Self.wakePx || anyClick {
                transition(to: .wake, blend: 0.14)
            } else if clipTime >= 1.0 {
                transition(to: .sleep, blend: 0.08)
            }
        } else if state == .sleep {
            clipTime += dtF / info.duration
            if movePx > Self.wakePx || anyClick {
                transition(to: .wake, blend: 0.14)
            }
        } else if state == .sit {
            clipTime += dtF / info.duration
            if s.systemBusy {
                transition(to: .loading, blend: 0.18)
            } else if movePx > 2.5 || anyClick || isDragging {
                transition(to: isDragging ? .stretch : .idle, blend: 0.12)
            } else if idleDuration > Self.sleepAfter {
                transition(to: .lieDown, blend: 0.14, startNorm: CatClips.sitToLieAt)
            }
        } else if state == .loading {
            clipTime += dtF / info.duration
            if !s.systemBusy && clockSec >= demoHoldUntil && (movePx > 2.5 || anyClick) {
                transition(to: .idle, blend: 0.18)
            }
        } else if isDragging || (state == .stretch && clockSec < demoHoldUntil) {
            if state != .stretch { transition(to: .stretch, blend: 0.14) }
            clipTime += dtF / info.duration
        } else {
            // idle / walk / run 步态滞回切换
            if s.systemBusy && idleDuration > 0.22 {
                transition(to: .loading, blend: 0.18)
            } else if idleDuration > Self.sitAfter && state == .idle {
                transition(to: .sit, blend: 0.22)
            } else {
                let speed = smoothSpeed + (dashTimer > 0 ? 220 : 0)
                if state == .run {
                    if speed < Self.runOff { transition(to: .walk, blend: 0.14) }
                    clipTime += dtF / info.duration * CatMath.clamp(speed / 260.0, 0.9, 1.5)
                } else if state == .walk {
                    if speed > Self.runOn { transition(to: .run, blend: 0.12) }
                    else if speed < Self.walkOff { transition(to: .idle, blend: 0.18) }
                    clipTime += dtF / info.duration * CatMath.clamp(speed / 110.0, 0.75, 1.65)
                } else {
                    if speed > Self.runOn { transition(to: .run, blend: 0.12) }
                    else if speed > Self.walkOn { transition(to: .walk, blend: 0.12) }
                    clipTime += dtF / info.duration
                }
            }
        }

        // 求值当前 Clip 姿态 + root.yaw + 过渡混合 + 叠加喵叫
        var pose = CatClips.sample(state, t: clipTime, heading: heading, liftY: isDragging ? 8 : 0)
        pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + heading)

        if let from = blendFromPose {
            blendTimer += dtF
            let u = CatMath.smoothstep(0, blendDuration, blendTimer)
            pose = CatPose.lerp(from, pose, u)
            if blendTimer >= blendDuration { blendFromPose = nil }
        }

        if meowTimer >= 0 {
            meowTimer += dtF
            let mNorm = meowTimer / 1.1
            if mNorm >= 1.0 {
                meowTimer = -1
            } else {
                CatClips.applyMeowOverlay(to: &pose, amount: CatClips.meowAmount(mNorm), loud: meowLoud, timeSec: meowTimer)
            }
        }

        currentPose = pose

        // 更新点击扩散环（转换到猫脚底局部逻辑坐标）
        hitRings.removeAll(keepingCapacity: true)
        hitRingWorld = hitRingWorld.compactMap { item in
            let nextAge = item.age + dtF
            guard nextAge < 0.5 else { return nil }
            let dxL = Float(item.pos.x - catPos.x) / max(effScale, 0.2)
            let dyL = Float(catPos.y - item.pos.y) / max(effScale, 0.2)
            hitRings.append(HitRingEffect(localPos: V2(dxL, dyL), progress: nextAge / 0.5, radiusScale: 1.0))
            return (item.pos, nextAge)
        }
    }
}
