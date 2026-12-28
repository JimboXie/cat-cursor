import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 构建期风格 B（猫猫专属暖调）DMG 背景图生成器
/// 仅输出纯净 1320×800 px @ 144 DPI 单张背景（对应 660×400 pt，支持 92% JPEG 瘦身）
/// 用法：swift Scripts/generate_dmg_bg.swift <out_image> [leftX] [centerYFromTop]
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("用法: swift Scripts/generate_dmg_bg.swift <out_image> [leftX] [centerYFromTop]\n", stderr)
    exit(1)
}
let outPath = args[1]

let winW: CGFloat = 660
let contentH: CGFloat = 400
let leftX: CGFloat = args.count >= 3 ? (CGFloat(Double(args[2]) ?? 196)) : 196
let centerYFromTop: CGFloat = args.count >= 4 ? (CGFloat(Double(args[3]) ?? 188)) : 188
let centerY: CGFloat = contentH - centerYFromTop
let midX: CGFloat = winW * 0.5

func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawRadialBlob(_ cg: CGContext, cs: CGColorSpace, center: CGPoint, radius: CGFloat, color: NSColor, midAlpha: CGFloat = 0.55) {
    let c0 = color.cgColor
    let c1 = color.withAlphaComponent(color.alphaComponent * midAlpha).cgColor
    let c2 = color.withAlphaComponent(0.0).cgColor
    guard let grad = CGGradient(colorsSpace: cs, colors: [c0, c1, c2] as CFArray, locations: [0.0, 0.45, 1.0]) else { return }
    cg.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
}

func pingFangFont(weight: String, size: CGFloat) -> NSFont {
    if let f = NSFont(name: "PingFangSC-\(weight)", size: size) { return f }
    return weight == "Semibold" ? .systemFont(ofSize: size, weight: .semibold) : .systemFont(ofSize: size, weight: .medium)
}

func drawCenteredText(_ text: String, centerX: CGFloat, topYFromBottom: CGFloat, font: NSFont, color: NSColor, shadowColor: NSColor? = nil, shadowBlur: CGFloat = 0) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    var attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: style,
    ]
    if let sc = shadowColor {
        let sh = NSShadow()
        sh.shadowColor = sc
        sh.shadowBlurRadius = shadowBlur
        sh.shadowOffset = NSSize(width: 0, height: -0.5)
        attrs[.shadow] = sh
    }
    let str = NSAttributedString(string: text, attributes: attrs)
    let sz = str.size()
    str.draw(in: NSRect(x: centerX - sz.width * 0.5 - 4, y: topYFromBottom - sz.height, width: sz.width + 8, height: sz.height + 2))
}

enum DecoKind { case paw, yarn, star, heart, sparkles, moon }

func drawPawSymbol(_ cg: CGContext, rect: CGRect, color: NSColor) {
    cg.saveGState()
    cg.setFillColor(color.cgColor)
    let cx = rect.midX, cy = rect.midY
    let s = min(rect.width, rect.height) * 0.42
    cg.fillEllipse(in: CGRect(x: cx - s * 0.56, y: cy - s * 0.58, width: s * 1.12, height: s * 0.80))
    let toes: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (-0.62, 0.30, 0.34, 0.42),
        (-0.22, 0.56, 0.34, 0.44),
        ( 0.22, 0.56, 0.34, 0.44),
        ( 0.62, 0.30, 0.34, 0.42),
    ]
    for (ox, oy, rw, rh) in toes {
        cg.saveGState()
        cg.translateBy(x: cx + ox * s, y: cy + oy * s)
        cg.rotate(by: -ox * 0.45)
        cg.fillEllipse(in: CGRect(x: -rw * s * 0.5, y: -rh * s * 0.5, width: rw * s, height: rh * s))
        cg.restoreGState()
    }
    cg.restoreGState()
}

func drawYarnSymbol(_ cg: CGContext, rect: CGRect, color: NSColor, lineColor: NSColor) {
    cg.saveGState()
    let cx = rect.midX, cy = rect.midY
    let r = min(rect.width, rect.height) * 0.31
    cg.setStrokeColor(color.cgColor)
    cg.setLineWidth(max(1.8, r * 0.14))
    cg.setLineCap(.round)
    cg.move(to: CGPoint(x: cx + r * 0.45, y: cy - r * 0.82))
    cg.addCurve(to: CGPoint(x: cx + r * 1.35, y: cy - r * 0.55), control1: CGPoint(x: cx + r * 0.85, y: cy - r * 1.15), control2: CGPoint(x: cx + r * 1.15, y: cy - r * 0.95))
    cg.strokePath()

    let ball = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
    cg.addEllipse(in: ball)
    cg.clip()
    cg.setFillColor(color.cgColor)
    cg.fill(ball)
    cg.setStrokeColor(lineColor.cgColor)
    cg.setLineWidth(max(1.4, r * 0.10))
    for (ang, cnt) in [(0.45, 4), (-0.85, 3)] as [(CGFloat, Int)] {
        cg.saveGState()
        cg.translateBy(x: cx, y: cy)
        cg.rotate(by: ang)
        for i in 0..<cnt {
            let y = -r * 0.45 + CGFloat(i) * (r * 0.30)
            cg.move(to: CGPoint(x: -r * 1.1, y: y - 2))
            cg.addQuadCurve(to: CGPoint(x: r * 1.1, y: y - 2), control: CGPoint(x: 0, y: y + r * 0.38))
            cg.strokePath()
        }
        cg.restoreGState()
    }
    cg.restoreGState()
}

func drawStarSymbol(_ cg: CGContext, rect: CGRect, color: NSColor) {
    cg.saveGState()
    let cx = rect.midX, cy = rect.midY
    let r = min(rect.width, rect.height) * 0.36
    let inner = r * 0.48
    cg.beginPath()
    for i in 0..<10 {
        let ang = CGFloat.pi * 0.5 + CGFloat(i) * CGFloat.pi / 5.0
        let rr = (i % 2 == 0) ? r : inner
        let pt = CGPoint(x: cx + cos(ang) * rr, y: cy + sin(ang) * rr)
        if i == 0 { cg.move(to: pt) } else { cg.addLine(to: pt) }
    }
    cg.closePath()
    cg.setFillColor(color.cgColor)
    cg.fillPath()
    cg.restoreGState()
}

func drawHeartSymbol(_ cg: CGContext, rect: CGRect, color: NSColor) {
    cg.saveGState()
    let cx = rect.midX, cy = rect.midY - rect.height * 0.04
    let s = min(rect.width, rect.height) * 0.30
    cg.beginPath()
    cg.move(to: CGPoint(x: cx, y: cy - s * 0.85))
    cg.addCurve(to: CGPoint(x: cx - s * 1.15, y: cy + s * 0.25), control1: CGPoint(x: cx - s * 0.35, y: cy - s * 0.55), control2: CGPoint(x: cx - s * 1.15, y: cy - s * 0.25))
    cg.addCurve(to: CGPoint(x: cx, y: cy + s * 0.55), control1: CGPoint(x: cx - s * 1.15, y: cy + s * 0.95), control2: CGPoint(x: cx - s * 0.28, y: cy + s * 1.05))
    cg.addCurve(to: CGPoint(x: cx + s * 1.15, y: cy + s * 0.25), control1: CGPoint(x: cx + s * 0.28, y: cy + s * 1.05), control2: CGPoint(x: cx + s * 1.15, y: cy + s * 0.95))
    cg.addCurve(to: CGPoint(x: cx, y: cy - s * 0.85), control1: CGPoint(x: cx + s * 1.15, y: cy - s * 0.25), control2: CGPoint(x: cx + s * 0.35, y: cy - s * 0.55))
    cg.closePath()
    cg.setFillColor(color.cgColor)
    cg.fillPath()
    cg.restoreGState()
}

func drawSparklesSymbol(_ cg: CGContext, rect: CGRect, color: NSColor) {
    func fourPoint(cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let ir = r * 0.24
        cg.beginPath()
        cg.move(to: CGPoint(x: cx, y: cy + r))
        cg.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + ir, y: cy + ir))
        cg.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx + ir, y: cy - ir))
        cg.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - ir, y: cy - ir))
        cg.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx - ir, y: cy + ir))
        cg.closePath()
        cg.setFillColor(color.cgColor)
        cg.fillPath()
    }
    let s = min(rect.width, rect.height)
    fourPoint(cx: rect.midX - s * 0.08, cy: rect.midY - s * 0.04, r: s * 0.28)
    fourPoint(cx: rect.midX + s * 0.22, cy: rect.midY + s * 0.20, r: s * 0.14)
}

func drawDecoCard(_ cg: CGContext, center: CGPoint, side: CGFloat, kind: DecoKind, cardTint: NSColor, borderTint: NSColor, accentA: NSColor, accentB: NSColor) {
    let rect = CGRect(x: center.x - side * 0.5, y: center.y - side * 0.5, width: side, height: side)
    let path = roundedRectPath(rect, radius: side * 0.225)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: hex(0xA67C52, alpha: 0.12).cgColor)
    cg.addPath(path)
    cg.setFillColor(cardTint.cgColor)
    cg.fillPath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(path)
    cg.setStrokeColor(borderTint.cgColor)
    cg.setLineWidth(1.0)
    cg.strokePath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(path)
    cg.clip()
    let inner = rect.insetBy(dx: side * 0.10, dy: side * 0.10)
    switch kind {
    case .paw:
        drawPawSymbol(cg, rect: inner, color: accentA)
    case .yarn:
        drawYarnSymbol(cg, rect: inner, color: accentA, lineColor: accentB)
    case .star:
        drawStarSymbol(cg, rect: inner, color: accentA)
    case .heart:
        drawHeartSymbol(cg, rect: inner, color: accentA)
    case .sparkles:
        drawSparklesSymbol(cg, rect: inner, color: accentA)
    case .moon:
        cg.setFillColor(accentA.cgColor)
        let mc = CGPoint(x: center.x, y: center.y + 8)
        let r: CGFloat = 18
        cg.saveGState()
        cg.translateBy(x: mc.x, y: mc.y)
        cg.rotate(by: -0.35)
        let crescent = CGMutablePath()
        crescent.addArc(center: .zero, radius: r, startAngle: .pi * 0.30, endAngle: .pi * 1.72, clockwise: false)
        crescent.addQuadCurve(to: CGPoint(x: cos(.pi * 0.30) * r, y: sin(.pi * 0.30) * r), control: CGPoint(x: -r * 0.30, y: 0))
        crescent.closeSubpath()
        cg.addPath(crescent)
        cg.fillPath()
        cg.restoreGState()
    }
    cg.restoreGState()
}

func drawIconHalo(_ cg: CGContext, center: CGPoint) {
    let outerSide: CGFloat = 144
    let outerRect = CGRect(x: center.x - outerSide * 0.5, y: center.y - outerSide * 0.5, width: outerSide, height: outerSide)
    cg.saveGState()
    cg.addPath(roundedRectPath(outerRect, radius: 33))
    cg.setFillColor(hex(0xFCE7BD, alpha: 0.28).cgColor)
    cg.fillPath()
    cg.restoreGState()

    let innerSide: CGFloat = 124
    let innerRect = CGRect(x: center.x - innerSide * 0.5, y: center.y - innerSide * 0.5, width: innerSide, height: innerSide)
    let innerPath = roundedRectPath(innerRect, radius: 28)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -5), blur: 16, color: hex(0x8E6A42, alpha: 0.08).cgColor)
    cg.addPath(innerPath)
    cg.setFillColor(hex(0xFFFDF8, alpha: 0.46).cgColor)
    cg.fillPath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(innerPath)
    cg.setStrokeColor(hex(0xF6D99A, alpha: 0.78).cgColor)
    cg.setLineWidth(1.35)
    cg.strokePath()
    cg.restoreGState()
}

func drawDoubleChevron(_ cg: CGContext, cs: CGColorSpace, center: CGPoint) {
    func buildChevron(offsetX: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let x0 = center.x + offsetX - 5.5
        let h: CGFloat = 10.5
        p.move(to: CGPoint(x: x0, y: center.y + h))
        p.addLine(to: CGPoint(x: x0 + 9.8, y: center.y))
        p.addLine(to: CGPoint(x: x0, y: center.y - h))
        return p
    }
    let p1 = buildChevron(offsetX: -7.5)
    let p2 = buildChevron(offsetX: 6.0)
    let cA = hex(0xF0C243).cgColor
    let cB = hex(0xEE8E35).cgColor

    cg.saveGState()
    cg.setShadow(offset: .zero, blur: 10, color: hex(0xF09B38, alpha: 0.42).cgColor)
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setLineWidth(4.8)
    cg.addPath(p1); cg.addPath(p2)
    cg.replacePathWithStrokedPath()
    cg.clip()
    if let grad = CGGradient(colorsSpace: cs, colors: [cA, cB] as CFArray, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(grad, start: CGPoint(x: center.x - 18, y: center.y), end: CGPoint(x: center.x + 18, y: center.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    cg.restoreGState()

    cg.saveGState()
    cg.setLineCap(.round)
    cg.setLineJoin(.round)
    cg.setLineWidth(4.2)
    cg.addPath(p1); cg.addPath(p2)
    cg.replacePathWithStrokedPath()
    cg.clip()
    if let grad = CGGradient(colorsSpace: cs, colors: [cA, cB] as CFArray, locations: [0.0, 1.0]) {
        cg.drawLinearGradient(grad, start: CGPoint(x: center.x - 18, y: center.y), end: CGPoint(x: center.x + 18, y: center.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    cg.restoreGState()
}

func render(scale: CGFloat, to path: String) -> Bool {
    let pw = Int(winW * scale)
    let ph = Int(contentH * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pw,
        pixelsHigh: ph,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: pw * 4,
        bitsPerPixel: 32
    ) else {
        return false
    }
    // 必须在创建 NSGraphicsContext 之前设定逻辑尺寸，否则 2x 画布的 CTM 仍为 1:1 导致只绘制左下角 1/4
    rep.size = NSSize(width: winW, height: contentH)
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep),
          let cs = CGColorSpace(name: CGColorSpace.sRGB) else {
        return false
    }

    let cg = nsCtx.cgContext
    cg.setShouldAntialias(true)
    cg.setAllowsAntialiasing(true)
    cg.interpolationQuality = .high

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let rect = CGRect(x: 0, y: 0, width: winW, height: contentH)
    cg.setFillColor(hex(0xFCF7EE).cgColor)
    cg.fill(rect)

    // 1. 奶白 / 暖杏 / 淡金 / 柔樱 多中心柔光弥散渐变
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 80, y: 380), radius: 430, color: hex(0xFBE4BA, alpha: 0.96), midAlpha: 0.62)
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 90, y: 35), radius: 420, color: hex(0xFAD7B8, alpha: 0.94), midAlpha: 0.58)
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 340, y: 265), radius: 380, color: hex(0xFFFDF8, alpha: 0.92), midAlpha: 0.65)
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 590, y: 365), radius: 380, color: hex(0xFCE8D5, alpha: 0.90), midAlpha: 0.56)
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 600, y: 55), radius: 410, color: hex(0xFAD4DA, alpha: 0.94), midAlpha: 0.60)
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 360, y: 75), radius: 310, color: hex(0xFDF0D5, alpha: 0.72), midAlpha: 0.50)

    // 2. 四周边缘柔焦暖白装饰卡片
    let side: CGFloat = 102
    let cardTint = hex(0xFFFBF3, alpha: 0.56)
    let borderTint = hex(0xFFFFFF, alpha: 0.78)
    let topCards: [(CGFloat, DecoKind, NSColor, NSColor)] = [
        (28, .paw, hex(0xEC9B52, alpha: 0.44), hex(0xF5C99A, alpha: 0.35)),
        (222, .star, hex(0xEAB73C, alpha: 0.48), hex(0xFFF0C2, alpha: 0.42)),
        (442, .sparkles, hex(0xF2A65A, alpha: 0.45), hex(0xFFFFFF, alpha: 0.40)),
        (634, .yarn, hex(0xEAB73C, alpha: 0.52), hex(0xB98717, alpha: 0.34)),
    ]
    for (x, k, a, b) in topCards {
        drawDecoCard(cg, center: CGPoint(x: x, y: 394), side: side, kind: k, cardTint: cardTint, borderTint: borderTint, accentA: a, accentB: b)
    }
    drawDecoCard(cg, center: CGPoint(x: -12, y: 204), side: side, kind: .heart, cardTint: cardTint, borderTint: borderTint, accentA: hex(0xEE8E7E, alpha: 0.42), accentB: hex(0xFFD6CC, alpha: 0.35))
    drawDecoCard(cg, center: CGPoint(x: 672, y: 204), side: side, kind: .paw, cardTint: cardTint, borderTint: borderTint, accentA: hex(0xE9B53A, alpha: 0.44), accentB: hex(0xF6D98B, alpha: 0.35))
    let botCards: [(CGFloat, DecoKind, NSColor, NSColor)] = [
        (28, .yarn, hex(0xEE9848, alpha: 0.48), hex(0xB4520F, alpha: 0.28)),
        (222, .heart, hex(0xF299A0, alpha: 0.45), hex(0xFFFFFF, alpha: 0.40)),
        (442, .moon, hex(0xE5B24C, alpha: 0.46), hex(0xFFF3D6, alpha: 0.35)),
        (634, .star, hex(0xEE8E35, alpha: 0.44), hex(0xFFE0B2, alpha: 0.35)),
    ]
    for (x, k, a, b) in botCards {
        drawDecoCard(cg, center: CGPoint(x: x, y: 6), side: side, kind: k, cardTint: cardTint, borderTint: borderTint, accentA: a, accentB: b)
    }

    // 3. 零散柔焦漂浮小点缀
    drawStarSymbol(cg, rect: CGRect(x: 112, y: 298, width: 20, height: 20), color: hex(0xEAB73C, alpha: 0.34))
    drawHeartSymbol(cg, rect: CGRect(x: 525, y: 294, width: 18, height: 18), color: hex(0xF2979E, alpha: 0.32))
    drawPawSymbol(cg, rect: CGRect(x: 538, y: 92, width: 24, height: 24), color: hex(0xE09C5C, alpha: 0.24))
    drawStarSymbol(cg, rect: CGRect(x: 100, y: 96, width: 16, height: 16), color: hex(0xEE8E35, alpha: 0.28))

    // 中央暖白柔光罩层（退景突出双图标与引导）
    drawRadialBlob(cg, cs: cs, center: CGPoint(x: 330, y: 206), radius: 330, color: hex(0xFFFBF2, alpha: 0.44), midAlpha: 0.30)

    // 4. 左侧暖白淡金玻璃光环底托（真实 Cat Cursor.app 将由 Finder 叠在正中心）
    drawIconHalo(cg, center: CGPoint(x: leftX, y: centerY))

    // 5. 中央发光双右箭头 >> + 中文「拖入安装」
    drawDoubleChevron(cg, cs: cs, center: CGPoint(x: midX, y: centerY + 10))
    drawCenteredText(
        "拖入安装",
        centerX: midX,
        topYFromBottom: centerY - 16,
        font: pingFangFont(weight: "Medium", size: 13.5),
        color: hex(0x4A331E, alpha: 0.88),
        shadowColor: NSColor.white.withAlphaComponent(0.85),
        shadowBlur: 4
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let cgImage = rep.cgImage else {
        fputs("导出背景 CGImage 失败\n", stderr)
        return false
    }
    let lower = path.lowercased()
    let isJPEG = lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg")
    let uti = (isJPEG ? UTType.jpeg.identifier : UTType.png.identifier) as CFString
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, uti, 1, nil) else {
        fputs("创建图像写入器失败: \(path)\n", stderr)
        return false
    }
    var props: [CFString: Any] = [
        kCGImagePropertyDPIWidth: 144.0,
        kCGImagePropertyDPIHeight: 144.0,
    ]
    if isJPEG {
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
    }
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        fputs("写入背景图失败: \(path)\n", stderr)
        return false
    }
    return true
}

guard render(scale: 2.0, to: outPath) else {
    fputs("生成 DMG 背景图失败\n", stderr)
    exit(1)
}
print("已生成 DMG 背景图: \(outPath) (1320x800 @ 144 DPI)")
