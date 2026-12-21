import Foundation
import XCTest
@testable import CatRTCKit

/// Isolated URLSession. No test requires a real room, device or gateway.
private final class RecoveryGateway: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.path == "/v2/rtc/token",
              request.httpMethod == "POST", request.value(forHTTPHeaderField: "X-Keke-UID") == "user",
              request.value(forHTTPHeaderField: "X-Keke-On-Mic") == nil else {
            XCTFail("Recovery must only read the current seat")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let host = url.host
        var data: [String: Any] = [
            "room_id": "room", "uid": host == "foreign.invalid" ? "other" : "user",
            "provider": host == "switch.invalid" ? "agora" : "catrtc",
            "route_version": host == "stale.invalid" ? 2 : 4,
            "token": "new-grant", "expire_at": 2000000000,
            "catrtc_config": ["ws_url": "wss://new.invalid", "stereo_supported": false,
                              "audio_profile": "voice_chat"],
            "encryption": ["enabled": false, "mode": "none"],
            "device_3a_policy": ["aec_mode": "auto", "ai_ns_level": 1, "capture_latency_offset_ms": 0]
        ]
        if host == "missing.invalid" { data.removeValue(forKey: "route_version") }
        let result = try! JSONSerialization.data(withJSONObject: ["code": 0, "message": "", "data": data])
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class RecoveryEvents: CatRTCEventDelegate {
    var failed: (() -> Void)?
    func catRtcDidOccurFatalError(code: Int, message: String) { failed?() }
    func catRtcDidJoinRoom(channelId: String, uid: String, elapsedMs: Int) {}
    func catRtcDidRemoteUserJoined(uid: String) {}
    func catRtcDidRemoteUserLeft(uid: String, reason: Int) {}
    func catRtcDidRemoteAudioMuted(uid: UInt, muted: Bool) {}
    func catRtcDidReportActiveSpeakers(speakingUids: [String], allUids: [String]) {}
    func catRtcTokenPrivilegeWillExpire() {}
}

final class RecoveryTests: XCTestCase {
    @MainActor
    private func joined(_ driver: CatLoopbackTransportDriver, host: String = "fresh.invalid",
                        encrypted: Bool = false, call: Bool = false) async -> CatRTCEngineManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecoveryGateway.self]
        let client = CatGatewayClient(baseURL: URL(string: "https://\(host)")!, urlSession: URLSession(configuration: config))
        let engine = CatRTCEngineManager(transport: driver, gatewayClient: client)
        let grant = CatRTCSessionConfig(provider: .catrtc, roomId: "room", uid: "user", token: "old-grant",
            wsUrl: "wss://old.invalid", encryptionKey: encrypted ? "test-fixture" : nil,
            encryptionSalt: encrypted ? "salt" : nil, routeVersion: 3, stereoSupported: true)
        let done = expectation(description: "connected")
        let completion: (Int) -> Void = { code in
            XCTAssertEqual(code, CatErrorCode.ok)
            done.fulfill()
        }
        if call { engine.joinAudio(config: grant, completion: completion) }
        else { engine.joinRoomAudio(config: grant, completion: completion) }
        await fulfillment(of: [done], timeout: 3)
        return engine
    }

    @MainActor
    func testAudienceCannotStartCaptureAndCallCanPublish() async {
        let driver = CatLoopbackTransportDriver()
        let engine = await joined(driver)
        engine.setMuteLocalAudioStream(false)
        XCTAssertFalse(driver.isPublishingMic)
        engine.setRoleType(.broadcaster) { XCTAssertTrue($0) }
        engine.setMuteLocalAudioStream(false)
        XCTAssertTrue(driver.isPublishingMic)
        engine.setRoleType(.audience) { XCTAssertTrue($0) }
        engine.setMuteLocalAudioStream(false)
        XCTAssertFalse(driver.isPublishingMic)
        engine.leaveChannel(completion: nil)
        let callDriver = CatLoopbackTransportDriver()
        let call = await joined(callDriver, call: true)
        XCTAssertTrue(callDriver.isPublishingMic)
        call.leaveChannel(completion: nil)
    }

    @MainActor
    func testRevocationStopsCaptureAndCannotBeReplayed() async {
        let driver = CatLoopbackTransportDriver()
        let engine = await joined(driver)
        let id = UUID()
        engine.beginRoomAudioPublishing(roomId: "room", uid: "wrong", sessionId: id, isOnMic: true)
        engine.setRoleType(.broadcaster) { XCTAssertFalse($0) }
        engine.beginRoomAudioPublishing(roomId: "room", uid: "user", sessionId: id, isOnMic: true)
        engine.setRoleType(.broadcaster) { XCTAssertTrue($0) }
        engine.setMuteLocalAudioStream(false)
        XCTAssertTrue(driver.isPublishingMic)
        let now = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(engine.confirmRoomMicList(roomId: "room", uid: "user", sessionId: UUID(),
                                                 isOnMic: false, requestedAt: now, isSnapshot: true))
        XCTAssertTrue(driver.isPublishingMic)
        XCTAssertTrue(engine.confirmRoomMicList(roomId: "room", uid: "user", sessionId: id,
                                                isOnMic: false, requestedAt: now, isSnapshot: true))
        XCTAssertFalse(driver.isPublishingMic)
        XCTAssertFalse(engine.confirmRoomMicList(roomId: "room", uid: "user", sessionId: id,
                                                 isOnMic: true, requestedAt: now - 1, isSnapshot: true))
        engine.setMuteLocalAudioStream(false)
        XCTAssertFalse(driver.isPublishingMic)
        engine.leaveChannel(completion: nil)
    }

    @MainActor
    func testNewGrantAndVoiceOnlyMuteAfterFullDisconnect() async throws {
        for silent in [true, false] {
            let driver = CatLoopbackTransportDriver()
            let engine = await joined(driver)
            engine.setRoleType(.broadcaster) { XCTAssertTrue($0) }
            engine.setMuteLocalAudioStream(false)
            if silent { XCTAssertEqual(engine.setMuteLocalMicIgnoreMusic(true), 0) }
            driver.disconnectSync()
            engine.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed, detail: "fixture")
            for _ in 0..<150 where engine.currentProfile != .voiceChat {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(engine.currentProfile, .voiceChat)
            XCTAssertEqual(driver.connectedURL, "wss://new.invalid")
            XCTAssertEqual(driver.isPublishingMic, !silent)
            engine.setMuteLocalAudioStream(false)
            XCTAssertTrue(driver.isPublishingMic)
            engine.leaveChannel(completion: nil)
        }
    }

    @MainActor
    func testRejoinRejectsForeignStaleMissingAndDowngradedGrants() async {
        for host in ["foreign.invalid", "stale.invalid", "missing.invalid", "unencrypted.invalid"] {
            let driver = CatLoopbackTransportDriver()
            let engine = await joined(driver, host: host, encrypted: host == "unencrypted.invalid")
            let events = RecoveryEvents()
            let failed = expectation(description: "rejected \(host)")
            events.failed = { failed.fulfill() }
            engine.delegate = events
            driver.disconnectSync()
            engine.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed, detail: "fixture")
            await fulfillment(of: [failed], timeout: 3)
            XCTAssertNil(driver.connectedURL)
            XCTAssertFalse(driver.isPublishingMic)
            engine.leaveChannel(completion: nil)
        }
    }

    @MainActor
    func testChangedProviderNotifiesHostWithoutReopeningCatRTC() async {
        let driver = CatLoopbackTransportDriver()
        let engine = await joined(driver, host: "switch.invalid")
        let changed = expectation(description: "new route")
        engine.onRoomRouteChanged = { route in
            XCTAssertEqual(route.routeVersion, 4)
            XCTAssertEqual(route.provider, .agora)
            changed.fulfill()
        }
        driver.disconnectSync()
        engine.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed, detail: "fixture")
        await fulfillment(of: [changed], timeout: 3)
        XCTAssertNil(driver.connectedURL)
        engine.leaveChannel(completion: nil)
    }

    @MainActor
    func testInvalidationRequiresStrictlyNewerGrant() async {
        let driver = CatLoopbackTransportDriver()
        let engine = await joined(driver)
        engine.setRoleType(.broadcaster) { XCTAssertTrue($0) }
        engine.setMuteLocalAudioStream(false)
        let events = RecoveryEvents()
        let failed = expectation(description: "same route declined")
        events.failed = { failed.fulfill() }
        engine.delegate = events
        engine.recover(code: CatErrorCode.iceMediaFailed, detail: "test", invalidated: 4)
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertFalse(driver.isPublishingMic)
        engine.leaveChannel(completion: nil)
    }
}
