// CatGatewayClient.swift
// 对接 catrtc-gateway 的 POST /v2/rtc/token 与 POST /v2/rtc/fallback HTTP 契约 (权威定义见 kb/03)。

import Foundation

public struct CatGatewayTokenRequest: Codable, Sendable {
    public let roomId: String
    public let scene: String
    public let platform: String
    public let sdkVersion: String
    public let deviceModel: String
    public let osVersion: String
    public let preferSoundCard: Bool

    public init(
        roomId: String,
        scene: String = "party_voice",
        platform: String = "ios",
        sdkVersion: String = "1.0.2",
        deviceModel: String = "iPhone",
        osVersion: String = "18.0",
        preferSoundCard: Bool = false
    ) {
        self.roomId = roomId
        self.scene = scene
        self.platform = platform
        self.sdkVersion = sdkVersion
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.preferSoundCard = preferSoundCard
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case scene
        case platform
        case sdkVersion = "sdk_version"
        case deviceModel = "device_model"
        case osVersion = "os_version"
        case preferSoundCard = "prefer_sound_card"
    }
}

public struct CatGatewayFallbackRequest: Codable, Sendable {
    public let roomId: String
    public let errorCode: Int
    public let detail: String
    public let rttMs: Int

    public init(roomId: String, errorCode: Int, detail: String, rttMs: Int = -1) {
        self.roomId = roomId
        self.errorCode = errorCode
        self.detail = detail
        self.rttMs = rttMs
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case errorCode = "error_code"
        case detail
        case rttMs = "rtt_ms"
    }
}

public struct CatGatewayTelemetryRequest: Codable, Sendable {
    public let roomId: String
    public let uid: String
    public let event: String
    public let role: String
    public let muted: Bool
    public let audioLevel: Int?
    public let bgmPlaying: Bool
    public let rttMs: Int?
    public let jitterMs: Int?
    public let txLossPct: Double?
    public let rxLossPct: Double?
    public let txBitrateKbps: Double?
    public let rxBitrateKbps: Double?
    public let audioSessionMode: String?
    public let audioInput: String?
    public let sampleRateHz: Int?
    public let audioRoute: String
    public let aecEnabled: Bool?
    public let audioProfile: String
    public let platform: String
    public let deviceModel: String
    public let osVersion: String
    public let networkType: String

    public init(
        roomId: String,
        uid: String,
        event: String = "stats",
        role: String = "audience",
        muted: Bool = true,
        audioLevel: Int? = nil,
        bgmPlaying: Bool = false,
        rttMs: Int? = nil,
        jitterMs: Int? = nil,
        txLossPct: Double? = nil,
        rxLossPct: Double? = nil,
        txBitrateKbps: Double? = nil,
        rxBitrateKbps: Double? = nil,
        audioSessionMode: String? = nil,
        audioInput: String? = nil,
        sampleRateHz: Int? = nil,
        audioRoute: String = "",
        aecEnabled: Bool? = nil,
        audioProfile: String = "",
        platform: String = "ios",
        deviceModel: String = "",
        osVersion: String = "",
        networkType: String = ""
    ) {
        self.roomId = roomId
        self.uid = uid
        self.event = event
        self.role = role
        self.muted = muted
        self.audioLevel = audioLevel
        self.bgmPlaying = bgmPlaying
        self.rttMs = rttMs
        self.jitterMs = jitterMs
        self.txLossPct = txLossPct
        self.rxLossPct = rxLossPct
        self.txBitrateKbps = txBitrateKbps
        self.rxBitrateKbps = rxBitrateKbps
        self.audioSessionMode = audioSessionMode
        self.audioInput = audioInput
        self.sampleRateHz = sampleRateHz
        self.audioRoute = audioRoute
        self.aecEnabled = aecEnabled
        self.audioProfile = audioProfile
        self.platform = platform
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.networkType = networkType
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case uid, event, role, muted
        case audioLevel = "audio_level"
        case bgmPlaying = "bgm_playing"
        case rttMs = "rtt_ms"
        case jitterMs = "jitter_ms"
        case txLossPct = "tx_loss_pct"
        case rxLossPct = "rx_loss_pct"
        case txBitrateKbps = "tx_bitrate_kbps"
        case rxBitrateKbps = "rx_bitrate_kbps"
        case audioSessionMode = "audio_session_mode"
        case audioInput = "audio_input"
        case sampleRateHz = "sample_rate_hz"
        case audioRoute = "audio_route"
        case aecEnabled = "aec_enabled"
        case audioProfile = "audio_profile"
        case platform
        case deviceModel = "device_model"
        case osVersion = "os_version"
        case networkType = "network_type"
    }
}

private struct GatewayEnvelope<T: Decodable>: Decodable {
    let code: Int
    let message: String
    let data: T?
}

private struct GatewayTokenDataDTO: Decodable {
    struct CatConfigDTO: Decodable {
        let ws_url: String
        let backup_ws_url: String?
        let audio_profile: CatAudioProfile
        let ice_transport_policy: String?
    }
    struct AgoraConfigDTO: Decodable {
        let app_id: String
    }
    struct EncryptionDTO: Decodable {
        let enabled: Bool
        let mode: String
        let key: String?
        let salt: String?
    }

    let provider: CatRTCProvider
    let room_id: String
    let uid: String
    let token: String
    let expire_at: Int64
    let catrtc_config: CatConfigDTO?
    let agora_config: AgoraConfigDTO?
    let encryption: EncryptionDTO
    let device_3a_policy: CatDevice3APolicy

    func toSessionConfig() -> CatRTCSessionConfig {
        CatRTCSessionConfig(
            provider: provider,
            roomId: room_id,
            uid: uid,
            token: token,
            wsUrl: catrtc_config?.ws_url,
            backupWsUrl: catrtc_config?.backup_ws_url,
            agoraAppId: agora_config?.app_id,
            audioProfile: catrtc_config?.audio_profile ?? .musicStereo,
            encryptionKey: encryption.enabled ? encryption.key : nil,
            encryptionSalt: encryption.enabled ? encryption.salt : nil,
            device3APolicy: device_3a_policy
        )
    }
}

private struct GatewayFallbackDataDTO: Decodable {
    let fallback_triggered: Bool
    let provider: CatRTCProvider
    let reason: String
    let session: GatewayTokenDataDTO?
}

public struct CatFallbackDecision: Sendable {
    public let triggered: Bool
    public let provider: CatRTCProvider
    public let reason: String
    public let newSession: CatRTCSessionConfig?
}

public final class CatGatewayClient {
    private let baseURL: URL
    private let urlSession: URLSession

    public init(baseURL: URL, urlSession: URLSession = .shared) {
        self.baseURL = baseURL
        self.urlSession = urlSession
    }

    public func fetchJoinSession(
        uid: String,
        isHost: Bool = false,
        isOnMic: Bool? = nil,
        request: CatGatewayTokenRequest
    ) async throws -> CatRTCSessionConfig {
        var req = URLRequest(url: baseURL.appendingPathComponent("v2/rtc/token"))
        req.timeoutInterval = 3.5
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(uid, forHTTPHeaderField: "X-Keke-UID")
        if isHost {
            req.setValue("true", forHTTPHeaderField: "X-Keke-Is-Host")
        }
        if let isOnMic {
            req.setValue(isOnMic ? "true" : "false", forHTTPHeaderField: "X-Keke-On-Mic")
        }
        req.httpBody = try JSONEncoder().encode(request)

        let (data, _) = try await urlSession.data(for: req)
        let env = try JSONDecoder().decode(GatewayEnvelope<GatewayTokenDataDTO>.self, from: data)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: [NSLocalizedDescriptionKey: env.message])
        }
        return dto.toSessionConfig()
    }

    public func reportConnectionFallback(
        uid: String,
        isHost: Bool = false,
        request: CatGatewayFallbackRequest
    ) async throws -> CatFallbackDecision {
        var req = URLRequest(url: baseURL.appendingPathComponent("v2/rtc/fallback"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(uid, forHTTPHeaderField: "X-Keke-UID")
        if isHost {
            req.setValue("true", forHTTPHeaderField: "X-Keke-Is-Host")
        }
        req.httpBody = try JSONEncoder().encode(request)

        let (data, _) = try await urlSession.data(for: req)
        let env = try JSONDecoder().decode(GatewayEnvelope<GatewayFallbackDataDTO>.self, from: data)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: [NSLocalizedDescriptionKey: env.message])
        }
        return CatFallbackDecision(
            triggered: dto.fallback_triggered,
            provider: dto.provider,
            reason: dto.reason,
            newSession: dto.session?.toSessionConfig()
        )
    }

    public func reportTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async {
        var req = URLRequest(url: baseURL.appendingPathComponent("v2/rtc/telemetry"))
        req.httpMethod = "POST"
        req.timeoutInterval = 2.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(telemetry.uid, forHTTPHeaderField: "X-Keke-UID")
        req.httpBody = try? JSONEncoder().encode(telemetry)
        _ = try? await urlSession.data(for: req)
    }
}
