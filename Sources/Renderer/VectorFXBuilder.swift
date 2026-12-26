import Foundation
import simd

/// 点击热点扩散圆环（在猫脚底/光标处以逻辑坐标绘制）
struct HitRingEffect {
    var localPos: V2
    /// 0..1 进度（0.5s 消散）
    var progress: Float
    var radiusScale: Float = 1.0
}

/// 供特效构建使用的骨骼锚点
struct FXAnchors {
    var rootY: Float
    var headPos: V3
    var headAxisZ: V3
    var chestPos: V3
    var pelvisPos: V3
    var footFL: V3
    var footFR: V3
    var forwardDir: V3
}

/// 可复用特效临时数组容器（挂载在单个 `SkeletonSolver` 实例内，热路径零堆分配且线程安全）
struct VectorFXScratch {
    var stars: [V3] = []
    var polyA: [V2] = []
    var polyB: [V2] = []
    var left: [V2] = []
    var right: [V2] = []

    init() {
        stars.reserveCapacity(5)
        polyA.reserveCapacity(52)
        polyB.reserveCapacity(52)
        left.reserveCapacity(52)
        right.reserveCapacity(52)
    }
}

/// 前后层矢量特效构建器（全部打包为 16B `VectorVertex` 并复用 scratch 与单位圆查表）
enum VectorFXBuilder {
    private static let ink = GlobalPalette.ink
    private static let sticker = GlobalPalette.sticker
    private static let amber = GlobalPalette.amber
    private static let grey = GlobalPalette.grey
    private static let zzzCol = CatMath.colorFromHex("#3A3A3A")
    private static let impactCol = CatMath.colorFromHex("#2B2B2B")
    private static let white = GlobalPalette.white

    private struct Glyph {
        let width: Float
        let strokes: [[V2]]
    }

    private static let glyphs: [Character: Glyph] = [
        "M": Glyph(width: 10.6, strokes: [[V2(0.2, 10.3), V2(0.9, 0.1), V2(4.7, 6.6), V2(8.5, -0.3), V2(9.5, 10.0)]]),
        "E": Glyph(width: 6.6,  strokes: [[V2(6.3, 0.2), V2(0.5, 0.0), V2(0.0, 9.8), V2(6.6, 10.1)], [V2(-0.3, 5.1), V2(5.3, 4.6)]]),
        "O": Glyph(width: 9.4,  strokes: [[V2(5.4, -0.2), V2(1.5, 0.9), V2(-0.1, 5.2), V2(1.8, 9.4), V2(5.2, 10.1), V2(8.8, 8.0), V2(9.3, 4.0), V2(7.3, 0.6), V2(4.0, 0.1)]]),
        "W": Glyph(width: 12.0, strokes: [[V2(0.0, -0.2), V2(2.8, 10.1), V2(6.0, 2.6), V2(8.9, 9.8), V2(12.1, -0.6)]]),
        "!": Glyph(width: 1.2,  strokes: [[V2(0.9, -0.9), V2(0.4, 6.3)], [V2(0.1, 9.7), V2(0.4, 10.0)]]),
    ]

    private static let letterTilt: [(Float, Float)] = [(-7, 0.7), (4, -0.8), (-3, 0.5), (6, -0.3), (9, -0.9)]
    private static let starAngles: [V2] = (0..<10).map { d in
        let ang = -.pi * 0.5 + Float(d) * .pi / 5.0
        return V2(cos(ang), sin(ang))
    }

    private static func noise(_ seed: Float) -> Float {
        let q = sin(seed * 127.1 + 3.7) * 43758.5453
        return (q - floor(q)) * 2.0 - 1.0
    }

    static func build(
        pose: CatPose,
        anchors: FXAnchors,
        headScale: Float,
        viewBounds: V4,
        hitRings: [HitRingEffect],
        scratch: inout VectorFXScratch,
        backOut: inout [VectorVertex],
        frontOut: inout [VectorVertex]
    ) {
        let fx = pose.fx
        let phase = fx.phase - floor(fx.phase)
        let headP = CatMath.project22(anchors.headPos)

        // 0. 点击扩散圆环（使用 ring24 查表）
        for ring in hitRings {
            let p = CatMath.clamp(ring.progress, 0, 1)
            let ease = 1.0 - pow(1.0 - p, 2.2)
            let rX = (8.0 + 34.0 * ease) * ring.radiusScale
            let rY = rX * CatMath.sinElev * 1.15
            let a = (1.0 - p)
            if a > 0.02 {
                let fillPacked = VectorVertex.packColor(V4(0, 0, 0, 0.07 * a))
                let strokePacked = VectorVertex.packColor(V4(sticker.x, sticker.y, sticker.z, 0.85 * a))
                emitEllipse24(center: ring.localPos, rx: rX, ry: rY, packedColor: fillPacked, out: &backOut)
                emitEllipseStroke24(center: ring.localPos, rx: rX, ry: rY, width: 2.2 * (1.0 - 0.35 * p), packedColor: strokePacked, out: &backOut)
            }
        }

        let hasAny = fx.zzz > 0.01 || fx.hearts > 0.01 || fx.stars > 0.01 || fx.impactL > 0.01 || fx.impactR > 0.01 || fx.purr > 0.01 || fx.meow > 0.01
        guard hasAny else { return }

        // 1. 3D 环绕头顶黄星
        if fx.stars > 0.01 {
            let rad = 24.0 * (0.7 + 0.3 * fx.stars)
            let yH = anchors.headPos.y + 40.0
            scratch.stars.removeAll(keepingCapacity: true)
            for i in 0..<5 {
                let s = (Float(i) / 5.0 + phase) * CatMath.tau
                scratch.stars.append(V3(anchors.headPos.x + cos(s) * rad, yH + 1.5 * sin(s * 2.0), anchors.headPos.z + sin(s) * rad))
            }
            scratch.stars.sort { $0.z < $1.z }
            let alpha = CatMath.clamp(fx.stars * 1.5, 0, 1)
            let fillCol = VectorVertex.packColor(V4(amber.x, amber.y, amber.z, alpha))
            let rimCol = VectorVertex.packColor(V4(sticker.x, sticker.y, sticker.z, alpha))
            for st in scratch.stars {
                let sp = CatMath.project22(st)
                let m = 4.1 * (0.85 + 0.15 * (st.z - anchors.headPos.z) / max(rad, 1.0)) * CatMath.lerp(0.4, 1.0, fx.stars)
                scratch.polyA.removeAll(keepingCapacity: true)
                for d in 0..<10 {
                    let k = (d & 1) != 0 ? m * 0.52 : m
                    scratch.polyA.append(V2(sp.x, sp.y) + starAngles[d] * k)
                }
                if st.z < anchors.headPos.z {
                    emitPolyline(scratch.polyA, closed: true, width: 2.6, packedColor: rimCol, out: &backOut)
                    emitStarFan(center: V2(sp.x, sp.y), pts: scratch.polyA, packedColor: fillCol, out: &backOut)
                } else {
                    emitPolyline(scratch.polyA, closed: true, width: 2.6, packedColor: rimCol, out: &frontOut)
                    emitStarFan(center: V2(sp.x, sp.y), pts: scratch.polyA, packedColor: fillCol, out: &frontOut)
                }
            }
        }

        // 2. 呼噜波纹
        if fx.purr > 0.01 {
            let b = CatMath.project22(CatMath.lerpV(anchors.chestPos, anchors.headPos, 0.15))
            let leftX = min(anchors.pelvisPos.x - 17, anchors.chestPos.x - 18, headP.x - 24)
            let rightX = max(anchors.pelvisPos.x + 17, anchors.chestPos.x + 18, headP.x + 24)
            for sgn in [Float(-1.0), 1.0] {
                for u in 0..<3 {
                    let m = (phase * 2.0 + Float(u) / 3.0) - floor(phase * 2.0 + Float(u) / 3.0)
                    let d = 29.0 + m * 11.0
                    let a = CatMath.smoothstep(0, 0.25, m) * (1.0 - CatMath.smoothstep(0.55, 1.0, m)) * fx.purr
                    if a < 0.02 { continue }
                    let cx = sgn > 0 ? rightX - 24 : leftX + 24
                    let startA: Float = sgn > 0 ? -0.3 : .pi - 0.3
                    let endA: Float = sgn > 0 ? 0.3 : .pi + 0.3
                    let col = VectorVertex.packColor(V4(grey.x, grey.y, grey.z, a))
                    emitArcStroke(center: V2(cx, b.y), radius: d, startAngle: startA, endAngle: endA, width: 1.5, segments: 10, packedColor: col, out: &backOut)
                }
            }
        }

        // 3. 拍击放射冲击线
        let impL = fx.impactL
        let impR = fx.impactR
        let both = impL > 0.01 && impR > 0.01
        let forwardFront = anchors.forwardDir.z > 0.1
        if impL > 0.01 || impR > 0.01 {
            let yawBase = atan2(anchors.forwardDir.x, anchors.forwardDir.z)
            func emitImpact(val: Float, anchor: V3) {
                guard val > 0.01 else { return }
                let a = CatMath.clamp(val * 1.8, 0, 1)
                let e = (both ? 17.0 : 11.0) + (1.0 - val) * 7.0
                let sLen = (3.0 + 5.0 * val) * (both ? 1.15 : 1.0)
                let rimCol = VectorVertex.packColor(V4(sticker.x, sticker.y, sticker.z, a))
                let lineCol = VectorVertex.packColor(V4(impactCol.x, impactCol.y, impactCol.z, a))
                for layer in 0..<2 {
                    let lw: Float = layer == 0 ? 4.4 : 2.0
                    let col = layer == 0 ? rimCol : lineCol
                    for d in -2...2 {
                        let u = yawBase + Float(d) * 0.62
                        let k: Float = (d & 1) != 0 ? 0.6 : 1.0
                        let su = sin(u), cu = cos(u)
                        let p0 = V2(anchor.x + su * e, (anchor.z + cu * e) * CatMath.sinElev - anchors.rootY * CatMath.cosElev)
                        let p1 = V2(anchor.x + su * (e + sLen * k), (anchor.z + cu * (e + sLen * k)) * CatMath.sinElev - anchors.rootY * CatMath.cosElev)
                        if forwardFront {
                            emitSegment(p0, p1, width: lw, packedColor: col, out: &frontOut)
                        } else {
                            emitSegment(p0, p1, width: lw, packedColor: col, out: &backOut)
                        }
                    }
                }
            }
            if both {
                emitImpact(val: max(impL, impR), anchor: CatMath.lerpV(anchors.footFL, anchors.footFR, 0.5))
            } else {
                emitImpact(val: impL, anchor: anchors.footFL)
                emitImpact(val: impR, anchor: anchors.footFR)
            }
        }

        // 4. 手绘 Z z
        if fx.zzz > 0.01 {
            for b in 0..<3 {
                let q = (phase + Float(b) / 3.0) - floor(phase + Float(b) / 3.0)
                let a = CatMath.smoothstep(0, 0.18, q) * (1.0 - CatMath.smoothstep(0.72, 1.0, q)) * fx.zzz
                if a < 0.02 { continue }
                let sz = CatMath.lerp(2.4, 5.4, q)
                let cx = headP.x + 17.0 + q * 17.0 + sin(q * 7.0) * 2.2
                let cy = headP.y - 20.0 - q * 30.0
                let rot = -0.14 + 0.1 * sin(q * 6.0)
                let cr = cos(rot), sr = sin(rot)
                @inline(__always)
                func xform(_ lx: Float, _ ly: Float) -> V2 {
                    V2(cx + lx * cr - ly * sr, cy + lx * sr + ly * cr)
                }
                let p0 = xform(-sz * 0.8, -sz)
                let p1 = xform(sz * 0.8, -sz)
                let p2 = xform(-sz * 0.8, sz)
                let p3 = xform(sz * 0.8, sz)
                let lw = CatMath.lerp(1.5, 2.2, q)
                let rimCol = VectorVertex.packColor(V4(sticker.x, sticker.y, sticker.z, a))
                let fgCol = VectorVertex.packColor(V4(zzzCol.x, zzzCol.y, zzzCol.z, a))
                emitSegment(p0, p1, width: lw + 2.6, packedColor: rimCol, out: &frontOut)
                emitSegment(p1, p2, width: lw + 2.6, packedColor: rimCol, out: &frontOut)
                emitSegment(p2, p3, width: lw + 2.6, packedColor: rimCol, out: &frontOut)
                emitSegment(p0, p1, width: lw, packedColor: fgCol, out: &frontOut)
                emitSegment(p1, p2, width: lw, packedColor: fgCol, out: &frontOut)
                emitSegment(p2, p3, width: lw, packedColor: fgCol, out: &frontOut)
            }
        }

        // 5. 黄色爱心（复用 scratch.polyA）
        if fx.hearts > 0.01 {
            for b in 0..<3 {
                let q = (phase + Float(b) / 3.0) - floor(phase + Float(b) / 3.0)
                let a = CatMath.smoothstep(0, 0.15, q) * (1.0 - CatMath.smoothstep(0.7, 1.0, q)) * fx.hearts
                if a < 0.02 { continue }
                let side: Float = (b == 1) ? -1.0 : 1.0
                let sc = CatMath.lerp(2.6, 4.8, CatMath.smoothstep(0, 0.5, q))
                let cx = headP.x + side * (22.0 + 9.0 * q + 2.5 * sin(q * 9.0 + Float(b)))
                let cy = headP.y - 14.0 - q * 32.0
                let rot = 0.16 * sin(q * 8.0 + Float(b))
                let cr = cos(rot), sr = sin(rot)
                scratch.polyA.removeAll(keepingCapacity: true)
                func addCubic(_ p0: V2, _ p1: V2, _ p2: V2, _ p3: V2, _ steps: Int) {
                    for i in 1...steps {
                        let t = Float(i) / Float(steps)
                        let u = 1.0 - t
                        let lp = p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t)
                        let sp = lp * sc
                        scratch.polyA.append(V2(cx + sp.x * cr - sp.y * sr, cy + sp.x * sr + sp.y * cr))
                    }
                }
                addCubic(V2(0, 1), V2(-1.5, -0.05), V2(-1.15, -1.15), V2(-0.5, -1.05), 6)
                addCubic(V2(-0.5, -1.05), V2(-0.2, -1), V2(0, -0.75), V2(0, -0.5), 4)
                addCubic(V2(0, -0.5), V2(0, -0.75), V2(0.2, -1), V2(0.5, -1.05), 4)
                addCubic(V2(0.5, -1.05), V2(1.15, -1.15), V2(1.5, -0.05), V2(0, 1), 6)

                let rimCol = VectorVertex.packColor(V4(sticker.x, sticker.y, sticker.z, a))
                let fillCol = VectorVertex.packColor(V4(amber.x, amber.y, amber.z, a))
                emitPolyline(scratch.polyA, closed: true, width: 2.6, packedColor: rimCol, out: &frontOut)
                emitStarFan(center: V2(cx, cy - 0.15 * sc), pts: scratch.polyA, packedColor: fillCol, out: &frontOut)
            }
        }

        // 6. 手绘抖动 MEOW! 对话气泡
        if fx.meow > 0.01 {
            buildMeowBubble(
                fx: fx,
                headP: V2(headP.x, headP.y),
                headAxisZ: anchors.headAxisZ,
                headScale: headScale,
                viewBounds: viewBounds,
                scratch: &scratch,
                out: &frontOut
            )
        }
    }

    private static func buildMeowBubble(
        fx: CatPose.FXState,
        headP: V2,
        headAxisZ: V3,
        headScale: Float,
        viewBounds: V4,
        scratch: inout VectorFXScratch,
        out: inout [VectorVertex]
    ) {
        let loud = CatMath.clamp(fx.loud, 0, 1)
        let meow = CatMath.clamp(fx.meow, 0, 1)
        let alpha = CatMath.smoothstep(0.05, 0.4, meow)
        guard alpha > 0.01 else { return }

        let word = loud > 0.5 ? "MEOW!" : "MEOW"
        let spacing: Float = 3.1
        let boilSeed = fx.boil * 31.0
        let sc = CatMath.lerp(0.72, 1.0, loud) * CatMath.lerp(0.35, 1.0, meow)

        var textW: Float = -spacing
        for ch in word {
            textW += (glyphs[ch]?.width ?? 8.0) + spacing
        }
        let rx = (textW * 0.5 + 10.5) * sc
        let ry = 13.6 * sc
        let sideOffset = CatMath.clamp(headAxisZ.x / max(headScale, 0.1) * 1.5, -1, 1)
        var cx = headP.x + sideOffset * 24.0
        var cy = headP.y - 53.5 - 4.0 * loud

        cx = CatMath.clamp(cx, viewBounds.x + rx + 5.0, viewBounds.z - rx - 5.0)
        cy = CatMath.clamp(cy, viewBounds.y + ry + 4.5, viewBounds.w - ry)

        let whiteCol = VectorVertex.packColor(V4(white.x, white.y, white.z, alpha))
        let inkCol = VectorVertex.packColor(V4(ink.x, ink.y, ink.z, alpha))

        func drawBlob(bx: Float, by: Float, brx: Float, bry: Float, phase: Float, wob: Float, gap: Float, lineW: Float) {
            let isMain = brx > 9.0 * sc
            let steps = isMain ? 48 : 20
            let hPow: Float = isMain ? 0.86 : 1.0
            let startA: Float = -2.2

            @inline(__always)
            func samplePt(_ ang: Float) -> V2 {
                let ca = cos(ang), sa = sin(ang)
                let o = 1.0 + wob * (sin(2 * ang + phase) * 0.5 + sin(3 * ang + phase * 1.7) * 0.35 + sin(5 * ang + phase * 2.3) * 0.18)
                let px = (ca >= 0 ? 1.0 : -1.0) * pow(abs(ca), hPow) * brx * o
                let py = (sa >= 0 ? 1.0 : -1.0) * pow(abs(sa), hPow) * bry * o
                return V2(bx + px, by + py)
            }

            scratch.polyA.removeAll(keepingCapacity: true)
            for i in 0..<steps {
                scratch.polyA.append(samplePt(startA + Float(i) / Float(steps) * CatMath.tau))
            }
            if !isMain {
                emitPolyline(scratch.polyA, closed: true, width: lineW + 3.0 * sc, packedColor: whiteCol, out: &out)
            }
            emitStarFan(center: V2(bx, by), pts: scratch.polyA, packedColor: whiteCol, out: &out)

            scratch.polyB.removeAll(keepingCapacity: true)
            for i in 0...steps {
                let u = Float(i) / Float(steps)
                let pt = samplePt(startA + u * (CatMath.tau + gap))
                let flair = 1.0 + wob * 1.5 * (CatMath.smoothstep(0.8, 1.0, u) - CatMath.smoothstep(0.86, 1.0, 1.0 - u) * 0.5)
                scratch.polyB.append(V2(bx + (pt.x - bx) * flair, by + (pt.y - by) * flair))
            }
            emitVariablePolyline(scratch.polyB, widthAt: { u in
                lineW * (0.8 + 0.3 * sin(u * 9.0 + phase) * sin(u * 4.0 + 1.0)) * (0.45 + 0.55 * CatMath.smoothstep(0, 0.09, min(u, 1.0 - u)))
            }, packedColor: inkCol, scratch: &scratch, out: &out)
        }

        let iX = headP.x + sideOffset * 5.0
        let eX = cx + CatMath.clamp((iX - cx) * 0.55, -rx * 0.62, rx * 0.62)
        let normRatio = CatMath.clamp((eX - cx) / max(rx, 1.0), -0.98, 0.98)
        let sDrop = ry * sqrt(max(0, 1.0 - normRatio * normRatio)) + 1.2 * sc
        let uOff = CatMath.clamp(iX - eX, -8.0, 8.0) * sc

        drawBlob(bx: eX + uOff * 0.35, by: cy + sDrop + 4.6 * sc, brx: 3.9 * sc, bry: 3.0 * sc, phase: 1.3 + boilSeed, wob: 0.1, gap: 0.4, lineW: 1.7 * sc)
        drawBlob(bx: eX + uOff,        by: cy + sDrop + 11.2 * sc, brx: 2.2 * sc, bry: 1.8 * sc, phase: 4.1 + boilSeed, wob: 0.1, gap: 0.4, lineW: 1.4 * sc)
        drawBlob(bx: cx,               by: cy,                     brx: rx,       bry: ry,       phase: 0.6 + boilSeed * 0.4, wob: 0.045, gap: 0.3, lineW: 3.0 * sc)

        var cursorX = cx - textW * 0.5 * sc
        for (uIdx, ch) in word.enumerated() {
            guard let g = glyphs[ch] else { continue }
            let tilt = letterTilt[uIdx % letterTilt.count]
            let ang = (tilt.0 + 1.6 * noise(Float(uIdx) + boilSeed)) * CatMath.deg
            let ca = cos(ang), sa = sin(ang)
            let midX = cursorX + g.width * 0.5 * sc
            let baseY = cy + tilt.1 * sc

            for (oIdx, stroke) in g.strokes.enumerated() {
                scratch.polyA.removeAll(keepingCapacity: true)
                for (pIdx, pt) in stroke.enumerated() {
                    let seed = Float(uIdx * 40 + oIdx * 9 + pIdx) + boilSeed
                    let tx = (pt.x - g.width * 0.5 + noise(seed) * 0.32) * sc
                    let ty = (pt.y - 5.0 + noise(seed + 0.5) * 0.32) * sc
                    scratch.polyA.append(V2(midX + tx * ca - ty * sa, baseY + tx * sa + ty * ca))
                }
                let lw = (2.45 + 0.35 * noise(Float(uIdx * 3 + oIdx))) * sc
                emitPolyline(scratch.polyA, closed: false, width: lw, packedColor: inkCol, out: &out)
            }
            cursorX += (g.width + spacing) * sc
        }
    }

    // MARK: - 16B 矢量图元生成工具

    @inline(__always)
    private static func emitTri(_ a: V2, _ b: V2, _ c: V2, packedColor: UInt32, out: inout [VectorVertex]) {
        out.append(VectorVertex(pos: a, packedColor: packedColor, clipToBody: false))
        out.append(VectorVertex(pos: b, packedColor: packedColor, clipToBody: false))
        out.append(VectorVertex(pos: c, packedColor: packedColor, clipToBody: false))
    }

    @inline(__always)
    private static func emitQuad(_ a: V2, _ b: V2, _ c: V2, _ d: V2, packedColor: UInt32, out: inout [VectorVertex]) {
        emitTri(a, b, c, packedColor: packedColor, out: &out)
        emitTri(a, c, d, packedColor: packedColor, out: &out)
    }

    private static func emitStarFan(center: V2, pts: [V2], packedColor: UInt32, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        for i in 0..<pts.count {
            emitTri(center, pts[i], pts[(i + 1) % pts.count], packedColor: packedColor, out: &out)
        }
    }

    private static func emitDisc6(center: V2, radius: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        guard radius > 0.05 else { return }
        let lut = UnitCircleLUT.ring6
        for i in 0..<6 {
            emitTri(center, center + lut[i] * radius, center + lut[(i + 1) % 6] * radius, packedColor: packedColor, out: &out)
        }
    }

    private static func emitEllipse24(center: V2, rx: Float, ry: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let lut = UnitCircleLUT.ring24
        for i in 0..<24 {
            let u0 = lut[i], u1 = lut[(i + 1) % 24]
            emitTri(center, center + V2(u0.x * rx, u0.y * ry), center + V2(u1.x * rx, u1.y * ry), packedColor: packedColor, out: &out)
        }
    }

    private static func emitSegment(_ a: V2, _ b: V2, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let hw = width * 0.5
        let d = b - a
        let l = simd_length(d)
        if l < 1e-4 {
            emitDisc6(center: a, radius: hw, packedColor: packedColor, out: &out)
            return
        }
        let off = V2(-d.y / l * hw, d.x / l * hw)
        emitQuad(a + off, b + off, b - off, a - off, packedColor: packedColor, out: &out)
        emitDisc6(center: a, radius: hw, packedColor: packedColor, out: &out)
        emitDisc6(center: b, radius: hw, packedColor: packedColor, out: &out)
    }

    private static func emitEllipseStroke24(center: V2, rx: Float, ry: Float, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let hw = width * 0.5
        let lut = UnitCircleLUT.ring24
        var prev = center + V2(lut[0].x * rx, lut[0].y * ry)
        for i in 1...24 {
            let u = lut[i % 24]
            let cur = center + V2(u.x * rx, u.y * ry)
            let d = cur - prev
            let l = simd_length(d)
            if l >= 1e-4 {
                let off = V2(-d.y / l * hw, d.x / l * hw)
                emitQuad(prev + off, cur + off, cur - off, prev - off, packedColor: packedColor, out: &out)
                emitDisc6(center: cur, radius: hw, packedColor: packedColor, out: &out)
            }
            prev = cur
        }
    }

    private static func emitArcStroke(center: V2, radius: Float, startAngle: Float, endAngle: Float, width: Float, segments: Int, packedColor: UInt32, out: inout [VectorVertex]) {
        guard segments >= 1 else { return }
        let hw = width * 0.5
        var prev = center + V2(cos(startAngle), sin(startAngle)) * radius
        emitDisc6(center: prev, radius: hw, packedColor: packedColor, out: &out)
        for i in 1...segments {
            let a = CatMath.lerp(startAngle, endAngle, Float(i) / Float(segments))
            let cur = center + V2(cos(a), sin(a)) * radius
            let d = cur - prev
            let l = simd_length(d)
            if l >= 1e-4 {
                let off = V2(-d.y / l * hw, d.x / l * hw)
                emitQuad(prev + off, cur + off, cur - off, prev - off, packedColor: packedColor, out: &out)
                emitDisc6(center: cur, radius: hw, packedColor: packedColor, out: &out)
            }
            prev = cur
        }
    }

    private static func emitPolyline(_ pts: [V2], closed: Bool, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let n = pts.count
        guard n >= 2 else { return }
        let hw = width * 0.5
        let segs = closed ? n : n - 1
        for i in 0..<segs {
            let a = pts[i], b = pts[(i + 1) % n]
            let d = b - a
            let l = simd_length(d)
            if l < 1e-4 { continue }
            let off = V2(-d.y / l * hw, d.x / l * hw)
            emitQuad(a + off, b + off, b - off, a - off, packedColor: packedColor, out: &out)
            emitDisc6(center: b, radius: hw, packedColor: packedColor, out: &out)
        }
        if !closed {
            emitDisc6(center: pts[0], radius: hw, packedColor: packedColor, out: &out)
        }
    }

    private static func emitVariablePolyline(_ pts: [V2], widthAt: (Float) -> Float, packedColor: UInt32, scratch: inout VectorFXScratch, out: inout [VectorVertex]) {
        let n = pts.count
        guard n >= 2 else { return }
        scratch.left.removeAll(keepingCapacity: true)
        scratch.right.removeAll(keepingCapacity: true)
        for i in 0..<n {
            let prev = pts[max(0, i - 1)]
            let next = pts[min(n - 1, i + 1)]
            let d = next - prev
            let l = max(1e-4, simd_length(d))
            let hw = widthAt(Float(i) / Float(n - 1)) * 0.5
            let off = V2(-d.y / l * hw, d.x / l * hw)
            scratch.left.append(pts[i] + off)
            scratch.right.append(pts[i] - off)
        }
        for i in 0..<(n - 1) {
            emitQuad(scratch.left[i], scratch.left[i + 1], scratch.right[i + 1], scratch.right[i], packedColor: packedColor, out: &out)
        }
        emitDisc6(center: pts[0], radius: widthAt(0) * 0.5, packedColor: packedColor, out: &out)
        emitDisc6(center: pts[n - 1], radius: widthAt(1) * 0.5, packedColor: packedColor, out: &out)
    }
}
