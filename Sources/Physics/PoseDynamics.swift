import Foundation

/// 独立二阶隐式阻尼弹簧与运动惯性叠加器（作用于 adaptPose 之前的 rawPose 白名单空间字段）
/// - 严格隔离黑名单字段：绝不触碰 root.{x,z,yaw,pivotY}、leg*.curl、ear*.{gravity,floor}、tail.{wave,phase,ground}、
///   eyes、mouth、spinner、shadow、fx、hamCheek、hamNose、rabTip、rabNose，确保 8 物种专属语义零污染
/// - 零堆分配纯值类型，240Hz 子步隐式积分保证任意帧率数值稳定无爆炸
struct PoseDynamics {
    private struct SpringSlot {
        var x: Float = 0
        var v: Float = 0
    }

    private struct ScalarState {
        var rootY = SpringSlot()
        var rootRoll = SpringSlot()
        var rootPitch = SpringSlot()
        var rootSquash = SpringSlot(x: 1, v: 0)

        var pelvisX = SpringSlot(), pelvisY = SpringSlot(), pelvisZ = SpringSlot(), pelvisRoll = SpringSlot()
        var chestX = SpringSlot(), chestY = SpringSlot(), chestZ = SpringSlot(), chestRoll = SpringSlot()
        var headX = SpringSlot(), headY = SpringSlot(), headZ = SpringSlot()
        var headYaw = SpringSlot(), headPitch = SpringSlot(), headRoll = SpringSlot()

        var flX = SpringSlot(), flY = SpringSlot(), flZ = SpringSlot()
        var frX = SpringSlot(), frY = SpringSlot(), frZ = SpringSlot()
        var blX = SpringSlot(), blY = SpringSlot(), blZ = SpringSlot()
        var brX = SpringSlot(), brY = SpringSlot(), brZ = SpringSlot()

        var earLPitch = SpringSlot(), earLSplay = SpringSlot()
        var earRPitch = SpringSlot(), earRSplay = SpringSlot()

        var tailLift = SpringSlot(), tailSide = SpringSlot()
        var tailCurlUp = SpringSlot(), tailCurlSide = SpringSlot()
    }

    private var state = ScalarState()
    private var initialized = false
    private var lastWasRotating = false

    /// 立即对齐目标姿态并清零全部弹簧速度（用于 reset 或物种切换防瞬闪）
    mutating func snap(to pose: CatPose) {
        state.rootY = SpringSlot(x: pose.root.y, v: 0)
        state.rootRoll = SpringSlot(x: pose.root.roll, v: 0)
        state.rootPitch = SpringSlot(x: pose.root.pitch, v: 0)
        state.rootSquash = SpringSlot(x: CatMath.clamp(pose.root.squash, 0.82, 1.18), v: 0)

        state.pelvisX = SpringSlot(x: pose.pelvis.x, v: 0)
        state.pelvisY = SpringSlot(x: pose.pelvis.y, v: 0)
        state.pelvisZ = SpringSlot(x: pose.pelvis.z, v: 0)
        state.pelvisRoll = SpringSlot(x: pose.pelvis.roll, v: 0)

        state.chestX = SpringSlot(x: pose.chest.x, v: 0)
        state.chestY = SpringSlot(x: pose.chest.y, v: 0)
        state.chestZ = SpringSlot(x: pose.chest.z, v: 0)
        state.chestRoll = SpringSlot(x: pose.chest.roll, v: 0)

        state.headX = SpringSlot(x: pose.head.x, v: 0)
        state.headY = SpringSlot(x: pose.head.y, v: 0)
        state.headZ = SpringSlot(x: pose.head.z, v: 0)
        state.headYaw = SpringSlot(x: pose.head.yaw, v: 0)
        state.headPitch = SpringSlot(x: pose.head.pitch, v: 0)
        state.headRoll = SpringSlot(x: pose.head.roll, v: 0)

        state.flX = SpringSlot(x: pose.legFL.x, v: 0)
        state.flY = SpringSlot(x: pose.legFL.y, v: 0)
        state.flZ = SpringSlot(x: pose.legFL.z, v: 0)
        state.frX = SpringSlot(x: pose.legFR.x, v: 0)
        state.frY = SpringSlot(x: pose.legFR.y, v: 0)
        state.frZ = SpringSlot(x: pose.legFR.z, v: 0)
        state.blX = SpringSlot(x: pose.legBL.x, v: 0)
        state.blY = SpringSlot(x: pose.legBL.y, v: 0)
        state.blZ = SpringSlot(x: pose.legBL.z, v: 0)
        state.brX = SpringSlot(x: pose.legBR.x, v: 0)
        state.brY = SpringSlot(x: pose.legBR.y, v: 0)
        state.brZ = SpringSlot(x: pose.legBR.z, v: 0)

        state.earLPitch = SpringSlot(x: pose.earL.pitch, v: 0)
        state.earLSplay = SpringSlot(x: pose.earL.splay, v: 0)
        state.earRPitch = SpringSlot(x: pose.earR.pitch, v: 0)
        state.earRSplay = SpringSlot(x: pose.earR.splay, v: 0)

        state.tailLift = SpringSlot(x: pose.tail.lift, v: 0)
        state.tailSide = SpringSlot(x: pose.tail.side, v: 0)
        state.tailCurlUp = SpringSlot(x: pose.tail.curlUp, v: 0)
        state.tailCurlSide = SpringSlot(x: pose.tail.curlSide, v: 0)

        initialized = true
        lastWasRotating = false
    }

    /// 动作切换时注入克制的挤压/拉伸速度冲量（>1 拉长，<1 压扁）
    mutating func kickOnTransition(from prev: ClipId, to next: ClipId) {
        guard prev != next else { return }
        switch (prev, next) {
        case (.run, .idle), (.run, .walk), (.roll, _):
            state.rootSquash.v -= 2.2
        case (_, .run):
            state.rootSquash.v -= 1.4
        case (_, .sit), (_, .lieDown), (_, .sleep):
            state.rootSquash.v -= 1.1
        case (_, .purr360), (_, .stretch), (_, .wake):
            state.rootSquash.v += 1.0
        case (_, .play):
            state.rootSquash.v += 0.8
        default:
            break
        }
        state.rootSquash.v = CatMath.clamp(state.rootSquash.v, -6.0, 6.0)
    }

    /// 为运动态叠加急转弯弯心倾侧、反侧甩尾及加减速前倾贴耳/后坐惯性
    static func applyMotionInertia(to pose: inout CatPose, state: ClipId, turnRate: Float, push: Float) {
        guard state == .idle || state == .walk || state == .run || state == .drag else { return }
        let p = CatMath.clamp(push, -1.0, 1.0)
        let lean = p * 5.0
        let bend = CatMath.clamp(turnRate * 0.085, -1.0, 1.0)

        // 加减速推力（+Z 为局部前方，+Y 为向上，+X 为右侧）
        pose.chest.z += lean * 0.35
        pose.head.z += lean * 0.65
        pose.head.y -= abs(lean) * 0.25
        pose.pelvis.y -= max(0, -lean) * 0.45
        pose.earL.pitch += max(0, p) * 0.32
        pose.earR.pitch += max(0, p) * 0.32
        pose.tail.lift -= p * 0.10

        // 急转弯倾侧与反侧甩尾
        pose.head.yaw += bend * 0.26
        pose.head.roll -= bend * 0.14
        pose.chest.roll -= bend * 0.08
        pose.head.x += bend * 2.2
        pose.pelvis.x -= bend * 1.5
        pose.tail.side -= bend * 0.55
        pose.tail.curlSide -= bend * 0.08
    }

    @inline(__always)
    private static func springRate(for clip: ClipId) -> Float {
        switch clip {
        case .pawLeft, .pawRight, .pawBoth: return 42.0
        case .walk, .run, .drag, .roll: return 32.0
        case .sleep, .sit, .loading: return 12.0
        case .play: return 24.0
        default: return 19.0
        }
    }

    @inline(__always)
    private static func integrate(_ slot: inout SpringSlot, goal: Float, w: Float, damp: Float, steps: Int, h: Float) {
        guard goal.isFinite else { return }
        if !slot.x.isFinite || !slot.v.isFinite {
            slot.x = goal
            slot.v = 0
            return
        }
        let wwH = w * w * h
        let invDen = 1.0 / (1.0 + 2.0 * damp * w * h)
        var x = slot.x
        var v = slot.v
        for _ in 0..<steps {
            v = (v + wwH * (goal - x)) * invDen
            x += v * h
        }
        if x.isFinite && v.isFinite {
            slot.x = x
            slot.v = v
        } else {
            slot.x = goal
            slot.v = 0
        }
    }

    /// 执行一帧弹簧平滑，仅回写白名单空间字段，黑名单字段原样透传
    mutating func step(goal: CatPose, clip: ClipId, dt rawDt: Float, animDt rawAnimDt: Float) -> CatPose {
        if !initialized {
            snap(to: goal)
            return goal
        }

        // 深睡或低频稳态（如 5Hz 深睡 / 切后台恢复）跳过弹性振荡直通收敛，避免低频抽搐
        if clip == .sleep || rawAnimDt > 0.08 {
            snap(to: goal)
            return goal
        }

        let dt = CatMath.clamp(rawDt, 0.0005, 0.05)
        let steps = max(1, Int(ceil(dt * 240.0)))
        let h = dt / Float(steps)
        let baseRate = Self.springRate(for: clip)

        let rotating = (clip == .roll || clip == .spinFall || clip == .purr360)
        if lastWasRotating && !rotating {
            // 从旋转态退出前先绕回 [-π, π]，防止回抽多转好几圈
            state.rootRoll.x = CatMath.wrapAngle(state.rootRoll.x)
            state.rootPitch.x = CatMath.wrapAngle(state.rootPitch.x)
            state.rootRoll.v = 0
            state.rootPitch.v = 0
        }
        lastWasRotating = rotating

        // 部位固有频率倍率与阻尼比
        let wLeg = baseRate * 1.45, dLeg: Float = 0.96
        let wTorso = baseRate * 1.00, dTorso: Float = 0.74
        let wHead = baseRate * 0.88, dHead: Float = 0.68
        let wEar = baseRate * 0.85, dEar: Float = 0.60
        let wTail = baseRate * 0.65, dTail: Float = 0.55
        let wSquash = baseRate * 0.95, dSquash: Float = 0.44

        Self.integrate(&state.rootY, goal: goal.root.y, w: wTorso, damp: dTorso, steps: steps, h: h)
        if rotating {
            state.rootRoll = SpringSlot(x: goal.root.roll, v: 0)
            state.rootPitch = SpringSlot(x: goal.root.pitch, v: 0)
        } else {
            Self.integrate(&state.rootRoll, goal: goal.root.roll, w: wTorso, damp: dTorso, steps: steps, h: h)
            Self.integrate(&state.rootPitch, goal: goal.root.pitch, w: wTorso, damp: dTorso, steps: steps, h: h)
        }
        Self.integrate(&state.rootSquash, goal: CatMath.clamp(goal.root.squash, 0.85, 1.15), w: wSquash, damp: dSquash, steps: steps, h: h)
        state.rootSquash.x = CatMath.clamp(state.rootSquash.x, 0.82, 1.18)

        Self.integrate(&state.pelvisX, goal: goal.pelvis.x, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.pelvisY, goal: goal.pelvis.y, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.pelvisZ, goal: goal.pelvis.z, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.pelvisRoll, goal: goal.pelvis.roll, w: wTorso, damp: dTorso, steps: steps, h: h)

        Self.integrate(&state.chestX, goal: goal.chest.x, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.chestY, goal: goal.chest.y, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.chestZ, goal: goal.chest.z, w: wTorso, damp: dTorso, steps: steps, h: h)
        Self.integrate(&state.chestRoll, goal: goal.chest.roll, w: wTorso, damp: dTorso, steps: steps, h: h)

        Self.integrate(&state.headX, goal: goal.head.x, w: wHead, damp: dHead, steps: steps, h: h)
        Self.integrate(&state.headY, goal: goal.head.y, w: wHead, damp: dHead, steps: steps, h: h)
        Self.integrate(&state.headZ, goal: goal.head.z, w: wHead, damp: dHead, steps: steps, h: h)
        Self.integrate(&state.headYaw, goal: goal.head.yaw, w: wHead, damp: dHead, steps: steps, h: h)
        Self.integrate(&state.headPitch, goal: goal.head.pitch, w: wHead, damp: dHead, steps: steps, h: h)
        Self.integrate(&state.headRoll, goal: goal.head.roll, w: wHead, damp: dHead, steps: steps, h: h)

        Self.integrate(&state.flX, goal: goal.legFL.x, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.flY, goal: goal.legFL.y, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.flZ, goal: goal.legFL.z, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.frX, goal: goal.legFR.x, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.frY, goal: goal.legFR.y, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.frZ, goal: goal.legFR.z, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.blX, goal: goal.legBL.x, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.blY, goal: goal.legBL.y, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.blZ, goal: goal.legBL.z, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.brX, goal: goal.legBR.x, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.brY, goal: goal.legBR.y, w: wLeg, damp: dLeg, steps: steps, h: h)
        Self.integrate(&state.brZ, goal: goal.legBR.z, w: wLeg, damp: dLeg, steps: steps, h: h)

        Self.integrate(&state.earLPitch, goal: goal.earL.pitch, w: wEar, damp: dEar, steps: steps, h: h)
        Self.integrate(&state.earLSplay, goal: goal.earL.splay, w: wEar, damp: dEar, steps: steps, h: h)
        Self.integrate(&state.earRPitch, goal: goal.earR.pitch, w: wEar, damp: dEar, steps: steps, h: h)
        Self.integrate(&state.earRSplay, goal: goal.earR.splay, w: wEar, damp: dEar, steps: steps, h: h)

        Self.integrate(&state.tailLift, goal: goal.tail.lift, w: wTail, damp: dTail, steps: steps, h: h)
        Self.integrate(&state.tailSide, goal: goal.tail.side, w: wTail, damp: dTail, steps: steps, h: h)
        Self.integrate(&state.tailCurlUp, goal: goal.tail.curlUp, w: wTail, damp: dTail, steps: steps, h: h)
        Self.integrate(&state.tailCurlSide, goal: goal.tail.curlSide, w: wTail, damp: dTail, steps: steps, h: h)

        // 仅回写白名单字段；黑名单字段完全保留自 goal
        var out = goal
        out.root.y = state.rootY.x
        out.root.roll = state.rootRoll.x
        out.root.pitch = state.rootPitch.x
        out.root.squash = state.rootSquash.x

        out.pelvis.x = state.pelvisX.x
        out.pelvis.y = state.pelvisY.x
        out.pelvis.z = state.pelvisZ.x
        out.pelvis.roll = state.pelvisRoll.x

        out.chest.x = state.chestX.x
        out.chest.y = state.chestY.x
        out.chest.z = state.chestZ.x
        out.chest.roll = state.chestRoll.x

        out.head.x = state.headX.x
        out.head.y = state.headY.x
        out.head.z = state.headZ.x
        out.head.yaw = state.headYaw.x
        out.head.pitch = state.headPitch.x
        out.head.roll = state.headRoll.x

        out.legFL.x = state.flX.x
        out.legFL.y = state.flY.x
        out.legFL.z = state.flZ.x
        out.legFR.x = state.frX.x
        out.legFR.y = state.frY.x
        out.legFR.z = state.frZ.x
        out.legBL.x = state.blX.x
        out.legBL.y = state.blY.x
        out.legBL.z = state.blZ.x
        out.legBR.x = state.brX.x
        out.legBR.y = state.brY.x
        out.legBR.z = state.brZ.x

        out.earL.pitch = state.earLPitch.x
        out.earL.splay = state.earLSplay.x
        out.earR.pitch = state.earRPitch.x
        out.earR.splay = state.earRSplay.x

        out.tail.lift = state.tailLift.x
        out.tail.side = state.tailSide.x
        out.tail.curlUp = state.tailCurlUp.x
        out.tail.curlSide = state.tailCurlSide.x
        return out
    }
}
