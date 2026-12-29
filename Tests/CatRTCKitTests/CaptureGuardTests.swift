import Foundation
import XCTest
@testable import CatRTCKit

final class CaptureGuardTests: XCTestCase {
    private let card = CatCaptureRoute(external: true, isolated: true)
    private let speaker = CatCaptureRoute(external: false, isolated: false, speaker: true)

    private func signal(_ frequency: Double, _ amplitude: Double, block: Int = 0) -> [Float] {
        (0..<480).map { Float(amplitude * sin(2 * .pi * frequency * Double(block * 480 + $0) / 48000)) }
    }

    func testRepeatedControlsPreserveBufferedCaptureButRealMuteFlushesIt() {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        for i in 0..<32 {
            // With speaker output both modes use the same safe processing.
            let settings = CatCaptureSettings(mode: i.isMultiple(of: 2) ? .auto : .direct)
            session.configureCapture(settings.resolve(profile: .musicStereo, route: speaker))
            session.muteVoice(false)
            var frame = signal(440, 4000, block: i)
            session.processCapture(&frame, nil, frames: 480)
            if i > 1 { XCTAssertTrue(frame.contains { abs($0) > 1 }, "silent frame at \(i)") }
        }
        var sample = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        session.measure(&sample, publishing: true)
        XCTAssertEqual(sample.musicDetected, true)
        XCTAssertEqual(sample.soundCardMode, "direct")
        XCTAssertEqual(sample.soundCardDirect, false)

        session.muteVoice(true)
        var mute = signal(440, 4000)
        session.processCapture(&mute, nil, frames: 480)
        XCTAssertTrue(mute.allSatisfy { $0 == 0 })
        session.muteVoice(false)
        var empty = [Float](repeating: 0, count: 480)
        session.processCapture(&empty, nil, frames: 480)
        XCTAssertTrue(empty.allSatisfy { $0 == 0 })
    }

    func testAutoRequiresProfessionalProfileAndActiveSource() {
        let settings = CatCaptureSettings()
        XCTAssertFalse(settings.resolve(profile: .musicStereo, route: card).direct)
        XCTAssertTrue(settings.resolve(profile: .studioDirect, route: card).direct)
        XCTAssertFalse(settings.resolve(profile: .studioDirect, route: .init(external: false, isolated: true)).direct)
        XCTAssertFalse(settings.resolve(profile: .studioDirect, route: .init(external: true, isolated: false)).direct)
        XCTAssertTrue(settings.resolve(profile: .voiceChat, route: speaker).agc)
        XCTAssertFalse(settings.resolve(profile: .musicStereo, route: speaker).agc)
        XCTAssertFalse(settings.resolve(profile: .studioDirect, route: speaker).agc)
    }

    func testNoBypassOnUnknownOrOpenOutputEvenWhenExplicit() {
        let direct = CatCaptureSettings(mode: .direct, aec: false, ans: true, agc: true)
        for route in [speaker, .init(), .init(external: true, isolated: true, speaker: true)] {
            let p = direct.resolve(profile: .musicStereo, route: route)
            XCTAssertFalse(p.direct)
            XCTAssertTrue(p.aec && p.ans && p.agc)
            XCTAssertTrue(p.options.echoCancellation)
            XCTAssertEqual(p.options.echoCancellationMode, .software)
        }
        let p = direct.resolve(profile: .musicStereo, route: card)
        XCTAssertTrue(p.direct)
        XCTAssertFalse(p.aec || p.ans || p.agc)
        XCTAssertFalse(p.options.echoCancellation || p.options.noiseSuppression || p.options.autoGainControl)
        let raw = CatCaptureSettings(mode: .processed, aec: false, ans: false, agc: false)
        let software = raw.resolve(profile: .studioDirect, route: card)
        XCTAssertFalse(software.aec || software.ans || software.agc || software.direct)
        XCTAssertTrue(raw.resolve(profile: .studioDirect, route: speaker).aec)
    }

    func testDirectStereoBypassesEffectsAndDropoutKeepsMute() throws {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        session.setVoiceEffect(.deep)
        session.setReverb(.hall)
        let settings = CatCaptureSettings(mode: .direct, agc: true)
        session.configureCapture(settings.resolve(profile: .musicStereo, route: card))
        let l = signal(450, 4000), r = signal(950, 10000)
        for _ in 0..<30 {
            var left = l, right = r
            session.processCapture(&left, &right, frames: 480)
            XCTAssertEqual(left, l)
            XCTAssertEqual(right, r)
        }
        var sample = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        session.measure(&sample, publishing: true)
        XCTAssertTrue(sample.soundCardDirect == true && sample.externalInput == true)
        XCTAssertTrue(sample.nsEnabled == false && sample.agcEnabled == false && sample.neuralNsEnabled == false)
        XCTAssertEqual(sample.voiceEffect, "original")
        XCTAssertEqual(sample.reverb, "off")
        XCTAssertEqual(sample.txChannels, 2)
        let bytes = try JSONEncoder().encode(sample)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(obj["sound_card_mode"] as? String, "direct")
        XCTAssertEqual(obj["sound_card_direct"] as? Bool, true)
        XCTAssertEqual(obj["agc_enabled"] as? Bool, false)
        session.muteVoice(true)
        session.configureCapture(settings.resolve(profile: .musicStereo, route: speaker))
        var muted = l
        session.processCapture(&muted, nil, frames: 480)
        XCTAssertTrue(muted.allSatisfy { $0 == 0 })
        XCTAssertTrue(session.isMicMuted)
        var silent = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        session.measure(&silent, publishing: true)
        XCTAssertNil(silent.externalInput)
        XCTAssertNil(silent.soundCardDirect)
        XCTAssertNil(silent.agcEnabled)
        XCTAssertNil(silent.nsEnabled)
        session.muteVoice(false)
        var active = l
        session.processCapture(&active, nil, frames: 480)
        session.measure(&silent, publishing: true)
        XCTAssertEqual(silent.soundCardMode, "direct")
        XCTAssertEqual(silent.soundCardDirect, false)
        XCTAssertEqual(silent.externalInput, false)
        XCTAssertEqual(silent.agcEnabled, true)
        XCTAssertEqual(silent.nsEnabled, true)
        XCTAssertEqual(silent.neuralNsEnabled, true)
        XCTAssertEqual(silent.voiceEffect, "deep")
        var missing = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        session.measure(&missing, publishing: true)
        XCTAssertNil(missing.feedbackSuppressed)
        XCTAssertNil(missing.agcEnabled)
        XCTAssertNil(missing.soundCardDirect)
    }

    func testMusicAndFeedbackAreDifferentAndRouteSensitive() {
        let dsp = CatCaptureGuard()
        for i in 0..<20 {
            let voice = signal(440, 9000, block: i)
            var output = voice
            dsp.process(&output, nil, frames: 480, rate: 48000, speaker: true)
            XCTAssertEqual(output, voice)
        }
        XCTAssertTrue(dsp.musicDetected)
        XCTAssertFalse(dsp.feedbackSuppressed)
        dsp.reset()
        XCTAssertFalse(dsp.musicDetected)
        let howl = signal(2300, 14000)
        var last = howl
        for _ in 0..<35 {
            last = howl
            dsp.process(&last, nil, frames: 480, rate: 48000, speaker: true)
        }
        XCTAssertTrue(dsp.feedbackSuppressed)
        XCTAssertLessThan(last.map { abs($0) }.max()!, 500)
        var bypassed = howl
        dsp.process(&bypassed, nil, frames: 480, rate: 48000, speaker: false)
        XCTAssertEqual(bypassed, howl)
        XCTAssertFalse(dsp.feedbackSuppressed)
    }

    func testProcessedDisablesGainAndNoiseWithoutDisablingMute() {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        session.configureCapture(CatCaptureSettings(mode: .processed, aec: false, ans: false, agc: false)
            .resolve(profile: .voiceChat, route: card))
        let voice = signal(600, 1200)
        var x = voice
        session.processCapture(&x, nil, frames: x.count)
        XCTAssertEqual(x, voice)
        var sample = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        session.measure(&sample, publishing: true)
        XCTAssertEqual(sample.nsEnabled, false)
        XCTAssertEqual(sample.agcEnabled, false)
        XCTAssertEqual(sample.neuralNsEnabled, false)
        session.muteVoice(true)
        session.processCapture(&x, nil, frames: x.count)
        XCTAssertTrue(x.allSatisfy { $0 == 0 })
    }

    func testGainIsLinkedAndDoesNotBoostSilence() {
        var gain = CatVoiceGain()
        var silent = [Float](repeating: 0, count: 480)
        gain.process(&silent, nil, frames: 480, protectMusic: false)
        XCTAssertEqual(gain.gain, 1)
        var left = [Float](repeating: 550, count: 480)
        var right = left.map { -$0 / 2 }
        gain.process(&left, &right, frames: 480, protectMusic: false)
        XCTAssertGreaterThan(gain.gain, 1)
        XCTAssertEqual(left, right.map { -$0 * 2 })
        let before = gain.gain
        gain.process(&left, &right, frames: 480, protectMusic: true)
        XCTAssertLessThan(gain.gain, before)
    }

    func testProcessedMusicHintAndFeedbackTelemetryExpire() {
        let session = CatMusicSession()
        session.setVoiceCleanup(true)
        session.setTrackEnabled(true)
        session.configureCapture(CatCaptureSettings().resolve(profile: .musicStereo, route: speaker))
        var snapshot = CatGatewayTelemetryRequest(roomId: "room", uid: "uid")
        for i in 0..<20 {
            var x = signal(440, 1000, block: i)
            session.processCapture(&x, nil, frames: 480)
        }
        session.measure(&snapshot, publishing: true)
        XCTAssertEqual(snapshot.musicDetected, true)
        XCTAssertEqual(snapshot.feedbackSuppressed, false)
        XCTAssertEqual(snapshot.agcEnabled, false)
        for i in 0..<30 {
            var x = signal(2300, 12000, block: i)
            session.processCapture(&x, nil, frames: 480)
        }
        session.measure(&snapshot, publishing: true)
        XCTAssertEqual(snapshot.feedbackSuppressed, true)
        session.measure(&snapshot, publishing: true)
        XCTAssertNil(snapshot.musicDetected)
        XCTAssertNil(snapshot.feedbackSuppressed)
        XCTAssertNil(snapshot.soundCardDirect)
        XCTAssertNil(snapshot.neuralNsEnabled)
    }

    @MainActor func testPublicControlsDoNotPublishOrRequestMicrophone() {
        let transport = CatLiveKitTransport()
        let api: CatRTCEngineProtocol = CatRTCEngineManager(transport: transport)
        XCTAssertFalse(api.setSoundCardMode("usb"))
        XCTAssertTrue(api.setSoundCardMode("auto"))
        XCTAssertTrue(api.setSoundCardMode("direct"))
        XCTAssertTrue(api.setSoundCardMode("processed"))
        XCTAssertTrue(api.setAudio3A(aec: true, ans: false, agc: false))
        XCTAssertFalse(transport.canPublish || transport.isPublishing)
        XCTAssertFalse(api.playEffect(key: "new", filePath: "/missing.wav", loops: 1, volume: 100))
    }
}
