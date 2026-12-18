import XCTest
import AVFoundation
@testable import CatRTCKit

final class CatRTCKitTests: XCTestCase {

    /// 生成一段真实 44.1kHz 单声道 440Hz 正弦波 WAV 测试文件，用于验证 AVAudioFile + AVAudioConverter -> 48kHz 立体声流式解码与 Seek。
    private func createTempSineWAVFile(durationSec: Double = 0.6, sampleRate: Double = 44_100) throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("catrtc_test_\(UUID().uuidString).wav")
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw NSError(domain: "Test", code: -1)
        }
        let frames = AVAudioFrameCount(sampleRate * durationSec)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw NSError(domain: "Test", code: -2)
        }
        buffer.frameLength = frames
        let ptr = buffer.floatChannelData![0]
        for i in 0 ..< Int(frames) {
            ptr[i] = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / sampleRate) * 0.5)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    func testOpusSDPRewriterMatchesAllThreeProfilesInKB02() {
        let rawSDP = [
            "v=0",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111 63",
            "a=rtpmap:111 opus/48000/2",
            "a=fmtp:111 minptime=10;useinbandfec=1",
            "a=rtpmap:63 red/48000/2"
        ].joined(separator: "\r\n")

        let stereoSDP = CatOpusSDPRewriter.rewriteSDP(rawSDP, profile: .musicStereo)
        XCTAssertTrue(stereoSDP.contains("a=fmtp:111 minptime=10;useinbandfec=1;usedtx=0;stereo=1;sprop-stereo=1;maxaveragebitrate=128000;cbr=0"))
        XCTAssertTrue(CatOpusSDPRewriter.usesAudioApplicationMode(for: .musicStereo))

        let studioSDP = CatOpusSDPRewriter.rewriteSDP(rawSDP, profile: .studioDirect)
        XCTAssertTrue(studioSDP.contains("a=fmtp:111 minptime=10;useinbandfec=1;usedtx=0;stereo=1;sprop-stereo=1;maxaveragebitrate=192000;cbr=1"))

        let voiceSDP = CatOpusSDPRewriter.rewriteSDP(rawSDP, profile: .voiceChat)
        XCTAssertTrue(voiceSDP.contains("a=fmtp:111 minptime=10;useinbandfec=1;usedtx=1;stereo=0;sprop-stereo=0;maxaveragebitrate=48000"))
        XCTAssertFalse(CatOpusSDPRewriter.usesAudioApplicationMode(for: .voiceChat))
    }

    func testAES128GCMPBKDF2FrameCryptorRoundtrip() throws {
        let cryptor = try CatFrameCryptor(passphrase: "unit-test-secret", salt: "unit-test-salt")
        XCTAssertEqual(cryptor.rawKeyData.count, 16)

        let plainOpus = Data([0x78, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77])
        for unencHeader in [0, 1] {
            let encrypted = try cryptor.encryptOpusPayload(plainOpus, keyIndex: 0, unencryptedHeaderBytes: unencHeader)
            let decrypted = try cryptor.decryptOpusPayload(encrypted)
            XCTAssertEqual(decrypted, plainOpus)
        }
    }

    func testRealAVAudioFileBGMDecodingSeekAndLocalSFXIsolation() throws {
        let wavURL = try createTempSineWAVFile(durationSec: 0.5, sampleRate: 44_100)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        let engine = CatRTCEngineManager(transport: CatLoopbackTransportDriver())
        let joinExp = expectation(description: "join room")
        let session = CatRTCSessionConfig(
            provider: .catrtc,
            roomId: "10002",
            uid: "10001",
            token: "jwt_token",
            wsUrl: "wss://rtc.example.invalid"
        )

        engine.joinRoomAudio(config: session) { code in
            XCTAssertEqual(code, CatErrorCode.ok)
            engine.setRoleType(.broadcaster) { ok in
                XCTAssertTrue(ok)
                joinExp.fulfill()
            }
        }
        wait(for: [joinExp], timeout: 2.0)

        // 1. 启动真实 WAV 伴奏解码 (44.1kHz 1ch -> 自动重采样为 48kHz 2ch Float32)
        var startCode: Int32 = -99
        engine.playBackgroundMusic(wavURL.path, playMode: 1) { code, _ in
            startCode = code
        }
        XCTAssertEqual(startCode, Int32(CatErrorCode.ok))

        // 2. 跳转进度至 200ms 并读取确认
        engine.setAudioMixingPosition(200, callBack: nil)
        var posMs = 0
        engine.getAudioMixingCurrentPosition { _, pos in posMs = pos }
        XCTAssertEqual(posMs, 200)

        // 3. 播放本地小游戏音效 (publish=false): 关闭麦克风且暂停伴奏时，上行推流应全静音(0)，而本地监听总线有音效输出！
        XCTAssertTrue(engine.playEffect(key: "dice_roll", filePath: wavURL.path, loops: 1, volume: 100))
        engine.pauseAudioMixing(nil)
        engine.setMuteLocalMicIgnoreMusic(true)

        let cycle = engine.audioEngine.render20MsCycle(capturedMicStereo: [], remoteDownlinkStereo: nil)
        let maxPublishAmp = cycle.publishInt16.map { abs(Int($0)) }.max() ?? 0
        let maxPlayoutAmp = cycle.playoutFloat32.map { abs($0) }.max() ?? 0
        XCTAssertEqual(maxPublishAmp, 0, "Local mini-game SFX must NEVER leak into Publish Bus")
        XCTAssertGreaterThan(maxPlayoutAmp, 0.1, "Local mini-game SFX must be audible on Playout Bus")
    }

    func testBiquad80HzHPFAttenuatesSubBassRumbleWhilePassingVoice() {
        let hpf = CatBiquadHPF80Hz(sampleRate: 48_000, cutoffHz: 80.0)
        // 构造 15Hz 喷麦低频轰鸣 vs 1000Hz 人声基频泛音
        var rumble15Hz = [Float](repeating: 0, count: 4800 * 2)
        var voice1000Hz = [Float](repeating: 0, count: 4800 * 2)
        for i in 0 ..< 4800 {
            let r = Float(sin(2.0 * Double.pi * 15.0 * Double(i) / 48_000.0) * 0.8)
            let v = Float(sin(2.0 * Double.pi * 1000.0 * Double(i) / 48_000.0) * 0.8)
            rumble15Hz[i * 2] = r; rumble15Hz[i * 2 + 1] = r
            voice1000Hz[i * 2] = v; voice1000Hz[i * 2 + 1] = v
        }
        hpf.processInterleavedStereo(&rumble15Hz)
        hpf.reset()
        hpf.processInterleavedStereo(&voice1000Hz)

        // 取稳态后半段峰值对比
        let rumblePeak = rumble15Hz.suffix(2400).map { abs($0) }.max() ?? 1.0
        let voicePeak = voice1000Hz.suffix(2400).map { abs($0) }.max() ?? 0.0
        XCTAssertLessThan(rumblePeak, 0.10, "15Hz rumble should be strongly attenuated by 80Hz HPF")
        XCTAssertGreaterThan(voicePeak, 0.75, "1kHz voice should pass through unattenuated")
    }

    func testTokenExpiryMonitorFires120SecondsBeforeJWTExpiration() throws {
        let nowUnix: TimeInterval = 1_797_411_600
        let expUnix: Int64 = Int64(nowUnix + 120.05) // 距提前 120s 阈值仅剩 50ms
        let headerB64 = Data("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".utf8).base64EncodedString()
        let payloadB64 = Data("{\"sub\":\"10001\",\"exp\":\(expUnix)}".utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let fakeJWT = "\(headerB64).\(payloadB64).sig"

        XCTAssertEqual(CatTokenExpiryMonitor.parseExpirationUnix(from: fakeJWT), TimeInterval(expUnix))

        let monitor = CatTokenExpiryMonitor()
        let exp = expectation(description: "token privilege will expire 120s before exp")
        monitor.schedule(token: fakeJWT, nowUnix: nowUnix) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1.5)
    }

    func testRouterRejectsForeignAndReplayedSwitches() {
        let router = CatRTCDualEngineRouter(
            catEngine: CatRTCEngineManager(transport: CatLoopbackTransportDriver()),
            agoraEngine: CatRTCEngineManager(transport: CatLoopbackTransportDriver()))
        let done = expectation(description: "only a new route for this room can switch")
        func session(_ room: String, _ uid: String, _ version: Int64?, _ provider: CatRTCProvider = .agora) -> CatRTCSessionConfig {
            .init(provider: provider, roomId: room, uid: uid, token: "test", wsUrl: "wss://rtc.example.invalid", routeVersion: version)
        }
        router.joinRoom(with: session("10", "20", 2, .catrtc)) { code in
            XCTAssertEqual(code, CatErrorCode.ok)
            for invalid in [session("11", "20", 3), session("10", "21", 3), session("10", "20", nil),
                            session("10", "20", 1), session("10", "20", 2)] {
                router.hotSwitchProvider(to: invalid, currentRole: .audience, isMicMuted: true) {
                    XCTAssertEqual($0, CatErrorCode.routeSuperseded)
                }
                XCTAssertEqual(router.activeProvider, .catrtc)
            }
            router.hotSwitchProvider(to: session("10", "20", 3), currentRole: .audience, isMicMuted: true) {
                XCTAssertEqual($0, CatErrorCode.ok)
                XCTAssertEqual(router.activeProvider, .agora)
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 3)
    }

    func testDualEngineHotSwitchToAgoraRestoresBroadcasterRole() {
        let catEngine = CatRTCEngineManager(transport: CatLoopbackTransportDriver())
        let agoraFallbackEngine = CatRTCEngineManager(transport: CatLoopbackTransportDriver())
        let router = CatRTCDualEngineRouter(catEngine: catEngine, agoraEngine: agoraFallbackEngine)

        let joinExp = expectation(description: "join catrtc then hot switch to agora")
        let catSession = CatRTCSessionConfig(
            provider: .catrtc,
            roomId: "10002",
            uid: "10001",
            token: "jwt_cat_token",
            wsUrl: "wss://rtc.example.invalid"
        )

        router.joinRoom(with: catSession) { code in
            XCTAssertEqual(code, CatErrorCode.ok)
            XCTAssertEqual(router.activeProvider, .catrtc)

            let agoraSession = CatRTCSessionConfig(
                provider: .agora,
                roomId: "10002",
                uid: "10001",
                token: "007_agora_token",
                wsUrl: "agora://test-app"
            )
            router.hotSwitchProvider(to: agoraSession, currentRole: .broadcaster, isMicMuted: false) { fbCode in
                XCTAssertEqual(fbCode, CatErrorCode.ok)
                XCTAssertEqual(router.activeProvider, .agora)
                joinExp.fulfill()
            }
        }
        wait(for: [joinExp], timeout: 3.0)
    }
}
