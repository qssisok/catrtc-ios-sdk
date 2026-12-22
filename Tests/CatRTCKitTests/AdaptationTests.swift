import Foundation
import XCTest
@testable import CatRTCKit

final class AdaptationTests: XCTestCase {
    func testSingleConnectionIsScopedToEncryptedVoiceRooms() throws {
        let key = try CatFrameCryptor(passphrase: "unit-test-secret", salt: "test-room")
        for voiceRoom in [true, false] {
            for encrypted in [true, false] {
                let options = CatLiveKitTransport.roomOptions(profile: .musicStereo,
                    isVoiceRoom: voiceRoom, stereo: true, cryptor: encrypted ? key : nil)
                XCTAssertEqual(options.singlePeerConnection, voiceRoom && encrypted)
                XCTAssertEqual(options.encryptionOptions != nil, encrypted)
                XCTAssertTrue(options.reportRemoteTrackStatistics)
                XCTAssertEqual(options.defaultAudioPublishOptions.red, !encrypted)
                XCTAssertEqual(options.defaultAudioPublishOptions.encoding?.maxBitrate, 128_000)
            }
        }
    }

    func testEncryptedOpusKeepsMusicAndAvoidsRedundantPayloads() {
        let music = CatLiveKitTransport.publishOptions(profile: .musicStereo, stereo: true, encrypted: true)
        XCTAssertEqual(music.name, "catrtc-music-stereo")
        XCTAssertEqual(music.encoding?.maxBitrate, 128_000)
        XCTAssertFalse(music.dtx)
        XCTAssertFalse(music.red)
        let voice = CatLiveKitTransport.publishOptions(profile: .voiceChat, stereo: false, encrypted: true)
        XCTAssertNil(voice.name)
        XCTAssertTrue(voice.dtx)
        XCTAssertFalse(voice.red)
        XCTAssertTrue(CatLiveKitTransport.publishOptions(profile: .musicStereo, stereo: true, encrypted: false).red)
    }

    func testRetryPressureWhenRTCPReportsNoLoss() {
        var p = CatAudioBudget()
        func step(_ n: UInt64, _ retry: Double?) -> Int {
            let t = Double(n) * 1e6
            _ = p.observe(timestamp: t, sequence: n, loss: 0, rtt: 0.02, localTime: t,
                          sent: 100, resent: retry)
            return p.kbps(.musicStereo)
        }
        XCTAssertEqual(step(1, 25), 128)
        XCTAssertEqual(step(1, 25), 128)
        XCTAssertEqual(step(2, 18), 96)
        XCTAssertEqual(step(3, 30), 96)
        XCTAssertEqual(step(4, 25), 64)
        for i in 5...11 { XCTAssertEqual(step(UInt64(i), 8), 64) }
        for i in 12...16 { XCTAssertEqual(step(UInt64(i), 7), 64) }
        XCTAssertEqual(step(17, 0), 96)
        for i in 18...24 { XCTAssertEqual(step(UInt64(i), 12), 96) }
        for i in 25...29 { XCTAssertEqual(step(UInt64(i), nil), 96) }
        XCTAssertEqual(step(30, nil), 128)
    }

    func testMutedAndStaleCountersCannotForceRetryBudget() {
        var p = CatAudioBudget()
        for (t, sent, retry) in [(1.0, 10.0, 9.0), (2, 100, 101), (3, 100, -1)] {
            XCTAssertFalse(p.observe(timestamp: nil, sequence: nil, loss: nil, rtt: nil,
                                     localTime: t, sent: sent, resent: retry))
        }
        for t in [1e6, 8e6] {
            XCTAssertTrue(p.observe(timestamp: nil, sequence: nil, loss: nil, rtt: nil,
                                    localTime: t, sent: 100, resent: 35))
            XCTAssertEqual(p.level, .good)
        }
    }

    func testBurstAndRecoveryUseDistinctReports() {
        var p = CatAudioBudget()
        func observe(_ number: UInt64, _ loss: Double?, _ rtt: Double? = 0.03) -> Bool {
            p.observe(timestamp: Double(number) * 1e6, sequence: number, loss: loss, rtt: rtt)
        }
        XCTAssertTrue(observe(1, 0.03))
        XCTAssertFalse(observe(1, 0.7))
        XCTAssertEqual(p.level, .good)
        XCTAssertTrue(observe(2, 0.04))
        XCTAssertEqual(p.kbps(.voiceChat), 36)
        XCTAssertEqual(p.kbps(.musicStereo), 96)
        XCTAssertEqual(p.kbps(.studioDirect), 144)
        XCTAssertTrue(observe(3, 0.10))
        XCTAssertEqual(p.kbps(.musicStereo), 64)
        for i in 4...8 { XCTAssertTrue(observe(UInt64(i), 0)) }
        XCTAssertFalse(observe(9, nil, nil))
        XCTAssertFalse(observe(9, .nan, .infinity))
        XCTAssertEqual(p.level, .poor)
        XCTAssertTrue(observe(10, 0))
        XCTAssertEqual(p.level, .strained)
        for i in 11...16 { XCTAssertTrue(observe(UInt64(i), 0)) }
        XCTAssertEqual(p.level, .good)
        XCTAssertTrue(observe(17, nil, 0.5))
        XCTAssertEqual(p.level, .poor)
    }

    func testRejoinExcludesStaleOrUnidentifiedFeedback() {
        func matches(_ source: UInt?, _ id: String?) -> Bool {
            CatAudioSender.matches(ssrc: 42, outboundID: "current", source: source, localID: id)
        }
        XCTAssertFalse(matches(41, nil))
        XCTAssertFalse(matches(41, "current"))
        XCTAssertFalse(matches(42, "old"))
        XCTAssertFalse(matches(nil, nil))
        XCTAssertTrue(matches(nil, "current"))
        XCTAssertTrue(matches(42, nil))
        XCTAssertTrue(matches(42, "current"))
    }

    func testTrackChangesAndRejectedBudgetAreNotClaimed() {
        var control = CatAudioSender()
        var writes = [Int]()
        func sample(_ ssrc: UInt?, _ n: UInt64, _ fraction: Double, accept: Bool = true) -> (String?, Int?) {
            control.update(ssrc: ssrc, profile: .musicStereo, timestamp: Double(n) * 1e6,
                           sequence: n, loss: fraction, rtt: nil) { _, kbps in
                writes.append(kbps)
                return accept
            }
        }
        XCTAssertEqual(sample(42, 1, 0).1, 128)
        XCTAssertNil(sample(42, 2, 0.20, accept: false).1)
        XCTAssertEqual(sample(42, 3, 0).1, 64)
        XCTAssertNil(sample(42, 3, 0).0)
        XCTAssertNil(sample(nil, 4, 0).1)
        XCTAssertEqual(sample(43, 5, 0).1, 128)
        XCTAssertEqual(writes, [128, 64, 64, 128])
    }

    func testConcealmentTracksChangesAndCounterReset() {
        var window = CatConcealmentWindow()
        XCTAssertNil(window.sample(["p": .init(time: 0, count: 70)]))
        XCTAssertEqual(window.sample(["p": .init(time: 1000, count: 70)]), 0)
        XCTAssertEqual(window.sample(["p": .init(time: 2000, count: 550)]), 480)
        XCTAssertNil(window.sample(["p": .init(time: 3000, count: 0)]))
        XCTAssertNil(window.sample(["new": .init(time: 4000, count: 900)]))
        XCTAssertNil(window.sample([:]))
    }

    func testTelemetryRoundTripAndUnknowns() throws {
        var sample = CatGatewayTelemetryRequest(roomId: "test", uid: "one")
        let encoder = JSONEncoder()
        let first = String(decoding: try encoder.encode(sample), as: UTF8.self)
        XCTAssertFalse(first.contains("concealed_samples"))
        XCTAssertFalse(first.contains("tx_target_kbps"))
        sample.txTargetKbps = 96
        sample.nsEnabled = false
        sample.concealedSamples = 0
        sample.networkState = "strained"
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(sample)) as? [String: Any])
        XCTAssertEqual(obj["network_state"] as? String, "strained")
        XCTAssertEqual(obj["tx_target_kbps"] as? Int, 96)
        XCTAssertEqual(obj["concealed_samples"] as? Int, 0)
        XCTAssertEqual(obj["ns_enabled"] as? Bool, false)
    }

    func testResidualNoiseAndSpeechOnset() {
        let voice = CatVoiceCleanup()
        var seed: UInt32 = 173
        var before = 0.0, after = 0.0
        for j in 0..<120 {
            var block = (0..<480).map { _ -> Float in
                seed = seed &* 1664525 &+ 1013904223
                return Float(seed >> 16) / 100 - 327
            }
            if j > 90 { before += power(block) }
            voice.process(&block, nil, frames: 480, rate: 48000, now: Double(j) / 100)
            if j > 90 { after += power(block) }
        }
        let attenuation = 10 * log10(before / after)
        print("noise reduction dB", attenuation)
        XCTAssertGreaterThan(attenuation, 8)
        let clean = (0..<480).map { Float(400 * sin(Double($0) * 0.035)) }
        var speech = clean
        for j in 0..<3 {
            speech = clean
            voice.process(&speech, nil, frames: 480, rate: 48000, now: Double(j + 120) / 100)
        }
        XCTAssertEqual(speech, clean)
    }

    func testEchoProjectionAndIndependentDoubleTalk() {
        let voice = CatVoiceCleanup()
        var seed: UInt32 = 72
        var ring = [[Float]]()
        var echoIn = 0.0, residual = 0.0, nearIn = 0.0, nearOut = 0.0
        for j in 0..<185 {
            let far = (0..<480).map { _ -> Float in
                seed = seed &* 1664525 &+ 1013904223
                return Float(seed >> 16) * 0.3 - 9800
            }
            ring.append(far)
            let now = Double(j) / 100
            voice.history.push(far, nil, frames: 480, now: now)
            guard j >= 9 else { continue }
            let echo = ring[j-9].map { $0 * 0.45 }
            let near = (0..<480).map { j < 95 ? Float.zero : Float(2200 * sin(Double($0 + j*480) * 0.038)) }
            var x = zip(echo, near).map(+)
            var y = x
            voice.process(&x, &y, frames: 480, rate: 48000, now: now + 0.002)
            XCTAssertEqual(x, y)
            if j > 16 && j < 95 {
                echoIn += power(echo)
                residual += power(x)
            }
            if j > 100 {
                nearIn += power(near)
                nearOut += zip(x, near).reduce(0.0) { $0 + Double($1.0 * $1.1) }
            }
        }
        let erle = 10 * log10(echoIn / residual)
        let retained = 20 * log10(nearOut / nearIn)
        print("residual echo reduction dB", erle, "double-talk speech change dB", retained)
        XCTAssertGreaterThan(erle, 20)
        XCTAssertLessThan(abs(retained), 0.5)
        // Stale reference must not erase the same signal after a gap.
        var stale = ring.last!
        voice.process(&stale, nil, frames: 480, rate: 48000, now: 3.0)
        XCTAssertEqual(stale, ring.last!)
    }

    private func power(_ x: [Float]) -> Double {
        x.reduce(0) { $0 + Double($1) * Double($1) }
    }
}
