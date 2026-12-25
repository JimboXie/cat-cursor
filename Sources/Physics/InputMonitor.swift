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
    private var eventLeftClicks = 0
    private var eventRightClicks = 0
    private var eventOtherClicks = 0
    private var pendingScroll: Float = 0
    private var lastMoveWakeTime: CFTimeInterval = 0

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
        eventLeftClicks = 0
        eventRightClicks = 0
        eventOtherClicks = 0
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
            switch ev.type {
            case .leftMouseDown:
                self.eventLeftClicks += 1
                self.prevMouseCounts[0] = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                self.notifyUrgent(isClick: true)
            case .rightMouseDown:
                self.eventRightClicks += 1
                self.prevMouseCounts[1] = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
                self.notifyUrgent(isClick: true)
            case .otherMouseDown:
                self.eventOtherClicks += 1
                self.prevMouseCounts[2] = CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
                self.notifyUrgent(isClick: true)
            default:
                self.notifyUrgent(isClick: false)
            }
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

        // 事件计数优先 + CGEventSource counter 兜底（防止安全输入窗口丢事件且绝不双触发）
        let mc = readMouseCounts()
        let fallbackL = Int(mc[0] &- prevMouseCounts[0])
        let fallbackR = Int(mc[1] &- prevMouseCounts[1])
        let fallbackO = Int(mc[2] &- prevMouseCounts[2])
        prevMouseCounts = mc

        s.leftClicks = eventLeftClicks + (eventLeftClicks == 0 ? fallbackL : 0)
        s.rightClicks = eventRightClicks + (eventRightClicks == 0 ? fallbackR : 0)
        s.otherClicks = eventOtherClicks + (eventOtherClicks == 0 ? fallbackO : 0)
        eventLeftClicks = 0
        eventRightClicks = 0
        eventOtherClicks = 0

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
