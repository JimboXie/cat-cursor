import AVFoundation
import Foundation

/// 设置页试听音效枚举（对应全部 14 段猫/共用音频）
enum SoundPreviewKind: Equatable {
    case meowLoud, meowSoft, pat, pats, purr, roll, sleep, rub, drop, fall
}

/// 14 段内置音效引擎（AVAudioEngine 懒构造、22.05kHz 单声道懒加载、3 节点极简拓扑、空闲 1.5s pause / 10s stop 回收）
final class SoundEngine {
    static let shared = SoundEngine()

    private let preferences: Preferences

    private struct ManifestFile: Decodable {
        let sounds: [String: SoundMeta]
    }

    private struct SoundMeta: Decodable {
        let file: String
        let loopStart: Double?
        let loopDuration: Double?
    }

    private let queue = DispatchQueue(label: "catcursor.sound", qos: .userInteractive)
    /// 懒创建 AVAudioEngine 与节点（静音用户零音频引擎线程与常驻内存）
    private var engine: AVAudioEngine?
    private var masterMixer: AVAudioMixerNode?
    private var loopPlayer: AVAudioPlayerNode?
    private var loopVarispeed: AVAudioUnitVarispeed?
    /// 统一 22.05kHz 单声道 PCM 格式（原始 .m4a 全为单声道，较 44.1kHz 双声道直降 75% 内存）
    private let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 22050.0, channels: 1)!

    /// 短音仅保留 2 路槽位（覆盖并发拍爪/喵叫）
    private var shortNodes: [(player: AVAudioPlayerNode, speed: AVAudioUnitVarispeed)] = []
    private var shortIdx = 0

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
    private var activeFallPlayer: AVAudioPlayerNode?
    private var idleTimer: DispatchSourceTimer?
    private var timerRunning = false
    private var cfgSoundEnabled: Bool
    private var cfgVolume: Float
    private var previewStopWork: DispatchWorkItem?
    private var previewOnFinish: (() -> Void)?
    private var previewLoopActive = false
    private var previewMeowCursor = 0
    private var configObserver: NSObjectProtocol?

    init(preferences: Preferences = .shared) {
        self.preferences = preferences
        let snap = preferences.audioSnapshot
        self.cfgSoundEnabled = snap.soundEnabled
        self.cfgVolume = snap.volume
        loadManifest()
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let t = idleTimer {
            if !timerRunning {
                t.resume()
            }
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

    private func ensureSetupLocked() {
        guard !isSetup else { return }
        isSetup = true

        let eng = AVAudioEngine()
        let mixer = AVAudioMixerNode()
        let lp = AVAudioPlayerNode()
        let lv = AVAudioUnitVarispeed()
        self.engine = eng
        self.masterMixer = mixer
        self.loopPlayer = lp
        self.loopVarispeed = lv

        eng.attach(mixer)
        eng.connect(mixer, to: eng.mainMixerNode, format: monoFormat)

        for _ in 0..<2 {
            let p = AVAudioPlayerNode()
            let v = AVAudioUnitVarispeed()
            eng.attach(p); eng.attach(v)
            eng.connect(p, to: v, format: monoFormat)
            eng.connect(v, to: mixer, format: monoFormat)
            shortNodes.append((p, v))
        }

        eng.attach(lp); eng.attach(lv)
        eng.connect(lp, to: lv, format: monoFormat)
        eng.connect(lv, to: mixer, format: monoFormat)
        lp.volume = 0

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.setEventHandler { [weak self] in self?.tickLocked() }
        idleTimer = t
        timerRunning = false

        // 监听音频硬件配置变化（蓝牙耳机/外接声卡热插拔），安全停节点防止 play() 抛出 ObjC 异常闪退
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
                self.activeFallPlayer = nil
                self.engineNeedsStop = false
                if let e = self.engine, e.isRunning {
                    e.stop()
                }
                self.suspendTimerIfNeededLocked()
            }
        }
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
        ensureSetupLocked()
        guard let eng = engine, let mixer = masterMixer else { return false }
        mixer.outputVolume = cfgSoundEnabled ? cfgVolume : 0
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

    /// 在解码完缓冲后、`player.play()` 前二次确认引擎仍处于运行态（规避蓝牙热插拔窗口期的 NSInternalInconsistencyException）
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
        return true
    }

    private func stopAllNodesLocked() {
        guard isSetup else { return }
        loopPlayer?.stop()
        loopPlaying = false
        activeLoopKey = nil
        loopTargetGain = 0
        loopCurrentGain = 0
        for n in shortNodes { n.player.stop() }
        shortActiveUntil = 0
        activeFallPlayer = nil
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
            for n in shortNodes { n.player.stop() }
            shortActiveUntil = 0
        }
        if restoreVolume, isSetup {
            masterMixer?.outputVolume = cfgSoundEnabled ? cfgVolume : 0
        }
        if let cb = previewOnFinish {
            previewOnFinish = nil
            DispatchQueue.main.async(execute: cb)
        }
    }

    private func decodeToMonoLocked(_ key: String) -> AVAudioPCMBuffer? {
        autoreleasepool {
            guard let info = meta[key] else { return nil }
            let name = (info.file as NSString).deletingPathExtension
            let ext = (info.file as NSString).pathExtension
            guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Sounds"),
                  let file = try? AVAudioFile(forReading: url) else {
                return nil
            }
            let frameCount = AVAudioFrameCount(file.length)
            guard frameCount > 0,
                  let srcBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
                return nil
            }
            do {
                try file.read(into: srcBuf)
            } catch {
                return nil
            }
            if srcBuf.format.sampleRate == monoFormat.sampleRate && srcBuf.format.channelCount == monoFormat.channelCount {
                return srcBuf
            }
            guard let converter = AVAudioConverter(from: srcBuf.format, to: monoFormat) else {
                return nil
            }
            let ratio = monoFormat.sampleRate / max(1.0, srcBuf.format.sampleRate)
            let dstCap = AVAudioFrameCount(ceil(Double(srcBuf.frameLength) * ratio)) + 64
            guard let dstBuf = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: dstCap) else {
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
            guard err == nil, dstBuf.frameLength > 0 else {
                return nil
            }
            return dstBuf
        }
    }

    private func loadBufferLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = buffers[key] { return cached }
        guard let buf = decodeToMonoLocked(key) else { return nil }
        buffers[key] = buf
        return buf
    }

    /// 循环音直接解码并切片写入 loopBuffers，绝不在 buffers 中保留全量拷贝
    private func loadLoopBufferLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = loopBuffers[key] { return cached }
        return autoreleasepool {
            guard let full = decodeToMonoLocked(key) else { return nil }
            guard let info = meta[key],
                  let ls = info.loopStart,
                  let ld = info.loopDuration else {
                loopBuffers[key] = full
                return full
            }
            let sr = full.format.sampleRate
            let startF = min(Int(ls * sr), max(0, Int(full.frameLength) - 1))
            let lenF = min(Int(ld * sr), Int(full.frameLength) - startF)
            guard lenF > 128,
                  let slice = AVAudioPCMBuffer(pcmFormat: full.format, frameCapacity: AVAudioFrameCount(lenF)),
                  let srcCh = full.floatChannelData,
                  let dstCh = slice.floatChannelData else {
                loopBuffers[key] = full
                return full
            }
            memcpy(dstCh[0], srcCh[0].advanced(by: startF), lenF * MemoryLayout<Float>.size)
            slice.frameLength = AVAudioFrameCount(lenF)
            loopBuffers[key] = slice
            return slice
        }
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
        let now = ProcessInfo.processInfo.systemUptime
        let gKey = group ?? key
        if let last = lastPlayedAt[gKey], now - last < gap { return }
        guard startEngineIfNeededLocked(),
              let buf = loadBufferLocked(key),
              ensureEngineRunningBeforePlayLocked(),
              !shortNodes.isEmpty else { return }
        lastPlayedAt[gKey] = now

        let slot = shortNodes[shortIdx]
        shortIdx = (shortIdx + 1) % shortNodes.count
        slot.player.stop()
        let jitter = 1.0 + Float.random(in: -0.5...0.5) * vary
        slot.speed.rate = max(0.5, min(2.0, rate * jitter))
        slot.player.volume = gain
        slot.player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        slot.player.play()
        let actualRate = slot.speed.rate
        let dur = Double(buf.frameLength) / max(1.0, buf.format.sampleRate) / Double(max(0.5, actualRate)) + 0.08
        shortActiveUntil = max(shortActiveUntil, now + dur)
        lastActivityTime = now
        if key == "fall" { activeFallPlayer = slot.player }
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
              let buf = loadLoopBufferLocked(key),
              ensureEngineRunningBeforePlayLocked() else { return }
        lp.stop()
        lv.rate = max(0.5, min(2.0, rate))
        lp.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
        lp.volume = 0.001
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
                // 空闲 1.5s 先停止短音节点再暂停引擎，避免持续唤醒 coreaudiod
                for n in shortNodes { n.player.stop() }
                shortActiveUntil = 0
                eng.pause()
            }
            if idleSec > 10.0 {
                let hasEvictable = !loopBuffers.isEmpty || buffers.keys.contains(where: { !Self.residentKeys.contains($0) })
                if engineNeedsStop || eng.isRunning || hasEvictable {
                    // 空闲 10s 彻底 stop（含 1.5s pause 态）并释放非常驻大 PCM 缓冲
                    eng.stop()
                    engineNeedsStop = false
                    evictNonResidentCachesLocked()
                }
                suspendTimerIfNeededLocked()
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
                    key = softKeys.randomElement()!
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
                    self.activeFallPlayer?.stop()
                    self.activeFallPlayer = nil
                }
                if next == .sleep {
                    self.sleepEnteredAt = ProcessInfo.processInfo.systemUptime
                }
            }
        }
    }

    /// 同步循环音效（`allowSleepLoop` 由调用方基于单一物理时钟传入，消除 14s 双时钟竞态）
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
            self.masterMixer?.outputVolume = enabled ? clamped : 0
            if !enabled {
                self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: false)
                self.stopAllNodesLocked()
                self.engine?.stop()
                self.engineNeedsStop = false
                self.evictNonResidentCachesLocked()
                self.suspendTimerIfNeededLocked()
            }
        }
    }

    func updateVolume() {
        let snap = preferences.audioSnapshot
        applyConfig(enabled: snap.soundEnabled, volume: snap.volume)
    }

    /// 设置面板试听接口（切短音时强制停循环音并回调旧 onFinish，消除鬼畜无限循环）
    func previewSound(_ kind: SoundPreviewKind, coat: CoatId, onFinish: (() -> Void)? = nil) {
        queue.async { [weak self] in
            autoreleasepool {
                guard let self else { return }
                // 先彻底终止上一条试听循环/短音定时器并确保旧回调触发
                self.finishPreviewStateLocked(stopLoop: true, stopShorts: false, restoreVolume: false)

                guard self.startEngineIfNeededLocked(),
                      let mixer = self.masterMixer else {
                    if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                    return
                }
                mixer.outputVolume = max(0.4, self.cfgVolume)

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

                if isLoop {
                    guard let lp = self.loopPlayer,
                          let lv = self.loopVarispeed,
                          let buf = self.loadLoopBufferLocked(key),
                          self.ensureEngineRunningBeforePlayLocked() else {
                        mixer.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    lp.stop()
                    lv.rate = max(0.5, min(2.0, rate))
                    lp.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
                    lp.volume = 0.01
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
                        self.masterMixer?.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = self.previewOnFinish {
                            self.previewOnFinish = nil
                            DispatchQueue.main.async(execute: cb)
                        }
                    }
                    self.previewStopWork = work
                    self.queue.asyncAfter(deadline: .now() + 3.0, execute: work)
                } else {
                    guard let buf = self.loadBufferLocked(key),
                          !self.shortNodes.isEmpty,
                          self.ensureEngineRunningBeforePlayLocked() else {
                        mixer.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
                        if let cb = onFinish { DispatchQueue.main.async(execute: cb) }
                        return
                    }
                    let slot = self.shortNodes[self.shortIdx]
                    self.shortIdx = (self.shortIdx + 1) % self.shortNodes.count
                    slot.player.stop()
                    slot.speed.rate = max(0.5, min(2.0, rate))
                    slot.player.volume = 1.0
                    slot.player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
                    slot.player.play()
                    let now = ProcessInfo.processInfo.systemUptime
                    let actualRate = slot.speed.rate
                    let dur = Double(buf.frameLength) / max(1.0, buf.format.sampleRate) / Double(max(0.5, actualRate)) + 0.08
                    self.shortActiveUntil = max(self.shortActiveUntil, now + dur)
                    self.previewOnFinish = onFinish
                    self.lastActivityTime = now

                    let delay = max(0.35, min(1.8, Double(buf.frameLength) / buf.format.sampleRate / Double(max(0.5, rate))))
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.previewStopWork = nil
                        self.masterMixer?.outputVolume = self.cfgSoundEnabled ? self.cfgVolume : 0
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

    /// 停止全部音频并回收非常驻缓冲；日常暂停默认异步，应用退出时传 `wait: true`
    func stopAll(wait: Bool = false) {
        let block: () -> Void = {
            guard self.isSetup else { return }
            self.finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: false)
            self.stopAllNodesLocked()
            self.engine?.stop()
            self.engineNeedsStop = false
            self.evictNonResidentCachesLocked()
            self.suspendTimerIfNeededLocked()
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

    /// 供回归测试模拟空闲 1.5s pause -> 10s stop 全路径（校验 `engineNeedsStop` 停机逻辑）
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

    /// 供 `--selftest`/`--logictest` 校验全部 14 段音频均可解码为 22.05kHz 单声道并立即释放临时缓冲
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

    /// 供回归测试模拟空闲 10s 停机与全缓存回收
    func evictCachesForTest() {
        queue.sync {
            guard isSetup else { return }
            finishPreviewStateLocked(stopLoop: true, stopShorts: true, restoreVolume: false)
            stopAllNodesLocked()
            engine?.stop()
            engineNeedsStop = false
            evictNonResidentCachesLocked(includeResident: true)
            suspendTimerIfNeededLocked()
        }
    }
}
