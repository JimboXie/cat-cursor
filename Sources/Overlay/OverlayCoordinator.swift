import AppKit
import QuartzCore

/// 浮窗总调度器：
/// - `WeakDisplayLinkProxy` 打破强引用环，补 `deinit`
/// - `CatPanel` ±14pt 窗口滞回死区配合 GPU `compensatedViewScale`，砍掉 70%~95% `setFrameOrigin` IPC
/// - 活跃态关闭全局 `.mouseMoved` 监听、仅低频态开启；`CADisplayLink -> lowRateTimer` 增 0.3s 滞回防乒乓震荡
/// - 打字全透明稳态降为 2Hz（leeway 100ms）并跳过物理/姿态采样；解耦物理 `dt` 与动画 `animDt`
final class OverlayCoordinator {
    static let baseWindowSize: CGFloat = 260.0
    static let baseCenterOffsetY: Float = -42.0
    static let windowMoveDeadzone: CGFloat = 14.0

    private let preferences: OverlayPreferencesProviding
    private let soundEngine: SoundEngine
    private let renderer: CatRenderer
    let screenManager = ScreenPanelManager(defaultSize: CGSize(width: baseWindowSize, height: baseWindowSize))

    private var displayLink: CADisplayLink?
    private var displayLinkDisplayID: CGDirectDisplayID = 0
    private var displayLinkRebindWork: DispatchWorkItem?
    private var lowRateTimer: DispatchSourceTimer?
    private var lowRateHz: Float = 0
    private var lowRateCandidateSince: CFTimeInterval = 0
    private var didShrinkInDeepSleep = false

    private var lastSyncLoopState: ClipId?
    private var lastSyncLoopCoat: CoatId?
    private var lastSyncSleepWithin14s = false
    private var lastAppliedPanelAlpha: CGFloat = -1
    private var lastRenderTimestamp: CFTimeInterval = 0
    private var currentPanelOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastOriginPanelNum = 0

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

    var observerCountsForTest: (defaultCenter: Int, workspace: Int, distributed: Int) {
        (observers.count, wsObservers.count, distObservers.count)
    }
    var stateFlagsForTest: (running: Bool, displayAsleep: Bool, sessionLocked: Bool, pausedFullscreen: Bool, lastFullscreen: Bool) {
        (running, isDisplayAsleep, isSessionLocked, pausedForFullscreen, lastFullscreenDetected)
    }

    private var resolvedPanelAlpha: CGFloat {
        (follower.typingHidden && follower.typingAlpha <= 0.01) ? 0.0 : CGFloat(follower.typingAlpha)
    }

    init(
        preferences: OverlayPreferencesProviding,
        soundEngine: SoundEngine = .shared,
        renderer: CatRenderer = .shared
    ) {
        self.preferences = preferences
        self.soundEngine = soundEngine
        self.renderer = renderer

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
            self.didShrinkInDeepSleep = false
            self.soundEngine.onStateChange(next, prev: prev)
        }
        inputMonitor.onUrgentInput = { [weak self] kind in
            self?.handleUrgentInput(kind)
        }
        inputMonitor.onFullscreenChange = { [weak self] detected in
            guard let self else { return }
            self.lastFullscreenDetected = detected
            self.refreshFullscreenPause()
        }
        inputMonitor.onAppActivated = { [weak self] in
            self?.pointerOverlay.forceCursorHideCheck()
        }
    }

    deinit {
        stop(waitAudio: false)
    }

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
        lowRateCandidateSince = 0
    }

    private func releasePausedResources(clearScreenCache: Bool = false) {
        screenManager.releasePausedResources(destroyPanels: true, clearScreenCache: clearScreenCache)
        solvedFrame.shrinkToBaseline()
        renderer.setPurgeable(empty: true)
        currentPanelOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastOriginPanelNum = 0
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
        didShrinkInDeepSleep = false

        let ptr = NSEvent.mouseLocation
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz, isPaused: false)
        let scrInfo = screenManager.screenContaining(ptr)
        let cur = scrInfo.map { screenManager.activatePanel(for: $0, targetSize: sz) } ?? activePanel
        screenManager.hideInactivePanels()

        follower.reset(at: ptr, scale: preferences.scale)
        inputMonitor.resetFullscreenState()
        inputMonitor.updateScreenFrames(screenManager.cachedScreens.map(\.frame))
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        inputMonitor.start()

        updateWindowOrigin(panel: cur, screen: scrInfo, forceTight: true)
        renderer.setPurgeable(empty: false)
        renderCurrentFrame(into: cur, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
        let alpha = resolvedPanelAlpha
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

        clampedShiftPt = .zero
        pausedForFullscreen = false
        lastFullscreenDetected = false
        isDisplayAsleep = false
        isSessionLocked = false
        releasePausedResources(clearScreenCache: true)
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
            inputMonitor.setEventMonitorsSuspended(true)
            releasePausedResources(clearScreenCache: false)
            pointerOverlay.restore()
            yarnPanel.dismiss()
            soundEngine.stopAll(wait: false)
        } else if running && !isSystemSuspended {
            inputMonitor.setEventMonitorsSuspended(false)
            resumeRenderingPipeline()
        }
    }

    private func resumeRenderingPipeline() {
        lastTime = 0
        lastRenderTimestamp = 0
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz, isPaused: false)
        let scrInfo = screenManager.screenContaining(NSEvent.mouseLocation)
        let cur = scrInfo.map { screenManager.activatePanel(for: $0, targetSize: sz) } ?? activePanel
        screenManager.hideInactivePanels()
        updateWindowOrigin(panel: cur, screen: scrInfo, forceTight: true)
        renderer.setPurgeable(empty: false)
        renderCurrentFrame(into: cur, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
        let alpha = resolvedPanelAlpha
        cur.alphaValue = alpha
        lastAppliedPanelAlpha = alpha
        rebuildDisplayLink(for: scrInfo)
        screenManager.scheduleInactiveRelease { [weak self] in
            guard let self else { return false }
            return self.running && !self.isSystemSuspended && !self.pausedForFullscreen
        }
    }

    func refreshScale() {
        guard running, !isSystemSuspended, !pausedForFullscreen else { return }
        let sz = targetWindowSize()
        screenManager.refreshScale(targetSize: sz)
        let cur = activePanel
        updateWindowOrigin(panel: cur, screen: screenManager.activeScreenInfo, forceTight: true)
        if follower.typingAlpha > 0.01 {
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

    func refreshHideTyping() {
        guard !preferences.hideTyping,
              running, !isSystemSuspended, !pausedForFullscreen,
              follower.typingHidden else { return }
        stepAndRender(now: CACurrentMediaTime(), fromLowRateTimer: false)
    }

    /// 重新开启音效后强制下一帧重同步进行中的循环音（sleep 前 14s / purr360 / roll）
    func resetLoopSync() {
        lastSyncLoopState = nil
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
            SystemPointer.refreshMainDisplayID()
            let paused = self.isSystemSuspended || self.pausedForFullscreen
            let sz = self.targetWindowSize()
            self.screenManager.syncPanels(targetSize: sz, isPaused: paused)
            self.inputMonitor.updateScreenFrames(self.screenManager.cachedScreens.map(\.frame))
            guard !paused else { return }
            let ptr = NSEvent.mouseLocation
            let scrInfo = self.screenManager.screenContaining(ptr)
            let cur = scrInfo.map { self.screenManager.activatePanel(for: $0, targetSize: sz) } ?? self.activePanel
            self.screenManager.hideInactivePanels()
            self.updateWindowOrigin(panel: cur, screen: scrInfo, forceTight: true)
            self.renderer.setPurgeable(empty: false)
            self.renderCurrentFrame(into: cur, prefs: self.preferences)
            self.lastRenderTimestamp = CACurrentMediaTime()
            let alpha = self.resolvedPanelAlpha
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
            releasePausedResources(clearScreenCache: false)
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
        lowRateCandidateSince = 0
        inputMonitor.setMoveWakeMonitorEnabled(true)

        if lowRateTimer != nil, abs(lowRateHz - hz) < 0.5 {
            return
        }
        lowRateTimer?.cancel()
        let clampedHz = max(1.0, hz)
        let intervalMs = Int((1000.0 / clampedHz).rounded())
        let leewayMs = clampedHz <= 2.5 ? 100 : min(50, max(10, intervalMs / 4))
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs), leeway: .milliseconds(leewayMs))
        t.setEventHandler { [weak self] in
            self?.stepAndRender(now: CACurrentMediaTime(), fromLowRateTimer: true)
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
        lowRateCandidateSince = 0
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()

        inputMonitor.setMoveWakeMonitorEnabled(false)
        let proxy = WeakDisplayLinkProxy { [weak self] _ in
            self?.stepAndRender(now: CACurrentMediaTime(), fromLowRateTimer: false)
        }
        let dl = screenInfo?.screen?.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
            ?? activePanel.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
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

    static func shouldFilterUrgentByAnchor(kind: InputMonitor.UrgentInputKind) -> Bool {
        kind == .move
    }

    /// 活跃 DisplayLink 态下非点击输入不再抢跑双推帧；低频态下仅移动受锚点距离过滤，点击/滚轮直通唤醒
    private func handleUrgentInput(_ kind: InputMonitor.UrgentInputKind) {
        guard running && !isSystemSuspended && !pausedForFullscreen else { return }
        if kind != .click && displayLink != nil { return }
        if Self.shouldFilterUrgentByAnchor(kind: kind) {
            if follower.typingHidden {
                let ptr = NSEvent.mouseLocation
                if follower.distanceFromTypingAnchor(ptr) <= 2.0 {
                    return
                }
            } else if follower.isDeepIdleOrSleeping {
                let ptr = NSEvent.mouseLocation
                if follower.distanceFromRestAnchor(ptr) < Follower.wakePx {
                    return
                }
            }
        }
        let now = CACurrentMediaTime()
        let elapsed = now - lastTime
        guard renderer.hasAvailableSlot else { return }
        if (kind == .click && elapsed >= 0.004) || (displayLink == nil && elapsed >= 0.012) {
            stepAndRender(now: now, fromLowRateTimer: false)
        }
    }

    /// 结合 ±14pt 窗口滞回死区与接缝钳制紧贴规则（shiftPt > 0.5 强制紧贴防推出窗口边界）
    static func resolveWindowOriginWithDeadzone(
        catPos: CGPoint,
        windowSize: CGSize,
        effectiveScale: Float,
        screenFrame: CGRect,
        screenScale: CGFloat,
        otherScreens: [(frame: CGRect, scale: CGFloat)],
        currentOrigin: CGPoint,
        forceTight: Bool
    ) -> (origin: CGPoint, shiftPt: CGPoint, moved: Bool) {
        let ideal = clampedWindowOrigin(
            catPos: catPos,
            windowSize: windowSize,
            effectiveScale: effectiveScale,
            screenFrame: screenFrame,
            screenScale: screenScale,
            otherScreens: otherScreens
        )
        let eff = CGFloat(max(0.30, effectiveScale))
        let rawX = catPos.x - windowSize.width * 0.5
        let rawY = catPos.y - (windowSize.height * 0.5 + CGFloat(baseCenterOffsetY) * eff)

        let needTight = forceTight
            || currentOrigin.x.isNaN
            || abs(ideal.shiftPt.x) > 0.5
            || abs(ideal.shiftPt.y) > 0.5

        let dx = abs(ideal.origin.x - currentOrigin.x)
        let dy = abs(ideal.origin.y - currentOrigin.y)
        if needTight || dx > windowMoveDeadzone || dy > windowMoveDeadzone {
            return (ideal.origin, ideal.shiftPt, true)
        } else {
            return (currentOrigin, CGPoint(x: currentOrigin.x - rawX, y: currentOrigin.y - rawY), false)
        }
    }

    private func updateWindowOrigin(panel: CatPanel, screen: ScreenPanelManager.CachedScreen?, forceTight: Bool) {
        let sz = panel.cachedSize
        guard let info = screen else {
            clampedShiftPt = .zero
            return
        }
        let others = screenManager.otherScreensByDisplay[info.id] ?? []
        let effScale = preferences.scale * follower.shrinkFactor
        let tightForFX = forceTight
            || lastOriginPanelNum != panel.windowNumber
            || !follower.hitRings.isEmpty
            || follower.currentPose.fx.meow > 0.01
        let resolved = Self.resolveWindowOriginWithDeadzone(
            catPos: follower.catPos,
            windowSize: sz,
            effectiveScale: effScale,
            screenFrame: info.frame,
            screenScale: info.scale,
            otherScreens: others,
            currentOrigin: currentPanelOrigin,
            forceTight: tightForFX
        )
        clampedShiftPt = resolved.shiftPt
        if resolved.moved {
            currentPanelOrigin = resolved.origin
            lastOriginPanelNum = panel.windowNumber
            panel.applyOriginIfNeeded(resolved.origin)
        }
    }

    private func renderCurrentFrame(into panel: CatPanel, prefs: OverlayPreferencesProviding) {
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
        renderer.draw(solvedFrame, in: panel.metalView.metalLayer, renderGate: panel.renderGate)
    }

    private func stepAndRender(now: CFTimeInterval, fromLowRateTimer: Bool, overrideSample: MouseSample? = nil) {
        autoreleasepool {
            let rawDt = lastTime == 0 ? (1.0 / 60.0) : max(0.001, now - lastTime)
            let dt = min(0.05, rawDt)
            let animDt = min(0.25, rawDt)
            lastTime = max(lastTime, now)

            let prefs = preferences
            let shouldPollTyping = prefs.hideTyping && !follower.typingHidden && follower.idleDuration > 0.2
            let sample = overrideSample ?? inputMonitor.sample(dt: dt, shouldPollTyping: shouldPollTyping)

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

            // 打字全透明稳态快捷路径：精确归零主浮窗 alphaValue（触发 WindowServer 剔除）并停止音频循环
            let alreadyFullyHidden = prefs.hideTyping && follower.typingHidden && follower.typingAlpha <= 0.01 && !yarnPanel.isMoving && switchedScreen == nil
            if alreadyFullyHidden && sample.leftClicks == 0 && sample.rightClicks == 0 && sample.otherClicks == 0 && abs(sample.scrollDelta) < 0.5 && sample.volumeChanged == nil {
                let wakeMove = follower.distanceFromTypingAnchor(sample.position) > 2.0
                if !wakeMove {
                    if lastAppliedPanelAlpha != 0 {
                        lastAppliedPanelAlpha = 0
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        curPanel.alphaValue = 0
                        CATransaction.commit()
                    }
                    if lastSyncLoopState != .idle || lastSyncSleepWithin14s {
                        lastSyncLoopState = .idle
                        lastSyncSleepWithin14s = false
                        soundEngine.syncLoops(state: .idle, coat: prefs.coat, allowSleepLoop: false)
                    }
                    pointerOverlay.update(
                        dt: animDt,
                        pointer: sample.position,
                        screenScale: screenScale,
                        hideRequested: prefs.hideNativeCursor && running && !isSystemSuspended && !pausedForFullscreen,
                        typingHidden: true
                    )
                    if lowRateTimer == nil || abs(lowRateHz - 2.0) > 0.2 {
                        switchToLowRateTimer(hz: 2.0)
                    }
                    return
                }
            }

            let prevFollowerState = follower.state
            let prevCatPos = follower.catPos
            let prevTypingAlpha = follower.typingAlpha

            follower.step(dt: dt, animDt: animDt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

            pointerOverlay.update(
                dt: animDt,
                pointer: sample.position,
                screenScale: screenScale,
                hideRequested: prefs.hideNativeCursor && running && !isSystemSuspended && !pausedForFullscreen,
                typingHidden: follower.typingHidden,
                pointerSpeedPtPerSec: follower.pointerSpeedPtPerSec
            )

            if yarnPanel.isPresent {
                let yarnScreenScale = screenManager.screenContaining(yarnPanel.physics.center)?.scale ?? screenScale
                yarnPanel.step(
                    dt: dt,
                    pointer: sample.position,
                    leftHeld: sample.leftHeld,
                    scale: prefs.scale,
                    screenScale: yarnScreenScale,
                    catPos: follower.catPos,
                    catWindowNumber: curPanel.windowNumber,
                    screenBounds: screenManager.cachedScreenBounds
                )
            }

            let desiredLoopState: ClipId = follower.typingHidden ? .idle : follower.state
            let sleepWithin14s = (desiredLoopState == .sleep) && ((now - sleepEnteredAt) < 14.0)
            if lastSyncLoopState != desiredLoopState || lastSyncLoopCoat != prefs.coat || lastSyncSleepWithin14s != sleepWithin14s {
                lastSyncLoopState = desiredLoopState
                lastSyncLoopCoat = prefs.coat
                lastSyncSleepWithin14s = sleepWithin14s
                soundEngine.syncLoops(state: desiredLoopState, coat: prefs.coat, allowSleepLoop: sleepWithin14s)
            }

            updateWindowOrigin(panel: curPanel, screen: screenManager.activeScreenInfo, forceTight: switchedScreen != nil)

            let maxHz = screenManager.activeScreenInfo?.maxHz ?? 60
            let isResting = (follower.state == .sleep || follower.state == .lieDown)
            let active = follower.activePaw != nil
                || yarnPanel.isMoving
                || follower.state == .walk || follower.state == .run
                || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll
                || (!isResting && follower.idleDuration < 1.2)
            let targetHz: Float
            // 打字淡出与复显淡入均保持 60Hz 丝滑过渡，全透明稳态降至 2Hz
            let typingFading = (follower.typingHidden && follower.typingAlpha > 0.01) || (!follower.typingHidden && follower.typingAlpha < 0.99)
            if typingFading {
                targetHz = min(60, maxHz)
            } else if follower.typingHidden {
                targetHz = 2.0
            } else if active {
                targetHz = min(120, max(50, maxHz))
            } else if follower.state == .sleep {
                let sleepAge = now - sleepEnteredAt
                targetHz = sleepAge > 30.0 ? 5.0 : 10.0
                if sleepAge > 30.0 && !didShrinkInDeepSleep {
                    didShrinkInDeepSleep = true
                    solvedFrame.shrinkToBaseline()
                }
            } else {
                targetHz = 20.0
            }

            let movedMeaningfully = abs(follower.catPos.x - prevCatPos.x) > 0.05 || abs(follower.catPos.y - prevCatPos.y) > 0.05
            let needImmediateRender = fromLowRateTimer
                || (switchedScreen != nil)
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
            let targetAlpha = resolvedPanelAlpha
            if (targetAlpha == 0 && lastAppliedPanelAlpha != 0) || abs(targetAlpha - lastAppliedPanelAlpha) > 0.002 {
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

            if targetHz <= 20.5 {
                if displayLink != nil {
                    // 0.3s 降档滞回窗口，消除低频边界乒乓拆建
                    if lowRateCandidateSince == 0 {
                        lowRateCandidateSince = now
                    } else if now - lowRateCandidateSince >= 0.3 {
                        switchToLowRateTimer(hz: targetHz)
                    }
                } else {
                    switchToLowRateTimer(hz: targetHz)
                }
            } else {
                lowRateCandidateSince = 0
                if displayLink == nil {
                    rebuildDisplayLink(for: screenManager.activeScreenInfo)
                } else if let dl = displayLink, abs(targetHz - currentHz) > 0.5 {
                    currentHz = targetHz
                    dl.preferredFrameRateRange = CAFrameRateRange(minimum: min(5, targetHz), maximum: targetHz, preferred: targetHz)
                }
            }
        }
    }

    /// 供回归测试驱动真实打字隐身快捷路径，传入静止样本消除物理鼠标干扰
    func runTypingHiddenShortcutCheckForTest(now: CFTimeInterval, pointer: CGPoint) -> (panelAlpha: CGFloat, loopState: ClipId?) {
        let cur = activePanel
        cur.alphaValue = 0.011
        lastAppliedPanelAlpha = 0.011
        lastSyncLoopState = .sleep
        lastSyncSleepWithin14s = true
        sleepEnteredAt = now - 2.0
        stepAndRender(now: now, fromLowRateTimer: true, overrideSample: MouseSample(position: pointer))
        return (cur.alphaValue, lastSyncLoopState)
    }
}
