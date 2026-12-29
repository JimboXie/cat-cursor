import Foundation
import simd

/// 犬类（棕狗、巴哥、腊肠、金毛）几何、垂耳物理与 flat 贴纸风平面着色（动作覆盖见 SpeciesCanine+Clips）
enum SpeciesCanine {
    struct EarSpec {
        let x: Float
        let y: Float
        let z: Float
        let len: Float
        let flare: Float
        let thick: [Float]
        let wide: [Float]
    }

    struct JawSpec {
        let hy: Float
        let hz: Float
        let y: Float
        let z: Float
        let r: Float
        let lip: Float
    }

    struct PlumeSpec {
        let len: Float
        let pow: Float
    }

    struct FringeSpec {
        let from: Int
        let hang: Float
        let r: Float
    }

    struct BreedConfig {
        let id: AnimalSpeciesId
        let skull: V3
        let ear: EarSpec
        let upper: [LocalEllipsoid]
        let nose: LocalEllipsoid
        let corner: LocalEllipsoid
        let lip: LocalEllipsoid
        let jaw: JawSpec
        let sickle: Float
        let tip: Bool
        let low: Float
        let long: Float
        let mask: Bool
        let swirlStart: Int?
        let marks: [(Float, Float, Float)]
        let socks: Float?
        let plume: PlumeSpec?
        let fringe: FringeSpec?
        let maneOut: Float?
    }

    static let dogConfig = BreedConfig(
        id: .dog,
        skull: V3(25.2, 21.3, 21.0),
        ear: EarSpec(x: 18.6, y: 12.6, z: -3.0, len: 27.5, flare: 0.16, thick: [2.6, 3.5, 4.1, 3.9, 3.0], wide: [6.6, 8.4, 9.0, 8.5, 5.4]),
        upper: [
            LocalEllipsoid(x: 0, y: -6.8, z: 11.0, r: V3(13.0, 8.4, 9.0)),
            LocalEllipsoid(x: 0, y: -7.2, z: 20.5, r: V3(10.6, 7.6, 8.0)),
            LocalEllipsoid(x: 0, y: -7.4, z: 27.8, r: V3(8.8, 6.4, 6.4)),
        ],
        nose: LocalEllipsoid(x: 0, y: -3.6, z: 32.2, r: V3(4.4, 3.4, 3.1)),
        corner: LocalEllipsoid(x: 0, y: -9.2, z: 18.0, r: V3(5.4, 1.6, 2.6)),
        lip: LocalEllipsoid(x: 0, y: -9.6, z: 27.0, r: V3(6.9, 2.8, 5.0)),
        jaw: JawSpec(hy: -8.5, hz: 11.0, y: -2.0, z: 14.0, r: 7.4, lip: 5.6),
        sickle: 0.45, tip: true, low: 0, long: 0, mask: false, swirlStart: nil, marks: [], socks: nil,
        plume: nil, fringe: nil, maneOut: nil
    )

    static let pugConfig = BreedConfig(
        id: .pug,
        skull: V3(27.0, 20.8, 19.6),
        ear: EarSpec(x: 20.0, y: 14.6, z: -1.0, len: 14.0, flare: 0.45, thick: [2.4, 3.0, 3.2, 3.0, 2.4], wide: [6.0, 7.0, 6.6, 5.4, 3.2]),
        upper: [
            LocalEllipsoid(x: 0, y: -5.8, z: 9.0, r: V3(13.6, 9.0, 8.5)),
            LocalEllipsoid(x: 0, y: -6.8, z: 11.8, r: V3(15.4, 9.4, 8.6)),
            LocalEllipsoid(x: 0, y: -7.0, z: 19.6, r: V3(11.4, 8.0, 6.2)),
        ],
        nose: LocalEllipsoid(x: 0, y: -1.6, z: 24.8, r: V3(4.4, 3.0, 2.4)),
        corner: LocalEllipsoid(x: 0, y: -9.6, z: 13.0, r: V3(6.0, 1.6, 2.6)),
        lip: LocalEllipsoid(x: 0, y: -9.8, z: 18.8, r: V3(8.4, 2.6, 5.0)),
        jaw: JawSpec(hy: -9.0, hz: 6.0, y: -2.0, z: 12.4, r: 8.8, lip: 6.8),
        sickle: 0, tip: false, low: 3.0, long: 0, mask: true, swirlStart: 2, marks: [], socks: nil,
        plume: nil, fringe: nil, maneOut: nil
    )

    static let dachshundConfig = BreedConfig(
        id: .dachshund,
        skull: V3(22.2, 19.4, 21.6),
        ear: EarSpec(x: 17.0, y: 11.4, z: -4.0, len: 31.0, flare: 0.12, thick: [2.6, 3.4, 4.0, 3.8, 3.0], wide: [6.0, 7.6, 9.0, 9.0, 6.0]),
        upper: [
            LocalEllipsoid(x: 0, y: -5.8, z: 11.0, r: V3(11.0, 8.0, 9.0)),
            LocalEllipsoid(x: 0, y: -6.8, z: 25.0, r: V3(8.4, 6.6, 9.0)),
            LocalEllipsoid(x: 0, y: -7.4, z: 38.0, r: V3(6.6, 5.2, 6.0)),
        ],
        nose: LocalEllipsoid(x: 0, y: -4.4, z: 42.4, r: V3(3.9, 3.1, 2.8)),
        corner: LocalEllipsoid(x: 0, y: -8.6, z: 21.0, r: V3(4.4, 1.6, 2.6)),
        lip: LocalEllipsoid(x: 0, y: -9.0, z: 36.0, r: V3(5.4, 2.4, 5.0)),
        jaw: JawSpec(hy: -8.0, hz: 12.0, y: -2.0, z: 22.0, r: 5.8, lip: 4.3),
        sickle: 0, tip: false, low: 10.0, long: 8.0, mask: false, swirlStart: nil, marks: [(0.34, 0.64, 0.18)], socks: 0.2,
        plume: nil, fringe: nil, maneOut: nil
    )

    static let goldenConfig = BreedConfig(
        id: .golden,
        skull: V3(26.4, 21.6, 21.2),
        ear: EarSpec(x: 21.4, y: 10.4, z: -3.4, len: 25.0, flare: 0.10, thick: [2.6, 3.4, 3.8, 3.6, 3.0], wide: [6.4, 9.6, 10.4, 8.8, 5.2]),
        upper: [
            LocalEllipsoid(x: 0, y: -6.4, z: 11.0, r: V3(15.0, 9.6, 9.0)),
            LocalEllipsoid(x: 0, y: -7.2, z: 21.0, r: V3(13.0, 9.4, 8.6)),
            LocalEllipsoid(x: 0, y: -7.6, z: 30.0, r: V3(11.2, 8.2, 7.0)),
        ],
        nose: LocalEllipsoid(x: 0, y: -2.8, z: 35.6, r: V3(5.4, 4.0, 3.1)),
        corner: LocalEllipsoid(x: 0, y: -9.6, z: 18.0, r: V3(7.4, 1.6, 2.6)),
        lip: LocalEllipsoid(x: 0, y: -10.4, z: 29.0, r: V3(9.2, 2.8, 5.0)),
        jaw: JawSpec(hy: -9.0, hz: 10.0, y: -2.0, z: 17.0, r: 9.2, lip: 7.2),
        sickle: 0, tip: false, low: 0, long: 0, mask: false, swirlStart: nil, marks: [], socks: nil,
        plume: PlumeSpec(len: 22.0, pow: 3.4),
        fringe: FringeSpec(from: 2, hang: 14.0, r: 8.0),
        maneOut: 13.0
    )

    static func config(for id: AnimalSpeciesId) -> BreedConfig {
        switch id {
        case .pug: return pugConfig
        case .dachshund: return dachshundConfig
        case .golden: return goldenConfig
        default: return dogConfig
        }
    }

    private static let faceBackLimit: Float = 0.12
    private static let allPartsMask: Int = 511
    private static let headPartsMask: Int = (1 << SkeletonSolver.partBody)
        | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4)
        | (1 << SkeletonSolver.partTail)

    @inline(__always)
    private static func mouthOpen(_ pose: CatPose) -> Float {
        max(0, min(1.1, pose.mouth.open))
    }

    @inline(__always)
    private static func tongueAmount(_ pose: CatPose, open: Float) -> Float {
        let u = max(0, min(1, (open - 0.12) / 0.3))
        let g = 1.0 - max(0, min(1, pose.fx.meow * 10.0))
        return u * u * (3.0 - 2.0 * u) * g
    }

    @inline(__always)
    private static func jawLower(_ cfg: BreedConfig, open: Float) -> LocalEllipsoid {
        let a = 0.95 * open
        let sa = sin(a), ca = cos(a)
        let j = cfg.jaw
        return LocalEllipsoid(x: 0, y: j.hy + j.y * ca - j.z * sa, z: j.hz + j.y * sa + j.z * ca, r: V3(j.r, 3.5, 5.0))
    }

    static func emitSkullGroups(
        _ pose: CatPose,
        species: AnimalSpeciesId,
        beginGroup: () -> Void,
        addEllipsoid: (LocalEllipsoid) -> Void,
        endGroup: () -> Void
    ) {
        let cfg = config(for: species)
        let open = mouthOpen(pose)
        beginGroup()
        for e in cfg.upper { addEllipsoid(e) }
        endGroup()

        beginGroup()
        addEllipsoid(cfg.upper[2])
        addEllipsoid(cfg.nose)
        endGroup()

        if open > 0.02 {
            let j = jawLower(cfg, open: open)
            beginGroup()
            addEllipsoid(cfg.upper[1])
            addEllipsoid(j)
            endGroup()

            beginGroup()
            addEllipsoid(cfg.corner)
            addEllipsoid(cfg.lip)
            addEllipsoid(LocalEllipsoid(x: 0, y: j.y + 2.7, z: j.z + 0.2, r: V3(cfg.jaw.lip, 1.8, 3.8)))
            addEllipsoid(cfg.corner)
            endGroup()

            let t = tongueAmount(pose, open: open)
            if t > 0.02 {
                beginGroup()
                addEllipsoid(LocalEllipsoid(x: 0, y: j.y + 1.4 - 0.6 * t, z: j.z + 3.4, r: V3(4.5, 1.9, 2.6)))
                addEllipsoid(LocalEllipsoid(x: 0, y: j.y - 1.0 - 5.6 * t, z: j.z + 3.6 + 1.5 * t, r: V3(4.1, 2.6, 1.7)))
                endGroup()
            }
        }
    }

    // MARK: - 姿态预处理（垂耳重力、腊肠低长身、尾上翘）

    private static func localGravity(_ pose: CatPose) -> V3 {
        var ix: Float = 0, iy: Float = -1, iz: Float = 0
        func rot(_ yaw: Float, _ pitch: Float, _ roll: Float) {
            var c = cos(yaw), s = sin(yaw)
            var t = ix * c - iz * s; iz = ix * s + iz * c; ix = t
            c = cos(pitch); s = sin(pitch)
            t = iy * c + iz * s; iz = -iy * s + iz * c; iy = t
            c = cos(roll); s = sin(roll)
            t = ix * c + iy * s; iy = -ix * s + iy * c; ix = t
        }
        rot(pose.root.yaw, pose.root.pitch, pose.root.roll)
        rot(pose.head.yaw, pose.head.pitch, pose.head.roll)
        return V3(ix, iy, iz)
    }

    static func adaptPose(_ input: CatPose, species: AnimalSpeciesId) -> CatPose {
        let cfg = config(for: species)
        let spec = AnimalSpec.spec(for: species)
        var p = input
        if cfg.low > 0 {
            let t = CatMath.clamp((p.pelvis.y - 12.0) / 10.0, 0, 1)
            let k = t * t * (3.0 - 2.0 * t)
            p.pelvis.y -= cfg.low * k; p.pelvis.z -= cfg.long * k
            p.chest.y  -= cfg.low * k; p.chest.z  += cfg.long * k
            p.head.y   -= cfg.low * k; p.head.z   += cfg.long * k
        }
        let g = localGravity(p)
        let root = p.root
        let sq = root.squash
        let py = root.pivotY
        let kx = 1.0 / max(1e-4, sqrt(sq))
        func worldY(_ x: Float, _ y: Float, _ z: Float) -> Float {
            (x * kx * sin(root.roll) + (y * sq - py) * cos(root.roll)) * cos(root.pitch) - z * kx * sin(root.pitch) + py
        }
        let lift = max(0.0, 8.0 - min(worldY(p.pelvis.x, p.pelvis.y, p.pelvis.z), worldY(p.chest.x, p.chest.y, p.chest.z)))
        let hy = worldY(
            CatMath.lerp(p.chest.x, p.head.x, spec.headPull),
            CatMath.lerp(p.chest.y, p.head.y, spec.headPull),
            CatMath.lerp(p.chest.z, p.head.z, spec.headPull)
        ) + lift
        let floor = max(hy, simd_length(V3(g.x * cfg.skull.x, g.y * cfg.skull.y, g.z * cfg.skull.z)) * spec.headScale) / spec.headScale
        p.earL.gravity = g; p.earL.floor = floor
        p.earR.gravity = g; p.earR.floor = floor
        if cfg.sickle > 0 {
            let k = CatMath.clamp((p.tail.lift - 0.2) / 0.5, 0, 1)
            p.tail.curlUp += cfg.sickle * k
        }
        return p
    }

    // MARK: - 垂耳防穿地解算（栈上临时缓冲，零堆分配，solve -> paint 复用）

    static func earsInto(_ side: Float, _ ear: CatPose.EarState, hi: Bool, species: AnimalSpeciesId, out: inout [SpeciesEarSection]) {
        out.removeAll(keepingCapacity: true)
        let cfg = config(for: species)
        let k = cfg.ear
        let g = ear.gravity
        let sk = cfg.skull
        let outCount = hi ? 17 : 8
        let steps = 20
        let floorLimit = ear.floor - 2.6
        var dx = g.x + side * (1.5 * ear.splay + k.flare)
        var dy = g.y - 0.25
        var dz = CatMath.clamp(g.z, -0.8, 0.4) - 1.1 * ear.pitch
        let dl = max(1e-5, simd_length(V3(dx, dy, dz)))
        dx /= dl; dy /= dl; dz /= dl

        withUnsafeTemporaryAllocation(of: V3.self, capacity: steps + 1) { pts in
            var cx = side * k.x, cy = k.y, cz = k.z
            pts[0] = V3(cx, cy, cz)
            for b in 1...steps {
                let u = CatMath.smoothstep(0, 0.45, Float(b) / Float(steps))
                var vx = side * 0.5 * (1.0 - u) + dx * u
                var vy = -0.8 * (1.0 - u) + dy * u
                var vz = dz * u
                var dotG = cx * g.x + cy * g.y + cz * g.z - floorLimit
                if dotG > -3.0 {
                    let e = CatMath.smoothstep(-3, 0, dotG)
                    let push = max(0, vx * g.x + vy * g.y + vz * g.z) * e
                    vx += side * 0.35 * e - push * g.x
                    vy -= push * g.y
                    vz -= push * g.z
                }
                let stepLen = k.len / Float(steps) / max(1e-5, simd_length(V3(vx, vy, vz)))
                cx += vx * stepLen; cy += vy * stepLen; cz += vz * stepLen
                dotG = cx * g.x + cy * g.y + cz * g.z - floorLimit
                if dotG > 0 {
                    cx -= dotG * g.x; cy -= dotG * g.y; cz -= dotG * g.z
                }
                let r = simd_length(V3(cx / (sk.x + 1.6), cy / (sk.y + 1.6), cz / (sk.z + 1.6)))
                if r < 1.0 && r > 1e-5 {
                    cx /= r; cy /= r; cz /= r
                }
                pts[b] = V3(cx, cy, cz)
            }
            for _ in 0..<14 {
                var prev = pts[0]
                for i in 1..<steps {
                    let cur = pts[i]
                    let nxt = pts[i + 1]
                    pts[i] = (prev + cur * 2.0 + nxt) * 0.25
                    prev = cur
                }
            }

            func interp(_ arr: [Float], _ u: Float) -> Float {
                let e = u * 4.0
                let idx = min(3, Int(floor(e)))
                return CatMath.lerp(arr[idx], arr[idx + 1], CatMath.smoothstep(0, 1, e - Float(idx)))
            }

            for i in 0..<outCount {
                let u = 1.0 - Float(i) / Float(outCount - 1)
                let lo = min(steps - 1, Int(floor(u * Float(steps))))
                let f = u * Float(steps) - Float(lo)
                let p = CatMath.lerpV(pts[lo], pts[lo + 1], f)
                let d = CatMath.nrm(pts[min(steps, lo + 2)] - pts[max(0, lo - 1)], fallback: V3(0, -1, 0))
                out.append(SpeciesEarSection(
                    x: p.x, y: p.y, z: p.z,
                    hw: interp(k.thick, u),
                    hh: 3.6,
                    th: interp(k.wide, u),
                    a: asin(CatMath.clamp(-d.z, -0.96, 0.96)),
                    b: atan2(d.x, -d.y)
                ))
            }
        }
    }

    // MARK: - 金毛附加毛团（零堆分配写入 scratch 供 paint 复用）

    private static func buildPlumeInto(
        _ cfg: BreedConfig,
        tailPts: [V3],
        groundY: Float,
        dim: CatDimensions,
        out: inout [WorldBall]
    ) {
        out.removeAll(keepingCapacity: true)
        guard let pl = cfg.plume, tailPts.count >= 3 else { return }
        let n = tailPts.count - 1
        var dir = tailPts[n] - tailPts[n - 1]
        let acc = dir - (tailPts[n - 1] - tailPts[n - 2])
        var pos = tailPts[n]
        let r1 = dim.tailR1
        let steps = 4
        let stepLen = pl.len / Float(steps)
        for i in 0...steps {
            let u = Float(i) / Float(steps)
            let r = max(0.9, r1 * (1.0 - pow(u, pl.pow)))
            if i > 0 {
                let d = CatMath.nrm(dir, fallback: V3(0, 0, -1))
                pos = V3(pos.x + d.x * stepLen, max(groundY + r, pos.y + d.y * stepLen), pos.z + d.z * stepLen)
                dir += acc * 1.2
            }
            out.append(WorldBall(pos, r))
        }
    }

    private static func buildFringeInto(
        _ cfg: BreedConfig,
        tailPts: [V3],
        plume: [WorldBall],
        groundY: Float,
        out: inout [WorldBall]
    ) {
        out.removeAll(keepingCapacity: true)
        guard let fr = cfg.fringe else { return }
        let tStart = min(fr.from, tailPts.count - 1)
        let tCount = tailPts.count - tStart
        let pDrop = max(0, plume.count - 1)
        let total = tCount + pDrop
        guard total >= 2 else { return }
        let last = total - 1
        @inline(__always)
        func chainPt(_ i: Int) -> V3 {
            i < tCount ? tailPts[tStart + i] : plume[1 + (i - tCount)].p
        }
        for i in 0...last {
            let cPt = chainPt(i)
            let a = chainPt(max(0, i - 1))
            let b = chainPt(min(last, i + 1))
            let t = CatMath.nrm(b - a, fallback: V3(0, 0, -1))
            let u = Float(i) / Float(last)
            let z = -t.y
            let r = fr.r * pow(max(0, sin(.pi * min(1.0, 0.02 + 0.9 * u))), 0.8)
            let hang = fr.hang * pow(max(0, sin(.pi * pow(u, 0.8))), 0.9)
            out.append(WorldBall(V3(
                cPt.x + z * t.x * hang,
                max(groundY + r, cPt.y - (1.0 - t.y * t.y) * hang),
                cPt.z + z * t.z * hang
            ), r))
        }
    }

    /// 零堆分配填充当帧金毛附加毛团缓存并逐组回调加入 SDF 骨骼列表
    static func emitLumps(
        species: AnimalSpeciesId,
        chestW: V3,
        headPos: V3,
        legs: [SkeletonSolver.SolvedLeg],
        tailPts: [V3],
        rf: SkeletonSolver.RootFrame,
        upAmount: Float,
        groundY: Float,
        scratch: SpeciesScratch,
        beginGroup: () -> Void,
        addBall: (WorldBall) -> Void,
        endGroup: () -> Void
    ) {
        let cfg = config(for: species)
        guard cfg.plume != nil else { return }
        let spec = AnimalSpec.spec(for: species)
        buildPlumeInto(cfg, tailPts: tailPts, groundY: groundY, dim: spec.dimensions, out: &scratch.caninePlume)
        beginGroup()
        for b in scratch.caninePlume { addBall(b) }
        endGroup()

        if cfg.fringe != nil {
            buildFringeInto(cfg, tailPts: tailPts, plume: scratch.caninePlume, groundY: groundY, out: &scratch.canineFringe)
            beginGroup()
            for b in scratch.canineFringe { addBall(b) }
            endGroup()
        }

        if let outDist = cfg.maneOut {
            let fwd = CatMath.nrm(rf.dir(V3(0, 0, 1)))
            let right = CatMath.nrm(rf.dir(V3(1, 0, 0)))
            let base = CatMath.lerpV(chestW, headPos, 0.34)
            @inline(__always)
            func clampBall(_ origin: V3, _ f: Float, _ r: Float, _ y: Float, _ rad: Float) -> WorldBall {
                let v = origin + fwd * f + right * r
                return WorldBall(V3(v.x, max(groundY + rad, v.y + y), v.z), rad)
            }
            beginGroup()
            addBall(clampBall(base, outDist * 0.35, -9.5, -1, 9.5))
            addBall(clampBall(base, outDist * 0.80,  0.0, -4, 11.0))
            addBall(clampBall(base, outDist * 0.35,  9.5, -1, 9.5))
            endGroup()

            let m0 = clampBall(base, outDist * 0.80, 0.0, -4, 11.0)
            let m1 = clampBall(chestW, outDist + 1.0, 0.0, CatMath.lerp(-3, 0, upAmount), 9.0)
            let m2 = clampBall(chestW, outDist + 1.0 - 2.0 * upAmount, 0.0, -13, 4.0)
            scratch.canineManeLower.removeAll(keepingCapacity: true)
            scratch.canineManeLower.append(m0)
            scratch.canineManeLower.append(m1)
            scratch.canineManeLower.append(m2)
            beginGroup()
            addBall(m0); addBall(m1); addBall(m2)
            endGroup()
        }

        if cfg.fringe != nil {
            let l = 1.0 - CatMath.smoothstep(0.05, 0.4, upAmount)
            if l >= 0.05 && legs.count == 4 {
                let fwd = rf.dir(V3(0, 0, 1))
                for legIdx in 2...3 {
                    let leg = legs[legIdx]
                    beginGroup()
                    let p0 = CatMath.lerpV(leg.hip, leg.paw, 0.15) - fwd * (5.0 * l)
                    addBall(WorldBall(V3(p0.x, max(groundY + 7.4, p0.y), p0.z), 7.4 * l))
                    let p1 = CatMath.lerpV(leg.hip, leg.paw, 0.50) - fwd * (8.0 * l)
                    addBall(WorldBall(V3(p1.x, max(groundY + 5.4, p1.y), p1.z), 5.4 * l))
                    let p2 = CatMath.lerpV(leg.hip, leg.paw, 0.80) - fwd * (8.4 * l)
                    addBall(WorldBall(V3(p2.x, max(groundY + 2.6, p2.y), p2.z), 2.6 * l))
                    endGroup()
                }
            }
        }
    }

    // MARK: - flat 贴纸风平面着色（全程复用 SpeciesScratch + 零 sqrt 遮挡判定）

    static func paint(_ ctx: SpeciesPaintContext, out: inout [VectorVertex]) {
        let sc = ctx.scratch
        let species = ctx.spec.id
        let cfg = config(for: species)
        let coat = ctx.coat
        let fur = VectorVertex.packColor(coat.fur)
        let rim = VectorVertex.packColor(coat.rim)
        let earCol = VectorVertex.packColor(coat.ear ?? coat.rim)
        let tan = VectorVertex.packColor(coat.tan ?? coat.fur)
        let mouthCol = VectorVertex.packColor(coat.mouth)
        let tongueCol = VectorVertex.packColor(coat.tongue ?? GlobalPalette.tongue)
        let noseCol = VectorVertex.packColor(coat.nose ?? GlobalPalette.ink)
        let vd = SpeciesVectorOps.viewDir
        let open = mouthOpen(ctx.pose)
        let headScale = ctx.spec.headScale

        @inline(__always)
        func pushHead(_ e: LocalEllipsoid, pad: Float = 0.5, scale: Float = 1.0) -> Int {
            SpeciesVectorOps.pushEllipsoidDisc(
                into: sc, headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                x: e.x, y: e.y, z: e.z, r: e.r, pad: pad, scale: scale
            )
        }
        @inline(__always)
        func pushEar(_ s: SpeciesEarSection, pad: Float = 0.6) -> Int {
            SpeciesVectorOps.pushEllipsoidDisc(
                into: sc, headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                x: s.x, y: s.y, z: s.z, r: V3(s.hw, s.hh, s.th), a: s.a, b: s.b, pad: pad
            )
        }
        @inline(__always)
        func emitSingleHead(_ e: LocalEllipsoid, pad: Float = 0, scale: Float = 1.0, color: UInt32) {
            sc.resetDiscs()
            sc.discRefs.append(pushHead(e, pad: pad, scale: scale))
            SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
        }
        func emitPartDiscs(_ part: Int, pad: Float = 0, color: UInt32) {
            sc.resetDiscs()
            if part == SkeletonSolver.partTail {
                for i in 0..<ctx.tailPts.count {
                    sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: ctx.tailPts[i], radius: ctx.tailRadius(Float(i)) + pad))
                }
                if sc.caninePlume.count > 1 {
                    for i in 1..<sc.caninePlume.count {
                        let b = sc.caninePlume[i]
                        sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: b.p, radius: b.r + pad))
                    }
                }
                if !sc.canineFringe.isEmpty {
                    for i in stride(from: sc.canineFringe.count - 1, through: 0, by: -1) {
                        let b = sc.canineFringe[i]
                        sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: b.p, radius: b.r + pad))
                    }
                }
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
                return
            }
            if part == SkeletonSolver.partBody {
                let body = ctx.spec.body
                let pelR = CatMath.lerp(body.pelvis.0, body.pelvis.1, ctx.upAmount)
                let midR = CatMath.lerp(body.mid.0, body.mid.1, ctx.upAmount)
                let chR = CatMath.lerp(body.chest.0, body.chest.1, ctx.upAmount)
                let mult: Float = sc.caninePlume.isEmpty ? 0.96 : 1.04
                for i in 0...4 {
                    let t: Float = Float(i) * 0.25
                    let u: Float = 1.0 - t
                    let quadR: Float = u * u * pelR + 2.0 * t * u * midR + t * t * chR
                    sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: ctx.spine(t), radius: quadR * mult + pad))
                }
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
                return
            }
            let leg = ctx.legs[part - 1]
            let root = CatMath.lerpV(leg.hip, leg.front ? ctx.chestW : ctx.pelvisW, 0.22)
            let ctl = leg.knee * 1.7 - (leg.hip + leg.paw) * 0.35
            let body = ctx.spec.body
            let r0 = leg.front ? body.front.0 : CatMath.lerp(body.backTop.0, body.backTop.1, ctx.upAmount)
            let r1 = leg.front ? body.front.1 : CatMath.lerp(body.backMid.0, body.backMid.1, ctx.upAmount)
            for i in 0...4 {
                let t: Float = Float(i) * 0.25
                let u: Float = 1.0 - t
                let rad: Float = u * u * r0 + 2.0 * t * u * r1 + t * t * body.paw + pad
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: CatMath.bez2(root, ctl, leg.paw, t), radius: rad))
            }
            sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: leg.foot, radius: 5.0 + pad))
            SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
        }

        // 位掩码 + 零 sqrt 早退遮挡回补（读取 sc.samples，无堆分配）
        func occludeParts(partsMask: Int, pad: Float = 0) {
            var remMask = partsMask
            var covMask = 0
            for (x, y, d) in sc.samples {
                if remMask == 0 { break }
                if ctx.solver.isOccluded(x, y, threshold: d + 1.0, skipMask: allPartsMask & ~remMask) {
                    for p in 0..<9 where (remMask >> p) & 1 != 0 {
                        if ctx.solver.isOccluded(x, y, threshold: d + 1.0, skipMask: allPartsMask & ~(1 << p)) {
                            covMask |= (1 << p)
                            remMask &= ~(1 << p)
                        }
                    }
                }
            }
            if covMask != 0 {
                for p in 0..<9 where (covMask >> p) & 1 != 0 {
                    emitPartDiscs(p, pad: pad, color: fur)
                }
            }
        }

        @inline(__always)
        func samplesOccludedBySkull() -> Bool {
            let skipNonSkull = allPartsMask & ~(1 << SkeletonSolver.partSkull)
            for (x, y, d) in sc.samples {
                if ctx.solver.isOccluded(x, y, threshold: d, skipMask: skipNonSkull) {
                    return true
                }
            }
            return false
        }

        let skullMask = LocalEllipsoid(x: 0, y: 0, z: 0, r: cfg.skull)
        let facingZ = simd_dot(ctx.headAxisZ, vd) / headScale
        func coverSkullBack(_ fz: Float) {
            if fz < faceBackLimit {
                let s = CatMath.lerp(0.74, 1.0, CatMath.smoothstep(-faceBackLimit, 0.38 - faceBackLimit, -fz))
                emitSingleHead(skullMask, pad: 0, scale: s, color: fur)
            }
        }

        func drawTailSwirl(front: Bool) {
            guard let swStart = cfg.swirlStart else { return }
            let tail = ctx.tailPts
            let n = ctx.spec.dimensions.tailN
            let normal = CatMath.nrm(simd_cross(tail[1] - tail[0], tail[min(4, tail.count - 1)] - tail[min(3, tail.count - 1)]))
            let w = 1.5 * CatMath.smoothstep(0.2, 0.5, abs(normal.y * CatMath.sinElev + normal.z * CatMath.cosElev))
            guard w >= 0.1 else { return }
            sc.linePts.removeAll(keepingCapacity: true)
            sc.samples.removeAll(keepingCapacity: true)
            for i in swStart..<n {
                let d0 = tail[i] - tail[i - 1]
                let d1 = tail[i + 1] - tail[i]
                let q = CatMath.nrm(d1 - d0)
                let r = ctx.tailRadius(Float(i)) * CatMath.lerp(0.4, 0.95, Float(i) / Float(n))
                let pr = CatMath.project22(tail[i] + q * r)
                sc.linePts.append(V2(pr.x, pr.y))
                sc.samples.append((pr.x, pr.y, pr.depth + 8.0))
            }
            SpeciesVectorOps.emitClippedPolyline(sc.linePts, width: w, packedColor: rim, clipToBody: true, out: &out)
            occludeParts(partsMask: (1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4))
            if !front && samplesOccludedBySkull() {
                emitSingleHead(skullMask, pad: 0, scale: 1.2, color: fur)
            }
        }

        func drawTailTipOrFringe(tailFront: Bool) {
            let plume = sc.caninePlume
            let fringe = sc.canineFringe
            if !fringe.isEmpty {
                sc.resetDiscs()
                sc.tailRefs.removeAll(keepingCapacity: true)
                sc.discRefsAlt.removeAll(keepingCapacity: true)
                for i in 0..<ctx.tailPts.count {
                    sc.tailRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: ctx.tailPts[i], radius: ctx.tailRadius(Float(i))))
                }
                for b in fringe {
                    sc.discRefsAlt.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: b.p, radius: max(0.5, b.r - 0.4)))
                }
                if tailFront {
                    SpeciesVectorOps.emitDiscRefs(sc.tailRefs, from: sc, packedColor: fur, clipToBody: true, out: &out)
                    for b in fringe {
                        sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: b.p, radius: b.r + 2.0))
                    }
                    SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: fur, clipToBody: true, out: &out)
                }
                SpeciesVectorOps.emitDiscRefs(sc.discRefsAlt, from: sc, packedColor: tan, clipToBody: true, out: &out)
                SpeciesVectorOps.emitDiscRefs(sc.tailRefs, from: sc, packedColor: fur, clipToBody: true, out: &out)

                sc.samples.removeAll(keepingCapacity: true)
                for (i, b) in fringe.enumerated() where i % 3 == 1 {
                    let pr = CatMath.project22(b.p)
                    sc.samples.append((pr.x, pr.y, pr.depth + b.r * 0.5))
                }
                occludeParts(partsMask: (1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4))
                if !tailFront && samplesOccludedBySkull() {
                    emitSingleHead(skullMask, pad: 0, scale: 1.2, color: fur)
                }
            }
            if !cfg.tip {
                if !plume.isEmpty && tailFront {
                    let n = ctx.tailPts.count - 1
                    let d = 1.3 * CatMath.smoothstep(0.3, 0.6, simd_dot(CatMath.nrm(plume[min(2, plume.count - 1)].p - ctx.tailPts[max(0, n - 3)]), vd))
                    if d >= 0.1 {
                        let chainCount = 2 + plume.count
                        let skipMask = allPartsMask & ~((1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4))
                        withUnsafeTemporaryAllocation(of: (Float, Float, Float, Float).self, capacity: chainCount) { proj in
                            let p0 = CatMath.project22(ctx.tailPts[max(0, n - 4)])
                            proj[0] = (p0.x, p0.y, p0.depth, ctx.spec.dimensions.tailR1 * 0.9 + 0.3)
                            let p1 = CatMath.project22(ctx.tailPts[max(0, n - 2)])
                            proj[1] = (p1.x, p1.y, p1.depth, ctx.spec.dimensions.tailR1 * 0.9 + 0.3)
                            for i in 0..<plume.count {
                                let pr = CatMath.project22(plume[i].p)
                                proj[2 + i] = (pr.x, pr.y, pr.depth, plume[i].r + 0.3)
                            }
                            sc.linePts.removeAll(keepingCapacity: true)
                            for i in 0..<40 {
                                let ang = Float(i) / 40.0 * CatMath.tau
                                let nx = cos(ang), ny = sin(ang)
                                var bestIdx = 0, bestV: Float = -1e9
                                for idx in 0..<chainCount {
                                    let it = proj[idx]
                                    let v = it.0 * nx + it.1 * ny + it.3
                                    if v > bestV { bestV = v; bestIdx = idx }
                                }
                                let c = proj[bestIdx]
                                let px = c.0 + c.3 * nx, py = c.1 + c.3 * ny
                                let bg = ctx.solver.depthAt(px + 3.4 * nx, py + 3.4 * ny, skipMask: skipMask)
                                if bestIdx > 1 && bg > -1e8 && bg < c.2 + 2.0 {
                                    sc.linePts.append(V2(px, py))
                                } else {
                                    if sc.linePts.count >= 2 {
                                        SpeciesVectorOps.emitClippedPolyline(sc.linePts, width: d, packedColor: rim, clipToBody: true, out: &out)
                                    }
                                    sc.linePts.removeAll(keepingCapacity: true)
                                }
                            }
                            if sc.linePts.count >= 2 {
                                SpeciesVectorOps.emitClippedPolyline(sc.linePts, width: d, packedColor: rim, clipToBody: true, out: &out)
                            }
                        }
                    }
                }
                return
            }
            // 棕狗奶油尾尖
            let tail = ctx.tailPts
            let n = ctx.spec.dimensions.tailN
            let endP = CatMath.project22(tail[n])
            guard !ctx.solver.isOccluded(endP.x, endP.y, threshold: endP.depth + 14.0, skipMask: 1 << SkeletonSolver.partTail) else { return }
            let tipFracs: (Float, Float, Float, Float, Float) = (0.72, 0.80, 0.88, 0.94, 1.0)
            sc.resetDiscs()
            sc.samples.removeAll(keepingCapacity: true)
            for idx in 0..<5 {
                let frac: Float
                switch idx {
                case 0: frac = tipFracs.0
                case 1: frac = tipFracs.1
                case 2: frac = tipFracs.2
                case 3: frac = tipFracs.3
                default: frac = tipFracs.4
                }
                let lo = min(n - 1, Int(floor(frac * Float(n))))
                let p = CatMath.lerpV(tail[lo], tail[lo + 1], frac * Float(n) - Float(lo))
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: p, radius: 4.6 + 0.4 * Float(idx + 1) / 5.0))
                let pr = CatMath.project22(p)
                sc.samples.append((pr.x, pr.y, pr.depth))
            }
            SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: tan, clipToBody: true, out: &out)
            occludeParts(partsMask: (1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4))
            if samplesOccludedBySkull() {
                emitSingleHead(skullMask, pad: 0, scale: 1.2, color: fur)
            }
        }

        func drawSocks(overHead: Bool) {
            guard let sockFrac = cfg.socks else { return }
            func slope(_ a: V3, _ b: V3) -> Float {
                let d = b - a
                return (d.y * CatMath.sinElev + d.z * CatMath.cosElev) / max(1e-5, simd_length(d))
            }
            let pitchS = slope(ctx.chestW, ctx.pelvisW)
            let sideS = slope(ctx.legs[0].hip, ctx.legs[1].hip)
            let headCenter = CatMath.project22(ctx.headPt(0, 0, 10))
            var depths = (Float(0), Float(0), Float(0), Float(0))
            var weights = (Float(0), Float(0), Float(0), Float(0))
            @inline(__always)
            func depthOf(_ i: Int) -> Float {
                i == 0 ? depths.0 : (i == 1 ? depths.1 : (i == 2 ? depths.2 : depths.3))
            }
            @inline(__always)
            func weightOf(_ i: Int) -> Float {
                i == 0 ? weights.0 : (i == 1 ? weights.1 : (i == 2 ? weights.2 : weights.3))
            }
            for i in 0..<4 {
                let leg = ctx.legs[i]
                let b = max(0, i < 2 ? -pitchS : pitchS) + max(0, (i & 1) == 1 ? sideS : -sideS)
                let w = 1.0 - CatMath.smoothstep(0.68, 0.86, b)
                let d = CatMath.project22(leg.paw).depth + 12.0
                switch i {
                case 0: depths.0 = d; weights.0 = w
                case 1: depths.1 = d; weights.1 = w
                case 2: depths.2 = d; weights.2 = w
                default: depths.3 = d; weights.3 = w
                }
            }
            var ord = (0, 1, 2, 3)
            withUnsafeMutablePointer(to: &ord) { ptr in
                let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: Int.self)
                for i in 1..<4 {
                    var j = i
                    while j > 0 && depthOf(raw[j]) < depthOf(raw[j - 1]) {
                        let tmp = raw[j]; raw[j] = raw[j - 1]; raw[j - 1] = tmp
                        j -= 1
                    }
                }
            }
            for slot in 0..<4 {
                let i: Int = slot == 0 ? ord.0 : (slot == 1 ? ord.1 : (slot == 2 ? ord.2 : ord.3))
                let w = weightOf(i)
                guard w >= 0.05 else { continue }
                let d = depthOf(i)
                let leg = ctx.legs[i]
                let pp = CatMath.project22(leg.paw)
                if overHead {
                    if hypot(pp.x - headCenter.x, pp.y - headCenter.y) > 36.0 { continue }
                    if ctx.solver.isOccluded(pp.x, pp.y, threshold: d - 4.0, skipMask: 1 << (i + 1)) { continue }
                }
                let kneePt = CatMath.lerpV(leg.paw, leg.knee, sockFrac)
                sc.resetDiscs()
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: kneePt, radius: 6.6 * w + 1.3 * w))
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: leg.paw, radius: 7.2 * w + 1.3 * w))
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: leg.foot, radius: 7.0 * w + 1.3 * w))
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: fur, clipToBody: true, out: &out)

                sc.resetDiscs()
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: kneePt, radius: 6.6 * w))
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: leg.paw, radius: 7.2 * w))
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: leg.foot, radius: 7.0 * w))
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: tan, clipToBody: true, out: &out)

                if !overHead {
                    sc.samples.removeAll(keepingCapacity: true)
                    sc.samples.append((pp.x, pp.y, d))
                    let mask = ((1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4)) & ~(1 << (i + 1))
                    occludeParts(partsMask: mask)
                }
            }
        }

        let tailTipWorld = sc.caninePlume.isEmpty ? ctx.tailPts[ctx.spec.dimensions.tailN] : sc.caninePlume[min(2, sc.caninePlume.count - 1)].p
        let tailFront = (tailTipWorld.z * CatMath.cosElev + tailTipWorld.y * CatMath.sinElev) > (ctx.headPos.z * CatMath.cosElev + ctx.headPos.y * CatMath.sinElev)

        if !tailFront {
            drawTailTipOrFringe(tailFront: false)
            drawTailSwirl(front: false)
        }

        // 金毛胸毛底衬（复用 solve 阶段缓存的 canineManeLower）
        if cfg.maneOut != nil && !sc.canineManeLower.isEmpty && simd_dot(ctx.rf.dir(V3(0, 0, 1)), vd) > -0.3 {
            sc.resetDiscs()
            sc.samples.removeAll(keepingCapacity: true)
            for b in sc.canineManeLower {
                sc.discRefs.append(SpeciesVectorOps.pushSphereDisc(into: sc, worldPt: b.p, radius: b.r * 0.86))
                let p = CatMath.project22(b.p)
                sc.samples.append((p.x, p.y, p.depth + b.r * 0.6))
            }
            SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: tan, clipToBody: true, out: &out)
            let mask = headPartsMask & ~((1 << SkeletonSolver.partBody) | (1 << 1) | (1 << 2))
            occludeParts(partsMask: mask)
            if samplesOccludedBySkull() {
                emitSingleHead(skullMask, pad: 0, scale: 1.2, color: fur)
            }
        }

        // 垂耳按深度排序（复用 solve 阶段缓存的 earLSecs / earRSecs）
        func earFacing(_ secs: [SpeciesEarSection]) -> Float {
            guard !secs.isEmpty else { return -1 }
            let half = min(secs.count, (secs.count / 2) + 1)
            var avg = V3(0, 0, 0)
            for i in 0..<half {
                avg.x += secs[i].x / cfg.skull.x
                avg.y += secs[i].y / cfg.skull.y
                avg.z += secs[i].z / cfg.skull.z
            }
            let worldAvg = ctx.headAxisX * avg.x + ctx.headAxisY * avg.y + ctx.headAxisZ * avg.z
            return simd_dot(worldAvg, vd) / max(1e-5, headScale * simd_length(avg))
        }
        let faceL = earFacing(sc.earLSecs)
        let faceR = earFacing(sc.earRSecs)
        let firstSecs = faceL <= faceR ? sc.earLSecs : sc.earRSecs
        let firstFace = faceL <= faceR ? faceL : faceR
        let secondSecs = faceL <= faceR ? sc.earRSecs : sc.earLSecs
        let secondFace = faceL <= faceR ? faceR : faceL

        func drawEar(_ secs: [SpeciesEarSection], pad: Float, color: UInt32) {
            sc.resetDiscs()
            for s in secs { sc.discRefs.append(pushEar(s, pad: pad)) }
            SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
        }
        func occludeEar(_ secs: [SpeciesEarSection]) {
            sc.samples.removeAll(keepingCapacity: true)
            for (i, s) in secs.enumerated() where i % 2 == 0 {
                for k in -1...1 {
                    let off = Float(k) * 0.75
                    let p = CatMath.project22(ctx.headPt(s.x, s.y, s.z) + ctx.headAxisZ * (s.th * off))
                    sc.samples.append((p.x, p.y, p.depth + 2.0))
                }
            }
            occludeParts(partsMask: headPartsMask)
        }

        func drawMuzzleAndMouth() {
            let hasJaw = open > 0.02
            let jLower = hasJaw ? jawLower(cfg, open: open) : LocalEllipsoid(x: 0, y: 0, z: 0, r: .zero)
            let tAmt = hasJaw ? tongueAmount(ctx.pose, open: open) : 0

            @inline(__always)
            func emitUpper(pad: Float, color: UInt32) {
                sc.resetDiscs()
                for i in 1..<cfg.upper.count { sc.discRefs.append(pushHead(cfg.upper[i], pad: pad)) }
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
            }
            @inline(__always)
            func emitJaw(pad: Float, color: UInt32) {
                sc.resetDiscs()
                sc.discRefs.append(pushHead(cfg.upper[1], pad: pad))
                sc.discRefs.append(pushHead(jLower, pad: pad))
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: color, clipToBody: true, out: &out)
            }
            @inline(__always)
            func emitCavity() {
                sc.resetDiscs()
                sc.discRefs.append(pushHead(cfg.corner, pad: 0.2))
                sc.discRefs.append(pushHead(cfg.lip, pad: 0.2))
                sc.discRefs.append(pushHead(LocalEllipsoid(x: 0, y: jLower.y + 2.7, z: jLower.z + 0.2, r: V3(cfg.jaw.lip, 1.8, 3.8)), pad: 0.2))
                sc.discRefs.append(pushHead(cfg.corner, pad: 0.2))
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: mouthCol, clipToBody: true, out: &out)
            }
            @inline(__always)
            func emitTongue() {
                sc.resetDiscs()
                sc.discRefs.append(pushHead(LocalEllipsoid(x: 0, y: jLower.y + 2.2, z: jLower.z - 3.0, r: V3(4.4, 2.0, 4.0)), pad: 0.2))
                sc.discRefs.append(pushHead(LocalEllipsoid(x: 0, y: jLower.y + 1.4 - 0.6 * tAmt, z: jLower.z + 3.4, r: V3(4.5, 1.9, 2.6)), pad: 0.2))
                sc.discRefs.append(pushHead(LocalEllipsoid(x: 0, y: jLower.y - 1.0 - 5.6 * tAmt, z: jLower.z + 3.6 + 1.5 * tAmt, r: V3(4.1, 2.6, 1.7)), pad: 0.2))
                SpeciesVectorOps.emitDiscRefs(sc.discRefs, from: sc, packedColor: tongueCol, clipToBody: true, out: &out)
            }

            if cfg.socks != nil || !sc.caninePlume.isEmpty {
                emitUpper(pad: 2.2, color: fur)
                if hasJaw { emitJaw(pad: 2.2, color: fur) }
            }
            if facingZ < -0.1 {
                emitSingleHead(cfg.nose, pad: 0.2, color: noseCol)
                if hasJaw && tAmt > 0.02 { emitTongue() }
                if hasJaw {
                    emitJaw(pad: 0.7, color: tan)
                    emitCavity()
                }
                emitUpper(pad: 0.7, color: tan)
            } else {
                if hasJaw {
                    emitJaw(pad: 0.7, color: tan)
                    emitCavity()
                    if tAmt > 0.02 { emitTongue() }
                }
                emitUpper(pad: 0.7, color: tan)
                emitSingleHead(cfg.nose, pad: 0.2, color: noseCol)
            }
        }

        func occludeMuzzle() {
            sc.samples.removeAll(keepingCapacity: true)
            for i in 1..<cfg.upper.count {
                let item = cfg.upper[i]
                let p = CatMath.project22(ctx.headPt(item.x, item.y, item.z))
                sc.samples.append((p.x, p.y, p.depth + item.r.z * 0.6))
            }
            let np = CatMath.project22(ctx.headPt(cfg.nose.x, cfg.nose.y, cfg.nose.z))
            sc.samples.append((np.x, np.y, np.depth + cfg.nose.r.z * 0.6))
            occludeParts(partsMask: headPartsMask)
        }

        func drawMaskIfNeeded() {
            guard cfg.mask && facingZ < 0.3 else { return }
            let s = CatMath.lerp(0.05, 1.0, CatMath.smoothstep(-0.3, 0.12, -facingZ))
            emitSingleHead(skullMask, pad: 0, scale: s, color: fur)
        }

        func drawMarks() {
            guard !cfg.marks.isEmpty else { return }
            sc.samples.removeAll(keepingCapacity: true)
            for (az, el, rad) in cfg.marks {
                let sgnCount = az != 0 ? 2 : 1
                for sIdx in 0..<sgnCount {
                    let sgn: Float = sIdx == 0 ? 1.0 : -1.0
                    let dir = V3(sgn * sin(az) * cos(el), sin(el), cos(az) * cos(el))
                    SpeciesVectorOps.emitHeadSpot(
                        headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                        radii: cfg.skull, dir: dir, angle: rad, packedColor: tan, clipToBody: true, scratch: sc, out: &out
                    )
                    let sp = CatMath.project22(ctx.headPt(dir.x * cfg.skull.x, dir.y * cfg.skull.y, dir.z * cfg.skull.z))
                    sc.samples.append((sp.x, sp.y, sp.depth + 1.5))
                }
            }
            occludeParts(partsMask: headPartsMask)
        }

        if facingZ < 0 {
            drawMuzzleAndMouth()
            if cfg.mask { drawMaskIfNeeded() } else { coverSkullBack(facingZ) }
        }
        if firstFace < faceBackLimit {
            drawEar(firstSecs, pad: 0.6, color: earCol)
            occludeEar(firstSecs)
            coverSkullBack(firstFace)
        }
        if secondFace < faceBackLimit {
            drawEar(secondSecs, pad: 0.6, color: earCol)
            occludeEar(secondSecs)
            coverSkullBack(secondFace)
        }
        if cfg.socks != nil { drawSocks(overHead: false) }
        if !cfg.marks.isEmpty { drawMarks() }
        if facingZ >= 0 {
            drawMuzzleAndMouth()
            drawMaskIfNeeded()
        }
        occludeMuzzle()
        if firstFace >= faceBackLimit {
            if coat.ear == coat.tan { drawEar(firstSecs, pad: 2.4, color: fur) }
            drawEar(firstSecs, pad: 0.6, color: earCol)
            occludeEar(firstSecs)
        }
        if secondFace >= faceBackLimit {
            if coat.ear == coat.tan { drawEar(secondSecs, pad: 2.4, color: fur) }
            drawEar(secondSecs, pad: 0.6, color: earCol)
            occludeEar(secondSecs)
        }
        if cfg.socks != nil { drawSocks(overHead: true) }
        if tailFront {
            drawTailTipOrFringe(tailFront: true)
            drawTailSwirl(front: true)
        }
    }
}
