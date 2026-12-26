import Foundation
import simd

private enum StripeTables {
    static let torso: [(Float, Float, Float)] = [
        (-0.02, 1.5, 1.9), (0.24, 1.95, 2.1), (0.49, 1.5, 2.1), (0.74, 1.95, 2.1), (0.98, 1.45, 1.9)
    ]
    static let legUs: [Float] = [0.56, 0.86]
    static let tailMs: [Float] = [2.5, 4.7, 6.9, 9.1]
    static let tailTipUs: [Float] = [10.9, 11.4, 12.0]
}

/// 橘猫虎斑条纹丝带生成器（复数旋转递推 + 背面/遮挡跳过切线计算 + 全程零堆分配）
extension SkeletonSolver {
    func buildStripes(
        color: V4,
        pelvisW: V3, midW: V3, chestW: V3,
        upAmount: Float, spineLen: Float, backDir: V3,
        legs: [SolvedLeg], rf: RootFrame, tailPts: [V3], tailRadius: (Float) -> Float,
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        skull: V3, spinnerAlpha: Float, highDetail: Bool,
        out: inout [VectorVertex]
    ) {
        let se = CatMath.sinElev, ce = CatMath.cosElev
        let packedColor = VectorVertex.packColor(color)
        let samples = highDetail ? 26 : 10
        let limbSteps = highDetail ? 10 : 7
        let headSteps = highDetail ? 12 : 8

        func flushBand(halfW: Float, taper: Bool, cutStart: Bool, cutEnd: Bool) {
            defer { scratchBandRun.removeAll(keepingCapacity: true) }
            let count = scratchBandRun.count
            guard count >= 2 else { return }
            scratchBandArcLen.removeAll(keepingCapacity: true)
            scratchBandArcLen.append(0)
            for i in 1..<count {
                let d = hypot(scratchBandRun[i].qx - scratchBandRun[i - 1].qx, scratchBandRun[i].qy - scratchBandRun[i - 1].qy)
                scratchBandArcLen.append(scratchBandArcLen[i - 1] + d)
            }
            let totalLen = scratchBandArcLen[count - 1]
            let visW = CatMath.smoothstep(halfW * 1.4, halfW * 4.0, totalLen)
            guard visW > 0.05 else { return }
            let bLen = halfW * 4.0
            scratchLeft.removeAll(keepingCapacity: true)
            scratchRight.removeAll(keepingCapacity: true)
            for i in 0..<count {
                let sp = scratchBandRun[i]
                var w = halfW * visW * (taper ? pow(max(0.0, 1.0 - sp.k * sp.k), 0.6) : 1.0)
                if taper && cutStart { w *= sqrt(min(1.0, scratchBandArcLen[i] / bLen)) }
                if taper && cutEnd { w *= sqrt(min(1.0, (totalLen - scratchBandArcLen[i]) / bLen)) }
                let pL = CatMath.project22(sp.p + sp.t * w)
                let pR = CatMath.project22(sp.p - sp.t * w)
                scratchLeft.append(V2(pL.x, pL.y))
                scratchRight.append(V2(pR.x, pR.y))
            }
            for i in 0..<(count - 1) {
                VectorPrimitives.emitQuad(scratchLeft[i], scratchLeft[i + 1], scratchRight[i + 1], scratchRight[i], packedColor: packedColor, clipToBody: true, out: &out)
            }
        }

        func emitRingBand(
            center: V3, tang: V3, upRef: V3, rad: Float, arc: Float,
            halfW: Float, steps: Int, depthBias: Float, taper: Bool
        ) {
            let v = CatMath.nrm(upRef + tang * (-simd_dot(upRef, tang)), fallback: V3(0, 1, 0))
            let b = simd_cross(tang, v)

            @inline(__always)
            func makeSample(_ k: Float, _ ca: Float, _ sa: Float) -> StripeSample {
                let n = v * ca + b * sa
                let p = center + n * rad
                let pr = CatMath.project22(p)
                let no: Int
                if n.y * se + n.z * ce < -0.12 { no = 1 }
                else if isOccluded(pr.x, pr.y, threshold: pr.depth + depthBias, skipMask: 0) { no = 2 }
                else { no = 0 }
                return StripeSample(k: k, p: p, t: tang, qx: pr.x, qy: pr.y, depth: pr.depth, no: no)
            }

            func refineEdge(_ vis: StripeSample, _ hid: StripeSample) -> (StripeSample, Bool) {
                var r = vis, i = hid
                for _ in 0..<4 {
                    let mk = (r.k + i.k) * 0.5
                    let a = mk * arc
                    let m = makeSample(mk, cos(a), sin(a))
                    if m.no != 0 { i = m } else { r = m }
                }
                return (r, i.no == 2)
            }

            let invSteps = 1.0 / Float(steps)
            let da = 2.0 * arc * invSteps
            let cStep = cos(da), sStep = sin(da)
            var ca = cos(-arc), sa = sin(-arc)

            scratchBandRun.removeAll(keepingCapacity: true)
            var cutStart = false
            var prev: StripeSample? = nil
            for i in 0...steps {
                let k = Float(i) * invSteps * 2.0 - 1.0
                let s = makeSample(k, ca, sa)
                if s.no != 0 {
                    if let p = prev, p.no == 0 {
                        let (edge, cut) = refineEdge(p, s)
                        if edge.k != p.k { scratchBandRun.append(edge) }
                        flushBand(halfW: halfW, taper: taper, cutStart: cutStart, cutEnd: cut)
                    }
                } else {
                    if let p = prev, p.no != 0 {
                        let (edge, cut) = refineEdge(s, p)
                        cutStart = cut
                        if edge.k != s.k { scratchBandRun.append(edge) }
                    } else if prev == nil {
                        cutStart = false
                    }
                    scratchBandRun.append(s)
                }
                prev = s
                let nca = ca * cStep - sa * sStep
                sa = sa * cStep + ca * sStep
                ca = nca
            }
            flushBand(halfW: halfW, taper: taper, cutStart: cutStart, cutEnd: false)
        }

        func bezTang(_ p0: V3, _ p1: V3, _ p2: V3, _ t: Float) -> V3 {
            CatMath.nrm(CatMath.bez2(p0, p1, p2, min(1.0, t + 0.05)) - CatMath.bez2(p0, p1, p2, max(0.0, t - 0.05)))
        }

        let bodyR = CatSpecies.shared.body
        let cS = CatMath.clamp(pow(28.0 / max(spineLen, 8.0), 0.25), 0.93, 1.13)
        let hR = CatMath.lerp(bodyR.pelvis.0, bodyR.pelvis.1, upAmount) * cS
        let mR = CatMath.lerp(bodyR.mid.0, bodyR.mid.1, upAmount) * cS
        let chR = CatMath.lerp(bodyR.chest.0, bodyR.chest.1, upAmount) * cS

        // 躯干 5 道
        for (m, arc, w) in StripeTables.torso {
            let center = CatMath.bez2(pelvisW, midW, chestW, m)
            let rad = (1 - m) * (1 - m) * hR + 2 * m * (1 - m) * mR + m * m * chR
            let tang = bezTang(pelvisW, midW, chestW, CatMath.clamp(m, 0, 1))
            emitRingBand(center: center, tang: tang, upRef: backDir, rad: rad, arc: arc, halfW: w, steps: samples, depthBias: 4.0, taper: true)
        }

        // 四肢各 2 道
        for leg in legs {
            let rootW = CatMath.lerpV(leg.hip, leg.front ? chestW : pelvisW, 0.22)
            let outDir = rf.dir(V3(leg.side, 0, 0.35))
            let ctlW = leg.knee * 1.7 - (leg.hip + leg.paw) * 0.35
            let v0 = leg.front ? bodyR.front.0 : CatMath.lerp(bodyR.backTop.0, bodyR.backTop.1, upAmount)
            let v1 = leg.front ? bodyR.front.1 : CatMath.lerp(bodyR.backMid.0, bodyR.backMid.1, upAmount)
            for u in StripeTables.legUs {
                let rad = (1 - u) * (1 - u) * v0 + 2 * u * (1 - u) * v1 + u * u * bodyR.paw
                emitRingBand(center: CatMath.bez2(rootW, ctlW, leg.paw, u), tang: bezTang(rootW, ctlW, leg.paw, u), upRef: outDir, rad: rad, arc: 1.35, halfW: 1.35, steps: limbSteps, depthBias: 2.5, taper: true)
            }
        }

        // 尾巴 4 道 + 尾尖斑
        let tailN = tailPts.count - 1
        let tailUp = V3(0, se, ce)
        for m in StripeTables.tailMs where Int(m) < tailN {
            let idx = Int(floor(m))
            let p = CatMath.lerpV(tailPts[idx], tailPts[idx + 1], m - Float(idx))
            let tang = CatMath.nrm(tailPts[idx + 1] - tailPts[idx], fallback: V3(0, 1, 0))
            emitRingBand(center: p, tang: tang, upRef: tailUp, rad: tailRadius(m), arc: 1.75, halfW: 1.25, steps: limbSteps, depthBias: 2.0, taper: false)
        }
        let tipP = CatMath.project22(tailPts[tailN])
        if !isOccluded(tipP.x, tipP.y, threshold: tipP.depth + 1.0, skipMask: 1 << Self.partTail) {
            for u in StripeTables.tailTipUs {
                let idx = min(tailN - 1, Int(floor(u)))
                let fp = CatMath.project22(CatMath.lerpV(tailPts[idx], tailPts[idx + 1], u - Float(idx)))
                VectorPrimitives.emitDisc(center: V2(fp.x, fp.y), radius: tailRadius(u) + 0.9, use12Segs: true, packedColor: packedColor, clipToBody: true, out: &out)
            }
        }

        // 头面条纹（复数旋转递推消除循环内 sin/cos + 背面/遮挡点彻底跳过切线计算）
        let hx = CatMath.nrm(headAxisX), hy = CatMath.nrm(headAxisY), hz = CatMath.nrm(headAxisZ)
        let invSX2 = 1.0 / (skull.x * skull.x)
        let invSY2 = 1.0 / (skull.y * skull.y)
        let invSZ2 = 1.0 / (skull.z * skull.z)
        func headStripe(_ az0: Float, _ el0: Float, _ az1: Float, _ el1: Float, _ w: Float, _ st: Int) {
            let dAz = az1 - az0
            let dEl = el1 - el0

            @inline(__always)
            func makeHeadSample(_ k: Float, _ sAz: Float, _ cAz: Float, _ sEl: Float, _ cEl: Float) -> StripeSample {
                let u = skull.x * sAz * cEl
                let ky = skull.y * cAz * sEl
                let f = skull.z * cAz * cEl
                let p = headPos + headAxisX * u + headAxisY * ky + headAxisZ * f
                let n = CatMath.nrm(hx * (u * invSX2) + hy * (ky * invSY2) + hz * (f * invSZ2))
                let pr = CatMath.project22(p)
                if n.y * se + n.z * ce < -0.12 {
                    return StripeSample(k: k, p: p, t: .zero, qx: pr.x, qy: pr.y, depth: pr.depth, no: 1)
                }
                if isOccluded(pr.x, pr.y, threshold: pr.depth + 1.2, skipMask: 0) {
                    return StripeSample(k: k, p: p, t: .zero, qx: pr.x, qy: pr.y, depth: pr.depth, no: 2)
                }
                let du = skull.x * (cAz * cEl * dAz - sAz * sEl * dEl)
                let dk = skull.y * (-sAz * sEl * dAz + cAz * cEl * dEl)
                let df = skull.z * (-sAz * cEl * dAz - cAz * sEl * dEl)
                let dp = headAxisX * du + headAxisY * dk + headAxisZ * df
                return StripeSample(k: k, p: p, t: CatMath.nrm(simd_cross(dp, n)), qx: pr.x, qy: pr.y, depth: pr.depth, no: 0)
            }

            func refineHeadEdge(_ vis: StripeSample, _ hid: StripeSample) -> (StripeSample, Bool) {
                var r = vis, i = hid
                for _ in 0..<4 {
                    let mk = (r.k + i.k) * 0.5
                    let t = (mk + 1.0) * 0.5
                    let az = az0 + dAz * t
                    let el = el0 + dEl * t
                    let m = makeHeadSample(mk, sin(az), cos(az), sin(el), cos(el))
                    if m.no != 0 { i = m } else { r = m }
                }
                return (r, i.no == 2)
            }

            let invSt = 1.0 / Float(st)
            let stepAz = dAz * invSt
            let stepEl = dEl * invSt
            let cStepAz = cos(stepAz), sStepAz = sin(stepAz)
            let cStepEl = cos(stepEl), sStepEl = sin(stepEl)
            var cAz = cos(az0), sAz = sin(az0)
            var cEl = cos(el0), sEl = sin(el0)

            scratchBandRun.removeAll(keepingCapacity: true)
            var cutStart = false
            var prev: StripeSample? = nil
            for i in 0...st {
                let k = Float(i) * invSt * 2.0 - 1.0
                let s = makeHeadSample(k, sAz, cAz, sEl, cEl)
                if s.no != 0 {
                    if let p = prev, p.no == 0 {
                        let (edge, cut) = refineHeadEdge(p, s)
                        if edge.k != p.k { scratchBandRun.append(edge) }
                        flushBand(halfW: w, taper: true, cutStart: cutStart, cutEnd: cut)
                    }
                } else {
                    if let p = prev, p.no != 0 {
                        let (edge, cut) = refineHeadEdge(s, p)
                        cutStart = cut
                        if edge.k != s.k { scratchBandRun.append(edge) }
                    } else if prev == nil {
                        cutStart = false
                    }
                    scratchBandRun.append(s)
                }
                prev = s
                let ncAz = cAz * cStepAz - sAz * sStepAz
                sAz = sAz * cStepAz + cAz * sStepAz
                cAz = ncAz
                let ncEl = cEl * cStepEl - sEl * sStepEl
                sEl = sEl * cStepEl + cEl * sStepEl
                cEl = ncEl
            }
            flushBand(halfW: w, taper: true, cutStart: cutStart, cutEnd: false)
        }
        let subHeadSteps = highDetail ? 8 : 6
        let mainHeadSteps = highDetail ? 10 : 7
        for sideIdx in 0..<2 {
            let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
            headStripe(sgn * 0.98, 0.02, sgn * 1.5, -0.25, 1.25, subHeadSteps)
            headStripe(sgn * 0.94, -0.42, sgn * 1.42, -0.95, 1.2, subHeadSteps)
            headStripe(sgn * 0.36, 1.85, sgn * 0.42, 2.75, 1.5, mainHeadSteps)
        }
        headStripe(0, 1.75, 0, 2.95, 1.7, headSteps)
        if (1.0 - CatMath.clamp(spinnerAlpha, 0, 1)) > 0.01 {
            headStripe(0, 0.62, 0, 1.6, 1.7, headSteps)
            for sideIdx in 0..<2 {
                let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
                headStripe(sgn * 0.27, 0.68, sgn * 0.3, 1.5, 1.5, headSteps)
            }
        }
    }
}
