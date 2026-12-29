import Foundation

/// 内置 8 款外观色板映射（CoatId 定义已下沉至 Sources/Common/SharedTypes.swift）
extension CoatId {
    var spec: AnimalSpec { AnimalSpec.spec(for: speciesId) }

    var config: CoatStyle {
        switch self {
        case .black: return .black
        case .orange: return .orange
        case .dog: return .dog
        case .pug: return .pug
        case .dachshund: return .dachshund
        case .golden: return .golden
        case .hamster: return .hamster
        case .rabbit: return .rabbit
        }
    }
}

/// 骨骼与渲染核心维度
struct CatDimensions {
    let skull: V3
    let thigh: Float
    let shin: Float
    let upper: Float
    let fore: Float
    let tailN: Int
    let tailLen: Float
    let tailR0: Float
    let tailR1: Float
    let outline: Float
    let eyeAz: Float
    let eyeEl: Float
    let eyeR: Float
    let eyeW: Float
    let spinEl: Float
    let spinR: Float
    let spokeL: Float
    let spokeW: Float

    static let cat = CatDimensions(
        skull: V3(26.0, 20.0, 21.5),
        thigh: 11.5, shin: 11.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 52.0, tailR0: 4.5, tailR1: 1.7, outline: 3.1,
        eyeAz: 0.485, eyeEl: 0.12, eyeR: 5.6, eyeW: 1.5,
        spinEl: 0.99, spinR: 7.4, spokeL: 5.4, spokeW: 3.5
    )

    static let dog = CatDimensions(
        skull: V3(25.2, 21.3, 21.0),
        thigh: 11.5, shin: 11.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 36.0, tailR0: 5.3, tailR1: 3.3, outline: 3.1,
        eyeAz: 0.44, eyeEl: 0.24, eyeR: 5.3, eyeW: 1.5,
        spinEl: 1.14, spinR: 7.0, spokeL: 5.4, spokeW: 3.5
    )

    static let pug = CatDimensions(
        skull: V3(27.0, 20.8, 19.6),
        thigh: 11.5, shin: 11.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 45.0, tailR0: 5.5, tailR1: 5.0, outline: 3.1,
        eyeAz: 0.55, eyeEl: 0.17, eyeR: 5.8, eyeW: 1.5,
        spinEl: 1.12, spinR: 7.0, spokeL: 5.4, spokeW: 3.5
    )

    static let dachshund = CatDimensions(
        skull: V3(22.2, 19.4, 21.6),
        thigh: 11.5, shin: 11.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 40.0, tailR0: 4.2, tailR1: 1.9, outline: 3.1,
        eyeAz: 0.44, eyeEl: 0.26, eyeR: 4.9, eyeW: 1.5,
        spinEl: 1.14, spinR: 6.6, spokeL: 5.4, spokeW: 3.5
    )

    static let golden = CatDimensions(
        skull: V3(26.4, 21.6, 21.2),
        thigh: 11.5, shin: 11.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 25.0, tailR0: 6.0, tailR1: 7.6, outline: 3.1,
        eyeAz: 0.47, eyeEl: 0.25, eyeR: 5.4, eyeW: 1.5,
        spinEl: 1.14, spinR: 7.0, spokeL: 5.4, spokeW: 3.5
    )

    static let hamster = CatDimensions(
        skull: V3(24.5, 20.5, 21.0),
        thigh: 9.0, shin: 8.5, upper: 10.0, fore: 10.0,
        tailN: 12, tailLen: 11.5, tailR0: 3.0, tailR1: 2.6, outline: 3.1,
        eyeAz: 0.45, eyeEl: 0.16, eyeR: 5.7, eyeW: 1.5,
        spinEl: 0.92, spinR: 6.6, spokeL: 4.8, spokeW: 3.1
    )

    static let rabbit = CatDimensions(
        skull: V3(22.5, 20.5, 21.5),
        thigh: 11.0, shin: 10.0, upper: 10.5, fore: 10.5,
        tailN: 12, tailLen: 13.0, tailR0: 5.6, tailR1: 6.0, outline: 3.1,
        eyeAz: 0.52, eyeEl: 0.12, eyeR: 5.5, eyeW: 1.5,
        spinEl: 0.86, spinR: 6.4, spokeL: 4.7, spokeW: 3.0
    )
}

/// 各部位半径
struct CatBodyRadii {
    var pelvis: (Float, Float) = (14.8, 19.0)
    var mid: (Float, Float) = (14.4, 19.0)
    var chest: (Float, Float) = (14.6, 16.4)
    var neck: (Float, Float) = (10.6, 12.6)
    var front: (Float, Float) = (7.4, 6.4)
    var backTop: (Float, Float) = (8.6, 12.0)
    var backMid: (Float, Float) = (7.2, 9.5)
    var paw: Float = 5.1
    var foot: V3 = V3(4.5, 7.0, 5.2)

    static let standard = CatBodyRadii()
    static let dog = CatBodyRadii(pelvis: (14.2, 18.4), mid: (13.6, 18.4), chest: (15.6, 17.4), neck: (11.6, 13.4))
    static let pug = CatBodyRadii(pelvis: (14.0, 19.0), mid: (14.8, 19.4), chest: (17.0, 18.8), neck: (13.6, 15.4))
    static let dachshund = CatBodyRadii(pelvis: (12.0, 16.4), mid: (11.6, 16.4), chest: (13.4, 15.6), neck: (10.0, 12.0))
    static let golden = CatBodyRadii(pelvis: (15.0, 19.2), mid: (14.8, 19.2), chest: (16.8, 18.6), neck: (14.0, 15.6), paw: 6.0)
    static let hamster = CatBodyRadii(
        pelvis: (20.0, 20.5), mid: (19.0, 19.0), chest: (16.5, 17.0), neck: (16.0, 17.5),
        front: (6.4, 5.4), backTop: (8.0, 10.0), backMid: (6.6, 8.0), paw: 4.5, foot: V3(4.2, 6.4, 4.8)
    )
    static let rabbit = CatBodyRadii(
        pelvis: (18.5, 19.5), mid: (19.5, 18.0), chest: (13.8, 14.5), neck: (11.5, 13.0),
        front: (6.6, 5.4), backTop: (10.5, 13.0), backMid: (8.5, 10.5), paw: 4.6, foot: V3(4.3, 6.8, 4.9)
    )
}

/// 头像构图参数（用于静态卡片与关于页图标预渲染）
struct AvatarBadgeSpec {
    let x: Float
    let y: Float
    let scale: Float
}

/// 物种规格描述（覆盖全部 7 种核心骨骼/动作/渲染特征）
struct AnimalSpec {
    let id: AnimalSpeciesId
    let headScale: Float
    let headPull: Float
    let earMelt: Float
    let earLoose: Bool
    let mouthEnabled: Bool
    let bubbleOffset: Float
    let badge: AvatarBadgeSpec
    /// 渲染视野安全半宽扩展倍率（默认 1.0；腊肠/金毛等长体长尾物种适度放宽防裁切）
    let roomScale: Float
    let dimensions: CatDimensions
    let body: CatBodyRadii

    var word: String { id.bubbleWord }

    static let cat = AnimalSpec(
        id: .cat, headScale: 0.8, headPull: 0.85, earMelt: 2.0, earLoose: false,
        mouthEnabled: true, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 25, y: 61, scale: 0.66), roomScale: 1.0,
        dimensions: .cat, body: .standard
    )

    static let dog = AnimalSpec(
        id: .dog, headScale: 0.88, headPull: 0.85, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 25, y: 55.5, scale: 0.66), roomScale: 1.08,
        dimensions: .dog, body: .dog
    )

    static let pug = AnimalSpec(
        id: .pug, headScale: 0.95, headPull: 0.85, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 25, y: 55.5, scale: 0.66), roomScale: 1.0,
        dimensions: .pug, body: .pug
    )

    static let dachshund = AnimalSpec(
        id: .dachshund, headScale: 0.8, headPull: 0.85, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 25, y: 55.5, scale: 0.66), roomScale: 1.18,
        dimensions: .dachshund, body: .dachshund
    )

    static let golden = AnimalSpec(
        id: .golden, headScale: 0.93, headPull: 0.85, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 25, y: 57.5, scale: 0.64), roomScale: 1.24,
        dimensions: .golden, body: .golden
    )

    static let hamster = AnimalSpec(
        id: .hamster, headScale: 0.92, headPull: 1.0, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 0,
        badge: AvatarBadgeSpec(x: 23, y: 52, scale: 0.68), roomScale: 1.0,
        dimensions: .hamster, body: .hamster
    )

    static let rabbit = AnimalSpec(
        id: .rabbit, headScale: 0.84, headPull: 1.0, earMelt: 3.0, earLoose: true,
        mouthEnabled: false, bubbleOffset: 18.0,
        badge: AvatarBadgeSpec(x: 24, y: 54, scale: 0.60), roomScale: 1.14,
        dimensions: .rabbit, body: .rabbit
    )

    static func spec(for id: AnimalSpeciesId) -> AnimalSpec {
        switch id {
        case .cat: return .cat
        case .dog: return .dog
        case .pug: return .pug
        case .dachshund: return .dachshund
        case .golden: return .golden
        case .hamster: return .hamster
        case .rabbit: return .rabbit
        }
    }
}

/// 全局配色表
enum GlobalPalette {
    static let ink = CatMath.colorFromHex("#050505")
    static let sticker = CatMath.colorFromHex("#F6F6F3")
    static let amber = CatMath.colorFromHex("#EAB73C")
    static let grey = CatMath.colorFromHex("#8D8D8D")
    static let white = CatMath.colorFromHex("#FFFFFF")
    static let tongue = CatMath.colorFromHex("#F2878C")
    static let shadowMaxAlpha: Float = 0.16
}

/// 单个宠物毛色方案（统一支持全部 8 款 `flat` 贴纸风外观）
struct CoatStyle {
    let id: CoatId
    let fur: V4
    let rim: V4
    let eye: V4
    let lid: V4
    let pupil: V4?
    let stripe: V4?
    let mouth: V4
    let spinBright: V3
    let spinDim: V3
    let playbackRate: Float
    // 物种辅色（flat 贴纸风平面着色专用）
    var ear: V4? = nil
    var tan: V4? = nil
    var nose: V4? = nil
    var tongue: V4? = nil
    var cream: V4? = nil
    var pink: V4? = nil
    var light: V4? = nil

    var spec: AnimalSpec { AnimalSpec.spec(for: id.speciesId) }

    static let black = CoatStyle(
        id: .black,
        fur: CatMath.colorFromHex("#050505"),
        rim: CatMath.colorFromHex("#414141"),
        eye: CatMath.colorFromHex("#EAB73C"),
        lid: CatMath.colorFromHex("#EAB73C"),
        pupil: nil,
        stripe: nil,
        mouth: CatMath.colorFromHex("#A32A38"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(62.0 / 255.0, 62.0 / 255.0, 62.0 / 255.0),
        playbackRate: 1.06
    )

    static let orange = CoatStyle(
        id: .orange,
        fur: CatMath.colorFromHex("#EE8E35"),
        rim: CatMath.colorFromHex("#B4520F"),
        eye: CatMath.colorFromHex("#FFF3D6"),
        lid: CatMath.colorFromHex("#4A1F06"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: CatMath.colorFromHex("#C55F14"),
        mouth: CatMath.colorFromHex("#6B1420"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(190.0 / 255.0, 92.0 / 255.0, 20.0 / 255.0),
        playbackRate: 0.88
    )

    static let dog = CoatStyle(
        id: .dog,
        fur: CatMath.colorFromHex("#93603C"),
        rim: CatMath.colorFromHex("#56331E"),
        eye: CatMath.colorFromHex("#FFE9C6"),
        lid: CatMath.colorFromHex("#2B1509"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#701B27"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(84.0 / 255.0, 48.0 / 255.0, 25.0 / 255.0),
        playbackRate: 1.0,
        ear: CatMath.colorFromHex("#56331E"),
        tan: CatMath.colorFromHex("#EFCB99"),
        nose: CatMath.colorFromHex("#17100D"),
        tongue: CatMath.colorFromHex("#F08C91")
    )

    static let pug = CoatStyle(
        id: .pug,
        fur: CatMath.colorFromHex("#D8C2A0"),
        rim: CatMath.colorFromHex("#46362F"),
        eye: CatMath.colorFromHex("#FFE9C6"),
        lid: CatMath.colorFromHex("#2B1509"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#B4384A"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(128.0 / 255.0, 102.0 / 255.0, 68.0 / 255.0),
        playbackRate: 1.0,
        ear: CatMath.colorFromHex("#46362F"),
        tan: CatMath.colorFromHex("#46362F"),
        nose: CatMath.colorFromHex("#120C0B"),
        tongue: CatMath.colorFromHex("#F08C91")
    )

    static let dachshund = CoatStyle(
        id: .dachshund,
        fur: CatMath.colorFromHex("#2D221E"),
        rim: CatMath.colorFromHex("#584336"),
        eye: CatMath.colorFromHex("#FFE9C6"),
        lid: CatMath.colorFromHex("#F0CB98"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#701B27"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(90.0 / 255.0, 76.0 / 255.0, 70.0 / 255.0),
        playbackRate: 1.0,
        ear: CatMath.colorFromHex("#584336"),
        tan: CatMath.colorFromHex("#CB8742"),
        nose: CatMath.colorFromHex("#17100D"),
        tongue: CatMath.colorFromHex("#F08C91")
    )

    static let golden = CoatStyle(
        id: .golden,
        fur: CatMath.colorFromHex("#DFA850"),
        rim: CatMath.colorFromHex("#A66F2C"),
        eye: CatMath.colorFromHex("#FFE9C6"),
        lid: CatMath.colorFromHex("#2B1509"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#701B27"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(142.0 / 255.0, 88.0 / 255.0, 32.0 / 255.0),
        playbackRate: 1.0,
        ear: CatMath.colorFromHex("#B87A32"),
        tan: CatMath.colorFromHex("#F8E4BC"),
        nose: CatMath.colorFromHex("#17100D"),
        tongue: CatMath.colorFromHex("#F08C91")
    )

    static let hamster = CoatStyle(
        id: .hamster,
        fur: CatMath.colorFromHex("#EDBB72"),
        rim: CatMath.colorFromHex("#D99F52"),
        eye: CatMath.colorFromHex("#FFF6E2"),
        lid: CatMath.colorFromHex("#5A3512"),
        pupil: CatMath.colorFromHex("#1D0D04"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#7A1E2A"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(176.0 / 255.0, 112.0 / 255.0, 42.0 / 255.0),
        playbackRate: 1.0,
        nose: CatMath.colorFromHex("#D9695F"),
        cream: CatMath.colorFromHex("#FFF3DC"),
        pink: CatMath.colorFromHex("#F2A79B")
    )

    static let rabbit = CoatStyle(
        id: .rabbit,
        fur: CatMath.colorFromHex("#98A2AF"),
        rim: CatMath.colorFromHex("#78828F"),
        eye: CatMath.colorFromHex("#FFFFFF"),
        lid: CatMath.colorFromHex("#2E343C"),
        pupil: CatMath.colorFromHex("#14171B"),
        stripe: nil,
        mouth: CatMath.colorFromHex("#7A1E2A"),
        spinBright: V3(1.0, 1.0, 1.0),
        spinDim: V3(92.0 / 255.0, 101.0 / 255.0, 112.0 / 255.0),
        playbackRate: 1.0,
        nose: CatMath.colorFromHex("#E07C86"),
        pink: CatMath.colorFromHex("#F0A9AC"),
        light: CatMath.colorFromHex("#EDEFF2")
    )
}
