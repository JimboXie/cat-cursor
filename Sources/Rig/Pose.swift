import Foundation

/// 完整 3D 姿态结构体
struct CatPose {
    struct Root {
        var x: Float = 0
        var y: Float = 0
        var z: Float = 0
        var yaw: Float = 0
        var pitch: Float = 0
        var roll: Float = 0
        var pivotY: Float = 0
        var squash: Float = 1
    }

    struct TorsoNode {
        var x: Float
        var y: Float
        var z: Float
        var roll: Float = 0
    }

    struct HeadNode {
        var x: Float = 0
        var y: Float = 50
        var z: Float = 22
        var yaw: Float = 0
        var pitch: Float = 0
        var roll: Float = 0
    }

    struct EarState {
        var pitch: Float = 0
        var splay: Float = 0
        /// 犬类垂耳解算重力方向（仅 canine pose 钩子填充，其余保持默认向下）
        var gravity: V3 = V3(0, -1, 0)
        /// 犬类垂耳相对头骨的地面防穿模高度
        var floor: Float = 99
    }

    struct LegTarget {
        var x: Float
        var y: Float
        var z: Float
        var curl: Float = 0
    }

    struct TailState {
        var lift: Float = 35.0 * CatMath.deg
        var side: Float = 0
        var curlUp: Float = 40.0 * CatMath.deg
        var curlSide: Float = 0
        var wave: Float = 0
        var phase: Float = 0
        var ground: Float = 1
    }

    struct EyesState {
        var open: Float = 1
        var lookX: Float = 0
        var lookY: Float = 0
        var happy: Float = 0
        var dizzy: Float = 0
        var phase: Float = 0
    }

    struct MouthState {
        var open: Float = 0
    }

    struct SpinnerState {
        var alpha: Float = 0
        var phase: Float = 0
    }

    struct ShadowState {
        var alpha: Float = 1
        var scale: Float = 1
    }

    struct FXState {
        var zzz: Float = 0
        var hearts: Float = 0
        var stars: Float = 0
        var impactL: Float = 0
        var impactR: Float = 0
        var purr: Float = 0
        var meow: Float = 0
        var loud: Float = 1
        var boil: Float = 0
        var phase: Float = 0
    }

    var root = Root()
    var pelvis = TorsoNode(x: 0, y: 25, z: -15, roll: 0)
    var chest = TorsoNode(x: 0, y: 27, z: 13, roll: 0)
    var head = HeadNode()
    var earL = EarState()
    var earR = EarState()
    var legFL = LegTarget(x: 10, y: 0, z: 17, curl: 0)
    var legFR = LegTarget(x: -10, y: 0, z: 17, curl: 0)
    var legBL = LegTarget(x: 10, y: 0, z: -17, curl: 0)
    var legBR = LegTarget(x: -10, y: 0, z: -17, curl: 0)
    var tail = TailState()
    var eyes = EyesState()
    var mouth = MouthState()
    var spinner = SpinnerState()
    var shadow = ShadowState()
    var fx = FXState()
    // 物种轻量纯值扩展状态（零堆分配）
    var hamCheek: Float = 0
    var hamNose: Float = 0
    var rabTip: Float = 0
    var rabNose: Float = 0

    static func rest() -> CatPose { CatPose() }

    static func lerp(_ a: CatPose, _ b: CatPose, _ t: Float) -> CatPose {
        var o = CatPose()
        o.root = Root(
            x: CatMath.lerp(a.root.x, b.root.x, t),
            y: CatMath.lerp(a.root.y, b.root.y, t),
            z: CatMath.lerp(a.root.z, b.root.z, t),
            yaw: a.root.yaw + CatMath.wrapAngle(b.root.yaw - a.root.yaw) * t,
            pitch: a.root.pitch + CatMath.wrapAngle(b.root.pitch - a.root.pitch) * t,
            roll: a.root.roll + CatMath.wrapAngle(b.root.roll - a.root.roll) * t,
            pivotY: CatMath.lerp(a.root.pivotY, b.root.pivotY, t),
            squash: CatMath.lerp(a.root.squash, b.root.squash, t)
        )
        o.pelvis = TorsoNode(
            x: CatMath.lerp(a.pelvis.x, b.pelvis.x, t),
            y: CatMath.lerp(a.pelvis.y, b.pelvis.y, t),
            z: CatMath.lerp(a.pelvis.z, b.pelvis.z, t),
            roll: CatMath.lerp(a.pelvis.roll, b.pelvis.roll, t)
        )
        o.chest = TorsoNode(
            x: CatMath.lerp(a.chest.x, b.chest.x, t),
            y: CatMath.lerp(a.chest.y, b.chest.y, t),
            z: CatMath.lerp(a.chest.z, b.chest.z, t),
            roll: CatMath.lerp(a.chest.roll, b.chest.roll, t)
        )
        o.head = HeadNode(
            x: CatMath.lerp(a.head.x, b.head.x, t),
            y: CatMath.lerp(a.head.y, b.head.y, t),
            z: CatMath.lerp(a.head.z, b.head.z, t),
            yaw: a.head.yaw + CatMath.wrapAngle(b.head.yaw - a.head.yaw) * t,
            pitch: CatMath.lerp(a.head.pitch, b.head.pitch, t),
            roll: CatMath.lerp(a.head.roll, b.head.roll, t)
        )
        o.earL = EarState(
            pitch: CatMath.lerp(a.earL.pitch, b.earL.pitch, t),
            splay: CatMath.lerp(a.earL.splay, b.earL.splay, t),
            gravity: CatMath.lerpV(a.earL.gravity, b.earL.gravity, t),
            floor: CatMath.lerp(a.earL.floor, b.earL.floor, t)
        )
        o.earR = EarState(
            pitch: CatMath.lerp(a.earR.pitch, b.earR.pitch, t),
            splay: CatMath.lerp(a.earR.splay, b.earR.splay, t),
            gravity: CatMath.lerpV(a.earR.gravity, b.earR.gravity, t),
            floor: CatMath.lerp(a.earR.floor, b.earR.floor, t)
        )
        func lerpLeg(_ l: LegTarget, _ r: LegTarget) -> LegTarget {
            LegTarget(x: CatMath.lerp(l.x, r.x, t), y: CatMath.lerp(l.y, r.y, t), z: CatMath.lerp(l.z, r.z, t), curl: CatMath.lerp(l.curl, r.curl, t))
        }
        o.legFL = lerpLeg(a.legFL, b.legFL)
        o.legFR = lerpLeg(a.legFR, b.legFR)
        o.legBL = lerpLeg(a.legBL, b.legBL)
        o.legBR = lerpLeg(a.legBR, b.legBR)
        o.tail = TailState(
            lift: CatMath.lerp(a.tail.lift, b.tail.lift, t),
            side: CatMath.lerp(a.tail.side, b.tail.side, t),
            curlUp: CatMath.lerp(a.tail.curlUp, b.tail.curlUp, t),
            curlSide: CatMath.lerp(a.tail.curlSide, b.tail.curlSide, t),
            wave: CatMath.lerp(a.tail.wave, b.tail.wave, t),
            phase: a.tail.phase + CatMath.wrapAngle(b.tail.phase - a.tail.phase) * t,
            ground: CatMath.lerp(a.tail.ground, b.tail.ground, t)
        )
        o.eyes = EyesState(
            open: CatMath.lerp(a.eyes.open, b.eyes.open, t),
            lookX: CatMath.lerp(a.eyes.lookX, b.eyes.lookX, t),
            lookY: CatMath.lerp(a.eyes.lookY, b.eyes.lookY, t),
            happy: CatMath.lerp(a.eyes.happy, b.eyes.happy, t),
            dizzy: CatMath.lerp(a.eyes.dizzy, b.eyes.dizzy, t),
            phase: CatMath.lerp(a.eyes.phase, b.eyes.phase, t)
        )
        o.mouth = MouthState(open: CatMath.lerp(a.mouth.open, b.mouth.open, t))
        o.spinner = SpinnerState(alpha: CatMath.lerp(a.spinner.alpha, b.spinner.alpha, t), phase: CatMath.lerp(a.spinner.phase, b.spinner.phase, t))
        o.shadow = ShadowState(alpha: CatMath.lerp(a.shadow.alpha, b.shadow.alpha, t), scale: CatMath.lerp(a.shadow.scale, b.shadow.scale, t))
        o.fx = FXState(
            zzz: CatMath.lerp(a.fx.zzz, b.fx.zzz, t),
            hearts: CatMath.lerp(a.fx.hearts, b.fx.hearts, t),
            stars: CatMath.lerp(a.fx.stars, b.fx.stars, t),
            impactL: CatMath.lerp(a.fx.impactL, b.fx.impactL, t),
            impactR: CatMath.lerp(a.fx.impactR, b.fx.impactR, t),
            purr: CatMath.lerp(a.fx.purr, b.fx.purr, t),
            meow: CatMath.lerp(a.fx.meow, b.fx.meow, t),
            loud: CatMath.lerp(a.fx.loud, b.fx.loud, t),
            boil: CatMath.lerp(a.fx.boil, b.fx.boil, t),
            phase: CatMath.lerp(a.fx.phase, b.fx.phase, t)
        )
        o.hamCheek = CatMath.lerp(a.hamCheek, b.hamCheek, t)
        o.hamNose = CatMath.lerp(a.hamNose, b.hamNose, t)
        o.rabTip = CatMath.lerp(a.rabTip, b.rabTip, t)
        o.rabNose = CatMath.lerp(a.rabNose, b.rabNose, t)
        return o
    }
}
