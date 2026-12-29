import AppKit
import CoreGraphics
import QuartzCore

/// 私有 CGS API 全局光标隐藏器（时间节流 + 缓存 MainDisplayID + 5s/4次退避，消除高频同步 WindowServer IPC）
enum SystemPointer {
    #if !APP_STORE_BUILD
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias VisibleFn = @convention(c) () -> UInt32
    private typealias SeedFn = @convention(c) () -> Int32

    private static var hidden = false
    private static var cachedMainDisplayID: CGDirectDisplayID = CGMainDisplayID()
    private static var lastHideCheckTime: CFTimeInterval = -10
    private static var forceShowBurstCount = 0
    private static var forceShowWindowStart: CFTimeInterval = 0
    private static var backoffUntil: CFTimeInterval = 0
    private static var backoffSeconds: CFTimeInterval = 1.5
    private static var lastStableTime: CFTimeInterval = 0
    private static let handle = dlopen(nil, RTLD_NOW)

    private static let isReady: Bool = {
        guard let h = handle,
              let connSym = dlsym(h, "_CGSDefaultConnection") ?? dlsym(h, "CGSMainConnectionID"),
              let setPropSym = dlsym(h, "CGSSetConnectionProperty") else {
            return false
        }
        let conn = unsafeBitCast(connSym, to: ConnFn.self)()
        let status = unsafeBitCast(setPropSym, to: SetPropFn.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        return status == 0
    }()

    private static let visibleFn: VisibleFn? = {
        guard let h = handle, let sym = dlsym(h, "CGCursorIsVisible") else { return nil }
        return unsafeBitCast(sym, to: VisibleFn.self)
    }()

    private static let seedFn: SeedFn? = {
        guard let h = handle, let sym = dlsym(h, "CGSCurrentCursorSeed") ?? dlsym(h, "SLSCurrentCursorSeed") else {
            return nil
        }
        return unsafeBitCast(sym, to: SeedFn.self)
    }()

    static var isAvailable: Bool { isReady }
    static var isVisible: Bool { (visibleFn?() ?? 1) != 0 }
    static var cursorSeed: Int32? { seedFn?() }

    static func refreshMainDisplayID() {
        cachedMainDisplayID = CGMainDisplayID()
    }

    static func hide(forceCheck: Bool = false) {
        guard isReady else { return }
        let now = CACurrentMediaTime()
        if !hidden {
            if CGDisplayHideCursor(cachedMainDisplayID) == .success {
                hidden = true
                lastStableTime = now
                lastHideCheckTime = now
            }
            return
        }
        // 常态每 1.5s 才同步查询一次 CGCursorIsVisible，事件切换/恢复时传 forceCheck=true 即时补检
        if !forceCheck && (now - lastHideCheckTime) < 1.5 {
            return
        }
        lastHideCheckTime = now
        if isVisible {
            if now < backoffUntil { return }
            if now - forceShowWindowStart > 5.0 {
                forceShowWindowStart = now
                forceShowBurstCount = 1
            } else {
                forceShowBurstCount += 1
            }
            if forceShowBurstCount >= 4 {
                backoffUntil = now + backoffSeconds
                backoffSeconds = min(6.0, backoffSeconds * 2.0)
                forceShowBurstCount = 0
                return
            }
            CGDisplayShowCursor(cachedMainDisplayID)
            CGDisplayHideCursor(cachedMainDisplayID)
            lastStableTime = now
        } else if now - lastStableTime > 5.0 {
            backoffSeconds = 1.5
        }
    }

    static func show() {
        forceShowBurstCount = 0
        backoffUntil = 0
        backoffSeconds = 1.5
        lastHideCheckTime = -10
        if hidden {
            CGDisplayShowCursor(cachedMainDisplayID)
            hidden = false
        }
    }
    #else
    static var isAvailable: Bool { false }
    static var isVisible: Bool { true }
    static var cursorSeed: Int32? { nil }
    static func refreshMainDisplayID() {}
    static func hide(forceCheck: Bool = false) {}
    static func show() {}
    #endif
}

/// 单屏零内容透明宿主窗（level = 2002，零整屏 backing store）+ 内部紧致光标点/语义光标子层
/// - 日常移动仅更新 `dotLayer.position` / `glyphLayer.frame`（0 次 `setFrameOrigin` IPC），支持延迟提交与 `CatPanel` 同帧原子呈递
/// - 三级节流 + 语义光标 CGImage 缓存（上限 24）+ `shadowPath` 预计算
/// - 先定位与设透明度再 `orderFrontRegardless()` 消除 1 帧左下角闪现
final class PointerOverlay {
    private struct CachedCursorGlyph {
        let image: CGImage
        let size: CGSize
        let hotSpot: CGPoint
    }

    static let panelSide: CGFloat = 96.0
    private static let maxCachedGlyphs = 24
    private static let scale1xHints: [NSImageRep.HintKey: Any] = [
        .ctm: NSAffineTransform(transform: AffineTransform(scale: 1.0))
    ]

    private var panel: OverlayPanelBase?
    private var dotLayer: CALayer?
    private var glyphLayer: CALayer?
    private var occlusionObserver: NSObjectProtocol?
    private var occludedBySystem = false
    private var lastHideRequested = false

    private var arrowSignature: String
    private var glyphCache: [String: CachedCursorGlyph] = [:]
    private var lastSignature = ""
    private var lastScale: CGFloat = 0
    private var lastCursorSeed: Int32 = Int32.min
    private var lastSeedPollTime: CFTimeInterval = -10
    private var lastCursorPollTime: CFTimeInterval = -10
    private var lastCursorRefreshTime: CFTimeInterval = -10
    private var deferredCursorCheck = false
    private var rapidSeedBurstCount = 0
    private var rapidSeedWindowStart: CFTimeInterval = 0
    private var pollAccum: Double = 0
    private var shown = false
    private var wasTypingHidden = false
    private var wasTypingStepAside = false
    private struct PendingCursorVisual {
        let isArrow: Bool
        let glyph: CachedCursorGlyph?
        let scale: CGFloat
    }

    private var currentHostFrame: CGRect = .zero
    private var pendingHostFrame: CGRect?
    private var pendingCursorVisual: PendingCursorVisual?
    private var hostFrameSetCount = 0
    private var pendingLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var pendingAlpha: CGFloat = 1.0
    private var pendingOrderFront = false
    private var hasPendingLayoutCommit = false
    private var lastPointerPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastAlpha: CGFloat = -1
    private var activeGlyphSize: CGSize = .zero
    private var activeGlyphHotSpot: CGPoint = .zero

    var hostFrameForTest: CGRect { panel?.frame ?? .zero }
    var dotPositionForTest: CGPoint { dotLayer?.position ?? CGPoint(x: CGFloat.nan, y: CGFloat.nan) }
    var hostFrameSetCountForTest: Int { hostFrameSetCount }
    var hasPendingCommitForTest: Bool { hasPendingLayoutCommit }
    var hasPendingHostFrameForTest: Bool { pendingHostFrame != nil }
    var isOccludedBySystemForTest: Bool { occludedBySystem }
    var hasOcclusionObserverForTest: Bool { occlusionObserver != nil }
    var appliedAlphaForTest: CGFloat { panel?.alphaValue ?? -1 }
    var isTypingStepAsideForTest: Bool { wasTypingStepAside }

    init() {
        arrowSignature = Self.computeSignature(of: NSCursor.arrow)
    }

    deinit {
        restore()
    }

    /// 浮窗被系统界面（如控制中心编辑态）遮挡时 0ms 安全交还原生光标并同步透明，防止指针消失或双光标重影
    func handleOcclusionStateChange(isVisible: Bool, occlusionVisible: Bool, applySystemPointer: Bool = true) {
        let blocked = !isVisible || !occlusionVisible
        guard blocked != occludedBySystem else { return }
        occludedBySystem = blocked
        if blocked {
            if let p = panel, lastAlpha != 0.0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                p.alphaValue = 0.0
                CATransaction.commit()
                lastAlpha = 0.0
                pendingAlpha = 0.0
            }
            if applySystemPointer {
                SystemPointer.show()
            }
        } else {
            if shown && lastHideRequested && !wasTypingHidden && !wasTypingStepAside, let p = panel, lastAlpha != 1.0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                p.alphaValue = 1.0
                CATransaction.commit()
                lastAlpha = 1.0
                pendingAlpha = 1.0
            }
            if applySystemPointer && shown && lastHideRequested && !wasTypingStepAside {
                SystemPointer.hide(forceCheck: true)
            }
        }
    }

    private func ensurePanel(hostFrame: CGRect?) -> (OverlayPanelBase, CALayer, CALayer) {
        let targetFrame: CGRect
        if let hf = hostFrame, hf.width > 0, hf.height > 0 {
            targetFrame = hf
        } else {
            targetFrame = NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: Self.panelSide, height: Self.panelSide)
        }

        if let p = panel, let d = dotLayer, let g = glyphLayer {
            if targetFrame != currentHostFrame {
                currentHostFrame = targetFrame
                // 切屏宿主窗 setFrame 推迟至 commitPendingLayerLayout() 事务中与新局部坐标原子落地
                pendingHostFrame = (targetFrame != p.frame) ? targetFrame : nil
                lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
            }
            return (p, d, g)
        }
        let p = OverlayPanelBase(size: targetFrame.size, level: OverlayWindowLevel.pointerLevel, ignoresMouseEvents: true)
        p.setFrame(targetFrame, display: false)
        currentHostFrame = targetFrame
        pendingHostFrame = nil
        pendingCursorVisual = nil
        hostFrameSetCount += 1

        // 零内容透明容器视图：不重写 makeBackingLayer()、不设置 contents，避免分配整屏 backing store
        let view = NSView(frame: CGRect(origin: .zero, size: targetFrame.size))
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "sublayers": NSNull(),
        ]
        p.contentView = view

        let d = CALayer()
        d.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        d.cornerRadius = 4.5
        d.position = CGPoint(x: -100, y: -100)
        d.borderWidth = 1.5
        d.borderColor = NSColor.white.cgColor
        d.backgroundColor = NSColor(white: 0.25, alpha: 0.95).cgColor
        d.shadowOpacity = 0.3
        d.shadowRadius = 1.5
        d.shadowOffset = .zero
        d.shadowPath = CGPath(ellipseIn: d.bounds, transform: nil)
        d.actions = ["hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]

        let g = CALayer()
        g.actions = [
            "hidden": NSNull(),
            "contents": NSNull(),
            "frame": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]
        g.isHidden = true

        view.layer?.addSublayer(d)
        view.layer?.addSublayer(g)

        panel = p
        dotLayer = d
        glyphLayer = g
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        occludedBySystem = false
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: p,
            queue: .main
        ) { [weak self, weak p] _ in
            guard let self, let p else { return }
            self.handleOcclusionStateChange(
                isVisible: p.isVisible,
                occlusionVisible: p.occlusionState.contains(.visible)
            )
        }
        lastSignature = ""
        lastScale = 0
        lastCursorSeed = Int32.min
        pendingLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        pendingAlpha = 1.0
        pendingOrderFront = false
        hasPendingLayoutCommit = false
        lastAlpha = -1
        return (p, d, g)
    }

    private func computeLocalPosition(pointer: CGPoint, screenScale: CGFloat) -> CGPoint {
        let bs = max(1.0, screenScale)
        let ax = (pointer.x * bs).rounded() / bs
        let ay = (pointer.y * bs).rounded() / bs
        return CGPoint(x: ax - currentHostFrame.minX, y: ay - currentHostFrame.minY)
    }

    /// 必须在禁用隐式动画的 `CATransaction` 内调用（供 `OverlayCoordinator` 与 `CatPanel` 同帧原子提交）
    func commitPendingLayerLayout() {
        guard hasPendingLayoutCommit else { return }
        hasPendingLayoutCommit = false
        guard let p = panel, let d = dotLayer, let g = glyphLayer else { return }
        if let hf = pendingHostFrame {
            pendingHostFrame = nil
            hostFrameSetCount += 1
            p.setFrame(hf, display: false)
            p.contentView?.frame = CGRect(origin: .zero, size: hf.size)
            lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        }
        if let vis = pendingCursorVisual {
            pendingCursorVisual = nil
            if vis.isArrow {
                g.contents = nil
                g.isHidden = true
                d.isHidden = false
                activeGlyphSize = .zero
                activeGlyphHotSpot = .zero
            } else if let entry = vis.glyph {
                activeGlyphSize = entry.size
                activeGlyphHotSpot = entry.hotSpot
                g.contents = entry.image
                g.contentsScale = vis.scale
                g.isHidden = false
                d.isHidden = true
            }
            lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        }
        if !pendingLocalPos.x.isNaN && pendingLocalPos != lastAppliedLocalPos {
            lastAppliedLocalPos = pendingLocalPos
            d.position = pendingLocalPos
            if !g.isHidden && activeGlyphSize != .zero {
                g.frame = CGRect(
                    x: pendingLocalPos.x - activeGlyphHotSpot.x,
                    y: pendingLocalPos.y - (activeGlyphSize.height - activeGlyphHotSpot.y),
                    width: activeGlyphSize.width,
                    height: activeGlyphSize.height
                )
            }
        }
        if pendingAlpha != lastAlpha {
            lastAlpha = pendingAlpha
            p.alphaValue = pendingAlpha
        }
        if pendingOrderFront && !shown {
            p.orderFrontRegardless()
            shown = true
            pendingOrderFront = false
        }
    }

    func commitPendingLayerLayoutIfNeeded() {
        guard hasPendingLayoutCommit else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        commitPendingLayerLayout()
        CATransaction.commit()
    }

    /// 尺寸 + 热点 + 图像抽样 FNV-1a 64-bit 哈希，消除多款同尺寸系统光标签名碰撞
    static func computeSignature(of c: NSCursor) -> String {
        let img = c.image
        let sz = img.size
        let hs = c.hotSpot
        var hash: UInt64 = 14695981039346656037
        var rect = CGRect(origin: .zero, size: sz)
        // 固定按 1x 提取代表图像，杜绝合盖/跨 DPI 切换后 arrowSignature 与 currentSystem 永久失配
        if sz.width > 0, sz.height > 0,
           let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: Self.scale1xHints),
           let data = cg.dataProvider?.data {
            let len = CFDataGetLength(data)
            if let ptr = CFDataGetBytePtr(data), len > 0 {
                let step = max(1, len / 128)
                var i = 0
                while i < len {
                    hash ^= UInt64(ptr[i])
                    hash &*= 1099511628211
                    i += step
                }
                hash ^= UInt64(len)
                hash &*= 1099511628211
            }
        }
        return "\(Int(sz.width.rounded()))x\(Int(sz.height.rounded()))@\(Int(hs.x.rounded())),\(Int(hs.y.rounded()))#\(String(hash, radix: 16))"
    }

    /// 供 App 激活/跨屏时立即补检系统光标隐藏状态
    func forceCursorHideCheck() {
        guard shown, !occludedBySystem, !wasTypingStepAside else { return }
        SystemPointer.hide(forceCheck: true)
    }

    static func shouldPollSeed(
        movedDist: CGFloat,
        urgentCheck: Bool,
        deferredCheck: Bool,
        hasSeedFn: Bool,
        now: CFTimeInterval,
        lastSeedPollTime: CFTimeInterval,
        lastCursorPollTime: CFTimeInterval
    ) -> Bool {
        if !urgentCheck && !deferredCheck && movedDist < 0.5 {
            return hasSeedFn && (now - lastCursorPollTime) >= 0.50
        }
        return urgentCheck || (now - lastSeedPollTime) >= 0.065
    }

    func update(
        dt: Double,
        pointer: CGPoint,
        screenFrame: CGRect? = nil,
        screenScale: CGFloat,
        hideRequested: Bool,
        typingHidden: Bool,
        typingStepAside: Bool = false,
        pointerSpeedPtPerSec: Float = 0,
        deferLayerCommit: Bool = false
    ) {
        let shouldHide = hideRequested && SystemPointer.isAvailable
        lastHideRequested = shouldHide
        guard shouldHide else {
            wasTypingHidden = false
            wasTypingStepAside = false
            restore()
            return
        }

        _ = ensurePanel(hostFrame: screenFrame)
        if occludedBySystem, let p = panel, p.isVisible && p.occlusionState.contains(.visible) {
            occludedBySystem = false
        }
        let now = CACurrentMediaTime()

        // 从打字隐藏或侧移放行恢复时立即补检系统光标与刷新语义光标
        let recoveredFromTyping = (wasTypingHidden && !typingHidden) || (wasTypingStepAside && !typingStepAside)
        wasTypingHidden = typingHidden
        wasTypingStepAside = typingStepAside

        let localPos = computeLocalPosition(pointer: pointer, screenScale: screenScale)
        // 遮挡态直接短路：跳过语义光标轮询与任何 SystemPointer.hide，并同步保持透明避免双光标
        if occludedBySystem {
            SystemPointer.show()
            pendingLocalPos = localPos
            pendingAlpha = 0.0
            if !shown { pendingOrderFront = true }
            hasPendingLayoutCommit = true
            if !deferLayerCommit { commitPendingLayerLayoutIfNeeded() }
            return
        }

        if typingHidden {
            SystemPointer.hide(forceCheck: false)
            pendingLocalPos = localPos
            pendingAlpha = 0.0
            if !shown { pendingOrderFront = true }
            hasPendingLayoutCommit = true
            if !deferLayerCommit { commitPendingLayerLayoutIfNeeded() }
            return
        }

        // 打字侧移观看：放行系统原生光标 / I-beam，自绘光标层透明防双光标
        if typingStepAside {
            SystemPointer.show()
            pendingLocalPos = localPos
            pendingAlpha = 0.0
            if !shown { pendingOrderFront = true }
            hasPendingLayoutCommit = true
            if !deferLayerCommit { commitPendingLayerLayoutIfNeeded() }
            return
        }

        SystemPointer.hide(forceCheck: recoveredFromTyping || !shown)

        pendingLocalPos = localPos
        pendingAlpha = 1.0
        if !shown { pendingOrderFront = true }
        hasPendingLayoutCommit = true

        // 严格三级节流：高速甩动 (>350pt/s) 硬阻断不旁路，减速补检；静止仅 0.5s 轻量探测 seed
        let movedDist = lastPointerPos.x.isNaN ? 99.0 : hypot(pointer.x - lastPointerPos.x, pointer.y - lastPointerPos.y)
        lastPointerPos = pointer
        let scaleChanged = abs(screenScale - lastScale) >= 0.01

        if pointerSpeedPtPerSec > 350.0 && !scaleChanged && !recoveredFromTyping {
            deferredCursorCheck = true
            if !deferLayerCommit { commitPendingLayerLayoutIfNeeded() }
            return
        }

        let hasSeedFn = (SystemPointer.cursorSeed != nil)
        let urgentCheck = recoveredFromTyping || scaleChanged
        if Self.shouldPollSeed(
            movedDist: movedDist,
            urgentCheck: urgentCheck,
            deferredCheck: deferredCursorCheck,
            hasSeedFn: hasSeedFn,
            now: now,
            lastSeedPollTime: lastSeedPollTime,
            lastCursorPollTime: lastCursorPollTime
        ) {
            lastSeedPollTime = now
            lastCursorPollTime = now
            deferredCursorCheck = false
            if let seed = SystemPointer.cursorSeed {
                if seed != lastCursorSeed || urgentCheck {
                    if seed != lastCursorSeed {
                        if now - rapidSeedWindowStart > 0.25 {
                            rapidSeedWindowStart = now
                            rapidSeedBurstCount = 1
                        } else {
                            rapidSeedBurstCount += 1
                        }
                    }
                    let minInterval: CFTimeInterval = rapidSeedBurstCount >= 4 ? 0.25 : 0.06
                    if (now - lastCursorRefreshTime) >= minInterval || urgentCheck {
                        let seedChanged = (seed != lastCursorSeed)
                        lastCursorSeed = seed
                        lastCursorRefreshTime = now
                        refreshSemanticCursor(scale: screenScale)
                        if seedChanged { SystemPointer.hide(forceCheck: true) }
                    } else {
                        deferredCursorCheck = true
                    }
                }
            } else {
                pollAccum += dt
                if pollAccum >= 0.15 || urgentCheck {
                    pollAccum = 0
                    lastCursorRefreshTime = now
                    refreshSemanticCursor(scale: screenScale)
                }
            }
        }
        if !deferLayerCommit { commitPendingLayerLayoutIfNeeded() }
    }

    /// 供回归测试校验零内容固定屏宿主窗与子层延迟事务提交（不调用 orderFrontRegardless 或 SystemPointer.hide）
    func updateLayoutForTest(pointer: CGPoint, screenFrame: CGRect, screenScale: CGFloat, deferLayerCommit: Bool) {
        _ = ensurePanel(hostFrame: screenFrame)
        pendingLocalPos = computeLocalPosition(pointer: pointer, screenScale: screenScale)
        pendingAlpha = 1.0
        hasPendingLayoutCommit = true
        if !deferLayerCommit {
            commitPendingLayerLayoutIfNeeded()
        }
    }

    private func refreshSemanticCursor(scale: CGFloat) {
        autoreleasepool {
            if arrowSignature.hasPrefix("0x0@") {
                arrowSignature = Self.computeSignature(of: NSCursor.arrow)
            }
            guard let cur = NSCursor.currentSystem else { return }
            let sz = cur.image.size
            let isMagnifiedArrow = (sz.width > 42.0 || sz.height > 42.0)
            let sig = isMagnifiedArrow ? arrowSignature : Self.computeSignature(of: cur)
            guard sig != lastSignature || abs(scale - lastScale) >= 0.01 else { return }
            lastSignature = sig
            lastScale = scale

            if sig == arrowSignature {
                pendingCursorVisual = PendingCursorVisual(isArrow: true, glyph: nil, scale: scale)
                hasPendingLayoutCommit = true
            } else {
                let cacheKey = "\(sig)@\(Int((scale * 10.0).rounded()))"
                let cached: CachedCursorGlyph?
                if let hit = glyphCache[cacheKey] {
                    cached = hit
                } else {
                    var rect = CGRect(origin: .zero, size: sz)
                    let hints: [NSImageRep.HintKey: Any] = [
                        .ctm: NSAffineTransform(transform: AffineTransform(scale: scale))
                    ]
                    if let cg = cur.image.cgImage(forProposedRect: &rect, context: nil, hints: hints) {
                        if glyphCache.count >= Self.maxCachedGlyphs {
                            glyphCache.removeAll(keepingCapacity: true)
                        }
                        let entry = CachedCursorGlyph(image: cg, size: sz, hotSpot: cur.hotSpot)
                        glyphCache[cacheKey] = entry
                        cached = entry
                    } else {
                        cached = nil
                    }
                }
                if let entry = cached {
                    pendingCursorVisual = PendingCursorVisual(isArrow: false, glyph: entry, scale: scale)
                    hasPendingLayoutCommit = true
                }
            }
        }
    }

    func restore() {
        SystemPointer.show()
        if let obs = occlusionObserver {
            NotificationCenter.default.removeObserver(obs)
            occlusionObserver = nil
        }
        occludedBySystem = false
        lastHideRequested = false
        if let g = glyphLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            g.contents = nil
            CATransaction.commit()
        }
        if let p = panel {
            p.orderOut(nil)
            p.contentView = nil
        }
        panel = nil
        dotLayer = nil
        glyphLayer = nil
        glyphCache.removeAll(keepingCapacity: false)
        shown = false
        wasTypingHidden = false
        lastSignature = ""
        lastScale = 0
        lastCursorSeed = Int32.min
        lastSeedPollTime = -10
        lastCursorPollTime = -10
        lastCursorRefreshTime = -10
        deferredCursorCheck = false
        rapidSeedBurstCount = 0
        rapidSeedWindowStart = 0
        pollAccum = 0
        currentHostFrame = .zero
        pendingHostFrame = nil
        pendingCursorVisual = nil
        hostFrameSetCount = 0
        pendingLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastAppliedLocalPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        pendingAlpha = 1.0
        pendingOrderFront = false
        hasPendingLayoutCommit = false
        lastPointerPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastAlpha = -1
        activeGlyphSize = .zero
        activeGlyphHotSpot = .zero
    }
}
