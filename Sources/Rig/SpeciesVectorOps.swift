import Foundation
import simd

/// 物种自定义头骨附加椭球（相对于头骨局部坐标系）
struct LocalEllipsoid {
    let x: Float
    let y: Float
    let z: Float
    let r: V3
}

/// 物种自定义耳朵截面（对齐 SkeletonSolver 旋转约定）
struct SpeciesEarSection {
    let x: Float
    let y: Float
    let z: Float
    let hw: Float
    let hh: Float
    let th: Float
    let a: Float
    let b: Float
}

/// 物种自定义附加躯干/脚掌球体（世界坐标）
struct WorldBall {
    let p: V3
    let r: Float
    let free: Bool

    init(_ p: V3, _ r: Float, free: Bool = false) {
        self.p = p
        self.r = r
        self.free = free
    }
}

/// 挂载于单个 SkeletonSolver 实例上的物种零堆分配复用池（热路径零 malloc/free）
final class SpeciesScratch {
    var discPX: [Float] = []
    var discPY: [Float] = []
    var discH: [Float] = []
    var discCX: [Float] = []
    var discCY: [Float] = []
    var discCount: Int = 0

    var polyA: [V2] = []
    var polyB: [V2] = []
    var dots: [Float] = []
    var linePts: [V2] = []
    var samples: [(Float, Float, Float)] = []
    var discRefs: [Int] = []
    var discRefsAlt: [Int] = []
    var tailRefs: [Int] = []

    // solve -> paint 阶段复用的当帧解算缓存（消除 2× 重复物理与三角函数）
    var earLSecs: [SpeciesEarSection] = []
    var earRSecs: [SpeciesEarSection] = []
    var earLeftPts: [V2] = []
    var earRightPts: [V2] = []
    var earSpine: [(V2, Float, Float)] = []
    var caninePlume: [WorldBall] = []
    var canineFringe: [WorldBall] = []
    var canineManeLower: [WorldBall] = []

    init() {
        discPX.reserveCapacity(64 * 24)
        discPY.reserveCapacity(64 * 24)
        discH.reserveCapacity(64 * 24)
        discCX.reserveCapacity(64)
        discCY.reserveCapacity(64)
        polyA.reserveCapacity(80)
        polyB.reserveCapacity(40)
        dots.reserveCapacity(80)
        linePts.reserveCapacity(48)
        samples.reserveCapacity(48)
        discRefs.reserveCapacity(48)
        discRefsAlt.reserveCapacity(24)
        tailRefs.reserveCapacity(32)
        earLSecs.reserveCapacity(20)
        earRSecs.reserveCapacity(20)
        earLeftPts.reserveCapacity(26)
        earRightPts.reserveCapacity(26)
        earSpine.reserveCapacity(28)
        caninePlume.reserveCapacity(8)
        canineFringe.reserveCapacity(20)
        canineManeLower.reserveCapacity(4)
    }

    func resetFrame() {
        discCount = 0
        discPX.removeAll(keepingCapacity: true)
        discPY.removeAll(keepingCapacity: true)
        discH.removeAll(keepingCapacity: true)
        discCX.removeAll(keepingCapacity: true)
        discCY.removeAll(keepingCapacity: true)
        polyA.removeAll(keepingCapacity: true)
        polyB.removeAll(keepingCapacity: true)
        dots.removeAll(keepingCapacity: true)
        linePts.removeAll(keepingCapacity: true)
        samples.removeAll(keepingCapacity: true)
        discRefs.removeAll(keepingCapacity: true)
        discRefsAlt.removeAll(keepingCapacity: true)
        tailRefs.removeAll(keepingCapacity: true)
        earLSecs.removeAll(keepingCapacity: true)
        earRSecs.removeAll(keepingCapacity: true)
        earLeftPts.removeAll(keepingCapacity: true)
        earRightPts.removeAll(keepingCapacity: true)
        earSpine.removeAll(keepingCapacity: true)
        caninePlume.removeAll(keepingCapacity: true)
        canineFringe.removeAll(keepingCapacity: true)
        canineManeLower.removeAll(keepingCapacity: true)
    }

    func resetDiscs() {
        discCount = 0
        discPX.removeAll(keepingCapacity: true)
        discPY.removeAll(keepingCapacity: true)
        discH.removeAll(keepingCapacity: true)
        discCX.removeAll(keepingCapacity: true)
        discCY.removeAll(keepingCapacity: true)
        discRefs.removeAll(keepingCapacity: true)
    }

    @inline(__always)
    func reserveDisc(cx: Float, cy: Float) -> Int {
        let idx = discCount
        discCount += 1
        discCX.append(cx)
        discCY.append(cy)
        let newLen = discCount * 24
        if discPX.count < newLen {
            let need = newLen - discPX.count
            discPX.append(contentsOf: repeatElement(0, count: need))
            discPY.append(contentsOf: repeatElement(0, count: need))
            discH.append(contentsOf: repeatElement(0, count: need))
        }
        return idx
    }
}

/// 物种平面色块/五官绘制上下文（仅包含值类型与复用 scratch 引用，零堆分配）
struct SpeciesPaintContext {
    let solver: SkeletonSolver
    let scratch: SpeciesScratch
    let pose: CatPose
    let coat: CoatStyle
    let spec: AnimalSpec
    let rf: SkeletonSolver.RootFrame
    let pelvisW: V3
    let midW: V3
    let chestW: V3
    let headPos: V3
    let headAxisX: V3
    let headAxisY: V3
    let headAxisZ: V3
    let legs: [SkeletonSolver.SolvedLeg]
    let tailPts: [V3]
    let upAmount: Float
    let backDir: V3
    let renderScale: Float
    let highDetail: Bool
    let groundY: Float
    let tailRadius: (Float) -> Float

    @inline(__always)
    func headPt(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
        headPos + headAxisX * lx + headAxisY * ly + headAxisZ * lz
    }

    @inline(__always)
    func spine(_ t: Float) -> V3 {
        CatMath.bez2(pelvisW, midW, chestW, t)
    }
}

/// 物种 3D→2D 矢量三角化共用工具（全部复用 SpeciesScratch，120Hz 热路径零堆分配）
enum SpeciesVectorOps {
    static let viewDir = V3(0, CatMath.sinElev, CatMath.cosElev)
    static let ring24Sin: [Float] = (0..<24).map { sin(Float($0) / 24.0 * CatMath.tau) }
    static let ring24Cos: [Float] = (0..<24).map { cos(Float($0) / 24.0 * CatMath.tau) }

    /// 投影椭球 24 方向支撑轮廓写入复用池，返回圆盘索引
    @discardableResult
    static func pushEllipsoidDisc(
        into scratch: SpeciesScratch,
        headPos: V3,
        headAxisX: V3,
        headAxisY: V3,
        headAxisZ: V3,
        x: Float, y: Float, z: Float,
        r: V3,
        a: Float = 0,
        b: Float = 0,
        pad: Float = 0,
        scale: Float = 1.0
    ) -> Int {
        let se = CatMath.sinElev, ce = CatMath.cosElev
        let center = CatMath.project22(headPos + headAxisX * x + headAxisY * y + headAxisZ * z)
        let sa = sin(a), ca = cos(a), sb = sin(b), cb = cos(b)
        var c00: Float = 0, c01: Float = 0, c11: Float = 0
        @inline(__always)
        func acc(_ p: Float, _ l: Float, _ j: Float, _ g: Float) {
            let ax = headAxisX.x * p + headAxisY.x * l + headAxisZ.x * j
            let ay = headAxisX.y * p + headAxisY.y * l + headAxisZ.y * j
            let az = headAxisX.z * p + headAxisY.z * l + headAxisZ.z * j
            let sx = ax * g * scale
            let sy = (az * se - ay * ce) * g * scale
            c00 += sx * sx
            c01 += sx * sy
            c11 += sy * sy
        }
        acc(cb, sb, 0, r.x)
        acc(-ca * sb, ca * cb, sa, r.y)
        acc(sa * sb, -sa * cb, ca, r.z)

        let idx = scratch.reserveDisc(cx: center.x, cy: center.y)
        let base = idx * 24
        for i in 0..<24 {
            let lx = ring24Sin[i], ly = ring24Cos[i]
            let gx = c00 * lx + c01 * ly
            let gy = c01 * lx + c11 * ly
            let d = max(1e-6, sqrt(max(0, gx * lx + gy * ly)))
            let px = center.x + gx / d + pad * lx
            let py = center.y + gy / d + pad * ly
            scratch.discPX[base + i] = px
            scratch.discPY[base + i] = py
            scratch.discH[base + i] = px * lx + py * ly
        }
        return idx
    }

    /// 投影 3D 球体 24 方向支撑轮廓写入复用池，返回圆盘索引
    @discardableResult
    static func pushSphereDisc(into scratch: SpeciesScratch, worldPt: V3, radius: Float) -> Int {
        let p = CatMath.project22(worldPt)
        let idx = scratch.reserveDisc(cx: p.x, cy: p.y)
        let base = idx * 24
        for i in 0..<24 {
            let lx = ring24Sin[i], ly = ring24Cos[i]
            let px = p.x + radius * lx
            let py = p.y + radius * ly
            scratch.discPX[base + i] = px
            scratch.discPY[base + i] = py
            scratch.discH[base + i] = px * lx + py * ly
        }
        return idx
    }

    /// 从复用池发射支撑轮廓链凸包（零局部数组分配）
    static func emitDiscRefs(
        _ refs: [Int],
        from scratch: SpeciesScratch,
        pad: Float = 0,
        packedColor: UInt32,
        clipToBody: Bool = true,
        out: inout [VectorVertex]
    ) {
        let n = refs.count
        guard n > 0 else { return }
        scratch.polyA.removeAll(keepingCapacity: true)
        if n == 1 {
            let r0 = refs[0]
            let base = r0 * 24
            let c = V2(scratch.discCX[r0], scratch.discCY[r0])
            for i in 0..<24 {
                scratch.polyA.append(V2(
                    scratch.discPX[base + i] + pad * ring24Sin[i],
                    scratch.discPY[base + i] + pad * ring24Cos[i]
                ))
            }
            for i in 0..<24 {
                VectorPrimitives.emitTri(c, scratch.polyA[i], scratch.polyA[(i + 1) % 24], packedColor: packedColor, clipToBody: clipToBody, out: &out)
            }
            return
        }
        for g in 0..<(n - 1) {
            let ra = refs[g], rb = refs[g + 1]
            let ba = ra * 24, bb = rb * 24
            let mid = V2((scratch.discCX[ra] + scratch.discCX[rb]) * 0.5, (scratch.discCY[ra] + scratch.discCY[rb]) * 0.5)
            scratch.polyA.removeAll(keepingCapacity: true)
            for i in 0..<24 {
                let useA = scratch.discH[ba + i] >= scratch.discH[bb + i]
                let bIdx = (useA ? ba : bb) + i
                scratch.polyA.append(V2(
                    scratch.discPX[bIdx] + pad * ring24Sin[i],
                    scratch.discPY[bIdx] + pad * ring24Cos[i]
                ))
            }
            for i in 0..<24 {
                VectorPrimitives.emitTri(mid, scratch.polyA[i], scratch.polyA[(i + 1) % 24], packedColor: packedColor, clipToBody: clipToBody, out: &out)
            }
        }
    }

    /// 发射两圆公切胶囊（复用 scratch.polyA）
    static func emitCapsule2D(
        a: V2, ra: Float, b: V2, rb: Float,
        packedColor: UInt32,
        clipToBody: Bool = true,
        scratch: SpeciesScratch,
        out: inout [VectorVertex]
    ) {
        guard ra > 0.05 || rb > 0.05 else { return }
        let d = hypot(b.x - a.x, b.y - a.y)
        if d <= abs(ra - rb) + 0.01 {
            if ra >= rb {
                emitDisc24(center: a, radius: ra, packedColor: packedColor, clipToBody: clipToBody, out: &out)
            } else {
                emitDisc24(center: b, radius: rb, packedColor: packedColor, clipToBody: clipToBody, out: &out)
            }
            return
        }
        let ang = atan2(b.y - a.y, b.x - a.x)
        let q = acos(CatMath.clamp((ra - rb) / max(d, 1e-3), -1, 1))
        scratch.polyA.removeAll(keepingCapacity: true)
        let steps = 12
        for i in 0...steps {
            let t = ang + q + Float(i) / Float(steps) * (CatMath.tau - 2.0 * q)
            scratch.polyA.append(V2(a.x + cos(t) * ra, a.y + sin(t) * ra))
        }
        for i in 0...steps {
            let t = ang - q + Float(i) / Float(steps) * (2.0 * q)
            scratch.polyA.append(V2(b.x + cos(t) * rb, b.y + sin(t) * rb))
        }
        let mid = (a + b) * 0.5
        let cnt = scratch.polyA.count
        for i in 0..<cnt {
            VectorPrimitives.emitTri(mid, scratch.polyA[i], scratch.polyA[(i + 1) % cnt], packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    static func emitDisc24(center: V2, radius: Float, packedColor: UInt32, clipToBody: Bool = true, out: inout [VectorVertex]) {
        guard radius > 0.05 else { return }
        let lut = UnitCircleLUT.ring24
        for i in 0..<24 {
            let u0 = lut[i], u1 = lut[(i + 1) % 24]
            VectorPrimitives.emitTri(center, center + u0 * radius, center + u1 * radius, packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    /// 3D 椭球正交投影帧（值类型）
    struct EllipsoidFrame {
        let q: V3
        let e1: V3
        let e2: V3
        let cx: Float
        let cy: Float
        let depth: Float
        let ax0: V2
        let ax1: V2
        let ax2: V2

        init(center: V3, axes: (V3, V3, V3)) {
            let u = viewDir
            let d0 = simd_dot(axes.0, u) / max(1e-6, simd_dot(axes.0, axes.0))
            let d1 = simd_dot(axes.1, u) / max(1e-6, simd_dot(axes.1, axes.1))
            let d2 = simd_dot(axes.2, u) / max(1e-6, simd_dot(axes.2, axes.2))
            let qv = CatMath.nrm(V3(d0, d1, d2), fallback: V3(0, 0, 1))
            let up = abs(qv.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
            let e1v = CatMath.nrm(simd_cross(up, qv), fallback: V3(1, 0, 0))
            let e2v = simd_cross(qv, e1v)
            let pc = CatMath.project22(center)
            let p0 = CatMath.project22(axes.0)
            let p1 = CatMath.project22(axes.1)
            let p2 = CatMath.project22(axes.2)
            self.q = qv; self.e1 = e1v; self.e2 = e2v
            self.cx = pc.x; self.cy = pc.y; self.depth = pc.depth
            self.ax0 = V2(p0.x, p0.y); self.ax1 = V2(p1.x, p1.y); self.ax2 = V2(p2.x, p2.y)
        }

        @inline(__always)
        func at(_ x: Float, _ y: Float, _ z: Float) -> V2 {
            V2(cx + ax0.x * x + ax1.x * y + ax2.x * z, cy + ax0.y * x + ax1.y * y + ax2.y * z)
        }

        @inline(__always)
        func rim(_ ang: Float) -> V2 {
            let ca = cos(ang), sa = sin(ang)
            return at(e1.x * ca + e2.x * sa, e1.y * ca + e2.y * sa, e1.z * ca + e2.z * sa)
        }
    }

    static func emitEllipsoidFrameFill(
        _ frame: EllipsoidFrame, segs: Int = 28,
        packedColor: UInt32, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<segs {
            scratch.polyA.append(frame.rim(Float(i) / Float(segs) * CatMath.tau))
        }
        let c = V2(frame.cx, frame.cy)
        for i in 0..<segs {
            VectorPrimitives.emitTri(c, scratch.polyA[i], scratch.polyA[(i + 1) % segs], packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    static func emitSphericalCap(
        _ frame: EllipsoidFrame, dir: V3, threshold: Float,
        packedColor: UInt32, segs: Int = 24, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        let u = CatMath.nrm(dir)
        let q = frame.q
        let s = simd_dot(u, q)
        let o = sqrt(max(0, 1.0 - threshold * threshold))
        let perp = q - u * s
        let n = simd_length(perp)
        let fallback = abs(u.y) < 0.9 ? CatMath.nrm(V3(u.z, 0, -u.x)) : V3(1, 0, 0)
        let g = CatMath.nrm(perp, fallback: fallback)
        let m = simd_cross(u, g)
        let k: Float = n < 1e-5 ? (s > 0 ? -2.0 : 2.0) : -threshold * s / max(1e-6, o * n)
        if k >= 1.0 && s < threshold { return }
        let halfAng: Float = k >= 1.0 ? 0.0 : (k <= -1.0 ? .pi : acos(k))
        if halfAng == 0.0 {
            emitEllipsoidFrameFill(frame, segs: 36, packedColor: packedColor, clipToBody: clipToBody, scratch: scratch, out: &out)
            return
        }
        @inline(__always)
        func sample(_ ang: Float) -> V3 {
            u * threshold + g * (o * cos(ang)) + m * (o * sin(ang))
        }
        scratch.polyA.removeAll(keepingCapacity: true)
        let arcSteps = max(6, Int(ceil(Float(segs) * halfAng / .pi)))
        for i in 0...arcSteps {
            let v = sample(halfAng * (2.0 * Float(i) / Float(arcSteps) - 1.0))
            scratch.polyA.append(frame.at(v.x, v.y, v.z))
        }
        if halfAng < .pi {
            let edge = sample(halfAng)
            let a0 = atan2(simd_dot(edge, frame.e2), simd_dot(edge, frame.e1))
            let diff = atan2(simd_dot(u, frame.e2), simd_dot(u, frame.e1)) - a0
            let sweep = atan2(sin(diff), cos(diff))
            let rSteps = max(1, Int(ceil(abs(sweep) * 6.0)))
            for i in 1..<(2 * rSteps) {
                scratch.polyA.append(frame.rim(a0 + sweep * Float(i) / Float(rSteps)))
            }
        }
        emitCentroidFan(scratch.polyA, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitProfilePatch(
        _ frame: EllipsoidFrame, curve: [V3],
        packedColor: UInt32, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        let n = curve.count
        guard n >= 3 else { return }
        scratch.dots.removeAll(keepingCapacity: true)
        for i in 0..<n { scratch.dots.append(simd_dot(curve[i], frame.q)) }
        var start = 0
        while start < n && scratch.dots[start] > 0 { start += 1 }
        if start < n {
            var hiddenCount = 0
            while hiddenCount < n && scratch.dots[(start + hiddenCount) % n] <= 0 { hiddenCount += 1 }
            if hiddenCount == n { return }
        }
        @inline(__always)
        func edgeAngle(_ i: Int, _ j: Int) -> Float {
            let t = scratch.dots[i] / (scratch.dots[i] - scratch.dots[j])
            let p = CatMath.lerpV(curve[i], curve[j], t)
            return atan2(simd_dot(p, frame.e2), simd_dot(p, frame.e1))
        }
        scratch.polyA.removeAll(keepingCapacity: true)
        var exitAng: Float? = nil
        var firstEnterAng: Float? = nil
        func appendRimArc(_ a0: Float, _ a1: Float) {
            var delta = (a1 - a0).truncatingRemainder(dividingBy: CatMath.tau)
            if delta < 0 { delta += CatMath.tau }
            if delta > .pi * 1.5 { delta -= CatMath.tau }
            let steps = max(1, Int(ceil(abs(delta) * 6.0)))
            for s in 1..<steps {
                scratch.polyA.append(frame.rim(a0 + delta * Float(s) / Float(steps)))
            }
        }
        for step in 0..<n {
            let i = (start + step) % n
            let j = (i + 1) % n
            if scratch.dots[i] > 0 {
                scratch.polyA.append(frame.at(curve[i].x, curve[i].y, curve[i].z))
            }
            if (scratch.dots[i] > 0) != (scratch.dots[j] > 0) {
                let ang = edgeAngle(i, j)
                if scratch.dots[j] > 0 {
                    if let ex = exitAng { appendRimArc(ex, ang) }
                    else { firstEnterAng = ang }
                } else {
                    exitAng = ang
                }
                scratch.polyA.append(frame.rim(ang))
            }
        }
        if let ex = exitAng, let en = firstEnterAng {
            appendRimArc(ex, en)
        }
        emitCentroidFan(scratch.polyA, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitHeadSpot(
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        radii: V3, dir: V3, angle: Float,
        packedColor: UInt32, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        let axX = headAxisX * radii.x
        let axY = headAxisY * radii.y
        let axZ = headAxisZ * radii.z
        let vd = viewDir
        let p = CatMath.nrm(V3(
            simd_dot(axX, vd) / max(1e-6, simd_dot(axX, axX)),
            simd_dot(axY, vd) / max(1e-6, simd_dot(axY, axY)),
            simd_dot(axZ, vd) / max(1e-6, simd_dot(axZ, axZ))
        ), fallback: V3(0, 0, 1))
        let f = CatMath.nrm(dir)
        let ref = abs(f.y) < 0.9 ? V3(0, 1, 0) : V3(1, 0, 0)
        let h = CatMath.nrm(simd_cross(f, ref))
        let m = simd_cross(f, h)
        let cA = cos(angle), sA = sin(angle)
        let dotFP = simd_dot(f, p)
        if dotFP < -cA { return }
        var visible = dotFP > 0
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<28 {
            let t = Float(i) / 28.0 * CatMath.tau
            var x = f * cA + h * (cos(t) * sA) + m * (sin(t) * sA)
            let d = simd_dot(x, p)
            if d > 0 {
                visible = true
            } else {
                x = CatMath.nrm(x - p * d) * 1.05
            }
            let w = headPos + axX * x.x + axY * x.y + axZ * x.z
            let pr = CatMath.project22(w)
            scratch.polyA.append(V2(pr.x, pr.y))
        }
        guard visible else { return }
        emitCentroidFan(scratch.polyA, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitCheekContour(
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        cheek: LocalEllipsoid, scale: Float,
        packedColor: UInt32, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        let p0 = CatMath.project22(headAxisX)
        let p1 = CatMath.project22(headAxisY)
        let p2 = CatMath.project22(headAxisZ)
        let ax0 = V2(p0.x, p0.y), ax1 = V2(p1.x, p1.y), ax2 = V2(p2.x, p2.y)
        let center = CatMath.project22(headPos + headAxisY * (cheek.y * scale) + headAxisZ * (cheek.z * scale))
        let offX = ax0 * (cheek.x * scale)
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<40 {
            let a = Float(i) / 40.0 * CatMath.tau
            let ca = cos(a), sa = sin(a)
            let f0 = (ax0.x * ca + ax0.y * sa) * cheek.r.x * scale
            let f1 = (ax1.x * ca + ax1.y * sa) * cheek.r.y * scale
            let f2 = (ax2.x * ca + ax2.y * sa) * cheek.r.z * scale
            let len = max(1e-5, sqrt(f0 * f0 + f1 * f1 + f2 * f2))
            let sgn: Float = (offX.x * ca + offX.y * sa) > 0 ? 1.0 : -1.0
            let pt = V2(center.x, center.y) + offX * sgn
                + ax0 * (cheek.r.x * scale * f0 / len)
                + ax1 * (cheek.r.y * scale * f1 / len)
                + ax2 * (cheek.r.z * scale * f2 / len)
            scratch.polyA.append(pt)
        }
        emitCentroidFan(scratch.polyA, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitHeadEllipsoidContour(
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        rx: Float, ry: Float, rz: Float,
        packedColor: UInt32, clipToBody: Bool = true,
        scratch: SpeciesScratch, out: inout [VectorVertex]
    ) {
        let p0 = CatMath.project22(headAxisX)
        let p1 = CatMath.project22(headAxisY)
        let p2 = CatMath.project22(headAxisZ)
        let ax0 = V2(p0.x, p0.y), ax1 = V2(p1.x, p1.y), ax2 = V2(p2.x, p2.y)
        let c = CatMath.project22(headPos)
        scratch.polyA.removeAll(keepingCapacity: true)
        for i in 0..<40 {
            let a = Float(i) / 40.0 * CatMath.tau
            let ca = cos(a), sa = sin(a)
            let f0 = (ax0.x * ca + ax0.y * sa) * rx
            let f1 = (ax1.x * ca + ax1.y * sa) * ry
            let f2 = (ax2.x * ca + ax2.y * sa) * rz
            let len = max(1e-5, sqrt(f0 * f0 + f1 * f1 + f2 * f2))
            scratch.polyA.append(V2(c.x, c.y) + ax0 * (rx * f0 / len) + ax1 * (ry * f1 / len) + ax2 * (rz * f2 / len))
        }
        emitCentroidFan(scratch.polyA, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitCentroidFan(_ pts: [V2], packedColor: UInt32, clipToBody: Bool, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        var sum = V2(0, 0)
        for p in pts { sum += p }
        let c = sum / Float(pts.count)
        for i in 0..<pts.count {
            VectorPrimitives.emitTri(c, pts[i], pts[(i + 1) % pts.count], packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    static func emitClippedPolyline(_ pts: [V2], width: Float, packedColor: UInt32, clipToBody: Bool = true, out: inout [VectorVertex]) {
        let start = out.count
        VectorPrimitives.emitPolyline(pts, closed: false, width: width, packedColor: packedColor, out: &out)
        if clipToBody {
            for i in start..<out.count {
                out[i].flags |= 1
            }
        }
    }

    static func buildFaceProfile(planes: [(V3, Float)], axis: V3, smoothPasses: Int) -> [V3] {
        let u = CatMath.nrm(axis)
        let t = V3(1, 0, 0)
        let q = V3(0, u.z, -u.y)
        func dir(_ phi: Float, _ lat: Float) -> V3 {
            u * cos(lat) + (t * cos(phi) + q * sin(phi)) * sin(lat)
        }
        var lats = [Float](repeating: 0, count: 64)
        for i in 0..<64 {
            let phi = Float(i) / 64.0 * CatMath.tau
            var lat: Float = 1.6
            while lat > 0.1 {
                let d = dir(phi, lat)
                var inside = false
                for (n, th) in planes {
                    if simd_dot(d, n) > th { inside = true; break }
                }
                if inside { break }
                lat -= 0.005
            }
            lats[i] = lat
        }
        for _ in 0..<smoothPasses {
            let prev = lats
            for i in 0..<64 {
                lats[i] = (prev[(i + 63) % 64] + 2.0 * prev[i] + prev[(i + 1) % 64]) * 0.25
            }
        }
        return (0..<64).map { i in
            dir(Float(i) / 64.0 * CatMath.tau, lats[i])
        }
    }
}
