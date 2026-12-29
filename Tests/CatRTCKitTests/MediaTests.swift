import AVFoundation
import LiveKit
import XCTest
@testable import CatRTCKit

final class MediaTests: XCTestCase {
    func testWindowUsesPerStreamIntervalsAndDistinguishesSilenceFromNoReport() {
        var window = CatRTPWindow()
        let a = CatRTPWindow.Counter(timestampUs: 1_000_000, bytes: 100, received: 10, lost: 2)
        let b = CatRTPWindow.Counter(timestampUs: 2_000_000, bytes: 1100, received: 29, lost: 3)
        let c = CatRTPWindow.Counter(timestampUs: 2_500_000, bytes: 1100, received: 29, lost: 3)
        XCTAssertNil(window.measure(["a": a, "b": a]).kbps)
        let pair = window.measure(["a": b, "b": b])
        XCTAssertEqual(pair.kbps, 16)
        XCTAssertEqual(pair.loss, 5)
        XCTAssertNil(window.measure(["a": b]).kbps)
        let zero = window.measure(["a": c])
        XCTAssertEqual(zero.kbps, 0)
        XCTAssertNil(zero.loss)
        XCTAssertNil(window.measure(["a": a]).kbps)
        XCTAssertNil(window.measure([:]).kbps)
        XCTAssertNil(window.measure(["a": b]).kbps)
    }

    func testCachedCounterRequiresSameSourceAndBytes() {
        var window = CatRTPWindow()
        let first = CatRTPWindow.Counter(timestampUs: 1_000_000, bytes: 100, received: nil, lost: nil)
        let reset = CatRTPWindow.Counter(timestampUs: 1_000_000, bytes: 10, received: nil, lost: nil)
        let unknown = CatRTPWindow.Counter(timestampUs: 1_000_000, bytes: nil, received: nil, lost: nil)
        XCTAssertFalse(window.hasCachedCounter(["a": first]))
        XCTAssertNil(window.measure(["a": first]).kbps)
        XCTAssertTrue(window.hasCachedCounter(["a": first]))
        XCTAssertFalse(window.hasCachedCounter(["b": first]))
        XCTAssertFalse(window.hasCachedCounter(["a": reset]))
        XCTAssertFalse(window.hasCachedCounter(["a": unknown]))
        XCTAssertFalse(window.hasCachedCounter([:]))
        XCTAssertNil(window.measure(["a": reset]).kbps)
    }

    func testFreshZeroResetAndExpiredRateRemainDistinct() {
        var window = CatRTPWindow()
        func point(_ time: Double, _ bytes: UInt64) -> [String: CatRTPWindow.Counter] {
            ["a": .init(timestampUs: time * 1_000_000, bytes: bytes, received: nil, lost: nil)]
        }
        XCTAssertNil(window.measure(point(0, 0)).kbps)
        XCTAssertEqual(window.measure(point(1, 10_000)).kbps, 80)
        XCTAssertFalse(window.hasCachedCounter(point(2, 10_000)))
        XCTAssertEqual(window.measure(point(2, 10_000)).kbps, 0)
        XCTAssertNil(window.measure(point(3, 1)).kbps)
        XCTAssertNil(window.measure(point(8, 3)).kbps)
        XCTAssertEqual(window.measure(point(9, 1_003)).kbps, 8)
        XCTAssertNil(window.measure(point(9, 1_003)).kbps)
    }

    @MainActor func testFeedbackWaitsForNewTimestampWithoutRepeatingRate() async throws {
        let clock = CatFeedbackTimer(clock: { 0 })
        defer { clock.stop() }
        var window = CatRTPWindow()
        var sample = ["a": CatRTPWindow.Counter(timestampUs: 500_000, bytes: 1000, received: nil, lost: nil)]
        var readings = [Double?]()
        clock.start { wait in
            if wait && window.hasCachedCounter(sample) { return .retry }
            readings.append(window.measure(sample).kbps)
            return .complete
        }
        try XCTUnwrap(clock.timer).fire()
        try XCTUnwrap(clock.timer).fire()
        XCTAssertEqual(readings, [nil])
        sample = ["a": .init(timestampUs: 1_500_000, bytes: 3000, received: nil, lost: nil)]
        try XCTUnwrap(clock.timer).fire()
        XCTAssertEqual(readings, [nil, 16])
        XCTAssertGreaterThan(try XCTUnwrap(clock.timer).fireDate.timeIntervalSinceNow, 0.5)
        for _ in 0..<5 { try XCTUnwrap(clock.timer).fire() }
        XCTAssertEqual(readings, [nil, 16, nil])
    }

    @MainActor func testFeedbackBoundAndDeadline() async throws {
        var now: TimeInterval = 1
        let clock = CatFeedbackTimer(clock: { now })
        defer { clock.stop() }
        var waits = [Bool]()
        clock.start { wait in
            waits.append(wait)
            return wait ? .retry : .complete
        }
        for _ in 0..<6 { try XCTUnwrap(clock.timer).fire() }
        XCTAssertEqual(waits, [true, true, true, true, false, true])
        now += 0.101
        try XCTUnwrap(clock.timer).fire()
        XCTAssertEqual(waits.last, false)
        XCTAssertGreaterThan(try XCTUnwrap(clock.timer).fireDate.timeIntervalSinceNow, 0.5)
    }

    @MainActor func testFeedbackReplacementAndLeaveCancelPendingWork() async throws {
        let clock = CatFeedbackTimer()
        var old = 0, current = 0
        clock.start { _ in old += 1; return .retry }
        try XCTUnwrap(clock.timer).fire()
        let pending = try XCTUnwrap(clock.timer)
        clock.start { _ in
            current += 1
            clock.stop()
            return .retry
        }
        XCTAssertFalse(pending.isValid)
        pending.fire()
        XCTAssertEqual(old, 1)
        XCTAssertEqual(current, 0)
        try XCTUnwrap(clock.timer).fire()
        XCTAssertEqual(current, 1)
        XCTAssertNil(clock.timer)
    }

    @MainActor func testFeedbackDoesNotRearmOverReplacement() async throws {
        let clock = CatFeedbackTimer()
        defer { clock.stop() }
        var old = 0, current = 0
        clock.start { _ in
            old += 1
            clock.start { _ in current += 1; return .complete }
            return .retry
        }
        try XCTUnwrap(clock.timer).fire()
        try XCTUnwrap(clock.timer).fire()
        XCTAssertEqual(old, 1)
        XCTAssertEqual(current, 1)
    }

    func testUplinkStallRequiresRealAudioAndMeasuredZeros() {
        var watch = CatUplinkWatch()
        for _ in 0..<5 {
            XCTAssertFalse(watch.stalled(kbps: nil, level: 80))
            XCTAssertFalse(watch.stalled(kbps: 0, level: 0))
        }
        XCTAssertFalse(watch.stalled(kbps: 0, level: 1))
        XCTAssertFalse(watch.stalled(kbps: 0, level: 50))
        XCTAssertFalse(watch.stalled(kbps: 20, level: 50))
        XCTAssertFalse(watch.stalled(kbps: 0, level: 60))
        XCTAssertFalse(watch.stalled(kbps: nil, level: 80))
        XCTAssertFalse(watch.stalled(kbps: 0, level: 70))
        XCTAssertTrue(watch.stalled(kbps: 0, level: 80))
    }

    func testRoomAndCallKeepDifferentCaptureModes() {
        for profile in [CatAudioProfile.voiceChat, .musicStereo] {
            let room = CatLiveKitTransport.captureOptions(profile: profile, isVoiceRoom: true)
            XCTAssertTrue(room.echoCancellation)
            XCTAssertEqual(room.echoCancellationMode, .software)
            XCTAssertEqual(room.noiseSuppressionMode, .software)
        }
        let call = CatLiveKitTransport.captureOptions(profile: .voiceChat, isVoiceRoom: false)
        XCTAssertEqual(call.echoCancellationMode, .automatic)
        let studio = CatLiveKitTransport.captureOptions(profile: .studioDirect, isVoiceRoom: true)
        XCTAssertTrue(studio.echoCancellation, "The encoding profile alone does not prove an active card")
        XCTAssertEqual(studio.echoCancellationMode, .software)
        XCTAssertFalse(studio.autoGainControl || studio.noiseSuppression)
    }

    func testMeterAndMissingMetrics() throws {
        let meter = CatCaptureLevel()
        XCTAssertNil(meter.consume())
        let samples = try tone()
        meter.render(pcmBuffer: samples)
        XCTAssertGreaterThan(try XCTUnwrap(meter.consume()), 0)
        XCTAssertNil(meter.consume())
        samples.floatChannelData![0].update(repeating: 0, count: Int(samples.frameLength))
        meter.render(pcmBuffer: samples)
        XCTAssertEqual(meter.consume(), 0)
        let data = try JSONEncoder().encode(CatGatewayTelemetryRequest(roomId: "1", uid: "2", txLossPct: 0))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(json["audio_level"])
        XCTAssertNil(json["rx_bitrate_kbps"])
        XCTAssertEqual(json["tx_loss_pct"] as? Int, 0)
    }

    func testPublicationMuteDiscardsOnlyItsOwnIntervalAndKeepsFirstFrame() throws {
        let voice = CatCaptureLevel(), music = CatCaptureLevel()
        let frame = try tone()
        voice.render(pcmBuffer: frame)
        music.render(pcmBuffer: frame)
        let first = try XCTUnwrap(voice.firstPCM)
        voice.setPublicationMuted(true)
        voice.render(pcmBuffer: frame)
        let closed = voice.drain()
        XCTAssertEqual(closed.frames, 0)
        XCTAssertNil(closed.level)
        XCTAssertNil(closed.channels)
        XCTAssertEqual(voice.firstPCM, first)
        XCTAssertGreaterThan(try XCTUnwrap(music.consume()), 0)
        voice.setPublicationMuted(false)
        XCTAssertNil(voice.consume())
        voice.render(pcmBuffer: frame)
        voice.setPublicationMuted(false)
        let open = voice.drain()
        XCTAssertEqual(open.frames, 480)
        XCTAssertGreaterThan(try XCTUnwrap(open.level), 0)
        XCTAssertEqual(open.channels, 1)
        XCTAssertEqual(voice.firstPCM, first)
    }

    private func tone() throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        for i in 0..<480 { buffer.floatChannelData![0][i] = 0.25 * sin(2 * Float.pi * Float(i) / 80) }
        return buffer
    }

    #if os(macOS)
    // Opt-in. Requires a local development gateway and a running SFU.
    @MainActor func testEncryptedAudioThroughLocalSFU() async throws {
        guard let url = ProcessInfo.processInfo.environment["CATRTC_TEST_GATEWAY"].flatMap(URL.init(string:)) else {
            throw XCTSkip("Set CATRTC_TEST_GATEWAY for the LiveKit integration test")
        }
        let gateway = CatGatewayClient(baseURL: url)
        let room = String(Int.random(in: 910000000...919999999))
        let request = CatGatewayTokenRequest(roomId: room, platform: "macos")
        let tx = CatLiveKitTransport(), rx = CatLiveKitTransport()
        try AudioManager.shared.setManualRenderingMode(true)
        defer { try? AudioManager.shared.setManualRenderingMode(false) }
        do {
            for (uid, transport) in [("72001", tx), ("72002", rx)] {
                let cfg = try await gateway.fetchJoinSession(uid: uid, isOnMic: false, request: request)
                let cryptor = try CatFrameCryptor(passphrase: XCTUnwrap(cfg.encryptionKey), salt: XCTUnwrap(cfg.encryptionSalt))
                print("SFU integration connecting room=\(room) uid=\(uid)")
                try await transport.connect(url: XCTUnwrap(cfg.wsUrl), token: cfg.token, profile: cfg.audioProfile, cryptor: cryptor)
                print("SFU integration connected uid=\(uid)")
                XCTAssertFalse(transport.canPublish)
                transport.startTelemetry(gateway: gateway) { [weak transport] in (transport?.canPublish == true, false) }
            }
            let grant = try await gateway.fetchJoinSession(uid: "72001", isOnMic: true, request: request)
            tx.updateToken(grant.token)
            // Manual capture has no physical card. Requesting direct here
            // must preserve software protection and existing seat state.
            XCTAssertTrue(tx.setSoundCardMode("direct"))
            XCTAssertTrue(tx.setAudio3A(aec: false, ans: false, agc: false))
            tx.setMicrophonePublishEnabled(true)
            let meter = CatCaptureLevel()
            let buffer = try tone()
            var track: RemoteAudioTrack?
            var peak = 0
            for block in 0..<850 {
                if block == 440 {
                    XCTAssertTrue(tx.setSoundCardMode("processed"))
                    XCTAssertTrue(tx.setAudio3A(aec: true, ans: true, agc: true))
                }
                if track == nil {
                    track = rx.room?.remoteParticipants.values.flatMap { $0.audioTracks }.compactMap { $0.track as? RemoteAudioTrack }.first
                    track?.add(audioRenderer: meter)
                }
                if tx.isPublishing { AudioManager.shared.mixer.capture(appAudio: buffer) }
                try await Task.sleep(nanoseconds: 10_000_000)
                peak = max(peak, meter.consume() ?? 0)
            }
            XCTAssertTrue(rx.setRemoteUserVolume(uid: "72001", volume: 25))
            XCTAssertEqual(try XCTUnwrap(track).volume, 0.25, accuracy: 0.001)
            XCTAssertTrue(rx.setMuteRemoteAudioStream(uid: "72001", mute: true))
            rx.setRemoteMuted(true)
            rx.setRemoteMuted(false)
            XCTAssertEqual(track?.volume, 0)
            XCTAssertTrue(rx.setMuteRemoteAudioStream(uid: "72001", mute: false))
            XCTAssertEqual(try XCTUnwrap(track).volume, 0.25, accuracy: 0.001)
            XCTAssertTrue(rx.setRemoteUserVolume(uid: "72001", volume: 100))
            track?.remove(audioRenderer: meter)
            XCTAssertTrue(tx.isPublishing)
            XCTAssertNotNil(track)
            XCTAssertGreaterThan(peak, 0)
            print("SFU integration room=\(room) remote PCM peak=\(peak)")
            let inspector = url.appendingPathComponent("api/dashboard/inspector/room")
            var components = try XCTUnwrap(URLComponents(url: inspector, resolvingAgainstBaseURL: false))
            components.queryItems = [URLQueryItem(name: "room_id", value: room)]
            let (data, _) = try await URLSession.shared.data(from: XCTUnwrap(components.url))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let detail = try XCTUnwrap(json["data"] as? [String: Any])
            let users = try XCTUnwrap(detail["users"] as? [[String: Any]])
            XCTAssertEqual(users.count, 2)
            for user in users {
                let samples = try XCTUnwrap(user["samples"] as? [[String: Any]])
                let rateKey = (user["uid"] as? String) == "72001" ? "tx_bitrate_kbps" : "rx_bitrate_kbps"
                XCTAssertTrue(samples.contains { ($0[rateKey] as? Double ?? 0) > 0 })
                if rateKey == "tx_bitrate_kbps" {
                    for (mode, enabled) in [("direct", false), ("processed", true)] {
                        let windows = samples.filter {
                            $0["sound_card_mode"] as? String == mode &&
                            $0["sound_card_direct"] as? Bool == false &&
                            $0["agc_enabled"] as? Bool == enabled &&
                            $0["ns_enabled"] as? Bool == enabled
                        }
                        print("3A inspector \(mode) windows=\(windows.count), direct=\(String(describing: user["sound_card_direct"])), aec=\(String(describing: user["aec_enabled"]))")
                        XCTAssertFalse(windows.isEmpty, "No verified 3A window for \(mode)")
                    }
                }
            }
            let publication = try XCTUnwrap(rx.room?.remoteParticipants.values.flatMap { $0.audioTracks }
                .first(where: { $0.track === track }))
            tx.setMicrophonePublishEnabled(false)
            for _ in 0..<40 where tx.isPublishing { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertFalse(tx.isPublishing)
            for _ in 0..<40 where !publication.isMuted { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertTrue(publication.isMuted)
            var mutedSample: CatRemoteAudioSample?
            rx.onRemoteAudioSample = { sample in
                if sample.uid == "72001", mutedSample == nil { mutedSample = sample }
            }
            for _ in 0..<40 where mutedSample == nil { try await Task.sleep(nanoseconds: 100_000_000) }
            rx.onRemoteAudioSample = nil
            let silent = try XCTUnwrap(mutedSample)
            XCTAssertEqual(silent.decodedFrames, 0)
            XCTAssertNil(silent.audioLevel)
            XCTAssertNil(silent.rxChannels)
            XCTAssertFalse(silent.muted, "Listener did not block this user")
            tx.setMicrophonePublishEnabled(true)
            for _ in 0..<40 where !tx.isPublishing { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertTrue(tx.isPublishing)
            _ = try await gateway.fetchJoinSession(uid: "72001", isOnMic: false, request: request)
            for _ in 0..<50 where tx.canPublish || tx.isPublishing {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTAssertFalse(tx.canPublish)
            XCTAssertFalse(tx.isPublishing)

            // A new seat after a real revoke replaces the retired sender.
            for cycle in 0..<3 {
                let retired = tx.room
                _ = try await gateway.fetchJoinSession(uid: "72001", isOnMic: true, request: request)
                tx.setMicrophonePublishEnabled(true)
                for _ in 0..<80 where !tx.isPublishing { try await Task.sleep(nanoseconds: 100_000_000) }
                XCTAssertTrue(tx.isPublishing)
                XCTAssertFalse(tx.room === retired)
                if cycle > 0 { tx.setMicrophonePublishEnabled(false) }
                _ = try await gateway.fetchJoinSession(uid: "72001", isOnMic: false, request: request)
                for _ in 0..<50 where tx.canPublish || tx.isPublishing {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                XCTAssertFalse(tx.canPublish)
                XCTAssertFalse(tx.isPublishing)
            }

            // An out-of-date local seat must not grant itself permission during recovery.
            let oldRoom = tx.room
            var denied = false
            tx.onMicrophoneFailure = { _ in denied = true }
            tx.setMicrophonePublishEnabled(true)
            for _ in 0..<120 where !denied { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertTrue(denied)
            XCTAssertFalse(tx.room === oldRoom)
            XCTAssertEqual(tx.room?.connectionState, .connected)
            XCTAssertFalse(tx.canPublish)
            XCTAssertFalse(tx.isPublishing)
        } catch {
            await tx.disconnect()
            await rx.disconnect()
            throw error
        }
        await tx.disconnect()
        await rx.disconnect()
    }
    #endif
}
