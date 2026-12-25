import AppKit
import QuartzCore

/// 浮窗总调度器：
/// - 免权限事件即时唤醒（点击响应 < 2ms）
/// - 按显示器预热独立 CatPanel 槽位：切屏同帧隐藏旧屏、显露新屏并直接提交首帧（零 orderOut/IOSurface 重建阻塞、零双猫重影）
/// - CADisplayLink 绑定目标屏并在切屏后 60ms 异步防抖重绑，避免接缝微抖反复销毁重建
final class OverlayCoordinator: NSObject {
    static let baseWindowSize: CGFloat = 260.0
    static let baseViewHalfLogic: Float = 112.0
    static let baseCenterOffsetY: Float = -42.0

    private let preferences: Preferences
    private let soundEngine: SoundEngine
    private let renderer: CatRenderer

    private struct CachedScreen {
        let screen: NSScreen
        let id: CGDirectDisplayID
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
        let maxHz: Float
    }

    private var fallbackPanel: CatPanel?
    private var panelsByDisplay: [CGDirectDisplayID: CatPanel] = [:]
    private var cachedScreens: [CachedScreen] = []
    private var cachedVisibleFrames: [CGRect] = []
    private var otherScreensByDisplay: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
    private var activeDisplayID: CGDirectDisplayID = 0
    private var displayLinkDisplayID: CGDirectDisplayID = 0
    private var displayLinkRebindWork: DispatchWorkItem?
    private var inactivePanelReleaseWork: DispatchWorkItem?
    private var lastSyncLoopState: ClipId?
    private var lastSyncLoopCoat: CoatId?
    private var lastSyncSleepWithin14s = false
    private var lastAppliedPanelAlpha: CGFloat = -1
    private var lastRenderTimestamp: CFTimeInterval = 0

    var activePanel: CatPanel {
        if let p = panelsByDisplay[activeDisplayID] {
            return p
        }
        return getOrCreateFallbackPanel()
    }

    private func getOrCreateFallbackPanel() -> CatPanel {
        if let fb = fallbackPanel { return fb }
        let sz = targetWindowSize()
        let p = CatPanel(size: sz)
        fallbackPanel = p
        return p
    }

    let pointerOverlay = PointerOverlay()
    let yarnPanel = YarnPanel()
    let follower = Follower()

    private let inputMonitor = InputMonitor()
    private let solver = SkeletonSolver()
    private let solvedFrame = SolvedCatFrame()

    private var activeScreenInfo: CachedScreen?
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

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// 供自检验证 Shader 接缝偏移补偿数学公式（与 clampedWindowOrigin 精确互逆，50%~150% 全程零误差）
    static func compensatedViewScale(windowWidth: CGFloat, effectiveScale: Float, clampedShiftPt: CGPoint) -> V4 {
        let eff = max(0.30, effectiveScale)
        let halfLogic = Float(windowWidth) / (2.0 * eff)
        let compX = Float(clampedShiftPt.x) / eff
        let compY = baseCenterOffsetY - Float(clampedShiftPt.y) / eff
        return V4(halfLogic, halfLogic, compX, compY)
    }

    /// 计算窗口在本屏内的对齐原点（仅钳制异构 DPI 共享接缝边，外边缘自由滑动）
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

    /// 软件帧率节拍门控（防止普通 60Hz 显示器忽略 CADisplayLink 低帧率请求而在深睡期持续满帧重绘）
    static func shouldRenderFrame(now: CFTimeInterval, lastRender: CFTimeInterval, targetHz: Float, immediate: Bool) -> Bool {
        if immediate || lastRender == 0 { return true }
        let minInterval = (1.0 / Double(max(1.0, targetHz))) * 0.92
        return (now - lastRender) >= minInterval
    }

    private func applyPanelSize(_ panel: CatPanel, size: CGSize, explicitScale: CGFloat) {
        panel.applyContentSize(size)
        panel.metalView.syncBackingScale(explicitScale: explicitScale)
    }

    /// 延迟 10s 回收非活跃副屏面板 IOSurface 显存（高频切屏往返零重建卡顿，单屏稳态立省显存）
    private func scheduleInactivePanelMemoryRelease() {
        inactivePanelReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running, !self.screenLocked, !self.pausedForFullscreen else { return }
            for (id, p) in self.panelsByDisplay where id != self.activeDisplayID && p.alphaValue == 0 {
                p.metalView.releaseDrawableMemory()
            }
            if self.panelsByDisplay[self.activeDisplayID] != nil, let fb = self.fallbackPanel, fb.alphaValue == 0 {
                fb.metalView.releaseDrawableMemory()
            }
        }
        inactivePanelReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: work)
    }

    private static func buildCachedScreens() -> [CachedScreen] {
        NSScreen.screens.map { scr in
            CachedScreen(
                screen: scr,
                id: displayID(of: scr),
                frame: scr.frame,
                visibleFrame: scr.visibleFrame,
                scale: scr.backingScaleFactor,
                maxHz: Float(scr.maximumFramesPerSecond)
            )
        }
    }

    /// 刷新屏幕缓存并为每个在线显示器预热独立 CatPanel（非活跃面板 alpha=0 零 GPU 渲染）
    private func syncPanelsForScreens() {
        cachedScreens = Self.buildCachedScreens()
        cachedVisibleFrames = cachedScreens.map(\.visibleFrame)
        let sz = targetWindowSize()
        var aliveIDs = Set<CGDirectDisplayID>()
        var nextOthers: [CGDirectDisplayID: [(frame: CGRect, scale: CGFloat)]] = [:]
        for info in cachedScreens {
            nextOthers[info.id] = cachedScreens.filter { $0.id != info.id }.map { (frame: $0.frame, scale: $0.scale) }
        }
        otherScreensByDisplay = nextOthers

        for info in cachedScreens {
            let id = info.id
            aliveIDs.insert(id)
            if let existing = panelsByDisplay[id] {
                applyPanelSize(existing, size: sz, explicitScale: info.scale)
                if !existing.isVisible {
                    existing.alphaValue = 0
                    existing.orderFrontRegardless()
                }
            } else {
                let p = CatPanel(size: sz)
                applyPanelSize(p, size: sz, explicitScale: info.scale)
                p.applyOriginIfNeeded(CGPoint(x: info.frame.midX - sz.width * 0.5, y: info.frame.midY - sz.height * 0.5))
                p.alphaValue = 0
                p.orderFrontRegardless()
                panelsByDisplay[id] = p
            }
        }

        for id in Array(panelsByDisplay.keys) where !aliveIDs.contains(id) {
            panelsByDisplay[id]?.orderOut(nil)
            panelsByDisplay.removeValue(forKey: id)
        }
        lastAppliedPanelAlpha = -1
    }

    private func releasePausedResources() {
        for p in panelsByDisplay.values {
            p.alphaValue = 0
            p.metalView.releaseDrawableMemory()
        }
        if let fb = fallbackPanel {
            fb.alphaValue = 0
            fb.metalView.releaseDrawableMemory()
        }
        solvedFrame.shrinkToBaseline()
        lastAppliedPanelAlpha = -1
        lastSyncLoopState = nil
    }

    private func hideInactivePanels() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, p) in panelsByDisplay where id != activeDisplayID && p.alphaValue != 0 {
            p.alphaValue = 0
        }
        if panelsByDisplay[activeDisplayID] != nil, let fb = fallbackPanel, fb.alphaValue != 0 {
            fb.alphaValue = 0
        }
        CATransaction.commit()
    }

    private func screenContaining(_ point: CGPoint) -> CachedScreen? {
        if cachedScreens.isEmpty {
            cachedScreens = Self.buildCachedScreens()
            cachedVisibleFrames = cachedScreens.map(\.visibleFrame)
        }
        if let hit = cachedScreens.first(where: { $0.frame.contains(point) }) { return hit }
        if let active = activeScreenInfo { return active }
        if let main = NSScreen.main {
            let mainID = Self.displayID(of: main)
            if let hit = cachedScreens.first(where: { $0.id == mainID }) { return hit }
        }
        return cachedScreens.first
    }

    func start() {
        guard !running else { return }
        running = true
        lastTime = 0
        lastRenderTimestamp = 0
        let ptr = NSEvent.mouseLocation
        syncPanelsForScreens()
        activeScreenInfo = screenContaining(ptr)
        activeDisplayID = activeScreenInfo?.id ?? 0

        follower.reset(at: ptr, scale: preferences.scale)
        inputMonitor.updateScreenFrames(cachedScreens.map(\.frame))
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        inputMonitor.start()

        let cur = activePanel
        hideInactivePanels()
        updateWindowOrigin(panel: cur, screen: activeScreenInfo)
        renderCurrentFrame(into: cur, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
        let alpha = CGFloat(follower.typingAlpha)
        cur.alphaValue = alpha
        lastAppliedPanelAlpha = alpha
        lastSyncLoopState = nil
        registerObservers()
        if !screenLocked && !pausedForFullscreen {
            rebuildDisplayLink(for: activeScreenInfo)
            scheduleInactivePanelMemoryRelease()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        inactivePanelReleaseWork?.cancel()
        inactivePanelReleaseWork = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkDisplayID = 0
        inputMonitor.stop()
        pointerOverlay.restore()
        yarnPanel.dismiss()
        soundEngine.stopAll()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        for o in distObservers { DistributedNotificationCenter.default.removeObserver(o) }
        distObservers.removeAll()
        activeScreenInfo = nil
        activeDisplayID = 0
        clampedShiftPt = .zero
        pausedForFullscreen = false
        releasePausedResources()
        for p in panelsByDisplay.values {
            p.orderOut(nil)
        }
        fallbackPanel?.orderOut(nil)
    }

    func refreshFullscreenPause() {
        inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
        let shouldPause = running && !screenLocked && preferences.pauseInFullscreen && lastFullscreenDetected
        guard shouldPause != pausedForFullscreen else { return }
        pausedForFullscreen = shouldPause
        if shouldPause {
            displayLinkRebindWork?.cancel()
            displayLinkRebindWork = nil
            inactivePanelReleaseWork?.cancel()
            inactivePanelReleaseWork = nil
            displayLink?.invalidate()
            displayLink = nil
            displayLinkDisplayID = 0
            releasePausedResources()
            for p in panelsByDisplay.values {
                p.orderOut(nil)
            }
            fallbackPanel?.orderOut(nil)
            pointerOverlay.restore()
            yarnPanel.dismiss()
            soundEngine.stopAll()
        } else if running && !screenLocked {
            lastTime = 0
            lastRenderTimestamp = 0
            syncPanelsForScreens()
            activeScreenInfo = screenContaining(NSEvent.mouseLocation)
            activeDisplayID = activeScreenInfo?.id ?? 0
            let cur = activePanel
            hideInactivePanels()
            updateWindowOrigin(panel: cur, screen: activeScreenInfo)
            renderCurrentFrame(into: cur, prefs: preferences)
            lastRenderTimestamp = CACurrentMediaTime()
            let alpha = CGFloat(follower.typingAlpha)
            cur.alphaValue = alpha
            lastAppliedPanelAlpha = alpha
            rebuildDisplayLink(for: activeScreenInfo)
            scheduleInactivePanelMemoryRelease()
        }
    }

    func refreshScale() {
        let sz = targetWindowSize()
        for info in cachedScreens {
            if let p = panelsByDisplay[info.id] {
                applyPanelSize(p, size: sz, explicitScale: info.scale)
            }
        }
        if let fb = fallbackPanel {
            applyPanelSize(fb, size: sz, explicitScale: activeScreenInfo?.scale ?? 2.0)
        }
        let cur = activePanel
        updateWindowOrigin(panel: cur, screen: activeScreenInfo)
        if running && !screenLocked && !pausedForFullscreen && follower.typingAlpha > 0.01 {
            renderCurrentFrame(into: cur, prefs: preferences)
            lastRenderTimestamp = CACurrentMediaTime()
        }
    }

    func refreshCoat() {
        lastSyncLoopCoat = nil
        guard running && !screenLocked && !pausedForFullscreen && follower.typingAlpha > 0.01 else { return }
        renderCurrentFrame(into: activePanel, prefs: preferences)
        lastRenderTimestamp = CACurrentMediaTime()
    }

    func triggerDemo(_ clip: ClipId) {
        if !running { start() }
        follower.triggerDemo(clip)
    }

    func toggleYarn() {
        if !running { start() }
        yarnPanel.toggle(at: NSEvent.mouseLocation, scale: preferences.scale)
    }

    private func registerObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.syncPanelsForScreens()
            self.inputMonitor.updateScreenFrames(self.cachedScreens.map(\.frame))
            guard !self.screenLocked, !self.pausedForFullscreen else { return }
            let ptr = NSEvent.mouseLocation
            self.activeScreenInfo = self.screenContaining(ptr)
            self.activeDisplayID = self.activeScreenInfo?.id ?? 0
            let cur = self.activePanel
            self.hideInactivePanels()
            self.updateWindowOrigin(panel: cur, screen: self.activeScreenInfo)
            self.renderCurrentFrame(into: cur, prefs: self.preferences)
            self.lastRenderTimestamp = CACurrentMediaTime()
            let alpha = CGFloat(self.follower.typingAlpha)
            cur.alphaValue = alpha
            self.lastAppliedPanelAlpha = alpha
            self.rebuildDisplayLink(for: self.activeScreenInfo)
            self.scheduleInactivePanelMemoryRelease()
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
            displayLinkRebindWork?.cancel()
            displayLinkRebindWork = nil
            inactivePanelReleaseWork?.cancel()
            inactivePanelReleaseWork = nil
            displayLink?.invalidate()
            displayLink = nil
            displayLinkDisplayID = 0
            inputMonitor.stop()
            pointerOverlay.restore()
            soundEngine.stopAll()
            releasePausedResources()
        } else if running {
            lastTime = 0
            lastRenderTimestamp = 0
            inputMonitor.setFullscreenCheckEnabled(preferences.pauseInFullscreen)
            inputMonitor.start()
            if !pausedForFullscreen {
                syncPanelsForScreens()
                activeScreenInfo = screenContaining(NSEvent.mouseLocation)
                activeDisplayID = activeScreenInfo?.id ?? 0
                hideInactivePanels()
                rebuildDisplayLink(for: activeScreenInfo)
                scheduleInactivePanelMemoryRelease()
            }
        }
    }

    private func rebuildDisplayLink(for screenInfo: CachedScreen?) {
        displayLinkRebindWork?.cancel()
        displayLinkRebindWork = nil
        displayLink?.invalidate()
        let dl = screenInfo?.screen.displayLink(target: self, selector: #selector(onFrame(_:)))
            ?? activePanel.displayLink(target: self, selector: #selector(onFrame(_:)))
        let maxHz = screenInfo?.maxHz ?? 60
        currentHz = min(120, max(50, maxHz))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: currentHz, preferred: currentHz)
        dl.add(to: .main, forMode: .common)
        displayLink = dl
        displayLinkDisplayID = screenInfo?.id ?? 0
    }

    /// 切屏首帧提交后延迟 60ms 异步重绑 CADisplayLink，防止在接缝处微抖反复销毁重建
    private func scheduleDisplayLinkRebind(for screenInfo: CachedScreen) {
        if screenInfo.id == displayLinkDisplayID { return }
        displayLinkRebindWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running, !self.screenLocked, !self.pausedForFullscreen else { return }
            guard let curInfo = self.activeScreenInfo, curInfo.id != self.displayLinkDisplayID else { return }
            self.rebuildDisplayLink(for: curInfo)
        }
        displayLinkRebindWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    private func boostFrameRate() {
        guard let dl = displayLink else { return }
        let maxHz = activeScreenInfo?.maxHz ?? 60
        let targetHz = min(120, max(50, maxHz))
        if abs(targetHz - currentHz) > 0.5 {
            currentHz = targetHz
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 5, maximum: targetHz, preferred: targetHz)
        }
    }

    private func handleUrgentInput(isClick: Bool) {
        guard running && !screenLocked && !pausedForFullscreen else { return }
        boostFrameRate()
        let now = CACurrentMediaTime()
        let elapsed = now - lastTime
        // 点击插帧加 4ms 合并节流，防止游戏/连点器高频点击风暴拉高主线程 CPU
        if (isClick && elapsed >= 0.004) || elapsed > 0.020 {
            stepAndRender(now: now)
        }
    }

    private func updateWindowOrigin(panel: CatPanel, screen: CachedScreen?) {
        let sz = panel.cachedSize
        guard let info = screen else {
            clampedShiftPt = .zero
            return
        }
        let others = otherScreensByDisplay[info.id] ?? []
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
        renderer.draw(solvedFrame, in: panel.metalView.metalLayer)
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        stepAndRender(now: link.timestamp)
    }

    private func stepAndRender(now: CFTimeInterval) {
        autoreleasepool {
            let dt = lastTime == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, now - lastTime))
            lastTime = max(lastTime, now)

            let prefs = preferences
            let sample = inputMonitor.sample(dt: dt, trackTyping: prefs.hideTyping)

            var switchedScreen: CachedScreen?
            if let targetInfo = screenContaining(sample.position) {
                if targetInfo.id != activeDisplayID {
                    let oldPanel = activePanel
                    activeScreenInfo = targetInfo
                    activeDisplayID = targetInfo.id
                    switchedScreen = targetInfo
                    lastAppliedPanelAlpha = -1
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    oldPanel.alphaValue = 0
                    CATransaction.commit()
                    // 仅在光标距离过远（如瞬移/热插拔）时强制牵引；正常划过接缝保持猫坐标与速度 100% 连续
                    if hypot(sample.position.x - follower.catPos.x, sample.position.y - follower.catPos.y) > 260.0 {
                        follower.jumpToScreenBoundary(pointer: sample.position, scale: prefs.scale)
                    }
                }
            }
            let curPanel = activePanel
            let screenScale = activeScreenInfo?.scale ?? 2.0
            let prevFollowerState = follower.state
            let prevCatPos = follower.catPos
            let prevTypingAlpha = follower.typingAlpha

            follower.step(dt: dt, sample: sample, scale: prefs.scale, hideTyping: prefs.hideTyping)

            pointerOverlay.update(
                dt: dt,
                pointer: sample.position,
                screenScale: screenScale,
                hideRequested: prefs.hideNativeCursor && running && !screenLocked && !pausedForFullscreen,
                typingHidden: follower.typingHidden
            )

            if yarnPanel.isPresent {
                yarnPanel.step(
                    dt: dt,
                    pointer: sample.position,
                    leftHeld: sample.leftHeld,
                    scale: prefs.scale,
                    catPos: follower.catPos,
                    catWindowNumber: curPanel.windowNumber,
                    visibleScreenFrames: cachedVisibleFrames
                )
            }

            // 仅在状态、外观或睡眠 14s 呼吸边界变化时通知音频队列（120Hz → 0Hz 无效派发）
            let sleepWithin14s = (follower.state == .sleep) && ((CACurrentMediaTime() - sleepEnteredAt) < 14.0)
            if lastSyncLoopState != follower.state || lastSyncLoopCoat != prefs.coat || lastSyncSleepWithin14s != sleepWithin14s {
                lastSyncLoopState = follower.state
                lastSyncLoopCoat = prefs.coat
                lastSyncSleepWithin14s = sleepWithin14s
                soundEngine.syncLoops(state: follower.state, coat: prefs.coat)
            }

            updateWindowOrigin(panel: curPanel, screen: activeScreenInfo)

            let maxHz = activeScreenInfo?.maxHz ?? 60
            let active = follower.activePaw != nil || yarnPanel.isMoving || follower.state == .walk || follower.state == .run || follower.state == .spinFall || follower.state == .purr360 || follower.state == .roll || follower.idleDuration < 1.2
            let targetHz: Float
            if active {
                targetHz = min(120, max(50, maxHz))
            } else if follower.state == .sleep {
                // 5Hz 与 10Hz 精确整除 50 / 60 / 100 / 120Hz 全部显示器刷新率
                let sleepAge = CACurrentMediaTime() - sleepEnteredAt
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
                scheduleInactivePanelMemoryRelease()
            }

            if let dl = displayLink, abs(targetHz - currentHz) > 0.5 {
                currentHz = targetHz
                dl.preferredFrameRateRange = CAFrameRateRange(minimum: min(5, targetHz), maximum: targetHz, preferred: targetHz)
            }
        }
    }
}
