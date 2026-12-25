import AppKit
import CoreAudio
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

/// CoreAudio 读取默认输出设备主音量（免权限，仅在后台 utility 队列调用）
enum SystemVolumeReader {
    static func read() -> Float? {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else {
            return nil
        }
        var vol: Float32 = 0
        size = UInt32(MemoryLayout<Float32>.size)
        addr = AudioObjectPropertyAddress(
            mSelector: AudioObjectPropertySelector(0x766D7663), // 'vmvc'
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &vol) == noErr else {
            return nil
        }
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyMute
        if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &muted) == noErr, muted == 1 {
            return 0
        }
        return vol
    }
}

/// 零权限全局输入监控（事件即时唤醒 + Counter 兜底去重 + 后台 IPC 轮询，主线程零阻塞）
final class InputMonitor {
    /// 当收到鼠标点击/移动/滚轮等即时输入时在主线程回调，立刻唤醒高帧率并推帧
    var onUrgentInput: ((_ isClick: Bool) -> Void)?

    private var prevMouseCounts: [UInt32] = [0, 0, 0]
    private var prevKeyCount: UInt32 = 0
    /// 双向计数配对合并器：把低延迟 NSEvent 推送与保底 CGEventSource 计数器合并为严格 1:1 点击流。
    /// 无论 NSEvent 先到、counter 先到还是同帧到达，单次物理点击都严格输出 1 次。
    struct ClickMerger {
        /// 正值：NSEvent 已先发出，等待后续 counter 抵消；负值：counter 已先发出，等待后续 NSEvent 抵消
        var balance: Int = 0
        var lastBalanceTime: CFTimeInterval = -10
        var lastEventNumber: Int = Int.min

        mutating func acceptEvent(eventNumber: Int) -> Bool {
            if eventNumber != 0 && eventNumber == lastEventNumber {
                return false
            }
            lastEventNumber = eventNumber
            return true
        }

        mutating func ingest(eventDelta: Int, counterDelta: Int, now: CFTimeInterval, windowSec: CFTimeInterval = 0.20) -> Int {
            if balance != 0 && (now - lastBalanceTime) > windowSec {
                balance = 0
            }
            var emitted = 0

            if eventDelta > 0 {
                if balance < 0 {
                    let paired = min(eventDelta, -balance)
                    balance += paired
                    let fresh = eventDelta - paired
                    if fresh > 0 {
                        emitted += fresh
                        balance += fresh
                        lastBalanceTime = now
                    }
                } else {
                    emitted += eventDelta
                    balance += eventDelta
                    lastBalanceTime = now
                }
            }

            if counterDelta > 0 {
                if balance > 0 {
                    let paired = min(counterDelta, balance)
                    balance -= paired
                    let fresh = counterDelta - paired
                    if fresh > 0 {
                        emitted += fresh
                        balance -= fresh
                        lastBalanceTime = now
                    }
                } else {
                    emitted += counterDelta
                    balance -= counterDelta
                    lastBalanceTime = now
                }
            }

            return emitted
        }
    }

    private var clickMergers: [ClickMerger] = [ClickMerger(), ClickMerger(), ClickMerger()]
    private var eventClicks: [Int] = [0, 0, 0]
    private var pendingScroll: Float = 0
    private var lastMoveWakeTime: CFTimeInterval = 0
    private let traceClicks = ProcessInfo.processInfo.environment["CATCURSOR_TRACE_CLICKS"] == "1"

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private let pollQueue = DispatchQueue(label: "catcursor.slowpoll", qos: .utility)
    private var pollTimer: DispatchSourceTimer?
    private var stateLock = os_unfair_lock()
    private var sharedLastVolume: Float?
    private var sharedPendingVolume: Float?
    private var sharedMenuOpen = false

    private var busyUntil: CFTimeInterval = 0
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        prevMouseCounts = readMouseCounts()
        prevKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        clickMergers = [ClickMerger(), ClickMerger(), ClickMerger()]
        eventClicks = [0, 0, 0]
        pendingScroll = 0

        os_unfair_lock_lock(&stateLock)
        sharedPendingVolume = nil
        sharedMenuOpen = false
        os_unfair_lock_unlock(&stateLock)

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.35)
        timer.setEventHandler { [weak self] in
            self?.backgroundSlowPoll()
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
            onScroll(ev)
            return ev
        }) {
            monitors.append(l)
        }

        // 免权限全局/本地鼠标点击与移动即时监听（macOS 27.2.1 实测 AXIsProcessTrusted==false 仍可用）
        let clickMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let onMouse: (NSEvent) -> Void = { [weak self] ev in
            guard let self else { return }
            let idx: Int
            switch ev.type {
            case .leftMouseDown:  idx = 0
            case .rightMouseDown: idx = 1
            case .otherMouseDown: idx = 2
            default:
                self.notifyUrgent(isClick: false)
                return
            }
            guard self.clickMergers[idx].acceptEvent(eventNumber: ev.eventNumber) else {
                if self.traceClicks {
                    print(String(format: "[click-ev] btn=%d num=%ld DUP ignored", idx, ev.eventNumber))
                }
                return
            }
            self.eventClicks[idx] += 1
            if self.traceClicks {
                let c = self.readMouseCounts()[idx]
                print(String(format: "[click-ev] btn=%d num=%ld cnt=%u prev=%u bal=%d", idx, ev.eventNumber, c, self.prevMouseCounts[idx], self.clickMergers[idx].balance))
            }
            self.notifyUrgent(isClick: true)
        }
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: clickMask, handler: onMouse) {
            monitors.append(gm)
        }
        if let lm = NSEvent.addLocalMonitorForEvents(matching: clickMask, handler: { ev in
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
        })
    }

    private func notifyUrgent(isClick: Bool) {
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
        pollTimer?.cancel()
        pollTimer = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers.removeAll()
    }

    private func readMouseCounts() -> [UInt32] {
        [
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown),
        ]
    }

    private func backgroundSlowPoll() {
        let vol = SystemVolumeReader.read()
        var isMenu = false
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            isMenu = list.contains { ($0[kCGWindowLayer as String] as? Int) == 101 }
        }
        os_unfair_lock_lock(&stateLock)
        if let v = vol {
            if let old = sharedLastVolume, abs(old - v) > 0.004 {
                sharedPendingVolume = v
            }
            sharedLastVolume = v
        }
        sharedMenuOpen = isMenu
        os_unfair_lock_unlock(&stateLock)
    }

    func sample(dt: Double) -> MouseSample {
        var s = MouseSample()
        s.position = NSEvent.mouseLocation
        let buttons = NSEvent.pressedMouseButtons
        s.leftHeld = (buttons & 1) != 0
        s.rightHeld = (buttons & 2) != 0
        s.otherHeld = (buttons & 4) != 0

        // 双向计数配对合并（prevMouseCounts 仅在此处推进，与 ClickMerger 增量严格守恒）
        let now = CACurrentMediaTime()
        let mc = readMouseCounts()
        var emitted = [0, 0, 0]
        for i in 0..<3 {
            let raw = mc[i] &- prevMouseCounts[i]
            let cDelta = raw <= 16 ? Int(raw) : 0
            let eDelta = eventClicks[i]
            let out = clickMergers[i].ingest(eventDelta: eDelta, counterDelta: cDelta, now: now)
            emitted[i] = out
            if traceClicks && (eDelta > 0 || cDelta > 0 || out > 0) {
                print(String(format: "[click-sample] btn=%d ev=%d cnt=%d -> out=%d bal=%d", i, eDelta, cDelta, out, clickMergers[i].balance))
            }
        }
        prevMouseCounts = mc
        eventClicks = [0, 0, 0]
        s.leftClicks = emitted[0]
        s.rightClicks = emitted[1]
        s.otherClicks = emitted[2]

        let kc = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        s.keyPresses = Int(kc &- prevKeyCount)
        prevKeyCount = kc

        s.scrollDelta = pendingScroll
        pendingScroll = 0

        os_unfair_lock_lock(&stateLock)
        s.volumeChanged = sharedPendingVolume
        sharedPendingVolume = nil
        s.menuOpen = sharedMenuOpen
        os_unfair_lock_unlock(&stateLock)

        s.systemBusy = CACurrentMediaTime() < busyUntil
        return s
    }
}
