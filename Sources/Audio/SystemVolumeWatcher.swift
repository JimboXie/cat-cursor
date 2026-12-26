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

/// CoreAudio 事件驱动默认输出音量监听器（os_unfair_lock + 代际号隔离，所有重绑均在串行队列执行）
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

    /// 异步启动监听：初始 `rebindDefaultDevice` 与后续切换均派发至串行 `queue`，零主线程 CoreAudio 阻塞与并发重入
    func start(queue: DispatchQueue, onChange: @escaping (Float) -> Void) {
        stop()

        os_unfair_lock_lock(&lock)
        generation &+= 1
        let gen = generation
        listenQueue = queue
        self.onChange = onChange
        os_unfair_lock_unlock(&lock)

        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.rebindDefaultDeviceOnQueue(expectedGen: gen)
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

        queue.async { [weak self] in
            guard let self else { return }
            os_unfair_lock_lock(&self.lock)
            guard self.generation == gen else {
                os_unfair_lock_unlock(&self.lock)
                return
            }
            os_unfair_lock_unlock(&self.lock)

            var addr = Self.defaultDeviceAddr
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, devBlock)
            guard status == noErr else {
                os_unfair_lock_lock(&self.lock)
                if self.generation == gen {
                    self.listenQueue = nil
                    self.onChange = nil
                }
                os_unfair_lock_unlock(&self.lock)
                return
            }

            os_unfair_lock_lock(&self.lock)
            if self.generation != gen {
                os_unfair_lock_unlock(&self.lock)
                var rmAddr = Self.defaultDeviceAddr
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &rmAddr, queue, devBlock)
                return
            }
            self.deviceListBlock = devBlock
            self.volumeBlock = volBlock
            os_unfair_lock_unlock(&self.lock)

            self.rebindDefaultDeviceOnQueue(expectedGen: gen)
        }
    }

    /// 供回归测试同步触发重绑验证代际安全
    @discardableResult
    func rebindForTest() -> Bool {
        os_unfair_lock_lock(&lock)
        let gen = generation
        let q = listenQueue
        os_unfair_lock_unlock(&lock)
        guard let q else { return false }
        return q.sync {
            rebindDefaultDeviceOnQueue(expectedGen: gen)
        }
    }

    /// 仅在串行 `listenQueue` 上调用，消除同代际并发重入与持锁 IPC
    @discardableResult
    private func rebindDefaultDeviceOnQueue(expectedGen gen: UInt64) -> Bool {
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

        // 若并发 stop() 或新一轮 start() 已推进代际号，立刻清理刚刚挂载的监听器防泄露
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
