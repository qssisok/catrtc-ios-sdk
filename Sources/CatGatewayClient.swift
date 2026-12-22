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
    public let preferredRegion: String?
    public let preferSoundCard: Bool

    public init(
        roomId: String,
        scene: String = "party_voice",
        platform: String = "ios",
        sdkVersion: String = "1.6.0",
        deviceModel: String = "iPhone",
        osVersion: String = "18.0",
        preferSoundCard: Bool = false,
        preferredRegion: String? = nil
    ) {
        self.roomId = roomId
        self.scene = scene
        self.platform = platform
        self.sdkVersion = sdkVersion
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.preferredRegion = preferredRegion
        self.preferSoundCard = preferSoundCard
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case scene
        case platform
        case sdkVersion = "sdk_version"
        case deviceModel = "device_model"
        case osVersion = "os_version"
        case preferredRegion = "preferred_region"
        case preferSoundCard = "prefer_sound_card"
    }
}

public struct CatGatewayFallbackRequest: Codable, Sendable {
    public let roomId: String
    public let errorCode: Int
    public let detail: String
    public let rttMs: Int
    public let routeVersion: Int64?

    public init(roomId: String, errorCode: Int, detail: String, rttMs: Int = -1, routeVersion: Int64? = nil) {
        self.routeVersion = routeVersion
        self.roomId = roomId
        self.errorCode = errorCode
        self.detail = detail
        self.rttMs = rttMs
    }

    enum CodingKeys: String, CodingKey {
        case roomId = "room_id"
        case errorCode = "error_code"
        case detail
        case routeVersion = "route_version"
        case rttMs = "rtt_ms"
    }
}

public struct CatGatewayTelemetryRequest: Codable, Sendable {
    public let roomId: String
    public let uid: String
    public let event: String
    public let role: String
    public internal(set) var muted: Bool
    public internal(set) var audioLevel: Int?
    public internal(set) var bgmPlaying: Bool
    public let rttMs: Int?
    public let jitterMs: Int?
    public let txLossPct: Double?
    public let rxLossPct: Double?
    public let txBitrateKbps: Double?
    public let rxBitrateKbps: Double?
    public internal(set) var txTargetKbps: Int?
    public internal(set) var networkState: String?
    public internal(set) var nsEnabled: Bool?
    public internal(set) var jitterBufferMs: Int?
    public internal(set) var jitterTargetMs: Int?
    public internal(set) var rxNackCount: Int?
    public internal(set) var txRetransmitKbps: Double?
    public internal(set) var neuralNsEnabled: Bool?
    public internal(set) var callID: String?
    public internal(set) var sampleSeq: Int?
    public internal(set) var joinMs: Int?
    public internal(set) var firstAudioMs: Int?
    public internal(set) var reconnectCount: Int?
    public internal(set) var emittedSamples: Int?
    public internal(set) var carrier: String?
    public internal(set) var concealedSamples: Int?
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
    public internal(set) var remoteAudio: [CatRemoteAudioSample]?
    public internal(set) var bgmState: String?
    public internal(set) var bgmPublishing: Bool?
    public internal(set) var bgmPositionMs: Int?
    public internal(set) var bgmLocalVolume: Int?
    public internal(set) var bgmPublishVolume: Int?
    public internal(set) var earMonitoring: Bool?
    public internal(set) var voiceEffect: String?
    public internal(set) var reverb: String?
    public internal(set) var requestedChannels: Int?
    public internal(set) var playoutChannels: Int?
    public internal(set) var channelFallback: String?
    public internal(set) var txChannels: Int?
    public internal(set) var captureLevel: Int?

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
        case txTargetKbps = "tx_target_kbps"
        case networkState = "network_state"
        case nsEnabled = "ns_enabled"
        case jitterBufferMs = "jitter_buffer_ms"
        case jitterTargetMs = "jitter_target_ms"
        case rxNackCount = "rx_nack_count"
        case txRetransmitKbps = "tx_retransmit_kbps"
        case neuralNsEnabled = "neural_ns_enabled"
        case callID = "call_id"
        case sampleSeq = "sample_seq"
        case joinMs = "join_ms"
        case firstAudioMs = "first_audio_ms"
        case reconnectCount = "reconnect_count"
        case emittedSamples = "emitted_samples"
        case carrier = "carrier"
        case concealedSamples = "concealed_samples"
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
        case remoteAudio = "remote_audio"
        case bgmState = "bgm_state"
        case bgmPublishing = "bgm_publishing"
        case bgmPositionMs = "bgm_position_ms"
        case bgmLocalVolume = "bgm_local_volume"
        case bgmPublishVolume = "bgm_publish_volume"
        case earMonitoring = "ear_monitoring"
        case voiceEffect = "voice_effect"
        case reverb = "reverb"
        case requestedChannels = "requested_channels"
        case playoutChannels = "playout_channels"
        case channelFallback = "channel_fallback"
        case txChannels = "tx_channels"
        case captureLevel = "capture_level"
    }
}

private struct GatewayEnvelope<T: Decodable>: Decodable {
    let code: Int
    let message: String
    let data: T?
}

private struct GatewayTokenDataDTO: Decodable {
    struct CatConfigDTO: Decodable {
        let region: String?
        let node_id: String?
        let ws_url: String
        let backup_ws_url: String?
        let audio_profile: CatAudioProfile
        let stereo_supported: Bool?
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
    let route_version: Int64?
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
            device3APolicy: device_3a_policy, routeVersion: route_version,
            stereoSupported: catrtc_config?.stereo_supported,
            region: catrtc_config?.region, nodeID: catrtc_config?.node_id
        )
    }
}

private struct GatewayFallbackDataDTO: Decodable {
    let fallback_triggered: Bool
    let route_version: Int64?
    let provider: CatRTCProvider
    let reason: String
    let session: GatewayTokenDataDTO?
}

public struct CatFallbackDecision: Sendable {
    public let triggered: Bool
    public let routeVersion: Int64?
    public let provider: CatRTCProvider
    public let reason: String
    public let newSession: CatRTCSessionConfig?
}

public struct CatRoomRoute: Decodable, Sendable {
    public let roomId: String
    public let provider: CatRTCProvider
    public let routeVersion: Int64
    enum CodingKeys: String, CodingKey {
        case roomId = "room_id", provider, routeVersion = "route_version"
    }
}

public final class CatGatewayClient {
    public typealias TicketProvider = (_ uid: String, _ roomId: String) async throws -> String
    private let businessTicketProvider: TicketProvider?

    private func authorize(_ req: inout URLRequest, uid: String, room: String) async throws {
        guard let provide = businessTicketProvider else { return }
        guard req.url?.scheme?.lowercased() == "https" else { throw URLError(.secureConnectionFailed) }
        let ticket = try await provide(uid, room)
        guard !ticket.isEmpty, !ticket.contains(where: { $0.isWhitespace }) else { throw URLError(.userAuthenticationRequired) }
        req.setValue("Bearer \(ticket)", forHTTPHeaderField: "Authorization")
    }

    public func fetchRoute(uid: String, roomId: String) async throws -> CatRoomRoute {
        guard var url = URLComponents(url: baseURL.appendingPathComponent("v2/rtc/route"), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        url.queryItems = [URLQueryItem(name: "room_id", value: roomId)]
        guard let endpoint = url.url else { throw URLError(.badURL) }
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3.5)
        req.setValue(uid, forHTTPHeaderField: "X-Keke-UID")
        try await authorize(&req, uid: uid, room: roomId)
        let (data, _) = try await urlSession.data(for: req)
        let env = try JSONDecoder().decode(GatewayEnvelope<CatRoomRoute>.self, from: data)
        guard env.code == 0, let route = env.data, route.roomId == roomId else { throw URLError(.badServerResponse) }
        return route
    }

    public var telemetryCarrier: String?
    private let baseURL: URL
    private let urlSession: URLSession

    public init(baseURL: URL, urlSession: URLSession = .shared, businessTicketProvider: TicketProvider? = nil) {
        self.businessTicketProvider = businessTicketProvider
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
        try await authorize(&req, uid: uid, room: request.roomId)
        req.httpBody = try JSONEncoder().encode(request)

        let (data, _) = try await urlSession.data(for: req)
        let env = try JSONDecoder().decode(GatewayEnvelope<GatewayTokenDataDTO>.self, from: data)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: [NSLocalizedDescriptionKey: env.message])
        }
        guard dto.room_id == request.roomId, dto.uid == uid else { throw URLError(.badServerResponse) }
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
        try await authorize(&req, uid: uid, room: request.roomId)
        req.httpBody = try JSONEncoder().encode(request)

        let (data, _) = try await urlSession.data(for: req)
        let env = try JSONDecoder().decode(GatewayEnvelope<GatewayFallbackDataDTO>.self, from: data)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: [NSLocalizedDescriptionKey: env.message])
        }
        return CatFallbackDecision(
            triggered: dto.fallback_triggered, routeVersion: dto.route_version,
            provider: dto.provider,
            reason: dto.reason,
            newSession: dto.session?.toSessionConfig()
        )
    }

    public func reportTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async {
        _ = await uploadTelemetry(telemetry, token: token)
    }

    func uploadTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async -> Bool {
        struct Hint: Decodable { let rejoin_required: Bool? }
        var req = URLRequest(url: baseURL.appendingPathComponent("v2/rtc/telemetry"))
        req.httpMethod = "POST"
        req.timeoutInterval = 2.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(telemetry.uid, forHTTPHeaderField: "X-Keke-UID")
        req.httpBody = try? JSONEncoder().encode(telemetry)
        guard let (data, response) = try? await urlSession.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let envelope = try? JSONDecoder().decode(GatewayEnvelope<Hint>.self, from: data),
              envelope.code == 0 else { return false }
        return envelope.data?.rejoin_required == true
    }
}
