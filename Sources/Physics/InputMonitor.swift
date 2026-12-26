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
    var systemBusy = false
    var menuOpen = false
}

/// 零权限全局输入监控（组合 SystemVolumeWatcher 与 WindowStateProbe、全异步音量初始化、代际校验、标量点击计数、80ms 键盘计数降频）
final class InputMonitor {
    /// 当收到鼠标点击/移动/滚轮等即时输入时在主线程回调，立刻唤醒高帧率并推帧
    var onUrgentInput: ((_ isClick: Bool) -> Void)?
    /// 前台全屏应用状态翻转时在主线程回调
    var onFullscreenChange: ((Bool) -> Void)?

    private var prevMouseCounts: (l: UInt32, r: UInt32, o: UInt32) = (0, 0, 0)
    private var prevKeyCount: UInt32 = 0
    private var lastKeyPollTime: CFTimeInterval = 0
    private static let keyPollInterval: CFTimeInterval = 0.08

    /// 单键事件去重器：按 ev.eventNumber 过滤 Global/Local 双监听对同一点击的重复回调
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

    private var dedupL = EventDeduplicator()
    private var dedupR = EventDeduplicator()
    private var dedupO = EventDeduplicator()
    private var hasGlobalClickMonitor = false
    private var eventClickL = 0
    private var eventClickR = 0
    private var eventClickO = 0
    private var pendingScroll: Float = 0
    private var lastMoveWakeTime: CFTimeInterval = 0
    private let traceClicks = ProcessInfo.processInfo.environment["CATCURSOR_TRACE_CLICKS"] == "1"

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private let pollQueue = DispatchQueue(label: "catcursor.slowpoll", qos: .utility)
    private let volumeWatcher = SystemVolumeWatcher()
    private var pollTimer: DispatchSourceTimer?
    private var workspaceDebounceWork: DispatchWorkItem?
    private var stateLock = os_unfair_lock()
    private var pollGeneration: UInt64 = 0
    private var sharedLastVolume: Float?
    private var sharedPendingVolume: Float?
    private var sharedMenuOpen = false
    private var sharedFullscreenActive = false
    private var sharedFullscreenCheckEnabled = false
    private var sharedScreenSizes: [CGSize] = []
    private var sharedLastActivityUptime: CFTimeInterval = 0
    private var lastActivityWriteUptime: CFTimeInterval = 0
    /// 仅在串行 `pollQueue` 访问
    private var idlePollTick = 0
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private var lastTrackTyping = true

    static func shouldQueryWindowList(idleSeconds: Double, checkFullscreen: Bool, menuCurrentlyOpen: Bool, idleTick: Int) -> Bool {
        if idleSeconds > 2.5 && !menuCurrentlyOpen {
            return checkFullscreen ? (idleTick % 3 == 0) : false
        }
        return true
    }

    static func shouldIgnoreLocalEvent(windowLevelRaw: Int?) -> Bool {
        guard let level = windowLevelRaw else { return false }
        return level < OverlayWindowLevel.appBoundary
    }

    func updateScreenFrames(_ frames: [CGRect]) {
        os_unfair_lock_lock(&stateLock)
        sharedScreenSizes = frames.map(\.size)
        os_unfair_lock_unlock(&stateLock)
    }

    func setFullscreenCheckEnabled(_ enabled: Bool) {
        os_unfair_lock_lock(&stateLock)
        sharedFullscreenCheckEnabled = enabled
        if !enabled {
            sharedFullscreenActive = false
        }
        os_unfair_lock_unlock(&stateLock)
    }

    /// 重置全屏缓存状态（锁屏恢复/开关重启时与协调器保持一致，杜绝滞留）
    func resetFullscreenState() {
        os_unfair_lock_lock(&stateLock)
        sharedFullscreenActive = false
        os_unfair_lock_unlock(&stateLock)
    }

    private var busyUntil: CFTimeInterval = 0
    private var started = false

    deinit {
        stop()
    }

    func start() {
        guard !started else { return }
        started = true
        prevMouseCounts = readMouseCounts()
        prevKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        lastKeyPollTime = CACurrentMediaTime()
        dedupL = EventDeduplicator()
        dedupR = EventDeduplicator()
        dedupO = EventDeduplicator()
        eventClickL = 0
        eventClickR = 0
        eventClickO = 0
        hasGlobalClickMonitor = false
        pendingScroll = 0

        os_unfair_lock_lock(&stateLock)
        pollGeneration &+= 1
        let gen = pollGeneration
        sharedLastVolume = nil
        sharedPendingVolume = nil
        sharedMenuOpen = false
        sharedFullscreenActive = false
        sharedLastActivityUptime = ProcessInfo.processInfo.systemUptime
        lastActivityWriteUptime = sharedLastActivityUptime
        os_unfair_lock_unlock(&stateLock)

        // 初始音量读取与 CoreAudio 监听器绑定全部移入异步 pollQueue（主线程 0 CoreAudio IPC）
        pollQueue.async { [weak self] in
            guard let self else { return }
            self.idlePollTick = 0
            let initVol = SystemVolumeReader.read()
            os_unfair_lock_lock(&self.stateLock)
            if self.pollGeneration == gen {
                self.sharedLastVolume = initVol
            }
            os_unfair_lock_unlock(&self.stateLock)
        }

        volumeWatcher.start(queue: pollQueue) { [weak self] newVol in
            guard let self else { return }
            os_unfair_lock_lock(&self.stateLock)
            guard self.pollGeneration == gen else {
                os_unfair_lock_unlock(&self.stateLock)
                return
            }
            if let old = self.sharedLastVolume, abs(old - newVol) > 0.004 {
                self.sharedPendingVolume = newVol
            }
            self.sharedLastVolume = newVol
            os_unfair_lock_unlock(&self.stateLock)
        }

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.75)
        timer.setEventHandler { [weak self] in
            self?.backgroundSlowPoll(expectedGen: gen)
        }
        timer.resume()
        pollTimer = timer

        let onScroll: (NSEvent) -> Void = { [weak self] ev in
            guard let self else { return }
            if ev.momentumPhase == .ended || ev.momentumPhase == .cancelled { return }
            let d = Float(ev.scrollingDeltaY != 0 ? ev.scrollingDeltaY : ev.scrollingDeltaX)
            if !ev.momentumPhase.isEmpty && abs(d) < 2.5 { return }
            self.pendingScroll += ev.hasPreciseScrollingDeltas ? d : d * 12.0
            self.notifyUrgent(isClick: false)
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: onScroll) {
            monitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { ev in
            if let win = ev.window, win.level.rawValue < OverlayWindowLevel.appBoundary {
                return ev
            }
            onScroll(ev)
            return ev
        }) {
            monitors.append(l)
        }

        let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let onMouse: (NSEvent) -> Void = { [weak self] ev in
            guard let self else { return }
            switch ev.type {
            case .leftMouseDown:
                guard self.dedupL.accept(eventNumber: ev.eventNumber) else {
                    if self.traceClicks { print(String(format: "[click-ev] btn=0 num=%ld DUP ignored", ev.eventNumber)) }
                    return
                }
                self.eventClickL += 1
                if self.traceClicks { print(String(format: "[click-ev] btn=0 num=%ld", ev.eventNumber)) }
                self.notifyUrgent(isClick: true)
            case .rightMouseDown:
                guard self.dedupR.accept(eventNumber: ev.eventNumber) else {
                    if self.traceClicks { print(String(format: "[click-ev] btn=1 num=%ld DUP ignored", ev.eventNumber)) }
                    return
                }
                self.eventClickR += 1
                if self.traceClicks { print(String(format: "[click-ev] btn=1 num=%ld", ev.eventNumber)) }
                self.notifyUrgent(isClick: true)
            case .otherMouseDown:
                guard self.dedupO.accept(eventNumber: ev.eventNumber) else {
                    if self.traceClicks { print(String(format: "[click-ev] btn=2 num=%ld DUP ignored", ev.eventNumber)) }
                    return
                }
                self.eventClickO += 1
                if self.traceClicks { print(String(format: "[click-ev] btn=2 num=%ld", ev.eventNumber)) }
                self.notifyUrgent(isClick: true)
            default:
                self.notifyUrgent(isClick: false)
            }
        }
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: clickMask, handler: onMouse) {
            hasGlobalClickMonitor = true
            monitors.append(gm)
        }
        if let lm = NSEvent.addLocalMonitorForEvents(matching: clickMask, handler: { ev in
            if (ev.type == .leftMouseDown || ev.type == .rightMouseDown || ev.type == .otherMouseDown),
               Self.shouldIgnoreLocalEvent(windowLevelRaw: ev.window?.level.rawValue) {
                return ev
            }
            onMouse(ev)
            return ev
        }) {
            monitors.append(lm)
        }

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
            self.markActivity(force: true)
            self.scheduleWorkspacePoll(expectedGen: gen)
        })
    }

    /// 150ms 防抖合并应用切换/启动触发的窗口探测，避免 Cmd+Tab 快速切换风暴
    private func scheduleWorkspacePoll(expectedGen gen: UInt64) {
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
            os_unfair_lock_lock(&stateLock)
            sharedLastActivityUptime = now
            os_unfair_lock_unlock(&stateLock)
        }
    }

    private func notifyUrgent(isClick: Bool) {
        markActivity(force: isClick)
        if isClick {
            onUrgentInput?(true)
            return
        }
        let now = CACurrentMediaTime()
        if now - lastMoveWakeTime >= 0.008 {
            lastMoveWakeTime = now
            onUrgentInput?(false)
        }
    }

    func stop() {
        guard started else { return }
        started = false
        hasGlobalClickMonitor = false
        workspaceDebounceWork?.cancel()
        workspaceDebounceWork = nil
        os_unfair_lock_lock(&stateLock)
        pollGeneration &+= 1
        sharedFullscreenActive = false
        sharedMenuOpen = false
        os_unfair_lock_unlock(&stateLock)

        volumeWatcher.stop()
        pollTimer?.cancel()
        pollTimer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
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
            os_unfair_lock_lock(&stateLock)
            guard pollGeneration == gen else {
                os_unfair_lock_unlock(&stateLock)
                return
            }
            let screenSizes = sharedScreenSizes
            let checkFullscreen = sharedFullscreenCheckEnabled
            let wasMenuOpen = sharedMenuOpen
            let lastAct = sharedLastActivityUptime
            os_unfair_lock_unlock(&stateLock)

            let vol: Float? = volumeWatcher.isWatching ? nil : SystemVolumeReader.read()
            let idleSec = ProcessInfo.processInfo.systemUptime - lastAct
            let curTick = idlePollTick
            idlePollTick &+= 1
            let shouldQuery = Self.shouldQueryWindowList(
                idleSeconds: idleSec,
                checkFullscreen: checkFullscreen,
                menuCurrentlyOpen: wasMenuOpen,
                idleTick: curTick
            )

            var result: WindowProbeResult?
            if shouldQuery {
                result = WindowStateProbe.probe(myPID: myPID, screenSizes: screenSizes, checkFullscreen: checkFullscreen)
            }

            var fullscreenChanged: Bool?
            os_unfair_lock_lock(&stateLock)
            guard pollGeneration == gen else {
                os_unfair_lock_unlock(&stateLock)
                return
            }
            if let v = vol {
                if let old = sharedLastVolume, abs(old - v) > 0.004 {
                    sharedPendingVolume = v
                }
                sharedLastVolume = v
            }
            if let res = result {
                sharedMenuOpen = res.menuOpen
                if checkFullscreen && res.fullscreenActive != sharedFullscreenActive {
                    sharedFullscreenActive = res.fullscreenActive
                    fullscreenChanged = res.fullscreenActive
                }
            }
            os_unfair_lock_unlock(&stateLock)

            if let flag = fullscreenChanged {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    os_unfair_lock_lock(&self.stateLock)
                    let valid = (self.pollGeneration == gen)
                    os_unfair_lock_unlock(&self.stateLock)
                    guard valid else { return }
                    self.onFullscreenChange?(flag)
                }
            }
        }
    }

    func sample(dt: Double, trackTyping: Bool = true) -> MouseSample {
        var s = MouseSample()
        s.position = NSEvent.mouseLocation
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
        if traceClicks && (outL > 0 || outR > 0 || outO > 0) {
            print(String(format: "[click-sample] global=%d out=[%d,%d,%d]", hasGlobalClickMonitor ? 1 : 0, outL, outR, outO))
        }
        eventClickL = 0
        eventClickR = 0
        eventClickO = 0
        s.leftClicks = outL
        s.rightClicks = outR
        s.otherClicks = outO

        let now = CACurrentMediaTime()
        if trackTyping {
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

        os_unfair_lock_lock(&stateLock)
        s.volumeChanged = sharedPendingVolume
        sharedPendingVolume = nil
        s.menuOpen = sharedMenuOpen
        os_unfair_lock_unlock(&stateLock)

        s.systemBusy = now < busyUntil
        return s
    }
}
