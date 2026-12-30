import XCTest
@testable import CatRTCKit

final class EchoRegressionTests: XCTestCase {
    private struct Energy {
        var input = 0.0
        var output = 0.0
        var projection = 0.0

        mutating func add(_ before: [Float], _ after: [Float]) {
            for i in before.indices {
                let x = Double(before[i]), y = Double(after[i])
                input += x * x
                output += y * y
                projection += x * y
            }
        }

        var attenuationDB: Double { 10 * log10(input / max(output, 1e-12)) }
        var retainedDB: Double { 20 * log10(max(projection, 1e-12) / input) }
    }

    // Reproduce the QA speaker probe. Small independent noise shifts the
    // winning correlation peak between equivalent periods of the same tone.
    private func probe(gain: Float, stereo: Bool, skew: Int = 10,
                       hz: Double = 1000, alternateSkew: Int? = nil) -> (left: Energy, right: Energy) {
        let cleanup = CatVoiceCleanup()
        var seed: UInt32 = 76543
        func noise() -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float(seed >> 16) / 32768 - 1
        }
        var reference = [Float]()
        var l = Energy(), r = Energy()
        for j in 0..<85 {
            let now = Double(j) / 100
            let block: [Float] = (0..<480).map { i in
                let k = (j - 10) * 480 + i
                let ramp = max(0, min(1, Double(min(k, 650 * 48 - 1 - k)) / 1440))
                return Float(2600 * ramp * sin(Double(k) * 2 * Double.pi * hz / 48000)) + 8 * noise()
            }
            reference += block
            cleanup.history.push(block, nil, frames: 480, now: now)
            guard j >= 11 else { continue }
            // 102.5 ms of acoustic delay, plus the inter-mic offset.
            let base = j * 480 - 4921
            var left = (0..<480).map { reference[base + $0] * gain + 35 * noise() }
            let offset = j.isMultiple(of: 2) ? skew : (alternateSkew ?? skew)
            var right = (0..<480).map { reference[base + $0 - offset] * gain + 35 * noise() }
            let beforeL = left, beforeR = right
            if stereo {
                cleanup.process(&left, &right, frames: 480, rate: 48000, now: now + 0.001, ans: false)
            } else {
                cleanup.process(&left, nil, frames: 480, rate: 48000, now: now + 0.001, ans: false)
            }
            if (25..<82).contains(j) {
                l.add(beforeL, left)
                if stereo { r.add(beforeR, right) }
            }
        }
        return (l, r)
    }

    func testPeriodicMonoEcho() {
        let result = probe(gain: 0.5, stereo: false)
        print("Periodic mono echo reduction dB", result.left.attenuationDB)
        XCTAssertGreaterThan(result.left.attenuationDB, 15)
    }

    func testPeriodicStereoEchoWithDifferentMicPhases() {
        let result = probe(gain: 0.5, stereo: true)
        print("Periodic stereo echo reduction dB", result.left.attenuationDB, result.right.attenuationDB)
        XCTAssertGreaterThan(result.left.attenuationDB, 15)
        XCTAssertGreaterThan(result.right.attenuationDB, 15)
    }

    func testOppositePhaseStereoReturns() {
        // The two microphones have nearly equal power. Across half a
        // period the average carries noise but almost no echo.
        for (hz, skew) in [(1000.0, 24), (1500.0, 16), (2000.0, 12)] {
            let result = probe(gain: 0.5, stereo: true, skew: skew, hz: hz)
            print("Opposite phase stereo", hz, result.left.attenuationDB, result.right.attenuationDB)
            XCTAssertGreaterThan(result.left.attenuationDB, 20)
            XCTAssertGreaterThan(result.right.attenuationDB, 20)
        }
    }

    func testWeakEchoAndChangingInterMicPhase() {
        // Stable low gain must not lose a 40 ms window when the search
        // changes basis. Also alternate on every block across both thresholds.
        for (a, b) in [(20, 20), (21, 21), (24, 24), (20, 21), (21, 22), (20, 24)] {
            let weak = probe(gain: 0.05, stereo: true, skew: a, alternateSkew: b)
            print("Weak recovery", a, b, weak.left.attenuationDB, weak.right.attenuationDB)
            XCTAssertGreaterThan(min(weak.left.attenuationDB, weak.right.attenuationDB), 13)
        }
        let changing = probe(gain: 0.1, stereo: true, skew: 0, alternateSkew: 24)
        print("Alternating stereo", changing.left.attenuationDB, changing.right.attenuationDB)
        XCTAssertGreaterThan(min(changing.left.attenuationDB, changing.right.attenuationDB), 17)
    }

    func testChannelChangesDiscardOldPhaseHistory() {
        let cleanup = CatVoiceCleanup()
        let tone = (0..<480).map { Float(1800 * sin(Double($0) * 2 * Double.pi / 48)) }
        for j in 0..<30 {
            let now = Double(j) / 100
            var left = tone, right = tone.map { -$0 }
            cleanup.history.push(tone, nil, frames: 480, now: now)
            if (12..<24).contains(j) {
                cleanup.process(&left, nil, frames: 480, rate: 48000, now: now + 0.001, ans: false)
            } else {
                cleanup.process(&left, &right, frames: 480, rate: 48000, now: now + 0.001, ans: false)
            }
            if j == 12 || j == 24 { XCTAssertEqual(left, tone) }
        }
    }

    func testOppositePhaseStereoKeepsNearbyPitchAndDoubleTalk() {
        let cleanup = CatVoiceCleanup()
        var nearby = Energy(), speech = Energy(), residual = Energy()
        let far = (0..<320).map { Float(2300 * sin(Double($0) * 2 * Double.pi / 32)) }
        for j in 0..<100 {
            let now = Double(j) / 100
            var dry = [Float](), left = [Float](), right = [Float](), echo = [Float]()
            for i in 0..<480 {
                let t = Double(j * 480 + i) * 2 * Double.pi / 48000
                let local = Float(j < 50 ? 1700 * sin(1010 * t) : 380 * sin(337 * t))
                let reflected = Float(j < 50 ? 0 : 1600 * sin(1000 * t - 0.65))
                dry.append(local)
                echo.append(reflected)
                left.append(local + reflected)
                right.append(j < 50 ? -local : local - reflected)
            }
            cleanup.history.push(far, nil, frames: 320, now: now)
            cleanup.process(&left, &right, frames: 480, rate: 48000, now: now + 0.001, ans: false)
            if j < 50 {
                nearby.add(dry, left)
                nearby.add(dry, right.map { -$0 })
            } else if j >= 55 {
                speech.add(dry, left)
                speech.add(dry, right)
                residual.add(echo, zip(left, right).map { 0.5 * ($0 - $1) })
            }
        }
        print("Opposite phase near, double talk, echo dB", nearby.retainedDB, speech.retainedDB, residual.attenuationDB)
        XCTAssertLessThan(abs(nearby.retainedDB), 1)
        XCTAssertLessThan(abs(speech.retainedDB), 0.6)
        XCTAssertGreaterThan(residual.attenuationDB, 15)
    }

    func testStrongCoherentReturn() {
        let result = probe(gain: 1.4, stereo: false)
        print("Strong echo reduction dB", result.left.attenuationDB)
        XCTAssertGreaterThan(result.left.attenuationDB, 15)
    }

    func testIndependentNearbyPitchAndDoubleTalk() {
        let cleanup = CatVoiceCleanup()
        var nearby = Energy(), doubleTalk = Energy()
        for j in 0..<110 {
            let now = Double(j) / 100
            var far = [Float](), dry = [Float](), mic = [Float]()
            for i in 0..<480 {
                let t = Double(j * 480 + i) * 2 * Double.pi / 48000
                far.append(Float(2600 * sin(1000 * t)))
                let local = j < 50 ? 1900 * sin(1045 * t) : 900 * sin(337 * t) + 420 * sin(686 * t)
                dry.append(Float(local))
                mic.append(Float(local + (j < 50 ? 0 : 1400 * sin(1000 * t - 1.3))))
            }
            cleanup.history.push(far, nil, frames: 480, now: now)
            cleanup.process(&mic, nil, frames: 480, rate: 48000, now: now + 0.002, ans: false)
            if j < 50 { nearby.add(dry, mic) } else { doubleTalk.add(dry, mic) }
        }
        print("Near-end projection dB", nearby.retainedDB, doubleTalk.retainedDB)
        XCTAssertLessThan(abs(nearby.retainedDB), 1)
        XCTAssertLessThan(abs(doubleTalk.retainedDB), 0.6)
    }

    func testMixedRateNearPitchDriftAndPeriodicReturn() {
        for hz in [1010.0, 985.0, 1000.0] {
            let cleanup = CatVoiceCleanup()
            var signal = Energy()
            for j in 0..<90 {
                let now = Double(j) / 100
                let far = (0..<320).map { i in
                    Float(2300 * sin(Double(j * 320 + i) * 2 * Double.pi / 32))
                }
                cleanup.history.push(far, nil, frames: 320, now: now)
                var mic = (0..<480).map { i in
                    Float(1700 * sin(Double(j * 480 + i) * 2 * Double.pi * hz / 48000 - 0.95))
                }
                let dry = mic
                cleanup.process(&mic, nil, frames: 480, rate: 48000, now: now + 0.001, ans: false)
                if j >= 10 { signal.add(dry, mic) }
            }
            if hz == 1000 {
                XCTAssertGreaterThan(signal.attenuationDB, 20)
            } else {
                XCTAssertLessThan(abs(signal.retainedDB), 1)
            }
        }
    }

    func testExpiredRenderMustNotCancelSamePitch() {
        let cleanup = CatVoiceCleanup()
        let tone = (0..<480).map { Float(2100 * sin(Double($0) * 2 * Double.pi / 48)) }
        for j in 0..<20 {
            let now = Double(j) / 100
            var mic = tone
            cleanup.history.push(tone, nil, frames: 480, now: now)
            cleanup.process(&mic, nil, frames: 480, rate: 48000, now: now + 0.002, ans: false)
        }
        var near = tone
        cleanup.process(&near, nil, frames: 480, rate: 48000, now: 0.5, ans: false)
        XCTAssertEqual(near, tone)
    }

    func testRenderRegridsStereoBeforeWritingTheRing() {
        let history = CatRenderHistory()
        var copy = [Float](repeating: -1, count: 480 * 26)
        // More than 260 ms of input, with a DC offset per block to verify
        // chronology and ensure that interpolation never crosses a block.
        for j in 0..<30 {
            let left = (0..<320).map { Float(j * 1000 + 3 * $0) }
            let right = left.map { $0 + 20 }
            history.push(left, right, frames: 320, now: Double(j) / 100)
        }
        XCTAssertEqual(history.snapshot(frames: 480, now: 0.291, into: &copy), 26 * 480)
        for j in 0..<26 {
            let base = Float((j + 4) * 1000 + 10)
            for i in [0, 1, 2, 239, 478, 479] {
                let expected = base + Float(min(i * 2, 3 * 319))
                XCTAssertEqual(copy[j * 480 + i], expected, accuracy: 0.005)
            }
        }
    }

    func testCaptureRateChangeAndRenderDiscontinuityClearHistory() {
        let session = CatMusicSession()
        let history = session.renderHistory
        let block = (0..<480).map { 2 * Float($0) }
        var copy = [Float](repeating: -1, count: 480 * 26)
        history.push(block, nil, frames: 480, now: 1)
        session.audioProcessingInitialize(sampleRate: 32000, channels: 1)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.001, into: &copy), 0)
        history.push(block, nil, frames: 480, now: 1.01)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.011, into: &copy), 320)
        XCTAssertEqual(copy[319], 957, accuracy: 0.001)
        XCTAssertEqual(history.snapshot(frames: 480, now: 1.011, into: &copy), 0)
        history.push(block, nil, frames: 320, now: 1.02)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.021, into: &copy), 320)
        XCTAssertEqual(copy[319], 638)
        history.push(block, nil, frames: 320, now: 1.03)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.031, into: &copy), 640)
        history.push(block, nil, frames: 320, now: 1.3)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.301, into: &copy), 320)
        history.push(block, nil, frames: 320, now: 1.2)
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.201, into: &copy), 320)
        history.audioProcessingRelease()
        XCTAssertEqual(history.snapshot(frames: 320, now: 1.202, into: &copy), 0)
    }

    func testInvalidOrUnavailableReferenceDoesNotSubtract() {
        let cleanup = CatVoiceCleanup()
        let tone = (0..<480).map { Float(2300 * sin(Double($0) * 0.097)) }
        let history = cleanup.history
        var buffer = [Float](repeating: -1, count: 480 * 26)
        for n in [0, 79, 481] {
            history.push(tone, nil, frames: n, now: 1)
            XCTAssertEqual(history.snapshot(frames: 480, now: 1.001, into: &buffer), 0)
        }
        history.configureCapture(frames: 0)
        history.push(tone, nil, frames: 480, now: 1)
        XCTAssertEqual(history.snapshot(frames: 480, now: 1.001, into: &buffer), 0)
        history.configureCapture(frames: 480)
        history.push(tone, nil, frames: 480, now: 2)
        XCTAssertEqual(history.snapshot(frames: 480, now: 1.999, into: &buffer), 0)
        XCTAssertEqual(history.snapshot(frames: 480, now: 2.09, into: &buffer), 0)
        var near = tone
        cleanup.process(&near, nil, frames: 480, rate: 48000, now: 2.001, aec: false, ans: false)
        XCTAssertFalse(cleanup.usedReference)
        history.reset()
        cleanup.process(&near, nil, frames: 480, rate: 48000, now: 2.011, ans: false)
        XCTAssertFalse(cleanup.usedReference)
        XCTAssertEqual(near, tone)
    }
}

final class ParticipantTelemetryTests: XCTestCase {
    func testOptionalParticipantIdentityAndReconnectBatch() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var old = CatGatewayTelemetryRequest(roomId: "test", uid: "u", event: "join")
        old.callID = "call"
        old.sampleSeq = 1
        let legacy = try encoder.encode(old)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertNil(json["participant_sid"])
        XCTAssertNil(try decoder.decode(CatGatewayTelemetryRequest.self, from: legacy).participantSID)
        var sample = CatGatewayTelemetryRequest(roomId: "test", uid: "u")
        sample.callID = old.callID
        sample.sampleSeq = 2
        sample.participantSID = "PA_original"
        var leave = CatGatewayTelemetryRequest(roomId: "test", uid: "u", event: "leave")
        leave.callID = sample.callID
        leave.sampleSeq = 3
        leave.participantSID = "PA_rejoined"
        let bytes = try encoder.encode([old, sample, leave])
        let batch = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [[String: Any]])
        XCTAssertEqual(batch.compactMap { $0["participant_sid"] as? String }, ["PA_original", "PA_rejoined"])
        XCTAssertTrue(batch.allSatisfy { $0["participantSID"] == nil })
        let decoded = try decoder.decode([CatGatewayTelemetryRequest].self, from: bytes)
        XCTAssertEqual(decoded.map { $0.participantSID }, [nil, "PA_original", "PA_rejoined"])
        XCTAssertEqual(decoded.compactMap { $0.callID }, ["call", "call", "call"])
        XCTAssertEqual(decoded.compactMap { $0.sampleSeq }, [1, 2, 3])
    }
}
