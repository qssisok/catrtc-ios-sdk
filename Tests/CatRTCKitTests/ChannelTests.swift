import AVFoundation
import XCTest
@testable import CatRTCKit

final class ChannelTests: XCTestCase {
    func testAgreementAndOldGateway() {
        for profile in [CatAudioProfile.musicStereo, .studioDirect, .voiceChat] {
            for prefer in [false, true] {
                for server: Bool? in [nil, false, true] {
                    for capture in [false, true] {
                        let p = CatChannelPolicy(profile: profile, musicEnabled: prefer,
                                                 server: server, capture: capture)
                        let request = prefer && profile != .voiceChat
                        XCTAssertEqual(p.requested, request ? 2 : 1)
                        XCTAssertEqual(p.stereo, request && server == true && capture)
                        if !request {
                            XCTAssertNil(p.fallback(observed: 1))
                        } else if server != true {
                            XCTAssertEqual(p.fallback(observed: 1), "server")
                        } else if !capture {
                            XCTAssertEqual(p.fallback(observed: 1), "capture")
                        } else {
                            XCTAssertNil(p.fallback(observed: nil))
                            XCTAssertNil(p.fallback(observed: 2))
                            XCTAssertEqual(p.fallback(observed: 1), "negotiation")
                        }
                    }
                }
            }
        }
    }

    func testActualRightOnlyAndMissingData() throws {
        let meter = CatCaptureLevel()
        for interleaved in [true, false] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                                                       channels: 2, interleaved: interleaved))
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
            pcm.frameLength = 480
            let planes = try XCTUnwrap(pcm.int16ChannelData)
            for frame in 0..<480 {
                planes[0][frame * pcm.stride] = 0
                planes[1][frame * pcm.stride] = 16384
            }
            meter.render(pcmBuffer: pcm)
            let sample = meter.drain()
            XCTAssertEqual(sample.frames, 480)
            XCTAssertEqual(sample.channels, 2)
            XCTAssertGreaterThan(sample.level ?? 0, 75)
            XCTAssertNil(meter.drain().channels)
        }
    }

    func testTelemetryOmitsUnknownChannels() throws {
        var sample = CatGatewayTelemetryRequest(roomId: "a", uid: "b")
        var remote = CatRemoteAudioSample(uid: "d", decodedFrames: 480, audioLevel: 40, muted: false, volume: 100)
        remote.rxChannels = 2
        sample.remoteAudio = [remote]
        sample.requestedChannels = 2
        sample.channelFallback = "server"
        sample.txChannels = 1
        let data = try JSONEncoder().encode(sample)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["requested_channels"] as? Int, 2)
        XCTAssertEqual(object["channel_fallback"] as? String, "server")
        XCTAssertEqual(object["tx_channels"] as? Int, 1)
        XCTAssertNil(object["playout_channels"])
        XCTAssertEqual((object["remote_audio"] as? [[String:Any]])?.first?["rx_channels"] as? Int, 2)
    }
}
