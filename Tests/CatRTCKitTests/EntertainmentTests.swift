import AVFoundation
import XCTest
@testable import CatRTCKit

final class EntertainmentTests: XCTestCase {
    private func run(_ dsp: CatStudioDSP, _ input: [Float], stereo: Bool) -> ([Float], [Float]) {
        var l = input, r = input
        l.withUnsafeMutableBufferPointer { left in
            r.withUnsafeMutableBufferPointer { right in
                dsp.process(left.baseAddress!, stereo ? right.baseAddress : nil, frames: input.count, rate: 48000)
            }
        }
        return (l, r)
    }

    func testStereoAndMonoMixingAreIndependentOfMicAndMonitor() {
        let dsp = CatStudioDSP()
        dsp.micMuted = true
        dsp.publishVolume = 50
        dsp.ear = true
        for _ in 0..<4 { dsp.backing.write(SIMD2(0.75, -0.25)) }
        let result = run(dsp, [25000, -25000], stereo: true)
        XCTAssertEqual(result.0, [12288, 12288])
        XCTAssertEqual(result.1, [-4096, -4096])
        XCTAssertEqual(dsp.channels, 2)
        XCTAssertNil(dsp.peak)
        XCTAssertTrue(dsp.sentMusic)
        XCTAssertEqual(dsp.monitor.count, 0)
        XCTAssertEqual(run(dsp, [30000, -30000], stereo: false).0, [4096, 4096])
        XCTAssertEqual(dsp.channels, 1)
        dsp.sentMusic = false
        dsp.publishVolume = 0
        XCTAssertEqual(run(dsp, [30000], stereo: false).0, [0])
        XCTAssertFalse(dsp.sentMusic)
        dsp.micMuted = false
        XCTAssertEqual(run(dsp, [30000], stereo: false).0, [30000])
        XCTAssertEqual(dsp.monitor.read()?.x, 15000 / 32768)
        XCTAssertEqual(run(dsp, [0], stereo: false).0, [0])
    }

    func testPresetPitchAndNoResidualAfterMute() {
        let wave = (0..<24000).map { Float(sin(Double($0) * 2 * Double.pi * 500 / 48000) * 10000) }
        let dsp = CatStudioDSP()
        XCTAssertEqual(run(dsp, wave, stereo: false).0, wave)
        for (value, frequency) in [(CatVoiceEffect.bright, 625.0), (.deep, 400.0)] {
            dsp.effect = value
            let y = run(dsp, wave, stereo: false).0
            let crossings = (4800..<y.count).filter { y[$0 - 1] <= 0 && y[$0] > 0 }.count
            XCTAssertEqual(Double(crossings) / 0.4, frequency, accuracy: 4)
        }
        dsp.effect = .original
        for type in [CatReverb.room, .hall] {
            dsp.reverb = type
            let silence = [Float](repeating: 0, count: 9600)
            _ = run(dsp, [20000], stereo: false)
            XCTAssertGreaterThan(run(dsp, silence, stereo: false).0.max()!, 1000)
            dsp.micMuted = true
            XCTAssertEqual(run(dsp, wave, stereo: true).0.max(), 0)
            dsp.micMuted = false
            XCTAssertEqual(run(dsp, silence, stereo: true).0, silence)
        }
    }

    func testStreamingReaderConvertsAndSeeks() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100)!
        pcm.frameLength = pcm.frameCapacity
        for i in 0..<44100 {
            pcm.floatChannelData![0][i] = i < 22050 ? 0.1 : 0.4
            pcm.floatChannelData![1][i] = -0.2
        }
        try AVAudioFile(forWriting: url, settings: fmt.settings).write(from: pcm)
        let reader = try CatMusicReader(path: url.path, loops: 1)
        XCTAssertEqual(reader.length, 48000)
        XCTAssertGreaterThan(try reader.next(), 100)
        XCTAssertEqual(reader.output.floatChannelData![0][100], 0.1, accuracy: 0.01)
        reader.seek(36000)
        XCTAssertGreaterThan(try reader.next(), 100)
        XCTAssertEqual(reader.output.floatChannelData![0][100], 0.4, accuracy: 0.01)
        XCTAssertEqual(reader.output.floatChannelData![1][100], -0.2, accuracy: 0.01)
        var frames = 0
        for _ in 0..<10 {
            let n = try reader.next()
            if n == 0 { break }
            frames += n
        }
        XCTAssertEqual(Double(frames), 12000 - 2048, accuracy: 64)
    }

    func testTelemetryWhenNoCaptureOrHeadphones() throws {
        let transport = CatLiveKitTransport()
        XCTAssertNotEqual(transport.setMuteLocalMicIgnoreMusic(true), 0)
        let session = transport.music
        XCTAssertFalse(session.enableInEarMonitoring(true))
        session.setVoiceEffect(.bright)
        session.setReverb(.room)
        session.setPlayoutVolume(0)
        session.setPublishVolume(150)
        var request = CatGatewayTelemetryRequest(roomId: "1", uid: "2")
        session.measure(&request, publishing: false)
        let data = try JSONEncoder().encode(request)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(obj["tx_channels"])
        XCTAssertEqual(obj["bgm_state"] as? String, "stopped")
        XCTAssertEqual(obj["bgm_local_volume"] as? Int, 0)
        XCTAssertEqual(obj["bgm_publish_volume"] as? Int, 100)
        XCTAssertEqual(obj["voice_effect"] as? String, "bright")
        XCTAssertEqual(obj["ear_monitoring"] as? Bool, false)
        XCTAssertEqual(obj["reverb"] as? String, "room")
        XCTAssertEqual(obj["bgm_publishing"] as? Bool, false)
        XCTAssertNil(obj["capture_level"])
        session.reset()
        session.measure(&request, publishing: false)
        XCTAssertEqual(request.voiceEffect, "original")
    }
}
