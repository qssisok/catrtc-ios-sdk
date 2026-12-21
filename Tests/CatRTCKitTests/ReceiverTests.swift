import XCTest
@testable import CatRTCKit

final class ReceiverTests: XCTestCase {
    func testBoundsRecoveryAndMissingStats() {
        var window = CatReceiverWindow()
        var applied = [Int]()
        func step(_ i: Int, jitter: Double, id: UInt = 8, reset: Bool = false) -> CatReceiverWindow.Interval {
            let j = reset ? 0 : i
            let s = CatReceiverWindow.Stats(us: Double(i) * 1000000, samples: UInt64(j*100),
                delay: Double(j*3), target: Double(j*4), nacks: UInt(j*2), concealed: 0, jitter: jitter, source: id)
            return window.sample(["a": s]) { _, ms in applied.append(ms); return true }
        }
        XCTAssertNil(step(0, jitter: 0).actual)
        for i in 1...12 {
            let v = step(i, jitter: 0.04)
            XCTAssertEqual(v.actual, 30)
            XCTAssertEqual(v.target, 40)
            XCTAssertEqual(v.nacks, 2)
        }
        XCTAssertEqual(applied.max(), 100)
        for i in 13...32 { _ = step(i, jitter: 0.001) }
        XCTAssertEqual(applied.last, 0)
        XCTAssertNil(step(32, jitter: 0).target)
        XCTAssertNil(step(33, jitter: 0, reset: true).nacks)
        XCTAssertNil(step(40, jitter: 0).actual)
        XCTAssertNil(step(41, jitter: 0, id: 99).actual)
    }

    func testMultiStreamWeightingAndNoFabricatedZero() {
        var window = CatReceiverWindow()
        func sample(_ n: Int) -> CatReceiverWindow.Interval {
            let a = CatReceiverWindow.Stats(us: Double(n), samples: UInt64(n*300), delay: Double(n*9),
                target: nil, nacks: UInt(n), concealed: nil, jitter: nil, source: 7)
            let b = CatReceiverWindow.Stats(us: Double(n), samples: UInt64(n*100), delay: Double(n*7),
                target: Double(n*8), nacks: 0, concealed: nil, jitter: nil, source: 8)
            return window.sample(["a": a, "b": b]) { _, _ in false }
        }
        XCTAssertNil(sample(1).nacks)
        let v = sample(2)
        XCTAssertNil(v.target)
        XCTAssertEqual(v.actual, 40)
        XCTAssertEqual(v.nacks, 1)
    }

    private var seed: UInt32 = 123
    private func randomPCM() -> Float {
        seed = seed &* 1664525 &+ 1013904223
        return Float(seed >> 16) - 32768
    }

    func testChangingRoomWithReflections() {
        let voice = CatVoiceCleanup()
        var source = [Float]()
        var input = 0.0, residual = 0.0, near = 0.0, mixed = 0.0
        for j in 0..<310 {
            let far = (0..<480).map { _ in randomPCM() * 0.3 }
            let now = Double(j) / 100
            source += far
            voice.history.push(far, nil, frames: 480, now: now)
            guard j > 25 else { continue }
            let t1 = (j < 140 ? 43 : 173) * 48
            let t2 = (j < 140 ? 77 : 209) * 48
            var x = far, dry = far
            for i in 0..<480 {
                let k = j * 480 + i
                dry[i] = j < 220 ? 0 : Float(1300 * sin(Double(k) * 0.033))
                x[i] = 0.51 * source[k-t1] - 0.28 * source[k-t2] + dry[i]
            }
            let raw = x
            voice.process(&x, nil, frames: 480, rate: 48000, now: now + 0.001)
            for i in 0..<480 {
                if j < 220 && j > 29 && !(140...143).contains(j) {
                    input += Double(raw[i] * raw[i])
                    residual += Double(x[i] * x[i])
                } else if j >= 220 {
                    near += Double(dry[i] * dry[i])
                    mixed += Double(dry[i] * x[i])
                }
            }
        }
        print("reflections dB", 10 * log10(input/residual), "near dB", 20 * log10(mixed/near))
        XCTAssertGreaterThan(10 * log10(input/residual), 18)
        XCTAssertLessThan(abs(20 * log10(mixed/near)), 0.6)
    }

    func testNeuralNoiseAndChannelIsolation() {
        let net = CatNeuralDenoiser()
        var before = 0.0, after = 0.0
        for j in 0..<200 {
            var left = (0..<480).map { _ in randomPCM() * 0.015 }
            var right = [Float](repeating: 0, count: 480)
            let raw = left
            net.process(&left, &right, frames: 480, rate: 48000)
            XCTAssertTrue(net.takeActivity())
            XCTAssertFalse(net.takeActivity())
            XCTAssertTrue(right.allSatisfy { abs($0) < 1 })
            if j > 50 {
                before += raw.reduce(0) { $0 + Double($1 * $1) }
                after += left.reduce(0) { $0 + Double($1 * $1) }
            }
        }
        print("neural noise reduction dB", 10 * log10(before / after))
        XCTAssertGreaterThan(10 * log10(before/after), 6)
        net.reset()
        var x = [Float](repeating: 0, count: 480)
        net.process(&x, nil, frames: 480, rate: 48000)
        XCTAssertTrue(x.allSatisfy { $0 == 0 })
        XCTAssertTrue(net.takeActivity())
        net.process(&x, nil, frames: 160, rate: 16000)
        XCTAssertFalse(net.takeActivity())
    }
}
