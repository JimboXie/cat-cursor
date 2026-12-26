import AppKit
import os
import QuartzCore

/// 紧致透明金属画布视图（直接返回 CAMetalLayer，销毁/释放时清空 contents 并缩至 1×1）
final class CatMetalView: NSView {
    let metalLayer = CAMetalLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 2
        metalLayer.displaySyncEnabled = false
        // Apple 官方语义：true 为最多等 1s 返回 nil，false 为无限死等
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

    override func makeBackingLayer() -> CALayer { metalLayer }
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

    func releaseDrawableMemory() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contents = nil
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        CATransaction.commit()
    }
}

/// 紧致透明猫主浮窗（使用 OSAllocatedUnfairLock 保护 `isRenderable` 防拔屏/隐藏卡住 renderQueue）
final class CatPanel: OverlayPanelBase {
    let metalView = CatMetalView(frame: .zero)
    private(set) var cachedSize: CGSize
    private var lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private let renderState = OSAllocatedUnfairLock(initialState: true)

    var isRenderable: Bool {
        renderState.withLock { $0 }
    }

    func setRenderable(_ flag: Bool) {
        renderState.withLock { $0 = flag }
    }

    init(size: CGSize, initialScale: CGFloat? = nil) {
        self.cachedSize = size
        super.init(size: size, level: OverlayWindowLevel.catAndYarnLevel, ignoresMouseEvents: true)
        contentView = metalView
        metalView.frame = CGRect(origin: .zero, size: size)
        metalView.syncBackingScale(explicitScale: initialScale)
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
