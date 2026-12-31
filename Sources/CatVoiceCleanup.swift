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
    private var captureFrames = 480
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

    // WebRTC can deliver 32 kHz reverse audio while the microphone runs at
    // 48 kHz. Regrid only the mono reference, once per 10 ms render block.
    func configureCapture(frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard captureFrames != frames else { return }
        captureFrames = frames
        index = 0
        valid = 0
    }

    func push(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, frames: Int, now: TimeInterval) {
        guard lock.try() else { return }
        guard (80...480).contains(frames), now.isFinite else {
            valid = 0
            index = 0
            lock.unlock()
            return
        }
        defer { lock.unlock() }
        let n = captureFrames
        guard (80...480).contains(n) else { return }
        if blockSize != frames || now < lastRender || now - lastRender > 0.12 { index = 0; valid = 0 }
        lastRender = now
        blockSize = frames
        let offset = index * n
        @inline(__always) func mono(_ i: Int) -> Float {
            right.map { 0.5 * (left[i] + $0[i]) } ?? left[i]
        }
        if frames == n {
            for i in 0..<n { reference[offset + i] = mono(i) }
        } else {
            let ratio = Float(frames) / Float(n)
            for i in 0..<n {
                let x = Float(i) * ratio
                let j = min(Int(x), frames - 1)
                let start = mono(j)
                reference[offset + i] = start + (mono(min(j + 1, frames - 1)) - start) * (x - Float(j))
            }
        }
        index = (index + 1) % 26
        valid = min(26, valid + 1)
    }

    // Copy at most 260 ms under the lock. Correlation and refinement run on
    // the capture side after the renderer is free to write the next frame.
    func snapshot(frames n: Int, now: TimeInterval, into copy: UnsafeMutablePointer<Float>) -> Int {
        guard n > 0, lock.try() else { return 0 }
        defer { lock.unlock() }
        guard n == captureFrames, valid > 0, now >= lastRender, now - lastRender < 0.08 else { return 0 }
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
    // Four preceding raw microphone blocks, kept only for checking
    // candidate delays. Never buffer playout or delay the current output.
    private var prior = [Float](repeating: 0, count: 480 * 4)
    // Keep both search inputs on the same 40 ms timeline. A phase
    // transition must not splice dissimilar inputs or discard good history.
    private var priorLeft = [Float](repeating: 0, count: 480 * 4)
    private var priorCount = 0
    private(set) var periodic = false
    private(set) var coherent = false

    func forget() { priorCount = 0 }

    private func remember(_ mix: UnsafePointer<Float>, left: UnsafePointer<Float>?, frame n: Int) {
        let blocks = priorCount
        func append(_ block: UnsafePointer<Float>, to window: inout [Float]) {
            window.withUnsafeMutableBufferPointer { samples in
                let p = samples.baseAddress!
                if blocks == 4 {
                    memmove(p, p + n, 3 * n * MemoryLayout<Float>.stride)
                }
                (p + min(blocks, 3) * n).update(from: block, count: n)
            }
        }
        append(mix, to: &prior)
        if let left { append(left, to: &priorLeft) }
        priorCount = min(4, blocks + 1)
    }

    // A nearby voice can correlate with a single 10 ms tone. At the same
    // candidate delay check the signed projection over the preceding 40 ms.
    private func consistent(_ mic: UnsafePointer<Float>, at offset: Int, frame n: Int,
                            prior: [Float]) -> Bool {
        guard priorCount == 4, offset >= 4 * n else { return false }
        return render.withUnsafeBufferPointer { samples in
            let current = samples.baseAddress! + offset
            let then = current - 4 * n
            let count = vDSP_Length(4 * n)
            var dot: Float = 0, echo: Float = 0, input: Float = 0, sign: Float = 0
            vDSP_dotpr(prior, 1, then, 1, &dot, count)
            vDSP_svesq(then, 1, &echo, count)
            vDSP_svesq(prior, 1, &input, count)
            vDSP_dotpr(mic, 1, current, 1, &sign, vDSP_Length(n))
            return dot * sign > 0 && echo > Float(count) * 16 && input > Float(count)
                && dot * dot > 0.22 * echo * input
        }
    }

    func prepare(_ count: Int, frame n: Int) {
        offsets = count - n + 1
        guard offsets > 0 else { return }
        vDSP_vsq(render, 1, &squares, 1, vDSP_Length(count))
        vDSP_conv(squares, 1, ones, 1, &energy, 1, vDSP_Length(offsets), vDSP_Length(n))
    }

    func match(_ mix: UnsafePointer<Float>, left: UnsafePointer<Float>?, leftOnly: Bool,
               frame n: Int, primary: Bool) -> Int? {
        periodic = false
        let mic = leftOnly ? (left ?? mix) : mix
        defer { if primary { remember(mix, left: left, frame: n) } }
        guard offsets > 0 else { return nil }
        var power: Float = 0
        vDSP_svesq(mic, 1, &power, vDSP_Length(n))
        guard power.isFinite, power > Float(n) else { return nil }
        let length = vDSP_Length(offsets)
        vDSP_conv(render, 1, mic, 1, &dots, 1, length, vDSP_Length(n))
        // A quiet ramp can be as correlated as the settled signal but
        // require unrealistic gain. Regularize against recent render power.
        var peak: Float = 0
        vDSP_maxv(energy, 1, &peak, length)
        var floor = max(16 * Float(n), peak * 0.01)
        vDSP_vthr(energy, 1, &floor, &squares, 1, length)
        dots.withUnsafeMutableBufferPointer { values in
            let p = values.baseAddress!
            vDSP_vsq(p, 1, p, 1, length)
            vDSP_vdiv(squares, 1, p, 1, p, 1, length)
        }
        var maxScore: Float = 0, offset: vDSP_Length = 0
        vDSP_maxvi(dots, 1, &maxScore, &offset, length)
        guard maxScore.isFinite, maxScore > 0.20 * power, energy[Int(offset)] >= floor else { return nil }
        var competing = 0
        for i in stride(from: 0, to: offsets, by: 4) where dots[i] > maxScore * 0.92 {
            competing += 1
            if competing >= 8 { break }
        }
        if competing >= 8 {
            guard primary, offsets > 4 * n, priorCount == 4 else { return nil }
            // If the oldest tied peak lacks context, use an equivalent one
            // with sufficient history, never a zero-padded comparison.
            if Int(offset) < 4 * n {
                var score: Float = 0, index: vDSP_Length = 0
                dots.withUnsafeBufferPointer {
                    vDSP_maxvi($0.baseAddress! + 4 * n, 1, &score, &index, vDSP_Length(offsets - 4 * n))
                }
                guard score > 0.92 * maxScore else { return nil }
                offset = index + vDSP_Length(4 * n)
                maxScore = score
            }
            guard energy[Int(offset)] >= floor,
                  consistent(mic, at: Int(offset), frame: n, prior: leftOnly ? priorLeft : prior) else { return nil }
            periodic = true
        } else if maxScore <= 0.32 * power { return nil }
        coherent = maxScore > 0.90 * power
        return offsets - 1 - Int(offset)
    }
}

/// Conservative residual suppression for the microphone bus. Music is mixed
/// later. Coherent echo is subtracted, not attenuated together with speech.
final class CatVoiceCleanup {
    let history = CatRenderHistory()
    private var mic = [Float](repeating: 0, count: 480)
    private let search = CatEchoSearch()
    private var stereo = false
    private var leftOnlySearch = false
    private var direct: Int?
    private var reflection: Int?
    private var noise: Float = 0
    private var gain: Float = 1
    private var hangover = 0
    private var trained = 0
    private var size = 0
    private(set) var processed = false
    private(set) var usedReference = false
    private(set) var speechOnset = false
    private var residualFloor: Float = 0
    private var onsetBlocks = 0

    func reset() {
        leftOnlySearch = false
        direct = nil
        search.forget()
        reflection = nil
        trained = 0
        hangover = 0
        gain = 1
        noise = 0
        processed = false
        usedReference = false
        speechOnset = false
        residualFloor = 0
        onsetBlocks = 0
    }

    private struct Projection {
        let offset: Int
        let input: Float
        let remainder: Float

        // Finish the original bounded projection on protected frames. A
        // second reflection may have removed part of it already, so never
        // subtract more than is still coherent with this exact reference.
        func finish(_ channel: UnsafeMutablePointer<Float>, reference: UnsafePointer<Float>, n: vDSP_Length) {
            let ref = reference + offset
            var power: Float = 0, dot: Float = 0
            vDSP_svesq(ref, 1, &power, n)
            vDSP_dotpr(channel, 1, ref, 1, &dot, n)
            guard power > 0, remainder * dot > 0 else { return }
            var correction = abs(dot) < abs(remainder) * power ? -dot / power : -remainder
            vDSP_vsma(ref, 1, &correction, channel, 1, channel, 1, n)
        }
    }

    // Stereo microphones need not share the same acoustic phase. For a
    // coherent block refine each path within half a millisecond of the mix.
    private func subtractEcho(_ channel: UnsafeMutablePointer<Float>, _ count: Int,
                              offset: Int, length: Int, refine: Bool, periodic: Bool) -> Projection? {
        let n = vDSP_Length(count)
        var energy: Float = 0
        vDSP_svesq(channel, 1, &energy, n)
        guard energy.isFinite, energy > Float(count) else { return nil }
        let radius = refine ? count / 20 : 0
        var best: Float = 0, scale: Float = 0
        var winner = offset
        return search.render.withUnsafeBufferPointer { samples in
            let start = samples.baseAddress!
            for i in max(0, offset - radius)...min(length - count, offset + radius) {
                var power: Float = 0, dot: Float = 0
                vDSP_svesq(start + i, 1, &power, n)
                guard power >= 16 * Float(count) else { continue }
                vDSP_dotpr(channel, 1, start + i, 1, &dot, n)
                let explained = dot * dot / power
                if explained > best {
                    best = explained
                    scale = dot / power
                    winner = i
                }
            }
            guard best.isFinite, best > (periodic ? 0.20 : 0.30) * energy else { return nil }
            let limit: Float = best > 0.90 * energy ? 1.75 : 1
            let fraction: Float = periodic && best > 0.80 * energy ? 0.995 : 0.95
            var amount = -max(-limit, min(limit, scale)) * fraction
            vDSP_vsma(start + winner, 1, &amount, channel, 1, channel, 1, n)
            guard abs(scale) <= limit else { return nil }
            return Projection(offset: winner, input: energy, remainder: scale + amount)
        }
    }

    // Only protect a short independent onset after cancelling a confirmed
    // loudspeaker return. The residual must rise above its recent floor,
    // exceed the 5% amplitude left by the projection and show some structure.
    private func hasSpeechOnset(input: Float, energy: Float, cross: Float, power: Float) -> Bool {
        guard input > 0, energy < 0.85 * input else {
            onsetBlocks = 0
            return false
        }
        defer {
            if residualFloor == 0 { residualFloor = max(1, power) }
            residualFloor += (power < residualFloor ? 0.35 : 0.04) * (power - residualFloor)
        }
        guard residualFloor > 0, power > max(2500, 2 * residualFloor),
              energy > 0.006 * input, abs(cross) > 0.25 * energy else {
            onsetBlocks = 0
            return false
        }
        onsetBlocks += 1
        return onsetBlocks <= 10
    }

    // Equal and opposite microphone returns vanish in the average. Use a
    // stable single channel just for delay detection in that case. The
    // original channels still have to pass their own projection checks.
    private func needsLeftOnly(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>?, n: Int) -> Bool {
        guard let right else { return false }
        let length = vDSP_Length(n)
        var cross: Float = 0, l: Float = 0, r: Float = 0
        vDSP_dotpr(left, 1, right, 1, &cross, length)
        guard cross < 0 else { return false }
        vDSP_svesq(left, 1, &l, length)
        vDSP_svesq(right, 1, &r, length)
        // Hysteresis avoids switching paths at every small power fluctuation.
        // Silence must not select a single channel.
        let threshold: Float = leftOnlySearch ? 0.55 : 0.90
        return -2 * cross > threshold * (l + r)
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                 frames n: Int, rate: Int, now: TimeInterval, aec: Bool = true, ans: Bool = true,
                 speaker: Bool = false) {
        guard (80...480).contains(n), rate == n * 100, now.isFinite else {
            reset()
            history.reset()
            return
        }
        if size != n || stereo != (right != nil) {
            reset()
            size = n
            stereo = right != nil
        }
        processed = true
        let length = aec ? history.snapshot(frames: n, now: now, into: &search.render) : 0
        usedReference = length >= n
        speechOnset = false
        var leftPath: Projection?, rightPath: Projection?
        if !speaker || !ans || !usedReference {
            residualFloor = 0
            onsetBlocks = 0
        }
        search.prepare(length, frame: n)
        // Require the same path on consecutive frames. Fit the secondary
        // reflection against the residual, never against the original mix.
        let useLeft = length >= n && needsLeftOnly(left, right, n: n)
        if length < n { search.forget() }
        if useLeft != leftOnlySearch {
            direct = nil
            reflection = nil
            leftOnlySearch = useLeft
        }
        let previous = direct
        direct = nil
        let priorReflection = reflection
        reflection = nil
        if length >= n {
            for path in 0..<2 {
                for i in 0..<n { mic[i] = right.map { 0.5 * (left[i] + $0[i]) } ?? left[i] }
                guard let lag = search.match(mic, left: right == nil ? nil : left, leftOnly: useLeft,
                                             frame: n, primary: path == 0) else { break }
                if path == 0 { direct = lag } else { reflection = lag }
                // Periodic matches already required a longer, phase-aligned
                // observation. Other paths must recur at the same delay.
                if !search.periodic {
                    guard let old = path == 0 ? previous : priorReflection else { break }
                    let difference = abs(lag - old)
                    guard difference <= n / 32 || abs(difference - n) <= n / 32 else { break }
                }
                let offset = length - n - lag
                let refine = right != nil && (search.coherent || search.periodic)
                let l = subtractEcho(left, n, offset: offset, length: length, refine: refine, periodic: search.periodic)
                let r = right.flatMap { subtractEcho($0, n, offset: offset, length: length, refine: refine, periodic: search.periodic) }
                if path == 0 && speaker {
                    leftPath = l
                    rightPath = r
                }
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
        if let leftPath, right == nil || rightPath != nil {
            let input = max(leftPath.input, rightPath?.input ?? 0)
            speechOnset = hasSpeechOnset(input: input, energy: energy, cross: cross, power: power)
            if speechOnset {
                search.render.withUnsafeBufferPointer { samples in
                    let ref = samples.baseAddress!
                    leftPath.finish(left, reference: ref, n: nSamples)
                    if let right { rightPath?.finish(right, reference: ref, n: nSamples) }
                }
            }
        } else {
            onsetBlocks = 0
        }
        let voiced = speechOnset || abs(cross) > 0.62 * energy || power > 360_000 ||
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
