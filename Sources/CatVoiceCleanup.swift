import Foundation
import Accelerate
#if canImport(LiveKit)
import LiveKit
#else
import LiveKitClient
#endif

// Secondary stage after WebRTC's software AEC. Keep a bounded ring of mono
// render blocks in memory, never hold up playout waiting for the microphone.
final class CatRenderHistory: NSObject, AudioCustomProcessingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var reference = [Float](repeating: 0, count: 480 * 26)
    private var blockSize = 0
    private var index = 0
    private var valid = 0
    private var lastRender: TimeInterval = 0

    func reset() {
        lock.lock()
        index = 0
        valid = 0
        lastRender = 0
        lock.unlock()
    }

    func audioProcessingInitialize(sampleRate: Int, channels: Int) { reset() }
    func audioProcessingRelease() { reset() }
    func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
        guard (1...2).contains(audioBuffer.channels) else { return }
        push(audioBuffer.rawBuffer(forChannel: 0),
             audioBuffer.channels == 2 ? audioBuffer.rawBuffer(forChannel: 1) : nil,
             frames: audioBuffer.frames, now: ProcessInfo.processInfo.systemUptime)
    }

    func push(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, frames: Int, now: TimeInterval) {
        guard frames > 0, frames <= 480, lock.try() else { return }
        defer { lock.unlock() }
        if blockSize != frames || now - lastRender > 0.12 { index = 0; valid = 0 }
        lastRender = now
        blockSize = frames
        let offset = index * frames
        for i in 0..<frames {
            reference[offset + i] = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i]
        }
        index = (index + 1) % 26
        valid = min(26, valid + 1)
    }

    /// Project onto one coherent lag. A high normalized correlation and a
    /// second matching frame are required before removing any reference.
    func match(_ mic: UnsafePointer<Float>, frames n: Int, now: TimeInterval,
               into result: UnsafeMutablePointer<Float>) -> (lag: Int, coherence: Float)? {
        guard n > 0, lock.try() else { return nil }
        defer { lock.unlock() }
        guard n == blockSize, now >= lastRender, now - lastRender < 0.08 else { return nil }
        var energy: Float = 0
        vDSP_svesq(mic, 1, &energy, vDSP_Length(n))
        guard energy.isFinite, energy > Float(n) else { return nil }
        return reference.withUnsafeBufferPointer { history in
            var best: Float = 0.40
            var found: Int?
            for lag in 0..<valid {
                let start = (index + 25 - lag) % 26
                let block = history.baseAddress! + start * n
                var power: Float = 0, dot: Float = 0
                vDSP_svesq(block, 1, &power, vDSP_Length(n))
                guard power > 16 * Float(n) else { continue }
                vDSP_dotpr(mic, 1, block, 1, &dot, vDSP_Length(n))
                let score = dot * dot / (power * energy)
                if score > best && score.isFinite { best = score; found = lag }
            }
            guard let lag = found else { return nil }
            let start = (index + 25 - lag) % 26
            result.update(from: history.baseAddress! + start * n, count: n)
            return (lag, best)
        }
    }
}

/// Conservative residual suppression for the microphone bus. Music is mixed
/// later. Coherent echo is subtracted, not attenuated together with speech.
final class CatVoiceCleanup {
    let history = CatRenderHistory()
    private var mic = [Float](repeating: 0, count: 480)
    private var matched = [Float](repeating: 0, count: 480)
    private var lastLag: Int?
    private var noise: Float = 0
    private var gain: Float = 1
    private var hangover = 0
    private var trained = 0
    private var size = 0
    private(set) var processed = false

    func reset() {
        lastLag = nil
        trained = 0
        hangover = 0
        gain = 1
        noise = 0
        processed = false
    }

    private func subtractEcho(_ channel: UnsafeMutablePointer<Float>, _ count: Int) {
        var power: Float = 0, dot: Float = 0, energy: Float = 0
        let n = vDSP_Length(count)
        vDSP_svesq(matched, 1, &power, n)
        vDSP_svesq(channel, 1, &energy, n)
        vDSP_dotpr(channel, 1, matched, 1, &dot, n)
        guard power > 0, energy > 0, dot * dot > 0.35 * power * energy else { return }
        var amount = -max(-1, min(1, dot / power)) * 0.95
        vDSP_vsma(matched, 1, &amount, channel, 1, channel, 1, n)
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                 frames n: Int, rate: Int, now: TimeInterval) {
        guard (80...480).contains(n), rate == n * 100 else { return }
        if size != n { reset(); size = n }
        processed = true
        for i in 0..<n { mic[i] = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i] }
        let match = history.match(mic, frames: n, now: now, into: &matched)
        if let m = match, let old = lastLag, abs(m.lag - old) <= 1 {
            subtractEcho(left, n)
            if let right { subtractEcho(right, n) }
        }
        lastLag = match?.lag

        // Learn the residual noise floor only from quiet, unpredictable
        // blocks. A speech onset, tonal signal or sustained level rise freezes
        // the estimator. A linked gain preserves the stereo image.
        var energy: Float = 0, cross: Float = 0
        let nSamples = vDSP_Length(n)
        let dominant: UnsafeMutablePointer<Float>
        vDSP_svesq(left, 1, &energy, nSamples)
        var second: Float = 0
        if let right { vDSP_svesq(right, 1, &second, nSamples) }
        if let right, second > energy { dominant = right; energy = second } else { dominant = left }
        vDSP_dotpr(dominant, 1, dominant + 1, 1, &cross, vDSP_Length(n - 1))
        guard energy.isFinite else { reset(); return }
        let power = energy / Float(n)
        let voiced = abs(cross) > 0.62 * energy || power > 360_000 ||
            (trained >= 10 && power > max(144, 4 * noise))
        if voiced {
            hangover = 10
        } else if hangover > 0 {
            hangover -= 1
        } else if power > 1 {
            if trained == 0 { noise = power }
            noise += (power < noise ? 0.16 : 0.035) * (power - noise)
            trained = min(100, trained + 1)
        }
        var target: Float = 1
        if !voiced && hangover == 0 && trained >= 10 {
            target = max(0.30, 1 - 1.1 * noise / max(power, 1))
        }
        let next = gain + (target > gain ? 1 : 0.16) * (target - gain)
        if next != 1 || gain != 1 {
            let step = (next - gain) / Float(n)
            for i in 0..<n {
                let value = gain + step * Float(i + 1)
                left[i] *= value
                right?[i] *= value
            }
        }
        gain = next
    }
}
