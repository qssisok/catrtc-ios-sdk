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

    // Decode untrusted hints only to reject a stale or mismatched session.
    // The gateway and SFU verify authenticity and publishing rights.
    private struct SessionClaims: Decodable {
        struct Grant: Decodable { let room: String; let roomJoin: Bool }
        let app_id: String
        let room_id: String
        let sub: String
        let exp: Int64
        let video: Grant
    }

    static func matches(_ jwt: String, app: String?, room: String, uid: String, physical: String? = nil) -> Bool {
        guard let app, let data = claimData(jwt), let c = try? JSONDecoder().decode(SessionClaims.self, from: data),
              c.app_id == app, c.room_id == room, c.sub == uid, c.exp > Int64(Date().timeIntervalSince1970),
              c.video.roomJoin, !c.video.room.isEmpty else { return false }
        return physical == nil || physical == c.video.room
    }

    /// 从 JWT 字符串提取 `exp` Unix 时间戳（秒）。
    public static func parseExpirationUnix(from jwt: String) -> TimeInterval? {
        guard let data = claimData(jwt),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["exp"] as? NSNumber)?.doubleValue
    }

    private static func claimData(_ jwt: String) -> Data? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder > 0 {
            b64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: b64)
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

extension CatRTCSessionConfig {
    func matchesMediaToken(_ jwt: String) -> Bool {
        guard appID != nil else { return mediaRoomID == nil && !jwt.isEmpty }
        return mediaRoomID != nil && provider == .catrtc &&
            CatTokenExpiryMonitor.matches(jwt, app: appID, room: roomId, uid: uid, physical: mediaRoomID)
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

// On the main run loop only. A single one-shot timer resets the next
// interval from the actual sample, even after a delayed WebRTC stats update.
final class CatFeedbackTimer {
    enum Step { case complete, retry }
    private(set) var timer: Timer?
    private let clock: () -> TimeInterval

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
    }

    func start(_ sample: @escaping (Bool) -> Step) {
        stop()
        schedule(sample, after: 1)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func schedule(_ sample: @escaping (Bool) -> Step, after delay: TimeInterval,
                          deadline: TimeInterval? = nil, remaining: Int = 4) {
        let next = Timer(fire: Date(timeIntervalSinceNow: delay), interval: 0, repeats: false) { [weak self] fired in
            guard let self, self.timer === fired else { return }
            let now = self.clock()
            let end = deadline ?? now + 0.1
            let canWait = remaining > 0 && now < end
            let step = sample(canWait)
            // Sampling may synchronously notify a host that stops or replaces the room.
            guard self.timer === fired else { return }
            if step == .retry && canWait {
                self.schedule(sample, after: min(0.025, end - now), deadline: end, remaining: remaining - 1)
            } else {
                self.schedule(sample, after: 1)
            }
        }
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    deinit { stop() }
}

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
    private var retryListening: (room: String, uid: String, state: CatListeningPreferences)?
    private var routeVersion: Int64?
    private var connectedURL: String?
    private var migrating = false
    public let music = CatMusicSession()
    #if os(iOS)
    private let stereoMic = CatStereoMic()
    private var captureObserver: NSObjectProtocol?
    #endif
    private var captureSettings = CatCaptureSettings()
    private weak var configuredTrack: LocalAudioTrack?
    private var appliedPlan: CatCapturePlan?
    private var updatingCapture = false

    private var nativeProcessingDisabled: Bool {
        let state = AudioManager.shared.audioProcessingState
        return state.echoCancellation.effective == .disabled &&
            state.autoGainControl.effective == .disabled &&
            state.noiseSuppression.effective == .disabled
    }

    /// Stores the preference without starting recording, publishing or changing role.
    @discardableResult public func setSoundCardMode(_ mode: String) -> Bool {
        guard Thread.isMainThread, let value = CatSoundCardMode(rawValue: mode),
              room == nil || isVoiceRoom else { return false }
        captureSettings.mode = value
        refreshCapture()
        return true
    }

    @discardableResult public func setAudio3A(aec: Bool, ans: Bool, agc: Bool) -> Bool {
        guard Thread.isMainThread, room == nil || isVoiceRoom else { return false }
        captureSettings.aec = aec
        captureSettings.ans = ans
        captureSettings.agc = agc
        refreshCapture()
        return true
    }

    // Reconfigure the SAME track. Re-publishing to change 3A would race with
    // server revocation and could silently undo a user's mute.
    private func refreshCapture(force: Bool = false) {
        guard !updatingCapture, isVoiceRoom, joined, micWanted, canPublish,
              let track = room?.localParticipant.localAudioTracks.first(where: {
                  $0.source == .microphone && !$0.isMuted
              })?.track as? LocalAudioTrack else { return }
        let route = CatCaptureRoute.current()
        let plan = captureSettings.resolve(profile: profile, route: route)
        if !force, configuredTrack === track, appliedPlan?.usesSameProcessing(as: plan) == true,
           !plan.direct || nativeProcessingDisabled {
            if appliedPlan != plan {
                appliedPlan = plan
                music.configureCapture(plan)
            }
            return
        }
        updatingCapture = true
        defer { updatingCapture = false }

        // Leave bypass first when a device disappears. Keep the reference-based
        // cleanup active if the native processor is temporarily unavailable.
        if !plan.direct { music.configureCapture(plan, force: force) }
        if (try? track.setAudioProcessingOptions(plan.options)) == .applied,
           !plan.direct || nativeProcessingDisabled {
            configuredTrack = track
            appliedPlan = plan
            if plan.direct { music.configureCapture(plan, force: force) }
        } else {
            configuredTrack = nil
            appliedPlan = nil
            if plan.direct {
                let protected = CatCapturePlan(mode: plan.mode, route: route, direct: false,
                                               aec: true, ans: captureSettings.ans, agc: captureSettings.agc ?? (profile == .voiceChat))
                music.configureCapture(protected, force: force)
            }
        }
    }

    private var stereoPreference = true
    private var channels = CatChannelPolicy(profile: .voiceChat, musicEnabled: false, server: nil, capture: false)

    /// Set before connecting. Changing the capture device in a live room is not supported.
    @discardableResult public func setMusicStereoEnabled(_ enabled: Bool) -> Bool {
        guard room == nil else { return false }
        stereoPreference = enabled
        return true
    }

    // This control operates inside the already-authorized publishing track.
    // It can never enable a track or bypass an earlier full mute.
    @discardableResult public func setMuteLocalMicIgnoreMusic(_ mute: Bool) -> Int32 {
        guard joined, micWanted, canPublish, mayPublish?() != false else { return -5 }
        music.muteVoice(mute)
        return 0
    }

    private func releaseMusic() {
        configuredTrack = nil
        appliedPlan = nil
        music.reset()
        if AudioManager.shared.renderPreProcessingDelegate as? CatRenderHistory === music.renderHistory {
            AudioManager.shared.renderPreProcessingDelegate = nil
        }
        music.setVoiceCleanup(false)
        #if os(iOS)
        stereoMic.reset()
        #endif
        if AudioManager.shared.capturePostProcessingDelegate as? CatMusicSession === music {
            AudioManager.shared.capturePostProcessingDelegate = nil
            CatAppleMusicBus.setEnabled(false)
        }
    }

    var nextCall: CatCallQuality?
    var onRouteInvalidated: ((Int64) -> Void)?
    private var call = CatCallQuality()
    private let meters = CatRemoteMeters()
    public var onRemoteAudioSample: ((CatRemoteAudioSample) -> Void)?
    private var micTask: Task<Void, Never>?
    private var micRequest = UUID()
    private var seatSyncID = UUID()
    private var micWanted = false
    private var grantedForMicRequest = false
    private var joined = false
    private var uplinkWatch = CatUplinkWatch()
    private var recoveryUsed = false
    private var publishedOnConnection = false
    private var publisherRevoked = false
    private var recovering = false
    private var reporter: CatMediaStatistics?
    private let feedback = CatFeedbackTimer()
    private var gateway: CatGatewayClient?
    private var token = ""
    private var activity: (() -> (broadcaster: Bool, bgm: Bool))?
    private var sessionIdentity: (room: String, uid: String)?

    public init(handshakeTimeoutSec: TimeInterval = 5, isVoiceRoom: Bool = true) {
        self.isVoiceRoom = isVoiceRoom
        timeout = handshakeTimeoutSec
        super.init()
        #if os(iOS)
        // CatMusicSession observes playback changes only while its backing
        // graph is playing. Capture needs protection even without a song.
        captureObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.refreshCapture(force: true)
        }
        #endif
    }

    // The room's encoding profile and the iOS audio session serve separate purposes.
    // Use WebRTC software processing so that LiveKit selects the media gain path
    // (.playAndRecord + .default) instead of instantiating VoiceProcessingIO.
    static func captureOptions(profile: CatAudioProfile, isVoiceRoom: Bool) -> AudioCaptureOptions {
        guard isVoiceRoom else { return profile == .studioDirect ? .noProcessing : AudioCaptureOptions() }
        // Until a live input has been selected, every voice room starts protected.
        return AudioCaptureOptions(echoCancellation: true, autoGainControl: false, noiseSuppression: false,
                                   echoCancellationMode: .software, autoGainControlMode: .software,
                                   noiseSuppressionMode: .software)
    }

    // Encrypted Opus must not pay for duplicate RED payloads that the SFU
    // cannot use for retransmission. Preserve the clear-room RED policy.
    static func publishOptions(profile: CatAudioProfile, stereo: Bool, encrypted: Bool) -> AudioPublishOptions {
        let rate = CatAudioBudget().kbps(profile) * 1000
        return AudioPublishOptions(name: stereo ? "catrtc-music-stereo" : nil,
                                   encoding: AudioEncoding(maxBitrate: rate),
                                   dtx: profile == .voiceChat, red: !encrypted)
    }

    public var canPublish: Bool { room?.localParticipant.permissions.canPublish == true }
    public var isPublishing: Bool { room?.localParticipant.isMicrophoneEnabled() == true }
    public var roomName: String? { sessionIdentity?.room ?? room?.name }
    public var identity: String? { room?.localParticipant.identity?.stringValue ?? sessionIdentity?.uid }

    // AudioManager can initialize the shared factory before Room.connect.
    // Never tear down another user's active factory to change its settings.
    private func prepareRoomPlayout() {
        #if canImport(LiveKit)
        if isVoiceRoom { _ = LiveKitSDK.catrtcPrepareRoomAudio() }
        #endif
    }

    private func makeRoom(profile: CatAudioProfile, cryptor: CatFrameCryptor?, stereoSupported: Bool?) -> Room {
        prepareRoomPlayout()
        channels = CatChannelPolicy(profile: profile, musicEnabled: isVoiceRoom && stereoPreference,
                                    server: stereoSupported, capture: CatAppleMusicBus.available)
        let options = Self.roomOptions(profile: profile, isVoiceRoom: isVoiceRoom,
                                       stereo: channels.stereo, cryptor: cryptor)
        return Room(delegate: self, connectOptions: ConnectOptions(autoSubscribe: true,
            socketConnectTimeoutInterval: timeout), roomOptions: options)
    }

    static func roomOptions(profile: CatAudioProfile, isVoiceRoom: Bool,
                            stereo: Bool, cryptor: CatFrameCryptor?) -> RoomOptions {
        let encryption = cryptor.map { key -> EncryptionOptions in
            let provider = BaseKeyProvider(options: KeyProviderOptions(
                ratchetSalt: Data(key.salt.utf8), discardFrameWhenCryptorNotReady: true,
                keyDerivationAlgorithm: .pbkdf2, keySize: .bits128))
            provider.setKey(key: key.passphrase)
            return EncryptionOptions(keyProvider: provider)
        }
        // LiveKit Swift 2.21 advertises plain Opus NACK on send-only m-lines
        // in single-PC mode. Encrypted voice rooms cannot rely on RED.
        return RoomOptions(
            defaultAudioCaptureOptions: Self.captureOptions(profile: profile, isVoiceRoom: isVoiceRoom),
            defaultAudioPublishOptions: Self.publishOptions(profile: profile, stereo: stereo,
                                                            encrypted: encryption != nil),
            encryptionOptions: encryption, reportRemoteTrackStatistics: true,
            singlePeerConnection: isVoiceRoom && encryption != nil)
    }

    @MainActor
    public func connect(url: String, token: String, profile: CatAudioProfile, cryptor: CatFrameCryptor?) async throws {
        try await connect(url: url, token: token, profile: profile, cryptor: cryptor, stereoSupported: nil)
    }

    @MainActor
    public func connect(url: String, token: String, profile: CatAudioProfile,
                        cryptor: CatFrameCryptor?, stereoSupported: Bool?, routeVersion: Int64? = nil,
                        sessionConfig: CatRTCSessionConfig? = nil) async throws {
        let session = nextCall ?? CatCallQuality()
        nextCall = nil
        if room != nil {
            let retry = retryListening
            let sameCall = call === session
            let prefs = listening
            await disconnect(finishing: !sameCall)
            retryListening = retry
            if sameCall && retry == nil { listening = prefs }
        }
        call = session
        self.routeVersion = routeVersion
        try Task.checkCancellation()
        let next = makeRoom(profile: profile, cryptor: cryptor, stereoSupported: stereoSupported)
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
            if let sessionConfig, sessionConfig.signalRoom != name || sessionConfig.uid != uid {
                throw URLError(.badServerResponse)
            }
            let logical = sessionConfig?.roomId ?? name
            joined = true
            connectedURL = url
            call.connected()
            sessionIdentity = (logical, uid)
            startAudioFeedback()
            if let retry = retryListening, retry.room == logical, retry.uid == uid {
                listening = retry.state
            }
            retryListening = nil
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
    public func disconnect() async { await disconnect(finishing: true) }

    @MainActor
    private func disconnect(finishing: Bool) async {
        // Keep the zero-filling processor installed while a previous publish
        // operation or a track is still in flight.
        music.reset()
        retryListening = nil
        migrating = false
        connectedURL = nil
        let leaving = room
        let pending = micTask
        micRequest = UUID()
        micTask = nil
        micWanted = false
        grantedForMicRequest = false
        joined = false
        room = nil
        listening = CatListeningPreferences()
        stopTelemetry(finishing: finishing, leaving: leaving)
        await pending?.value
        await leaving?.disconnect()
        if room == nil { releaseMusic() }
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
        prepareRoomPlayout()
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
        // Replayed seat notifications must not restart a live capture chain
        // or restart the watchdog while a sender is stalled.
        if enabled, micWanted, joined, isVoiceRoom, grantedForMicRequest, !publisherRevoked,
           !recovering, isPublishing, canPublish, mayPublish?() != false,
           let configuredTrack, room?.localParticipant.localAudioTracks.contains(where: {
               $0.source == .microphone && !$0.isMuted && $0.track === configuredTrack
           }) == true, AudioManager.shared.capturePostProcessingDelegate as? CatMusicSession === music {
            refreshCapture()
            return
        }
        if !enabled || !micWanted {
            recoveryUsed = false
            music.setTrackEnabled(false)
            music.muteVoice(false)
        }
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
                if enabled {
                    if let other = AudioManager.shared.capturePostProcessingDelegate, (other as? CatMusicSession) !== self.music {
                        throw NSError(domain: "CatRTC", code: CatErrorCode.audioDeviceBusy)
                    }
                    let enhance = self.isVoiceRoom
                    self.configuredTrack = nil
                    self.appliedPlan = nil
                    self.music.setVoiceCleanup(enhance)
                    if enhance {
                        self.music.configureCapture(self.captureSettings.resolve(profile: self.profile, route: .init()))
                    }
                    if enhance && AudioManager.shared.renderPreProcessingDelegate == nil {
                        AudioManager.shared.renderPreProcessingDelegate = self.music.renderHistory
                    }
                    CatAppleMusicBus.setEnabled(self.channels.stereo)
                    AudioManager.shared.capturePostProcessingDelegate = self.music
                    self.music.setTrackEnabled(true)
                }
                #if os(iOS)
                if enabled && self.isVoiceRoom {
                    let session = AVAudioSession.sharedInstance()
                    if session.preferredSampleRate != 48_000 { try? session.setPreferredSampleRate(48_000) }
                    if self.channels.stereo { self.stereoMic.selectIfSupported(session) }
                    else { self.stereoMic.reset() }
                }
                #endif
                let publication = try await room.localParticipant.setMicrophone(enabled: enabled)
                #if os(iOS)
                // A full mute stops capture. Preserve the input selection while
                // the user still owns the seat, avoiding two session rebuilds.
                if !enabled && !self.canPublish { self.stereoMic.reset() }
                #endif
                self.music.captureRouteDidChange()
                if enabled {
                    guard let publication, !publication.isMuted else { throw URLError(.cannotConnectToHost) }
                    self.publishedOnConnection = true
                    await publication.track?.set(reportStatistics: true)
                    #if os(iOS)
                    let session = AVAudioSession.sharedInstance()
                    if self.channels.stereo { self.stereoMic.selectIfSupported(session) }
                    if self.isVoiceRoom, session.currentRoute.inputs.contains(where: { $0.portType == .bluetoothHFP }),
                       let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                        // Keep media output on supported Bluetooth headsets without using their narrowband mic.
                        try? session.setPreferredInput(builtIn)
                    }
                    #endif
                    if self.room !== room || !self.micWanted || !self.canPublish || self.mayPublish?() == false {
                        try await publication.mute()
                    } else if self.micRequest == request {
                        self.refreshCapture()
                    }
                }
            } catch {
                guard self.room === room, self.micRequest == request else { return }
                self.micWanted = false
                self.music.reset()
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

    /// Called only after the host has received a seat decision. An idle
    /// publisher can miss a permission update without discovering it until
    /// the first unmute. Never open the microphone during reconciliation.
    public func reconcileSeatPermission(_ granted: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.reconcileSeatPermission(granted) }
            return
        }
        #if os(iOS)
        if !granted { stereoMic.reset() }
        #endif
        let sync = UUID()
        seatSyncID = sync
        guard isVoiceRoom, joined, !micWanted, gateway != nil, let current = room else { return }
        let request = micRequest
        Task { @MainActor [weak self, weak current] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, let current, self.room === current, self.joined,
                  self.micRequest == request, self.seatSyncID == sync, !self.micWanted,
                  self.canPublish != granted else { return }
            let previous = self.micTask
            self.micTask = Task { @MainActor [weak self, weak current] in
                await previous?.value
                guard let self, let current, self.room === current, self.joined,
                      self.micRequest == request, self.seatSyncID == sync,
                      !self.micWanted, self.canPublish != granted else { return }
                do {
                    try await self.recoverPublisher(from: current, request: request, stalled: false,
                                                    idleSeat: (sync, granted))
                } catch {
                    guard self.micRequest == request, self.seatSyncID == sync,
                          !(error is CancellationError) else { return }
                    self.onMicrophoneFailure?(error.localizedDescription)
                }
            }
        }
    }

    // A host can use the transport directly, without CatRTCEngineManager.
    // Serialize migration with seat updates. A later mute/down operation wins.
    @MainActor
    private func migrateDirect(_ previous: Room, invalidated: Int64?) {
        guard !migrating, joined, room === previous, gateway != nil else { return }
        migrating = true
        music.setTrackEnabled(false)
        let prior = micTask
        let request = UUID()
        micRequest = request
        let generation = call.id
        micTask = Task { @MainActor [weak self] in
            await prior?.value
            guard let self, self.call.id == generation, self.joined, self.migrating else { return }
            defer { if self.call.id == generation { self.migrating = false } }
            guard self.room === previous else { return }
            do {
                if previous.connectionState == .connected && previous.localParticipant.isMicrophoneEnabled() {
                    _ = try await previous.localParticipant.setMicrophone(enabled: false)
                }
                try await self.recoverPublisher(from: previous, request: request, stalled: false,
                                                direct: true, invalidated: invalidated)
                guard self.call.id == generation, self.joined, self.room !== previous,
                      self.micRequest == request, self.micWanted else { return }
                guard self.canPublish, self.mayPublish?() != false else {
                    self.micWanted = false
                    self.onMicrophoneFailure?("迁移后无麦位授权")
                    return
                }
                self.queueMicrophone(true, restart: false)
            } catch {
                guard self.room === previous, self.joined, self.call.id == generation else { return }
                self.joined = false
                self.stopTelemetry(finishing: false)
                await previous.disconnect()
                guard self.room === previous else { return }
                self.releaseMusic()
                self.room = nil
                self.eventSink?.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed,
                                                               detail: "Media route unavailable")
            }
        }
    }

    static func recoveryURL(primary: String, previous: String, backup: String?, sameRoute: Bool) -> String {
        guard var next = URLComponents(string: primary), let host = next.host,
              ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) else {
            return sameRoute && previous == backup ? previous : primary
        }
        // Keke rewrites only the loopback host for a physical device. A
        // replacement SFU may have a different port even in local clusters.
        if let priorHost = URLComponents(string: previous)?.host { next.host = priorHost }
        return next.string ?? primary
    }

    // The SFU can have a grant while the local participant still has its
    // audience permissions. Re-read the authoritative seat without writing it.
    @MainActor
    private func recoverPublisher(from previous: Room, request: UUID, stalled: Bool,
                                  idleSeat: (id: UUID, granted: Bool)? = nil,
                                  direct: Bool = false, invalidated: Int64? = nil) async throws {
        guard let gateway, let id = sessionIdentity, let oldURL = connectedURL ?? previous.url else { throw URLError(.badURL) }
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
        guard room === previous, joined, (direct || micRequest == request), cfg.provider == .catrtc,
              cfg.uid == id.uid, cfg.roomId == id.room, !cfg.token.isEmpty else { throw CancellationError() }
        guard routeVersion.map({ (cfg.routeVersion ?? -1) >= $0 }) ?? true,
              let primary = cfg.wsUrl, !primary.isEmpty else { throw URLError(.badServerResponse) }
        let url = Self.recoveryURL(primary: primary, previous: oldURL, backup: cfg.backupWsUrl,
                                   sameRoute: cfg.routeVersion == routeVersion)
        if direct {
            if let invalidated, (cfg.routeVersion ?? 0) <= invalidated { throw URLError(.badServerResponse) }
        } else if let idleSeat {
            guard !micWanted, seatSyncID == idleSeat.id, canPublish != idleSeat.granted else { return }
        } else {
            guard micWanted, mayPublish?() != false else { throw CancellationError() }
            if !stalled && !publisherRevoked && canPublish { return }
        }
        guard (cfg.encryptionKey != nil) == encrypted else { throw URLError(.badServerResponse) }
        let key = try cfg.encryptionKey.map { passphrase -> CatFrameCryptor in
            guard !passphrase.isEmpty, let salt = cfg.encryptionSalt else { throw URLError(.badServerResponse) }
            return try CatFrameCryptor(passphrase: passphrase, salt: salt)
        }
        let replacement = makeRoom(profile: cfg.audioProfile, cryptor: key, stereoSupported: cfg.stereoSupported)
        grantedForMicRequest = false
        room = replacement
        startAudioFeedback()
        publishedOnConnection = false
        publisherRevoked = false
        await previous.disconnect()
        guard room === replacement else { return }
        do {
            try await replacement.connect(url: url, token: cfg.token)
            guard room === replacement, replacement.connectionState == .connected,
                  replacement.name == cfg.signalRoom, replacement.localParticipant.identity?.stringValue == id.uid else {
                throw URLError(.badServerResponse)
            }
            call.connected()
            connectedURL = url
            routeVersion = cfg.routeVersion
            profile = cfg.audioProfile
            token = cfg.token
            meters.sync(replacement, preferences: listening, reapply: true)
        } catch {
            guard room === replacement else { return }
            joined = false
            music.reset()
            stopTelemetry(finishing: false)
            await replacement.disconnect()
            guard room === replacement else { return }
            releaseMusic()
            room = nil
            eventSink?.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed,
                                                        detail: "CatRTC media recovery failed")
            throw error
        }
    }

    // Adaptation runs even for clients that don't configure telemetry uploads.
    private func startAudioFeedback() {
        reporter = CatMediaStatistics()
        feedback.start { [weak self] waitForFresh in
            self?.report("stats", waitForFresh: waitForFresh) ?? .complete
        }
    }

    public func startTelemetry(gateway: CatGatewayClient,
                               activity: @escaping () -> (broadcaster: Bool, bgm: Bool)) {
        guard joined, self.gateway == nil else { return }
        self.gateway = gateway
        self.activity = activity
        report(call.attachmentEvent)
    }

    @discardableResult
    private func report(_ event: String, waitForFresh: Bool = false) -> CatFeedbackTimer.Step {
        guard let room, room.connectionState == .connected, let reporter else { return .complete }
        if event == "stats" { refreshCapture() }
        let status = activity?()
        guard self.room === room, self.reporter === reporter else { return .complete }
        guard var snapshot = reporter.sample(room: room, logicalRoom: sessionIdentity?.room, profile: profile, event: event,
                                             broadcaster: status?.broadcaster ?? false,
                                             bgm: music.mixingMusic || status?.bgm == true,
                                             waitForFresh: waitForFresh) else { return .retry }
        guard gateway != nil else { return .complete }
        meters.sync(room, preferences: listening)
        let tracks = meters.take(listening)
        if isVoiceRoom { snapshot.soundCardMode = captureSettings.mode.rawValue }
        snapshot.participantSID = room.localParticipant.sid?.stringValue
        music.measure(&snapshot, publishing: canPublish && isPublishing)
        snapshot.requestedChannels = channels.requested
        snapshot.channelFallback = channels.fallback(observed: snapshot.txChannels)
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if tracks.contains(where: { $0.decodedFrames > 0 }), !session.currentRoute.outputs.isEmpty,
           (1...2).contains(session.outputNumberOfChannels) {
            snapshot.playoutChannels = session.outputNumberOfChannels
        }
        #endif
        if !tracks.isEmpty { snapshot.remoteAudio = Array(tracks.prefix(64)) }
        enqueue(snapshot)
        for track in tracks { onRemoteAudioSample?(track) }
        guard isVoiceRoom, profile != .voiceChat, !recovering, micWanted,
              grantedForMicRequest, canPublish, isPublishing, mayPublish?() != false else {
            uplinkWatch = CatUplinkWatch()
            return .complete
        }
        if uplinkWatch.stalled(kbps: snapshot.txBitrateKbps, level: snapshot.audioLevel) {
            queueMicrophone(true, restart: true)
        }
        return .complete
    }

    private func enqueue(_ snapshot: CatGatewayTelemetryRequest) {
        guard let gateway else { return }
        var snapshot = snapshot
        call.observe(meters.firstPCM)
        call.stamp(&snapshot)
        if let name = gateway.telemetryCarrier, name.utf8.count <= 48 { snapshot.carrier = name }
        let generation = call.id
        let issued = routeVersion
        call.delivery.submit(snapshot, destination: .init(gateway: gateway, token: token), send: { [token] sample in
            await gateway.sendTelemetry(sample, token: token)
        }, onRejoin: { [weak self, weak room, token] in
            guard let self, let room, self.joined, self.room === room, self.token == token,
                  self.call.id == generation, self.routeVersion == issued else { return }
            if let invalidate = self.onRouteInvalidated { invalidate(issued ?? 0) }
            else if self.isVoiceRoom { self.migrateDirect(room, invalidated: issued ?? 0) }
        })
    }

    private func stopTelemetry(finishing: Bool = true, leaving: Room? = nil) {
        call.observe(meters.firstPCM)
        meters.clear()
        feedback.stop()
        if finishing, let id = sessionIdentity, reporter != nil {
            var sample = CatGatewayTelemetryRequest(roomId: id.room, uid: id.uid, event: "leave")
            sample.participantSID = (leaving ?? room)?.localParticipant.sid?.stringValue
            enqueue(sample)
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
        deliver(room) {
            $0.call.connected()
            $0.meters.sync(room, preferences: $0.listening, reapply: true)
        }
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
        } else {
            let track = trackPublication.track as? RemoteAudioTrack
            deliver(room) { session in
                if let track {
                    session.meters.setPublicationMuted(muted, publication: trackPublication, track: track)
                }
                if let uid = UInt(id) {
                    session.eventSink?.signalDidObserveRemoteMute(uid: uid, muted: muted)
                }
            }
        }
    }

    public func room(_ room: Room, participant: Participant, didUpdatePermissions permissions: ParticipantPermissions) {
        guard participant === room.localParticipant, !permissions.canPublish else { return }
        deliver(room) { session in
            #if os(iOS)
            session.stereoMic.reset()
            #endif
            if session.publishedOnConnection { session.publisherRevoked = true }
            if session.publishedOnConnection && !session.canPublish { session.music.reset() }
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
            if session.isVoiceRoom && session.onRouteInvalidated == nil && session.gateway != nil {
                Task { @MainActor in session.migrateDirect(room, invalidated: nil) }
                return
            }
            if let id = session.sessionIdentity {
                session.retryListening = (id.room, id.uid, session.listening)
            }
            session.releaseMusic()
            session.joined = false
            session.stopTelemetry(finishing: false)
            session.eventSink?.signalDidDisconnectUnexpectedly(code: CatErrorCode.iceMediaFailed,
                detail: error?.localizedDescription ?? "LiveKit disconnected")
        }
    }

    deinit {
        #if os(iOS)
        if let captureObserver { NotificationCenter.default.removeObserver(captureObserver) }
        #endif
        stopTelemetry()
    }
}

@available(*, deprecated, renamed: "CatLiveKitTransport")
public typealias CatLiveKitWebSocketTransport = CatLiveKitTransport
