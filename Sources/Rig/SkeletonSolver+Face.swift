import Foundation
import simd

/// 颅骨表面投影值类型（替代闭包捕获，零堆分配）
private struct FaceDecalProjector {
    let hx: Float, hy: Float, hz: Float
    let iA: V3
    let wV: V3
    let invSX: Float, invSY: Float, invSZ: Float
    let invSX2: Float, invSY2: Float, invSZ2: Float
    let headPos: V3
    let headAxisX: V3, headAxisY: V3, headAxisZ: V3
    let headScale: Float
    let bias: Float
    let checkOcclusion: Bool

    @inline(__always)
    func project(_ b: Float, _ qA: Float, solver: SkeletonSolver) -> SkeletonSolver.FaceDecalPt {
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
        let front = (ky * CatMath.sinElev + kz * CatMath.cosElev) / max(ul, 1e-6) / headScale
        let pr = CatMath.project22(wp)
        let ok: Bool
        if checkOcclusion {
            ok = front > 0.06 && !solver.isOccluded(pr.x, pr.y, threshold: pr.depth + bias, skipMask: 1 << SkeletonSolver.partSkull)
        } else {
            ok = front > 0.06
        }
        return SkeletonSolver.FaceDecalPt(u: pr.x, v: pr.y, f: front, ok: ok)
    }
}

/// 静态单位圆查表（消除热路径内循环 sin/cos）
enum UnitCircleLUT {
    static let ring6: [V2] = (0..<6).map { i in
        let a = Float(i) / 6.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring12: [V2] = (0..<12).map { i in
        let a = Float(i) / 12.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring24: [V2] = (0..<24).map { i in
        let a = Float(i) / 24.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring28: [V2] = (0..<28).map { i in
        let a = Float(i) / 28.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring40: [V2] = (0..<40).map { i in
        let a = Float(i) / 40.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring22: [V2] = (0..<22).map { i in
        let a = Float(i) / 22.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring32: [V2] = (0..<32).map { i in
        let a = Float(i) / 32.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let spinnerCaps: [(ua: Float, c: Float, s: Float)] = (0..<14).map { bIdx in
        let ua: Float = bIdx < 7 ? 1.0 : -1.0
        let aa = Float(bIdx % 7) / 6.0 * .pi - .pi * 0.5 + (ua < 0 ? .pi : 0)
        return (ua, cos(aa), sin(aa))
    }
}

/// 颅骨投影五官（眼/瞳/口腔/舌/尖牙）、额头加载圈与 16B 矢量三角化工具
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

        func makeProjector(_ az: Float, _ el: Float, bias: Float = 0.3, checkOcclusion: Bool = true) -> FaceDecalProjector {
            let cEl = cos(el)
            let sa = sin(az) * cEl, sb = sin(el), sc = cos(az) * cEl
            let nx0 = sa * invSX, ny0 = sb * invSY, nz0 = sc * invSZ
            let invLen = 1.0 / sqrt(nx0 * nx0 + ny0 * ny0 + nz0 * nz0)
            let hx = sa * invLen, hy = sb * invLen, hz = sc * invLen
            let rN = CatMath.nrm(V3(hx * invSX2, hy * invSY2, hz * invSZ2))
            let iA = CatMath.nrm(V3(rN.z, 0, -rN.x), fallback: V3(1, 0, 0))
            let wV = simd_cross(rN, iA)
            return FaceDecalProjector(
                hx: hx, hy: hy, hz: hz, iA: iA, wV: wV,
                invSX: invSX, invSY: invSY, invSZ: invSZ,
                invSX2: invSX2, invSY2: invSY2, invSZ2: invSZ2,
                headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
                headScale: headScale, bias: bias, checkOcclusion: checkOcclusion
            )
        }

        func strokeDecal(_ pts: [FaceDecalPt], closed: Bool, width: Float, color: V4, useRibbon: Bool) {
            let n = pts.count
            var sumF: Float = 0; var cnt = 0
            for p in pts where p.ok { sumF += p.f; cnt += 1 }
            guard cnt >= 2 else { return }
            let lw = max(minStrokeW, width * (0.45 + 0.55 * CatMath.clamp(sumF / Float(cnt) * 1.15, 0, 1)))
            let packed = VectorVertex.packColor(color)
            if closed && cnt == n {
                scratchPoly.removeAll(keepingCapacity: true)
                for p in pts { scratchPoly.append(V2(p.u, p.v)) }
                if useRibbon {
                    emitClosedRibbon(scratchPoly, width: lw, packedColor: packed, out: &out)
                } else {
                    emitPolyline(scratchPoly, closed: true, width: lw, packedColor: packed, out: &out)
                }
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
                        emitPolyline(scratchPoly, closed: false, width: lw, packedColor: packed, out: &out)
                        scratchPoly.removeAll(keepingCapacity: true)
                    } else {
                        scratchPoly.removeAll(keepingCapacity: true)
                    }
                }
                if scratchPoly.count >= 2 {
                    emitPolyline(scratchPoly, closed: false, width: lw, packedColor: packed, out: &out)
                }
            }
        }

        // 眼睛（闭合轮廓使用连续 miter ribbon，消除 1,008 个 6 段圆头顶点与千次 sin/cos）
        let eyes = pose.eyes
        let open = CatMath.clamp(eyes.open, 0, 1.25)
        let happy = CatMath.clamp(eyes.happy, 0, 1)
        let dizzy = CatMath.clamp(eyes.dizzy, 0, 1)
        let eyeTable = highDetail ? UnitCircleLUT.ring40 : UnitCircleLUT.ring28
        for sideIdx in 0..<2 {
            let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
            let dec = makeProjector(sgn * dim.eyeAz + CatMath.clamp(eyes.lookX, -1, 1) * 0.09, dim.eyeEl + CatMath.clamp(eyes.lookY, -1, 1) * 0.09)
            let visAlpha = CatMath.smoothstep(0.08, 0.26, dec.project(0, 0, solver: self).f)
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
                    scratchFaceDecals.append(dec.project(cos(ang) * rr * sgn, sin(ang) * rr, solver: self))
                }
                strokeDecal(scratchFaceDecals, closed: false, width: dim.eyeW * 0.92, color: strokeCol, useRibbon: false)
                continue
            }

            let eRad = dim.eyeR * CatMath.lerp(1.0, 0.75, dizzy * 2.0)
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
            for cs in eyeTable {
                let vy = yOff + eRad * ((cs.y > 0 ? uTop * cs.y : -mBot * cs.y) - (cs.y > 0 ? slant * cs.x * cs.y : 0))
                scratchFaceDecals.append(dec.project(cs.x * eRad * xStretch, vy, solver: self))
            }

            if let pupilBase = coat.pupil, closedK <= 0.5 {
                let pPacked = VectorVertex.packColor(V4(pupilBase.x, pupilBase.y, pupilBase.z, pupilBase.w * visAlpha))
                scratchPoly.removeAll(keepingCapacity: true)
                for p in scratchFaceDecals where p.ok { scratchPoly.append(V2(p.u, p.v)) }
                if scratchPoly.count > 5 {
                    emitConvexFan(scratchPoly, packedColor: pPacked, out: &out)
                }
            }
            strokeDecal(scratchFaceDecals, closed: true, width: dim.eyeW * CatMath.lerp(1.0, 1.12, happy), color: strokeCol, useRibbon: true)
        }

        // 口腔（张嘴 + 舌 + 尖牙）
        let mOpen = CatMath.clamp(pose.mouth.open, 0, 1.15)
        if mOpen > 0.03 {
            let dec = makeProjector(0, -0.3, bias: 0.6)
            let visAlpha = CatMath.smoothstep(0.06, 0.24, dec.project(0, 0, solver: self).f)
            if visAlpha > 0.01 {
                let b = CatMath.lerp(2.8, 8.0, sqrt(min(1.0, mOpen)))
                let qA = 12.5 * mOpen
                let yBase: Float = 3.2
                let mouthTable = highDetail ? UnitCircleLUT.ring32 : UnitCircleLUT.ring22
                scratchPoly.removeAll(keepingCapacity: true)
                for cs in mouthTable {
                    let px = cs.x * b * (cs.y < 0 ? 1.0 - 0.1 * cs.y * cs.y : 1.0)
                    let py = yBase - 1.6 * mOpen + cs.y * (cs.y > 0 ? 2.2 * mOpen : qA)
                    let d = dec.project(px, py, solver: self)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let mc = VectorVertex.packColor(V4(coat.mouth.x, coat.mouth.y, coat.mouth.z, visAlpha))
                    emitConvexFan(scratchPoly, packedColor: mc, out: &out)
                }
                scratchPoly.removeAll(keepingCapacity: true)
                for cs in mouthTable {
                    let px = cs.x * b * 0.62
                    let py = yBase - 1.6 * mOpen - qA * 0.72 + cs.y * qA * (cs.y > 0 ? 0.26 : 0.2)
                    let d = dec.project(px, py, solver: self)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let tc = VectorVertex.packColor(V4(GlobalPalette.tongue.x, GlobalPalette.tongue.y, GlobalPalette.tongue.z, visAlpha))
                    emitConvexFan(scratchPoly, packedColor: tc, out: &out)
                }
                if mOpen > 0.35 {
                    let wc = VectorVertex.packColor(V4(1, 1, 1, visAlpha))
                    for sideIdx in 0..<2 {
                        let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
                        let p0 = dec.project(sgn * b * 0.74, yBase - 0.5 * mOpen, solver: self)
                        let p1 = dec.project(sgn * b * 0.34, yBase + 0.3 * mOpen, solver: self)
                        let p2 = dec.project(sgn * b * 0.52, yBase - 4.2 * mOpen, solver: self)
                        if p0.ok && p1.ok && p2.ok {
                            emitTri(V2(p0.u, p0.v), V2(p1.u, p1.v), V2(p2.u, p2.v), packedColor: wc, clipToBody: false, out: &out)
                        }
                    }
                }
            }
        }

        // 额头 8 瓣加载指示圈（跳过 112 次无用 isOccluded 射线查询，额头本身已位于颅骨正前上方）
        let spAlpha = CatMath.clamp(pose.spinner.alpha, 0, 1) * CatMath.smoothstep(-0.5, -0.15, headAxisZ.y * se + headAxisZ.z * ce)
        if spAlpha > 0.01 {
            let dec = makeProjector(0, dim.spinEl, bias: 5.0, checkOcclusion: false)
            let wR = dim.spinR
            let halfSeg = (dim.spokeL - dim.spokeW) * 0.5
            let capR = dim.spokeW * 0.5
            let phase = pose.spinner.phase - floor(pose.spinner.phase)
            for i in 0..<8 {
                let e = Float(i) / 8.0 * CatMath.tau
                let sn = sin(e), cs = cos(e)
                let ctr = dec.project(-(sn * wR), cs * wR, solver: self)
                let vis = ctr.ok ? CatMath.smoothstep(0.16, 0.42, ctr.f) : 0
                if vis < 0.02 { continue }
                let k = (phase - Float(i) / 8.0) - floor(phase - Float(i) / 8.0)
                let f = CatMath.smoothstep(0.12, 0.98, k)
                let rgb = coat.spinBright + (coat.spinDim - coat.spinBright) * f
                let packed = VectorVertex.packColor(V4(rgb.x, rgb.y, rgb.z, spAlpha * vis))
                scratchPoly.removeAll(keepingCapacity: true)
                for cap in UnitCircleLUT.spinnerCaps {
                    let ba = wR + cap.ua * halfSeg + cap.c * capR
                    let ua = cap.s * capR
                    let pt = dec.project(-(sn * ba) - cs * ua, cs * ba - sn * ua, solver: self)
                    scratchPoly.append(V2(pt.u, pt.v))
                }
                emitConvexFan(scratchPoly, packedColor: packed, out: &out)
            }
        }
    }

    // MARK: - 16B 矢量三角化工具

    @inline(__always)
    func emitTri(_ a: V2, _ b: V2, _ c: V2, packedColor: UInt32, clipToBody: Bool, out: inout [VectorVertex]) {
        out.append(VectorVertex(pos: a, packedColor: packedColor, clipToBody: clipToBody))
        out.append(VectorVertex(pos: b, packedColor: packedColor, clipToBody: clipToBody))
        out.append(VectorVertex(pos: c, packedColor: packedColor, clipToBody: clipToBody))
    }

    @inline(__always)
    func emitQuad(_ a: V2, _ b: V2, _ c: V2, _ d: V2, packedColor: UInt32, clipToBody: Bool, out: inout [VectorVertex]) {
        emitTri(a, b, c, packedColor: packedColor, clipToBody: clipToBody, out: &out)
        emitTri(a, c, d, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    func emitConvexFan(_ pts: [V2], packedColor: UInt32, clipToBody: Bool = false, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        let p0 = pts[0]
        for i in 1..<(pts.count - 1) {
            emitTri(p0, pts[i], pts[i + 1], packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    func emitDisc(center: V2, radius: Float, use12Segs: Bool, packedColor: UInt32, clipToBody: Bool, out: inout [VectorVertex]) {
        let lut = use12Segs ? UnitCircleLUT.ring12 : UnitCircleLUT.ring6
        let count = lut.count
        for i in 0..<count {
            let u0 = lut[i]
            let u1 = lut[(i + 1) % count]
            emitTri(center, center + u0 * radius, center + u1 * radius, packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    /// 连续闭合斜接丝带（双眼轮廓专用，顶点数降至 2×N，彻底消除每段 6 瓣圆头开销）
    func emitClosedRibbon(_ pts: [V2], width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let n = pts.count
        guard n >= 3 else { return }
        let hw = width * 0.5
        scratchLeft.removeAll(keepingCapacity: true)
        scratchRight.removeAll(keepingCapacity: true)
        for i in 0..<n {
            let prev = pts[(i + n - 1) % n]
            let cur = pts[i]
            let next = pts[(i + 1) % n]
            let d1 = cur - prev
            let d2 = next - cur
            let l1 = simd_length(d1)
            let l2 = simd_length(d2)
            let n1 = l1 > 1e-4 ? V2(-d1.y / l1, d1.x / l1) : V2(0, 1)
            let n2 = l2 > 1e-4 ? V2(-d2.y / l2, d2.x / l2) : n1
            var bis = n1 + n2
            let bl = simd_length(bis)
            if bl > 1e-4 {
                bis /= bl
                let denom = max(0.5, simd_dot(bis, n1))
                let off = bis * (hw * min(1.8, 1.0 / denom))
                scratchLeft.append(cur + off)
                scratchRight.append(cur - off)
            } else {
                let off = n1 * hw
                scratchLeft.append(cur + off)
                scratchRight.append(cur - off)
            }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            emitQuad(scratchLeft[i], scratchLeft[j], scratchRight[j], scratchRight[i], packedColor: packedColor, clipToBody: false, out: &out)
        }
    }

    func emitPolyline(_ pts: [V2], closed: Bool, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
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
            let off = V2(-d.y / l * hw, d.x / l * hw)
            emitQuad(a + off, b + off, b - off, a - off, packedColor: packedColor, clipToBody: false, out: &out)
            emitDisc(center: b, radius: hw, use12Segs: false, packedColor: packedColor, clipToBody: false, out: &out)
        }
        if !closed {
            emitDisc(center: pts[0], radius: hw, use12Segs: false, packedColor: packedColor, clipToBody: false, out: &out)
        }
    }
}
