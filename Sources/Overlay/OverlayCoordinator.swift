import AppKit
import QuartzCore

/// 浮窗总调度器：串联零权限输入 -> 16 动作 Follower -> Metal SDF/FX -> 私有光标隐藏 -> 毛线球 -> 音效
/// 核心修复：单屏归属干净迁移（Single-Display Migration），彻底消灭异构 DPI 双屏（2x/1x）残影分身
final class OverlayCoordinator: NSObject {
    static let baseWindowSize: CGFloat = 280.0
    static let baseViewHalfLogic: Float = 112.0
    static let baseCenterOffsetY: Float = -42.0

    let panel: CatPanel
    let pointerOverlay = PointerOverlay()
    let yarnPanel = YarnPanel()
    let follower = Follower()

    private let inputMonitor = InputMonitor()
    private let solver = SkeletonSolver()
    private let solvedFrame = SolvedCatFrame()

    private var activeScreen: NSScreen?
    private var displayLink: CADisplayLink?
    private var lastTime: CFTimeInterval = 0
    private var currentHz: Float = 60
    private var sleepEnteredAt: CFTimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []
    private var screenLocked = false
    private(set) var running = false

    override init() {
        let sz = CGSize(width: Self.baseWindowSize, height: Self.baseWindowSize)
        self.panel = CatPanel(size: sz)
        super.init()

        follower.onHit = { [weak self] side, _ in
            guard let self else { return }
            SoundEngine.shared.playPaw(side)
            _ = self.yarnPanel.physics.hitByPaw(side: side, from: self.follower.catPos, catHeading: self.follower.heading)
        }
        follower.onMeow = { loud in
            SoundEngine.shared.playMeow(loud: loud, coat: Preferences.shared.coat)
        }
        follower.onStateChange = { [weak self] next, prev in
            if next == .sleep { self?.sleepEnteredAt = CACurrentMediaTime() }
            SoundEngine.shared.onStateChange(next, prev: prev)
        }
    }

    private func screenContaining(_ point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        if let hit = screens.first(where: { $0.frame.contains(point) }) { return hit }
        return activeScreen ?? NSScreen.main ?? screens.first
    }

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        let prefs = Preferences.shared
        let ptr = NSEvent.mouseLocation
        activeScreen = screenContaining(ptr)
        let scale = activeScreen?.backingScaleFactor ?? 2.0

        follower.reset(at: ptr, scale: prefs.scale)
        inputMonitor.start()
        updateWindowSizeIfNeeded(explicitScale: scale)
        updateWindowOrigin(screen: activeScreen)
        renderCurrentFrame(prefs: prefs)
        panel.orderFrontRegardless()
        registerObservers()
        if !screenLocked {
            rebuildDisplayLink(for: activeScreen)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        displayLink?.invalidate()
        displayLink = nil
        inputMonitor.stop()
        pointerOverlay.restore()
        yarnPanel.dismiss()
        SoundEngine.shared.stopAll()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        for o in distObservers { DistributedNotificationCenter.default.removeObserver(o) }
        distObservers.removeAll()
        activeScreen = nil
        panel.orderOut(nil)
    }

    func refreshScale() {
        let scale = activeScreen?.backingScaleFactor ?? 2.0
        updateWindowSizeIfNeeded(explicitScale: scale)
        updateWindowOrigin(screen: activeScreen)
    }

    func triggerDemo(_ clip: ClipId) {
        if !running { start() }
        follower.triggerDemo(clip)
    }

    func toggleYarn() {
        if !running { start() }
        yarnPanel.toggle(at: NSEvent.mouseLocation, scale: Preferences.shared.scale)
    }

    private func updateWindowSizeIfNeeded(explicitScale: CGFloat) {
        let s = CGFloat(Preferences.shared.scale / 1.16)
        let side = (Self.baseWindowSize * max(0.85, s)).rounded(.up)
        let sz = CGSize(width: side, height: side)
        if panel.frame.size != sz {
            panel.setContentSize(sz)
            panel.metalView.frame = CGRect(origin: .zero, size: sz)
        }
        panel.metalView.syncBackingScale(explicitScale: explicitScale)
    }

    private func registerObservers() {
        let nc = NotificationCenter.default
        // 仅监听锁屏/休眠与显示器热插拔；跨屏迁移动态统一由 onFrame 的单屏归属迁移完成，杜绝 didChangeScreen 重入风暴
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running, !self.screenLocked else { return }
            self.activeScreen = self.screenContaining(NSEvent.mouseLocation)
            if let scr = self.activeScreen {
                self.migrate(to: scr, pointer: NSEvent.mouseLocation, prefs: Preferences.shared)
            }
        })

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenSleep(true)
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenSleep(false)
        })

        let dnc = DistributedNotificationCenter.default()
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenSleep(true)
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.handleScreenSleep(false)
        })
    }

    private func handleScreenSleep(_ locked: Bool) {
        screenLocked = locked
        if locked {
            displayLink?.invalidate()
            displayLink = nil
            pointerOverlay.restore()
            SoundEngine.shared.stopAll()
        } else if running {
            lastTime = 0
            activeScreen = screenContaining(NSEvent.mouseLocation)
            rebuildDisplayLink(for: activeScreen)
        }
    }

    private func rebuildDisplayLink(for screen: NSScreen?) {
        displayLink?.invalidate()
        let dl = panel.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maxHz = Float(screen?.maximumFramesPerSecond ?? 60)
        currentHz = min(120, max(60, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: currentHz, preferred: currentHz)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    /// 核心修复：跨异构 DPI / 刷新率显示器干净迁移，先从旧屏摘除窗口合成面再在新屏按真实 DPI 呈现，100% 消灭双猫分身
    private func migrate(to target: NSScreen, pointer: CGPoint, prefs: Preferences) {
        panel.orderOut(nil)
        pointerOverlay.orderOutTemporarily()
        activeScreen = target

        let newScale = target.backingScaleFactor
        panel.metalView.syncBackingScale(explicitScale: newScale)
        follower.jumpToScreenBoundary(pointer: pointer, scale: prefs.scale)
        updateWindowOrigin(screen: target)
        renderCurrentFrame(prefs: prefs)
        panel.orderFrontRegardless()
        rebuildDisplayLink(for: target)
    }

    private func updateWindowOrigin(screen: NSScreen?) {
        let sz = panel.frame.size
        let k = sz.width / CGFloat(Self.baseViewHalfLogic * 2.0)
        let bs = max(1.0, screen?.backingScaleFactor ?? 2.0)
        var rawX = follower.catPos.x - sz.width * 0.5
        var rawY = follower.catPos.y - (sz.height * 0.5 + CGFloat(Self.baseCenterOffsetY) * k)

        // 若存在异构 DPI 屏（如 2x 内建 + 1x 外接），把透明窗口钳制在 activeScreen 内，杜绝半截骑缝触发 Space 克隆残影
        if let scr = screen {
            let f = scr.frame
            let hasDiffDPI = NSScreen.screens.contains { $0 !== scr && abs($0.backingScaleFactor - scr.backingScaleFactor) > 0.1 }
            if hasDiffDPI {
                rawX = min(max(rawX, f.minX), max(f.minX, f.maxX - sz.width))
                rawY = min(max(rawY, f.minY), max(f.minY, f.maxY - sz.height))
            }
        }

        let origin = CGPoint(
            x: (rawX * bs).rounded() / bs,
            y: (rawY * bs).rounded() / bs
        )
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func renderCurrentFrame(prefs: Preferences) {
        let effScale = prefs.scale * follower.shrinkFactor
        let halfLogic = Self.baseViewHalfLogic / max(0.35, follower.shrinkFactor)
        let centerY = Self.baseCenterOffsetY / max(0.35, follower.shrinkFactor)
        let viewScale = V4(halfLogic, halfLogic, 0.0, centerY)

        solver.solve(
            pose: follower.currentPose,
            coat: prefs.coat.config,
            renderScale: effScale,
            highDetail: false,
            gridRes: CatRenderer.liveGridRes,
            viewScale: viewScale,
            hitRings: follower.hitRings,
            out: solvedFrame
        )
        CatRenderer.shared.draw(solvedFrame, in: panel.metalView.metalLayer)
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTime == 0 ? (1.0 / 60.0) : min(0.05, now - lastTime)
        lastTime = now

        let prefs = Preferences.shared
        let sample = inputMonitor.sample(dt: dt)

        // 0. 单屏归属检测：跨屏时立即干净迁移（摘除旧屏表面 -> 切 DPI -> 贴身到新屏 -> 重建 DisplayLink）
        if let targetScreen = screenContaining(sample.position), targetScreen !== activeScreen {
            migrate(to: targetScreen, pointer: sample.position, prefs: prefs)
            return
        }
        let screenScale = activeScreen?.backingScaleFactor ?? 2.0

        // 1. 物理状态机步进
        follower.step(dt: dt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

        // 2. 光标隐藏与语义光标回显
        pointerOverlay.update(
            dt: dt,
            pointer: sample.position,
            screenScale: screenScale,
            hideRequested: prefs.hideNativeCursor && running && !screenLocked,
            typingHidden: follower.typingHidden
        )

        // 3. 毛线球物理与动态遮挡排序
        yarnPanel.step(
            dt: dt,
            pointer: sample.position,
            leftHeld: sample.leftHeld,
            scale: prefs.scale,
            catPos: follower.catPos,
            catWindowNumber: panel.windowNumber
        )

        // 4. 音频循环同步
        SoundEngine.shared.syncLoops(state: follower.state, coat: prefs.coat)

        // 5. 更新窗口位置（不改变 size；菜单缩身通过 Shader viewScale 完成）
        updateWindowOrigin(screen: activeScreen)
        panel.alphaValue = CGFloat(follower.typingAlpha)
        panel.metalView.syncBackingScale(explicitScale: screenScale)

        if follower.typingAlpha > 0.01 {
            renderCurrentFrame(prefs: prefs)
        }

        // 6. 自适应可变帧率（活跃 60–120Hz -> 闲置 20Hz -> 浅睡 10Hz -> 深睡 8Hz）
        let maxHz = Float(activeScreen?.maximumFramesPerSecond ?? 60)
        let active = yarnPanel.isMoving || follower.state == .walk || follower.state == .run || follower.state == .pawLeft || follower.state == .pawRight || follower.state == .pawBoth || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll || follower.idleDuration < 1.2
        let targetHz: Float
        if active {
            targetHz = min(120, max(60, maxHz))
        } else if follower.state == .sleep {
            let sleepAge = CACurrentMediaTime() - sleepEnteredAt
            targetHz = sleepAge > 30.0 ? 8.0 : 10.0
        } else {
            targetHz = 20.0
        }
        if abs(targetHz - currentHz) > 0.5 {
            currentHz = targetHz
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(8, targetHz), maximum: targetHz, preferred: targetHz)
        }
    }
}
