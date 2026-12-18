// CatDualTrackMixer.swift
// 按 kb/02-audio-quality-and-3a-spec.md 第三节实现“先麦克风人声 3A、后立体声伴奏绕过 3A 双总线混音 + 防爆音软限幅器”。

import Foundation

public final class CatDualTrackMixer {
    public static let sampleRate: Int = 48_000
    public static let stereoChannels: Int = 2
    public static let softLimitKnee: Float = 0.85
    public static let softLimitCeiling: Float = 0.99

    private let lock = NSLock()

    private var micMuted: Bool = true
    private var recordingVolumePercent: Int = 128 // 对齐 keke-iOS 默认 128 (0 ~ 200%)
    private var bgmPublishVolumePercent: Int = 80 // 0 ~ 100%
    private var bgmPlayoutVolumePercent: Int = 80 // 0 ~ 100%
    private var remoteMuted: Bool = false

    public init() {}

    public func setMicMuted(_ muted: Bool) {
        lock.lock()
        micMuted = muted
        lock.unlock()
    }

    public func setRecordingVolume(_ percent: Int) {
        lock.lock()
        recordingVolumePercent = max(0, min(200, percent))
        lock.unlock()
    }

    public func setBGMPublishVolume(_ percent: Int) {
        lock.lock()
        bgmPublishVolumePercent = max(0, min(100, percent))
        lock.unlock()
    }

    public func setBGMPlayoutVolume(_ percent: Int) {
        lock.lock()
        bgmPlayoutVolumePercent = max(0, min(100, percent))
        lock.unlock()
    }

    public func setRemoteMuted(_ muted: Bool) {
        lock.lock()
        remoteMuted = muted
        lock.unlock()
    }

    /// 防爆音软削波数学规范 (kb/02 第三节)：
    /// |x| <= 0.85 时线性直通 y = x；|x| > 0.85 时采用平滑 tanh 压缩曲线将峰值严格压制在 0.99 (-0.1 dBFS) 以内。
    @inline(__always)
    public static func softClipSample(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= softLimitKnee {
            return x
        }
        let headroom = softLimitCeiling - softLimitKnee // 0.14
        let compressed = softLimitKnee + headroom * tanh((absX - softLimitKnee) / headroom)
        return x >= 0 ? min(compressed, softLimitCeiling) : max(-compressed, -softLimitCeiling)
    }

    /// 混合上行推流总线 (Publish Bus, 48kHz 2ch Interleaved Float32 -> Int16)：
    /// - `processedVoiceStereo`：已经过人声 3A 处理的麦克风双声道样本（若输入单声道请先扩展为 L=R）；
    /// - `bgmStereo`：未过任何 3A 的原始高清立体声伴奏样本；
    /// - 注意：本地小游戏音效 (SFX) 严禁进入此函数，确保 `publish = false` 仅本机可听！
    public func mixPublishBusInt16(
        processedVoiceStereo: [Float],
        bgmStereo: [Float]?
    ) -> [Int16] {
        lock.lock()
        let voiceGain: Float = micMuted ? 0.0 : Float(recordingVolumePercent) / 100.0
        let bgmPubGain: Float = Float(bgmPublishVolumePercent) / 100.0
        lock.unlock()

        let count = processedVoiceStereo.count
        var out = [Int16](repeating: 0, count: count)

        for i in 0 ..< count {
            var mixed = processedVoiceStereo[i] * voiceGain
            if let bgm = bgmStereo, i < bgm.count {
                mixed += bgm[i] * bgmPubGain
            }
            let limited = Self.softClipSample(mixed)
            out[i] = Int16(max(-32767.0, min(32767.0, limited * 32767.0)))
        }
        return out
    }

    /// 混合本地监听总线 (Playout Bus, 48kHz 2ch Interleaved Float32)：
    /// 聚合远端队友下行混音流 + 本地伴奏监听 + SudGIP 小游戏本地音效池，并为外放态 AEC 提供远端参考信号 (Render Reference)。
    public func mixPlayoutBusFloat32(
        frameCountTimesChannels count: Int,
        remoteNetStereo: [Float]?,
        bgmStereo: [Float]?,
        localEffectsStereo: [(samples: [Float], volumePercent: Int)]
    ) -> [Float] {
        lock.lock()
        let isRemoteMuted = remoteMuted
        let bgmPlayGain: Float = Float(bgmPlayoutVolumePercent) / 100.0
        lock.unlock()

        var playout = [Float](repeating: 0.0, count: count)
        for i in 0 ..< count {
            var sum: Float = 0.0
            if !isRemoteMuted, let net = remoteNetStereo, i < net.count {
                sum += net[i]
            }
            if let bgm = bgmStereo, i < bgm.count {
                sum += bgm[i] * bgmPlayGain
            }
            for fx in localEffectsStereo where i < fx.samples.count {
                let fxGain = Float(max(0, min(100, fx.volumePercent))) / 100.0
                sum += fx.samples[i] * fxGain
            }
            playout[i] = Self.softClipSample(sum)
        }
        return playout
    }
}
