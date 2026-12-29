import Foundation
import CoreGraphics

/// 完整 16 动作追踪物理与交互状态机
final class Follower {
    // 核心阈值（walkOn/walkOff 适度下调以兼容极慢拖行）
    static let reach: Float = 41.8
    static let walkOn: Float = 12.0
    static let walkOff: Float = 6.0
    static let runOn: Float = 185.0
    static let runOff: Float = 130.0
    static let jumpPx: Float = 150.0
    static let faceAfter: Double = 0.5
    static let sitAfter: Double = 1.0
    static let autoStretchAfter: Double = 4.2
    static let sleepAfter: Double = 26.0
    static let yarnPresentSleepAfter: Double = 8.5
    static let sitWakePx: Float = 3.0
    static let wakePx: Float = 5.0
    static let runWakePx: Float = 26.0
    static let cooldownSec: Double = 1.2
    static let typingAsideOffsetPt: Float = 125.0
    static let typingPauseReleaseSec: Double = 3.0
    static let typingScreenMarginPt: CGFloat = 70.0
    static let asideStopEpsilonPt: Float = 3.5

    /// 独立高响应拍爪叠加层（零延迟起跳 + 边走边拍不打断步态 + 支持连点接力）
    struct PawStrike {
        var side: PawSide
        var t: Float
        var hitFired: Bool
        var chained: Bool
        var moveWeight: Float
    }

    // 输出状态
    var animal: AnimalSpeciesId = .cat
    private(set) var catPos: CGPoint = .zero         // 脚底屏幕坐标（Cocoa Y 向上）
    private(set) var heading: Float = -45 * CatMath.deg // 朝向角（0=+Z屏幕下方, +pi/2=+X右, ±pi=-Z屏幕上方）
    private(set) var state: ClipId = .idle
    private(set) var prevState: ClipId = .idle
    private(set) var activePaw: PawStrike?
    private(set) var clipTime: Float = 0             // 归一化进度
    private(set) var currentPose: CatPose = CatClips.idle(0)
    private(set) var idleDuration: Double = 0
    private(set) var shrinkFactor: Float = 1.0
    private(set) var typingHidden: Bool = false
    private(set) var typingAlpha: Float = 1.0
    private(set) var typingSteppedAside: Bool = false
    private(set) var typingActiveInStepAside: Bool = false
    private(set) var currentToy: PlayToyKind = .pounce
    private(set) var playTime: Float = 0
    private(set) var toyShow: Float = 0
    private(set) var hitRings: [HitRingEffect] = []

    var playRenderState: PlayRenderState? {
        toyShow > 0.01 ? PlayRenderState(toy: currentToy, time: playTime, show: toyShow, heading: heading) : nil
    }

    /// 侧移观看态是否仍在向安全侧位移动（统一单一阈值，避免外部依赖测试属性）
    var isTypingSteppedAsideMoving: Bool {
        typingSteppedAside && hypot(Float(typingAsideTarget.x - catPos.x), Float(typingAsideTarget.y - catPos.y)) > Self.asideStopEpsilonPt
    }

    var typingAsideTargetForTest: CGPoint { typingAsideTarget }
    var meowTimerForTest: Float { meowTimer }
    var currentSmoothSpeed: Float { smoothSpeed }
    var nextToyOverrideForTest: PlayToyKind?
    var forcePlayOverStretchForTest: Bool?

    /// 对外显示的有效状态（叠加拍爪优先展示，但不覆盖内部 walk/run 主步态）
    var effectiveState: ClipId {
        if let paw = activePaw {
            return paw.side == .left ? .pawLeft : (paw.side == .right ? .pawRight : .pawBoth)
        }
        return state
    }

    var isDeepIdleOrSleeping: Bool {
        state == .sleep || state == .lieDown || state == .sit
    }

    var isMeowing: Bool {
        meowTimer >= 0
    }

    var wakeThresholdForCurrentState: Float {
        state == .sit ? Self.sitWakePx : Self.wakePx
    }

    var pointerSpeedPtPerSec: Float {
        hypot(ptrVelGx, ptrVelGz * CatMath.sinElev) * lastEffectiveScale
    }

    func distanceFromRestAnchor(_ point: CGPoint) -> Float {
        hypot(Float(point.x - restAnchorPos.x), Float(point.y - restAnchorPos.y))
    }

    func distanceFromTypingAnchor(_ point: CGPoint) -> Float {
        hypot(Float(point.x - typingAnchorPos.x), Float(point.y - typingAnchorPos.y))
    }

    private var lastEffectiveScale: Float = 1.16

    var onHit: ((PawSide, CGPoint) -> Void)?
    var onMeow: ((Float) -> Void)?
    var onStateChange: ((ClipId, ClipId) -> Void)?
    var onPlayBeat: ((Bool) -> Void)?

    // 内部物理
    private var yawVel: Float = 0
    private var turnSign: Float = 0                  // 转向滞回锁
    private var desiredHeading: Float = -45 * CatMath.deg
    private var trailPos: CGPoint = .zero
    private var lastMousePos: CGPoint?
    private var pointerStillSec: Double = 10.0
    private var idleMoveAccum: Float = 0
    private var restAnchorPos: CGPoint = .zero
    private var typingAnchorPos: CGPoint = .zero
    private var typingAsideTarget: CGPoint = .zero
    private var typingLastKeyClock: Double = -10
    private var ptrVelGx: Float = 0
    private var ptrVelGz: Float = 0
    private struct CatchupDash {
        var v: Float
        var elapsed: Float
        var maxSpeed: Float
        var brakeEntryV: Float?
    }

    private var smoothSpeed: Float = 0
    private var prevSmoothSpeed: Float = 0
    private var pushImpulse: Float = 0
    private var dashTimer: Double = 0
    private var catchupDash: CatchupDash?
    private var purrFarSec: Double = 0
    private var scrollUntil: Double = 0
    private var scrollRate: Float = 0
    private var scrollDir: Float = 1
    private var scrollAccum: Float = 0
    private var rollAccum: Float = 0

    // 独立二阶阻尼弹簧惯性与微生命力状态
    private var dynamics = PoseDynamics()
    private var stretchDoneThisRest = false
    private var playDoneThisRest = false
    private var playTargetDuration: Float = 12.0
    private var earTwitchNextAt: Double = 3.5
    private var earTwitchStartAt: Double = -10

    // 过渡混合（离散/黑名单字段用 blendFromPose；白名单空间字段交由 PoseDynamics 弹簧驱动防双倍滞后）
    private var currentLocalPose: CatPose = CatClips.idle(0)
    private var blendFromPose: CatPose?
    private var blendTimer: Float = 0
    private var blendDuration: Float = 0.14

    // 点击队列/拖拽/摇晃/喵叫叠加
    private var pawQueue: [PawSide] = []
    private var leftDownTime: Double = -1
    private var leftDownPos: CGPoint = .zero
    private var isDragging = false
    private var demoHoldUntil: Double = -1
    private var meowTimer: Float = -1
    private var meowLoud: Float = 1.0
    private var shake = ShakeDetector()
    private var shakeCooldownUntil: Double = 0
    private var clockSec: Double = 0
    static let maxHitRings = 6
    private static let cachedRestStand = CatClips.idle(0)
    private var hitRingWorld: [(pos: CGPoint, age: Float)] = []
    private var loadingIdleSec: Double = 0

    /// 切换动物物种；若处于静止态且无过渡混合，立即重采新物种姿态并归零弹簧防首帧残留瞬闪
    func setAnimal(_ next: AnimalSpeciesId) {
        guard animal != next else { return }
        animal = next
        if blendFromPose == nil && activePaw == nil && meowTimer < 0
            && (state == .idle || state == .sit || state == .sleep || state == .loading) {
            let local = CatClips.sample(state, t: clipTime, animal: animal, heading: heading, liftY: isDragging ? 8 : 0)
            currentLocalPose = local
            dynamics.snap(to: local)
            var p = local
            p.root.yaw = CatMath.wrapAngle(p.root.yaw + heading)
            currentPose = p
        }
    }

    func reset(at pointer: CGPoint, scale: Float) {
        let k = CGFloat(scale)
        catPos = CGPoint(x: pointer.x + 48 * k, y: pointer.y - 20 * k)
        trailPos = pointer
        lastMousePos = pointer
        pointerStillSec = 10.0
        idleMoveAccum = 0
        restAnchorPos = pointer
        typingAnchorPos = pointer
        typingAsideTarget = pointer
        typingLastKeyClock = -10
        ptrVelGx = 0
        ptrVelGz = 0
        heading = -45 * CatMath.deg
        desiredHeading = heading
        yawVel = 0
        turnSign = 0
        smoothSpeed = 0
        prevSmoothSpeed = 0
        pushImpulse = 0
        dashTimer = 0
        catchupDash = nil
        purrFarSec = 0
        state = .idle
        prevState = .idle
        activePaw = nil
        pawQueue.removeAll()
        clipTime = 0
        idleDuration = 0
        stretchDoneThisRest = false
        playDoneThisRest = false
        playTime = 0
        toyShow = 0
        playTargetDuration = 12.0
        earTwitchNextAt = clockSec + Double.random(in: 2.5...6.0)
        earTwitchStartAt = -10
        typingHidden = false
        typingAlpha = 1.0
        typingSteppedAside = false
        typingActiveInStepAside = false
        shrinkFactor = 1.0
        isDragging = false
        leftDownTime = -1
        leftDownPos = .zero
        scrollUntil = 0
        scrollRate = 0
        scrollAccum = 0
        rollAccum = 0
        demoHoldUntil = -1
        meowTimer = -1
        currentLocalPose = (animal == .cat) ? Self.cachedRestStand : CatClips.sample(.idle, t: 0, animal: animal)
        dynamics.snap(to: currentLocalPose)
        var p = currentLocalPose
        p.root.yaw = CatMath.wrapAngle(p.root.yaw + heading)
        currentPose = p
        blendFromPose = nil
        loadingIdleSec = 0
        shake.reset()
        hitRingWorld.removeAll()
        hitRings.removeAll()
    }

    /// 跨显示器切换时立即把猫咪牵引到新屏指针后方 reach 处，避免旧屏拖尾残影
    func jumpToScreenBoundary(pointer: CGPoint, scale: Float) {
        let eff = max(0.5, scale * shrinkFactor)
        let sinE = max(0.25, CatMath.sinElev)
        let dx = sin(heading) * Self.reach * eff
        let dy = -cos(heading) * Self.reach * sinE * eff
        catPos = CGPoint(x: pointer.x - CGFloat(dx), y: pointer.y - CGFloat(dy))
        trailPos = pointer
        lastMousePos = pointer
        restAnchorPos = pointer
        ptrVelGx = 0
        ptrVelGz = 0
        dashTimer = 0.15
        catchupDash = nil
    }

    private func enqueuePaw(_ side: PawSide, at pos: CGPoint) {
        if hitRingWorld.count >= Self.maxHitRings {
            hitRingWorld.removeFirst(hitRingWorld.count - Self.maxHitRings + 1)
        }
        hitRingWorld.append((pos, 0))
        // 休眠/端坐/加载/自主玩耍态点击时立即起身回到 idle 并同步拍爪，绝不拖泥带水
        if state == .sleep || state == .lieDown || state == .sit || state == .loading || state == .play || state == .stretch {
            transition(to: .idle, blend: 0.08)
        }
        if activePaw == nil {
            // 直接从 t=0.14 起跳，跳过最初几乎静止的预备死区
            let mv: Float = (state == .walk || state == .run) ? 1.0 : 0.0
            activePaw = PawStrike(side: side, t: 0.14, hitFired: false, chained: false, moveWeight: mv)
        } else if pawQueue.count < 2 {
            pawQueue.append(side)
        }
    }

    private func transition(to next: ClipId, blend: Float = 0.14, startNorm: Float = 0) {
        guard next != state || next == .spinFall || next == .purr360 else { return }
        blendFromPose = currentLocalPose
        blendDuration = max(0.05, blend)
        blendTimer = 0
        prevState = state
        state = next
        dynamics.kickOnTransition(from: prevState, to: next)
        if next == .idle || next == .walk || next == .run || next == .drag || next == .roll || next == .spinFall || next == .purr360 {
            stretchDoneThisRest = false
            playDoneThisRest = false
        }
        if next == .play {
            let picked = nextToyOverrideForTest ?? PlayToyKind.allCases.randomElement() ?? .pounce
            currentToy = picked
            playTime = 0
            switch picked {
            case .pounce: playTargetDuration = picked.cycleDuration * 2.0
            case .bat:    playTargetDuration = picked.cycleDuration * 3.0
            case .kick:   playTargetDuration = picked.cycleDuration * 2.0
            case .bounce: playTargetDuration = picked.cycleDuration * 3.0
            }
        }
        if next == .purr360 {
            purrFarSec = 0
        }
        if next == .spinFall {
            // 眩晕时同步清空残留点击队列，防止下次点击莫名接力补拍
            activePaw = nil
            pawQueue.removeAll(keepingCapacity: true)
        }
        if (prevState == .spinFall || prevState == .purr360) && next != .spinFall && next != .purr360 {
            if prevState == .spinFall {
                shake.reset()
                shakeCooldownUntil = max(shakeCooldownUntil, clockSec + Self.cooldownSec)
            }
        }
        if next == .sit || next == .loading || next == .lieDown || next == .sleep || (next == .wake && prevState != .lieDown && prevState != .sleep) {
            restAnchorPos = typingSteppedAside ? typingAnchorPos : (lastMousePos ?? catPos)
        }
        clipTime = startNorm
        if next == .roll { rollAccum = 0 }
        if next == .loading { loadingIdleSec = 0 }
        onStateChange?(next, prevState)
    }

    private func finishLockedState(ptrGx: Float, ptrGz: Float, catGx: Float, catGz: Float) {
        let exitDist = hypot(ptrGx - catGx, ptrGz - catGz)
        if exitDist > Self.reach + 10.0 {
            let excess = exitDist - Self.reach
            let topSpeed = CatMath.clamp(excess * 3.8, 1800.0, 4200.0)
            catchupDash = CatchupDash(v: 150.0, elapsed: 0, maxSpeed: topSpeed, brakeEntryV: nil)
            desiredHeading = atan2(ptrGx - catGx, ptrGz - catGz)
            transition(to: .walk, blend: 0.12)
            smoothSpeed = max(Self.walkOn + 25.0, min(smoothSpeed, Self.runOn - 20.0))
        } else {
            transition(to: .idle, blend: 0.14)
        }
    }

    func triggerMeow(loud: Float = 1.0) {
        // 连按音量时跳过气泡弹出前摇，反馈更干脆
        meowTimer = (meowTimer > 0.13) ? 0.13 : 0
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

    /// 兼容旧调用签名（Bool -> TypingAvoidanceMode）
    func step(dt rawDt: Double, animDt rawAnimDt: Double? = nil, sample s: MouseSample, scale: Float, hideTyping: Bool, shrinkOnMenu: Bool = true) {
        step(
            dt: rawDt,
            animDt: rawAnimDt,
            sample: s,
            scale: scale,
            typingAvoidance: hideTyping ? .hide : .off,
            screenFrame: nil,
            shrinkOnMenu: shrinkOnMenu,
            yarnPresent: false
        )
    }

    func step(
        dt rawDt: Double,
        animDt rawAnimDt: Double? = nil,
        sample s: MouseSample,
        scale: Float,
        typingAvoidance: TypingAvoidanceMode,
        screenFrame: CGRect? = nil,
        shrinkOnMenu: Bool = true,
        yarnPresent: Bool = false
    ) {
        let dt = min(0.05, max(0.0005, rawDt))
        let dtF = Float(dt)
        // 解耦物理子步 dt (<=0.05s) 与动画/状态时钟 animDt (<=0.25s)，防止 5Hz 深睡呼吸周期被拖慢 4 倍
        let animDt = min(0.25, max(dt, rawAnimDt ?? rawDt))
        let animDtF = Float(animDt)

        let input = updateInteractionInputs(
            dt: dt, dtF: dtF, animDt: animDt, sample: s, scale: scale,
            typingAvoidance: typingAvoidance, screenFrame: screenFrame, shrinkOnMenu: shrinkOnMenu
        )
        let coords = stepKinematics(
            dt: dt, dtF: dtF, animDt: animDt, sample: s,
            effScale: input.effScale, movePx: input.movePx,
            mdx: input.mdx, mdy: input.mdy,
            pointerActive: input.pointerActive, wakeDist: input.wakeDist
        )
        advanceStateMachine(
            dt: dt, dtF: dtF, animDt: animDt, animDtF: animDtF, sample: s,
            movePx: input.movePx, wakeDist: input.wakeDist, anyClick: input.anyClick,
            yarnPresent: yarnPresent,
            ptrGx: coords.ptrGx, ptrGz: coords.ptrGz, catGx: coords.catGx, catGz: coords.catGz
        )
        composePoseAndHitRings(dtF: dtF, animDtF: animDtF, sample: s, effScale: input.effScale)
    }

    /// 计算打字侧移安全目标点：优先向距屏幕中心更宽裕的一侧偏移 125*scale，并严格夹紧在屏幕安全边距内
    static func computeStepAsideTarget(anchor: CGPoint, screenFrame: CGRect?, effScale: Float) -> CGPoint {
        let offset = CGFloat(typingAsideOffsetPt * max(0.5, effScale))
        guard let sf = screenFrame, sf.width > 160, sf.height > 160 else {
            return CGPoint(x: anchor.x + offset, y: anchor.y)
        }
        let margin = min(typingScreenMarginPt, min(sf.width, sf.height) * 0.25)
        let minX = sf.minX + margin
        let maxX = sf.maxX - margin
        let minY = sf.minY + margin
        let maxY = sf.maxY - margin
        let preferRight = anchor.x <= sf.midX
        var tx = max(minX, min(maxX, anchor.x + (preferRight ? offset : -offset)))
        if abs(tx - anchor.x) < 60.0 {
            let alt = max(minX, min(maxX, anchor.x + (preferRight ? -offset : offset)))
            if abs(alt - anchor.x) > abs(tx - anchor.x) {
                tx = alt
            }
        }
        let ty = max(minY, min(maxY, anchor.y))
        return CGPoint(x: tx, y: ty)
    }

    private func updateInteractionInputs(
        dt: Double, dtF: Float, animDt: Double,
        sample s: MouseSample, scale: Float,
        typingAvoidance: TypingAvoidanceMode, screenFrame: CGRect?, shrinkOnMenu: Bool
    ) -> (effScale: Float, movePx: Float, mdx: Float, mdy: Float, pointerActive: Bool, wakeDist: Float, anyClick: Bool) {
        clockSec += animDt
        let k = max(0.5, scale)

        // 菜单弹出时快速缩身至 0.58（传给 Shader 内部缩放，绝不重建窗口纹理；exp(-28*dt) 约 80~100ms 到位）
        let targetShrink: Float = (shrinkOnMenu && s.menuOpen) ? 0.58 : 1.0
        if abs(targetShrink - shrinkFactor) < 1e-4 {
            shrinkFactor = targetShrink
        } else {
            shrinkFactor += (targetShrink - shrinkFactor) * (1.0 - exp(-28.0 * dtF))
        }

        let effScale = k * shrinkFactor
        lastEffectiveScale = effScale
        let prevM = lastMousePos ?? s.position
        lastMousePos = s.position
        let mdx = Float(s.position.x - prevM.x)
        let mdy = Float(s.position.y - prevM.y)
        let movePx = hypot(mdx, mdy)

        // 帧率无关的移动活跃判定：跨帧累计微小位移，避免 120Hz 高刷把单帧像素阈值放大百倍
        if movePx > 0.02 {
            idleMoveAccum += movePx
            if idleMoveAccum >= 0.45 {
                idleMoveAccum = 0
                pointerStillSec = 0
            } else {
                pointerStillSec += dt
            }
        } else {
            pointerStillSec += dt
            idleMoveAccum = max(0, idleMoveAccum - 2.0 * dtF)
        }
        let pointerActive = (pointerStillSec < 0.14)
        let restingNow = (state == .sleep || state == .lieDown || state == .sit || state == .stretch || state == .play)
        let wakeDist = hypot(Float(s.position.x - restAnchorPos.x), Float(s.position.y - restAnchorPos.y))
        let anyClick = (s.leftClicks + s.rightClicks + s.otherClicks) > 0

        // 摇晃识别（spinFall 期间跳过采样，防止起身瞬间二次连晕）
        if state != .spinFall && movePx > 0.5 && shake.add(x: Float(s.position.x), y: Float(s.position.y), timeMs: clockSec * 1000.0) {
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

        // 打字避让三态闭环（关闭 / 侧移观看 / 透明隐身）
        switch typingAvoidance {
        case .off:
            typingHidden = false
            typingSteppedAside = false
            typingActiveInStepAside = false
        case .hide:
            typingSteppedAside = false
            typingActiveInStepAside = false
            if s.keyPresses > 0 && idleDuration > 0.3 {
                if !typingHidden {
                    typingAnchorPos = s.position
                }
                typingHidden = true
            }
            if pointerActive || anyClick || abs(s.scrollDelta) > 0.5 {
                typingHidden = false
            }
        case .stepAside:
            typingHidden = false
            let sleepingOrLying = (state == .sleep || state == .lieDown)
            if typingSteppedAside {
                let movedFromAnchor = distanceFromTypingAnchor(s.position) > 2.0
                if movedFromAnchor || anyClick || abs(s.scrollDelta) > 0.5 || s.leftHeld {
                    typingSteppedAside = false
                    typingActiveInStepAside = false
                    idleDuration = 0
                } else if s.keyPresses > 0 {
                    typingLastKeyClock = clockSec
                    if !sleepingOrLying {
                        typingActiveInStepAside = true
                        if state == .stretch || state == .play {
                            transition(to: .sit, blend: 0.14)
                        }
                    }
                } else if typingActiveInStepAside && (clockSec - typingLastKeyClock) >= Self.typingPauseReleaseSec {
                    typingActiveInStepAside = false
                }
            } else if !sleepingOrLying && s.keyPresses > 0 && idleDuration > 0.3 {
                typingSteppedAside = true
                typingActiveInStepAside = true
                typingAnchorPos = s.position
                typingLastKeyClock = clockSec
                typingAsideTarget = Self.computeStepAsideTarget(anchor: s.position, screenFrame: screenFrame, effScale: effScale)
                restAnchorPos = s.position
                if state == .stretch || state == .play {
                    transition(to: .idle, blend: 0.12)
                }
            }
        }
        let targetTypingAlpha: Float = typingHidden ? 0.0 : 1.0
        if abs(targetTypingAlpha - typingAlpha) < 1e-4 {
            typingAlpha = targetTypingAlpha
        } else {
            typingAlpha += (targetTypingAlpha - typingAlpha) * (1.0 - exp(-10.0 * dtF))
        }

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

        // 音量变化触发喵叫（调高大声喵叫，调低轻声咪叫；打字全透明隐身时仅播音效不挂气泡防复显陈旧弹窗）
        if let _ = s.volumeChanged {
            let loud: Float = s.volumeIncreased ? 0.9 : 0.35
            if typingHidden {
                onMeow?(loud)
            } else {
                triggerMeow(loud: loud)
            }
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
            if isDragging && state == .drag {
                transition(to: .idle, blend: 0.16)
            }
            leftDownTime = -1
            isDragging = false
        }

        // 点击触发独立高响应拍爪叠加层（不中断 walk/run，支持连点队列接力）
        if state != .spinFall {
            if s.otherClicks > 0 {
                idleDuration = 0
                enqueuePaw(.both, at: s.position)
            }
            if s.rightClicks > 0 {
                idleDuration = 0
                enqueuePaw(.right, at: s.position)
            }
            if s.leftClicks > 0 {
                idleDuration = 0
                enqueuePaw(.left, at: s.position)
            }
        }

        // 休眠/静坐态仅当真正达到唤醒阈值才计为活跃，免疫 <wakePx 微抖误拉满 120Hz
        let asideMoving = isTypingSteppedAsideMoving
        let significantMove = restingNow ? (wakeDist > wakeThresholdForCurrentState) : pointerActive
        let hadInput = significantMove || anyClick || abs(s.scrollDelta) > 0.5 || s.leftHeld || catchupDash != nil || clockSec < demoHoldUntil || asideMoving
        if hadInput {
            idleDuration = 0
        } else if typingSteppedAside && typingActiveInStepAside {
            // 持续打字期间允许进入坐下端坐，但冻结在 sleep/stretch 触发阈值之前保持安静等待
            idleDuration = min(idleDuration + animDt, Self.sitAfter + 0.2)
        } else {
            idleDuration += animDt
        }

        return (effScale, movePx, mdx, mdy, pointerActive, wakeDist, anyClick)
    }

    private func stepKinematics(
        dt: Double, dtF: Float, animDt: Double,
        sample s: MouseSample, effScale: Float, movePx: Float,
        mdx: Float, mdy: Float, pointerActive: Bool, wakeDist: Float
    ) -> (ptrGx: Float, ptrGz: Float, catGx: Float, catGz: Float) {
        // 瞬移冲刺与水平拉拽（判断未截断的 animDt，防止 5Hz 唤醒首帧常速滑动误触发冲刺）
        if movePx > Self.jumpPx && animDt < 0.07 {
            dashTimer = 0.3
        }
        if dashTimer > 0 { dashTimer = max(0, dashTimer - dt) }

        let sinE = max(0.25, CatMath.sinElev)
        // 打字侧移态将导航目标切至屏幕安全侧位点，停稳后朝向光标端坐
        let targetScreenPos = typingSteppedAside ? typingAsideTarget : s.position
        let targetReach: Float = typingSteppedAside ? 2.0 : Self.reach

        // 精确地面坐标映射：Cocoa +Y 指向屏幕上 => 3D 地面 -Z（符号取反！）
        let ptrGx = Float(targetScreenPos.x) / effScale
        let ptrGz = -Float(targetScreenPos.y) / (effScale * sinE)
        var catGx = Float(catPos.x) / effScale
        var catGz = -Float(catPos.y) / (effScale * sinE)

        // 平滑估计指针地面速度，用于拐弯速度前瞻（lead）
        let instPtrVx = (mdx / effScale) / dtF
        let instPtrVz = (-mdy / (effScale * sinE)) / dtF
        let vAlpha = 1.0 - exp(-18.0 * dtF)
        ptrVelGx += (instPtrVx - ptrVelGx) * vAlpha
        ptrVelGz += (instPtrVz - ptrVelGz) * vAlpha
        let ptrSpd = hypot(ptrVelGx, ptrVelGz * pow(sinE, 0.62))

        let leashDx = Float(targetScreenPos.x - trailPos.x)
        let leashDy = Float(targetScreenPos.y - trailPos.y)
        let leashDist = hypot(leashDx, leashDy)
        let leashMax: Float = 12.0 * effScale

        // 速度前瞻偏移（lead: [0.045, 0.115]，上限 1.6 * reach）
        let leadT = typingSteppedAside ? Float(0.0) : CatMath.lerp(0.045, 0.115, CatMath.smoothstep(150.0, 420.0, ptrSpd))
        var leadX = ptrVelGx * leadT
        var leadZ = ptrVelGz * leadT
        let leadLen = hypot(leadX, leadZ)
        let leadCap = 1.6 * Self.reach
        if leadLen > leadCap {
            leadX *= leadCap / leadLen
            leadZ *= leadCap / leadLen
        }
        let aimDx = (ptrGx - catGx) + leadX
        let aimDz = (ptrGz - catGz) + leadZ
        let aimDist = hypot(aimDx, aimDz)

        let asideMoving = isTypingSteppedAsideMoving
        if typingSteppedAside && !asideMoving && state != .spinFall && state != .purr360 {
            // 侧位停稳后面向光标锚点观看
            let anchorGx = Float(typingAnchorPos.x) / effScale
            let anchorGz = -Float(typingAnchorPos.y) / (effScale * sinE)
            if hypot(anchorGx - catGx, anchorGz - catGz) > 1.0 {
                desiredHeading = atan2(anchorGx - catGx, anchorGz - catGz)
            }
        } else if (catchupDash != nil || asideMoving) && state != .spinFall && state != .purr360 {
            let cDx = ptrGx - catGx
            let cDz = ptrGz - catGz
            if hypot(cDx, cDz) > 4.0 {
                desiredHeading = atan2(cDx, cDz)
            }
        } else if leashDist > leashMax || (pointerActive && aimDist > 0.45 * Self.reach) {
            if leashDist > leashMax {
                trailPos.x = targetScreenPos.x - CGFloat(leashDx / leashDist * leashMax)
                trailPos.y = targetScreenPos.y - CGFloat(leashDy / leashDist * leashMax)
            }
            if aimDist > CatMath.lerp(0.45, 0.2, CatMath.smoothstep(150.0, 420.0, ptrSpd)) * Self.reach {
                desiredHeading = atan2(aimDx, aimDz)
            }
        } else if idleDuration > Self.faceAfter && !s.leftHeld && state != .spinFall && state != .purr360 {
            // 静止转正至镜头前微侧 [-1.25,-0.55] 或 [0.55,1.25]（cos > 0 面向玩家）
            let cur = CatMath.wrapAngle(desiredHeading)
            let alreadyFacing = (cur >= -1.35 && cur <= -0.5) || (cur >= 0.5 && cur <= 1.35)
            if !alreadyFacing {
                desiredHeading = sin(cur) <= 0 ? (-38 * CatMath.deg) : (38 * CatMath.deg)
            }
        }

        // <= 5ms 固定子步长解算临界阻尼转向弹簧与追随拉拽
        // 睡眠/趴卧微抖未达唤醒阈值时锁定位姿，杜绝睡梦中轻微平移 1~2pt
        let locked = (state == .spinFall || state == .purr360 || ((state == .sleep || state == .lieDown) && wakeDist <= Self.wakePx))
        let subSteps = max(1, Int(ceil(dtF / 0.005)))
        let sdt = dtF / Float(subSteps)
        let omega: Float = 21.0
        var totalMoveGround: Float = 0

        for _ in 0..<subSteps {
            if !locked {
                var diff = CatMath.wrapAngle(desiredHeading - heading)
                if abs(diff) > 2.6 && turnSign == 0 {
                    turnSign = sin(heading) > 0 ? -1.0 : 1.0
                }
                let diffSign: Float = diff >= 0 ? 1.0 : -1.0
                if abs(diff) > 2.4 && turnSign != 0 && diffSign != turnSign {
                    diff += CatMath.tau * turnSign
                } else {
                    turnSign = abs(diff) > 0.6 ? diffSign : 0.0
                }
                let acc = omega * omega * diff - 2.0 * omega * yawVel
                yawVel = CatMath.clamp(yawVel + acc * sdt, -17.0, 17.0)
                heading = CatMath.wrapAngle(heading + yawVel * sdt)
            } else {
                yawVel = 0
                turnSign = 0
            }

            let dx = ptrGx - catGx
            let dz = ptrGz - catGz
            let dist = hypot(dx, dz)

            if locked {
                // spinFall 与 purr360 期间完全锁定原地演完动作，彻底消除停住->硬拖->停住卡顿
            } else if dist > targetReach {
                let excess = dist - targetReach
                let advance: Float
                if var dash = catchupDash {
                    // 仅在最后 50pt 才启动柔和收脚刹车；若刹车中鼠标再次被甩远(>1.4×刹车区)，立刻解除锁存恢复二次加速
                    let brakeZone: Float = 50.0 / effScale
                    if dash.brakeEntryV != nil && excess > brakeZone * 1.4 {
                        dash.brakeEntryV = nil
                    }
                    if excess > brakeZone && dash.brakeEntryV == nil {
                        dash.elapsed += sdt
                        dash.maxSpeed = CatMath.clamp(max(dash.maxSpeed, excess * 3.8), 1800.0, 4200.0)
                        let accel = 1200.0 + 4800.0 * dash.elapsed
                        dash.v = min(dash.v + accel * sdt, dash.maxSpeed)
                    } else {
                        let entryV = dash.brakeEntryV ?? dash.v
                        dash.brakeEntryV = entryV
                        let u = CatMath.clamp(excess / max(1.0, brakeZone), 0.0, 1.0)
                        let endV: Float = 65.0
                        dash.v = endV + max(0.0, entryV - endV) * pow(u, 1.5)
                    }
                    advance = min(excess, dash.v * sdt)
                    if (excess - advance) < 5.0 {
                        catchupDash = nil
                    } else {
                        catchupDash = dash
                    }
                } else if typingSteppedAside {
                    // 侧移让路采用稳健慢跑/散步速度（上限 210 ground/s），视觉柔和不突兀
                    let stepV = min(210.0, max(55.0, excess * 3.2))
                    advance = min(excess, stepV * sdt)
                } else {
                    // 核心修复：towMax=34 是「最大允许落后距离」，而非单步最大步长！
                    let rem = min(excess * exp(-sdt / 0.026), 34.0)
                    advance = max(0.0, excess - rem)
                }
                let mx = (dx / dist) * advance
                let mz = (dz / dist) * advance
                catGx += mx
                catGz += mz
                totalMoveGround += hypot(mx, mz)
            } else {
                catchupDash = nil
                if !typingSteppedAside {
                    // 鼠标在身旁/内侧时柔和对齐到前爪理想位置 (backLag = 0.06)
                    let goalGx = ptrGx - sin(heading) * Self.reach
                    let goalGz = ptrGz - cos(heading) * Self.reach
                    let ex = goalGx - catGx
                    let ez = goalGz - catGz
                    let err = hypot(ex, ez)
                    if err > 0.05 {
                        let maxBack: Float = 200.0 * sdt
                        let stepBack = min(err * (1.0 - exp(-sdt / 0.06)), maxBack)
                        let mx = (ex / err) * stepBack
                        let mz = (ez / err) * stepBack
                        catGx += mx
                        catGz += mz
                        totalMoveGround += hypot(mx, mz)
                    }
                }
            }
        }

        // 地面坐标写回 Cocoa 屏幕坐标（静止态跳过写回，彻底消除 Float/Double 往返漂移）
        if totalMoveGround > 0 {
            catPos.x = CGFloat(catGx * effScale)
            catPos.y = CGFloat(-catGz * effScale * sinE)
        }

        // 静止转正产生的微位移不计入步态速度；鼠标停稳且靠近目标时迅速刹停，彻底消灭原地踏步抽搐
        let activelyMoving = (pointerActive || dashTimer > 0 || catchupDash != nil || s.leftHeld || asideMoving)
        let instSpeed: Float = activelyMoving ? (totalMoveGround / dtF) : 0.0
        let speedSmoothK: Float = activelyMoving ? 10.0 : 22.0
        prevSmoothSpeed = smoothSpeed
        smoothSpeed += (instSpeed - smoothSpeed) * (1.0 - exp(-speedSmoothK * dtF))
        if !activelyMoving && smoothSpeed < Self.walkOn {
            smoothSpeed = 0
        }

        // 加减速推力惯性（归一化平滑加速度）
        let instAccel = (smoothSpeed - prevSmoothSpeed) / dtF
        let targetPush = CatMath.clamp(instAccel / 900.0, -1.0, 1.0)
        pushImpulse += (targetPush - pushImpulse) * (1.0 - exp(-10.0 * dtF))
        if !activelyMoving && smoothSpeed < Self.walkOff {
            pushImpulse *= exp(-12.0 * dtF)
        }

        return (ptrGx, ptrGz, catGx, catGz)
    }

    private static let pounceBeats: [(time: Float, accent: Bool)] = [(2.95, true)]
    private static let batBeats: [(time: Float, accent: Bool)] = [(0.45, false), (1.45, false), (2.45, false), (3.45, true)]
    private static let kickBeats: [(time: Float, accent: Bool)] = [(0.60, false), (1.30, false), (2.50, false), (3.50, false), (4.50, false)]
    private static let bounceBeats: [(time: Float, accent: Bool)] = [(0.35, false), (1.10, false), (1.85, false), (2.60, false), (3.35, true)]

    @inline(__always)
    private static func playBeats(for toy: PlayToyKind) -> [(time: Float, accent: Bool)] {
        switch toy {
        case .pounce: return pounceBeats
        case .bat:    return batBeats
        case .kick:   return kickBeats
        case .bounce: return bounceBeats
        }
    }

    private func advanceStateMachine(
        dt: Double, dtF: Float, animDt: Double, animDtF: Float,
        sample s: MouseSample, movePx: Float, wakeDist: Float, anyClick: Bool,
        yarnPresent: Bool,
        ptrGx: Float, ptrGz: Float, catGx: Float, catGz: Float
    ) {
        // 状态机主跳转逻辑
        let info = CatClips.clipInfo(for: state)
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
        } else if state == .spinFall {
            clipTime += dtF / info.duration
            if clipTime >= 1.0 {
                finishLockedState(ptrGx: ptrGx, ptrGz: ptrGz, catGx: catGx, catGz: catGz)
            }
        } else if state == .purr360 {
            clipTime += dtF / info.duration
            let farDist = hypot(ptrGx - catGx, ptrGz - catGz)
            purrFarSec = farDist > 120.0 ? (purrFarSec + dt) : 0
            if clipTime >= 1.0 || purrFarSec > 0.14 {
                finishLockedState(ptrGx: ptrGx, ptrGz: ptrGz, catGx: catGx, catGz: catGz)
            }
        } else if state == .wake {
            let rise = CatClips.riseAt(for: animal)
            let fast = wakeDist > Self.runWakePx || movePx > Self.runWakePx
            clipTime += dtF / (fast ? 0.26 / rise : info.duration)
            if (fast && clipTime >= rise) || clipTime >= 1.0 {
                transition(to: .idle, blend: 0.14)
            }
        } else if state == .lieDown {
            clipTime += animDtF / info.duration
            if wakeDist > Self.wakePx {
                transition(to: .wake, blend: 0.14)
            } else if clipTime >= 1.0 {
                transition(to: .sleep, blend: 0.08)
            }
        } else if state == .sleep {
            clipTime += animDtF / info.duration
            if wakeDist > Self.wakePx {
                transition(to: .wake, blend: 0.14)
            }
        } else if state == .sit {
            clipTime += animDtF / info.duration
            if s.systemBusy {
                transition(to: .loading, blend: 0.18)
            } else if wakeDist > Self.sitWakePx || anyClick || isDragging {
                transition(to: isDragging ? .drag : .idle, blend: 0.12)
            } else if !typingActiveInStepAside {
                if yarnPresent {
                    if !stretchDoneThisRest && idleDuration >= Self.autoStretchAfter {
                        stretchDoneThisRest = true
                        transition(to: .stretch, blend: 0.14)
                    } else if idleDuration > Self.yarnPresentSleepAfter {
                        transition(to: .lieDown, blend: 0.14, startNorm: CatClips.sitToLieAt(for: animal))
                    }
                } else {
                    if !stretchDoneThisRest && !playDoneThisRest && idleDuration >= Self.autoStretchAfter {
                        let pickPlay = forcePlayOverStretchForTest ?? (Double.random(in: 0..<1) < 0.75)
                        if pickPlay {
                            transition(to: .play, blend: 0.16)
                        } else {
                            stretchDoneThisRest = true
                            transition(to: .stretch, blend: 0.14)
                        }
                    } else if stretchDoneThisRest && !playDoneThisRest && idleDuration >= Self.autoStretchAfter + 3.3 {
                        transition(to: .play, blend: 0.16)
                    } else if playDoneThisRest && idleDuration >= Self.sleepAfter {
                        transition(to: .lieDown, blend: 0.14, startNorm: CatClips.sitToLieAt(for: animal))
                    }
                }
            }
        } else if state == .play {
            let prevT = playTime
            playTime += dtF
            let dur = currentToy.cycleDuration
            let prevMod = prevT - floor(prevT / dur) * dur
            let curMod = playTime - floor(playTime / dur) * dur
            for bt in Self.playBeats(for: currentToy) {
                let crossed = curMod >= prevMod
                    ? (prevMod < bt.time && curMod >= bt.time)
                    : (prevMod < bt.time || curMod >= bt.time)
                if crossed {
                    onPlayBeat?(bt.accent)
                }
            }
            if wakeDist > Self.sitWakePx || anyClick || isDragging || yarnPresent || (typingSteppedAside && typingActiveInStepAside) {
                playDoneThisRest = true
                transition(to: isDragging ? .drag : (typingSteppedAside ? .sit : .idle), blend: 0.12)
            } else if clockSec >= demoHoldUntil && playTime >= playTargetDuration {
                playDoneThisRest = true
                transition(to: .sit, blend: 0.18)
            }
        } else if state == .loading {
            clipTime += animDtF / info.duration
            if !s.systemBusy && clockSec >= demoHoldUntil {
                loadingIdleSec += animDt
                if wakeDist > Self.sitWakePx || anyClick || loadingIdleSec >= 1.2 {
                    transition(to: .idle, blend: 0.18)
                }
            } else {
                loadingIdleSec = 0
            }
        } else if isDragging {
            if state != .drag { transition(to: .drag, blend: 0.14) }
            let dragRate = smoothSpeed > Self.walkOff ? CatMath.clamp(smoothSpeed / 110.0, 0.5, 1.6) : 0.18
            clipTime += dtF / info.duration * dragRate
        } else if state == .stretch {
            clipTime += animDtF / info.duration
            if wakeDist > Self.sitWakePx || anyClick {
                transition(to: .idle, blend: 0.12)
            } else if clockSec >= demoHoldUntil && clipTime >= 1.0 {
                transition(to: .sit, blend: 0.18)
            }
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
                    clipTime += dtF / info.duration * CatMath.clamp(speed / 260.0, 0.9, 2.8)
                } else if state == .walk {
                    if speed > Self.runOn { transition(to: .run, blend: 0.12) }
                    else if speed < Self.walkOff { transition(to: .idle, blend: 0.18) }
                    clipTime += dtF / info.duration * CatMath.clamp(speed / 110.0, 0.45, 1.65)
                } else {
                    if speed > Self.runOn { transition(to: .run, blend: 0.12) }
                    else if speed > Self.walkOn { transition(to: .walk, blend: 0.12) }
                    clipTime += dtF / info.duration
                }
            }
        }
    }

    private func composePoseAndHitRings(dtF: Float, animDtF: Float, sample s: MouseSample, effScale: Float) {
        // 玩具显隐缩放系数平滑插值（进入 ~0.25s 弹入，离开快速缩回 <0.35s 归零）
        if state == .play {
            toyShow += (1.0 - toyShow) * (1.0 - exp(-9.0 * dtF))
            if toyShow > 0.999 { toyShow = 1.0 }
        } else if toyShow > 0 {
            toyShow *= exp(-16.0 * dtF)
            if toyShow < 0.005 { toyShow = 0 }
        }

        // 局部姿态采样 -> 微动作 & 运动惯性 -> 二阶弹簧平滑 -> 独立零延迟拍爪/发声 -> 叠加全局 heading
        var rawPose: CatPose
        if state == .play {
            rawPose = CatClips.samplePlay(toy: currentToy, time: playTime, animal: animal, heading: heading)
        } else {
            rawPose = CatClips.sample(state, t: clipTime, animal: animal, heading: heading, liftY: isDragging ? 8 : 0)
        }

        // 微生命力：偶发抖耳（每 2.5~6.0s 轻抖 0.25s）与静坐偷看屏幕前方玩家
        if state == .idle || state == .sit || state == .walk || state == .loading || state == .play {
            if clockSec >= earTwitchNextAt {
                earTwitchStartAt = clockSec
                earTwitchNextAt = clockSec + Double.random(in: 2.5...6.0)
            }
            let twitchElapsed = clockSec - earTwitchStartAt
            if twitchElapsed >= 0 && twitchElapsed <= 0.25 {
                let twitch = Float(sin(.pi * twitchElapsed / 0.25)) * 0.28
                rawPose.earL.pitch += twitch
                rawPose.earR.pitch += twitch * 0.85
            }
        }
        let lookFront = CatMath.wrapAngle(-heading)
        if state == .sit || state == .loading {
            rawPose.head.yaw += CatMath.clamp(lookFront, -0.38, 0.38) * (typingSteppedAside ? 0.35 : 0.65)
        } else if state == .idle {
            rawPose.head.yaw += CatMath.clamp(lookFront, -0.20, 0.20) * 0.5
        }

        PoseDynamics.applyMotionInertia(to: &rawPose, state: state, turnRate: yawVel * 0.8, push: pushImpulse)

        var localPose = dynamics.step(goal: rawPose, clip: state, dt: dtF, animDt: animDtF)

        // 仅对非弹簧管理的离散/黑名单字段执行短时长 smoothstep 过渡，消除白名单字段双重滞后
        if let from = blendFromPose {
            blendTimer += dtF
            let u = CatMath.smoothstep(0, blendDuration, blendTimer)
            localPose.legFL.curl = CatMath.lerp(from.legFL.curl, rawPose.legFL.curl, u)
            localPose.legFR.curl = CatMath.lerp(from.legFR.curl, rawPose.legFR.curl, u)
            localPose.legBL.curl = CatMath.lerp(from.legBL.curl, rawPose.legBL.curl, u)
            localPose.legBR.curl = CatMath.lerp(from.legBR.curl, rawPose.legBR.curl, u)
            localPose.eyes.open = CatMath.lerp(from.eyes.open, rawPose.eyes.open, u)
            localPose.eyes.happy = CatMath.lerp(from.eyes.happy, rawPose.eyes.happy, u)
            localPose.eyes.dizzy = CatMath.lerp(from.eyes.dizzy, rawPose.eyes.dizzy, u)
            localPose.mouth.open = CatMath.lerp(from.mouth.open, rawPose.mouth.open, u)
            localPose.tail.ground = CatMath.lerp(from.tail.ground, rawPose.tail.ground, u)
            localPose.tail.wave = CatMath.lerp(from.tail.wave, rawPose.tail.wave, u)
            if blendTimer >= blendDuration { blendFromPose = nil }
        }

        // 独立高响应拍爪叠加（加速 1.35x/连点 1.7x，边跑边拍不中断腿部步态）
        if var paw = activePaw {
            let hasQueued = !pawQueue.isEmpty
            let baseMul: Float = hasQueued ? 1.7 : 1.35
            let rateMul: Float = paw.t < CatClips.pawHit ? baseMul : baseMul * 1.15
            let preClipId: ClipId = paw.side == .left ? .pawLeft : (paw.side == .right ? .pawRight : .pawBoth)
            paw.t += (dtF / CatClips.clipInfo(for: preClipId).duration) * rateMul

            if !paw.hitFired && paw.t >= CatClips.pawHit {
                paw.hitFired = true
                onHit?(paw.side, s.position)
            }
            if hasQueued && paw.hitFired && paw.t > CatClips.pawHit + 0.06 {
                let nextSide = pawQueue.removeFirst()
                let mv: Float = (state == .walk || state == .run) ? 1.0 : 0.0
                paw = PawStrike(side: nextSide, t: 0.14, hitFired: false, chained: true, moveWeight: mv)
            }

            if paw.t >= 1.0 || state == .spinFall {
                activePaw = nil
            } else {
                // 在接力替换 paw 之后重算 activeClipId，消除首帧姿态错位
                let activeClipId: ClipId = paw.side == .left ? .pawLeft : (paw.side == .right ? .pawRight : .pawBoth)
                let uPose = CatClips.sample(activeClipId, t: paw.t, animal: animal, heading: heading)
                let dPose = CatClips.sample(activeClipId, t: 0.0, animal: animal, heading: heading)
                let movingTarget: Float = (state == .walk || state == .run) ? 1.0 : 0.0
                paw.moveWeight += (movingTarget - paw.moveWeight) * (1.0 - exp(-dtF / 0.05))
                let v = paw.moveWeight
                let n = (paw.chained ? 1.0 : CatMath.smoothstep(0.14, 0.22, paw.t)) * (1.0 - CatMath.smoothstep(0.76, 1.0, paw.t))

                // 拍击前爪直接覆盖，确保点击后抬爪/落爪利落醒目
                if paw.side == .left || paw.side == .both {
                    localPose.legFL.x = CatMath.lerp(localPose.legFL.x, uPose.legFL.x, n)
                    localPose.legFL.y = CatMath.lerp(localPose.legFL.y, uPose.legFL.y, n)
                    localPose.legFL.z = CatMath.lerp(localPose.legFL.z, uPose.legFL.z, n)
                    localPose.legFL.curl = CatMath.lerp(localPose.legFL.curl, uPose.legFL.curl, n)
                }
                if paw.side == .right || paw.side == .both {
                    localPose.legFR.x = CatMath.lerp(localPose.legFR.x, uPose.legFR.x, n)
                    localPose.legFR.y = CatMath.lerp(localPose.legFR.y, uPose.legFR.y, n)
                    localPose.legFR.z = CatMath.lerp(localPose.legFR.z, uPose.legFR.z, n)
                    localPose.legFR.curl = CatMath.lerp(localPose.legFR.curl, uPose.legFR.curl, n)
                }
                // 其余部位增量叠加（跑动时降低躯干/后腿干扰）
                let chestW: Float = 1.0 - 0.3 * v
                let pelvisW: Float = 1.0 - 0.55 * v
                let headW: Float = 1.0 - 0.15 * v
                let legW: Float = 1.0 - v
                localPose.chest.x += (uPose.chest.x - dPose.chest.x) * chestW
                localPose.chest.y += (uPose.chest.y - dPose.chest.y) * chestW
                localPose.chest.z += (uPose.chest.z - dPose.chest.z) * chestW
                localPose.chest.roll += (uPose.chest.roll - dPose.chest.roll) * chestW
                localPose.pelvis.y += (uPose.pelvis.y - dPose.pelvis.y) * pelvisW
                localPose.pelvis.z += (uPose.pelvis.z - dPose.pelvis.z) * pelvisW
                localPose.head.x += (uPose.head.x - dPose.head.x) * headW
                localPose.head.y += (uPose.head.y - dPose.head.y) * headW
                localPose.head.z += (uPose.head.z - dPose.head.z) * headW
                localPose.head.pitch += (uPose.head.pitch - dPose.head.pitch) * headW
                localPose.head.roll += (uPose.head.roll - dPose.head.roll) * headW
                localPose.earL.pitch += (uPose.earL.pitch - dPose.earL.pitch) * headW
                localPose.earR.pitch += (uPose.earR.pitch - dPose.earR.pitch) * headW
                localPose.earL.splay += (uPose.earL.splay - dPose.earL.splay) * headW
                localPose.earR.splay += (uPose.earR.splay - dPose.earR.splay) * headW
                localPose.legBL.z += (uPose.legBL.z - dPose.legBL.z) * legW
                localPose.legBR.z += (uPose.legBR.z - dPose.legBR.z) * legW
                localPose.tail.lift += (uPose.tail.lift - dPose.tail.lift) * headW
                localPose.tail.side += (uPose.tail.side - dPose.tail.side) * headW
                localPose.fx.impactL = max(localPose.fx.impactL, uPose.fx.impactL)
                localPose.fx.impactR = max(localPose.fx.impactR, uPose.fx.impactR)
                activePaw = paw
            }
        }

        if meowTimer >= 0 {
            meowTimer += animDtF
            let mNorm = meowTimer / 1.1
            if mNorm >= 1.0 {
                meowTimer = -1
            } else {
                CatClips.applyMeowOverlay(to: &localPose, amount: CatClips.meowAmount(mNorm), loud: meowLoud, timeSec: meowTimer, animal: animal)
            }
        }

        currentLocalPose = localPose
        var pose = localPose
        pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + heading)
        currentPose = pose

        // 正序双指针原地压缩更新点击扩散环，保持旧->新渲染层级顺序且零堆分配
        hitRings.removeAll(keepingCapacity: true)
        if !hitRingWorld.isEmpty {
            let invEff = 1.0 / max(effScale, 0.2)
            var writeIdx = 0
            for readIdx in 0..<hitRingWorld.count {
                let nextAge = hitRingWorld[readIdx].age + animDtF
                if nextAge < 0.5 {
                    let pos = hitRingWorld[readIdx].pos
                    hitRingWorld[writeIdx] = (pos: pos, age: nextAge)
                    writeIdx += 1
                    let dxL = Float(pos.x - catPos.x) * invEff
                    let dyL = Float(catPos.y - pos.y) * invEff
                    hitRings.append(HitRingEffect(localPos: V2(dxL, dyL), progress: nextAge / 0.5, radiusScale: 1.0))
                }
            }
            if writeIdx < hitRingWorld.count {
                hitRingWorld.removeSubrange(writeIdx..<hitRingWorld.count)
            }
        }
    }
}
