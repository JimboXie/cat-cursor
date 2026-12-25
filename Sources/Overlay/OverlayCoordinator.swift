import AppKit
import QuartzCore

/// 浮窗总调度器：串联零权限输入 -> 16 动作 Follower -> Metal SDF/FX -> 私有光标隐藏 -> 毛线球 -> 音效 + 锁屏停帧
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

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        let prefs = Preferences.shared
        follower.reset(at: NSEvent.mouseLocation, scale: prefs.scale)
        inputMonitor.start()
        updateWindowSizeIfNeeded()
        updateWindowOrigin()
        panel.orderFrontRegardless()
        registerObservers()
        if !screenLocked {
            rebuildDisplayLink()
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
        panel.orderOut(nil)
    }

    func refreshScale() {
        updateWindowSizeIfNeeded()
        updateWindowOrigin()
    }

    func triggerDemo(_ clip: ClipId) {
        if !running { start() }
        follower.triggerDemo(clip)
    }

    func toggleYarn() {
        if !running { start() }
        yarnPanel.toggle(at: NSEvent.mouseLocation, scale: Preferences.shared.scale)
    }

    private func updateWindowSizeIfNeeded() {
        let s = CGFloat(Preferences.shared.scale / 1.16)
        let side = (Self.baseWindowSize * max(0.85, s)).rounded(.up)
        let sz = CGSize(width: side, height: side)
        if panel.frame.size != sz {
            panel.setContentSize(sz)
            panel.metalView.frame = CGRect(origin: .zero, size: sz)
            panel.metalView.syncBackingScale()
        }
    }

    private func registerObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: panel, queue: .main) { [weak self] _ in
            self?.panel.metalView.syncBackingScale()
        })
        observers.append(nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: panel, queue: .main) { [weak self] _ in
            guard let self, self.running, !self.screenLocked else { return }
            self.panel.metalView.syncBackingScale()
            self.rebuildDisplayLink()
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
            rebuildDisplayLink()
        }
    }

    private func rebuildDisplayLink() {
        displayLink?.invalidate()
        let dl = panel.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maxHz = Float(panel.screen?.maximumFramesPerSecond ?? 60)
        currentHz = min(120, max(60, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: currentHz, preferred: currentHz)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
    }

    private func updateWindowOrigin() {
        let sz = panel.frame.size
        let k = sz.width / CGFloat(Self.baseViewHalfLogic * 2.0)
        let bs = max(1.0, panel.backingScaleFactor)
        let rawX = follower.catPos.x - sz.width * 0.5
        let rawY = follower.catPos.y - (sz.height * 0.5 + CGFloat(Self.baseCenterOffsetY) * k)
        // 对齐物理像素网格，消除窗口半像素抖动
        let origin = CGPoint(
            x: (rawX * bs).rounded() / bs,
            y: (rawY * bs).rounded() / bs
        )
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTime == 0 ? (1.0 / 60.0) : min(0.05, now - lastTime)
        lastTime = now

        let prefs = Preferences.shared
        let sample = inputMonitor.sample(dt: dt)

        // 1. 物理状态机步进
        follower.step(dt: dt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

        // 2. 光标隐藏与语义光标回显
        pointerOverlay.update(
            dt: dt,
            pointer: sample.position,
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

        // 5. 更新窗口位置（不改变 size；菜单缩身通过 Shader viewScale 完成！）
        updateWindowOrigin()
        panel.alphaValue = CGFloat(follower.typingAlpha)
        panel.metalView.syncBackingScale()

        if follower.typingAlpha > 0.01 {
            let effScale = prefs.scale * follower.shrinkFactor
            // 当 shrinkFactor < 1 时扩大逻辑视口半宽，等价于在固定窗口中心缩小猫咪，零纹理重建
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

        // 6. 自适应可变帧率（活跃 60–120Hz -> 闲置 20Hz -> 浅睡 10Hz -> 深睡 8Hz）
        let maxHz = Float(panel.screen?.maximumFramesPerSecond ?? 60)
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
