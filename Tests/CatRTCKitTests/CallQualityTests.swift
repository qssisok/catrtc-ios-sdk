import XCTest
@testable import CatRTCKit

final class CallQualityTests: XCTestCase {
    #if canImport(LiveKit)
    func testRecoveryURLUsesFreshRouteAndPort() {
        let previous = "wss://backup.example:9000"
        let next = "wss://west.example:9200/live"
        XCTAssertEqual(CatLiveKitTransport.recoveryURL(primary: next, previous: previous,
            backup: previous, sameRoute: true), previous)
        XCTAssertEqual(CatLiveKitTransport.recoveryURL(primary: next, previous: previous,
            backup: previous, sameRoute: false), next)
        XCTAssertEqual(CatLiveKitTransport.recoveryURL(primary: "ws://127.0.0.1:7990/live",
            previous: "ws://device.example:7880", backup: nil, sameRoute: false),
            "ws://device.example:7990/live")
    }
    #endif

    func testJoinTimingAndRecovery() throws {
        let quality = CatCallQuality(start: 10)
        var sample = CatGatewayTelemetryRequest(roomId: "r", uid: "u")
        quality.connected(at: 10.25)
        XCTAssertEqual(quality.attachmentEvent, "join")
        quality.observe(9.5)
        quality.stamp(&sample)
        XCTAssertEqual(sample.joinMs, 250)
        XCTAssertNil(sample.firstAudioMs)
        XCTAssertEqual(sample.sampleSeq, 1)
        XCTAssertEqual(sample.reconnectCount, 0)
        quality.observe(12.5)
        quality.connected(at: 15)
        XCTAssertEqual(quality.attachmentEvent, "stats")
        quality.observe(16)
        quality.stamp(&sample)
        XCTAssertEqual(sample.joinMs, 250)
        XCTAssertEqual(sample.firstAudioMs, 2500)
        XCTAssertEqual(sample.reconnectCount, 1)
        XCTAssertEqual(sample.sampleSeq, 2)
        XCTAssertEqual(sample.callID, quality.id)
        XCTAssertNotEqual(CatCallQuality().id, quality.id)
        let data = try JSONEncoder().encode(sample)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["first_audio_ms"] as? Int, 2500)
        let req = CatGatewayTokenRequest(roomId: "r", preferredRegion: "east")
        let dto = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any]
        XCTAssertEqual(dto?["preferred_region"] as? String, "east")
    }

    func testAlignedConcealmentOnly() {
        var window = CatReceiverWindow()
        func row(_ n: UInt64, _ plc: UInt64?) -> CatReceiverWindow.Stats {
            .init(us: Double(n), samples: n, delay: nil, target: nil, nacks: nil,
                  concealed: plc, jitter: nil, source: 7)
        }
        XCTAssertNil(window.sample(["a": row(1, 0)]).emitted)
        XCTAssertNil(window.sample(["a": row(10, 0), "b": row(11, 2)]).emitted)
        let sample = window.sample(["a": row(30, 2), "b": row(31, 3)])
        XCTAssertEqual(sample.concealed, 3)
        XCTAssertEqual(sample.emitted, 40)
        XCTAssertNil(window.sample(["a": row(31, 2)]).emitted)
        XCTAssertNil(window.sample(["a": row(35, 0)]).emitted)
        XCTAssertNil(window.sample(["a": row(36, nil)]).emitted)
    }
}
