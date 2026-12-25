import Foundation
import simd

/// 单个已解算帧的 GPU 上传数据容器（复用内部数组容量，热路径零频繁堆分配）
final class SolvedCatFrame {
    var ellipsoids: [EllipsoidGPU] = []
    var segments: [SegmentGPU] = []
    var backFXVertices: [VectorVertex] = []
    var stripeVertices: [VectorVertex] = []
    var faceVertices: [VectorVertex] = []
    var frontFXVertices: [VectorVertex] = []
    var uniforms = SDFUniforms(
        gridBounds: V4(-64, -100, 0.5, 2.0),
        counts: SIMD4<Int32>(0, 0, 160, 160),
        blendParams: V4(5.0, 2.0, 3.1, 0.16),
        earTips: V4(0, 0, 0, 0),
        shadowOrigin: V4(0, 0, 1.0, CatMath.sinElev),
        colorsFur: V4(0, 0, 0, 1),
        colorsRim: V4(0.25, 0.25, 0.25, 1),
        colorsSticker: GlobalPalette.sticker,
        viewScale: V4(110, 110, 0, -34),
        drawFlags: V4(1.16, 1.0, 1.0, 0)
    )

    init() {
        ellipsoids.reserveCapacity(150)
        segments.reserveCapacity(200)
        backFXVertices.reserveCapacity(256)
        stripeVertices.reserveCapacity(1024)
        faceVertices.reserveCapacity(256)
        frontFXVertices.reserveCapacity(512)
    }

    func reset() {
        ellipsoids.removeAll(keepingCapacity: true)
        segments.removeAll(keepingCapacity: true)
        backFXVertices.removeAll(keepingCapacity: true)
        stripeVertices.removeAll(keepingCapacity: true)
        faceVertices.removeAll(keepingCapacity: true)
        frontFXVertices.removeAll(keepingCapacity: true)
    }
}

/// 1:1 忠实移植 `app.js` CatRig 的 3D 骨骼解算、椭球采样、条纹与面部矢量生成器
final class SkeletonSolver {
    static let maxEllipsoids = 150
    static let partBody: Int = 0
    static let partLegBase: Int = 1 // 1..4 = FL, FR, BL, BR
    static let partTail: Int = 5
    static let partSkull: Int = 6
    static let partEarL: Int = 7
    static let partEarR: Int = 8

    // 阴影斜向偏移常量（对应 app.js `L=.34, P=.13, EA=34`）
    private static let shadowShearX: Float = 0.34
    private static let shadowShearZ: Float = 0.13
    private static let shadowFalloffH: Float = 34.0

    // 猫耳基准曲线参数（对应 app.js `lq`）
    private static let earTipX: Float = 15.5
    private static let earTipY: Float = 41.0
    private static let earTipZ: Float = -2.5
    private static let earHeight: Float = 25.0

    // 内部临时缓冲（复用避免每帧分配）
    private struct RawEllipsoid {
        var part: Int
        var worldY: Float
        var cx: Float
        var cy: Float
        var cz: Float      // depth
        var bq: Float      // m00
        var sq: Float      // m01
        var xq: Float      // m11
        var lV: Float      // inv00
        var rV: Float      // inv01
        var eV: Float      // inv11
        var mV: Float      // gradX
        var mY: Float      // gradY
        var dz2: Float     // _
        var maxBoundSq: Float // Pq
        var radiusEst: Float  // wq
        var shX: Float
        var shZ: Float
        var sh00: Float
        var sh01: Float
        var sh11: Float
        var shMinR: Float
    }

    private struct RawPartRange {
        var part: Int
        var a: Int
        var b: Int
        var rimKind: Int
    }

    private struct RootFrame {
        var x: Float
        var y: Float
        var z: Float
        var pivotY: Float
        var sq: Float
        var kx: Float
        var lift: Float
        var cy: Float, sy: Float
        var cp: Float, sp: Float
        var cr: Float, sr: Float

        func rot(_ v: V3) -> V3 {
            let iA = v.x * cr - v.y * sr
            let w  = v.x * sr + v.y * cr
            let b  = w * cp - v.z * sp
            let qA = w * sp + v.z * cp
            return V3(iA * cy + qA * sy, b, -iA * sy + qA * cy)
        }

        func dir(_ v: V3) -> V3 { rot(v) }
        func vec(_ v: V3) -> V3 { rot(V3(v.x * kx, v.y * sq, v.z * kx)) }
        func pt(_ p: V3) -> V3 {
            let t = rot(V3(p.x * kx, p.y * sq - pivotY, p.z * kx))
            return V3(t.x + x, t.y + pivotY + y + lift, t.z + z)
        }
    }

    private struct SolvedLeg {
        var hip: V3
        var knee: V3
        var paw: V3
        var foot: V3
        var toe: V3
        var dir: V3
        var side: Float
        var front: Bool
    }

    private struct EarSection {
        var x: Float
        var y: Float
        var z: Float
        var hw: Float
        var th: Float
        var a: Float
        var b: Float
    }

    private var rawEllipsoids: [RawEllipsoid] = []
    private var rawRanges: [RawPartRange] = []
    private var tailPoints: [V3] = []
    private var scratchLeft: [V2] = []
    private var scratchRight: [V2] = []
    private var scratchPoly: [V2] = []
    private var lastLiveSpan: Float = 152.0

    init() {
        rawEllipsoids.reserveCapacity(Self.maxEllipsoids)
        rawRanges.reserveCapacity(16)
        tailPoints.reserveCapacity(16)
        scratchLeft.reserveCapacity(64)
        scratchRight.reserveCapacity(64)
        scratchPoly.reserveCapacity(64)
    }

    /// 完整解算一帧骨骼 + GPU SDF 图元 + 橘猫条纹/眼睛/口腔/加载圈 + 全部前后层特效顶点
    func solve(
        pose: CatPose,
        coat: CoatStyle,
        renderScale: Float,
        highDetail: Bool = false,
        gridRes: Int = 160,
        viewScale: V4 = V4(110.0, 110.0, 0.0, -34.0),
        hitRings: [HitRingEffect] = [],
        out: SolvedCatFrame
    ) {
        out.reset()
        rawEllipsoids.removeAll(keepingCapacity: true)
        rawRanges.removeAll(keepingCapacity: true)
        tailPoints.removeAll(keepingCapacity: true)

        let species = CatSpecies.shared
        let dim = species.dimensions
        let bodyR = species.body
        let se = CatMath.sinElev
        let ce = CatMath.cosElev

        // 1. 根坐标系变换（对应 app.js `gV`）
        let sq = CatMath.clamp(pose.root.squash, 0.4, 2.0)
        var rf = RootFrame(
            x: pose.root.x, y: pose.root.y, z: pose.root.z,
            pivotY: pose.root.pivotY, sq: sq, kx: 1.0 / sqrt(sq), lift: 0,
            cy: cos(pose.root.yaw), sy: sin(pose.root.yaw),
            cp: cos(pose.root.pitch), sp: sin(pose.root.pitch),
            cr: cos(pose.root.roll), sr: sin(pose.root.roll)
        )

        let pelvisL = V3(pose.pelvis.x, pose.pelvis.y, pose.pelvis.z)
        let chestL  = V3(pose.chest.x, pose.chest.y, pose.chest.z)
        let spineVec = chestL - pelvisL
        let spineDir = CatMath.nrm(spineVec)
        let spineLen = simd_length(spineVec)
        let upAmount = CatMath.smoothstep(0.05, 0.85, spineDir.y)
        let fwdAxis = CatMath.nrm(V3(spineDir.x, 0, max(spineDir.z, -6.0) + 9.0 + 6.0 * upAmount))
        let rightAxis = V3(fwdAxis.z, 0, -fwdAxis.x)

        func torsoOffset(_ base: V3, _ sideSign: Float, _ sx: Float, _ sy: Float, _ sz: Float, _ roll: Float) -> V3 {
            let cs = cos(roll), sn = sin(roll)
            let cV = sideSign * sx
            let uV = -sy
            let dV = cV * cs - uV * sn
            let gV = cV * sn + uV * cs
            return V3(base.x, base.y + gV, base.z) + rightAxis * dV + fwdAxis * sz
        }

        var backDir = CatMath.nrm(V3(-fwdAxis.x * upAmount, 1.0 - upAmount, -fwdAxis.z * upAmount))
        backDir = CatMath.nrm(backDir + spineDir * (-simd_dot(backDir, spineDir)), fallback: V3(0, 1, 0))
        let midBend = CatMath.clamp(1.5 + (28.0 - spineLen) * 0.35, -2.0, 7.0)
        let midL = CatMath.lerpV(pelvisL, chestL, 0.5) + backDir * midBend
        let minTorsoLift = 8.0 - min(rf.pt(pelvisL).y - pose.root.y, rf.pt(chestL).y - pose.root.y)
        rf.lift = max(0.0, minTorsoLift)

        // 2. 头部坐标系（对应 app.js `cA` 头部部分）
        let hw = pose.head
        let hcy = cos(hw.yaw), hsy = sin(hw.yaw)
        let hcp = cos(hw.pitch), hsp = sin(hw.pitch)
        let hcr = cos(hw.roll), hsr = sin(hw.roll)
        func headLocalRot(_ vx: Float, _ vy: Float, _ vz: Float) -> V3 {
            let vq = vx * hcr - vy * hsr
            let mq = vx * hsr + vy * hcr
            let jq = mq * hcp - vz * hsp
            let sv = mq * hsp + vz * hcp
            return V3(vq * hcy + sv * hsy, jq, -vq * hsy + sv * hcy)
        }
        let hs = species.headScale
        let headAxisX = rf.vec(headLocalRot(hs, 0, 0))
        let headAxisY = rf.vec(headLocalRot(0, hs, 0))
        let headAxisZ = rf.vec(headLocalRot(0, 0, hs))
        var headPos = rf.pt(CatMath.lerpV(chestL, V3(hw.x, hw.y, hw.z), species.headPull))
        let skull = dim.skull
        let skullLowest = simd_length(V3(headAxisX.y * skull.x, headAxisY.y * skull.y, headAxisZ.y * skull.z))
        headPos.y += max(0.0, skullLowest - (headPos.y - pose.root.y))

        func headPt(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
            headPos + headAxisX * lx + headAxisY * ly + headAxisZ * lz
        }

        // 3. 四肢双骨逆向运动学（对应 app.js `uV`）
        func solveIK(_ hip: V3, _ target: V3, _ l1In: Float, _ l2In: Float, _ pole: V3) -> (knee: V3, paw: V3) {
            var l1 = l1In, l2 = l2In
            var g = target - hip
            var x = simd_length(g)
            let maxReach = (l1 + l2) * 0.985
            var endPos = target
            if x > maxReach {
                let r = min(x / maxReach, 1.7)
                l1 *= r; l2 *= r
                if x > maxReach * 1.7 {
                    endPos = hip + g * (maxReach * 1.7 / x)
                    g = endPos - hip
                    x = maxReach * 1.7
                }
            }
            let a = CatMath.nrm(g, fallback: V3(0, -1, 0))
            let c = max(x, abs(l1 - l2) + 0.5)
            var h = pole + a * (-simd_dot(pole, a))
            if simd_length(h) < 0.05 {
                h = V3(0, 1, 0) + a * (-a.y)
            }
            h = CatMath.nrm(h, fallback: V3(0, 1, 0))
            let p = CatMath.clamp((l1 * l1 - l2 * l2 + c * c) / (2.0 * c), -l1, l1)
            let t = sqrt(max(0.0, l1 * l1 - p * p))
            return (hip + a * p + h * t, endPos)
        }

        func buildLeg(_ sideSign: Float, _ front: Bool, _ leg: CatPose.LegTarget) -> SolvedLeg {
            let hipL = front
                ? torsoOffset(chestL, sideSign, 8.6, 5.0 + 1.0 * upAmount, 1.0 + 9.5 * upAmount, pose.chest.roll)
                : torsoOffset(pelvisL, sideSign, 9.2 + 2.0 * upAmount, 5.0 - 4.0 * upAmount, 2.5 * upAmount, pose.pelvis.roll)
            let liftK = CatMath.smoothstep(4.0, 16.0, leg.y)
            let curlK = CatMath.clamp(leg.curl, 0.0, 1.0)
            let baseDir = CatMath.nrm(V3(0.1 * sideSign, 0, 1.0) + fwdAxis * 0.6)
            let pawTarget = V3(leg.x, leg.y + 4.6, leg.z)
            let reachDir = CatMath.nrm(pawTarget - hipL, fallback: V3(0, -1, 0))
            let sideCross = simd_cross(reachDir, rightAxis)
            let bendSign: Float = front ? -1.0 : 1.0
            let dotR = simd_dot(reachDir, rightAxis)
            let pole = (sideCross * bendSign)
                + (front ? V3(0, 1, 0) : fwdAxis) * (0.7 * bendSign * dotR * dotR)
                + rightAxis * (0.28 * sideSign)
            let ik = front
                ? solveIK(hipL, pawTarget, dim.upper, dim.fore, pole)
                : solveIK(hipL, pawTarget, dim.thigh, dim.shin, pole)
            let shinDir = CatMath.nrm(CatMath.nrm(ik.paw - ik.knee, fallback: V3(0, -1, 0)) + fwdAxis * (front ? 0.9 : 0.0))
            var footDir = CatMath.nrm(CatMath.lerpV(baseDir, shinDir, liftK * 0.85), fallback: baseDir)
            footDir = CatMath.nrm(CatMath.lerpV(footDir, V3(0, -1, -0.25), curlK * 0.8), fallback: baseDir)
            var footL = ik.paw + footDir * 1.8
            footL.y -= 0.2
            return SolvedLeg(
                hip: rf.pt(hipL),
                knee: rf.pt(ik.knee),
                paw: rf.pt(ik.paw),
                foot: rf.pt(footL),
                toe: rf.pt(footL + footDir * 6.5),
                dir: footDir,
                side: sideSign,
                front: front
            )
        }

        let legFL = buildLeg(1, true, pose.legFL)
        let legFR = buildLeg(-1, true, pose.legFR)
        let legBL = buildLeg(1, false, pose.legBL)
        let legBR = buildLeg(-1, false, pose.legBR)

        // 4. 12 节软尾链（对应 app.js 尾巴递推）
        let tailState = pose.tail
        let tailN = dim.tailN
        let segLen = dim.tailLen / Float(tailN)
        func tailRadius(_ i: Float) -> Float {
            CatMath.lerp(dim.tailR0, dim.tailR1, pow(i / Float(tailN), 0.9))
        }
        var tFwd = V3(-fwdAxis.x * cos(tailState.lift), sin(tailState.lift), -fwdAxis.z * cos(tailState.lift))
        var tUp  = V3(fwdAxis.x * sin(tailState.lift), cos(tailState.lift), fwdAxis.z * sin(tailState.lift))
        tFwd = CatMath.rotAxis(tFwd, V3(0, 1, 0), -tailState.side)
        tUp  = CatMath.rotAxis(tUp,  V3(0, 1, 0), -tailState.side)
        let tailBaseL = pelvisL + spineDir * (-9.0 - upAmount) + fwdAxis * (-3.0 - 7.0 * upAmount) + backDir * (3.0 * (1.0 - upAmount))
        tFwd = rf.dir(tFwd)
        tUp  = rf.dir(tUp)
        var t0 = rf.pt(tailBaseL)
        let groundY = pose.root.y
        let gFactor = CatMath.clamp(tailState.ground, 0.0, 1.0)
        if gFactor > 0 {
            t0.y = max(t0.y, CatMath.lerp(t0.y, groundY + tailRadius(0), gFactor))
        }
        tailPoints.append(t0)

        var prevWave: Float = 0
        let flatDir = rf.dir(CatMath.rotAxis(V3(-fwdAxis.x, 0, -fwdAxis.z), V3(0, 1, 0), -tailState.side))
        let fLen = hypot(flatDir.x, flatDir.z)
        var d2 = fLen > 0.05 ? V2(flatDir.x / fLen, flatDir.z / fLen) : V2(0, 1)

        for i in 1...tailN {
            let sideVec = simd_cross(tUp, tFwd)
            let s = Float(i) / Float(tailN)
            let wave = tailState.wave * sin(tailState.phase - 3.6 * s) * (0.15 + 0.85 * s)
            let dSide = tailState.curlSide / Float(tailN) + (wave - prevWave)
            let dUp = tailState.curlUp / Float(tailN)
            prevWave = wave

            let sV = CatMath.nrm(tFwd + sideVec * (-tan(CatMath.clamp(dSide, -1.2, 1.2))))
            let nextFwd0 = sV * cos(dUp) + tUp * sin(dUp)
            tUp = CatMath.nrm(tUp + sV * (-sin(dUp) / max(0.2, cos(dUp))))
            tFwd = CatMath.nrm(nextFwd0)
            tUp = CatMath.nrm(tUp + tFwd * (-simd_dot(tUp, tFwd)))

            let prevPt = tailPoints[i - 1]
            var curPt = prevPt + tFwd * segLen
            let minY = groundY + tailRadius(Float(i))
            if gFactor > 0 && curPt.y < minY {
                let savedPt = curPt
                let savedUp = tUp
                let kV = min(1.0, (minY - curPt.y) / segLen)
                let newY = CatMath.lerp(curPt.y, minY, gFactor)
                let dy = CatMath.clamp(newY - prevPt.y, -segLen, segLen)
                let hR = sqrt(max(0.05, segLen * segLen - dy * dy))
                let zPush = max(0.0, 0.45 - (tFwd.x * d2.x + tFwd.z * d2.y))
                var vx = tFwd.x + d2.x * zPush
                var vz = tFwd.z + d2.y * zPush
                let vl = max(1e-5, hypot(vx, vz))
                vx /= vl; vz /= vl
                curPt = V3(prevPt.x + vx * hR, newY, prevPt.z + vz * hR)
                tFwd = CatMath.nrm(curPt - prevPt)
                tUp = CatMath.nrm((tUp + V3(0, 1, 0) * (3.0 * kV * gFactor)) + tFwd * (-simd_dot(tUp + V3(0, 1, 0) * (3.0 * kV * gFactor), tFwd)), fallback: V3(0, 1, 0))
                if gFactor < 1.0 {
                    curPt = CatMath.lerpV(savedPt, curPt, gFactor)
                    tFwd = CatMath.nrm(curPt - prevPt)
                    tUp = CatMath.lerpV(savedUp, tUp, gFactor)
                    tUp = CatMath.nrm(tUp + tFwd * (-simd_dot(tUp, tFwd)), fallback: savedUp)
                }
            }
            let hMag = hypot(tFwd.x, tFwd.z)
            let nx = d2.x * (1.0 - hMag) + tFwd.x
            let nz = d2.y * (1.0 - hMag) + tFwd.z
            let nl = max(1e-5, hypot(nx, nz))
            d2 = V2(nx / nl, nz / nl)
            tailPoints.append(curPt)
        }

        // 5. 骨骼投影世界关键点
        let pelvisW = rf.pt(pelvisL)
        let chestW = rf.pt(chestL)
        let midW = rf.pt(midL)
        let neckCtlL = chestL + spineDir * 6.0
        let neckCtlW = rf.pt(neckCtlL)

        // 6. 离散采样为 3D 椭球（对应 app.js `jq` + `YA`）
        let axX = rf.vec(V3(1, 0, 0))
        let axY = rf.vec(V3(0, 1, 0))
        let axZ = rf.vec(V3(0, 0, 1))
        func sym(_ i: Int, _ j: Int) -> Float {
            func comp(_ v: V3, _ k: Int) -> Float { k == 0 ? v.x : (k == 1 ? v.y : v.z) }
            return comp(axX, i) * comp(axX, j) + comp(axY, i) * comp(axY, j) + comp(axZ, i) * comp(axZ, j)
        }
        let p00 = sym(0, 0), p01 = sym(0, 1), p02 = sym(0, 2)
        let p11 = sym(1, 1), p12 = sym(1, 2), p22 = sym(2, 2)

        func addEllipsoid(_ part: Int, _ pos: V3, _ c00: Float, _ c01: Float, _ c02: Float, _ c11: Float, _ c12: Float, _ c22: Float, _ clampGroundY: Float?) {
            guard rawEllipsoids.count < Self.maxEllipsoids else { return }
            var y = c00, f = c01, j = c02, g = c11, x = c12, a = c22
            if let gy = clampGroundY {
                let e = sqrt(max(0.0, g))
                let s = pos.y - gy
                if s < e {
                    let u = max(0.3, s / max(1e-5, e))
                    let m = pow(u, -0.22)
                    f *= u * m; x *= u * m; g *= u * u
                    y *= m * m; j *= m * m; a *= m * m
                }
            }
            let cx = pos.x
            let cy = pos.z * se - pos.y * ce
            let cz = pos.z * ce + pos.y * se
            let bq = y
            let sqVal = j * se - f * ce
            let xq = a * se * se - 2.0 * x * se * ce + g * ce * ce
            let tVal = j * ce + f * se
            let rVal = a * se * ce + x * (se * se - ce * ce) - g * se * ce
            let ia = a * ce * ce + 2.0 * x * se * ce + g * se * se
            let det = max(bq * xq - sqVal * sqVal, 1e-6)
            let lV = xq / det, rV = -sqVal / det, eV = bq / det
            let mV = lV * tVal + rV * rVal
            let mY = rV * tVal + eV * rVal
            let dz2 = max(0.0, ia - (mV * tVal + mY * rVal))
            let maxBoundSq = bq + xq
            let radiusEst = sqrt(max(0.0, (bq + xq) * 0.5))

            // 地面投影协方差
            let sb = exp(-max(0.0, pos.y) / Self.shadowFalloffH)
            let qA = Self.shadowShearX * sb
            let qI = Self.shadowShearZ * sb
            let dI = Self.shadowFalloffH * (1.0 - sb)
            let shX = pos.x + Self.shadowShearX * dI
            let shZ = pos.z + Self.shadowShearZ * dI
            let sh00 = y + 2.0 * qA * f + qA * qA * g
            let sh01 = j + qA * x + qI * f + qA * qI * g
            let sh11 = a + 2.0 * qI * x + qI * qI * g
            let avg = (sh00 + sh11) * 0.5
            let rad = hypot((sh00 - sh11) * 0.5, sh01)
            let shMinR = sqrt(max(0.0, part >= Self.partEarL ? avg + rad : avg - rad))

            rawEllipsoids.append(RawEllipsoid(
                part: part, worldY: pos.y, cx: cx, cy: cy, cz: cz,
                bq: bq, sq: sqVal, xq: xq, lV: lV, rV: rV, eV: eV,
                mV: mV, mY: mY, dz2: dz2, maxBoundSq: maxBoundSq, radiusEst: radiusEst,
                shX: shX, shZ: shZ, sh00: sh00, sh01: sh01, sh11: sh11, shMinR: shMinR
            ))
        }

        func addSphere(_ part: Int, _ pos: V3, _ radius: Float, _ gy: Float?) {
            let r2 = radius * radius
            addEllipsoid(part, pos, p00 * r2, p01 * r2, p02 * r2, p11 * r2, p12 * r2, p22 * r2, gy)
        }

        func addOriented(_ part: Int, _ pos: V3, _ ax0: V3, _ ax1: V3, _ ax2: V3, _ r0: Float, _ r1: Float, _ r2: Float) {
            let a0 = r0 * r0, a1 = r1 * r1, a2 = r2 * r2
            let c00 = ax0.x * ax0.x * a0 + ax1.x * ax1.x * a1 + ax2.x * ax2.x * a2
            let c01 = ax0.x * ax0.y * a0 + ax1.x * ax1.y * a1 + ax2.x * ax2.y * a2
            let c02 = ax0.x * ax0.z * a0 + ax1.x * ax1.z * a1 + ax2.x * ax2.z * a2
            let c11 = ax0.y * ax0.y * a0 + ax1.y * ax1.y * a1 + ax2.y * ax2.y * a2
            let c12 = ax0.y * ax0.z * a0 + ax1.y * ax1.z * a1 + ax2.y * ax2.z * a2
            let c22 = ax0.z * ax0.z * a0 + ax1.z * ax1.z * a1 + ax2.z * ax2.z * a2
            addEllipsoid(part, pos, c00, c01, c02, c11, c12, c22, nil)
        }

        // 躯干与脖颈
        let torsoScale = CatMath.clamp(pow(28.0 / max(spineLen, 8.0), 0.25), 0.93, 1.13)
        let pelR = CatMath.lerp(bodyR.pelvis.0, bodyR.pelvis.1, upAmount) * torsoScale
        let midR = CatMath.lerp(bodyR.mid.0, bodyR.mid.1, upAmount) * torsoScale
        let chR  = CatMath.lerp(bodyR.chest.0, bodyR.chest.1, upAmount) * torsoScale
        let nkR  = CatMath.lerp(bodyR.neck.0, bodyR.neck.1, upAmount)
        let mSeg = highDetail ? 10 : 6
        let dSeg = highDetail ? 8 : 4
        var startIdx = rawEllipsoids.count
        for i in 0...mSeg {
            let t = Float(i) / Float(mSeg)
            let rad = (1 - t) * (1 - t) * pelR + 2 * t * (1 - t) * midR + t * t * chR
            addSphere(Self.partBody, CatMath.bez2(pelvisW, midW, chestW, t), rad, groundY)
        }
        let chestIdx = startIdx + mSeg
        for i in 1...dSeg {
            let t = Float(i) / Float(dSeg)
            addSphere(Self.partBody, CatMath.bez2(chestW, neckCtlW, headPos, t), CatMath.lerp(chR, nkR, sqrt(t)), groundY)
        }
        rawRanges.append(RawPartRange(part: Self.partBody, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 0))

        // 四肢
        let allLegs = [legFL, legFR, legBL, legBR]
        var legEndIndices: [Int] = []
        for (idx, leg) in allLegs.enumerated() {
            let part = Self.partLegBase + idx
            let rootW = CatMath.lerpV(leg.hip, leg.front ? chestW : pelvisW, 0.22)
            startIdx = rawEllipsoids.count
            let ctlW = leg.knee * 1.7 - (leg.hip + leg.paw) * 0.35
            let r0 = leg.front ? bodyR.front.0 : CatMath.lerp(bodyR.backTop.0, bodyR.backTop.1, upAmount)
            let r1 = leg.front ? bodyR.front.1 : CatMath.lerp(bodyR.backMid.0, bodyR.backMid.1, upAmount)
            let r2 = bodyR.paw
            let nLeg = highDetail ? 8 : 5
            for i in 0...nLeg {
                let t = Float(i) / Float(nLeg)
                let rad = (1 - t) * (1 - t) * r0 + 2 * t * (1 - t) * r1 + t * t * r2
                addSphere(part, CatMath.bez2(rootW, ctlW, leg.paw, t), rad, groundY)
            }
            // 脚掌三轴椭球
            let cDir = rf.vec(leg.dir)
            let dA = CatMath.nrm(simd_cross(V3(0, 1, 0), leg.dir), fallback: V3(1, 0, 0))
            let sDir = rf.vec(dA)
            let k2 = bodyR.foot.x * bodyR.foot.x
            let sA = bodyR.foot.y * bodyR.foot.y - k2
            let kA = bodyR.foot.z * bodyR.foot.z - k2
            addEllipsoid(
                part, leg.foot,
                p00 * k2 + cDir.x * cDir.x * sA + sDir.x * sDir.x * kA,
                p01 * k2 + cDir.x * cDir.y * sA + sDir.x * sDir.y * kA,
                p02 * k2 + cDir.x * cDir.z * sA + sDir.x * sDir.z * kA,
                p11 * k2 + cDir.y * cDir.y * sA + sDir.y * sDir.y * kA,
                p12 * k2 + cDir.y * cDir.z * sA + sDir.y * sDir.z * kA,
                p22 * k2 + cDir.z * cDir.z * sA + sDir.z * sDir.z * kA,
                groundY
            )
            legEndIndices.append(rawEllipsoids.count - 1)
            rawRanges.append(RawPartRange(part: part, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 1))
        }

        // 尾巴（12 节）
        startIdx = rawEllipsoids.count
        for i in 0...tailN {
            addSphere(Self.partTail, tailPoints[i], tailRadius(Float(i)), nil)
            if highDetail && i < tailN {
                let p0 = tailPoints[max(0, i - 1)]
                let p1 = tailPoints[i]
                let p2 = tailPoints[i + 1]
                let p3 = tailPoints[min(tailN, i + 2)]
                let mid = ((p1 + p2) * 9.0 - p0 - p3) / 16.0
                addSphere(Self.partTail, mid, tailRadius(Float(i) + 0.5), nil)
            }
        }
        rawRanges.append(RawPartRange(part: Self.partTail, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 1))

        // 颅骨
        startIdx = rawEllipsoids.count
        addOriented(Self.partSkull, headPos, headAxisX, headAxisY, headAxisZ, skull.x, skull.y, skull.z)
        rawRanges.append(RawPartRange(part: Self.partSkull, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 2))

        // 双耳（对应 app.js `ZA` + 弯曲叶形截面）
        func earSection(_ sideSign: Float, _ ear: CatPose.EarState, _ yParam: Float) -> EarSection {
            func curve(_ o: Float, _ q: Float, _ pw: Float) -> Float {
                q * pow(1.0 - pow(1.0 - min(o / 34.0, 1.0), pw), 0.86)
            }
            let oEdge = 1.0 + curve(yParam, 10.4, 1.9)
            let iEdge = 1.0 + curve(yParam, 12.5, 1.6)
            let th    = 1.0 + curve(yParam, 9.5, 1.5)
            let bend  = CatMath.smoothstep(-34.0, -10.0, -yParam)
            let gX = Self.earTipX + (oEdge - iEdge) * 0.5
            let gY = Self.earTipY - yParam
            let gZ = Self.earTipZ + 0.06 * yParam
            let eX: Float = 15, eY: Float = 13, eZ: Float = -2
            let hA = -ear.pitch * bend
            let hB = -ear.splay * bend
            var tX = gX - eX
            var tY = gY - eY
            var tZ = gZ - eZ
            let wY = tY * cos(hA) - tZ * sin(hA)
            tZ = tY * sin(hA) + tZ * cos(hA)
            tY = wY
            let wX = tX * cos(hB) - tY * sin(hB)
            tY = tX * sin(hB) + tY * cos(hB)
            tX = wX
            return EarSection(x: sideSign * (eX + tX), y: eY + tY, z: eZ + tZ, hw: (oEdge + iEdge) * 0.5, th: th, a: hA, b: sideSign * hB)
        }

        var earTips = V4(0, 0, 0, 0)
        for (ePart, sideSign, earState) in [(Self.partEarL, Float(1.0), pose.earL), (Self.partEarR, Float(-1.0), pose.earR)] {
            startIdx = rawEllipsoids.count
            let nEar = highDetail ? 12 : 7
            for i in 0..<nEar {
                let gA = Float(i) / Float(nEar - 1)
                let tA = Self.earHeight * (0.4 * gA + 0.6 * gA * gA)
                let sec = earSection(sideSign, earState, tA)
                let ca = cos(sec.a), sa = sin(sec.a)
                let cb = cos(sec.b), sb = sin(sec.b)
                func rotE(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
                    let qv = ly * ca - lz * sa
                    let hv = ly * sa + lz * ca
                    let yq = lx * cb - qv * sb
                    let cA = lx * sb + qv * cb
                    return headAxisX * yq + headAxisY * cA + headAxisZ * hv
                }
                addOriented(ePart, headPt(sec.x, sec.y, sec.z), rotE(1, 0, 0), rotE(0, 1, 0), rotE(0, 0, 1), sec.hw, 1.0 + 0.03 * tA, sec.th)
            }
            rawRanges.append(RawPartRange(part: ePart, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 3))
            // 内嵌颅骨锚点（确保耳根无缝贴合）
            let bridgeIdx = rawEllipsoids.count
            addOriented(Self.partSkull, headPos, headAxisX, headAxisY, headAxisZ, skull.x * 0.995, skull.y * 0.995, skull.z * 0.995)
            rawRanges.append(RawPartRange(part: ePart, a: bridgeIdx, b: bridgeIdx, rimKind: 0))

            let tipS = earSection(sideSign, earState, 0)
            let tipP = CatMath.project22(headPt(tipS.x, tipS.y, tipS.z))
            if sideSign > 0 { earTips.x = tipP.x; earTips.y = tipP.y }
            else { earTips.z = tipP.x; earTips.w = tipP.y }
        }

        // 7. 填入 GPU Ellipsoid 数组并计算整帧紧致 SDF 网格包围盒
        var minX: Float = 1e9, minY: Float = 1e9, maxX: Float = -1e9, maxY: Float = -1e9
        for e in rawEllipsoids {
            let rx = sqrt(max(0.0, e.bq))
            let ry = sqrt(max(0.0, e.xq))
            minX = min(minX, e.cx - rx)
            maxX = max(maxX, e.cx + rx)
            minY = min(minY, e.cy - ry)
            maxY = max(maxY, e.cy + ry)

            let sDet = e.sh00 * e.sh11 - e.sh01 * e.sh01
            let sInv00 = sDet > 1e-5 ? e.sh11 / sDet : 0
            let sInv01 = sDet > 1e-5 ? -e.sh01 / sDet : 0
            out.ellipsoids.append(EllipsoidGPU(
                centerDepthY: V4(e.cx, e.cy, e.cz, e.worldY),
                cov: V4(e.bq, e.sq, e.xq, e.radiusEst),
                invCov: V4(e.lV, e.rV, e.eV, e.dz2),
                depthGrad: V4(e.mV, e.mY, Float(e.part), e.maxBoundSq),
                shadowPosCov: V4(e.shX, e.shZ, e.sh00, e.sh01),
                shadowExtra: V4(e.sh11, e.shMinR, sInv00, sInv01)
            ))
        }

        // 构建 Segment 列表（含精确包围盒与趴卧腿间桥接）
        let pad: Float = 9.0
        func pushSegment(_ a: Int, _ b: Int, _ part: Int, _ rimKind: Int, _ blendK: Float, _ insetG: Float) {
            let ea = rawEllipsoids[a], eb = rawEllipsoids[b]
            let rax = sqrt(max(0.0, ea.bq)), ray = sqrt(max(0.0, ea.xq))
            let rbx = sqrt(max(0.0, eb.bq)), rby = sqrt(max(0.0, eb.xq))
            let bminX = min(ea.cx - rax, eb.cx - rbx) - pad
            let bmaxX = max(ea.cx + rax, eb.cx + rbx) + pad
            let bminY = min(ea.cy - ray, eb.cy - rby) - pad
            let bmaxY = max(ea.cy + ray, eb.cy + rby) + pad
            out.segments.append(SegmentGPU(
                meta: SIMD4<Int32>(Int32(a), Int32(b), Int32(part), Int32(rimKind)),
                params: V4(blendK, insetG, 0, 0),
                bounds: V4(bminX, bminY, bmaxX, bmaxY)
            ))
        }

        for rg in rawRanges {
            let last = max(rg.b, rg.a + 1)
            let isLegRim = (rg.rimKind == 1 && rg.part != Self.partTail)
            if rg.a == rg.b {
                pushSegment(rg.a, rg.b, rg.part, rg.rimKind, 0, 0)
            } else {
                for u in rg.a..<last {
                    let bIdx = min(u + 1, rg.b)
                    pushSegment(u, bIdx, rg.part, rg.rimKind, (isLegRim && u == last - 1) ? 2.5 : 0.0, 0.0)
                }
            }
        }

        // 趴卧态腿间融合桥接（对应 app.js `Aq()`）
        let lieBlend = (1.0 - CatMath.smoothstep(17.0, 24.0, pelvisW.y - groundY)) * (1.0 - CatMath.smoothstep(0.2, 0.6, abs(pose.root.roll)))
        if lieBlend > 0.02 && legEndIndices.count == 4 {
            let ups = legEndIndices.map { max(0.0, rawEllipsoids[$0].worldY - groundY - 5.0) }
            for i in 0..<4 {
                for j in (i + 1)..<4 {
                    let inset = 14.0 * (1.0 - lieBlend) + 1.2 * max(ups[i], ups[j])
                    pushSegment(legEndIndices[i], legEndIndices[j], Self.partBody, 0, 0, inset)
                }
                if i < 2 && upAmount > 0.05 {
                    let inset = 14.0 * (1.0 - lieBlend * upAmount) + 1.2 * ups[i]
                    pushSegment(chestIdx, legEndIndices[i], Self.partBody, 0, 0, inset)
                }
            }
        }
        let legBlendA: Float = 0.5 + 4.5 * (1.0 - lieBlend)

        // 8. 统一 SDF 网格映射：实时模式锚定固定中心与离散步长档位，彻底消除轮廓亚像素沸腾抖动
        let gridMinX: Float
        let gridMinY: Float
        let cellSize: Float
        if !highDetail {
            let maxExtent = max(
                abs(minX), abs(maxX),
                abs(minY + 34.0), abs(maxY + 34.0)
            )
            let need = maxExtent + 10.0
            if need > 74.0 {
                lastLiveSpan = 196.0
            } else if need < 64.0 {
                lastLiveSpan = 152.0
            }
            let span = lastLiveSpan
            cellSize = span / Float(gridRes)
            gridMinX = -span * 0.5
            gridMinY = -34.0 - span * 0.5
        } else {
            let margin: Float = 10.0
            let span = max(maxX - minX, maxY - minY) + margin * 2.0
            cellSize = max(0.45, span / Float(gridRes))
            let midX = (minX + maxX) * 0.5
            let midY = (minY + maxY) * 0.5
            gridMinX = midX - cellSize * Float(gridRes) * 0.5
            gridMinY = midY - cellSize * Float(gridRes) * 0.5
        }

        // 9. 生成橘猫条纹顶点（裁剪在猫本体 SDF 内）
        if let stripeCol = coat.stripe {
            buildStripes(
                color: stripeCol,
                pelvisW: pelvisW, midW: midW, chestW: chestW,
                upAmount: upAmount, spineLen: spineLen, backDir: backDir,
                legs: allLegs, rf: rf, tailPts: tailPoints, tailRadius: tailRadius,
                headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
                skull: skull, spinnerAlpha: pose.spinner.alpha, highDetail: highDetail,
                out: &out.stripeVertices
            )
        }

        // 10. 生成眼睛、瞳孔、口腔与加载圈矢量顶点（不裁剪于内描边，置于条纹之上）
        buildFaceAndSpinner(
            pose: pose, coat: coat, dim: dim, headScale: hs,
            headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
            skull: skull, renderScale: renderScale, highDetail: highDetail,
            out: &out.faceVertices
        )

        // 11. 生成全部前后层特效顶点（3D 星星、呼噜、拍击、点击环、Z z、爱心、MEOW! 气泡）
        let viewBounds = V4(
            viewScale.z - viewScale.x,
            viewScale.w - viewScale.y,
            viewScale.z + viewScale.x,
            viewScale.w + viewScale.y
        )
        let anchors = FXAnchors(
            rootY: pose.root.y,
            headPos: headPos,
            headAxisZ: headAxisZ,
            chestPos: chestW,
            pelvisPos: pelvisW,
            footFL: legFL.foot,
            footFR: legFR.foot,
            forwardDir: rf.dir(V3(0, 0, 1))
        )
        VectorFXBuilder.build(
            pose: pose,
            anchors: anchors,
            headScale: hs,
            viewBounds: viewBounds,
            hitRings: hitRings,
            backOut: &out.backFXVertices,
            frontOut: &out.frontFXVertices
        )

        // 12. 填写 Uniforms
        out.uniforms = SDFUniforms(
            gridBounds: V4(gridMinX, gridMinY, cellSize, 1.0 / cellSize),
            counts: SIMD4<Int32>(Int32(out.ellipsoids.count), Int32(out.segments.count), Int32(gridRes), Int32(gridRes)),
            blendParams: V4(legBlendA, species.earMelt, dim.outline, CatMath.clamp(pose.shadow.alpha, 0, 1) * GlobalPalette.shadowMaxAlpha),
            earTips: earTips,
            shadowOrigin: V4(pose.root.x, pose.root.z, pose.shadow.scale, se),
            colorsFur: coat.fur,
            colorsRim: coat.rim,
            colorsSticker: GlobalPalette.sticker,
            viewScale: viewScale,
            drawFlags: V4(renderScale, max(0.85, 1.0 / max(renderScale, 0.5)), 1.0, 0.0)
        )
    }

    // MARK: - 3D 深度查询（对应 app.js `hq`）

    private func depthAt(_ x: Float, _ y: Float, skipMask: Int) -> Float {
        var best: Float = -1e9
        for e in rawEllipsoids {
            if (skipMask >> e.part) & 1 != 0 { continue }
            let dx = x - e.cx
            let dy = y - e.cy
            if dx * dx + dy * dy > e.maxBoundSq { continue }
            let a = 1.0 - (dx * dx * e.lV + 2.0 * dx * dy * e.rV + dy * dy * e.eV)
            if a <= 0 { continue }
            let d = e.cz + e.mV * dx + e.mY * dy + sqrt(a * e.dz2)
            if d > best { best = d }
        }
        return best
    }

    // MARK: - 橘猫条纹丝带（对应 app.js `nV` + `Lq`）

    private func buildStripes(
        color: V4,
        pelvisW: V3, midW: V3, chestW: V3,
        upAmount: Float, spineLen: Float, backDir: V3,
        legs: [SolvedLeg], rf: RootFrame, tailPts: [V3], tailRadius: (Float) -> Float,
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        skull: V3, spinnerAlpha: Float, highDetail: Bool,
        out: inout [VectorVertex]
    ) {
        let se = CatMath.sinElev, ce = CatMath.cosElev
        let samples = highDetail ? 26 : 10
        let limbSteps = highDetail ? 10 : 7
        let headSteps = highDetail ? 12 : 8

        func emitBand(_ eval: (Float) -> (p: V3, n: V3, t: V3), halfW: Float, steps: Int, depthBias: Float, taper: Bool) {
            struct Sample { var k: Float; var p: V3; var t: V3; var qx: Float; var qy: Float; var depth: Float; var no: Int }
            func sampleAt(_ k: Float) -> Sample {
                let s = eval(k)
                let pr = CatMath.project22(s.p)
                let back = s.n.y * se + s.n.z * ce < -0.12
                let no: Int
                if back { no = 1 }
                else if depthAt(pr.x, pr.y, skipMask: 0) > pr.depth + depthBias { no = 2 }
                else { no = 0 }
                return Sample(k: k, p: s.p, t: s.t, qx: pr.x, qy: pr.y, depth: pr.depth, no: no)
            }
            func refineEdge(_ vis: Sample, _ hid: Sample) -> (Sample, Bool) {
                var r = vis, i = hid
                for _ in 0..<4 {
                    let m = sampleAt((r.k + i.k) * 0.5)
                    if m.no != 0 { i = m } else { r = m }
                }
                return (r, i.no == 2)
            }
            var run: [Sample] = []
            var cutStart = false
            func flush(_ cutEnd: Bool) {
                defer { run.removeAll(keepingCapacity: true) }
                guard run.count >= 2 else { return }
                var arcLen: [Float] = [0]
                arcLen.reserveCapacity(run.count)
                for i in 1..<run.count {
                    arcLen.append(arcLen[i - 1] + hypot(run[i].qx - run[i - 1].qx, run[i].qy - run[i - 1].qy))
                }
                let totalLen = arcLen[run.count - 1]
                let visW = CatMath.smoothstep(halfW * 1.4, halfW * 4.0, totalLen)
                guard visW > 0.05 else { return }
                let bLen = halfW * 4.0
                scratchLeft.removeAll(keepingCapacity: true)
                scratchRight.removeAll(keepingCapacity: true)
                for i in 0..<run.count {
                    let sp = run[i]
                    var w = halfW * visW * (taper ? pow(max(0.0, 1.0 - sp.k * sp.k), 0.6) : 1.0)
                    if taper && cutStart { w *= sqrt(min(1.0, arcLen[i] / bLen)) }
                    if taper && cutEnd { w *= sqrt(min(1.0, (totalLen - arcLen[i]) / bLen)) }
                    let pL = CatMath.project22(sp.p + sp.t * w)
                    let pR = CatMath.project22(sp.p - sp.t * w)
                    scratchLeft.append(V2(pL.x, pL.y))
                    scratchRight.append(V2(pR.x, pR.y))
                }
                for i in 0..<(run.count - 1) {
                    emitQuad(scratchLeft[i], scratchLeft[i + 1], scratchRight[i + 1], scratchRight[i], color: color, clipToBody: 1.0, out: &out)
                }
            }

            var prev: Sample? = nil
            for i in 0...steps {
                let s = sampleAt(Float(i) / Float(steps) * 2.0 - 1.0)
                if s.no != 0 {
                    if let p = prev, p.no == 0 {
                        let (edge, cut) = refineEdge(p, s)
                        if edge.k != p.k { run.append(edge) }
                        flush(cut)
                    }
                } else {
                    if let p = prev, p.no != 0 {
                        let (edge, cut) = refineEdge(s, p)
                        cutStart = cut
                        if edge.k != s.k { run.append(edge) }
                    } else if prev == nil {
                        cutStart = false
                    }
                    run.append(s)
                }
                prev = s
            }
            flush(false)
        }

        func ring(_ center: V3, _ tang: V3, _ upRef: V3, _ rad: Float, _ arc: Float) -> (Float) -> (p: V3, n: V3, t: V3) {
            let v = CatMath.nrm(upRef + tang * (-simd_dot(upRef, tang)), fallback: V3(0, 1, 0))
            let b = simd_cross(tang, v)
            return { u in
                let a = u * arc
                let n = v * cos(a) + b * sin(a)
                return (center + n * rad, n, tang)
            }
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
        let torsoStripes: [(Float, Float, Float)] = [
            (-0.02, 1.5, 1.9), (0.24, 1.95, 2.1), (0.49, 1.5, 2.1), (0.74, 1.95, 2.1), (0.98, 1.45, 1.9)
        ]
        for (m, arc, w) in torsoStripes {
            let center = CatMath.bez2(pelvisW, midW, chestW, m)
            let rad = (1 - m) * (1 - m) * hR + 2 * m * (1 - m) * mR + m * m * chR
            let tang = bezTang(pelvisW, midW, chestW, CatMath.clamp(m, 0, 1))
            emitBand(ring(center, tang, backDir, rad, arc), halfW: w, steps: samples, depthBias: 4.0, taper: true)
        }

        // 四肢各 2 道
        for leg in legs {
            let rootW = CatMath.lerpV(leg.hip, leg.front ? chestW : pelvisW, 0.22)
            let outDir = rf.dir(V3(leg.side, 0, 0.35))
            let ctlW = leg.knee * 1.7 - (leg.hip + leg.paw) * 0.35
            let v0 = leg.front ? bodyR.front.0 : CatMath.lerp(bodyR.backTop.0, bodyR.backTop.1, upAmount)
            let v1 = leg.front ? bodyR.front.1 : CatMath.lerp(bodyR.backMid.0, bodyR.backMid.1, upAmount)
            for u in [Float(0.56), 0.86] {
                let rad = (1 - u) * (1 - u) * v0 + 2 * u * (1 - u) * v1 + u * u * bodyR.paw
                emitBand(ring(CatMath.bez2(rootW, ctlW, leg.paw, u), bezTang(rootW, ctlW, leg.paw, u), outDir, rad, 1.35), halfW: 1.35, steps: limbSteps, depthBias: 2.5, taper: true)
            }
        }

        // 尾巴 4 道 + 尾尖斑
        let tailN = tailPts.count - 1
        let tailUp = V3(0, se, ce)
        for m in [Float(2.5), 4.7, 6.9, 9.1] where Int(m) < tailN {
            let idx = Int(floor(m))
            let p = CatMath.lerpV(tailPts[idx], tailPts[idx + 1], m - Float(idx))
            let tang = CatMath.nrm(tailPts[idx + 1] - tailPts[idx], fallback: V3(0, 1, 0))
            emitBand(ring(p, tang, tailUp, tailRadius(m), 1.75), halfW: 1.25, steps: limbSteps, depthBias: 2.0, taper: false)
        }
        let tipP = CatMath.project22(tailPts[tailN])
        if depthAt(tipP.x, tipP.y, skipMask: 1 << Self.partTail) < tipP.depth + 1.0 {
            for u in [Float(10.9), 11.4, 12.0] {
                let idx = min(tailN - 1, Int(floor(u)))
                let fp = CatMath.project22(CatMath.lerpV(tailPts[idx], tailPts[idx + 1], u - Float(idx)))
                emitDisc(center: V2(fp.x, fp.y), radius: tailRadius(u) + 0.9, segments: 12, color: color, clipToBody: 1.0, out: &out)
            }
        }

        // 头面条纹
        let hx = CatMath.nrm(headAxisX), hy = CatMath.nrm(headAxisY), hz = CatMath.nrm(headAxisZ)
        func headSurf(_ az: Float, _ el: Float) -> (p: V3, n: V3) {
            let u = skull.x * sin(az) * cos(el)
            let k = skull.y * cos(az) * sin(el)
            let f = skull.z * cos(az) * cos(el)
            let v = u / (skull.x * skull.x)
            let b = k / (skull.y * skull.y)
            let a = f / (skull.z * skull.z)
            let p = headPos + headAxisX * u + headAxisY * k + headAxisZ * f
            let n = CatMath.nrm(hx * v + hy * b + hz * a)
            return (p, n)
        }
        func headStripe(_ az0: Float, _ el0: Float, _ az1: Float, _ el1: Float, _ w: Float, _ st: Int) {
            emitBand({ k in
                let t = (k + 1.0) * 0.5
                let a0 = headSurf(CatMath.lerp(az0, az1, t), CatMath.lerp(el0, el1, t))
                let a1 = headSurf(CatMath.lerp(az0, az1, t + 0.03), CatMath.lerp(el0, el1, t + 0.03))
                return (a0.p, a0.n, CatMath.nrm(simd_cross(a1.p - a0.p, a0.n)))
            }, halfW: w, steps: st, depthBias: 1.2, taper: true)
        }
        let subHeadSteps = highDetail ? 8 : 6
        let mainHeadSteps = highDetail ? 10 : 7
        for sgn in [Float(1.0), -1.0] {
            headStripe(sgn * 0.98, 0.02, sgn * 1.5, -0.25, 1.25, subHeadSteps)
            headStripe(sgn * 0.94, -0.42, sgn * 1.42, -0.95, 1.2, subHeadSteps)
            headStripe(sgn * 0.36, 1.85, sgn * 0.42, 2.75, 1.5, mainHeadSteps)
        }
        headStripe(0, 1.75, 0, 2.95, 1.7, headSteps)
        if (1.0 - CatMath.clamp(spinnerAlpha, 0, 1)) > 0.01 {
            headStripe(0, 0.62, 0, 1.6, 1.7, headSteps)
            for sgn in [Float(1.0), -1.0] {
                headStripe(sgn * 0.27, 0.68, sgn * 0.3, 1.5, 1.5, headSteps)
            }
        }
    }

    // MARK: - 颅骨投影五官与加载圈（对应 app.js `SV` + `mV`）

    private func buildFaceAndSpinner(
        pose: CatPose, coat: CoatStyle, dim: CatDimensions, headScale: Float,
        headPos: V3, headAxisX: V3, headAxisY: V3, headAxisZ: V3,
        skull: V3, renderScale: Float, highDetail: Bool,
        out: inout [VectorVertex]
    ) {
        let se = CatMath.sinElev, ce = CatMath.cosElev
        let minStrokeW = 0.95 / max(renderScale, 0.4)

        struct DecalPt { var u: Float; var v: Float; var f: Float; var ok: Bool }
        func makeDecal(_ az: Float, _ el: Float, _ bias: Float = 0.3) -> (Float, Float) -> DecalPt {
            let sa = sin(az) * cos(el), sb = sin(el), sc = cos(az) * cos(el)
            let invLen = 1.0 / sqrt(pow(sa / skull.x, 2) + pow(sb / skull.y, 2) + pow(sc / skull.z, 2))
            let hx = sa * invLen, hy = sb * invLen, hz = sc * invLen
            let rN = CatMath.nrm(V3(hx / (skull.x * skull.x), hy / (skull.y * skull.y), hz / (skull.z * skull.z)))
            let iA = CatMath.nrm(V3(rN.z, 0, -rN.x), fallback: V3(1, 0, 0))
            let wV = simd_cross(rN, iA)
            return { b, qA in
                var px = hx + iA.x * b + wV.x * qA
                var py = hy + iA.y * b + wV.y * qA
                var pz = hz + iA.z * b + wV.z * qA
                let s = 1.0 / sqrt(pow(px / skull.x, 2) + pow(py / skull.y, 2) + pow(pz / skull.z, 2))
                px *= s; py *= s; pz *= s
                let u = px / (skull.x * skull.x), m = py / (skull.y * skull.y), d = pz / (skull.z * skull.z)
                let ul = simd_length(V3(u, m, d))
                let ky = headAxisX.y * u + headAxisY.y * m + headAxisZ.y * d
                let kz = headAxisX.z * u + headAxisY.z * m + headAxisZ.z * d
                let wp = headPos + headAxisX * px + headAxisY * py + headAxisZ * pz
                let front = (ky * se + kz * ce) / max(ul, 1e-6) / headScale
                let pr = CatMath.project22(wp)
                let ok = front > 0.06 && self.depthAt(pr.x, pr.y, skipMask: 1 << Self.partSkull) < pr.depth + bias
                return DecalPt(u: pr.x, v: pr.y, f: front, ok: ok)
            }
        }

        func strokeDecal(_ pts: [DecalPt], closed: Bool, width: Float, color: V4) {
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

        // 眼睛
        let eyes = pose.eyes
        let open = CatMath.clamp(eyes.open, 0, 1.25)
        let happy = CatMath.clamp(eyes.happy, 0, 1)
        let dizzy = CatMath.clamp(eyes.dizzy, 0, 1)
        for sgn in [Float(1.0), -1.0] {
            let dec = makeDecal(sgn * dim.eyeAz + CatMath.clamp(eyes.lookX, -1, 1) * 0.09, dim.eyeEl + CatMath.clamp(eyes.lookY, -1, 1) * 0.09)
            let visAlpha = CatMath.smoothstep(0.08, 0.26, dec(0, 0).f)
            guard visAlpha > 0.01 else { continue }
            let closedK = max(happy, 1.0 - CatMath.smoothstep(0.3, 0.55, open))
            let strokeBase = (dizzy > 0.5 || closedK > 0.5) ? coat.lid : coat.eye
            let strokeCol = V4(strokeBase.x, strokeBase.y, strokeBase.z, strokeBase.w * visAlpha)

            if dizzy > 0.5 {
                let kSteps = highDetail ? 44 : 30
                var dPts: [DecalPt] = []
                dPts.reserveCapacity(kSteps + 1)
                let rad = dim.eyeR + 0.5
                for i in 0...kSteps {
                    let u = Float(i) / Float(kSteps)
                    let ang = u * CatMath.tau * 2.15 + eyes.phase * sgn
                    let rr = rad * (0.06 + 0.94 * u)
                    dPts.append(dec(cos(ang) * rr * sgn, sin(ang) * rr))
                }
                strokeDecal(dPts, closed: false, width: dim.eyeW * 0.92, color: strokeCol)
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

            var ePts: [DecalPt] = []
            ePts.reserveCapacity(nPts)
            for i in 0..<nPts {
                let ang = Float(i) / Float(nPts) * CatMath.tau
                let sn = sin(ang)
                let vy = yOff + eRad * ((sn > 0 ? uTop * sn : -mBot * sn) - (sn > 0 ? slant * cos(ang) * sn : 0))
                ePts.append(dec(cos(ang) * eRad * xStretch, vy))
            }

            if let pupilBase = coat.pupil, closedK <= 0.5 {
                let pCol = V4(pupilBase.x, pupilBase.y, pupilBase.z, pupilBase.w * visAlpha)
                scratchPoly.removeAll(keepingCapacity: true)
                for p in ePts where p.ok { scratchPoly.append(V2(p.u, p.v)) }
                if scratchPoly.count > 5 {
                    emitConvexFan(scratchPoly, color: pCol, out: &out)
                }
            }
            strokeDecal(ePts, closed: true, width: dim.eyeW * CatMath.lerp(1.0, 1.12, happy), color: strokeCol)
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
                    for sgn in [Float(1.0), -1.0] {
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
                func mp(_ ba: Float, _ ua: Float) -> DecalPt { dec(-(sn * ba) - cs * ua, cs * ba - sn * ua) }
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

    private func emitTri(_ a: V2, _ b: V2, _ c: V2, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        let flags = V4(clipToBody, 0, 0, 0)
        out.append(VectorVertex(pos: a, uv: .zero, color: color, flags: flags))
        out.append(VectorVertex(pos: b, uv: .zero, color: color, flags: flags))
        out.append(VectorVertex(pos: c, uv: .zero, color: color, flags: flags))
    }

    private func emitQuad(_ a: V2, _ b: V2, _ c: V2, _ d: V2, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        emitTri(a, b, c, color: color, clipToBody: clipToBody, out: &out)
        emitTri(a, c, d, color: color, clipToBody: clipToBody, out: &out)
    }

    private func emitConvexFan(_ pts: [V2], color: V4, clipToBody: Float = 0.0, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        let p0 = pts[0]
        for i in 1..<(pts.count - 1) {
            emitTri(p0, pts[i], pts[i + 1], color: color, clipToBody: clipToBody, out: &out)
        }
    }

    private func emitDisc(center: V2, radius: Float, segments: Int, color: V4, clipToBody: Float, out: inout [VectorVertex]) {
        for i in 0..<segments {
            let a0 = Float(i) / Float(segments) * CatMath.tau
            let a1 = Float(i + 1) / Float(segments) * CatMath.tau
            let p1 = center + V2(cos(a0), sin(a0)) * radius
            let p2 = center + V2(cos(a1), sin(a1)) * radius
            emitTri(center, p1, p2, color: color, clipToBody: clipToBody, out: &out)
        }
    }

    private func emitPolyline(_ pts: [V2], closed: Bool, width: Float, color: V4, out: inout [VectorVertex]) {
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
