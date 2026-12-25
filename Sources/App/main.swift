import AppKit
import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers

/// 离线渲染 8 方向双猫对照验收图（上排 Black cat，下排 Orange striped cat）
private func dumpSheet(to path: String) -> Int32 {
    let cell = 240
    let cols = 8
    let rows = 2
    let totalW = cell * cols
    let totalH = cell * rows

    let solver = SkeletonSolver()
    let frame = SolvedCatFrame()
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let ctx = CGContext(data: nil, width: totalW, height: totalH, bitsPerComponent: 8, bytesPerRow: totalW * 4, space: cs, bitmapInfo: info.rawValue) else {
        fputs("创建输出 CGContext 失败\n", stderr)
        return 1
    }

    // 浅灰底色 #ECECEA（与原网页 #sheet 一致）
    ctx.setFillColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

    let coats: [CoatId] = [.black, .orange]
    // 8 方向：从正前 0° 顺时针每 45°
    for (rowIdx, coatId) in coats.enumerated() {
        for colIdx in 0..<cols {
            let yaw = Float(colIdx) * (.pi / 4.0)
            let pose = CatPose.walkPreview(phase: Float(colIdx) * 0.125, yaw: yaw)
            solver.solve(pose: pose, coat: coatId.config, renderScale: 1.6, highDetail: true, out: frame)
            frame.uniforms.viewScale = V4(78.0, 78.0, 0.0, -30.0)
            if let img = CatRenderer.shared.renderToCGImage(frame, pixelSize: cell) {
                let x = colIdx * cell
                // CGContext 原点在左下角：rowIdx == 0 (black) 画在上方
                let y = (rows - 1 - rowIdx) * cell
                ctx.draw(img, in: CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
    }

    guard let outImg = ctx.makeImage() else {
        fputs("生成拼接图失败\n", stderr)
        return 1
    }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fputs("创建 PNG 输出目标失败: \(path)\n", stderr)
        return 1
    }
    CGImageDestinationAddImage(dest, outImg, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("写入 PNG 失败: \(path)\n", stderr)
        return 1
    }
    print("已导出 8 方向视觉验收图: \(path) (\(totalW)x\(totalH))")
    return 0
}

let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--sheet-dump"), args.count > idx + 1 {
    exit(dumpSheet(to: args[idx + 1]))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
