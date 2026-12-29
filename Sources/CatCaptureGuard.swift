import Foundation

/// One 10 ms block of planar PCM at a time, in WebRTC's float S16 units.
/// This analysis precedes software noise reduction and never sees the digital BGM.
final class CatCaptureGuard {
    private let first = Channel(), second = Channel()
    private var lastRate = 0
    private var stereo = false

    var musicDetected: Bool { first.music || second.music }
    var feedbackSuppressed: Bool { first.active || second.active }

    func reset() {
        first.reset()
        second.reset()
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                 frames: Int, rate: Int, speaker: Bool) {
        guard rate >= 16000, rate <= 48000, frames == rate / 100 else { reset(); return }
        if rate != lastRate || stereo != (right != nil) {
            reset()
            lastRate = rate
            stereo = right != nil
        }
        first.run(left, frames, rate, speaker)
        if let right { second.run(right, frames, rate, speaker) }
    }

    private final class Channel {
        private var periodic = 0, streak = 0
        private var frequency = 0.0, initial = 0.0, z1 = 0.0, z2 = 0.0
        private(set) var active = false
        var music: Bool { periodic >= 12 }

        func reset() {
            periodic = 0
            clearTone()
        }

        private func clearTone() {
            streak = 0
            active = false
            z1 = 0
            z2 = 0
        }

        // Positive autocorrelation of first differences, ignoring DC.
        private func repeats(_ x: UnsafePointer<Float>, _ n: Int, _ rate: Int) -> Bool {
            let step = max(rate / 12000, 1)
            for lag in stride(from: rate / 1000, through: 6 * rate / 1000, by: step) {
                var xy = 0.0, xx = 0.0, yy = 0.0
                for i in stride(from: lag, to: n - step, by: step) {
                    let d = Double(x[i - lag + step]) - Double(x[i - lag])
                    let e = Double(x[i + step]) - Double(x[i])
                    xy += d * e
                    xx += d * d
                    yy += e * e
                }
                if xy > 0, xy * xy > 0.72 * xx * yy { return true }
            }
            return false
        }

        func run(_ x: UnsafeMutablePointer<Float>, _ n: Int, _ rate: Int, _ speaker: Bool) {
            var power = 0.0, dot = 0.0
            for i in 1..<(n - 1) {
                let v = Double(x[i])
                power += v * v
                dot += v * Double(x[i - 1] + x[i + 1])
            }
            let level = power / Double(n - 2)
            let tonal = level > 1600 && repeats(x, n, rate)
            periodic = min(16, max(0, periodic + (tonal ? 1 : -3)))
            guard speaker, level >= 350.0 * 350 else { clearTone(); return }
            let c = max(-1, min(1, dot / (2 * power)))
            let hz = acos(c) * Double(rate) / (2 * Double.pi)
            guard (850...7600).contains(hz) else { clearTone(); return }
            // Confirm that one sinusoid accounts for nearly all block energy.
            var u = 0.0, v = 0.0
            for i in 0..<n {
                let next = Double(x[i]) + 2 * c * u - v
                v = u
                u = next
            }
            guard 2 * (u * u + v * v - 2 * c * u * v) >= 0.93 * Double(n) * power
            else { clearTone(); return }
            if streak == 0 || abs(hz - frequency) > 32 {
                clearTone()
                frequency = hz
                initial = level
            }
            streak = min(streak + 1, 100)
            if streak >= 6 && level > 2500.0 * 2500 &&
                (level > initial * 2 || (streak >= 12 && level > 7500.0 * 7500)) { active = true }
            guard active else { return }
            let r = pow(0.994, 48000.0 / Double(rate))
            let k = 2 * cos(2 * Double.pi * frequency / Double(rate))
            for i in 0..<n {
                let input = Double(x[i])
                let y = r * input + z1
                z1 = r * k * (y - input) + z2
                z2 = r * (input - r * y)
                x[i] = Float(max(-32768, min(32767, y)))
            }
            periodic = 0
        }
    }
}
