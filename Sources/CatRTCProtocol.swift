// CatRTCProtocol.swift
// CatRTCKit (iOS) — 权威接口契约定义见 kb/03-protocol-and-sdk-contract.md
// 与宿主工程 keke-iOS 中的 RtcPublicProtocol 保持 1:1 行为兼容，支持双引擎零侵入路由。

import Foundation

public enum CatRTCProvider: String, Codable, Sendable {
    case catrtc = "catrtc"
    case agora = "agora"
}

public enum CatAudioProfile: String, Codable, Sendable {
    case voiceChat = "voice_chat"       // 48kHz 1ch, 48kbps VOIP, DTX=on
    case musicStereo = "music_stereo"   // 48kHz 2ch, 128kbps AUDIO, 人声/伴奏双轨分离混音
    case studioDirect = "studio_direct" // 48kHz 2ch, 192kbps AUDIO CBR, 声卡优先，须核实输入输出后才旁路
}

public enum CatRoleType: Int, Sendable {
    case broadcaster = 1 // 麦上主播 (听 & 说)
    case audience = 2    // 麦下听众 (仅收听)
}

/// 与 keke-iOS RtcBackgroundPlayingState 枚举值 1:1 对齐
public enum CatBackgroundPlayingState: Int, Sendable {
    case started = 100
    case stopped = 101
    case paused = 102
    case resumed = 103
    case ended = 104
    case buffering = 105
    case bufferingEnd = 106
    case failed = 107
}

/// 全局统一错误码表（唯一定义见 kb/03-protocol-and-sdk-contract.md 第三节）
public enum CatErrorCode {
    public static let ok = 0
    public static let engineUninitialized = -1
    public static let publishUnauthorized = -5
    public static let micPermissionDenied = 1001
    public static let audioDeviceBusy = 1002
    public static let wsSignalTimeout = 2001
    public static let iceMediaFailed = 2002
    public static let tokenExpired = 2003
    public static let routeSuperseded = 2004
}

public struct CatDevice3APolicy: Codable, Equatable, Sendable {
    public let aecMode: String
    public let aiNsLevel: Int
    public let captureLatencyOffsetMs: Int

    public init(aecMode: String = "auto", aiNsLevel: Int = 1, captureLatencyOffsetMs: Int = 0) {
        self.aecMode = aecMode
        self.aiNsLevel = aiNsLevel
        self.captureLatencyOffsetMs = captureLatencyOffsetMs
    }

    enum CodingKeys: String, CodingKey {
        case aecMode = "aec_mode"
        case aiNsLevel = "ai_ns_level"
        case captureLatencyOffsetMs = "capture_latency_offset_ms"
    }
}

public struct CatRTCSessionConfig: Codable, Equatable, Sendable {
    public let provider: CatRTCProvider
    public let roomId: String
    public let uid: String
    public let token: String
    public let wsUrl: String?
    public let backupWsUrl: String?
    public let agoraAppId: String?
    public let audioProfile: CatAudioProfile
    public let encryptionKey: String?
    public let encryptionSalt: String?
    public let device3APolicy: CatDevice3APolicy
    public let region: String?
    public let nodeID: String?
    public let appID: String?
    public let mediaRoomID: String?
    var signalRoom: String { mediaRoomID ?? roomId }
    public let routeVersion: Int64?
    public let stereoSupported: Bool?

    public init(
        provider: CatRTCProvider,
        roomId: String,
        uid: String,
        token: String,
        wsUrl: String? = nil,
        backupWsUrl: String? = nil,
        agoraAppId: String? = nil,
        audioProfile: CatAudioProfile = .musicStereo,
        encryptionKey: String? = nil,
        encryptionSalt: String? = nil,
        device3APolicy: CatDevice3APolicy = CatDevice3APolicy(),
        routeVersion: Int64? = nil,
        stereoSupported: Bool? = nil,
        region: String? = nil,
        nodeID: String? = nil,
        appID: String? = nil,
        mediaRoomID: String? = nil
    ) {
        self.provider = provider
        self.roomId = roomId
        self.uid = uid
        self.token = token
        self.wsUrl = wsUrl
        self.backupWsUrl = backupWsUrl
        self.agoraAppId = agoraAppId
        self.audioProfile = audioProfile
        self.encryptionKey = encryptionKey
        self.encryptionSalt = encryptionSalt
        self.device3APolicy = device3APolicy
        self.region = region
        self.nodeID = nodeID
        self.appID = appID
        self.mediaRoomID = mediaRoomID
        self.routeVersion = routeVersion
        self.stereoSupported = stereoSupported
    }
}

public protocol CatRTCEventDelegate: AnyObject {
    func catRtcDidJoinRoom(channelId: String, uid: String, elapsedMs: Int)
    func catRtcDidRemoteUserJoined(uid: String)
    func catRtcDidRemoteUserLeft(uid: String, reason: Int)
    func catRtcDidRemoteAudioMuted(uid: UInt, muted: Bool)
    func catRtcDidReportActiveSpeakers(speakingUids: [String], allUids: [String])
    func catRtcTokenPrivilegeWillExpire()
    func catRtcDidOccurFatalError(code: Int, message: String)
}

public protocol CatRTCEngineProtocol: AnyObject {
    var delegate: CatRTCEventDelegate? { get set }

    func joinAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void)
    func joinRoomAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void)
    func refreshAuthInfo(token: String)
    func leaveChannel(completion: (() -> Void)?)

    func setRoleType(_ role: CatRoleType, completion: @escaping (Bool) -> Void)
    @discardableResult func setAudioProfile(_ profile: CatAudioProfile) -> Bool
    @discardableResult func setSoundCardMode(_ mode: String) -> Bool
    @discardableResult func setAudio3A(aec: Bool, ans: Bool, agc: Bool) -> Bool

    func setMuteLocalAudioStream(_ mute: Bool)
    @discardableResult func setMuteLocalMicIgnoreMusic(_ mute: Bool) -> Int32
    func setMuteAllRemoteAudioStreams(_ mute: Bool)
    @discardableResult func setMuteRemoteAudioStream(uid: String, mute: Bool) -> Bool
    @discardableResult func setRemoteUserVolume(uid: String, volume: Int) -> Bool
    func changeSpeaker(isSpeaker: Bool)

    // MARK: - 双轨分离伴奏混音 (BGM 绕过 3A 直混)
    func startMonitoring(_ callBack: ((CatBackgroundPlayingState, String?, Any?) -> Void)?)
    func playBackgroundMusic(_ urlString: String, playMode: Int, callBack: ((Int32, Any?) -> Void)?)
    func stopAudioMixing(_ callBack: ((Int32, Any?) -> Void)?)
    func pauseAudioMixing(_ callBack: ((Int32, Any?) -> Void)?)
    func resumeAudioMixing(_ callBack: ((Int32, Any?) -> Void)?)
    func adjustAudioMixingVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?)
    func adjustAudioMixingPlayoutVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?)
    func adjustAudioMixingPublishVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?)
    func getAudioMixingCurrentPosition(_ callBack: ((Int32, Int) -> Void)?)
    func setAudioMixingPosition(_ posMs: Int, callBack: ((Int32, Any?) -> Void)?)

    // MARK: - 本地音效 (SudGIP 小游戏独立音轨, publish=false)
    @discardableResult func playEffect(key: String, filePath: String, loops: Int, volume: Int) -> Bool
    func setEffectVolume(key: String, volume: Int)
    func stopEffect(key: String)
}

public extension CatRTCEngineProtocol {
    @discardableResult func setSoundCardMode(_ mode: String) -> Bool { false }
    @discardableResult func setAudio3A(aec: Bool, ans: Bool, agc: Bool) -> Bool { false }
    @discardableResult func setMuteRemoteAudioStream(uid: String, mute: Bool) -> Bool { false }
    @discardableResult func setRemoteUserVolume(uid: String, volume: Int) -> Bool { false }
}
