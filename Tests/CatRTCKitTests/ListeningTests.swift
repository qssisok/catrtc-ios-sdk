import XCTest
@testable import CatRTCKit

final class ListeningTests: XCTestCase {
    func testLocalChoiceSurvivesGlobalMute() {
        var prefs = CatListeningPreferences()
        XCTAssertFalse(prefs.set("  ", mute: true))
        XCTAssertFalse(prefs.set("b", volume: -1))
        XCTAssertFalse(prefs.set("b", volume: 101))
        XCTAssertTrue(prefs.set("b", volume: 25))
        XCTAssertEqual(prefs.gain("b"), 0.25)
        XCTAssertTrue(prefs.set("b", mute: true))
        XCTAssertEqual(prefs.gain("c"), 1)
        prefs.muteAll = true
        XCTAssertEqual(prefs.gain("c"), 0)
        prefs.muteAll = false
        XCTAssertEqual(prefs.gain("b"), 0)
        XCTAssertTrue(prefs.set("b", mute: false))
        XCTAssertEqual(prefs.gain("b"), 0.25)
    }

    func testNoBusinessTicketOverPlaintext() async {
        let client = CatGatewayClient(baseURL: URL(string: "http://rtc.example.invalid")!) { _, _ in
            XCTFail("Do not request a ticket for a plaintext endpoint")
            return ""
        }
        do {
            _ = try await client.fetchRoute(uid: "u", roomId: "room")
            XCTFail("Expected insecure endpoint rejection")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .secureConnectionFailed)
        }
    }

    func testRouteAndSample() throws {
        let route = try JSONDecoder().decode(CatRoomRoute.self, from: Data(#"{"room_id":"r","provider":"catrtc","route_version":12345678900}"#.utf8))
        XCTAssertEqual(route.routeVersion, 12345678900)
        var report = CatGatewayTelemetryRequest(roomId: "r", uid: "a")
        report.remoteAudio = [CatRemoteAudioSample(uid: "b", decodedFrames: 48000, audioLevel: 0, muted: false, volume: 25)]
        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(CatGatewayTelemetryRequest.self, from: data)
        XCTAssertEqual(decoded.remoteAudio, report.remoteAudio)
        XCTAssertNil(decoded.captureLevel)
    }
}
