import Foundation
import XCTest
@testable import CatRTCKit

final class SpeakerDoubleTalkTests: XCTestCase {
    // Fit the two independent inputs jointly. A strong return should not
    // count as retained near speech, even over a short onset window.
    private struct Projection {
        var xx = 0.0, ee = 0.0, xe = 0.0, xy = 0.0, ey = 0.0, yy = 0.0

        mutating func add(_ near: [Float], _ echo: [Float], _ output: [Float]) {
            for i in near.indices {
                let x = Double(near[i]), e = Double(echo[i]), y = Double(output[i])
                xx += x*x
                ee += e*e
                xe += x*e
                xy += x*y
                ey += e*y
                yy += y*y
            }
        }
        var speechDB: Double {
            let gain = ee > 0 ? (xy*ee - ey*xe) / (xx*ee - xe*xe) : xy / xx
            return 20 * log10(gain)
        }
        var echoDB: Double { 20 * log10(abs((ey*xx - xy*xe) / (xx*ee - xe*xe))) }
        var residualDB: Double { 10 * log10(yy / ee) }
    }

    private struct Result {
        var onset = Projection(), vowel = Projection(), remote = Projection()
    }

    // Simulates the input *after* WebRTC: a 64 ms residual loudspeaker path,
    // independent fricative onset, voiced syllable and low background noise.
    // The control keeps the same AEC, neural NS and gain settings.
    private func measure(near: Float, echo: Float, stereo: Bool = false, speaker: Bool = true) -> Result {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        session.configureCapture(CatCaptureSettings().resolve(profile: .musicStereo,
            route: CatCaptureRoute(external: false, isolated: false, speaker: speaker)))
        session.audioProcessingInitialize(sampleRate: 48000, channels: stereo ? 2 : 1)
        var result = Result()
        var seed: UInt32 = 101
        func random() -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float(Int32(bitPattern: seed)) / 2147483648
        }
        var far: [Float] = Array(repeating: 0, count: 3072)
        var shaped: Float = 0
        var lastNear = [Float](), lastEcho = [Float]()
        for block in 0..<112 {
            var local = [Float](), returned = [Float](), mic = [Float]()
            for i in 0..<480 {
                let t = 2 * Double.pi * Double(block * 480 + i) / 48000
                let pitch = t * 224 + 1.7*sin(3*t)
                let source = Float(sin(pitch) + 0.55*sin(3*pitch) + 0.25*sin(7*pitch))
                far.append(echo > 0 ? 1800 * (source + 0.6 * random()) : 0)
                let leakage = echo * far[block * 480 + i]
                shaped = 0.48 * shaped + random()
                let voiced = Float(sin(179*t) + 0.45*sin(537*t) + 0.32*sin(901*t))
                let start = min(1, Float(block-40)/4)
                var x: Float = 0
                if (41..<49).contains(block) { x = near * start * shaped }
                if (49..<83).contains(block) { x = near * (voiced + 0.12*shaped) }
                local.append(x)
                returned.append(leakage)
                mic.append(x + leakage + 10*random())
            }
            // Drive both callbacks from the sample clock. A slow CI worker
            // must not turn contiguous 10 ms blocks into a render outage.
            let renderTime = Double(block * 480) / 48000
            let captureTime = renderTime + 0.001
            if echo > 0 {
                session.renderHistory.push(Array(far.suffix(480)), nil, frames: 480, now: renderTime)
            }
            var right = mic.map { 0.8 * $0 }
            if stereo { session.processCapture(&mic, &right, frames: 480, now: captureTime) }
            else { session.processCapture(&mic, nil, frames: 480, now: captureTime) }
            // The neural processor aligns its wet and dry output by one block.
            func collect(_ metric: inout Projection) {
                metric.add(lastNear, lastEcho, mic)
                if stereo { metric.add(lastNear.map { 0.8 * $0 }, lastEcho.map { 0.8 * $0 }, right) }
            }
            if (42..<50).contains(block) { collect(&result.onset) }
            if (50..<84).contains(block) { collect(&result.vowel) }
            if (24..<42).contains(block) || (88..<112).contains(block) { collect(&result.remote) }
            lastNear = local
            lastEcho = returned
        }
        return result
    }

    func testSpeakerOnsetsWithNeuralSuppression() {
        let cases: [(Float,Float,Bool)] = [(150,0.5,false), (450,0.5,true), (1500,0.5,false),
                                           (160,0.12,false), (150,0.85,true)]
        for (near, echo, stereo) in cases {
            let control = measure(near: near, echo: echo, stereo: stereo, speaker: false)
            let live = measure(near: near, echo: echo, stereo: stereo)
            print("DUPLEX", near, echo, stereo, "onset", control.onset.speechDB, live.onset.speechDB,
                  "voiced", live.vowel.speechDB, "echo", control.onset.echoDB, live.onset.echoDB,
                  "far only", control.remote.residualDB, live.remote.residualDB)
            XCTAssertGreaterThan(live.onset.speechDB, -4)
            XCTAssertGreaterThan(live.onset.speechDB, control.onset.speechDB + 3)
            XCTAssertLessThan(abs(live.vowel.speechDB), 1.5)
            XCTAssertLessThan(live.onset.echoDB, -24)
            XCTAssertLessThan(live.onset.echoDB, live.onset.speechDB - 22)
            XCTAssertLessThan(live.remote.residualDB, control.remote.residualDB + 0.5)
        }
    }

    func testSpeakerMuteClearsReferenceAndBufferedSpeech() {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        session.configureCapture(CatCaptureSettings().resolve(profile: .musicStereo,
            route: CatCaptureRoute(external: false, isolated: false, speaker: true)))
        session.audioProcessingInitialize(sampleRate: 48000, channels: 1)
        let reference = (0..<480).map { Float(900 * sin(Double($0) * 0.12)) }
        var frame = reference
        session.renderHistory.push(reference, nil, frames: 480, now: 9.98)
        session.processCapture(&frame, nil, frames: 480, now: 9.981)
        session.muteVoice(true)
        frame = reference
        session.processCapture(&frame, nil, frames: 480, now: 9.991)
        XCTAssertTrue(frame.allSatisfy { $0 == 0 })
        session.renderHistory.push(reference, nil, frames: 480, now: 10)
        session.muteVoice(false)
        var history = [Float](repeating: 0, count: 480*26)
        XCTAssertEqual(session.renderHistory.snapshot(frames: 480, now: 10.001, into: &history), 0)
        session.processCapture(&frame, nil, frames: 480, now: 10.001)
        XCTAssertTrue(frame.allSatisfy { $0 == 0 })
    }

    func testSingleTalkIsUnchanged() {
        let far = measure(near: 0, echo: 0.5)
        let alone = measure(near: 150, echo: 0)
        print("DUPLEX single far", far.remote.residualDB, "single near", alone.onset.speechDB, alone.vowel.speechDB)
        XCTAssertLessThan(far.remote.residualDB, -35)
        XCTAssertEqual(far.remote.residualDB, measure(near: 0, echo: 0.5, speaker: false).remote.residualDB, accuracy: 0.01)
        XCTAssertEqual(alone.onset.speechDB, measure(near: 150, echo: 0, speaker: false).onset.speechDB, accuracy: 0.01)
        XCTAssertLessThan(abs(alone.vowel.speechDB), 1)
    }
}
