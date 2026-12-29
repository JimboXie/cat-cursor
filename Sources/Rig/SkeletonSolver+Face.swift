import Foundation
import simd

/// 颅骨表面投影值类型（语义化字段命名，替代闭包捕获零堆分配）
private struct FaceDecalProjector {
    let originX: Float, originY: Float, originZ: Float
    let tangentU: V3
    let tangentV: V3
    let invSX: Float, invSY: Float, invSZ: Float
    let invSX2: Float, invSY2: Float, invSZ2: Float
    let headPos: V3
    let headAxisX: V3, headAxisY: V3, headAxisZ: V3
    let headScale: Float
    let bias: Float
    let checkOcclusion: Bool

    @inline(__always)
    func project(_ offsetU: Float, _ offsetV: Float, solver: SkeletonSolver) -> SkeletonSolver.FaceDecalPt {
        var px = originX + tangentU.x * offsetU + tangentV.x * offsetV
        var py = originY + tangentU.y * offsetU + tangentV.y * offsetV
        var pz = originZ + tangentU.z * offsetU + tangentV.z * offsetV
        let tx = px * invSX, ty = py * invSY, tz = pz * invSZ
        let s = 1.0 / sqrt(tx * tx + ty * ty + tz * tz)
        px *= s; py *= s; pz *= s
        let nx = px * invSX2, ny = py * invSY2, nz = pz * invSZ2
        let nLen = simd_length(V3(nx, ny, nz))
        let ky = headAxisX.y * nx + headAxisY.y * ny + headAxisZ.y * nz
        let kz = headAxisX.z * nx + headAxisY.z * ny + headAxisZ.z * nz
        let wp = headPos + headAxisX * px + headAxisY * py + headAxisZ * pz
        let front = (ky * CatMath.sinElev + kz * CatMath.cosElev) / max(nLen, 1e-6) / headScale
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

/// 颅骨投影五官（眼/瞳/口腔/舌/尖牙）、额头加载圈（复用 Common `UnitCircleLUT` / `VectorPrimitives`）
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
            let ox = sa * invLen, oy = sb * invLen, oz = sc * invLen
            let rN = CatMath.nrm(V3(ox * invSX2, oy * invSY2, oz * invSZ2))
            let tU = CatMath.nrm(V3(rN.z, 0, -rN.x), fallback: V3(1, 0, 0))
            let tV = simd_cross(rN, tU)
            return FaceDecalProjector(
                originX: ox, originY: oy, originZ: oz, tangentU: tU, tangentV: tV,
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
                    VectorPrimitives.emitPolyline(scratchPoly, closed: true, width: lw, packedColor: packed, out: &out)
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
                        VectorPrimitives.emitPolyline(scratchPoly, closed: false, width: lw, packedColor: packed, out: &out)
                        scratchPoly.removeAll(keepingCapacity: true)
                    } else {
                        scratchPoly.removeAll(keepingCapacity: true)
                    }
                }
                if scratchPoly.count >= 2 {
                    VectorPrimitives.emitPolyline(scratchPoly, closed: false, width: lw, packedColor: packed, out: &out)
                }
            }
        }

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
                    VectorPrimitives.emitConvexFan(scratchPoly, packedColor: pPacked, out: &out)
                }
            }
            strokeDecal(scratchFaceDecals, closed: true, width: dim.eyeW * CatMath.lerp(1.0, 1.12, happy), color: strokeCol, useRibbon: true)
        }

        if coat.id.speciesId == .hamster {
            let dec = makeProjector(0, -0.2, bias: 0.4)
            SpeciesHamster.drawFace(pose: pose, coat: coat, scratch: speciesScratch, project: { dec.project($0, $1, solver: self) }, out: &out)
        } else if coat.id.speciesId == .rabbit {
            let dec = makeProjector(0, -0.17, bias: 0.4)
            SpeciesRabbit.drawFace(pose: pose, coat: coat, scratch: speciesScratch, project: { dec.project($0, $1, solver: self) }, out: &out)
        }

        let mOpen = coat.spec.mouthEnabled ? CatMath.clamp(pose.mouth.open, 0, 1.15) : 0
        if mOpen > 0.03 {
            let dec = makeProjector(0, -0.3, bias: 0.6)
            let visAlpha = CatMath.smoothstep(0.06, 0.24, dec.project(0, 0, solver: self).f)
            if visAlpha > 0.01 {
                let widthHalf = CatMath.lerp(2.8, 8.0, sqrt(min(1.0, mOpen)))
                let heightFull = 12.5 * mOpen
                let yBase: Float = 3.2
                let mouthTable = highDetail ? UnitCircleLUT.ring32 : UnitCircleLUT.ring22
                scratchPoly.removeAll(keepingCapacity: true)
                for cs in mouthTable {
                    let px = cs.x * widthHalf * (cs.y < 0 ? 1.0 - 0.1 * cs.y * cs.y : 1.0)
                    let py = yBase - 1.6 * mOpen + cs.y * (cs.y > 0 ? 2.2 * mOpen : heightFull)
                    let d = dec.project(px, py, solver: self)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let mc = VectorVertex.packColor(V4(coat.mouth.x, coat.mouth.y, coat.mouth.z, visAlpha))
                    VectorPrimitives.emitConvexFan(scratchPoly, packedColor: mc, out: &out)
                }
                scratchPoly.removeAll(keepingCapacity: true)
                for cs in mouthTable {
                    let px = cs.x * widthHalf * 0.62
                    let py = yBase - 1.6 * mOpen - heightFull * 0.72 + cs.y * heightFull * (cs.y > 0 ? 0.26 : 0.2)
                    let d = dec.project(px, py, solver: self)
                    if d.ok { scratchPoly.append(V2(d.u, d.v)) }
                }
                if scratchPoly.count >= 3 {
                    let tc = VectorVertex.packColor(V4(GlobalPalette.tongue.x, GlobalPalette.tongue.y, GlobalPalette.tongue.z, visAlpha))
                    VectorPrimitives.emitConvexFan(scratchPoly, packedColor: tc, out: &out)
                }
                if mOpen > 0.35 {
                    let wc = VectorVertex.packColor(V4(1, 1, 1, visAlpha))
                    for sideIdx in 0..<2 {
                        let sgn: Float = sideIdx == 0 ? 1.0 : -1.0
                        let p0 = dec.project(sgn * widthHalf * 0.74, yBase - 0.5 * mOpen, solver: self)
                        let p1 = dec.project(sgn * widthHalf * 0.34, yBase + 0.3 * mOpen, solver: self)
                        let p2 = dec.project(sgn * widthHalf * 0.52, yBase - 4.2 * mOpen, solver: self)
                        if p0.ok && p1.ok && p2.ok {
                            VectorPrimitives.emitTri(V2(p0.u, p0.v), V2(p1.u, p1.v), V2(p2.u, p2.v), packedColor: wc, out: &out)
                        }
                    }
                }
            }
        }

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
                    let along = wR + cap.ua * halfSeg + cap.c * capR
                    let perp = cap.s * capR
                    let pt = dec.project(-(sn * along) - cs * perp, cs * along - sn * perp, solver: self)
                    scratchPoly.append(V2(pt.u, pt.v))
                }
                VectorPrimitives.emitConvexFan(scratchPoly, packedColor: packed, out: &out)
            }
        }
    }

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
            VectorPrimitives.emitQuad(scratchLeft[i], scratchLeft[j], scratchRight[j], scratchRight[i], packedColor: packedColor, out: &out)
        }
    }
}
