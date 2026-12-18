// CatLiveKitSignalTransport.swift
// LiveKit owns signaling, ICE negotiation, SRTP transport and audio devices.
// 权威规范见 kb/01 第三节状态机与 kb/03 第一、二、三节。

import Foundation
#if os(iOS)
import AVFAudio
import UIKit
#endif

/// 解析 CatRTC HS256 JWT `exp` 字段并在过期前 120 秒自动触发 `onTokenPrivilegeWillExpire` 提醒业务刷新票据。
public final class CatTokenExpiryMonitor {
    public static let preExpiryLeadSeconds: TimeInterval = 120

    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "com.keke.catrtc.token-monitor")

    public init() {}

    /// 从 JWT 字符串提取 `exp` Unix 时间戳（秒）。
    public static func parseExpirationUnix(from jwt: String) -> TimeInterval? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let expNum = obj["exp"] as? NSNumber {
            return expNum.doubleValue
        }
        return nil
    }

    public func schedule(
        token: String,
        nowUnix: TimeInterval = Date().timeIntervalSince1970,
        leadSeconds: TimeInterval = CatTokenExpiryMonitor.preExpiryLeadSeconds,
        onWillExpire: @escaping () -> Void
    ) {
        cancel()
        guard let expUnix = Self.parseExpirationUnix(from: token) else { return }
        let fireDelay = max(0.01, (expUnix - leadSeconds) - nowUnix)

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + fireDelay)
        t.setEventHandler { [weak self] in
            self?.cancel()
            DispatchQueue.main.async {
                onWillExpire()
            }
        }
        timer = t
        t.resume()
    }

    public func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit {
        cancel()
    }
}

public protocol CatSignalEventSink: AnyObject {
    func signalDidObserveRemoteJoin(uid: String)
    func signalDidObserveRemoteLeave(uid: String, reason: Int)
    func signalDidObserveRemoteMute(uid: UInt, muted: Bool)
    func signalDidObserveSpeakers(_ speakers: [(uid: String, volume0To255: Int)])
    func signalDidDisconnectUnexpectedly(code: Int, detail: String)
}

#if canImport(LiveKit)
import LiveKit
#else
import LiveKitClient
#endif

/// Session state and delegate delivery are serialized on main. LiveKit performs
/// the actual network and audio operations on its own executors.
public final class CatLiveKitTransport: NSObject, CatRTCTransportDriver, RoomDelegate, @unchecked Sendable {
    public weak var eventSink: CatSignalEventSink?
    public var onMicrophoneFailure: ((String) -> Void)?
    public var mayPublish: (() -> Bool)?
    var isVoiceRoom: Bool
    private let timeout: TimeInterval
    private(set) var room: Room?
    private var encrypted = false
    private var profile: CatAudioProfile = .voiceChat
    private var listening = CatListeningPreferences()
    private let meters = CatRemoteMeters()
    public var onRemoteAudioSample: ((CatRemoteAudioSample) -> Void)?
    private var micTask: Task<Void, Never>?
    private var micRequest = UUID()
    private var micWanted = false
    private var grantedForMicRequest = false
    private var joined = false
    private var uplinkWatch = CatUplinkWatch()
    private var recoveryUsed = false
    private var publishedOnConnection = false
    private var publisherRevoked = false
    private var recovering = false
    private var reporter: CatMediaStatistics?
    private var telemetryTimer: Timer?
    private var upload: Task<Void, Never>?
    private var currentUpload: UUID?
    private var gateway: CatGatewayClient?
    private var token = ""
    private var activity: (() -> (broadcaster: Bool, bgm: Bool))?
    private var sessionIdentity: (room: String, uid: String)?

    public init(handshakeTimeoutSec: TimeInterval = 5, isVoiceRoom: Bool = true) {
        self.isVoiceRoom = isVoiceRoom
        timeout = handshakeTimeoutSec
        super.init()
    }

    // The room's encoding profile and the iOS audio session serve separate purposes.
    // Use WebRTC software processing so that LiveKit selects the media gain path
    // (.playAndRecord + .default) instead of instantiating VoiceProcessingIO.
    static func captureOptions(profile: CatAudioProfile, isVoiceRoom: Bool) -> AudioCaptureOptions {
        if profile == .studioDirect { return .noProcessing }
        guard isVoiceRoom else { return AudioCaptureOptions() }
        return AudioCaptureOptions(echoCancellationMode: .software, autoGainControlMode: .software,
                                   noiseSuppressionMode: .software)
    }

    public var canPublish: Bool { room?.localParticipant.permissions.canPublish == true }
    public var isPublishing: Bool { room?.localParticipant.isMicrophoneEnabled() == true }
    public var roomName: String? { room?.name }
    public var identity: String? { room?.localParticipant.identity?.stringValue ?? sessionIdentity?.uid }

    private func makeRoom(profile: CatAudioProfile, cryptor: CatFrameCryptor?) -> Room {
        let encryption = cryptor.map { key -> EncryptionOptions in
            let provider = BaseKeyProvider(options: KeyProviderOptions(
                ratchetSalt: Data(key.salt.utf8), discardFrameWhenCryptorNotReady: true,
                keyDerivationAlgorithm: .pbkdf2, keySize: .bits128))
            provider.setKey(key: key.passphrase)
            return EncryptionOptions(keyProvider: provider)
        }
        let rate = profile == .voiceChat ? 48_000 : (profile == .studioDirect ? 192_000 : 128_000)
        let options = RoomOptions(
            defaultAudioCaptureOptions: Self.captureOptions(profile: profile, isVoiceRoom: isVoiceRoom),
            defaultAudioPublishOptions: AudioPublishOptions(encoding: AudioEncoding(maxBitrate: rate),
                                                            dtx: profile == .voiceChat, red: true),
            encryptionOptions: encryption, reportRemoteTrackStatistics: true, singlePeerConnection: false)
        return Room(delegate: self, connectOptions: ConnectOptions(autoSubscribe: true,
            socketConnectTimeoutInterval: timeout), roomOptions: options)
    }

    @MainActor
    public func connect(url: String, token: String, profile: CatAudioProfile, cryptor: CatFrameCryptor?) async throws {
        if room != nil { await disconnect() }
        try Task.checkCancellation()
        let next = makeRoom(profile: profile, cryptor: cryptor)
        self.room = next
        publishedOnConnection = false
        publisherRevoked = false
        encrypted = cryptor != nil
        self.profile = profile
        self.token = token
        do {
            try await next.connect(url: url, token: token)
            try Task.checkCancellation()
            guard room === next, next.connectionState == .connected,
                  let name = next.name, let uid = next.localParticipant.identity?.stringValue else {
                throw CancellationError()
            }
            joined = true
            sessionIdentity = (name, uid)
            meters.sync(next, preferences: listening)
            for p in next.remoteParticipants.values {
                if let id = p.identity?.stringValue { eventSink?.signalDidObserveRemoteJoin(uid: id) }
            }
        } catch {
            if room === next { room = nil }
            await next.disconnect()
            throw error
        }
    }

    @MainActor
    public func disconnect() async {
        let leaving = room
        let pending = micTask
        micRequest = UUID()
        micTask = nil
        micWanted = false
        grantedForMicRequest = false
        joined = false
        room = nil
        listening = CatListeningPreferences()
        stopTelemetry()
        await pending?.value
        await leaving?.disconnect()
    }

    public func disconnectSync() {
        Task { @MainActor in await self.disconnect() }
    }

    public func updateToken(_ token: String) {
        // LiveKit automatically receives refreshed reconnect tokens from the SFU.
        // The separately issued gateway token authenticates inspector requests.
        self.token = token
    }

    public func preferSpeaker(_ enabled: Bool) {
        #if os(iOS)
        AudioManager.shared.isSpeakerOutputPreferred = enabled
        #endif
    }

    public func setRemoteMuted(_ muted: Bool) {
        listening.muteAll = muted
        if let room { meters.sync(room, preferences: listening, reapply: true) }
    }

    @discardableResult
    public func setMuteRemoteAudioStream(uid: String, mute: Bool) -> Bool {
        guard joined, let room, uid != sessionIdentity?.uid, listening.set(uid, mute: mute) else { return false }
        meters.sync(room, preferences: listening, reapply: true)
        return true
    }

    @discardableResult
    public func setRemoteUserVolume(uid: String, volume: Int) -> Bool {
        guard joined, let room, uid != sessionIdentity?.uid, listening.set(uid, volume: volume) else { return false }
        meters.sync(room, preferences: listening, reapply: true)
        return true
    }

    public func setMicrophonePublishEnabled(_ enabled: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.setMicrophonePublishEnabled(enabled) }
            return
        }
        if !enabled || !micWanted { recoveryUsed = false }
        queueMicrophone(enabled, restart: false)
    }

    private func queueMicrophone(_ enabled: Bool, restart: Bool) {
        guard room != nil, joined else { return }
        uplinkWatch = CatUplinkWatch()
        let request = UUID()
        micRequest = request
        micWanted = enabled
        // A newly granted seat may briefly see the retired publisher's permission.
        // Carry confirmation only for an already open mic on the same connection.
        grantedForMicRequest = enabled && !publisherRevoked && isPublishing && canPublish
        let previous = micTask
        micTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, var room = self.room, self.joined, self.micRequest == request else { return }
            do {
                // A seat grant and its LiveKit participant update may arrive in
                // either order. Never publish before both checks have passed.
                if enabled {
                    let canRefresh = self.isVoiceRoom && self.gateway != nil
                    let waits = canRefresh ? (self.publisherRevoked ? 0 : 15) : 50
                    for _ in 0..<waits where !self.canPublish {
                        try await Task.sleep(nanoseconds: 100_000_000)
                        guard self.room === room, self.micRequest == request else { return }
                    }
                    // A revoked sender can have an active microphone but a dead RTP
                    // transport after the next grant. Ordinary mute keeps the sender.
                    if (restart || self.publisherRevoked || !self.canPublish), self.isVoiceRoom, self.gateway != nil,
                       self.mayPublish?() != false, !self.recoveryUsed {
                        self.recoveryUsed = true
                        self.recovering = true
                        defer { self.recovering = false }
                        try await self.recoverPublisher(from: room, request: request, stalled: restart)
                        guard self.micRequest == request, let current = self.room else { return }
                        room = current
                    } else if restart {
                        throw URLError(.cannotLoadFromNetwork)
                    }
                    guard self.room === room, self.joined, self.micRequest == request, self.micWanted,
                          self.canPublish, self.mayPublish?() != false else {
                        throw NSError(domain: "CatRTC", code: CatErrorCode.publishUnauthorized,
                                      userInfo: [NSLocalizedDescriptionKey: "未获得麦位发布权限"])
                    }
                    self.grantedForMicRequest = true
                }
                _ = self.reporter?.meter.consume()
                #if os(iOS)
                if enabled && self.isVoiceRoom {
                    try? AVAudioSession.sharedInstance().setPreferredSampleRate(48_000)
                }
                #endif
                let publication = try await room.localParticipant.setMicrophone(enabled: enabled)
                if enabled {
                    guard let publication, !publication.isMuted else { throw URLError(.cannotConnectToHost) }
                    self.publishedOnConnection = true
                    await publication.track?.set(reportStatistics: true)
                    #if os(iOS)
                    let session = AVAudioSession.sharedInstance()
                    if self.isVoiceRoom, session.currentRoute.inputs.contains(where: { $0.portType == .bluetoothHFP }),
                       let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                        // Keep media output on supported Bluetooth headsets without using their narrowband mic.
                        try? session.setPreferredInput(builtIn)
                    }
                    #endif
                    if self.room !== room || !self.micWanted || !self.canPublish || self.mayPublish?() == false {
                        try await publication.mute()
                    }
                }
            } catch {
                guard self.room === room, self.micRequest == request else { return }
                self.micWanted = false
                // Fail closed if the native track could not be muted.
                if room.localParticipant.isMicrophoneEnabled() {
                    for publication in room.localParticipant.localAudioTracks {
                        do { try await room.localParticipant.unpublish(publication: publication) }
                        catch { await room.disconnect() }
                    }
                }
                self.onMicrophoneFailure?(error.localizedDescription)
            }
        }
    }

    // The SFU can have a grant while the local participant still has its
    // audience permissions. Re-read the authoritative seat without writing it.
    @MainActor
    private func recoverPublisher(from previous: Room, request: UUID, stalled: Bool) async throws {
        guard let gateway, let id = sessionIdentity, let url = previous.url else { throw URLError(.badURL) }
        if stalled {
            // Stop capture before waiting for the gateway, even on a slow link.
            _ = try await previous.localParticipant.setMicrophone(enabled: false)
        }
        #if os(iOS)
        let platform = "ios", device = UIDevice.current.model, system = UIDevice.current.systemVersion
        #else
        let platform = "macos", device = "Mac", system = ProcessInfo.processInfo.operatingSystemVersionString
        #endif
        let query = CatGatewayTokenRequest(roomId: id.room, platform: platform, deviceModel: device,
                                           osVersion: system, preferSoundCard: profile == .studioDirect)
        let cfg = try await gateway.fetchJoinSession(uid: id.uid, request: query)
        guard room === previous, joined, micRequest == request, micWanted,
              mayPublish?() != false, cfg.provider == .catrtc, cfg.uid == id.uid,
              cfg.roomId == id.room, !cfg.token.isEmpty else { throw CancellationError() }
        if !stalled && !publisherRevoked && canPublish { return }
        guard (cfg.encryptionKey != nil) == encrypted else { throw URLError(.badServerResponse) }
        let key = try cfg.encryptionKey.map { passphrase -> CatFrameCryptor in
            guard !passphrase.isEmpty, let salt = cfg.encryptionSalt else { throw URLError(.badServerResponse) }
            return try CatFrameCryptor(passphrase: passphrase, salt: salt)
        }
        let replacement = makeRoom(profile: cfg.audioProfile, cryptor: key)
        grantedForMicRequest = false
        room = replacement
        publishedOnConnection = false
        publisherRevoked = false
        await previous.disconnect()
        guard room === replacement else { return }
        do {
            try await replacement.connect(url: url, token: cfg.token)
            guard room === replacement, replacement.connectionState == .connected,
                  replacement.name == id.room, replacement.localParticipant.identity?.stringValue == id.uid else {
                throw URLError(.badServerResponse)
            }
            profile = cfg.audioProfile
            token = cfg.token
            meters.sync(replacement, preferences: listening, reapply: true)
        } catch {
            guard room === replacement else { return }
            joined = false
            stopTelemetry()
            await replacement.disconnect()
            guard room === replacement else { return }
            room = nil
            eventSink?.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed,
                                                        detail: "CatRTC media recovery failed")
            throw error
        }
    }

    public func startTelemetry(gateway: CatGatewayClient,
                               activity: @escaping () -> (broadcaster: Bool, bgm: Bool)) {
        guard joined, reporter == nil else { return }
        let metrics = CatMediaStatistics()
        reporter = metrics
        self.gateway = gateway
        self.activity = activity
        AudioManager.shared.add(localAudioRenderer: metrics.meter)
        report("join")
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.report("stats") }
        RunLoop.main.add(timer, forMode: .common)
        telemetryTimer = timer
    }

    private func report(_ event: String) {
        guard let room, room.connectionState == .connected, let activity = activity?(),
              var snapshot = reporter?.sample(room: room, profile: profile, event: event,
                                               broadcaster: activity.broadcaster, bgm: activity.bgm) else { return }
        meters.sync(room, preferences: listening)
        let tracks = meters.take(listening)
        snapshot.captureLevel = snapshot.audioLevel
        if !tracks.isEmpty { snapshot.remoteAudio = Array(tracks.prefix(64)) }
        enqueue(snapshot)
        for track in tracks { onRemoteAudioSample?(track) }
        guard isVoiceRoom, profile != .voiceChat, !recovering, micWanted,
              grantedForMicRequest, canPublish, isPublishing, mayPublish?() != false else {
            uplinkWatch = CatUplinkWatch()
            return
        }
        if uplinkWatch.stalled(kbps: snapshot.txBitrateKbps, level: snapshot.audioLevel) {
            queueMicrophone(true, restart: true)
        }
    }

    private func enqueue(_ snapshot: CatGatewayTelemetryRequest) {
        guard let gateway else { return }
        // Under backpressure skip an interval instead of replaying stale metrics.
        // Keep join/leave ordered even if a previous upload is still in flight.
        guard snapshot.event != "stats" || currentUpload == nil else { return }
        let last = upload
        let id = UUID()
        currentUpload = id
        upload = Task { @MainActor [weak self, token] in
            await last?.value
            await gateway.reportTelemetry(snapshot, token: token)
            if self?.currentUpload == id {
                self?.currentUpload = nil
                self?.upload = nil
            }
        }
    }

    private func stopTelemetry() {
        meters.clear()
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        if let reporter { AudioManager.shared.remove(localAudioRenderer: reporter.meter) }
        if let id = sessionIdentity, reporter != nil {
            enqueue(CatGatewayTelemetryRequest(roomId: id.room, uid: id.uid, event: "leave"))
        }
        reporter = nil
        sessionIdentity = nil
        activity = nil
        gateway = nil
    }

    private func deliver(_ from: Room, _ block: @escaping (CatLiveKitTransport) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.room === from, self.joined else { return }
            block(self)
        }
    }

    public func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        guard let id = participant.identity?.stringValue else { return }
        deliver(room) { $0.eventSink?.signalDidObserveRemoteJoin(uid: id) }
    }

    public func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        guard let id = participant.identity?.stringValue else { return }
        deliver(room) { $0.eventSink?.signalDidObserveRemoteLeave(uid: id, reason: 0) }
    }

    public func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        guard publication.track is RemoteAudioTrack else { return }
        deliver(room) { $0.meters.sync(room, preferences: $0.listening, reapply: true) }
    }

    public func roomDidReconnect(_ room: Room) {
        deliver(room) { $0.meters.sync(room, preferences: $0.listening, reapply: true) }
    }

    public func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted muted: Bool) {
        guard trackPublication.kind == .audio, let id = participant.identity?.stringValue else { return }
        if participant === room.localParticipant {
            deliver(room) { session in
                if muted && session.micWanted && session.grantedForMicRequest && !session.canPublish {
                    session.setMicrophonePublishEnabled(false)
                    session.onMicrophoneFailure?("麦位发布权限已被收回")
                }
            }
        } else if let uid = UInt(id) {
            deliver(room) { $0.eventSink?.signalDidObserveRemoteMute(uid: uid, muted: muted) }
        }
    }

    public func room(_ room: Room, participant: Participant, didUpdatePermissions permissions: ParticipantPermissions) {
        guard participant === room.localParticipant, !permissions.canPublish else { return }
        deliver(room) { session in
            if session.publishedOnConnection { session.publisherRevoked = true }
            // An initial audience permission update can arrive after the user has
            // requested a seat. Only an existing grant can be revoked.
            guard session.micWanted, session.grantedForMicRequest, !session.canPublish else { return }
            session.setMicrophonePublishEnabled(false)
            session.onMicrophoneFailure?("麦位发布权限已被收回")
        }
    }

    public func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        let levels: [(uid: String, volume0To255: Int)] = participants.compactMap { participant in
            guard let id = participant.identity?.stringValue else { return nil }
            return (id, Int(max(0, min(1, participant.audioLevel)) * 255))
        }
        deliver(room) { $0.eventSink?.signalDidObserveSpeakers(levels) }
    }

    public func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        deliver(room) { session in
            session.joined = false
            session.stopTelemetry()
            session.eventSink?.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed,
                detail: error?.localizedDescription ?? "LiveKit disconnected")
        }
    }

    deinit { stopTelemetry() }
}

@available(*, deprecated, renamed: "CatLiveKitTransport")
public typealias CatLiveKitWebSocketTransport = CatLiveKitTransport
