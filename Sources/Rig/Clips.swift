import Foundation

/// 全部 18 个动作 Clip 枚举
enum ClipId: String, CaseIterable {
    case idle
    case walk
    case run
    case sit
    case loading
    case lieDown
    case sleep
    case wake
    case pawLeft
    case pawRight
    case pawBoth
    case spinFall
    case purr360
    case drag
    case stretch
    case play
    case meow
    case roll

    var displayName: String {
        englishName(for: .cat)
    }

    func englishName(for animal: AnimalSpeciesId) -> String {
        if self == .purr360 {
            if animal.isCanine { return "Wag and turn" }
            if animal == .hamster { return "Wash the face" }
            if animal == .rabbit { return "Jump for joy" }
        } else if self == .meow {
            if animal.isCanine { return "Bark" }
            if animal == .hamster { return "Squeak" }
            if animal == .rabbit { return "Thump" }
        }
        switch self {
        case .idle: return "Idle"
        case .walk: return "Walk"
        case .run: return "Run"
        case .sit: return "Sit"
        case .loading: return "Loading"
        case .lieDown: return "Lie down"
        case .sleep: return "Sleep"
        case .wake: return "Wake up"
        case .pawLeft: return "Left paw"
        case .pawRight: return "Right paw"
        case .pawBoth: return "Both paws"
        case .spinFall: return "Spin and fall"
        case .purr360: return "Purr and turn"
        case .drag: return "Drag"
        case .stretch: return "Stretch"
        case .play: return "Play"
        case .meow: return "Meow"
        case .roll: return "Roll"
        }
    }
}

struct ClipInfo {
    let id: ClipId
    let duration: Float
    let loop: Bool
    let frames: Int
    let next: ClipId?
    let strideLength: Float
    let hitTime: Float?
    let reach: (x: Float, z: Float)?
}

/// 全部 16 个动作曲线与插值工具
enum CatClips {
    private static let deg = CatMath.deg
    private static let tau = CatMath.tau
    private static let clamp = CatMath.clamp
    private static let lerp = CatMath.lerp
    private static let smooth = CatMath.smoothstep
    private static let frac: (Float) -> Float = { $0 - floor($0) }
    private static func sinT(_ q: Float) -> Float { sin(q * tau) }
    private static func cosT(_ q: Float) -> Float { cos(q * tau) }
    private static func bump(_ q: Float, _ center: Float, _ half: Float) -> Float {
        let g = abs(q - center) / half
        return g >= 1.0 ? 0.0 : (1.0 + cos(g * .pi)) * 0.5
    }
    private static func plateau(_ q: Float, _ a: Float, _ b: Float, _ f: Float) -> Float {
        smooth(a, a + f, q) * (1.0 - smooth(b - f, b, q))
    }

    static let pawHit: Float = 0.4
    static let pawReach: (x: Float, z: Float) = (5.0, 40.0)
    static let walkStride: Float = 40.0
    static let runStride: Float = 100.0
    static let riseAt: Float = 0.35

    /// 纯 switch 零哈希查表获取 ClipInfo（覆盖全部 18 个动作）
    @inline(__always)
    static func clipInfo(for id: ClipId) -> ClipInfo {
        switch id {
        case .idle:     return ClipInfo(id: .idle,     duration: 4.0,  loop: true,  frames: 32, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        case .walk:     return ClipInfo(id: .walk,     duration: 0.72, loop: true,  frames: 16, next: nil,    strideLength: walkStride, hitTime: nil,    reach: nil)
        case .run:      return ClipInfo(id: .run,      duration: 0.44, loop: true,  frames: 12, next: nil,    strideLength: runStride,  hitTime: nil,    reach: nil)
        case .sit:      return ClipInfo(id: .sit,      duration: 4.0,  loop: true,  frames: 32, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        case .loading:  return ClipInfo(id: .loading,  duration: 3.2,  loop: true,  frames: 32, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        case .lieDown:  return ClipInfo(id: .lieDown,  duration: 2.1,  loop: false, frames: 32, next: .sleep, strideLength: 0,          hitTime: nil,    reach: nil)
        case .sleep:    return ClipInfo(id: .sleep,    duration: 3.6,  loop: true,  frames: 32, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        case .wake:     return ClipInfo(id: .wake,     duration: 2.8,  loop: false, frames: 42, next: .idle,  strideLength: 0,          hitTime: nil,    reach: nil)
        case .pawLeft:  return ClipInfo(id: .pawLeft,  duration: 0.42, loop: false, frames: 16, next: .idle,  strideLength: 0,          hitTime: pawHit, reach: (pawReach.x, pawReach.z))
        case .pawRight: return ClipInfo(id: .pawRight, duration: 0.42, loop: false, frames: 16, next: .idle,  strideLength: 0,          hitTime: pawHit, reach: (-pawReach.x, pawReach.z))
        case .pawBoth:  return ClipInfo(id: .pawBoth,  duration: 0.52, loop: false, frames: 20, next: .idle,  strideLength: 0,          hitTime: pawHit, reach: (0, pawReach.z))
        case .spinFall: return ClipInfo(id: .spinFall, duration: 3.6,  loop: false, frames: 48, next: .idle,  strideLength: 0,          hitTime: nil,    reach: nil)
        case .purr360:  return ClipInfo(id: .purr360,  duration: 2.6,  loop: false, frames: 40, next: .idle,  strideLength: 0,          hitTime: nil,    reach: nil)
        case .drag:     return ClipInfo(id: .drag,     duration: 0.72, loop: true,  frames: 24, next: nil,    strideLength: walkStride, hitTime: nil,    reach: nil)
        case .stretch:  return ClipInfo(id: .stretch,  duration: 1.3,  loop: false, frames: 24, next: .sit,   strideLength: 0,          hitTime: nil,    reach: nil)
        case .play:     return ClipInfo(id: .play,     duration: 5.4,  loop: true,  frames: 32, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        case .meow:     return ClipInfo(id: .meow,     duration: 1.1,  loop: false, frames: 28, next: .idle,  strideLength: 0,          hitTime: nil,    reach: nil)
        case .roll:     return ClipInfo(id: .roll,     duration: 0.64, loop: true,  frames: 24, next: nil,    strideLength: 0,          hitTime: nil,    reach: nil)
        }
    }

    // MARK: - 基准姿态

    private static func standBase() -> CatPose {
        var p = CatPose.rest()
        p.pelvis.y = 28; p.pelvis.z = -16.5
        p.chest.y = 29.5; p.chest.z = 14
        p.head.y = 53; p.head.z = 23
        return p
    }

    private static let idleBase: CatPose = {
        var p = standBase()
        p.tail.lift = 50 * deg; p.tail.curlUp = 55 * deg
        p.tail.side = 0; p.tail.curlSide = 0
        return p
    }()

    private static let restStand = idle(0)

    private static let sitBase: CatPose = {
        var p = CatPose.rest()
        p.pelvis.y = 14; p.pelvis.z = -6
        p.chest.y = 33; p.chest.z = 3.5
        p.head.y = 62.5; p.head.z = 12; p.head.yaw = 0.47; p.head.roll = 0.15; p.head.pitch = -0.04
        p.legFL = .init(x: 7.5, y: 0, z: 18, curl: 0)
        p.legFR = .init(x: -7.5, y: 0, z: 18, curl: 0)
        p.legBL = .init(x: 16, y: 0, z: 8, curl: 0)
        p.legBR = .init(x: -16, y: 0, z: 8, curl: 0)
        p.tail = .init(lift: 0, side: 2.35, curlUp: 0, curlSide: -2.1, wave: 0, phase: 0, ground: 1)
        return p
    }()

    private static let sleepBase: CatPose = {
        var p = CatPose.rest()
        p.pelvis = .init(x: 6, y: 12, z: -15, roll: 0)
        p.chest = .init(x: -2, y: 12, z: 5, roll: 0)
        p.head = .init(x: 4, y: 14, z: 22, yaw: 52 * deg, pitch: 10 * deg, roll: 14 * deg)
        p.earL = .init(pitch: 8 * deg, splay: 6 * deg)
        p.earR = .init(pitch: 8 * deg, splay: 4 * deg)
        p.legFL = .init(x: 13, y: 0, z: 9, curl: 1)
        p.legFR = .init(x: -4, y: 0, z: 16, curl: 1)
        p.legBL = .init(x: 17, y: 0, z: 1, curl: 0.6)
        p.legBR = .init(x: -9, y: 0, z: -10, curl: 0.6)
        p.tail = .init(lift: -10 * deg, side: 84 * deg, curlUp: 0, curlSide: 140 * deg, wave: 0, phase: 0, ground: 1)
        p.eyes.open = 0
        p.shadow.scale = 1.05
        return p
    }()

    private static let restSleep = sleep(0)

    private static let rollBase: CatPose = {
        var p = CatPose.rest()
        p.root.pivotY = 22
        p.pelvis = .init(x: 0, y: 18, z: -10, roll: 0)
        p.chest = .init(x: 0, y: 26, z: 0, roll: 0)
        p.head = .init(x: 0, y: 21, z: 14, yaw: 0, pitch: 32 * deg, roll: 0)
        p.legFL = .init(x: 7, y: 3, z: 6, curl: 1)
        p.legFR = .init(x: -7, y: 3, z: 6, curl: 1)
        p.legBL = .init(x: 9, y: 2, z: -2, curl: 1)
        p.legBR = .init(x: -9, y: 2, z: -2, curl: 1)
        p.tail = .init(lift: -115 * deg, side: 0, curlUp: -120 * deg, curlSide: 0, wave: 0, phase: 0, ground: 0)
        return p
    }()

    // MARK: - 通用单调三次 Hermite 关键帧插值器

    // 拍平为单块连续 [Float] 存储（将 ~990 个小数组堆块压至极少数连续内存，省 ~40-50 KB 碎片）
    private struct KeyframeTrack {
        let times: [Float]
        let keyCount: Int
        /// 布局：[channel * keyCount * 3 + 0/1/2 * keyCount + keyIndex] 分别为 v, mi, mo
        let data: [Float]
        let lagByChannel: [Float]

        static let channelCount = 54

        static func unpack(_ p: CatPose) -> [Float] {
            [
                p.root.x, p.root.y, p.root.z, p.root.yaw, p.root.pitch, p.root.roll, p.root.pivotY, p.root.squash, // 0..7
                p.pelvis.x, p.pelvis.y, p.pelvis.z, p.pelvis.roll,                                                  // 8..11
                p.chest.x, p.chest.y, p.chest.z, p.chest.roll,                                                      // 12..15
                p.head.x, p.head.y, p.head.z, p.head.yaw, p.head.pitch, p.head.roll,                                // 16..21
                p.earL.pitch, p.earL.splay, p.earR.pitch, p.earR.splay,                                             // 22..25
                p.legFL.x, p.legFL.y, p.legFL.z, p.legFL.curl,                                                      // 26..29
                p.legFR.x, p.legFR.y, p.legFR.z, p.legFR.curl,                                                      // 30..33
                p.legBL.x, p.legBL.y, p.legBL.z, p.legBL.curl,                                                      // 34..37
                p.legBR.x, p.legBR.y, p.legBR.z, p.legBR.curl,                                                      // 38..41
                p.tail.lift, p.tail.side, p.tail.curlUp, p.tail.curlSide, p.tail.wave, p.tail.phase, p.tail.ground, // 42..48
                p.eyes.open, p.eyes.happy, p.eyes.dizzy,                                                            // 49..51
                p.fx.zzz, p.shadow.scale                                                                            // 52..53
            ]
        }

        static func pack(_ arr: UnsafeBufferPointer<Float>) -> CatPose {
            var p = CatPose.rest()
            p.root = .init(x: arr[0], y: arr[1], z: arr[2], yaw: arr[3], pitch: arr[4], roll: arr[5], pivotY: arr[6], squash: arr[7])
            p.pelvis = .init(x: arr[8], y: arr[9], z: arr[10], roll: arr[11])
            p.chest = .init(x: arr[12], y: arr[13], z: arr[14], roll: arr[15])
            p.head = .init(x: arr[16], y: arr[17], z: arr[18], yaw: arr[19], pitch: arr[20], roll: arr[21])
            p.earL = .init(pitch: arr[22], splay: arr[23])
            p.earR = .init(pitch: arr[24], splay: arr[25])
            p.legFL = .init(x: arr[26], y: arr[27], z: arr[28], curl: arr[29])
            p.legFR = .init(x: arr[30], y: arr[31], z: arr[32], curl: arr[33])
            p.legBL = .init(x: arr[34], y: arr[35], z: arr[36], curl: arr[37])
            p.legBR = .init(x: arr[38], y: arr[39], z: arr[40], curl: arr[41])
            p.tail = .init(lift: arr[42], side: arr[43], curlUp: arr[44], curlSide: arr[45], wave: arr[46], phase: arr[47], ground: arr[48])
            p.eyes.open = arr[49]; p.eyes.happy = arr[50]; p.eyes.dizzy = arr[51]
            p.fx.zzz = arr[52]; p.shadow.scale = arr[53]
            return p
        }

        init(_ frames: [(Float, CatPose, Bool)], tailLag: Float = 0, earLag: Float = 0, headLag: Float = 0) {
            let n = frames.count
            let ts = frames.map { $0.0 }
            let unpacked = frames.map { Self.unpack($0.1) }
            let isHit = frames.map { $0.2 }

            var flat = [Float](repeating: 0, count: Self.channelCount * n * 3)
            var slopes = [Float](repeating: 0, count: max(0, n - 1))
            for c in 0..<Self.channelCount {
                let baseV = c * n * 3
                let baseMi = baseV + n
                let baseMo = baseMi + n
                for i in 0..<n { flat[baseV + i] = unpacked[i][c] }
                for i in 0..<(n - 1) {
                    slopes[i] = (flat[baseV + i + 1] - flat[baseV + i]) / max(1e-5, ts[i + 1] - ts[i])
                }
                for i in 1..<(n - 1) {
                    if isHit[i] {
                        flat[baseMi + i] = 2.0 * slopes[i - 1]
                        flat[baseMo + i] = 0
                        continue
                    }
                    if slopes[i - 1] * slopes[i] > 0 {
                        let d0 = ts[i] - ts[i - 1]
                        let d1 = ts[i + 1] - ts[i]
                        let w1 = 2 * d1 + d0
                        let w2 = d1 + 2 * d0
                        let m = (w1 + w2) / (w1 / slopes[i - 1] + w2 / slopes[i])
                        flat[baseMi + i] = m
                        flat[baseMo + i] = m
                    }
                }
            }

            var lags = [Float](repeating: 0, count: Self.channelCount)
            for c in 16...21 { lags[c] = headLag }
            for c in 22...25 { lags[c] = earLag }
            for c in 42...48 { lags[c] = tailLag }

            self.times = ts
            self.keyCount = n
            self.data = flat
            self.lagByChannel = lags
        }

        func eval(_ q: Float) -> CatPose {
            let n = keyCount
            let clampedQ = clamp(q, 0, 1)
            return withUnsafeTemporaryAllocation(of: Float.self, capacity: Self.channelCount) { out in
                var cachedLag: Float = -1
                var seg = 0
                var dt: Float = 1
                var h00: Float = 1, h10: Float = 0, h01: Float = 0, h11: Float = 0
                data.withUnsafeBufferPointer { buf in
                    for c in 0..<Self.channelCount {
                        let lag = lagByChannel[c]
                        if lag != cachedLag {
                            cachedLag = lag
                            let tRaw = lag > 0
                                ? clamp(q - lag * smooth(0, 3 * lag, q) * (1 - smooth(1 - 3 * lag, 1, q)), 0, 1)
                                : clampedQ
                            seg = 0
                            while seg < n - 2 && tRaw >= times[seg + 1] { seg += 1 }
                            dt = max(1e-5, times[seg + 1] - times[seg])
                            let u = clamp((tRaw - times[seg]) / dt, 0, 1)
                            let u2 = u * u, u3 = u2 * u
                            h00 = 2 * u3 - 3 * u2 + 1
                            h10 = (u3 - 2 * u2 + u) * dt
                            h01 = 3 * u2 - 2 * u3
                            h11 = (u3 - u2) * dt
                        }
                        let baseV = c * n * 3
                        let baseMi = baseV + n
                        let baseMo = baseMi + n
                        out[c] = h00 * buf[baseV + seg] + h10 * buf[baseMo + seg] + h01 * buf[baseV + seg + 1] + h11 * buf[baseMi + seg + 1]
                    }
                }
                return Self.pack(UnsafeBufferPointer(out))
            }
        }
    }

    // MARK: - 通用姿态操作（镜像、原地踏步、甩头、叠加喵叫）

    private static func mirrorPose(_ q: CatPose) -> CatPose {
        var v = q
        swap(&v.earL, &v.earR)
        swap(&v.legFL, &v.legFR)
        swap(&v.legBL, &v.legBR)
        v.root.x = -v.root.x; v.root.yaw = -v.root.yaw; v.root.roll = -v.root.roll
        v.pelvis.x = -v.pelvis.x; v.pelvis.roll = -v.pelvis.roll
        v.chest.x = -v.chest.x; v.chest.roll = -v.chest.roll
        v.head.x = -v.head.x; v.head.yaw = -v.head.yaw; v.head.roll = -v.head.roll
        v.legFL.x = -v.legFL.x; v.legFR.x = -v.legFR.x
        v.legBL.x = -v.legBL.x; v.legBR.x = -v.legBR.x
        v.tail.side = -v.tail.side; v.tail.curlSide = -v.tail.curlSide
        v.eyes.lookX = -v.eyes.lookX
        swap(&v.fx.impactL, &v.fx.impactR)
        return v
    }

    private static func headShake(_ p: inout CatPose, _ q: Float, _ r: Float, _ g: Float, _ turns: Float) {
        if q <= r || q >= g { return }
        let w = (q - r) / (g - r)
        let env = pow(sin(.pi * w), 1.2)
        let s = sinT(turns * w)
        let sE = sinT(turns * w - 0.16)
        p.head.roll += 15 * deg * env * s
        p.head.yaw += 13 * deg * env * s
        p.earL.splay += 20 * deg * env * (0.6 - sE)
        p.earR.splay += 20 * deg * env * (0.6 + sE)
        p.chest.roll += 4 * deg * env * sinT(turns * w - 0.1)
        p.tail.curlSide -= 14 * deg * env * sinT(turns * w - 0.3)
        p.eyes.open *= 1.0 - 0.95 * smooth(0, 0.2, w) * (1 - smooth(0.8, 1, w))
    }

    static func turnFeetPublic(_ p: inout CatPose, _ yaw: Float, _ stepArc: Float, _ duty: Float, _ lift: Float, _ weight: Float, _ phases: (Float, Float, Float, Float)) {
        turnFeet(&p, yaw, stepArc, duty, lift, weight, phases)
    }

    private static func turnFeet(_ p: inout CatPose, _ yaw: Float, _ stepArc: Float, _ duty: Float, _ lift: Float, _ weight: Float, _ phases: (Float, Float, Float, Float)) {
        func apply(_ leg: inout CatPose.LegTarget, _ ph: Float) {
            let ea = frac(yaw / stepArc - ph)
            let ang: Float
            var zA: Float = 0, rq: Float = 0
            if ea < duty {
                ang = stepArc * (duty * 0.5 - ea)
            } else {
                let wa = (ea - duty) / (1 - duty)
                ang = stepArc * duty * (smooth(0, 1, wa) - 0.5)
                zA = sin(.pi * wa)
                rq = zA * zA
            }
            let a = ang * weight
            let x = leg.x, z = leg.z
            leg.x = x * cos(a) + z * sin(a)
            leg.z = z * cos(a) - x * sin(a)
            leg.y += lift * weight * zA
            leg.curl = max(leg.curl, 0.9 * weight * rq)
        }
        apply(&p.legFL, phases.0)
        apply(&p.legBR, phases.1)
        apply(&p.legFR, phases.2)
        apply(&p.legBL, phases.3)
    }

    private static func legCycle(_ q: Float, stride: Float, duty: Float, lift: Float) -> (z: Float, y: Float, curl: Float, swing: Float) {
        let ph = frac(q)
        let c = stride * duty * 0.5
        if ph < duty {
            return (c - stride * ph, 0, 0, 0)
        }
        let w = (ph - duty) / (1 - duty)
        let slope = -stride * (1 - duty)
        let w2 = w * w, w3 = w2 * w
        let z = (2 * w3 - 3 * w2 + 1) * (-c) + (w3 - 2 * w2 + w) * slope + (3 * w2 - 2 * w3) * c + (w3 - w2) * slope
        // 恢复精确 pow(w, 0.85/0.7) 曲线，消除 22% 弯爪失真；保留等价 sqrt(sqrt(sY)) 与平方优化
        let sY = max(0.0, sin(.pi * pow(w, 0.85)))
        let y = lift * sY * sqrt(sqrt(sY))
        let sC = sin(.pi * pow(w, 0.7))
        let curl = sC * sC
        return (z, y, curl, sin(.pi * w))
    }

    // MARK: - 16 个动作求值函数

    static func idle(_ q: Float) -> CatPose {
        var v = idleBase
        let r = 0.5 - 0.5 * cosT(2 * q)
        v.chest.y += 0.9 * r
        v.pelvis.y += 0.5 * r
        v.head.y += 1.4 * (0.5 - 0.5 * cosT(2 * q - 0.08))
        v.head.x += 0.9 * sinT(q)
        v.head.yaw += 6 * deg * bump(q, 0.62, 0.2)
        v.head.roll += 4 * deg * bump(q, 0.62, 0.22)
        v.pelvis.x += 0.7 * sinT(q)
        v.chest.x += 0.7 * sinT(q)
        v.tail.side += 14 * deg * sinT(q)
        v.tail.curlSide += 30 * deg * sinT(q - 0.14)
        v.tail.curlUp += 8 * deg * sinT(2 * q - 0.2)
        v.eyes.open = 1.0 - bump(q, 0.3, 0.035)
        let twitch = bump(q, 0.545, 0.022) + 0.7 * bump(q, 0.6, 0.022)
        v.earL.splay += 24 * deg * twitch
        v.earL.pitch += 14 * deg * twitch
        return v
    }

    static func walk(_ q: Float) -> CatPose {
        var v = standBase()
        let fl = legCycle(q - 0.25, stride: walkStride, duty: 0.62, lift: 10.5)
        let fr = legCycle(q - 0.75, stride: walkStride, duty: 0.62, lift: 10.5)
        let bl = legCycle(q - 0.00, stride: walkStride, duty: 0.62, lift: 9.0)
        let br = legCycle(q - 0.50, stride: walkStride, duty: 0.62, lift: 9.0)
        v.legFL.z += fl.z; v.legFL.y = fl.y; v.legFL.curl = 0.8 * fl.curl; v.legFL.x = 8.6 - 1.4 * fl.swing
        v.legFR.z += fr.z; v.legFR.y = fr.y; v.legFR.curl = 0.8 * fr.curl; v.legFR.x = -(8.6 - 1.4 * fr.swing)
        v.legBL.z += bl.z; v.legBL.y = bl.y; v.legBL.curl = 0.8 * bl.curl; v.legBL.x = 8.6 - 1.4 * bl.swing
        v.legBR.z += br.z; v.legBR.y = br.y; v.legBR.curl = 0.8 * br.curl; v.legBR.x = -(8.6 - 1.4 * br.swing)
        v.pelvis.y = 27.4 + 1.3 * cosT(2 * q - 0.62)
        v.chest.y = 29.0 + 1.3 * cosT(2 * q - 1.12)
        v.pelvis.x = 1.6 * cosT(q - 0.31)
        v.chest.x = 1.4 * cosT(q - 0.56)
        v.pelvis.roll = 6 * deg * cosT(q - 0.31)
        v.chest.roll = 5 * deg * cosT(q - 0.56)
        v.head.y = 52.0 + 1.2 * cosT(2 * q - 1.28)
        v.head.z = 24.5 + 0.8 * cosT(2 * q - 0.3)
        v.head.x = cosT(q - 0.62)
        v.head.pitch = 3 * deg + 2.2 * deg * cosT(2 * q - 0.2)
        v.head.roll = -2 * deg * cosT(q - 0.6)
        v.earL.pitch = 5 * deg + 3 * deg * cosT(2 * q - 0.45)
        v.earR.pitch = v.earL.pitch
        v.tail.lift = 48 * deg + 4 * deg * cosT(2 * q - 0.8)
        v.tail.curlUp = 62 * deg + 9 * deg * cosT(2 * q - 1.05)
        v.tail.side = 12 * deg * cosT(q - 0.45)
        v.tail.curlSide = 30 * deg * cosT(q - 0.68)
        return v
    }

    static func run(_ q: Float) -> CatPose {
        var v = standBase()
        let r = cosT(q - 0.36)
        let g = 0.5 + 0.5 * cosT(2 * q - 0.74)
        let bl = legCycle(q - 0.00, stride: runStride, duty: 0.27, lift: 12)
        let br = legCycle(q - 0.07, stride: runStride, duty: 0.27, lift: 12)
        let fr = legCycle(q - 0.43, stride: runStride, duty: 0.27, lift: 13)
        let fl = legCycle(q - 0.51, stride: runStride, duty: 0.27, lift: 13)
        v.legFL = .init(x: 7.5, y: fl.y, z: 22 + fl.z, curl: 0.9 * fl.curl)
        v.legFR = .init(x: -7.5, y: fr.y, z: 22 + fr.z, curl: 0.9 * fr.curl)
        v.legBL = .init(x: 9.0, y: bl.y, z: -16 + bl.z, curl: 0.9 * bl.curl)
        v.legBR = .init(x: -9.0, y: br.y, z: -16 + br.z, curl: 0.9 * br.curl)
        v.pelvis.y = 26 + 4 * g + 4.5 * cosT(q - 0.86)
        v.chest.y = 27 + 4 * g + 4.0 * cosT(q - 0.3)
        v.pelvis.z = -16 - 4.5 * r
        v.chest.z = 14 + 5 * r
        v.head.y = 47 + 4 * g + 2.6 * cosT(q - 0.36)
        v.head.z = 27 + 5 * r
        v.head.pitch = 7 * deg - 6 * deg * cosT(q - 0.42)
        v.earL.pitch = 18 * deg + 7 * deg * cosT(q - 0.62)
        v.earR.pitch = v.earL.pitch
        v.earL.splay = 6 * deg; v.earR.splay = 6 * deg
        v.tail.lift = 20 * deg + 13 * deg * cosT(q - 0.16)
        v.tail.curlUp = 12 * deg + 28 * deg * cosT(q - 0.42)
        v.tail.side = 5 * deg * sinT(q)
        v.tail.curlSide = 10 * deg * sinT(q - 0.15)
        v.tail.wave = 0.1
        v.tail.phase = -tau * q
        v.shadow.scale = 1.0 - 0.1 * g
        v.shadow.alpha = 1.0 - 0.15 * g
        return v
    }

    static func sit(_ q: Float) -> CatPose {
        var v = sitBase
        let r = 0.5 - 0.5 * cosT(2 * q)
        v.chest.y += 0.9 * r
        v.head.y += 1.3 * (0.5 - 0.5 * cosT(2 * q - 0.08))
        v.head.x += 0.5 * sinT(q)
        v.head.roll += 3 * deg * sinT(q)
        v.tail.curlSide += 16 * deg * sinT(q - 0.1)
        v.tail.side += 4 * deg * sinT(q)
        v.tail.curlUp += 14 * deg * bump(q, 0.55, 0.13)
        v.eyes.open = 1.0 - bump(q, 0.4, 0.035)
        let twitch = bump(q, 0.7, 0.025)
        v.earR.splay += 22 * deg * twitch
        v.earR.pitch += 12 * deg * twitch
        return v
    }

    static func loading(_ q: Float) -> CatPose {
        var v = sitBase
        let r = 0.5 - 0.5 * cosT(2 * q)
        v.chest.y += 0.8 * r
        v.head.y += 1.3 * (0.5 - 0.5 * cosT(2 * q - 0.08))
        let g = plateau(q, 0.12, 0.46, 0.09)
        let c = plateau(q, 0.58, 0.92, 0.09)
        v.head.roll += 9 * deg * g - 8 * deg * c
        v.head.x += 1.6 * g - 1.4 * c
        v.earL.splay += 5 * deg * g
        v.earR.splay += 5 * deg * c
        v.eyes.open = 1.0 - bump(q, 0.53, 0.03)
        v.tail.curlSide += 16 * deg * sinT(q - 0.1)
        v.tail.side += 4 * deg * sinT(q)
        v.spinner.alpha = 1.0
        v.spinner.phase = frac(0.75 + 4 * q)
        return v
    }

    private static let lieDownTrack: KeyframeTrack = {
        var k1 = sitBase; k1.eyes.open = 1; k1.head.pitch = 3 * deg
        var k1b = k1; k1b.head.y = 61
        var k2 = sitBase
        k2.pelvis.y = 11; k2.pelvis.z = -12
        k2.chest.y = 12; k2.chest.z = 6
        k2.head.y = 32; k2.head.z = 16; k2.head.pitch = 6 * deg; k2.head.yaw = 8 * deg
        k2.legFL.x = 8; k2.legFL.z = 24
        k2.legFR.x = -8; k2.legFR.z = 24
        k2.legBL.x = 13; k2.legBL.z = -5
        k2.legBR.x = -12; k2.legBR.z = -6
        k2.tail.side = 112 * deg; k2.tail.curlSide = 0
        k2.eyes.open = 0.78
        var k3 = sleepBase
        k3.pelvis.y = 13; k3.chest.y = 13
        k3.head.y = 22; k3.head.x = 5; k3.head.z = 21; k3.head.yaw = 36 * deg; k3.head.roll = 5 * deg; k3.head.pitch = 2 * deg
        k3.legFL.z = 19; k3.legFL.curl = 0.6
        k3.legFR.z = 19; k3.legFR.curl = 0.6
        k3.tail.curlSide = 100 * deg; k3.eyes.open = 0.08
        var k4 = restSleep; k4.root.squash = 0.95; k4.head.y = 13.2; k4.fx.zzz = 0
        return KeyframeTrack([
            (0.0, restStand, false), (0.26, k1, false), (0.36, k1b, false),
            (0.58, k2, false), (0.78, k3, false), (0.90, k4, false), (1.0, restSleep, false)
        ], tailLag: 0.05, earLag: 0.03, headLag: 0.02)
    }()

    /// 从坐姿进入躺下时的最佳衔接归一化时间
    static let sitToLieAt: Float = {
        let target = sitBase
        var bestT: Float = 0.26
        var bestErr: Float = 1e9
        for i in 0...80 {
            let t = Float(i) / 80.0 * 0.6
            let p = lieDown(t)
            let dx = (p.pelvis.y - target.pelvis.y)
            let cx = (p.chest.y - target.chest.y)
            let hx = (p.head.y - target.head.y)
            let hz = (p.head.z - target.head.z)
            let err = dx * dx + cx * cx + hx * hx + hz * hz
            if err < bestErr { bestErr = err; bestT = t }
        }
        return bestT
    }()

    static func lieDown(_ q: Float) -> CatPose {
        var v = lieDownTrack.eval(q)
        v.eyes.open *= 1.0 - bump(q, 0.33, 0.045)
        v.legBL.y += 3.5 * bump(q, 0.12, 0.07)
        v.legBR.y += 3.5 * bump(q, 0.19, 0.07)
        v.legFL.y += 3.0 * bump(q, 0.43, 0.05)
        v.legFR.y += 3.0 * bump(q, 0.50, 0.05)
        v.fx.zzz = smooth(0.92, 1.0, q)
        v.fx.phase = 0
        return v
    }

    static func sleep(_ q: Float) -> CatPose {
        var v = sleepBase
        let r = 0.5 - 0.5 * cosT(q)
        v.root.squash = 1.0 + 0.035 * r
        v.chest.y += 1.3 * r
        v.pelvis.y += 1.0 * r
        v.head.y += 0.7 * (0.5 - 0.5 * cosT(q - 0.08))
        v.tail.curlSide += 5 * deg * r
        let twitch = bump(q, 0.72, 0.03) + 0.6 * bump(q, 0.79, 0.03)
        v.earL.splay += 14 * deg * twitch
        v.fx.zzz = 1.0
        v.fx.phase = q
        return v
    }

    private static let wakeTrack: KeyframeTrack = {
        var k1 = sleepBase
        k1.head.y = 24; k1.head.x = 8; k1.head.yaw = 26 * deg; k1.head.roll = 4 * deg; k1.head.pitch = 0
        k1.eyes.open = 0.55; k1.fx.zzz = 0
        var k1b = k1; k1b.head.y = 24.6
        var k2 = restStand
        k2.pelvis.y = 21; k2.pelvis.z = -14; k2.chest.y = 19; k2.chest.z = 7
        k2.head.y = 40; k2.head.z = 18; k2.head.pitch = 4 * deg
        k2.legFL.z = 20; k2.legFR.z = 20
        k2.tail.lift = 30 * deg; k2.tail.side = 20 * deg; k2.tail.curlSide = 30 * deg
        k2.eyes.open = 0.6
        var k3 = restStand
        k3.pelvis.y = 32; k3.pelvis.z = -18; k3.chest.y = 13; k3.chest.z = 7
        k3.head.y = 27; k3.head.z = 21; k3.head.pitch = -8 * deg
        k3.legFL.x = 11; k3.legFL.z = 38; k3.legFR.x = -11; k3.legFR.z = 38
        k3.legBL.x = 11; k3.legBL.z = -18; k3.legBR.x = -11; k3.legBR.z = -18
        k3.earL = .init(pitch: 13 * deg, splay: 10 * deg)
        k3.earR = .init(pitch: 13 * deg, splay: 10 * deg)
        k3.tail.lift = 88 * deg; k3.tail.curlUp = 55 * deg; k3.eyes.open = 0
        var k4 = k3
        k4.pelvis.y = 33.5; k4.pelvis.z = -19; k4.chest.y = 11.5; k4.head.y = 25; k4.head.pitch = -14 * deg
        k4.legFL.z = 40; k4.legFR.z = 40; k4.tail.lift = 96 * deg; k4.tail.curlUp = 40 * deg
        var k5 = restStand
        k5.pelvis.y = 27; k5.chest.y = 31; k5.chest.z = 15
        k5.head.y = 55; k5.head.z = 24; k5.head.pitch = -3 * deg; k5.eyes.open = 0.35
        return KeyframeTrack([
            (0.0, restSleep, false), (0.13, k1, false), (0.20, k1b, false),
            (0.34, k2, false), (0.46, k3, false), (0.60, k4, false),
            (0.74, k5, false), (0.90, restStand, false), (1.0, restStand, false)
        ], tailLag: 0.035, earLag: 0.025)
    }()

    static func wake(_ q: Float) -> CatPose {
        var v = wakeTrack.eval(q)
        v.fx.zzz = 1.0 - smooth(0, 0.09, q)
        v.fx.phase = 0
        v.legFL.y += 4 * bump(q, 0.27, 0.05) + 3 * bump(q, 0.40, 0.05) + 5 * bump(q, 0.66, 0.05)
        v.legFR.y += 4 * bump(q, 0.31, 0.05) + 3 * bump(q, 0.43, 0.05) + 5 * bump(q, 0.70, 0.05)
        let sh = plateau(q, 0.44, 0.62, 0.05) * sin(q * 230.0)
        v.tail.curlSide += 8 * deg * sh
        headShake(&v, q, 0.76, 0.93, 3.5)
        v.eyes.open *= 1.0 - bump(q, 0.17, 0.03)
        return v
    }

    // 拍击左/右/双爪
    private static func makePawTrack(base: CatPose, turn: Bool) -> KeyframeTrack {
        var wind = base
        if turn {
            wind.root.yaw = 24 * deg
            wind.pelvis = .init(x: 0, y: 21, z: -13, roll: 0)
            wind.chest = .init(x: -4, y: 36, z: 7, roll: 10 * deg)
            wind.head = .init(x: -9, y: 57, z: 14, yaw: 2 * deg, pitch: 2 * deg, roll: -16 * deg)
            wind.legFL = .init(x: 38, y: 55, z: 10, curl: 0.1)
        } else {
            wind.root.yaw = 0
            wind.pelvis = .init(x: 0, y: 21, z: -15, roll: 0)
            wind.chest = .init(x: -4, y: 36, z: 2, roll: 10 * deg)
            wind.head = .init(x: -9, y: 57, z: 6, yaw: 4 * deg, pitch: 2 * deg, roll: -14 * deg)
            wind.legFL = .init(x: 27, y: 47, z: 26, curl: 0.15)
        }
        wind.legFR.z = 16; wind.earL.pitch = 10 * deg; wind.earR.pitch = 10 * deg
        wind.tail.side = -10 * deg; wind.tail.curlSide = -24 * deg

        var strike = base
        strike.pelvis = .init(x: 0, y: 26.5, z: -12, roll: 0)
        strike.chest = .init(x: 2, y: 20.5, z: 18, roll: 7 * deg)
        strike.head = .init(x: 0, y: 39, z: 25, yaw: 6 * deg, pitch: 14 * deg, roll: 5 * deg)
        strike.legFL = .init(x: pawReach.x, y: 0, z: pawReach.z, curl: 0)
        strike.legFR.z = 16; strike.earL = .init(pitch: 24 * deg, splay: 6 * deg); strike.earR = .init(pitch: 24 * deg, splay: 6 * deg)
        strike.tail.lift = 60 * deg; strike.tail.side = 4 * deg; strike.tail.curlSide = 4 * deg

        var hold = strike
        hold.chest.y = 19.8; hold.head.y = 38; hold.legFL.z = pawReach.z + 0.6

        var back = base
        back.chest.y = 28; back.chest.z = 14.5
        back.head.y = 50; back.head.z = 23.5; back.head.pitch = 4 * deg
        back.legFL = .init(x: 9, y: 7, z: 25, curl: 0.5)

        return KeyframeTrack([
            (0.0, base, false), (0.24, wind, false), (pawHit, strike, true),
            (0.55, hold, false), (0.76, back, false), (1.0, base, false)
        ], tailLag: 0.07, earLag: 0.03)
    }

    private static let pawLFront = makePawTrack(base: restStand, turn: false)
    private static let pawLTurn = makePawTrack(base: restStand, turn: true)
    private static let pawRFront = makePawTrack(base: mirrorPose(restStand), turn: false)
    private static let pawRTurn = makePawTrack(base: mirrorPose(restStand), turn: true)

    private static func pawPose(_ q: Float, _ heading: Float, _ side: Float) -> CatPose {
        let blend = max(smooth(-0.6, 0.6, -side * sin(heading)), smooth(-0.1, 0.6, -cos(heading)))
        let p0 = side > 0 ? pawLFront.eval(q) : pawRFront.eval(q)
        let p1 = side > 0 ? pawLTurn.eval(q) : pawRTurn.eval(q)
        var g = CatPose.lerp(p0, p1, blend)
        let c = cos(g.root.yaw), s = sin(g.root.yaw)
        func rotXZ(_ l: inout CatPose.LegTarget) {
            let x = l.x, z = l.z
            l.x = x * c - z * s
            l.z = z * c + x * s
        }
        rotXZ(&g.legFR); rotXZ(&g.legBL); rotXZ(&g.legBR)
        g.fx.impactL = q < pawHit ? 0 : pow(clamp(1.0 - (q - pawHit) / 0.36, 0, 1), 1.4)
        if q >= pawHit { g.fx.phase = q < 1.0 ? clamp((q - pawHit) / 0.36, 0, 1) : 0 }
        return side > 0 ? g : mirrorPose(g)
    }

    static func pawLeft(_ q: Float, heading: Float = -45 * deg) -> CatPose { pawPose(q, heading, 1) }
    static func pawRight(_ q: Float, heading: Float = -45 * deg) -> CatPose { pawPose(q, heading, -1) }

    private static let pawBothTrack: KeyframeTrack = {
        func sym(_ base: CatPose, _ l: CatPose.LegTarget) -> CatPose {
            var p = base
            p.legFL = l
            p.legFR = .init(x: -l.x, y: l.y, z: l.z, curl: l.curl)
            return p
        }
        var k1 = sym(restStand, .init(x: 11, y: 4, z: 19, curl: 0.5))
        k1.pelvis.y = 22; k1.pelvis.z = -15; k1.chest.y = 25; k1.chest.z = 9
        k1.head.y = 46; k1.head.z = 19; k1.head.pitch = 6 * deg
        k1.earL.pitch = 8 * deg; k1.earR.pitch = 8 * deg

        var k2 = sym(restStand, .init(x: 39, y: 58, z: 9, curl: 0.1))
        k2.pelvis = .init(x: 0, y: 21, z: -13, roll: 0)
        k2.chest = .init(x: 0, y: 43, z: 0, roll: 0)
        k2.head = .init(x: 0, y: 65, z: 6, yaw: 0, pitch: -4 * deg, roll: 0)
        k2.earL = .init(pitch: 10 * deg, splay: 8 * deg); k2.earR = .init(pitch: 10 * deg, splay: 8 * deg)
        k2.tail.lift = 25 * deg; k2.tail.curlUp = 50 * deg; k2.tail.side = 0; k2.tail.curlSide = 0
        k2.eyes.open = 1.12

        var k3 = sym(restStand, .init(x: 7.5, y: 0, z: pawReach.z, curl: 0))
        k3.pelvis = .init(x: 0, y: 28, z: -11, roll: 0)
        k3.chest = .init(x: 0, y: 19.5, z: 18, roll: 0)
        k3.head = .init(x: 0, y: 37, z: 26, yaw: 0, pitch: 16 * deg, roll: 0)
        k3.earL = .init(pitch: 28 * deg, splay: 10 * deg); k3.earR = .init(pitch: 28 * deg, splay: 10 * deg)
        k3.tail.lift = 72 * deg; k3.tail.side = 0; k3.tail.curlSide = 0

        var k4 = k3; k4.chest.y = 18.6; k4.head.y = 35.5
        var k5 = sym(restStand, .init(x: 9.5, y: 6, z: 25, curl: 0.5))
        k5.chest.y = 28; k5.chest.z = 14.5; k5.head.y = 50; k5.head.z = 23.5; k5.head.pitch = 4 * deg
        return KeyframeTrack([
            (0.0, restStand, false), (0.07, k1, false), (0.27, k2, false),
            (pawHit, k3, true), (0.56, k4, false), (0.78, k5, false), (1.0, restStand, false)
        ], tailLag: 0.07, earLag: 0.03)
    }()

    static func pawBoth(_ q: Float, heading: Float = -45 * deg) -> CatPose {
        var r = pawBothTrack.eval(q)
        let g = -38 * deg * sin(heading) * smooth(0.04, 0.24, q) * (1 - smooth(0.28, pawHit, q))
        r.root.yaw += g
        let c = cos(g), s = sin(g)
        let blx = r.legBL.x, blz = r.legBL.z
        r.legBL.x = blx * c - blz * s; r.legBL.z = blz * c + blx * s
        let brx = r.legBR.x, brz = r.legBR.z
        r.legBR.x = brx * c - brz * s; r.legBR.z = brz * c + brx * s
        let imp = q < pawHit ? 0 : pow(clamp(1.0 - (q - pawHit) / 0.36, 0, 1), 1.4)
        r.fx.impactL = imp; r.fx.impactR = imp
        if q >= pawHit { r.fx.phase = q < 1.0 ? clamp((q - pawHit) / 0.36, 0, 1) : 0 }
        return r
    }

    // 开心转圈打呼噜
    private static let purrTrack: KeyframeTrack = {
        var k1 = restStand; k1.chest.y = 27; k1.head.y = 49; k1.head.pitch = 6 * deg; k1.pelvis.y = 26; k1.tail.lift = 60 * deg
        var k2 = restStand; k2.chest.y = 32; k2.chest.z = 14; k2.pelvis.y = 29.5; k2.head.y = 57; k2.head.z = 22; k2.head.pitch = -7 * deg
        k2.tail.lift = 90 * deg; k2.tail.curlUp = 6 * deg
        var k3 = restStand; k3.chest.y = 28.5; k3.head.y = 51
        return KeyframeTrack([
            (0.0, restStand, false), (0.07, k1, false), (0.17, k2, false),
            (0.84, k2, false), (0.93, k3, false), (1.0, restStand, false)
        ], tailLag: 0.03, earLag: 0.02)
    }()

    static func purr360(_ q: Float) -> CatPose {
        var v = purrTrack.eval(q)
        let r = plateau(q, 0.07, 0.95, 0.1)
        let g = clamp((q - 0.09) / 0.8, 0, 1)
        let c: Float = 0.16
        let w = tau * (g < c ? g * g / (2 * c) : g > 1 - c ? 1 - c - (1 - g) * (1 - g) / (2 * c) : g - c * 0.5) / (1 - c)
        v.root.yaw = q >= 0.89 ? tau : w
        let p = v.root.yaw / tau * 6.0
        turnFeet(&v, v.root.yaw, tau / 6.0, 0.56, 12, plateau(q, 0.08, 0.92, 0.07), (0, 0.04, 0.5, 0.54))
        v.chest.y += 1.9 * r * (0.5 - 0.5 * cosT(2 * p - 0.05))
        v.pelvis.y += 1.6 * r * (0.5 - 0.5 * cosT(2 * p - 0.12))
        v.head.y += 2.0 * r * (0.5 - 0.5 * cosT(2 * p - 0.16))
        v.head.roll += 7 * deg * r * sinT(p - 0.1)
        v.head.yaw += 14 * deg * r
        v.chest.roll += 4 * deg * r * sinT(p)
        v.pelvis.roll -= 4 * deg * r * sinT(p)
        v.tail.wave += 0.1 * r
        v.tail.phase = -tau * 9 * q
        v.tail.curlSide += 9 * deg * r * sin(tau * 17 * q) - 10 * deg * r * plateau(q, 0.1, 0.9, 0.15)
        v.eyes.happy = smooth(0.09, 0.14, q) * (1 - smooth(0.9, 0.95, q))
        v.fx.purr = r
        v.fx.hearts = plateau(q, 0.16, 0.97, 0.1)
        v.fx.phase = q < 1.0 ? frac(q * 2) : 0
        return v
    }

    // 旋转摔倒（Spin and fall）
    private static let spinCurve: [Float] = {
        var r: [Float] = [0]
        r.reserveCapacity(201)
        for g in 0..<200 {
            let t = (Float(g) + 0.5) / 200.0
            r.append(r[g] + min(1.0, t / 0.14) * pow(1.0 - t, 0.75))
        }
        return r
    }()

    private static let spinFallTrack: KeyframeTrack = {
        var wide = restStand
        wide.legFL.x = 14; wide.legFL.z = 19; wide.legFR.x = -14; wide.legFR.z = 19
        wide.legBL.x = 14; wide.legBL.z = -19; wide.legBR.x = -14; wide.legBR.z = -19

        var v = restStand
        v.root.yaw = -26 * deg; v.chest.y = 22; v.pelvis.y = 21; v.head.y = 42; v.head.yaw = -14 * deg
        v.tail.side = 20 * deg; v.tail.curlSide = 40 * deg; v.earL.pitch = 8 * deg; v.earR.pitch = 8 * deg

        var r = wide
        r.chest.y = 26; r.pelvis.y = 24; r.head.y = 48; r.head.pitch = -2 * deg
        r.earL = .init(pitch: 8 * deg, splay: 14 * deg); r.earR = .init(pitch: 8 * deg, splay: 14 * deg)
        r.tail.lift = 30 * deg; r.tail.curlUp = 10 * deg; r.tail.side = -25 * deg; r.tail.curlSide = -95 * deg
        r.eyes.dizzy = 0.7

        var g = wide
        g.root.roll = -10 * deg; g.chest.x = 6; g.chest.y = 24; g.pelvis.x = 3; g.pelvis.y = 22
        g.head.x = 12; g.head.y = 44; g.head.roll = -18 * deg; g.head.pitch = 4 * deg
        g.tail.lift = 45 * deg; g.tail.side = 25 * deg; g.tail.curlSide = 60 * deg; g.eyes.dizzy = 1
        g.legFR.y = 9; g.legFR.x = -14; g.legFR.z = 21; g.legFR.curl = 0.3; g.legBR.y = 4

        var c = wide
        c.root.roll = 13 * deg; c.root.yaw = -10 * deg; c.chest.x = -6; c.chest.y = 25; c.pelvis.x = -4; c.pelvis.y = 22
        c.head.x = -14; c.head.y = 45; c.head.roll = 20 * deg; c.head.pitch = -6 * deg
        c.tail.lift = 60 * deg; c.tail.side = -20 * deg; c.tail.curlSide = -50 * deg; c.eyes.dizzy = 1
        c.legFL.y = 17; c.legFL.x = 18; c.legFL.z = 22; c.legFL.curl = 0.2; c.legBL.y = 9; c.legBL.x = 17

        var w = restStand
        w.root.roll = 90 * deg; w.root.yaw = -30 * deg; w.root.x = 24; w.root.z = 6; w.root.y = 7
        w.chest.y = 25; w.chest.z = 11; w.pelvis.y = 25
        w.head.x = -2; w.head.y = 38; w.head.z = 27; w.head.yaw = 8 * deg; w.head.pitch = 40 * deg
        w.legFL = .init(x: 12, y: -6, z: 18, curl: 0); w.legFR = .init(x: -6, y: -8, z: 23, curl: 0)
        w.legBL = .init(x: 12, y: -6, z: -18, curl: 0); w.legBR = .init(x: -6, y: -8, z: -23, curl: 0)
        w.tail.lift = 25 * deg; w.tail.side = -10 * deg; w.tail.curlUp = 25 * deg; w.tail.curlSide = 0; w.eyes.dizzy = 1

        var l = w
        l.root.roll = 150 * deg; l.root.yaw = -35 * deg; l.root.x = 12; l.root.z = 9; l.root.y = 9
        l.head.y = 34; l.head.yaw = -25 * deg; l.head.pitch = 62 * deg
        l.legFL = .init(x: 24, y: -13, z: 13, curl: 0); l.legFR = .init(x: -24, y: -9, z: 12, curl: 0)
        l.legBL = .init(x: 26, y: -8, z: -22, curl: 0); l.legBR = .init(x: -18, y: -13, z: -22, curl: 0)
        l.tail.side = 0; l.tail.curlUp = -20 * deg; l.tail.curlSide = -55 * deg

        var p = l
        p.root.roll = 162 * deg; p.root.y = 13; p.head.pitch = 50 * deg
        p.legFL.x = 28; p.legFL.y = -14; p.legFL.z = 18; p.legBL.x = 30; p.legBL.y = -8; p.legBL.z = -28
        p.legFR.x = -23; p.legFR.y = -10; p.legBR.x = -21; p.legBR.y = -14; p.tail.curlUp = 20 * deg

        var ea = restStand
        ea.root.roll = 34 * deg; ea.root.yaw = -14 * deg; ea.root.x = 8; ea.root.y = 3
        ea.chest.y = 18; ea.pelvis.y = 17
        ea.head.x = 5; ea.head.y = 37; ea.head.z = 21; ea.head.pitch = 14 * deg; ea.head.roll = -16 * deg
        ea.eyes.dizzy = 0.5; ea.legFL.x = 15; ea.legFL.z = 20; ea.legFR.x = -6; ea.legFR.z = 17; ea.legBL.x = 14; ea.legBR.x = -7

        var z = wide; z.chest.y = 25; z.pelvis.y = 23.5; z.head.y = 46; z.head.pitch = 5 * deg

        return KeyframeTrack([
            (0.0, restStand, false), (0.05, v, false), (0.13, r, false), (0.34, r, false),
            (0.43, g, false), (0.51, c, false), (0.57, w, true), (0.61, p, false),
            (0.65, l, false), (0.82, l, false), (0.885, ea, false), (0.925, z, false), (1.0, restStand, false)
        ], tailLag: 0.02, earLag: 0.012)
    }()

    static func spinFall(_ q: Float) -> CatPose {
        var v = spinFallTrack.eval(q)
        // 把 root.x/z 折入各局部节点以防旋转中心偏心
        let rx = v.root.x, rz = v.root.z
        let cr = cos(v.root.roll), sr = sin(v.root.roll)
        v.root.x = 0; v.root.z = 0
        v.pelvis.x += rx * cr; v.pelvis.y -= rx * sr; v.pelvis.z += rz
        v.chest.x  += rx * cr; v.chest.y  -= rx * sr; v.chest.z  += rz
        v.head.x   += rx * cr; v.head.y   -= rx * sr; v.head.z   += rz
        v.legFL.x  += rx * cr; v.legFL.y  -= rx * sr; v.legFL.z  += rz
        v.legFR.x  += rx * cr; v.legFR.y  -= rx * sr; v.legFR.z  += rz
        v.legBL.x  += rx * cr; v.legBL.y  -= rx * sr; v.legBL.z  += rz
        v.legBR.x  += rx * cr; v.legBR.y  -= rx * sr; v.legBR.z  += rz

        let u = clamp((q - 0.05) / 0.35, 0, 1)
        let scaled = u * 200.0
        let idx = min(199, Int(floor(scaled)))
        let spinYaw = 3.0 * tau * lerp(spinCurve[idx], spinCurve[idx + 1], scaled - Float(idx)) / spinCurve[200]
        let c = plateau(q, 0.07, 0.43, 0.05)
        v.root.yaw += spinYaw
        turnFeet(&v, spinYaw, tau * 0.42, 0.5, 12, c, (0, 0.04, 0.5, 0.54))
        v.root.x += 3.5 * c * sinT(spinYaw / tau)
        v.root.z += 3.5 * c * cosT(spinYaw / tau)
        v.root.roll += 6 * deg * c * sinT(u * 3)
        v.head.roll += 9 * deg * c * sinT(u * 3 - 0.12)

        let w = plateau(q, 0.64, 0.85, 0.05)
        let l = (q - 0.64) / 0.115
        v.legFL.z += 3.5 * w * sinT(l)
        v.legBL.z += 3.0 * w * sinT(l - 0.3)
        v.legFR.z += 2.0 * w * sinT(l - 0.5)
        v.legBR.y += 2.0 * w * sinT(l - 0.2)
        v.head.roll += 7 * deg * w * sinT(l * 0.5)
        v.tail.curlUp += 40 * deg * bump(q, 0.745, 0.05)
        v.eyes.dizzy = smooth(0.12, 0.2, q) * (1 - smooth(0.885, 0.9, q))
        headShake(&v, q, 0.885, 0.985, 3)
        v.eyes.phase = q < 0.92 ? 3 * q * tau : 0
        v.fx.stars = smooth(0.52, 0.6, q) * (1 - smooth(0.85, 0.9, q))
        v.fx.phase = q < 0.95 ? frac(q * 3) : 0
        return v
    }

    /// 独立拖拽拉扯姿态：双前爪向前抵住光标随 liftY 抬起，后腿融合 walk 相位交替迈步
    static func drag(_ q: Float, liftY: Float = 0) -> CatPose {
        let r = clamp(liftY / 34.0, 0, 1)
        let g = 0.5 - 0.5 * cosT(2 * q)
        let c = 0.5 - 0.5 * cosT(q)
        let wk = walk(q)
        var w = restStand
        w.pelvis = .init(x: 0, y: 31.5 - 2 * r + 0.9 * sinT(2 * q), z: -19.5 - 1.2 * c, roll: 2.2 * deg * sinT(q))
        w.chest = .init(x: 0, y: 15.8 + 8 * r + 0.6 * g, z: 11.5 - c, roll: -1.2 * deg * sinT(q))
        w.head = .init(x: 0, y: 33 + 26 * r + 0.8 * g, z: 21.5 - 8.5 * r - c, yaw: 0, pitch: (4 - 2 * r) * deg, roll: 3 * deg * sinT(q))
        w.earL = .init(pitch: 14 * deg, splay: 8 * deg); w.earR = .init(pitch: 14 * deg, splay: 8 * deg)
        w.tail.lift = 72 * deg; w.tail.curlUp = 32 * deg; w.tail.side = 12 * deg * sinT(q); w.tail.curlSide = 32 * deg * sinT(q - 0.14)
        w.legFL = .init(x: 6.5 - r, y: liftY, z: pawReach.z, curl: 0)
        w.legFR = .init(x: -(6.5 - r), y: liftY, z: pawReach.z, curl: 0)
        w.legBL = .init(x: wk.legBL.x, y: wk.legBL.y * 0.72, z: wk.legBL.z - 4.0, curl: wk.legBL.curl)
        w.legBR = .init(x: wk.legBR.x, y: wk.legBR.y * 0.72, z: wk.legBR.z - 4.0, curl: wk.legBR.curl)
        w.eyes.open = 1.0 - bump(q, 0.5, 0.05)
        return w
    }

    /// 静置自发伸懒腰（1.3s 非循环）：弓背压低前胸、翘臀高尾、闭眼舒展后平滑收回
    static func stretch(_ q: Float) -> CatPose {
        let e = smooth(0.0, 0.22, q) * (1.0 - smooth(0.82, 1.0, q))
        let hold = smooth(0.18, 0.34, q) * (1.0 - smooth(0.76, 0.90, q))
        let tailWag = sinT(q * 2.0) * hold
        var w = restStand
        w.pelvis = .init(x: 0, y: lerp(w.pelvis.y, 35.5, e), z: lerp(w.pelvis.z, -21.5, e), roll: 0)
        w.chest = .init(x: 0, y: lerp(w.chest.y, 13.5, e), z: lerp(w.chest.z, 10.5, e), roll: 0)
        w.head = .init(
            x: 0,
            y: lerp(w.head.y, 28.5, e),
            z: lerp(w.head.z, 22.0, e),
            yaw: 0,
            pitch: lerp(0, -10 * deg, e),
            roll: 3.5 * deg * tailWag
        )
        w.earL = .init(pitch: lerp(0, 12 * deg, e), splay: lerp(0, 8 * deg, e))
        w.earR = .init(pitch: lerp(0, 12 * deg, e), splay: lerp(0, 8 * deg, e))
        w.tail.lift = lerp(w.tail.lift, 82 * deg, e)
        w.tail.curlUp = lerp(w.tail.curlUp, 26 * deg, e)
        w.tail.side = 14 * deg * tailWag
        w.tail.curlSide = 22 * deg * tailWag
        w.legFL = .init(x: lerp(w.legFL.x, 7.0, e), y: 0, z: lerp(w.legFL.z, 36.0, e), curl: 0)
        w.legFR = .init(x: lerp(w.legFR.x, -7.0, e), y: 0, z: lerp(w.legFR.z, 36.0, e), curl: 0)
        w.legBL.z = lerp(w.legBL.z, -21.5, e)
        w.legBR.z = lerp(w.legBR.z, -21.5, e)
        w.eyes.open = 1.0 - hold
        return w
    }

    // MARK: - 挂机自主玩耍 4 套多阶段动作脚本

    /// 蓄力扑跳（周期 5.4s）：低伏扭屁股盯梢 -> 腾空扑跳 -> 摁住晃头开心眼 -> 放开回姿
    private static func playPounce(_ time: Float) -> CatPose {
        let t = frac(time / 5.4) * 5.4
        var p = restStand
        if t < 2.6 {
            let e = smooth(0.0, 0.35, t)
            let wiggle = sin(t * 14.0) * smooth(0.5, 1.3, t)
            let track = sin(t * 2.5)
            p.pelvis = .init(x: 3.6 * wiggle, y: lerp(28, 34.5, e), z: lerp(-16.5, -19.5, e), roll: 5.0 * deg * wiggle)
            p.chest = .init(x: 0.8 * track, y: lerp(29.5, 16.5, e), z: lerp(14, 15.5, e), roll: 0)
            p.head = .init(x: 1.5 * track, y: lerp(53, 35.0, e), z: lerp(23, 27.0, e), yaw: 0.16 * track, pitch: lerp(0, 12 * deg, e), roll: 4 * deg * track)
            p.earL = .init(pitch: 0.22 * e, splay: -0.05 * e)
            p.earR = .init(pitch: 0.22 * e, splay: -0.05 * e)
            p.legFL = .init(x: 10, y: 0, z: 22, curl: 0)
            p.legFR = .init(x: -10, y: 0, z: 22, curl: 0)
            p.legBL = .init(x: 11, y: 0, z: -20, curl: 0)
            p.legBR = .init(x: -11, y: 0, z: -20, curl: 0)
            p.tail = .init(lift: lerp(50, 26, e) * deg, side: 26 * deg * sin(t * 5.2), curlUp: 18 * deg, curlSide: 32 * deg * sin(t * 5.2 - 0.4), wave: 0, phase: 0, ground: 1)
        } else if t < 2.95 {
            let u = (t - 2.6) / 0.35
            let arc = sin(u * .pi)
            p.root.y = 18.0 * arc
            p.root.squash = 1.0 + 0.08 * arc
            p.pelvis = .init(x: 0, y: 31, z: -18, roll: 0)
            p.chest = .init(x: 0, y: lerp(18, 27, arc), z: 16, roll: 0)
            p.head = .init(x: 0, y: lerp(37, 47, arc), z: 28, yaw: 0, pitch: 8 * deg, roll: 0)
            p.legFL = .init(x: 8, y: 14 * arc, z: lerp(22, 36, arc), curl: 0)
            p.legFR = .init(x: -8, y: 14 * arc, z: lerp(22, 36, arc), curl: 0)
            p.legBL = .init(x: 10, y: 9 * arc, z: -24, curl: 0)
            p.legBR = .init(x: -10, y: 9 * arc, z: -24, curl: 0)
            p.tail = .init(lift: 58 * deg, side: 0, curlUp: 12 * deg, curlSide: 0, wave: 0, phase: 0, ground: 1)
            p.shadow.scale = 1.0 - 0.16 * arc
        } else if t < 4.6 {
            let k = smooth(2.95, 3.15, t)
            let shake = sin((t - 2.95) * 9.0) * k
            p.root.squash = 1.0 - 0.06 * bump(t, 3.05, 0.12)
            p.pelvis = .init(x: 0, y: 29, z: -18, roll: 0)
            p.chest = .init(x: 0, y: 19, z: 16, roll: 3 * deg * shake)
            p.head = .init(x: 2.0 * shake, y: 36, z: 27, yaw: 0.14 * shake, pitch: 10 * deg, roll: 9 * deg * shake)
            p.legFL = .init(x: 7, y: 0, z: 34, curl: 0)
            p.legFR = .init(x: -7, y: 0, z: 34, curl: 0)
            p.legBL = .init(x: 10.5, y: 0, z: -19, curl: 0)
            p.legBR = .init(x: -10.5, y: 0, z: -19, curl: 0)
            p.eyes.happy = smooth(3.0, 3.25, t)
            p.tail = .init(lift: 74 * deg, side: 20 * deg * sin(t * 7.5), curlUp: 35 * deg, curlSide: 28 * deg * sin(t * 7.5 - 0.3), wave: 0, phase: 0, ground: 1)
        } else {
            let u = smooth(4.6, 5.4, t)
            p.pelvis = .init(x: 0, y: lerp(29, 28, u), z: lerp(-18, -16.5, u), roll: 0)
            p.chest = .init(x: 0, y: lerp(19, 29.5, u), z: lerp(16, 14, u), roll: 0)
            p.head = .init(x: 0, y: lerp(36, 53, u), z: lerp(27, 23, u), yaw: 0, pitch: lerp(10 * deg, 0, u), roll: 0)
            p.legFL = .init(x: lerp(7, 10, u), y: 0, z: lerp(34, 17, u), curl: 0)
            p.legFR = .init(x: lerp(-7, -10, u), y: 0, z: lerp(34, 17, u), curl: 0)
            p.legBL = .init(x: 10, y: 0, z: lerp(-19, -17, u), curl: 0)
            p.legBR = .init(x: -10, y: 0, z: lerp(-19, -17, u), curl: 0)
            p.eyes.happy = 1.0 - u
            p.tail = .init(lift: lerp(74, 50, u) * deg, side: 0, curlUp: lerp(35, 55, u) * deg, curlSide: 0, wave: 0, phase: 0, ground: 1)
        }
        return p
    }

    /// 抬头挥爪跃扑（周期 4.0s）：端坐抬头仰望左右挥拍，第 4 拍双爪腾空跃扑
    private static func playBat(_ time: Float) -> CatPose {
        let t = frac(time / 4.0) * 4.0
        let beat = Int(floor(t))
        let u = t - Float(beat)
        let sway = sin(t * 2.1)
        var p = sitBase
        p.head.yaw = 0.28 * sway
        p.head.pitch = -24 * deg
        p.head.roll = 5 * deg * sway
        p.head.y = 63.0 + 1.2 * sin(t * 3.0)
        p.tail.side = 2.0 + 0.35 * sin(t * 3.6)
        p.tail.curlSide = -1.7 + 0.3 * sin(t * 3.6 - 0.5)
        let swing = bump(u, 0.45, 0.32)
        if beat == 0 || beat == 2 {
            p.legFL = .init(x: 8.5, y: 42.0 * swing, z: lerp(18, 28, swing), curl: 0.25 * swing)
            p.chest.y += 4.5 * swing
            p.chest.roll = -4 * deg * swing
        } else if beat == 1 {
            p.legFR = .init(x: -8.5, y: 42.0 * swing, z: lerp(18, 28, swing), curl: 0.25 * swing)
            p.chest.y += 4.5 * swing
            p.chest.roll = 4 * deg * swing
        } else {
            let leap = bump(u, 0.48, 0.36)
            p.root.y = 16.0 * leap
            p.root.squash = 1.0 + 0.08 * leap
            p.pelvis.y = lerp(14, 24, leap)
            p.chest.y = lerp(33, 44, leap)
            p.head.y = lerp(63, 72, leap)
            p.legFL = .init(x: 8, y: 46.0 * leap, z: lerp(18, 30, leap), curl: 0.2 * leap)
            p.legFR = .init(x: -8, y: 46.0 * leap, z: lerp(18, 30, leap), curl: 0.2 * leap)
            p.eyes.happy = leap
            p.shadow.scale = 1.0 - 0.16 * leap
        }
        return p
    }

    /// 翻肚皮抱怀蹬腿（周期 6.0s）：趴地拨玩具 -> 侧翻四脚朝天抱怀 + 双后腿高频蹬踹 -> 翻正
    private static func playKick(_ time: Float) -> CatPose {
        let t = frac(time / 6.0) * 6.0
        var p = restStand
        if t < 1.8 {
            let swipe = sin(t * 7.5)
            p.pelvis = .init(x: 0, y: 18, z: -15, roll: 0)
            p.chest = .init(x: 0, y: 17, z: 12, roll: 4 * deg * swipe)
            p.head = .init(x: 1.5 * swipe, y: 34, z: 23, yaw: 0.14 * swipe, pitch: 12 * deg, roll: 4 * deg * swipe)
            let flTap = max(0, swipe)
            let frTap = max(0, -swipe)
            p.legFL = .init(x: 8, y: 6.0 * flTap, z: lerp(22, 35, flTap), curl: 0.2 * flTap)
            p.legFR = .init(x: -8, y: 6.0 * frTap, z: lerp(22, 35, frTap), curl: 0.2 * frTap)
            p.legBL = .init(x: 12, y: 0, z: -14, curl: 0.4)
            p.legBR = .init(x: -12, y: 0, z: -14, curl: 0.4)
            p.tail.lift = 25 * deg
            p.tail.side = 35 * deg * sin(t * 5.0)
        } else {
            let rollIn = smooth(1.8, 2.25, t)
            let rollOut = smooth(5.2, 5.95, t)
            let belly = rollIn * (1.0 - rollOut)
            let kickEnv = smooth(2.2, 2.45, t) * (1.0 - smooth(5.0, 5.25, t))
            let kL = sin(t * 14.0) * kickEnv
            let kR = sin(t * 14.0 + .pi) * kickEnv

            p.root.pivotY = 22.0 * belly
            p.root.roll = 0.86 * .pi * belly
            p.root.y = 6.0 * belly
            p.pelvis = .init(x: 0, y: lerp(18, 22, belly), z: -14, roll: 0)
            p.chest = .init(x: 0, y: lerp(17, 23, belly), z: 12, roll: 0)
            p.head = .init(x: 0, y: lerp(34, 38, belly), z: 24, yaw: 0, pitch: lerp(12 * deg, -10 * deg, belly), roll: 8 * deg * sin(t * 6.0) * belly)
            p.legFL = .init(x: lerp(8, 7.5, belly), y: lerp(0, 14, belly), z: lerp(22, 26, belly), curl: 0.7 * belly)
            p.legFR = .init(x: lerp(-8, -7.5, belly), y: lerp(0, 14, belly), z: lerp(22, 26, belly), curl: 0.7 * belly)
            p.legBL = .init(x: 9, y: 12.0 * belly + 8.0 * kL, z: lerp(-14, 10, belly) + 9.0 * kL, curl: 0.35 * belly)
            p.legBR = .init(x: -9, y: 12.0 * belly + 8.0 * kR, z: lerp(-14, 10, belly) + 9.0 * kR, curl: 0.35 * belly)
            p.eyes.happy = kickEnv
            p.tail = .init(lift: 18 * deg, side: 40 * deg * sin(t * 8.0) * belly, curlUp: 12 * deg, curlSide: 28 * deg * sin(t * 8.0 - 0.5) * belly, wave: 0, phase: 0, ground: 1.0 - belly)
            p.shadow.scale = lerp(1.0, 1.12, belly)
        }
        return p
    }

    /// 原地轻拍弹跳（周期 4.5s）：前 4 拍左右爪轻拍滚动，第 5 拍拍高弹起抬头仰望迎球
    private static func playBounce(_ time: Float) -> CatPose {
        let t = frac(time / 4.5) * 4.5
        var p = restStand
        p.pelvis = .init(x: 0, y: 24, z: -15, roll: 0)
        p.chest = .init(x: 0, y: 22, z: 14, roll: 0)
        if t < 3.0 {
            let beat = Int(floor(t / 0.75))
            let u = (t - Float(beat) * 0.75) / 0.75
            let tap = bump(u, 0.42, 0.28)
            let isLeft = (beat % 2 == 0)
            let lookSide: Float = isLeft ? 1.0 : -1.0
            p.head = .init(x: 2.0 * lookSide, y: 42, z: 25, yaw: 0.22 * lookSide * (0.5 + 0.5 * tap), pitch: 12 * deg, roll: 4 * deg * lookSide)
            if isLeft {
                p.legFL = .init(x: 9, y: 12 * tap, z: lerp(20, 34, tap), curl: 0.15 * tap)
                p.legFR = .init(x: -9, y: 0, z: 19, curl: 0)
            } else {
                p.legFR = .init(x: -9, y: 12 * tap, z: lerp(20, 34, tap), curl: 0.15 * tap)
                p.legFL = .init(x: 9, y: 0, z: 19, curl: 0)
            }
            p.legBL = .init(x: 10.5, y: 0, z: -17, curl: 0)
            p.legBR = .init(x: -10.5, y: 0, z: -17, curl: 0)
            p.tail = .init(lift: 62 * deg, side: 20 * deg * sin(t * 4.2), curlUp: 30 * deg, curlSide: 22 * deg * sin(t * 4.2 - 0.3), wave: 0, phase: 0, ground: 1)
        } else {
            let u = (t - 3.0) / 1.5
            let lookUp = smooth(0.08, 0.32, u) * (1.0 - smooth(0.76, 0.96, u))
            let pop = bump(u, 0.22, 0.16)
            let catchHop = bump(u, 0.72, 0.18)
            p.root.y = 10.0 * catchHop
            p.root.squash = 1.0 + 0.06 * catchHop
            p.chest.y = 22 + 6.0 * lookUp
            p.head = .init(x: 0, y: lerp(42, 52, lookUp), z: 24, yaw: 0, pitch: lerp(12 * deg, -26 * deg, lookUp), roll: 0)
            p.legFL = .init(x: 8.5, y: 18 * pop + 10 * catchHop, z: lerp(20, 32, pop), curl: 0.2 * pop)
            p.legFR = .init(x: -8.5, y: 12 * catchHop, z: lerp(20, 26, catchHop), curl: 0)
            p.legBL = .init(x: 10.5, y: 0, z: -17, curl: 0)
            p.legBR = .init(x: -10.5, y: 0, z: -17, curl: 0)
            p.eyes.happy = catchHop
            p.tail = .init(lift: lerp(62, 82, lookUp) * deg, side: 14 * deg * sin(u * tau), curlUp: 38 * deg, curlSide: 0, wave: 0, phase: 0, ground: 1)
        }
        return p
    }

    /// 专用挂机玩耍动作采样入口（4 套动作骨架 × 全 8 物种适配）
    static func samplePlay(toy: PlayToyKind, time: Float, animal: AnimalSpeciesId = .cat, heading: Float = -45 * deg) -> CatPose {
        let base: CatPose
        switch toy {
        case .pounce: base = playPounce(time)
        case .bat:    base = playBat(time)
        case .kick:   base = playKick(time)
        case .bounce: base = playBounce(time)
        }
        if animal == .cat { return base }
        let normT = frac(time / toy.cycleDuration)
        if animal.isCanine {
            return SpeciesCanine.sample(.play, t: normT, base: base, species: animal, liftY: 0)
        } else if animal == .hamster {
            return SpeciesHamster.sample(.play, t: normT, base: base, heading: heading)
        } else {
            return SpeciesRabbit.sample(.play, t: normT, base: base, liftY: 0)
        }
    }

    static func meowAmount(_ q: Float) -> Float {
        smooth(0.03, 0.17, q) * (1 - smooth(0.72, 0.95, q)) - 0.16 * bump(q, 0.03, 0.05)
    }

    /// 叠层发声：按物种自动分发喵叫 / 汪叫 / 仓鼠吱吱 / 灰兔后腿跺脚
    static func applyMeowOverlay(to pose: inout CatPose, amount: Float, loud: Float, timeSec: Float, animal: AnimalSpeciesId = .cat) {
        if animal.isCanine {
            SpeciesCanine.applyBarkOverlay(to: &pose, amount: amount, loud: loud, timeSec: timeSec)
        } else if animal == .rabbit {
            SpeciesRabbit.applyThumpOverlay(to: &pose, amount: amount, loud: loud, timeSec: timeSec)
        } else {
            applyCatMeowOverlay(to: &pose, amount: amount, loud: loud, timeSec: timeSec)
        }
    }

    static func applyCatMeowOverlay(to pose: inout CatPose, amount: Float, loud: Float, timeSec: Float) {
        let c = amount * (0.6 + 0.4 * loud)
        let w = clamp(amount, 0, 1)
        let l = max(0, amount) * loud
        pose.pelvis.y += -1.5 * c
        pose.chest.y += 3.0 * c; pose.chest.z += 1.5 * c
        pose.head.y += 6.0 * c; pose.head.z += 3.0 * c; pose.head.pitch += -19 * deg * c
        pose.earL.pitch += 20 * deg * c; pose.earL.splay += 16 * deg * c
        pose.earR.pitch += 20 * deg * c; pose.earR.splay += 16 * deg * c
        pose.tail.lift += 16 * deg * c; pose.tail.curlUp += -22 * deg * c
        pose.mouth.open = max(pose.mouth.open, w * (0.62 + 0.38 * loud) * (1.0 + 0.07 * sin(timeSec * 41.0)))
        pose.head.x += 0.5 * l * sin(timeSec * 67.0)
        pose.head.roll += 1.6 * deg * l * sin(timeSec * 53.0)
        pose.eyes.happy = max(pose.eyes.happy, smooth(0.3, 0.7, amount))
        pose.fx.meow = max(pose.fx.meow, w)
        pose.fx.loud = loud
        pose.fx.boil = Float(Int(floor(timeSec * 7.0)) % 3)
    }

    static func meow(_ q: Float, loud: Float = 1.0) -> CatPose {
        var v = restStand
        applyMeowOverlay(to: &v, amount: meowAmount(q), loud: loud, timeSec: q * 1.1)
        return v
    }

    static func roll(_ q: Float) -> CatPose {
        var v = rollBase
        let r = tau * q
        v.root.pitch = r
        let g = pow(0.5 + 0.5 * cos(r - 130 * deg), 1.5)
        v.earL.pitch = (10 + 85 * g) * deg
        v.earR.pitch = v.earL.pitch
        v.root.y = 2 * g
        v.shadow.scale = 1.0 - 0.06 * g
        return v
    }

    private static func computeSitToLieAt(_ animal: AnimalSpeciesId) -> Float {
        if animal == .cat { return sitToLieAt }
        let target = sample(.sit, t: 0, animal: animal)
        var bestT: Float = 0.26
        var bestErr: Float = 1e9
        for i in 0...80 {
            let t = Float(i) / 80.0 * 0.6
            let p = sample(.lieDown, t: t, animal: animal)
            let dp = p.pelvis.y - target.pelvis.y
            let dc = p.chest.y - target.chest.y
            let dh = p.head.y - target.head.y
            let dz = p.head.z - target.head.z
            let err = dp * dp + dc * dc + dh * dh + dz * dz
            if err < bestErr { bestErr = err; bestT = t }
        }
        return bestT
    }

    private static func computeRiseAt(_ animal: AnimalSpeciesId) -> Float {
        if animal == .cat { return riseAt }
        let idleY = sample(.idle, t: 0, animal: animal).pelvis.y
        for i in 0...100 {
            let t = Float(i) / 100.0
            if sample(.wake, t: t, animal: animal).pelvis.y > 0.8 * idleY {
                return t
            }
        }
        return riseAt
    }

    /// 启动按需一次性预计算全 7 物种衔接点（消除 .wake 120Hz 下 101× 循环采样）
    private static let sitToLieCache: [AnimalSpeciesId: Float] = {
        var map: [AnimalSpeciesId: Float] = [:]
        map.reserveCapacity(AnimalSpeciesId.allCases.count)
        for sp in AnimalSpeciesId.allCases { map[sp] = computeSitToLieAt(sp) }
        return map
    }()

    private static let riseAtCache: [AnimalSpeciesId: Float] = {
        var map: [AnimalSpeciesId: Float] = [:]
        map.reserveCapacity(AnimalSpeciesId.allCases.count)
        for sp in AnimalSpeciesId.allCases { map[sp] = computeRiseAt(sp) }
        return map
    }()

    static func sitToLieAt(for animal: AnimalSpeciesId) -> Float {
        sitToLieCache[animal] ?? sitToLieAt
    }

    static func riseAt(for animal: AnimalSpeciesId) -> Float {
        riseAtCache[animal] ?? riseAt
    }

    static func sample(_ id: ClipId, t: Float, animal: AnimalSpeciesId = .cat, heading: Float = -45 * deg, liftY: Float = 0) -> CatPose {
        let u = (id == .walk || id == .run || id == .idle || id == .sit || id == .loading || id == .sleep || id == .drag || id == .roll) ? frac(t) : clamp(t, 0, 1)
        let base: CatPose
        switch id {
        case .idle:     base = idle(u)
        case .walk:     base = walk(u)
        case .run:      base = run(u)
        case .sit:      base = sit(u)
        case .loading:  base = loading(u)
        case .lieDown:  base = lieDown(u)
        case .sleep:    base = sleep(u)
        case .wake:     base = wake(u)
        case .pawLeft:  base = pawLeft(u, heading: heading)
        case .pawRight: base = pawRight(u, heading: heading)
        case .pawBoth:  base = pawBoth(u, heading: heading)
        case .spinFall: base = spinFall(u)
        case .purr360:  base = purr360(u)
        case .drag:     base = drag(u, liftY: liftY)
        case .stretch:  base = stretch(u)
        case .play:     return samplePlay(toy: .pounce, time: u * 5.4, animal: animal, heading: heading)
        case .meow:     base = meow(u)
        case .roll:     base = roll(u)
        }
        if animal == .cat { return base }
        if animal.isCanine {
            return SpeciesCanine.sample(id, t: u, base: base, species: animal, liftY: liftY)
        } else if animal == .hamster {
            return SpeciesHamster.sample(id, t: u, base: base, heading: heading)
        } else {
            return SpeciesRabbit.sample(id, t: u, base: base, liftY: liftY)
        }
    }
}
