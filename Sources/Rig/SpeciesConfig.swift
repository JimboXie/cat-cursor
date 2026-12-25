import Foundation

/// 首期启用的猫咪外观（100% 对标 https://cat-cursor-xi.vercel.app/#sheet）
enum CoatId: String, CaseIterable {
    case black
    case orange

    var displayName: String {
        switch self {
        case .black: return "Black cat"
        case .orange: return "Orange striped cat"
        }
    }

    var config: CoatStyle {
        switch self {
        case .black: return .black
        case .orange: return .orange
        }
    }
}

/// 预留扩展物种枚举（app.js 已包含完整定义，首期不启用 UI 与音频）
enum ReservedSpecies: String, CaseIterable {
    case dog
    case pug
    case dachshund
    case hamster
    case rabbit
}

/// 物种配置协议（便于后续接入 dog / pug / dachshund / hamster / rabbit）
protocol SpeciesDescriptor {
    var id: String { get }
    var bubbleWord: String { get }
    var baseScale: Float { get }
    var headScale: Float { get }
    var headPull: Float { get }
    var earMelt: Float { get }
    var dimensions: CatDimensions { get }
}

/// 骨骼与渲染核心维度（对应 app.js 的 `Iq`）
struct CatDimensions {
    let skull: V3            // [26, 20, 21.5]
    let thigh: Float         // 11.5
    let shin: Float          // 11
    let upper: Float         // 10.5
    let fore: Float          // 10.5
    let tailN: Int           // 12
    let tailLen: Float       // 52
    let tailR0: Float        // 4.5
    let tailR1: Float        // 1.7
    let outline: Float       // 3.1
    let eyeAz: Float         // 0.485
    let eyeEl: Float         // 0.12
    let eyeR: Float          // 5.6
    let eyeW: Float          // 1.5
    let spinEl: Float        // 0.99
    let spinR: Float         // 7.4
    let spokeL: Float        // 5.4
    let spokeW: Float        // 3.5

    static let cat = CatDimensions(
        skull: V3(26.0, 20.0, 21.5),
        thigh: 11.5,
        shin: 11.0,
        upper: 10.5,
        fore: 10.5,
        tailN: 12,
        tailLen: 52.0,
        tailR0: 4.5,
        tailR1: 1.7,
        outline: 3.1,
        eyeAz: 0.485,
        eyeEl: 0.12,
        eyeR: 5.6,
        eyeW: 1.5,
        spinEl: 0.99,
        spinR: 7.4,
        spokeL: 5.4,
        spokeW: 3.5
    )
}

/// 猫身各部位半径（对应 app.js 的 `yq.body`）
struct CatBodyRadii {
    let pelvis: (Float, Float) = (14.8, 19.0)
    let mid: (Float, Float) = (14.4, 19.0)
    let chest: (Float, Float) = (14.6, 16.4)
    let neck: (Float, Float) = (10.6, 12.6)
    let front: (Float, Float) = (7.4, 6.4)
    let backTop: (Float, Float) = (8.6, 12.0)
    let backMid: (Float, Float) = (7.2, 9.5)
    let paw: Float = 5.1
    let foot: V3 = V3(4.5, 7.0, 5.2)

    static let standard = CatBodyRadii()
}

/// 猫物种描述
struct CatSpecies: SpeciesDescriptor {
    let id = "cat"
    let bubbleWord = "MEOW"
    let baseScale: Float = 1.0
    let headScale: Float = 0.8
    let headPull: Float = 0.85
    let earMelt: Float = 2.0
    let dimensions: CatDimensions = .cat
    let body: CatBodyRadii = .standard

    static let shared = CatSpecies()
}

/// 全局配色表（对应 app.js 的 `Gq`）
enum GlobalPalette {
    static let ink = CatMath.colorFromHex("#050505")
    static let sticker = CatMath.colorFromHex("#F6F6F3")
    static let rim = CatMath.colorFromHex("#414141")
    static let amber = CatMath.colorFromHex("#EAB73C")
    static let grey = CatMath.colorFromHex("#8D8D8D")
    static let white = CatMath.colorFromHex("#FFFFFF")
    static let tongue = CatMath.colorFromHex("#F2878C")
    static let shadowMaxAlpha: Float = 0.16
}

/// 单个猫咪毛色方案（对应 app.js 的 `IV.black` / `IV.orange`）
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
}
