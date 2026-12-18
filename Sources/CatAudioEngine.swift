// CatAudioEngine.swift
// CatRTCKit 高音质双轨音频采集、伴奏/音效流式解码、人声 DSP (80Hz HPF + AGC) 与 200ms 说话光圈音量检测子引擎。
// 权威规范见 kb/02-audio-quality-and-3a-spec.md 与 kb/05-clients-ios-android-windows.md 第一节。

import Foundation
import AVFoundation

/// 二阶巴特沃斯 80Hz 高通滤波器 (仅在 voice_chat 档位启用，滤除手持麦克风喷麦与环境低频轰鸣；music_stereo 与 studio_direct 旁路以保留低音动态)。
public final class CatBiquadHPF80Hz {
    private let b0: Float
    private let b1: Float
    private let b2: Float
    private let a1: Float
    private let a2: Float

    private var x1L: Float = 0, x2L: Float = 0, y1L: Float = 0, y2L: Float = 0
    private var x1R: Float = 0, x2R: Float = 0, y1R: Float = 0, y2R: Float = 0

    public init(sampleRate: Float = 48_000, cutoffHz: Float = 80.0) {
        let omega = 2.0 * Float.pi * cutoffHz / sampleRate
        let cosW = cos(omega)
        let alpha = sin(omega) / sqrt(2.0)
        let a0 = 1.0 + alpha
        self.b0 = ((1.0 + cosW) * 0.5) / a0
        self.b1 = -(1.0 + cosW) / a0
        self.b2 = ((1.0 + cosW) * 0.5) / a0
        self.a1 = (-2.0 * cosW) / a0
        self.a2 = (1.0 - alpha) / a0
    }

    public func reset() {
        x1L = 0; x2L = 0; y1L = 0; y2L = 0
        x1R = 0; x2R = 0; y1R = 0; y2R = 0
    }

    public func processInterleavedStereo(_ samples: inout [Float]) {
        var i = 0
        while i + 1 < samples.count {
            let xL = samples[i]
            let yL = b0 * xL + b1 * x1L + b2 * x2L - a1 * y1L - a2 * y2L
            x2L = x1L; x1L = xL; y2L = y1L; y1L = yL
            samples[i] = yL

            let xR = samples[i + 1]
            let yR = b0 * xR + b1 * x1R + b2 * x2R - a1 * y1R - a2 * y2R
            x2R = x1R; x1R = xR; y2R = y1R; y1R = yR
            samples[i + 1] = yR
            i += 2
        }
    }
}

/// 仅针对麦克风人声轨的轻量自适应增益与底噪门限 (目标峰值约 -6 dBFS = 0.5，伴奏轨绝不经过此节点)。
public final class CatVoiceDSPChain {
    private let hpf80 = CatBiquadHPF80Hz()
    private var currentGain: Float = 1.0
    private let targetRMS: Float = 0.22 // 约 -13 dBFS RMS / -6 dBFS Peak
    private let maxGain: Float = 2.8
    private let minGain: Float = 0.4

    public init() {}

    public func processVoiceStereo(_ voiceStereo: inout [Float], profile: CatAudioProfile, nsLevel: Int) {
        // studio_direct 声卡原声直通档：100% Bit-Perfect 旁路一切软件处理 (kb/02 第一节)
        if profile == .studioDirect {
            return
        }

        if profile == .voiceChat {
            hpf80.processInterleavedStereo(&voiceStereo)
        }

        guard !voiceStereo.isEmpty else { return }

        var sumSq: Float = 0
        for s in voiceStereo {
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(voiceStereo.count))

        // 轻度底噪门限抑制（滤除环境空调/电流底噪，避免静音期 AGC 放大底噪）
        let gateThreshold: Float = nsLevel >= 2 ? 0.0045 : 0.0020
        if rms < gateThreshold && nsLevel > 0 {
            let atten: Float = nsLevel >= 2 ? 0.18 : 0.35
            for i in voiceStereo.indices {
                voiceStereo[i] *= atten
            }
            return
        }

        // 平滑包络自适应增益 (AGC)
        if rms > 0.005 {
            let desired = min(maxGain, max(minGain, targetRMS / rms))
            let coeff: Float = desired < currentGain ? 0.25 : 0.04 // 快攻慢放防呼吸效应
            currentGain += coeff * (desired - currentGain)
        }
        for i in voiceStereo.indices {
            voiceStereo[i] *= currentGain
        }
    }
}

/// 基于 AVAudioFile + AVAudioConverter 的真实伴奏解码器：将任意采样率/声道数的本地音频文件统一解码重采样为 48kHz 双声道 Float32，
/// 支持精确到毫秒的 getPosition / setPosition (Seek)、循环次数与播放状态机回调。
public final class CatBGMFileDecoder {
    private let lock = NSLock()
    private var stereo48kSamples: [Float] = []
    private var readSampleCursor: Int = 0 // 以交织 Float 索引计 (每帧 2 floats)
    private var remainingLoops: Int = 0   // -1 代表无限循环，0 代表当前遍播完即止
    private var isPlaying: Bool = false
    private var isPaused: Bool = false
    private var currentPath: String?

    public var onStateChanged: ((CatBackgroundPlayingState, String?, Any?) -> Void)?

    public init() {}

    public func start(urlOrPath: String, loopMode: Int) -> Int32 {
        let fileURL: URL
        if let parsed = URL(string: urlOrPath), parsed.isFileURL {
            fileURL = parsed
        } else {
            fileURL = URL(fileURLWithPath: urlOrPath)
        }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            onStateChanged?(.failed, urlOrPath, "file_not_found")
            return Int32(CatErrorCode.audioDeviceBusy)
        }

        do {
            let decoded = try Self.decodeAudioFileTo48kStereoFloat32(fileURL: fileURL)
            guard !decoded.isEmpty else {
                onStateChanged?(.failed, urlOrPath, "empty_audio")
                return Int32(CatErrorCode.audioDeviceBusy)
            }

            lock.lock()
            self.stereo48kSamples = decoded
            self.readSampleCursor = 0
            // 对齐声网 startAudioMixing cycle 语义: <= -1 为无限循环，>= 1 为总播放遍数
            if loopMode < 0 {
                self.remainingLoops = -1
            } else if loopMode <= 1 {
                self.remainingLoops = 0
            } else {
                self.remainingLoops = loopMode - 1
            }
            self.isPlaying = true
            self.isPaused = false
            self.currentPath = urlOrPath
            lock.unlock()

            onStateChanged?(.started, urlOrPath, loopMode)
            return Int32(CatErrorCode.ok)
        } catch {
            onStateChanged?(.failed, urlOrPath, error.localizedDescription)
            return Int32(CatErrorCode.audioDeviceBusy)
        }
    }

    public func pause() -> Int32 {
        lock.lock()
        guard isPlaying else {
            lock.unlock()
            return Int32(CatErrorCode.engineUninitialized)
        }
        isPaused = true
        let path = currentPath
        lock.unlock()
        onStateChanged?(.paused, path, nil)
        return Int32(CatErrorCode.ok)
    }

    public func resume() -> Int32 {
        lock.lock()
        guard isPlaying else {
            lock.unlock()
            return Int32(CatErrorCode.engineUninitialized)
        }
        isPaused = false
        let path = currentPath
        lock.unlock()
        onStateChanged?(.resumed, path, nil)
        return Int32(CatErrorCode.ok)
    }

    public func stop() -> Int32 {
        lock.lock()
        let wasActive = isPlaying
        isPlaying = false
        isPaused = false
        stereo48kSamples.removeAll(keepingCapacity: false)
        readSampleCursor = 0
        let path = currentPath
        currentPath = nil
        lock.unlock()

        if wasActive {
            onStateChanged?(.stopped, path, nil)
        }
        return Int32(CatErrorCode.ok)
    }

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPlaying
    }

    public var paused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPaused
    }

    public func currentPositionMs() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard isPlaying, !stereo48kSamples.isEmpty else { return 0 }
        let frames = readSampleCursor / CatDualTrackMixer.stereoChannels
        return (frames * 1000) / CatDualTrackMixer.sampleRate
    }

    public func durationMs() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let frames = stereo48kSamples.count / CatDualTrackMixer.stereoChannels
        return (frames * 1000) / CatDualTrackMixer.sampleRate
    }

    public func seek(positionMs: Int) -> Int32 {
        lock.lock()
        guard isPlaying, !stereo48kSamples.isEmpty else {
            lock.unlock()
            return Int32(CatErrorCode.engineUninitialized)
        }
        let clampedMs = max(0, positionMs)
        let targetFrame = (clampedMs * CatDualTrackMixer.sampleRate) / 1000
        let maxFrames = stereo48kSamples.count / CatDualTrackMixer.stereoChannels
        let safeFrame = min(targetFrame, max(0, maxFrames - 1))
        readSampleCursor = safeFrame * CatDualTrackMixer.stereoChannels
        lock.unlock()
        return Int32(CatErrorCode.ok)
    }

    /// 弹出下一帧立体声伴奏 PCM（例如 20ms = 960 frames * 2ch = 1920 floats）。若已播完自动触发 `.ended` 回调。
    public func pullStereoFloats(floatCount: Int) -> [Float]? {
        var didFinishPath: String?
        var output: [Float]?

        lock.lock()
        if isPlaying && !isPaused && !stereo48kSamples.isEmpty {
            var buf = [Float](repeating: 0, count: floatCount)
            var written = 0
            while written < floatCount {
                let avail = stereo48kSamples.count - readSampleCursor
                if avail <= 0 {
                    if remainingLoops == -1 {
                        readSampleCursor = 0
                        continue
                    } else if remainingLoops > 0 {
                        remainingLoops -= 1
                        readSampleCursor = 0
                        continue
                    } else {
                        isPlaying = false
                        didFinishPath = currentPath
                        currentPath = nil
                        break
                    }
                }
                let chunk = min(floatCount - written, avail)
                for k in 0 ..< chunk {
                    buf[written + k] = stereo48kSamples[readSampleCursor + k]
                }
                readSampleCursor += chunk
                written += chunk
            }
            output = buf
        }
        lock.unlock()

        if let finished = didFinishPath {
            onStateChanged?(.ended, finished, nil)
        }
        return output
    }

    public static func decodeAudioFileTo48kStereoFloat32(fileURL: URL) throws -> [Float] {
        let audioFile = try AVAudioFile(forReading: fileURL)
        let srcFormat = audioFile.processingFormat
        let totalSrcFrames = AVAudioFrameCount(max(0, audioFile.length))
        guard totalSrcFrames > 0 else { return [] }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(CatDualTrackMixer.sampleRate),
            channels: AVAudioChannelCount(CatDualTrackMixer.stereoChannels),
            interleaved: false
        ) else {
            return []
        }

        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: totalSrcFrames) else {
            return []
        }
        try audioFile.read(into: srcBuffer)

        let ratio = targetFormat.sampleRate / srcFormat.sampleRate
        let outCapacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 64
        guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity),
              let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            return []
        }

        var consumed = false
        var convError: NSError?
        _ = converter.convert(to: dstBuffer, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if let convError {
            throw convError
        }

        let frames = Int(dstBuffer.frameLength)
        guard frames > 0, let chData = dstBuffer.floatChannelData else { return [] }
        let left = chData[0]
        let right = dstBuffer.format.channelCount > 1 ? chData[1] : chData[0]

        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0 ..< frames {
            interleaved[i * 2] = left[i]
            interleaved[i * 2 + 1] = right[i]
        }
        return interleaved
    }
}

/// SudGIP 小游戏多路本地音效池 (`publish = false`，仅混入本地监听 Playout Bus，支持系统来电打断批量暂停与恢复)。
public final class CatLocalEffectPool {
    private struct EffectInstance {
        var samples: [Float]
        var cursor: Int
        var remainingLoops: Int // -1 无限循环
        var volumePercent: Int
    }

    private let lock = NSLock()
    private var effects: [String: EffectInstance] = [:]
    private var allPausedForInterruption: Bool = false

    public init() {}

    public func playEffect(key: String, filePath: String, loops: Int, volume: Int) -> Bool {
        guard !key.isEmpty, !filePath.isEmpty else { return false }
        let url = URL(fileURLWithPath: filePath)
        guard FileManager.default.fileExists(atPath: url.path),
              let pcm = try? CatBGMFileDecoder.decodeAudioFileTo48kStereoFloat32(fileURL: url),
              !pcm.isEmpty else {
            return false
        }

        let remLoops: Int
        if loops < 0 {
            remLoops = -1
        } else if loops <= 1 {
            remLoops = 0
        } else {
            remLoops = loops - 1
        }

        lock.lock()
        effects[key] = EffectInstance(
            samples: pcm,
            cursor: 0,
            remainingLoops: remLoops,
            volumePercent: max(0, min(100, volume))
        )
        lock.unlock()
        return true
    }

    public func setVolume(key: String, volume: Int) {
        lock.lock()
        if var inst = effects[key] {
            inst.volumePercent = max(0, min(100, volume))
            effects[key] = inst
        }
        lock.unlock()
    }

    public func stopEffect(key: String) {
        lock.lock()
        effects.removeValue(forKey: key)
        lock.unlock()
    }

    public func stopAll() {
        lock.lock()
        effects.removeAll()
        lock.unlock()
    }

    public func setInterruptedPaused(_ paused: Bool) {
        lock.lock()
        allPausedForInterruption = paused
        lock.unlock()
    }

    public var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return effects.count
    }

    public func pullActiveEffectFrames(floatCount: Int) -> [(samples: [Float], volumePercent: Int)] {
        lock.lock()
        defer { lock.unlock() }
        guard !allPausedForInterruption, !effects.isEmpty else { return [] }

        var out: [(samples: [Float], volumePercent: Int)] = []
        var finishedKeys: [String] = []

        for (key, var inst) in effects {
            var buf = [Float](repeating: 0, count: floatCount)
            var written = 0
            while written < floatCount {
                let avail = inst.samples.count - inst.cursor
                if avail <= 0 {
                    if inst.remainingLoops == -1 {
                        inst.cursor = 0
                        continue
                    } else if inst.remainingLoops > 0 {
                        inst.remainingLoops -= 1
                        inst.cursor = 0
                        continue
                    } else {
                        finishedKeys.append(key)
                        break
                    }
                }
                let n = min(floatCount - written, avail)
                for k in 0 ..< n {
                    buf[written + k] = inst.samples[inst.cursor + k]
                }
                inst.cursor += n
                written += n
            }
            effects[key] = inst
            out.append((samples: buf, volumePercent: inst.volumePercent))
        }

        for k in finishedKeys {
            effects.removeValue(forKey: k)
        }
        return out
    }
}

/// 综合双轨音频引擎 (`CatAudioEngine`)：串联麦克风人声 3A、伴奏解码器、本地音效池、双总线软限幅混音器与音量电平表。
public final class CatAudioEngine {
    public static let framesPer20Ms = 960
    public static let stereoFloatsPer20Ms = framesPer20Ms * 2 // 1920

    public let mixer = CatDualTrackMixer()
    public let voiceDSP = CatVoiceDSPChain()
    public let bgmDecoder = CatBGMFileDecoder()
    public let effectPool = CatLocalEffectPool()

    private let lock = NSLock()
    private var profile: CatAudioProfile = .musicStereo
    private var aiNsLevel: Int = 1
    private var lastLocalVolume0To255: Int = 0

    public init() {}

    public func configure(profile: CatAudioProfile, aiNsLevel: Int) {
        lock.lock()
        self.profile = profile
        self.aiNsLevel = aiNsLevel
        lock.unlock()
    }

    public var currentLocalVolume0To255: Int {
        lock.lock()
        defer { lock.unlock() }
        return lastLocalVolume0To255
    }

    /// 渲染一个 20ms (48kHz 2ch = 1920 floats) 音频周期：
    /// 返回 `(publishPcmInt16, playoutPcmFloat32, localVolume0To255)`。
    public func render20MsCycle(
        capturedMicStereo: [Float],
        remoteDownlinkStereo: [Float]?
    ) -> (publishInt16: [Int16], playoutFloat32: [Float], volume0To255: Int) {
        lock.lock()
        let curProfile = profile
        let curNsLevel = aiNsLevel
        lock.unlock()

        var voice = capturedMicStereo.count == Self.stereoFloatsPer20Ms
            ? capturedMicStereo
            : [Float](repeating: 0, count: Self.stereoFloatsPer20Ms)

        // 1. 仅麦克风人声经过 3A / 80Hz HPF / AGC
        voiceDSP.processVoiceStereo(&voice, profile: curProfile, nsLevel: curNsLevel)

        // 2. 拉取未过 3A 的纯净立体声伴奏与仅本地播放的小游戏音效
        let bgmChunk = bgmDecoder.pullStereoFloats(floatCount: Self.stereoFloatsPer20Ms)
        let fxChunks = effectPool.pullActiveEffectFrames(floatCount: Self.stereoFloatsPer20Ms)

        // 3. 分别混合上行推流总线 (无本地音效!) 与本地监听总线
        let publishPcm = mixer.mixPublishBusInt16(processedVoiceStereo: voice, bgmStereo: bgmChunk)
        let playoutPcm = mixer.mixPlayoutBusFloat32(
            frameCountTimesChannels: Self.stereoFloatsPer20Ms,
            remoteNetStereo: remoteDownlinkStereo,
            bgmStereo: bgmChunk,
            localEffectsStereo: fxChunks
        )

        let vol = Self.computeVolume0To255(fromInt16: publishPcm)
        lock.lock()
        lastLocalVolume0To255 = vol
        lock.unlock()

        return (publishPcm, playoutPcm, vol)
    }

    /// 将 PCM 能量映射为与声网一致的 `0 ~ 255` 音量值（`> 15` 判定为麦位说话光圈闪烁，见 kb/03 第二节）。
    public static func computeVolume0To255(fromInt16 pcm: [Int16]) -> Int {
        guard !pcm.isEmpty else { return 0 }
        var sumSq: Double = 0
        for s in pcm {
            let norm = Double(s) / 32768.0
            sumSq += norm * norm
        }
        let rms = sqrt(sumSq / Double(pcm.count))
        if rms < 1e-5 { return 0 }
        // -60 dBFS -> 0, 0 dBFS -> 255 对数人耳响度映射
        let db = max(-60.0, min(0.0, 20.0 * log10(rms)))
        let scaled = Int(((db + 60.0) / 60.0) * 255.0)
        return max(0, min(255, scaled))
    }
}
