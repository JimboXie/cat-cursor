import AppKit
import QuartzCore

/// 浮窗总调度器：
/// - 免权限事件即时唤醒（点击响应 < 2ms）
/// - 单屏归属迁移 + 仅钳制异构 DPI 共享接缝边 + Shader 逻辑偏移补偿（边缘/接缝零脱离 + 多屏零分身）
final class OverlayCoordinator: NSObject {
    static let baseWindowSize: CGFloat = 260.0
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
    private var clampedShiftPt: CGPoint = .zero
    private var displayLink: CADisplayLink?
    private var lastTime: CFTimeInterval = 0
    private var currentHz: Float = 60
    private var sleepEnteredAt: CFTimeInterval = 0
    private var observers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []
    private var screenLocked = false
    private var pausedForFullscreen = false
    private var lastFullscreenDetected = false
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
        inputMonitor.onUrgentInput = { [weak self] isClick in
            self?.handleUrgentInput(isClick: isClick)
        }
        inputMonitor.onFullscreenChange = { [weak self] detected in
            guard let self else { return }
            self.lastFullscreenDetected = detected
            self.refreshFullscreenPause()
        }
    }

    /// 供自检验证 Shader 接缝偏移补偿数学公式
    static func compensatedViewScale(windowWidth: CGFloat, shrinkFactor: Float, clampedShiftPt: CGPoint) -> V4 {
        let halfLogic = baseViewHalfLogic / max(0.35, shrinkFactor)
        let effPxPerLogic = Float(windowWidth) / (halfLogic * 2.0)
        let compX = Float(clampedShiftPt.x) / effPxPerLogic
        let compY = (baseCenterOffsetY / max(0.35, shrinkFactor)) - Float(clampedShiftPt.y) / effPxPerLogic
        return V4(halfLogic, halfLogic, compX, compY)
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
        inputMonitor.updateScreenFrames(NSScreen.screens.map(\.frame))
        inputMonitor.start()
        updateWindowSizeIfNeeded(explicitScale: scale)
        updateWindowOrigin(screen: activeScreen)
        renderCurrentFrame(prefs: prefs)
        panel.orderFrontRegardless()
        registerObservers()
        if !screenLocked && !pausedForFullscreen {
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
        clampedShiftPt = .zero
        pausedForFullscreen = false
        panel.orderOut(nil)
    }

    func refreshFullscreenPause() {
        let shouldPause = running && !screenLocked && Preferences.shared.pauseInFullscreen && lastFullscreenDetected
        guard shouldPause != pausedForFullscreen else { return }
        pausedForFullscreen = shouldPause
        if shouldPause {
            displayLink?.invalidate()
            displayLink = nil
            panel.orderOut(nil)
            pointerOverlay.restore()
            yarnPanel.dismiss()
            SoundEngine.shared.stopAll()
        } else if running && !screenLocked {
            lastTime = 0
            activeScreen = screenContaining(NSEvent.mouseLocation)
            panel.orderFrontRegardless()
            rebuildDisplayLink(for: activeScreen)
        }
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
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.inputMonitor.updateScreenFrames(NSScreen.screens.map(\.frame))
            guard !self.screenLocked, !self.pausedForFullscreen else { return }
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
            if !pausedForFullscreen {
                activeScreen = screenContaining(NSEvent.mouseLocation)
                rebuildDisplayLink(for: activeScreen)
            }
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

    private func boostFrameRate() {
        guard let dl = displayLink else { return }
        let maxHz = Float(activeScreen?.maximumFramesPerSecond ?? 60)
        let targetHz = min(120, max(60, maxHz))
        if abs(targetHz - currentHz) > 0.5 {
            currentHz = targetHz
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: targetHz, preferred: targetHz)
        }
    }

    private func handleUrgentInput(isClick: Bool) {
        guard running && !screenLocked && !pausedForFullscreen else { return }
        boostFrameRate()
        let now = CACurrentMediaTime()
        if isClick || (now - lastTime) > 0.010 {
            stepAndRender(now: now)
        }
    }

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

    /// 仅对「与不同 backingScaleFactor 屏幕相邻的共享接缝边」做钳制；外边缘完全放开自由滑动
    /// 被钳制的偏移量写入 clampedShiftPt，并在 renderCurrentFrame 内补偿进 Shader viewScale，彻底消灭脱离
    private func updateWindowOrigin(screen: NSScreen?) {
        let sz = panel.frame.size
        let k = sz.width / CGFloat(Self.baseViewHalfLogic * 2.0)
        let bs = max(1.0, screen?.backingScaleFactor ?? 2.0)
        let rawX = follower.catPos.x - sz.width * 0.5
        let rawY = follower.catPos.y - (sz.height * 0.5 + CGFloat(Self.baseCenterOffsetY) * k)
        var clampedX = rawX
        var clampedY = rawY

        if let scr = screen {
            let f = scr.frame
            for other in NSScreen.screens where other !== scr && abs(other.backingScaleFactor - scr.backingScaleFactor) > 0.1 {
                let o = other.frame
                let overlapY = min(f.maxY, o.maxY) > max(f.minY, o.minY)
                let overlapX = min(f.maxX, o.maxX) > max(f.minX, o.minX)
                if overlapY {
                    if abs(o.minX - f.maxX) < 4.0 { clampedX = min(clampedX, f.maxX - sz.width) }
                    if abs(o.maxX - f.minX) < 4.0 { clampedX = max(clampedX, f.minX) }
                }
                if overlapX {
                    if abs(o.minY - f.maxY) < 4.0 { clampedY = min(clampedY, f.maxY - sz.height) }
                    if abs(o.maxY - f.minY) < 4.0 { clampedY = max(clampedY, f.minY) }
                }
            }
        }

        let alignedX = (clampedX * bs).rounded() / bs
        let alignedY = (clampedY * bs).rounded() / bs
        clampedShiftPt = CGPoint(x: alignedX - rawX, y: alignedY - rawY)

        let origin = CGPoint(x: alignedX, y: alignedY)
        if origin != panel.frame.origin {
            panel.setFrameOrigin(origin)
        }
    }

    private func renderCurrentFrame(prefs: Preferences) {
        let effScale = prefs.scale * follower.shrinkFactor
        let viewScale = Self.compensatedViewScale(
            windowWidth: panel.frame.size.width,
            shrinkFactor: follower.shrinkFactor,
            clampedShiftPt: clampedShiftPt
        )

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
        stepAndRender(now: link.timestamp)
    }

    private func stepAndRender(now: CFTimeInterval) {
        autoreleasepool {
            let dt = lastTime == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, now - lastTime))
            lastTime = max(lastTime, now)

            let prefs = Preferences.shared
            let sample = inputMonitor.sample(dt: dt)

            if let targetScreen = screenContaining(sample.position), targetScreen !== activeScreen {
                migrate(to: targetScreen, pointer: sample.position, prefs: prefs)
                return
            }
            let screenScale = activeScreen?.backingScaleFactor ?? 2.0

            follower.step(dt: dt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

            pointerOverlay.update(
                dt: dt,
                pointer: sample.position,
                screenScale: screenScale,
                hideRequested: prefs.hideNativeCursor && running && !screenLocked && !pausedForFullscreen,
                typingHidden: follower.typingHidden
            )

            yarnPanel.step(
                dt: dt,
                pointer: sample.position,
                leftHeld: sample.leftHeld,
                scale: prefs.scale,
                catPos: follower.catPos,
                catWindowNumber: panel.windowNumber
            )

            SoundEngine.shared.syncLoops(state: follower.state, coat: prefs.coat)

            updateWindowOrigin(screen: activeScreen)
            panel.alphaValue = CGFloat(follower.typingAlpha)
            panel.metalView.syncBackingScale(explicitScale: screenScale)

            if follower.typingAlpha > 0.01 {
                renderCurrentFrame(prefs: prefs)
            }

            if let dl = displayLink {
                let maxHz = Float(activeScreen?.maximumFramesPerSecond ?? 60)
                let active = follower.activePaw != nil || yarnPanel.isMoving || follower.state == .walk || follower.state == .run || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll || follower.idleDuration < 1.2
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
                    dl.preferredFrameRateRange = CAFrameRateRange(minimum: min(8, targetHz), maximum: targetHz, preferred: targetHz)
                }
            }
        }
    }
}
