import Foundation
import simd

/// 仓鼠物种几何、平面着色、五官与 11 项专属动作覆盖（复用 SpeciesScratch 零热路径堆分配）
enum SpeciesHamster {
    static let skullDim = V3(24.5, 20.5, 21.0)
    static let bodyR: Float = 18.0
    static let earX: Float = 19.0
    static let earY: Float = 16.0
    static let earR: Float = 7.2
    static let by: Float = 10.5
    static let bz: Float = 0.55
    static let hy: Float = 0.62
    static let hz: Float = 0.6
    static let hz0: Float = 4.0
    static let tl: Float = -40.0

    private static let cachedIdle0 = CatClips.idle(0)
    private static let cachedSit0 = CatClips.sit(0)
    private static let cachedSleep0 = CatClips.sleep(0)
    private static let cachedRoll0 = CatClips.roll(0)

    private static let creamProfile: [V3] = SpeciesVectorOps.buildFaceProfile(
        planes: [
            (CatMath.nrm(V3(0.62, -0.5, 0.62)), 0.79),
            (CatMath.nrm(V3(-0.62, -0.5, 0.62)), 0.79),
            (CatMath.nrm(V3(0, -0.6, 1.0)), 0.82),
        ],
        axis: V3(0, -0.62, 1.0),
        smoothPasses: 5
    )

    static func cheek(_ pose: CatPose) -> LocalEllipsoid {
        let c = pose.hamCheek
        return LocalEllipsoid(
            x: 15.0 + 2.5 * c,
            y: -8.5,
            z: 6.0,
            r: V3(12.0 + 3.4 * c, 10.0 + 2.6 * c, 11.0 + 2.0 * c)
        )
    }

    static func adaptPose(_ input: CatPose) -> CatPose {
        var p = input
        let dx = p.head.x - p.chest.x
        let dy = p.head.y - p.chest.y
        let dz = p.head.z - p.chest.z
        let s = p.chest.y - p.pelvis.y
        p.pelvis.y = by + 1.0 + 0.36 * p.pelvis.y
        p.chest.y = p.pelvis.y - 1.0 + 0.62 * s
        p.pelvis.z *= bz
        p.chest.z *= bz
        p.head.x = p.chest.x + 0.75 * dx
        p.head.y = p.chest.y + hy * dy
        p.head.z = p.chest.z + hz * dz + hz0
        let lift = CatMath.smoothstep(0, 34, min(p.legFL.y, p.legFR.y)) * CatMath.smoothstep(28, 38, min(p.legFL.z, p.legFR.z))
        p.chest.y += 11.0 * lift
        p.chest.z += 4.0 * lift
        p.head.y += 11.0 * lift
        p.head.z += 3.0 * lift
        if p.legBL.y > 0 { p.legBL.y *= 0.5 }
        if p.legBR.y > 0 { p.legBR.y *= 0.5 }
        let o = p.eyes.open
        p.eyes.open = o < 0.42 ? 0.1 * o : CatMath.lerp(0.042, max(o, 0.6), CatMath.smoothstep(0.42, 0.5, o))
        p.hamCheek = CatMath.clamp(max(p.tail.wave, p.spinner.alpha * (0.72 + 0.28 * sin(p.spinner.phase))), 0, 1)
        p.hamNose = sin(p.tail.phase)
        p.tail.lift = CatMath.lerp(180, CatMath.lerp(tl, 35, CatMath.smoothstep(4, 16, s)), CatMath.clamp(p.tail.ground, 0, 1)) * CatMath.deg
        p.tail.curlUp = 0.6
        p.tail.side = 0.4 * CatMath.clamp(p.tail.side, -0.6, 0.6)
        p.tail.curlSide = 0
        p.tail.wave = 0
        p.tail.phase = 0
        return p
    }

    static func emitSkullGroups(
        _ pose: CatPose,
        beginGroup: () -> Void,
        addEllipsoid: (LocalEllipsoid) -> Void,
        endGroup: () -> Void
    ) {
        let c = cheek(pose)
        beginGroup()
        addEllipsoid(c)
        addEllipsoid(LocalEllipsoid(x: -c.x, y: c.y, z: c.z, r: c.r))
        endGroup()
    }

    private static func earCenter(_ side: Float, _ ear: CatPose.EarState) -> SpeciesEarSection {
        let a = -CatMath.clamp(ear.pitch, -0.5, 1.7) * 0.8
        let b = -0.52 - 0.5 * CatMath.clamp(ear.splay, -0.6, 1.0)
        let ex = earX - 4.0, ey = earY - 5.0, ez: Float = -2.0
        let sx = earR * 0.95 * cos(a)
        let sy = earR * 0.95 * sin(a)
        return SpeciesEarSection(
            x: side * (ex - sx * sin(b)),
            y: ey + sx * cos(b),
            z: ez + sy,
            hw: earR, hh: earR, th: earR,
            a: a, b: side * b
        )
    }

    static func earsInto(_ side: Float, _ ear: CatPose.EarState, out: inout [SpeciesEarSection]) {
        out.removeAll(keepingCapacity: true)
        let v = earCenter(side, ear)
        for i in 0..<3 {
            let k = 1.0 - Float(i) * 0.18
            out.append(SpeciesEarSection(
                x: v.x * k + side * (earX - 6.0) * (1.0 - k),
                y: v.y * k + (earY - 7.0) * (1.0 - k),
                z: v.z * k - 2.0 * (1.0 - k),
                hw: v.hw, hh: v.hh, th: v.th, a: v.a, b: v.b
            ))
        }
    }

    static func paint(_ ctx: SpeciesPaintContext, out: inout [VectorVertex]) {
        let sc = ctx.scratch
        let coat = ctx.coat
        let fur = VectorVertex.packColor(coat.fur)
        let cream = VectorVertex.packColor(coat.cream ?? GlobalPalette.white)
        let pink = VectorVertex.packColor(coat.pink ?? GlobalPalette.tongue)
        let skull = ctx.spec.dimensions.skull
        let headP = CatMath.project22(ctx.headPos)
        let torsoAxis = CatMath.nrm(ctx.chestW - ctx.pelvisW, fallback: V3(0, 1, 0))
        let torsoBack = ctx.backDir
        let torsoSide = simd_cross(torsoBack, torsoAxis)
        let torsoHalf = simd_length(ctx.chestW - ctx.pelvisW) * 0.5
        let torsoR = bodyR + 1.5
        let bodyFrame = SpeciesVectorOps.EllipsoidFrame(
            center: CatMath.lerpV(ctx.pelvisW, ctx.chestW, 0.5),
            axes: (torsoSide * torsoR, torsoBack * torsoR, torsoAxis * (torsoHalf + torsoR))
        )
        let headFrame = SpeciesVectorOps.EllipsoidFrame(
            center: ctx.headPos,
            axes: (ctx.headAxisX * (skull.x * 1.14), ctx.headAxisY * (skull.y * 1.06), ctx.headAxisZ * (skull.z * 1.05))
        )

        struct PawItem {
            var depth: Float
            var overBody: Float
            var overHead: Float
            var front: Bool
            var kneePt: V2
            var pawPt: V2
            var footPt: V2
            var footFrame: SpeciesVectorOps.EllipsoidFrame
        }
        var paws = (
            PawItem(depth: 0, overBody: 0, overHead: 0, front: true, kneePt: .zero, pawPt: .zero, footPt: .zero, footFrame: bodyFrame),
            PawItem(depth: 0, overBody: 0, overHead: 0, front: true, kneePt: .zero, pawPt: .zero, footPt: .zero, footFrame: bodyFrame),
            PawItem(depth: 0, overBody: 0, overHead: 0, front: false, kneePt: .zero, pawPt: .zero, footPt: .zero, footFrame: bodyFrame),
            PawItem(depth: 0, overBody: 0, overHead: 0, front: false, kneePt: .zero, pawPt: .zero, footPt: .zero, footFrame: bodyFrame)
        )
        var order = (0, 1, 2, 3)
        @inline(__always)
        func pawAt(_ i: Int) -> PawItem {
            switch i {
            case 0: return paws.0
            case 1: return paws.1
            case 2: return paws.2
            default: return paws.3
            }
        }
        @inline(__always)
        func setPaw(_ i: Int, _ val: PawItem) {
            switch i {
            case 0: paws.0 = val
            case 1: paws.1 = val
            case 2: paws.2 = val
            default: paws.3 = val
            }
        }
        for i in 0..<4 {
            let leg = ctx.legs[i]
            let knee = CatMath.project22(leg.front ? CatMath.lerpV(leg.hip, ctx.chestW, 0.22) : leg.knee)
            let paw = CatMath.project22(leg.paw)
            let foot = CatMath.project22(leg.foot)
            let side = CatMath.nrm(simd_cross(V3(0, 1, 0), leg.dir), fallback: V3(1, 0, 0))
            let ff = SpeciesVectorOps.EllipsoidFrame(
                center: leg.foot,
                axes: (side * 5.4, simd_cross(leg.dir, side) * 4.8, leg.dir * 7.2)
            )
            let liftMask: Float = leg.front ? CatMath.smoothstep(12, 26, leg.paw.y - ctx.groundY) : 1.0
            let overBody = CatMath.smoothstep(-7, -1, ff.depth - bodyFrame.depth)
            let overHead = min(overBody, CatMath.smoothstep(3, 9, ff.depth - headP.depth))
            setPaw(i, PawItem(
                depth: ff.depth,
                overBody: overBody * liftMask,
                overHead: overHead * liftMask,
                front: leg.front,
                kneePt: V2(knee.x, knee.y),
                pawPt: V2(paw.x, paw.y),
                footPt: V2(foot.x, foot.y),
                footFrame: ff
            ))
        }
        // 4 元素无分配插入排序（元组指针原地交换）
        withUnsafeMutablePointer(to: &order) { ptr in
            let raw = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: Int.self)
            for i in 1..<4 {
                var j = i
                while j > 0 && pawAt(raw[j]).depth < pawAt(raw[j - 1]).depth {
                    let tmp = raw[j]
                    raw[j] = raw[j - 1]
                    raw[j - 1] = tmp
                    j -= 1
                }
            }
        }
        @inline(__always)
        func orderAt(_ slot: Int) -> Int {
            switch slot {
            case 0: return order.0
            case 1: return order.1
            case 2: return order.2
            default: return order.3
            }
        }

        func drawPaw(_ p: PawItem, weight: Float) {
            guard weight > 0.02 else { return }
            if p.front {
                SpeciesVectorOps.emitCapsule2D(a: p.kneePt, ra: 5.0 * weight, b: p.pawPt, rb: 4.6 * weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
            } else {
                SpeciesVectorOps.emitCapsule2D(a: p.kneePt, ra: 8.2 * weight, b: p.pawPt, rb: 5.0 * weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
            }
            sc.polyA.removeAll(keepingCapacity: true)
            for i in 0..<20 {
                let r = p.footFrame.rim(Float(i) / 20.0 * CatMath.tau)
                sc.polyA.append(p.footPt + (r - p.footPt) * weight)
            }
            SpeciesVectorOps.emitCentroidFan(sc.polyA, packedColor: pink, clipToBody: true, out: &out)
        }

        let cheekL = cheek(ctx.pose)
        func drawHead(_ weight: Float) {
            guard weight > 0.02 else { return }
            SpeciesVectorOps.emitHeadEllipsoidContour(
                headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                rx: skull.x * weight, ry: skull.y * weight, rz: skull.z * weight,
                packedColor: fur, clipToBody: true, scratch: sc, out: &out
            )
            SpeciesVectorOps.emitCheekContour(
                headPos: ctx.headPos, headAxisX: ctx.headAxisX, headAxisY: ctx.headAxisY, headAxisZ: ctx.headAxisZ,
                cheek: cheekL, scale: weight, packedColor: fur, clipToBody: true, scratch: sc, out: &out
            )
            SpeciesVectorOps.emitProfilePatch(headFrame, curve: creamProfile, packedColor: cream, clipToBody: true, scratch: sc, out: &out)
        }

        let headFront = CatMath.smoothstep(-8, 0, headP.depth - bodyFrame.depth)
        for slot in 0..<4 {
            let p = pawAt(orderAt(slot))
            if p.overBody < 1.0 { drawPaw(p, weight: 1.0) }
        }
        if headFront < 1.0 { drawHead(1.0) }
        SpeciesVectorOps.emitEllipsoidFrameFill(bodyFrame, segs: 28, packedColor: fur, clipToBody: true, scratch: sc, out: &out)
        SpeciesVectorOps.emitSphericalCap(
            bodyFrame,
            dir: V3(0, -1, CatMath.lerp(0.35, 0.1, ctx.upAmount)),
            threshold: CatMath.lerp(0.56, 0.42, ctx.upAmount),
            packedColor: cream, segs: 24, clipToBody: true, scratch: sc, out: &out
        )
        for slot in 0..<4 {
            let p = pawAt(orderAt(slot))
            if p.overHead < 1.0 { drawPaw(p, weight: p.overBody) }
        }
        drawHead(headFront)

        // 圆耳内粉（直接复用 solve 阶段已算的 earLSecs/earRSecs 首节）
        for sideIdx in 0..<2 {
            let side: Float = sideIdx == 0 ? 1.0 : -1.0
            let firstSec = sideIdx == 0 ? sc.earLSecs.first : sc.earRSecs.first
            guard let e = firstSec else { continue }
            let ca = cos(e.a), sa = sin(e.a), cb = cos(e.b), sb = sin(e.b)
            @inline(__always)
            func rot(_ x: Float, _ y: Float, _ z: Float) -> V3 {
                let d = y * ca - z * sa
                let q = y * sa + z * ca
                let ix = x * cb - d * sb
                let f = x * sb + d * cb
                return ctx.headAxisX * ix + ctx.headAxisY * f + ctx.headAxisZ * q
            }
            let ef = SpeciesVectorOps.EllipsoidFrame(
                center: ctx.headPt(e.x, e.y, e.z),
                axes: (rot(e.hw, 0, 0), rot(0, e.hw, 0), rot(0, 0, e.hw))
            )
            let tipP = CatMath.project22(ctx.headPt(e.x, e.y, e.z))
            let occ = ctx.solver.depthAt(tipP.x, tipP.y, skipMask: (1 << SkeletonSolver.partEarL) | (1 << SkeletonSolver.partEarR) | (1 << SkeletonSolver.partSkull))
            let a = CatMath.smoothstep(2, 7, tipP.depth + e.hw - occ) * CatMath.smoothstep(-16, -9, ef.depth - headP.depth)
            if a > 0.02 {
                SpeciesVectorOps.emitSphericalCap(ef, dir: V3(side * 0.6, 0.05, 1.0), threshold: CatMath.lerp(1.0, 0.72, a), packedColor: pink, segs: 16, clipToBody: true, scratch: sc, out: &out)
            }
        }
        for slot in 0..<4 {
            let p = pawAt(orderAt(slot))
            drawPaw(p, weight: pow(p.overHead, 4))
        }
        for slot in 0..<4 {
            let p = pawAt(orderAt(slot))
            drawPaw(p, weight: p.overHead)
        }
    }

    /// 仓鼠五官：张嘴腔 + 双白门牙 + 抽动粉鼻
    static func drawFace(
        pose: CatPose,
        coat: CoatStyle,
        scratch: SpeciesScratch,
        project: (Float, Float) -> SkeletonSolver.FaceDecalPt,
        out: inout [VectorVertex]
    ) {
        let open = CatMath.clamp(pose.mouth.open, 0, 1.15)
        let alpha = CatMath.smoothstep(0.05, 0.22, project(0, 0).f)
        guard alpha > 0.01 else { return }

        if open > 0.03 {
            let w = CatMath.lerp(2.0, 6.0, sqrt(min(1.0, open)))
            let h = 10.5 * open
            let y0: Float = -3.2
            scratch.polyA.removeAll(keepingCapacity: true)
            for i in 0..<24 {
                let a = Float(i) / 24.0 * CatMath.tau
                let sa = sin(a)
                let pt = project(cos(a) * w * (sa > 0 ? 1.0 : 1.0 - 0.12 * sa * sa), y0 + sa * (sa > 0 ? 1.6 : h))
                if pt.ok { scratch.polyA.append(V2(pt.u, pt.v)) }
            }
            if scratch.polyA.count >= 3 {
                let mc = VectorVertex.packColor(V4(coat.mouth.x, coat.mouth.y, coat.mouth.z, coat.mouth.w * alpha))
                SpeciesVectorOps.emitCentroidFan(scratch.polyA, packedColor: mc, clipToBody: false, out: &out)
            }
            let th = 3.4 * min(1.0, open * 1.5)
            scratch.polyA.removeAll(keepingCapacity: true)
            let p0 = project(-2.3, y0 + 1.4), p1 = project(2.3, y0 + 1.4), p2 = project(2.0, y0 - th), p3 = project(-2.0, y0 - th)
            if p0.ok { scratch.polyA.append(V2(p0.u, p0.v)) }
            if p1.ok { scratch.polyA.append(V2(p1.u, p1.v)) }
            if p2.ok { scratch.polyA.append(V2(p2.u, p2.v)) }
            if p3.ok { scratch.polyA.append(V2(p3.u, p3.v)) }
            if scratch.polyA.count >= 3 {
                let wc = VectorVertex.packColor(V4(1, 1, 1, alpha))
                SpeciesVectorOps.emitCentroidFan(scratch.polyA, packedColor: wc, clipToBody: false, out: &out)
            }
        }

        let n = pose.hamNose
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<16 {
            let a = Float(i) / 16.0 * CatMath.tau
            let sa = sin(a)
            let pt = project(cos(a) * (2.7 + 0.25 * n) * (sa < 0 ? 1.0 + 0.45 * sa : 1.0), 0.7 * n + sa * (sa > 0 ? 1.5 : 2.1))
            if pt.ok { scratch.polyA.append(V2(pt.u, pt.v)) }
        }
        if scratch.polyA.count >= 3 {
            let nc = coat.nose ?? GlobalPalette.tongue
            SpeciesVectorOps.emitCentroidFan(scratch.polyA, packedColor: VectorVertex.packColor(V4(nc.x, nc.y, nc.z, nc.w * alpha)), clipToBody: false, out: &out)
        }
    }

    // MARK: - 11 项专属动作覆盖

    private static func sniff(_ p: inout CatPose, _ t: Float, _ a: Float, _ b: Float, _ rate: Float) {
        let env = CatMath.smoothstep(a, a + (b - a) * 0.25, t) * (1.0 - CatMath.smoothstep(b - (b - a) * 0.25, b, t))
        p.tail.phase = 1.5 * env * sin(CatMath.tau * rate * (t - a) / max(1e-4, b - a))
    }

    private static func upright(_ p: inout CatPose) {
        p.pelvis.y += 2; p.chest.y += 6; p.head.y += 5; p.head.roll -= 0.05
        p.legFL = .init(x: 5.4, y: 21, z: 20.5, curl: 0.4)
        p.legFR = .init(x: -5.4, y: 21, z: 20.5, curl: 0.4)
    }

    private static func tuckSleep(_ p: inout CatPose) {
        p.pelvis = .init(x: 2, y: 22, z: -7, roll: p.pelvis.roll)
        p.chest = .init(x: 0, y: 19, z: 3, roll: p.chest.roll)
        p.head = .init(x: 3, y: 8, z: 7, yaw: 38 * CatMath.deg, pitch: 20 * CatMath.deg, roll: 8 * CatMath.deg)
        p.legFL.x = 12; p.legFL.z = 6; p.legFL.curl = 0
        p.legFR.x = -5; p.legFR.z = 9; p.legFR.curl = 0
        p.tail.ground = 0
        p.legBL.x = 11; p.legBL.z = 2
        p.legBR.x = -9; p.legBR.z = -6
    }

    private static func plateau(_ q: Float, _ a: Float, _ b: Float, _ f: Float) -> Float {
        CatMath.smoothstep(a, a + f, q) * (1.0 - CatMath.smoothstep(b - f, b, q))
    }

    private static func bump(_ q: Float, _ c: Float, _ h: Float) -> Float {
        let g = abs(q - c) / h
        return g >= 1.0 ? 0.0 : (1.0 + cos(g * .pi)) * 0.5
    }

    private static func deltaPose(_ a: CatPose, minus b: CatPose) -> CatPose {
        var o = CatPose.rest()
        o.pelvis = .init(x: a.pelvis.x - b.pelvis.x, y: a.pelvis.y - b.pelvis.y, z: a.pelvis.z - b.pelvis.z, roll: a.pelvis.roll - b.pelvis.roll)
        o.chest = .init(x: a.chest.x - b.chest.x, y: a.chest.y - b.chest.y, z: a.chest.z - b.chest.z, roll: a.chest.roll - b.chest.roll)
        o.head = .init(x: a.head.x - b.head.x, y: a.head.y - b.head.y, z: a.head.z - b.head.z, yaw: a.head.yaw - b.head.yaw, pitch: a.head.pitch - b.head.pitch, roll: a.head.roll - b.head.roll)
        o.legFL = .init(x: a.legFL.x - b.legFL.x, y: a.legFL.y - b.legFL.y, z: a.legFL.z - b.legFL.z, curl: a.legFL.curl - b.legFL.curl)
        o.legFR = .init(x: a.legFR.x - b.legFR.x, y: a.legFR.y - b.legFR.y, z: a.legFR.z - b.legFR.z, curl: a.legFR.curl - b.legFR.curl)
        o.legBL = .init(x: a.legBL.x - b.legBL.x, y: a.legBL.y - b.legBL.y, z: a.legBL.z - b.legBL.z, curl: a.legBL.curl - b.legBL.curl)
        o.legBR = .init(x: a.legBR.x - b.legBR.x, y: a.legBR.y - b.legBR.y, z: a.legBR.z - b.legBR.z, curl: a.legBR.curl - b.legBR.curl)
        o.tail.ground = a.tail.ground - b.tail.ground
        return o
    }

    private static func addDelta(_ p: inout CatPose, _ d: CatPose, weight w: Float) {
        guard w > 0.0001 else { return }
        p.pelvis.x += d.pelvis.x * w; p.pelvis.y += d.pelvis.y * w; p.pelvis.z += d.pelvis.z * w
        p.chest.x += d.chest.x * w; p.chest.y += d.chest.y * w; p.chest.z += d.chest.z * w
        p.head.x += d.head.x * w; p.head.y += d.head.y * w; p.head.z += d.head.z * w
        p.head.yaw += d.head.yaw * w; p.head.pitch += d.head.pitch * w; p.head.roll += d.head.roll * w
        p.legFL.x += d.legFL.x * w; p.legFL.y += d.legFL.y * w; p.legFL.z += d.legFL.z * w; p.legFL.curl += d.legFL.curl * w
        p.legFR.x += d.legFR.x * w; p.legFR.y += d.legFR.y * w; p.legFR.z += d.legFR.z * w; p.legFR.curl += d.legFR.curl * w
        p.legBL.x += d.legBL.x * w; p.legBL.y += d.legBL.y * w; p.legBL.z += d.legBL.z * w
        p.legBR.x += d.legBR.x * w; p.legBR.y += d.legBR.y * w; p.legBR.z += d.legBR.z * w
        p.tail.ground += d.tail.ground * w
    }

    private static let sleepDelta: CatPose = {
        var t = cachedSleep0; tuckSleep(&t)
        return deltaPose(t, minus: cachedSleep0)
    }()

    private static let sitDelta: CatPose = {
        var t = cachedSit0; upright(&t)
        return deltaPose(t, minus: cachedSit0)
    }()

    static func sample(_ id: ClipId, t: Float, base: CatPose, heading: Float) -> CatPose {
        switch id {
        case .idle:
            var p = base
            sniff(&p, t, 0.08, 0.26, 5)
            if t > 0.6 { sniff(&p, t, 0.76, 0.96, 6) }
            p.tail.wave = 0.75 * plateau(t, 0.36, 0.72, 0.08) * (0.85 + 0.15 * cos(CatMath.tau * 8 * t))
            return p
        case .walk:
            var p = base
            p.pelvis.x += 1.2 * cos(CatMath.tau * (t - 0.31))
            p.pelvis.y += 1.6 * cos(CatMath.tau * 4 * t)
            p.chest.y += 1.6 * cos(CatMath.tau * (4 * t - 0.3))
            p.head.y -= 1.5
            return p
        case .run:
            var p = base
            let k: Float = 0.35
            p.pelvis.y = CatMath.lerp(27, p.pelvis.y, k)
            p.pelvis.z = CatMath.lerp(-16.5, p.pelvis.z, k)
            p.chest.y = CatMath.lerp(26, p.chest.y, k)
            p.chest.z = CatMath.lerp(15, p.chest.z, k)
            p.head.y = CatMath.lerp(46, p.head.y, k)
            p.head.z = CatMath.lerp(29, p.head.z, k)
            let b = 1.6 * cos(CatMath.tau * 4 * t)
            p.pelvis.y += b; p.chest.y += b; p.head.y += 0.6 * b
            p.earL.pitch += 0.2; p.earR.pitch += 0.2
            return p
        case .sit:
            var p = base
            upright(&p)
            sniff(&p, t, 0.06, 0.34, 9)
            if t > 0.5 { sniff(&p, t, 0.62, 0.94, 10) }
            let w = plateau(t, 0.62, 0.94, 0.08) * sin(CatMath.tau * 5 * t)
            let u = plateau(t, 0.08, 0.36, 0.08)
            p.legFL.y += 1.5 * w; p.legFR.y -= 1.5 * w
            p.head.y += 1.5 * u; p.head.pitch -= 7 * CatMath.deg * u
            return p
        case .loading:
            var p = base
            upright(&p)
            let w = sin(CatMath.tau * 4 * t)
            p.legFL.y += 0.8 * w; p.legFR.y += 0.8 * w; p.head.y += 0.5 * w
            sniff(&p, t, 0, 1, 16)
            return p
        case .lieDown:
            var p = base
            addDelta(&p, sitDelta, weight: CatMath.smoothstep(0.05, 0.24, t) * (1.0 - CatMath.smoothstep(0.36, 0.56, t)))
            addDelta(&p, sleepDelta, weight: CatMath.smoothstep(0.56, 0.9, t))
            return p
        case .sleep:
            var p = base
            let b = 0.5 - 0.5 * cos(CatMath.tau * t)
            tuckSleep(&p)
            p.pelvis.y += 3 * b; p.chest.y += 3 * b; p.head.y += 1.2 * b
            return p
        case .wake:
            var p = base
            addDelta(&p, sleepDelta, weight: 1.0 - CatMath.smoothstep(0.06, 0.32, t))
            return p
        case .purr360:
            let idle0 = cachedIdle0
            var sitUp = cachedSit0
            sitUp.head.x = 0; sitUp.head.z = 13; sitUp.head.yaw = 0; sitUp.head.roll = 0; sitUp.head.pitch = 6 * CatMath.deg
            sitUp.legBL.x = 13; sitUp.legBL.z = 8; sitUp.legBR.x = -13; sitUp.legBR.z = 8
            sitUp.tail = idle0.tail
            upright(&sitUp)
            var mid = idle0
            mid.pelvis.y = 20; mid.chest.y = 24; mid.head.y = 44
            var p: CatPose
            if t < 0.06 { p = CatPose.lerp(idle0, mid, CatMath.smoothstep(0, 0.06, t)) }
            else if t < 0.2 { p = CatPose.lerp(mid, sitUp, CatMath.smoothstep(0.06, 0.2, t)) }
            else if t < 0.84 { p = sitUp }
            else { p = CatPose.lerp(sitUp, idle0, CatMath.smoothstep(0.84, 1.0, t)) }
            let yaw = -0.9 * atan2(sin(heading), cos(heading))
            let scrub = plateau(t, 0.2, 0.86, 0.08)
            let ph = CatMath.tau * 6.0 * (t - 0.2) / 0.66
            p.root.yaw = yaw * CatMath.smoothstep(0.06, 0.2, t) * (1.0 - CatMath.smoothstep(0.86, 0.98, t))
            let hop = (bump(t, 0.13, 0.07) + bump(t, 0.92, 0.06)) * min(1.0, 0.35 + abs(yaw))
            p.root.y = 9.0 * hop
            p.shadow.scale = 1.0 - 0.1 * hop
            let sL = sin(ph)
            p.legFL.x += (7.5 - 1.5 * sL) * scrub
            p.legFL.y += (10 + 6 * sL) * scrub
            p.legFL.z += (8 + 2 * sL) * scrub
            p.legFL.curl = CatMath.lerp(p.legFL.curl, 0.3, scrub)
            let sR = sin(ph + 0.08)
            p.legFR.x += -(7.5 - 1.5 * sR) * scrub
            p.legFR.y += (10 + 6 * sR) * scrub
            p.legFR.z += (8 + 2 * sR) * scrub
            p.legFR.curl = CatMath.lerp(p.legFR.curl, 0.3, scrub)
            p.head.pitch += (7 + 6 * sin(ph - 0.1)) * CatMath.deg * scrub
            p.head.roll = 5 * CatMath.deg * scrub * sin(ph * 0.5)
            p.head.y -= 1.5 * scrub * sin(ph)
            p.eyes.happy = base.eyes.happy
            p.fx = base.fx
            return p
        case .roll:
            var p = cachedRoll0
            p.root.pivotY = 20.5; p.root.pitch = CatMath.tau * t; p.root.y = 0
            p.pelvis.y = 26; p.pelvis.z = -2
            p.chest.y = 26; p.chest.z = 2
            p.head.y = 20; p.head.z = 3; p.head.pitch = 20 * CatMath.deg
            p.earL = .init(pitch: 1.5, splay: 0)
            p.earR = .init(pitch: 1.5, splay: 0)
            p.shadow.scale = 1.0
            p.legFL = .init(x: 7.5, y: 10, z: 11, curl: 1)
            p.legFR = .init(x: -7.5, y: 10, z: 11, curl: 1)
            p.legBL = .init(x: 10, y: 8, z: -3, curl: 1)
            p.legBR = .init(x: -10, y: 8, z: -3, curl: 1)
            return p
        case .spinFall:
            var p = base
            let f = CatMath.smoothstep(0.5, 0.57, t) * (1.0 - CatMath.smoothstep(0.86, 0.91, t))
            p.root.pivotY = 20.5 * CatMath.smoothstep(0, 0.05, t) * (1.0 - CatMath.smoothstep(0.95, 1, t))
            p.root.y *= (1.0 - f)
            p.tail.ground = 1.0 - f
            func tuck(_ l: inout CatPose.LegTarget) {
                if l.y < 0 { l.y *= 0.45 }
                l.x *= (1.0 - 0.35 * f)
                l.z *= (1.0 - 0.2 * f)
            }
            tuck(&p.legFL); tuck(&p.legFR); tuck(&p.legBL); tuck(&p.legBR)
            return p
        case .play:
            var p = base
            // 仓鼠短腿适配：翻肚皮蹬腿时收紧后腿蹬幅防止过伸
            if abs(p.root.roll) > 1.2 {
                p.legBL.y *= 0.75
                p.legBR.y *= 0.75
                p.legBL.z *= 0.75
                p.legBR.z *= 0.75
            }
            p.tail.wave = 0.35 + 0.2 * abs(sin(CatMath.tau * 3 * t))
            return p
        default:
            return base
        }
    }
}
