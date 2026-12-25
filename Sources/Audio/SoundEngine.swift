import AVFoundation
import Foundation

/// 14 段原网页音效引擎（懒加载解码、变速变调、无缝区间循环、空闲 1.5s 自动 pause 节能）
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

    private final class LoopChannel {
        let key: String
        let player = AVAudioPlayerNode()
        let varispeed = AVAudioUnitVarispeed()
        var playing = false
        var targetGain: Float = 0
        var currentGain: Float = 0
        var fadeSpeed: Float = 4.0

        init(key: String) { self.key = key }
    }

    private let queue = DispatchQueue(label: "catcursor.sound", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let masterMixer = AVAudioMixerNode()
    /// 统一双声道 PCM 格式，彻底避免单声道/双声道 .m4a 混接 AVAudioPlayerNode 崩溃
    private let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: 44100.0, channels: 2)!

    private var shortNodes: [(player: AVAudioPlayerNode, speed: AVAudioUnitVarispeed)] = []
    private var shortIdx = 0
    private var loopChannels: [String: LoopChannel] = [:]
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var loopBuffers: [String: AVAudioPCMBuffer] = [:]
    private var meta: [String: SoundMeta] = [:]
    private var lastPlayedAt: [String: TimeInterval] = [:]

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
        engine.connect(masterMixer, to: engine.mainMixerNode, format: stereoFormat)

        for _ in 0..<4 {
            let p = AVAudioPlayerNode()
            let v = AVAudioUnitVarispeed()
            engine.attach(p); engine.attach(v)
            engine.connect(p, to: v, format: stereoFormat)
            engine.connect(v, to: masterMixer, format: stereoFormat)
            shortNodes.append((p, v))
        }

        for lk in ["purr", "roll", "sleep"] {
            let ch = LoopChannel(key: lk)
            engine.attach(ch.player); engine.attach(ch.varispeed)
            engine.connect(ch.player, to: ch.varispeed, format: stereoFormat)
            engine.connect(ch.varispeed, to: masterMixer, format: stereoFormat)
            ch.player.volume = 0
            loopChannels[lk] = ch
        }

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

    private func loadBufferLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = buffers[key] { return cached }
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
        // 若源格式与引擎统一 stereoFormat 不一致，自动转换为 44.1kHz 双声道
        if srcBuf.format.sampleRate == stereoFormat.sampleRate && srcBuf.format.channelCount == stereoFormat.channelCount {
            buffers[key] = srcBuf
            return srcBuf
        }
        guard let converter = AVAudioConverter(from: srcBuf.format, to: stereoFormat) else {
            return nil
        }
        let ratio = stereoFormat.sampleRate / max(1.0, srcBuf.format.sampleRate)
        let dstCap = AVAudioFrameCount(ceil(Double(srcBuf.frameLength) * ratio)) + 64
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: stereoFormat, frameCapacity: dstCap) else {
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
        buffers[key] = dstBuf
        return dstBuf
    }

    private func loadLoopSliceLocked(_ key: String) -> AVAudioPCMBuffer? {
        if let cached = loopBuffers[key] { return cached }
        guard let full = loadBufferLocked(key),
              let info = meta[key],
              let ls = info.loopStart,
              let ld = info.loopDuration else {
            return buffers[key]
        }
        let sr = full.format.sampleRate
        let startF = min(Int(ls * sr), Int(full.frameLength) - 1)
        let lenF = min(Int(ld * sr), Int(full.frameLength) - startF)
        guard lenF > 256,
              let slice = AVAudioPCMBuffer(pcmFormat: full.format, frameCapacity: AVAudioFrameCount(lenF)),
              let srcCh = full.floatChannelData,
              let dstCh = slice.floatChannelData else {
            return full
        }
        let chCount = Int(full.format.channelCount)
        for c in 0..<chCount {
            memcpy(dstCh[c], srcCh[c].advanced(by: startF), lenF * MemoryLayout<Float>.size)
        }
        slice.frameLength = AVAudioFrameCount(lenF)
        loopBuffers[key] = slice
        return slice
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

    private func setLoopLocked(_ key: String, active: Bool, rate: Float = 1.0, fadeIn: Float = 0.35, fadeOut: Float = 0.6) {
        guard let ch = loopChannels[key] else { return }
        if active && Preferences.shared.soundEnabled {
            ch.targetGain = 1.0
            ch.fadeSpeed = 1.0 / max(0.05, fadeIn)
            if !ch.playing {
                guard startEngineIfNeededLocked(), let buf = loadLoopSliceLocked(key) else { return }
                ch.varispeed.rate = max(0.5, min(2.0, rate))
                ch.player.stop()
                ch.player.scheduleBuffer(buf, at: nil, options: .loops, completionHandler: nil)
                ch.player.volume = 0.001
                ch.currentGain = 0.001
                ch.player.play()
                ch.playing = true
            }
            lastActivityTime = ProcessInfo.processInfo.systemUptime
        } else {
            ch.targetGain = 0.0
            ch.fadeSpeed = 1.0 / max(0.05, fadeOut)
        }
    }

    private func tickLocked() {
        let dt: Float = 0.05
        var anyLoopActive = false
        for ch in loopChannels.values where ch.playing {
            let step = ch.fadeSpeed * dt
            if ch.currentGain < ch.targetGain {
                ch.currentGain = min(ch.targetGain, ch.currentGain + step)
            } else if ch.currentGain > ch.targetGain {
                ch.currentGain = max(ch.targetGain, ch.currentGain - step)
            }
            ch.player.volume = ch.currentGain
            if ch.targetGain <= 0 && ch.currentGain <= 0.005 {
                ch.player.stop()
                ch.playing = false
            } else {
                anyLoopActive = true
            }
        }
        if anyLoopActive {
            lastActivityTime = ProcessInfo.processInfo.systemUptime
        } else if engine.isRunning {
            let anyShort = shortNodes.contains { $0.player.isPlaying }
            if anyShort {
                lastActivityTime = ProcessInfo.processInfo.systemUptime
            } else if ProcessInfo.processInfo.systemUptime - lastActivityTime > 1.5 {
                // 空闲 1.5s 自动暂停，避免持续唤醒 coreaudiod
                engine.pause()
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
            self.setLoopLocked("purr", active: state == .purr360, rate: rate, fadeIn: 0.35, fadeOut: 0.6)
            self.setLoopLocked("roll", active: state == .roll, rate: 1.0, fadeIn: 0.08, fadeOut: 0.12)
            self.setLoopLocked("sleep", active: state == .sleep && (now - self.sleepEnteredAt) < 14.0, rate: rate, fadeIn: 1.2, fadeOut: 1.6)
        }
    }

    func updateVolume() {
        queue.async {
            self.masterMixer.outputVolume = Preferences.shared.soundEnabled ? Preferences.shared.volume : 0
            if !Preferences.shared.soundEnabled {
                for ch in self.loopChannels.values {
                    ch.player.stop()
                    ch.playing = false
                    ch.targetGain = 0
                }
                for n in self.shortNodes { n.player.stop() }
                if self.engine.isRunning { self.engine.pause() }
            }
        }
    }

    func stopAll() {
        queue.sync {
            for ch in loopChannels.values { ch.player.stop(); ch.playing = false }
            for n in shortNodes { n.player.stop() }
            if engine.isRunning { engine.pause() }
        }
    }

    /// 供 `--selftest` 校验全部 14 段音频均可正常解码
    func verifyAllSounds() -> [String] {
        let required = ["meow1", "meow2", "meow3", "meow4", "mew1", "mew2", "purr", "sleep", "pat", "pats", "rub", "drop", "fall", "roll"]
        return queue.sync {
            required.filter { loadBufferLocked($0) == nil }
        }
    }
}
