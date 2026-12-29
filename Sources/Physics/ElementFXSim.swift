import CoreGraphics
import Foundation

/// 固定 64 槽零堆分配元素特效粒子模拟器（局部 2D 逻辑坐标，Y 向下）
/// - 宠物世界位移反向推入存活粒子形成紧凑尾流（<= 108 逻辑单位）
/// - 严格遵循省电红线：仅 `.idle` / `.play`（且非打字避让态）允许偶发微逸散，
///   `.sit` / `.lieDown` / `.sleep` / `.stepAside` / `.hide` 绝不发射新粒子，`.hide` 或 `.none` 立即清槽
final class ElementFXSim {
    static let maxParticles = 64

    private var particles: [ElementParticle] = []
    private var trailAccum: Float = 0
    private var idleAccum: Float = 0
    private var nextIdleGap: Float = 0.62
    private var rngState: UInt32 = 0x5EED_1234

    var activeParticles: [ElementParticle] { particles }
    var hasActiveParticles: Bool { !particles.isEmpty }

    init() {
        particles.reserveCapacity(Self.maxParticles)
    }

    /// 轻量确定性 Xorshift32 随机数（零系统调用、热路径极速）
    @inline(__always)
    private func rand01() -> Float {
        var x = rngState
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        rngState = x
        return Float(x & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    @inline(__always)
    private func randRange(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * rand01()
    }

    func clear() {
        particles.removeAll(keepingCapacity: true)
        trailAccum = 0
        idleAccum = 0
    }

    private func spawn(_ p: ElementParticle) {
        if particles.count < Self.maxParticles {
            particles.append(p)
        } else {
            // 槽满时替换最旧粒子（近似年龄最大）以保持爆发反馈不断档
            var oldestIdx = 0
            var maxRatio: Float = -1
            for i in 0..<particles.count {
                let r = particles[i].age / max(0.05, particles[i].life)
                if r > maxRatio {
                    maxRatio = r
                    oldestIdx = i
                }
            }
            particles[oldestIdx] = p
        }
    }

    func step(
        dt rawDt: Float,
        theme: ElementFXTheme,
        state: ClipId,
        speed: Float,
        deltaScreenPt: CGPoint,
        effScale: Float,
        typingHidden: Bool,
        typingSteppedAside: Bool
    ) {
        guard theme != .none && !typingHidden else {
            if !particles.isEmpty || trailAccum != 0 || idleAccum != 0 {
                clear()
            }
            return
        }

        let dt = CatMath.clamp(rawDt, 0.0005, 0.05)
        let invScale = 1.0 / max(0.35, effScale)
        let shiftX = Float(deltaScreenPt.x) * invScale
        let shiftY = Float(deltaScreenPt.y) * invScale

        // 1. 更新存活粒子物理与原地双指针压缩清除过期/越界槽位
        var writeIdx = 0
        for readIdx in 0..<particles.count {
            var p = particles[readIdx]
            p.age += dt
            if p.age >= p.life { continue }

            // 世界位移反向推入局部坐标（Cocoa +Y 向上 vs 局部 2D +Y 向下）
            p.pos.x -= shiftX
            p.pos.y += shiftY

            // 按元素特征叠加微物理（火焰/暗影微升，冰霜飘落，地震下坠）
            switch theme {
            case .fire, .shadow:
                p.vel.y -= 26.0 * dt
            case .frost:
                p.vel.x += sin(p.age * 9.0 + p.seed * 6.0) * 18.0 * dt
                p.vel.y += 14.0 * dt
            case .quake:
                p.vel.y += 110.0 * dt
            default:
                p.vel *= exp(-2.2 * dt)
            }
            p.pos += p.vel * dt
            p.rot += p.spin * dt

            // 距宠物中心 (0, -28) 超出 108 逻辑单位提前淘汰，防止越界堆积
            let dx = p.pos.x
            let dy = p.pos.y + 28.0
            if dx * dx + dy * dy > 108.0 * 108.0 { continue }

            particles[writeIdx] = p
            writeIdx += 1
        }
        if writeIdx < particles.count {
            particles.removeSubrange(writeIdx..<particles.count)
        }

        // 2. 运动尾流发射（打字避让稳态不发尾流）
        let isFastMove = (state == .run)
        let isMidMove = (state == .walk || state == .drag || state == .roll) && speed > 28.0
        if (isFastMove || isMidMove) && !typingSteppedAside {
            let rate: Float = isFastMove ? 36.0 : 16.0
            trailAccum += dt * rate
            while trailAccum >= 1.0 {
                trailAccum -= 1.0
                emitTrailParticle(theme: theme, fast: isFastMove)
            }
        } else {
            trailAccum = 0
        }

        // 3. 静止微逸散白名单：严格仅 .idle / .play 且非打字避让态允许触发
        let allowAmbient = (state == .idle || state == .play) && !typingSteppedAside
        if allowAmbient {
            idleAccum += dt
            if idleAccum >= nextIdleGap {
                idleAccum = 0
                nextIdleGap = randRange(0.48, 0.92)
                let count = rand01() > 0.55 ? 2 : 1
                for _ in 0..<count {
                    emitAmbientParticle(theme: theme)
                }
            }
        } else {
            idleAccum = 0
        }
    }

    private func emitTrailParticle(theme: ElementFXTheme, fast: Bool) {
        let isArc: Bool = (theme == .lightning && rand01() > 0.62)
        let p = ElementParticle(
            pos: V2(randRange(-16, 16), randRange(-14, 6)),
            vel: V2(randRange(-28, 28), randRange(theme == .fire ? -48 : -22, theme == .quake ? -10 : 10)),
            age: 0,
            life: randRange(fast ? 0.28 : 0.24, fast ? 0.48 : 0.40),
            size: randRange(fast ? 5.2 : 4.0, fast ? 7.8 : 6.2),
            rot: randRange(0, CatMath.tau),
            spin: randRange(-4.5, 4.5),
            seed: rand01(),
            kind: isArc ? 2 : (theme == .fire && rand01() > 0.65 ? 2 : 0),
            inFront: rand01() > 0.45
        )
        spawn(p)
    }

    private func emitAmbientParticle(theme: ElementFXTheme) {
        let angle = randRange(0, CatMath.tau)
        let rad = randRange(22, 34)
        let p = ElementParticle(
            pos: V2(cos(angle) * rad, -28.0 + sin(angle) * rad * 0.72),
            vel: V2(cos(angle) * randRange(6, 18), (theme == .frost ? 12.0 : -14.0) + randRange(-6, 6)),
            age: 0,
            life: 0.42,
            size: randRange(3.6, 5.4),
            rot: randRange(0, CatMath.tau),
            spin: randRange(-3.0, 3.0),
            seed: rand01(),
            kind: theme == .stardust ? 2 : 0,
            inFront: rand01() > 0.35
        )
        spawn(p)
    }

    // MARK: - 动作事件爆发接口

    func emitPawBurst(side: PawSide, localPos: V2, theme: ElementFXTheme) {
        guard theme != .none else { return }
        let count = side == .both ? 10 : 8
        for i in 0..<count {
            let ang = Float(i) / Float(count) * CatMath.tau + randRange(-0.2, 0.2)
            let spd = randRange(42, 92)
            spawn(ElementParticle(
                pos: localPos + V2(cos(ang) * 4, sin(ang) * 3),
                vel: V2(cos(ang) * spd, sin(ang) * spd * 0.72 - 12),
                age: 0,
                life: randRange(0.28, 0.46),
                size: randRange(4.8, 7.6),
                rot: ang,
                spin: randRange(-5.0, 5.0),
                seed: rand01(),
                kind: (i % 3 == 0) ? 2 : 1,
                inFront: true
            ))
        }
        if theme == .quake {
            spawn(ElementParticle(pos: localPos, vel: .zero, age: 0, life: 0.40, size: 12.0, rot: 0, spin: 0, seed: 0.9, kind: 1, inFront: false))
        }
    }

    func emitMeowBurst(loud: Float, theme: ElementFXTheme) {
        guard theme != .none else { return }
        let count = loud > 0.6 ? 9 : 6
        let origin = V2(0, -48)
        for i in 0..<count {
            let ang = Float(i) / Float(count) * CatMath.tau + randRange(-0.18, 0.18)
            let spd = randRange(36, 78) * (0.75 + 0.35 * loud)
            spawn(ElementParticle(
                pos: origin + V2(cos(ang) * 14, sin(ang) * 10),
                vel: V2(cos(ang) * spd, sin(ang) * spd * 0.8 - 10),
                age: 0,
                life: randRange(0.32, 0.50),
                size: randRange(4.4, 6.8),
                rot: ang,
                spin: randRange(-4.0, 4.0),
                seed: rand01(),
                kind: (i & 1) == 0 ? 2 : 1,
                inFront: true
            ))
        }
    }

    func emitFallBurst(theme: ElementFXTheme) {
        guard theme != .none else { return }
        let count = 12
        for i in 0..<count {
            let ang = Float(i) / Float(count) * CatMath.tau
            let spd = randRange(52, 108)
            spawn(ElementParticle(
                pos: V2(cos(ang) * 8, -10 + sin(ang) * 5),
                vel: V2(cos(ang) * spd, sin(ang) * spd * 0.62 - 22),
                age: 0,
                life: randRange(0.36, 0.56),
                size: randRange(5.5, 8.4),
                rot: ang,
                spin: randRange(-6.0, 6.0),
                seed: rand01(),
                kind: (i % 3 == 0) ? 2 : 1,
                inFront: i % 2 == 0
            ))
        }
        if theme == .quake {
            spawn(ElementParticle(pos: V2(0, -4), vel: .zero, age: 0, life: 0.48, size: 16.0, rot: 0, spin: 0, seed: 0.95, kind: 1, inFront: false))
        }
    }

    func emitThemePreviewBurst(theme: ElementFXTheme) {
        guard theme != .none else { return }
        clear()
        let count = 10
        let center = V2(0, -30)
        for i in 0..<count {
            let ang = Float(i) / Float(count) * CatMath.tau
            spawn(ElementParticle(
                pos: center + V2(cos(ang) * 26, sin(ang) * 20),
                vel: V2(cos(ang) * 44, sin(ang) * 32 - 8),
                age: 0,
                life: 0.52,
                size: randRange(5.2, 7.6),
                rot: ang,
                spin: randRange(-3.8, 3.8),
                seed: Float(i) / Float(count),
                kind: (i % 2 == 0) ? 2 : 1,
                inFront: i % 3 != 0
            ))
        }
        if theme == .quake {
            spawn(ElementParticle(pos: V2(0, -2), vel: .zero, age: 0, life: 0.48, size: 14.0, rot: 0, spin: 0, seed: 0.92, kind: 1, inFront: false))
        }
    }
}
