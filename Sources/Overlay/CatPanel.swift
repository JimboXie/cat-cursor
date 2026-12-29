import AppKit
import QuartzCore

/// 零内容透明容器视图，内部挂载紧致 260×260 `CAMetalLayer` 子层（3 缓冲 + `presentsWithTransaction` 同帧原子提交）
final class CatMetalView: NSView {
    let metalLayer = CAMetalLayer()
    private(set) var canvasSize: CGSize

    init(frame: NSRect, canvasSize: CGSize = .zero) {
        let cs = (canvasSize.width > 0 && canvasSize.height > 0) ? canvasSize : frame.size
        self.canvasSize = cs
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "sublayers": NSNull(),
        ]

        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = true
        metalLayer.displaySyncEnabled = false
        // Apple 官方语义：true 为最多等 1s 返回 nil，false 为无限死等
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.bounds = CGRect(origin: .zero, size: cs)
        metalLayer.position = CGPoint(x: cs.width * 0.5, y: cs.height * 0.5)
        metalLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "transform": NSNull(),
        ]
        layer?.addSublayer(metalLayer)
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func applyCanvasSize(_ size: CGSize, explicitScale: CGFloat? = nil) {
        canvasSize = size
        syncBackingScale(explicitScale: explicitScale)
    }

    /// 缩放时仅提前更新 drawableSize / contentsScale，推迟 `bounds` 修改至下一帧呈递事务原子落地，避免旧图拉伸微闪
    func prepareDrawableSize(_ size: CGSize, explicitScale: CGFloat? = nil) {
        canvasSize = size
        let scale = explicitScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let targetSize = CGSize(width: max(1, (canvasSize.width * scale).rounded()), height: max(1, (canvasSize.height * scale).rounded()))
        guard metalLayer.contentsScale != scale || metalLayer.drawableSize != targetSize else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = targetSize
        CATransaction.commit()
    }

    /// 必须在禁用隐式动画的 `CATransaction` 内调用，与新尺寸贴图 `drawable.present()` 同帧原子更新
    func syncBoundsInTransaction() {
        let targetBounds = CGRect(origin: .zero, size: canvasSize)
        if metalLayer.bounds != targetBounds {
            metalLayer.bounds = targetBounds
        }
    }

    /// 仅更新紧致子层的 bounds / contentsScale / drawableSize，绝不重置 metalLayer.position
    func syncBackingScale(explicitScale: CGFloat? = nil) {
        let scale = explicitScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let targetBounds = CGRect(origin: .zero, size: canvasSize)
        let targetSize = CGSize(width: max(1, (canvasSize.width * scale).rounded()), height: max(1, (canvasSize.height * scale).rounded()))
        guard metalLayer.contentsScale != scale || metalLayer.drawableSize != targetSize || metalLayer.bounds != targetBounds else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.bounds = targetBounds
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

/// 零内容固定容器浮窗（铺满单屏无整屏 backing store，日常移动仅改紧致子层 `position` 并与 Metal 呈递同帧原子提交）
final class CatPanel: OverlayPanelBase {
    let metalView: CatMetalView
    private(set) var cachedSize: CGSize
    private(set) var hostFrame: CGRect
    private let usesScreenHost: Bool
    private var lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    let renderGate = RenderGate(true)

    var isRenderable: Bool {
        renderGate.isOpen
    }

    func setRenderable(_ flag: Bool) {
        renderGate.set(flag)
    }

    init(size: CGSize, screenFrame: CGRect? = nil, initialScale: CGFloat? = nil) {
        self.cachedSize = size
        if let sf = screenFrame {
            self.usesScreenHost = true
            self.hostFrame = sf
            self.metalView = CatMetalView(frame: CGRect(origin: .zero, size: sf.size), canvasSize: size)
            super.init(size: sf.size, level: OverlayWindowLevel.catAndYarnLevel, ignoresMouseEvents: true)
            setFrame(sf, display: false)
        } else {
            self.usesScreenHost = false
            self.hostFrame = CGRect(origin: .zero, size: size)
            self.metalView = CatMetalView(frame: CGRect(origin: .zero, size: size), canvasSize: size)
            super.init(size: size, level: OverlayWindowLevel.catAndYarnLevel, ignoresMouseEvents: true)
        }
        contentView = metalView
        metalView.applyCanvasSize(size, explicitScale: initialScale)
    }

    func applyHostFrame(_ frame: CGRect) {
        guard usesScreenHost, frame != hostFrame else { return }
        hostFrame = frame
        setFrame(frame, display: false)
        metalView.frame = CGRect(origin: .zero, size: frame.size)
        lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    }

    func applyContentSize(_ size: CGSize) {
        guard size != cachedSize else { return }
        cachedSize = size
        if !usesScreenHost {
            setContentSize(size)
            metalView.frame = CGRect(origin: .zero, size: size)
        }
        metalView.applyCanvasSize(size)
        lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    }

    /// 为下一帧原子缩放准备新 drawable 尺寸，推迟 `metalLayer.bounds` 更新至 `applyOriginIfNeeded` 事务内执行
    func prepareContentSizeForNextFrame(_ size: CGSize, explicitScale: CGFloat? = nil) {
        guard size != cachedSize else { return }
        cachedSize = size
        if usesScreenHost {
            metalView.prepareDrawableSize(size, explicitScale: explicitScale)
        } else {
            setContentSize(size)
            metalView.frame = CGRect(origin: .zero, size: size)
            metalView.applyCanvasSize(size, explicitScale: explicitScale)
        }
        lastAppliedOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    }

    /// 必须在禁用隐式动画的 `CATransaction` 内调用，补齐位置未变时的延迟 bounds 原子更新
    func syncPendingBoundsInTransaction() {
        if usesScreenHost {
            metalView.syncBoundsInTransaction()
        }
    }

    /// 屏宿主模式下仅更新紧致子层 bounds/position（不单开事务，供上层与 `drawable.present()` 同帧原子提交）
    func applyOriginIfNeeded(_ globalOrigin: CGPoint) {
        if usesScreenHost {
            metalView.syncBoundsInTransaction()
        }
        guard globalOrigin != lastAppliedOrigin else { return }
        lastAppliedOrigin = globalOrigin
        if usesScreenHost {
            metalView.metalLayer.position = CGPoint(
                x: globalOrigin.x - hostFrame.minX + cachedSize.width * 0.5,
                y: globalOrigin.y - hostFrame.minY + cachedSize.height * 0.5
            )
        } else {
            setFrameOrigin(globalOrigin)
        }
    }
}
