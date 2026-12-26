import Foundation
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

enum CatMath {
    /// 22° 固定仰角
    static let elevationDeg: Float = 22.0
    static let elevationRad: Float = elevationDeg * .pi / 180.0
    static let sinElev: Float = sin(elevationRad)   // ≈ 0.3746066
    static let cosElev: Float = cos(elevationRad)   // ≈ 0.9271838
    static let tau: Float = .pi * 2.0
    static let deg: Float = .pi / 180.0

    @inline(__always)
    static func clamp(_ x: Float, _ lo: Float, _ hi: Float) -> Float {
        guard x.isFinite else { return x.isNaN ? lo : (x > 0 ? hi : lo) }
        return x < lo ? lo : (x > hi ? hi : x)
    }

    @inline(__always)
    static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * t
    }

    @inline(__always)
    static func lerpV(_ a: V3, _ b: V3, _ t: Float) -> V3 {
        a + (b - a) * t
    }

    @inline(__always)
    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    static func wrapAngle(_ a: Float) -> Float {
        guard a.isFinite else { return 0 }
        var r = a.remainder(dividingBy: tau)
        if r <= -.pi { r += tau }
        if r > .pi { r -= tau }
        return r
    }

    @inline(__always)
    static func nrm(_ v: V3, fallback: V3 = V3(0, 0, 1)) -> V3 {
        let l = simd_length(v)
        return l > 1e-6 ? v / l : fallback
    }

    @inline(__always)
    static func bez2(_ a: V3, _ b: V3, _ c: V3, _ t: Float) -> V3 {
        let u = 1.0 - t
        return a * (u * u) + b * (2.0 * u * t) + c * (t * t)
    }

    /// 罗德里格斯轴角旋转
    @inline(__always)
    static func rotAxis(_ v: V3, _ axis: V3, _ angle: Float) -> V3 {
        let c = cos(angle)
        let s = sin(angle)
        let d = simd_dot(v, axis) * (1.0 - c)
        let cr = simd_cross(axis, v)
        return v * c + cr * s + axis * d
    }

    /// 22° 固定仰角斜正交投影（Y 向下逻辑坐标）
    @inline(__always)
    static func project22(_ p: V3) -> (x: Float, y: Float, depth: Float) {
        (p.x, p.z * sinElev - p.y * cosElev, p.z * cosElev + p.y * sinElev)
    }

    /// 将 `#RRGGBB` 转为线性/sRGB 浮点 RGBA（与 Metal bgra8Unorm 直接一致）
    static func colorFromHex(_ hex: String, alpha: Float = 1.0) -> V4 {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Float((value >> 16) & 0xFF) / 255.0
        let g = Float((value >> 8) & 0xFF) / 255.0
        let b = Float(value & 0xFF) / 255.0
        return V4(r, g, b, alpha)
    }
}

// MARK: - Swift / Metal 严格字节对齐的共享结构体

/// 3D 椭球投影及地面阴影协方差（对应 Shaders/CatSDF.metal `EllipsoidGPU`，96 bytes）
struct EllipsoidGPU {
    /// x=cx, y=cy, z=depth, w=worldY
    var centerDepthY: V4
    /// x=m00(Bq), y=m01($q), z=m11(xq), w=radiusEst(wq)
    var cov: V4
    /// x=inv00(lV), y=inv01(RV), z=inv11(eV), w=dz2(_)
    var invCov: V4
    /// x=gradX(MV), y=gradY(M), z=partId, w=maxBoundSq(Pq)
    var depthGrad: V4
    /// x=scx, y=scz, z=sInv00, w=sInv01（CPU 每帧预计算的缩放投影中心与逆协方差）
    var shadowPosCov: V4
    /// x=sInv11, y=rOverSpread, z=shadowMaxSq, w=reserved
    var shadowExtra: V4
}

/// 椭球连段与包围盒（对应 Shaders/CatSDF.metal `SegmentGPU`，48 bytes）
struct SegmentGPU {
    /// x=idxA, y=idxB, z=partId, w=rimKind (0=无, 1=腿/尾, 2=颅骨, 3=耳)
    var meta: SIMD4<Int32>
    /// x=blendK, y=insetG, z=invShadow11(辅助), w=shadowDetOk
    var params: V4
    /// x=minX, y=minY, z=maxX, w=maxY（逻辑坐标）
    var bounds: V4
}

/// SDF 计算与合成 Uniforms（对应 Shaders/CatSDF.metal `SDFUniforms`，192 bytes）
struct SDFUniforms {
    /// x=gridMinX, y=gridMinY, z=cellSize, w=invCellSize
    var gridBounds: V4
    /// x=ellipsoidCount, y=segmentCount, z=gridW, w=gridH
    var counts: SIMD4<Int32>
    /// x=legBlendA, y=earMelt, z=outlineW, w=shadowAlpha
    var blendParams: V4
    /// x=earLTipX, y=earLTipY, z=earRTipX, w=earRTipY
    var earTips: V4
    /// x=rootX, y=rootZ, z=shadowScale, w=sinElev
    var shadowOrigin: V4
    /// 猫本体毛色 RGBA
    var colorsFur: V4
    /// 内轮廓边缘色 RGBA
    var colorsRim: V4
    /// 贴纸外描边色 RGBA（#F6F6F3）
    var colorsSticker: V4
    /// x=viewHalfW(逻辑), y=viewHalfH(逻辑), z=centerOffsetX(逻辑), w=centerOffsetY(逻辑)
    var viewScale: V4
    /// x=renderScale(用于耳/轮廓线宽计算), y=rimWidthLogic, z=showRim(0/1), w=reserved
    var drawFlags: V4
    /// x=minX, y=minY, z=maxX, w=maxY（整猫线段并集包围盒，供本体与内轮廓早退）
    var totalBounds: V4
    /// x=minX, y=minY, z=maxX, w=maxY（地面投影 pG 空间并集包围盒，供阴影循环早退）
    var shadowBounds: V4
}

/// 矢量 FX 顶点（对应 Shaders/CatSharedTypes.h `VectorVertex`，16 bytes，较 48B 省 67% 显存与带宽）
struct VectorVertex {
    /// 逻辑坐标 (x, y)（Y 向下）
    var pos: V2
    /// RGBA 8-bit 打包（Swift 小端序 UInt32: r | g<<8 | b<<16 | a<<24）
    var colorRGBA: UInt32
    /// bit 0 = clipToBody
    var flags: UInt32

    @inline(__always)
    static func packColor(_ c: V4) -> UInt32 {
        let r = UInt32(CatMath.clamp(c.x, 0.0, 1.0) * 255.0 + 0.5)
        let g = UInt32(CatMath.clamp(c.y, 0.0, 1.0) * 255.0 + 0.5)
        let b = UInt32(CatMath.clamp(c.z, 0.0, 1.0) * 255.0 + 0.5)
        let a = UInt32(CatMath.clamp(c.w, 0.0, 1.0) * 255.0 + 0.5)
        return r | (g << 8) | (b << 16) | (a << 24)
    }

    @inline(__always)
    init(pos: V2, color: V4, clipToBody: Bool = false) {
        self.pos = pos
        self.colorRGBA = Self.packColor(color)
        self.flags = clipToBody ? 1 : 0
    }

    @inline(__always)
    init(pos: V2, packedColor: UInt32, clipToBody: Bool = false) {
        self.pos = pos
        self.colorRGBA = packedColor
        self.flags = clipToBody ? 1 : 0
    }
}
