import AVFoundation
import Foundation

/// 14 段原网页音效引擎（22.05kHz 单声道懒加载、3 节点极简拓扑、空闲 1.5s pause / 10s stop 回收大缓冲）
final class SoundEngine {
    static let shared = SoundEngine()

    private struct ManifestFile: Decodable {
        let sounds: [String: SoundMeta]
    }

    private struct SoundMeta: Decodable {
        let file: String
        let loopStart: Double?
        let loopDuration: Double?
    }

    private let queue = DispatchQueue(label: "catcursor.sound", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let masterMixer = AVAudioMixerNode()
    /// 统一 22.05kHz 单声道 PCM 格式（原始 .m4a 全为单声道，较 44.1kHz 双声道直降 75% 内存）
    private let monoFormat = AVAudioFormat(standardFormatWithSampleRate: 22050.0, channels: 1)!

    /// 短音仅保留 2 路槽位（覆盖并发拍爪/喵叫）
    private var shortNodes: [(player: AVAudioPlayerNode, speed: AVAudioUnitVarispeed)] = []
    private var shortIdx = 0

    /// 互斥循环音合并为单路（purr / roll / sleep 不会同时发声，AVAudioUnitVarispeed 总数由 7 压至 3）
    private let loopPlayer = AVAudioPlayerNode()
    private let loopVarispeed = AVAudioUnitVarispeed()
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
    private var lastActivityTime: TimeInterval = 0
    private var sleepEnteredAt: TimeInterval = 0
    private var meowIndex = 0
    private var activeFallPlayer: AVAudioPlayerNode?
    private var idleTimer: DispatchSourceTimer?

    private init() {
        loadManifest()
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

        engine.attach(masterMixer)
        engine.connect(masterMixer, to: engine.mainMixerNode, format: monoFormat)

        for _ in 0..<2 {
            let p = AVAudioPlayerNode()
            let v = AVAudioUnitVarispeed()
            engine.attach(p); engine.attach(v)
            engine.connect(p, to: v, format: monoFormat)
            engine.connect(v, to: masterMixer, format: monoFormat)
            shortNodes.append((p, v))
        }

        engine.attach(loopPlayer); engine.attach(loopVarispeed)
        engine.connect(loopPlayer, to: loopVarispeed, format: monoFormat)
        engine.connect(loopVarispeed, to: masterMixer, format: monoFormat)
        loopPlayer.volume = 0

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.05, repeating: 0.05)
        t.setEventHandler { [weak self] in self?.tickLocked() }
        t.resume()
        idleTimer = t
    }

    private func startEngineIfNeededLocked() -> Bool {
        ensureSetupLocked()
        masterMixer.outputVolume = Preferences.shared.soundEnabled ? Preferences.shared.volume : 0
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                return false
            }
        }
        lastActivityTime = ProcessInfo.processInfo.systemUptime
        return true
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
        guard Preferences.shared.soundEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let gKey = group ?? key
        if let last = lastPlayedAt[gKey], now - last < gap { return }
        guard startEngineIfNeededLocked(), let buf = loadBufferLocked(key) else { return }
        lastPlayedAt[gKey] = now

        let slot = shortNodes[shortIdx]
        shortIdx = (shortIdx + 1) % shortNodes.count
        slot.player.stop()
        let jitter = 1.0 + Float.random(in: -0.5...0.5) * vary
        slot.speed.rate = max(0.5, min(2.0, rate * jitter))
        slot.player.volume = gain
        slot.player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        slot.player.play()
        if key == "fall" { activeFallPlayer = slot.player }
    }

    private func setLoopLocked(_ desiredKey: String?, rate: Float = 1.0, fadeIn: Float = 0.35, fadeOut: Float = 0.6) {
        guard let key = desiredKey, Preferences.shared.soundEnabled else {
            if loopPlaying {
                loopTargetGain = 0.0
                loopFadeSpeed = 1.0 / max(0.05, fadeOut)
            }
            return
        }

        if loopPlaying && activeLoopKey == key {
            loopTargetGain = 1.0
            loopFadeSpeed = 1.0 / max(0.05, fadeIn)
            loopVarispeed.rate = max(0.5, min(2.0, rate))
            lastActivityTime = ProcessInfo.processInfo.systemUptime
            return
        }

        guard startEngineIfNeededLocked(), let buf = loadLoopBufferLocked(key) else { return }
        loopPlayer.stop()
        loopVarispeed.rate = max(0.5, min(2.0, rate))
        loopPlayer.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
        loopPlayer.volume = 0.001
        loopCurrentGain = 0.001
        loopTargetGain = 1.0
        loopFadeSpeed = 1.0 / max(0.05, fadeIn)
        activeLoopKey = key
        loopPlaying = true
        loopPlayer.play()
        lastActivityTime = ProcessInfo.processInfo.systemUptime
    }

    private func tickLocked() {
        let dt: Float = 0.05
        var anyLoopActive = false
        if loopPlaying {
            let step = loopFadeSpeed * dt
            if loopCurrentGain < loopTargetGain {
                loopCurrentGain = min(loopTargetGain, loopCurrentGain + step)
            } else if loopCurrentGain > loopTargetGain {
                loopCurrentGain = max(loopTargetGain, loopCurrentGain - step)
            }
            loopPlayer.volume = loopCurrentGain
            if loopTargetGain <= 0 && loopCurrentGain <= 0.005 {
                loopPlayer.stop()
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

        let anyShort = shortNodes.contains { $0.player.isPlaying }
        if anyShort {
            lastActivityTime = now
            return
        }

        let idleSec = now - lastActivityTime
        if engine.isRunning && idleSec > 1.5 {
            // 空闲 1.5s 自动暂停，避免持续唤醒 coreaudiod
            engine.pause()
        }
        if idleSec > 10.0 {
            let hasEvictable = !loopBuffers.isEmpty || buffers.keys.contains(where: { !Self.residentKeys.contains($0) })
            if engine.isRunning || hasEvictable {
                // 空闲 10s 彻底 stop 并释放非常驻大 PCM 缓冲（仅保留 ~30 KB 的 pat/pats）
                engine.stop()
                evictNonResidentCachesLocked()
            }
        }
    }

    // MARK: - 公开调用接口

    func playMeow(loud: Float, coat: CoatId) {
        queue.async {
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

    func playPaw(_ side: PawSide) {
        queue.async {
            self.playShortLocked(side == .both ? "pats" : "pat", rate: 1.0, vary: 0.16, gain: 1.0, gap: 0.04)
        }
    }

    func onStateChange(_ next: ClipId, prev: ClipId) {
        queue.async {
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

    func syncLoops(state: ClipId, coat: CoatId) {
        queue.async {
            let rate = coat.config.playbackRate
            let now = ProcessInfo.processInfo.systemUptime
            if state == .purr360 {
                self.setLoopLocked("purr", rate: rate, fadeIn: 0.35, fadeOut: 0.6)
            } else if state == .roll {
                self.setLoopLocked("roll", rate: 1.0, fadeIn: 0.08, fadeOut: 0.12)
            } else if state == .sleep && (now - self.sleepEnteredAt) < 14.0 {
                self.setLoopLocked("sleep", rate: rate, fadeIn: 1.2, fadeOut: 1.6)
            } else {
                let fadeOut: Float = (self.activeLoopKey == "roll") ? 0.12 : (self.activeLoopKey == "sleep" ? 1.6 : 0.6)
                self.setLoopLocked(nil, fadeOut: fadeOut)
            }
        }
    }

    func updateVolume() {
        queue.async {
            self.masterMixer.outputVolume = Preferences.shared.soundEnabled ? Preferences.shared.volume : 0
            if !Preferences.shared.soundEnabled {
                self.loopPlayer.stop()
                self.loopPlaying = false
                self.activeLoopKey = nil
                self.loopTargetGain = 0
                for n in self.shortNodes { n.player.stop() }
                if self.engine.isRunning { self.engine.pause() }
            }
        }
    }

    func stopAll() {
        queue.sync {
            loopPlayer.stop()
            loopPlaying = false
            activeLoopKey = nil
            loopTargetGain = 0
            for n in shortNodes { n.player.stop() }
            if engine.isRunning { engine.pause() }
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
            loopPlayer.stop()
            loopPlaying = false
            activeLoopKey = nil
            loopTargetGain = 0
            for n in shortNodes { n.player.stop() }
            engine.stop()
            evictNonResidentCachesLocked(includeResident: true)
        }
    }
}
