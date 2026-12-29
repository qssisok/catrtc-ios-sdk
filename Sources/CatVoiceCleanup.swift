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

    // Copy at most 260 ms under the lock. Correlation and refinement run on
    // the capture side after the renderer is free to write the next frame.
    func snapshot(frames n: Int, now: TimeInterval, into copy: UnsafeMutablePointer<Float>) -> Int {
        guard n > 0, lock.try() else { return 0 }
        defer { lock.unlock() }
        guard n == blockSize, now >= lastRender, now - lastRender < 0.08 else { return 0 }
        let tail = (valid - index) * n
        reference.withUnsafeBufferPointer { history in
            if tail > 0 { copy.update(from: history.baseAddress! + index * n, count: tail) }
            copy.advanced(by: tail).update(from: history.baseAddress!, count: index * n)
        }
        return valid * n
    }
}

/// Find coherent reflections even between 10 ms block boundaries. Normalize
/// every lag by its own energy. All scratch storage is owned by this session.
private final class CatEchoSearch {
    var render = [Float](repeating: 0, count: 480 * 26)
    private var dots = [Float](repeating: 0, count: 480 * 25 + 1)
    private var energy = [Float](repeating: 0, count: 480 * 25 + 1)
    private let ones = [Float](repeating: 1, count: 480)
    private var squares = [Float](repeating: 0, count: 480 * 26)
    private var offsets = 0

    func prepare(_ count: Int, frame n: Int) {
        offsets = count - n + 1
        guard offsets > 0 else { return }
        vDSP_vsq(render, 1, &squares, 1, vDSP_Length(count))
        vDSP_conv(squares, 1, ones, 1, &energy, 1, vDSP_Length(offsets), vDSP_Length(n))
    }

    func match(_ mic: UnsafePointer<Float>, frame n: Int,
               into result: UnsafeMutablePointer<Float>) -> Int? {
        guard offsets > 0 else { return nil }
        var power: Float = 0
        vDSP_svesq(mic, 1, &power, vDSP_Length(n))
        guard power.isFinite, power > Float(n) else { return nil }
        let length = vDSP_Length(offsets)
        vDSP_conv(render, 1, mic, 1, &dots, 1, length, vDSP_Length(n))
        var floor = 16 * Float(n)
        vDSP_vthr(energy, 1, &floor, &squares, 1, length)
        dots.withUnsafeMutableBufferPointer { values in
            let p = values.baseAddress!
            vDSP_vsq(p, 1, p, 1, length)
            vDSP_vdiv(squares, 1, p, 1, p, 1, length)
        }
        var maxScore: Float = 0, offset: vDSP_Length = 0
        vDSP_maxvi(dots, 1, &maxScore, &offset, length)
        guard maxScore.isFinite, maxScore > 0.32 * power, energy[Int(offset)] >= floor else { return nil }
        render.withUnsafeBufferPointer { result.update(from: $0.baseAddress! + Int(offset), count: n) }
        return offsets - 1 - Int(offset)
    }
}

/// Conservative residual suppression for the microphone bus. Music is mixed
/// later. Coherent echo is subtracted, not attenuated together with speech.
final class CatVoiceCleanup {
    let history = CatRenderHistory()
    private var mic = [Float](repeating: 0, count: 480)
    private var matched = [Float](repeating: 0, count: 480)
    private let search = CatEchoSearch()
    private var direct: Int?
    private var reflection: Int?
    private var noise: Float = 0
    private var gain: Float = 1
    private var hangover = 0
    private var trained = 0
    private var size = 0
    private(set) var processed = false
    private(set) var usedReference = false

    func reset() {
        direct = nil
        reflection = nil
        trained = 0
        hangover = 0
        gain = 1
        noise = 0
        processed = false
        usedReference = false
    }

    private func subtractEcho(_ channel: UnsafeMutablePointer<Float>, _ count: Int) {
        var power: Float = 0, dot: Float = 0, energy: Float = 0
        let n = vDSP_Length(count)
        vDSP_svesq(matched, 1, &power, n)
        vDSP_svesq(channel, 1, &energy, n)
        vDSP_dotpr(channel, 1, matched, 1, &dot, n)
        guard power > 0, energy > 0, dot * dot > 0.30 * power * energy else { return }
        var amount = -max(-1, min(1, dot / power)) * 0.95
        vDSP_vsma(matched, 1, &amount, channel, 1, channel, 1, n)
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                 frames n: Int, rate: Int, now: TimeInterval, aec: Bool = true, ans: Bool = true) {
        guard (80...480).contains(n), rate == n * 100 else { return }
        if size != n { reset(); size = n }
        processed = true
        let length = aec ? history.snapshot(frames: n, now: now, into: &search.render) : 0
        usedReference = length >= n
        search.prepare(length, frame: n)
        // Require the same path on consecutive frames. Fit the secondary
        // reflection against the residual, never against the original mix.
        let previous = direct
        direct = nil
        let priorReflection = reflection
        reflection = nil
        if length >= n {
            for path in 0..<2 {
                for i in 0..<n { mic[i] = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i] }
                guard let lag = search.match(mic, frame: n, into: &matched) else { break }
                if path == 0 { direct = lag } else { reflection = lag }
                guard let old = path == 0 ? previous : priorReflection else { break }
                let difference = abs(lag - old)
                guard difference <= n / 32 || abs(difference - n) <= n / 32 else { break }
                subtractEcho(left, n)
                if let right { subtractEcho(right, n) }
            }
        }

        guard ans else { return }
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
