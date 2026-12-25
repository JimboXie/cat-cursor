import AppKit
import Metal
import QuartzCore

/// 紧致透明金属画布视图（双缓冲 maximumDrawableCount = 2，动态跟随 backingScaleFactor）
final class CatMetalView: NSView {
    let metalLayer = CAMetalLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metalLayer.device = MetalContext.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        // 双缓冲立省 33% 帧缓冲显存
        metalLayer.maximumDrawableCount = 2
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "transform": NSNull(),
        ]
        layer?.addSublayer(metalLayer)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func syncBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let targetSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard metalLayer.frame != bounds || metalLayer.contentsScale != scale || metalLayer.drawableSize != targetSize else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = targetSize
        CATransaction.commit()
    }
}

/// 紧致无边框透明穿透浮窗（固定尺寸仅平移 origin，绝不因缩身动画逐帧重建纹理）
final class CatPanel: NSPanel {
    let metalView = CatMetalView(frame: .zero)

    init(size: CGSize) {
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
        level = NSWindow.Level(rawValue: 2001)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        contentView = metalView
        metalView.frame = CGRect(origin: .zero, size: size)
        metalView.syncBackingScale()
    }
}
