import AVFoundation
import Foundation

/// 设置页试听音效枚举（对应全部 14 段猫/共用音频）
enum SoundPreviewKind: Equatable {
    case meowLoud, meowSoft, pat, pats, purr, roll, sleep, rub, drop, fall
}

/// 14 段内置音效引擎（无 Preferences 反向依赖、无冗余 masterMixer、直连切片解码、三段式 1.5s pause / 10s stop / 60s teardown）
final class SoundEngine {
    static let shared = SoundEngine(initialConfig: Preferences.shared.audioSnapshot)

    private struct ManifestFile: Decodable {
        let sounds: [String: SoundMeta]
    }

    private struct SoundMeta: Decodable {
        let file: String
        let loopStart: Double?
        let loopDuration: Double?
    }

    private struct ShortSlot {
        let player: AVAudioPlayerNode
        let speed: AVAudioUnitVarispeed
        var playToken: UInt64 = 0
    }

    private let queue = DispatchQueue(label: "catcursor.sound", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var loopPlayer: AVAudioPlayerNode?
    private var loopVarispeed: AVAudioUnitVarispeed?
    private let monoFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 22050.0, channels: 1)

    private var shortNodes: [ShortSlot] = []
    private var shortIdx = 0
    private var nextPlayToken: UInt64 = 1
    private var activeFallSlotIdx: Int?
    private var activeFallToken: UInt64 = 0

    private var activeLoopKey: String?
    private var loopPlaying = false
    private var loopTargetGain: Float = 0
    private var loopCurrentGain: Float = 0
    private var loopFadeSpeed: Float = 4.0

    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var loopBuffers: [String: AVAudioPCMBuffer] = [:]
    private var meta: [String: SoundMeta] = [:]
    private var lastPlayedAt: [String: TimeInterval] = [:]

    private static let loopKeys: Set<String> = ["purr", "roll", "sleep"]
    private static let residentKeys: Set<String> = ["pat", "pats"]

    private var isSetup = false
    private var engineNeedsStop = false
    private var shortActiveUntil: TimeInterval = 0
    private var lastActivityTime: TimeInterval = 0
    private var sleepEnteredAt: TimeInterval = 0
    private var meowIndex = 0
    private var idleTimer: DispatchSourceTimer?
    private var timerRunning = false
    private var teardownWork: DispatchWorkItem?
    private var restoreVolumeWork: DispatchWorkItem?
    private var cfgSoundEnabled: Bool
    private var cfgVolume: Float
    private var previewStopWork: DispatchWorkItem?
    private var previewOnFinish: (() -> Void)?
    private var previewLoopActive = false
    private var previewMeowCursor = 0
    private var configObserver: NSObjectProtocol?

    init(initialConfig: AudioSettingsSnapshot = AudioSettingsSnapshot(soundEnabled: true, volume: 0.8)) {
        self.cfgSoundEnabled = initialConfig.soundEnabled
        self.cfgVolume = CatMath.clamp(initialConfig.volume, 0.0, 1.0)
        loadManifest()
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        teardownWork?.cancel()
        restoreVolumeWork?.cancel()
        if let t = idleTimer {
            if !timerRunning { t.resume() }
            t.cancel()
        }
    }

    private func loadManifest() {
        guard let url = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: "Sounds"),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode(ManifestFile.self, from: data) else {
            return
        }
        meta = parsed.sounds
    }

    private func desiredOutputVolumeLocked() -> Float {
        if previewStopWork != nil || previewLoopActive {
            return max(0.4, cfgVolume)
        }
        return cfgSoundEnabled ? cfgVolume : 0
    }

    private func ensureSetupLocked() {
        guard !isSetup, let fmt = monoFormat else { return }
        isSetup = true

        let eng = AVAudioEngine()
        let lp = AVAudioPlayerNode()
        let lv = AVAudioUnitVarispeed()
        self.engine = eng
        self.loopPlayer = lp
        self.loopVarispeed = lv

        // 删除多余 masterMixer，短音与循环音直接连接 mainMixerNode
        for _ in 0..<2 {
            let p = AVAudioPlayerNode()
            let v = AVAudioUnitVarispeed()
            eng.attach(p); eng.attach(v)
            eng.connect(p, to: v, format: fmt)
            eng.connect(v, to: eng.mainMixerNode, format: fmt)
            shortNodes.append(ShortSlot(player: p, speed: v))
        }

        eng.attach(lp); eng.attach(lv)
        eng.connect(lp, to: lv, format: fmt)
        eng.connect(lv, to: eng.mainMixerNode, format: fmt)
        lp.volume = 0

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.setEventHandler { [weak self] in self?.tickLocked() }
        idleTimer = t
        timerRunning = false

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.isSetup else { return }
                self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: true)
                self.stopAllNodesLocked()
                self.engineNeedsStop = false
                // 无论是否处于 pause 态，配置变更后均强制 stop 并释放非常驻缓存
                self.engine?.stop()
                self.evictNonResidentCachesLocked()
                self.suspendTimerIfNeededLocked()
            }
        }
    }

    /// 彻底卸载 AVAudioEngine 与全部 AudioUnit 节点（释放 ~0.8~2.0 MB 常驻内存）
    private func teardownEngineLocked() {
        teardownWork?.cancel()
        teardownWork = nil
        restoreVolumeWork?.cancel()
        restoreVolumeWork = nil
        finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: false)
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
            configObserver = nil
        }
        stopAllNodesLocked()
        if let eng = engine {
            eng.stop()
            eng.reset()
        }
        engine = nil
        loopPlayer = nil
        loopVarispeed = nil
        shortNodes.removeAll(keepingCapacity: false)
        activeFallSlotIdx = nil
        activeFallToken = 0
        isSetup = false
        engineNeedsStop = false
        evictNonResidentCachesLocked(includeResident: true)
        suspendTimerIfNeededLocked()
        if let t = idleTimer {
            if !timerRunning { t.resume() }
            t.cancel()
            idleTimer = nil
            timerRunning = false
        }
    }

    private func scheduleDeferredTeardownLocked(after seconds: TimeInterval = 50.0) {
        teardownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.isSetup, !self.loopPlaying, !self.previewLoopActive, self.previewStopWork == nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= self.shortActiveUntil, (now - self.lastActivityTime) >= 10.0 else { return }
            self.teardownEngineLocked()
        }
        teardownWork = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func resumeTimerIfNeededLocked() {
        guard let t = idleTimer, !timerRunning else { return }
        t.schedule(deadline: .now() + 0.05, repeating: 0.05)
        t.resume()
        timerRunning = true
    }

    private func suspendTimerIfNeededLocked() {
        guard let t = idleTimer, timerRunning else { return }
        t.suspend()
        timerRunning = false
    }

    private func startEngineIfNeededLocked() -> Bool {
        teardownWork?.cancel()
        teardownWork = nil
        restoreVolumeWork?.cancel()
        restoreVolumeWork = nil
        ensureSetupLocked()
        guard let eng = engine else { return false }
        eng.mainMixerNode.outputVolume = desiredOutputVolumeLocked()
        if !eng.isRunning {
            do {
                try eng.start()
            } catch {
                return false
            }
        }
        guard eng.isRunning else { return false }
        engineNeedsStop = true
        lastActivityTime = ProcessInfo.processInfo.systemUptime
        resumeTimerIfNeededLocked()
        return true
    }

    /// 置于 scheduleBuffer 之后、`play()` 紧前一行，最小化热插拔异常窗口并确保唤醒定时器
    private func ensureEngineRunningBeforePlayLocked() -> Bool {
        guard isSetup, let eng = engine else { return false }
        if !eng.isRunning {
            do {
                try eng.start()
            } catch {
                return false
            }
        }
        guard eng.isRunning else { return false }
        engineNeedsStop = true
        lastActivityTime = ProcessInfo.processInfo.systemUptime
        resumeTimerIfNeededLocked()
        return true
    }

    private func stopAllNodesLocked() {
        guard isSetup else { return }
        loopPlayer?.stop()
        loopPlaying = false
        activeLoopKey = nil
        loopTargetGain = 0
        loopCurrentGain = 0
        for i in shortNodes.indices {
            shortNodes[i].player.stop()
            shortNodes[i].playToken = 0
        }
        shortActiveUntil = 0
        activeFallSlotIdx = nil
        activeFallToken = 0
    }

    private func finishPreviewStateLocked(stopLoop: Bool, stopShorts: Bool, restoreVolume: Bool) {
        previewStopWork?.cancel()
        previewStopWork = nil
        let hadPreviewLoop = previewLoopActive
        previewLoopActive = false
        if (stopLoop || hadPreviewLoop), isSetup {
            loopPlayer?.stop()
            loopPlaying = false
            activeLoopKey = nil
            loopTargetGain = 0
            loopCurrentGain = 0
        }
        if stopShorts, isSetup {
            for i in shortNodes.indices {
                shortNodes[i].player.stop()
                shortNodes[i].playToken = 0
            }
            shortActiveUntil = 0
        }
        if restoreVolume, isSetup {
            engine?.mainMixerNode.outputVolume = cfgSoundEnabled ? cfgVolume : 0
        }
        if let cb = previewOnFinish {
            previewOnFinish = nil
            DispatchQueue.main.async(execute: cb)
        }
    }

    private func convertBufferToMonoLocked(_ srcBuf: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let fmt = monoFormat else { return nil }
        if srcBuf.format.sampleRate == fmt.sampleRate && srcBuf.format.channelCount == fmt.channelCount {
            return srcBuf
        }
        guard let converter = AVAudioConverter(from: srcBuf.format, to: fmt) else {
            return nil
        }
        let ratio = fmt.sampleRate / max(1.0, srcBuf.format.sampleRate)
        let dstCap = AVAudioFrameCount(ceil(Double(srcBuf.frameLength) * ratio)) + 64
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: dstCap) else {
            return nil
        }
        var consumed = false
        var err: NSError?
        converter.convert(to: dstBuf, error: &err) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuf
        }
        guard err == nil, dstBuf.frameLength > 0 else { return nil }
        return dstBuf
    }

    private func decodeToMonoLocked(_ key: String, sliceRange: (start: Double, duration: Double)? = nil) -> AVAudioPCMBuffer? {
        autoreleasepool {
            guard let info = meta[key] else { return nil }
            let name = (info.file as NSString).deletingPathExtension
            let ext = (info.file as NSString).pathExtension
            guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Sounds"),
                  let file = try? AVAudioFile(forReading: url) else {
                return nil
            }
            let totalFrames = AVAudioFramePosition(file.length)
            guard totalFrames > 0 else { return nil }

            let readStart: AVAudioFramePosition
            let readCount: AVAudioFrameCount
            if let sr = sliceRange {
                let fileRate = file.processingFormat.sampleRate
                readStart = min(max(0, AVAudioFramePosition(sr.start * fileRate)), totalFrames - 1)
                let desired = AVAudioFramePosition(sr.duration * fileRate)
                readCount = AVAudioFrameCount(max(128, min(desired, totalFrames - readStart)))
            } else {
                readStart = 0
                readCount = AVAudioFrameCount(totalFrames)
            }
            file.framePosition = readStart
            guard let srcBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: readCount) else {
                return nil
            }
            do {
                try file.read(into: srcBuf, frameCount: readCount)
            } catch {
                return nil
            }
            guard srcBuf.frameLength > 0 else { return nil }
            return convertBufferToMonoLocked(srcBuf)
        }
    }

    private func loadBufferLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = buffers[key] { return cached }
        guard let buf = decodeToMonoLocked(key) else { return nil }
        buffers[key] = buf
        return buf
    }

    /// 按 manifest 区间直接从 AVAudioFile 定位读取切片并单次重采样，降低瞬时解码峰值 ~1.0~1.5 MB
    private func loadLoopBufferLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = loopBuffers[key] { return cached }
        guard let info = meta[key] else { return nil }
        let slice: (Double, Double)? = (info.loopStart != nil && info.loopDuration != nil)
            ? (info.loopStart ?? 0, info.loopDuration ?? 0)
            : nil
        guard let buf = decodeToMonoLocked(key, sliceRange: slice) else { return nil }
        loopBuffers[key] = buf
        return buf
    }

    private func evictNonResidentCachesLocked(includeResident: Bool = false) {
        loopBuffers.removeAll(keepingCapacity: false)
        if includeResident {
            buffers.removeAll(keepingCapacity: false)
        } else {
            for key in Array(buffers.keys) where !Self.residentKeys.contains(key) {
                buffers.removeValue(forKey: key)
            }
        }
    }

    private func playShortLocked(_ key: String, rate: Float = 1.0, vary: Float = 0.1, gain: Float = 1.0, gap: Double = 0.04, group: String? = nil) {
        guard cfgSoundEnabled else { return }
        let checkNow = ProcessInfo.processInfo.systemUptime
        let gKey = group ?? key
        if let last = lastPlayedAt[gKey], checkNow - last < gap { return }
        guard startEngineIfNeededLocked(),
              let buf = loadBufferLocked(key),
              !shortNodes.isEmpty else { return }

        let idx = shortIdx
        shortIdx = (shortIdx + 1) % shortNodes.count
        let token = nextPlayToken
        nextPlayToken &+= 1
        if nextPlayToken == 0 { nextPlayToken = 1 }

        shortNodes[idx].player.stop()
        shortNodes[idx].playToken = token
        let jitter = 1.0 + Float.random(in: -0.5...0.5) * vary
        let actualRate = max(0.5, min(2.0, rate * jitter))
        shortNodes[idx].speed.rate = actualRate
        shortNodes[idx].player.volume = gain
        shortNodes[idx].player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)

        guard ensureEngineRunningBeforePlayLocked() else {
            shortNodes[idx].playToken = 0
            return
        }
        shortNodes[idx].player.play()
        // 冷启动/解码后重新采样时钟，防止刚开播 50ms 即被误判空闲截断
        let playNow = ProcessInfo.processInfo.systemUptime
        let dur = Double(buf.frameLength) / max(1.0, buf.format.sampleRate) / Double(actualRate) + 0.08
        shortActiveUntil = max(shortActiveUntil, playNow + dur)
        lastActivityTime = playNow
        lastPlayedAt[gKey] = playNow
        if key == "fall" {
            activeFallSlotIdx = idx
            activeFallToken = token
        }
    }

    private func setLoopLocked(_ desiredKey: String?, rate: Float = 1.0, fadeIn: Float = 0.35, fadeOut: Float = 0.6) {
        guard let key = desiredKey, cfgSoundEnabled else {
            if loopPlaying {
                loopTargetGain = 0.0
                loopFadeSpeed = 1.0 / max(0.05, fadeOut)
            }
            return
        }

        if loopPlaying && activeLoopKey == key, let lv = loopVarispeed {
            loopTargetGain = 1.0
            loopFadeSpeed = 1.0 / max(0.05, fadeIn)
            lv.rate = max(0.5, min(2.0, rate))
            lastActivityTime = ProcessInfo.processInfo.systemUptime
            return
        }

        guard startEngineIfNeededLocked(),
              let lp = loopPlayer,
              let lv = loopVarispeed,
              let buf = loadLoopBufferLocked(key) else { return }
        lp.stop()
        lv.rate = max(0.5, min(2.0, rate))
        lp.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
        lp.volume = 0.001
        guard ensureEngineRunningBeforePlayLocked() else { return }
        loopCurrentGain = 0.001
        loopTargetGain = 1.0
        loopFadeSpeed = 1.0 / max(0.05, fadeIn)
        activeLoopKey = key
        loopPlaying = true
        lp.play()
        lastActivityTime = ProcessInfo.processInfo.systemUptime
    }

    private func tickLocked() {
        autoreleasepool {
            guard isSetup, let eng = engine else {
                suspendTimerIfNeededLocked()
                return
            }
            let dt: Float = 0.05
            var anyLoopActive = false
            if loopPlaying, let lp = loopPlayer {
                let step = loopFadeSpeed * dt
                if loopCurrentGain < loopTargetGain {
                    loopCurrentGain = min(loopTargetGain, loopCurrentGain + step)
                } else if loopCurrentGain > loopTargetGain {
                    loopCurrentGain = max(loopTargetGain, loopCurrentGain - step)
                }
                lp.volume = loopCurrentGain
                if loopTargetGain <= 0 && loopCurrentGain <= 0.005 {
                    lp.stop()
                    loopPlaying = false
                    activeLoopKey = nil
                    if previewStopWork == nil && !previewLoopActive {
                        eng.mainMixerNode.outputVolume = cfgSoundEnabled ? cfgVolume : 0
                    }
                } else {
                    anyLoopActive = true
                }
            }

            let now = ProcessInfo.processInfo.systemUptime
            if anyLoopActive {
                lastActivityTime = now
                return
            }

            let anyShort = now < shortActiveUntil
            if anyShort || previewLoopActive {
                lastActivityTime = now
                return
            }

            let idleSec = now - lastActivityTime
            if eng.isRunning && idleSec > 1.5 {
                for i in shortNodes.indices {
                    shortNodes[i].player.stop()
                    shortNodes[i].playToken = 0
                }
                shortActiveUntil = 0
                eng.pause()
            }
            if idleSec > 10.0 {
                let hasEvictable = !loopBuffers.isEmpty || buffers.keys.contains(where: { !Self.residentKeys.contains($0) })
                if engineNeedsStop || eng.isRunning || hasEvictable {
                    eng.stop()
                    engineNeedsStop = false
                    evictNonResidentCachesLocked()
                }
                suspendTimerIfNeededLocked()
                scheduleDeferredTeardownLocked(after: 50.0)
            }
        }
    }

    // MARK: - 公开调用接口

    func playMeow(loud: Float, coat: CoatId) {
        queue.async {
            autoreleasepool {
                let loudKeys = ["meow1", "meow2", "meow3", "meow4"]
                let softKeys = ["mew1", "mew2"]
                let key: String
                let gap: Double
                if loud > 0.5 {
                    self.meowIndex = (self.meowIndex + 1 + Int.random(in: 0...1)) % loudKeys.count
                    key = loudKeys[self.meowIndex]
                    gap = 0.7
                } else {
                    key = softKeys.randomElement() ?? "mew1"
                    gap = 0.35
                }
                self.playShortLocked(key, rate: coat.config.playbackRate, vary: 0.1, gain: 1.0, gap: gap, group: "meow")
            }
        }
    }

    func playPaw(_ side: PawSide) {
        queue.async {
            autoreleasepool {
                self.playShortLocked(side == .both ? "pats" : "pat", rate: 1.0, vary: 0.16, gain: 1.0, gap: 0.04)
            }
        }
    }

    func onStateChange(_ next: ClipId, prev: ClipId) {
        queue.async {
            autoreleasepool {
                if next == .stretch {
                    self.playShortLocked("rub", rate: 1.0, vary: 0.1)
                } else if prev == .stretch && next != .spinFall {
                    self.playShortLocked("drop", rate: 1.0, vary: 0.1)
                }
                if next == .spinFall {
                    self.playShortLocked("fall", rate: 1.0, vary: 0.0)
                } else if prev == .spinFall {
                    if let idx = self.activeFallSlotIdx,
                       self.shortNodes.indices.contains(idx),
                       self.shortNodes[idx].playToken == self.activeFallToken {
                        self.shortNodes[idx].player.stop()
                        self.shortNodes[idx].playToken = 0
                    }
                    self.activeFallSlotIdx = nil
                    self.activeFallToken = 0
                }
                if next == .sleep {
                    self.sleepEnteredAt = ProcessInfo.processInfo.systemUptime
                }
            }
        }
    }

    func syncLoops(state: ClipId, coat: CoatId, allowSleepLoop: Bool? = nil) {
        queue.async {
            autoreleasepool {
                if self.previewLoopActive { return }
                let rate = coat.config.playbackRate
                if state == .purr360 {
                    self.setLoopLocked("purr", rate: rate, fadeIn: 0.35, fadeOut: 0.6)
                } else if state == .roll {
                    self.setLoopLocked("roll", rate: 1.0, fadeIn: 0.08, fadeOut: 0.12)
                } else if state == .sleep {
                    let sleepOk = allowSleepLoop ?? ((ProcessInfo.processInfo.systemUptime - self.sleepEnteredAt) < 14.0)
                    if sleepOk {
                        self.setLoopLocked("sleep", rate: rate, fadeIn: 1.2, fadeOut: 1.6)
                    } else {
                        self.setLoopLocked(nil, fadeOut: 1.6)
                    }
                } else {
                    let fadeOut: Float = (self.activeLoopKey == "roll") ? 0.12 : (self.activeLoopKey == "sleep" ? 1.6 : 0.6)
                    self.setLoopLocked(nil, fadeOut: fadeOut)
                }
            }
        }
    }

    func applyConfig(enabled: Bool, volume: Float) {
        let clamped = CatMath.clamp(volume, 0.0, 1.0)
        queue.async {
            self.cfgSoundEnabled = enabled
            self.cfgVolume = clamped
            guard self.isSetup else { return }
            if !enabled {
                self.teardownEngineLocked()
            } else {
                self.engine?.mainMixerNode.outputVolume = self.desiredOutputVolumeLocked()
            }
        }
    }

    func previewSound(_ kind: SoundPreviewKind, coat: CoatId, onFinish: (() -> Void)? = nil) {
        queue.async { [weak self] in
            autoreleasepool {
                guard let self else { return }
                self.finishPreviewStateLocked(stopLoop: true, stopShorts: false, restoreVolume: false)

                guard self.startEngineIfNeededLocked(), let eng = self.engine else {
                    if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                    return
                }
                eng.mainMixerNode.outputVolume = max(0.4, self.cfgVolume)

                let catRate = coat.config.playbackRate
                let isLoop: Bool
                let key: String
                let rate: Float
                switch kind {
                case .meowLoud:
                    let list = ["meow1", "meow2", "meow3", "meow4"]
                    key = list[self.previewMeowCursor % list.count]
                    self.previewMeowCursor += 1
                    rate = catRate; isLoop = false
                case .meowSoft:
                    let list = ["mew1", "mew2"]
                    key = list[self.previewMeowCursor % list.count]
                    self.previewMeowCursor += 1
                    rate = catRate; isLoop = false
                case .pat:   key = "pat";   rate = 1.0;     isLoop = false
                case .pats:  key = "pats";  rate = 1.0;     isLoop = false
                case .rub:   key = "rub";   rate = 1.0;     isLoop = false
                case .drop:  key = "drop";  rate = 1.0;     isLoop = false
                case .fall:  key = "fall";  rate = 1.0;     isLoop = false
                case .purr:  key = "purr";  rate = catRate; isLoop = true
                case .roll:  key = "roll";  rate = 1.0;     isLoop = true
                case .sleep: key = "sleep"; rate = catRate; isLoop = true
                }

                let actualRate = max(0.5, min(2.0, rate))
                if isLoop {
                    guard let lp = self.loopPlayer,
                          let lv = self.loopVarispeed,
                          let buf = self.loadLoopBufferLocked(key) else {
                        eng.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    lp.stop()
                    lv.rate = actualRate
                    lp.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
                    lp.volume = 0.01
                    guard self.ensureEngineRunningBeforePlayLocked() else {
                        eng.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    self.loopCurrentGain = 0.01
                    self.loopTargetGain = 1.0
                    self.loopFadeSpeed = 1.0 / 0.18
                    self.activeLoopKey = key
                    self.loopPlaying = true
                    self.previewLoopActive = true
                    self.previewOnFinish = onFinish
                    lp.play()
                    self.lastActivityTime = ProcessInfo.processInfo.systemUptime

                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.previewLoopActive = false
                        self.previewStopWork = nil
                        self.setLoopLocked(nil, fadeOut: 0.35)
                        // 延后 0.38s 待淡出归零再恢复主音量，防静音态硬切爆音
                        let rv = DispatchWorkItem { [weak self] in
                            guard let self, self.previewStopWork == nil, !self.previewLoopActive else { return }
                            self.engine?.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                            self.restoreVolumeWork = nil
                        }
                        self.restoreVolumeWork?.cancel()
                        self.restoreVolumeWork = rv
                        self.queue.asyncAfter(deadline: .now() + 0.38, execute: rv)
                        if let cb = self.previewOnFinish {
                            self.previewOnFinish = nil
                            DispatchQueue.main.async(execute: cb)
                        }
                    }
                    self.previewStopWork = work
                    self.queue.asyncAfter(deadline: .now() + 3.0, execute: work)
                } else {
                    guard let buf = self.loadBufferLocked(key), !self.shortNodes.isEmpty else {
                        eng.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    let idx = self.shortIdx
                    self.shortIdx = (self.shortIdx + 1) % self.shortNodes.count
                    let token = self.nextPlayToken
                    self.nextPlayToken &+= 1
                    if self.nextPlayToken == 0 { self.nextPlayToken = 1 }

                    self.shortNodes[idx].player.stop()
                    self.shortNodes[idx].playToken = token
                    self.shortNodes[idx].speed.rate = actualRate
                    self.shortNodes[idx].player.volume = 1.0
                    self.shortNodes[idx].player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
                    guard self.ensureEngineRunningBeforePlayLocked() else {
                        self.shortNodes[idx].playToken = 0
                        eng.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    self.shortNodes[idx].player.play()
                    let playNow = ProcessInfo.processInfo.systemUptime
                    let dur = Double(buf.frameLength) / max(1.0, buf.format.sampleRate) / Double(actualRate)
                    self.shortActiveUntil = max(self.shortActiveUntil, playNow + dur + 0.08)
                    self.previewOnFinish = onFinish
                    self.lastActivityTime = playNow

                    // 放宽上限至 3.5s，避免 fall.m4a (2.51s) 试听被提前截断
                    let delay = max(0.35, min(3.5, dur))
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.previewStopWork = nil
                        self.engine?.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = self.previewOnFinish {
                            self.previewOnFinish = nil
                            DispatchQueue.main.async(execute: cb)
                        }
                    }
                    self.previewStopWork = work
                    self.queue.asyncAfter(deadline: .now() + delay, execute: work)
                }
            }
        }
    }

    func stopPreview() {
        queue.async {
            self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: true)
        }
    }

    func stopAll(wait: Bool = false) {
        let block: () -> Void = {
            guard self.isSetup else { return }
            self.teardownEngineLocked()
        }
        if wait {
            queue.sync(execute: block)
        } else {
            queue.async(execute: block)
        }
    }

    // MARK: - 测试探针

    var isIdleTimerRunningForTest: Bool {
        queue.sync { timerRunning }
    }

    var isPreviewLoopActiveForTest: Bool {
        queue.sync { previewLoopActive }
    }

    var isLoopPlayingForTest: Bool {
        queue.sync { loopPlaying }
    }

    var isEngineAllocatedForTest: Bool {
        queue.sync { isSetup }
    }

    var isEngineNeedsStopForTest: Bool {
        queue.sync { engineNeedsStop }
    }

    func simulateIdleTickForTest(idleSeconds: Double) {
        queue.sync {
            guard isSetup else { return }
            let now = ProcessInfo.processInfo.systemUptime
            shortActiveUntil = 0
            lastActivityTime = now - 2.0
            tickLocked()
            lastActivityTime = now - idleSeconds
            tickLocked()
        }
    }

    func verifyAllSounds() -> [String] {
        let required = ["meow1", "meow2", "meow3", "meow4", "mew1", "mew2", "purr", "sleep", "pat", "pats", "rub", "drop", "fall", "roll"]
        return queue.sync {
            let broken = required.filter { key in
                Self.loopKeys.contains(key) ? (loadLoopBufferLocked(key) == nil) : (loadBufferLocked(key) == nil)
            }
            evictNonResidentCachesLocked()
            return broken
        }
    }

    func evictCachesForTest() {
        queue.sync {
            guard isSetup else { return }
            teardownEngineLocked()
        }
    }
}
