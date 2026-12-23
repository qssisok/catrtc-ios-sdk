import Foundation
import XCTest
@testable import CatRTCKit

private final class ApplicationExchange: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let operation = url.lastPathComponent
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-CatRTC-App-ID"), "app10001")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Keke-UID"), "user")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Keke-On-Mic"))
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if operation == "telemetry" { XCTAssertTrue(auth?.hasPrefix("Bearer e30.") == true) }
        else { XCTAssertEqual(auth, "Bearer business") }
        let app = url.host == "other.invalid" ? "app10002" : "app10001"
        let media = "app10001:r"
        let claims: [String: Any] = [
            "app_id": "app10001", "room_id": "r", "sub": "user",
            "exp": Int(Date().timeIntervalSince1970) + 600,
            "video": ["room": media, "roomJoin": true]
        ]
        let encoded = try! JSONSerialization.data(withJSONObject: claims).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let data: [String: Any] = [
            "room_id": "r", "uid": "user", "app_id": app,
            "media_room_id": url.host == "wrong.invalid" ? "different" : media,
            "provider": "catrtc", "route_version": 12, "fallback_triggered": false,
            "reason": "", "rejoin_required": true,
            "token": "e30." + encoded + ".test", "expire_at": claims["exp"]!,
            "catrtc_config": ["ws_url": url.host == "ws.invalid" ? "ws://room.invalid" : "wss://room.invalid",
                              "audio_profile": "music_stereo", "stereo_supported": true],
            "encryption": ["enabled": false, "mode": "none"],
            "device_3a_policy": ["aec_mode": "auto", "ai_ns_level": 1, "capture_latency_offset_ms": 0]
        ]
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": 0, "message": "", "data": data])
        let mock = operation == "telemetry" ? url.host?.components(separatedBy: ".").first : nil
        if mock == "timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let status = mock.flatMap { Int($0) } ?? 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ApplicationTests: XCTestCase {
    private func gateway(_ host: String) throws -> CatGatewayClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ApplicationExchange.self]
        return try CatGatewayClient(baseURL: URL(string: "https://" + host)!, appID: "app10001",
                                    uid: "user", urlSession: URLSession(configuration: config)) { uid, room in
            XCTAssertEqual(uid, "user")
            XCTAssertEqual(room, "r")
            return "business"
        }
    }

    func testAppBusinessAndMediaBearersAreSeparate() async throws {
        let g = try gateway("test.invalid")
        let cfg = try await g.fetchJoinSession(roomID: "r")
        XCTAssertEqual(cfg.appID, "app10001")
        XCTAssertEqual(cfg.roomId, "r")
        XCTAssertEqual(cfg.signalRoom, "app10001:r")
        let route = try await g.fetchRoute(uid: "user", roomId: "r")
        XCTAssertEqual(route.appID, cfg.appID)
        let fallback = try await g.reportConnectionFallback(uid: "user",
            request: CatGatewayFallbackRequest(roomId: "r", errorCode: 2001, detail: "fixture", routeVersion: 12))
        XCTAssertFalse(fallback.triggered)
        let flag = await g.uploadTelemetry(CatGatewayTelemetryRequest(roomId: "r", uid: "user"), token: cfg.token)
        XCTAssertTrue(flag)
        let bad = await g.uploadTelemetry(CatGatewayTelemetryRequest(roomId: "other", uid: "user"), token: cfg.token)
        XCTAssertFalse(bad)
    }

    func testRejectsFailedAuthorizationAndRetriesTransientTelemetry() async throws {
        let sample = CatGatewayTelemetryRequest(roomId: "r", uid: "user")
        for name in ["timeout", "503", "429", "408", "401", "403", "400", "302"] {
            let g = try gateway(name + ".invalid")
            let cfg = try await g.fetchJoinSession(roomID: "r")
            let outcome = await g.sendTelemetry(sample, token: cfg.token)
            XCTAssertEqual(outcome, ["timeout", "503", "429", "408"].contains(name) ? .retry : .rejected, name)
        }
    }

    func testAppRejectsCrossApplicationAndInsecureEndpoints() async throws {
        XCTAssertThrowsError(try CatGatewayClient(baseURL: URL(string: "http://gateway.invalid")!,
            appID: "app10001", uid: "user") { _, _ in "ticket" })
        for host in ["other.invalid", "wrong.invalid", "ws.invalid"] {
            do {
                _ = try await gateway(host).fetchJoinSession(roomID: "r")
                XCTFail("Invalid grant accepted")
            } catch {}
        }
        do {
            _ = try await gateway("test.invalid").fetchRoute(uid: "other", roomId: "r")
            XCTFail("Unbound user queried the route")
        } catch {}
    }
}
