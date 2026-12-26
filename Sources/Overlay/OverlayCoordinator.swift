import AppKit
import QuartzCore

/// 浮窗总调度器：
/// - 组合 `ScreenPanelManager` 管理多屏槽位与拔屏幽灵防护
/// - 严格分离 `observers` / `wsObservers` / `distObservers`，零 7×24h 观察者泄漏
/// - 严格分离 `isDisplayAsleep` / `isSessionLocked` 与全屏暂停状态联动，杜绝锁屏亮屏提前启动与全屏假死消失
/// - 60Hz 外接屏/非 ProMotion 屏低频态（<= 20.5Hz）自动切至带 15ms leeway 的 `DispatchSourceTimer`，输入 <2ms 切回 `CADisplayLink`
final class OverlayCoordinator: NSObject {
    static let baseWindowSize: CGFloat = 260.0
    static let baseViewHalfLogic: Float = 112.0
    static let baseCenterOffsetY: Float = -42.0

    private let preferences: Preferences
    private let soundEngine: SoundEngine
    private let renderer: CatRenderer
    let screenManager = ScreenPanelManager()

    private var displayLink: CADisplayLink?
    private var displayLinkDisplayID: CGDirectDisplayID = 0
    private var displayLinkRebindWork: DispatchWorkItem?
    private var lowRateTimer: DispatchSourceTimer?
    private var lowRateHz: Float = 0

    private var lastSyncLoopState: ClipId?
    private var lastSyncLoopCoat: CoatId?
    private var lastSyncSleepWithin14s = false
    private var lastAppliedPanelAlpha: CGFloat = -1
    private var lastRenderTimestamp: CFTimeInterval = 0

    var activePanel: CatPanel { screenManager.activePanel(targetSize: targetWindowSize()) }
    var isYarnPresent: Bool { yarnPanel.isPresent }

    let pointerOverlay = PointerOverlay()
    let yarnPanel = YarnPanel()
    let follower = Follower()

    private let inputMonitor = InputMonitor()
    private let solver = SkeletonSolver()
    private let solvedFrame = SolvedCatFrame()

    private var clampedShiftPt: CGPoint = .zero
    private var lastTime: CFTimeInterval = 0
    private var currentHz: Float = 60
    private var sleepEnteredAt: CFTimeInterval = 0

    private var observers: [NSObjectProtocol] = []
    private var wsObservers: [NSObjectProtocol] = []
    private var distObservers: [NSObjectProtocol] = []

    private var isDisplayAsleep = false
    private var isSessionLocked = false
    private var pausedForFullscreen = false
    private var lastFullscreenDetected = false
    private(set) var running = false

    private var isSystemSuspended: Bool { isDisplayAsleep || isSessionLocked }

    /// 供回归测试检查各中心观察者数量与状态机
    var observerCountsForTest: (defaultCenter: Int, workspace: Int, distributed: Int) {
        (observers.count, wsObservers.count, distObservers.count)
    }
    var stateFlagsForTest: (running: Bool, displayAsleep: Bool, sessionLocked: Bool, pausedFullscreen: Bool, lastFullscreen: Bool) {
        (running, isDisplayAsleep, isSessionLocked, pausedForFullscreen, lastFullscreenDetected)
    }

    init(
        preferences: Preferences = .shared,
        soundEngine: SoundEngine = .shared,
        renderer: CatRenderer = .shared
    ) {
        self.preferences = preferences
        self.soundEngine = soundEngine
        self.renderer = renderer
        super.init()

        follower.onHit = { [weak self] side, _ in
            guard let self else { return }
            self.soundEngine.playPaw(side)
            _ = self.yarnPanel.physics.hitByPaw(side: side, from: self.follower.catPos, catHeading: self.follower.heading)
        }
        follower.onMeow = { [weak self] loud in
            guard let self else { return }
            self.soundEngine.playMeow(loud: loud, coat: self.preferences.coat)
        }
        follower.onStateChange = { [weak self] next, prev in
            guard let self else { return }
            if next == .sleep { self.sleepEnteredAt = CACurrentMediaTime() }
            self.lastSyncLoopState = nil
            self.soundEngine.onStateChange(next, prev: prev)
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

    /// 供回归测试验证全屏 × 锁屏/息屏状态机交错不假死
    func simulateSystemEventForTest(displayAsleep: Bool? = nil, sessionLocked: Bool? = nil, fullscreenDetected: Bool? = nil) {
        if let fs = fullscreenDetected {
            lastFullscreenDetected = fs
            refreshFullscreenPause()
        }
        if let ds = displayAsleep {
            handleDisplaySleep(ds)
        }
        if let sl = sessionLocked {
            handleSessionLock(sl)
        }
    }

    static func compensatedViewScale(windowWidth: CGFloat, effectiveScale: Float, clampedShiftPt: CGPoint) -> V4 {
        let eff = max(0.30, effectiveScale)
        let halfLogic = Float(windowWidth) / (2.0 * eff)
        let compX = Float(clampedShiftPt.x) / eff
        let compY = baseCenterOffsetY - Float(clampedShiftPt.y) / eff
        return V4(halfLogic, halfLogic, compX, compY)
    }

    static func clampedWindowOrigin(
        catPos: CGPoint,
        windowSize: CGSize,
        effectiveScale: Float,
        screenFrame: CGRect,
        screenScale: CGFloat,
        otherScreens: [(frame: CGRect, scale: CGFloat)]
    ) -> (origin: CGPoint, shiftPt: CGPoint) {
        let eff = CGFloat(max(0.30, effectiveScale))
        let bs = max(1.0, screenScale)
        let rawX = catPos.x - windowSize.width * 0.5
        let rawY = catPos.y - (windowSize.height * 0.5 + CGFloat(baseCenterOffsetY) * eff)
        var clampedX = rawX
        var clampedY = rawY

        for other in otherScreens where abs(other.scale - screenScale) > 0.1 {
            let o = other.frame
            let overlapY = min(screenFrame.maxY, o.maxY) > max(screenFrame.minY, o.minY)
            let overlapX = min(screenFrame.maxX, o.maxX) > max(screenFrame.minX, o.minX)
            if overlapY {
                if abs(o.minX - screenFrame.maxX) < 4.0 { clampedX = min(clampedX, screenFrame.maxX - windowSize.width) }
                if abs(o.maxX - screenFrame.minX) < 4.0 { clampedX = max(clampedX, screenFrame.minX) }
            }
            if overlapX {
                if abs(o.minY - screenFrame.maxY) < 4.0 { clampedY = min(clampedY, screenFrame.maxY - windowSize.height) }
                if abs(o.maxY - screenFrame.minY) < 4.0 { clampedY = max(clampedY, screenFrame.minY) }
            }
        }

        let alignedX = (clampedX * bs).rounded() / bs
        let alignedY = (clampedY * bs).rounded() / bs
        return (CGPoint(x: alignedX, y: alignedY), CGPoint(x: alignedX - rawX, y: alignedY - rawY))
    }

    private func targetWindowSize() -> CGSize {
        let s = CGFloat(preferences.scale / 1.16)
        let side = max(160.0, (Self.baseWindowSize * s).rounded(.up))
        return CGSize(width: side, height: side)
    }

    static func shouldRenderFrame(now: CFTimeInterval, lastRender: CFTimeInterval, targetHz: Float, immediate: Bool) -> Bool {
        if immediate || lastRender == 0 { return true }
        let minInterval = (1.0 / Double(max(1.0, targetHz))) * 0.92
        return (now - lastRender) >= minInterval
    }

    private func stopAllTimers() {
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkDisplayID = 0
        lowRateTimer?.cancel()
        lowRateTimer = nil
        lowRateHz = 0
    }

    private func releasePausedResources(orderOut: Bool) {
        screenManager.releasePausedResources(orderOut: orderOut)
        solvedFrame.shrinkToBaseline()
        renderer.setPurgeable(empty: true)
        lastAppliedPanelAlpha = -1
        lastSyncLoopState = nil
    }

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        lastRenderTimestamp = 0
        lastFullscreenDetected = false
        pausedForFullscreen = false

        let ptr = NSEvent.mouseLocation
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz)
        let scrInfo = screenManager.screenContaining(ptr)
        screenManager.setActiveScreen(scrInfo)

        follower.reset(at: ptr, scale: preferences.scale)
        inputMonitor.resetFullscreenState()
        inputMonitor.updateScreenFrames(screenManager.cachedScreens.map(\.frame))
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        inputMonitor.start()

        let cur = activePanel
        screenManager.hideInactivePanels()
        updateWindowOrigin(panel: cur, screen: scrInfo)
        renderer.setPurgeable(empty: false)
        renderCurrentFrame(into: cur, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
        let alpha = CGFloat(follower.typingAlpha)
        cur.alphaValue = alpha
        lastAppliedPanelAlpha = alpha
        lastSyncLoopState = nil
        registerObservers()
        if !isSystemSuspended && !pausedForFullscreen {
            rebuildDisplayLink(for: scrInfo)
            screenManager.scheduleInactiveRelease { [weak self] in
                guard let self else { return false }
                return self.running && !self.isSystemSuspended && !self.pausedForFullscreen
            }
        }
    }

    func stop(waitAudio: Bool = false) {
        guard running else {
            if waitAudio { soundEngine.stopAll(wait: true) }
            return
        }
        running = false
        stopAllTimers()
        screenManager.cancelInactiveRelease()
        inputMonitor.stop()
        pointerOverlay.restore()
        yarnPanel.dismiss()
        soundEngine.stopAll(wait: waitAudio)

        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        for o in wsObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        wsObservers.removeAll()
        for o in distObservers { DistributedNotificationCenter.default().removeObserver(o) }
        distObservers.removeAll()

        screenManager.setActiveScreen(nil)
        clampedShiftPt = .zero
        pausedForFullscreen = false
        lastFullscreenDetected = false
        isDisplayAsleep = false
        isSessionLocked = false
        releasePausedResources(orderOut: true)
    }

    func refreshFullscreenPause() {
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        if !preferences.pauseInFullscreen {
            lastFullscreenDetected = false
        }
        let shouldPause = running && !isSystemSuspended && preferences.pauseInFullscreen && lastFullscreenDetected
        guard shouldPause != pausedForFullscreen else { return }
        pausedForFullscreen = shouldPause
        if shouldPause {
            stopAllTimers()
            screenManager.cancelInactiveRelease()
            releasePausedResources(orderOut: true)
            pointerOverlay.restore()
            yarnPanel.dismiss()
            soundEngine.stopAll(wait: false)
        } else if running && !isSystemSuspended {
            resumeRenderingPipeline()
        }
    }

    private func resumeRenderingPipeline() {
        lastTime = 0
        lastRenderTimestamp = 0
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz)
        let scrInfo = screenManager.screenContaining(NSEvent.mouseLocation)
        let cur = scrInfo.map { screenManager.activatePanel(for: $0, targetSize: sz) } ?? activePanel
        screenManager.hideInactivePanels()
        updateWindowOrigin(panel: cur, screen: scrInfo)
        renderer.setPurgeable(empty: false)
        renderCurrentFrame(into: cur, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
        let alpha = CGFloat(follower.typingAlpha)
        cur.alphaValue = alpha
        lastAppliedPanelAlpha = alpha
        rebuildDisplayLink(for: scrInfo)
        screenManager.scheduleInactiveRelease { [weak self] in
            guard let self else { return false }
            return self.running && !self.isSystemSuspended && !self.pausedForFullscreen
        }
    }

    func refreshScale() {
        let sz = targetWindowSize()
        screenManager.refreshScale(targetSize: sz)
        let cur = activePanel
        updateWindowOrigin(panel: cur, screen: screenManager.activeScreenInfo)
        if running && !isSystemSuspended && !pausedForFullscreen && follower.typingAlpha > 0.01 {
            renderCurrentFrame(into: cur, prefs: preferences)
            lastRenderTimestamp = CACurrentMediaTime()
        }
    }

    func refreshCoat() {
        lastSyncLoopCoat = nil
        guard running && !isSystemSuspended && !pausedForFullscreen && follower.typingAlpha > 0.01 else { return }
        renderCurrentFrame(into: activePanel, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
    }

    func refreshCursorHide() {
        if !preferences.hideNativeCursor {
            pointerOverlay.restore()
        }
    }

    func triggerDemo(_ clip: ClipId) {
        if !running { start() }
        follower.triggerDemo(clip)
    }

    func toggleYarn() {
        if !running { start() }
        let sc = screenManager.activeScreenInfo?.scale ?? 2.0
        yarnPanel.toggle(at: NSEvent.mouseLocation, scale: preferences.scale, screenScale: sc)
    }

    private func registerObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            let sz = self.targetWindowSize()
            self.screenManager.syncPanels(targetSize: sz)
            self.inputMonitor.updateScreenFrames(self.screenManager.cachedScreens.map(\.frame))
            guard !self.isSystemSuspended, !self.pausedForFullscreen else { return }
            let ptr = NSEvent.mouseLocation
            let scrInfo = self.screenManager.screenContaining(ptr)
            let cur = scrInfo.map { self.screenManager.activatePanel(for: $0, targetSize: sz) } ?? self.activePanel
            self.screenManager.hideInactivePanels()
            self.updateWindowOrigin(panel: cur, screen: scrInfo)
            self.renderer.setPurgeable(empty: false)
            self.renderCurrentFrame(into: cur, prefs: self.preferences)
            self.lastRenderTimestamp = CACurrentMediaTime()
            let alpha = CGFloat(self.follower.typingAlpha)
            cur.alphaValue = alpha
            self.lastAppliedPanelAlpha = alpha
            self.rebuildDisplayLink(for: scrInfo)
            self.screenManager.scheduleInactiveRelease { [weak self] in
                guard let self else { return false }
                return self.running && !self.isSystemSuspended && !self.pausedForFullscreen
            }
        })

        let ws = NSWorkspace.shared.notificationCenter
        wsObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleDisplaySleep(true)
        })
        wsObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.handleDisplaySleep(false)
        })

        let dnc = DistributedNotificationCenter.default()
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.handleSessionLock(true)
        })
        distObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.handleSessionLock(false)
        })
    }

    private func handleDisplaySleep(_ asleep: Bool) {
        let wasSuspended = isSystemSuspended
        isDisplayAsleep = asleep
        applySuspendTransition(wasSuspended: wasSuspended, nowSuspended: isSystemSuspended)
    }

    private func handleSessionLock(_ locked: Bool) {
        let wasSuspended = isSystemSuspended
        isSessionLocked = locked
        applySuspendTransition(wasSuspended: wasSuspended, nowSuspended: isSystemSuspended)
    }

    private func applySuspendTransition(wasSuspended: Bool, nowSuspended: Bool) {
        guard wasSuspended != nowSuspended else { return }
        if nowSuspended {
            stopAllTimers()
            screenManager.cancelInactiveRelease()
            inputMonitor.stop()
            pointerOverlay.restore()
            soundEngine.stopAll(wait: false)
            releasePausedResources(orderOut: true)
            // 同步清零全屏探测缓存，防止锁屏期间全屏应用退出而解锁后永久滞留暂停
            lastFullscreenDetected = false
            pausedForFullscreen = false
        } else if running {
            inputMonitor.resetFullscreenState()
            inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
            inputMonitor.start()
            lastFullscreenDetected = false
            pausedForFullscreen = false
            resumeRenderingPipeline()
        }
    }

    private func switchToLowRateTimer(hz: Float) {
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkDisplayID = 0

        if lowRateTimer != nil, abs(lowRateHz - hz) < 0.5 {
            return
        }
        lowRateTimer?.cancel()
        let clampedHz = max(1.0, hz)
        let t = DispatchSource.makeTimerSource(queue: .main)
        let intervalMs = Int((1000.0 / clampedHz).rounded())
        t.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs), leeway: .milliseconds(15))
        t.setEventHandler { [weak self] in
            self?.stepAndRender(now: CACurrentMediaTime())
        }
        t.resume()
        lowRateTimer = t
        lowRateHz = clampedHz
        currentHz = clampedHz
    }

    private func rebuildDisplayLink(for screenInfo: ScreenPanelManager.CachedScreen?) {
        lowRateTimer?.cancel()
        lowRateTimer = nil
        lowRateHz = 0
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()

        let dl = screenInfo?.screen?.displayLink(target: self, selector: #selector(onFrame(_:)))
            ?? activePanel.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maxHz = screenInfo?.maxHz ?? 60
        currentHz = min(120, max(50, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: currentHz, preferred: currentHz)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
        displayLinkDisplayID = screenInfo?.id ?? 0
    }

    private func scheduleDisplayLinkRebind(for screenInfo: ScreenPanelManager.CachedScreen) {
        if displayLink == nil || screenInfo.id == displayLinkDisplayID { return }
        displayLinkRebindWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running, !self.isSystemSuspended, !self.pausedForFullscreen, self.displayLink != nil else { return }
            guard let curInfo = self.screenManager.activeScreenInfo, curInfo.id != self.displayLinkDisplayID else { return }
            self.rebuildDisplayLink(for: curInfo)
        }
        displayLinkRebindWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func boostFrameRate() {
        let maxHz = screenManager.activeScreenInfo?.maxHz ?? 60
        let targetHz = min(120, max(50, maxHz))
        if displayLink == nil {
            rebuildDisplayLink(for: screenManager.activeScreenInfo)
            return
        }
        if let dl = displayLink, abs(targetHz - currentHz) > 0.5 {
            currentHz = targetHz
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: targetHz, preferred: targetHz)
        }
    }

    private func handleUrgentInput(isClick: Bool) {
        guard running && !isSystemSuspended && !pausedForFullscreen else { return }
        boostFrameRate()
        let now = CACurrentMediaTime()
        let maxHz = screenManager.activeScreenInfo?.maxHz ?? 60
        let minStep = max(0.004, 1.0 / Double(min(120, max(50, maxHz))))
        let elapsed = now - lastTime
        guard renderer.hasAvailableSlot else { return }
        if (isClick && elapsed >= 0.004) || elapsed >= max(minStep, 0.016) {
            stepAndRender(now: now)
        }
    }

    private func updateWindowOrigin(panel: CatPanel, screen: ScreenPanelManager.CachedScreen?) {
        let sz = panel.cachedSize
        guard let info = screen else {
            clampedShiftPt = .zero
            return
        }
        let others = screenManager.otherScreensByDisplay[info.id] ?? []
        let effScale = preferences.scale * follower.shrinkFactor
        let res = Self.clampedWindowOrigin(
            catPos: follower.catPos,
            windowSize: sz,
            effectiveScale: effScale,
            screenFrame: info.frame,
            screenScale: info.scale,
            otherScreens: others
        )
        clampedShiftPt = res.shiftPt
        panel.applyOriginIfNeeded(res.origin)
    }

    private func renderCurrentFrame(into panel: CatPanel, prefs: Preferences) {
        let effScale = prefs.scale * follower.shrinkFactor
        let viewScale = Self.compensatedViewScale(
            windowWidth: panel.cachedSize.width,
            effectiveScale: effScale,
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
        renderer.draw(solvedFrame, in: panel.metalView.metalLayer, canRender: { [weak panel] in
            panel?.isRenderable ?? false
        })
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        // 统一使用 CACurrentMediaTime()，避免与 handleUrgentInput 时钟源漂移
        stepAndRender(now: CACurrentMediaTime())
    }

    private func stepAndRender(now: CFTimeInterval) {
        autoreleasepool {
            let dt = lastTime == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, now - lastTime))
            lastTime = max(lastTime, now)

            let prefs = preferences
            let sample = inputMonitor.sample(dt: dt, trackTyping: prefs.hideTyping)

            var switchedScreen: ScreenPanelManager.CachedScreen?
            if let targetInfo = screenManager.screenContaining(sample.position) {
                if targetInfo.id != screenManager.activeDisplayID {
                    let oldPanel = activePanel
                    let sz = targetWindowSize()
                    let newPanel = screenManager.activatePanel(for: targetInfo, targetSize: sz)
                    switchedScreen = targetInfo
                    lastAppliedPanelAlpha = -1
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    oldPanel.setRenderable(false)
                    oldPanel.alphaValue = 0
                    newPanel.setRenderable(true)
                    CATransaction.commit()
                    if hypot(sample.position.x - follower.catPos.x, sample.position.y - follower.catPos.y) > 260.0 {
                        follower.jumpToScreenBoundary(pointer: sample.position, scale: prefs.scale)
                    }
                }
            }
            let curPanel = activePanel
            let screenScale = screenManager.activeScreenInfo?.scale ?? 2.0
            let prevFollowerState = follower.state
            let prevCatPos = follower.catPos
            let prevTypingAlpha = follower.typingAlpha

            follower.step(dt: dt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

            pointerOverlay.update(
                dt: dt,
                pointer: sample.position,
                screenScale: screenScale,
                hideRequested: prefs.hideNativeCursor && running && !isSystemSuspended && !pausedForFullscreen,
                typingHidden: follower.typingHidden
            )

            if yarnPanel.isPresent {
                yarnPanel.step(
                    dt: dt,
                    pointer: sample.position,
                    leftHeld: sample.leftHeld,
                    scale: prefs.scale,
                    screenScale: screenScale,
                    catPos: follower.catPos,
                    catWindowNumber: curPanel.windowNumber,
                    visibleScreenFrames: screenManager.cachedVisibleFrames
                )
            }

            // 单一物理时钟判定深睡 14s 呼吸边界，彻底消除双时钟竞态
            let sleepWithin14s = (follower.state == .sleep) && ((now - sleepEnteredAt) < 14.0)
            if lastSyncLoopState != follower.state || lastSyncLoopCoat != prefs.coat || lastSyncSleepWithin14s != sleepWithin14s {
                lastSyncLoopState = follower.state
                lastSyncLoopCoat = prefs.coat
                lastSyncSleepWithin14s = sleepWithin14s
                soundEngine.syncLoops(state: follower.state, coat: prefs.coat, allowSleepLoop: sleepWithin14s)
            }

            updateWindowOrigin(panel: curPanel, screen: screenManager.activeScreenInfo)

            let maxHz = screenManager.activeScreenInfo?.maxHz ?? 60
            let active = follower.activePaw != nil || yarnPanel.isMoving || follower.state == .walk || follower.state == .run || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll || follower.idleDuration < 1.2
            let targetHz: Float
            if follower.typingHidden {
                targetHz = 10.0
            } else if active {
                targetHz = min(120, max(50, maxHz))
            } else if follower.state == .sleep {
                let sleepAge = now - sleepEnteredAt
                targetHz = sleepAge > 30.0 ? 5.0 : 10.0
            } else {
                targetHz = 20.0
            }

            let movedMeaningfully = abs(follower.catPos.x - prevCatPos.x) > 0.05 || abs(follower.catPos.y - prevCatPos.y) > 0.05
            let needImmediateRender = (switchedScreen != nil)
                || sample.leftClicks > 0 || sample.rightClicks > 0 || sample.otherClicks > 0
                || abs(sample.scrollDelta) > 0.01
                || sample.volumeChanged != nil
                || follower.activePaw != nil
                || yarnPanel.isMoving
                || follower.state != prevFollowerState
                || movedMeaningfully
                || abs(follower.typingAlpha - prevTypingAlpha) > 0.002

            if switchedScreen != nil || needImmediateRender {
                curPanel.metalView.syncBackingScale(explicitScale: screenScale)
            }
            if follower.typingAlpha > 0.01 && Self.shouldRenderFrame(now: now, lastRender: lastRenderTimestamp, targetHz: targetHz, immediate: needImmediateRender) {
                curPanel.metalView.syncBackingScale(explicitScale: screenScale)
                renderCurrentFrame(into: curPanel, prefs: prefs)
                lastRenderTimestamp = now
            }
            let targetAlpha = CGFloat(follower.typingAlpha)
            if abs(targetAlpha - lastAppliedPanelAlpha) > 0.002 {
                lastAppliedPanelAlpha = targetAlpha
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                curPanel.alphaValue = targetAlpha
                CATransaction.commit()
            }

            if let target = switchedScreen {
                scheduleDisplayLinkRebind(for: target)
                screenManager.scheduleInactiveRelease { [weak self] in
                    guard let self else { return false }
                    return self.running && !self.isSystemSuspended && !self.pausedForFullscreen
                }
            }

            // 60Hz 外接屏/非 ProMotion 屏低频节能：targetHz <= 20.5 切到带 15ms leeway 的 DispatchSourceTimer
            if targetHz <= 20.5 {
                switchToLowRateTimer(hz: targetHz)
            } else {
                if displayLink == nil {
                    rebuildDisplayLink(for: screenManager.activeScreenInfo)
                } else if let dl = displayLink, abs(targetHz - currentHz) > 0.5 {
                    currentHz = targetHz
                    dl.preferredFrameRateRange = CAFrameRateRange(minimum: min(5, targetHz), maximum: targetHz, preferred: targetHz)
                }
            }
        }
    }
}
