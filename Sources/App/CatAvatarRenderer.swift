import AppKit
import CoreGraphics
import Metal

/// 应用层端坐小猫头像加载与离屏渲染辅助（优先读取包内预渲染静态 PNG，暂停态全程零触碰 MetalContext）
enum CatAvatarRenderer {
    static func viewScale(kind: String, coat: CoatId) -> V4 {
        let b = coat.config.spec.badge
        let offY = (b.y - 61.0) * 0.5 - 46.0
        if kind == "status" {
            if coat == .black || coat == .orange {
                return V4(42, 42, 0, -48)
            }
            let half = 22.0 / max(0.35, b.scale) * 1.35
            return V4(half, half, 0, offY)
        }
        let halfCard = 22.0 / max(0.35, b.scale) * 1.45
        if kind == "about" {
            return V4(halfCard * 1.05, halfCard * 1.05, 0, offY)
        }
        return V4(halfCard, halfCard, 0, offY)
    }

    static func loadBundledOrRender(
        kind: String,
        coat: CoatId,
        pixelSize: Int,
        pointSize: NSSize,
        highDetail: Bool,
        viewScale: V4? = nil
    ) -> NSImage? {
        let resourceName = "avatar_\(kind)_\(coat.rawValue)"
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "Avatars"),
           let img = NSImage(contentsOf: url) {
            img.size = pointSize
            img.isTemplate = false
            return img
        }
        let resolvedVS = viewScale ?? Self.viewScale(kind: kind, coat: coat)
        guard let cg = renderIcon(coat: coat, pixelSize: pixelSize, highDetail: highDetail, viewScale: resolvedVS) else {
            return nil
        }
        let img = NSImage(cgImage: cg, size: pointSize)
        img.isTemplate = false
        return img
    }

    static func renderIcon(coat: CoatId, pixelSize: Int, highDetail: Bool, viewScale: V4) -> CGImage? {
        autoreleasepool {
            let solver = SkeletonSolver()
            let frame = SolvedCatFrame()
            solver.solve(
                pose: CatClips.sample(.sit, t: 0, animal: coat.speciesId),
                coat: coat.config,
                renderScale: 1.0,
                highDetail: highDetail,
                gridRes: CatRenderer.liveGridRes,
                viewScale: viewScale,
                out: frame
            )
            return CatRenderer.renderToCGImage(
                frame,
                pixelSize: pixelSize,
                background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            )
        }
    }
}
