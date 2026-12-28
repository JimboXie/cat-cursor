import CoreAudio
import Foundation
import os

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
        let rmVol: Bool
        let rmMute: Bool
    }

    private struct WatcherState {
        var token: UInt = 0
        var listenQueue: DispatchQueue?
        var onChange: ((Float) -> Void)?
        var watchedDevice: AudioDeviceID = 0
        var hasSystemListener = false
        var hasVolumeListener = false
        var hasMuteListener = false
        var isWatching = false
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

        guard let q = info.queue, (info.rmSys || info.rmVol || info.rmMute) else { return }
        let token = info.token
        let dev = info.dev
        let rmSys = info.rmSys
        let rmVol = info.rmVol
        let rmMute = info.rmMute
        q.async {
            let clientData = UnsafeMutableRawPointer(bitPattern: token)
            if dev != 0 {
                if rmVol {
                    var vAddr = volumeAddr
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

    func start(queue: DispatchQueue, onChange: @escaping (Float) -> Void) {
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
                rmVol: st.hasVolumeListener,
                rmMute: st.hasMuteListener
            )
            st.token = token
            st.listenQueue = queue
            st.onChange = onChange
            st.watchedDevice = 0
            st.hasSystemListener = false
            st.hasVolumeListener = false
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
        let snapshot: (oldDev: AudioDeviceID, rmVol: Bool, rmMute: Bool)? = state.withLock { st in
            guard st.token == token else { return nil }
            let res = (st.watchedDevice, st.hasVolumeListener, st.hasMuteListener)
            st.watchedDevice = 0
            st.hasVolumeListener = false
            st.hasMuteListener = false
            st.isWatching = false
            return res
        }
        guard let snap = snapshot else { return false }
        let clientData = UnsafeMutableRawPointer(bitPattern: token)

        if snap.oldDev != 0 {
            if snap.rmVol {
                var vAddr = Self.volumeAddr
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

        var vAddr = Self.volumeAddr
        let vOK = (AudioObjectAddPropertyListener(newDev, &vAddr, Self.volumeProc, clientData) == noErr)
        var mAddr = Self.muteAddr
        let mOK = (AudioObjectAddPropertyListener(newDev, &mAddr, Self.volumeProc, clientData) == noErr)
        guard vOK || mOK else { return false }

        let boundDev = newDev
        let committed = state.withLock { st -> Bool in
            guard st.token == token else { return false }
            st.watchedDevice = boundDev
            st.hasVolumeListener = vOK
            st.hasMuteListener = mOK
            st.isWatching = true
            return true
        }
        if committed { return true }

        // 并发 stop()/start() 已替换 token，立刻移除刚挂上的 C 监听器
        if vOK {
            var rmV = Self.volumeAddr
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
                rmVol: st.hasVolumeListener,
                rmMute: st.hasMuteListener
            )
            st.token = 0
            st.listenQueue = nil
            st.onChange = nil
            st.watchedDevice = 0
            st.hasSystemListener = false
            st.hasVolumeListener = false
            st.hasMuteListener = false
            st.isWatching = false
            return info
        }
        Self.cleanupPrevious(cleanup)
    }
}
