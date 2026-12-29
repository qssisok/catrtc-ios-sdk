import XCTest
@testable import CatRTCKit

final class AudioPressureTests: XCTestCase {
    func testPublisherBurstProtectionOnlyRecoversAfterFreshHealthyWindows() {
        var sender = CatAudioSender()
        var changes = [Int]()
        func step(_ index: UInt64, _ loss: Double?, sequence: UInt64? = nil,
                  sent: Double = 75, retries: Double = 0, rtt: Double = 0.04) -> Int? {
            let time = Double(index) * 1e6
            return sender.update(ssrc: 91, profile: .musicStereo, timestamp: time,
                                 sequence: sequence ?? index, loss: loss, rtt: rtt,
                                 localTime: time, sent: sent, resent: retries) { _, rate in
                changes.append(rate)
                return true
            }.1
        }
        // Observed loss fractions in the run with a full second of downstream
        // concealment. A repeated poll of the same RTCP report counts once.
        XCTAssertEqual(step(29, 0), 128)
        XCTAssertEqual(step(30, 0.13671875), 64)
        XCTAssertEqual(step(31, 0.13671875, sequence: 30), 64)
        XCTAssertEqual(step(32, 0.23046875), 40)
        XCTAssertEqual(changes, [128, 64, 40])
        for i in UInt64(33)...37 { XCTAssertEqual(step(i, 0), 40) }
        XCTAssertEqual(step(38, 0, retries: 6), 40)
        XCTAssertEqual(step(39, 0), 40)
        XCTAssertEqual(step(40, nil), 40)
        XCTAssertEqual(step(41, 0, sent: 0), 40)
        XCTAssertEqual(step(42, 0, rtt: 0.3), 40)
        for i in UInt64(43)...60 {
            XCTAssertEqual(step(i, 0), i < 48 ? 40 : (i < 54 ? 64 : (i < 60 ? 96 : 128)))
        }
    }

    func testBurstGovernorRequiresActiveMatchingSenderAndResetsWithSSRC() {
        var sender = CatAudioSender()
        func step(_ n: UInt64, _ loss: Double, ssrc: UInt = 1, sent: Double = 80,
                  profile: CatAudioProfile = .studioDirect, accepted: Bool = true) -> Int? {
            let time = Double(n) * 1e6
            return sender.update(ssrc: ssrc, profile: profile, timestamp: time, sequence: n,
                                 loss: loss, rtt: nil, localTime: time, sent: sent) { _, _ in accepted }.1
        }
        XCTAssertEqual(step(1, 0.8, sent: 15), 96)
        XCTAssertEqual(step(2, 0.10), 96)
        XCTAssertEqual(step(8, 0.15), 96)
        XCTAssertEqual(step(9, 0.15, ssrc: 2), 96)
        XCTAssertNil(step(10, 0.30, ssrc: 2, accepted: false))
        XCTAssertEqual(step(11, 0, ssrc: 2), 48)
        XCTAssertEqual(step(12, 0, ssrc: 3), 192)
        XCTAssertEqual(step(13, 0.50, ssrc: 4, profile: .voiceChat), 24)
        XCTAssertEqual(step(14, 0.30, ssrc: 5, profile: .musicStereo), 40)
    }

    private func path(_ n: UInt64, pair: String = "primary", responses: UInt64? = nil,
                      rtt: Double = 0.02, wait: Double? = nil, discarded: UInt? = nil) -> CatAudioPath {
        CatAudioPath(pair: pair, time: Double(n) * 1e6, responses: responses ?? n, rtt: rtt,
                     packets: n * 50, wait: wait, discarded: discarded)
    }

    func testPublisherProtectsMusicAheadOfDelayedRTCP() {
        // Replay the observed RTT and loss sequence with a fresh publisher ICE
        // clock and delayed RTCP. Device reports aggregate RTT, so this fixture
        // models publisher congestion, not the unobserved ICE response counter.
        var sender = CatAudioSender()
        func step(_ i: UInt64, _ seconds: Double, _ loss: Double?, _ feedback: UInt64) -> Int? {
            sender.update(ssrc: 91, profile: .musicStereo, timestamp: Double(i) * 1e6,
                          sequence: feedback, loss: loss, rtt: nil,
                          path: path(i, rtt: seconds), music: true) { id, _ in id == 91 }.1
        }
        XCTAssertEqual(step(1, 0.139, 0.03, 1), 96)
        XCTAssertEqual(step(2, 0.129, 0, 2), 96)
        XCTAssertEqual(step(3, 0.129, 0, 2), 96)
        XCTAssertEqual(step(4, 0.601, 0, 2), 64)
        XCTAssertEqual(step(5, 0.601, 0.01171875, 3), 64)
        XCTAssertEqual(step(6, 4.230, 0, 4), 64)
        XCTAssertEqual(step(7, 4.230, 0.71484375, 5), 64)
        for i in UInt64(8)...19 {
            XCTAssertEqual(step(i, 0.022, 0, i), i < 13 ? 64 : (i < 19 ? 96 : 128))
        }
    }

    func testPathCountersAndPairIsolation() {
        let first = path(1, wait: 0.5, discarded: 2)
        XCTAssertEqual(path(2, wait: 4.5).pressure(after: first), .poor)
        XCTAssertEqual(path(2, discarded: 10).pressure(after: first), .poor)
        XCTAssertNil(path(2, pair: "secondary", wait: 4.5, discarded: 10).pressure(after: first))
        XCTAssertNil(path(2, responses: 1, rtt: 4, wait: 0, discarded: 0).pressure(after: first))
        XCTAssertNil(path(1, responses: 2, rtt: 4).pressure(after: first))
        XCTAssertNil(path(7, wait: 45, discarded: 120).pressure(after: first))
        XCTAssertEqual(path(2, rtt: 0.32).pressure(after: first), .strained)
    }

    func testRetryPressureUsesActiveMixAndStopsOnSSRCChange() {
        var sender = CatAudioSender()
        func tick(_ id: UInt, _ music: Bool) -> Int? {
            sender.update(ssrc: id, profile: .musicStereo, timestamp: nil, sequence: nil,
                          loss: nil, rtt: nil, localTime: 1e6, sent: 100, resent: 26, music: music) { _, _ in true }.1
        }
        XCTAssertEqual(tick(1, true), 64)
        XCTAssertEqual(tick(2, false), 128)
    }

    func testHighConcealmentWithJitterProtectsImmediately() {
        var window = CatReceiverWindow()
        var applied: [Int] = []
        func step(_ n: Int, _ jitter: Double) {
            _ = window.sample(["a": .init(us: Double(n) * 1e6, samples: UInt64(n * 48_000),
                               delay: nil, target: nil, nacks: nil, concealed: UInt64(min(n, 2) * 9_600),
                               jitter: jitter, source: 55)]) { _, floor in applied.append(floor); return true }
        }
        step(0, 0)
        step(1, 0.002)
        XCTAssertEqual(applied, [0])
        step(2, 0.08)
        XCTAssertEqual(applied.last, 80)
        for n in 3...18 { step(n, 0.003) }
        XCTAssertEqual(applied.last, 0)
    }
}
