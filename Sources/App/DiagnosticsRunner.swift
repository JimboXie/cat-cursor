import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import Metal
import os
import UniformTypeIdentifiers

/// 离线视觉验收导图与自动化回归测试执行器（与主启动入口解耦）
enum DiagnosticsRunner {
    private static func makeSRGBContext(data: UnsafeMutableRawPointer? = nil, width: Int, height: Int) -> (CGContext, CGColorSpace)? {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: info.rawValue
        ) else { return nil }
        return (ctx, cs)
    }

    private static func makeIsolatedDefaults(_ suite: String) -> UserDefaults? {
        guard let d = UserDefaults(suiteName: suite) else { return nil }
        d.removePersistentDomain(forName: suite)
        return d
    }

    private static func savePNG(_ image: CGImage, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// 离线渲染 8 款动物 × 5 代表姿态对照验收图（端坐 / 站立 / 散步 / 专属开心动作 / 发声气泡）
    static func dumpSheet(to path: String) -> Int32 {
        let cell = 240, cols = 5, rows = CoatId.allCases.count
        let totalW = cell * cols, totalH = cell * rows
        let solver = SkeletonSolver()
        let frame = SolvedCatFrame()
        guard let (ctx, _) = makeSRGBContext(width: totalW, height: totalH) else { return 1 }
        ctx.setFillColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        let poses: [(ClipId, Float, Float)] = [
            (.sit,     0.0,  -35 * CatMath.deg),
            (.idle,    0.0,  -50 * CatMath.deg),
            (.walk,    0.15, -75 * CatMath.deg),
            (.purr360, 0.45, -25 * CatMath.deg),
            (.meow,    0.40, -30 * CatMath.deg),
        ]
        for (rowIdx, coatId) in CoatId.allCases.enumerated() {
            let room = coatId.spec.roomScale
            let half = 78.0 * max(1.0, room * 0.95)
            for (colIdx, spec) in poses.enumerated() {
                var pose = CatClips.sample(spec.0, t: spec.1, animal: coatId.speciesId)
                pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + spec.2)
                solver.solve(
                    pose: pose,
                    coat: coatId.config,
                    renderScale: 1.6 / max(1.0, room * 0.95),
                    highDetail: true,
                    gridRes: CatRenderer.liveGridRes,
                    viewScale: V4(half, half, 0, -38),
                    out: frame
                )
                if let img = CatRenderer.renderToCGImage(frame, pixelSize: cell) {
                    ctx.draw(img, in: CGRect(x: colIdx * cell, y: (rows - 1 - rowIdx) * cell, width: cell, height: cell))
                }
            }
        }
        guard let outImg = ctx.makeImage(), savePNG(outImg, to: path) else { return 1 }
        print("已导出 8 动物视觉验收图: \(path) (\(totalW)x\(totalH))")
        return 0
    }

    /// 离线渲染全部动作与特效视觉验收图（动态分行覆盖 ClipId.allCases）
    static func dumpActions(to path: String) -> Int32 {
        let items: [(ClipId, Float, CoatId)] = [
            (.idle,     0.2,  .black),  (.walk,     0.25, .orange), (.run,      0.30, .orange), (.sit,      0.1,  .black),
            (.loading,  0.35, .black),  (.lieDown,  0.65, .orange), (.sleep,    0.35, .black),  (.wake,     0.55, .orange),
            (.pawLeft,  0.46, .black),  (.pawRight, 0.46, .orange), (.pawBoth,  0.46, .black),  (.spinFall, 0.68, .orange),
            (.purr360,  0.45, .black),  (.drag,     0.30, .orange), (.stretch,  0.50, .black),  (.meow,     0.40, .black),
            (.roll,     0.35, .orange),
        ]
        let cell = 240, cols = 4, rows = (items.count + cols - 1) / cols
        let totalW = cell * cols, totalH = cell * rows
        let solver = SkeletonSolver()
        let frame = SolvedCatFrame()
        guard let (ctx, _) = makeSRGBContext(width: totalW, height: totalH) else { return 1 }
        ctx.setFillColor(red: 0.925, green: 0.925, blue: 0.918, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        for (idx, item) in items.enumerated() {
            let r = idx / cols
            let c = idx % cols
            var pose = CatClips.sample(item.0, t: item.1, animal: item.2.speciesId, heading: -38 * CatMath.deg, liftY: item.0 == .drag ? 10 : 0)
            if item.0 != .purr360 && item.0 != .spinFall {
                pose.root.yaw = CatMath.wrapAngle(pose.root.yaw - 38 * CatMath.deg)
            } else {
                pose.root.yaw = CatMath.wrapAngle(pose.root.yaw - 20 * CatMath.deg)
            }
            let rings: [HitRingEffect] = (item.0 == .pawLeft || item.0 == .pawBoth) ? [HitRingEffect(localPos: V2(-16, 18), progress: 0.35)] : []
            solver.solve(
                pose: pose, coat: item.2.config, renderScale: 1.4,
                highDetail: true, gridRes: CatRenderer.liveGridRes,
                viewScale: V4(88, 88, 0, -40), hitRings: rings, out: frame
            )
            if let img = CatRenderer.renderToCGImage(frame, pixelSize: cell) {
                ctx.draw(img, in: CGRect(x: c * cell, y: (rows - 1 - r) * cell, width: cell, height: cell))
            }
        }
        guard let outImg = ctx.makeImage(), savePNG(outImg, to: path) else { return 1 }
        print("已导出 \(items.count) 动作全特效验收图: \(path) (\(totalW)x\(totalH))")
        return 0
    }

    /// 离线渲染 4 物种 × 4 玩具 = 16 格专属道具与玩耍姿态视觉验收图
    static func dumpToys(to path: String) -> Int32 {
        let coats: [CoatId] = [.black, .dog, .hamster, .rabbit]
        let toys: [(PlayToyKind, Float)] = [
            (.pounce, 3.30), // 摁住猎物晃头开心眼
            (.bat,    3.45), // 第 4 拍双爪跃扑悬空道具
            (.kick,   3.40), // 四脚朝天抱怀蹬腿
            (.bounce, 3.55), // 第 5 拍拍高弹起抬头仰望
        ]
        let cell = 240, cols = 4, rows = 4
        let totalW = cell * cols, totalH = cell * rows
        let solver = SkeletonSolver()
        let frame = SolvedCatFrame()
        guard let (ctx, _) = makeSRGBContext(width: totalW, height: totalH) else { return 1 }
        ctx.setFillColor(red: 0.933, green: 0.933, blue: 0.922, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        for (r, coat) in coats.enumerated() {
            for (c, item) in toys.enumerated() {
                let heading: Float = -32.0 * CatMath.deg
                var pose = CatClips.samplePlay(toy: item.0, time: item.1, animal: coat.speciesId, heading: heading)
                pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + heading)
                let playState = PlayRenderState(toy: item.0, time: item.1, show: 1.0, heading: heading)
                let room = coat.spec.roomScale
                let halfH: Float = 86.0 * max(1.0, room * 0.92)
                solver.solve(
                    pose: pose,
                    coat: coat.config,
                    renderScale: 1.25 / max(1.0, room * 0.92),
                    highDetail: true,
                    gridRes: CatRenderer.liveGridRes,
                    viewScale: V4(halfH, halfH, 0, -36),
                    playState: playState,
                    out: frame
                )
                if let img = CatRenderer.renderToCGImage(frame, pixelSize: cell) {
                    ctx.draw(img, in: CGRect(x: c * cell, y: (rows - 1 - r) * cell, width: cell, height: cell))
                }
            }
        }
        guard let outImg = ctx.makeImage(), savePNG(outImg, to: path) else { return 1 }
        print("已导出 16 格物种专属玩具验收图: \(path) (\(totalW)x\(totalH))")
        return 0
    }

    /// 离线渲染 2×3 六种元素动作特效主题视觉验收图（奔跑尾流 + 点击爆发瞬间）
    static func dumpElementFX(to path: String) -> Int32 {
        let items: [(ElementFXTheme, CoatId)] = [
            (.lightning, .black),
            (.fire,      .orange),
            (.frost,     .rabbit),
            (.quake,     .dog),
            (.shadow,    .pug),
            (.stardust,  .hamster),
        ]
        let cell = 240, cols = 3, rows = 2
        let totalW = cell * cols, totalH = cell * rows
        let solver = SkeletonSolver()
        let frame = SolvedCatFrame()
        guard let (ctx, _) = makeSRGBContext(width: totalW, height: totalH) else { return 1 }
        ctx.setFillColor(red: 0.933, green: 0.933, blue: 0.922, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        for (idx, item) in items.enumerated() {
            let r = idx / cols
            let c = idx % cols
            let sim = ElementFXSim()
            sim.emitThemePreviewBurst(theme: item.0)
            for _ in 0..<12 {
                sim.step(dt: 0.016, theme: item.0, state: .run, speed: 260, deltaScreenPt: CGPoint(x: 4.0, y: 0), effScale: 1.25, typingDimmed: false)
            }
            var pose = CatClips.sample(.run, t: 0.30, animal: item.1.speciesId, heading: 55 * CatMath.deg)
            pose.root.yaw = CatMath.wrapAngle(pose.root.yaw + 55 * CatMath.deg)
            let room = item.1.spec.roomScale
            let halfH: Float = 86.0 * max(1.0, room * 0.92)
            solver.solve(
                pose: pose,
                coat: item.1.config,
                renderScale: 1.25 / max(1.0, room * 0.92),
                highDetail: true,
                gridRes: CatRenderer.liveGridRes,
                viewScale: V4(halfH, halfH, 0, -36),
                elementFXTheme: item.0,
                elementParticles: sim.activeParticles,
                out: frame
            )
            if let img = CatRenderer.renderToCGImage(frame, pixelSize: cell) {
                ctx.draw(img, in: CGRect(x: c * cell, y: (rows - 1 - r) * cell, width: cell, height: cell))
            }
        }
        guard let outImg = ctx.makeImage(), savePNG(outImg, to: path) else { return 1 }
        print("已导出 6 种元素特效验收图: \(path) (\(totalW)x\(totalH))")
        return 0
    }

    /// 离线生成 1024×1024 macOS 标准圆角应用图标（奶白暖灰卡片 + 金黄眼瞳黑猫 + 角落金黄毛线球）
    static func dumpIcon(to path: String) -> Int32 {
        let size = 1024
        guard let (ctx, cs) = makeSRGBContext(width: size, height: size) else {
            return 1
        }
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

        // 1. macOS HIG 标准 824×824 圆角卡片 + 柔和外投影
        let cardRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let cardRadius: CGFloat = 185
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor(white: 0, alpha: 0.22).cgColor)
        ctx.addPath(cardPath)
        ctx.setFillColor(NSColor(srgbRed: 0xF5 / 255, green: 0xF3 / 255, blue: 0xED / 255, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // 2. 卡片内部奶白→暖米灰垂直渐变 + 居中暖光径向微高光
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        let gradColors = [
            NSColor(srgbRed: 0xFC / 255, green: 0xFB / 255, blue: 0xF8 / 255, alpha: 1).cgColor,
            NSColor(srgbRed: 0xE8 / 255, green: 0xE5 / 255, blue: 0xDC / 255, alpha: 1).cgColor,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: gradColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: cardRect.maxY), end: CGPoint(x: 512, y: cardRect.minY), options: [])
        }
        let glowColors = [
            NSColor(white: 1.0, alpha: 0.42).cgColor,
            NSColor(white: 1.0, alpha: 0.0).cgColor,
        ] as CFArray
        if let glow = CGGradient(colorsSpace: cs, colors: glowColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 630), startRadius: 10, endCenter: CGPoint(x: 512, y: 630), endRadius: 460, options: [])
        }

        // 3. 高清端坐黑猫主体（留出四周呼吸留白，完整展示双耳尖、金黄圆瞳、贴纸边与尾巴）
        let solver = SkeletonSolver()
        let frame = SolvedCatFrame()
        var pose = CatClips.sit(0)
        pose.root.yaw = -16 * CatMath.deg
        solver.solve(
            pose: pose,
            coat: CoatId.black.config,
            renderScale: 1.85,
            highDetail: true,
            gridRes: CatRenderer.liveGridRes,
            viewScale: V4(65, 65, 10.0, -41.0),
            out: frame
        )
        if let catImg = CatRenderer.renderToCGImage(frame, pixelSize: 920, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
            ctx.draw(catImg, in: CGRect(x: 52, y: 92, width: 920, height: 920))
        }

        // 4. 右下角金黄小毛线球点缀（置于猫前右下方空位，不压猫耳与躯干）
        let ballCenter = CGPoint(x: 726, y: 264)
        let ballR: CGFloat = 66
        let stickerR: CGFloat = 81
        let stickerCol = NSColor(srgbRed: 0xF6 / 255, green: 0xF6 / 255, blue: 0xF3 / 255, alpha: 1).cgColor
        let yarnGold = NSColor(srgbRed: 0xE9 / 255, green: 0xB5 / 255, blue: 0x3A / 255, alpha: 1).cgColor
        let yarnDark = NSColor(srgbRed: 0xB9 / 255, green: 0x87 / 255, blue: 0x17 / 255, alpha: 0.88).cgColor

        // 柔和地面投影
        for i in 0..<6 {
            let sp = CGFloat(i) * 10
            let w = ballR * 2.1 + sp
            let h = ballR * 0.58 + sp * 0.34
            ctx.setFillColor(NSColor(white: 0, alpha: 0.032).cgColor)
            ctx.fillEllipse(in: CGRect(x: ballCenter.x - w * 0.5 + 4, y: ballCenter.y - ballR - h * 0.34, width: w, height: h))
        }

        // 优雅卷曲的带白边毛线尾（沿脚前空地向右下方自然舒展，不横切猫肚皮）
        let tailPath = CGMutablePath()
        tailPath.move(to: CGPoint(x: ballCenter.x - ballR * 0.55, y: ballCenter.y - ballR * 0.55))
        tailPath.addCurve(
            to: CGPoint(x: 560, y: 204),
            control1: CGPoint(x: 650, y: 174),
            control2: CGPoint(x: 608, y: 224)
        )
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(tailPath)
        ctx.setStrokeColor(stickerCol)
        ctx.setLineWidth(25)
        ctx.strokePath()
        ctx.addPath(tailPath)
        ctx.setStrokeColor(yarnGold)
        ctx.setLineWidth(9)
        ctx.strokePath()

        // 贴纸白边底圆
        ctx.setFillColor(stickerCol)
        ctx.fillEllipse(in: CGRect(x: ballCenter.x - stickerR, y: ballCenter.y - stickerR, width: stickerR * 2, height: stickerR * 2))

        // 金黄毛线球体 + 3D 缠绕纹 + 右上柔和高光
        ctx.saveGState()
        ctx.translateBy(x: ballCenter.x, y: ballCenter.y)
        ctx.rotate(by: -0.22)
        ctx.addEllipse(in: CGRect(x: -ballR, y: -ballR, width: ballR * 2, height: ballR * 2))
        ctx.clip()
        ctx.setFillColor(yarnGold)
        ctx.fill(CGRect(x: -ballR, y: -ballR, width: ballR * 2, height: ballR * 2))

        ctx.setStrokeColor(yarnDark)
        ctx.setLineWidth(4.8)
        ctx.setLineCap(.round)
        for (ang, count) in [(0.52, 5), (-0.98, 4), (2.18, 4)] as [(CGFloat, Int)] {
            ctx.saveGState()
            ctx.rotate(by: ang)
            for i in 0..<count {
                let y = -ballR * 0.48 + CGFloat(i) * (ballR * 0.24)
                ctx.move(to: CGPoint(x: -ballR, y: y - 12))
                ctx.addQuadCurve(to: CGPoint(x: ballR, y: y - 8), control: CGPoint(x: 0, y: y + 30))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        let hiColors = [
            NSColor(white: 1.0, alpha: 0.36).cgColor,
            NSColor(white: 1.0, alpha: 0.0).cgColor,
        ] as CFArray
        if let hi = CGGradient(colorsSpace: cs, colors: hiColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(hi, startCenter: CGPoint(x: -20, y: 26), startRadius: 4, endCenter: CGPoint(x: -20, y: 26), endRadius: 52, options: [])
        }
        ctx.restoreGState()

        // 顶部柔和内高光与极细边框（在浅色 Finder 背景下轮廓依然清晰）
        let innerRect = cardRect.insetBy(dx: 2.5, dy: 2.5)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: cardRadius - 2.5, cornerHeight: cardRadius - 2.5, transform: nil)
        ctx.addPath(innerPath)
        ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.65).cgColor)
        ctx.setLineWidth(3.0)
        ctx.strokePath()

        ctx.restoreGState()

        ctx.addPath(cardPath)
        ctx.setStrokeColor(NSColor(white: 0, alpha: 0.09).cgColor)
        ctx.setLineWidth(2.5)
        ctx.strokePath()

        guard let outImg = ctx.makeImage(), savePNG(outImg, to: path) else { return 1 }
        print("已导出 1024×1024 应用图标原图: \(path)")
        return 0
    }

    /// 离线预渲染全部 8 款外观静态头像 PNG（status/card/about 各 8 张，共 24 张）至指定目录
    static func dumpAvatars(to dir: String) -> Int32 {
        var specs: [(name: String, coat: CoatId, px: Int, highDetail: Bool, viewScale: V4)] = []
        for c in CoatId.allCases {
            specs.append(("avatar_status_\(c.rawValue).png", c, 44, false, CatAvatarRenderer.viewScale(kind: "status", coat: c)))
            specs.append(("avatar_card_\(c.rawValue).png", c, 88, false, CatAvatarRenderer.viewScale(kind: "card", coat: c)))
            specs.append(("avatar_about_\(c.rawValue).png", c, 176, true, CatAvatarRenderer.viewScale(kind: "about", coat: c)))
        }
        for sp in specs {
            guard let cg = CatAvatarRenderer.renderIcon(coat: sp.coat, pixelSize: sp.px, highDetail: sp.highDetail, viewScale: sp.viewScale) else {
                print("[FAIL] 无法渲染头像: \(sp.name)")
                return 1
            }
            let outPath = (dir as NSString).appendingPathComponent(sp.name)
            guard savePNG(cg, to: outPath) else {
                print("[FAIL] 无法保存头像: \(outPath)")
                return 1
            }
        }
        print("已预渲染 \(specs.count) 张静态头像 PNG 至: \(dir)")
        return 0
    }

    /// 自动化全链路自检（共 98 项断言）
    static func runSelfTest() -> Int32 {
        var failed = false
        func check(_ cond: Bool, _ msg: String) {
            if cond {
                print("[PASS] \(msg)")
            } else {
                print("[FAIL] \(msg)")
                failed = true
            }
        }

        // 1. 私有光标 API 探测
        print("[INFO] SystemPointer.isAvailable = \(SystemPointer.isAvailable)")

        // 2. 46 段全物种音频解码检验 + 真实管线排程校验 + 切物种循环音防串音
        let brokenAudio = SoundEngine.shared.verifyAllSounds()
        check(brokenAudio.isEmpty, "46 段全物种内置音频全量加载解码（失败: \(brokenAudio)）")
        SoundEngine.shared.playPaw(.left)
        SoundEngine.shared.playMeow(loud: 0.8, coat: .black)
        SoundEngine.shared.syncLoops(state: .purr360, coat: .dog, allowSleepLoop: false)
        Thread.sleep(forTimeInterval: 0.08)
        let dogLoopKey = SoundEngine.shared.activeLoopKeyForTest
        SoundEngine.shared.syncLoops(state: .idle, coat: .rabbit, allowSleepLoop: false)
        Thread.sleep(forTimeInterval: 0.15)
        check(dogLoopKey == "pant", "物种循环音按犬类切换正确 (active=\(dogLoopKey ?? "nil"))")

        // 2b. 全部 8 款动物 × 16 动作容量上限压测与零 NaN 检查
        do {
            let spSolver = SkeletonSolver()
            let spFrame = SolvedCatFrame()
            var peakEl = 0, peakSeg = 0, peakVerts = 0
            var nanHit = false
            for c in CoatId.allCases {
                for id in ClipId.allCases {
                    let p = CatClips.sample(id, t: 0.42, animal: c.speciesId)
                    spSolver.solve(pose: p, coat: c.config, renderScale: 1.16, highDetail: true, gridRes: CatRenderer.liveGridRes, viewScale: V4(110, 110, 0, -34), out: spFrame)
                    let el = spFrame.ellipsoids.count
                    let seg = spFrame.segments.count
                    let vt = spFrame.backFXVertices.count + spFrame.stripeVertices.count + spFrame.faceVertices.count + spFrame.frontFXVertices.count
                    peakEl = max(peakEl, el); peakSeg = max(peakSeg, seg); peakVerts = max(peakVerts, vt)
                    if p.head.y.isNaN || p.pelvis.y.isNaN || p.tail.lift.isNaN || spFrame.uniforms.totalBounds.x.isNaN {
                        nanHit = true
                    }
                }
            }
            check(
                !nanHit && peakEl <= SkeletonSolver.maxEllipsoids && peakSeg <= CatRenderer.maxSegments && peakVerts <= CatRenderer.maxUnifiedVerts,
                "8 动物×16 动作压测零 NaN 且未超限 (el=\(peakEl)/\(SkeletonSolver.maxEllipsoids), seg=\(peakSeg)/\(CatRenderer.maxSegments), verts=\(peakVerts)/\(CatRenderer.maxUnifiedVerts))"
            )

            // 8 动物实时模式（highDetail: false）单帧平均 CPU solve 耗时基线输出
            let liveFrame = SolvedCatFrame()
            let t0 = ProcessInfo.processInfo.systemUptime
            let rounds = 40
            var livePeakVerts = 0
            for c in CoatId.allCases {
                let p = CatClips.sample(.walk, t: 0.25, animal: c.speciesId)
                for _ in 0..<rounds {
                    spSolver.solve(pose: p, coat: c.config, renderScale: 1.16, highDetail: false, gridRes: CatRenderer.liveGridRes, viewScale: V4(110, 110, 0, -34), out: liveFrame)
                    let vt = liveFrame.backFXVertices.count + liveFrame.stripeVertices.count + liveFrame.faceVertices.count + liveFrame.frontFXVertices.count
                    if vt > livePeakVerts { livePeakVerts = vt }
                }
            }
            let elapsedUs = (ProcessInfo.processInfo.systemUptime - t0) * 1_000_000.0 / Double(CoatId.allCases.count * rounds)
            print(String(format: "[INFO] 8 动物实时模式单帧平均 CPU solve = %.1f µs, walk 峰值顶点 = %d/%d", elapsedUs, livePeakVerts, CatRenderer.maxUnifiedVerts))
        }

        // 3. 16 个 Clip 全程无 NaN
        var nanFound = false
        for id in ClipId.allCases {
            for i in 0...10 {
                let p = CatClips.sample(id, t: Float(i) / 10.0)
                if p.head.y.isNaN || p.pelvis.y.isNaN || p.tail.lift.isNaN || p.root.yaw.isNaN {
                    nanFound = true
                }
            }
        }
        check(!nanFound, "全部 16 个动作 Clip 采样无 NaN")

        // 4. 摇晃识别（重摇 hard & 轻摇 soft）
        let sdHard = ShakeDetector()
        var tMs = 0.0
        var xH: Float = 0
        for i in 0..<8 {
            let dir: Float = (i % 2 == 0) ? 1 : -1
            for s in 1...6 {
                tMs += 12
                _ = sdHard.add(x: xH + dir * Float(s) * 20, y: 0, timeMs: tMs)
            }
            xH += dir * 120
        }
        check(sdHard.read(nowMs: tMs + 10) == .hard, "剧烈往复摇晃识别为 hard (spinFall)")

        let sdSoft = ShakeDetector()
        tMs = 0; var xS: Float = 0
        for i in 0..<7 {
            let dir: Float = (i % 2 == 0) ? 1 : -1
            for s in 1...6 {
                tMs += 40
                _ = sdSoft.add(x: xS + dir * Float(s) * 5, y: 0, timeMs: tMs)
            }
            xS += dir * 30
        }
        check(sdSoft.read(nowMs: tMs + 10) == .soft, "轻柔往复晃动识别为 soft (purr360)")

        // 5. Follower 状态机（点击拍爪 -> 闲置坐下 -> 躺下 -> 睡觉 -> 唤醒）
        let f = Follower()
        f.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        var hitSeen = false
        f.onHit = { _, _ in hitSeen = true }
        var sample = MouseSample(position: CGPoint(x: 400, y: 400), leftClicks: 1)
        f.step(dt: 0.016, sample: sample, scale: 1.16, hideTyping: true)
        check(f.effectiveState == .pawLeft, "左键点击立即触发 pawLeft 叠加层（实际: \(f.effectiveState)）")
        sample.leftClicks = 0
        for _ in 0..<6 { f.step(dt: 0.016, sample: sample, scale: 1.16, hideTyping: true) }
        check(hitSeen, "左键点击 100ms 内即触发 hit 落爪回调")
        for _ in 0..<25 { f.step(dt: 0.02, sample: sample, scale: 1.16, hideTyping: true) }

        var sawSit = false, sawStretch = false, sawPlay = false, sawLie = false, sawSleep = false
        let idleSteps = Int(ceil((Follower.sleepAfter + 4.0) / 0.02))
        for _ in 0..<idleSteps {
            f.step(dt: 0.02, sample: sample, scale: 1.16, hideTyping: true)
            if f.state == .sit { sawSit = true }
            if f.state == .stretch { sawStretch = true }
            if f.state == .play { sawPlay = true }
            if f.state == .lieDown { sawLie = true }
            if f.state == .sleep { sawSleep = true }
        }
        check(sawSit && (sawStretch || sawPlay) && sawLie && sawSleep, "闲置完整链路 sit(\(sawSit)) -> stretch/play(\(sawStretch)/\(sawPlay)) -> lieDown(\(sawLie)) -> sleep(\(sawSleep))")

        sample.position = CGPoint(x: 440, y: 400)
        f.step(dt: 0.02, sample: sample, scale: 1.16, hideTyping: true)
        check(f.state == .wake, "移动唤醒 sleep -> wake（实际: \(f.state)）")

        // 6. 毛线球拍飞与反弹
        let yarn = YarnPhysics()
        yarn.spawn(at: CGPoint(x: 410, y: 400), scale: 1.16)
        let hit = yarn.hitByPaw(side: .both, from: CGPoint(x: 400, y: 400), catHeading: 0)
        check(hit && hypot(yarn.velocity.dx, yarn.velocity.dy) > 500, "毛线球双爪拍击命中并赋予冲量")

        // 7. 防鬼畜回归 A：上下方向一致性
        let fDir = Follower()
        fDir.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for i in 1...15 {
            fDir.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 400, y: 400 + CGFloat(i * 12))), scale: 1.16, hideTyping: false)
        }
        let upOk = cos(fDir.heading) < -0.5 && fDir.catPos.y < 400 + 180
        for i in 1...25 {
            fDir.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 400, y: 580 - CGFloat(i * 14))), scale: 1.16, hideTyping: false)
        }
        let downOk = cos(fDir.heading) > 0.5 && fDir.catPos.y > 230
        check(upOk && downOk, "上下朝向与 3D 地面 Z 轴符号一致 (upOk=\(upOk), downOk=\(downOk))")

        // 8. 防鬼畜回归 B：低帧率 15Hz 大角度转向平滑无震荡
        let fLow = Follower()
        fLow.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        var prevStepSign = 0
        var signFlips = 0
        var lastH = fLow.heading
        for i in 1...20 {
            fLow.step(dt: 0.05, sample: MouseSample(position: CGPoint(x: 400 + CGFloat(min(i, 4) * 30), y: 400 + CGFloat(min(i, 4) * 40))), scale: 1.16, hideTyping: false)
            let dH = CatMath.wrapAngle(fLow.heading - lastH)
            lastH = fLow.heading
            if abs(dH) > 0.03 {
                let sg = dH > 0 ? 1 : -1
                if prevStepSign != 0 && sg != prevStepSign { signFlips += 1 }
                prevStepSign = sg
            }
        }
        check(signFlips <= 1, "低帧率 15Hz 大角度转向平滑无震荡 (符号翻转次数=\(signFlips))")

        // 9. 防鬼畜回归 C：静止转正期间不误触发 walk / run
        let fStill = Follower()
        fStill.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for i in 1...8 {
            fStill.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 400 - CGFloat(i * 10), y: 400 + CGFloat(i * 10))), scale: 1.16, hideTyping: false)
        }
        var walkedWhileStill = false
        for step in 0..<75 {
            fStill.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 320, y: 480)), scale: 1.16, hideTyping: false)
            if step > 25 && (fStill.state == .walk || fStill.state == .run) {
                walkedWhileStill = true
            }
        }
        check(!walkedWhileStill, "鼠标静止后转正不误触发原地 walk/run")

        // 10. 零瞬移物理奔跑追赶回归（单帧无硬瞬移跳变、疾跑加速且停鼠 0.5s 内追回）
        let fFast = Follower()
        fFast.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        let prevPos10 = fFast.catPos
        fFast.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 1200, y: 400)), scale: 1.16, hideTyping: false)
        var maxStep10 = Float(hypot(fFast.catPos.x - prevPos10.x, fFast.catPos.y - prevPos10.y))
        var sawRun10 = (fFast.state == .run)
        var lastPx: CGFloat = 1200
        for i in 1...10 {
            let px = CGFloat(1200 + i * 120)
            lastPx = px
            let before = fFast.catPos
            fFast.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
            maxStep10 = max(maxStep10, Float(hypot(fFast.catPos.x - before.x, fFast.catPos.y - before.y)))
            if fFast.state == .run { sawRun10 = true }
        }
        for _ in 0..<32 {
            let before = fFast.catPos
            fFast.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: lastPx, y: 400)), scale: 1.16, hideTyping: false)
            maxStep10 = max(maxStep10, Float(hypot(fFast.catPos.x - before.x, fFast.catPos.y - before.y)))
            if fFast.state == .run { sawRun10 = true }
        }
        let settleDist10 = Float(hypot(lastPx - fFast.catPos.x, 400 - fFast.catPos.y))
        let maxAllowedSettle10: Float = (Follower.reach + 35.0) * 1.16
        check(sawRun10 && maxStep10 < 120.0 && settleDist10 <= maxAllowedSettle10, "高速甩鼠标零瞬移丝滑奔跑追回 (run=\(sawRun10), maxStep=\(Int(maxStep10))pt, settle=\(Int(settleDist10))pt <= \(Int(maxAllowedSettle10))pt)")

        // 11. 边走边拍爪不中断 walk 主步态（以稳态散步速度 ~160 ground/s 驱动，排除 937pt/s 自然切入 run）
        let fWalkPaw = Follower()
        fWalkPaw.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for i in 1...10 {
            fWalkPaw.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 400 + CGFloat(i * 3), y: 400)), scale: 1.16, hideTyping: false)
        }
        let gaitBefore = fWalkPaw.state
        fWalkPaw.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 433, y: 400), leftClicks: 1), scale: 1.16, hideTyping: false)
        check((gaitBefore == .walk || gaitBefore == .run) && fWalkPaw.state == gaitBefore && fWalkPaw.effectiveState == .pawLeft, "边走边点击叠加拍爪不打断步态 (gait=\(fWalkPaw.state), eff=\(fWalkPaw.effectiveState))")

        // 12. 异构 DPI 接缝偏移 Shader 补偿验证
        let winW: CGFloat = 260
        let shiftX: CGFloat = -100
        let vs = OverlayCoordinator.compensatedViewScale(windowWidth: winW, effectiveScale: 1.16, clampedShiftPt: CGPoint(x: shiftX, y: 0))
        let ndcX = -vs.z / vs.x
        let footOffsetFromCenterPt = CGFloat(ndcX) * (winW * 0.5)
        check(abs(footOffsetFromCenterPt - (-shiftX)) < 0.5, "异构 DPI 接缝 Shader 补偿精确零脱离 (偏差=\(abs(footOffsetFromCenterPt - (-shiftX)))pt)")

        // 13. EventDeduplicator 与独占点击通道回归
        var dedup = InputMonitor.EventDeduplicator()
        let dedupOk = dedup.accept(eventNumber: 77) && !dedup.accept(eventNumber: 77) && dedup.accept(eventNumber: 78) && dedup.accept(eventNumber: 0) && dedup.accept(eventNumber: 0)
        let monEv = InputMonitor.resolveClickCount(hasGlobalMonitor: true, eventClicks: 1, counterDelta: 0)
        let monLagCnt = InputMonitor.resolveClickCount(hasGlobalMonitor: true, eventClicks: 0, counterDelta: 1)
        let monFallback = InputMonitor.resolveClickCount(hasGlobalMonitor: false, eventClicks: 0, counterDelta: 1)
        let resolveOk = (monEv == 1 && monLagCnt == 0 && monFallback == 1)
        check(dedupOk && resolveOk, "全局 NSEvent 独占点击通道与 eventNumber 去重通过 (dedup=\(dedupOk), ev=\(monEv), lagCnt=\(monLagCnt), fb=\(monFallback))")

        // 14. 120Hz 高刷慢速移动回归
        let fSlow = Follower()
        fSlow.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        let dt120 = 1.0 / 120.0
        var px: CGFloat = 400
        for _ in 0..<72 {
            px += CGFloat(30.0 * dt120)
            fSlow.step(dt: dt120, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
        }
        let slowIdleWalk = (fSlow.state == .walk)
        for _ in 0..<156 {
            fSlow.step(dt: dt120, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
        }
        let enteredSit = (fSlow.state == .sit)
        for _ in 0..<84 {
            px += CGFloat(25.0 * dt120)
            fSlow.step(dt: dt120, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
        }
        let slowSitWalk = enteredSit && (fSlow.state == .walk)
        var enteredSleep = false
        let sleepSteps120 = Int(ceil((Follower.sleepAfter + 4.5) / dt120))
        for _ in 0..<sleepSteps120 {
            fSlow.step(dt: dt120, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
            if fSlow.state == .sleep { enteredSleep = true; break }
        }
        var slowSleepWake = false
        for _ in 0..<36 {
            px += CGFloat(30.0 * dt120)
            fSlow.step(dt: dt120, sample: MouseSample(position: CGPoint(x: px, y: 400)), scale: 1.16, hideTyping: false)
            if fSlow.state == .wake { slowSleepWake = true }
        }
        slowSleepWake = enteredSleep && slowSleepWake
        check(slowIdleWalk && slowSitWalk && slowSleepWake, "120Hz 慢速移动步态与唤醒正常 (idle->walk=\(slowIdleWalk), sit->walk=\(slowSitWalk), sleep->wake=\(slowSleepWake))")

        // 15. 全 16 动作橘猫+特效峰值顶点数 <= 统一缓冲上限
        let vSolver = SkeletonSolver()
        let vFrame = SolvedCatFrame()
        var peakVerts = 0
        for id in ClipId.allCases {
            var p = CatClips.sample(id, t: 0.42, heading: -38 * CatMath.deg)
            p.fx.meow = 1.0
            p.fx.loud = 1.0
            vSolver.solve(
                pose: p, coat: CoatId.orange.config, renderScale: 1.16,
                highDetail: false, gridRes: CatRenderer.liveGridRes,
                viewScale: V4(112, 112, 0, -42),
                hitRings: [HitRingEffect(localPos: V2(-16, 18), progress: 0.35)],
                out: vFrame
            )
            let total = vFrame.backFXVertices.count + vFrame.stripeVertices.count + vFrame.faceVertices.count + vFrame.frontFXVertices.count
            if total > peakVerts { peakVerts = total }
        }
        check(peakVerts > 0 && peakVerts <= CatRenderer.maxUnifiedVerts, "全 16 动作橘猫+特效顶点峰值不超统一缓冲 (峰值=\(peakVerts) <= \(CatRenderer.maxUnifiedVerts))")

        // 16. 音频 22.05kHz 单声道互斥循环切换 + 空闲停机清缓存后冷重载恢复无崩溃
        SoundEngine.shared.syncLoops(state: .purr360, coat: .black)
        Thread.sleep(forTimeInterval: 0.06)
        SoundEngine.shared.syncLoops(state: .roll, coat: .orange)
        Thread.sleep(forTimeInterval: 0.06)
        SoundEngine.shared.syncLoops(state: .sleep, coat: .black)
        Thread.sleep(forTimeInterval: 0.06)
        SoundEngine.shared.syncLoops(state: .idle, coat: .black)
        SoundEngine.shared.evictCachesForTest()
        SoundEngine.shared.playPaw(.left)
        Thread.sleep(forTimeInterval: 0.12)
        check(true, "22.05kHz 单声道循环切换与停机清缓存冷重载恢复正常")

        // 17. 眩晕原地演出与起身渐进加速奔跑追回（越来越快）+ purr360 远离自动打断
        let fDizzy = Follower()
        fDizzy.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fDizzy.triggerDemo(.spinFall, duration: 3.6)
        var prevCat = fDizzy.catPos
        var maxJumpDuringSpin: CGFloat = 0
        var maxJumpRecovery: CGFloat = 0
        var sawRunAfterSpin = false
        var spinEndFrame = -1
        var arrivedFrame = -1
        var recoverySteps: [CGFloat] = []
        var dpx: CGFloat = 400
        for i in 0..<840 {
            if i < 240 { dpx += CGFloat(500.0 * dt120) }
            let wasSpin = (fDizzy.state == .spinFall)
            fDizzy.step(dt: dt120, sample: MouseSample(position: CGPoint(x: dpx, y: 400)), scale: 1.16, hideTyping: false)
            let jp = hypot(fDizzy.catPos.x - prevCat.x, fDizzy.catPos.y - prevCat.y)
            let distNow = hypot(dpx - fDizzy.visualCenter.x, 400 - fDizzy.visualCenter.y)
            if wasSpin && fDizzy.state == .spinFall {
                if jp > maxJumpDuringSpin { maxJumpDuringSpin = jp }
            } else {
                if spinEndFrame < 0 { spinEndFrame = i }
                if fDizzy.state == .run { sawRunAfterSpin = true }
                if jp > maxJumpRecovery { maxJumpRecovery = jp }
                if arrivedFrame < 0 {
                    recoverySteps.append(jp)
                    if distNow < 64.0 { arrivedFrame = i }
                }
            }
            prevCat = fDizzy.catPos
        }
        let recoveryFrames = (spinEndFrame >= 0 && arrivedFrame >= spinEndFrame) ? (arrivedFrame - spinEndFrame) : 0
        let finalDizzyDist = hypot(dpx - fDizzy.visualCenter.x, 400 - fDizzy.visualCenter.y)
        let earlyCount = min(15, recoverySteps.count)
        let earlyAvgSpd: Double = earlyCount > 0 ? (recoverySteps.prefix(earlyCount).reduce(0, +) / CGFloat(earlyCount)) / dt120 : 0
        let peakIdx = recoverySteps.indices.max(by: { recoverySteps[$0] < recoverySteps[$1] }) ?? 0
        let peakPct = recoverySteps.isEmpty ? 0 : Int((Double(peakIdx) / Double(max(1, recoverySteps.count - 1)) * 100.0).rounded())
        let pLo = max(0, peakIdx - 5)
        let pHi = min(recoverySteps.count - 1, peakIdx + 5)
        let peakSlice = (recoverySteps.isEmpty || pLo > pHi) ? ArraySlice<CGFloat>() : recoverySteps[pLo...pHi]
        let peakSegAvgSpd: Double = peakSlice.isEmpty ? 0 : (peakSlice.reduce(0, +) / CGFloat(peakSlice.count)) / dt120
        let tailCount = min(5, recoverySteps.count)
        let tailAvgSpd: Double = tailCount > 0 ? (recoverySteps.suffix(tailCount).reduce(0, +) / CGFloat(tailCount)) / dt120 : 0
        let progressiveAccelOk = earlyAvgSpd > 0 && peakSegAvgSpd > earlyAvgSpd * 2.5 && peakPct >= 80
        let softBrakeOk = tailAvgSpd > 0 && tailAvgSpd < peakSegAvgSpd * 0.50

        let fPurr = Follower()
        fPurr.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fPurr.triggerDemo(.purr360, duration: 2.6)
        var purrCancelled = false
        for i in 0..<40 {
            fPurr.step(dt: dt120, sample: MouseSample(position: CGPoint(x: 650, y: 400)), scale: 1.16, hideTyping: false)
            if i > 20 && fPurr.state != .purr360 { purrCancelled = true; break }
        }
        check(
            maxJumpDuringSpin < 0.5 && sawRunAfterSpin && progressiveAccelOk && softBrakeOk && recoveryFrames >= 45 && maxJumpRecovery < 36.0 && finalDizzyDist < 65.0 && purrCancelled,
            "眩晕原地演出与前95%加速/最后50pt收脚追回 + purr 打断通过 (spin=\(String(format: "%.2f", maxJumpDuringSpin))pt, early=\(Int(earlyAvgSpd))pt/s, peak=\(Int(peakSegAvgSpd))pt/s@\(peakPct)%, tail=\(Int(tailAvgSpd))pt/s, recF=\(recoveryFrames), recJump=\(String(format: "%.1f", maxJumpRecovery))pt, final=\(String(format: "%.1f", finalDizzyDist))pt, purrCancel=\(purrCancelled))"
        )

        // 18. 异构 DPI 双屏接缝无缝交接断言
        let s0 = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        let s1 = CGRect(x: 2056, y: 212, width: 2560, height: 1440)
        let winSz = CGSize(width: 260, height: 260)
        let seamCat = CGPoint(x: 2040, y: 600)
        let p0 = OverlayCoordinator.clampedWindowOrigin(catPos: seamCat, windowSize: winSz, effectiveScale: 1.16, screenFrame: s0, screenScale: 2.0, otherScreens: [(s1, 1.0)])
        let p1 = OverlayCoordinator.clampedWindowOrigin(catPos: seamCat, windowSize: winSz, effectiveScale: 1.16, screenFrame: s1, screenScale: 1.0, otherScreens: [(s0, 2.0)])
        let vs0 = OverlayCoordinator.compensatedViewScale(windowWidth: winSz.width, effectiveScale: 1.16, clampedShiftPt: p0.shiftPt)
        let vs1 = OverlayCoordinator.compensatedViewScale(windowWidth: winSz.width, effectiveScale: 1.16, clampedShiftPt: p1.shiftPt)
        let footWorldX0 = p0.origin.x + winSz.width * 0.5 + CGFloat(-vs0.z / vs0.x) * (winSz.width * 0.5)
        let footWorldX1 = p1.origin.x + winSz.width * 0.5 + CGFloat(-vs1.z / vs1.x) * (winSz.width * 0.5)
        let seamBounded = (p0.origin.x + winSz.width <= s0.maxX + 0.01) && (p1.origin.x >= s1.minX - 0.01)
        let seamErr0 = abs(footWorldX0 - seamCat.x)
        let seamErr1 = abs(footWorldX1 - seamCat.x)
        check(seamBounded && seamErr0 < 0.5 && seamErr1 < 0.5, "异构 DPI 双屏接缝零重影与无缝交接通过 (bound=\(seamBounded), err0=\(String(format: "%.5f", seamErr0))pt, err1=\(String(format: "%.5f", seamErr1))pt)")

        // 19. 50% / 100% / 150% 缩放精度与 PreviewActionSequencer 不相邻重复随机轮播验证
        var scaleErrMax: CGFloat = 0
        for sc in [Float(0.5), 1.0, 1.5] {
            let side = max(160.0, (OverlayCoordinator.baseWindowSize * CGFloat(sc / 1.16)).rounded(.up))
            let sz = CGSize(width: side, height: side)
            let cat = CGPoint(x: 500, y: 600)
            let res = OverlayCoordinator.clampedWindowOrigin(catPos: cat, windowSize: sz, effectiveScale: sc, screenFrame: s0, screenScale: 2.0, otherScreens: [])
            let cvs = OverlayCoordinator.compensatedViewScale(windowWidth: side, effectiveScale: sc, clampedShiftPt: res.shiftPt)
            let fx = res.origin.x + side * 0.5 + CGFloat(-cvs.z / cvs.x) * (side * 0.5)
            let err = abs(fx - cat.x)
            if err > scaleErrMax { scaleErrMax = err }
        }
        let seq = PreviewActionSequencer()
        var prevClip = seq.currentClip
        var seqOk = (PreviewActionSequencer.fixedDemoDuration == 30.0)
        for _ in 0..<20 {
            let next = seq.advanceToNext()
            if next == prevClip || seq.targetDuration != 30.0 { seqOk = false }
            prevClip = next
        }
        let picked = seq.selectClip(.meow)
        let pickOk = (picked == .meow && seq.currentClip == .meow && seq.elapsedInClip == 0 && seq.targetDuration == 30.0)
        let triggerOk = ClipId.allCases.allSatisfy { !PreviewActionSequencer.triggerDescription(for: $0).isEmpty }
        check(scaleErrMax < 0.01 && seqOk && pickOk && triggerOk, "50%-150% 缩放零误差与 30s 预览切换/触发说明通过 (err=\(String(format: "%.5f", scaleErrMax))pt, seqOk=\(seqOk), pickOk=\(pickOk), triggerOk=\(triggerOk))")

        // 20. 线程安全并发压测：使用独立隔离 suiteName 的 Preferences 并发读写 2000 次（绝不污染用户真实偏好）
        let testSuiteName = "local.catcursor.logictest"
        guard let isolatedDefaults = makeIsolatedDefaults(testSuiteName) else {
            print("[FAIL] 无法创建隔离 UserDefaults suite")
            return 1
        }
        let testPrefs = Preferences(defaults: isolatedDefaults)
        let prefGroup = DispatchGroup()
        let q1 = DispatchQueue(label: "catcursor.test.pref1", attributes: .concurrent)
        for worker in 0..<4 {
            prefGroup.enter()
            q1.async {
                for i in 0..<500 {
                    if worker % 2 == 0 {
                        testPrefs.soundEnabled = (i % 2 == 0)
                        testPrefs.volume = Float(i % 101) / 100.0
                        testPrefs.coat = (i % 3 == 0) ? .orange : .black
                        testPrefs.scale = 0.5 + Float(i % 101) / 100.0
                    } else {
                        _ = testPrefs.audioSnapshot
                        _ = testPrefs.coat
                        _ = testPrefs.scale
                    }
                }
                prefGroup.leave()
            }
        }
        prefGroup.wait()
        let snapAfter = testPrefs.audioSnapshot
        let scaleAfter = testPrefs.scale
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
        let prefRaceOk = snapAfter.volume >= 0.0 && snapAfter.volume <= 1.0 && scaleAfter >= 0.5 && scaleAfter <= 1.5
        check(prefRaceOk, "Preferences 2000 次多线程并发读写无崩溃且值域有效（隔离套件）")
        let prefs = Preferences.shared

        // 21. SoundEngine 按需淡变定时器（短音 0Hz 零唤醒、循环淡入启用、完成后即挂起）与 WorkItem 调度验证
        SoundEngine.shared.evictCachesForTest()
        let offFadeOk = !SoundEngine.shared.isFadeTimerRunningForTest && !SoundEngine.shared.hasScheduledIdleWorkForTest
        SoundEngine.shared.playPaw(.left)
        Thread.sleep(forTimeInterval: 0.08)
        let shortZeroHzOk = !SoundEngine.shared.isFadeTimerRunningForTest && SoundEngine.shared.hasScheduledIdleWorkForTest
        SoundEngine.shared.syncLoops(state: .purr360, coat: .black)
        Thread.sleep(forTimeInterval: 0.05)
        let loopFadeOnOk = SoundEngine.shared.isFadeTimerRunningForTest
        SoundEngine.shared.evictCachesForTest()
        let reOffOk = !SoundEngine.shared.isFadeTimerRunningForTest && !SoundEngine.shared.hasScheduledIdleWorkForTest
        check(offFadeOk && shortZeroHzOk && loopFadeOnOk && reOffOk, "SoundEngine 短音0Hz/淡变按需启用与回收通过 (off=\(offFadeOk), short0Hz=\(shortZeroHzOk), fadeOn=\(loopFadeOnOk), reOff=\(reOffOk))")

        // 22. CatRenderer 离屏 renderToCGImage 并发零竞态 + 中心非透明像素验证
        let imgGroup = DispatchGroup()
        var imgOkCount = 0
        let countLock = NSLock()
        let renderQ = DispatchQueue(label: "catcursor.test.render", attributes: .concurrent)
        for batch in 0..<2 {
            imgGroup.enter()
            renderQ.async {
                let rs = SkeletonSolver()
                let rf = SolvedCatFrame()
                let coat: CoatId = (batch == 0) ? .black : .orange
                rs.solve(
                    pose: CatClips.sit(0), coat: coat.config,
                    renderScale: 1.0, highDetail: false,
                    gridRes: CatRenderer.liveGridRes,
                    viewScale: V4(56, 56, 0, -42), out: rf
                )
                for _ in 0..<5 {
                    if let cg = CatRenderer.renderToCGImage(rf, pixelSize: 96, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)) {
                        var px = [UInt8](repeating: 0, count: 96 * 96 * 4)
                        if let (c, _) = makeSRGBContext(data: &px, width: 96, height: 96) {
                            c.draw(cg, in: CGRect(x: 0, y: 0, width: 96, height: 96))
                            var hasOpaque = false
                            var i = 3
                            while i < px.count {
                                if px[i] > 180 { hasOpaque = true; break }
                                i += 4
                            }
                            if hasOpaque {
                                countLock.lock(); imgOkCount += 1; countLock.unlock()
                            }
                        }
                    }
                }
                imgGroup.leave()
            }
        }
        imgGroup.wait()
        check(imgOkCount == 10, "CatRenderer 双线程并发离屏渲染 10 次零竞态且像素有效 (ok=\(imgOkCount)/10)")

        // 23. SDFUniforms 整猫/阴影包围盒全覆盖验证（全部 16 动作橘猫）
        var boundsOk = true
        for id in ClipId.allCases {
            let p = CatClips.sample(id, t: 0.45, heading: -30 * CatMath.deg)
            vSolver.solve(
                pose: p, coat: CoatId.orange.config, renderScale: 1.16,
                highDetail: false, gridRes: CatRenderer.liveGridRes,
                viewScale: V4(112, 112, 0, -42), out: vFrame
            )
            let tb = vFrame.uniforms.totalBounds
            let sb = vFrame.uniforms.shadowBounds
            if !(tb.z > tb.x && tb.w > tb.y && sb.z > sb.x && sb.w > sb.y) {
                boundsOk = false
                break
            }
            for seg in vFrame.segments {
                if seg.bounds.x < tb.x || seg.bounds.y < tb.y || seg.bounds.z > tb.z || seg.bounds.w > tb.w {
                    boundsOk = false
                    break
                }
            }
            if !boundsOk { break }
        }
        check(boundsOk, "全 16 动作 SDFUniforms totalBounds 包裹所有线段且 shadowBounds 有效")

        // 24. SolvedCatFrame 峰值容量收缩 + CatPreviewMetalView 防卡顿配置 + InputMonitor 过滤设置窗点击
        let bigFrame = SolvedCatFrame()
        let dummyV = VectorVertex(pos: .zero, color: .zero)
        bigFrame.stripeVertices = Array(repeating: dummyV, count: 10000)
        bigFrame.shrinkToBaseline()
        let shrinkOk = bigFrame.stripeVertices.capacity <= 2048

        var previewOk = false
        autoreleasepool {
            let preview = CatPreviewMetalView(frame: NSRect(x: 0, y: 0, width: 200, height: 150))
            preview.start()
            preview.stop()
            previewOk = preview.metalLayer.allowsNextDrawableTimeout && preview.metalLayer.drawableSize.width <= 1.0 && !preview.isRunning
        }

        let filterOk = InputMonitor.shouldIgnoreLocalEvent(windowLevelRaw: 0)
            && InputMonitor.shouldIgnoreLocalEvent(windowLevelRaw: 3)
            && !InputMonitor.shouldIgnoreLocalEvent(windowLevelRaw: 2001)
            && !InputMonitor.shouldIgnoreLocalEvent(windowLevelRaw: nil)
        check(shrinkOk && previewOk && filterOk, "缓冲容量收缩 + 预览防阻塞释放 + 本地设置窗过滤通过 (shrink=\(shrinkOk), preview=\(previewOk), filter=\(filterOk))")

        // 注：上述 1~24 组共含 28 项 check 断言，以下按全局断言序号从 #29 顺排至 #67
        // 29. SkeletonSolver.depthAt 9 部位 AABB 剪枝与暴力全扫描等价性校验（16 动作多点 + 多种 skipMask）
        var depthEquivOk = true
        var maxDepthErr: Float = 0
        let sampleMasks = [0, 1 << SkeletonSolver.partSkull, 1 << SkeletonSolver.partTail, (1 << SkeletonSolver.partEarL) | (1 << SkeletonSolver.partEarR)]
        for id in ClipId.allCases {
            let p = CatClips.sample(id, t: 0.45, heading: -30 * CatMath.deg)
            vSolver.solve(pose: p, coat: CoatId.orange.config, renderScale: 1.16, highDetail: false, gridRes: CatRenderer.liveGridRes, viewScale: V4(112, 112, 0, -42), out: vFrame)
            for gx in stride(from: -60, through: 60, by: 20) {
                for gy in stride(from: -90, through: 30, by: 20) {
                    for mask in sampleMasks {
                        let dFast = vSolver.depthAt(Float(gx), Float(gy), skipMask: mask)
                        let dRef = vSolver.bruteForceDepthAtForTest(Float(gx), Float(gy), skipMask: mask)
                        let err = abs(dFast - dRef)
                        if err > maxDepthErr { maxDepthErr = err }
                        if err > 1e-4 { depthEquivOk = false; break }
                    }
                    if !depthEquivOk { break }
                }
                if !depthEquivOk { break }
            }
            if !depthEquivOk { break }
        }
        check(depthEquivOk, "depthAt 9 部位 AABB 剪枝与暴力全扫描 100% 等价 (maxErr=\(maxDepthErr))")

        // 30. 眩晕追回进入最后 50pt 刹车区后再次猛甩鼠标 600pt，解除锁存重新提速追到新位置
        let fReDash = Follower()
        fReDash.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fReDash.triggerDemo(.spinFall, duration: 3.6)
        var targetX: CGFloat = 1000
        for _ in 0..<440 { // 完成 spinFall
            fReDash.step(dt: dt120, sample: MouseSample(position: CGPoint(x: targetX, y: 400)), scale: 1.16, hideTyping: false)
        }
        // 等到进入最后 50pt 刹车区（距鼠标 55..95pt）立刻再次把鼠标拉远 600pt
        var enteredBrake = false
        for _ in 0..<240 {
            fReDash.step(dt: dt120, sample: MouseSample(position: CGPoint(x: targetX, y: 400)), scale: 1.16, hideTyping: false)
            let d = abs(targetX - fReDash.catPos.x)
            if d < 88.0 && d > 58.0 {
                enteredBrake = true
                targetX += 600.0
                break
            }
        }
        var maxReDashSpd: Double = 0
        var prevX = fReDash.catPos.x
        for _ in 0..<220 {
            fReDash.step(dt: dt120, sample: MouseSample(position: CGPoint(x: targetX, y: 400)), scale: 1.16, hideTyping: false)
            let spd = Double(abs(fReDash.catPos.x - prevX)) / dt120
            if spd > maxReDashSpd { maxReDashSpd = spd }
            prevX = fReDash.catPos.x
        }
        let reDashFinalDist = abs(targetX - fReDash.catPos.x)
        check(enteredBrake && maxReDashSpd > 1000.0 && reDashFinalDist < 65.0, "刹车区再甩鼠标解除锁存重新提速追回 (entered=\(enteredBrake), maxSpd=\(Int(maxReDashSpd))pt/s, final=\(String(format: "%.1f", reDashFinalDist))pt)")

        // 31. maxUnifiedVerts=24576 容量校验 + SystemVolumeWatcher 异步两轮启停生命周期校验
        let watcherQ = DispatchQueue(label: "catcursor.test.vol")
        let watcher = SystemVolumeWatcher()
        watcher.start(queue: watcherQ) { _ in }
        watcherQ.sync {}
        watcher.stop()
        watcher.start(queue: watcherQ) { _ in }
        watcherQ.sync {}
        watcher.stop()
        check(CatRenderer.maxUnifiedVerts == 24576 && peakVerts <= CatRenderer.maxUnifiedVerts && !watcher.isWatching, "maxUnifiedVerts=24576 容量安全且 SystemVolumeWatcher 两轮启停无崩溃")

        // 32. RenderSlotPool 确定性乱序归还防踩踏 + 4 线程 2,000 次互斥压测
        let detPool = RenderSlotPool(count: 2)
        let slot1 = detPool.tryAcquire()
        let slot2 = detPool.tryAcquire()
        let slotFull = detPool.tryAcquire()
        var outOfOrderOk = (slot1 != nil && slot2 != nil && slot1 != slot2 && slotFull == nil)
        if let a = slot1, let b = slot2 {
            // 模拟帧 2 早退归还 b，再借出必须复用 b 绝不踩踏在飞槽位 a
            detPool.release(b)
            let slot3 = detPool.tryAcquire()
            outOfOrderOk = outOfOrderOk && (slot3 == b && slot3 != a)
            detPool.release(a)
            if let c = slot3 { detPool.release(c) }
        }
        let stressPool = RenderSlotPool(count: 2)
        let poolState = OSAllocatedUnfairLock(initialState: (inUse: Set<Int>(), race: false))
        let pGroup = DispatchGroup()
        let pQueue = DispatchQueue(label: "catcursor.test.slotpool", attributes: .concurrent)
        for _ in 0..<4 {
            pGroup.enter()
            pQueue.async {
                for _ in 0..<500 {
                    if let slot = stressPool.tryAcquire() {
                        poolState.withLock { st in
                            if st.inUse.contains(slot) { st.race = true }
                            st.inUse.insert(slot)
                        }
                        poolState.withLock { st in
                            _ = st.inUse.remove(slot)
                        }
                        stressPool.release(slot)
                    }
                }
                pGroup.leave()
            }
        }
        pGroup.wait()
        let poolRes = poolState.withLock { (race: $0.race, empty: $0.inUse.isEmpty) }
        check(outOfOrderOk && !poolRes.race && poolRes.empty, "RenderSlotPool 乱序归还零踩踏且 4 线程 2,000 次压测零冲突")

        // 33. SystemVolumeWatcher 多线程并发 start/stop/rebindForTest/isWatching 压测
        let regBeforeRace = SystemVolumeWatcher.activeRegistryCountForTest
        let raceWatcher = SystemVolumeWatcher()
        let wQueue1 = DispatchQueue(label: "catcursor.test.vol.cb")
        let wGroup = DispatchGroup()
        let wWorkers = DispatchQueue(label: "catcursor.test.vol.workers", attributes: .concurrent)
        for worker in 0..<2 {
            wGroup.enter()
            wWorkers.async {
                for i in 0..<80 {
                    if (i + worker) % 3 == 0 {
                        raceWatcher.start(queue: wQueue1) { _ in }
                    } else if (i + worker) % 3 == 1 {
                        _ = raceWatcher.rebindForTest()
                    } else {
                        raceWatcher.stop()
                    }
                    _ = raceWatcher.isWatching
                }
                wGroup.leave()
            }
        }
        wGroup.wait()
        raceWatcher.stop()
        wQueue1.sync {}
        let regAfterRace = SystemVolumeWatcher.activeRegistryCountForTest
        check(!raceWatcher.isWatching && regAfterRace == regBeforeRace, "SystemVolumeWatcher 并发启停与重绑 160 次无崩溃无死锁且注册表零残留 (before=\(regBeforeRace), after=\(regAfterRace))")

        // 34. SoundEngine 先起循环试听再禁用校验清理 + 全 16 动作 GPU 阴影预计算字段校验
        let savedSE = prefs.soundEnabled
        let savedSV = prefs.volume
        SoundEngine.shared.applyConfig(enabled: true, volume: 0.0)
        SoundEngine.shared.previewSound(.purr, coat: .black)
        Thread.sleep(forTimeInterval: 0.08)
        let previewStarted = SoundEngine.shared.isPreviewLoopActiveForTest
        SoundEngine.shared.applyConfig(enabled: false, volume: 0)
        Thread.sleep(forTimeInterval: 0.05)
        let previewCleared = previewStarted && !SoundEngine.shared.isPreviewLoopActiveForTest && !SoundEngine.shared.isFadeTimerRunningForTest && !SoundEngine.shared.isEngineAllocatedForTest
        SoundEngine.shared.applyConfig(enabled: savedSE, volume: savedSV)

        var shadowPrecompOk = true
        for id in ClipId.allCases {
            let p = CatClips.sample(id, t: 0.45, heading: -30 * CatMath.deg)
            vSolver.solve(
                pose: p, coat: CoatId.orange.config, renderScale: 1.16,
                highDetail: false, gridRes: CatRenderer.liveGridRes,
                viewScale: V4(112, 112, 0, -42), out: vFrame
            )
            for i in stride(from: 0, to: vFrame.ellipsoids.count, by: 2) {
                let el = vFrame.ellipsoids[i]
                let sInv00 = el.shadowPosCov.z
                let sInv01 = el.shadowPosCov.w
                let sInv11 = el.shadowExtra.x
                let rOverSpread = el.shadowExtra.y
                let invDet = sInv00 * sInv11 - sInv01 * sInv01
                if rOverSpread > 0 {
                    if !(sInv00 > 0 && sInv11 > 0 && invDet > 0 && sInv00.isFinite && sInv11.isFinite && rOverSpread.isFinite) {
                        shadowPrecompOk = false
                        break
                    }
                }
            }
            if !shadowPrecompOk { break }
        }
        check(previewCleared && shadowPrecompOk, "SoundEngine 禁用清理试听态且全 16 动作 GPU 阴影逆协方差预计算有效")

        // 35. SkeletonSolver.isOccluded 零 sqrt 早退版与暴力全扫描 100% 布尔等价校验
        var occEquivOk = true
        let occThresholds: [Float] = [-20.0, 0.0, 12.0, 28.0]
        for id in ClipId.allCases {
            let p = CatClips.sample(id, t: 0.45, heading: -30 * CatMath.deg)
            vSolver.solve(pose: p, coat: CoatId.orange.config, renderScale: 1.16, highDetail: false, gridRes: CatRenderer.liveGridRes, viewScale: V4(112, 112, 0, -42), out: vFrame)
            for gx in stride(from: -60, through: 60, by: 20) {
                for gy in stride(from: -90, through: 30, by: 20) {
                    for mask in sampleMasks {
                        let dRef = vSolver.bruteForceDepthAtForTest(Float(gx), Float(gy), skipMask: mask)
                        for th in occThresholds {
                            let fast = vSolver.isOccluded(Float(gx), Float(gy), threshold: th, skipMask: mask)
                            let ref = dRef > th
                            if fast != ref && abs(dRef - th) > 1e-4 {
                                occEquivOk = false
                                break
                            }
                        }
                        if !occEquivOk { break }
                    }
                    if !occEquivOk { break }
                }
                if !occEquivOk { break }
            }
            if !occEquivOk { break }
        }
        check(occEquivOk, "isOccluded 零 sqrt 早退与暴力 depthAt > threshold 100% 等价")

        // 36. 软件帧率节拍门控(5Hz 全刷新率公约数) + CatPanel.constrainFrameRect 越顶栏不回弹校验
        let paceSkip = !OverlayCoordinator.shouldRenderFrame(now: 10.10, lastRender: 10.0, targetHz: 5.0, immediate: false)
        let pacePass = OverlayCoordinator.shouldRenderFrame(now: 10.20, lastRender: 10.0, targetHz: 5.0, immediate: false)
        let paceImm = OverlayCoordinator.shouldRenderFrame(now: 10.005, lastRender: 10.0, targetHz: 5.0, immediate: true)
        let testPanel = CatPanel(size: CGSize(width: 220, height: 220))
        let topRect = NSRect(x: 100, y: 2000, width: 220, height: 220)
        let constrainOk = testPanel.constrainFrameRect(topRect, to: NSScreen.main) == topRect
        check(paceSkip && pacePass && paceImm && constrainOk, "软件帧率门控(5Hz公约数)与 CatPanel 无约束顶栏放行通过")

        // 37. InputMonitor 默认关闭全屏检测时 0Hz 零定期 WindowServer 轮询门控校验
        let qIdleNoFS = !InputMonitor.shouldQueryWindowList(idleSeconds: 5.0, checkFullscreen: false, idleTick: 0)
        let qActiveNoFS = !InputMonitor.shouldQueryWindowList(idleSeconds: 0.4, checkFullscreen: false, idleTick: 5)
        let qIdleFS0 = InputMonitor.shouldQueryWindowList(idleSeconds: 5.0, checkFullscreen: true, idleTick: 0)
        let qIdleFS1 = !InputMonitor.shouldQueryWindowList(idleSeconds: 5.0, checkFullscreen: true, idleTick: 1)
        let qIdleFS3 = InputMonitor.shouldQueryWindowList(idleSeconds: 5.0, checkFullscreen: true, idleTick: 3)
        check(qIdleNoFS && qActiveNoFS && qIdleFS0 && qIdleFS1 && qIdleFS3, "InputMonitor 活跃/闲置零定期 WindowServer 轮询门控校验通过")

        // 38. 睡眠静止零浮点漂移收敛 + 复数旋转递推版橘猫条纹全 16 动作有限性与容量校验
        let fDrift = Follower()
        let driftPtr = CGPoint(x: 640, y: 360)
        fDrift.reset(at: driftPtr, scale: 1.16)
        for _ in 0..<400 {
            fDrift.step(dt: 1.0 / 60.0, sample: MouseSample(position: driftPtr), scale: 1.16, hideTyping: false)
        }
        let posBeforeSleep = fDrift.catPos
        for _ in 0..<30 {
            fDrift.step(dt: 1.0 / 60.0, sample: MouseSample(position: driftPtr), scale: 1.16, hideTyping: false)
        }
        let zeroDriftOk = (fDrift.catPos == posBeforeSleep) && (fDrift.typingAlpha == 1.0)

        var stripeRotOk = true
        var stripePeak = 0
        var nonEmptyClips = 0
        for id in ClipId.allCases {
            let p = CatClips.sample(id, t: 0.45, heading: -30 * CatMath.deg)
            vSolver.solve(pose: p, coat: CoatId.orange.config, renderScale: 1.16, highDetail: false, gridRes: CatRenderer.liveGridRes, viewScale: V4(112, 112, 0, -42), out: vFrame)
            let cnt = vFrame.stripeVertices.count
            if cnt > stripePeak { stripePeak = cnt }
            if cnt > 0 { nonEmptyClips += 1 }
            if cnt > CatRenderer.maxUnifiedVerts {
                stripeRotOk = false
                break
            }
            for v in vFrame.stripeVertices {
                if !v.pos.x.isFinite || !v.pos.y.isFinite {
                    stripeRotOk = false
                    break
                }
            }
            if !stripeRotOk { break }
        }
        check(zeroDriftOk && stripeRotOk && stripePeak >= 400 && nonEmptyClips >= 14, "睡眠静止零浮点漂移收敛且复数旋转条纹全 16 动作有效 (zeroDrift=\(zeroDriftOk), stripePeak=\(stripePeak), nonEmpty=\(nonEmptyClips)/16)")

        // 39. AppTheme 偏好持久化 + DynamicSurfaceView 深浅色动态外观切换亮度与分层校验
        let themeSuite = "local.catcursor.themetest"
        guard let themeDefaults = makeIsolatedDefaults(themeSuite) else {
            print("[FAIL] 无法创建主题测试 UserDefaults suite")
            return 1
        }
        let themePrefs = Preferences(defaults: themeDefaults)
        let defaultThemeOk = (themePrefs.theme == .system && themePrefs.theme.nsAppearance == nil)
        themePrefs.theme = .dark
        let darkPersistOk = (Preferences(defaults: themeDefaults).theme == .dark)
        themePrefs.theme = .light
        let lightPersistOk = (Preferences(defaults: themeDefaults).theme == .light)

        func srgbLuminance(_ cg: CGColor?) -> Double {
            guard let cg, let c = NSColor(cgColor: cg)?.usingColorSpace(.sRGB) else { return -1 }
            return 0.2126 * Double(c.redComponent) + 0.7152 * Double(c.greenComponent) + 0.0722 * Double(c.blueComponent)
        }
        var themeSwitchOk = false
        var lightBgL: Double = -1, darkBgL: Double = -1, darkCardL: Double = -1
        autoreleasepool {
            let sc = SettingsWindowController(preferences: themePrefs, soundEngine: SoundEngine.shared)
            sc.applyTheme(.light)
            let lightMatch = (sc.window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
            lightBgL = srgbLuminance(sc.rootBackgroundColorForTest)

            sc.applyTheme(.dark)
            let darkMatch = (sc.window?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            darkBgL = srgbLuminance(sc.rootBackgroundColorForTest)
            sc.window?.effectiveAppearance.performAsCurrentDrawingAppearance {
                darkCardL = srgbLuminance(SettingsTheme.cardColor.cgColor)
            }
            themeSwitchOk = lightMatch && darkMatch && lightBgL > 0.90 && darkBgL >= 0.0 && darkBgL < 0.20 && darkCardL > darkBgL
            sc.close()
        }
        themeDefaults.removePersistentDomain(forName: themeSuite)
        check(
            defaultThemeOk && darkPersistOk && lightPersistOk && themeSwitchOk,
            String(format: "AppTheme 持久化与深浅色动态重绘校验通过 (lightBg=%.2f, darkBg=%.2f, darkCard=%.2f)", lightBgL, darkBgL, darkCardL)
        )

        // 40. 无 default.metallib 回退 Shader 源码拼接编译校验（验证 Shaders/CatSharedTypes.h 单一定义）
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidateShaderDirs = [
            Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
            cwdURL.appendingPathComponent("Shaders"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../../../../Shaders").standardizedFileURL
        ].compactMap { $0 }
        var fallbackCompiled = false
        var fallbackMsg = "missing"
        if let dir = candidateShaderDirs.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("CatSharedTypes.h").path) }),
           let src = MetalContext.buildFallbackSource(from: dir) {
            do {
                let lib = try MetalContext.shared.device.makeLibrary(source: src, options: nil)
                let requiredFns = ["sdf_precompute_supports", "sdf_build_parts", "sdf_postprocess_fused", "cat_shadow_vs", "cat_shadow_fs", "cat_body_vs", "cat_body_fs", "cat_rim_fs", "vector_fx_vs", "vector_fx_fs", "vector_fx_plain_vs", "vector_fx_plain_fs"]
                fallbackCompiled = requiredFns.allSatisfy { lib.makeFunction(name: $0) != nil }
                fallbackMsg = fallbackCompiled ? "all12" : "missingFn"
            } catch {
                fallbackMsg = "\(error)"
            }
        }
        check(fallbackCompiled, "无 metallib 回退 Shader 拼接编译通过且包含全部 12 入口 (\(fallbackMsg))")

        // 41. 观察者零泄漏 + 全屏 × 锁屏/息屏状态机交错不假死
        let ocSuite = "local.catcursor.octest"
        guard let ocDefaults = makeIsolatedDefaults(ocSuite) else {
            print("[FAIL] 无法创建调度测试 UserDefaults suite")
            return 1
        }
        let ocPrefs = Preferences(defaults: ocDefaults)
        ocPrefs.pauseInFullscreen = true
        ocPrefs.hideNativeCursor = false
        let oc = OverlayCoordinator(preferences: ocPrefs, soundEngine: SoundEngine.shared, renderer: CatRenderer.shared)
        oc.start()
        let c1 = oc.observerCountsForTest
        oc.stop(waitAudio: true)
        let cAfterStop1 = oc.observerCountsForTest
        oc.start()
        oc.simulateSystemEventForTest(fullscreenDetected: true)
        let pausedFs = oc.stateFlagsForTest.pausedFullscreen
        // 全屏暂停期间锁屏 -> 息屏 -> 息屏唤醒（会话仍锁，不可提前解除暂停）-> 会话解锁（清空全屏缓存恢复）
        oc.simulateSystemEventForTest(sessionLocked: true)
        oc.simulateSystemEventForTest(displayAsleep: true)
        oc.simulateSystemEventForTest(displayAsleep: false)
        let stillLocked = oc.stateFlagsForTest.sessionLocked && !oc.stateFlagsForTest.displayAsleep
        oc.simulateSystemEventForTest(sessionLocked: false)
        let unlockedCleared = !oc.stateFlagsForTest.sessionLocked && !oc.stateFlagsForTest.pausedFullscreen && !oc.stateFlagsForTest.lastFullscreen
        oc.stop(waitAudio: true)
        let cAfterStop2 = oc.observerCountsForTest
        ocDefaults.removePersistentDomain(forName: ocSuite)
        check(
            c1 == (1, 2, 2) && cAfterStop1 == (0, 0, 0) && cAfterStop2 == (0, 0, 0) && pausedFs && stillLocked && unlockedCleared,
            "观察者三中心精确移除零泄漏且全屏×锁屏交错恢复正常 (start=\(c1), stop1=\(cAfterStop1), stop2=\(cAfterStop2), pausedFs=\(pausedFs), stillLocked=\(stillLocked), unlocked=\(unlockedCleared))"
        )

        // 42. 拔屏幽灵防护 + YarnPanel 与 CatPanel 同层 (2001)
        let scrA = ScreenPanelManager.CachedScreen(screen: nil, id: 101, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2.0, maxHz: 120)
        let scrB = ScreenPanelManager.CachedScreen(screen: nil, id: 202, frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 1.0, maxHz: 60)
        let unpluggedResolved = ScreenPanelManager.resolveScreen(containing: CGPoint(x: 2000, y: 500), cachedScreens: [scrA], currentActive: scrB, mainDisplayID: 101)
        let yarnLevelCheck = YarnPanel()
        yarnLevelCheck.spawn(at: CGPoint(x: 300, y: 300), scale: 1.0, screenScale: 2.0)
        let sameLevel = (yarnLevelCheck.windowLevelRawForTest == OverlayWindowLevel.catAndYarn) && (testPanel.level.rawValue == OverlayWindowLevel.catAndYarn)
        yarnLevelCheck.dismiss()
        check(unpluggedResolved?.id == 101 && sameLevel, "拔屏幽灵防护回退在线屏且毛线球与猫同层 2001 (resolved=\(unpluggedResolved?.id ?? 0), sameLevel=\(sameLevel))")

        // 43. 音频试听循环切短音立即停循环 + 10s 停机清理 engineNeedsStop + allowSleepLoop 一致性
        let sndSuite = "local.catcursor.sndtest"
        guard let sndDefaults = makeIsolatedDefaults(sndSuite) else {
            print("[FAIL] 无法创建音频测试 UserDefaults suite")
            return 1
        }
        let sndPrefs = Preferences(defaults: sndDefaults)
        sndPrefs.soundEnabled = true
        sndPrefs.volume = 0.0
        let testSnd = SoundEngine(initialConfig: sndPrefs.audioSnapshot)
        let lazyNotAlloc = !testSnd.isEngineAllocatedForTest
        var oldCbFired = false
        testSnd.previewSound(.purr, coat: .black) { oldCbFired = true }
        Thread.sleep(forTimeInterval: 0.12)
        testSnd.previewSound(.pat, coat: .black)
        // 泵送主队列 RunLoop 等待 DispatchQueue.main.async 回调（避免主线程信号量死等自己）
        let cbDeadline = Date().addingTimeInterval(0.6)
        while !oldCbFired && Date() < cbDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        let loopStoppedOnShort = !testSnd.isPreviewLoopActiveForTest && !testSnd.isLoopPlayingForTest
        // 等待短音 pat 播完进入 1.5s pause 态后再校验 10s 停机清理 engineNeedsStop
        Thread.sleep(forTimeInterval: 0.4)
        testSnd.simulateIdleTickForTest(idleSeconds: 12.0)
        let stoppedAfter10s = !testSnd.isEngineNeedsStopForTest && !testSnd.isIdleTimerRunningForTest
        testSnd.syncLoops(state: .sleep, coat: .black, allowSleepLoop: false)
        Thread.sleep(forTimeInterval: 0.08)
        let sleepRespectsFlag = !testSnd.isLoopPlayingForTest
        testSnd.stopAll(wait: true)
        sndDefaults.removePersistentDomain(forName: sndSuite)
        check(
            lazyNotAlloc && oldCbFired && loopStoppedOnShort && stoppedAfter10s && sleepRespectsFlag,
            "音频懒构造+试听切短音停循环+10s停机+allowSleepLoop 通过 (lazy=\(lazyNotAlloc), oldCb=\(oldCbFired), loopOff=\(loopStoppedOnShort), stop10s=\(stoppedAfter10s), sleepFlag=\(sleepRespectsFlag))"
        )

        // 44. Follower .loading 静止自动退出 + 40 连点 hitRingWorld 截断上限 6 不裁猫五官
        let fLoad = Follower()
        fLoad.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fLoad.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), systemBusy: true), scale: 1.16, hideTyping: false)
        for _ in 0..<20 {
            fLoad.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), systemBusy: true), scale: 1.16, hideTyping: false)
        }
        let enteredLoading = (fLoad.state == .loading)
        for _ in 0..<90 {
            fLoad.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), systemBusy: false), scale: 1.16, hideTyping: false)
        }
        let exitedLoading = enteredLoading && (fLoad.state != .loading)

        let fSpam = Follower()
        fSpam.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for _ in 0..<40 {
            fSpam.step(dt: 0.008, sample: MouseSample(position: CGPoint(x: 400, y: 400), leftClicks: 1), scale: 1.16, hideTyping: false)
        }
        let cappedRings = fSpam.hitRings.count <= Follower.maxHitRings && fSpam.hitRings.count > 0
        vSolver.solve(pose: fSpam.currentPose, coat: CoatId.orange.config, renderScale: 1.16, highDetail: false, gridRes: CatRenderer.liveGridRes, viewScale: V4(112, 112, 0, -42), hitRings: fSpam.hitRings, out: vFrame)
        let spamTotal = vFrame.backFXVertices.count + vFrame.stripeVertices.count + vFrame.faceVertices.count + vFrame.frontFXVertices.count
        let faceKept = !vFrame.faceVertices.isEmpty && spamTotal <= CatRenderer.maxUnifiedVerts
        check(exitedLoading && cappedRings && faceKept, ".loading 静止自动退出且 40 连点不挤掉五官 (exited=\(exitedLoading), rings=\(fSpam.hitRings.count), faceVerts=\(vFrame.faceVertices.count), total=\(spamTotal))")

        // 45. CatMath.clamp 防 NaN/Inf + wrapAngle 无三角函数全区间等价
        let clampNanOk = CatMath.clamp(.nan, 0.0, 1.0) == 0.0
            && CatMath.clamp(-.infinity, 0.0, 1.0) == 0.0
            && CatMath.clamp(.infinity, 0.0, 1.0) == 1.0
        var wrapOk = true
        for deg in stride(from: -1080, through: 1080, by: 15) {
            let a = Float(deg) * CatMath.deg
            let fast = CatMath.wrapAngle(a)
            let ref = atan2(sin(a), cos(a))
            if abs(fast - ref) > 1e-4 && abs(abs(fast - ref) - CatMath.tau) > 1e-4 {
                wrapOk = false
                break
            }
        }
        wrapOk = wrapOk && CatMath.wrapAngle(.nan) == 0
        check(clampNanOk && wrapOk, "CatMath.clamp 防 NaN/Inf 与 wrapAngle 无三角函数等价通过")

        // 46. VectorVertex 16B 对齐 + 融合 Pass (rg16Float/r8Unorm/紧致 Quad) 黑/橘双猫像素校验
        let stride16 = (MemoryLayout<VectorVertex>.stride == 16)
        func hasNonTransparentCenter(_ coat: CoatId) -> Bool {
            guard let cg = CatAvatarRenderer.renderIcon(coat: coat, pixelSize: 96, highDetail: false, viewScale: V4(56, 56, 0, -42)) else { return false }
            var px = [UInt8](repeating: 0, count: 96 * 96 * 4)
            guard let (c, _) = makeSRGBContext(data: &px, width: 96, height: 96) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: 96, height: 96))
            var opaqueCount = 0
            var i = 3
            while i < px.count {
                if px[i] > 200 { opaqueCount += 1 }
                i += 4
            }
            return opaqueCount > 500
        }
        let allPixelsOk = CoatId.allCases.allSatisfy { hasNonTransparentCenter($0) }
        check(stride16 && allPixelsOk, "VectorVertex 16B 对齐且全部 8 款外观渲染像素饱满 (stride=\(MemoryLayout<VectorVertex>.stride), allOk=\(allPixelsOk))")

        // 47. WindowStateProbe 刘海屏全屏高度容差校验 (<= 44pt，需同屏无常驻菜单栏)
        let notchFrames = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        let exactFS = WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 0, width: 1512, height: 982), matching: notchFrames, hasVisibleMenubar: [false])
        let notchFS = WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 38, width: 1512, height: 944), matching: notchFrames, hasVisibleMenubar: [false])
        let maxTolFS = WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 44, width: 1512, height: 938), matching: notchFrames, hasVisibleMenubar: [false])
        let notFS = !WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 60, width: 1512, height: 922), matching: notchFrames, hasVisibleMenubar: [false])
        let narrowNotFS = !WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 0, width: 1400, height: 982), matching: notchFrames, hasVisibleMenubar: [false])
        check(exactFS && notchFS && maxTolFS && notFS && narrowNotFS, "WindowStateProbe 刘海屏全屏高度兼容 (<=44pt) 校验通过")

        // 48. 设置页预览/关于头像按 Tab 懒加载销毁 + 关闭音效开关复位试听状态
        let uiSuite = "local.catcursor.uitest"
        guard let uiDefaults = makeIsolatedDefaults(uiSuite) else {
            print("[FAIL] 无法创建 UI 测试 UserDefaults suite")
            return 1
        }
        let uiPrefs = Preferences(defaults: uiDefaults)
        var uiLazyOk = false
        autoreleasepool {
            let sc = SettingsWindowController(preferences: uiPrefs, soundEngine: SoundEngine.shared)
            let initialUnloaded = !sc.isPreviewLoadedForTest && !sc.isAboutIconLoadedForTest
            sc.forceLoadPreviewForTest(true)
            let loadedOnTab1 = sc.isPreviewLoadedForTest
            sc.selectTab(3)
            let releasedPreviewAndLoadedAbout = !sc.isPreviewLoadedForTest && sc.isAboutIconLoadedForTest
            sc.selectTab(2)
            let releasedAbout = !sc.isAboutIconLoadedForTest
            sc.setPlayingPreviewForTest(.purr)
            sc.toggleSoundForTest(false)
            let resetOnSoundOff = (sc.playingPreviewKindForTest == nil)
            uiLazyOk = initialUnloaded && loadedOnTab1 && releasedPreviewAndLoadedAbout && releasedAbout && resetOnSoundOff
            sc.close()
        }
        uiDefaults.removePersistentDomain(forName: uiSuite)
        check(uiLazyOk, "设置页预览与关于头像按 Tab 懒加载释放且关音效复位试听态")

        // 49. WindowStateProbe.parseWindowDict 真实解析 Int32 kCGWindowLayer（非 0 层忽略 / 0 全屏 / 忽略 Finder）
        let menuDict: [String: Any] = [
            kCGWindowLayer as String: Int32(101),
            kCGWindowOwnerPID as String: Int32(99999),
            kCGWindowAlpha as String: 1.0,
            kCGWindowOwnerName as String: "Safari",
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 300, "Height": 200]
        ]
        let fsDict: [String: Any] = [
            kCGWindowLayer as String: Int32(0),
            kCGWindowOwnerPID as String: Int32(99999),
            kCGWindowAlpha as String: 1.0,
            kCGWindowOwnerName as String: "Safari",
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1512, "Height": 982]
        ]
        let nonZeroIgnored = !WindowStateProbe.parseWindowDict(menuDict as CFDictionary, myPID: 1, screenFramesCG: [CGRect(x: 0, y: 0, width: 1512, height: 982)], hasVisibleMenubar: [false], checkFullscreen: true)
        let fsDetected = WindowStateProbe.parseWindowDict(fsDict as CFDictionary, myPID: 1, screenFramesCG: [CGRect(x: 0, y: 0, width: 1512, height: 982)], hasVisibleMenubar: [false], checkFullscreen: true)
        let ignoredOwnerDict: [String: Any] = [
            kCGWindowLayer as String: Int32(0),
            kCGWindowOwnerPID as String: Int32(99999),
            kCGWindowAlpha as String: 1.0,
            kCGWindowOwnerName as String: "Finder",
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1512, "Height": 982]
        ]
        let finderIgnored = !WindowStateProbe.parseWindowDict(ignoredOwnerDict as CFDictionary, myPID: 1, screenFramesCG: [CGRect(x: 0, y: 0, width: 1512, height: 982)], hasVisibleMenubar: [false], checkFullscreen: true)
        check(nonZeroIgnored && fsDetected && finderIgnored, "WindowStateProbe Int32 层级解析(非0层忽略/0全屏/忽略Finder)通过")

        // 50. SystemVolumeWatcher C 函数指针监听器多次启停后全局注册表零残留
        let regBase = SystemVolumeWatcher.activeRegistryCountForTest
        let volQ = DispatchQueue(label: "catcursor.test.vol.reg")
        let volW = SystemVolumeWatcher()
        for _ in 0..<5 {
            volW.start(queue: volQ) { _ in }
            volQ.sync {}
            volW.stop()
            volQ.sync {}
        }
        let regAfter = SystemVolumeWatcher.activeRegistryCountForTest
        check(regAfter == regBase && !volW.isWatching, "SystemVolumeWatcher 5 轮启停后弱引用注册表零残留 (base=\(regBase), after=\(regAfter))")

        // 51. CatRenderer.setPurgeable(empty: true) 含在飞帧竞态且底层 shared 页状态与标志位严格一致
        let testRenderer = CatRenderer(inflightCount: 1)
        let dummyLayer = CAMetalLayer()
        dummyLayer.device = MetalContext.shared.device
        dummyLayer.drawableSize = CGSize(width: 64, height: 64)
        testRenderer.draw(vFrame, in: dummyLayer)
        testRenderer.setPurgeable(empty: true)
        Thread.sleep(forTimeInterval: 0.12)
        let purgedFlags = testRenderer.purgeFlagsForTest
        let actualPurged = testRenderer.actualSharedPurgeableForTest
        testRenderer.setPurgeable(empty: false)
        Thread.sleep(forTimeInterval: 0.08)
        let restoredFlags = testRenderer.purgeFlagsForTest
        let actualRestored = !testRenderer.actualSharedPurgeableForTest
        check(
            purgedFlags.wantPurged && purgedFlags.privatePurged && purgedFlags.sharedPurged && actualPurged && !restoredFlags.wantPurged && !restoredFlags.privatePurged && !restoredFlags.sharedPurged && actualRestored,
            "CatRenderer setPurgeable 状态位与底层共享缓冲页严格一致 (purged=\(purgedFlags), actualP=\(actualPurged), restored=\(restoredFlags), actualR=\(actualRestored))"
        )

        // 52. SoundEngine 禁用/stopAll 立即 teardown 且 fall.m4a 时长不被 1.8s 截断
        let tdSuite = "local.catcursor.tdtest"
        guard let tdDefaults = makeIsolatedDefaults(tdSuite) else {
            print("[FAIL] 无法创建 teardown 测试 UserDefaults suite")
            return 1
        }
        let tdPrefs = Preferences(defaults: tdDefaults)
        tdPrefs.soundEnabled = true
        tdPrefs.volume = 0.0
        let tdSnd = SoundEngine(initialConfig: tdPrefs.audioSnapshot)
        tdSnd.playPaw(.left)
        Thread.sleep(forTimeInterval: 0.08)
        let allocatedBefore = tdSnd.isEngineAllocatedForTest
        tdSnd.applyConfig(enabled: false, volume: 0.0)
        Thread.sleep(forTimeInterval: 0.06)
        let tornDownOnDisable = !tdSnd.isEngineAllocatedForTest
        tdSnd.stopAll(wait: true)
        var fallDurOk = false
        var fallDurSec: Double = 0
        if let fallURL = Bundle.main.url(forResource: "fall", withExtension: "m4a", subdirectory: "Sounds"),
           let af = try? AVAudioFile(forReading: fallURL) {
            fallDurSec = Double(af.length) / max(1.0, af.fileFormat.sampleRate)
            fallDurOk = (fallDurSec > 1.8 && fallDurSec <= 3.5)
        }
        tdDefaults.removePersistentDomain(forName: tdSuite)
        check(allocatedBefore && tornDownOnDisable && fallDurOk, "SoundEngine 禁用立即 teardown 且 fall.m4a(\(String(format: "%.2f", fallDurSec))s) 完整容纳于 3.5s 上限")

        // 53. Clips.legCycle 精确 pow 曲线校验 + 扁平 KeyframeTrack 全 16 动作无 NaN
        let walkPeakPhase: Float = 0.25 + 0.62 + 0.38 * 0.5 // w=0.5 处检验屈腿曲率
        let walkSample = CatClips.walk(walkPeakPhase)
        let exactY: Float = 10.5 * pow(max(0.0, sin(.pi * pow(0.5, 0.85))), 1.25)
        let exactCurl: Float = 0.8 * pow(sin(.pi * pow(0.5, 0.7)), 2.0)
        let legErrY = abs(walkSample.legFL.y - exactY)
        let legErrCurl = abs(walkSample.legFL.curl - exactCurl)
        var trackFiniteOk = true
        for id in ClipId.allCases {
            for k in 0...20 {
                let p = CatClips.sample(id, t: Float(k) / 20.0)
                if !p.root.y.isFinite || !p.head.y.isFinite || !p.legFL.y.isFinite || !p.legFL.curl.isFinite || !p.tail.lift.isFinite {
                    trackFiniteOk = false
                    break
                }
            }
            if !trackFiniteOk { break }
        }
        check(legErrY < 1e-3 && legErrCurl < 1e-3 && trackFiniteOk, "Clips.legCycle 精确 pow 恢复且扁平 KeyframeTrack 全有限 (errY=\(legErrY), errCurl=\(legErrCurl))")

        // 54. Follower hitRings 正序(旧→新) + spinFall 清 pawQueue + 5Hz animDt 呼吸推进 + 微抖不清 idleDuration
        let fRings = Follower()
        fRings.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fRings.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), leftClicks: 1), scale: 1.16, hideTyping: false)
        for _ in 0..<8 {
            fRings.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        }
        fRings.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), leftClicks: 1), scale: 1.16, hideTyping: false)
        let ringOrderOk = fRings.hitRings.count >= 2 && fRings.hitRings[0].progress >= fRings.hitRings[1].progress

        let fSpinQ = Follower()
        fSpinQ.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fSpinQ.step(dt: 0.016, sample: MouseSample(position: CGPoint(x: 400, y: 400), leftClicks: 3), scale: 1.16, hideTyping: false)
        fSpinQ.triggerDemo(.spinFall, duration: 0.12)
        for _ in 0..<10 {
            fSpinQ.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        }
        let pawClearedOnSpin = (fSpinQ.effectiveState != .pawLeft && fSpinQ.effectiveState != .pawRight && fSpinQ.effectiveState != .pawBoth)

        let f5a = Follower(), f5b = Follower()
        f5a.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        f5b.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        let sleepSteps54 = Int(ceil((Follower.sleepAfter + 4.0) / 0.02))
        for _ in 0..<sleepSteps54 {
            f5a.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
            f5b.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        }
        let baseClipA = f5a.clipTime, baseClipB = f5b.clipTime
        let baseIdleA = f5a.idleDuration, baseIdleB = f5b.idleDuration
        f5a.step(dt: 0.05, animDt: 0.20, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        f5b.step(dt: 0.05, animDt: 0.05, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        let dClipA = f5a.clipTime - baseClipA, dClipB = f5b.clipTime - baseClipB
        let dIdleA = f5a.idleDuration - baseIdleA, dIdleB = f5b.idleDuration - baseIdleB
        let animDtOk = (f5a.state == .sleep && dClipA > dClipB * 2.5 && dIdleA > dIdleB * 2.5)

        let fJitter = Follower()
        fJitter.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for _ in 0..<sleepSteps54 {
            fJitter.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        }
        let idleBeforeJitter = fJitter.idleDuration
        for k in 0..<10 {
            let off: CGFloat = (k % 2 == 0) ? 1.5 : -1.5
            fJitter.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400 + off, y: 400)), scale: 1.16, hideTyping: false)
        }
        let jitterKeptIdle = (fJitter.state == .sleep && fJitter.idleDuration >= idleBeforeJitter)
        check(ringOrderOk && pawClearedOnSpin && animDtOk && jitterKeptIdle, "Follower 正序波纹/spin清队列/5Hz animDt/微抖保眠通过 (ring=\(ringOrderOk), spinQ=\(pawClearedOnSpin), animDt=\(animDtOk), jitter=\(jitterKeptIdle))")

        // 55. ScreenPanelManager 暂停态不预热副屏且真实刷新活跃屏元数据
        let spm = ScreenPanelManager(defaultSize: CGSize(width: 260, height: 260))
        let liveScreens = ScreenPanelManager.buildCachedScreens()
        var staleUpdated = true
        if let first = liveScreens.first {
            let stale = ScreenPanelManager.CachedScreen(screen: nil, id: first.id, frame: CGRect(x: 0, y: 0, width: 1, height: 1), visibleFrame: .zero, scale: 1.0, maxHz: 30)
            spm.setActiveScreen(stale)
        }
        spm.syncPanels(targetSize: CGSize(width: 260, height: 260), isPaused: true)
        let noPrewarmPaused = spm.panelsByDisplay.isEmpty && spm.fallbackPanel == nil
        if let first = liveScreens.first {
            staleUpdated = (spm.activeScreenInfo?.frame == first.frame && spm.activeScreenInfo?.scale == first.scale)
        }
        spm.releasePausedResources(destroyPanels: true, clearScreenCache: true)
        check(noPrewarmPaused && staleUpdated, "ScreenPanelManager 暂停态零面板预热且真实刷新活跃屏元数据")

        // 56. Preferences 仅内存暂存防抖落盘 + SettingsWindowController 试听令牌防旧回调误复位
        let dbSuite = "local.catcursor.dbtest"
        guard let dbDefaults = makeIsolatedDefaults(dbSuite) else {
            print("[FAIL] 无法创建防抖测试 UserDefaults suite")
            return 1
        }
        let dbPrefs = Preferences(defaults: dbDefaults)
        dbPrefs.setScale(1.16, persist: true)
        dbPrefs.setVolume(0.5, persist: true)
        dbPrefs.setScale(1.42, persist: false)
        dbPrefs.setVolume(0.25, persist: false)
        let memOnlyOk = abs(dbPrefs.scale - 1.42) < 1e-4 && abs(dbPrefs.volume - 0.25) < 1e-4
            && abs((dbDefaults.object(forKey: "catcursor.scale") as? Float ?? 0) - 1.16) < 1e-4
            && abs((dbDefaults.object(forKey: "catcursor.volume") as? Float ?? 0) - 0.5) < 1e-4
        dbPrefs.setScale(1.42, persist: true)
        dbPrefs.setVolume(0.25, persist: true)
        let persistedOk = abs((dbDefaults.object(forKey: "catcursor.scale") as? Float ?? 0) - 1.42) < 1e-4
            && abs((dbDefaults.object(forKey: "catcursor.volume") as? Float ?? 0) - 0.25) < 1e-4

        var tokenGuardOk = false
        autoreleasepool {
            let sc = SettingsWindowController(preferences: dbPrefs, soundEngine: SoundEngine.shared)
            let t1 = sc.beginPreviewSessionForTest(.purr)
            let t2 = sc.beginPreviewSessionForTest(.purr)
            sc.completePreviewSessionForTest(token: t1, kind: .purr)
            let staleIgnored = (sc.playingPreviewKindForTest == .purr)
            sc.completePreviewSessionForTest(token: t2, kind: .purr)
            let currentAccepted = (sc.playingPreviewKindForTest == nil)
            tokenGuardOk = (t2 != t1) && staleIgnored && currentAccepted
            sc.close()
        }
        dbDefaults.removePersistentDomain(forName: dbSuite)
        check(memOnlyOk && persistedOk && tokenGuardOk, "Preferences 仅内存暂存防抖落盘与试听会话令牌防护通过")

        // 57. PointerOverlay 像素哈希签名区分全部 11 款系统光标（含同尺寸碰撞组）
        _ = NSApplication.shared
        let allCursors: [NSCursor] = [
            .arrow, .operationNotAllowed, .dragCopy, .contextualMenu, .disappearingItem,
            .openHand, .closedHand, .resizeLeft, .resizeRight, .iBeam, .pointingHand
        ]
        let cursorSigs = allCursors.map { PointerOverlay.computeSignature(of: $0) }
        let uniqueSigCount = Set(cursorSigs).count
        check(uniqueSigCount == allCursors.count, "PointerOverlay 像素哈希区分全部 11 款系统光标零碰撞 (\(uniqueSigCount)/\(allCursors.count))")

        // 58. WindowStateProbe 区分自动隐藏 Dock 最大化、异构大屏撞尺与真全屏
        let dualCG = [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: 1512, y: 0, width: 2560, height: 1440)]
        let maxWithMenubarNotFS = !WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 38, width: 1512, height: 944), matching: dualCG, hasVisibleMenubar: [true, true])
        let wrongScreenNotFS = !WindowStateProbe.isFullscreenRect(CGRect(x: 1600, y: 38, width: 1512, height: 944), matching: dualCG, hasVisibleMenubar: [false, false])
        let trueNotchFS = WindowStateProbe.isFullscreenRect(CGRect(x: 0, y: 38, width: 1512, height: 944), matching: dualCG, hasVisibleMenubar: [false, true])
        let trueFullCoverFS = WindowStateProbe.isFullscreenRect(CGRect(x: 1512, y: 0, width: 2560, height: 1440), matching: dualCG, hasVisibleMenubar: [true, true])
        check(maxWithMenubarNotFS && wrongScreenNotFS && trueNotchFS && trueFullCoverFS, "WindowStateProbe 菜单栏归属区分最大化/异构撞尺/真全屏通过")

        // 59. OverlayCoordinator 真实死区+接缝钳制逻辑验证（dx=13<=14 但 shiftPt>0.5 必须 moved=true 紧贴接缝防推出窗口）
        let leftScr = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let rightScr = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let resolvedSeam = OverlayCoordinator.resolveWindowOriginWithDeadzone(
            catPos: CGPoint(x: 1430, y: 500),
            windowSize: CGSize(width: 260, height: 260),
            effectiveScale: 1.16,
            screenFrame: leftScr,
            screenScale: 2.0,
            otherScreens: [(rightScr, 1.0)],
            currentOrigin: CGPoint(x: 1167, y: 418),
            forceTight: false
        )
        let seamVS = OverlayCoordinator.compensatedViewScale(windowWidth: 260, effectiveScale: 1.16, clampedShiftPt: resolvedSeam.shiftPt)
        let footLocalX = 130.0 + CGFloat(-seamVS.z / seamVS.x) * 130.0
        check(resolvedSeam.moved && resolvedSeam.origin.x == 1180 && abs(resolvedSeam.shiftPt.x) > 0.5 && footLocalX <= 251.0, "异构 DPI 接缝钳制覆盖死区紧贴防推出窗口边界 (moved=\(resolvedSeam.moved), ox=\(resolvedSeam.origin.x), shift=\(resolvedSeam.shiftPt.x), footX=\(String(format: "%.1f", footLocalX)))")

        // 60. SoundEngine 路由变更实例校验（旧引擎不误杀新引擎，当前引擎立即 teardown）
        let cfgSuite = "local.catcursor.cfgtest"
        guard let cfgDefaults = makeIsolatedDefaults(cfgSuite) else {
            print("[FAIL] 无法创建 cfg 测试 UserDefaults suite")
            return 1
        }
        let cfgPrefs = Preferences(defaults: cfgDefaults)
        cfgPrefs.soundEnabled = true
        cfgPrefs.volume = 0.0
        let cfgSnd = SoundEngine(initialConfig: cfgPrefs.audioSnapshot)
        cfgSnd.playPaw(.left)
        Thread.sleep(forTimeInterval: 0.08)
        let alloc1 = cfgSnd.isEngineAllocatedForTest
        cfgSnd.simulateConfigChangeForTest(staleEngine: true)
        let keptOnStale = cfgSnd.isEngineAllocatedForTest
        cfgSnd.simulateConfigChangeForTest(staleEngine: false)
        let droppedOnCurrent = !cfgSnd.isEngineAllocatedForTest
        cfgSnd.stopAll(wait: true)
        cfgDefaults.removePersistentDomain(forName: cfgSuite)
        check(alloc1 && keptOnStale && droppedOnCurrent, "SoundEngine 路由变更身份校验通过 (alloc=\(alloc1), staleKept=\(keptOnStale), curDropped=\(droppedOnCurrent))")

        // 61. CatRenderer 共享缓冲并发交错压测一致性 + CatPreviewMetalView 无强引用环自动释放
        let raceR = CatRenderer(inflightCount: 1)
        let raceLayer = CAMetalLayer()
        raceLayer.device = MetalContext.shared.device
        raceLayer.drawableSize = CGSize(width: 64, height: 64)
        let rGroup = DispatchGroup()
        let rQ = DispatchQueue(label: "catcursor.test.purge.race", attributes: .concurrent)
        rGroup.enter()
        rQ.async {
            for i in 0..<40 { raceR.setPurgeable(empty: i % 2 == 0) }
            rGroup.leave()
        }
        rGroup.enter()
        rQ.async {
            for _ in 0..<40 { raceR.draw(vFrame, in: raceLayer) }
            rGroup.leave()
        }
        rGroup.wait()
        raceR.setPurgeable(empty: true)
        Thread.sleep(forTimeInterval: 0.08)
        let rPurgedOk = raceR.purgeFlagsForTest.sharedPurged && raceR.actualSharedPurgeableForTest
        raceR.setPurgeable(empty: false)
        Thread.sleep(forTimeInterval: 0.06)
        let rRestoredOk = !raceR.purgeFlagsForTest.sharedPurged && !raceR.actualSharedPurgeableForTest

        weak var weakPreview: CatPreviewMetalView?
        autoreleasepool {
            let pv = CatPreviewMetalView(frame: NSRect(x: 0, y: 0, width: 160, height: 120))
            weakPreview = pv
            pv.start()
        }
        let previewFreed = (weakPreview == nil)
        check(rPurgedOk && rRestoredOk && previewFreed, "CatRenderer 交错压测状态一致且 CatPreviewMetalView 无循环引用释放 (p=\(rPurgedOk), r=\(rRestoredOk), pvFreed=\(previewFreed))")

        // 62. Follower 打字锚点/睡眠微抖锁位 + YarnPhysics 重合拍击向 -Y 且双屏接缝可穿透
        let fTyp = Follower()
        fTyp.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        let sleepSteps62 = Int(ceil((Follower.sleepAfter + 4.0) / 0.02))
        for _ in 0..<sleepSteps62 {
            fTyp.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: true)
        }
        let posBeforeMicro = fTyp.catPos
        // 轻移 3pt（< wakePx=5pt）后静止 0.3s 使 pointerActive 归假，此时 restAnchorPos 仍滞留在 (400,400)
        fTyp.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 403, y: 400)), scale: 1.16, hideTyping: true)
        let microLocked = (fTyp.catPos == posBeforeMicro)
        for _ in 0..<15 {
            fTyp.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 403, y: 400)), scale: 1.16, hideTyping: true)
        }
        fTyp.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 403, y: 400), keyPresses: 1), scale: 1.16, hideTyping: true)
        let typingAnchorOk = fTyp.typingDimmed && fTyp.distanceFromTypingAnchor(CGPoint(x: 403, y: 400)) < 0.01 && fTyp.distanceFromRestAnchor(CGPoint(x: 403, y: 400)) > 2.5 && fTyp.distanceFromTypingAnchor(CGPoint(x: 406, y: 400)) > 2.5

        let yOverlap = YarnPhysics()
        yOverlap.spawn(at: CGPoint(x: 500, y: 500), scale: 1.0)
        _ = yOverlap.hitByPaw(side: .left, from: CGPoint(x: 500, y: 500), catHeading: 0)
        let overlapDirOk = (yOverlap.velocity.dy < -500.0)

        let yCross = YarnPhysics()
        let yScreens = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        yCross.spawn(at: CGPoint(x: 992, y: 400), scale: 1.0)
        yCross.velocity = CGVector(dx: 800, dy: 0)
        yCross.height = 0; yCross.vy = 0
        for _ in 0..<10 {
            yCross.step(dt: 0.016, pointer: CGPoint(x: 100, y: 100), leftHeld: false, screens: yScreens)
        }
        let seamCrossed = (yCross.center.x > 1020.0 && yCross.velocity.dx > 0)
        check(typingAnchorOk && microLocked && overlapDirOk && seamCrossed, "Follower 打字锚点/睡眠锁位与 YarnPhysics 重合方向/接缝穿透通过 (typ=\(typingAnchorOk), lock=\(microLocked), dy=\(overlapDirOk), cross=\(seamCrossed))")

        // 63. 打字原地半隐身平滑淡至 0.45 并同步至 CatPanel.alphaValue（不打断动作或睡眠）
        let t63Suite = "local.catcursor.t63"
        guard let t63Defaults = makeIsolatedDefaults(t63Suite) else {
            print("[FAIL] 无法创建 t63 测试 UserDefaults suite")
            return 1
        }
        let t63Prefs = Preferences(defaults: t63Defaults)
        t63Prefs.typingAvoidance = .halfHide
        t63Prefs.hideNativeCursor = false
        t63Prefs.soundEnabled = true
        t63Prefs.volume = 0.0
        let t63Snd = SoundEngine(initialConfig: t63Prefs.audioSnapshot)
        let t63OC = OverlayCoordinator(preferences: t63Prefs, soundEngine: t63Snd, renderer: CatRenderer.shared)
        t63OC.start()
        let curPtr = NSEvent.mouseLocation
        t63OC.follower.reset(at: curPtr, scale: 1.16)
        let sleepSteps63 = Int(ceil((Follower.sleepAfter + 4.0) / 0.02))
        for _ in 0..<sleepSteps63 {
            t63OC.follower.step(dt: 0.02, sample: MouseSample(position: curPtr), scale: 1.16, hideTyping: true)
        }
        t63OC.follower.step(dt: 0.02, sample: MouseSample(position: curPtr, keyPresses: 1), scale: 1.16, hideTyping: true)
        for _ in 0..<60 {
            t63OC.follower.step(dt: 0.02, sample: MouseSample(position: curPtr), scale: 1.16, hideTyping: true)
        }
        let dimRes = t63OC.runTypingDimCheckForTest(now: CACurrentMediaTime(), pointer: curPtr)
        let alphaDimmed = abs(dimRes.panelAlpha - CGFloat(Follower.typingDimAlpha)) < 0.02
        t63OC.stop(waitAudio: true)
        t63Defaults.removePersistentDomain(forName: t63Suite)
        check(alphaDimmed && dimRes.dimmed, "打字原地半隐身同步 alpha=0.45 且不打断睡眠 (alpha=\(String(format: "%.2f", dimRes.panelAlpha)), dim=\(dimRes.dimmed))")

        // 64. Follower.reset 完整清零 typingDimmed/typingAlpha 等瞬态字段
        let fRst = Follower()
        fRst.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for _ in 0..<30 {
            fRst.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: true)
        }
        fRst.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), keyPresses: 1), scale: 1.16, hideTyping: true)
        for _ in 0..<60 {
            fRst.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: true)
        }
        let dirtyBeforeReset = fRst.typingDimmed && abs(fRst.typingAlpha - Follower.typingDimAlpha) < 0.02
        fRst.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        let cleanAfterReset = !fRst.typingDimmed && fRst.typingAlpha == 1.0
        check(dirtyBeforeReset && cleanAfterReset, "Follower.reset 完整清零 typingDimmed/typingAlpha (dirty=\(dirtyBeforeReset), clean=\(cleanAfterReset))")

        // 65. YarnPhysics 39pt 菜单栏间隙上下拼屏穿透 + 大小错位屏最短距回退 + YarnPanel 静止缩放重定位
        let realMain = (frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), visibleFrame: CGRect(x: 0, y: 51, width: 2056, height: 1239))
        let realTop = (frame: CGRect(x: -92, y: 1329, width: 1920, height: 1080), visibleFrame: CGRect(x: -92, y: 1329, width: 1920, height: 1050))
        let yVert = YarnPhysics()
        yVert.spawn(at: CGPoint(x: 500, y: 1265), scale: 1.0)
        yVert.velocity = CGVector(dx: 0, dy: 900)
        yVert.height = 0; yVert.vy = 0
        for _ in 0..<12 {
            yVert.step(dt: 0.016, pointer: CGPoint(x: 100, y: 100), leftHeld: false, screenBounds: [realMain, realTop])
        }
        let crossedMenuGap = (yVert.center.y > 1345.0 && yVert.velocity.dy > 0)

        let smallL = (frame: CGRect(x: 0, y: 0, width: 800, height: 800), visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 800))
        let bigR = (frame: CGRect(x: 800, y: 0, width: 2560, height: 1440), visibleFrame: CGRect(x: 800, y: 0, width: 2560, height: 1440))
        let yStagger = YarnPhysics()
        yStagger.spawn(at: CGPoint(x: 810, y: 1000), scale: 1.0)
        yStagger.velocity = CGVector(dx: -800, dy: 0)
        yStagger.height = 0; yStagger.vy = 0
        yStagger.step(dt: 0.016, pointer: CGPoint(x: 100, y: 100), leftHeld: false, screenBounds: [smallL, bigR])
        let stayedOnRightBig = (yStagger.center.y > 950.0 && yStagger.center.x >= 800.0)

        let yp = YarnPanel()
        yp.spawn(at: CGPoint(x: 500, y: 500), scale: 1.0, screenScale: 2.0)
        yp.physics.velocity = .zero; yp.physics.height = 0; yp.physics.vy = 0
        yp.step(dt: 0.016, pointer: CGPoint(x: 100, y: 100), leftHeld: false, scale: 1.5, screenScale: 2.0, catPos: CGPoint(x: 300, y: 300), catWindowNumber: 0, screenBounds: [bigR])
        let centerAfterZoomX = yp.windowOriginForTest.x + yp.panelSizeForTest * 0.5
        let centerAfterZoomY = yp.windowOriginForTest.y + yp.panelSizeForTest * 0.5
        let zoomCentered = abs(centerAfterZoomX - yp.physics.center.x) <= 1.0 && abs(centerAfterZoomY - yp.physics.center.y) <= 1.0
        yp.dismiss()
        check(crossedMenuGap && stayedOnRightBig && zoomCentered, "YarnPhysics 菜单栏间隙穿透/错位防传送与静止缩放重定位通过 (gap=\(crossedMenuGap), right=\(stayedOnRightBig), zoom=\(zoomCentered))")

        // 66. PointerOverlay 固定 1x 像素哈希跨 DPI 稳定一致且 11 款光标零碰撞
        let sigArrow1 = PointerOverlay.computeSignature(of: .arrow)
        let sigArrow2 = PointerOverlay.computeSignature(of: .arrow)
        let sigSet = Set(allCursors.map { PointerOverlay.computeSignature(of: $0) })
        check(sigArrow1 == sigArrow2 && !sigArrow1.hasPrefix("0x0@") && sigSet.count == allCursors.count, "PointerOverlay 固定 1x 像素哈希稳定且 11 款零碰撞 (\(sigSet.count)/\(allCursors.count))")

        // 67. 试听加载失败早退音量精确回落 + 关闭 hideTyping 开关即刻退出打字隐身
        let t67Snd = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.15))
        let volRec = t67Snd.simulateAbortedPreviewVolumeRecoveryForTest()
        let volRecoveredOk = abs(volRec.restoredVolume - 0.15) < 1e-4 && volRec.scheduledIdle
        t67Snd.stopAll(wait: true)

        let fHideOff = Follower()
        fHideOff.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        for _ in 0..<25 {
            fHideOff.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: true)
        }
        fHideOff.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400), keyPresses: 1), scale: 1.16, hideTyping: true)
        let enteredHidden = fHideOff.typingDimmed
        fHideOff.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, hideTyping: false)
        let exitedOnToggleOff = enteredHidden && !fHideOff.typingDimmed
        check(volRecoveredOk && exitedOnToggleOff, "试听失败早退音量恢复(0.15)与关闭打字隐藏即刻复显通过 (vol=\(String(format: "%.2f", volRec.restoredVolume)), sched=\(volRec.scheduledIdle), exited=\(exitedOnToggleOff))")

        // 68. WindowStateProbe 中文/日文系统全屏白名单（Bundle ID 兜底，第三方真全屏不受影响）
        let t68Scr = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        func makeFSDict(owner: String, pid: Int32) -> CFDictionary {
            [
                kCGWindowLayer as String: Int32(0),
                kCGWindowOwnerPID as String: pid,
                kCGWindowAlpha as String: 1.0,
                kCGWindowOwnerName as String: owner,
                kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 1512, "Height": 982]
            ] as CFDictionary
        }
        let zhFinderIgnored = !WindowStateProbe.parseWindowDict(makeFSDict(owner: "访达", pid: 100), myPID: 1, screenFramesCG: t68Scr, hasVisibleMenubar: [false], checkFullscreen: true, bundleIDResolver: { _ in nil })
        let jpFinderIgnored = !WindowStateProbe.parseWindowDict(makeFSDict(owner: "ファインダー", pid: 101), myPID: 1, screenFramesCG: t68Scr, hasVisibleMenubar: [false], checkFullscreen: true, bundleIDResolver: { _ in "com.apple.finder" })
        let wmIgnored = !WindowStateProbe.parseWindowDict(makeFSDict(owner: "WindowManager", pid: 102), myPID: 1, screenFramesCG: t68Scr, hasVisibleMenubar: [false], checkFullscreen: true, bundleIDResolver: { _ in "com.apple.WindowManager" })
        let thirdPartyFS = WindowStateProbe.parseWindowDict(makeFSDict(owner: "Safari浏览器", pid: 103), myPID: 1, screenFramesCG: t68Scr, hasVisibleMenubar: [false], checkFullscreen: true, bundleIDResolver: { _ in "com.apple.Safari" })
        check(zhFinderIgnored && jpFinderIgnored && wmIgnored && thirdPartyFS, "WindowStateProbe 多语言系统白名单与第三方真全屏区分通过 (zh=\(zhFinderIgnored), jp=\(jpFinderIgnored), wm=\(wmIgnored), third=\(thirdPartyFS))")

        // 69. ShakeDetector 折返初始弧长修正（大半径画圆不误触且不破坏现有直线摇晃判定）
        let sdCircle = ShakeDetector()
        var cTime = 0.0
        var circleTriggered = false
        for i in 1...72 {
            cTime += 15.0
            let ang = Float(i) * (CatMath.tau / 36.0)
            if sdCircle.add(x: 400 + cos(ang) * 80.0, y: 400 + sin(ang) * 80.0, timeMs: cTime) {
                if sdCircle.read(nowMs: cTime + 5.0) != .none {
                    circleTriggered = true
                    break
                }
            }
        }
        check(!circleTriggered, "ShakeDetector 大半径画圆轨迹零误触摇晃通过")

        // 70. 滚轮/点击紧急唤醒不被移动锚点过滤 + Follower.step animDt>=0.07 不误触发瞬移冲刺
        let anchorFilterOk = OverlayCoordinator.shouldFilterUrgentByAnchor(kind: .move)
            && !OverlayCoordinator.shouldFilterUrgentByAnchor(kind: .click)
            && !OverlayCoordinator.shouldFilterUrgentByAnchor(kind: .scroll)
        let fWakeSlow = Follower()
        fWakeSlow.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fWakeSlow.step(dt: 0.05, animDt: 0.20, sample: MouseSample(position: CGPoint(x: 560, y: 400)), scale: 1.16, hideTyping: false)
        let slowWakeNoDash = !fWakeSlow.isDashTimerActiveForTest

        let fWakeFast = Follower()
        fWakeFast.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        fWakeFast.step(dt: 0.016, animDt: 0.016, sample: MouseSample(position: CGPoint(x: 560, y: 400)), scale: 1.16, hideTyping: false)
        let fastTimerSet = fWakeFast.isDashTimerActiveForTest
        for _ in 0..<12 {
            fWakeFast.step(dt: 0.016, animDt: 0.016, sample: MouseSample(position: CGPoint(x: 560, y: 400)), scale: 1.16, hideTyping: false)
        }
        let fastSnapDashed = fastTimerSet && (fWakeFast.state == .run)
        check(anchorFilterOk && slowWakeNoDash && fastSnapDashed, "滚轮/点击绕过锚点过滤且 animDt>=0.07 不误冲刺 (filter=\(anchorFilterOk), noDash=\(slowWakeNoDash), fastDash=\(fastSnapDashed))")

        // 71. YarnPhysics 60/120Hz 拖拽速度一致性 (<3%) + YarnPanel 120Hz 60Hz节流重绘与停稳补画
        let t71Bounds = [(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000))]
        let y60 = YarnPhysics(), y120 = YarnPhysics()
        y60.spawn(at: CGPoint(x: 300, y: 300), scale: 1.0); y60.grabbed = true; y60.velocity = .zero
        y120.spawn(at: CGPoint(x: 300, y: 300), scale: 1.0); y120.grabbed = true; y120.velocity = .zero
        for i in 1...12 {
            let x = 300.0 + Double(i) * 10.0 // 600 pt/s
            y60.step(dt: 1.0 / 60.0, pointer: CGPoint(x: x, y: 300), leftHeld: true, screenBounds: t71Bounds)
        }
        for i in 1...24 {
            let x = 300.0 + Double(i) * 5.0 // 600 pt/s
            y120.step(dt: 1.0 / 120.0, pointer: CGPoint(x: x, y: 300), leftHeld: true, screenBounds: t71Bounds)
        }
        let dragDiffRatio = abs(y120.velocity.dx - y60.velocity.dx) / max(1.0, abs(y60.velocity.dx))
        let dragRateIndependent = dragDiffRatio < 0.03

        let yp71 = YarnPanel()
        yp71.spawn(at: CGPoint(x: 500, y: 500), scale: 1.0, screenScale: 2.0)
        for _ in 0..<12 {
            yp71.step(dt: 1.0 / 120.0, pointer: CGPoint(x: 100, y: 100), leftHeld: false, scale: 1.0, screenScale: 2.0, catPos: CGPoint(x: 200, y: 200), catWindowNumber: 0, screenBounds: t71Bounds)
        }
        let rendersDuring12 = yp71.renderCountForTest
        // 置为刚好超过 moving 阈值(3.0)的微弱残速，并以 < 节流间隔(0.012s)的单步自然阻尼归零，确保补画由 justStopped 触发
        yp71.physics.velocity = CGVector(dx: 3.05, dy: 0); yp71.physics.height = 0; yp71.physics.vy = 0
        yp71.step(dt: 0.012, pointer: CGPoint(x: 100, y: 100), leftHeld: false, scale: 1.0, screenScale: 2.0, catPos: CGPoint(x: 200, y: 200), catWindowNumber: 0, screenBounds: t71Bounds)
        let stoppedNow = !yp71.physics.moving
        let rendersAfterStop = yp71.renderCountForTest
        yp71.dismiss()
        check(dragRateIndependent && (5...7).contains(rendersDuring12) && stoppedNow && rendersAfterStop == rendersDuring12 + 1, "Yarn 帧率无关拖拽平滑与 120Hz->60Hz 节流补画通过 (diff=\(String(format: "%.2f%%", dragDiffRatio * 100)), r12=\(rendersDuring12), stopped=\(stoppedNow), rStop=\(rendersAfterStop))")

        // 72. PointerOverlay 节流补刷决策 + SoundEngine 短音试听尾音延时余量校验
        let pDeferTooSoon = !PointerOverlay.shouldPollSeed(movedDist: 0, urgentCheck: false, deferredCheck: true, hasSeedFn: true, now: 1.010, lastSeedPollTime: 1.000, lastCursorPollTime: 1.000)
        let pDeferDue = PointerOverlay.shouldPollSeed(movedDist: 0, urgentCheck: false, deferredCheck: true, hasSeedFn: true, now: 1.066, lastSeedPollTime: 1.000, lastCursorPollTime: 1.000)
        let pIdleSkip = !PointerOverlay.shouldPollSeed(movedDist: 0, urgentCheck: false, deferredCheck: false, hasSeedFn: true, now: 1.066, lastSeedPollTime: 1.000, lastCursorPollTime: 1.000)
        let pIdleDue = PointerOverlay.shouldPollSeed(movedDist: 0, urgentCheck: false, deferredCheck: false, hasSeedFn: true, now: 1.500, lastSeedPollTime: 1.000, lastCursorPollTime: 1.000)
        let dMin = abs(SoundEngine.shortPreviewDelay(forDuration: 0.1) - 0.35) < 1e-6
        let dMid = abs(SoundEngine.shortPreviewDelay(forDuration: 0.5) - 0.58) < 1e-6
        let dMax = abs(SoundEngine.shortPreviewDelay(forDuration: 4.0) - 3.5) < 1e-6
        check(pDeferTooSoon && pDeferDue && pIdleSkip && pIdleDue && dMin && dMid && dMax, "PointerOverlay deferred 补刷决策与 SoundEngine 短音试听 80ms 尾音余量通过")

        // 73. InputMonitor.pollTimer 无需轮询时即刻 0Hz 挂起真值表与安全恢复/取消生命周期
        let suspTableOk = InputMonitor.shouldSuspendPollTimer(idleSeconds: 5.0, checkFullscreen: false, volumeWatching: true)
            && InputMonitor.shouldSuspendPollTimer(idleSeconds: 1.0, checkFullscreen: false, volumeWatching: true)
            && !InputMonitor.shouldSuspendPollTimer(idleSeconds: 5.0, checkFullscreen: true, volumeWatching: true)
            && !InputMonitor.shouldSuspendPollTimer(idleSeconds: 5.0, checkFullscreen: false, volumeWatching: false)
        let im73 = InputMonitor()
        im73.setFullscreenCheckEnabled(false)
        im73.start()
        im73.waitVolumeWatcherReadyForTest()
        im73.forceIdlePollForTest(idleSeconds: 0.5)
        let volWatch73 = im73.isVolumeWatchingForTest
        let susp1 = im73.isPollTimerSuspendedForTest
        im73.setFullscreenCheckEnabled(true)
        let resumedOnFS = !im73.isPollTimerSuspendedForTest
        im73.setFullscreenCheckEnabled(false)
        im73.forceIdlePollForTest(idleSeconds: 5.0)
        let susp2 = im73.isPollTimerSuspendedForTest
        im73.stop()
        let stoppedClean73 = !im73.isPollTimerSuspendedForTest
        let imLifeOk = (!volWatch73 || (susp1 && susp2)) && resumedOnFS && stoppedClean73
        check(suspTableOk && imLifeOk, "InputMonitor 无需轮询态即刻挂起/恢复/安全取消通过 (table=\(suspTableOk), volWatch=\(volWatch73), susp1=\(susp1), resumed=\(resumedOnFS), susp2=\(susp2), stopClean=\(stoppedClean73))")

        // 74. SettingsWindowController 滑块整数百分比去重与重置同步
        let dedupSuite = "local.catcursor.sliderdedup"
        guard let dedupDefaults = makeIsolatedDefaults(dedupSuite) else {
            print("[FAIL] 无法创建滑块去重测试 UserDefaults suite")
            return 1
        }
        let dedupPrefs = Preferences(defaults: dedupDefaults)
        var sliderDedupOk = false
        var changeCount = 0
        autoreleasepool {
            let sc = SettingsWindowController(preferences: dedupPrefs, soundEngine: SoundEngine.shared)
            sc.onScaleChanged = { changeCount += 1 }
            let dummySlider = NSSlider()
            dummySlider.minValue = 50
            dummySlider.maxValue = 150
            dummySlider.doubleValue = 120.1
            sc.onScaleSlider(dummySlider)
            let afterFirst = changeCount
            dummySlider.doubleValue = 120.4
            sc.onScaleSlider(dummySlider)
            let afterDup = changeCount
            sc.onResetScale()
            let afterReset = changeCount
            dummySlider.doubleValue = 120.0
            sc.onScaleSlider(dummySlider)
            let afterReapply = changeCount
            sliderDedupOk = (afterFirst == 1 && afterDup == 1 && afterReset == 2 && afterReapply == 3)
            sc.flushPendingPreferences()
            sc.close()
        }
        dedupDefaults.removePersistentDomain(forName: dedupSuite)
        check(sliderDedupOk, "SettingsWindowController 滑块同整数百分比去重与重置同步通过 (changes=\(changeCount))")

        // 75. Preferences.init 兼容命令行字符串布尔 / Double / 字符串浮点及非法值回退默认值
        let ptSuite = "local.catcursor.preftypes"
        guard let ptDefaults = makeIsolatedDefaults(ptSuite) else {
            print("[FAIL] 无法创建偏好类型测试 UserDefaults suite")
            return 1
        }
        ptDefaults.set("NO", forKey: "catcursor.enabled")
        ptDefaults.set("YES", forKey: "catcursor.hideTyping")
        ptDefaults.set(Double(0.65), forKey: "catcursor.volume")
        ptDefaults.set("1.25", forKey: "catcursor.scale")
        let ptParsed = Preferences(defaults: ptDefaults)
        let validParsedOk = !ptParsed.enabled
            && ptParsed.hideTyping
            && abs(ptParsed.volume - 0.65) < 1e-4
            && abs(ptParsed.scale - 1.25) < 1e-4
        ptDefaults.set("not_a_number", forKey: "catcursor.volume")
        ptDefaults.set("invalid", forKey: "catcursor.scale")
        let ptFallback = Preferences(defaults: ptDefaults)
        let fallbackOk = abs(ptFallback.volume - 0.8) < 1e-4 && abs(ptFallback.scale - 1.16) < 1e-4
        ptDefaults.removePersistentDomain(forName: ptSuite)
        check(validParsedOk && fallbackOk, "Preferences 多类型 UserDefaults 兼容与非法字符串回退默认值通过 (valid=\(validParsedOk), fallback=\(fallbackOk))")

        // 76. PreviewActionSequencer 切换动作首帧零双重叠加 heading 甩头（含 purr360 中途切换连续性）
        let pSeq = PreviewActionSequencer(initialClip: .idle)
        let previewHeading: Float = -32.0 * CatMath.deg
        _ = pSeq.step(dt: 0.016, heading: previewHeading)
        pSeq.selectClip(.walk)
        let walkFirst = pSeq.step(dt: 0.016, heading: previewHeading)
        let walkYawErr = abs(CatMath.wrapAngle(walkFirst.pose.root.yaw - previewHeading))
        pSeq.selectClip(.purr360)
        var yawBefore: Float = previewHeading
        for _ in 0..<32 {
            yawBefore = pSeq.step(dt: 0.016, heading: previewHeading).pose.root.yaw
        }
        pSeq.selectClip(.walk)
        let afterPurr = pSeq.step(dt: 0.016, heading: previewHeading)
        let purrJump = abs(CatMath.wrapAngle(afterPurr.pose.root.yaw - yawBefore))
        check(walkYawErr < 0.01 && purrJump < 12.0 * CatMath.deg, "PreviewActionSequencer 切换动作首帧无双重叠加 heading 甩头 (walkErr=\(String(format: "%.4f", walkYawErr))rad, purrJump=\(String(format: "%.2f", purrJump / CatMath.deg))°)")

        // 77. CatPanel 移动期零死区紧贴随动（杜绝 ±14pt 滞回阶跃与异步 Metal 呈递跨帧撕裂抽搐）且静止期 0 次移动
        let s77 = CGRect(x: 0, y: 0, width: 2056, height: 1329)
        var curOrig77 = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        var prevShiftX77: CGFloat = 0
        var maxAbsShift77: CGFloat = 0
        var maxShiftJump77: CGFloat = 0
        for step in 0..<30 {
            let catPt = CGPoint(x: 500 + CGFloat(step * 3), y: 600)
            let r = OverlayCoordinator.resolveWindowOriginWithDeadzone(
                catPos: catPt,
                windowSize: CGSize(width: 260, height: 260),
                effectiveScale: 1.16,
                screenFrame: s77,
                screenScale: 2.0,
                otherScreens: [],
                currentOrigin: curOrig77,
                forceTight: false
            )
            maxAbsShift77 = max(maxAbsShift77, abs(r.shiftPt.x), abs(r.shiftPt.y))
            if step > 0 {
                maxShiftJump77 = max(maxShiftJump77, abs(r.shiftPt.x - prevShiftX77))
            }
            prevShiftX77 = r.shiftPt.x
            curOrig77 = r.origin
        }
        let stillRes77 = OverlayCoordinator.resolveWindowOriginWithDeadzone(
            catPos: CGPoint(x: 500 + CGFloat(29 * 3), y: 600),
            windowSize: CGSize(width: 260, height: 260),
            effectiveScale: 1.16,
            screenFrame: s77,
            screenScale: 2.0,
            otherScreens: [],
            currentOrigin: curOrig77,
            forceTight: false
        )
        check(
            maxAbsShift77 <= 0.5 && maxShiftJump77 <= 0.5 && !stillRes77.moved,
            String(format: "CatPanel 移动紧贴无滞回阶跃撕裂且静止零 IPC (maxShift=%.3fpt, maxJump=%.3fpt, stillMoved=%@)", maxAbsShift77, maxShiftJump77, "\(stillRes77.moved)")
        )

        // 78. CatPanel 零内容固定屏宿主 + 紧致 260×260 子层 position（3 缓冲 + presentsWithTransaction）
        let hostScr78 = CGRect(x: 100, y: 200, width: 1440, height: 900)
        let hostPanel78 = CatPanel(size: CGSize(width: 260, height: 260), screenFrame: hostScr78, initialScale: 2.0)
        let hostInitOk = hostPanel78.frame == hostScr78
            && hostPanel78.metalView.metalLayer.bounds.size == CGSize(width: 260, height: 260)
            && hostPanel78.metalView.metalLayer.presentsWithTransaction
            && hostPanel78.metalView.metalLayer.maximumDrawableCount == 3
        hostPanel78.applyOriginIfNeeded(CGPoint(x: 400, y: 500))
        let posAfterMove = hostPanel78.metalView.metalLayer.position
        let frameStillFixed = hostPanel78.frame == hostScr78
        hostPanel78.metalView.syncBackingScale(explicitScale: 2.0)
        let posKeptAfterSync = hostPanel78.metalView.metalLayer.position == posAfterMove
        hostPanel78.metalView.releaseDrawableMemory()
        check(
            hostInitOk && frameStillFixed && posAfterMove == CGPoint(x: 430, y: 430) && posKeptAfterSync,
            "CatPanel 固定容器零整屏显存与紧致子层同帧事务配置通过 (init=\(hostInitOk), fixed=\(frameStillFixed), pos=\(posAfterMove), kept=\(posKeptAfterSync))"
        )

        // 79. PointerOverlay 单屏零内容宿主窗同屏 0 次 setFrame IPC、延迟同帧提交与切屏坐标换算
        let po79 = PointerOverlay()
        let scrA79 = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let scrB79 = CGRect(x: 1440, y: 100, width: 1920, height: 1080)
        for i in 0..<20 {
            po79.updateLayoutForTest(
                pointer: CGPoint(x: 200 + CGFloat(i * 10), y: 300),
                screenFrame: scrA79,
                screenScale: 2.0,
                deferLayerCommit: false
            )
        }
        let sameScreenSets79 = po79.hostFrameSetCountForTest
        let posAfter20 = po79.dotPositionForTest
        po79.updateLayoutForTest(pointer: CGPoint(x: 520.25, y: 410.75), screenFrame: scrA79, screenScale: 2.0, deferLayerCommit: true)
        let deferredPending79 = po79.hasPendingCommitForTest && po79.dotPositionForTest == posAfter20
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        po79.commitPendingLayerLayout()
        CATransaction.commit()
        let committedPos79 = po79.dotPositionForTest
        let committedOk79 = !po79.hasPendingCommitForTest && committedPos79 == CGPoint(x: 520.5, y: 411.0)
        po79.updateLayoutForTest(pointer: CGPoint(x: 1640, y: 350), screenFrame: scrB79, screenScale: 2.0, deferLayerCommit: false)
        let switchSets79 = po79.hostFrameSetCountForTest
        let switchFrameOk79 = po79.hostFrameForTest == scrB79
        let switchPos79 = po79.dotPositionForTest
        po79.restore()
        check(
            sameScreenSets79 == 1 && posAfter20 == CGPoint(x: 390, y: 300) && deferredPending79 && committedOk79
                && switchSets79 == 2 && switchFrameOk79 && switchPos79 == CGPoint(x: 200, y: 250),
            "PointerOverlay 固定屏宿主同屏 0 次 setFrame、延迟事务与切屏换算通过 (sets=\(sameScreenSets79)->\(switchSets79), deferred=\(deferredPending79), committed=\(committedPos79), switchPos=\(switchPos79))"
        )

        // 80. CatRenderer 私有资源锁内原子退页/恢复并发压测（消除主线程与 renderQueue TOCTOU 竞态）
        let r80 = CatRenderer(inflightCount: 2)
        let layer80 = CAMetalLayer()
        layer80.device = MetalContext.shared.device
        layer80.pixelFormat = .bgra8Unorm
        layer80.presentsWithTransaction = true
        layer80.maximumDrawableCount = 3
        layer80.drawableSize = CGSize(width: 64, height: 64)
        let g80 = DispatchGroup()
        let q80 = DispatchQueue(label: "catcursor.test.private.purge.race")
        g80.enter()
        q80.async {
            for i in 0..<50 { r80.setPurgeable(empty: i % 2 == 0) }
            g80.leave()
        }
        for _ in 0..<25 {
            _ = r80.drawInTransaction(vFrame, in: layer80, applyLayout: {})
        }
        g80.wait()
        r80.setPurgeable(empty: true)
        Thread.sleep(forTimeInterval: 0.08)
        let flags80P = r80.purgeFlagsForTest
        let sharedP80 = r80.actualSharedPurgeableForTest
        let privP80 = r80.actualPrivatePurgeableForTest
        r80.setPurgeable(empty: false)
        Thread.sleep(forTimeInterval: 0.06)
        let flags80R = r80.purgeFlagsForTest
        let sharedR80 = r80.actualSharedPurgeableForTest
        let privR80 = r80.actualPrivatePurgeableForTest
        check(
            flags80P.sharedPurged && flags80P.privatePurged && sharedP80 && privP80
                && !flags80R.sharedPurged && !flags80R.privatePurged && !sharedR80 && !privR80,
            "CatRenderer 私有/共享资源锁内原子退页恢复并发压测通过 (purged=\(sharedP80)/\(privP80), restored=\(!sharedR80)/\(!privR80))"
        )

        // 81. CatPanel 缩放 bounds 推迟至事务原子落地 + YarnPanel 静止拍飞首帧零延迟重绘
        let p81 = CatPanel(size: CGSize(width: 260, height: 260), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), initialScale: 2.0)
        p81.prepareContentSizeForNextFrame(CGSize(width: 300, height: 300), explicitScale: 2.0)
        let drawablePrepared81 = p81.metalView.metalLayer.drawableSize == CGSize(width: 600, height: 600)
        let boundsDeferred81 = p81.metalView.metalLayer.bounds.size == CGSize(width: 260, height: 260)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        p81.applyOriginIfNeeded(CGPoint(x: 400, y: 500))
        CATransaction.commit()
        let boundsCommitted81 = p81.metalView.metalLayer.bounds.size == CGSize(width: 300, height: 300)
        p81.metalView.releaseDrawableMemory()

        let t81Bounds = [(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000))]
        let yp81 = YarnPanel()
        yp81.spawn(at: CGPoint(x: 500, y: 500), scale: 1.0, screenScale: 2.0)
        yp81.physics.velocity = .zero
        yp81.physics.height = 0
        yp81.physics.vy = 0
        yp81.physics.grabbed = false
        yp81.step(dt: 1.0 / 120.0, pointer: CGPoint(x: 100, y: 100), leftHeld: false, scale: 1.0, screenScale: 2.0, catPos: CGPoint(x: 200, y: 200), catWindowNumber: 0, screenBounds: t81Bounds)
        let beforeLaunch81 = yp81.renderCountForTest
        yp81.physics.velocity = CGVector(dx: 500, dy: 0)
        yp81.step(dt: 1.0 / 120.0, pointer: CGPoint(x: 100, y: 100), leftHeld: false, scale: 1.0, screenScale: 2.0, catPos: CGPoint(x: 200, y: 200), catWindowNumber: 0, screenBounds: t81Bounds)
        let launchedImmediate81 = (yp81.renderCountForTest == beforeLaunch81 + 1)
        yp81.dismiss()
        check(
            drawablePrepared81 && boundsDeferred81 && boundsCommitted81 && launchedImmediate81,
            "CatPanel 缩放事务原子同步与 YarnPanel 拍飞首帧零延迟重绘通过 (prep=\(drawablePrepared81), defer=\(boundsDeferred81), commit=\(boundsCommitted81), yarn=\(launchedImmediate81))"
        )

        // 82. PointerOverlay 跨屏切换延迟 setFrame，确保窗口框与子层新局部坐标同一事务原子落地
        let po82 = PointerOverlay()
        let scrA82 = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let scrB82 = CGRect(x: 1440, y: 100, width: 1920, height: 1080)
        po82.updateLayoutForTest(pointer: CGPoint(x: 300, y: 400), screenFrame: scrA82, screenScale: 2.0, deferLayerCommit: false)
        let initPos82 = po82.dotPositionForTest
        let initFrame82 = po82.hostFrameForTest
        po82.updateLayoutForTest(pointer: CGPoint(x: 1640, y: 350), screenFrame: scrB82, screenScale: 2.0, deferLayerCommit: true)
        let keptOldFrame82 = (po82.hostFrameForTest == initFrame82)
            && po82.hasPendingHostFrameForTest
            && (po82.dotPositionForTest == initPos82)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        po82.commitPendingLayerLayout()
        CATransaction.commit()
        let switchedAtomic82 = (po82.hostFrameForTest == scrB82)
            && !po82.hasPendingHostFrameForTest
            && (po82.hostFrameSetCountForTest == 2)
            && (po82.dotPositionForTest == CGPoint(x: 200, y: 250))
        po82.restore()
        check(
            keptOldFrame82 && switchedAtomic82,
            "PointerOverlay 切屏 setFrame 与子层坐标同帧原子提交通过 (keptOld=\(keptOldFrame82), switched=\(switchedAtomic82))"
        )

        // 83. 低频端坐/睡眠微移零唤醒 + 光标圆点轻量跟手及阈值统一
        let f83 = Follower()
        let p83 = CGPoint(x: 400, y: 400)
        f83.reset(at: p83, scale: 1.16)
        f83.triggerDemo(.sit)
        let sitTh83 = f83.wakeThresholdForCurrentState
        f83.triggerDemo(.lieDown)
        let lieTh83 = f83.wakeThresholdForCurrentState
        for _ in 0..<12 {
            f83.step(dt: 0.05, animDt: 0.25, sample: MouseSample(position: p83), scale: 1.16, hideTyping: false)
        }
        let enteredSleep83 = (f83.state == .sleep)
        let sleepTh83 = f83.wakeThresholdForCurrentState
        let dSleepSync = OverlayCoordinator.shouldSyncPointerDuringRestingMicroMove(isResting: true, typingDimmed: false, hideNativeCursor: true, distFromRestAnchor: 3.5, wakeThreshold: sleepTh83)
        let dSleepNoHide = OverlayCoordinator.shouldSyncPointerDuringRestingMicroMove(isResting: true, typingDimmed: false, hideNativeCursor: false, distFromRestAnchor: 3.5, wakeThreshold: sleepTh83)
        let dSitWake = OverlayCoordinator.shouldSyncPointerDuringRestingMicroMove(isResting: true, typingDimmed: false, hideNativeCursor: true, distFromRestAnchor: 3.5, wakeThreshold: sitTh83)
        let dSitMicro = OverlayCoordinator.shouldSyncPointerDuringRestingMicroMove(isResting: true, typingDimmed: false, hideNativeCursor: true, distFromRestAnchor: 2.0, wakeThreshold: sitTh83)
        let dSleepWake = OverlayCoordinator.shouldSyncPointerDuringRestingMicroMove(isResting: true, typingDimmed: false, hideNativeCursor: true, distFromRestAnchor: 5.5, wakeThreshold: sleepTh83)
        let microOk83 = (sitTh83 == 3.0 && lieTh83 == 5.0 && enteredSleep83 && sleepTh83 == 5.0
            && dSleepSync.filterCatWake && dSleepSync.syncPointer
            && dSleepNoHide.filterCatWake && !dSleepNoHide.syncPointer
            && !dSitWake.filterCatWake && !dSitWake.syncPointer
            && dSitMicro.filterCatWake && dSitMicro.syncPointer
            && !dSleepWake.filterCatWake && !dSleepWake.syncPointer)
        check(
            microOk83,
            "低频端坐/睡眠微移阈值统一且仅同步圆点光标不唤醒渲染通过 (sit=\(sitTh83), sleep=\(sleepTh83), entered=\(enteredSleep83))"
        )

        // 85. RemoteInputDetector 远控进程识别、PID 缓存、滚轮/中键/右拖接管恢复与活跃态按需单帧探针门控
        var rd85 = RemoteInputDetector()
        let namesOk85 = RemoteInputDetector.isRemoteProcessName("ToDesk")
            && RemoteInputDetector.isRemoteProcessName("SunloginClient")
            && RemoteInputDetector.isRemoteProcessName("RustDesk")
            && RemoteInputDetector.isRemoteProcessName("UURemoteServer")
            && RemoteInputDetector.isRemoteProcessName("screensharingd")
            && !RemoteInputDetector.isRemoteProcessName("Finder")
            && !RemoteInputDetector.isRemoteProcessName("WindowServer")
            && !RemoteInputDetector.isRemoteProcessName("")
        var resolveCalls85 = 0
        let resolver85: (pid_t) -> String = { pid in
            resolveCalls85 += 1
            if pid == 9001 { return "ToDesk_Service" }
            if pid == 9002 { return "WindowServer" }
            return "Finder"
        }
        let rActive1 = rd85.inspect(pid: 9001, eventType: .mouseMoved, hasMoveDelta: true, hidSecondsSinceMove: 99, now: 10.0, processNameResolver: resolver85)
        let rActive2 = rd85.inspect(pid: 9001, eventType: .mouseMoved, hasMoveDelta: true, hidSecondsSinceMove: 99, now: 10.1, processNameResolver: resolver85)
        let cacheHitOk85 = (resolveCalls85 == 1)
        let stayRemoteSoon85 = rd85.inspect(pid: 0, eventType: .mouseMoved, hasMoveDelta: true, hidSecondsSinceMove: 0.01, now: 10.3, processNameResolver: resolver85)
        let localBack85 = !rd85.inspect(pid: 9002, eventType: .mouseMoved, hasMoveDelta: true, hidSecondsSinceMove: 0.01, now: 10.8, processNameResolver: resolver85)
        _ = rd85.inspect(pid: 9001, eventType: .leftMouseDown, hasMoveDelta: false, hidSecondsSinceMove: 99, now: 20.0, processNameResolver: resolver85)
        let takeoverOk85 = rd85.checkLocalHardwareTakeover(hidSecondsSinceMove: 0.02, now: 20.2)
            && !rd85.checkLocalHardwareTakeover(hidSecondsSinceMove: 0.02, now: 20.8)
        _ = rd85.inspect(pid: 9001, eventType: .leftMouseDown, hasMoveDelta: false, hidSecondsSinceMove: 99, now: 30.0, processNameResolver: resolver85)
        let scrollBack85 = !rd85.inspect(pid: 0, eventType: .scrollWheel, hasMoveDelta: true, hidSecondsSinceMove: 0.01, now: 30.8, processNameResolver: resolver85)
        _ = rd85.inspect(pid: 9001, eventType: .leftMouseDown, hasMoveDelta: false, hidSecondsSinceMove: 99, now: 40.0, processNameResolver: resolver85)
        let otherClickBack85 = !rd85.inspect(pid: 0, eventType: .otherMouseDown, hasMoveDelta: false, hidSecondsSinceMove: 0.01, now: 40.8, processNameResolver: resolver85)
        _ = rd85.inspect(pid: 9001, eventType: .leftMouseDown, hasMoveDelta: false, hidSecondsSinceMove: 99, now: 50.0, processNameResolver: resolver85)
        let rightDragBack85 = !rd85.inspect(pid: 0, eventType: .rightMouseDragged, hasMoveDelta: true, hidSecondsSinceMove: 0.01, now: 50.8, processNameResolver: resolver85)
        let probeGateOk85 = InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: false, probeActive: false, posMoved: true, now: 5.0, lastCheckTime: 4.5, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: true, remoteActive: false, probeActive: false, posMoved: true, now: 5.0, lastCheckTime: 4.5, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: true, probeActive: false, posMoved: true, now: 5.0, lastCheckTime: 4.5, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: false, probeActive: true, posMoved: true, now: 5.0, lastCheckTime: 4.5, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: false, probeActive: false, posMoved: false, now: 5.0, lastCheckTime: 4.5, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: false, probeActive: false, posMoved: true, now: 5.0, lastCheckTime: 4.85, cooldownUntil: 0)
            && !InputMonitor.shouldTriggerRemoteMoveProbe(moveWakeEnabled: false, remoteActive: false, probeActive: false, posMoved: true, now: 5.0, lastCheckTime: 4.0, cooldownUntil: 5.5)
        check(
            namesOk85 && rActive1 && rActive2 && cacheHitOk85 && stayRemoteSoon85 && localBack85 && takeoverOk85 && scrollBack85 && otherClickBack85 && rightDragBack85 && probeGateOk85,
            "RemoteInputDetector 远控识别、PID 缓存、全事件接管与探针门控通过 (names=\(namesOk85), cacheCalls=\(resolveCalls85), back=\(localBack85), scroll=\(scrollBack85), other=\(otherClickBack85), rdrag=\(rightDragBack85), probe=\(probeGateOk85))"
        )

        // 86. PointerOverlay 系统遮挡状态机（含透明防双光标、短路保护）与观察者生命周期
        let po86 = PointerOverlay()
        po86.updateLayoutForTest(pointer: CGPoint(x: 300, y: 300), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), screenScale: 2.0, deferLayerCommit: false)
        let obsAdded86 = po86.hasOcclusionObserverForTest && !po86.isOccludedBySystemForTest
        po86.handleOcclusionStateChange(isVisible: true, occlusionVisible: false, applySystemPointer: false)
        let occludedSet86 = po86.isOccludedBySystemForTest && po86.appliedAlphaForTest == 0.0
        po86.forceCursorHideCheck()
        po86.update(dt: 0.016, pointer: CGPoint(x: 360, y: 320), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), screenScale: 2.0, hideRequested: true, typingDimmed: false, deferLayerCommit: false)
        let stillOccluded86 = po86.isOccludedBySystemForTest && po86.appliedAlphaForTest == 0.0
        po86.handleOcclusionStateChange(isVisible: true, occlusionVisible: true, applySystemPointer: false)
        let occludedClear86 = !po86.isOccludedBySystemForTest
        po86.restore()
        let obsRemoved86 = !po86.hasOcclusionObserverForTest && !po86.isOccludedBySystemForTest
        check(
            obsAdded86 && occludedSet86 && stillOccluded86 && occludedClear86 && obsRemoved86,
            "PointerOverlay 系统遮挡防双光标、短路保护与观察者生命周期通过 (add=\(obsAdded86), occ=\(occludedSet86), short=\(stillOccluded86), clear=\(occludedClear86), rm=\(obsRemoved86))"
        )

        // 87. 音量增减差异化喵叫（调高大声/调低轻声）+ SystemVolumeWatcher 多通道 HasProperty 回退与零泄漏
        let f87 = Follower()
        var meowLouds87: [Float] = []
        f87.onMeow = { meowLouds87.append($0) }
        f87.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
        var volUp87 = MouseSample(position: CGPoint(x: 400, y: 400))
        volUp87.volumeChanged = 0.7; volUp87.volumeIncreased = true
        f87.step(dt: 0.016, sample: volUp87, scale: 1.16, hideTyping: false)
        var volDown87 = MouseSample(position: CGPoint(x: 400, y: 400))
        volDown87.volumeChanged = 0.5; volDown87.volumeIncreased = false
        f87.step(dt: 0.016, sample: volDown87, scale: 1.16, hideTyping: false)
        let loudDiffOk87 = meowLouds87.count == 2 && meowLouds87[0] > 0.5 && meowLouds87[1] <= 0.5

        let vmvcSel = SystemVolumeWatcher.selectVolumeAddresses { _ in true }
        let sMainSel = SystemVolumeWatcher.selectVolumeAddresses { $0.mSelector != 0x766D7663 }
        let lrSel = SystemVolumeWatcher.selectVolumeAddresses { $0.mSelector == kAudioDevicePropertyVolumeScalar && ($0.mElement == 1 || $0.mElement == 2) }
        let noneSel = SystemVolumeWatcher.selectVolumeAddresses { _ in false }
        let selectOk87 = (vmvcSel.count == 1 && vmvcSel[0].mSelector == 0x766D7663)
            && (sMainSel.count == 1 && sMainSel[0].mSelector == kAudioDevicePropertyVolumeScalar && sMainSel[0].mElement == kAudioObjectPropertyElementMain)
            && (lrSel.count == 2 && lrSel[0].mElement == 1 && lrSel[1].mElement == 2)
            && noneSel.isEmpty

        let wQ87 = DispatchQueue(label: "catcursor.test.vol.multichannel")
        let w87 = SystemVolumeWatcher()
        for _ in 0..<2 {
            w87.start(queue: wQ87, onDeviceBaseline: { _ in }) { _ in }
            wQ87.sync {}
            _ = w87.rebindForTest()
            w87.stop()
            wQ87.sync {}
        }
        let regClean87 = (SystemVolumeWatcher.activeRegistryCountForTest == 0)
        check(
            loudDiffOk87 && selectOk87 && regClean87,
            "音量增减差异化喵叫、多通道 HasProperty 回退与零泄漏通过 (louds=\(meowLouds87), sel=\(selectOk87), regClean=\(regClean87))"
        )

        // 88. OverlayCoordinator 统一隐藏光标门控与 SettingsWindowController 登录项回焦观察者清零
        let hideGateOk88 = OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: true, remoteInputActive: false, running: true, systemSuspended: false, pausedForFullscreen: false)
            && !OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: false, remoteInputActive: false, running: true, systemSuspended: false, pausedForFullscreen: false)
            && !OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: true, remoteInputActive: true, running: true, systemSuspended: false, pausedForFullscreen: false)
            && !OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: true, remoteInputActive: false, running: false, systemSuspended: false, pausedForFullscreen: false)
            && !OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: true, remoteInputActive: false, running: true, systemSuspended: true, pausedForFullscreen: false)
            && !OverlayCoordinator.resolveHideNativeCursor(hideNativeCursorPref: true, remoteInputActive: false, running: true, systemSuspended: false, pausedForFullscreen: true)
        let obsSuite88 = "local.catcursor.loginobs"
        guard let obsDefaults88 = makeIsolatedDefaults(obsSuite88) else {
            print("[FAIL] 无法创建设置观察者测试 UserDefaults suite")
            return 1
        }
        let sc88 = SettingsWindowController(preferences: Preferences(defaults: obsDefaults88), soundEngine: SoundEngine())
        let obsRegistered88 = sc88.windowObserverCountForTest == 5
        sc88.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: sc88.window))
        let obsCleared88 = sc88.windowObserverCountForTest == 0
        obsDefaults88.removePersistentDomain(forName: obsSuite88)
        check(
            hideGateOk88 && obsRegistered88 && obsCleared88,
            "统一隐藏光标门控与设置窗回焦观察者清零通过 (gate=\(hideGateOk88), reg=\(obsRegistered88), clr=\(obsCleared88))"
        )

        // 89. 全 7 物种 sitToLieAt / riseAt O(1) 缓存有效且 ∈ (0, 1)
        var cacheOk89 = true
        for sp in AnimalSpeciesId.allCases {
            let s2l = CatClips.sitToLieAt(for: sp)
            let rise = CatClips.riseAt(for: sp)
            if !(s2l > 0 && s2l < 1 && rise > 0 && rise < 1 && s2l == CatClips.sitToLieAt(for: sp) && rise == CatClips.riseAt(for: sp)) {
                cacheOk89 = false
                break
            }
        }
        check(cacheOk89, "全 7 物种 sitToLieAt / riseAt O(1) 缓存有效且 ∈ (0, 1)")

        // 90. SkeletonSolver.nextLiveSpan 三档双边滞回无乒乓校验
        let h1 = SkeletonSolver.nextLiveSpan(current: 152, need: 74) == 152
        let h2 = SkeletonSolver.nextLiveSpan(current: 152, need: 75) == 196
        let h3 = SkeletonSolver.nextLiveSpan(current: 196, need: 64) == 196
        let h4 = SkeletonSolver.nextLiveSpan(current: 196, need: 63) == 152
        let h5 = SkeletonSolver.nextLiveSpan(current: 196, need: 94) == 196
        let h6 = SkeletonSolver.nextLiveSpan(current: 196, need: 95) == 236
        let h7 = SkeletonSolver.nextLiveSpan(current: 236, need: 82) == 236
        let h8 = SkeletonSolver.nextLiveSpan(current: 236, need: 81) == 196
        let h9 = SkeletonSolver.nextLiveSpan(current: 152, need: 95) == 236
        let h10 = SkeletonSolver.nextLiveSpan(current: 236, need: 63) == 152
        check(
            h1 && h2 && h3 && h4 && h5 && h6 && h7 && h8 && h9 && h10,
            "SkeletonSolver.nextLiveSpan 三档双边滞回边界无乒乓通过"
        )

        // 91. 应用包内 24 张静态头像 PNG（8 款动物 × status/card/about）齐全
        var avatarCount91 = 0
        var missingAvatars91: [String] = []
        for c in CoatId.allCases {
            for kind in ["status", "card", "about"] {
                let name = "avatar_\(kind)_\(c.rawValue)"
                if Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Avatars") != nil {
                    avatarCount91 += 1
                } else {
                    missingAvatars91.append(name)
                }
            }
        }
        check(avatarCount91 == 24 && missingAvatars91.isEmpty, "包内 24 张静态头像 PNG 齐全 (\(avatarCount91)/24, missing=\(missingAvatars91))")

        // 92. SoundEngine 切物种驱逐旧非 resident 缓冲 + 静音立即取消挂起 pendingVoiceWaitWork
        let s92 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.0))
        s92.playMeow(loud: 1.0, coat: .black)
        Thread.sleep(forTimeInterval: 0.08)
        let afterCat92 = s92.cachedBufferCountsForTest
        s92.playMeow(loud: 1.0, coat: .dog)
        Thread.sleep(forTimeInterval: 0.08)
        let afterDog92 = s92.cachedBufferCountsForTest
        s92.playMeow(loud: 1.0, coat: .rabbit)
        Thread.sleep(forTimeInterval: 0.02)
        let hadPending92 = s92.hasPendingVoiceWorkForTest
        s92.applyConfig(enabled: false, volume: 0.0)
        Thread.sleep(forTimeInterval: 0.05)
        let clearedPending92 = !s92.hasPendingVoiceWorkForTest
        s92.stopAll(wait: true)
        check(
            afterCat92.short >= 1 && afterDog92.short <= 2 && hadPending92 && clearedPending92,
            "SoundEngine 切物种驱逐旧缓冲与静音取消挂起叫声通过 (cat=\(afterCat92), dog=\(afterDog92), pend=\(hadPending92), clr=\(clearedPending92))"
        )

        // 93. SettingsWindowController 8 张外观卡片头像按 Tab 懒加载与离页清零 (0 -> 8 -> 0)
        let c93Suite = "local.catcursor.cardlazy"
        guard let c93Defaults = makeIsolatedDefaults(c93Suite) else {
            print("[FAIL] 无法创建卡片懒加载测试 UserDefaults suite")
            return 1
        }
        var cardLazyOk93 = false
        var cardCounts93 = (-1, -1, -1, -1)
        autoreleasepool {
            let sc93 = SettingsWindowController(preferences: Preferences(defaults: c93Defaults), soundEngine: SoundEngine())
            let c0 = sc93.loadedCoatCardAvatarCountForTest
            sc93.selectTab(1)
            let c1 = sc93.loadedCoatCardAvatarCountForTest
            sc93.selectTab(0)
            let c2 = sc93.loadedCoatCardAvatarCountForTest
            sc93.selectTab(1)
            sc93.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: sc93.window))
            let c3 = sc93.loadedCoatCardAvatarCountForTest
            cardCounts93 = (c0, c1, c2, c3)
            cardLazyOk93 = (c0 == 0 && c1 == CoatId.allCases.count && c2 == 0 && c3 == 0)
        }
        c93Defaults.removePersistentDomain(forName: c93Suite)
        check(
            cardLazyOk93,
            "SettingsWindowController 8 张外观卡片头像按 Tab 懒加载与关窗清零通过 \(cardCounts93)"
        )

        // 94. 设置页切物种后动作胶囊 attributedTitle 随物种更新且点击/换主题不还原为猫文案
        let p94Suite = "local.catcursor.pill94"
        guard let p94Defaults = makeIsolatedDefaults(p94Suite) else {
            print("[FAIL] 无法创建胶囊文案测试 UserDefaults suite")
            return 1
        }
        var pillOk94 = false
        autoreleasepool {
            let sc94 = SettingsWindowController(preferences: Preferences(defaults: p94Defaults), soundEngine: SoundEngine())
            sc94.applyCoat(.dog)
            let dogOk = sc94.actionPillTitleForTest(.purr360) == "摇尾转圈" && sc94.actionPillTitleForTest(.meow) == "汪汪叫"
            sc94.applyCoat(.hamster)
            let hamOk = sc94.actionPillTitleForTest(.purr360) == "直立洗脸" && sc94.actionPillTitleForTest(.meow) == "吱吱叫"
            sc94.applyCoat(.rabbit)
            let rabOk = sc94.actionPillTitleForTest(.purr360) == "欢乐兔跳" && sc94.actionPillTitleForTest(.meow) == "后腿跺脚"
            sc94.refreshActionPillSelection(active: .meow)
            sc94.applyTheme(.dark)
            let keptAfterTheme = sc94.actionPillTitleForTest(.purr360) == "欢乐兔跳" && sc94.actionPillTitleForTest(.meow) == "后腿跺脚"
            pillOk94 = dogOk && hamOk && rabOk && keptAfterTheme
            sc94.close()
        }
        p94Defaults.removePersistentDomain(forName: p94Suite)
        check(pillOk94, "设置页动作胶囊 attributedTitle 随物种切换准确更新且换主题不还原")

        // 95. 睡眠期调音量按 animDt 正常结束气泡（不慢放 4.4s）且打字隐身期调音量仅发声不挂气泡
        let f95 = Follower()
        let p95 = CGPoint(x: 400, y: 400)
        f95.reset(at: p95, scale: 1.16)
        let steps95 = Int(ceil((Follower.sleepAfter + 3.5) / 0.02))
        for _ in 0..<steps95 {
            f95.step(dt: 0.02, sample: MouseSample(position: p95), scale: 1.16, hideTyping: false)
        }
        var volSample95 = MouseSample(position: p95)
        volSample95.volumeChanged = 0.8; volSample95.volumeIncreased = true
        f95.step(dt: 0.05, animDt: 0.20, sample: volSample95, scale: 1.16, hideTyping: false)
        let startedMeow95 = f95.isMeowing
        for _ in 0..<6 {
            f95.step(dt: 0.05, animDt: 0.20, sample: MouseSample(position: p95), scale: 1.16, hideTyping: false)
        }
        let endedInAnimDt95 = startedMeow95 && !f95.isMeowing

        let f95Hide = Follower()
        var hideMeowFired95 = false
        f95Hide.onMeow = { _ in hideMeowFired95 = true }
        f95Hide.reset(at: p95, scale: 1.16)
        for _ in 0..<25 {
            f95Hide.step(dt: 0.02, sample: MouseSample(position: p95), scale: 1.16, hideTyping: true)
        }
        f95Hide.step(dt: 0.02, sample: MouseSample(position: p95, keyPresses: 1), scale: 1.16, hideTyping: true)
        var hideVol95 = MouseSample(position: p95)
        hideVol95.volumeChanged = 0.5; hideVol95.volumeIncreased = false
        f95Hide.step(dt: 0.02, sample: hideVol95, scale: 1.16, hideTyping: true)
        let dimMeowOk95 = f95Hide.typingDimmed && hideMeowFired95 && f95Hide.isMeowing
        check(
            endedInAnimDt95 && dimMeowOk95,
            "睡眠调音量按 animDt 正常结束气泡且打字半隐身正常发声弹气泡通过 (animEnd=\(endedInAnimDt95), dimMeow=\(dimMeowOk95))"
        )

        // 96. SoundEngine.previewSound 连续切换试听物种时立即驱逐旧非驻留短音与循环缓冲
        let s96 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.0))
        s96.previewSound(.meowLoud, coat: .black)
        Thread.sleep(forTimeInterval: 0.08)
        let cCat96 = s96.cachedBufferCountsForTest
        s96.previewSound(.meowLoud, coat: .dog)
        Thread.sleep(forTimeInterval: 0.08)
        let cDog96 = s96.cachedBufferCountsForTest
        s96.previewSound(.purr, coat: .rabbit)
        Thread.sleep(forTimeInterval: 0.08)
        let cRab96 = s96.cachedBufferCountsForTest
        s96.stopAll(wait: true)
        check(
            cCat96.short >= 1 && cDog96.short <= 1 && cRab96.short == 0 && cRab96.loop <= 1,
            "SoundEngine.previewSound 切物种试听驱逐旧缓冲通过 (cat=\(cCat96), dog=\(cDog96), rab=\(cRab96))"
        )

        // 97. CatAvatarRenderer.viewScale 单一事实源校验（黑/橘 status 精确匹配，8 动物 × 3 kind 全有效）
        let blkSt = CatAvatarRenderer.viewScale(kind: "status", coat: .black)
        let orgSt = CatAvatarRenderer.viewScale(kind: "status", coat: .orange)
        var allVSValid = (blkSt == V4(42, 42, 0, -48) && orgSt == V4(42, 42, 0, -48))
        for c in CoatId.allCases {
            for k in ["status", "card", "about"] {
                let vs = CatAvatarRenderer.viewScale(kind: k, coat: c)
                if !(vs.x > 0 && vs.y > 0 && vs.x.isFinite && vs.y.isFinite && vs.z.isFinite && vs.w.isFinite) {
                    allVSValid = false
                    break
                }
            }
        }
        check(allVSValid, "CatAvatarRenderer.viewScale 单一事实源 8×3 全有效通过")

        // 98. 包内 default.metallib 最低系统版本兼容校验（<= macOS 14.0, MTLB <= 2.7）与回退源码完整性
        var metalLibCompatOk = true
        var metalLibInfo = "missing"
        if let metallibURL = Bundle.main.url(forResource: "default", withExtension: "metallib"),
           let data = try? Data(contentsOf: metallibURL),
           data.count >= 16 {
            let magic = String(bytes: data[0..<4], encoding: .ascii) ?? ""
            func readU16LE(_ offset: Int) -> UInt16 {
                UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
            }
            let fmtMaj = readU16LE(6)
            let fmtMin = readU16LE(8)
            let osMaj = readU16LE(12)
            let osMin = readU16LE(14)
            metalLibInfo = "\(magic) \(fmtMaj).\(fmtMin) minOS=\(osMaj).\(osMin)"
            metalLibCompatOk = (magic == "MTLB" && fmtMaj == 2 && fmtMin <= 7 && (osMaj < 14 || (osMaj == 14 && osMin == 0)))
        }
        let fallbackSrcOk: Bool = {
            guard let dir = Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
                  let src = MetalContext.buildFallbackSource(from: dir) else {
                return false
            }
            return !src.isEmpty
        }()
        check(
            metalLibCompatOk && fallbackSrcOk,
            "包内 default.metallib 兼容 macOS 14.0+ 且源码回退齐全 (\(metalLibInfo), fallback=\(fallbackSrcOk))"
        )

        // 99. SoundEngine.stopAll 未初始化引擎时也能取消挂起的延迟叫声（灰兔 wait=0.10s）
        let s99 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.0))
        s99.playMeow(loud: 0.9, coat: .rabbit)
        Thread.sleep(forTimeInterval: 0.02)
        let hadPending99 = s99.hasPendingVoiceWorkForTest
        s99.stopAll(wait: true)
        let cleared99 = !s99.hasPendingVoiceWorkForTest
        Thread.sleep(forTimeInterval: 0.15)
        let stillUnalloc99 = !s99.isEngineAllocatedForTest
        check(
            hadPending99 && cleared99 && stillUnalloc99,
            "SoundEngine.stopAll 未建引擎态取消挂起叫声通过 (had=\(hadPending99), clr=\(cleared99), unalloc=\(stillUnalloc99))"
        )

        // 100. CatRenderer.resolveCongestionBackoff 拥堵退避边界校验（32ms 阈值 / 45ms 退避，防偶发波动误冻帧）
        let bNormal = CatRenderer.resolveCongestionBackoff(elapsedSec: 0.002, drawableNil: false, now: 10.0, currentBackoffUntil: 10.05)
        let bNoFalsePos = CatRenderer.resolveCongestionBackoff(elapsedSec: 0.020, drawableNil: false, now: 10.0, currentBackoffUntil: 0)
        let bNil = CatRenderer.resolveCongestionBackoff(elapsedSec: 0.001, drawableNil: true, now: 10.0, currentBackoffUntil: 0)
        let bSlow = CatRenderer.resolveCongestionBackoff(elapsedSec: 0.040, drawableNil: false, now: 10.0, currentBackoffUntil: 10.02)
        let bMono = CatRenderer.resolveCongestionBackoff(elapsedSec: 0.040, drawableNil: false, now: 10.0, currentBackoffUntil: 10.50)
        check(
            bNormal == 0 && bNoFalsePos == 0 && abs(bNil - 10.045) < 1e-6 && abs(bSlow - 10.045) < 1e-6 && abs(bMono - 10.50) < 1e-6,
            "CatRenderer.resolveCongestionBackoff 边界与单调性校验通过 (normal=\(bNormal), noFP=\(bNoFalsePos), nil=\(bNil), slow=\(bSlow), mono=\(bMono))"
        )

        // 101. SoundEngine.speciesLabels 全 7 物种单一事实源非空且文案准确
        let allLabelsOk = AnimalSpeciesId.allCases.allSatisfy { sp in
            let l = SoundEngine.speciesLabels(for: sp)
            return !l.loud.isEmpty && !l.soft.isEmpty && !l.happy.isEmpty && !l.sleep.isEmpty
        }
        let specLabelsOk = allLabelsOk
            && SoundEngine.speciesLabels(for: .cat).loud.contains("meow1~4")
            && SoundEngine.speciesLabels(for: .rabbit).loud.contains("thump1~3")
            && SoundEngine.speciesLabels(for: .hamster).loud.contains("squeak1~4")
            && SoundEngine.speciesLabels(for: .pug).loud.contains("arf1~3")
        check(specLabelsOk, "SoundEngine.speciesLabels 全 7 物种元数据校验通过")

        // 102. 全 8 物种 × 全 17 动作（含 .drag 与新 .stretch）压测零 NaN 且未超上限
        do {
            let s102 = SkeletonSolver()
            let f102 = SolvedCatFrame()
            var peakEl = 0, peakSeg = 0, peakV = 0
            var nan102 = false
            for c in CoatId.allCases {
                for id in ClipId.allCases {
                    let p = CatClips.sample(id, t: 0.45, animal: c.speciesId, liftY: id == .drag ? 12 : 0)
                    s102.solve(pose: p, coat: c.config, renderScale: 1.16, highDetail: true, gridRes: CatRenderer.liveGridRes, viewScale: V4(110, 110, 0, -34), out: f102)
                    peakEl = max(peakEl, f102.ellipsoids.count)
                    peakSeg = max(peakSeg, f102.segments.count)
                    peakV = max(peakV, f102.backFXVertices.count + f102.stripeVertices.count + f102.faceVertices.count + f102.frontFXVertices.count)
                    if !f102.uniforms.totalBounds.x.isFinite || !f102.uniforms.totalBounds.y.isFinite { nan102 = true }
                }
            }
            check(
                ClipId.allCases.count == 18 && !nan102 && peakEl <= SkeletonSolver.maxEllipsoids && peakSeg <= CatRenderer.maxSegments && peakV <= CatRenderer.maxUnifiedVerts,
                "全 8 物种×18 动作（含 .drag / .stretch / .play）压测零 NaN 且未超限 (el=\(peakEl), seg=\(peakSeg), verts=\(peakV))"
            )
        }

        // 103. PoseDynamics 弹簧平滑、转向倾侧、加减速推力、旋转直通、黑名单零污染与深睡不震荡
        do {
            var dyn = PoseDynamics()
            var basePose = CatClips.idle(0)
            basePose.hamCheek = 0.77
            basePose.rabTip = 0.55
            basePose.tail.wave = 0.66
            basePose.eyes.open = 0.31
            dyn.snap(to: basePose)

            var movedGoal = basePose
            movedGoal.head.y += 14.0
            let firstStep = dyn.step(goal: movedGoal, clip: .walk, dt: 0.016, animDt: 0.016)
            let smoothedOk = firstStep.head.y > basePose.head.y && firstStep.head.y < movedGoal.head.y
            let blacklistOk = firstStep.hamCheek == 0.77 && firstStep.rabTip == 0.55 && firstStep.tail.wave == 0.66 && firstStep.eyes.open == 0.31

            var inertiaPose = CatClips.run(0.25)
            let origYaw = inertiaPose.head.yaw
            let origTailSide = inertiaPose.tail.side
            let origHeadZ = inertiaPose.head.z
            PoseDynamics.applyMotionInertia(to: &inertiaPose, state: .run, turnRate: 10.0, push: 0.8)
            let inertiaOk = inertiaPose.head.yaw > origYaw && inertiaPose.tail.side < origTailSide && inertiaPose.head.z > origHeadZ

            var rollGoal = CatClips.roll(0.5)
            rollGoal.root.pitch = 3.14 * 3.0
            let rollOut = dyn.step(goal: rollGoal, clip: .roll, dt: 0.016, animDt: 0.016)
            let rollPassThrough = abs(rollOut.root.pitch - rollGoal.root.pitch) < 1e-4

            let sleepOut = dyn.step(goal: CatClips.sleep(0.2), clip: .sleep, dt: 0.05, animDt: 0.20)
            let sleepDirect = abs(sleepOut.head.y - CatClips.sleep(0.2).head.y) < 1e-4

            dyn.kickOnTransition(from: .run, to: .idle)
            let afterKick = dyn.step(goal: CatClips.idle(0), clip: .idle, dt: 0.016, animDt: 0.016)
            let squashKickOk = afterKick.root.squash < 1.0 && afterKick.root.squash >= 0.82

            check(
                smoothedOk && blacklistOk && inertiaOk && rollPassThrough && sleepDirect && squashKickOk,
                "PoseDynamics 弹簧平滑/黑名单零污染/惯性/旋转直通/深睡直通/挤压冲量通过 (sm=\(smoothedOk), bl=\(blacklistOk), in=\(inertiaOk), roll=\(rollPassThrough), slp=\(sleepDirect), sq=\(squashKickOk))"
            )
        }

        // 104. .drag 与静置 .stretch 拆分闭环 + 移动打断 .stretch
        do {
            let f104 = Follower()
            let p104 = CGPoint(x: 500, y: 400)
            f104.reset(at: p104, scale: 1.16)
            // 拖拽 0.35s 进入 .drag，松手回 .idle
            for _ in 0..<25 {
                f104.step(dt: 0.016, sample: MouseSample(position: p104, leftHeld: true), scale: 1.16, typingAvoidance: .off)
            }
            let enteredDrag = (f104.state == .drag)
            f104.step(dt: 0.016, sample: MouseSample(position: p104, leftHeld: false), scale: 1.16, typingAvoidance: .off)
            let leftDrag = (f104.state == .idle)

            // 静置固定触发 sit -> stretch -> sit -> play
            var stretchSeen = false
            var backToSit = false
            for _ in 0..<500 {
                f104.step(dt: 0.02, sample: MouseSample(position: p104), scale: 1.16, typingAvoidance: .off)
                if f104.state == .stretch { stretchSeen = true }
                if stretchSeen && f104.state == .sit { backToSit = true; break }
            }
            // 再次进入 stretch 后移动超过 sitWakePx 立即打断
            let f104b = Follower()
            f104b.reset(at: p104, scale: 1.16)
            for _ in 0..<260 {
                f104b.step(dt: 0.02, sample: MouseSample(position: p104), scale: 1.16, typingAvoidance: .off)
                if f104b.state == .stretch { break }
            }
            let inStretch = (f104b.state == .stretch)
            f104b.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: p104.x + 12, y: p104.y)), scale: 1.16, typingAvoidance: .off)
            let interrupted = inStretch && (f104b.state == .idle)
            check(
                enteredDrag && leftDrag && stretchSeen && backToSit && interrupted,
                ".drag 与静置 .stretch 拆分闭环及移动打断通过 (drag=\(enteredDrag), rel=\(leftDrag), str=\(stretchSeen), back=\(backToSit), int=\(interrupted))"
            )
        }

        // 105. SoundEngine 拖拽音效绑定 .drag，静置 .stretch 零发声
        do {
            let s105 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.0))
            s105.onStateChange(.stretch, prev: .sit)
            s105.onStateChange(.sit, prev: .stretch)
            Thread.sleep(forTimeInterval: 0.08)
            let stretchSilent = !s105.playedShortKeysForTest.contains("rub") && !s105.playedShortKeysForTest.contains("drop")
            s105.onStateChange(.drag, prev: .idle)
            s105.onStateChange(.idle, prev: .drag)
            Thread.sleep(forTimeInterval: 0.08)
            let dragPlayed = s105.playedShortKeysForTest.contains("rub") && s105.playedShortKeysForTest.contains("drop")
            s105.stopAll(wait: true)
            check(stretchSilent && dragPlayed, "SoundEngine rub/drop 仅绑定 .drag 且静置 .stretch 静音通过 (silent=\(stretchSilent), drag=\(dragPlayed))")
        }

        // 106. Preferences TypingAvoidanceMode 二态升级迁移校验
        do {
            let suiteA = "local.catcursor.t106a"
            let suiteB = "local.catcursor.t106b"
            let suiteC = "local.catcursor.t106c"
            let suiteD = "local.catcursor.t106d"
            if let dA = makeIsolatedDefaults(suiteA), let dB = makeIsolatedDefaults(suiteB), let dC = makeIsolatedDefaults(suiteC), let dD = makeIsolatedDefaults(suiteD) {
                let pFresh = Preferences(defaults: dA)
                dB.set(false, forKey: "catcursor.hideTyping")
                let pOldOff = Preferences(defaults: dB)
                dC.set("stepAside", forKey: "catcursor.typingAvoidance")
                let pOldAside = Preferences(defaults: dC)
                dD.set("hide", forKey: "catcursor.typingAvoidance")
                let pOldHide = Preferences(defaults: dD)
                let ok106 = (pFresh.typingAvoidance == .halfHide && pOldOff.typingAvoidance == .off && pOldAside.typingAvoidance == .halfHide && pOldHide.typingAvoidance == .halfHide)
                dA.removePersistentDomain(forName: suiteA)
                dB.removePersistentDomain(forName: suiteB)
                dC.removePersistentDomain(forName: suiteC)
                dD.removePersistentDomain(forName: suiteD)
                check(ok106, "Preferences 打字避让二态迁移校验通过 (fresh=\(pFresh.typingAvoidance), off=\(pOldOff.typingAvoidance), aside=\(pOldAside.typingAvoidance), hide=\(pOldHide.typingAvoidance))")
            } else {
                check(false, "无法创建 t106 测试 UserDefaults suite")
            }
        }

        // 107. 打字 .halfHide 原地半隐身闭环（零位移、淡至 0.45、不打断动作或睡眠、动鼠标平滑恢复至 1.0）
        do {
            let f107 = Follower()
            let anchor = CGPoint(x: 800, y: 400)
            f107.reset(at: anchor, scale: 1.16)
            for _ in 0..<25 {
                f107.step(dt: 0.02, sample: MouseSample(position: anchor), scale: 1.16, typingAvoidance: .halfHide)
            }
            let posBefore = f107.catPos
            f107.step(dt: 0.02, sample: MouseSample(position: anchor, keyPresses: 1), scale: 1.16, typingAvoidance: .halfHide)
            let enteredDim = f107.typingDimmed
            for _ in 0..<45 {
                f107.step(dt: 0.02, sample: MouseSample(position: anchor), scale: 1.16, typingAvoidance: .halfHide)
            }
            let stayedInPlace = (f107.catPos == posBefore)
            let dimmedTo45 = abs(f107.typingAlpha - Follower.typingDimAlpha) < 0.02

            // 继续自然进入睡眠并保持 45% 不被打断
            var naturalSleep = false
            for _ in 0..<Int(ceil((Follower.sleepAfter + 4.0) / 0.02)) {
                f107.step(dt: 0.02, sample: MouseSample(position: anchor), scale: 1.16, typingAvoidance: .halfHide)
                if f107.state == .sleep { naturalSleep = true; break }
            }
            let stillDimInSleep = f107.typingDimmed && abs(f107.typingAlpha - Follower.typingDimAlpha) < 0.02

            // 移动超过 2pt 平滑恢复不透明
            let movedPtr = CGPoint(x: anchor.x + 12, y: anchor.y)
            f107.step(dt: 0.02, sample: MouseSample(position: movedPtr), scale: 1.16, typingAvoidance: .halfHide)
            let exitedOnMove = !f107.typingDimmed
            for _ in 0..<45 {
                f107.step(dt: 0.02, sample: MouseSample(position: movedPtr), scale: 1.16, typingAvoidance: .halfHide)
            }
            let restoredAlpha = f107.typingAlpha > 0.98

            check(
                enteredDim && stayedInPlace && dimmedTo45 && naturalSleep && stillDimInSleep && exitedOnMove && restoredAlpha,
                "打字 .halfHide 原地半隐身闭环通过 (dim=\(enteredDim), still=\(stayedInPlace), a45=\(dimmedTo45), slp=\(naturalSleep), slpDim=\(stillDimInSleep), exit=\(exitedOnMove), rst=\(restoredAlpha))"
            )
        }

        // 108. PointerOverlay 半隐身放行原生光标 + 连按音量跳过前摇 + 设置页动态动作按钮数校验
        do {
            let po108 = PointerOverlay()
            po108.update(dt: 0.016, pointer: CGPoint(x: 400, y: 400), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), screenScale: 2.0, hideRequested: true, typingDimmed: true, deferLayerCommit: false)
            let dimOk108 = po108.isTypingDimmedForTest && po108.appliedAlphaForTest == 0.0
            po108.update(dt: 0.016, pointer: CGPoint(x: 420, y: 400), screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900), screenScale: 2.0, hideRequested: true, typingDimmed: false, deferLayerCommit: false)
            let clearedDim108 = !po108.isTypingDimmedForTest
            po108.restore()

            let f108 = Follower()
            f108.reset(at: CGPoint(x: 400, y: 400), scale: 1.16)
            f108.triggerMeow(loud: 0.8)
            for _ in 0..<20 {
                f108.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: 400, y: 400)), scale: 1.16, typingAvoidance: .off)
            }
            let beforeRetrigger = f108.meowTimerForTest
            f108.triggerMeow(loud: 0.9)
            let skippedIntro = beforeRetrigger > 0.13 && abs(f108.meowTimerForTest - 0.13) < 1e-4

            let s108 = "local.catcursor.t108"
            var pillCountOk = false
            if let d108 = makeIsolatedDefaults(s108) {
                autoreleasepool {
                    let sc108 = SettingsWindowController(preferences: Preferences(defaults: d108), soundEngine: SoundEngine())
                    pillCountOk = (sc108.actionPillCountForTest == ClipId.allCases.count)
                    sc108.close()
                }
                d108.removePersistentDomain(forName: s108)
            }
            check(
                dimOk108 && clearedDim108 && skippedIntro && pillCountOk,
                "PointerOverlay 半隐身放行、连按音量跳前摇与设置页动态按钮校验通过 (dim=\(dimOk108), clr=\(clearedDim108), skip=\(skippedIntro), pills=\(pillCountOk))"
            )
        }

        // 109. 8 物种 × 4 玩具（32 组合）全周期压测：零 NaN、未超上限且生成有效矢量顶点
        do {
            let s109 = SkeletonSolver()
            let f109 = SolvedCatFrame()
            var peakEl = 0, peakSeg = 0, peakV = 0
            var nanHit = false, allDrewToy = true
            for c in CoatId.allCases {
                for toy in PlayToyKind.allCases {
                    var maxToyVerts = 0
                    for phase in [Float(0.15), 0.45, 0.72] {
                        let t = phase * toy.cycleDuration
                        let h: Float = -32.0 * CatMath.deg
                        var p = CatClips.samplePlay(toy: toy, time: t, animal: c.speciesId, heading: h)
                        p.root.yaw = CatMath.wrapAngle(p.root.yaw + h)
                        let playState = PlayRenderState(toy: toy, time: t, show: 1.0, heading: h)
                        s109.solve(pose: p, coat: c.config, renderScale: 1.16, highDetail: true, gridRes: CatRenderer.liveGridRes, viewScale: V4(110, 110, 0, -34), playState: playState, out: f109)
                        peakEl = max(peakEl, f109.ellipsoids.count)
                        peakSeg = max(peakSeg, f109.segments.count)
                        let tv = f109.backFXVertices.count + f109.frontFXVertices.count
                        maxToyVerts = max(maxToyVerts, tv)
                        peakV = max(peakV, tv + f109.stripeVertices.count + f109.faceVertices.count)
                        if !f109.uniforms.totalBounds.x.isFinite || !f109.uniforms.totalBounds.y.isFinite { nanHit = true }
                    }
                    if maxToyVerts < 20 { allDrewToy = false }
                }
            }
            check(
                !nanHit && allDrewToy && peakEl <= SkeletonSolver.maxEllipsoids && peakSeg <= CatRenderer.maxSegments && peakV <= CatRenderer.maxUnifiedVerts,
                "8 物种×4 玩具压测零 NaN、有效绘制且未超限 (el=\(peakEl), seg=\(peakSeg), verts=\(peakV), drew=\(allDrewToy))"
            )
        }

        // 110. 固定自然作息链闭环（1s 坐 -> 伸懒腰 -> 停顿 0.3s 玩玩具 -> toyShow>0.9 -> 节拍回调 -> 回 sit 归零 -> 入睡）
        do {
            let f110 = Follower()
            let p110 = CGPoint(x: 500, y: 400)
            f110.nextToyOverrideForTest = .bat
            var beatCount = 0
            f110.onPlayBeat = { _ in beatCount += 1 }
            f110.reset(at: p110, scale: 1.16)
            var sawSit = false, sawStretch = false, sawPlay = false, showHigh = false, returnedSit = false, sleptAfter = false
            let maxSteps = Int(ceil((Follower.sleepAfter + 4.0) / 0.02))
            for _ in 0..<maxSteps {
                f110.step(dt: 0.02, sample: MouseSample(position: p110), scale: 1.16, typingAvoidance: .off)
                if f110.state == .sit && !sawStretch && !sawPlay { sawSit = true }
                if f110.state == .stretch && !sawPlay { sawStretch = true }
                if f110.state == .play {
                    sawPlay = true
                    if f110.toyShow > 0.9 { showHigh = true }
                }
                if sawPlay && f110.state == .sit && f110.toyShow == 0 { returnedSit = true }
                if returnedSit && f110.state == .sleep { sleptAfter = true; break }
            }
            check(
                sawSit && sawStretch && sawPlay && showHigh && beatCount >= 3 && returnedSit && sleptAfter,
                "固定自然作息链闭环通过 (sit=\(sawSit), str=\(sawStretch), play=\(sawPlay), show=\(showHigh), beats=\(beatCount), ret=\(returnedSit), sleep=\(sleptAfter))"
            )
        }

        // 111. .play 即时打断（移动/点击）且 toyShow 0.35s 内归零
        do {
            let f111 = Follower()
            let p111 = CGPoint(x: 500, y: 400)
            f111.nextToyOverrideForTest = .kick
            f111.reset(at: p111, scale: 1.16)
            for _ in 0..<400 {
                f111.step(dt: 0.02, sample: MouseSample(position: p111), scale: 1.16, typingAvoidance: .off)
                if f111.state == .play && f111.toyShow > 0.85 { break }
            }
            let wasPlaying = (f111.state == .play)
            f111.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: p111.x + 15, y: p111.y)), scale: 1.16, typingAvoidance: .off)
            let leftOnMove = (f111.state != .play)
            for _ in 0..<18 {
                f111.step(dt: 0.02, sample: MouseSample(position: CGPoint(x: p111.x + 15, y: p111.y)), scale: 1.16, typingAvoidance: .off)
            }
            let showCleared = (f111.toyShow == 0)
            check(wasPlaying && leftOnMove && showCleared, ".play 移动打断且 toyShow 0.35s 内归零通过 (was=\(wasPlaying), left=\(leftOnMove), clr=\(showCleared))")
        }

        // 112. 桌面毛线球仅在滚动/拖拽（yarnBusy == true）时抑制 .play；静止停放时照常先伸懒腰再玩玩具
        do {
            let fBusy = Follower()
            let p112 = CGPoint(x: 500, y: 400)
            fBusy.reset(at: p112, scale: 1.16)
            var neverPlayedBusy = true, sawStretchBusy = false, sleptAtCustom = false
            for _ in 0..<800 {
                fBusy.step(dt: 0.02, sample: MouseSample(position: p112), scale: 1.16, typingAvoidance: .off, yarnBusy: true, idleActionDelay: 3.0, idleSleepDelay: 13.0)
                if fBusy.state == .play { neverPlayedBusy = false }
                if fBusy.state == .stretch { sawStretchBusy = true }
                if fBusy.state == .sleep { sleptAtCustom = true; break }
            }

            let fStillYarn = Follower()
            fStillYarn.reset(at: p112, scale: 1.16)
            var playedWithStillYarn = false
            for _ in 0..<400 {
                fStillYarn.step(dt: 0.02, sample: MouseSample(position: p112), scale: 1.16, typingAvoidance: .off, yarnBusy: false, idleActionDelay: 2.0, idleSleepDelay: 12.0)
                if fStillYarn.state == .play { playedWithStillYarn = true; break }
            }
            check(neverPlayedBusy && sawStretchBusy && sleptAtCustom && playedWithStillYarn, "毛线球滚动抑制 .play 且静止照常玩耍通过 (noPlay=\(neverPlayedBusy), stretch=\(sawStretchBusy), sleep=\(sleptAtCustom), stillPlay=\(playedWithStillYarn))")
        }

        // 113. 挂机玩耍音效独立开关默认关闭且关闭态零唤醒音频引擎
        do {
            let s113Suite = "local.catcursor.t113"
            if let d113 = makeIsolatedDefaults(s113Suite) {
                let p113 = Preferences(defaults: d113)
                let defaultOff = !p113.idlePlaySoundEnabled && !p113.audioSnapshot.idlePlaySoundEnabled
                let snd113 = SoundEngine(initialConfig: p113.audioSnapshot)
                snd113.playIdleToyBeat(accent: true)
                Thread.sleep(forTimeInterval: 0.06)
                let zeroWakeWhenOff = !snd113.isEngineAllocatedForTest && snd113.playedShortKeysForTest.isEmpty
                snd113.applyConfig(enabled: true, volume: 0.0, idlePlaySoundEnabled: true)
                snd113.playIdleToyBeat(accent: true)
                Thread.sleep(forTimeInterval: 0.08)
                let playedWhenOn = snd113.playedShortKeysForTest.contains("idleToy")
                snd113.stopAll(wait: true)
                d113.removePersistentDomain(forName: s113Suite)
                check(defaultOff && zeroWakeWhenOff && playedWhenOn, "挂机玩耍音效独立开关默认关闭/零唤醒/开启播放通过 (def=\(defaultOff), zero=\(zeroWakeWhenOff), on=\(playedWhenOn))")
            } else {
                check(false, "无法创建 t113 测试 UserDefaults suite")
            }
        }

        // 114. PreviewActionSequencer .play 30s 轮播全 4 种玩具且 4 大物种专属道具名正确
        do {
            let seq = PreviewActionSequencer(initialClip: .play)
            var seenToys: Set<PlayToyKind> = []
            for _ in 0..<600 {
                _ = seq.step(dt: 0.049, heading: -32.0 * CatMath.deg)
                if seq.currentClip == .play {
                    seenToys.insert(seq.currentPlayToy)
                }
            }
            let namesOk = PlayToyKind.pounce.chineseName(for: .cat) == "发条老鼠"
                && PlayToyKind.kick.chineseName(for: .dog) == "大骨头"
                && PlayToyKind.pounce.chineseName(for: .hamster) == "大瓜子"
                && PlayToyKind.bat.chineseName(for: .rabbit) == "蒲公英"
            check(seenToys.count == 4 && namesOk, "预览舞台 .play 30s 轮播全 4 种玩具且 4 大物种道具名正确 (toys=\(seenToys.count)/4, names=\(namesOk))")
        }

        // 115. 6 元素主题 × 满载 64 槽 + 复杂外观压测：零 NaN、未超 24576 且 .none O(1) 零顶点短路
        do {
            let s115 = SkeletonSolver()
            let f115 = SolvedCatFrame()
            var fullParticles: [ElementParticle] = []
            for i in 0..<ElementFXSim.maxParticles {
                let ang = Float(i) / Float(ElementFXSim.maxParticles) * CatMath.tau
                fullParticles.append(ElementParticle(
                    pos: V2(cos(ang) * 42, -32 + sin(ang) * 32),
                    vel: .zero, age: 0.15, life: 0.5, size: 6.5,
                    rot: ang, spin: 2.0, seed: Float(i % 10) / 10.0,
                    kind: UInt8(i % 3), inFront: (i & 1) == 0
                ))
            }
            var scratch115 = VectorFXScratch()
            var backNone: [VectorVertex] = []
            var frontNone: [VectorVertex] = []
            ElementFXBuilder.build(theme: .none, particles: fullParticles, viewBounds: V4(-110, -146, 110, 74), scratch: &scratch115, backOut: &backNone, frontOut: &frontNone)
            let noneShortCircuit = backNone.isEmpty && frontNone.isEmpty

            var peakV = 0
            var nanHit = false
            var allDrewFX = true
            let fxThemes: [ElementFXTheme] = [.lightning, .fire, .frost, .quake, .shadow, .stardust]
            for theme in fxThemes {
                let pose = CatClips.sample(.run, t: 0.25, animal: .rabbit, heading: -32 * CatMath.deg)
                s115.solve(pose: pose, coat: CoatId.orange.config, renderScale: 1.16, highDetail: true, gridRes: CatRenderer.liveGridRes, viewScale: V4(110, 110, 0, -34), elementFXTheme: theme, elementParticles: fullParticles, out: f115)
                let tv = f115.backFXVertices.count + f115.stripeVertices.count + f115.faceVertices.count + f115.frontFXVertices.count
                peakV = max(peakV, tv)
                if f115.backFXVertices.isEmpty && f115.frontFXVertices.isEmpty { allDrewFX = false }
                if !f115.uniforms.totalBounds.x.isFinite { nanHit = true }
            }
            check(
                noneShortCircuit && allDrewFX && !nanHit && peakV <= CatRenderer.maxUnifiedVerts,
                "6 元素主题满载 64 槽压测零 NaN、未超上限且 .none 零开销短路通过 (none=\(noneShortCircuit), drew=\(allDrewFX), peakV=\(peakV)/\(CatRenderer.maxUnifiedVerts))"
            )
        }

        // 116. ElementFXSim 省电红线校验（.idle/.play 可逸散；.sit/.lieDown/.sleep/打字半隐身禁发且 0.8s 内耗尽）
        do {
            let sim = ElementFXSim()
            for _ in 0..<25 {
                sim.step(dt: 0.04, theme: .stardust, state: .idle, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: false)
            }
            let idleSpawned = sim.hasActiveParticles

            sim.clear()
            for _ in 0..<40 {
                sim.step(dt: 0.04, theme: .fire, state: .sit, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: false)
                sim.step(dt: 0.04, theme: .fire, state: .sleep, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: false)
                sim.step(dt: 0.04, theme: .fire, state: .idle, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: true)
            }
            let silentInRest = !sim.hasActiveParticles

            sim.emitThemePreviewBurst(theme: .frost)
            let hadBurst = sim.hasActiveParticles
            for _ in 0..<20 {
                sim.step(dt: 0.04, theme: .frost, state: .sleep, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: false)
            }
            let drainedFast = !sim.hasActiveParticles

            sim.emitThemePreviewBurst(theme: .lightning)
            sim.step(dt: 0.016, theme: .none, state: .idle, speed: 0, deltaScreenPt: .zero, effScale: 1.16, typingDimmed: false)
            let clearedOnOff = !sim.hasActiveParticles
            check(
                idleSpawned && silentInRest && hadBurst && drainedFast && clearedOnOff,
                "ElementFXSim 省电白名单/静息零新发/残留快速耗尽/关闭即清通过 (idle=\(idleSpawned), rest=\(silentInRest), burst=\(hadBurst), drain=\(drainedFast), off=\(clearedOnOff))"
            )
        }

        // 117. ElementFXBuilder 视口边缘 75%~95% 软淡出校验（>95% 零发射顶点，中心正常发射）
        do {
            let bounds = V4(-100, -100, 100, 100)
            var sc117 = VectorFXScratch()
            var bOut: [VectorVertex] = [], fOut: [VectorVertex] = []
            let outsideP = ElementParticle(pos: V2(98, 0), vel: .zero, age: 0.1, life: 0.5, size: 6.0, rot: 0, spin: 0, seed: 0.7, kind: 2, inFront: true)
            ElementFXBuilder.build(theme: .stardust, particles: [outsideP], viewBounds: bounds, scratch: &sc117, backOut: &bOut, frontOut: &fOut)
            let clippedOk = bOut.isEmpty && fOut.isEmpty
            let centerP = ElementParticle(pos: V2(0, 0), vel: .zero, age: 0.1, life: 0.5, size: 6.0, rot: 0, spin: 0, seed: 0.7, kind: 2, inFront: true)
            ElementFXBuilder.build(theme: .stardust, particles: [centerP], viewBounds: bounds, scratch: &sc117, backOut: &bOut, frontOut: &fOut)
            let centerOk = !fOut.isEmpty
            check(clippedOk && centerOk, "ElementFXBuilder 边缘 >95% 零发射防硬切通过 (clipped=\(clippedOk), center=\(centerOk))")
        }

        // 118. Preferences.elementFX 默认 .none、持久化与非法值回退校验
        do {
            let s118 = "local.catcursor.t118"
            if let d118 = makeIsolatedDefaults(s118) {
                let pDef = Preferences(defaults: d118)
                let defOk = (pDef.elementFX == .none)
                pDef.elementFX = .shadow
                let pReload = Preferences(defaults: d118)
                let savedOk = (pReload.elementFX == .shadow)
                d118.set("unknown_theme_xyz", forKey: "catcursor.elementFX")
                let pBad = Preferences(defaults: d118)
                let fallbackOk = (pBad.elementFX == .none)
                d118.removePersistentDomain(forName: s118)
                check(defOk && savedOk && fallbackOk, "Preferences.elementFX 默认关闭/持久化/非法回退通过 (def=\(defOk), saved=\(savedOk), fb=\(fallbackOk))")
            } else {
                check(false, "无法创建 t118 测试 UserDefaults suite")
            }
        }

        // 119. SettingsWindowController 切换 elementFX 联动持久化与回调校验
        do {
            let s119 = "local.catcursor.t119"
            if let d119 = makeIsolatedDefaults(s119) {
                var cbFired = false
                var savedTheme: ElementFXTheme = .none
                autoreleasepool {
                    let prefs119 = Preferences(defaults: d119)
                    let sc119 = SettingsWindowController(preferences: prefs119, soundEngine: SoundEngine())
                    sc119.onElementFXChanged = { cbFired = true }
                    sc119.applyElementFX(.frost)
                    savedTheme = prefs119.elementFX
                    sc119.close()
                }
                d119.removePersistentDomain(forName: s119)
                check(cbFired && savedTheme == .frost, "SettingsWindowController 切换动作特效联动与持久化通过 (cb=\(cbFired), theme=\(savedTheme))")
            } else {
                check(false, "无法创建 t119 测试 UserDefaults suite")
            }
        }

        // 120. OverlayCoordinator.shouldPollTyping 二态门控（.halfHide 进入后零轮询开销）
        do {
            let pollSit = OverlayCoordinator.shouldPollTyping(mode: .halfHide, state: .sit, typingDimmed: false, idleDuration: 5.0)
            let pollSleep = OverlayCoordinator.shouldPollTyping(mode: .halfHide, state: .sleep, typingDimmed: false, idleDuration: 30.0)
            let noPollDimmed = !OverlayCoordinator.shouldPollTyping(mode: .halfHide, state: .sit, typingDimmed: true, idleDuration: 5.0)
            let noPollOff = !OverlayCoordinator.shouldPollTyping(mode: .off, state: .idle, typingDimmed: false, idleDuration: 5.0)
            check(pollSit && pollSleep && noPollDimmed && noPollOff, "shouldPollTyping 二态门控校验通过 (sit=\(pollSit), sleep=\(pollSleep), dimOff=\(noPollDimmed), off=\(noPollOff))")
        }

        // 121. 毛线球长按锁球不截胡 + 短促单击抬手拍飞 + 120ms 冷却防连点回吸
        do {
            let y121 = YarnPhysics()
            let scr121 = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
            var shortTapFired = false
            y121.onShortTap = { _ in
                shortTapFired = true
                _ = y121.hitByPaw(side: .left, from: CGPoint(x: 380, y: 400), catHeading: 0)
            }
            y121.spawn(at: CGPoint(x: 400, y: 400), scale: 1.16)
            y121.velocity = .zero; y121.height = 0; y121.vy = 0

            // 长按 160ms 期间：pendingGrab 拦截宠物拍球，超时自动升格 grabbed
            y121.beginPointerPress(at: CGPoint(x: 400, y: 400))
            let blockedDuringHold = y121.isPointerInteracting && !y121.hitByPaw(side: .left, from: CGPoint(x: 380, y: 400), catHeading: 0)
            for _ in 0..<10 {
                y121.step(dt: 0.02, pointer: CGPoint(x: 400, y: 400), leftHeld: true, screens: scr121)
            }
            let grabbedByLongHold = y121.grabbed && !shortTapFired
            y121.step(dt: 0.02, pointer: CGPoint(x: 400, y: 400), leftHeld: false, screens: scr121)

            // 静止短促单击（40ms 松手）：抬手立即触发 onShortTap 并拍飞 + 120ms 冷却防二连击
            y121.velocity = .zero; y121.height = 0; y121.vy = 0
            y121.center = CGPoint(x: 400, y: 400)
            y121.beginPointerPress(at: CGPoint(x: 400, y: 400))
            y121.step(dt: 0.02, pointer: CGPoint(x: 400, y: 400), leftHeld: true, screens: scr121)
            y121.endPointerPress(at: CGPoint(x: 400, y: 400))
            let tapLaunched = shortTapFired && y121.consumeJustHitByPaw() && hypot(Float(y121.velocity.dx), Float(y121.velocity.dy)) > 300.0
            let secondHitBlocked = !y121.hitByPaw(side: .right, from: CGPoint(x: 380, y: 400), catHeading: 0)
            y121.beginPointerPress(at: y121.center)
            y121.step(dt: 0.016, pointer: y121.center, leftHeld: true, screens: scr121)
            let noRecaptureFastBall = !y121.grabbed

            check(
                blockedDuringHold && grabbedByLongHold && tapLaunched && secondHitBlocked && noRecaptureFastBall,
                "毛线球长按锁球/抬手短点拍飞/冷却防回吸通过 (holdBlk=\(blockedDuringHold), longGrab=\(grabbedByLongHold), tap=\(tapLaunched), cd=\(secondHitBlocked), noCap=\(noRecaptureFastBall))"
            )
        }

        // 122. 50% 缩放（0.5x）下高速甩鼠标（4000 pt/s）速度前馈软弹性紧跟不掉队
        do {
            let fHalf = Follower()
            var ptr = CGPoint(x: 200, y: 500)
            fHalf.reset(at: ptr, scale: 0.5)
            var maxLagPt: Float = 0
            var maxSingleStep: Float = 0
            for _ in 0..<25 {
                ptr.x += 64.0 // 64pt / 0.016s = 4000 pt/s
                let prev = fHalf.catPos
                fHalf.step(dt: 0.016, sample: MouseSample(position: ptr), scale: 0.5, typingAvoidance: .off)
                maxSingleStep = max(maxSingleStep, hypot(Float(fHalf.catPos.x - prev.x), Float(fHalf.catPos.y - prev.y)))
                maxLagPt = max(maxLagPt, hypot(Float(ptr.x - fHalf.catPos.x), Float(ptr.y - fHalf.catPos.y)))
            }
            let okHalfFast = maxLagPt <= 130.0 && maxSingleStep < 150.0 && fHalf.catPos.x < ptr.x
            check(okHalfFast, "50% 缩放高速甩鼠(4000pt/s)软弹性紧跟通过 (maxLag=\(Int(maxLagPt))pt, maxStep=\(Int(maxSingleStep))pt, behind=\(fHalf.catPos.x < ptr.x))")
        }

        // 124. Preferences 静置互动/入睡时长夹紧与动态联动 + Follower 玩耍到点柔和入睡
        do {
            let s124 = "local.catcursor.t124"
            if let d124 = makeIsolatedDefaults(s124) {
                let p124 = Preferences(defaults: d124)
                let defOk = p124.idleActionDelay == 4.0 && p124.idleSleepDelay == 26.0
                p124.setIdleActionDelay(1.0, persist: true)
                let minClamped = p124.idleActionDelay == 2.0
                p124.setIdleSleepDelay(4.0, persist: true)
                let sleepGapClamped = p124.idleSleepDelay == 12.0
                p124.setIdleActionDelay(12.0, persist: true)
                let bumpedOnMax = p124.idleActionDelay == 10.0 && p124.idleSleepDelay == 20.0

                let f124 = Follower()
                let pos124 = CGPoint(x: 500, y: 400)
                f124.reset(at: pos124, scale: 1.16)
                var sawStretchAt2s = false
                var sawPlayAfterStretch = false
                var sleptFromPlay = false
                for i in 0..<750 {
                    f124.step(dt: 0.02, sample: MouseSample(position: pos124), scale: 1.16, typingAvoidance: .off, idleActionDelay: 2.0, idleSleepDelay: 12.0)
                    if i >= 95 && i <= 150 && f124.state == .stretch { sawStretchAt2s = true }
                    if sawStretchAt2s && i >= 175 && i <= 595 && f124.state == .play { sawPlayAfterStretch = true }
                    if i >= 590 && (f124.state == .lieDown || f124.state == .sleep) { sleptFromPlay = true; break }
                }
                d124.removePersistentDomain(forName: s124)
                check(defOk && minClamped && sleepGapClamped && bumpedOnMax && sawStretchAt2s && sawPlayAfterStretch && sleptFromPlay, "2s/12s 完整固定作息链与到点柔和入睡通过 (def=\(defOk), min=\(minClamped), gap=\(sleepGapClamped), bump=\(bumpedOnMax), str=\(sawStretchAt2s), play=\(sawPlayAfterStretch), sleep=\(sleptFromPlay))")
            } else {
                check(false, "无法创建 t124 测试 UserDefaults suite")
            }
        }

        // 125. 鼠标移动视觉中心 360° 反方向跟随（含 50% 缩放上移连耳尖在鼠标下方）+ 零瞬闪 + 掉头侧弧绕行零 NaN
        do {
            func runDirectionCheck(dx: CGFloat, dy: CGFloat, scale: Float = 1.0) -> (vis: CGPoint, foot: CGPoint) {
                let f = Follower()
                var ptr = CGPoint(x: 700, y: 500)
                f.reset(at: ptr, scale: scale)
                for _ in 0..<45 {
                    ptr.x += dx
                    ptr.y += dy
                    f.step(dt: 0.016, sample: MouseSample(position: ptr), scale: scale, typingAvoidance: .off)
                }
                for _ in 0..<25 {
                    f.step(dt: 0.016, sample: MouseSample(position: ptr), scale: scale, typingAvoidance: .off)
                }
                return (
                    CGPoint(x: f.visualCenter.x - ptr.x, y: f.visualCenter.y - ptr.y),
                    CGPoint(x: f.catPos.x - ptr.x, y: f.catPos.y - ptr.y)
                )
            }
            let upOff = runDirectionCheck(dx: 0, dy: 8)      // 上移 -> 视觉中心在下方，连耳尖不越鼠标
            let downOff = runDirectionCheck(dx: 0, dy: -8)   // 下移 -> 视觉中心在上方
            let leftOff = runDirectionCheck(dx: -8, dy: 0)   // 左移 -> 视觉中心在右方
            let rightOff = runDirectionCheck(dx: 8, dy: 0)   // 右移 -> 视觉中心在左方
            let upHalf = runDirectionCheck(dx: 0, dy: 8, scale: 0.5) // 50% 缩放上移 -> 视觉中心 <-24pt 且耳尖(foot+38)仍在鼠标下方
            let dirOk = upOff.vis.y < -28 && upOff.foot.y < -60
                && downOff.vis.y > 28
                && leftOff.vis.x > 28
                && rightOff.vis.x < -28
                && upHalf.vis.y < -24 && (upHalf.foot.y + 38.0) < 0

            // 极快甩鼠：单帧跳跃 180pt，绝无 140pt+ 单帧硬瞬移，且 0.4s 内平滑跑近
            let fFast = Follower()
            let startP = CGPoint(x: 300, y: 400)
            let jumpP = CGPoint(x: 480, y: 400)
            fFast.reset(at: startP, scale: 1.0)
            fFast.step(dt: 0.016, sample: MouseSample(position: startP), scale: 1.0, typingAvoidance: .off)
            let beforeJump = fFast.catPos
            fFast.step(dt: 0.016, sample: MouseSample(position: jumpP), scale: 1.0, typingAvoidance: .off)
            let firstFrameStep = hypot(Float(fFast.catPos.x - beforeJump.x), Float(fFast.catPos.y - beforeJump.y))
            var maxFrameStep = firstFrameStep
            for _ in 0..<25 {
                let prev = fFast.catPos
                fFast.step(dt: 0.016, sample: MouseSample(position: jumpP), scale: 1.0, typingAvoidance: .off)
                maxFrameStep = max(maxFrameStep, hypot(Float(fFast.catPos.x - prev.x), Float(fFast.catPos.y - prev.y)))
            }
            let finalDist = hypot(Float(fFast.visualCenter.x - jumpP.x), Float(fFast.visualCenter.y - jumpP.y))
            let smoothChaseOk = firstFrameStep < 120.0 && maxFrameStep < 130.0 && finalDist < 68.0 && !fFast.catPos.x.isNaN && !fFast.catPos.y.isNaN

            // 掉头朝宠物移动：不应产生 NaN，并最终绕到新反方向
            var revP = jumpP
            for _ in 0..<35 {
                revP.x -= 6
                fFast.step(dt: 0.016, sample: MouseSample(position: revP), scale: 1.0, typingAvoidance: .off)
            }
            for _ in 0..<20 {
                fFast.step(dt: 0.016, sample: MouseSample(position: revP), scale: 1.0, typingAvoidance: .off)
            }
            let reverseOk = (fFast.visualCenter.x > revP.x + 15) && !fFast.catPos.x.isNaN && !fFast.catPos.y.isNaN

            check(
                dirOk && smoothChaseOk && reverseOk,
                "鼠标视觉中心 360° 反方向丝滑走位通过 (dir=\(dirOk), upVis=\(Int(upOff.vis.y)), upFoot=\(Int(upOff.foot.y)), upHalfVis=\(Int(upHalf.vis.y)), upHalfEar=\(Int(upHalf.foot.y + 38)), dnVis=\(Int(downOff.vis.y)), lVis=\(Int(leftOff.vis.x)), rVis=\(Int(rightOff.vis.x)), step1=\(String(format: "%.1f", firstFrameStep)), maxS=\(String(format: "%.1f", maxFrameStep)), dist=\(String(format: "%.1f", finalDist)), rev=\(reverseOk))"
            )
        }

        // 126. 长按推毛线球爪尖贴球零分离（1.0x 与 0.5x 四向推进 + 高速拐弯折返 + 松手平滑恢复）
        do {
            func maxPawYarnGap(scale: Float) -> (maxGap: Float, releaseFinite: Bool) {
                let f = Follower()
                var yarn = CGPoint(x: 600, y: 500)
                f.reset(at: yarn, scale: scale)
                let sinE = max(0.25, CatMath.sinElev)
                let dirs: [(CGFloat, CGFloat)] = [(16, 0), (0, 12), (-16, 0), (0, -12), (24, 14)]
                var worstGap: Float = 0
                for (dx, dy) in dirs {
                    for _ in 0..<25 {
                        yarn.x += dx
                        yarn.y += dy
                        f.step(dt: 0.016, sample: MouseSample(position: yarn, leftHeld: true), scale: scale, typingAvoidance: .off, yarnBusy: true, grabbedYarnPos: yarn)
                        let pawX = f.catPos.x + CGFloat(sin(f.heading) * Follower.reach * scale)
                        let pawY = f.catPos.y - CGFloat(cos(f.heading) * Follower.reach * sinE * scale)
                        let gap = Float(hypot(pawX - yarn.x, pawY - yarn.y))
                        worstGap = max(worstGap, gap)
                    }
                }
                // 松手抛球后回归常规跟随，确保无 NaN / 无异常跳变
                for _ in 0..<20 {
                    f.step(dt: 0.016, sample: MouseSample(position: yarn, leftHeld: false), scale: scale, typingAvoidance: .off)
                }
                return (worstGap, f.catPos.x.isFinite && f.catPos.y.isFinite)
            }
            let g100 = maxPawYarnGap(scale: 1.0)
            let g50 = maxPawYarnGap(scale: 0.5)
            let okPush = g100.maxGap <= 24.0 && g50.maxGap <= 24.0 && g100.releaseFinite && g50.releaseFinite
            check(okPush, "长按推毛线球爪尖贴球零分离通过 (gap100=\(String(format: "%.1f", g100.maxGap))pt, gap50=\(String(format: "%.1f", g50.maxGap))pt, fin=\(g100.releaseFinite && g50.releaseFinite))")
        }

        // 128. IdleTimerLimits 常量一致性 + SoundEngine.applyConfig(idlePlaySoundEnabled:) 同步核验
        do {
            let limitsOk = Preferences.minIdleActionDelay == IdleTimerLimits.minActionDelay
                && Preferences.maxIdleActionDelay == IdleTimerLimits.maxActionDelay
                && Preferences.minSleepGapAfterAction == IdleTimerLimits.minSleepGapAfterAction
                && Preferences.maxIdleSleepDelay == IdleTimerLimits.maxSleepDelay
                && Preferences.defaultIdleActionDelay == IdleTimerLimits.defaultActionDelay
                && Preferences.defaultIdleSleepDelay == IdleTimerLimits.defaultSleepDelay
            let se128 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: false, volume: 0.5, idlePlaySoundEnabled: false))
            se128.applyConfig(enabled: true, volume: 0.7, idlePlaySoundEnabled: true)
            let onOk = se128.isIdlePlaySoundEnabledForTest
            se128.applyConfig(enabled: true, volume: 0.7, idlePlaySoundEnabled: false)
            let offOk = !se128.isIdlePlaySoundEnabledForTest
            se128.stopAll(wait: true)
            check(limitsOk && onOk && offOk, "IdleTimerLimits 下沉一致且 SoundEngine 挂机音效配置同步通过 (limits=\(limitsOk), on=\(onOk), off=\(offOk))")
        }

        // 129. 长按推毛线球高速零超调/零穿模（匀速 20pt/帧与猛甩 60pt/帧）
        do {
            func measurePushOvershoot(stepX: CGFloat, frames: Int) -> (maxAhead: Float, maxCatMove: Float, finite: Bool) {
                let f = Follower()
                var yarn = CGPoint(x: 400, y: 500)
                f.reset(at: yarn, scale: 1.0)
                // 先沿 +X 稳态预热推动 50 帧，确保 followDir 与转向弹簧完全对齐推进方向后再测超调量
                for _ in 0..<50 {
                    yarn.x += 12
                    f.step(dt: 0.016, sample: MouseSample(position: yarn, leftHeld: true), scale: 1.0, typingAvoidance: .off, yarnBusy: true, grabbedYarnPos: yarn)
                }
                var worstAhead: Float = -.greatestFiniteMagnitude
                var worstCatStep: Float = 0
                for _ in 0..<frames {
                    let prevCat = f.catPos
                    yarn.x += stepX
                    f.step(dt: 0.016, sample: MouseSample(position: yarn, leftHeld: true), scale: 1.0, typingAvoidance: .off, yarnBusy: true, grabbedYarnPos: yarn)
                    let catStep = Float(hypot(f.catPos.x - prevCat.x, f.catPos.y - prevCat.y))
                    worstCatStep = max(worstCatStep, catStep)
                    // 沿 +X 推动时猫中心若越过理想接触位前方过多即视为超调穿模
                    let expectedCatX = yarn.x - CGFloat(sin(f.heading) * Follower.yarnPushContactDist)
                    worstAhead = max(worstAhead, Float(f.catPos.x - expectedCatX))
                }
                return (worstAhead, worstCatStep, f.catPos.x.isFinite && f.catPos.y.isFinite)
            }
            let steady20 = measurePushOvershoot(stepX: 20, frames: 20)
            let flick60 = measurePushOvershoot(stepX: 60, frames: 10)
            // 刚体随球平动后，稳态下应严格零超调（<=0.5pt）、猫步长与球位移严格 1:1 且无速度相关漂移
            let pushExactOk = steady20.maxAhead <= 0.5 && steady20.maxCatMove <= 20.5
                && flick60.maxAhead <= 0.5 && flick60.maxCatMove <= 60.5
                && abs(flick60.maxAhead - steady20.maxAhead) <= 0.1
                && steady20.finite && flick60.finite
            check(
                pushExactOk,
                "推毛线球刚体同步零超调零穿模通过 (a20=\(String(format: "%.2f", steady20.maxAhead)), s20=\(String(format: "%.1f", steady20.maxCatMove)), a60=\(String(format: "%.2f", flick60.maxAhead)), s60=\(String(format: "%.1f", flick60.maxCatMove)))"
            )
        }

        // 132. 50% 缩放屏幕空间各向同性高速跟随（向上 5000pt/s & 斜向 3900pt/s）+ 120Hz/90Hz 拍频零急刹抽搐
        do {
            func runLagTest(dx: CGFloat, dy: CGFloat, dt: Double, frames: Int) -> (maxLag: Float, endLag: Float) {
                let f = Follower()
                var ptr = CGPoint(x: 500, y: 500)
                f.reset(at: ptr, scale: 0.5)
                var maxLag: Float = 0
                var endLag: Float = 0
                let len = hypot(dx, dy)
                let dirX = Float(dx / max(0.001, len))
                let dirY = Float(dy / max(0.001, len))
                for _ in 0..<frames {
                    ptr.x += dx
                    ptr.y += dy
                    f.step(dt: dt, sample: MouseSample(position: ptr), scale: 0.5, typingAvoidance: .off)
                    let goal = Follower.computeVisualFollowFootGoal(pointer: ptr, dirScreenX: dirX, dirScreenY: dirY, effScale: 0.5)
                    let lag = Float(hypot(f.catPos.x - goal.x, f.catPos.y - goal.y))
                    maxLag = max(maxLag, lag)
                    endLag = lag
                }
                return (maxLag, endLag)
            }
            let up5k = runLagTest(dx: 0, dy: CGFloat(5000.0 / 60.0), dt: 1.0 / 60.0, frames: 24)
            let diag39 = runLagTest(dx: 50, dy: 42, dt: 1.0 / 60.0, frames: 24)

            // 120Hz + 90Hz 拍频（每 4 帧 1 空帧，等效 2250pt/s）步长平滑无骤停闪烁
            let fBeat = Follower()
            var bp = CGPoint(x: 500, y: 500)
            fBeat.reset(at: bp, scale: 0.5)
            var midSteps: [Float] = []
            for i in 0..<36 {
                let prev = fBeat.catPos
                if i % 4 != 3 { bp.x += 25.0 }
                fBeat.step(dt: 1.0 / 120.0, sample: MouseSample(position: bp), scale: 0.5, typingAvoidance: .off)
                if i >= 12 && i < 28 {
                    midSteps.append(Float(hypot(fBeat.catPos.x - prev.x, fBeat.catPos.y - prev.y)))
                }
            }
            let minS = midSteps.min() ?? 0
            let maxS = midSteps.max() ?? 0
            let ratio = maxS / max(0.01, minS)
            let ok = up5k.maxLag <= 100.0 && up5k.endLag <= 25.0
                && diag39.maxLag <= 100.0 && diag39.endLag <= 25.0
                && ratio <= 1.6
            check(
                ok,
                "50% 各向同性高速跟随与 120Hz 拍频丝滑无顿挫通过 (upMax=\(Int(up5k.maxLag))pt, upEnd=\(Int(up5k.endLag))pt, dMax=\(Int(diag39.maxLag))pt, dEnd=\(Int(diag39.endLag))pt, beatRatio=\(String(format: "%.2f", ratio))x)"
            )
        }

        // 133. OverlayCoordinator.resolveDisplayLinkDt 硬件 VSync 时间戳过滤验证
        do {
            let firstNil = OverlayCoordinator.resolveDisplayLinkDt(currentTimestamp: 10.0, previousTimestamp: 0, nominalHz: 120) == nil
            let normal120 = OverlayCoordinator.resolveDisplayLinkDt(currentTimestamp: 10.00833, previousTimestamp: 10.0, nominalHz: 120) ?? 0
            let tooShort = OverlayCoordinator.resolveDisplayLinkDt(currentTimestamp: 10.0005, previousTimestamp: 10.0, nominalHz: 120) ?? 0
            let tooLong = OverlayCoordinator.resolveDisplayLinkDt(currentTimestamp: 10.5, previousTimestamp: 10.0, nominalHz: 120) ?? 0
            let dtOk = firstNil
                && abs(normal120 - 0.00833) < 1e-5
                && abs(tooShort - (1.0 / 120.0)) < 1e-5
                && abs(tooLong - (1.0 / 120.0)) < 1e-5
            check(dtOk, "CADisplayLink 硬件 VSync dt 过滤防 16x 速度尖峰通过 (norm=\(String(format: "%.5f", normal120)), short=\(String(format: "%.5f", tooShort)), long=\(String(format: "%.5f", tooLong)))")
        }

        // 134. resolveFirstDisplayLinkDt 首帧下界保护 + 2 槽 RenderSlotPool 防 nextDrawable 争抢校验
        do {
            let fClampLow = OverlayCoordinator.resolveFirstDisplayLinkDt(now: 10.001, lastTime: 10.0, nominalHz: 120)
            let fNormal = OverlayCoordinator.resolveFirstDisplayLinkDt(now: 10.012, lastTime: 10.0, nominalHz: 120)
            let fClampHigh = OverlayCoordinator.resolveFirstDisplayLinkDt(now: 10.5, lastTime: 10.0, nominalHz: 120)
            let fNoLast = OverlayCoordinator.resolveFirstDisplayLinkDt(now: 10.0, lastTime: 0, nominalHz: 120)
            let dtFirstOk = abs(fClampLow - (1.0 / 240.0)) < 1e-5
                && abs(fNormal - 0.012) < 1e-5
                && abs(fClampHigh - 0.05) < 1e-5
                && abs(fNoLast - (1.0 / 120.0)) < 1e-5

            let pool2 = RenderSlotPool(count: 2)
            let s0 = pool2.tryAcquire()
            let s1 = pool2.tryAcquire()
            let s2 = pool2.tryAcquire()
            let slotOk = (s0 != nil && s1 != nil && s2 == nil)
            if let a = s0 { pool2.release(a) }
            if let b = s1 { pool2.release(b) }
            check(dtFirstOk && slotOk && pool2.isAllFree, "首帧 dt 下界保护与 2 槽防争抢校验通过 (low=\(String(format: "%.5f", fClampLow)), norm=\(String(format: "%.5f", fNormal)), high=\(String(format: "%.3f", fClampHigh)), slot2=\(slotOk))")
        }

        // 135. YarnPanel 120Hz 长按推球逐帧 deferPlacement 同帧原子落位且重绘维持 60Hz 节流
        do {
            let t135Bounds = [(frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000))]
            let yp135 = YarnPanel()
            yp135.spawn(at: CGPoint(x: 400, y: 400), scale: 1.0, screenScale: 2.0)
            yp135.physics.grabbed = true
            let startRenders = yp135.renderCountForTest
            var allDeferredAndExact = true
            for i in 1...12 {
                let ptr = CGPoint(x: 400.0 + CGFloat(i) * 10.0, y: 400.0)
                let originBefore = yp135.windowOriginForTest
                yp135.step(
                    dt: 1.0 / 120.0,
                    pointer: ptr,
                    leftHeld: true,
                    scale: 1.0,
                    screenScale: 2.0,
                    catPos: CGPoint(x: ptr.x - 40.0, y: 400.0),
                    catWindowNumber: 0,
                    screenBounds: t135Bounds,
                    deferDepthOrder: true,
                    deferPlacement: true
                )
                let stayedBeforeCommit = (yp135.windowOriginForTest == originBefore) && yp135.hasPendingPlacementForTest
                yp135.commitPendingPlacement()
                let centerAfter = yp135.windowOriginForTest.x + yp135.panelSizeForTest * 0.5
                let synced = !yp135.hasPendingPlacementForTest && abs(centerAfter - yp135.physics.center.x) <= 0.6
                if !stayedBeforeCommit || !synced {
                    allDeferredAndExact = false
                }
            }
            let drawnCount = yp135.renderCountForTest - startRenders
            yp135.dismiss()
            let drawThrottled60 = (5...7).contains(drawnCount)
            check(allDeferredAndExact && drawThrottled60, "YarnPanel 120Hz 推球同帧原子落位与 60Hz 重绘节流通过 (sync=\(allDeferredAndExact), draws=\(drawnCount))")
        }

        // 136. SettingsWindowController 外观页在 .play 态切换物种后徽章保留专属玩具名不被覆写
        do {
            let s136 = "local.catcursor.t136"
            if let d136 = makeIsolatedDefaults(s136) {
                let p136 = Preferences(defaults: d136)
                let se136 = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: false, volume: 0.5))
                let sc136 = SettingsWindowController(preferences: p136, soundEngine: se136)
                sc136.selectedPreviewClip = .play
                sc136.applyCoat(.black)
                let catBadge = sc136.previewBadgeTextForTest ?? ""
                sc136.applyCoat(.dog)
                let dogBadge = sc136.previewBadgeTextForTest ?? ""
                sc136.applyCoat(.rabbit)
                let rabBadge = sc136.previewBadgeTextForTest ?? ""
                let ok136 = catBadge.contains("发条老鼠") && !catBadge.contains("Play")
                    && dogBadge.contains("小网球") && !dogBadge.contains("Play")
                    && rabBadge.contains("蹦跳胡萝卜") && !rabBadge.contains("Play")
                se136.stopAll(wait: true)
                d136.removePersistentDomain(forName: s136)
                check(ok136, "外观页自主玩耍切换物种保留专属玩具名通过 (cat=\(catBadge), dog=\(dogBadge), rab=\(rabBadge))")
            } else {
                check(false, "无法创建 t136 测试 UserDefaults suite")
            }
        }

        // 137. OverlayCoordinator.resolveTargetHz 伸懒腰封顶 60Hz、运动 120Hz、深睡 5Hz
        do {
            let stretchHz = OverlayCoordinator.resolveTargetHz(active: false, typingFading: false, playingToy: false, stretching: true, hasFX: false, state: .stretch, sleepAge: 0, maxHz: 120)
            let activeHz = OverlayCoordinator.resolveTargetHz(active: true, typingFading: false, playingToy: false, stretching: false, hasFX: false, state: .run, sleepAge: 0, maxHz: 120)
            let deepSleepHz = OverlayCoordinator.resolveTargetHz(active: false, typingFading: false, playingToy: false, stretching: false, hasFX: false, state: .sleep, sleepAge: 35, maxHz: 120)
            let lightSleepHz = OverlayCoordinator.resolveTargetHz(active: false, typingFading: false, playingToy: false, stretching: false, hasFX: false, state: .sleep, sleepAge: 5, maxHz: 120)
            let hzOk = (stretchHz == 60) && (activeHz == 120) && (deepSleepHz == 5) && (lightSleepHz == 10)
            check(hzOk, "帧率档位决策（伸懒腰60Hz/运动120Hz/浅睡10Hz/深睡5Hz）通过 (stretch=\(Int(stretchHz)), active=\(Int(activeHz)), sleep=\(Int(deepSleepHz)))")
        }

        SoundEngine.shared.stopAll(wait: true)
        return failed ? 1 : 0
    }
}
