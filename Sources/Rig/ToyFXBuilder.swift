import Foundation
import simd

/// 16 套物种专属挂机玩具矢量构建器（4 动作骨架 × 猫/犬/仓鼠/灰兔）
/// - 复用 VectorPrimitives、UnitCircleLUT 与 VectorFXScratch，零每帧堆分配
/// - 统一贴纸白边画风 (#F6F6F3)，按 3D 深度自动分流至 backOut / frontOut
/// - 严格约束运动包络与视口内缩边距，适配桌面 260×260 与预览窗 192pt 高度防硬切
enum ToyFXBuilder {
    private static let sticker = GlobalPalette.sticker
    private static let ink = CatMath.colorFromHex("#1E1E1E")
    private static let shadowCol = V4(0, 0, 0, 0.14)
    private static let white = CatMath.colorFromHex("#FAFAF7")

    // 道具专属色板
    private static let mouseGrey = CatMath.colorFromHex("#9BA1A8")
    private static let mouseDark = CatMath.colorFromHex("#6B7078")
    private static let pink = CatMath.colorFromHex("#F2A2B0")
    private static let gold = CatMath.colorFromHex("#F2C14E")
    private static let tennisGreen = CatMath.colorFromHex("#C6E64E")
    private static let seedBrown = CatMath.colorFromHex("#6A4B38")
    private static let seedCream = CatMath.colorFromHex("#F2E4C8")
    private static let carrotOrange = CatMath.colorFromHex("#F28A30")
    private static let carrotDark = CatMath.colorFromHex("#C9651B")
    private static let leafGreen = CatMath.colorFromHex("#62B86A")
    private static let featherCoral = CatMath.colorFromHex("#EE6C6C")
    private static let frisbeeBlue = CatMath.colorFromHex("#4AA3DF")
    private static let wheatGold = CatMath.colorFromHex("#E6B94D")
    private static let stemBrown = CatMath.colorFromHex("#8A623F")
    private static let fishBlue = CatMath.colorFromHex("#63A4D6")
    private static let fishBelly = CatMath.colorFromHex("#D6EAF8")
    private static let boneCream = CatMath.colorFromHex("#F3ECE0")
    private static let walnutBrown = CatMath.colorFromHex("#A56E44")
    private static let walnutDark = CatMath.colorFromHex("#6D4326")
    private static let yarnAmber = GlobalPalette.amber
    private static let ballRed = CatMath.colorFromHex("#E45B5B")
    private static let ballBlue = CatMath.colorFromHex("#4C8CE0")
    private static let berryRed = CatMath.colorFromHex("#D94A5A")
    private static let puffPink = CatMath.colorFromHex("#F7D8DE")
    private static let cordCol = CatMath.colorFromHex("#4A4A4A")

    private static func frac(_ x: Float) -> Float { x - floor(x) }

    /// 局部 (lx, ly, lz) -> 世界 3D 坐标（与 RootFrame 纯 yaw 旋转完全等价）
    @inline(__always)
    private static func localToWorld(_ local: V3, heading: Float) -> V3 {
        let ch = cos(heading)
        let sh = sin(heading)
        return V3(local.x * ch + local.z * sh, local.y, -local.x * sh + local.z * ch)
    }

    @inline(__always)
    private static func clampToView(_ p: V2, viewBounds: V4, pad: Float = 14.0) -> V2 {
        let minX = viewBounds.x + pad
        let maxX = viewBounds.z - pad
        let minY = viewBounds.y + pad
        let maxY = viewBounds.w - pad
        return V2(
            minX <= maxX ? CatMath.clamp(p.x, minX, maxX) : (viewBounds.x + viewBounds.z) * 0.5,
            minY <= maxY ? CatMath.clamp(p.y, minY, maxY) : (viewBounds.y + viewBounds.w) * 0.5
        )
    }

    static func build(
        play: PlayRenderState,
        species: AnimalSpeciesId,
        anchors: FXAnchors,
        viewBounds: V4,
        scratch: inout VectorFXScratch,
        backOut: inout [VectorVertex],
        frontOut: inout [VectorVertex]
    ) {
        let show = CatMath.smoothstep(0.0, 1.0, CatMath.clamp(play.show, 0.0, 1.0))
        guard show > 0.01 else { return }

        let dur = play.toy.cycleDuration
        let t = frac(play.time / dur) * dur
        let h = play.heading
        let bodyDepth = CatMath.project22(anchors.chestPos).depth

        var localPos = V3(0, 7, 40)
        var rot: Float = 0
        var forceFront = false
        var showShadow = true
        var showCord = false

        switch play.toy {
        case .pounce:
            if t < 2.6 {
                let scur = sin(t * 2.5) * 14.0
                localPos = V3(scur, 6.5 + abs(sin(t * 7.0)) * 2.0, 42.0 + sin(t * 1.6) * 3.0)
                rot = 0.25 * cos(t * 2.5)
            } else if t < 2.95 {
                localPos = V3(sin(2.6 * 2.5) * 14.0 * (1.0 - (t - 2.6) / 0.35), 6.5, 42.0)
                rot = 0
            } else if t < 4.6 {
                let jitter = sin((t - 2.95) * 20.0) * 1.5
                localPos = V3(jitter, 6.0, 43.0)
                rot = 0.14 * sin((t - 2.95) * 16.0)
                forceFront = true
            } else {
                let u = (t - 4.6) / 0.8
                let hop = sin(u * .pi)
                localPos = V3(u * 6.0, 6.5 + 10.0 * hop, 42.0)
                rot = 0.3 * hop
            }
        case .bat:
            let beat = Int(floor(t))
            let u = t - Float(beat)
            let sway = sin(t * 2.1)
            let dip: Float = (beat == 3) ? (sin(u * .pi) * 10.0) : (sin(u * .pi) * 4.0)
            // 悬在头顶偏前上方（离胸口与双眼留开距离），避免贴在胸前遮挡
            localPos = V3(18.0 * sway + 10.0, max(82.0, 96.0 - dip), 42.0)
            rot = 0.28 * sway
            showShadow = false
            showCord = (species == .cat || species == .hamster)
            forceFront = true
        case .kick:
            if t < 1.8 {
                let bounce = abs(sin(t * 7.5)) * 6.5
                localPos = V3(sin(t * 3.7) * 6.0, 7.5 + bounce, 39.0)
                rot = 0.3 * sin(t * 7.5)
            } else if t < 2.25 {
                let u = CatMath.smoothstep(1.8, 2.25, t)
                localPos = V3(0, CatMath.lerp(7.5, 26.0, u), CatMath.lerp(39.0, 14.0, u))
                rot = CatMath.lerp(0, 0.35, u)
                forceFront = true
            } else if t < 5.2 {
                let vib = sin(t * 14.0)
                localPos = V3(2.2 * vib, 26.0 + abs(vib) * 2.4, 14.0)
                rot = 0.35 + 0.16 * vib
                forceFront = true
                showShadow = false
            } else {
                let u = CatMath.smoothstep(5.2, 6.0, t)
                localPos = V3(0, CatMath.lerp(26.0, 7.5, u), CatMath.lerp(14.0, 39.0, u))
                rot = CatMath.lerp(0.35, 0, u)
                forceFront = true
            }
        case .bounce:
            if t < 3.0 {
                let beat = Int(floor(t / 0.75))
                let u = (t - Float(beat) * 0.75) / 0.75
                let dir: Float = (beat % 2 == 0) ? -1.0 : 1.0
                let x = CatMath.lerp(-14.0 * dir, 14.0 * dir, CatMath.smoothstep(0.0, 1.0, u))
                let hop = sin(u * .pi) * 5.0
                localPos = V3(x, 8.0 + hop, 38.0)
                rot = t * 5.5 * dir
            } else {
                let u = (t - 3.0) / 1.5
                let yArc: Float
                if u < 0.72 {
                    let k = u / 0.72
                    yArc = 8.0 + 72.0 * sin(k * .pi)
                } else {
                    let k = (u - 0.72) / 0.28
                    yArc = 8.0 + 18.0 * sin(k * .pi)
                }
                // 高弹时推向斜前上方视线空白处，绝不遮挡双耳与眼睛
                localPos = V3(-16.0 * sin(u * .pi), yArc, 44.0 + 6.0 * sin(u * .pi))
                rot = 3.0 * 5.5 + u * 9.0
                forceFront = u > 0.15 && u < 0.85
            }
        }

        // 将玩具中心投影至 2D 并夹紧在视口安全盒内
        let worldPt = localToWorld(localPos, heading: h)
        let proj = CatMath.project22(worldPt)
        let rawCenter = V2(proj.x, proj.y)
        let center = clampToView(rawCenter, viewBounds: viewBounds, pad: 15.0)

        // 地面投影椭圆（始终写入 backOut）
        if showShadow {
            let gWorld = localToWorld(V3(localPos.x, 0, localPos.z), heading: h)
            let gProj = CatMath.project22(gWorld)
            let gc = clampToView(V2(gProj.x, gProj.y), viewBounds: viewBounds, pad: 12.0)
            let heightFade = CatMath.clamp(1.0 - (localPos.y - 6.0) / 95.0, 0.28, 1.0)
            let rx = (10.5 * show) * (0.65 + 0.35 * heightFade)
            let ry = rx * CatMath.sinElev * 1.15
            VectorPrimitives.emitEllipse24(
                center: gc,
                rx: rx,
                ry: ry,
                packedColor: VectorVertex.packColor(V4(shadowCol.x, shadowCol.y, shadowCol.z, shadowCol.w * show * heightFade)),
                out: &backOut
            )
        }

        // 悬空玩具上方细短渐隐弧线
        if showCord {
            let topY = max(viewBounds.y + 4.0, center.y - 26.0 * show)
            let swayTop = center.x + sin(t * 2.1) * 4.0
            let steps = 5
            for i in 0..<steps {
                let k0 = Float(i) / Float(steps)
                let k1 = Float(i + 1) / Float(steps)
                let a = k0 * 0.65 * show
                let p0 = V2(CatMath.lerp(swayTop, center.x, k0), CatMath.lerp(topY, center.y - 5.0 * show, k0))
                let p1 = V2(CatMath.lerp(swayTop, center.x, k1), CatMath.lerp(topY, center.y - 5.0 * show, k1))
                VectorPrimitives.emitSegment(
                    p0, p1, width: 1.1,
                    packedColor: VectorVertex.packColor(V4(cordCol.x, cordCol.y, cordCol.z, a)),
                    out: &frontOut
                )
            }
        }

        let inFront = forceFront || (proj.depth >= bodyDepth - 4.0)
        if inFront {
            drawSpeciesToy(kind: play.toy, species: species, center: center, scale: show, rot: rot, time: t, scratch: &scratch, out: &frontOut)
        } else {
            drawSpeciesToy(kind: play.toy, species: species, center: center, scale: show, rot: rot, time: t, scratch: &scratch, out: &backOut)
        }
    }

    private static func drawSpeciesToy(
        kind: PlayToyKind,
        species: AnimalSpeciesId,
        center: V2,
        scale s: Float,
        rot: Float,
        time t: Float,
        scratch: inout VectorFXScratch,
        out: inout [VectorVertex]
    ) {
        if species.isCanine {
            switch kind {
            case .pounce: drawTennisBall(center, s, rot, out: &out)
            case .bat:    drawFrisbee(center, s, rot, out: &out)
            case .kick:   drawBone(center, s, rot, out: &out)
            case .bounce: drawBouncyBall(center, s, rot, out: &out)
            }
        } else if species == .hamster {
            switch kind {
            case .pounce: drawSunflowerSeed(center, s, rot, out: &out)
            case .bat:    drawWheatEar(center, s, rot, out: &out)
            case .kick:   drawWalnut(center, s, rot, out: &out)
            case .bounce: drawBerry(center, s, rot, out: &out)
            }
        } else if species == .rabbit {
            switch kind {
            case .pounce: drawCarrot(center, s * 0.88, rot, scratch: &scratch, out: &out)
            case .bat:    drawDandelion(center, s, rot, time: t, out: &out)
            case .kick:   drawCarrot(center, s * 1.15, rot, scratch: &scratch, out: &out)
            case .bounce: drawFluffPuff(center, s, rot, out: &out)
            }
        } else {
            switch kind {
            case .pounce: drawWindupMouse(center, s, rot, time: t, out: &out)
            case .bat:    drawFeatherWand(center, s, rot, out: &out)
            case .kick:   drawPlushFish(center, s, rot, scratch: &scratch, out: &out)
            case .bounce: drawYarnBall(center, s, rot, out: &out)
            }
        }
    }

    // MARK: - 通用旋转图元辅助

    @inline(__always)
    private static func xform(_ o: V2, _ lx: Float, _ ly: Float, _ c: Float, _ s: Float, _ sc: Float) -> V2 {
        V2(o.x + (lx * c - ly * s) * sc, o.y + (lx * s + ly * c) * sc)
    }

    private static func emitRotEllipse(_ o: V2, _ erx: Float, _ ery: Float, _ cr: Float, _ sr: Float, _ sc: Float, _ packedColor: UInt32, out: inout [VectorVertex]) {
        let lut = UnitCircleLUT.ring12
        for i in 0..<12 {
            let u0 = lut[i]
            let u1 = lut[(i + 1) % 12]
            let lx0 = u0.x * erx
            let ly0 = u0.y * ery
            let lx1 = u1.x * erx
            let ly1 = u1.y * ery
            let a = V2(o.x + (lx0 * cr - ly0 * sr) * sc, o.y + (lx0 * sr + ly0 * cr) * sc)
            let b = V2(o.x + (lx1 * cr - ly1 * sr) * sc, o.y + (lx1 * sr + ly1 * cr) * sc)
            VectorPrimitives.emitTri(o, a, b, packedColor: packedColor, out: &out)
        }
    }

    private static func emitStickerEllipse(_ o: V2, _ rx: Float, _ ry: Float, _ rot: Float, _ fill: V4, _ sc: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        let pad: Float = 2.4
        emitRotEllipse(o, rx + pad, ry + pad, cr, sr, sc, VectorVertex.packColor(sticker), out: &out)
        emitRotEllipse(o, rx + 0.8, ry + 0.8, cr, sr, sc, VectorVertex.packColor(ink), out: &out)
        emitRotEllipse(o, rx, ry, cr, sr, sc, VectorVertex.packColor(fill), out: &out)
    }

    private static func emitStickerDisc(_ o: V2, _ r: Float, _ fill: V4, _ sc: Float, out: inout [VectorVertex]) {
        VectorPrimitives.emitDisc(center: o, radius: (r + 2.4) * sc, use12Segs: true, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitDisc(center: o, radius: (r + 0.9) * sc, use12Segs: true, packedColor: VectorVertex.packColor(ink), out: &out)
        VectorPrimitives.emitDisc(center: o, radius: r * sc, use12Segs: true, packedColor: VectorVertex.packColor(fill), out: &out)
    }

    // MARK: - 猫（发条老鼠 / 逗猫棒羽毛 / 毛绒小鱼 / 毛线球）

    private static func drawWindupMouse(_ o: V2, _ sc: Float, _ rot: Float, time t: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        let tail0 = xform(o, -8, 0, cr, sr, sc)
        let tail1 = xform(o, -15, -3 + sin(t * 14.0) * 2.0, cr, sr, sc)
        VectorPrimitives.emitSegment(tail0, tail1, width: 3.4 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitSegment(tail0, tail1, width: 1.5 * sc, packedColor: VectorVertex.packColor(mouseDark), out: &out)
        // 金色发条键
        let keyA = xform(o, -3, -8, cr, sr, sc)
        let keyB = xform(o, 2, -8, cr, sr, sc)
        VectorPrimitives.emitSegment(xform(o, -0.5, -3, cr, sr, sc), xform(o, -0.5, -8, cr, sr, sc), width: 2.0 * sc, packedColor: VectorVertex.packColor(gold), out: &out)
        VectorPrimitives.emitDisc(center: keyA, radius: 2.2 * sc, use12Segs: false, packedColor: VectorVertex.packColor(gold), out: &out)
        VectorPrimitives.emitDisc(center: keyB, radius: 2.2 * sc, use12Segs: false, packedColor: VectorVertex.packColor(gold), out: &out)
        // 老鼠身体、耳朵与粉鼻
        emitStickerEllipse(o, 8.8, 5.8, rot, mouseGrey, sc, out: &out)
        emitStickerDisc(xform(o, 4.5, -4.5, cr, sr, sc), 2.8, pink, sc, out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 9.0, 0.2, cr, sr, sc), radius: 1.9 * sc, use12Segs: false, packedColor: VectorVertex.packColor(pink), out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 5.6, -0.8, cr, sr, sc), radius: 1.1 * sc, use12Segs: false, packedColor: VectorVertex.packColor(ink), out: &out)
    }

    private static func drawFeatherWand(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerEllipse(xform(o, 4.2, 2.5, cr, sr, sc), 7.8, 3.6, rot + 0.55, gold, sc, out: &out)
        emitStickerEllipse(xform(o, -2.5, 4.0, cr, sr, sc), 8.6, 4.0, rot - 0.35, featherCoral, sc, out: &out)
        emitStickerDisc(xform(o, 0, -2.5, cr, sr, sc), 2.6, gold, sc, out: &out)
    }

    private static func drawPlushFish(_ o: V2, _ sc: Float, _ rot: Float, scratch: inout VectorFXScratch, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        // 燕尾（复用 scratch.polyA，零每帧堆分配）
        let t0 = xform(o, -7.5, 0, cr, sr, sc)
        let t1 = xform(o, -15.5, -5.8, cr, sr, sc)
        let t2 = xform(o, -15.5, 5.8, cr, sr, sc)
        scratch.polyA.removeAll(keepingCapacity: true)
        scratch.polyA.append(t0); scratch.polyA.append(t1); scratch.polyA.append(t2)
        VectorPrimitives.emitPolyline(scratch.polyA, closed: true, width: 3.4 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitTri(t0, t1, t2, packedColor: VectorVertex.packColor(fishBlue), out: &out)
        emitStickerEllipse(o, 10.0, 5.6, rot, fishBlue, sc, out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 1.0, 2.0, cr, sr, sc), radius: 3.4 * sc, use12Segs: false, packedColor: VectorVertex.packColor(fishBelly), out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 5.5, -1.2, cr, sr, sc), radius: 1.2 * sc, use12Segs: false, packedColor: VectorVertex.packColor(ink), out: &out)
    }

    private static func drawYarnBall(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        // 短线尾
        VectorPrimitives.emitSegment(xform(o, 6, 4, cr, sr, sc), xform(o, 13, 8, cr, sr, sc), width: 3.0 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitSegment(xform(o, 6, 4, cr, sr, sc), xform(o, 13, 8, cr, sr, sc), width: 1.5 * sc, packedColor: VectorVertex.packColor(yarnAmber), out: &out)
        emitStickerDisc(o, 7.6, yarnAmber, sc, out: &out)
        let lineCol = VectorVertex.packColor(carrotDark)
        VectorPrimitives.emitSegment(xform(o, -5.5, -2.5, cr, sr, sc), xform(o, 5.5, 2.5, cr, sr, sc), width: 1.2 * sc, packedColor: lineCol, out: &out)
        VectorPrimitives.emitSegment(xform(o, -4.5, 3.8, cr, sr, sc), xform(o, 4.5, -3.8, cr, sr, sc), width: 1.2 * sc, packedColor: lineCol, out: &out)
        VectorPrimitives.emitSegment(xform(o, -1.0, -6.5, cr, sr, sc), xform(o, 2.5, 6.2, cr, sr, sc), width: 1.1 * sc, packedColor: lineCol, out: &out)
    }

    // MARK: - 犬（小网球 / 悬空飞盘 / 大骨头 / 弹力球）

    private static func drawTennisBall(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerDisc(o, 6.8, tennisGreen, sc, out: &out)
        let wc = VectorVertex.packColor(white)
        VectorPrimitives.emitSegment(xform(o, -5.0, -2.5, cr, sr, sc), xform(o, -1.5, 4.5, cr, sr, sc), width: 1.4 * sc, packedColor: wc, out: &out)
        VectorPrimitives.emitSegment(xform(o, 1.5, -4.5, cr, sr, sc), xform(o, 5.0, 2.5, cr, sr, sc), width: 1.4 * sc, packedColor: wc, out: &out)
    }

    private static func drawFrisbee(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        emitStickerEllipse(o, 13.5, 5.4, rot, frisbeeBlue, sc, out: &out)
        let cr = cos(rot), sr = sin(rot)
        VectorPrimitives.emitSegment(xform(o, -7.5, -1.2, cr, sr, sc), xform(o, 7.5, -1.2, cr, sr, sc), width: 1.8 * sc, packedColor: VectorVertex.packColor(white), out: &out)
    }

    private static func drawBone(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        let pL = xform(o, -8.5, 0, cr, sr, sc)
        let pR = xform(o, 8.5, 0, cr, sr, sc)
        VectorPrimitives.emitSegment(pL, pR, width: 9.2 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        for sx in [-9.0, 9.0] as [Float] {
            for sy in [-3.2, 3.2] as [Float] {
                emitStickerDisc(xform(o, sx, sy, cr, sr, sc), 3.3, boneCream, sc, out: &out)
            }
        }
        VectorPrimitives.emitSegment(pL, pR, width: 5.8 * sc, packedColor: VectorVertex.packColor(ink), out: &out)
        VectorPrimitives.emitSegment(pL, pR, width: 4.3 * sc, packedColor: VectorVertex.packColor(boneCream), out: &out)
    }

    private static func drawBouncyBall(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerDisc(o, 7.4, ballRed, sc, out: &out)
        VectorPrimitives.emitSegment(xform(o, -6.2, 0, cr, sr, sc), xform(o, 6.2, 0, cr, sr, sc), width: 2.2 * sc, packedColor: VectorVertex.packColor(white), out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 0, 3.0, cr, sr, sc), radius: 3.1 * sc, use12Segs: false, packedColor: VectorVertex.packColor(ballBlue), out: &out)
    }

    // MARK: - 仓鼠（大瓜子 / 晃动麦穗 / 大核桃 / 小果子）

    private static func drawSunflowerSeed(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerEllipse(o, 5.8, 9.0, rot, seedBrown, sc, out: &out)
        let tip = xform(o, 0, -10.2, cr, sr, sc)
        VectorPrimitives.emitDisc(center: tip, radius: 1.8 * sc, use12Segs: false, packedColor: VectorVertex.packColor(seedCream), out: &out)
        let col = VectorVertex.packColor(seedCream)
        VectorPrimitives.emitSegment(xform(o, -2.0, -5.0, cr, sr, sc), xform(o, -2.0, 5.5, cr, sr, sc), width: 1.3 * sc, packedColor: col, out: &out)
        VectorPrimitives.emitSegment(xform(o, 2.0, -5.0, cr, sr, sc), xform(o, 2.0, 5.5, cr, sr, sc), width: 1.3 * sc, packedColor: col, out: &out)
    }

    private static func drawWheatEar(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        VectorPrimitives.emitSegment(xform(o, 0, -12, cr, sr, sc), xform(o, 0, 12, cr, sr, sc), width: 3.2 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitSegment(xform(o, 0, -12, cr, sr, sc), xform(o, 0, 12, cr, sr, sc), width: 1.4 * sc, packedColor: VectorVertex.packColor(stemBrown), out: &out)
        for i in 0..<4 {
            let yy = -8.0 + Float(i) * 5.2
            emitStickerEllipse(xform(o, -3.4, yy, cr, sr, sc), 2.8, 1.9, rot - 0.5, wheatGold, sc, out: &out)
            emitStickerEllipse(xform(o, 3.4, yy, cr, sr, sc), 2.8, 1.9, rot + 0.5, wheatGold, sc, out: &out)
        }
    }

    private static func drawWalnut(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerEllipse(o, 8.2, 7.2, rot, walnutBrown, sc, out: &out)
        let dark = VectorVertex.packColor(walnutDark)
        VectorPrimitives.emitSegment(xform(o, 0, -6.5, cr, sr, sc), xform(o, 0, 6.5, cr, sr, sc), width: 1.5 * sc, packedColor: dark, out: &out)
        VectorPrimitives.emitSegment(xform(o, -5.0, -2.0, cr, sr, sc), xform(o, -2.0, 2.0, cr, sr, sc), width: 1.1 * sc, packedColor: dark, out: &out)
        VectorPrimitives.emitSegment(xform(o, 5.0, -2.0, cr, sr, sc), xform(o, 2.0, 2.0, cr, sr, sc), width: 1.1 * sc, packedColor: dark, out: &out)
    }

    private static func drawBerry(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        emitStickerDisc(o, 6.6, berryRed, sc, out: &out)
        VectorPrimitives.emitDisc(center: xform(o, -2.2, -2.2, cr, sr, sc), radius: 1.6 * sc, use12Segs: false, packedColor: VectorVertex.packColor(white), out: &out)
        emitStickerEllipse(xform(o, 2.6, -7.2, cr, sr, sc), 3.6, 1.9, rot - 0.35, leafGreen, sc, out: &out)
    }

    // MARK: - 灰兔（蹦跳胡萝卜 / 蒲公英 / 大胡萝卜 / 毛绒球）

    private static func drawCarrot(_ o: V2, _ sc: Float, _ rot: Float, scratch: inout VectorFXScratch, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        // 顶缨三叶
        emitStickerEllipse(xform(o, -10.5, -3.2, cr, sr, sc), 4.0, 1.9, rot + 0.55, leafGreen, sc, out: &out)
        emitStickerEllipse(xform(o, -11.2, 0.0, cr, sr, sc), 4.2, 1.8, rot, leafGreen, sc, out: &out)
        emitStickerEllipse(xform(o, -10.5, 3.2, cr, sr, sc), 4.0, 1.9, rot - 0.55, leafGreen, sc, out: &out)
        // 橙色胡萝卜身（复用 scratch.polyA，零每帧堆分配）
        let p0 = xform(o, -7.5, -4.6, cr, sr, sc)
        let p1 = xform(o, -7.5, 4.6, cr, sr, sc)
        let p2 = xform(o, 10.5, 0, cr, sr, sc)
        scratch.polyA.removeAll(keepingCapacity: true)
        scratch.polyA.append(p0); scratch.polyA.append(p1); scratch.polyA.append(p2)
        VectorPrimitives.emitPolyline(scratch.polyA, closed: true, width: 4.0 * sc, packedColor: VectorVertex.packColor(sticker), out: &out)
        VectorPrimitives.emitPolyline(scratch.polyA, closed: true, width: 1.6 * sc, packedColor: VectorVertex.packColor(ink), out: &out)
        VectorPrimitives.emitTri(p0, p1, p2, packedColor: VectorVertex.packColor(carrotOrange), out: &out)
        VectorPrimitives.emitSegment(xform(o, -3.0, -2.5, cr, sr, sc), xform(o, -3.0, 2.5, cr, sr, sc), width: 1.1 * sc, packedColor: VectorVertex.packColor(carrotDark), out: &out)
        VectorPrimitives.emitSegment(xform(o, 2.5, -1.6, cr, sr, sc), xform(o, 2.5, 1.6, cr, sr, sc), width: 1.1 * sc, packedColor: VectorVertex.packColor(carrotDark), out: &out)
    }

    private static func drawDandelion(_ o: V2, _ sc: Float, _ rot: Float, time t: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        VectorPrimitives.emitSegment(xform(o, 0, 10.0, cr, sr, sc), xform(o, 0, -2.0, cr, sr, sc), width: 2.2 * sc, packedColor: VectorVertex.packColor(leafGreen), out: &out)
        emitStickerDisc(xform(o, 0, -3.0, cr, sr, sc), 7.2, white, sc, out: &out)
        VectorPrimitives.emitDisc(center: xform(o, 0, -3.0, cr, sr, sc), radius: 2.5 * sc, use12Segs: false, packedColor: VectorVertex.packColor(seedCream), out: &out)
        // 两颗随风小飞籽
        let f1 = xform(o, 11.0 + sin(t * 3.0) * 2.5, -8.0 - cos(t * 2.2) * 2.0, cr, sr, sc)
        let f2 = xform(o, -10.5 + cos(t * 2.6) * 2.0, -5.5 + sin(t * 2.1) * 1.8, cr, sr, sc)
        VectorPrimitives.emitDisc(center: f1, radius: 1.5 * sc, use12Segs: false, packedColor: VectorVertex.packColor(white), out: &out)
        VectorPrimitives.emitDisc(center: f2, radius: 1.3 * sc, use12Segs: false, packedColor: VectorVertex.packColor(white), out: &out)
    }

    private static func drawFluffPuff(_ o: V2, _ sc: Float, _ rot: Float, out: inout [VectorVertex]) {
        let cr = cos(rot), sr = sin(rot)
        for i in 0..<6 {
            let a = Float(i) / 6.0 * CatMath.tau
            let c = xform(o, cos(a) * 4.2, sin(a) * 4.2, cr, sr, sc)
            emitStickerDisc(c, 3.6, puffPink, sc, out: &out)
        }
        VectorPrimitives.emitDisc(center: o, radius: 6.2 * sc, use12Segs: true, packedColor: VectorVertex.packColor(puffPink), out: &out)
    }
}
