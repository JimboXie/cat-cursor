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
        drawFlags: V4(1.16, 1.0, 1.0, 0),
        totalBounds: V4(-100, -100, 100, 100),
        shadowBounds: V4(-100, -100, 100, 100)
    )

    init() {
        ellipsoids.reserveCapacity(240)
        segments.reserveCapacity(260)
        backFXVertices.reserveCapacity(256)
        stripeVertices.reserveCapacity(1024)
        faceVertices.reserveCapacity(1024)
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

    /// 收缩超出基线的历史峰值顶点缓冲，避免常驻内存只涨不缩
    func shrinkToBaseline() {
        if ellipsoids.capacity > 400 { ellipsoids.removeAll(keepingCapacity: false); ellipsoids.reserveCapacity(240) }
        if segments.capacity > 400 { segments.removeAll(keepingCapacity: false); segments.reserveCapacity(260) }
        if backFXVertices.capacity > 512 { backFXVertices.removeAll(keepingCapacity: false); backFXVertices.reserveCapacity(256) }
        if stripeVertices.capacity > 8192 { stripeVertices.removeAll(keepingCapacity: false); stripeVertices.reserveCapacity(2040) }
        if faceVertices.capacity > 2048 { faceVertices.removeAll(keepingCapacity: false); faceVertices.reserveCapacity(1024) }
        if frontFXVertices.capacity > 1024 { frontFXVertices.removeAll(keepingCapacity: false); frontFXVertices.reserveCapacity(512) }
    }
}

/// 3D 骨骼解算、椭球采样、条纹与面部矢量生成器
final class SkeletonSolver {
    static let maxEllipsoids = 240
    static let partBody: Int = 0
    static let partLegBase: Int = 1 // 1..4 = FL, FR, BL, BR
    static let partTail: Int = 5
    static let partSkull: Int = 6
    static let partEarL: Int = 7
    static let partEarR: Int = 8

    // 阴影斜向偏移常量
    private static let shadowShearX: Float = 0.34
    private static let shadowShearZ: Float = 0.13
    private static let shadowFalloffH: Float = 34.0

    // 猫耳基准曲线参数
    private static let earTipX: Float = 15.5
    private static let earTipY: Float = 41.0
    private static let earTipZ: Float = -2.5
    private static let earHeight: Float = 25.0

    // 内部临时缓冲（复用避免每帧分配，跨文件 extension 共享）
    struct RawEllipsoid {
        var part: Int
        var worldY: Float
        var cx: Float
        var cy: Float
        var cz: Float      // depth
        var m00: Float
        var m01: Float
        var m11: Float
        var inv00: Float
        var inv01: Float
        var inv11: Float
        var gradX: Float
        var gradY: Float
        var dz2: Float
        var maxBoundSq: Float
        var shX: Float
        var shZ: Float
        var sh00: Float
        var sh01: Float
        var sh11: Float
        var rx: Float
        var ry: Float
        var hasShadow: Bool
    }

    struct RawPartRange {
        var part: Int
        var a: Int
        var b: Int
        var rimKind: Int
    }

    struct RootFrame {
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

    struct SolvedLeg {
        var hip: V3
        var knee: V3
        var paw: V3
        var foot: V3
        var dir: V3
        var side: Float
        var front: Bool
    }

    struct StripeSample {
        var k: Float
        var p: V3
        var t: V3
        var qx: Float
        var qy: Float
        var depth: Float
        var no: Int
    }

    struct FaceDecalPt {
        var u: Float
        var v: Float
        var f: Float
        var ok: Bool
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

    var rawEllipsoids: [RawEllipsoid] = []
    private var rawRanges: [RawPartRange] = []
    private var tailPoints: [V3] = []
    var scratchLeft: [V2] = []
    var scratchRight: [V2] = []
    var scratchPoly: [V2] = []
    var scratchBandRun: [StripeSample] = []
    var scratchBandArcLen: [Float] = []
    var scratchFaceDecals: [FaceDecalPt] = []
    var fxScratch = VectorFXScratch()
    let speciesScratch = SpeciesScratch()
    private var scratchLegEndIndices: [Int] = []
    private var scratchLegs: [SolvedLeg] = []
    private var allEllipsoidMinX: Float = 0
    private var allEllipsoidMaxX: Float = 0
    private var allEllipsoidMinY: Float = 0
    private var allEllipsoidMaxY: Float = 0
    // 9 部位 AABB 与索引桶（复用避免堆分配，覆盖分散的耳根桥接椭球）
    private var partMinX = [Float](repeating: 1e9, count: 9)
    private var partMaxX = [Float](repeating: -1e9, count: 9)
    private var partMinY = [Float](repeating: 1e9, count: 9)
    private var partMaxY = [Float](repeating: -1e9, count: 9)
    private var partIndices: [[Int]] = (0..<9).map { _ in
        var a: [Int] = []
        a.reserveCapacity(32)
        return a
    }
    // 预计算尾巴半径与猫耳叶形截面静态表（消除每帧 pow 调用）
    private static let tailRadiusTable: [Float] = {
        let dim = CatDimensions.cat
        let n = Float(dim.tailN)
        return (0...(dim.tailN * 2)).map { idx in
            let i = Float(idx) * 0.5
            return CatMath.lerp(dim.tailR0, dim.tailR1, pow(i / n, 0.9))
        }
    }()

    @inline(__always)
    private static func lookupTailRadius(_ i: Float) -> Float {
        let idx = CatMath.clamp(i * 2.0, 0.0, Float(tailRadiusTable.count - 1))
        let lo = Int(floor(idx))
        let hi = min(tailRadiusTable.count - 1, lo + 1)
        let f = idx - Float(lo)
        return CatMath.lerp(tailRadiusTable[lo], tailRadiusTable[hi], f)
    }

    private struct EarCurveSample {
        var tA: Float
        var gX: Float
        var gY: Float
        var gZ: Float
        var hw: Float
        var th: Float
        var bend: Float
    }

    private static func buildEarTable(count: Int) -> [EarCurveSample] {
        func curve(_ o: Float, _ q: Float, _ pw: Float) -> Float {
            q * pow(1.0 - pow(1.0 - min(o / 34.0, 1.0), pw), 0.86)
        }
        return (0..<count).map { i in
            let gA = count > 1 ? Float(i) / Float(count - 1) : 0
            let tA = earHeight * (0.4 * gA + 0.6 * gA * gA)
            let oEdge = 1.0 + curve(tA, 10.4, 1.9)
            let iEdge = 1.0 + curve(tA, 12.5, 1.6)
            let th = 1.0 + curve(tA, 9.5, 1.5)
            let bend = CatMath.smoothstep(-34.0, -10.0, -tA)
            return EarCurveSample(
                tA: tA,
                gX: earTipX + (oEdge - iEdge) * 0.5,
                gY: earTipY - tA,
                gZ: earTipZ + 0.06 * tA,
                hw: (oEdge + iEdge) * 0.5,
                th: th,
                bend: bend
            )
        }
    }

    private static let earTableLive = buildEarTable(count: 7)
    private static let earTableHigh = buildEarTable(count: 12)

    private var lastLiveSpan: Float = 152.0

    init() {
        rawEllipsoids.reserveCapacity(Self.maxEllipsoids)
        rawRanges.reserveCapacity(16)
        tailPoints.reserveCapacity(16)
        scratchLeft.reserveCapacity(64)
        scratchRight.reserveCapacity(64)
        scratchPoly.reserveCapacity(64)
        scratchBandRun.reserveCapacity(32)
        scratchBandArcLen.reserveCapacity(32)
        scratchFaceDecals.reserveCapacity(48)
        scratchLegEndIndices.reserveCapacity(4)
        scratchLegs.reserveCapacity(4)
    }

    /// 实时模式三档双边滞回档位（消除临界阈值乒乓抖动）
    static func nextLiveSpan(current: Float, need: Float) -> Float {
        switch current {
        case ...160:
            if need > 94.0 { return 236.0 }
            if need > 74.0 { return 196.0 }
            return 152.0
        case ...204:
            if need > 94.0 { return 236.0 }
            if need < 64.0 { return 152.0 }
            return 196.0
        default:
            if need < 64.0 { return 152.0 }
            if need < 82.0 { return 196.0 }
            return 236.0
        }
    }

    /// 完整解算一帧骨骼 + GPU SDF 图元 + 物种色块/条纹/眼睛/口腔/加载圈 + 全部前后层特效顶点
    func solve(
        pose rawPose: CatPose,
        coat: CoatStyle,
        renderScale: Float,
        highDetail: Bool = false,
        gridRes: Int = 160,
        viewScale: V4 = V4(110.0, 110.0, 0.0, -34.0),
        hitRings: [HitRingEffect] = [],
        playState: PlayRenderState? = nil,
        elementFXTheme: ElementFXTheme = .none,
        elementParticles: [ElementParticle] = [],
        out: SolvedCatFrame
    ) {
        out.reset()
        rawEllipsoids.removeAll(keepingCapacity: true)
        rawRanges.removeAll(keepingCapacity: true)
        tailPoints.removeAll(keepingCapacity: true)
        scratchLegEndIndices.removeAll(keepingCapacity: true)
        speciesScratch.resetFrame()

        let species = coat.spec
        let spId = species.id
        let pose: CatPose
        if spId.isCanine {
            pose = SpeciesCanine.adaptPose(rawPose, species: spId)
        } else if spId == .hamster {
            pose = SpeciesHamster.adaptPose(rawPose)
        } else if spId == .rabbit {
            pose = SpeciesRabbit.adaptPose(rawPose)
        } else {
            pose = rawPose
        }
        let dim = species.dimensions
        let bodyR = species.body
        let se = CatMath.sinElev
        let ce = CatMath.cosElev

        // 1. 根坐标系变换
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

        // 2. 头部坐标系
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

        // 3. 四肢双骨逆向运动学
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
                dir: footDir,
                side: sideSign,
                front: front
            )
        }

        let legFL = buildLeg(1, true, pose.legFL)
        let legFR = buildLeg(-1, true, pose.legFR)
        let legBL = buildLeg(1, false, pose.legBL)
        let legBR = buildLeg(-1, false, pose.legBR)

        // 4. 12 节软尾链（猫查静态半径表，其余物种按 dim 插值）
        let tailState = pose.tail
        let tailN = dim.tailN
        let segLen = dim.tailLen / Float(tailN)
        @inline(__always)
        func tailRadius(_ i: Float) -> Float {
            if spId == .cat { return Self.lookupTailRadius(i) }
            return CatMath.lerp(dim.tailR0, dim.tailR1, pow(max(0, i / Float(tailN)), 0.9))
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

        // 6. 离散采样为 3D 椭球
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
            let m00 = y
            let m01 = j * se - f * ce
            let m11 = a * se * se - 2.0 * x * se * ce + g * ce * ce
            let tVal = j * ce + f * se
            let rVal = a * se * ce + x * (se * se - ce * ce) - g * se * ce
            let ia = a * ce * ce + 2.0 * x * se * ce + g * se * se
            let det = max(m00 * m11 - m01 * m01, 1e-6)
            let inv00 = m11 / det, inv01 = -m01 / det, inv11 = m00 / det
            let gradX = inv00 * tVal + inv01 * rVal
            let gradY = inv01 * tVal + inv11 * rVal
            let dz2 = max(0.0, ia - (gradX * tVal + gradY * rVal))
            let maxBoundSq = m00 + m11
            let rx = sqrt(max(0.0, m00))
            let ry = sqrt(max(0.0, m11))

            let computeShadow = ((rawEllipsoids.count & 1) == 0)
            var shX: Float = 0, shZ: Float = 0
            var sh00: Float = 0, sh01: Float = 0, sh11: Float = 0
            if computeShadow {
                let sb = exp(-max(0.0, pos.y) / Self.shadowFalloffH)
                let qA = Self.shadowShearX * sb
                let qI = Self.shadowShearZ * sb
                let dI = Self.shadowFalloffH * (1.0 - sb)
                shX = pos.x + Self.shadowShearX * dI
                shZ = pos.z + Self.shadowShearZ * dI
                sh00 = y + 2.0 * qA * f + qA * qA * g
                sh01 = j + qA * x + qI * f + qA * qI * g
                sh11 = a + 2.0 * qI * x + qI * qI * g
            }

            rawEllipsoids.append(RawEllipsoid(
                part: part, worldY: pos.y, cx: cx, cy: cy, cz: cz,
                m00: m00, m01: m01, m11: m11, inv00: inv00, inv01: inv01, inv11: inv11,
                gradX: gradX, gradY: gradY, dz2: dz2, maxBoundSq: maxBoundSq,
                shX: shX, shZ: shZ, sh00: sh00, sh01: sh01, sh11: sh11,
                rx: rx, ry: ry, hasShadow: computeShadow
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

        // 四肢（复用 scratchLegs 消除每帧数组分配）
        scratchLegs.removeAll(keepingCapacity: true)
        scratchLegs.append(legFL)
        scratchLegs.append(legFR)
        scratchLegs.append(legBL)
        scratchLegs.append(legBR)
        for (idx, leg) in scratchLegs.enumerated() {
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
            scratchLegEndIndices.append(rawEllipsoids.count - 1)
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

        // 颅骨 + 物种附加头骨组（零堆分配回调，严格保持主颅骨 rimKind=2、附加组 rimKind=0）
        startIdx = rawEllipsoids.count
        addOriented(Self.partSkull, headPos, headAxisX, headAxisY, headAxisZ, skull.x, skull.y, skull.z)
        if rawEllipsoids.count > startIdx {
            rawRanges.append(RawPartRange(part: Self.partSkull, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 2))
        }
        func beginSkullGroup() { startIdx = rawEllipsoids.count }
        func addSkullEllipsoid(_ item: LocalEllipsoid) {
            addOriented(Self.partSkull, headPt(item.x, item.y, item.z), headAxisX, headAxisY, headAxisZ, item.r.x, item.r.y, item.r.z)
        }
        func endSkullGroup() {
            if rawEllipsoids.count > startIdx {
                rawRanges.append(RawPartRange(part: Self.partSkull, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 0))
            }
        }
        if spId.isCanine {
            SpeciesCanine.emitSkullGroups(pose, species: spId, beginGroup: beginSkullGroup, addEllipsoid: addSkullEllipsoid, endGroup: endSkullGroup)
        } else if spId == .hamster {
            SpeciesHamster.emitSkullGroups(pose, beginGroup: beginSkullGroup, addEllipsoid: addSkullEllipsoid, endGroup: endSkullGroup)
        } else if spId == .rabbit {
            SpeciesRabbit.emitSkullGroups(beginGroup: beginSkullGroup, addEllipsoid: addSkullEllipsoid, endGroup: endSkullGroup)
        }

        // 物种附加躯干/尾羽/脚掌毛团（全部零堆分配回调）
        if spId.isCanine {
            SpeciesCanine.emitLumps(
                species: spId, chestW: chestW, headPos: headPos, legs: scratchLegs, tailPts: tailPoints,
                rf: rf, upAmount: upAmount, groundY: groundY, scratch: speciesScratch,
                beginGroup: { startIdx = rawEllipsoids.count },
                addBall: { b in addSphere(Self.partBody, b.p, b.r, b.free ? nil : groundY) },
                endGroup: {
                    if rawEllipsoids.count > startIdx {
                        rawRanges.append(RawPartRange(part: Self.partBody, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 0))
                    }
                }
            )
        } else if spId == .rabbit {
            SpeciesRabbit.emitLumps(
                legs: scratchLegs,
                beginGroup: { startIdx = rawEllipsoids.count },
                addBall: { b in addSphere(Self.partBody, b.p, b.r, b.free ? nil : groundY) },
                endGroup: {
                    if rawEllipsoids.count > startIdx {
                        rawRanges.append(RawPartRange(part: Self.partBody, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 0))
                    }
                }
            )
        }

        // 双耳（猫用静态表，犬/仓鼠/兔用物种专属垂耳/圆耳/长耳）
        func earSection(_ sideSign: Float, _ ear: CatPose.EarState, _ c: EarCurveSample) -> EarSection {
            let eX: Float = 15, eY: Float = 13, eZ: Float = -2
            let hA = -ear.pitch * c.bend
            let hB = -ear.splay * c.bend
            var tX = c.gX - eX
            var tY = c.gY - eY
            var tZ = c.gZ - eZ
            let ca = cos(hA), sa = sin(hA)
            let wY = tY * ca - tZ * sa
            tZ = tY * sa + tZ * ca
            tY = wY
            let cb = cos(hB), sb = sin(hB)
            let wX = tX * cb - tY * sb
            tY = tX * sb + tY * cb
            tX = wX
            return EarSection(x: sideSign * (eX + tX), y: eY + tY, z: eZ + tZ, hw: c.hw, th: c.th, a: hA, b: sideSign * hB)
        }

        let earTable = highDetail ? Self.earTableHigh : Self.earTableLive
        var earTips = V4(0, 0, 0, 0)
        for sideIdx in 0..<2 {
            let ePart = sideIdx == 0 ? Self.partEarL : Self.partEarR
            let sideSign: Float = sideIdx == 0 ? 1.0 : -1.0
            let earState = sideIdx == 0 ? pose.earL : pose.earR
            startIdx = rawEllipsoids.count
            var hasCustomEars = false
            if spId.isCanine {
                hasCustomEars = true
                if sideIdx == 0 {
                    SpeciesCanine.earsInto(sideSign, earState, hi: highDetail, species: spId, out: &speciesScratch.earLSecs)
                } else {
                    SpeciesCanine.earsInto(sideSign, earState, hi: highDetail, species: spId, out: &speciesScratch.earRSecs)
                }
            } else if spId == .hamster {
                hasCustomEars = true
                if sideIdx == 0 {
                    SpeciesHamster.earsInto(sideSign, earState, out: &speciesScratch.earLSecs)
                } else {
                    SpeciesHamster.earsInto(sideSign, earState, out: &speciesScratch.earRSecs)
                }
            } else if spId == .rabbit {
                hasCustomEars = true
                if sideIdx == 0 {
                    SpeciesRabbit.earsInto(sideSign, earState, tipBend: pose.rabTip, hi: highDetail, out: &speciesScratch.earLSecs)
                } else {
                    SpeciesRabbit.earsInto(sideSign, earState, tipBend: pose.rabTip, hi: highDetail, out: &speciesScratch.earRSecs)
                }
            }
            if hasCustomEars {
                let secs = sideIdx == 0 ? speciesScratch.earLSecs : speciesScratch.earRSecs
                for sec in secs {
                    let ca = cos(sec.a), sa = sin(sec.a)
                    let cb = cos(sec.b), sb = sin(sec.b)
                    func rotE(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
                        let qv = ly * ca - lz * sa
                        let hv = ly * sa + lz * ca
                        let yq = lx * cb - qv * sb
                        let cA = lx * sb + qv * cb
                        return headAxisX * yq + headAxisY * cA + headAxisZ * hv
                    }
                    addOriented(ePart, headPt(sec.x, sec.y, sec.z), rotE(1, 0, 0), rotE(0, 1, 0), rotE(0, 0, 1), sec.hw, sec.hh, sec.th)
                }
                if rawEllipsoids.count > startIdx {
                    rawRanges.append(RawPartRange(part: ePart, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 3))
                }
                if let firstSec = secs.first {
                    let tipP = CatMath.project22(headPt(firstSec.x, firstSec.y, firstSec.z))
                    if sideSign > 0 { earTips.x = tipP.x; earTips.y = tipP.y }
                    else { earTips.z = tipP.x; earTips.w = tipP.y }
                }
            } else {
                for sample in earTable {
                    let sec = earSection(sideSign, earState, sample)
                    let ca = cos(sec.a), sa = sin(sec.a)
                    let cb = cos(sec.b), sb = sin(sec.b)
                    func rotE(_ lx: Float, _ ly: Float, _ lz: Float) -> V3 {
                        let qv = ly * ca - lz * sa
                        let hv = ly * sa + lz * ca
                        let yq = lx * cb - qv * sb
                        let cA = lx * sb + qv * cb
                        return headAxisX * yq + headAxisY * cA + headAxisZ * hv
                    }
                    addOriented(ePart, headPt(sec.x, sec.y, sec.z), rotE(1, 0, 0), rotE(0, 1, 0), rotE(0, 0, 1), sec.hw, 1.0 + 0.03 * sample.tA, sec.th)
                }
                if rawEllipsoids.count > startIdx {
                    rawRanges.append(RawPartRange(part: ePart, a: startIdx, b: rawEllipsoids.count - 1, rimKind: 3))
                }
                if !species.earLoose && rawEllipsoids.count < Self.maxEllipsoids {
                    let bridgeIdx = rawEllipsoids.count
                    addOriented(Self.partSkull, headPos, headAxisX, headAxisY, headAxisZ, skull.x * 0.995, skull.y * 0.995, skull.z * 0.995)
                    if rawEllipsoids.count > bridgeIdx {
                        rawRanges.append(RawPartRange(part: ePart, a: bridgeIdx, b: bridgeIdx, rimKind: 0))
                    }
                }
                let tipS = earSection(sideSign, earState, earTable[0])
                let tipP = CatMath.project22(headPt(tipS.x, tipS.y, tipS.z))
                if sideSign > 0 { earTips.x = tipP.x; earTips.y = tipP.y }
                else { earTips.z = tipP.x; earTips.w = tipP.y }
            }
        }

        // 7. 填入 GPU Ellipsoid 数组并计算整帧紧致 SDF 网格包围盒、9 部位剪枝桶与阴影 pG 空间包围盒
        for p in 0..<9 {
            partIndices[p].removeAll(keepingCapacity: true)
            partMinX[p] = 1e9
            partMaxX[p] = -1e9
            partMinY[p] = 1e9
            partMaxY[p] = -1e9
        }
        var minX: Float = 1e9, minY: Float = 1e9, maxX: Float = -1e9, maxY: Float = -1e9
        var shMinX: Float = 1e9, shMinZ: Float = 1e9, shMaxX: Float = -1e9, shMaxZ: Float = -1e9
        let shScale = pose.shadow.scale
        let rootX = pose.root.x
        let rootZ = pose.root.z
        for (idx, e) in rawEllipsoids.enumerated() {
            let pMinX = e.cx - e.rx
            let pMaxX = e.cx + e.rx
            let pMinY = e.cy - e.ry
            let pMaxY = e.cy + e.ry
            minX = min(minX, pMinX)
            maxX = max(maxX, pMaxX)
            minY = min(minY, pMinY)
            maxY = max(maxY, pMaxY)

            let pt = e.part
            if pt >= 0 && pt < 9 {
                partIndices[pt].append(idx)
                partMinX[pt] = min(partMinX[pt], pMinX - 0.5)
                partMaxX[pt] = max(partMaxX[pt], pMaxX + 0.5)
                partMinY[pt] = min(partMinY[pt], pMinY - 0.5)
                partMaxY[pt] = max(partMaxY[pt], pMaxY + 0.5)
            }

            var scx: Float = 0
            var scz: Float = 0
            var sInv00: Float = 0
            var sInv01: Float = 0
            var sInv11: Float = 0
            var rOverSpread: Float = 0
            var shadowMaxSq: Float = 0
            if e.hasShadow {
                scx = rootX + (e.shX - rootX) * shScale
                scz = rootZ + (e.shZ - rootZ) * shScale
                let spread = max(0.35, 0.55 + max(0.0, e.worldY) / 38.0)
                let sh2 = shScale * shScale
                let s00 = e.sh00 * sh2
                let s01 = e.sh01 * sh2
                let s11 = e.sh11 * sh2
                let sDet = s00 * s11 - s01 * s01
                if sDet > 1e-4 {
                    let invDet = 1.0 / sDet
                    sInv00 = s11 * invDet
                    sInv01 = -s01 * invDet
                    sInv11 = s00 * invDet
                    rOverSpread = sqrt(max(1.0, (s00 + s11) * 0.5)) / spread
                    // 基于 2×2 正定协方差最大特征值的严格保守阴影剔除半径（面积较旧公式收紧 60%~75%）
                    let halfTrace = (s00 + s11) * 0.5
                    let halfDiff = (s00 - s11) * 0.5
                    let lambdaMax = halfTrace + sqrt(max(0.0, halfDiff * halfDiff + s01 * s01))
                    let rBound = sqrt(max(1e-6, lambdaMax)) * (1.0 + 5.8 / rOverSpread) + 0.5
                    shadowMaxSq = rBound * rBound
                    shMinX = min(shMinX, scx - rBound)
                    shMaxX = max(shMaxX, scx + rBound)
                    shMinZ = min(shMinZ, scz - rBound)
                    shMaxZ = max(shMaxZ, scz + rBound)
                }
            }

            out.ellipsoids.append(EllipsoidGPU(
                centerDepthY: V4(e.cx, e.cy, e.cz, e.worldY),
                cov: V4(e.m00, e.m01, e.m11, 0),
                invCov: V4(e.inv00, e.inv01, e.inv11, e.dz2),
                depthGrad: V4(e.gradX, e.gradY, Float(e.part), e.maxBoundSq),
                shadowPosCov: V4(scx, scz, sInv00, sInv01),
                shadowExtra: V4(sInv11, rOverSpread, shadowMaxSq, 0)
            ))
        }
        allEllipsoidMinX = minX - 1.0
        allEllipsoidMaxX = maxX + 1.0
        allEllipsoidMinY = minY - 1.0
        allEllipsoidMaxY = maxY + 1.0
        let shadowBounds = (shMinX <= shMaxX && shMinZ <= shMaxZ) ? V4(shMinX, shMinZ, shMaxX, shMaxZ) : V4(0, 0, 0, 0)

        // 构建 Segment 列表（复用缓存的 rx/ry，避免重复 sqrt）
        let pad: Float = 9.0
        var totalMinX: Float = 1e9, totalMinY: Float = 1e9, totalMaxX: Float = -1e9, totalMaxY: Float = -1e9
        func pushSegment(_ a: Int, _ b: Int, _ part: Int, _ rimKind: Int, _ blendK: Float, _ insetG: Float) {
            guard a < rawEllipsoids.count, b < rawEllipsoids.count else { return }
            let ea = rawEllipsoids[a], eb = rawEllipsoids[b]
            let bminX = min(ea.cx - ea.rx, eb.cx - eb.rx) - pad
            let bmaxX = max(ea.cx + ea.rx, eb.cx + eb.rx) + pad
            let bminY = min(ea.cy - ea.ry, eb.cy - eb.ry) - pad
            let bmaxY = max(ea.cy + ea.ry, eb.cy + eb.ry) + pad
            totalMinX = min(totalMinX, bminX)
            totalMaxX = max(totalMaxX, bmaxX)
            totalMinY = min(totalMinY, bminY)
            totalMaxY = max(totalMaxY, bmaxY)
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

        // 趴卧态腿间融合桥接（直接按索引计算高度，消除局部临时数组分配）
        let lieBlend = (1.0 - CatMath.smoothstep(17.0, 24.0, pelvisW.y - groundY)) * (1.0 - CatMath.smoothstep(0.2, 0.6, abs(pose.root.roll)))
        if lieBlend > 0.02 && scratchLegEndIndices.count == 4 {
            let up0 = max(0.0, rawEllipsoids[scratchLegEndIndices[0]].worldY - groundY - 5.0)
            let up1 = max(0.0, rawEllipsoids[scratchLegEndIndices[1]].worldY - groundY - 5.0)
            let up2 = max(0.0, rawEllipsoids[scratchLegEndIndices[2]].worldY - groundY - 5.0)
            let up3 = max(0.0, rawEllipsoids[scratchLegEndIndices[3]].worldY - groundY - 5.0)
            func legUp(_ idx: Int) -> Float {
                switch idx {
                case 0: return up0
                case 1: return up1
                case 2: return up2
                default: return up3
                }
            }
            for i in 0..<4 {
                let ui = legUp(i)
                for j in (i + 1)..<4 {
                    let inset = 14.0 * (1.0 - lieBlend) + 1.2 * max(ui, legUp(j))
                    pushSegment(scratchLegEndIndices[i], scratchLegEndIndices[j], Self.partBody, 0, 0, inset)
                }
                if i < 2 && upAmount > 0.05 {
                    let inset = 14.0 * (1.0 - lieBlend * upAmount) + 1.2 * ui
                    pushSegment(chestIdx, scratchLegEndIndices[i], Self.partBody, 0, 0, inset)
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
            lastLiveSpan = Self.nextLiveSpan(current: lastLiveSpan, need: need)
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

        // 9. 生成物种平面着色块或橘猫条纹顶点（裁剪在本体 SDF 内）
        if spId != .cat {
            let pCtx = SpeciesPaintContext(
                solver: self, scratch: speciesScratch, pose: pose, coat: coat, spec: species, rf: rf,
                pelvisW: pelvisW, midW: midW, chestW: chestW,
                headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
                legs: scratchLegs, tailPts: tailPoints, upAmount: upAmount, backDir: backDir,
                renderScale: renderScale, highDetail: highDetail, groundY: groundY, tailRadius: tailRadius
            )
            if spId.isCanine {
                SpeciesCanine.paint(pCtx, out: &out.stripeVertices)
            } else if spId == .hamster {
                SpeciesHamster.paint(pCtx, out: &out.stripeVertices)
            } else if spId == .rabbit {
                SpeciesRabbit.paint(pCtx, out: &out.stripeVertices)
            }
        } else if let stripeCol = coat.stripe {
            buildStripes(
                color: stripeCol,
                pelvisW: pelvisW, midW: midW, chestW: chestW,
                upAmount: upAmount, spineLen: spineLen, backDir: backDir,
                legs: scratchLegs, rf: rf, tailPts: tailPoints, tailRadius: tailRadius,
                headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
                skull: skull, spinnerAlpha: pose.spinner.alpha, highDetail: highDetail,
                out: &out.stripeVertices
            )
        }

        // 10. 生成眼睛、瞳孔、口腔/物种鼻牙与加载圈矢量顶点（不裁剪于内描边，置于条纹/色块之上）
        buildFaceAndSpinner(
            pose: pose, coat: coat, dim: dim, headScale: hs,
            headPos: headPos, headAxisX: headAxisX, headAxisY: headAxisY, headAxisZ: headAxisZ,
            skull: skull, renderScale: renderScale, highDetail: highDetail,
            out: &out.faceVertices
        )

        // 11. 生成全部前后层特效顶点（3D 星星、呼噜、拍击、点击环、Zz、爱心、物种发声气泡）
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
            word: species.word,
            bubbleOffset: species.bubbleOffset,
            scratch: &fxScratch,
            backOut: &out.backFXVertices,
            frontOut: &out.frontFXVertices
        )
        if let play = playState, play.show > 0.01 {
            ToyFXBuilder.build(
                play: play,
                species: spId,
                anchors: anchors,
                viewBounds: viewBounds,
                scratch: &fxScratch,
                backOut: &out.backFXVertices,
                frontOut: &out.frontFXVertices
            )
        }
        if elementFXTheme != .none && !elementParticles.isEmpty {
            ElementFXBuilder.build(
                theme: elementFXTheme,
                particles: elementParticles,
                viewBounds: viewBounds,
                scratch: &fxScratch,
                backOut: &out.backFXVertices,
                frontOut: &out.frontFXVertices
            )
        }

        // 12. 填写 Uniforms（含整猫/阴影早退包围盒）
        let totalBounds = totalMinX <= totalMaxX
            ? V4(totalMinX - 6.0, totalMinY - 6.0, totalMaxX + 6.0, totalMaxY + 6.0)
            : V4(0, 0, 0, 0)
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
            drawFlags: V4(renderScale, max(0.85, 1.0 / max(renderScale, 0.5)), 1.0, species.earLoose ? 0.0 : 1.0),
            totalBounds: totalBounds,
            shadowBounds: shadowBounds
        )
    }

    // MARK: - 3D 深度查询与零 sqrt 早退遮挡判定（整猫 + 9 部位 AABB 双级剪枝）

    /// 零 sqrt 早退遮挡判定（100% 数学等价于 `depthAt(x, y, skipMask: skipMask) > threshold`）
    func isOccluded(_ x: Float, _ y: Float, threshold: Float, skipMask: Int) -> Bool {
        if x < allEllipsoidMinX || x > allEllipsoidMaxX || y < allEllipsoidMinY || y > allEllipsoidMaxY {
            return false
        }
        return rawEllipsoids.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return false }
            for part in 0..<9 {
                if (skipMask >> part) & 1 != 0 { continue }
                if x < partMinX[part] || x > partMaxX[part] || y < partMinY[part] || y > partMaxY[part] {
                    continue
                }
                for idx in partIndices[part] {
                    let e = base[idx]
                    let dx = x - e.cx
                    let dy = y - e.cy
                    if dx * dx + dy * dy > e.maxBoundSq { continue }
                    let a = 1.0 - (dx * dx * e.inv00 + 2.0 * dx * dy * e.inv01 + dy * dy * e.inv11)
                    if a <= 0 { continue }
                    let baseD = e.cz + e.gradX * dx + e.gradY * dy
                    let need = threshold - baseD
                    if need < 0 || a * e.dz2 > need * need {
                        return true
                    }
                }
            }
            return false
        }
    }

    func depthAt(_ x: Float, _ y: Float, skipMask: Int) -> Float {
        if x < allEllipsoidMinX || x > allEllipsoidMaxX || y < allEllipsoidMinY || y > allEllipsoidMaxY {
            return -1e9
        }
        return rawEllipsoids.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return -1e9 }
            var best: Float = -1e9
            for part in 0..<9 {
                if (skipMask >> part) & 1 != 0 { continue }
                if x < partMinX[part] || x > partMaxX[part] || y < partMinY[part] || y > partMaxY[part] {
                    continue
                }
                for idx in partIndices[part] {
                    let e = base[idx]
                    let dx = x - e.cx
                    let dy = y - e.cy
                    if dx * dx + dy * dy > e.maxBoundSq { continue }
                    let a = 1.0 - (dx * dx * e.inv00 + 2.0 * dx * dy * e.inv01 + dy * dy * e.inv11)
                    if a <= 0 { continue }
                    let d = e.cz + e.gradX * dx + e.gradY * dy + sqrt(a * e.dz2)
                    if d > best { best = d }
                }
            }
            return best
        }
    }

    /// 供回归测试校验 9 部位 AABB 剪枝与暴力全扫描 100% 数学等价
    func bruteForceDepthAtForTest(_ x: Float, _ y: Float, skipMask: Int) -> Float {
        var best: Float = -1e9
        for e in rawEllipsoids {
            if (skipMask >> e.part) & 1 != 0 { continue }
            let dx = x - e.cx
            let dy = y - e.cy
            if dx * dx + dy * dy > e.maxBoundSq { continue }
            let a = 1.0 - (dx * dx * e.inv00 + 2.0 * dx * dy * e.inv01 + dy * dy * e.inv11)
            if a <= 0 { continue }
            let d = e.cz + e.gradX * dx + e.gradY * dy + sqrt(a * e.dz2)
            if d > best { best = d }
        }
        return best
    }
}
