import AppKit
import Foundation
import os
import simd

/// 全局桌面浮窗层级常量（猫本体与毛线球严格同层 2001，动态 order(.above/.below) 才能生效）
enum OverlayWindowLevel {
    static let appBoundary: Int = 2000
    static let catAndYarn: Int = 2001
    static let pointer: Int = 2002

    static let catAndYarnLevel = NSWindow.Level(rawValue: catAndYarn)
    static let pointerLevel = NSWindow.Level(rawValue: pointer)
}

/// 线程安全轻量渲染门控（隔离后台 renderQueue 与 AppKit NSWindow/NSView，避免跨线程析构与隔离违例）
final class RenderGate: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Bool>

    init(_ initial: Bool = true) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var isOpen: Bool {
        lock.withLock { $0 }
    }

    func set(_ open: Bool) {
        lock.withLock { $0 = open }
    }
}

/// 物种核心分组标识（对应骨骼/动作/声音组）
enum AnimalSpeciesId: String, CaseIterable {
    case cat
    case dog
    case pug
    case dachshund
    case golden
    case hamster
    case rabbit

    var isCanine: Bool {
        switch self {
        case .dog, .pug, .dachshund, .golden: return true
        case .cat, .hamster, .rabbit: return false
        }
    }

    var bubbleWord: String {
        switch self {
        case .cat: return "MEOW"
        case .dog, .dachshund, .golden: return "WOOF"
        case .pug: return "ARF"
        case .hamster: return "SQUEAK"
        case .rabbit: return "THUMP"
        }
    }
}

/// 内置全部 8 款宠物外观配置标识（下沉至 Common，解除 Common -> Rig 反向依赖）
enum CoatId: String, CaseIterable {
    case black
    case orange
    case dog
    case pug
    case dachshund
    case golden
    case hamster
    case rabbit

    var speciesId: AnimalSpeciesId {
        switch self {
        case .black, .orange: return .cat
        case .dog: return .dog
        case .pug: return .pug
        case .dachshund: return .dachshund
        case .golden: return .golden
        case .hamster: return .hamster
        case .rabbit: return .rabbit
        }
    }

    var isCanine: Bool { speciesId.isCanine }

    var englishName: String {
        switch self {
        case .black: return "Black cat"
        case .orange: return "Orange striped cat"
        case .dog: return "Brown dog"
        case .pug: return "Pug"
        case .dachshund: return "Dachshund"
        case .golden: return "Golden retriever"
        case .hamster: return "Golden hamster"
        case .rabbit: return "Grey rabbit"
        }
    }

    var chineseName: String {
        switch self {
        case .black: return "黑猫"
        case .orange: return "橘猫"
        case .dog: return "棕狗"
        case .pug: return "巴哥犬"
        case .dachshund: return "腊肠犬"
        case .golden: return "金毛"
        case .hamster: return "仓鼠"
        case .rabbit: return "灰兔"
        }
    }

    var displayName: String { englishName }

    var bubbleWord: String { speciesId.bubbleWord }
}

/// 打字避让模式（关闭 / 原地半隐身 45%）
enum TypingAvoidanceMode: String, CaseIterable {
    case off
    case halfHide

    var displayName: String {
        switch self {
        case .off: return "关闭"
        case .halfHide: return "半隐身"
        }
    }
}

/// 静置挂机互动与入睡时长范围常量（下沉至 Common，解除 Physics -> App 反向依赖）
enum IdleTimerLimits {
    static let minActionDelay: Double = 2.0
    static let maxActionDelay: Double = 10.0
    static let minSleepGapAfterAction: Double = 10.0
    static let maxSleepDelay: Double = 60.0
    static let defaultActionDelay: Double = 4.0
    static let defaultSleepDelay: Double = 26.0
}

/// 挂机自主玩耍的 4 套共享动作类型（按物种映射 16 款专属道具）
enum PlayToyKind: Int, CaseIterable {
    case pounce = 0
    case bat = 1
    case kick = 2
    case bounce = 3

    var cycleDuration: Float {
        switch self {
        case .pounce: return 5.4
        case .bat: return 4.0
        case .kick: return 6.0
        case .bounce: return 4.5
        }
    }

    func chineseName(for species: AnimalSpeciesId) -> String {
        if species.isCanine {
            switch self {
            case .pounce: return "小网球"
            case .bat: return "悬空飞盘"
            case .kick: return "大骨头"
            case .bounce: return "弹力球"
            }
        } else if species == .hamster {
            switch self {
            case .pounce: return "大瓜子"
            case .bat: return "晃动麦穗"
            case .kick: return "大核桃"
            case .bounce: return "小果子"
            }
        } else if species == .rabbit {
            switch self {
            case .pounce: return "蹦跳胡萝卜"
            case .bat: return "蒲公英"
            case .kick: return "大胡萝卜"
            case .bounce: return "毛绒球"
            }
        } else {
            switch self {
            case .pounce: return "发条老鼠"
            case .bat: return "逗猫棒羽毛"
            case .kick: return "毛绒小鱼"
            case .bounce: return "毛线球"
            }
        }
    }
}

/// 挂机玩耍道具纯值渲染快照（由 Physics 传向 Rig，零堆分配）
struct PlayRenderState: Equatable {
    var toy: PlayToyKind
    var time: Float
    var show: Float
    var heading: Float
}

/// 6 种动作联动元素特效主题（默认关闭）
enum ElementFXTheme: String, CaseIterable {
    case none
    case lightning
    case fire
    case frost
    case quake
    case shadow
    case stardust

    var displayName: String {
        switch self {
        case .none: return "关闭"
        case .lightning: return "闪电"
        case .fire: return "火焰"
        case .frost: return "冰霜"
        case .quake: return "地震"
        case .shadow: return "暗影"
        case .stardust: return "星尘"
        }
    }

    var accentHex: String {
        switch self {
        case .none: return "#8E8E93"
        case .lightning: return "#F5C542"
        case .fire: return "#F26A30"
        case .frost: return "#5AC8FA"
        case .quake: return "#B07D4F"
        case .shadow: return "#7A4FD8"
        case .stardust: return "#E598E8"
        }
    }
}

/// 紧凑元素特效粒子值类型（固定容量 64 槽，零堆分配）
struct ElementParticle {
    var pos: V2
    var vel: V2
    var age: Float
    var life: Float
    var size: Float
    var rot: Float
    var spin: Float
    var seed: Float
    /// 0=尾流/逸散, 1=爆发/冲击, 2=折弧/星芒
    var kind: UInt8
    var inFront: Bool
}

/// Overlay 层只读偏好协议（解除 Overlay -> App 反向依赖）
protocol OverlayPreferencesProviding: AnyObject {
    var coat: CoatId { get }
    var hideNativeCursor: Bool { get }
    var typingAvoidance: TypingAvoidanceMode { get }
    var hideTyping: Bool { get }
    var scale: Float { get }
    var pauseInFullscreen: Bool { get }
    var elementFX: ElementFXTheme { get }
    var idleActionDelay: Double { get }
    var idleSleepDelay: Double { get }
}

extension OverlayPreferencesProviding {
    var hideTyping: Bool { typingAvoidance != .off }
    var elementFX: ElementFXTheme { .none }
    var idleActionDelay: Double { IdleTimerLimits.defaultActionDelay }
    var idleSleepDelay: Double { IdleTimerLimits.defaultSleepDelay }
}

/// 跨线程只读音频偏好快照（值类型，消除 Audio -> App 反向依赖）
struct AudioSettingsSnapshot: Equatable {
    let soundEnabled: Bool
    let volume: Float
    let idlePlaySoundEnabled: Bool

    init(soundEnabled: Bool, volume: Float, idlePlaySoundEnabled: Bool = false) {
        self.soundEnabled = soundEnabled
        self.volume = volume
        self.idlePlaySoundEnabled = idlePlaySoundEnabled
    }
}

/// 拍爪侧枚举（下沉至 Common，解除 Audio -> Physics 反向依赖）
enum PawSide {
    case left, right, both
}

/// 点击热点扩散圆环（下沉至 Common，解除 Physics -> Renderer 反向依赖）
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

/// 静态单位圆查表（下沉至 Common，消除 Rig/Renderer 重复计算与 sin/cos 开销）
enum UnitCircleLUT {
    static let ring6: [V2] = (0..<6).map { i in
        let a = Float(i) / 6.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring12: [V2] = (0..<12).map { i in
        let a = Float(i) / 12.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring24: [V2] = (0..<24).map { i in
        let a = Float(i) / 24.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring28: [V2] = (0..<28).map { i in
        let a = Float(i) / 28.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring40: [V2] = (0..<40).map { i in
        let a = Float(i) / 40.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring22: [V2] = (0..<22).map { i in
        let a = Float(i) / 22.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let ring32: [V2] = (0..<32).map { i in
        let a = Float(i) / 32.0 * CatMath.tau
        return V2(cos(a), sin(a))
    }
    static let spinnerCaps: [(ua: Float, c: Float, s: Float)] = (0..<14).map { bIdx in
        let ua: Float = bIdx < 7 ? 1.0 : -1.0
        let aa = Float(bIdx % 7) / 6.0 * .pi - .pi * 0.5 + (ua < 0 ? .pi : 0)
        return (ua, cos(aa), sin(aa))
    }
}

/// 统一 16B 矢量图元三角化工具（消除 SkeletonSolver+Face 与 VectorFXBuilder 重复样板）
enum VectorPrimitives {
    @inline(__always)
    static func emitTri(_ a: V2, _ b: V2, _ c: V2, packedColor: UInt32, clipToBody: Bool = false, out: inout [VectorVertex]) {
        out.append(VectorVertex(pos: a, packedColor: packedColor, clipToBody: clipToBody))
        out.append(VectorVertex(pos: b, packedColor: packedColor, clipToBody: clipToBody))
        out.append(VectorVertex(pos: c, packedColor: packedColor, clipToBody: clipToBody))
    }

    @inline(__always)
    static func emitQuad(_ a: V2, _ b: V2, _ c: V2, _ d: V2, packedColor: UInt32, clipToBody: Bool = false, out: inout [VectorVertex]) {
        emitTri(a, b, c, packedColor: packedColor, clipToBody: clipToBody, out: &out)
        emitTri(a, c, d, packedColor: packedColor, clipToBody: clipToBody, out: &out)
    }

    static func emitConvexFan(_ pts: [V2], packedColor: UInt32, clipToBody: Bool = false, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        let p0 = pts[0]
        for i in 1..<(pts.count - 1) {
            emitTri(p0, pts[i], pts[i + 1], packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    static func emitStarFan(center: V2, pts: [V2], packedColor: UInt32, out: inout [VectorVertex]) {
        guard pts.count >= 3 else { return }
        for i in 0..<pts.count {
            emitTri(center, pts[i], pts[(i + 1) % pts.count], packedColor: packedColor, out: &out)
        }
    }

    static func emitDisc(center: V2, radius: Float, use12Segs: Bool, packedColor: UInt32, clipToBody: Bool = false, out: inout [VectorVertex]) {
        guard radius > 0.05 else { return }
        let lut = use12Segs ? UnitCircleLUT.ring12 : UnitCircleLUT.ring6
        let count = lut.count
        for i in 0..<count {
            emitTri(center, center + lut[i] * radius, center + lut[(i + 1) % count] * radius, packedColor: packedColor, clipToBody: clipToBody, out: &out)
        }
    }

    static func emitEllipse24(center: V2, rx: Float, ry: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let lut = UnitCircleLUT.ring24
        for i in 0..<24 {
            let u0 = lut[i], u1 = lut[(i + 1) % 24]
            emitTri(center, center + V2(u0.x * rx, u0.y * ry), center + V2(u1.x * rx, u1.y * ry), packedColor: packedColor, out: &out)
        }
    }

    static func emitSegment(_ a: V2, _ b: V2, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
        let hw = width * 0.5
        let d = b - a
        let l = simd_length(d)
        if l < 1e-4 {
            emitDisc(center: a, radius: hw, use12Segs: false, packedColor: packedColor, out: &out)
            return
        }
        let off = V2(-d.y / l * hw, d.x / l * hw)
        emitQuad(a + off, b + off, b - off, a - off, packedColor: packedColor, out: &out)
        emitDisc(center: a, radius: hw, use12Segs: false, packedColor: packedColor, out: &out)
        emitDisc(center: b, radius: hw, use12Segs: false, packedColor: packedColor, out: &out)
    }

    static func emitPolyline(_ pts: [V2], closed: Bool, width: Float, packedColor: UInt32, out: inout [VectorVertex]) {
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
            emitDisc(center: b, radius: hw, use12Segs: false, packedColor: packedColor, out: &out)
        }
        if !closed {
            emitDisc(center: pts[0], radius: hw, use12Segs: false, packedColor: packedColor, out: &out)
        }
    }
}

/// CADisplayLink 弱引用跳板（打破 DisplayLink -> Target 强引用环，确保宿主可正常 deinit）
final class WeakDisplayLinkProxy: NSObject {
    private let handler: (CADisplayLink) -> Void

    init(_ handler: @escaping (CADisplayLink) -> Void) {
        self.handler = handler
    }

    @objc func onTick(_ link: CADisplayLink) {
        handler(link)
    }
}
