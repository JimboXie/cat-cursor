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

/// CoreAudio 事件驱动默认输出音量监听器（os_unfair_lock + 代际号隔离，锁外调用系统 API 防死锁与竞态）
final class SystemVolumeWatcher {
    private var lock = os_unfair_lock()
    private var generation: UInt64 = 0
    private var listenQueue: DispatchQueue?
    private var onChange: ((Float) -> Void)?
    private var watchedDevice: AudioDeviceID = 0
    private var deviceListBlock: AudioObjectPropertyListenerBlock?
    private var volumeBlock: AudioObjectPropertyListenerBlock?
    private var _isWatching = false

    var isWatching: Bool {
        os_unfair_lock_lock(&lock)
        let watching = _isWatching
        os_unfair_lock_unlock(&lock)
        return watching
    }

    private static let defaultDeviceAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private static let volumeAddr = AudioObjectPropertyAddress(
        mSelector: AudioObjectPropertySelector(0x766D7663), // 'vmvc'
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    private static let muteAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    deinit {
        stop()
    }

    @discardableResult
    func start(queue: DispatchQueue, onChange: @escaping (Float) -> Void) -> Bool {
        stop()

        os_unfair_lock_lock(&lock)
        generation &+= 1
        let gen = generation
        listenQueue = queue
        self.onChange = onChange
        os_unfair_lock_unlock(&lock)

        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebindDefaultDevice(expectedGen: gen)
        }
        let volBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            os_unfair_lock_lock(&self.lock)
            let valid = (self.generation == gen)
            let cb = valid ? self.onChange : nil
            os_unfair_lock_unlock(&self.lock)
            guard let cb, let v = SystemVolumeReader.read() else { return }
            cb(v)
        }

        var addr = Self.defaultDeviceAddr
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, devBlock)
        guard status == noErr else {
            os_unfair_lock_lock(&lock)
            if generation == gen {
                listenQueue = nil
                self.onChange = nil
            }
            os_unfair_lock_unlock(&lock)
            return false
        }

        os_unfair_lock_lock(&lock)
        if generation != gen {
            os_unfair_lock_unlock(&lock)
            var rmAddr = Self.defaultDeviceAddr
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &rmAddr, queue, devBlock)
            return false
        }
        deviceListBlock = devBlock
        volumeBlock = volBlock
        os_unfair_lock_unlock(&lock)

        return rebindDefaultDevice(expectedGen: gen)
    }

    @discardableResult
    func rebindForTest() -> Bool {
        os_unfair_lock_lock(&lock)
        let gen = generation
        os_unfair_lock_unlock(&lock)
        return rebindDefaultDevice(expectedGen: gen)
    }

    @discardableResult
    private func rebindDefaultDevice(expectedGen gen: UInt64) -> Bool {
        os_unfair_lock_lock(&lock)
        guard generation == gen, let queue = listenQueue, let vBlock = volumeBlock else {
            os_unfair_lock_unlock(&lock)
            return false
        }
        let oldDev = watchedDevice
        watchedDevice = 0
        _isWatching = false
        os_unfair_lock_unlock(&lock)

        if oldDev != 0 {
            var vAddr = Self.volumeAddr
            AudioObjectRemovePropertyListenerBlock(oldDev, &vAddr, queue, vBlock)
            var mAddr = Self.muteAddr
            AudioObjectRemovePropertyListenerBlock(oldDev, &mAddr, queue, vBlock)
        }

        var newDev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = Self.defaultDeviceAddr
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &newDev) == noErr,
              newDev != 0 else {
            return false
        }

        var vAddr = Self.volumeAddr
        let vStatus = AudioObjectAddPropertyListenerBlock(newDev, &vAddr, queue, vBlock)
        var mAddr = Self.muteAddr
        let mStatus = AudioObjectAddPropertyListenerBlock(newDev, &mAddr, queue, vBlock)
        guard vStatus == noErr || mStatus == noErr else {
            return false
        }

        os_unfair_lock_lock(&lock)
        if generation == gen {
            watchedDevice = newDev
            _isWatching = true
            os_unfair_lock_unlock(&lock)
            return true
        }
        os_unfair_lock_unlock(&lock)

        // 并发 stop() 或新一轮 start() 已推进代际号，立刻清理刚刚挂载的监听器防泄露
        if vStatus == noErr {
            var rmV = Self.volumeAddr
            AudioObjectRemovePropertyListenerBlock(newDev, &rmV, queue, vBlock)
        }
        if mStatus == noErr {
            var rmM = Self.muteAddr
            AudioObjectRemovePropertyListenerBlock(newDev, &rmM, queue, vBlock)
        }
        return false
    }

    func stop() {
        os_unfair_lock_lock(&lock)
        generation &+= 1
        _isWatching = false
        let oldDev = watchedDevice
        let oldQueue = listenQueue
        let oldDevBlock = deviceListBlock
        let oldVolBlock = volumeBlock
        watchedDevice = 0
        listenQueue = nil
        deviceListBlock = nil
        volumeBlock = nil
        onChange = nil
        os_unfair_lock_unlock(&lock)

        if let queue = oldQueue {
            if oldDev != 0, let vBlock = oldVolBlock {
                var vAddr = Self.volumeAddr
                AudioObjectRemovePropertyListenerBlock(oldDev, &vAddr, queue, vBlock)
                var mAddr = Self.muteAddr
                AudioObjectRemovePropertyListenerBlock(oldDev, &mAddr, queue, vBlock)
            }
            if let devBlock = oldDevBlock {
                var addr = Self.defaultDeviceAddr
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, devBlock)
            }
        }
    }
}

/// 零权限全局输入监控（事件即时唤醒 + Counter 兜底去重 + 后台 IPC 轮询，主线程零阻塞）
final class InputMonitor {
    /// 当收到鼠标点击/移动/滚轮等即时输入时在主线程回调，立刻唤醒高帧率并推帧
    var onUrgentInput: ((_ isClick: Bool) -> Void)?
    /// 前台全屏应用状态翻转时在主线程回调（true=检测到覆盖任一屏幕的普通全屏窗口）
    var onFullscreenChange: ((Bool) -> Void)?

    private var prevMouseCounts: [UInt32] = [0, 0, 0]
    private var prevKeyCount: UInt32 = 0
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

    /// 当全局 NSEvent 鼠标监听已就绪时，独占采用零延迟事件通道，彻底屏蔽存在 >200ms 延迟的 CGEventSource counter；
    /// 仅在全局监听返回 nil 时降级使用 counter 差值兜底。
    static func resolveClickCount(hasGlobalMonitor: Bool, eventClicks: Int, counterDelta: Int) -> Int {
        hasGlobalMonitor ? eventClicks : counterDelta
    }

    private var eventDedup: [EventDeduplicator] = [EventDeduplicator(), EventDeduplicator(), EventDeduplicator()]
    private var hasGlobalClickMonitor = false
    private var eventClicks: [Int] = [0, 0, 0]
    private var pendingScroll: Float = 0
    private var lastMoveWakeTime: CFTimeInterval = 0
    private let traceClicks = ProcessInfo.processInfo.environment["CATCURSOR_TRACE_CLICKS"] == "1"

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    private let pollQueue = DispatchQueue(label: "catcursor.slowpoll", qos: .utility)
    private let volumeWatcher = SystemVolumeWatcher()
    private var pollTimer: DispatchSourceTimer?
    private var stateLock = os_unfair_lock()
    private var sharedLastVolume: Float?
    private var sharedPendingVolume: Float?
    private var sharedMenuOpen = false
    private var sharedFullscreenActive = false
    private var sharedFullscreenCheckEnabled = false
    private var sharedScreenSizes: [CGSize] = []
    private var sharedLastActivityUptime: CFTimeInterval = 0
    private var lastActivityWriteUptime: CFTimeInterval = 0
    private var idlePollTick = 0
    private static let ignoredFullscreenOwners: Set<String> = ["Window Server", "Dock", "Finder", "Wallpaper", "Control Center"]
    private let myPID = ProcessInfo.processInfo.processIdentifier
    private var lastTrackTyping = true

    /// 智能窗口列表轮询门控：闲置且无菜单时未开全屏避让直接 0 次 WindowServer IPC，开全屏则降频至每 2.25s（切换应用立即触发）
    static func shouldQueryWindowList(idleSeconds: Double, checkFullscreen: Bool, menuCurrentlyOpen: Bool, idleTick: Int) -> Bool {
        if idleSeconds > 2.5 && !menuCurrentlyOpen {
            return checkFullscreen ? (idleTick % 3 == 0) : false
        }
        return true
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

    /// 供测试与本地监听复用：判断窗口是否属于应忽略的普通应用窗口（如设置面板）
    static func shouldIgnoreLocalEvent(windowLevelRaw: Int?) -> Bool {
        guard let level = windowLevelRaw else { return false }
        return level < 2000
    }

    private var busyUntil: CFTimeInterval = 0
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        prevMouseCounts = readMouseCounts()
        prevKeyCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        eventDedup = [EventDeduplicator(), EventDeduplicator(), EventDeduplicator()]
        eventClicks = [0, 0, 0]
        hasGlobalClickMonitor = false
        pendingScroll = 0

        os_unfair_lock_lock(&stateLock)
        sharedLastVolume = SystemVolumeReader.read()
        sharedPendingVolume = nil
        sharedMenuOpen = false
        sharedFullscreenActive = false
        sharedLastActivityUptime = ProcessInfo.processInfo.systemUptime
        lastActivityWriteUptime = sharedLastActivityUptime
        idlePollTick = 0
        os_unfair_lock_unlock(&stateLock)

        // 优先启用 CoreAudio 事件监听（0 次轮询 RPC，调节音量 <10ms 即时触发喵叫）
        volumeWatcher.start(queue: pollQueue) { [weak self] newVol in
            guard let self else { return }
            os_unfair_lock_lock(&self.stateLock)
            if let old = self.sharedLastVolume, abs(old - newVol) > 0.004 {
                self.sharedPendingVolume = newVol
            }
            self.sharedLastVolume = newVol
            os_unfair_lock_unlock(&self.stateLock)
        }

        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        // 降频至 0.75s，降低多窗口场景下 CGWindowListCopyWindowInfo 对 WindowServer 的锁竞争
        timer.schedule(deadline: .now() + 0.05, repeating: 0.75)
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
            // 设置面板等普通层级窗口内的滚轮操作不触发桌面猫咪翻滚
            if let win = ev.window, win.level.rawValue < 2000 {
                return ev
            }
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
            guard self.eventDedup[idx].accept(eventNumber: ev.eventNumber) else {
                if self.traceClicks {
                    print(String(format: "[click-ev] btn=%d num=%ld DUP ignored", idx, ev.eventNumber))
                }
                return
            }
            self.eventClicks[idx] += 1
            if self.traceClicks {
                print(String(format: "[click-ev] btn=%d num=%ld", idx, ev.eventNumber))
            }
            self.notifyUrgent(isClick: true)
        }
        if let gm = NSEvent.addGlobalMonitorForEvents(matching: clickMask, handler: onMouse) {
            hasGlobalClickMonitor = true
            monitors.append(gm)
        }
        if let lm = NSEvent.addLocalMonitorForEvents(matching: clickMask, handler: { ev in
            // 过滤设置面板等普通层级窗口内的鼠标点击，避免点击按钮误触发桌面猫拍爪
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
            self.pollQueue.async { [weak self] in self?.backgroundSlowPoll() }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.markActivity(force: true)
            self.pollQueue.async { [weak self] in self?.backgroundSlowPoll() }
        })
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
        volumeWatcher.stop()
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
        autoreleasepool {
            // 仅当 CoreAudio 事件监听未就绪时才回退轮询音量
            let vol: Float? = volumeWatcher.isWatching ? nil : SystemVolumeReader.read()
            os_unfair_lock_lock(&stateLock)
            let screenSizes = sharedScreenSizes
            let checkFullscreen = sharedFullscreenCheckEnabled
            let wasMenuOpen = sharedMenuOpen
            let lastAct = sharedLastActivityUptime
            os_unfair_lock_unlock(&stateLock)

            let idleSec = ProcessInfo.processInfo.systemUptime - lastAct
            let curTick = idlePollTick
            idlePollTick &+= 1
            let shouldQuery = Self.shouldQueryWindowList(
                idleSeconds: idleSec,
                checkFullscreen: checkFullscreen,
                menuCurrentlyOpen: wasMenuOpen,
                idleTick: curTick
            )

            var isMenu = wasMenuOpen
            var isFullscreen = false
            var queriedWindows = false
            if shouldQuery {
                queriedWindows = true
                isMenu = false
                if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
                    let count = CFArrayGetCount(rawList)
                    let keyLayer = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
                    let keyOwnerPID = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
                    let keyAlpha = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
                    let keyOwnerName = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
                    let keyBounds = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

                    for idx in 0..<count {
                        guard let ptr = CFArrayGetValueAtIndex(rawList, idx) else { continue }
                        let dict = unsafeBitCast(ptr, to: CFDictionary.self)
                        var layerNum: Int = -1
                        if let lPtr = CFDictionaryGetValue(dict, keyLayer) {
                            CFNumberGetValue(unsafeBitCast(lPtr, to: CFNumber.self), .intType, &layerNum)
                        }
                        if layerNum == 101 {
                            isMenu = true
                            if !checkFullscreen { break }
                            continue
                        }
                        if checkFullscreen && !isFullscreen && layerNum == 0 && !screenSizes.isEmpty {
                            if let pPtr = CFDictionaryGetValue(dict, keyOwnerPID) {
                                var pid: pid_t = 0
                                CFNumberGetValue(unsafeBitCast(pPtr, to: CFNumber.self), .sInt32Type, &pid)
                                if pid == myPID { continue }
                            }
                            if let aPtr = CFDictionaryGetValue(dict, keyAlpha) {
                                var alpha: Double = 1.0
                                CFNumberGetValue(unsafeBitCast(aPtr, to: CFNumber.self), .doubleType, &alpha)
                                if alpha <= 0.9 { continue }
                            }
                            if let nPtr = CFDictionaryGetValue(dict, keyOwnerName) {
                                let owner = unsafeBitCast(nPtr, to: CFString.self) as String
                                if Self.ignoredFullscreenOwners.contains(owner) { continue }
                            }
                            if let bPtr = CFDictionaryGetValue(dict, keyBounds) {
                                let bDict = unsafeBitCast(bPtr, to: CFDictionary.self)
                                if let rect = CGRect(dictionaryRepresentation: bDict),
                                   screenSizes.contains(where: { abs(rect.width - $0.width) <= 2.0 && abs(rect.height - $0.height) <= 2.0 }) {
                                    isFullscreen = true
                                }
                            }
                        }
                    }
                }
            }

            var fullscreenChanged: Bool?
            os_unfair_lock_lock(&stateLock)
            if let v = vol {
                if let old = sharedLastVolume, abs(old - v) > 0.004 {
                    sharedPendingVolume = v
                }
                sharedLastVolume = v
            }
            if queriedWindows {
                sharedMenuOpen = isMenu
                if checkFullscreen && isFullscreen != sharedFullscreenActive {
                    sharedFullscreenActive = isFullscreen
                    fullscreenChanged = isFullscreen
                }
            }
            os_unfair_lock_unlock(&stateLock)

            if let flag = fullscreenChanged {
                DispatchQueue.main.async { [weak self] in
                    self?.onFullscreenChange?(flag)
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

        // 全局 NSEvent 监听就绪时独占点击通道（省掉每秒 ~360 次 IPC 并彻底避免延迟 >200ms 的 counter 误触发）
        var emitted = [0, 0, 0]
        if hasGlobalClickMonitor {
            for i in 0..<3 {
                emitted[i] = Self.resolveClickCount(hasGlobalMonitor: true, eventClicks: eventClicks[i], counterDelta: 0)
            }
        } else {
            let mc = readMouseCounts()
            for i in 0..<3 {
                let raw = mc[i] &- prevMouseCounts[i]
                let cDelta = raw <= 16 ? Int(raw) : 0
                emitted[i] = Self.resolveClickCount(hasGlobalMonitor: false, eventClicks: eventClicks[i], counterDelta: cDelta)
            }
            prevMouseCounts = mc
        }
        if traceClicks && (emitted[0] > 0 || emitted[1] > 0 || emitted[2] > 0) {
            print(String(format: "[click-sample] global=%d out=[%d,%d,%d]", hasGlobalClickMonitor ? 1 : 0, emitted[0], emitted[1], emitted[2]))
        }
        eventClicks = [0, 0, 0]
        s.leftClicks = emitted[0]
        s.rightClicks = emitted[1]
        s.otherClicks = emitted[2]

        if trackTyping {
            let kc = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
            if !lastTrackTyping {
                // 从关闭切回开启时同步基线，避免把历史敲击数一次性算作打字
                s.keyPresses = 0
            } else {
                s.keyPresses = Int(kc &- prevKeyCount)
            }
            prevKeyCount = kc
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

        s.systemBusy = CACurrentMediaTime() < busyUntil
        return s
    }
}
