import CoreAudio
import Foundation
import os

/// CoreAudio 读取默认输出设备主音量（免权限，优先 `'vmvc'`，回退 `VolumeScalar` 主/左右声道兼容外接设备；仅在后台 utility 队列调用）
enum SystemVolumeReader {
    fileprivate static let defaultDeviceAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    fileprivate static let virtualMainVolumeAddr = AudioObjectPropertyAddress(
        mSelector: AudioObjectPropertySelector(0x766D7663), // 'vmvc'
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    fileprivate static let scalarMainAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyVolumeScalar,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )
    fileprivate static let scalarLeftAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyVolumeScalar,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: 1
    )
    fileprivate static let scalarRightAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyVolumeScalar,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: 2
    )
    fileprivate static let muteAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func readFloat(_ dev: AudioDeviceID, address: AudioObjectPropertyAddress) -> Float? {
        var addr = address
        var vol: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &vol) == noErr, vol.isFinite else {
            return nil
        }
        return vol
    }

    static func read() -> Float? {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = defaultDeviceAddr
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr,
              dev != 0 else {
            return nil
        }
        let vol: Float?
        if let vMain = readFloat(dev, address: virtualMainVolumeAddr) {
            vol = vMain
        } else if let sMain = readFloat(dev, address: scalarMainAddr) {
            vol = sMain
        } else {
            let l = readFloat(dev, address: scalarLeftAddr)
            let r = readFloat(dev, address: scalarRightAddr)
            if let l, let r {
                vol = max(l, r)
            } else {
                vol = l ?? r
            }
        }
        guard let resolvedVol = vol else { return nil }
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        var mAddr = muteAddr
        if AudioObjectGetPropertyData(dev, &mAddr, 0, nil, &size, &muted) == noErr, muted == 1 {
            return 0
        }
        return resolvedVol
    }
}

/// CoreAudio C 函数指针监听器（彻底消除 Swift Block 每次 `_Block_copy` 导致 Remove 永久失败泄漏，stop 全异步零主线程 IPC）
final class SystemVolumeWatcher {
    private final class WeakBox {
        weak var value: SystemVolumeWatcher?
        let queue: DispatchQueue
        init(_ value: SystemVolumeWatcher, queue: DispatchQueue) {
            self.value = value
            self.queue = queue
        }
    }

    private struct RegistryState {
        var nextToken: UInt = 1
        var boxes: [UInt: WeakBox] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: RegistryState())

    private static let defaultDeviceAddr = SystemVolumeReader.defaultDeviceAddr
    private static let muteAddr = SystemVolumeReader.muteAddr

    private static let defaultDeviceProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let ptr = clientData else { return noErr }
        let token = UInt(bitPattern: ptr)
        guard let box = registry.withLock({ $0.boxes[token] }) else { return noErr }
        box.queue.async { [weak watcher = box.value] in
            watcher?.handleDefaultDeviceChangedOnQueue(expectedToken: token)
        }
        return noErr
    }

    private static let volumeProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let ptr = clientData else { return noErr }
        let token = UInt(bitPattern: ptr)
        guard let box = registry.withLock({ $0.boxes[token] }) else { return noErr }
        box.queue.async { [weak watcher = box.value] in
            watcher?.handleVolumeChangedOnQueue(expectedToken: token)
        }
        return noErr
    }

    private struct CleanupInfo {
        let token: UInt
        let queue: DispatchQueue?
        let dev: AudioDeviceID
        let rmSys: Bool
        let volAddrs: [AudioObjectPropertyAddress]
        let rmMute: Bool
    }

    private struct WatcherState {
        var token: UInt = 0
        var listenQueue: DispatchQueue?
        var onDeviceBaseline: ((Float?) -> Void)?
        var onChange: ((Float) -> Void)?
        var watchedDevice: AudioDeviceID = 0
        var hasSystemListener = false
        var watchedVolumeAddrs: [AudioObjectPropertyAddress] = []
        var hasMuteListener = false
        var isWatching = false
    }

    /// 按与 `SystemVolumeReader.read()` 一致的回退顺序挑选设备真正支持的音量属性
    static func selectVolumeAddresses(hasProperty: (AudioObjectPropertyAddress) -> Bool) -> [AudioObjectPropertyAddress] {
        if hasProperty(SystemVolumeReader.virtualMainVolumeAddr) {
            return [SystemVolumeReader.virtualMainVolumeAddr]
        }
        if hasProperty(SystemVolumeReader.scalarMainAddr) {
            return [SystemVolumeReader.scalarMainAddr]
        }
        var channels: [AudioObjectPropertyAddress] = []
        if hasProperty(SystemVolumeReader.scalarLeftAddr) {
            channels.append(SystemVolumeReader.scalarLeftAddr)
        }
        if hasProperty(SystemVolumeReader.scalarRightAddr) {
            channels.append(SystemVolumeReader.scalarRightAddr)
        }
        return channels
    }

    private let state = OSAllocatedUnfairLock(initialState: WatcherState())

    var isWatching: Bool {
        state.withLock { $0.isWatching }
    }

    /// 供回归测试校验全局 C 回调弱引用表是否零残留
    static var activeRegistryCountForTest: Int {
        registry.withLock { $0.boxes.count }
    }

    deinit {
        stop()
    }

    private static func cleanupPrevious(_ info: CleanupInfo) {
        guard info.token != 0 else { return }
        registry.withLock { _ = $0.boxes.removeValue(forKey: info.token) }

        guard let q = info.queue, (info.rmSys || !info.volAddrs.isEmpty || info.rmMute) else { return }
        let token = info.token
        let dev = info.dev
        let rmSys = info.rmSys
        let volAddrs = info.volAddrs
        let rmMute = info.rmMute
        q.async {
            let clientData = UnsafeMutableRawPointer(bitPattern: token)
            if dev != 0 {
                for addr in volAddrs {
                    var vAddr = addr
                    AudioObjectRemovePropertyListener(dev, &vAddr, volumeProc, clientData)
                }
                if rmMute {
                    var mAddr = muteAddr
                    AudioObjectRemovePropertyListener(dev, &mAddr, volumeProc, clientData)
                }
            }
            if rmSys {
                var sAddr = defaultDeviceAddr
                AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &sAddr, defaultDeviceProc, clientData)
            }
        }
    }

    func start(
        queue: DispatchQueue,
        onDeviceBaseline: ((Float?) -> Void)? = nil,
        onChange: @escaping (Float) -> Void
    ) {
        let token: UInt = Self.registry.withLock { reg in
            let t = reg.nextToken
            reg.nextToken &+= 1
            if reg.nextToken == 0 { reg.nextToken = 1 }
            reg.boxes[t] = WeakBox(self, queue: queue)
            return t
        }

        // 单次原子交换旧状态，避免并发 start() 相互覆盖导致旧 token 残留全局注册表
        let oldInfo = state.withLock { st -> CleanupInfo in
            let prev = CleanupInfo(
                token: st.token,
                queue: st.listenQueue,
                dev: st.watchedDevice,
                rmSys: st.hasSystemListener,
                volAddrs: st.watchedVolumeAddrs,
                rmMute: st.hasMuteListener
            )
            st.token = token
            st.listenQueue = queue
            st.onDeviceBaseline = onDeviceBaseline
            st.onChange = onChange
            st.watchedDevice = 0
            st.hasSystemListener = false
            st.watchedVolumeAddrs = []
            st.hasMuteListener = false
            st.isWatching = false
            return prev
        }
        Self.cleanupPrevious(oldInfo)

        queue.async { [weak self] in
            guard let self else {
                Self.registry.withLock { _ = $0.boxes.removeValue(forKey: token) }
                return
            }
            guard self.state.withLock({ $0.token == token }) else { return }

            var addr = Self.defaultDeviceAddr
            let clientData = UnsafeMutableRawPointer(bitPattern: token)
            let status = AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &addr, Self.defaultDeviceProc, clientData)
            guard status == noErr else {
                Self.registry.withLock { _ = $0.boxes.removeValue(forKey: token) }
                self.state.withLock { st in
                    if st.token == token {
                        st.token = 0
                        st.listenQueue = nil
                        st.onDeviceBaseline = nil
                        st.onChange = nil
                    }
                }
                return
            }

            let stillValid = self.state.withLock { st -> Bool in
                guard st.token == token else { return false }
                st.hasSystemListener = true
                return true
            }
            if !stillValid {
                var rmAddr = Self.defaultDeviceAddr
                AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &rmAddr, Self.defaultDeviceProc, clientData)
                Self.registry.withLock { _ = $0.boxes.removeValue(forKey: token) }
                return
            }

            self.rebindDefaultDeviceOnQueue(expectedToken: token)
        }
    }

    @discardableResult
    func rebindForTest() -> Bool {
        let (token, q) = state.withLock { ($0.token, $0.listenQueue) }
        guard token != 0, let q else { return false }
        return q.sync {
            rebindDefaultDeviceOnQueue(expectedToken: token)
        }
    }

    private func handleDefaultDeviceChangedOnQueue(expectedToken token: UInt) {
        rebindDefaultDeviceOnQueue(expectedToken: token)
        let baselineCb = state.withLock { st -> ((Float?) -> Void)? in
            guard st.token == token else { return nil }
            return st.onDeviceBaseline
        }
        // 切换默认音频输出设备后静默同步基线音量，防止首次调低被误判为调高
        baselineCb?(SystemVolumeReader.read())
    }

    private func handleVolumeChangedOnQueue(expectedToken token: UInt) {
        let cb = state.withLock { st -> ((Float) -> Void)? in
            guard st.token == token else { return nil }
            return st.onChange
        }
        guard let cb, let v = SystemVolumeReader.read() else { return }
        cb(v)
    }

    @discardableResult
    private func rebindDefaultDeviceOnQueue(expectedToken token: UInt) -> Bool {
        let snapshot: (oldDev: AudioDeviceID, volAddrs: [AudioObjectPropertyAddress], rmMute: Bool)? = state.withLock { st in
            guard st.token == token else { return nil }
            let res = (st.watchedDevice, st.watchedVolumeAddrs, st.hasMuteListener)
            st.watchedDevice = 0
            st.watchedVolumeAddrs = []
            st.hasMuteListener = false
            st.isWatching = false
            return res
        }
        guard let snap = snapshot else { return false }
        let clientData = UnsafeMutableRawPointer(bitPattern: token)

        if snap.oldDev != 0 {
            for addr in snap.volAddrs {
                var vAddr = addr
                AudioObjectRemovePropertyListener(snap.oldDev, &vAddr, Self.volumeProc, clientData)
            }
            if snap.rmMute {
                var mAddr = Self.muteAddr
                AudioObjectRemovePropertyListener(snap.oldDev, &mAddr, Self.volumeProc, clientData)
            }
        }

        var newDev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = Self.defaultDeviceAddr
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &newDev) == noErr,
              newDev != 0 else {
            return false
        }

        // CoreAudio 对不存在的属性调用 AddPropertyListener 仍可能返回 noErr，必须先以 HasProperty 守卫
        let candidateVolAddrs = Self.selectVolumeAddresses { candidate in
            var a = candidate
            return AudioObjectHasProperty(newDev, &a)
        }
        var boundVolAddrs: [AudioObjectPropertyAddress] = []
        for addr in candidateVolAddrs {
            var a = addr
            if AudioObjectAddPropertyListener(newDev, &a, Self.volumeProc, clientData) == noErr {
                boundVolAddrs.append(addr)
            }
        }
        var mAddr = Self.muteAddr
        let hasMute = AudioObjectHasProperty(newDev, &mAddr)
        let mOK = hasMute && (AudioObjectAddPropertyListener(newDev, &mAddr, Self.volumeProc, clientData) == noErr)
        guard !boundVolAddrs.isEmpty || mOK else { return false }

        let boundDev = newDev
        let committedVolAddrs = boundVolAddrs
        let committed = state.withLock { st -> Bool in
            guard st.token == token else { return false }
            st.watchedDevice = boundDev
            st.watchedVolumeAddrs = committedVolAddrs
            st.hasMuteListener = mOK
            st.isWatching = true
            return true
        }
        if committed { return true }

        // 并发 stop()/start() 已替换 token，立刻移除刚挂上的 C 监听器
        for addr in committedVolAddrs {
            var rmV = addr
            AudioObjectRemovePropertyListener(newDev, &rmV, Self.volumeProc, clientData)
        }
        if mOK {
            var rmM = Self.muteAddr
            AudioObjectRemovePropertyListener(newDev, &rmM, Self.volumeProc, clientData)
        }
        return false
    }

    /// 主线程零 CoreAudio IPC：锁内清空状态后，统一摘除注册表与异步移除旧 C 监听器
    func stop() {
        let cleanup = state.withLock { st -> CleanupInfo in
            let info = CleanupInfo(
                token: st.token,
                queue: st.listenQueue,
                dev: st.watchedDevice,
                rmSys: st.hasSystemListener,
                volAddrs: st.watchedVolumeAddrs,
                rmMute: st.hasMuteListener
            )
            st.token = 0
            st.listenQueue = nil
            st.onDeviceBaseline = nil
            st.onChange = nil
            st.watchedDevice = 0
            st.hasSystemListener = false
            st.watchedVolumeAddrs = []
            st.hasMuteListener = false
            st.isWatching = false
            return info
        }
        Self.cleanupPrevious(cleanup)
    }
}
