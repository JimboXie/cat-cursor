import AppKit
import QuartzCore

/// 浮窗总调度器：
/// - `WeakDisplayLinkProxy` 打破强引用环，补 `deinit`
/// - 单屏零内容固定宿主窗 + 紧致子层与 Metal 同帧事务原子呈递，日常移动 0 次 `setFrameOrigin` IPC
/// - 活跃态关闭全局 `.mouseMoved` 监听、仅低频态开启；`CADisplayLink -> lowRateTimer` 增 0.3s 滞回防乒乓震荡
/// - 打字全透明稳态降为 2Hz（leeway 100ms）并跳过物理/姿态采样；解耦物理 `dt` 与动画 `animDt`
final class OverlayCoordinator {
    static let baseWindowSize: CGFloat = 260.0
    static let baseCenterOffsetY: Float = -42.0

    private let preferences: OverlayPreferencesProviding
    private let soundEngine: SoundEngine
    private let renderer: CatRenderer
    let screenManager = ScreenPanelManager(defaultSize: CGSize(width: baseWindowSize, height: baseWindowSize))

    private var displayLink: CADisplayLink?
    private var displayLinkDisplayID: CGDirectDisplayID = 0
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    private var displayLinkRebindWork: DispatchWorkItem?
    private var lowRateTimer: DispatchSourceTimer?
    private var lowRateHz: Float = 0
    private var lowRateCandidateSince: CFTimeInterval = 0
    private var downshiftCandidateSince: CFTimeInterval = 0
    private var didShrinkInDeepSleep = false

    private var lastSyncLoopState: ClipId?
    private var lastSyncLoopCoat: CoatId?
    private var lastSyncSleepWithin14s = false
    private var lastAppliedPanelAlpha: CGFloat = -1
    private var lastRenderTimestamp: CFTimeInterval = 0
    private var forceNextRender = false
    private var currentPanelOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastOriginPanelNum = 0

    var activePanel: CatPanel { screenManager.activePanel(targetSize: targetWindowSize()) }
    var isYarnPresent: Bool { yarnPanel.isPresent }

    let pointerOverlay = PointerOverlay()
    let yarnPanel = YarnPanel()
    let follower = Follower()
    private let elementFXSim = ElementFXSim()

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

    static func resolveHideNativeCursor(
        hideNativeCursorPref: Bool,
        remoteInputActive: Bool,
        running: Bool,
        systemSuspended: Bool,
        pausedForFullscreen: Bool
    ) -> Bool {
        hideNativeCursorPref && !remoteInputActive && running && !systemSuspended && !pausedForFullscreen
    }

    private func shouldHideNativeCursor(remoteInputActive: Bool) -> Bool {
        Self.resolveHideNativeCursor(
            hideNativeCursorPref: preferences.hideNativeCursor,
            remoteInputActive: remoteInputActive,
            running: running,
            systemSuspended: isSystemSuspended,
            pausedForFullscreen: pausedForFullscreen
        )
    }

    private var resolvedPanelAlpha: CGFloat {
        CGFloat(follower.typingAlpha)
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
            if !self.yarnPanel.physics.isPointerInteracting {
                _ = self.yarnPanel.physics.hitByPaw(side: side, from: self.follower.visualCenter, catHeading: self.follower.heading)
            }
            let fx = self.preferences.elementFX
            if fx != .none && !self.follower.typingDimmed {
                let xOff: Float = side == .left ? -14 : (side == .right ? 14 : 0)
                self.elementFXSim.emitPawBurst(side: side, localPos: V2(xOff, 4), theme: fx)
            }
        }
        follower.onMeow = { [weak self] loud in
            guard let self else { return }
            self.soundEngine.playMeow(loud: loud, coat: self.preferences.coat)
            let fx = self.preferences.elementFX
            if fx != .none && !self.follower.typingDimmed {
                self.elementFXSim.emitMeowBurst(loud: loud, theme: fx)
            }
        }
        follower.onStateChange = { [weak self] next, prev in
            guard let self else { return }
            if next == .sleep { self.sleepEnteredAt = CACurrentMediaTime() }
            self.lastSyncLoopState = nil
            self.didShrinkInDeepSleep = false
            self.soundEngine.onStateChange(next, prev: prev)
            if next == .spinFall && self.preferences.elementFX != .none && !self.follower.typingDimmed {
                self.elementFXSim.emitFallBurst(theme: self.preferences.elementFX)
            }
        }
        follower.onPlayBeat = { [weak self] accent in
            self?.soundEngine.playIdleToyBeat(accent: accent)
        }
        yarnPanel.onShortTap = { [weak self] pos in
            guard let self else { return }
            self.follower.triggerPawTap(.left, at: pos)
            _ = self.yarnPanel.physics.hitByPaw(side: .left, from: self.follower.visualCenter, catHeading: self.follower.heading)
        }
        inputMonitor.shouldSuppressLeftClick = { [weak self] in
            self?.yarnPanel.hitTestsScreenPoint(NSEvent.mouseLocation) == true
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
        let s = CGFloat(preferences.scale / 1.16 * max(1.0, preferences.coat.spec.roomScale))
        let side = max(160.0, (Self.baseWindowSize * s).rounded(.up))
        return CGSize(width: side, height: side)
    }

    static func shouldRenderFrame(now: CFTimeInterval, lastRender: CFTimeInterval, targetHz: Float, immediate: Bool) -> Bool {
        if immediate || lastRender == 0 { return true }
        let minInterval = (1.0 / Double(max(1.0, targetHz))) * 0.92
        return (now - lastRender) >= minInterval
    }

    static func resolveDisplayLinkDt(currentTimestamp: CFTimeInterval, previousTimestamp: CFTimeInterval, nominalHz: Float) -> CFTimeInterval? {
        guard previousTimestamp > 0 && currentTimestamp > previousTimestamp else { return nil }
        let delta = currentTimestamp - previousTimestamp
        let nominal = 1.0 / Double(max(60.0, nominalHz))
        return (delta >= 0.003 && delta <= 0.1) ? delta : nominal
    }

    static func resolveFirstDisplayLinkDt(now: CFTimeInterval, lastTime: CFTimeInterval, nominalHz: Float) -> CFTimeInterval {
        let nominal = 1.0 / Double(max(60.0, nominalHz))
        guard lastTime > 0 && now > lastTime else { return nominal }
        return min(0.05, max(nominal * 0.5, now - lastTime))
    }

    /// 帧率档位决策（静止伸懒腰与玩耍/残留粒子统一封顶 60Hz，运动/拍爪才拉满 120Hz）
    static func resolveTargetHz(
        active: Bool,
        typingFading: Bool,
        playingToy: Bool,
        stretching: Bool,
        hasFX: Bool,
        state: ClipId,
        sleepAge: Double,
        maxHz: Float
    ) -> Float {
        if typingFading {
            return min(60, maxHz)
        } else if active {
            return min(120, max(50, maxHz))
        } else if playingToy || stretching || hasFX {
            return min(60, maxHz)
        } else if state == .sleep {
            return sleepAge > 30.0 ? 5.0 : 10.0
        } else {
            return 20.0
        }
    }

    private func stopAllTimers() {
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkDisplayID = 0
        lastDisplayLinkTimestamp = 0
        lowRateTimer?.cancel()
        lowRateTimer = nil
        lowRateHz = 0
        lowRateCandidateSince = 0
        downshiftCandidateSince = 0
    }

    private func releasePausedResources(clearScreenCache: Bool = false) {
        screenManager.releasePausedResources(destroyPanels: true, clearScreenCache: clearScreenCache)
        solvedFrame.shrinkToBaseline()
        renderer.setPurgeable(empty: true)
        currentPanelOrigin = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastOriginPanelNum = 0
        lastAppliedPanelAlpha = -1
        lastSyncLoopState = nil
        forceNextRender = false
    }

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        lastDisplayLinkTimestamp = 0
        downshiftCandidateSince = 0
        lastRenderTimestamp = 0
        forceNextRender = false
        lastFullscreenDetected = false
        pausedForFullscreen = false
        didShrinkInDeepSleep = false

        let ptr = NSEvent.mouseLocation
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz, isPaused: false)
        let scrInfo = screenManager.screenContaining(ptr)
        let cur = scrInfo.map { screenManager.activatePanel(for: $0, targetSize: sz) } ?? activePanel
        screenManager.hideInactivePanels()

        follower.animal = preferences.coat.speciesId
        follower.reset(at: ptr, scale: preferences.scale)
        inputMonitor.resetFullscreenState()
        inputMonitor.updateScreenFrames(screenManager.cachedScreens.map(\.frame))
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        inputMonitor.start()

        renderer.setPurgeable(empty: false)
        presentInitialFrame(panel: cur, screen: scrInfo)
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
        elementFXSim.clear()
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
            elementFXSim.clear()
            soundEngine.stopAll(wait: false)
        } else if running && !isSystemSuspended {
            inputMonitor.setEventMonitorsSuspended(false)
            resumeRenderingPipeline()
        }
    }

    private func resumeRenderingPipeline() {
        lastTime = 0
        lastDisplayLinkTimestamp = 0
        downshiftCandidateSince = 0
        lastRenderTimestamp = 0
        let sz = targetWindowSize()
        screenManager.syncPanels(targetSize: sz, isPaused: false)
        let scrInfo = screenManager.screenContaining(NSEvent.mouseLocation)
        let cur = scrInfo.map { screenManager.activatePanel(for: $0, targetSize: sz) } ?? activePanel
        screenManager.hideInactivePanels()
        renderer.setPurgeable(empty: false)
        presentInitialFrame(panel: cur, screen: scrInfo)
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
        let placement = computeWindowPlacement(panel: cur, screen: screenManager.activeScreenInfo, forceTight: true)
        if follower.typingAlpha > 0.01 {
            let presented = renderCurrentFrame(into: cur, prefs: preferences, allowCongestionSkip: false) {
                self.applyPlacement(placement, to: cur)
            }
            if presented {
                lastRenderTimestamp = CACurrentMediaTime()
                forceNextRender = false
            } else {
                forceNextRender = true
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyPlacement(placement, to: cur)
            CATransaction.commit()
        }
    }

    func refreshCoat() {
        let prefs = preferences
        lastSyncLoopCoat = nil
        follower.setAnimal(prefs.coat.speciesId)
        guard running && !isSystemSuspended && !pausedForFullscreen else { return }
        let cur = activePanel
        let sz = targetWindowSize()
        if abs(cur.cachedSize.width - sz.width) > 0.5 || abs(cur.cachedSize.height - sz.height) > 0.5 {
            screenManager.refreshScale(targetSize: sz)
        }
        let sleepWithin14s = (follower.state == .sleep) && ((CACurrentMediaTime() - sleepEnteredAt) < 14.0)
        soundEngine.syncLoops(state: follower.state, coat: prefs.coat, allowSleepLoop: sleepWithin14s)
        lastSyncLoopState = follower.state
        lastSyncLoopCoat = prefs.coat
        lastSyncSleepWithin14s = sleepWithin14s
        guard follower.typingAlpha > 0.01 else { return }
        let placement = computeWindowPlacement(panel: cur, screen: screenManager.activeScreenInfo, forceTight: true)
        if renderCurrentFrame(into: cur, prefs: prefs, allowCongestionSkip: false, applyLayout: { self.applyPlacement(placement, to: cur) }) {
            lastRenderTimestamp = CACurrentMediaTime()
            forceNextRender = false
        } else {
            forceNextRender = true
        }
    }

    func refreshCursorHide() {
        if !preferences.hideNativeCursor {
            pointerOverlay.restore()
        }
    }

    func refreshHideTyping() {
        guard running, !isSystemSuspended, !pausedForFullscreen else { return }
        if preferences.typingAvoidance == .off && follower.typingDimmed {
            stepAndRender(now: CACurrentMediaTime(), fromLowRateTimer: false)
        }
    }

    /// 切换动作元素特效主题时清除旧粒子，非关闭态发射一记环状预览爆发并立即刷新画面
    func refreshElementFX() {
        elementFXSim.clear()
        guard running && !isSystemSuspended && !pausedForFullscreen else { return }
        let fx = preferences.elementFX
        if fx != .none && !follower.typingDimmed {
            elementFXSim.emitThemePreviewBurst(theme: fx)
        }
        forceNextRender = true
        if displayLink == nil && renderer.hasAvailableSlot {
            stepAndRender(now: CACurrentMediaTime(), fromLowRateTimer: false)
        }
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
            self.renderer.setPurgeable(empty: false)
            self.pointerOverlay.update(
                dt: 0,
                pointer: ptr,
                screenFrame: scrInfo?.frame,
                screenScale: scrInfo?.scale ?? 2.0,
                hideRequested: self.shouldHideNativeCursor(remoteInputActive: self.inputMonitor.isRemoteInputActive),
                typingDimmed: self.follower.typingDimmed,
                deferLayerCommit: true
            )
            self.presentInitialFrame(panel: cur, screen: scrInfo)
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
            elementFXSim.clear()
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
        lastDisplayLinkTimestamp = 0
        lowRateCandidateSince = 0
        downshiftCandidateSince = 0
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
        downshiftCandidateSince = 0
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()

        inputMonitor.setMoveWakeMonitorEnabled(false)
        lastDisplayLinkTimestamp = 0
        let proxy = WeakDisplayLinkProxy { [weak self] link in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let ts = link.timestamp
            let prev = self.lastDisplayLinkTimestamp
            self.lastDisplayLinkTimestamp = ts
            let hardwareDt = Self.resolveDisplayLinkDt(currentTimestamp: ts, previousTimestamp: prev, nominalHz: self.currentHz)
                ?? Self.resolveFirstDisplayLinkDt(now: now, lastTime: self.lastTime, nominalHz: self.currentHz)
            self.stepAndRender(now: now, fromLowRateTimer: false, hardwareDt: hardwareDt)
        }
        let dl = screenInfo?.screen?.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
            ?? activePanel.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.onTick(_:)))
        let maxHz = screenInfo?.maxHz ?? 60
        currentHz = min(120, max(50, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, currentHz), maximum: currentHz, preferred: currentHz)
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

    static func shouldSyncPointerDuringRestingMicroMove(
        isResting: Bool,
        typingDimmed: Bool,
        hideNativeCursor: Bool,
        distFromRestAnchor: Float,
        wakeThreshold: Float
    ) -> (filterCatWake: Bool, syncPointer: Bool) {
        guard isResting && !typingDimmed && distFromRestAnchor < wakeThreshold else {
            return (false, false)
        }
        return (true, hideNativeCursor)
    }

    /// 活跃 DisplayLink 态下非点击输入不再抢跑双推帧；低频态下仅移动受锚点距离过滤，点击/滚轮直通唤醒；
    /// 静止微移被拦截期间仍轻量同步圆点/语义光标子层位置，保持 125Hz 精细跟手而不唤醒猫咪渲染
    private func handleUrgentInput(_ kind: InputMonitor.UrgentInputKind) {
        guard running && !isSystemSuspended && !pausedForFullscreen else { return }
        if kind != .click && displayLink != nil { return }
        if Self.shouldFilterUrgentByAnchor(kind: kind) {
            if follower.typingDimmed {
                let ptr = NSEvent.mouseLocation
                if follower.distanceFromTypingAnchor(ptr) <= 2.0 {
                    return
                }
            } else if follower.isDeepIdleOrSleeping {
                let ptr = NSEvent.mouseLocation
                let decision = Self.shouldSyncPointerDuringRestingMicroMove(
                    isResting: true,
                    typingDimmed: false,
                    hideNativeCursor: preferences.hideNativeCursor,
                    distFromRestAnchor: follower.distanceFromRestAnchor(ptr),
                    wakeThreshold: follower.wakeThresholdForCurrentState
                )
                if decision.filterCatWake {
                    if decision.syncPointer {
                        let scrInfo = screenManager.screenContaining(ptr)
                        pointerOverlay.update(
                            dt: 0,
                            pointer: ptr,
                            screenFrame: scrInfo?.frame,
                            screenScale: scrInfo?.scale ?? 2.0,
                            hideRequested: shouldHideNativeCursor(remoteInputActive: inputMonitor.isRemoteInputActive),
                            typingDimmed: false,
                            deferLayerCommit: false
                        )
                    }
                    return
                }
            }
        }
        let now = CACurrentMediaTime()
        let elapsed = now - lastTime
        guard renderer.hasAvailableSlot else {
            if displayLink == nil {
                rebuildDisplayLink(for: screenManager.activeScreenInfo)
            }
            return
        }
        if (kind == .click && elapsed >= 0.004) || (displayLink == nil && elapsed >= 0.012) {
            stepAndRender(now: now, fromLowRateTimer: false)
        } else if displayLink == nil {
            // 低频态起步距上次定时器不足 12ms 时也立即抢先拉起硬件高刷，消灭 50ms 起步僵滞
            rebuildDisplayLink(for: screenManager.activeScreenInfo)
        }
    }

    /// 窗口紧贴随动（零滞回死区，根除与后台异步 Metal present 的跨帧相位撕裂；静止期因坐标不变自动 0 次 IPC）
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
        let moved = forceTight || currentOrigin.x.isNaN || ideal.origin != currentOrigin
        return (ideal.origin, ideal.shiftPt, moved)
    }

    private func computeWindowPlacement(panel: CatPanel, screen: ScreenPanelManager.CachedScreen?, forceTight: Bool) -> (origin: CGPoint, shiftPt: CGPoint, moved: Bool) {
        let sz = panel.cachedSize
        guard let info = screen else {
            clampedShiftPt = .zero
            return (currentPanelOrigin, .zero, false)
        }
        let others = screenManager.otherScreensByDisplay[info.id] ?? []
        let effScale = preferences.scale
        let resolved = Self.resolveWindowOriginWithDeadzone(
            catPos: follower.catPos,
            windowSize: sz,
            effectiveScale: effScale,
            screenFrame: info.frame,
            screenScale: info.scale,
            otherScreens: others,
            currentOrigin: currentPanelOrigin,
            forceTight: forceTight || lastOriginPanelNum != panel.windowNumber
        )
        clampedShiftPt = resolved.shiftPt
        return resolved
    }

    private func applyPlacement(_ placement: (origin: CGPoint, shiftPt: CGPoint, moved: Bool), to panel: CatPanel) {
        if placement.moved {
            currentPanelOrigin = placement.origin
            lastOriginPanelNum = panel.windowNumber
            panel.applyOriginIfNeeded(placement.origin)
        } else {
            panel.syncPendingBoundsInTransaction()
        }
    }

    private func presentInitialFrame(panel: CatPanel, screen: ScreenPanelManager.CachedScreen?) {
        let placement = computeWindowPlacement(panel: panel, screen: screen, forceTight: true)
        let alpha = resolvedPanelAlpha
        let presented = renderCurrentFrame(into: panel, prefs: preferences, allowCongestionSkip: false) {
            self.applyPlacement(placement, to: panel)
            panel.alphaValue = alpha
            self.lastAppliedPanelAlpha = alpha
            self.pointerOverlay.commitPendingLayerLayout()
        }
        if presented {
            lastRenderTimestamp = CACurrentMediaTime()
            forceNextRender = false
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyPlacement(placement, to: panel)
            panel.alphaValue = alpha
            lastAppliedPanelAlpha = alpha
            pointerOverlay.commitPendingLayerLayout()
            CATransaction.commit()
        }
        pointerOverlay.commitPendingLayerLayoutIfNeeded()
    }

    @discardableResult
    private func renderCurrentFrame(
        into panel: CatPanel,
        prefs: OverlayPreferencesProviding,
        allowCongestionSkip: Bool = true,
        applyLayout: () -> Void
    ) -> Bool {
        let effScale = prefs.scale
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
            playState: follower.playRenderState,
            elementFXTheme: prefs.elementFX,
            elementParticles: elementFXSim.activeParticles,
            out: solvedFrame
        )
        return renderer.drawInTransaction(
            solvedFrame,
            in: panel.metalView.metalLayer,
            allowCongestionSkip: allowCongestionSkip,
            applyLayout: applyLayout
        )
    }

    /// 判定当前帧是否需要轻量轮询键盘敲击计数（半隐身进入后即停止轮询以零后台开销）
    static func shouldPollTyping(
        mode: TypingAvoidanceMode,
        state: ClipId,
        typingDimmed: Bool,
        idleDuration: Double
    ) -> Bool {
        switch mode {
        case .off:
            return false
        case .halfHide:
            return !typingDimmed && (idleDuration > 0.2 || state == .sleep || state == .lieDown || state == .sit)
        }
    }

    private func stepAndRender(now: CFTimeInterval, fromLowRateTimer: Bool, overrideSample: MouseSample? = nil, hardwareDt: CFTimeInterval? = nil) {
        autoreleasepool {
            let rawDt = hardwareDt ?? (lastTime == 0 ? (1.0 / 60.0) : max(0.001, now - lastTime))
            let dt = min(0.05, rawDt)
            let animDt = min(0.25, rawDt)
            lastTime = max(lastTime, now)

            let prefs = preferences
            let mode = prefs.typingAvoidance
            let shouldPollTyping = Self.shouldPollTyping(
                mode: mode,
                state: follower.state,
                typingDimmed: follower.typingDimmed,
                idleDuration: follower.idleDuration
            )
            let sample = overrideSample ?? inputMonitor.sample(shouldPollTyping: shouldPollTyping)

            var switchedScreen: ScreenPanelManager.CachedScreen?
            var previousPanelToHide: CatPanel?
            if let targetInfo = screenManager.screenContaining(sample.position) {
                if targetInfo.id != screenManager.activeDisplayID {
                    let oldPanel = activePanel
                    let sz = targetWindowSize()
                    let newPanel = screenManager.activatePanel(for: targetInfo, targetSize: sz)
                    switchedScreen = targetInfo
                    lastAppliedPanelAlpha = -1
                    oldPanel.setRenderable(false)
                    newPanel.setRenderable(true)
                    if oldPanel !== newPanel {
                        previousPanelToHide = oldPanel
                    }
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

            let pushYarnFirst = yarnPanel.isPresent && yarnPanel.physics.grabbed && sample.leftHeld
            var grabbedYarnPos: CGPoint? = nil
            if pushYarnFirst {
                let yarnScreenScale = screenManager.screenContaining(yarnPanel.physics.center)?.scale ?? screenScale
                yarnPanel.step(
                    dt: dt,
                    pointer: sample.position,
                    leftHeld: sample.leftHeld,
                    scale: prefs.scale,
                    screenScale: yarnScreenScale,
                    catPos: follower.catPos,
                    catWindowNumber: curPanel.windowNumber,
                    screenBounds: screenManager.cachedScreenBounds,
                    deferDepthOrder: true,
                    deferPlacement: true
                )
                if yarnPanel.physics.grabbed {
                    grabbedYarnPos = yarnPanel.physics.center
                }
            }

            follower.step(
                dt: dt,
                animDt: animDt,
                sample: sample,
                scale: prefs.scale,
                typingAvoidance: mode,
                yarnBusy: yarnPanel.isMoving,
                grabbedYarnPos: grabbedYarnPos,
                idleActionDelay: prefs.idleActionDelay,
                idleSleepDelay: prefs.idleSleepDelay
            )
            let rawDeltaX = follower.catPos.x - prevCatPos.x
            let rawDeltaY = follower.catPos.y - prevCatPos.y
            let fxDelta = (switchedScreen != nil || hypot(rawDeltaX, rawDeltaY) > 200.0)
                ? CGPoint.zero
                : CGPoint(x: rawDeltaX, y: rawDeltaY)
            elementFXSim.step(
                dt: Float(dt),
                theme: prefs.elementFX,
                state: follower.state,
                speed: follower.currentSmoothSpeed,
                deltaScreenPt: fxDelta,
                effScale: prefs.scale,
                typingDimmed: follower.typingDimmed
            )

            pointerOverlay.update(
                dt: animDt,
                pointer: sample.position,
                screenFrame: screenManager.activeScreenInfo?.frame,
                screenScale: screenScale,
                hideRequested: shouldHideNativeCursor(remoteInputActive: sample.remoteInputActive),
                typingDimmed: follower.typingDimmed,
                pointerSpeedPtPerSec: follower.pointerSpeedPtPerSec,
                deferLayerCommit: true
            )

            if pushYarnFirst {
                yarnPanel.syncDepthOrder(catPos: follower.catPos, catWindowNumber: curPanel.windowNumber)
            } else if yarnPanel.isPresent {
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

            let desiredLoopState: ClipId = follower.state
            let sleepWithin14s = (desiredLoopState == .sleep) && ((now - sleepEnteredAt) < 14.0)
            if lastSyncLoopState != desiredLoopState || lastSyncLoopCoat != prefs.coat || lastSyncSleepWithin14s != sleepWithin14s {
                lastSyncLoopState = desiredLoopState
                lastSyncLoopCoat = prefs.coat
                lastSyncSleepWithin14s = sleepWithin14s
                soundEngine.syncLoops(state: desiredLoopState, coat: prefs.coat, allowSleepLoop: sleepWithin14s)
            }

            let placement = computeWindowPlacement(panel: curPanel, screen: screenManager.activeScreenInfo, forceTight: switchedScreen != nil || forceNextRender)

            let maxHz = screenManager.activeScreenInfo?.maxHz ?? 60
            let isResting = (follower.state == .sleep || follower.state == .lieDown)
            let playingToy = (follower.state == .play || follower.toyShow > 0.01)
            let stretching = (follower.state == .stretch)
            let hasFX = (prefs.elementFX != .none && elementFXSim.hasActiveParticles)
            let active = follower.activePaw != nil
                || follower.isMeowing
                || follower.state == .wake
                || follower.state == .drag
                || yarnPanel.isMoving
                || follower.state == .walk || follower.state == .run
                || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll
                || (!isResting && follower.idleDuration < 1.8)
            // 半隐身渐变过渡保持 60Hz 丝滑，停稳在 0.45 后正常降档节能；自主玩耍/伸懒腰/残留粒子封顶 60Hz
            let typingFading = abs(follower.typingAlpha - prevTypingAlpha) > 0.002
            let sleepAge = (follower.state == .sleep) ? (now - sleepEnteredAt) : 0
            let targetHz = Self.resolveTargetHz(
                active: active,
                typingFading: typingFading,
                playingToy: playingToy,
                stretching: stretching,
                hasFX: hasFX,
                state: follower.state,
                sleepAge: sleepAge,
                maxHz: maxHz
            )
            if follower.state == .sleep && sleepAge > 30.0 && !didShrinkInDeepSleep {
                didShrinkInDeepSleep = true
                solvedFrame.shrinkToBaseline()
            }

            let movedMeaningfully = abs(follower.catPos.x - prevCatPos.x) > 0.05 || abs(follower.catPos.y - prevCatPos.y) > 0.05
            let needImmediateRender = fromLowRateTimer
                || (switchedScreen != nil)
                || forceNextRender
                || sample.leftClicks > 0 || sample.rightClicks > 0 || sample.otherClicks > 0
                || abs(sample.scrollDelta) > 0.01
                || sample.volumeChanged != nil
                || follower.activePaw != nil
                || follower.isMeowing
                || playingToy
                || hasFX
                || yarnPanel.isMoving
                || follower.state != prevFollowerState
                || movedMeaningfully
                || abs(follower.typingAlpha - prevTypingAlpha) > 0.002

            var didPrepareDrawable = false
            if switchedScreen != nil {
                curPanel.metalView.prepareDrawableSize(curPanel.cachedSize, explicitScale: screenScale)
                didPrepareDrawable = true
            }
            let targetAlpha = resolvedPanelAlpha
            let needAlphaUpdate = (targetAlpha == 0 && lastAppliedPanelAlpha != 0) || abs(targetAlpha - lastAppliedPanelAlpha) > 0.002
            if follower.typingAlpha > 0.01 && Self.shouldRenderFrame(now: now, lastRender: lastRenderTimestamp, targetHz: targetHz, immediate: needImmediateRender) {
                if !didPrepareDrawable {
                    curPanel.metalView.prepareDrawableSize(curPanel.cachedSize, explicitScale: screenScale)
                }
                // 位置、alpha、切屏旧面板隐藏与 PointerOverlay 子层全部绑定同一 CATransaction 原子呈递
                // forceNextRender 在退避窗口结束后自动补刷，避免重 GPU 拥堵期死循环绕过退避
                let presented = renderCurrentFrame(
                    into: curPanel,
                    prefs: prefs,
                    allowCongestionSkip: switchedScreen == nil
                ) {
                    self.applyPlacement(placement, to: curPanel)
                    if needAlphaUpdate {
                        self.lastAppliedPanelAlpha = targetAlpha
                        curPanel.alphaValue = targetAlpha
                    }
                    if let old = previousPanelToHide, old !== curPanel {
                        old.alphaValue = 0
                    }
                    previousPanelToHide = nil
                    self.yarnPanel.commitPendingPlacement()
                    self.pointerOverlay.commitPendingLayerLayout()
                }
                if presented {
                    lastRenderTimestamp = now
                    forceNextRender = false
                } else if targetAlpha == 0 && lastAppliedPanelAlpha != 0 {
                    lastAppliedPanelAlpha = 0
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    curPanel.alphaValue = 0
                    CATransaction.commit()
                }
            } else if needAlphaUpdate {
                lastAppliedPanelAlpha = targetAlpha
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                curPanel.alphaValue = targetAlpha
                if let old = previousPanelToHide, old !== curPanel {
                    old.alphaValue = 0
                }
                previousPanelToHide = nil
                yarnPanel.commitPendingPlacement()
                pointerOverlay.commitPendingLayerLayout()
                CATransaction.commit()
            }
            if let old = previousPanelToHide, old !== curPanel {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                old.alphaValue = 0
                yarnPanel.commitPendingPlacement()
                pointerOverlay.commitPendingLayerLayout()
                CATransaction.commit()
                previousPanelToHide = nil
            }
            yarnPanel.commitPendingPlacementIfNeeded()
            pointerOverlay.commitPendingLayerLayoutIfNeeded()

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
                } else if let dl = displayLink {
                    if targetHz > currentHz + 0.5 {
                        downshiftCandidateSince = 0
                        currentHz = targetHz
                        let minRangeHz: Float = targetHz >= 50 ? min(60, targetHz) : min(5, targetHz)
                        dl.preferredFrameRateRange = CAFrameRateRange(minimum: minRangeHz, maximum: targetHz, preferred: targetHz)
                    } else if targetHz < currentHz - 0.5 {
                        // ProMotion 120Hz -> 60Hz 降频增加 0.4s 滞回窗口，消除频繁切档微抖
                        if downshiftCandidateSince == 0 {
                            downshiftCandidateSince = now
                        } else if now - downshiftCandidateSince >= 0.4 {
                            downshiftCandidateSince = 0
                            currentHz = targetHz
                            let minRangeHz: Float = targetHz >= 50 ? min(60, targetHz) : min(5, targetHz)
                            dl.preferredFrameRateRange = CAFrameRateRange(minimum: minRangeHz, maximum: targetHz, preferred: targetHz)
                        }
                    } else {
                        downshiftCandidateSince = 0
                    }
                }
            }
        }
    }

    /// 供回归测试校验半隐身态平滑透明度同步（原地保持 0.45 且不强改循环音）
    func runTypingDimCheckForTest(now: CFTimeInterval, pointer: CGPoint) -> (panelAlpha: CGFloat, dimmed: Bool) {
        let cur = activePanel
        stepAndRender(now: now, fromLowRateTimer: true, overrideSample: MouseSample(position: pointer))
        return (cur.alphaValue, follower.typingDimmed)
    }
}
