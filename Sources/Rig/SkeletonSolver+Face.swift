import Foundation
import simd

/// 颅骨投影五官（眼/瞳/口腔/舌/尖牙）、额头加载圈与矢量三角化辅助工具
extension SkeletonSolver {
    func buildFaceAndSpinner(
        pose: CatPose, coat: CoatStyle, dim: CatDimensions, headScale: Float,
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        skull: V3, renderScale: Float, highDetail: Bool,
        out: inout [VectorVertex]
    ) {
        let se = CatMath.sinElev, ce = CatMath.cosElev
        let minStrokeW = 0.95 / max(renderScale, 0.4)
        let invSX = 1.0 / skull.x, invSY = 1.0 / skull.y, invSZ = 1.0 / skull.z
        let invSX2 = invSX * invSX, invSY2 = invSY * invSY, invSZ2 = invSZ * invSZ

        func makeDecal(_ az: Float, _ el: Float, _ bias: Float = 0.3) -> (Float, Float) -> FaceDecalPt {
            let cEl = cos(el)
            let sa = sin(az) * cEl, sb = sin(el), sc = cos(az) * cEl
            let nx0 = sa * invSX, ny0 = sb * invSY, nz0 = sc * invSZ
            let invLen = 1.0 / sqrt(nx0 * nx0 + ny0 * ny0 + nz0 * nz0)
            let hx = sa * invLen, hy = sb * invLen, hz = sc * invLen
            let rN = CatMath.nrm(V3(hx * invSX2, hy * invSY2, hz * invSZ2))
            let iA = CatMath.nrm(V3(rN.z, 0, -rN.x), fallback: V3(1, 0, 0))
            let wV = simd_cross(rN, iA)
            return { b, qA in
                var px = hx + iA.x * b + wV.x * qA
                var py = hy + iA.y * b + wV.y * qA
                var pz = hz + iA.z * b + wV.z * qA
                let tx = px * invSX, ty = py * invSY, tz = pz * invSZ
                let s = 1.0 / sqrt(tx * tx + ty * ty + tz * tz)
                px *= s; py *= s; pz *= s
                let u = px * invSX2, m = py * invSY2, d = pz * invSZ2
                let ul = simd_length(V3(u, m, d))
                let ky = headAxisX.y * u + headAxisY.y * m + headAxisZ.y * d
                let kz = headAxisX.z * u + headAxisY.z * m + headAxisZ.z * d
                let wp = headPos + headAxisX * px + headAxisY * py + headAxisZ * pz
                let front = (ky * se + kz * ce) / max(ul, 1e-6) / headScale
                let pr = CatMath.project22(wp)
                let ok = front > 0.06 && !self.isOccluded(pr.x, pr.y, threshold: pr.depth + bias, skipMask: 1 << Self.partSkull)
                return FaceDecalPt(u: pr.x, v: pr.y, f: front, ok: ok)
            }
        }

        func strokeDecal(_ pts: [FaceDecalPt], closed: Bool, width: Float, color: V4) {
            let n = pts.count
            var sumF: Float = 0; var cnt = 0
            for p in pts where p.ok { sumF += p.f; cnt += 1 }
            guard cnt >= 2 else { return }
            let lw = max(minStrokeW, width * (0.45 + 0.55 * CatMath.clamp(sumF / Float(cnt) * 1.15, 0, 1)))
            if closed && cnt == n {
                scratchPoly.removeAll(keepingCapacity: true)
                for p in pts { scratchPoly.append(V2(p.u, p.v)) }
                emitPolyline(scratchPoly, closed: true, width: lw, color: color, out: &out)
            } else {
                var start = 0
                if closed {
                    while start < n && pts[start].ok { start += 1 }
                }
                scratchPoly.removeAll(keepingCapacity: true)
                for i in 0..<n {
                    let p = pts[(start + i) % n]
                    if p.ok {
                        scratchPoly.append(V2(p.u, p.v))
                    } else if scratchPoly.count >= 2 {
                        emitPolyline(scratchPoly, closed: false, width: lw, color: color, out: &out)
                        scratchPoly.removeAll(keepingCapacity: true)
                    } else {
                        scratchPoly.removeAll(keepingCapacity: true)
                    }
                }
                if scratchPoly.count >= 2 {
                    emitPolyline(scratchPoly, closed: false, width: lw, color: color, out: &out)
                }
            }
        }

        // 眼睛（复用 scratchFaceDecals 消除每帧数组堆分配）
        let eyes = pose.eyes
        let open = CatMath.clamp(eyes.open, 0, 1.25)
        let happy = CatMath.clamp(eyes.happy, 0, 1)
        let dizzy = CatMath.clamp(eyes.dizzy, 0, 1)
        for sideIdx in 0..<2 {
            let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
            let dec = makeDecal(sgn * dim.eyeAz + CatMath.clamp(eyes.lookX, -1, 1) * 0.09, dim.eyeEl + CatMath.clamp(eyes.lookY, -1, 1) * 0.09)
            let visAlpha = CatMath.smoothstep(0.08, 0.26, dec(0, 0).f)
            guard visAlpha > 0.01 else { continue }
            let closedK = max(happy, 1.0 - CatMath.smoothstep(0.3, 0.55, open))
            let strokeBase = (dizzy > 0.5 || closedK > 0.5) ? coat.lid : coat.eye
            let strokeCol = V4(strokeBase.x, strokeBase.y, strokeBase.z, strokeBase.w * visAlpha)

            if dizzy > 0.5 {
                let kSteps = highDetail ? 44 : 30
                scratchFaceDecals.removeAll(keepingCapacity: true)
                let rad = dim.eyeR + 0.5
                for i in 0...kSteps {
                    let u = Float(i) / Float(kSteps)
                    let ang = u * CatMath.tau * 2.15 + eyes.phase * sgn
                    let rr = rad * (0.06 + 0.94 * u)
                    scratchFaceDecals.append(dec(cos(ang) * rr * sgn, sin(ang) * rr))
                }
                strokeDecal(scratchFaceDecals, closed: false, width: dim.eyeW * 0.92, color: strokeCol)
                continue
            }

            let eRad = dim.eyeR * CatMath.lerp(1.0, 0.75, dizzy * 2.0)
            let nPts = highDetail ? 40 : 28
            let sOpen = min(open, 1.0)
            var uTop = sOpen > 0.12 ? CatMath.lerp(0.3, 1.0, (sOpen - 0.12) / 0.88) : CatMath.lerp(-0.5, 0.3, sOpen / 0.12)
            var mBot = CatMath.lerp(-0.5, -1.0, min(1.0, sOpen / 0.3))
            let slant = 0.16 * CatMath.smoothstep(0.0, 0.3, sOpen) * (1.0 - CatMath.smoothstep(0.45, 0.95, sOpen)) * (1.0 - happy) * sgn
            if open > 1.0 { uTop = open; mBot = -open }
            uTop = CatMath.lerp(uTop, 0.62, happy)
            mBot = CatMath.lerp(mBot, 0.62, happy)
            let yOff = CatMath.lerp(CatMath.lerp(1.2, 0.0, sOpen), -2.0, happy)
            let xStretch = CatMath.lerp(1.0, 1.04, max(happy, 1.0 - sOpen))

            scratchFaceDecals.removeAll(keepingCapacity: true)
            for i in 0..<nPts {
                let ang = Float(i) / Float(nPts) * CatMath.tau
                let sn = sin(ang)
                let vy = yOff + eRad * ((sn > 0 ? uTop * sn : -mBot * sn) - (sn > 0 ? slant * cos(ang) * sn : 0))
                scratchFaceDecals.append(dec(cos(ang) * eRad * xStretch, vy))
            }

            if let pupilBase = coat.pupil, closedK <= 0.5 {
                let pCol = V4(pupilBase.x, pupilBase.y, pupilBase.z, pupilBase.w * visAlpha)
                scratchPoly.removeAll(keepingCapacity: true)
                for p in scratchFaceDecals where p.ok { scratchPoly.append(V2(p.u, p.v)) }
                if scratchPoly.count > 5 {
                    emitConvexFan(scratchPoly, color: pCol, out: &out)
                }
            }
            strokeDecal(scratchFaceDecals, closed: true, width: dim.eyeW * CatMath.lerp(1.0, 1.12, happy), color: strokeCol)
        }

        // 口腔（张嘴 + 舌 + 尖牙）
        let mOpen = CatMath.clamp(pose.mouth.open, 0, 1.15)
        if mOpen > 0.03 {
            let dec = makeDecal(0, -0.3, 0.6)
            let visAlpha = CatMath.smoothstep(0.06, 0.24, dec(0, 0).f)
            if visAlpha > 0.01 {
                let b = CatMath.lerp(2.8, 8.0, sqrt(min(1.0, mOpen)))
                let qA = 12.5 * mOpen
                let yBase: Float = 3.2
                let nM = highDetail ? 32 : 22
                scratchPoly.removeAll(keepingCapacity: true)
                for i in 0..<nM {
                    let ang = Float(i) / Float(nM) * CatMath.tau
                    let sn = sin(ang)
                    let px = cos(ang) * b * (sn < 0 ? 1.0 - 0.1 * sn * sn : 1.0)
                    let py = yBase - 1.6 * mOpen + sn * (sn > 0 ? 2.2 * mOpen : qA)
                    let d = dec(px, py)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let mc = V4(coat.mouth.x, coat.mouth.y, coat.mouth.z, visAlpha)
                    emitConvexFan(scratchPoly, color: mc, out: &out)
                }
                scratchPoly.removeAll(keepingCapacity: true)
                for i in 0..<nM {
                    let ang = Float(i) / Float(nM) * CatMath.tau
                    let sn = sin(ang)
                    let px = cos(ang) * b * 0.62
                    let py = yBase - 1.6 * mOpen - qA * 0.72 + sn * qA * (sn > 0 ? 0.26 : 0.2)
                    let d = dec(px, py)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let tc = V4(GlobalPalette.tongue.x, GlobalPalette.tongue.y, GlobalPalette.tongue.z, visAlpha)
                    emitConvexFan(scratchPoly, color: tc, out: &out)
                }
                if mOpen > 0.35 {
                    let wc = V4(1, 1, 1, visAlpha)
                    for sideIdx in 0..<2 {
                        let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
                        let p0 = dec(sgn * b * 0.74, yBase - 0.5 * mOpen)
                        let p1 = dec(sgn * b * 0.34, yBase + 0.3 * mOpen)
                        let p2 = dec(sgn * b * 0.52, yBase - 4.2 * mOpen)
                        if p0.ok && p1.ok && p2.ok {
                            emitTri(V2(p0.u, p0.v), V2(p1.u, p1.v), V2(p2.u, p2.v), color: wc, clipToBody: 0, out: &out)
                        }
                    }
                }
            }
        }

        // 额头 8 瓣加载指示圈
        let spAlpha = CatMath.clamp(pose.spinner.alpha, 0, 1) * CatMath.smoothstep(-0.5, -0.15, headAxisZ.y * se + headAxisZ.z * ce)
        if spAlpha > 0.01 {
            let dec = makeDecal(0, dim.spinEl, 5.0)
            let wR = dim.spinR
            let halfSeg = (dim.spokeL - dim.spokeW) * 0.5
            let capR = dim.spokeW * 0.5
            let phase = pose.spinner.phase - floor(pose.spinner.phase)
            for i in 0..<8 {
                let e = Float(i) / 8.0 * CatMath.tau
                let sn = sin(e), cs = cos(e)
                func mp(_ ba: Float, _ ua: Float) -> FaceDecalPt { dec(-(sn * ba) - cs * ua, cs * ba - sn * ua) }
                let ctr = mp(wR, 0)
                let vis = ctr.ok ? CatMath.smoothstep(0.16, 0.42, ctr.f) : 0
                if vis < 0.02 { continue }
                let k = (phase - Float(i) / 8.0) - floor(phase - Float(i) / 8.0)
                let f = CatMath.smoothstep(0.12, 0.98, k)
                let rgb = coat.spinBright + (coat.spinDim - coat.spinBright) * f
                let col = V4(rgb.x, rgb.y, rgb.z, spAlpha * vis)
                scratchPoly.removeAll(keepingCapacity: true)
                for bIdx in 0..<14 {
                    let ua: Float = bIdx < 7 ? 1.0 : -1.0
                    let aa = Float(bIdx % 7) / 6.0 * .pi - .pi * 0.5 + (ua < 0 ? .pi : 0)
                    let pt = mp(wR + ua * halfSeg + cos(aa) * capR, sin(aa) * capR)
                    scratchPoly.append(V2(pt.u, pt.v))
                }
                emitConvexFan(scratchPoly, color: col, out: &out)
            }
        }
    }

    // MARK: - 矢量三角化工具

    func emitTri(_ a: V2, _ b: V2, _ c: V2, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        let flags = V4(clipToBody, 0, 0, 0)
        out.append(VectorVertex(pos: a, uv: .zero, color: color, flags: flags))
        out.append(VectorVertex(pos: b, uv: .zero, color: color, flags: flags))
        out.append(VectorVertex(pos: c, uv: .zero, color: color, flags: flags))
    }

    func emitQuad(_ a: V2, _ b: V2, _ c: V2, _ d: V2, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        emitTri(a, b, c, color: color, clipToBody: clipToBody, out: &out)
        emitTri(a, c, d, color: color, clipToBody: clipToBody, out: &out)
    }

    func emitConvexFan(_ pts: [V2], color: V4, clipToBody: Float = 0.0, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        let p0 = pts[0]
        for i in 1..<(pts.count - 1) {
            emitTri(p0, pts[i], pts[i + 1], color: color, clipToBody: clipToBody, out: &out)
        }
    }

    func emitDisc(center: V2, radius: Float, segments: Int, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        for i in 0..<segments {
            let a0 = Float(i) / Float(segments) * CatMath.tau
            let a1 = Float(i + 1) / Float(segments) * CatMath.tau
            let p1 = center + V2(cos(a0), sin(a0)) * radius
            let p2 = center + V2(cos(a1), sin(a1)) * radius
            emitTri(center, p1, p2, color: color, clipToBody: clipToBody, out: &out)
        }
    }

    func emitPolyline(_ pts: [V2], closed: Bool, width: Float, color: V4, out: inout [VectorVertex]) {
        let n = pts.count
        guard n >= 2 else { return }
        let hw = width * 0.5
        let segCount = closed ? n : n - 1
        for i in 0..<segCount {
            let a = pts[i]
            let b = pts[(i + 1) % n]
            let d = b - a
            let l = simd_length(d)
            if l < 1e-4 { continue }
            let nx = -d.y / l * hw
            let ny = d.x / l * hw
            let off = V2(nx, ny)
            emitQuad(a + off, b + off, b - off, a - off, color: color, clipToBody: 0.0, out: &out)
            // 圆头连接
            emitDisc(center: b, radius: hw, segments: 6, color: color, clipToBody: 0.0, out: &out)
        }
        if !closed {
            emitDisc(center: pts[0], radius: hw, segments: 6, color: color, clipToBody: 0.0, out: &out)
        }
    }
}
