import AppKit
import CoreGraphics
import Metal

/// 应用层端坐小猫头像加载与离屏渲染辅助（优先读取包内预渲染静态 PNG，暂停态全程零触碰 MetalContext）
enum CatAvatarRenderer {
    static func loadBundledOrRender(
        kind: String,
        coat: CoatId,
        pixelSize: Int,
        pointSize: NSSize,
        highDetail: Bool,
        viewScale: V4
    ) -> NSImage? {
        let resourceName = "avatar_\(kind)_\(coat.rawValue)"
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "png", subdirectory: "Avatars"),
           let img = NSImage(contentsOf: url) {
            img.size = pointSize
            img.isTemplate = false
            return img
        }
        guard let cg = renderIcon(coat: coat, pixelSize: pixelSize, highDetail: highDetail, viewScale: viewScale) else {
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
                pose: CatClips.sit(0),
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
