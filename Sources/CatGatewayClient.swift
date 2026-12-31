// CatGatewayClient.swift
// 对接 catrtc-gateway 的 POST /v2/rtc/token 与 POST /v2/rtc/fallback HTTP 契约 (权威定义见 kb/03)。

import Foundation

public struct CatGatewayTokenRequest: Codable, Sendable {
    public let roomId: String
    public fileprivate(set) var scene: String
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
        sdkVersion: String = "1.9.7",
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
    public internal(set) var soundCardMode: String?
    public internal(set) var soundCardDirect: Bool?
    public internal(set) var externalInput: Bool?
    public internal(set) var agcEnabled: Bool?
    public internal(set) var musicDetected: Bool?
    public internal(set) var feedbackSuppressed: Bool?
    public internal(set) var nsEnabled: Bool?
    public internal(set) var jitterBufferMs: Int?
    public internal(set) var jitterTargetMs: Int?
    public internal(set) var rxNackCount: Int?
    public internal(set) var txRetransmitKbps: Double?
    public internal(set) var neuralNsEnabled: Bool?
    /// Identifies this media connection. A logical call can span several connections.
    public internal(set) var participantSID: String?
    public internal(set) var callID: String?
    public internal(set) var sampleSeq: Int?
    public internal(set) var sampledAtMs: Int64?
    public internal(set) var uploadAttempt: Int?
    public internal(set) var replayed: Bool?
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
    public internal(set) var aecEnabled: Bool?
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
        case soundCardMode = "sound_card_mode"
        case soundCardDirect = "sound_card_direct"
        case externalInput = "external_input"
        case agcEnabled = "agc_enabled"
        case musicDetected = "music_detected"
        case feedbackSuppressed = "feedback_suppressed"
        case nsEnabled = "ns_enabled"
        case jitterBufferMs = "jitter_buffer_ms"
        case jitterTargetMs = "jitter_target_ms"
        case rxNackCount = "rx_nack_count"
        case txRetransmitKbps = "tx_retransmit_kbps"
        case neuralNsEnabled = "neural_ns_enabled"
        case participantSID = "participant_sid"
        case callID = "call_id"
        case sampleSeq = "sample_seq"
        case sampledAtMs = "sampled_at_ms"
        case uploadAttempt = "upload_attempt"
        case replayed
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

    let app_id: String?
    let media_room_id: String?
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
            region: catrtc_config?.region, nodeID: catrtc_config?.node_id,
            appID: app_id, mediaRoomID: media_room_id
        )
    }
}

private struct GatewayFallbackDataDTO: Decodable {
    let app_id: String?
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
    public internal(set) var appID: String?
    public let roomId: String
    public let provider: CatRTCProvider
    public let routeVersion: Int64
    enum CodingKeys: String, CodingKey {
        case appID = "app_id", roomId = "room_id", provider, routeVersion = "route_version"
    }
}

// A business ticket and media JWT must never follow an HTTP redirect.
private final class CatNoRedirect: NSObject, URLSessionTaskDelegate {
    static let shared = CatNoRedirect()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public final class CatGatewayClient {
    private let capabilityLock = NSLock()
    private var canBatch = false
    var supportsTelemetryBatch: Bool {
        capabilityLock.lock()
        defer { capabilityLock.unlock() }
        return canBatch
    }

    private func updateBatchCapability(_ enabled: Bool) {
        capabilityLock.lock()
        canBatch = enabled
        capabilityLock.unlock()
    }

    public typealias TicketProvider = (_ uid: String, _ roomId: String) async throws -> String
    private let businessTicketProvider: TicketProvider?
    public let appID: String?
    public let userID: String?
    private let development: Bool

    private let roomToken: CatBusinessToken?

    /// The logical room bound by fromBusinessToken. Nil for clients constructed with a provider.
    public var businessRoomID: String? { roomToken?.roomID }

    /// Supply a bare catrtc-join token from your own server. The gateway verifies all grants.
    public static func fromBusinessToken(baseURL: URL, appID: String, businessToken: String,
                                         allowInsecureDevelopment: Bool = false) throws -> CatGatewayClient {
        try CatGatewayClient(baseURL: baseURL, appID: appID, businessToken: businessToken,
                             allowInsecureDevelopment: allowInsecureDevelopment, urlSession: .shared)
    }

    convenience init(baseURL: URL, appID: String, businessToken: String,
                     allowInsecureDevelopment: Bool, urlSession: URLSession) throws {
        guard baseURL.baseURL == nil,
              let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              url.percentEncodedPath.isEmpty || url.percentEncodedPath == "/",
              url.port.map({ (1...65535).contains($0) }) ?? true,
              !baseURL.absoluteString.hasSuffix(":"), !baseURL.absoluteString.hasSuffix(":/")
        else { throw URLError(.secureConnectionFailed) }
        let token = try CatBusinessToken(appID: appID, token: businessToken)
        try self.init(baseURL: baseURL, appID: appID, uid: token.uid, allowInsecureDevelopment: allowInsecureDevelopment,
                      urlSession: urlSession, roomToken: token, tokenProvider: token.ticket)
    }

    /// Atomically replace the business ticket. Call renewToken() separately to refresh media.
    @discardableResult
    public func updateBusinessToken(_ businessToken: String) -> Bool {
        roomToken?.replace(with: businessToken) ?? false
    }

    /// Bind this client to one application's user. The host returns short-lived room tickets.
    public convenience init(baseURL: URL, appID: String, uid: String, allowInsecureDevelopment: Bool = false,
                            urlSession: URLSession = .shared, tokenProvider: @escaping TicketProvider) throws {
        try self.init(baseURL: baseURL, appID: appID, uid: uid, allowInsecureDevelopment: allowInsecureDevelopment,
                      urlSession: urlSession, roomToken: nil, tokenProvider: tokenProvider)
    }

    private init(baseURL: URL, appID: String, uid: String, allowInsecureDevelopment: Bool,
                 urlSession: URLSession, roomToken: CatBusinessToken?, tokenProvider: @escaping TicketProvider) throws {
        guard (8...32).contains(appID.utf8.count),
              appID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
              !uid.isEmpty, uid == uid.trimmingCharacters(in: .whitespacesAndNewlines),
              uid.rangeOfCharacter(from: .controlCharacters) == nil else { throw URLError(.userAuthenticationRequired) }
        guard baseURL.scheme == "https" || (allowInsecureDevelopment && baseURL.scheme == "http"),
              baseURL.host?.isEmpty == false, baseURL.user == nil, baseURL.password == nil,
              baseURL.query == nil, baseURL.fragment == nil else { throw URLError(.secureConnectionFailed) }
        self.baseURL = baseURL
        self.appID = appID
        userID = uid
        development = allowInsecureDevelopment
        self.urlSession = urlSession
        self.roomToken = roomToken
        businessTicketProvider = tokenProvider
    }

    public func fetchJoinSession(roomID: String) async throws -> CatRTCSessionConfig {
        guard let userID else { throw URLError(.userAuthenticationRequired) }
        return try await fetchJoinSession(uid: userID, request: CatGatewayTokenRequest(roomId: roomID))
    }

    func owns(_ config: CatRTCSessionConfig) -> Bool {
        config.appID == appID && (appID == nil || userID == config.uid)
            && roomToken?.matches(uid: config.uid, room: config.roomId) != false
    }

    private func validate(_ dto: GatewayTokenDataDTO, uid: String, room: String) throws -> CatRTCSessionConfig {
        let config = dto.toSessionConfig()
        guard owns(config), dto.room_id == room, dto.uid == uid, !dto.token.isEmpty,
              config.matchesMediaToken(dto.token) else { throw URLError(.badServerResponse) }
        if appID != nil {
            guard let ws = config.wsUrl else { throw URLError(.badServerResponse) }
            for endpoint in [ws, config.backupWsUrl].compactMap({ $0 }).filter({ !$0.isEmpty }) {
                guard let url = URL(string: endpoint), url.host?.isEmpty == false,
                      url.user == nil, url.password == nil, url.scheme == "wss" || (development && url.scheme == "ws")
                else { throw URLError(.secureConnectionFailed) }
            }
            guard !ws.isEmpty else { throw URLError(.badServerResponse) }
        }
        return config
    }

    private func authorize(_ req: inout URLRequest, uid: String, room: String) async throws {
        guard let provide = businessTicketProvider else { return }
        guard appID == nil || (uid == userID && !room.isEmpty) else { throw URLError(.userAuthenticationRequired) }
        req.setValue(appID, forHTTPHeaderField: "X-CatRTC-App-ID")
        guard development || req.url?.scheme?.lowercased() == "https" else { throw URLError(.secureConnectionFailed) }
        let ticket = try await provide(uid, room)
        guard !ticket.isEmpty, ticket.utf8.allSatisfy({ (33...126).contains($0) }) else { throw URLError(.userAuthenticationRequired) }
        req.setValue("Bearer \(ticket)", forHTTPHeaderField: "Authorization")
    }

    private func exchange<T: Decodable>(_ request: URLRequest, as: T.Type) async throws -> GatewayEnvelope<T> {
        do {
            let (data, response) = try await urlSession.data(for: request, delegate: CatNoRedirect.shared)
            guard let http = response as? HTTPURLResponse, !(300...399).contains(http.statusCode)
            else { throw URLError(.badServerResponse) }
            let envelope = try JSONDecoder().decode(GatewayEnvelope<T>.self, from: data)
            if roomToken != nil && !(200...299).contains(http.statusCode) && envelope.code == 0 {
                throw URLError(.badServerResponse)
            }
            return envelope
        } catch {
            // Never propagate a request, echoed token or untrusted response through a ticket client's errors.
            guard roomToken != nil else { throw error }
            throw URLError((error as? URLError)?.code ?? .badServerResponse)
        }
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
        let env = try await exchange(req, as: CatRoomRoute.self)
        guard env.code == 0, let route = env.data, route.roomId == roomId, route.appID == appID else { throw URLError(.badServerResponse) }
        return route
    }

    public var telemetryCarrier: String?
    private let baseURL: URL
    private let urlSession: URLSession

    public init(baseURL: URL, urlSession: URLSession = .shared, businessTicketProvider: TicketProvider? = nil) {
        appID = nil
        userID = nil
        development = false
        roomToken = nil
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
        if appID == nil, isHost {
            req.setValue("true", forHTTPHeaderField: "X-Keke-Is-Host")
        }
        if appID == nil, let isOnMic {
            req.setValue(isOnMic ? "true" : "false", forHTTPHeaderField: "X-Keke-On-Mic")
        }
        try await authorize(&req, uid: uid, room: request.roomId)
        // All join paths, including reconnection and renewal, must use the ticket scene.
        var payload = request
        if let roomToken { payload.scene = roomToken.scene }
        req.httpBody = try JSONEncoder().encode(payload)

        let env = try await exchange(req, as: GatewayTokenDataDTO.self)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: roomToken == nil ? [NSLocalizedDescriptionKey: env.message] : nil)
        }
        return try validate(dto, uid: uid, room: request.roomId)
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
        if appID == nil, isHost {
            req.setValue("true", forHTTPHeaderField: "X-Keke-Is-Host")
        }
        try await authorize(&req, uid: uid, room: request.roomId)
        req.httpBody = try JSONEncoder().encode(request)

        let env = try await exchange(req, as: GatewayFallbackDataDTO.self)
        guard env.code == 0, let dto = env.data else {
            throw NSError(domain: "CatGatewayClient", code: env.code, userInfo: roomToken == nil ? [NSLocalizedDescriptionKey: env.message] : nil)
        }
        guard dto.app_id == appID else { throw URLError(.badServerResponse) }
        return CatFallbackDecision(
            triggered: dto.fallback_triggered, routeVersion: dto.route_version,
            provider: dto.provider,
            reason: dto.reason,
            newSession: try dto.session.map { try validate($0, uid: uid, room: request.roomId) }
        )
    }

    public func reportTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async {
        _ = await uploadTelemetry(telemetry, token: token)
    }

    func uploadTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async -> Bool {
        await sendTelemetry(telemetry, token: token) == .rejoin
    }

    func sendTelemetry(_ telemetry: CatGatewayTelemetryRequest, token: String) async -> CatTelemetryResult {
        await sendTelemetryGroup([telemetry], token: token)
    }

    func sendTelemetryGroup(_ rows: [CatGatewayTelemetryRequest], token: String) async -> CatTelemetryResult {
        guard let telemetry = rows.first else { return .rejected }
        let batch = rows.count > 1
        struct Hint: Decodable { let rejoin_required: Bool? }
        guard roomToken?.matches(uid: telemetry.uid, room: telemetry.roomId) != false,
              appID == nil || (userID == telemetry.uid &&
            CatTokenExpiryMonitor.matches(token, app: appID, room: telemetry.roomId, uid: telemetry.uid))
        else { return .rejected }
        var req = URLRequest(url: baseURL.appendingPathComponent("v2/rtc/telemetry"))
        req.httpMethod = "POST"
        req.timeoutInterval = 2.0
        if batch {
            guard rows.count <= 16, rows.allSatisfy({ $0.roomId == telemetry.roomId &&
                $0.uid == telemetry.uid && $0.callID == telemetry.callID }),
                let endpoint = req.url, var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return .split }
            parts.queryItems = [URLQueryItem(name: "batch", value: "1")]
            guard let url = parts.url else { return .split }
            req.url = url
        }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(appID, forHTTPHeaderField: "X-CatRTC-App-ID")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(telemetry.uid, forHTTPHeaderField: "X-Keke-UID")
        do {
            req.httpBody = try batch ? JSONEncoder().encode(rows) : JSONEncoder().encode(telemetry)
            if batch && (req.httpBody?.count ?? 0) > 256 * 1024 { return .split }
            let (data, response) = try await urlSession.data(for: req, delegate: CatNoRedirect.shared)
            guard let http = response as? HTTPURLResponse else { return .rejected }
            if batch && [400, 404, 413, 415, 422].contains(http.statusCode) {
                updateBatchCapability(false)
                return .split
            }
            switch http.statusCode {
            case 408, 425, 429, 500...599: return .retry
            case 200:
                let envelope = try JSONDecoder().decode(GatewayEnvelope<Hint>.self, from: data)
                guard envelope.code == 0 else { return .rejected }
                updateBatchCapability(http.value(forHTTPHeaderField: "X-CatRTC-Telemetry-Batch") == "16")
                return envelope.data?.rejoin_required == true ? .rejoin : .accepted
            default: return .rejected
            }
        } catch let error as URLError {
            switch error.code {
            case .timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .dnsLookupFailed, .cannotConnectToHost, .resourceUnavailable:
                return .retry
            default: return .rejected
            }
        } catch { return .rejected }
    }
}
