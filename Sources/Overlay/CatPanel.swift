import AppKit
import Metal
import QuartzCore

/// 紧致透明金属画布视图（重写 makeBackingLayer 直接返回 CAMetalLayer，消除多余父 backing layer 与跨屏 DPI 错位）
final class CatMetalView: NSView {
    let metalLayer = CAMetalLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        // 双缓冲 + 关闭 displaySyncEnabled，由 CADisplayLink 统一节拍（较三缓冲立省 33% 帧缓冲显存）
        metalLayer.maximumDrawableCount = 2
        metalLayer.displaySyncEnabled = false
        // Apple 官方文档：true 为最多等 1s 超时返回 nil，false 为无限死等
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "transform": NSNull(),
        ]
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        return metalLayer
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func syncBackingScale(explicitScale: CGFloat? = nil) {
        let scale = explicitScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let targetSize = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        guard metalLayer.contentsScale != scale || metalLayer.drawableSize != targetSize || metalLayer.frame != bounds else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = targetSize
        CATransaction.commit()
    }

    /// 暂停/锁屏/全屏避让时缩回 1×1 释放 IOSurface 显存，恢复时由 syncBackingScale 自动还原
    func releaseDrawableMemory() {
        let minSize = CGSize(width: 1, height: 1)
        guard metalLayer.drawableSize != minSize else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.drawableSize = minSize
        CATransaction.commit()
    }
}

/// 紧致无边框透明穿透浮窗（重写 constrainFrameRect 阻止 AppKit 推离边缘，os_unfair_lock 保护 `isRenderable` 防拔屏/隐藏卡住 renderQueue）
final class CatPanel: NSPanel {
    let metalView = CatMetalView(frame: .zero)
    private(set) var cachedSize: CGSize
    private var lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var renderLock = os_unfair_lock()
    private var _isRenderable = true

    var isRenderable: Bool {
        os_unfair_lock_lock(&renderLock)
        let ok = _isRenderable
        os_unfair_lock_unlock(&renderLock)
        return ok
    }

    func setRenderable(_ flag: Bool) {
        os_unfair_lock_lock(&renderLock)
        _isRenderable = flag
        os_unfair_lock_unlock(&renderLock)
    }

    init(size: CGSize) {
        self.cachedSize = size
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        sharingType = .none
        level = OverlayWindowLevel.catAndYarnLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        contentView = metalView
        metalView.frame = CGRect(origin: .zero, size: size)
        metalView.syncBackingScale()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func applyContentSize(_ size: CGSize) {
        guard size != cachedSize else { return }
        cachedSize = size
        setContentSize(size)
        metalView.frame = CGRect(origin: .zero, size: size)
        lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    }

    func applyOriginIfNeeded(_ origin: CGPoint) {
        guard origin != lastAppliedOrigin else { return }
        lastAppliedOrigin = origin
        setFrameOrigin(origin)
    }
}
