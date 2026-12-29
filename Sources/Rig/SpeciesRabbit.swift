import Foundation
import simd

/// 灰兔物种几何、长耳、平面着色、粉鼻与 16 项专属动作覆盖（复用缓存耳链与 SpeciesScratch 零堆分配）
enum SpeciesRabbit {
    static let skullDim = V3(22.5, 20.5, 21.5)
    static let cheek = LocalEllipsoid(x: 12.0, y: -8.0, z: 8.0, r: V3(9.0, 8.5, 9.5))
    static let earLen: Float = 35.0
    static let earW: Float = 6.6
    static let earT: Float = 4.0
    static let earX: Float = 8.5
    static let earY: Float = 12.0
    static let earZ: Float = -3.0
    static let baseSplay: Float = 0.2

    private static let cachedIdle0 = CatClips.idle(0)
    private static let cachedSit0 = CatClips.sit(0)
    private static let cachedSleep0 = CatClips.sleep(0)
    private static let cachedRoll0 = CatClips.roll(0)

    private static let lightProfile: [V3] = SpeciesVectorOps.buildFaceProfile(
        planes: [
            (CatMath.nrm(V3(0.3, -0.52, 0.85)), 0.86),
            (CatMath.nrm(V3(-0.3, -0.52, 0.85)), 0.86),
        ],
        axis: V3(0, -0.55, 0.9),
        smoothPasses: 6
    )

    static func adaptPose(_ input: CatPose) -> CatPose {
        var p = input
        let dx = p.head.x - p.chest.x
        let dy = p.head.y - p.chest.y
        let dz = p.head.z - p.chest.z
        let s = p.chest.y - p.pelvis.y
        p.pelvis.y = 3.5 + 0.74 * p.pelvis.y
        p.chest.y = p.pelvis.y - 2.0 + 0.86 * s
        p.pelvis.z *= 0.72
        p.chest.z *= 0.74
        p.head.x = p.chest.x + 0.85 * dx
        p.head.y = p.chest.y + 0.76 * dy
        p.head.z = p.chest.z + 0.66 * dz + 2.5
        let lift = CatMath.smoothstep(8, 34, min(p.legFL.y, p.legFR.y)) * CatMath.smoothstep(28, 38, min(p.legFL.z, p.legFR.z))
        p.chest.y += 7.0 * lift
        p.chest.z += 5.0 * lift
        p.head.y += 7.0 * lift
        p.head.z += 4.0 * lift
        let o = p.eyes.open
        p.eyes.open = o < 0.42 ? 0.1 * o : CatMath.lerp(0.042, max(o, 0.6), CatMath.smoothstep(0.42, 0.5, o))
        p.rabTip = CatMath.clamp(p.tail.wave, -1.6, 2.2)
        p.rabNose = sin(p.tail.phase)
        let dist = max(4.0, hypot(p.chest.x - p.pelvis.x, p.chest.z - p.pelvis.z))
        let ang = CatMath.clamp(atan2(s, dist), -0.6, 0.5) * (1.0 - CatMath.smoothstep(8, 18, s))
        p.tail.lift = CatMath.lerp(180, CatMath.lerp(-42.0 - 22.0 * ang, 12.0, CatMath.smoothstep(8, 18, s)), CatMath.clamp(p.tail.ground, 0, 1)) * CatMath.deg
        p.tail.curlUp = 0; p.tail.side = 0; p.tail.curlSide = 0
        p.tail.wave = 0; p.tail.phase = 0; p.tail.ground = 0
        return p
    }

    static func emitSkullGroups(
        beginGroup: () -> Void,
        addEllipsoid: (LocalEllipsoid) -> Void,
        endGroup: () -> Void
    ) {
        beginGroup()
        addEllipsoid(cheek)
        addEllipsoid(LocalEllipsoid(x: -cheek.x, y: cheek.y, z: cheek.z, r: cheek.r))
        endGroup()
    }

    private static func widthFactor(_ u: Float) -> Float {
        0.62 + 0.38 * sin(min(1.0, u / 0.62) * .pi * 0.5) - 0.5 * pow(CatMath.clamp((u - 0.62) / 0.38, 0, 1), 2)
    }

    /// 倒序写入耳朵截面池（tip → root），paint 阶段直接反向遍历即得 root → tip，零重复三角函数
    static func earsInto(_ side: Float, _ ear: CatPose.EarState, tipBend: Float, hi: Bool, out: inout [SpeciesEarSection]) {
        out.removeAll(keepingCapacity: true)
        let steps = hi ? 12 : 7
        var x = side * earX, y = earY, z = earZ
        let stepLen = earLen / Float(steps)
        for i in 0...steps {
            let u = Float(i) / Float(steps)
            let a = -(CatMath.clamp(ear.pitch, -0.6, 2.4) * CatMath.lerp(0.8, 1.06, u) + (0.12 + tipBend) * u * u)
            let b = -(baseSplay + CatMath.clamp(ear.splay, -0.7, 2.2) - 0.16 * u) * side
            let w = widthFactor(u)
            out.append(SpeciesEarSection(x: x, y: y, z: z, hw: earW * w, hh: 2.6 + 0.6 * w, th: earT * w, a: a, b: b))
            x += -sin(b) * cos(a) * stepLen
            y += cos(b) * cos(a) * stepLen
            z += sin(a) * stepLen
        }
        out.reverse()
    }

    static func emitLumps(
        legs: [SkeletonSolver.SolvedLeg],
        beginGroup: () -> Void,
        addBall: (WorldBall) -> Void,
        endGroup: () -> Void
    ) {
        guard legs.count == 4 else { return }
        for legIdx in 2...3 {
            let leg = legs[legIdx]
            beginGroup()
            addBall(WorldBall(leg.foot - leg.dir, 4.4))
            addBall(WorldBall(leg.foot + leg.dir * 7.0, 3.9))
            endGroup()
        }
    }

    static func paint(_ ctx: SpeciesPaintContext, out: inout [VectorVertex]) {
        let sc = ctx.scratch
        let coat = ctx.coat
        let fur = VectorVertex.packColor(coat.fur)
        let light = VectorVertex.packColor(coat.light ?? GlobalPalette.white)
        let pink = VectorVertex.packColor(coat.pink ?? GlobalPalette.tongue)
        let skull = ctx.spec.dimensions.skull
        let headP = CatMath.project22(ctx.headPos)
        let torsoAxis = CatMath.nrm(ctx.chestW - ctx.pelvisW, fallback: V3(0, 1, 0))
        let torsoBack = ctx.backDir
        let torsoSide = simd_cross(torsoBack, torsoAxis)
        let torsoHalf = simd_length(ctx.chestW - ctx.pelvisW) * 0.5
        let torsoR: Float = 17.5
        let bodyFrame = SpeciesVectorOps.EllipsoidFrame(
            center: CatMath.lerpV(ctx.pelvisW, ctx.chestW, 0.55),
            axes: (torsoSide * torsoR, torsoBack * torsoR, torsoAxis * (torsoHalf + torsoR))
        )
        let bellyAmt = (1.0 - CatMath.smoothstep(0.75, 1.15, ctx.pose.rabTip))
            * max(CatMath.smoothstep(0.5, 0.9, ctx.upAmount), CatMath.smoothstep(0.3, 0.6, simd_dot(bodyFrame.q, V3(0, -1, 0.35))))
        if bellyAmt > 0.01 {
            SpeciesVectorOps.emitSphericalCap(bodyFrame, dir: V3(0, -1, 0.35), threshold: CatMath.lerp(1.0, 0.5, bellyAmt), packedColor: light, segs: 24, clipToBody: true, scratch: sc, out: &out)
        }

        struct LegDraw {
            var over: Float
            var top: Float
            var front: Bool
            var knee: V2
            var paw: V2
            var foot: V2
        }
        var ld = (
            LegDraw(over: 0, top: 0, front: true, knee: .zero, paw: .zero, foot: .zero),
            LegDraw(over: 0, top: 0, front: true, knee: .zero, paw: .zero, foot: .zero),
            LegDraw(over: 0, top: 0, front: false, knee: .zero, paw: .zero, foot: .zero),
            LegDraw(over: 0, top: 0, front: false, knee: .zero, paw: .zero, foot: .zero)
        )
        @inline(__always)
        func drawLeg(_ l: LegDraw, weight: Float) {
            guard weight > 0.02 else { return }
            if l.front {
                SpeciesVectorOps.emitCapsule2D(a: l.knee, ra: 5.2 * weight, b: l.paw, rb: 4.8 * weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
            } else {
                SpeciesVectorOps.emitCapsule2D(a: l.knee, ra: 9.5 * weight, b: l.paw, rb: 5.0 * weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
            }
            SpeciesVectorOps.emitCapsule2D(a: l.paw, ra: 4.8 * weight, b: l.foot, rb: 5.0 * weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
        }
        for i in 0..<4 {
            let leg = ctx.legs[i]
            let knee = CatMath.project22(leg.front ? CatMath.lerpV(leg.hip, ctx.chestW, 0.22) : leg.knee)
            let paw = CatMath.project22(leg.paw)
            let foot = CatMath.project22(leg.foot)
            let mask: Float = leg.front ? max(CatMath.smoothstep(12, 24, leg.paw.y - ctx.groundY), 1.0 - CatMath.smoothstep(0.35, 0.55, ctx.upAmount)) : 1.0
            let over = bellyAmt * mask * CatMath.smoothstep(-16, -8, foot.depth - bodyFrame.depth)
            let top = min(over, CatMath.smoothstep(6, 12, foot.depth - headP.depth))
            let item = LegDraw(over: over, top: top, front: leg.front, knee: V2(knee.x, knee.y), paw: V2(paw.x, paw.y), foot: V2(foot.x, foot.y))
            switch i {
            case 0: ld.0 = item
            case 1: ld.1 = item
            case 2: ld.2 = item
            default: ld.3 = item
            }
            drawLeg(item, weight: item.over)
        }

        let headFront = CatMath.smoothstep(-8, 0, headP.depth - bodyFrame.depth)
        if headFront > 0.01 {
            let headFrame = SpeciesVectorOps.EllipsoidFrame(
                center: ctx.headPos,
                axes: (ctx.headAxisX * (skull.x * 1.08), ctx.headAxisY * (skull.y * 1.06), ctx.headAxisZ * (skull.z * 1.05))
            )
            SpeciesVectorOps.emitHeadEllipsoidContour(
                headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                rx: skull.x * headFront, ry: skull.y * headFront, rz: skull.z * headFront,
                packedColor: fur, clipToBody: true, scratch: sc, out: &out
            )
            SpeciesVectorOps.emitCheekContour(
                headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                cheek: cheek, scale: headFront, packedColor: fur, clipToBody: true, scratch: sc, out: &out
            )
            SpeciesVectorOps.emitProfilePatch(headFrame, curve: lightProfile, packedColor: light, clipToBody: true, scratch: sc, out: &out)
        }

        // 长耳粉红内耳（直接复用 solve 阶段缓存耳链，按动态 count 归一化支持 live 7 步 / high 12 步）
        struct EarBuild {
            var depth: Float
            var face: Float
            var leftStart: Int
            var leftCount: Int
            var rightStart: Int
            var rightCount: Int
            var spineStart: Int
            var spineCount: Int
        }
        sc.earLeftPts.removeAll(keepingCapacity: true)
        sc.earRightPts.removeAll(keepingCapacity: true)
        sc.earSpine.removeAll(keepingCapacity: true)

        func buildEar(_ side: Float, _ secsRev: [SpeciesEarSection]) -> EarBuild {
            let cnt = secsRev.count
            guard cnt >= 2 else {
                return EarBuild(depth: -1e9, face: 0, leftStart: 0, leftCount: 0, rightStart: 0, rightCount: 0, spineStart: 0, spineCount: 0)
            }
            let n = cnt - 1
            let denom = max(1.0, Float(n) - 0.6)
            let ls = sc.earLeftPts.count, rs = sc.earRightPts.count, ss = sc.earSpine.count
            var maxFace: Float = 0
            // secsRev 为 tip→root，反向遍历恢复 root→tip
            for idx in 0..<cnt {
                let e = secsRev[n - idx]
                let sa = sin(e.a), ca = cos(e.a), sb = sin(e.b), cb = cos(e.b)
                let wp = ctx.headPt(e.x, e.y, e.z)
                let vx = ctx.headAxisX * cb + ctx.headAxisY * sb
                let vz = ctx.headAxisX * (sb * sa) + ctx.headAxisY * (-cb * sa) + ctx.headAxisZ * ca
                let tilt: Float = 0.5 * side
                let normal = CatMath.nrm(vz * cos(tilt) + vx * sin(tilt))
                let vis = normal.y * CatMath.sinElev + normal.z * CatMath.cosElev
                let pr = CatMath.project22(wp)
                sc.earSpine.append((V2(pr.x, pr.y), e.hw * ctx.spec.headScale, pr.depth))
                if idx > 0 && idx < n {
                    let w = pow(max(0, sin(.pi * CatMath.clamp((Float(idx) - 0.5) / denom, 0, 1))), 0.7) * 0.56 * CatMath.smoothstep(0.02, 0.4, vis)
                    maxFace = max(maxFace, w)
                    let center = wp + vz * (e.th * cos(tilt)) + vx * (e.hw * sin(tilt) * 0.7)
                    let widthDir = vx * cos(tilt) + vz * (-sin(tilt))
                    let pL = CatMath.project22(center + widthDir * (e.hw * w))
                    let pR = CatMath.project22(center - widthDir * (e.hw * w))
                    sc.earLeftPts.append(V2(pL.x, pL.y))
                    sc.earRightPts.append(V2(pR.x, pR.y))
                }
            }
            let spCount = sc.earSpine.count - ss
            let depthIdx = ss + max(0, min(spCount - 1, (spCount * 2) / 3))
            return EarBuild(
                depth: sc.earSpine[depthIdx].2,
                face: maxFace,
                leftStart: ls, leftCount: sc.earLeftPts.count - ls,
                rightStart: rs, rightCount: sc.earRightPts.count - rs,
                spineStart: ss, spineCount: spCount
            )
        }

        let e0 = buildEar(1.0, sc.earLSecs)
        let e1 = buildEar(-1.0, sc.earRSecs)
        let firstEar = e0.depth <= e1.depth ? e0 : e1
        let secondEar = e0.depth <= e1.depth ? e1 : e0

        func emitEar(_ info: EarBuild, isSecond: Bool, otherFace: Float) {
            if isSecond && otherFace >= 0.05 && info.spineCount >= 2 {
                let startI = max(1, (info.spineCount - 1) / 4)
                for i in startI..<(info.spineCount - 1) {
                    let s0 = sc.earSpine[info.spineStart + i]
                    let s1 = sc.earSpine[info.spineStart + i + 1]
                    let r0 = s0.1 * CatMath.smoothstep(-12, -4, s0.2 - headP.depth)
                    let r1 = s1.1 * CatMath.smoothstep(-12, -4, s1.2 - headP.depth)
                    if r0 > 0 && r1 > 0 {
                        SpeciesVectorOps.emitCapsule2D(a: s0.0, ra: r0, b: s1.0, rb: r1, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
                    }
                }
            }
            if info.face >= 0.05 && info.leftCount > 0 && info.rightCount > 0 {
                sc.polyA.removeAll(keepingCapacity: true)
                for i in 0..<info.leftCount { sc.polyA.append(sc.earLeftPts[info.leftStart + i]) }
                for i in stride(from: info.rightCount - 1, through: 0, by: -1) { sc.polyA.append(sc.earRightPts[info.rightStart + i]) }
                SpeciesVectorOps.emitCentroidFan(sc.polyA, packedColor: pink, clipToBody: true, out: &out)
            }
        }
        emitEar(firstEar, isSecond: false, otherFace: 0)
        emitEar(secondEar, isSecond: true, otherFace: firstEar.face)

        drawLeg(ld.0, weight: ld.0.top)
        drawLeg(ld.1, weight: ld.1.top)
        drawLeg(ld.2, weight: ld.2.top)
        drawLeg(ld.3, weight: ld.3.top)

        if let tailTip = ctx.tailPts.last {
            let tp = CatMath.project22(tailTip)
            let vis = CatMath.smoothstep(0, 5, tp.depth + 11.0 - ctx.solver.depthAt(tp.x, tp.y, skipMask: 1 << SkeletonSolver.partTail))
                * CatMath.smoothstep(-17.5, -14.0, tp.depth - CatMath.project22(ctx.pelvisW).depth)
            if vis > 0.02 {
                SpeciesVectorOps.emitDisc24(center: V2(tp.x, tp.y), radius: 5.0 * vis, packedColor: light, clipToBody: true, out: &out)
            }
        }
    }

    static func drawFace(
        pose: CatPose,
        coat: CoatStyle,
        scratch: SpeciesScratch,
        project: (Float, Float) -> SkeletonSolver.FaceDecalPt,
        out: inout [VectorVertex]
    ) {
        let alpha = CatMath.smoothstep(0.05, 0.22, project(0, 0).f)
        guard alpha > 0.01 else { return }
        let n = pose.rabNose
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<16 {
            let a = Float(i) / 16.0 * CatMath.tau
            let sa = sin(a)
            let pt = project(cos(a) * (2.8 + 0.3 * n) * (sa < 0 ? 1.0 + 0.6 * sa : 1.0), 0.6 * n + sa * (sa > 0 ? 1.4 : 2.3))
            if pt.ok { scratch.polyA.append(V2(pt.u, pt.v)) }
        }
        guard scratch.polyA.count >= 3 else { return }
        let c = coat.nose ?? GlobalPalette.tongue
        SpeciesVectorOps.emitCentroidFan(scratch.polyA, packedColor: VectorVertex.packColor(V4(c.x, c.y, c.z, c.w * alpha)), clipToBody: false, out: &out)
    }

    // MARK: - 16 项专属动作覆盖（兔子跳、Binky 欢乐跳、后腿跺脚）

    private static let walkStride: Float = CatClips.walkStride
    private static let hopTiming: [(id: String, offset: Float, duty: Float)] = [
        ("BL", 0.0, 0.44), ("BR", 0.02, 0.44), ("FL", 0.52, 0.40), ("FR", 0.60, 0.40)
    ]

    private static func hopCycle(_ t: Float, duty: Float, lift: Float) -> (z: Float, y: Float, curl: Float) {
        let ph = t - floor(t)
        let half = walkStride * duty * 0.5
        if ph < duty { return (half - walkStride * ph, 0, 0) }
        let d = 1.0 - duty
        let u = (ph - duty) / d
        let slope = -walkStride * d
        let u2 = u * u, u3 = u2 * u
        let z = (2 * u3 - 3 * u2 + 1) * (-half) + (u3 - 2 * u2 + u) * slope + (3 * u2 - 2 * u3) * half + (u3 - u2) * slope
        return (z, lift * pow(max(0, sin(.pi * pow(u, 0.85))), 1.25), pow(max(0, sin(.pi * pow(u, 0.7))), 2))
    }

    private static func plateau(_ q: Float, _ a: Float, _ b: Float, _ f: Float) -> Float {
        CatMath.smoothstep(a, a + f, q) * (1.0 - CatMath.smoothstep(b - f, b, q))
    }

    private static func bump(_ q: Float, _ c: Float, _ h: Float) -> Float {
        let g = abs(q - c) / h
        return g >= 1.0 ? 0.0 : (1.0 + cos(g * .pi)) * 0.5
    }

    private static func earsAdd(_ p: inout CatPose, _ pitch: Float, _ splay: Float = 0) {
        p.earL.pitch += pitch; p.earR.pitch += pitch
        p.earL.splay += splay; p.earR.splay += splay
    }

    private static func sniff(_ p: inout CatPose, _ t: Float, _ freq: Float) {
        p.tail.wave = 0; p.tail.phase = CatMath.tau * freq * t
    }

    private static func bunnySit(_ p: inout CatPose) {
        p.pelvis.y += 1; p.chest.y += 1; p.head.y += 1; p.head.roll -= 0.06
    }

    private static func bunnySleep(_ p: inout CatPose) {
        p.pelvis = .init(x: 1, y: 20, z: -11, roll: p.pelvis.roll)
        p.chest = .init(x: 0, y: 14.5, z: 7, roll: p.chest.roll)
        p.head = .init(x: 1, y: 26, z: 17, yaw: 14 * CatMath.deg, pitch: 7 * CatMath.deg, roll: 4 * CatMath.deg)
        p.legFL = .init(x: 7, y: 0, z: 14, curl: 0.4)
        p.legFR = .init(x: -6, y: 0, z: 15, curl: 0.4)
        p.legBL = .init(x: 11, y: 0, z: -1, curl: 0)
        p.legBR = .init(x: -11, y: 0, z: -1, curl: 0)
        p.earL = .init(pitch: 1.42, splay: -0.1)
        p.earR = .init(pitch: 1.42, splay: -0.1)
        p.tail.wave = 0.45; p.tail.phase = 0
    }

    private static func thumpCurve(_ s: Float) -> (Float, Float) {
        var lift: Float = 0, shake: Float = 0
        let k = Int(((s - 0.12) / 0.36).rounded())
        for o in max(0, k - 1)...(k + 1) {
            if o % 3 == 2 { continue }
            let d = s - 0.12 - 0.36 * Float(o)
            if d > -0.12 && d < 0 {
                lift += d < -0.05 ? CatMath.smoothstep(-0.12, -0.05, d) : (1.0 - pow((d + 0.05) / 0.05, 2))
            }
            if d >= 0 && d < 0.24 {
                shake += CatMath.smoothstep(0, 0.03, d) * pow(1.0 - d / 0.24, 2) * cos(d * 26.0)
            }
        }
        return (lift, shake)
    }

    static func applyThumpOverlay(to p: inout CatPose, amount: Float, loud: Float, timeSec: Float) {
        let a = CatMath.clamp(amount, 0, 1)
        let k = CatMath.smoothstep(0, 0.1, a) * (0.6 + 0.4 * loud)
        let (lift, shake) = thumpCurve(timeSec)
        p.pelvis.y += (-2.5 * a + 7.0 * lift - 3.5 * shake) * k
        p.pelvis.roll += 0.14 * lift * k
        p.chest.y += (2.5 * a - 1.6 * shake) * k
        p.head.y += (3.5 * a - 2.4 * shake) * k
        p.head.pitch -= 5 * CatMath.deg * a * k
        p.legBL.y += 22.0 * lift * k
        p.legBL.z -= 5.0 * lift * k
        p.legBL.x += 3.0 * lift * k
        p.earL.pitch = CatMath.lerp(p.earL.pitch, 0.02 + 0.16 * shake * loud, a)
        p.earR.pitch = CatMath.lerp(p.earR.pitch, 0.02 + 0.16 * shake * loud, a)
        p.earL.splay = CatMath.lerp(p.earL.splay, -0.06 + 0.05 * shake, a)
        p.earR.splay = CatMath.lerp(p.earR.splay, -0.06 + 0.05 * shake, a)
        p.tail.wave = CatMath.lerp(p.tail.wave, 0.35 * shake * loud, a)
        p.eyes.open = max(p.eyes.open, CatMath.lerp(p.eyes.open, 1.12, a))
        p.fx.meow = max(p.fx.meow, a)
        p.fx.loud = loud
        p.fx.boil = Float(Int(floor(timeSec * 7.0)) % 3)
    }

    static func applyStretch(_ p: inout CatPose, t: Float, liftY: Float) {
        p.pelvis.y -= 3.0 - 2.4 * CatMath.clamp(liftY / 32.0, 0, 1)
        earsAdd(&p, 1.05 - 0.4 * CatMath.clamp(liftY / 34.0, 0, 1) + 0.05 * sin(CatMath.tau * t))
        p.tail.wave = 0.15
        p.tail.phase = CatMath.tau * 10 * t
    }

    private static let sleepDeltaTarget: CatPose = {
        var t = cachedSleep0; bunnySleep(&t); return t
    }()

    private static let sitDeltaTarget: CatPose = {
        var t = cachedSit0; bunnySit(&t); return t
    }()

    private static func addWeightedDelta(_ p: inout CatPose, target: CatPose, ref: CatPose, weight w: Float) {
        guard w > 0.0001 else { return }
        p.pelvis.x += (target.pelvis.x - ref.pelvis.x) * w; p.pelvis.y += (target.pelvis.y - ref.pelvis.y) * w; p.pelvis.z += (target.pelvis.z - ref.pelvis.z) * w
        p.chest.x += (target.chest.x - ref.chest.x) * w; p.chest.y += (target.chest.y - ref.chest.y) * w; p.chest.z += (target.chest.z - ref.chest.z) * w
        p.head.x += (target.head.x - ref.head.x) * w; p.head.y += (target.head.y - ref.head.y) * w; p.head.z += (target.head.z - ref.head.z) * w
        p.head.yaw += (target.head.yaw - ref.head.yaw) * w; p.head.pitch += (target.head.pitch - ref.head.pitch) * w; p.head.roll += (target.head.roll - ref.head.roll) * w
        p.earL.pitch += (target.earL.pitch - ref.earL.pitch) * w; p.earL.splay += (target.earL.splay - ref.earL.splay) * w
        p.earR.pitch += (target.earR.pitch - ref.earR.pitch) * w; p.earR.splay += (target.earR.splay - ref.earR.splay) * w
        p.legFL.x += (target.legFL.x - ref.legFL.x) * w; p.legFL.z += (target.legFL.z - ref.legFL.z) * w; p.legFL.curl += (target.legFL.curl - ref.legFL.curl) * w
        p.legFR.x += (target.legFR.x - ref.legFR.x) * w; p.legFR.z += (target.legFR.z - ref.legFR.z) * w; p.legFR.curl += (target.legFR.curl - ref.legFR.curl) * w
        p.legBL.x += (target.legBL.x - ref.legBL.x) * w; p.legBL.z += (target.legBL.z - ref.legBL.z) * w; p.legBL.curl += (target.legBL.curl - ref.legBL.curl) * w
        p.legBR.x += (target.legBR.x - ref.legBR.x) * w; p.legBR.z += (target.legBR.z - ref.legBR.z) * w; p.legBR.curl += (target.legBR.curl - ref.legBR.curl) * w
    }

    static func sample(_ id: ClipId, t: Float, base: CatPose, liftY: Float) -> CatPose {
        var p = base
        switch id {
        case .idle:
            sniff(&p, t, 14)
            let tw = plateau(t, 0.66, 0.92, 0.06)
            p.earR.splay += 0.3 * tw; p.earR.pitch += 0.2 * tw
            earsAdd(&p, 0.04 * (1.0 - cos(CatMath.tau * t)))
        case .walk:
            sniff(&p, t, 2)
            for item in hopTiming {
                let h = hopCycle(t - item.offset, duty: item.duty, lift: item.id.hasPrefix("F") ? 9 : 10)
                let x: Float = item.id.hasSuffix("L") ? 8.6 : -8.6
                let z: Float = (item.id.hasPrefix("F") ? 17 : -17) + h.z
                switch item.id {
                case "FL": p.legFL = .init(x: x, y: h.y, z: z, curl: 0.6 * h.curl)
                case "FR": p.legFR = .init(x: x, y: h.y, z: z, curl: 0.6 * h.curl)
                case "BL": p.legBL = .init(x: x, y: h.y, z: z, curl: 0.6 * h.curl)
                default:   p.legBR = .init(x: x, y: h.y, z: z, curl: 0.6 * h.curl)
                }
            }
            let c = cos(CatMath.tau * (t - 0.46))
            p.pelvis = .init(x: 0, y: 27.5 + 5.5 * cos(CatMath.tau * (t - 0.72)), z: -15.5 - 3 * c, roll: 0)
            p.chest = .init(x: 0, y: 28.5 + 5.0 * cos(CatMath.tau * (t - 0.28)), z: 13.5 + 3 * c, roll: 0)
            p.head = .init(x: 0, y: 53 + 5.5 * cos(CatMath.tau * (t - 0.33)), z: 24 + 3 * c, yaw: 0, pitch: 3 * CatMath.deg - 7 * CatMath.deg * cos(CatMath.tau * (t - 0.24)), roll: 0)
            earsAdd(&p, 0.3 + 0.26 * cos(CatMath.tau * (t - 0.4)) - p.earL.pitch)
            p.earL.splay = -0.16; p.earR.splay = -0.16
            p.tail.wave = 0.15 + 0.4 * cos(CatMath.tau * (t - 0.52))
            p.shadow.scale = 1.0 - 0.05 * (0.5 + 0.5 * c)
        case .run:
            sniff(&p, t, 2)
            let c = cos(CatMath.tau * (t - 0.36))
            let b = 0.5 + 0.5 * cos(CatMath.tau * (2 * t - 0.74))
            p.pelvis.y = 25 + 5 * b + 6 * cos(CatMath.tau * (t - 0.74))
            p.chest.y = 26 + 5 * b + 6 * cos(CatMath.tau * (t - 0.22))
            p.pelvis.z = -16 - 5 * c; p.chest.z = 14 + 6 * c
            p.head.y = 47 + 5 * b + 6 * cos(CatMath.tau * (t - 0.27))
            p.head.z = 27 + 5 * c
            p.head.pitch = 5 * CatMath.deg - 9 * CatMath.deg * cos(CatMath.tau * (t - 0.2))
            p.earL.pitch = 0.95 + 0.25 * cos(CatMath.tau * (t - 0.36))
            p.earR.pitch = p.earL.pitch
            p.earL.splay = 0.02; p.earR.splay = 0.02
            p.tail.wave = 0.25 + 0.35 * cos(CatMath.tau * (t - 0.5))
        case .sit:
            sniff(&p, t, 14)
            bunnySit(&p)
            let l = plateau(t, 0.14, 0.36, 0.05)
            let r = plateau(t, 0.58, 0.86, 0.05)
            p.earL.splay += 0.45 * l; p.earL.pitch += 0.25 * l
            p.earR.splay += 0.45 * r; p.earR.pitch += 0.3 * r
            p.head.yaw += 5 * CatMath.deg * (l - r)
        case .loading:
            sniff(&p, t, 12)
            bunnySit(&p)
            let l = 2 * t
            let r = 2 * t + 0.5
            p.earL.pitch += 0.38 - 0.38 * cos(CatMath.tau * l)
            p.earL.splay += 0.1 - 0.1 * cos(CatMath.tau * (l - 0.08))
            p.earR.pitch += 0.38 - 0.38 * cos(CatMath.tau * r)
            p.earR.splay += 0.1 - 0.1 * cos(CatMath.tau * (r - 0.08))
            p.tail.wave = 0
        case .sleep:
            let b = 0.5 - 0.5 * cos(CatMath.tau * t)
            let tw = bump(t, 0.72, 0.03) + 0.6 * bump(t, 0.79, 0.03)
            bunnySleep(&p)
            p.pelvis.y += 2 * b; p.chest.y += 2 * b
            p.head.y += 1.6 * (0.5 - 0.5 * cos(CatMath.tau * (t - 0.08)))
            p.earL.pitch -= 0.25 * tw
        case .lieDown:
            addWeightedDelta(&p, target: sitDeltaTarget, ref: cachedSit0, weight: CatMath.smoothstep(0.05, 0.24, t) * (1.0 - CatMath.smoothstep(0.36, 0.56, t)))
            addWeightedDelta(&p, target: sleepDeltaTarget, ref: cachedSleep0, weight: CatMath.smoothstep(0.5, 0.88, t))
            p.tail.phase = CatMath.tau * 6 * min(1.0, t / 0.8)
            p.tail.wave = 0.45 * CatMath.smoothstep(0.5, 0.88, t)
        case .wake:
            let w = 1.0 - CatMath.smoothstep(0.04, 0.3, t)
            addWeightedDelta(&p, target: sleepDeltaTarget, ref: cachedSleep0, weight: w)
            p.tail.phase = CatMath.tau * 9 * t
            p.tail.wave = 0.45 * w + 0.3 * plateau(t, 0.4, 0.68, 0.1)
            earsAdd(&p, 0.6 * plateau(t, 0.4, 0.68, 0.1))
        case .pawLeft, .pawRight, .pawBoth:
            p.tail.wave = 0; p.tail.phase = CatMath.tau * 2 * t
            let e = 0.35 * bump(t, 0.3, 0.14) - 0.3 * bump(t, 0.47, 0.1)
            earsAdd(&p, e)
            p.tail.wave = 0.9 * e
        case .purr360:
            let idle0 = cachedIdle0
            var crouch = idle0; crouch.pelvis.y = 19; crouch.chest.y = 20; crouch.head.y = 41; crouch.head.pitch = 5 * CatMath.deg
            var air = idle0
            air.pelvis.y = 31; air.pelvis.z = -19; air.chest.y = 33; air.chest.z = 17
            air.head.y = 58; air.head.z = 26; air.head.pitch = -10 * CatMath.deg
            air.legFL.y = 7; air.legFL.z = 24; air.legFL.curl = 0.5
            air.legFR.y = 7; air.legFR.z = 24; air.legFR.curl = 0.5
            air.legBL.y = 3; air.legBL.z = -27
            air.legBR.y = 3; air.legBR.z = -27
            var land = cachedSit0; bunnySit(&land)
            land.head.x = 0; land.head.yaw = 0.1; land.head.roll = 0
            land.legBL.x = 11; land.legBL.z = -10; land.legBR.x = -11; land.legBR.z = -10
            land.legFL.x = 8.6; land.legFL.z = 17; land.legFR.x = -8.6; land.legFR.z = 17
            land.pelvis.y = 17; land.pelvis.z = -11
            if t < 0.09 { p = CatPose.lerp(idle0, crouch, t / 0.09) }
            else if t < 0.20 { p = CatPose.lerp(crouch, air, (t - 0.09) / 0.11) }
            else if t < 0.36 { p = CatPose.lerp(air, crouch, (t - 0.20) / 0.16) }
            else if t < 0.42 { p = crouch }
            else if t < 0.53 { p = CatPose.lerp(crouch, air, (t - 0.42) / 0.11) }
            else if t < 0.69 { p = CatPose.lerp(air, crouch, (t - 0.53) / 0.16) }
            else if t < 0.77 { p = CatPose.lerp(crouch, land, (t - 0.69) / 0.08) }
            else if t < 0.88 { p = land }
            else { p = CatPose.lerp(land, idle0, (t - 0.88) / 0.12) }

            var jump: Float = 0, yaw: Float = 0, twist: Float = 0
            for k in 0..<2 {
                let start: Float = k == 0 ? 0.12 : 0.45
                let u = CatMath.clamp((t - start) / 0.23, 0, 1)
                jump += 4 * u * (1 - u)
                yaw += .pi * CatMath.smoothstep(0, 1, u)
                if u > 0 && u < 1 {
                    twist += (start < 0.3 ? 1.0 : -1.0) * sin(CatMath.tau * u) * sin(.pi * u)
                }
            }
            p.root.yaw = yaw; p.root.y = 27.0 * jump
            p.shadow.scale = 1.0 - 0.3 * jump; p.shadow.alpha = 1.0 - 0.45 * jump
            p.pelvis.roll = 0.5 * twist; p.chest.roll = -0.3 * twist; p.root.roll = 0.26 * twist
            p.head.roll += 0.35 * twist; p.legBL.x += 7 * twist; p.legBR.x += 7 * twist
            func earAmt(_ x: Float) -> Float {
                var e: Float = 0
                for k in 0..<2 {
                    let start: Float = k == 0 ? 0.12 : 0.45
                    e += 0.55 * bump(x, start + 0.05, 0.07) - 0.35 * bump(x, start + 0.18, 0.07) + 0.45 * bump(x, start + 0.27, 0.05)
                }
                return e
            }
            earsAdd(&p, earAmt(t) + 0.12 * plateau(t, 0.74, 0.95, 0.06), 0.25 * jump)
            p.tail.wave = 1.2 * earAmt(t - 0.02) * plateau(t, 0.02, 0.98, 0.04)
            p.tail.phase = CatMath.tau * 8 * t
            p.eyes.happy = base.eyes.happy
            p.fx = base.fx
        case .spinFall:
            let f = CatMath.smoothstep(0.5, 0.57, t) * (1.0 - CatMath.smoothstep(0.86, 0.91, t))
            let sp = plateau(t, 0.07, 0.46, 0.08)
            let sh = 0.3 * sin(CatMath.tau * (t - 0.64) / 0.115) * plateau(t, 0.62, 0.86, 0.05)
            p.root.pivotY = 20.0 * CatMath.smoothstep(0, 0.05, t) * (1.0 - CatMath.smoothstep(0.95, 1, t))
            p.root.y *= (1.0 - f)
            func tuck(_ l: inout CatPose.LegTarget) {
                if l.y < 0 { l.y *= 0.6 }
                l.x *= (1.0 - 0.3 * f); l.z *= (1.0 - 0.15 * f)
            }
            tuck(&p.legFL); tuck(&p.legFR); tuck(&p.legBL); tuck(&p.legBR)
            earsAdd(&p, 0.35 * sp + 0.5 * f + sh, sp + 0.25 * f)
            p.tail.wave = 0.2 * sp + sh; p.tail.phase = 0; p.tail.ground = 1
        case .roll:
            p = cachedRoll0
            p.root.pivotY = 21; p.root.pitch = CatMath.tau * t; p.root.y = 0
            p.pelvis.y = 23.5; p.pelvis.z = -4
            p.chest.y = 25.5; p.chest.z = 3
            p.head.y = 24; p.head.z = 5; p.head.pitch = 22 * CatMath.deg
            p.earL = .init(pitch: 1.95, splay: -0.05)
            p.earR = .init(pitch: 1.95, splay: -0.05)
            p.shadow.scale = 1.0
            p.tail.wave = 1.3; p.tail.phase = 0; p.tail.ground = 0
            p.legFL = .init(x: 7, y: 9, z: 10, curl: 1)
            p.legFR = .init(x: -7, y: 9, z: 10, curl: 1)
            p.legBL = .init(x: 9, y: 8, z: 0, curl: 1)
            p.legBR = .init(x: -9, y: 8, z: 0, curl: 1)
        case .meow:
            p = cachedIdle0
            applyThumpOverlay(to: &p, amount: CatClips.meowAmount(t), loud: 1.0, timeSec: t * 1.1)
            p.tail.phase = CatMath.tau * 3 * t
        case .drag:
            applyStretch(&p, t: t, liftY: liftY)
        case .stretch:
            let w = CatMath.smoothstep(0.0, 0.22, t) * (1.0 - CatMath.smoothstep(0.80, 1.0, t))
            earsAdd(&p, 0.55 * w)
            p.tail.wave = 0.12 * w
            p.tail.phase = CatMath.tau * 5 * t
        case .play:
            let wag = sin(CatMath.tau * 2 * t)
            earsAdd(&p, abs(p.root.roll) > 1.2 ? 0.55 : (0.18 + 0.12 * wag))
            p.tail.wave = 0.22 * wag
            p.tail.phase = CatMath.tau * 6 * t
        }
        return p
    }
}
