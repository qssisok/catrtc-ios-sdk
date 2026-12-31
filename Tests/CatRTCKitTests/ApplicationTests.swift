import Foundation
import XCTest
@testable import CatRTCKit

private enum TicketFixture {
    static let now = Int(Date().timeIntervalSince1970)
    static func ticket(_ changes: [String: Any] = [:], header: [String: String] = ["alg": "HS256", "typ": "JWT"]) -> String {
        let fields: [String: Any] = [
            "iss": "app10001", "aud": "catrtc-join", "sub": "user", "room_id": "r", "scene": "1v1_voice",
            "can_publish": false, "can_subscribe": true, "iat": now, "exp": now + 600
        ]
        func segment(_ value: Any) -> String {
            try! JSONSerialization.data(withJSONObject: value, options: .sortedKeys).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        // Simulate a 32-byte signature. Only the gateway can validate a real token.
        return segment(header) + "." + segment(fields.merging(changes) { _, b in b }) + "." + String(repeating: "A", count: 43)
    }
    static let first = ticket()
    static let second = ticket(["can_publish": true])
}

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
        else if ["bound.invalid", "echo.invalid", "redirect.invalid"].contains(url.host) {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Keke-Is-Host"))
            let renewed = auth == "Bearer " + TicketFixture.second
            XCTAssertTrue(renewed || auth == "Bearer " + TicketFixture.first)
            if operation == "route" { XCTAssertTrue(renewed) }
            if operation == "token" {
                var body = request.httpBody
                if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    body = try? Data(reading: stream)
                }
                let payload = try? JSONDecoder().decode(CatGatewayTokenRequest.self, from: body ?? Data())
                XCTAssertEqual(payload?.sdkVersion, "1.9.8")
                XCTAssertEqual(payload?.scene, "1v1_voice")
                XCTAssertEqual(payload?.roomId, "r")
            }
        } else { XCTAssertEqual(auth, "Bearer business") }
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
        let echo = url.host == "echo.invalid"
        let bytes = try! JSONSerialization.data(withJSONObject: ["code": echo ? 401 : 0, "message": echo ? auth! : "", "data": data])
        let mock = operation == "telemetry" ? url.host?.components(separatedBy: ".").first : nil
        if mock == "timeout" {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let status = url.host == "redirect.invalid" ? 302 : (mock.flatMap { Int($0) } ?? 200)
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

extension ApplicationTests {
    private func boundGateway(_ host: String = "bound.invalid") throws -> CatGatewayClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ApplicationExchange.self]
        return try CatGatewayClient(baseURL: URL(string: "https://" + host)!, appID: "app10001",
                                    businessToken: TicketFixture.first, allowInsecureDevelopment: false,
                                    urlSession: URLSession(configuration: config))
    }

    func testBusinessTokenOriginAndCompatibility() throws {
        let token = TicketFixture.first
        let gateway = try CatGatewayClient.fromBusinessToken(baseURL: URL(string: "https://test.invalid:443/")!,
                                                               appID: "app10001", businessToken: token)
        XCTAssertEqual(gateway.userID, "user")
        XCTAssertEqual(gateway.businessRoomID, "r")
        let prefix = URL(string: "https://test.invalid/proxy/")!
        let legacy = try CatGatewayClient(baseURL: prefix, appID: "app10001", uid: "user") { _, _ in "business" }
        XCTAssertNil(legacy.businessRoomID)
        XCTAssertFalse(legacy.updateBusinessToken(token))
        let local = URL(string: "http://127.0.0.1:8080")!
        XCTAssertNoThrow(try CatGatewayClient.fromBusinessToken(baseURL: local, appID: "app10001",
                                                                 businessToken: token, allowInsecureDevelopment: true))
        for url in [local.absoluteString, prefix.absoluteString, "https://user@test.invalid", "https://test.invalid/?x",
                    "https://test.invalid/#x", "https://test.invalid/%2F", "https://test.invalid:65536", "https://test.invalid:0"] {
            XCTAssertThrowsError(try CatGatewayClient.fromBusinessToken(baseURL: XCTUnwrap(URL(string: url)),
                                                                        appID: "app10001", businessToken: token))
        }
    }

    func testBusinessTokenRejectsInvalidClaimsAndMismatchedGrants() throws {
        let now = TicketFixture.now
        let bad: [[String: Any]] = [
            ["iss": "app10002"], ["aud": "admin"], ["sub": ""], ["sub": "catrtc-worker-agent"], ["sub": "a\n"],
            ["room_id": " "], ["room_id": "ca17.room"], ["room_id": String(repeating: "猫", count: 25)],
            ["scene": "video"], ["can_publish": 1], ["can_subscribe": "false"], ["can_subscribe": NSNull()],
            ["iat": true], ["iat": now + 30], ["iat": now - 30, "exp": now], ["exp": now + 3601], ["exp": now - 1],
            ["nbf": -1], ["nbf": now + 120], ["nbf": "now"], ["iat": 0], ["video": ["roomJoin": true]], ["app_id": "app10001"]
        ]
        let valid = TicketFixture.first
        let malformed = ["Bearer " + valid, valid + ".", String(valid.dropLast()), "admin.key", String(repeating: "a", count: 4097),
                         TicketFixture.ticket(header: ["alg": "none", "typ": "JWT"]), TicketFixture.ticket(header: ["alg": "HS256"])]
        for token in malformed + bad.map({ TicketFixture.ticket($0) }) {
            XCTAssertThrowsError(try CatGatewayClient.fromBusinessToken(baseURL: URL(string: "https://test.invalid")!,
                                                                        appID: "app10001", businessToken: token)) { error in
                XCTAssertFalse(String(describing: error).contains(token))
            }
        }
        for nbf in [0, now] {
            XCTAssertNoThrow(try CatGatewayClient.fromBusinessToken(baseURL: URL(string: "https://test.invalid")!,
                appID: "app10001", businessToken: TicketFixture.ticket(["scene": "party_voice", "nbf": nbf, "exp": now + 3600])))
        }
    }

    @MainActor
    func testBusinessTokenJoinRenewAndReport() async throws {
        let gateway = try boundGateway()
        let driver = CatLoopbackTransportDriver()
        let engine = CatRTCEngineManager(transport: driver, gatewayClient: gateway)
        defer { engine.leaveChannel(completion: nil) }
        let joined = expectation(description: "joined with ticket scene")
        engine.joinRoom(roomID: "r") { code in
            XCTAssertEqual(code, CatErrorCode.ok)
            joined.fulfill()
        }
        await fulfillment(of: [joined], timeout: 3)
        XCTAssertFalse(driver.isPublishingMic)
        XCTAssertTrue(gateway.updateBusinessToken(TicketFixture.second))
        for claim in [["iss": "app10002"], ["sub": "other"], ["room_id": "other"], ["scene": "party_voice"]] {
            XCTAssertFalse(gateway.updateBusinessToken(TicketFixture.ticket(claim)))
        }
        try await engine.renewToken()
        XCTAssertFalse(driver.isPublishingMic)
        _ = try await gateway.fetchRoute(uid: "user", roomId: "r")
        _ = try await gateway.reportConnectionFallback(uid: "user", isHost: true,
            request: CatGatewayFallbackRequest(roomId: "r", errorCode: 2001, detail: "fixture", routeVersion: 12))
        let cfg = try await gateway.fetchJoinSession(uid: "user", isHost: true, isOnMic: true, request: .init(roomId: "r"))
        let report = CatGatewayTelemetryRequest(roomId: "r", uid: "user")
        let ok = await gateway.sendTelemetry(report, token: cfg.token)
        XCTAssertEqual(ok, .rejoin)
        let bad = await gateway.sendTelemetry(report, token: TicketFixture.first)
        XCTAssertEqual(bad, .rejected)
        do {
            _ = try await gateway.fetchJoinSession(roomID: "other")
            XCTFail("Room change accepted")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userAuthenticationRequired) }
        do {
            _ = try await gateway.fetchRoute(uid: "other", roomId: "r")
            XCTFail("User change accepted")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userAuthenticationRequired) }
    }

    func testConcurrentBusinessTokenReplacementKeepsOneRoom() throws {
        let store = try CatBusinessToken(appID: "app10001", token: TicketFixture.first)
        let other = TicketFixture.ticket(["room_id": "other"])
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let expected = index.isMultiple(of: 2) ? TicketFixture.first : TicketFixture.second
            XCTAssertTrue(store.replace(with: expected))
            XCTAssertFalse(store.replace(with: other))
            let active = try? store.ticket(uid: "user", room: "r")
            XCTAssertTrue(active == TicketFixture.first || active == TicketFixture.second)
        }
    }

    func testBusinessTokenRejectsRedirectAndRedactsErrors() async throws {
        for host in ["echo.invalid", "redirect.invalid"] {
            do {
                _ = try await boundGateway(host).fetchJoinSession(roomID: "r")
                XCTFail("Unexpected grant")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains(TicketFixture.first))
                XCTAssertFalse(String(describing: (error as NSError).userInfo).contains(TicketFixture.first))
            }
        }
    }
}
