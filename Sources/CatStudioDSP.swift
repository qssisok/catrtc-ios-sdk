import Foundation

public enum CatVoiceEffect: String, Sendable { case original, bright, deep }
public enum CatReverb: String, Sendable { case off, room, hall }

// One instance per channel. Read two cross-faded delay heads at the requested
// pitch ratio without changing the duration of a capture buffer.
final class CatVoiceChannel {
    private var pitch = [Float](repeating: 0, count: 4096)
    private var early = [Float](repeating: 0, count: 4096)
    private var late = [Float](repeating: 0, count: 4096)
    private var index = 0
    private var phase: Float = 0
    private var valid = 0

    func reset() { index = 0; phase = 0; valid = 0 }

    @inline(__always) private func tap(_ delay: Float) -> Float {
        let n = Int(delay)
        guard valid > n else { return 0 }
        let a = pitch[(index - n) & 4095]
        return a + (pitch[(index - n - 1) & 4095] - a) * (delay - Float(n))
    }

    func process(_ input: Float, rate: Int, effect: CatVoiceEffect, reverb: CatReverb) -> Float {
        if effect == .original && reverb == .off { return input }
        var value = input
        if effect != .original {
            pitch[index] = input
            let width = Float(rate) * 0.04
            let other = phase < 0.5 ? phase + 0.5 : phase - 0.5
            let weight = 1 - abs(2 * phase - 1)
            value = tap(2 + width * phase) * weight + tap(2 + width * other) * (1 - weight)
            phase += (effect == .bright ? -0.25 : 0.20) / width
            if phase < 0 { phase += 1 }
            if phase >= 1 { phase -= 1 }
        }
        if reverb != .off {
            let hall = reverb == .hall
            let a = rate * (hall ? 47 : 19) / 1000
            let b = rate * (hall ? 71 : 31) / 1000
            let x = valid >= a ? early[(index - a) & 4095] : 0
            let y = valid >= b ? late[(index - b) & 4095] : 0
            let feedback: Float = hall ? 0.48 : 0.28
            early[index] = value + (x + y) * feedback
            late[index] = value + (y - x) * feedback
            value = value * 0.86 + (x + y) * (hall ? 0.22 : 0.14)
        }
        valid = min(4096, valid + 1)
        index = (index + 1) & 4095
        return value
    }
}

// All storage is allocated before capture starts. The caller serializes access.
final class CatStereoQueue {
    private var data: [SIMD2<Float>]
    private var head = 0
    private(set) var count = 0
    init(_ capacity: Int) { data = .init(repeating: .zero, count: capacity) }
    func clear() { head = 0; count = 0 }
    func write(_ pair: SIMD2<Float>) {
        if count == data.count { skip(1) }
        data[(head + count) % data.count] = pair
        count += 1
    }
    func skip(_ frames: Int) {
        let consumed = min(count, frames)
        head = (head + consumed) % data.count
        count -= consumed
    }
    func read() -> SIMD2<Float>? {
        guard count > 0 else { return nil }
        defer { skip(1) }
        return data[head]
    }
}

// Shared by the real WebRTC post-processor and the signal tests.
// WebRTC exposes planar signed 16-bit amplitudes stored in Float buffers.
final class CatStudioDSP {
    let backing = CatStereoQueue(5760)
    let monitor = CatStereoQueue(1920)
    private let left = CatVoiceChannel(), right = CatVoiceChannel()
    var effect = CatVoiceEffect.original { didSet { resetVoice() } }
    var reverb = CatReverb.off { didSet { resetVoice() } }
    var micMuted = false { didSet { if micMuted { resetVoice() } } }
    var ear = false { didSet { monitor.clear() } }
    var earVolume = 50
    var publishVolume = 80 { didSet { if publishVolume == 0 { backing.clear() } } }
    var sentMusic = false
    var channels: Int?
    var peak: Int?

    func resetVoice() {
        left.reset()
        right.reset()
        monitor.clear()
        peak = nil
    }

    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>?, frames: Int, rate: Int, direct: Bool = false) {
        guard frames > 0, rate >= 8000, rate <= 48000 else {
            for i in 0..<max(0, frames) { l[i] = 0; r?[i] = 0 }
            return
        }
        let effect: CatVoiceEffect = direct ? .original : self.effect
        let reverb: CatReverb = direct ? .off : self.reverb
        channels = r == nil ? 1 : 2
        var energy: Float = 0
        let step = 48000 / rate
        for i in 0..<frames {
            let a = micMuted ? 0 : l[i] / 32768
            let b = micMuted ? 0 : (r?[i] ?? l[i]) / 32768
            energy += (a * a + b * b) * 0.5
            let x = micMuted ? 0 : left.process(a, rate: rate, effect: effect, reverb: reverb)
            let y = r == nil ? x : (micMuted ? 0 : right.process(b, rate: rate, effect: effect, reverb: reverb))
            let width = step * rate == 48000 ? step : ((i + 1) * 48000 / rate - i * 48000 / rate)
            if ear && !micMuted {
                for _ in 0..<width { monitor.write(SIMD2(x, y) * (Float(earVolume) * 0.01)) }
            }
            var music = SIMD2<Float>.zero
            let mixed = publishVolume > 0 && backing.count > 0
            if mixed {
                for _ in 0..<width { music += backing.read() ?? .zero }
                music *= Float(publishVolume) * 0.01 / Float(width)
                sentMusic = true
            }
            if mixed || effect != .original || reverb != .off {
                l[i] = CatDualTrackMixer.softClipSample(x + (r == nil ? (music.x + music.y) * 0.5 : music.x)) * 32768
                r?[i] = CatDualTrackMixer.softClipSample(y + music.y) * 32768
            } else if micMuted {
                l[i] = 0
                r?[i] = 0
            }
        }
        if !micMuted && energy.isFinite {
            let db = 10 * log10(max(1e-10, energy / Float(frames)))
            peak = max(peak ?? 0, Int(min(100, max(0, (db + 60) * 100 / 60)).rounded()))
        }
    }
}
