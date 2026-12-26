import CoreGraphics
import Metal

/// 应用层端坐小猫头像离屏渲染辅助（解耦菜单栏/关于页与底层 Metal 渲染器）
enum CatAvatarRenderer {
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
            return CatRenderer.shared.renderToCGImage(
                frame,
                pixelSize: pixelSize,
                background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            )
        }
    }
}
