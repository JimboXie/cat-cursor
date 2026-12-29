import Foundation
import simd

/// 6 种手绘贴纸风动作元素特效构建器（闪电 / 火焰 / 冰霜 / 地震 / 暗影 / 星尘）
/// - theme == .none 时入口 O(1) 零开销短路
/// - 距视口边界 75%~95% 区间执行柔和软淡出（>95% 零发射顶点），杜绝画布边缘硬切
/// - 复用 VectorPrimitives 与 VectorFXScratch，零每帧堆分配
enum ElementFXBuilder {
    private static let sticker = GlobalPalette.sticker
    private static let white = CatMath.colorFromHex("#FFFFFF")

    // 6 元素专属色板
    private static let boltOuter = CatMath.colorFromHex("#F5C542")
    private static let boltGlow = CatMath.colorFromHex("#FFE878")
    private static let fireOuter = CatMath.colorFromHex("#E64A19")
    private static let fireMid = CatMath.colorFromHex("#F58220")
    private static let fireCore = CatMath.colorFromHex("#FFE066")
    private static let frostOuter = CatMath.colorFromHex("#5AC8FA")
    private static let frostLight = CatMath.colorFromHex("#D6F4FF")
    private static let quakeRock = CatMath.colorFromHex("#A47148")
    private static let quakeDark = CatMath.colorFromHex("#5C3D28")
    private static let quakeDust = CatMath.colorFromHex("#CBB292")
    private static let shadowOuter = CatMath.colorFromHex("#3A2458")
    private static let shadowMid = CatMath.colorFromHex("#7A4FD8")
    private static let shadowSpark = CatMath.colorFromHex("#C7A8FF")
    private static let starPink = CatMath.colorFromHex("#E598E8")
    private static let starGold = CatMath.colorFromHex("#F7D45C")

    static func build(
        theme: ElementFXTheme,
        particles: [ElementParticle],
        viewBounds: V4,
        scratch: inout VectorFXScratch,
        backOut: inout [VectorVertex],
        frontOut: inout [VectorVertex]
    ) {
        guard theme != .none, !particles.isEmpty else { return }

        let cx = (viewBounds.x + viewBounds.z) * 0.5
        let cy = (viewBounds.y + viewBounds.w) * 0.5
        let hx = max(1.0, (viewBounds.z - viewBounds.x) * 0.5)
        let hy = max(1.0, (viewBounds.w - viewBounds.y) * 0.5)

        for p in particles {
            guard p.pos.x.isFinite && p.pos.y.isFinite && p.size.isFinite else { continue }
            let edgeNorm = max(abs(p.pos.x - cx) / hx, abs(p.pos.y - cy) / hy)
            if edgeNorm >= 0.95 { continue }
            let edgeFade = 1.0 - CatMath.smoothstep(0.75, 0.95, edgeNorm)

            let u = CatMath.clamp(p.age / max(0.05, p.life), 0.0, 1.0)
            let lifeAlpha = CatMath.smoothstep(0.0, 0.14, u) * (1.0 - CatMath.smoothstep(0.55, 1.0, u))
            let alpha = lifeAlpha * edgeFade
            if alpha < 0.02 { continue }

            let scale = p.size * (0.72 + 0.42 * (1.0 - u * 0.55))
            if p.inFront {
                emitParticle(theme: theme, p: p, u: u, scale: scale, alpha: alpha, scratch: &scratch, out: &frontOut)
            } else {
                emitParticle(theme: theme, p: p, u: u, scale: scale, alpha: alpha, scratch: &scratch, out: &backOut)
            }
        }
    }

    @inline(__always)
    private static func col(_ base: V4, _ a: Float) -> UInt32 {
        VectorVertex.packColor(V4(base.x, base.y, base.z, base.w * a))
    }

    @inline(__always)
    private static func emitParticle(
        theme: ElementFXTheme,
        p: ElementParticle,
        u: Float,
        scale: Float,
        alpha: Float,
        scratch: inout VectorFXScratch,
        out: inout [VectorVertex]
    ) {
        switch theme {
        case .none:
            return
        case .lightning:
            emitLightning(p: p, s: scale, a: alpha, out: &out)
        case .fire:
            emitFire(p: p, u: u, s: scale, a: alpha, out: &out)
        case .frost:
            emitFrost(p: p, s: scale, a: alpha, out: &out)
        case .quake:
            emitQuake(p: p, u: u, s: scale, a: alpha, scratch: &scratch, out: &out)
        case .shadow:
            emitShadow(p: p, u: u, s: scale, a: alpha, out: &out)
        case .stardust:
            emitStardust(p: p, s: scale, a: alpha, scratch: &scratch, out: &out)
        }
    }

    // MARK: - 1. 闪电（金黄外晕折线电弧 + 亮白内核 / 四角电火花）
    private static func emitLightning(p: ElementParticle, s: Float, a: Float, out: inout [VectorVertex]) {
        let cr = cos(p.rot), sr = sin(p.rot)
        if p.kind == 2 || p.seed > 0.65 {
            let len = s * 1.9
            let zig: Float = (p.seed > 0.5 ? 1.0 : -1.0) * s * 0.65
            let p0 = V2(p.pos.x - cr * len, p.pos.y - sr * len)
            let p1 = V2(p.pos.x - cr * len * 0.25 - sr * zig, p.pos.y - sr * len * 0.25 + cr * zig)
            let p2 = V2(p.pos.x + cr * len * 0.25 + sr * zig, p.pos.y + sr * len * 0.25 - cr * zig)
            let p3 = V2(p.pos.x + cr * len, p.pos.y + sr * len)
            let halo = col(boltOuter, a * 0.85)
            let core = col(white, a)
            VectorPrimitives.emitSegment(p0, p1, width: max(2.2, s * 0.58), packedColor: halo, out: &out)
            VectorPrimitives.emitSegment(p1, p2, width: max(2.2, s * 0.58), packedColor: halo, out: &out)
            VectorPrimitives.emitSegment(p2, p3, width: max(2.2, s * 0.58), packedColor: halo, out: &out)
            VectorPrimitives.emitSegment(p0, p1, width: max(1.0, s * 0.24), packedColor: core, out: &out)
            VectorPrimitives.emitSegment(p1, p2, width: max(1.0, s * 0.24), packedColor: core, out: &out)
            VectorPrimitives.emitSegment(p2, p3, width: max(1.0, s * 0.24), packedColor: core, out: &out)
        } else {
            let r = s * 0.95
            let top = V2(p.pos.x - sr * r, p.pos.y + cr * r)
            let bot = V2(p.pos.x + sr * r, p.pos.y - cr * r)
            let lft = V2(p.pos.x - cr * r * 0.55, p.pos.y - sr * r * 0.55)
            let rgt = V2(p.pos.x + cr * r * 0.55, p.pos.y + sr * r * 0.55)
            VectorPrimitives.emitQuad(top, rgt, bot, lft, packedColor: col(boltGlow, a), out: &out)
            VectorPrimitives.emitDisc(center: p.pos, radius: s * 0.34, use12Segs: false, packedColor: col(white, a), out: &out)
        }
    }

    // MARK: - 2. 火焰（暖橙红泪滴火舌 + 亮黄火芯 / 火花点）
    private static func emitFire(p: ElementParticle, u: Float, s: Float, a: Float, out: inout [VectorVertex]) {
        if p.kind == 2 {
            VectorPrimitives.emitDisc(center: p.pos, radius: max(1.0, s * 0.52), use12Segs: false, packedColor: col(fireCore, a), out: &out)
            return
        }
        let bodyR = s * 0.95
        let baseCol = u < 0.35 ? fireMid : fireOuter
        let tip = V2(p.pos.x + sin(p.seed * 12.0 + u * 8.0) * s * 0.25, p.pos.y - s * 1.65)
        let lft = V2(p.pos.x - bodyR, p.pos.y)
        let rgt = V2(p.pos.x + bodyR, p.pos.y)
        // 外火舌与底部圆弧
        VectorPrimitives.emitDisc(center: p.pos, radius: bodyR, use12Segs: false, packedColor: col(baseCol, a * 0.92), out: &out)
        VectorPrimitives.emitTri(lft, tip, rgt, packedColor: col(baseCol, a * 0.92), out: &out)
        // 内层亮黄火芯
        let coreR = bodyR * 0.52
        let coreC = V2(p.pos.x, p.pos.y + s * 0.14)
        VectorPrimitives.emitDisc(center: coreC, radius: coreR, use12Segs: false, packedColor: col(fireCore, a), out: &out)
        VectorPrimitives.emitTri(V2(coreC.x - coreR, coreC.y), V2(p.pos.x, p.pos.y - s * 0.95), V2(coreC.x + coreR, coreC.y), packedColor: col(fireCore, a), out: &out)
    }

    // MARK: - 3. 冰霜（冰蓝与纯白六角雪花晶 / 菱形冰片）
    private static func emitFrost(p: ElementParticle, s: Float, a: Float, out: inout [VectorVertex]) {
        let cr = cos(p.rot), sr = sin(p.rot)
        if p.kind == 2 || p.seed > 0.45 {
            let r = s * 1.15
            let outerW = max(1.8, s * 0.42)
            let innerW = max(0.9, s * 0.18)
            for k in 0..<3 {
                let ang = p.rot + Float(k) * (.pi / 3.0)
                let dx = cos(ang) * r
                let dy = sin(ang) * r
                let p0 = V2(p.pos.x - dx, p.pos.y - dy)
                let p1 = V2(p.pos.x + dx, p.pos.y + dy)
                VectorPrimitives.emitSegment(p0, p1, width: outerW, packedColor: col(frostOuter, a * 0.85), out: &out)
                VectorPrimitives.emitSegment(p0, p1, width: innerW, packedColor: col(white, a), out: &out)
            }
            VectorPrimitives.emitDisc(center: p.pos, radius: s * 0.28, use12Segs: false, packedColor: col(white, a), out: &out)
        } else {
            let r = s * 0.95
            let p0 = V2(p.pos.x + cr * r, p.pos.y + sr * r)
            let p1 = V2(p.pos.x - sr * r * 0.58, p.pos.y + cr * r * 0.58)
            let p2 = V2(p.pos.x - cr * r, p.pos.y - sr * r)
            let p3 = V2(p.pos.x + sr * r * 0.58, p.pos.y - cr * r * 0.58)
            VectorPrimitives.emitQuad(p0, p1, p2, p3, packedColor: col(frostLight, a * 0.95), out: &out)
            VectorPrimitives.emitDisc(center: p.pos, radius: s * 0.28, use12Segs: false, packedColor: col(frostOuter, a * 0.8), out: &out)
        }
    }

    // MARK: - 4. 地震（暖棕棱角碎石块 / 地面扩散尘环）
    private static func emitQuake(p: ElementParticle, u: Float, s: Float, a: Float, scratch: inout VectorFXScratch, out: inout [VectorVertex]) {
        if p.kind == 1 && p.seed > 0.72 {
            // 贴地扩散扁尘环
            let rx = s * (1.1 + u * 2.2)
            let ry = rx * CatMath.sinElev * 1.25
            VectorPrimitives.emitEllipse24(center: p.pos, rx: rx, ry: ry, packedColor: col(quakeDust, a * 0.45), out: &out)
            return
        }
        // 棱角碎石块（带深色手绘轮廓）
        let cr = cos(p.rot), sr = sin(p.rot)
        scratch.polyA.removeAll(keepingCapacity: true)
        let r = s * 0.9
        let v0 = V2(-0.85, -0.55) * r
        let v1 = V2(0.75, -0.80) * r
        let v2 = V2(1.00, 0.30) * r
        let v3 = V2(0.15, 0.85) * r
        let v4 = V2(-0.90, 0.45) * r
        @inline(__always) func xf(_ v: V2) -> V2 { V2(p.pos.x + v.x * cr - v.y * sr, p.pos.y + v.x * sr + v.y * cr) }
        scratch.polyA.append(xf(v0)); scratch.polyA.append(xf(v1)); scratch.polyA.append(xf(v2))
        scratch.polyA.append(xf(v3)); scratch.polyA.append(xf(v4))
        VectorPrimitives.emitPolyline(scratch.polyA, closed: true, width: max(1.6, s * 0.36), packedColor: col(quakeDark, a * 0.9), out: &out)
        VectorPrimitives.emitConvexFan(scratch.polyA, packedColor: col(p.seed > 0.4 ? quakeRock : quakeDust, a), out: &out)
    }

    // MARK: - 5. 暗影（深紫黑外圈 + 柔紫核心飘散双烟团 + 淡紫星屑）
    private static func emitShadow(p: ElementParticle, u: Float, s: Float, a: Float, out: inout [VectorVertex]) {
        if p.kind == 2 {
            VectorPrimitives.emitDisc(center: p.pos, radius: max(1.0, s * 0.45), use12Segs: true, packedColor: col(shadowSpark, a), out: &out)
            return
        }
        let puffR = s * (0.95 + u * 0.45)
        let off = V2(sin(p.rot) * s * 0.42, cos(p.rot) * s * 0.28)
        VectorPrimitives.emitDisc(center: p.pos, radius: puffR * 1.15, use12Segs: true, packedColor: col(shadowOuter, a * 0.68), out: &out)
        VectorPrimitives.emitDisc(center: p.pos + off, radius: puffR * 0.78, use12Segs: true, packedColor: col(shadowMid, a * 0.82), out: &out)
    }

    // MARK: - 6. 星尘（金黄 / 粉紫四芒星 + 柔白光晕底 + 光点）
    private static func emitStardust(p: ElementParticle, s: Float, a: Float, scratch: inout VectorFXScratch, out: inout [VectorVertex]) {
        if p.kind == 0 && p.seed < 0.35 {
            VectorPrimitives.emitDisc(center: p.pos, radius: max(1.1, s * 0.45), use12Segs: false, packedColor: col(white, a * 0.95), out: &out)
            return
        }
        let cr = cos(p.rot), sr = sin(p.rot)
        let outerR = s * 1.25
        let innerR = s * 0.34
        let tint = p.seed > 0.5 ? starGold : starPink
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<8 {
            let ang = Float(i) * (.pi * 0.25)
            let rad = (i & 1) == 0 ? outerR : innerR
            let lx = cos(ang) * rad
            let ly = sin(ang) * rad
            scratch.polyA.append(V2(p.pos.x + lx * cr - ly * sr, p.pos.y + lx * sr + ly * cr))
        }
        VectorPrimitives.emitPolyline(scratch.polyA, closed: true, width: max(1.5, s * 0.32), packedColor: col(sticker, a * 0.82), out: &out)
        VectorPrimitives.emitStarFan(center: p.pos, pts: scratch.polyA, packedColor: col(tint, a), out: &out)
    }
}
