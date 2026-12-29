import Foundation
import simd

/// 犬类（棕狗、巴哥、腊肠、金毛）专属动作覆盖与品种特性（从 SpeciesCanine 拆分，高内聚易维护）
extension SpeciesCanine {
    private static let cachedIdle0 = CatClips.idle(0)
    private static let cachedSit0 = CatClips.sit(0)

    private static func plateau(_ q: Float, _ a: Float, _ b: Float, _ f: Float) -> Float {
        CatMath.smoothstep(a, a + f, q) * (1.0 - CatMath.smoothstep(b - f, b, q))
    }

    private static func bump(_ q: Float, _ c: Float, _ h: Float) -> Float {
        let g = abs(q - c) / h
        return g >= 1.0 ? 0.0 : (1.0 + cos(g * .pi)) * 0.5
    }

    private static func wagTail(_ p: inout CatPose, _ t: Float, _ freq: Float, _ amp: Float) {
        p.tail.side += amp * sin(CatMath.tau * freq * t)
        p.tail.curlSide += amp * 1.1 * (sin(CatMath.tau * (freq * t - 0.16)) + sin(CatMath.tau * 0.16))
    }

    private static func pant(_ p: inout CatPose, _ amount: Float, _ t: Float, _ freq: Float) {
        p.mouth.open = max(p.mouth.open, amount * (0.5 + 0.1 * sin(CatMath.tau * freq * t)))
    }

    private static func flareEars(_ p: inout CatPose, _ l: Float, _ r: Float, pitch: Float = 0) {
        p.earL.splay += l; p.earR.splay += r
        p.earL.pitch += pitch; p.earR.pitch += pitch
    }

    private static func headShakeDog(_ p: inout CatPose, _ t: Float, _ a: Float, _ b: Float, _ turns: Float) {
        guard t > a && t < b else { return }
        let k = (t - a) / (b - a)
        let env = pow(sin(.pi * k), 1.2)
        let s = sin(CatMath.tau * turns * k)
        let se = sin(CatMath.tau * (turns * k - 0.17))
        p.head.roll += 17 * CatMath.deg * env * s
        p.head.yaw += 14 * CatMath.deg * env * s
        p.chest.roll += 6 * CatMath.deg * env * sin(CatMath.tau * (turns * k - 0.1))
        p.pelvis.roll += 5 * CatMath.deg * env * sin(CatMath.tau * (turns * k - 0.22))
        flareEars(&p, env * (0.55 - 0.5 * se), env * (0.55 + 0.5 * se))
        p.tail.side -= 0.3 * env * sin(CatMath.tau * (turns * k - 0.3))
        p.eyes.open *= 1.0 - 0.95 * CatMath.smoothstep(0, 0.2, k) * (1.0 - CatMath.smoothstep(0.8, 1, k))
    }

    private static let sleepBase: CatPose = {
        var p = cachedIdle0
        p.pelvis = .init(x: 0, y: 11.5, z: -15, roll: 0)
        p.chest = .init(x: 0, y: 12, z: 6, roll: 0)
        p.head = .init(x: 3, y: 21.8, z: 21, yaw: 20 * CatMath.deg, pitch: 9 * CatMath.deg, roll: 7 * CatMath.deg)
        p.earL = .init(); p.earR = .init()
        p.legFL = .init(x: 13, y: 0, z: 45, curl: 0)
        p.legFR = .init(x: -9, y: 0, z: 43, curl: 0)
        p.legBL = .init(x: 21, y: 0, z: -9, curl: 0)
        p.legBR = .init(x: -20, y: 0, z: -10, curl: 0)
        p.tail = .init(lift: -8 * CatMath.deg, side: 66 * CatMath.deg, curlUp: 0, curlSide: 62 * CatMath.deg, wave: 0, phase: 0, ground: 1)
        p.eyes.open = 0
        p.shadow.scale = 1.05
        return p
    }()

    private static let cachedDogSleep0 = dogSleep(0)

    private static func dogSleep(_ t: Float) -> CatPose {
        var p = sleepBase
        let b = 0.5 - 0.5 * cos(CatMath.tau * t)
        p.root.squash = 1.0 + 0.035 * b
        p.chest.y += 1.4 * b; p.pelvis.y += b
        p.head.y += 0.6 * (0.5 - 0.5 * cos(CatMath.tau * (t - 0.08)))
        let twitch = bump(t, 0.7, 0.03) + 0.7 * bump(t, 0.77, 0.03)
        p.earL.splay += 0.25 * twitch
        p.tail.curlSide += 16 * CatMath.deg * twitch
        p.fx.zzz = 1.0; p.fx.phase = t
        return p
    }

    private static func dogLieDown(_ t: Float) -> CatPose {
        let idle0 = cachedIdle0
        let sit0 = cachedSit0
        let sleep0 = cachedDogSleep0
        var k1 = sit0; k1.head.pitch = 3 * CatMath.deg
        var k2 = idle0; k2.pelvis.y = 21; k2.pelvis.z = -14; k2.chest.y = 21; k2.chest.z = 11
        k2.head.y = 38; k2.head.z = 21; k2.head.yaw = 16 * CatMath.deg; k2.head.pitch = 17 * CatMath.deg
        k2.tail.lift = 34 * CatMath.deg; k2.tail.curlUp = 40 * CatMath.deg
        var k3 = sleep0; k3.pelvis.y = 13; k3.chest.y = 13.5; k3.chest.z = 6
        k3.head.x = 1; k3.head.y = 33; k3.head.z = 23; k3.head.yaw = 12 * CatMath.deg; k3.head.pitch = 4 * CatMath.deg; k3.head.roll = 2 * CatMath.deg
        k3.eyes.open = 0.6; k3.fx.zzz = 0
        var k3b = k3; k3b.head.y = 32
        var k4 = sleep0; k4.root.squash = 0.95; k4.head.y = 20.5; k4.fx.zzz = 0
        var p: CatPose
        if t < 0.15 { p = CatPose.lerp(idle0, k1, t / 0.15) }
        else if t < 0.19 { p = k1 }
        else if t < 0.29 { p = CatPose.lerp(k1, k2, (t - 0.19) / 0.10) }
        else if t < 0.60 { p = k2 }
        else if t < 0.75 { p = CatPose.lerp(k2, k3, (t - 0.60) / 0.15) }
        else if t < 0.81 { p = CatPose.lerp(k3, k3b, (t - 0.75) / 0.06) }
        else if t < 0.92 { p = CatPose.lerp(k3b, k4, (t - 0.81) / 0.11) }
        else { p = CatPose.lerp(k4, sleep0, (t - 0.92) / 0.08) }
        let u = CatMath.smoothstep(0.22, 0.68, t) * 0.45 + CatMath.clamp((t - 0.22) / 0.46, 0, 1) * 0.55
        let yaw = CatMath.tau * u
        let w = plateau(t, 0.21, 0.69, 0.08)
        p.root.yaw = yaw
        CatClips.turnFeetPublic(&p, yaw, CatMath.tau / 4.0, 0.56, 8, w, (0, 0.04, 0.5, 0.54))
        let k = yaw / CatMath.tau * 4.0
        p.chest.y += 1.2 * w * cos(CatMath.tau * 2 * k)
        p.pelvis.y += 1.1 * w * cos(CatMath.tau * (2 * k - 0.2))
        p.head.y += 1.5 * w * cos(CatMath.tau * (2 * k - 0.15))
        p.pelvis.roll += 4 * CatMath.deg * w * sin(CatMath.tau * k)
        flareEars(&p, 0.12 * w * (1 + cos(CatMath.tau * (2 * k - 0.3))), 0.12 * w * (1 + cos(CatMath.tau * (2 * k - 0.3))))
        let tw = 0.35 * bump(t, 0.91, 0.06)
        flareEars(&p, tw, tw)
        p.tail.side += 0.3 * plateau(t, 0.02, 0.26, 0.06) * sin(CatMath.tau * t * 14)
        p.fx.zzz = CatMath.smoothstep(0.93, 1.0, t)
        p.fx.phase = 0
        return p
    }

    private static func dogWake(_ t: Float) -> CatPose {
        let idle0 = cachedIdle0
        let sleep0 = cachedDogSleep0
        var k1 = sleep0; k1.head.y = 30; k1.head.z = 25; k1.head.yaw = 10 * CatMath.deg; k1.head.pitch = 2 * CatMath.deg; k1.head.roll = 8 * CatMath.deg; k1.eyes.open = 0.6; k1.fx.zzz = 0
        var k1b = k1; k1b.head.y = 31; k1b.head.roll = -4 * CatMath.deg
        var k2 = idle0; k2.pelvis.y = 22; k2.pelvis.z = -15; k2.chest.y = 17; k2.chest.z = 7; k2.head.y = 37; k2.head.z = 20; k2.head.pitch = 4 * CatMath.deg; k2.legFL.z = 24; k2.legFR.z = 24; k2.eyes.open = 0.7
        var k3 = idle0; k3.pelvis.y = 32; k3.pelvis.z = -18; k3.chest.y = 13; k3.chest.z = 7; k3.head.y = 30; k3.head.z = 20; k3.head.pitch = -8 * CatMath.deg; k3.legFL.x = 11; k3.legFL.z = 38; k3.legFR.x = -11; k3.legFR.z = 38; k3.legBL.x = 11; k3.legBL.z = -18; k3.legBR.x = -11; k3.legBR.z = -18; k3.tail.lift = 70 * CatMath.deg; k3.eyes.open = 0
        var k4 = k3; k4.pelvis.y = 33.5; k4.pelvis.z = -19; k4.chest.y = 11.5; k4.head.y = 28.5; k4.head.pitch = -15 * CatMath.deg; k4.legFL.z = 40; k4.legFR.z = 40; k4.mouth.open = 0.75
        var k5 = idle0; k5.chest.y = 30.5; k5.chest.z = 15; k5.head.y = 54; k5.head.z = 24; k5.eyes.open = 0.8
        var p: CatPose
        if t < 0.13 { p = CatPose.lerp(sleep0, k1, t / 0.13) }
        else if t < 0.20 { p = CatPose.lerp(k1, k1b, (t - 0.13) / 0.07) }
        else if t < 0.34 { p = CatPose.lerp(k1b, k2, (t - 0.20) / 0.14) }
        else if t < 0.46 { p = CatPose.lerp(k2, k3, (t - 0.34) / 0.12) }
        else if t < 0.59 { p = CatPose.lerp(k3, k4, (t - 0.46) / 0.13) }
        else if t < 0.72 { p = CatPose.lerp(k4, k5, (t - 0.59) / 0.13) }
        else if t < 0.92 { p = CatPose.lerp(k5, idle0, (t - 0.72) / 0.20) }
        else { p = idle0 }
        p.fx.zzz = 1.0 - CatMath.smoothstep(0, 0.09, t)
        p.fx.phase = 0
        p.legFL.y += 4 * bump(t, 0.27, 0.05) + 3 * bump(t, 0.4, 0.05) + 5 * bump(t, 0.66, 0.05)
        p.legFR.y += 4 * bump(t, 0.31, 0.05) + 3 * bump(t, 0.43, 0.05) + 5 * bump(t, 0.7, 0.05)
        p.eyes.open *= 1.0 - bump(t, 0.17, 0.03)
        headShakeDog(&p, t, 0.71, 0.9, 4)
        p.tail.side += 0.45 * plateau(t, 0.46, 0.7, 0.06) * sin(CatMath.tau * t * 20) + 0.4 * plateau(t, 0.88, 1, 0.05) * sin(CatMath.tau * t * 20)
        return p
    }

    static func applyBarkOverlay(to p: inout CatPose, amount: Float, loud: Float, timeSec: Float) {
        let k = timeSec / 0.36
        let pulse = pow(max(0, 0.5 - 0.5 * cos(CatMath.tau * (k - 0.02))), 0.7)
        let m = CatMath.clamp(amount, 0, 1)
        let prevOpen = p.mouth.open
        let prevHappy = p.eyes.happy
        p.mouth.open = 0
        CatClips.applyCatMeowOverlay(to: &p, amount: amount * (0.3 + 0.7 * pulse), loud: loud, timeSec: timeSec)
        p.mouth.open = CatMath.lerp(prevOpen, m * (0.3 + 0.75 * pulse) * (0.7 + 0.3 * loud), CatMath.smoothstep(0, 0.3, m))
        p.fx.meow = max(p.fx.meow, m)
        p.eyes.happy = max(prevHappy, CatMath.smoothstep(0.3, 0.7, m))
        let h = m * (0.55 + 0.45 * loud)
        p.head.pitch -= 5 * CatMath.deg * h * pulse
        p.head.z += 2.5 * h * pulse
        p.chest.y += 1.5 * h * pulse
        p.pelvis.y -= h * pulse
        let avgPitch = (p.earL.pitch + p.earR.pitch) * 0.5
        let avgSplay = (p.earL.splay + p.earR.splay) * 0.5
        p.earL.pitch = CatMath.lerp(avgPitch, 0.15, m)
        p.earR.pitch = p.earL.pitch
        let sp = CatMath.lerp(avgSplay, 0.1 + 0.6 * pow(max(0, 0.5 - 0.5 * cos(CatMath.tau * (k - 0.2))), 0.7), m)
        p.earL.splay = sp; p.earR.splay = sp
    }

    static func applyStretch(_ p: inout CatPose, t: Float, liftY: Float) {
        let r = CatMath.clamp(liftY / 34.0, 0, 1)
        p.head.y += 3.5 - 2.0 * r
        p.head.pitch -= 9 * CatMath.deg
        p.head.roll += 5 * CatMath.deg * sin(CatMath.tau * t)
        p.pelvis.y += 1.2 * (0.5 - 0.5 * cos(CatMath.tau * 4 * t))
        p.earL.pitch = 0.04; p.earR.pitch = 0.04
        let sp = 0.08 + 0.06 * cos(CatMath.tau * (4 * t - 0.2))
        p.earL.splay = sp; p.earR.splay = sp
        p.tail.side = 0; p.tail.curlSide = 0
        wagTail(&p, t, 8, 34 * CatMath.deg)
        p.pelvis.x += 1.5 * sin(CatMath.tau * (8 * t - 0.1))
        pant(&p, 1.0, t, 8)
    }

    private static func applyBreedTrait(_ p: inout CatPose, species: AnimalSpeciesId, clip: ClipId, t: Float) {
        if species == .pug {
            let env: Float, freq: Float, amp: Float
            switch clip {
            case .idle:    freq = 9;  amp = 0.34; env = 1
            case .walk:    freq = 2;  amp = 0.30; env = 1
            case .run:     freq = 2;  amp = 0.20; env = 1
            case .sit:     freq = 10; amp = 0.36; env = 1
            case .loading: freq = 5;  amp = 0.26; env = 1
            case .drag:    freq = 8;  amp = 0.50; env = 1
            case .stretch: freq = 6;  amp = 0.24; env = plateau(t, 0.20, 0.84, 0.08)
            case .play:    freq = 9;  amp = 0.42; env = 1
            case .purr360: freq = 12; amp = 0.60; env = plateau(t, 0.05, 0.97, 0.06)
            case .wake:    freq = 20; amp = 0.40; env = plateau(t, 0.46, 1.0, 0.06)
            case .lieDown: freq = 14; amp = 0.30; env = plateau(t, 0.02, 0.26, 0.06)
            default:       freq = 0;  amp = 0;    env = 0
            }
            let k = amp * env
            let w1 = freq > 0 ? sin(CatMath.tau * freq * t) * k : 0
            let w2 = freq > 0 ? (sin(CatMath.tau * (freq * t - 0.12)) - (clip == .purr360 || clip == .wake || clip == .lieDown ? 0 : sin(-CatMath.tau * 0.12))) * k : 0
            p.tail = .init(lift: 0.05, side: w1, curlUp: 5.5, curlSide: 0.12 + 0.5 * w2, wave: 0, phase: 0, ground: 0)
            if clip == .sit || clip == .loading { p.tail.lift = 0; p.tail.curlUp = 4.4 }
            if clip == .roll { p.tail.lift = 1.4; p.tail.curlUp = 6.0 }
            if clip == .sit {
                p.head.roll += 17 * CatMath.deg * plateau(t, 0.2, 0.44, 0.05) - 15 * CatMath.deg * plateau(t, 0.58, 0.8, 0.05)
            }
            if clip == .walk || clip == .run {
                let s = sin(CatMath.tau * (t - 0.1)) * (clip == .walk ? 1.0 : 0.5)
                p.pelvis.roll += 6 * CatMath.deg * s
                p.pelvis.x += 1.6 * s
                p.chest.roll += 4 * CatMath.deg * s
            }
        } else if species == .dachshund {
            if clip == .idle {
                let k = plateau(t, 0.28, 0.92, 0.25)
                p.head.roll -= 12 * CatMath.deg * k
                p.head.y -= 7 * k; p.head.z += 2 * k
                p.head.pitch += CatMath.deg * k * (17 + 4 * sin(CatMath.tau * 9 * t))
                p.head.yaw += 14 * CatMath.deg * k * sin(CatMath.tau * 4 * t)
            }
            if clip == .roll {
                p.pelvis.y += 10; p.pelvis.z += 8
                p.chest.y += 10; p.chest.z -= 8
                p.head.y += 10; p.head.z -= 12; p.head.pitch += 0.25
            }
        } else if species == .golden {
            if clip != .roll {
                p.tail.lift = p.tail.lift * 0.28 - 0.16
                p.tail.curlUp *= 0.3
                p.tail.curlSide *= 0.7
            }
            if clip == .idle {
                let w = 1.8 * sin(CatMath.tau * 9 * t)
                p.pelvis.x += w; p.pelvis.roll -= 0.045 * w; p.chest.x -= 0.4 * w
            } else if clip == .walk {
                let w = 0.9 * sin(CatMath.tau * 2 * t)
                p.pelvis.x += w; p.pelvis.roll -= 0.045 * w; p.chest.x -= 0.4 * w
            } else if clip == .sit {
                let w = plateau(t, 0.05, 0.93, 0.05)
                p.mouth.open = max(p.mouth.open, w * (0.92 + 0.08 * sin(CatMath.tau * 8 * t)))
                p.head.pitch -= 5 * CatMath.deg * w
                p.eyes.happy = plateau(t, 0.5, 0.86, 0.04)
                p.pelvis.x += 0.9 * sin(CatMath.tau * 10 * t)
            }
        }
    }

    static func sample(_ id: ClipId, t: Float, base: CatPose, species: AnimalSpeciesId, liftY: Float) -> CatPose {
        var p = base
        switch id {
        case .idle:
            wagTail(&p, t, 9, 24 * CatMath.deg)
            let tilt = plateau(t, 0.4, 0.8, 0.09)
            p.head.roll += 12 * CatMath.deg * tilt; p.head.y -= tilt
            p.pelvis.x += 0.8 * sin(CatMath.tau * 9 * t)
        case .walk:
            wagTail(&p, t, 2, 26 * CatMath.deg)
            let b = 0.5 + 0.5 * cos(CatMath.tau * (2 * t - 0.55))
            p.earL.pitch = 0.05; p.earR.pitch = 0.05
            flareEars(&p, 0.05 + 0.2 * b, 0.05 + 0.2 * b)
            p.pelvis.roll += 2 * CatMath.deg * sin(CatMath.tau * 2 * t)
        case .run:
            let b = 0.5 + 0.5 * cos(CatMath.tau * (t - 0.72))
            p.earL.pitch = 0.75 - 0.35 * b; p.earR.pitch = p.earL.pitch
            p.earL.splay = 0.15 + 0.75 * b; p.earR.splay = p.earL.splay
            p.tail.lift += 12 * CatMath.deg; p.tail.curlUp += 10 * CatMath.deg
            pant(&p, 1.0, t, 1)
        case .sit:
            let w = plateau(t, 0.05, 0.93, 0.05)
            p.earR.splay = 0; p.earR.pitch = 0
            p.tail.curlSide = -100 * CatMath.deg; p.tail.side = 128 * CatMath.deg; p.tail.curlUp = 0
            wagTail(&p, t, 10, 17 * CatMath.deg)
            p.chest.y += 0.5 * w * (0.5 - 0.5 * cos(CatMath.tau * 16 * t))
            pant(&p, w, t, 16)
            p.head.pitch -= 4 * CatMath.deg * w
        case .loading:
            let l = plateau(t, 0.1, 0.48, 0.08)
            let r = plateau(t, 0.56, 0.94, 0.08)
            p.head.roll += 3 * CatMath.deg * l - 17 * CatMath.deg * r
            p.head.pitch += 7 * CatMath.deg
            p.head.x += 1.5 * l - 2.0 * r
            p.head.yaw -= 8 * CatMath.deg * r
            p.earL.splay = 0; p.earR.splay = 0
            let e = 0.14 * (bump(t, 0.19, 0.07) + bump(t, 0.65, 0.07))
            flareEars(&p, e, e)
            p.tail.curlSide = -100 * CatMath.deg; p.tail.side = 128 * CatMath.deg
            wagTail(&p, t, 5, 13 * CatMath.deg)
        case .lieDown:
            p = dogLieDown(t)
        case .sleep:
            p = dogSleep(t)
        case .wake:
            p = dogWake(t)
        case .purr360:
            let w = plateau(t, 0.05, 0.97, 0.09)
            let k = 0.5 + 0.5 * cos(CatMath.tau * (12 * t - 0.2))
            p.fx.purr = 0; p.tail.wave = 0; p.tail.curlSide = 0
            p.tail.lift = CatMath.lerp(p.tail.lift, 62 * CatMath.deg, w)
            p.tail.curlUp = CatMath.lerp(p.tail.curlUp, 45 * CatMath.deg, w)
            p.tail.side = 0
            let s = w * sin(CatMath.tau * 12 * t)
            p.tail.side += 42 * CatMath.deg * s
            p.tail.curlSide += 50 * CatMath.deg * w * sin(CatMath.tau * (12 * t - 0.15)) + cachedIdle0.tail.curlSide * (1.0 - w)
            p.pelvis.x += 2.6 * s; p.pelvis.roll -= 6 * CatMath.deg * s; p.chest.x -= 1.2 * s
            flareEars(&p, 0.1 * w + 0.4 * w * k, 0.1 * w + 0.4 * w * k)
            pant(&p, plateau(t, 0.1, 0.92, 0.07), t, 9)
        case .spinFall:
            let w = plateau(t, 0.07, 0.46, 0.06)
            flareEars(&p, 0.75 * w, 0.75 * w)
            p.earL.pitch *= (1.0 - w); p.earR.pitch *= (1.0 - w)
            pant(&p, plateau(t, 0.6, 0.87, 0.04), t, 14)
        case .drag:
            applyStretch(&p, t: t, liftY: liftY)
        case .stretch:
            let w = plateau(t, 0.18, 0.84, 0.10)
            p.earL.pitch = 0.06; p.earR.pitch = 0.06
            flareEars(&p, 0.14 * w, 0.14 * w)
            wagTail(&p, t, 3, 20 * CatMath.deg * w)
        case .play:
            wagTail(&p, t, 5, 28 * CatMath.deg)
            pant(&p, 0.55, t, 4)
            if abs(p.root.roll) > 1.2 {
                flareEars(&p, 0.28, 0.28, pitch: 0.1)
            } else {
                flareEars(&p, 0.12, 0.12)
            }
        case .meow:
            p = cachedIdle0
            applyBreedTrait(&p, species: species, clip: .idle, t: 0)
            applyBarkOverlay(to: &p, amount: CatClips.meowAmount(t), loud: 1.0, timeSec: t * 1.1)
            return p
        case .roll:
            let m = pow(max(0, 0.5 + 0.5 * cos(CatMath.tau * t - 130 * CatMath.deg)), 1.5)
            p.root.y = 2.0 * m
            p.shadow.scale = 1.0 - 0.06 * m
            p.earL.pitch = 2.0; p.earR.pitch = 2.0
            p.earL.splay = -0.1; p.earR.splay = -0.1
        default:
            break
        }
        applyBreedTrait(&p, species: species, clip: id, t: t)
        return p
    }
}
