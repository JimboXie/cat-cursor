import AVFoundation
import Foundation

/// 设置页试听音效枚举（对应全部 8 物种 46 段原声音效）
enum SoundPreviewKind: Equatable {
    case meowLoud, meowSoft, pat, pats, purr, roll, sleep, rub, drop, fall
}

/// 物种音效分组文案元数据（与 VoiceSpec 同处维护，单一事实源）
struct SoundSpeciesLabels: Equatable {
    let loud: String
    let soft: String
    let happy: String
    let sleep: String
}

/// 46 段多物种原声音效引擎（零 Preferences 反向依赖、按需淡变定时器 0Hz 稳态、三段式 1.5s pause / 10s stop / 25s teardown）
final class SoundEngine {
    static let shared = SoundEngine(initialConfig: AudioSettingsSnapshot(soundEnabled: true, volume: 0.8))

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

    private struct VoiceSpec {
        let loud: [String]
        let soft: [String]
        let happy: String
        let sleep: String
        let wait: Double
        let again: Double
        let labels: SoundSpeciesLabels
    }

    private static let voices: [AnimalSpeciesId: VoiceSpec] = [
        .cat: VoiceSpec(
            loud: ["meow1", "meow2", "meow3", "meow4"], soft: ["mew1", "mew2"], happy: "purr", sleep: "sleep", wait: 0.0, again: 0.0,
            labels: SoundSpeciesLabels(loud: "大声喵叫 (meow1~4)", soft: "轻声咪叫 (mew1~2)", happy: "开心打呼噜 (purr 循环)", sleep: "打盹呼噜 (sleep 循环)")
        ),
        .dog: VoiceSpec(
            loud: ["bark1", "bark2", "bark3", "bark4"], soft: ["boof1", "boof2"], happy: "pant", sleep: "dogsleep", wait: 0.0, again: 0.36,
            labels: SoundSpeciesLabels(loud: "大声汪叫 (bark1~4)", soft: "轻声低吠 (boof1~2)", happy: "开心喘气 (pant 循环)", sleep: "狗狗打鼾 (dogsleep 循环)")
        ),
        .pug: VoiceSpec(
            loud: ["arf1", "arf2", "arf3"], soft: ["boof1", "boof2"], happy: "pant", sleep: "dogsleep", wait: 0.0, again: 0.36,
            labels: SoundSpeciesLabels(loud: "短促汪叫 (arf1~3)", soft: "轻声低吠 (boof1~2)", happy: "开心喘气 (pant 循环)", sleep: "狗狗打鼾 (dogsleep 循环)")
        ),
        .dachshund: VoiceSpec(
            loud: ["ruff1", "ruff2", "ruff3"], soft: ["boof1", "boof2"], happy: "pant", sleep: "dogsleep", wait: 0.0, again: 0.36,
            labels: SoundSpeciesLabels(loud: "清亮吠叫 (ruff1~3)", soft: "轻声低吠 (boof1~2)", happy: "开心喘气 (pant 循环)", sleep: "狗狗打鼾 (dogsleep 循环)")
        ),
        .golden: VoiceSpec(
            loud: ["wuf1", "wuf2", "wuf3"], soft: ["boof1", "boof2"], happy: "pant", sleep: "dogsleep", wait: 0.0, again: 0.36,
            labels: SoundSpeciesLabels(loud: "醇厚汪叫 (wuf1~3)", soft: "轻声低吠 (boof1~2)", happy: "开心喘气 (pant 循环)", sleep: "狗狗打鼾 (dogsleep 循环)")
        ),
        .hamster: VoiceSpec(
            loud: ["squeak1", "squeak2", "squeak3", "squeak4"], soft: ["peep1", "peep2"], happy: "nibble", sleep: "hamsleep", wait: 0.0, again: 0.30,
            labels: SoundSpeciesLabels(loud: "清脆吱叫 (squeak1~4)", soft: "轻声啾叫 (peep1~2)", happy: "啃食欢响 (nibble 循环)", sleep: "仓鼠轻鼾 (hamsleep 循环)")
        ),
        .rabbit: VoiceSpec(
            loud: ["thump1", "thump2", "thump3"], soft: ["thumplow1", "thumplow2"], happy: "munch", sleep: "rabbitsleep", wait: 0.10, again: 0.36,
            labels: SoundSpeciesLabels(loud: "后腿重跺 (thump1~3)", soft: "轻跺提示 (thumplow1~2)", happy: "嚼草欢响 (munch 循环)", sleep: "兔兔轻呼吸 (rabbitsleep 循环)")
        ),
    ]

    static func speciesLabels(for species: AnimalSpeciesId) -> SoundSpeciesLabels {
        (voices[species] ?? voices[.cat]!).labels
    }

    private static let loopKeys: Set<String> = ["purr", "roll", "sleep", "pant", "dogsleep", "nibble", "hamsleep", "munch", "rabbitsleep"]
    private static let residentKeys: Set<String> = ["pat", "pats"]

    private static func voiceSpec(for coat: CoatId) -> VoiceSpec {
        voices[coat.speciesId] ?? voices[.cat]!
    }

    private var isSetup = false
    private var engineNeedsStop = false
    private var shortActiveUntil: TimeInterval = 0
    private var lastActivityTime: TimeInterval = 0
    private var sleepEnteredAt: TimeInterval = 0
    private var meowIndex = 0
    private var fadeTimer: DispatchSourceTimer?
    private var fadeTimerRunning = false
    private var pauseWork: DispatchWorkItem?
    private var stopWork: DispatchWorkItem?
    private var teardownWork: DispatchWorkItem?
    private var restoreVolumeWork: DispatchWorkItem?
    private var cfgSoundEnabled: Bool
    private var cfgVolume: Float
    private var cfgIdlePlaySoundEnabled: Bool
    private var previewStopWork: DispatchWorkItem?
    private var previewOnFinish: (() -> Void)?
    private var previewLoopActive = false
    private var previewMeowCursor = 0
    private var activeSpecies: AnimalSpeciesId = .cat
    private var pendingVoiceWaitWork: DispatchWorkItem?
    private var pendingVoiceAgainWork: DispatchWorkItem?
    private var configObserver: NSObjectProtocol?

    init(initialConfig: AudioSettingsSnapshot = AudioSettingsSnapshot(soundEnabled: true, volume: 0.8)) {
        self.cfgSoundEnabled = initialConfig.soundEnabled
        self.cfgVolume = CatMath.clamp(initialConfig.volume, 0.0, 1.0)
        self.cfgIdlePlaySoundEnabled = initialConfig.idlePlaySoundEnabled
        loadManifest()
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        cancelIdleLifecycleLocked()
        cancelPendingVoiceWorksLocked()
        restoreVolumeWork?.cancel()
        if let t = fadeTimer {
            if !fadeTimerRunning { t.resume() }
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
        t.setEventHandler { [weak self] in self?.tickFadeLocked() }
        fadeTimer = t
        fadeTimerRunning = false

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: eng,
            queue: nil
        ) { [weak self, weak eng] _ in
            guard let self, let eng else { return }
            self.queue.async { [weak self, weak eng] in
                guard let self, let eng else { return }
                self.handleConfigChangeLocked(for: eng)
            }
        }
    }

    /// 校验通知来源确实是当前活跃引擎，防止旧引擎迟到通知误杀新建引擎
    private func handleConfigChangeLocked(for notifiedEngine: AVAudioEngine) {
        guard isSetup, engine === notifiedEngine else { return }
        teardownEngineLocked()
    }

    private func cancelIdleLifecycleLocked() {
        pauseWork?.cancel()
        pauseWork = nil
        stopWork?.cancel()
        stopWork = nil
        teardownWork?.cancel()
        teardownWork = nil
    }

    /// 彻底卸载 AVAudioEngine 与全部 AudioUnit 节点（释放 ~1.5~3.0 MB 常驻内存）
    private func cancelPendingVoiceWorksLocked() {
        pendingVoiceWaitWork?.cancel()
        pendingVoiceWaitWork = nil
        pendingVoiceAgainWork?.cancel()
        pendingVoiceAgainWork = nil
    }

    private func teardownEngineLocked() {
        cancelIdleLifecycleLocked()
        cancelPendingVoiceWorksLocked()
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
        suspendFadeTimerIfNeededLocked()
        if let t = fadeTimer {
            if !fadeTimerRunning { t.resume() }
            t.cancel()
            fadeTimer = nil
            fadeTimerRunning = false
        }
    }

    /// 按可取消 DispatchWorkItem 排程三段式空闲回收（1.5s pause -> 10s stop -> 25s teardown），稳态期 0Hz 零唤醒
    private func scheduleIdleLifecycleLocked(extraDelay: TimeInterval = 0) {
        cancelIdleLifecycleLocked()
        guard isSetup, !loopPlaying, !previewLoopActive, previewStopWork == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let shortRem = max(0, shortActiveUntil - now)
        let baseWait = max(extraDelay, shortRem)

        let pw = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pauseWork = nil
            guard self.isSetup, let eng = self.engine,
                  !self.loopPlaying, !self.previewLoopActive, self.previewStopWork == nil else { return }
            let cur = ProcessInfo.processInfo.systemUptime
            guard cur >= self.shortActiveUntil, (cur - self.lastActivityTime) >= 1.4 else { return }
            if eng.isRunning {
                for i in self.shortNodes.indices {
                    self.shortNodes[i].player.stop()
                    self.shortNodes[i].playToken = 0
                }
                self.shortActiveUntil = 0
                eng.pause()
            }
        }
        let sw = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopWork = nil
            guard self.isSetup, let eng = self.engine,
                  !self.loopPlaying, !self.previewLoopActive, self.previewStopWork == nil else { return }
            let cur = ProcessInfo.processInfo.systemUptime
            guard cur >= self.shortActiveUntil, (cur - self.lastActivityTime) >= 9.5 else { return }
            let hasEvictable = !self.loopBuffers.isEmpty || self.buffers.keys.contains(where: { !Self.residentKeys.contains($0) })
            if self.engineNeedsStop || eng.isRunning || hasEvictable {
                eng.stop()
                self.engineNeedsStop = false
                self.evictNonResidentCachesLocked()
            }
        }
        let tw = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.teardownWork = nil
            guard self.isSetup,
                  !self.loopPlaying, !self.previewLoopActive, self.previewStopWork == nil else { return }
            let cur = ProcessInfo.processInfo.systemUptime
            guard cur >= self.shortActiveUntil, (cur - self.lastActivityTime) >= 24.5 else { return }
            self.teardownEngineLocked()
        }
        pauseWork = pw
        stopWork = sw
        teardownWork = tw
        queue.asyncAfter(deadline: .now() + baseWait + 1.5, execute: pw)
        queue.asyncAfter(deadline: .now() + baseWait + 10.0, execute: sw)
        queue.asyncAfter(deadline: .now() + baseWait + 25.0, execute: tw)
    }

    private func resumeFadeTimerIfNeededLocked() {
        guard let t = fadeTimer, !fadeTimerRunning else { return }
        t.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50), leeway: .milliseconds(10))
        t.resume()
        fadeTimerRunning = true
    }

    private func suspendFadeTimerIfNeededLocked() {
        guard let t = fadeTimer, fadeTimerRunning else { return }
        t.suspend()
        fadeTimerRunning = false
    }

    private func recoverFromAbortedPlayLocked() {
        if !cfgSoundEnabled && !loopPlaying {
            teardownEngineLocked()
        } else {
            // 恢复可能被试听抬高的主音量，再排程空闲回收
            engine?.mainMixerNode.outputVolume = desiredOutputVolumeLocked()
            scheduleIdleLifecycleLocked()
        }
    }

    private func startEngineIfNeededLocked() -> Bool {
        cancelIdleLifecycleLocked()
        restoreVolumeWork?.cancel()
        restoreVolumeWork = nil
        ensureSetupLocked()
        guard let eng = engine else { return false }
        eng.mainMixerNode.outputVolume = desiredOutputVolumeLocked()
        if !eng.isRunning {
            do {
                try eng.start()
            } catch {
                teardownEngineLocked()
                return false
            }
        }
        guard eng.isRunning else {
            teardownEngineLocked()
            return false
        }
        engineNeedsStop = true
        lastActivityTime = ProcessInfo.processInfo.systemUptime
        return true
    }

    /// 置于 scheduleBuffer 之后、`play()` 紧前一行，最小化热插拔异常窗口
    private func ensureEngineRunningBeforePlayLocked() -> Bool {
        cancelIdleLifecycleLocked()
        guard isSetup, let eng = engine else { return false }
        if !eng.isRunning {
            do {
                try eng.start()
            } catch {
                teardownEngineLocked()
                return false
            }
        }
        guard eng.isRunning else {
            teardownEngineLocked()
            return false
        }
        engineNeedsStop = true
        lastActivityTime = ProcessInfo.processInfo.systemUptime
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

    @discardableResult
    private func playShortLocked(_ key: String, rate: Float = 1.0, vary: Float = 0.1, gain: Float = 1.0, gap: Double = 0.04, group: String? = nil) -> Bool {
        guard cfgSoundEnabled else { return false }
        let checkNow = ProcessInfo.processInfo.systemUptime
        let gKey = group ?? key
        if let last = lastPlayedAt[gKey], checkNow - last < gap { return false }
        guard startEngineIfNeededLocked() else { return false }
        guard let buf = loadBufferLocked(key), !shortNodes.isEmpty else {
            recoverFromAbortedPlayLocked()
            return false
        }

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
            // 失败路径已 teardown 清空 shortNodes，必须做越界保护
            if shortNodes.indices.contains(idx) { shortNodes[idx].playToken = 0 }
            return false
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
        scheduleIdleLifecycleLocked()
        return true
    }

    private func setLoopLocked(_ desiredKey: String?, rate: Float = 1.0, fadeIn: Float = 0.35, fadeOut: Float = 0.6) {
        guard let key = desiredKey, cfgSoundEnabled else {
            if loopPlaying {
                cancelIdleLifecycleLocked()
                loopTargetGain = 0.0
                loopFadeSpeed = 1.0 / max(0.05, fadeOut)
                resumeFadeTimerIfNeededLocked()
            }
            return
        }

        if loopPlaying && activeLoopKey == key, let lv = loopVarispeed {
            cancelIdleLifecycleLocked()
            loopTargetGain = 1.0
            loopFadeSpeed = 1.0 / max(0.05, fadeIn)
            lv.rate = max(0.5, min(2.0, rate))
            lastActivityTime = ProcessInfo.processInfo.systemUptime
            if abs(loopCurrentGain - loopTargetGain) > 1e-4 {
                resumeFadeTimerIfNeededLocked()
            }
            return
        }

        guard startEngineIfNeededLocked() else { return }
        guard let lp = loopPlayer,
              let lv = loopVarispeed,
              let buf = loadLoopBufferLocked(key) else {
            recoverFromAbortedPlayLocked()
            return
        }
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
        resumeFadeTimerIfNeededLocked()
    }

    private func tickFadeLocked() {
        autoreleasepool {
            guard isSetup, let eng = engine, loopPlaying, let lp = loopPlayer else {
                suspendFadeTimerIfNeededLocked()
                return
            }
            let dt: Float = 0.05
            let step = loopFadeSpeed * dt
            if loopCurrentGain < loopTargetGain {
                loopCurrentGain = min(loopTargetGain, loopCurrentGain + step)
                lp.volume = loopCurrentGain
            } else if loopCurrentGain > loopTargetGain {
                loopCurrentGain = max(loopTargetGain, loopCurrentGain - step)
                lp.volume = loopCurrentGain
            }
            if loopTargetGain <= 0.001 && loopCurrentGain <= 0.005 {
                lp.stop()
                loopPlaying = false
                activeLoopKey = nil
                loopCurrentGain = 0
                suspendFadeTimerIfNeededLocked()
                if previewStopWork == nil && !previewLoopActive {
                    if !cfgSoundEnabled {
                        teardownEngineLocked()
                        return
                    }
                    eng.mainMixerNode.outputVolume = cfgVolume
                }
                lastActivityTime = ProcessInfo.processInfo.systemUptime
                scheduleIdleLifecycleLocked()
            } else if abs(loopCurrentGain - loopTargetGain) <= 1e-4 {
                loopCurrentGain = loopTargetGain
                lp.volume = loopCurrentGain
                // 到达目标增益立即挂起定时器，循环稳态期 0Hz 零唤醒
                suspendFadeTimerIfNeededLocked()
                lastActivityTime = ProcessInfo.processInfo.systemUptime
            } else {
                lastActivityTime = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    // MARK: - 公开调用接口

    /// 切物种时仅驱逐非当前物种且非驻留的短音/循环 PCM，杜绝多动物轮切囤积 ~3~4MB 缓冲
    private func evictOtherSpeciesCachesLocked(keeping spec: VoiceSpec) {
        var keepShort = Self.residentKeys
        keepShort.formUnion(spec.loud)
        keepShort.formUnion(spec.soft)
        keepShort.formUnion(["rub", "drop", "fall"])
        for key in Array(buffers.keys) where !keepShort.contains(key) {
            buffers.removeValue(forKey: key)
        }
        var keepLoop: Set<String> = ["roll", spec.happy, spec.sleep]
        if let cur = activeLoopKey, loopPlaying { keepLoop.insert(cur) }
        for key in Array(loopBuffers.keys) where !keepLoop.contains(key) {
            loopBuffers.removeValue(forKey: key)
        }
    }

    func playMeow(loud: Float, coat: CoatId) {
        queue.async { [weak self] in
            autoreleasepool {
                guard let self else { return }
                guard self.cfgSoundEnabled else {
                    self.cancelPendingVoiceWorksLocked()
                    return
                }
                let species = coat.speciesId
                let spec = Self.voiceSpec(for: coat)
                if self.activeSpecies != species {
                    self.cancelPendingVoiceWorksLocked()
                    self.activeSpecies = species
                    self.evictOtherSpeciesCachesLocked(keeping: spec)
                }
                let fire: () -> Void = { [weak self] in
                    guard let self, self.activeSpecies == species else { return }
                    let key: String
                    let gap: Double
                    let chosenIdx: Int
                    if loud > 0.5 {
                        self.meowIndex = (self.meowIndex + 1 + Int.random(in: 0...1)) % spec.loud.count
                        chosenIdx = self.meowIndex
                        key = spec.loud[chosenIdx]
                        gap = 0.7
                    } else {
                        chosenIdx = 0
                        key = spec.soft.randomElement() ?? spec.soft[0]
                        gap = 0.35
                    }
                    let didPlay = self.playShortLocked(key, rate: coat.config.playbackRate, vary: 0.1, gain: 1.0, gap: gap, group: "meow")
                    if didPlay && loud > 0.5 && spec.again > 0 {
                        let nextKey = spec.loud[(chosenIdx + 1) % spec.loud.count]
                        self.pendingVoiceAgainWork?.cancel()
                        let againWork = DispatchWorkItem { [weak self] in
                            guard let self, self.activeSpecies == species else { return }
                            self.pendingVoiceAgainWork = nil
                            _ = self.playShortLocked(nextKey, rate: coat.config.playbackRate, vary: 0.1, gain: 0.8, gap: 0.04, group: "meowAgain")
                        }
                        self.pendingVoiceAgainWork = againWork
                        self.queue.asyncAfter(deadline: .now() + spec.again, execute: againWork)
                    }
                }
                if spec.wait > 0 {
                    self.pendingVoiceWaitWork?.cancel()
                    let waitWork = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.pendingVoiceWaitWork = nil
                        fire()
                    }
                    self.pendingVoiceWaitWork = waitWork
                    self.queue.asyncAfter(deadline: .now() + spec.wait, execute: waitWork)
                } else {
                    fire()
                }
            }
        }
    }

    func playPaw(_ side: PawSide) {
        queue.async {
            autoreleasepool {
                _ = self.playShortLocked(side == .both ? "pats" : "pat", rate: 1.0, vary: 0.16, gain: 1.0, gap: 0.04)
            }
        }
    }

    /// 挂机自主玩耍轻柔节拍音：仅当总音效与独立「挂机玩耍音效」均开启时播放，关闭时零唤醒零分配
    func playIdleToyBeat(accent: Bool) {
        queue.async {
            guard self.cfgSoundEnabled && self.cfgIdlePlaySoundEnabled else { return }
            autoreleasepool {
                _ = self.playShortLocked(accent ? "pats" : "pat", rate: accent ? 1.04 : 1.08, vary: 0.10, gain: accent ? 0.42 : 0.28, gap: 0.22, group: "idleToy")
            }
        }
    }

    func onStateChange(_ next: ClipId, prev: ClipId) {
        queue.async {
            autoreleasepool {
                if next == .drag {
                    self.playShortLocked("rub", rate: 1.0, vary: 0.1)
                } else if prev == .drag && next != .spinFall {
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
                let spec = Self.voiceSpec(for: coat)
                if self.activeSpecies != coat.speciesId {
                    self.cancelPendingVoiceWorksLocked()
                    self.activeSpecies = coat.speciesId
                    if let cur = self.activeLoopKey, cur != "roll" && cur != spec.happy && cur != spec.sleep {
                        self.setLoopLocked(nil, fadeOut: 0.15)
                    }
                    self.evictOtherSpeciesCachesLocked(keeping: spec)
                }
                if self.previewLoopActive { return }
                let rate = coat.config.playbackRate
                if state == .purr360 {
                    self.setLoopLocked(spec.happy, rate: rate, fadeIn: 0.35, fadeOut: 0.6)
                } else if state == .roll {
                    self.setLoopLocked("roll", rate: 1.0, fadeIn: 0.08, fadeOut: 0.12)
                } else if state == .sleep {
                    let sleepOk = allowSleepLoop ?? ((ProcessInfo.processInfo.systemUptime - self.sleepEnteredAt) < 14.0)
                    if sleepOk {
                        self.setLoopLocked(spec.sleep, rate: rate, fadeIn: 1.2, fadeOut: 1.6)
                    } else {
                        self.setLoopLocked(nil, fadeOut: 1.6)
                    }
                } else {
                    let fadeOut: Float = (self.activeLoopKey == "roll") ? 0.12 : (self.activeLoopKey == spec.sleep ? 1.6 : 0.6)
                    self.setLoopLocked(nil, fadeOut: fadeOut)
                }
            }
        }
    }

    func applyConfig(enabled: Bool, volume: Float, idlePlaySoundEnabled: Bool? = nil) {
        let clamped = CatMath.clamp(volume, 0.0, 1.0)
        queue.async {
            self.cfgSoundEnabled = enabled
            self.cfgVolume = clamped
            if let idleOn = idlePlaySoundEnabled {
                self.cfgIdlePlaySoundEnabled = idleOn
            }
            if !enabled {
                // 必须在 guard isSetup 之前取消挂起的 wait/again，防止静音后仍定时复活引擎
                self.cancelPendingVoiceWorksLocked()
            }
            guard self.isSetup else { return }
            if !enabled {
                self.teardownEngineLocked()
            } else {
                self.engine?.mainMixerNode.outputVolume = self.desiredOutputVolumeLocked()
            }
        }
    }

    static func shortPreviewDelay(forDuration dur: Double) -> Double {
        max(0.35, min(3.5, dur + 0.08))
    }

    func previewSound(_ kind: SoundPreviewKind, coat: CoatId, onFinish: (() -> Void)? = nil) {
        queue.async { [weak self] in
            autoreleasepool {
                guard let self else { return }
                self.cancelPendingVoiceWorksLocked()
                self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: false)

                guard self.startEngineIfNeededLocked(), let eng = self.engine else {
                    if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                    return
                }
                eng.mainMixerNode.outputVolume = max(0.4, self.cfgVolume)

                let spec = Self.voiceSpec(for: coat)
                if self.activeSpecies != coat.speciesId {
                    self.activeSpecies = coat.speciesId
                    self.evictOtherSpeciesCachesLocked(keeping: spec)
                }
                let catRate = coat.config.playbackRate
                let isLoop: Bool
                let key: String
                let rate: Float
                switch kind {
                case .meowLoud:
                    key = spec.loud[self.previewMeowCursor % spec.loud.count]
                    self.previewMeowCursor += 1
                    rate = catRate; isLoop = false
                case .meowSoft:
                    key = spec.soft[self.previewMeowCursor % spec.soft.count]
                    self.previewMeowCursor += 1
                    rate = catRate; isLoop = false
                case .pat:   key = "pat";       rate = 1.0;     isLoop = false
                case .pats:  key = "pats";      rate = 1.0;     isLoop = false
                case .rub:   key = "rub";       rate = 1.0;     isLoop = false
                case .drop:  key = "drop";      rate = 1.0;     isLoop = false
                case .fall:  key = "fall";      rate = 1.0;     isLoop = false
                case .purr:  key = spec.happy;  rate = catRate; isLoop = true
                case .roll:  key = "roll";      rate = 1.0;     isLoop = true
                case .sleep: key = spec.sleep;  rate = catRate; isLoop = true
                }

                let actualRate = max(0.5, min(2.0, rate))
                if isLoop {
                    guard let lp = self.loopPlayer,
                          let lv = self.loopVarispeed,
                          let buf = self.loadLoopBufferLocked(key) else {
                        self.recoverFromAbortedPlayLocked()
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    lp.stop()
                    lv.rate = actualRate
                    lp.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
                    lp.volume = 0.01
                    guard self.ensureEngineRunningBeforePlayLocked() else {
                        // 引擎已 teardown，不再触碰已卸载的局部 eng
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
                    self.resumeFadeTimerIfNeededLocked()

                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.previewLoopActive = false
                        self.previewStopWork = nil
                        self.setLoopLocked(nil, fadeOut: 0.35)
                        // 延后 0.48s 确保先于恢复主音量完成 350ms 淡出（含 10ms leeway），防静音态硬切爆音
                        let rv = DispatchWorkItem { [weak self] in
                            guard let self, self.previewStopWork == nil, !self.previewLoopActive else { return }
                            self.restoreVolumeWork = nil
                            if !self.cfgSoundEnabled && !self.loopPlaying {
                                self.teardownEngineLocked()
                            } else {
                                self.engine?.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                            }
                        }
                        self.restoreVolumeWork?.cancel()
                        self.restoreVolumeWork = rv
                        self.queue.asyncAfter(deadline: .now() + 0.48, execute: rv)
                        if let cb = self.previewOnFinish {
                            self.previewOnFinish = nil
                            DispatchQueue.main.async(execute: cb)
                        }
                    }
                    self.previewStopWork = work
                    self.queue.asyncAfter(deadline: .now() + 3.0, execute: work)
                } else {
                    guard let buf = self.loadBufferLocked(key), !self.shortNodes.isEmpty else {
                        self.recoverFromAbortedPlayLocked()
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
                        if self.shortNodes.indices.contains(idx) { self.shortNodes[idx].playToken = 0 }
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    self.shortNodes[idx].player.play()
                    let playNow = ProcessInfo.processInfo.systemUptime
                    let dur = Double(buf.frameLength) / max(1.0, buf.format.sampleRate) / Double(actualRate)
                    self.shortActiveUntil = max(self.shortActiveUntil, playNow + dur + 0.08)
                    self.previewOnFinish = onFinish
                    self.lastActivityTime = playNow

                    // 留出 80ms 硬件管线余量并放宽上限至 3.5s，避免静音态试听尾音或 fall.m4a 被提前截断
                    let delay = Self.shortPreviewDelay(forDuration: dur)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.previewStopWork = nil
                        if !self.cfgSoundEnabled && !self.loopPlaying {
                            self.teardownEngineLocked()
                        } else {
                            self.engine?.mainMixerNode.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                            self.scheduleIdleLifecycleLocked()
                        }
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
            self.cancelPendingVoiceWorksLocked()
            self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: true)
            if !self.cfgSoundEnabled && !self.loopPlaying {
                self.teardownEngineLocked()
            } else {
                self.scheduleIdleLifecycleLocked()
            }
        }
    }

    func stopAll(wait: Bool = false) {
        let block: () -> Void = {
            // 即使引擎尚未创建，也要取消已挂起的延迟叫声，防暂停/锁屏/全屏后复活出声
            self.cancelPendingVoiceWorksLocked()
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
        queue.sync { fadeTimerRunning }
    }

    var isIdlePlaySoundEnabledForTest: Bool {
        queue.sync { cfgIdlePlaySoundEnabled }
    }

    var isFadeTimerRunningForTest: Bool {
        queue.sync { fadeTimerRunning }
    }

    var hasScheduledIdleWorkForTest: Bool {
        queue.sync { pauseWork != nil || stopWork != nil || teardownWork != nil }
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

    func simulateConfigChangeForTest(staleEngine: Bool) {
        queue.sync {
            if staleEngine {
                let fake = AVAudioEngine()
                handleConfigChangeLocked(for: fake)
            } else if let eng = engine {
                handleConfigChangeLocked(for: eng)
            }
        }
    }

    func simulateIdleTickForTest(idleSeconds: Double) {
        queue.sync {
            guard isSetup, let eng = engine else { return }
            shortActiveUntil = 0
            lastActivityTime = ProcessInfo.processInfo.systemUptime - idleSeconds
            if idleSeconds >= 1.5 && eng.isRunning && !loopPlaying && !previewLoopActive {
                for i in shortNodes.indices {
                    shortNodes[i].player.stop()
                    shortNodes[i].playToken = 0
                }
                eng.pause()
            }
            if idleSeconds >= 10.0 && !loopPlaying && !previewLoopActive {
                eng.stop()
                engineNeedsStop = false
                evictNonResidentCachesLocked()
                suspendFadeTimerIfNeededLocked()
            }
            if idleSeconds >= 25.0 && !loopPlaying && !previewLoopActive {
                teardownEngineLocked()
            }
        }
    }

    var activeLoopKeyForTest: String? {
        queue.sync { activeLoopKey }
    }

    var hasPendingVoiceWorkForTest: Bool {
        queue.sync { pendingVoiceWaitWork != nil || pendingVoiceAgainWork != nil }
    }

    var cachedBufferCountsForTest: (short: Int, loop: Int) {
        queue.sync { (buffers.count, loopBuffers.count) }
    }

    var playedShortKeysForTest: Set<String> {
        queue.sync { Set(lastPlayedAt.keys) }
    }

    func verifyAllSounds() -> [String] {
        var requiredSet: Set<String> = ["pat", "pats", "rub", "drop", "fall", "roll"]
        for (_, v) in Self.voices {
            requiredSet.formUnion(v.loud)
            requiredSet.formUnion(v.soft)
            requiredSet.insert(v.happy)
            requiredSet.insert(v.sleep)
        }
        let required = requiredSet.sorted()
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

    /// 供回归测试校验试听抬高音量后加载失败早退时主音量精确回落至 cfgVolume
    func simulateAbortedPreviewVolumeRecoveryForTest() -> (restoredVolume: Float, scheduledIdle: Bool) {
        queue.sync {
            guard startEngineIfNeededLocked(), let eng = engine else { return (-1, false) }
            eng.mainMixerNode.outputVolume = max(0.4, cfgVolume)
            recoverFromAbortedPlayLocked()
            return (engine?.mainMixerNode.outputVolume ?? -1, pauseWork != nil || stopWork != nil || teardownWork != nil)
        }
    }
}
