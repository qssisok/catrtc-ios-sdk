import XCTest
@testable import CatRTCKit

final class AudioPressureTests: XCTestCase {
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
