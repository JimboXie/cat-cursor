import AppKit
import CoreGraphics
import os

/// 单帧零权限输入快照
struct MouseSample {
    var position: CGPoint = .zero
    var leftHeld = false
    var rightHeld = false
    var otherHeld = false
    var leftClicks = 0
    var rightClicks = 0
    var otherClicks = 0
    var keyPresses = 0
    var scrollDelta: Float = 0
    var volumeChanged: Float? = nil
    var volumeIncreased = true
    var remoteInputActive = false
    var systemBusy = false
    var menuOpen = false
}

/// 零权限全局输入监控
/// - 常驻监听仅含低频点击与滚轮；`.mouseMoved/*Dragged` 仅在低频 `lowRateTimer` 态按需开启（消除活跃期 125~1000Hz CSW 风暴）
/// - 全屏暂停时支持 `setEventMonitorsSuspended(true)` 彻底摘除所有事件监听
final class InputMonitor {
    enum UrgentInputKind {
        case click
        case scroll
        case move
    }

    var onUrgentInput: ((UrgentInputKind) -> Void)?
    var onFullscreenChange: ((Bool) -> Void)?
    var onMenuOpenChange: ((Bool) -> Void)?
    var onAppActivated: (() -> Void)?

    static let menuProbeDelaysMs: [Int] = [15, 55, 130]

    static func shouldTriggerMenuBurst(
        eventType: NSEvent.EventType,
        controlPressed: Bool,
        menuCurrentlyOpen: Bool,
        nearMenubarTop: Bool
    ) -> Bool {
        switch eventType {
        case .rightMouseDown, .rightMouseUp:
            return true
        case .leftMouseDown:
            return controlPressed || menuCurrentlyOpen || nearMenubarTop
        case .leftMouseUp:
            return menuCurrentlyOpen
        default:
            return false
        }
    }

    struct EventDeduplicator {
        var lastEventNumber: Int = Int.min

        mutating func accept(eventNumber: Int) -> Bool {
            if eventNumber != 0 && eventNumber == lastEventNumber {
                return false
            }
            lastEventNumber = eventNumber
            return true
        }
    }

    static func resolveClickCount(hasGlobalMonitor: Bool, eventClicks: Int, counterDelta: Int) -> Int {
        hasGlobalMonitor ? eventClicks : counterDelta
    }

    static func shouldQueryWindowList(idleSeconds: Double, checkFullscreen: Bool, menuCurrentlyOpen: Bool, idleTick: Int) -> Bool {
        if menuCurrentlyOpen { return true }
        guard checkFullscreen else { return false }
        return idleSeconds > 2.5 ? (idleTick % 3 == 0) : true
    }

    static func shouldSuspendPollTimer(idleSeconds: Double, checkFullscreen: Bool, menuOpen: Bool, volumeWatching: Bool) -> Bool {
        !checkFullscreen && !menuOpen && volumeWatching
    }

    static func shouldIgnoreLocalEvent(windowLevelRaw: Int?) -> Bool {
        guard let level = windowLevelRaw else { return false }
        return level < OverlayWindowLevel.appBoundary
    }

    static func shouldTriggerRemoteMoveProbe(
        moveWakeEnabled: Bool,
        remoteActive: Bool,
        probeActive: Bool,
        posMoved: Bool,
        now: TimeInterval,
        lastCheckTime: TimeInterval,
        cooldownUntil: TimeInterval
    ) -> Bool {
        !moveWakeEnabled && !remoteActive && !probeActive && posMoved && (now - lastCheckTime) >= 0.30 && now >= cooldownUntil
    }

    var isRemoteInputActive: Bool { remoteDetector.active }

    private struct SharedState {
        var pollGeneration: UInt64 = 0
        var lastVolume: Float?
        var pendingVolume: Float?
        var pendingVolumeUp = true
        var menuOpen = false
        var menuCheckEnabled = true
        var fullscreenActive = false
        var fullscreenCheckEnabled = false
        var screenFramesCG: [CGRect] = []
        var screenFramesCocoa: [CGRect] = []
        var lastActivityUptime: CFTimeInterval = 0
        var pollTimer: DispatchSourceTimer?
        var pollTimerSuspended = false
    }

    private let shared = OSAllocatedUnfairLock(initialState: SharedState())
    private let pollQueue = DispatchQueue(label: "catcursor.slowpoll", qos: .utility)
    private let volumeWatcher = SystemVolumeWatcher()
    private var remoteDetector = RemoteInputDetector()
    private var workspaceDebounceWork: DispatchWorkItem?
    private var menuProbeWorks: [DispatchWorkItem] = []
    private var menuClosePollWork: DispatchWorkItem?
    private var menuProbeSerial: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    private var coreMonitors: [Any] = []
    private var moveWakeMonitors: [Any] = []
    private var monitorsSuspended = false
    private var moveWakeEnabled = false
    private var remoteProbeActive = false
    private var lastRemoteProbeCheckUptime: TimeInterval = 0
    private var remoteProbeCooldownUntil: TimeInterval = 0
    private var lastRemoteTakeoverCheckUptime: TimeInterval = 0

    private var prevMouseCounts: (l: UInt32, r: UInt32, o: UInt32) = (0, 0, 0)
    private var prevKeyCount: UInt32 = 0
    private var lastKeyPollTime: CFTimeInterval = 0
    private static let keyPollInterval: CFTimeInterval = 0.08
    private var lastSampledPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
    private var lastTrackTyping = false

    private var dedupL = EventDeduplicator()
    private var dedupR = EventDeduplicator()
    private var dedupO = EventDeduplicator()
    private var hasGlobalClickMonitor = false
    private var eventClickL = 0
    private var eventClickR = 0
    private var eventClickO = 0
    private var pendingScroll: Float = 0
    private var lastMoveWakeTime: CFTimeInterval = 0
    private var lastActivityWriteUptime: CFTimeInterval = 0
    private var idlePollTick = 0
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private var busyUntil: CFTimeInterval = 0
    private var started = false
    private let traceClicks = ProcessInfo.processInfo.environment["CATCURSOR_TRACE_CLICKS"] == "1"

    deinit {
        stop()
    }

    func updateScreenFrames(_ frames: [CGRect]) {
        let cgFrames = WindowStateProbe.toCGScreenFrames(frames)
        shared.withLock {
            $0.screenFramesCG = cgFrames
            $0.screenFramesCocoa = frames
        }
    }

    func setMenuCheckEnabled(_ enabled: Bool) {
        let changedToDisabled = shared.withLock { st -> Bool in
            st.menuCheckEnabled = enabled
            if !enabled {
                st.menuOpen = false
                return true
            }
            return false
        }
        if changedToDisabled {
            pollQueue.async { [weak self] in
                self?.cancelMenuProbeStateOnQueue()
            }
        }
    }

    private func cancelMenuProbeWorksOnQueue() {
        menuProbeSerial &+= 1
        for w in menuProbeWorks { w.cancel() }
        menuProbeWorks.removeAll(keepingCapacity: true)
    }

    private func cancelMenuProbeStateOnQueue() {
        cancelMenuProbeWorksOnQueue()
        menuClosePollWork?.cancel()
        menuClosePollWork = nil
    }

    private func scheduleMenuProbeBurst() {
        let (enabled, gen) = shared.withLock { ($0.menuCheckEnabled, $0.pollGeneration) }
        guard enabled, started, !monitorsSuspended else { return }
        pollQueue.async { [weak self] in
            self?.startMenuProbeBurstOnQueue(expectedGen: gen)
        }
    }

    private func startMenuProbeBurstOnQueue(expectedGen gen: UInt64) {
        let startState = shared.withLock { st -> Bool? in
            guard st.pollGeneration == gen, st.menuCheckEnabled else { return nil }
            return st.menuOpen
        }
        guard let startMenuOpen = startState else { return }

        cancelMenuProbeWorksOnQueue()
        let serial = menuProbeSerial
        for (idx, delayMs) in Self.menuProbeDelaysMs.enumerated() {
            let isLast = (idx == Self.menuProbeDelaysMs.count - 1)
            let work = DispatchWorkItem { [weak self] in
                autoreleasepool {
                    guard let self, self.menuProbeSerial == serial else { return }
                    defer {
                        if isLast && self.menuProbeSerial == serial {
                            self.menuProbeWorks.removeAll(keepingCapacity: true)
                        }
                    }
                    let stillValid = self.shared.withLock { $0.pollGeneration == gen && $0.menuCheckEnabled }
                    guard stillValid else { return }
                    let res = WindowStateProbe.probe(myPID: self.myPID, screenFramesCG: [], checkFullscreen: false)
                    guard res.menuOpen != startMenuOpen else { return }
                    let changed: Bool? = self.shared.withLock { st in
                        guard st.pollGeneration == gen, st.menuCheckEnabled else { return nil }
                        guard st.menuOpen != res.menuOpen else { return nil }
                        st.menuOpen = res.menuOpen
                        return res.menuOpen
                    }
                    guard let nextOpen = changed else { return }
                    self.cancelMenuProbeWorksOnQueue()
                    if nextOpen {
                        self.scheduleMenuCloseWatchOnQueue(expectedGen: gen)
                    } else {
                        self.menuClosePollWork?.cancel()
                        self.menuClosePollWork = nil
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let valid = self.shared.withLock { $0.pollGeneration == gen && $0.menuCheckEnabled }
                        guard valid else { return }
                        self.onMenuOpenChange?(nextOpen)
                    }
                }
            }
            menuProbeWorks.append(work)
            pollQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        }
    }

    /// 仅在 menuOpen == true 期间每 150ms 轻量探测一次，兜底 Esc / 快捷键 / 切应用关闭菜单
    private func scheduleMenuCloseWatchOnQueue(expectedGen gen: UInt64) {
        menuClosePollWork?.cancel()
        menuClosePollWork = nil
        let work = DispatchWorkItem { [weak self] in
            autoreleasepool {
                guard let self else { return }
                self.menuClosePollWork = nil
                let shouldCheck = self.shared.withLock { $0.pollGeneration == gen && $0.menuCheckEnabled && $0.menuOpen }
                guard shouldCheck else { return }
                let res = WindowStateProbe.probe(myPID: self.myPID, screenFramesCG: [], checkFullscreen: false)
                if res.menuOpen {
                    self.scheduleMenuCloseWatchOnQueue(expectedGen: gen)
                } else {
                    let changed = self.shared.withLock { st -> Bool in
                        guard st.pollGeneration == gen, st.menuOpen else { return false }
                        st.menuOpen = false
                        return true
                    }
                    guard changed else { return }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let valid = self.shared.withLock { $0.pollGeneration == gen }
                        guard valid else { return }
                        self.onMenuOpenChange?(false)
                    }
                }
            }
        }
        menuClosePollWork = work
        pollQueue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func maybeScheduleMenuBurst(for ev: NSEvent) {
        let evType = ev.type
        guard evType == .leftMouseDown || evType == .leftMouseUp || evType == .rightMouseDown || evType == .rightMouseUp else {
            return
        }
        let control = ev.modifierFlags.contains(.control)
        let info = shared.withLock { st -> (enabled: Bool, menuOpen: Bool, cocoaFrames: [CGRect]) in
            let needFrames = (evType == .leftMouseDown && !st.menuOpen && !control && st.menuCheckEnabled)
            return (st.menuCheckEnabled, st.menuOpen, needFrames ? st.screenFramesCocoa : [])
        }
        guard info.enabled else { return }
        if evType == .leftMouseUp && !info.menuOpen { return }
        var nearTop = false
        if !info.cocoaFrames.isEmpty {
            let pt = NSEvent.mouseLocation
            nearTop = info.cocoaFrames.contains { $0.contains(pt) && ($0.maxY - pt.y) <= 44.0 }
        }
        if Self.shouldTriggerMenuBurst(
            eventType: evType,
            controlPressed: control,
            menuCurrentlyOpen: info.menuOpen,
            nearMenubarTop: nearTop
        ) {
            scheduleMenuProbeBurst()
        }
    }

    private func resumePollTimerIfNeededLocked(_ st: inout SharedState) {
        if st.pollTimerSuspended, let t = st.pollTimer {
            st.pollTimerSuspended = false
            t.resume()
        }
    }

    func setFullscreenCheckEnabled(_ enabled: Bool) {
        shared.withLock { st in
            st.fullscreenCheckEnabled = enabled
            if enabled {
                resumePollTimerIfNeededLocked(&st)
            } else {
                st.fullscreenActive = false
            }
        }
    }

    func resetFullscreenState() {
        shared.withLock { $0.fullscreenActive = false }
    }

    func start() {
        guard !started else { return }
        started = true
        monitorsSuspended = false
        moveWakeEnabled = false
        remoteProbeActive = false
        lastRemoteProbeCheckUptime = 0
        remoteProbeCooldownUntil = 0
        lastRemoteTakeoverCheckUptime = 0
        remoteDetector.reset()
        resetInputBaselines()

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let gen = shared.withLock { st -> UInt64 in
            st.pollGeneration &+= 1
            st.lastVolume = nil
            st.pendingVolume = nil
            st.menuOpen = false
            st.fullscreenActive = false
            st.lastActivityUptime = nowUptime
            return st.pollGeneration
        }
        lastActivityWriteUptime = nowUptime

        pollQueue.async { [weak self] in
            guard let self else { return }
            self.idlePollTick = 0
            let initVol = SystemVolumeReader.read()
            self.shared.withLock { st in
                if st.pollGeneration == gen {
                    st.lastVolume = initVol
                }
            }
        }

        volumeWatcher.start(
            queue: pollQueue,
            onDeviceBaseline: { [weak self] newVol in
                guard let self else { return }
                self.shared.withLock { st in
                    guard st.pollGeneration == gen else { return }
                    st.lastVolume = newVol
                }
            },
            onChange: { [weak self] newVol in
                guard let self else { return }
                self.shared.withLock { st in
                    guard st.pollGeneration == gen else { return }
                    if let old = st.lastVolume, abs(old - newVol) > 0.004 {
                        st.pendingVolume = newVol
                        st.pendingVolumeUp = (newVol >= old)
                    }
                    st.lastVolume = newVol
                }
            }
        )

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.75, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.backgroundSlowPoll(expectedGen: gen)
        }
        shared.withLock { st in
            st.pollTimer = timer
            st.pollTimerSuspended = false
            timer.resume()
        }

        installCoreMonitors()

        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.busyUntil = CACurrentMediaTime() + 12.0
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.busyUntil = min(self.busyUntil, CACurrentMediaTime() + 0.8)
            self.markActivity(force: true)
            self.scheduleWorkspacePoll(expectedGen: gen)
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.onAppActivated?()
            if !self.monitorsSuspended {
                self.markActivity(force: true)
            }
            self.scheduleWorkspacePoll(expectedGen: gen)
        })
    }

    private func resetInputBaselines() {
        prevMouseCounts = readMouseCounts()
        prevKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        lastKeyPollTime = CACurrentMediaTime()
        lastSampledPos = CGPoint(x: CGFloat.nan, y: CGFloat.nan)
        lastTrackTyping = false
        dedupL = EventDeduplicator()
        dedupR = EventDeduplicator()
        dedupO = EventDeduplicator()
        eventClickL = 0
        eventClickR = 0
        eventClickO = 0
        pendingScroll = 0
    }

    private func installCoreMonitors() {
        removeCoreMonitors()
        hasGlobalClickMonitor = false
        let onScroll: (NSEvent) -> Void = { [weak self] ev in
            guard let self, !self.monitorsSuspended else { return }
            self.remoteDetector.inspect(ev)
            if ev.momentumPhase == .ended || ev.momentumPhase == .cancelled { return }
            let d = Float(ev.scrollingDeltaY != 0 ? ev.scrollingDeltaY : ev.scrollingDeltaX)
            if !ev.momentumPhase.isEmpty && abs(d) < 2.5 { return }
            self.pendingScroll += ev.hasPreciseScrollingDeltas ? d : d * 12.0
            self.notifyUrgent(.scroll)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: onScroll) {
            coreMonitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] ev in
            if let win = ev.window, win.level.rawValue < OverlayWindowLevel.appBoundary {
                self?.remoteDetector.inspect(ev)
                return ev
            }
            onScroll(ev)
            return ev
        }) {
            coreMonitors.append(l)
        }

        let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown]
        let onClick: (NSEvent) -> Void = { [weak self] ev in
            guard let self, !self.monitorsSuspended else { return }
            self.remoteDetector.inspect(ev)
            switch ev.type {
            case .leftMouseDown:
                guard self.dedupL.accept(eventNumber: ev.eventNumber) else {
                    if self.traceClicks { print(String(format: "[click-ev] btn=0 num=%ld DUP ignored", ev.eventNumber)) }
                    return
                }
                self.eventClickL += 1
                self.notifyUrgent(.click)
            case .rightMouseDown:
                guard self.dedupR.accept(eventNumber: ev.eventNumber) else { return }
                self.eventClickR += 1
                self.notifyUrgent(.click)
            case .otherMouseDown:
                guard self.dedupO.accept(eventNumber: ev.eventNumber) else { return }
                self.eventClickO += 1
                self.notifyUrgent(.click)
            case .leftMouseUp, .rightMouseUp:
                break
            default:
                break
            }
            self.maybeScheduleMenuBurst(for: ev)
        }
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: clickMask, handler: onClick) {
            hasGlobalClickMonitor = true
            coreMonitors.append(gm)
        }
        if let lm = NSEvent.addLocalMonitorForEvents(matching: clickMask, handler: { [weak self] ev in
            if Self.shouldIgnoreLocalEvent(windowLevelRaw: ev.window?.level.rawValue) {
                self?.remoteDetector.inspect(ev)
                self?.maybeScheduleMenuBurst(for: ev)
                return ev
            }
            onClick(ev)
            return ev
        }) {
            coreMonitors.append(lm)
        }
    }

    private func removeCoreMonitors() {
        for m in coreMonitors { NSEvent.removeMonitor(m) }
        coreMonitors.removeAll(keepingCapacity: true)
        hasGlobalClickMonitor = false
    }

    private func installMoveWakeMonitors() {
        guard moveWakeMonitors.isEmpty, started, !monitorsSuspended else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let onMove: (NSEvent) -> Void = { [weak self] ev in
            guard let self, !self.monitorsSuspended else { return }
            self.remoteDetector.inspect(ev)
            if self.remoteProbeActive {
                self.remoteProbeActive = false
                self.remoteProbeCooldownUntil = ProcessInfo.processInfo.systemUptime + 2.0
                self.syncMoveWakeMonitors()
            }
            if self.moveWakeEnabled {
                self.notifyUrgent(.move)
            }
        }
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: onMove) {
            moveWakeMonitors.append(gm)
        }
        if let lm = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { ev in
            onMove(ev)
            return ev
        }) {
            moveWakeMonitors.append(lm)
        }
    }

    private func removeMoveWakeMonitors() {
        for m in moveWakeMonitors { NSEvent.removeMonitor(m) }
        moveWakeMonitors.removeAll(keepingCapacity: true)
    }

    private func syncMoveWakeMonitors() {
        if (moveWakeEnabled || remoteProbeActive) && started && !monitorsSuspended {
            installMoveWakeMonitors()
        } else {
            removeMoveWakeMonitors()
        }
    }

    /// 活跃 CADisplayLink 态关闭全局 .mouseMoved 监听，仅在低频定时器态或远控单帧探针期间开启
    func setMoveWakeMonitorEnabled(_ enabled: Bool) {
        guard enabled != moveWakeEnabled else { return }
        moveWakeEnabled = enabled
        syncMoveWakeMonitors()
    }

    /// 全屏暂停期间摘除全部 NSEvent monitor 并清理残留输入，防止游戏内高频唤醒与退出爆发
    func setEventMonitorsSuspended(_ suspended: Bool) {
        guard started, suspended != monitorsSuspended else { return }
        monitorsSuspended = suspended
        if suspended {
            removeCoreMonitors()
            removeMoveWakeMonitors()
            remoteProbeActive = false
            lastRemoteProbeCheckUptime = 0
            remoteProbeCooldownUntil = 0
            lastRemoteTakeoverCheckUptime = 0
            remoteDetector.reset()
            shared.withLock {
                $0.pendingVolume = nil
                $0.menuOpen = false
            }
            pollQueue.async { [weak self] in
                self?.cancelMenuProbeStateOnQueue()
            }
            eventClickL = 0; eventClickR = 0; eventClickO = 0
            pendingScroll = 0
        } else {
            resetInputBaselines()
            let volWatching = volumeWatcher.isWatching
            shared.withLock { st in
                st.pendingVolume = nil
                st.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                if st.fullscreenCheckEnabled || st.menuOpen || !volWatching {
                    resumePollTimerIfNeededLocked(&st)
                }
            }
            installCoreMonitors()
            syncMoveWakeMonitors()
        }
    }

    private func scheduleWorkspacePoll(expectedGen gen: UInt64) {
        let volWatching = volumeWatcher.isWatching
        let needPoll = shared.withLock { $0.fullscreenCheckEnabled || $0.menuOpen || !volWatching }
        guard needPoll else { return }
        workspaceDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pollQueue.async { [weak self] in
                self?.backgroundSlowPoll(expectedGen: gen)
            }
        }
        workspaceDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func markActivity(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if force || (now - lastActivityWriteUptime) > 0.25 {
            lastActivityWriteUptime = now
            let volWatching = volumeWatcher.isWatching
            shared.withLock { st in
                st.lastActivityUptime = now
                if st.fullscreenCheckEnabled || st.menuOpen || !volWatching {
                    resumePollTimerIfNeededLocked(&st)
                }
            }
        }
    }

    private func notifyUrgent(_ kind: UrgentInputKind) {
        markActivity(force: kind != .move)
        if kind == .click {
            onUrgentInput?(.click)
            return
        }
        let now = CACurrentMediaTime()
        if now - lastMoveWakeTime >= 0.008 {
            lastMoveWakeTime = now
            onUrgentInput?(kind)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        monitorsSuspended = false
        moveWakeEnabled = false
        remoteProbeActive = false
        lastRemoteProbeCheckUptime = 0
        remoteProbeCooldownUntil = 0
        lastRemoteTakeoverCheckUptime = 0
        remoteDetector.reset()
        workspaceDebounceWork?.cancel()
        workspaceDebounceWork = nil
        let oldTimer = shared.withLock { st -> DispatchSourceTimer? in
            st.pollGeneration &+= 1
            st.fullscreenActive = false
            st.menuOpen = false
            let t = st.pollTimer
            let wasSuspended = st.pollTimerSuspended
            st.pollTimer = nil
            st.pollTimerSuspended = false
            if wasSuspended { t?.resume() }
            return t
        }
        pollQueue.async { [weak self] in
            self?.cancelMenuProbeStateOnQueue()
        }
        volumeWatcher.stop()
        oldTimer?.cancel()
        removeCoreMonitors()
        removeMoveWakeMonitors()
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
    }

    private func readMouseCounts() -> (l: UInt32, r: UInt32, o: UInt32) {
        (
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
        )
    }

    private func backgroundSlowPoll(expectedGen gen: UInt64) {
        autoreleasepool {
            let params = shared.withLock { st -> (framesCG: [CGRect], checkFS: Bool, checkMenu: Bool, wasMenu: Bool, lastAct: CFTimeInterval)? in
                guard st.pollGeneration == gen else { return nil }
                return (st.screenFramesCG, st.fullscreenCheckEnabled, st.menuCheckEnabled, st.menuOpen, st.lastActivityUptime)
            }
            guard let params else { return }

            let vol: Float? = volumeWatcher.isWatching ? nil : SystemVolumeReader.read()
            let idleSec = ProcessInfo.processInfo.systemUptime - params.lastAct
            let curTick = idlePollTick
            idlePollTick &+= 1
            let shouldQuery = (params.checkFS || params.checkMenu) && Self.shouldQueryWindowList(
                idleSeconds: idleSec,
                checkFullscreen: params.checkFS,
                menuCurrentlyOpen: params.wasMenu,
                idleTick: curTick
            )

            let result: WindowProbeResult? = shouldQuery
                ? WindowStateProbe.probe(myPID: myPID, screenFramesCG: params.framesCG, checkFullscreen: params.checkFS)
                : nil
            // 提前在 shared 锁外读取 volumeWatcher.isWatching，消除跨对象嵌套锁
            let volWatchingNow = volumeWatcher.isWatching

            let changes: (fs: Bool?, menu: Bool?) = shared.withLock { st in
                guard st.pollGeneration == gen else { return (nil, nil) }
                var fsChange: Bool? = nil
                var menuChange: Bool? = nil
                if let v = vol {
                    if let old = st.lastVolume, abs(old - v) > 0.004 {
                        st.pendingVolume = v
                        st.pendingVolumeUp = (v >= old)
                    }
                    st.lastVolume = v
                }
                if let res = result {
                    if st.menuCheckEnabled {
                        if res.menuOpen != st.menuOpen {
                            st.menuOpen = res.menuOpen
                            menuChange = res.menuOpen
                        }
                    } else if st.menuOpen {
                        st.menuOpen = false
                        menuChange = false
                    }
                    // 二次加锁复检当前 fullscreenCheckEnabled，防开关关闭后写脏状态
                    if st.fullscreenCheckEnabled && res.fullscreenActive != st.fullscreenActive {
                        st.fullscreenActive = res.fullscreenActive
                        fsChange = res.fullscreenActive
                    }
                }
                let latestIdle = ProcessInfo.processInfo.systemUptime - st.lastActivityUptime
                if Self.shouldSuspendPollTimer(
                    idleSeconds: latestIdle,
                    checkFullscreen: st.fullscreenCheckEnabled,
                    menuOpen: st.menuOpen,
                    volumeWatching: volWatchingNow
                ), !st.pollTimerSuspended, let t = st.pollTimer {
                    t.suspend()
                    st.pollTimerSuspended = true
                }
                return (fsChange, menuChange)
            }

            if let menuOpenNow = changes.menu {
                if menuOpenNow {
                    scheduleMenuCloseWatchOnQueue(expectedGen: gen)
                } else {
                    menuClosePollWork?.cancel()
                    menuClosePollWork = nil
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let valid = self.shared.withLock { $0.pollGeneration == gen && (!menuOpenNow || $0.menuCheckEnabled) }
                    guard valid else { return }
                    self.onMenuOpenChange?(menuOpenNow)
                }
            }

            if let flag = changes.fs {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let valid = self.shared.withLock { $0.pollGeneration == gen }
                    guard valid else { return }
                    self.onFullscreenChange?(flag)
                }
            }
        }
    }

    func sample(shouldPollTyping: Bool = true) -> MouseSample {
        var s = MouseSample()
        let pos = NSEvent.mouseLocation
        s.position = pos
        let posMoved = lastSampledPos.x.isNaN || abs(pos.x - lastSampledPos.x) > 0.45 || abs(pos.y - lastSampledPos.y) > 0.45
        if posMoved {
            lastSampledPos = pos
            markActivity(force: false)
        }

        let buttons = NSEvent.pressedMouseButtons
        s.leftHeld = (buttons & 1) != 0
        s.rightHeld = (buttons & 2) != 0
        s.otherHeld = (buttons & 4) != 0

        let outL: Int
        let outR: Int
        let outO: Int
        if hasGlobalClickMonitor {
            outL = Self.resolveClickCount(hasGlobalMonitor: true, eventClicks: eventClickL, counterDelta: 0)
            outR = Self.resolveClickCount(hasGlobalMonitor: true, eventClicks: eventClickR, counterDelta: 0)
            outO = Self.resolveClickCount(hasGlobalMonitor: true, eventClicks: eventClickO, counterDelta: 0)
        } else {
            let mc = readMouseCounts()
            let dl = mc.l &- prevMouseCounts.l
            let dr = mc.r &- prevMouseCounts.r
            let doCnt = mc.o &- prevMouseCounts.o
            outL = Self.resolveClickCount(hasGlobalMonitor: false, eventClicks: eventClickL, counterDelta: dl <= 16 ? Int(dl) : 0)
            outR = Self.resolveClickCount(hasGlobalMonitor: false, eventClicks: eventClickR, counterDelta: dr <= 16 ? Int(dr) : 0)
            outO = Self.resolveClickCount(hasGlobalMonitor: false, eventClicks: eventClickO, counterDelta: doCnt <= 16 ? Int(doCnt) : 0)
            prevMouseCounts = mc
        }
        eventClickL = 0
        eventClickR = 0
        eventClickO = 0
        s.leftClicks = outL
        s.rightClicks = outR
        s.otherClicks = outO

        let now = CACurrentMediaTime()
        if shouldPollTyping {
            if !lastTrackTyping {
                prevKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
                lastKeyPollTime = now
                s.keyPresses = 0
            } else if now - lastKeyPollTime >= Self.keyPollInterval {
                let kc = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
                s.keyPresses = Int(kc &- prevKeyCount)
                prevKeyCount = kc
                lastKeyPollTime = now
            } else {
                s.keyPresses = 0
            }
            lastTrackTyping = true
        } else {
            s.keyPresses = 0
            lastTrackTyping = false
        }

        s.scrollDelta = pendingScroll
        pendingScroll = 0

        let nowUptime = ProcessInfo.processInfo.systemUptime
        if remoteDetector.active {
            if (nowUptime - lastRemoteTakeoverCheckUptime) >= 0.08 {
                lastRemoteTakeoverCheckUptime = nowUptime
                let hidIdle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)
                remoteDetector.checkLocalHardwareTakeover(hidSecondsSinceMove: hidIdle, now: nowUptime)
            }
        } else if remoteProbeActive && (nowUptime - lastRemoteProbeCheckUptime) >= 1.0 {
            remoteProbeActive = false
            syncMoveWakeMonitors()
        } else if Self.shouldTriggerRemoteMoveProbe(
            moveWakeEnabled: moveWakeEnabled,
            remoteActive: remoteDetector.active,
            probeActive: remoteProbeActive,
            posMoved: posMoved,
            now: nowUptime,
            lastCheckTime: lastRemoteProbeCheckUptime,
            cooldownUntil: remoteProbeCooldownUntil
        ) {
            lastRemoteProbeCheckUptime = nowUptime
            let hidIdle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)
            if hidIdle > 0.35 {
                remoteProbeActive = true
                syncMoveWakeMonitors()
            }
        }
        let snap = shared.withLock { st -> (Float?, Bool, Bool) in
            let v = st.pendingVolume
            let vUp = st.pendingVolumeUp
            st.pendingVolume = nil
            return (v, vUp, st.menuOpen)
        }
        s.volumeChanged = snap.0
        s.volumeIncreased = snap.1
        s.remoteInputActive = remoteDetector.active
        s.menuOpen = snap.2
        s.systemBusy = now < busyUntil
        return s
    }

    // MARK: - 测试探针

    var isPollTimerSuspendedForTest: Bool {
        shared.withLock { $0.pollTimerSuspended }
    }

    var isVolumeWatchingForTest: Bool {
        volumeWatcher.isWatching
    }

    func waitVolumeWatcherReadyForTest() {
        pollQueue.sync {}
    }

    func forceIdlePollForTest(idleSeconds: Double) {
        let gen = shared.withLock { st -> UInt64 in
            st.lastActivityUptime = ProcessInfo.processInfo.systemUptime - idleSeconds
            return st.pollGeneration
        }
        pollQueue.sync {
            self.backgroundSlowPoll(expectedGen: gen)
        }
    }
}
