// CatRTCEngineManager.swift
// CatRTCKit 核心管理器与双引擎透明路由器 (QYGRtcEngineRouter 底座)。
// 100% 延续 keke-iOS (QYGAgoraManager / QYGRoomBaseRTC) 的主线程状态机、独立生命周期销毁队列与 60s 麦位续期双保险。

import Foundation
#if os(iOS)
import UIKit
#endif

/// 与宿主工程 keke-iOS 中的 QYGRoomAudioPublishingState 1:1 对齐的客户端 60s 麦位发布双保险状态机。
public struct CatRoomAudioPublishingState: Sendable {
    public static let confirmationTimeout: TimeInterval = 60

    public let roomId: String
    public let uid: String
    public let sessionId: UUID
    public let startedAt: TimeInterval
    public private(set) var heartbeatAt: TimeInterval
    public private(set) var micListAt: TimeInterval
    public private(set) var isOnMic: Bool
    public private(set) var suspendedAt: TimeInterval?
    private var recoveryHeartbeatAt: TimeInterval?

    public init(roomId: String, uid: String, sessionId: UUID, isOnMic: Bool, now: TimeInterval) {
        self.roomId = roomId
        self.uid = uid
        self.sessionId = sessionId
        self.startedAt = now
        self.heartbeatAt = now
        self.micListAt = now
        self.isOnMic = isOnMic
    }

    public mutating func expire(at now: TimeInterval) {
        if suspendedAt == nil && (now - heartbeatAt >= Self.confirmationTimeout || now - micListAt >= Self.confirmationTimeout) {
            suspendedAt = min(heartbeatAt, micListAt) + Self.confirmationTimeout
            recoveryHeartbeatAt = nil
        }
    }

    public func canPublish(at now: TimeInterval) -> Bool {
        isOnMic && suspendedAt == nil && now - heartbeatAt < Self.confirmationTimeout && now - micListAt < Self.confirmationTimeout
    }

    public mutating func confirmHeartbeat(requestedAt: TimeInterval, now: TimeInterval) -> Bool {
        expire(at: now)
        guard requestedAt >= startedAt, requestedAt >= heartbeatAt, now - requestedAt < Self.confirmationTimeout else { return false }
        heartbeatAt = requestedAt
        guard let suspendedAt, requestedAt >= suspendedAt else { return false }
        if recoveryHeartbeatAt == nil { recoveryHeartbeatAt = now }
        return true
    }

    public func canAcceptMicList(requestedAt: TimeInterval, now: TimeInterval) -> Bool {
        requestedAt >= startedAt && requestedAt >= micListAt && now - requestedAt < Self.confirmationTimeout
    }

    @discardableResult
    public mutating func confirmMicList(isOnMic: Bool, requestedAt: TimeInterval, now: TimeInterval, isSnapshot: Bool) -> Bool {
        expire(at: now)
        guard canAcceptMicList(requestedAt: requestedAt, now: now) else { return false }
        micListAt = requestedAt
        self.isOnMic = isOnMic
        if isSnapshot, let recoveryHeartbeatAt, requestedAt >= recoveryHeartbeatAt {
            suspendedAt = nil
            self.recoveryHeartbeatAt = nil
        }
        return true
    }
}

/// 底层 WebRTC / LiveKit 信令与媒体传输驱动抽象。
public protocol CatRTCTransportDriver: AnyObject {
    func connect(url: String, token: String, profile: CatAudioProfile, cryptor: CatFrameCryptor?) async throws
    func disconnectSync()
    func setMicrophonePublishEnabled(_ enabled: Bool)
    func updateToken(_ token: String)
}

/// 内存回环信令传输驱动（供离线单元测试或无服务端独立音频测试使用；真实联网使用 CatLiveKitTransport）。
public final class CatLoopbackTransportDriver: CatRTCTransportDriver {
    public private(set) var connectedURL: String?
    public private(set) var isPublishingMic: Bool = false

    public init() {}

    public func connect(url: String, token: String, profile: CatAudioProfile, cryptor: CatFrameCryptor?) async throws {
        guard !url.isEmpty, !token.isEmpty else {
            throw NSError(domain: "CatRTCTransport", code: CatErrorCode.wsSignalTimeout)
        }
        self.connectedURL = url
    }

    public func disconnectSync() {
        self.connectedURL = nil
        self.isPublishingMic = false
    }

    public func setMicrophonePublishEnabled(_ enabled: Bool) {
        self.isPublishingMic = enabled
    }

    public func updateToken(_ token: String) {}
}

public final class CatRTCEngineManager: CatRTCEngineProtocol, CatSignalEventSink {
    public weak var delegate: CatRTCEventDelegate?

    /// 独立串行生命周期销毁与音频中断恢复队列（绝不阻塞主线程 UI，对齐 kb/05 第一节第 1 部分）
    private let lifecycleQueue = DispatchQueue(label: "com.keke.catrtc.lifecycle", qos: .userInitiated)
    private let transport: CatRTCTransportDriver
    private let gatewayClient: CatGatewayClient?
    private let tokenExpiryMonitor = CatTokenExpiryMonitor()

    public let audioEngine = CatAudioEngine()
    private let liveEffects = CatRoomEffects()
    public var mixer: CatDualTrackMixer { audioEngine.mixer }
    public let sessionRouter = CatAudioSessionRouter()

    public private(set) var currentChannelId: String = ""
    public private(set) var currentUid: String = ""
    public private(set) var currentProfile: CatAudioProfile = .musicStereo
    public private(set) var isAIEchoCancellationEnabled: Bool = false

    /// 当连续 2 次连接/重连失败且 `/v2/rtc/fallback` 返回新声网会话时自动回调路由器执行热切。
    public var onRoomRouteChanged: ((CatRoomRoute) -> Void)?
    private var routeCheck: Task<Void, Never>?
    public var onServerTriggeredAgoraFallback: ((CatRTCSessionConfig) -> Void)?

    private var connectionID = UUID()
    private var connectionTask: Task<Void, Never>?
    private var currentToken = ""
    private var microphoneWanted = false
    private var voiceOnlyMuted = false
    private var reconnecting = false
    private var communication = false
    private var quality = CatCallQuality()
    private var latestRouteVersion: Int64?
    private var activeSessionConfig: CatRTCSessionConfig?
    private var frameCryptor: CatFrameCryptor?
    private var roomPublishingState: CatRoomAudioPublishingState?
    private var isRoomBroadcaster: Bool = false
    private var isConnected: Bool = false
    private var consecutiveConnectFailures: Int = 0
    private var teardownToken: UUID?
    private var volumeReportTimer: DispatchSourceTimer?
    private var remoteSpeakersCache: [(uid: String, volume0To255: Int)] = []

    public init(
        transport: CatRTCTransportDriver = CatLiveKitTransport(),
        gatewayClient: CatGatewayClient? = nil
    ) {
        self.transport = transport
        self.gatewayClient = gatewayClient
        if let wsTransport = transport as? CatLiveKitTransport {
            wsTransport.eventSink = self
            wsTransport.mayPublish = { [weak self] in self?.canSendLocalAudio == true && self?.microphoneWanted == true }
            wsTransport.onMicrophoneFailure = { [weak self] message in
                self?.microphoneWanted = false
                self?.mixer.setMicMuted(true)
                self?.delegate?.catRtcDidOccurFatalError(code: CatErrorCode.audioDeviceBusy, message: message)
            }
        }
        setupInterruptionCallbacks()
    }

    // MARK: - 宿主 keke-iOS 60s 麦位发布租约双保险兼容接口

    public func beginRoomAudioPublishing(roomId: String, uid: String, sessionId: UUID, isOnMic: Bool) {
        if isRoomBroadcaster || microphoneWanted { _ = stopLocalAudioPublishing() }
        roomPublishingState = CatRoomAudioPublishingState(
            roomId: roomId,
            uid: uid,
            sessionId: sessionId,
            isOnMic: isOnMic,
            now: ProcessInfo.processInfo.systemUptime
        )
        isRoomBroadcaster = false
    }

    public func isCurrentRoomAudioSession(roomId: String, uid: String, sessionId: UUID) -> Bool {
        guard let state = roomPublishingState else { return false }
        return state.roomId == roomId && state.sessionId == sessionId && state.uid == uid
    }

    public var canPublishRoomAudio: Bool {
        guard teardownToken == nil else { return false }
        guard let state = roomPublishingState else { return true }
        return currentChannelId == state.roomId && currentUid == state.uid &&
            state.canPublish(at: ProcessInfo.processInfo.systemUptime)
    }

    private var canSendLocalAudio: Bool {
        isRoomBroadcaster && canPublishRoomAudio
    }

    public func checkAndExpireRoomPublishing(roomId: String, uid: String, sessionId: UUID) -> Bool {
        guard isCurrentRoomAudioSession(roomId: roomId, uid: uid, sessionId: sessionId) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        roomPublishingState?.expire(at: now)
        let expired = roomPublishingState?.suspendedAt != nil
        if expired && isRoomBroadcaster {
            _ = stopLocalAudioPublishing()
        }
        return expired
    }

    public func confirmRoomHeartbeat(roomId: String, uid: String, sessionId: UUID, requestedAt: TimeInterval) -> Bool {
        guard isCurrentRoomAudioSession(roomId: roomId, uid: uid, sessionId: sessionId) else { return false }
        let accepted = roomPublishingState?.confirmHeartbeat(requestedAt: requestedAt, now: ProcessInfo.processInfo.systemUptime) ?? false
        if isRoomBroadcaster && !canPublishRoomAudio { _ = stopLocalAudioPublishing() }
        return accepted
    }

    public func confirmRoomMicList(roomId: String, uid: String, sessionId: UUID, isOnMic: Bool, requestedAt: TimeInterval, isSnapshot: Bool) -> Bool {
        guard isCurrentRoomAudioSession(roomId: roomId, uid: uid, sessionId: sessionId) else { return false }
        let accepted = roomPublishingState?.confirmMicList(isOnMic: isOnMic, requestedAt: requestedAt, now: ProcessInfo.processInfo.systemUptime, isSnapshot: isSnapshot) ?? false
        if isRoomBroadcaster && !canPublishRoomAudio { _ = stopLocalAudioPublishing() }
        return accepted
    }

    @discardableResult
    public func setAIEchoCancellationEnabled(_ enabled: Bool) -> Bool {
        guard !enabled || currentProfile != .studioDirect, teardownToken == nil else {
            return false
        }
        isAIEchoCancellationEnabled = enabled
        return true
    }

    // MARK: - CatRTCEngineProtocol 实现

    /// Exchange the host's short-lived ticket and join the logical room in media mode.
    @MainActor
    public func joinRoom(roomID: String, completion: @escaping (Int) -> Void) {
        guard let gatewayClient, gatewayClient.appID != nil, activeSessionConfig == nil,
              teardownToken == nil else { completion(CatErrorCode.engineUninitialized); return }
        let attempt = UUID()
        connectionID = attempt
        Task { @MainActor [weak self] in
            do {
                let config = try await gatewayClient.fetchJoinSession(roomID: roomID)
                guard let self, self.connectionID == attempt else {
                    completion(CatErrorCode.routeSuperseded)
                    return
                }
                self.joinRoomAudio(config: config, completion: completion)
            } catch {
                completion(CatErrorCode.tokenExpired)
            }
        }
    }

    /// Use this in catRtcTokenPrivilegeWillExpire. A departed or replaced session stays closed.
    @MainActor
    public func renewToken() async throws {
        guard let gatewayClient, gatewayClient.appID != nil, let previous = activeSessionConfig,
              isConnected, !reconnecting else { throw URLError(.notConnectedToInternet) }
        let attempt = connectionID
        let token = currentToken
        let fresh = try await gatewayClient.fetchJoinSession(uid: previous.uid, request: rejoinRequest(previous))
        guard attempt == connectionID, currentToken == token, isConnected, !reconnecting,
              previous.routeVersion == fresh.routeVersion, previous.mediaRoomID == fresh.mediaRoomID,
              previous.matchesMediaToken(fresh.token) else { throw URLError(.cancelled) }
        refreshAuthInfo(token: fresh.token)
    }

    public func joinAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        joinInternal(config: config, is1v1Communication: true, completion: completion)
    }

    public func joinRoomAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        joinInternal(config: config, is1v1Communication: false, completion: completion)
    }

    public func refreshAuthInfo(token: String) {
        guard !token.isEmpty, activeSessionConfig?.matchesMediaToken(token) != false else { return }
        currentToken = token
        transport.updateToken(token)
        scheduleTokenExpiryReminder(token: token)
    }

    public func leaveChannel(completion: (() -> Void)?) {
        let token = UUID()
        teardownToken = token
        connectionID = UUID()
        connectionTask?.cancel()
        connectionTask = nil
        currentToken = ""
        routeCheck?.cancel()
        routeCheck = nil
        activeSessionConfig = nil
        latestRouteVersion = nil
        reconnecting = false
        voiceOnlyMuted = false
        frameCryptor = nil
        microphoneWanted = false
        mixer.setMicMuted(true)
        transport.setMicrophonePublishEnabled(false)
        isConnected = false
        isRoomBroadcaster = false
        roomPublishingState = nil
        consecutiveConnectFailures = 0
        remoteSpeakersCache.removeAll()
        tokenExpiryMonitor.cancel()
        stopVolumeReportTimer()
        _ = audioEngine.bgmDecoder.stop()
        audioEngine.effectPool.stopAll()
        liveEffects.stopAll()
        currentChannelId = ""

        Task { @MainActor in
            if let live = transport as? CatLiveKitTransport {
                await live.disconnect()
            } else {
                transport.disconnectSync()
            }
            if teardownToken == token { teardownToken = nil }
            completion?()
        }
    }

    public func setRoleType(_ role: CatRoleType, completion: @escaping (Bool) -> Void) {
        guard isConnected, teardownToken == nil else {
            completion(false)
            return
        }
        if role == .broadcaster {
            guard canPublishRoomAudio else {
                _ = stopLocalAudioPublishing()
                completion(false)
                return
            }
            isRoomBroadcaster = true
            if microphoneWanted { transport.setMicrophonePublishEnabled(true) }
            completion(true)
        } else {
            completion(stopLocalAudioPublishing())
        }
    }

    @discardableResult
    public func setAudioProfile(_ profile: CatAudioProfile) -> Bool {
        guard teardownToken == nil else { return false }
        currentProfile = profile
        if profile == .studioDirect {
            isAIEchoCancellationEnabled = false
        }
        let policy = activeSessionConfig?.device3APolicy ?? CatDevice3APolicy()
        audioEngine.configure(profile: profile, aiNsLevel: policy.aiNsLevel)
        guard !(transport is CatLiveKitTransport) else { return true }
        sessionRouter.configure(
            profile: profile,
            aecPolicyMode: policy.aecMode,
            preferSpeakerphone: true
        )
        return true
    }

    @discardableResult public func setSoundCardMode(_ mode: String) -> Bool {
        guard teardownToken == nil else { return false }
        return (transport as? CatLiveKitTransport)?.setSoundCardMode(mode) ?? false
    }

    @discardableResult public func setAudio3A(aec: Bool, ans: Bool, agc: Bool) -> Bool {
        guard teardownToken == nil else { return false }
        return (transport as? CatLiveKitTransport)?.setAudio3A(aec: aec, ans: ans, agc: agc) ?? false
    }

    @discardableResult public func setMusicStereoEnabled(_ enabled: Bool) -> Bool {
        guard activeSessionConfig == nil, !isConnected else { return false }
        return (transport as? CatLiveKitTransport)?.setMusicStereoEnabled(enabled) ?? false
    }

    private var liveMusic: CatMusicSession? { (transport as? CatLiveKitTransport)?.music }
    public func setVoiceEffect(_ value: CatVoiceEffect) { liveMusic?.setVoiceEffect(value) }
    public func setReverb(_ value: CatReverb) { liveMusic?.setReverb(value) }
    public func setInEarMonitoringVolume(_ value: Int) { liveMusic?.setInEarMonitoringVolume(value) }
    @discardableResult public func enableInEarMonitoring(_ enabled: Bool) -> Bool {
        liveMusic?.enableInEarMonitoring(enabled) ?? false
    }

    public func setMuteLocalAudioStream(_ mute: Bool) {
        guard isConnected else { return }
        microphoneWanted = !mute && canSendLocalAudio
        voiceOnlyMuted = false
        mixer.setMicMuted(!microphoneWanted)
        if microphoneWanted && reconnecting { return }
        transport.setMicrophonePublishEnabled(microphoneWanted)
        if microphoneWanted { liveMusic?.muteVoice(false) }
    }

    @discardableResult
    public func setMuteLocalMicIgnoreMusic(_ mute: Bool) -> Int32 {
        guard isConnected else { return Int32(CatErrorCode.engineUninitialized) }
        guard canSendLocalAudio, microphoneWanted else { return Int32(CatErrorCode.publishUnauthorized) }
        if reconnecting {
            guard mute else { return Int32(CatErrorCode.publishUnauthorized) }
            setMuteLocalAudioStream(true)
            return 0
        }
        if let live = transport as? CatLiveKitTransport {
            let result = live.setMuteLocalMicIgnoreMusic(mute)
            guard result == 0 else { return result }
        } else {
            mixer.setMicMuted(mute)
        }
        voiceOnlyMuted = mute
        return 0
    }

    public var onRemoteAudioSample: ((CatRemoteAudioSample) -> Void)? {
        get { (transport as? CatLiveKitTransport)?.onRemoteAudioSample }
        set { (transport as? CatLiveKitTransport)?.onRemoteAudioSample = newValue }
    }

    @discardableResult
    public func setMuteRemoteAudioStream(uid: String, mute: Bool) -> Bool {
        (transport as? CatLiveKitTransport)?.setMuteRemoteAudioStream(uid: uid, mute: mute) ?? false
    }

    @discardableResult
    public func setRemoteUserVolume(uid: String, volume: Int) -> Bool {
        (transport as? CatLiveKitTransport)?.setRemoteUserVolume(uid: uid, volume: volume) ?? false
    }

    public func setMuteAllRemoteAudioStreams(_ mute: Bool) {
        mixer.setRemoteMuted(mute)
        (transport as? CatLiveKitTransport)?.setRemoteMuted(mute)
    }

    public func changeSpeaker(isSpeaker: Bool) {
        if let live = transport as? CatLiveKitTransport {
            live.preferSpeaker(isSpeaker)
        } else {
            sessionRouter.setPreferSpeakerphone(isSpeaker)
        }
    }

    // MARK: - 双轨分离伴奏混音 (真实 AVAudioFile + AVAudioConverter 48kHz 立体声解码，绕过 3A)

    public func startMonitoring(_ callBack: ((CatBackgroundPlayingState, String?, Any?) -> Void)?) {
        liveMusic?.onStateChanged = callBack
        audioEngine.bgmDecoder.onStateChanged = callBack
    }

    public func playBackgroundMusic(_ urlString: String, playMode: Int, callBack: ((Int32, Any?) -> Void)?) {
        guard canSendLocalAudio else {
            callBack?(Int32(CatErrorCode.publishUnauthorized), nil)
            return
        }
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = liveMusic?.start(urlString, loops: playMode) ?? audioEngine.bgmDecoder.start(urlOrPath: urlString, loopMode: playMode)
        callBack?(code, nil)
    }

    public func stopAudioMixing(_ callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected || audioEngine.bgmDecoder.isActive else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = liveMusic?.stop() ?? audioEngine.bgmDecoder.stop()
        callBack?(code, nil)
    }

    public func pauseAudioMixing(_ callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = liveMusic?.pause() ?? audioEngine.bgmDecoder.pause()
        callBack?(code, nil)
    }

    public func resumeAudioMixing(_ callBack: ((Int32, Any?) -> Void)?) {
        guard canSendLocalAudio else {
            callBack?(Int32(CatErrorCode.publishUnauthorized), nil)
            return
        }
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = liveMusic?.resume() ?? audioEngine.bgmDecoder.resume()
        callBack?(code, nil)
    }

    public func adjustAudioMixingVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        liveMusic?.setPlayoutVolume(volume)
        mixer.setBGMPlayoutVolume(volume)
        liveMusic?.setPublishVolume(volume)
        mixer.setBGMPublishVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func adjustAudioMixingPlayoutVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        liveMusic?.setPlayoutVolume(volume)
        mixer.setBGMPlayoutVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func adjustAudioMixingPublishVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        liveMusic?.setPublishVolume(volume)
        mixer.setBGMPublishVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func getAudioMixingCurrentPosition(_ callBack: ((Int32, Int) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), 0)
            return
        }
        let posMs = liveMusic?.currentPositionMs ?? audioEngine.bgmDecoder.currentPositionMs()
        callBack?(Int32(CatErrorCode.ok), posMs)
    }

    public func setAudioMixingPosition(_ posMs: Int, callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = liveMusic?.seek(posMs) ?? audioEngine.bgmDecoder.seek(positionMs: posMs)
        callBack?(code, nil)
    }

    // MARK: - 本地小游戏音效 (SudGIP 独立本地监听音轨, publish=false)

    @discardableResult
    public func playEffect(key: String, filePath: String, loops: Int, volume: Int) -> Bool {
        guard isConnected else { return false }
        if transport is CatLiveKitTransport {
            return liveEffects.play(key: key, path: filePath, loops: loops, volume: volume)
        }
        return audioEngine.effectPool.playEffect(key: key, filePath: filePath, loops: loops, volume: volume)
    }

    public func setEffectVolume(key: String, volume: Int) {
        if transport is CatLiveKitTransport { liveEffects.setVolume(key, volume); return }
        audioEngine.effectPool.setVolume(key: key, volume: volume)
    }

    public func stopEffect(key: String) {
        if transport is CatLiveKitTransport { liveEffects.stop(key); return }
        audioEngine.effectPool.stopEffect(key: key)
    }

    // MARK: - CatSignalEventSink 回调处理

    public func signalDidObserveRemoteJoin(uid: String) {
        delegate?.catRtcDidRemoteUserJoined(uid: uid)
    }

    public func signalDidObserveRemoteLeave(uid: String, reason: Int) {
        delegate?.catRtcDidRemoteUserLeft(uid: uid, reason: reason)
    }

    public func signalDidObserveRemoteMute(uid: UInt, muted: Bool) {
        delegate?.catRtcDidRemoteAudioMuted(uid: uid, muted: muted)
    }

    public func signalDidObserveSpeakers(_ speakers: [(uid: String, volume0To255: Int)]) {
        remoteSpeakersCache = speakers
    }

    public func signalDidDisconnectUnexpectedly(code: Int, detail: String) {
        recover(code: code, detail: detail, invalidated: nil)
    }

    func recover(code: Int, detail: String, invalidated: Int64?) {
        guard isConnected, teardownToken == nil, !reconnecting, let cfg = activeSessionConfig else { return }
        reconnecting = true
        if invalidated != nil { transport.setMicrophonePublishEnabled(false) }
        routeCheck?.cancel()
        // A full disconnect loses the backing track. Never replace music-only
        // transmission with an open microphone when creating the next room.
        if voiceOnlyMuted { setMuteLocalAudioStream(true) }
        let attempt = connectionID
        connectionTask = Task { @MainActor [weak self] in
            guard let self, self.connectionID == attempt, !Task.isCancelled else { return }
            defer { if self.connectionID == attempt { self.reconnecting = false } }
            do {
                var session = cfg
                var key = self.frameCryptor
                var token = self.currentToken
                if let client = self.gatewayClient, cfg.provider == .catrtc {
                    let fresh = try await client.fetchJoinSession(uid: cfg.uid, request: self.rejoinRequest(cfg))
                    guard self.connectionID == attempt, !Task.isCancelled else { return }
                    let floor = self.latestRouteVersion ?? 0
                    if let invalidated, (fresh.routeVersion ?? 0) <= invalidated {
                        throw URLError(.badServerResponse)
                    }
                    guard fresh.roomId == cfg.roomId, fresh.uid == cfg.uid, !fresh.token.isEmpty,
                          fresh.appID == cfg.appID, fresh.mediaRoomID == cfg.mediaRoomID,
                          (fresh.routeVersion ?? 0) >= floor, fresh.routeVersion.map({ $0 > 0 }) ?? true
                    else { throw URLError(.badServerResponse) }
                    if fresh.provider != .catrtc {
                        guard let version = fresh.routeVersion, version > floor else { throw URLError(.badServerResponse) }
                        self.latestRouteVersion = version
                        _ = self.stopLocalAudioPublishing()
                        self.isConnected = false
                        if let live = self.transport as? CatLiveKitTransport { await live.disconnect() }
                        guard self.connectionID == attempt else { return }
                        self.onRoomRouteChanged?(CatRoomRoute(roomId: cfg.roomId, provider: fresh.provider, routeVersion: version))
                        return
                    }
                    guard fresh.wsUrl?.isEmpty == false,
                          key == nil || fresh.encryptionKey != nil else { throw URLError(.badServerResponse) }
                    key = try fresh.encryptionKey.map { passphrase in
                        guard !passphrase.isEmpty, let salt = fresh.encryptionSalt, !salt.isEmpty else {
                            throw URLError(.badServerResponse)
                        }
                        return try CatFrameCryptor(passphrase: passphrase, salt: salt)
                    }
                    session = fresh
                    token = fresh.token
                }
                try await self.connectWithBackupFallback(
                    sessionConfig: session, primaryURL: session.wsUrl ?? "",
                    backupURL: session.backupWsUrl ?? "",
                    token: token,
                    profile: session.audioProfile,
                    stereoSupported: session.stereoSupported,
                    routeVersion: session.routeVersion,
                    cryptor: key
                )
                guard self.connectionID == attempt, !Task.isCancelled else { return }
                self.activeSessionConfig = session
                self.latestRouteVersion = session.routeVersion ?? self.latestRouteVersion
                self.currentToken = token
                self.frameCryptor = key
                self.currentProfile = session.audioProfile
                self.scheduleTokenExpiryReminder(token: token)
                self.consecutiveConnectFailures = 0
                self.startInspector()
                if self.microphoneWanted && self.canSendLocalAudio {
                    self.transport.setMicrophonePublishEnabled(true)
                }
            } catch {
                guard self.connectionID == attempt, !Task.isCancelled else { return }
                if invalidated != nil, let live = self.transport as? CatLiveKitTransport {
                    await live.disconnect()
                    guard self.connectionID == attempt, !Task.isCancelled else { return }
                }
                await self.handleConnectionFailure(config: cfg, code: code, detail: detail)
            }
        }
    }

    // MARK: - Internal Lifecycle & Timers

    @MainActor
    private func rejoinRequest(_ config: CatRTCSessionConfig) -> CatGatewayTokenRequest {
        #if os(iOS)
        let platform = "ios", model = UIDevice.current.model, system = UIDevice.current.systemVersion
        #else
        let platform = "macos", model = "Mac", system = ProcessInfo.processInfo.operatingSystemVersionString
        #endif
        return CatGatewayTokenRequest(roomId: config.roomId, scene: communication ? "1v1_voice" : "party_voice",
                                      platform: platform, deviceModel: model, osVersion: system,
                                      preferSoundCard: config.audioProfile == .studioDirect)
    }

    private func joinInternal(config: CatRTCSessionConfig, is1v1Communication: Bool, completion: @escaping (Int) -> Void) {
        guard gatewayClient?.owns(config) != false, config.matchesMediaToken(config.token) else {
            completion(CatErrorCode.tokenExpired)
            return
        }
        guard teardownToken == nil else {
            completion(CatErrorCode.engineUninitialized)
            return
        }

        connectionTask?.cancel()
        routeCheck?.cancel()
        reconnecting = false
        voiceOnlyMuted = false
        communication = is1v1Communication
        latestRouteVersion = config.routeVersion
        let attempt = UUID()
        currentToken = config.token
        connectionID = attempt
        let startedUptime = ProcessInfo.processInfo.systemUptime
        quality = CatCallQuality(start: startedUptime)
        activeSessionConfig = config
        currentChannelId = config.roomId
        currentUid = config.uid
        currentProfile = config.audioProfile

        if let encKey = config.encryptionKey, !encKey.isEmpty {
            do { frameCryptor = try CatFrameCryptor(passphrase: encKey, salt: config.encryptionSalt ?? "keke_rtc_salt_v1") }
            catch { completion(CatErrorCode.engineUninitialized); return }
        } else {
            frameCryptor = nil
        }

        audioEngine.configure(profile: config.audioProfile, aiNsLevel: config.device3APolicy.aiNsLevel)
        if let live = transport as? CatLiveKitTransport {
            live.isVoiceRoom = !is1v1Communication
            live.preferSpeaker(!is1v1Communication)
        } else {
            sessionRouter.configure(profile: config.audioProfile, aecPolicyMode: config.device3APolicy.aecMode,
                                    preferSpeakerphone: !is1v1Communication)
        }

        if is1v1Communication {
            isRoomBroadcaster = true
            mixer.setMicMuted(false)
        } else {
            _ = stopLocalAudioPublishing()
        }

        let primaryURL = config.wsUrl ?? ""
        let backupURL = config.backupWsUrl ?? ""
        let cryptor = frameCryptor

        connectionTask = Task { @MainActor [weak self] in
            guard let self, self.connectionID == attempt, !Task.isCancelled else { return }
            do {
                try await self.connectWithBackupFallback(
                    sessionConfig: config, primaryURL: primaryURL,
                    backupURL: backupURL,
                    token: config.token,
                    profile: config.audioProfile,
                    stereoSupported: config.stereoSupported,
                    routeVersion: config.routeVersion,
                    cryptor: cryptor
                )
                let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedUptime) * 1000)
                guard self.connectionID == attempt else { return }
                await MainActor.run {
                    self.isConnected = true
                    self.startInspector()
                    if is1v1Communication { self.setMuteLocalAudioStream(false) }
                    self.consecutiveConnectFailures = 0
                    self.scheduleTokenExpiryReminder(token: config.token)
                    self.startVolumeReportTimer()
                    self.delegate?.catRtcDidJoinRoom(channelId: config.roomId, uid: config.uid, elapsedMs: elapsedMs)
                    completion(CatErrorCode.ok)
                }
            } catch {
                guard self.connectionID == attempt else { return }
                await self.handleConnectionFailure(config: config, code: CatErrorCode.wsSignalTimeout, detail: error.localizedDescription)
                await MainActor.run {
                    completion(CatErrorCode.wsSignalTimeout)
                }
            }
        }
    }

    private func handleConnectionFailure(config: CatRTCSessionConfig, code: Int, detail: String) async {
        let failures: Int = await MainActor.run {
            self.isConnected = false
            self.consecutiveConnectFailures += 1
            self.delegate?.catRtcDidOccurFatalError(code: code, message: detail)
            return self.consecutiveConnectFailures
        }

        // 连续 2 次连接失败 -> 自动调用 POST /v2/rtc/fallback 求降级 (见 kb/01 第三节第 1 部分与 kb/03)
        if failures >= 2, let gw = gatewayClient {
            if let decision = try? await gw.reportConnectionFallback(
                uid: config.uid,
                request: CatGatewayFallbackRequest(roomId: config.roomId, errorCode: code, detail: detail, routeVersion: config.routeVersion)
            ), decision.triggered, let newAgoraSession = decision.newSession {
                await MainActor.run {
                    guard self.activeSessionConfig == config, newAgoraSession.roomId == config.roomId,
                          newAgoraSession.uid == config.uid, newAgoraSession.provider == .agora,
                          config.routeVersion.map({ (decision.routeVersion ?? 0) > $0 &&
                              newAgoraSession.routeVersion == decision.routeVersion }) ?? true else { return }
                    self.onServerTriggeredAgoraFallback?(newAgoraSession)
                }
            }
        }
    }

    private func connectWithBackupFallback(
        sessionConfig: CatRTCSessionConfig, primaryURL: String,
        backupURL: String,
        token: String,
        profile: CatAudioProfile,
        stereoSupported: Bool?,
        routeVersion: Int64?,
        cryptor: CatFrameCryptor?
    ) async throws {
        func connect(_ url: String) async throws {
            if let live = transport as? CatLiveKitTransport {
                live.nextCall = self.quality
                try await live.connect(url: url, token: token, profile: profile, cryptor: cryptor,
                                       stereoSupported: stereoSupported, routeVersion: routeVersion, sessionConfig: sessionConfig)
            } else {
                try await transport.connect(url: url, token: token, profile: profile, cryptor: cryptor)
            }
        }
        do {
            try await connect(primaryURL)
        } catch {
            guard !Task.isCancelled, !backupURL.isEmpty, backupURL != primaryURL else {
                throw error
            }
            try await connect(backupURL)
        }
    }

    private func startInspector() {
        guard let gatewayClient, let live = transport as? CatLiveKitTransport else { return }
        routeCheck?.cancel()
        if let session = activeSessionConfig, let version = session.routeVersion, version > 0, live.isVoiceRoom {
            let generation = connectionID
            routeCheck = Task { @MainActor [weak self] in
                var latest = version
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                    guard self?.connectionID == generation, self?.isConnected == true else { return }
                    guard let result = try? await gatewayClient.fetchRoute(uid: session.uid, roomId: session.roomId),
                          !Task.isCancelled, let self, self.connectionID == generation, self.isConnected,
                          result.routeVersion > latest else { continue }
                    latest = result.routeVersion
                    self.latestRouteVersion = latest
                    if result.provider != session.provider {
                        self.setMuteLocalAudioStream(true)
                        self.onRoomRouteChanged?(result)
                        return
                    }
                }
            }
        }
        let attempt = connectionID
        live.onRouteInvalidated = { [weak self] version in
            guard let self, self.connectionID == attempt else { return }
            self.recover(code: CatErrorCode.iceMediaFailed, detail: "Media route changed", invalidated: version)
        }
        live.startTelemetry(gateway: gatewayClient) { [weak self] in
            (self?.isRoomBroadcaster == true, self?.audioEngine.bgmDecoder.isActive == true)
        }
    }

    private func scheduleTokenExpiryReminder(token: String) {
        tokenExpiryMonitor.schedule(token: token) { [weak self] in
            self?.delegate?.catRtcTokenPrivilegeWillExpire()
        }
    }

    /// 200ms 周期上报麦位说话光圈（`volume > 15` 进入 `speakingUids`，与 keke-iOS `QYGAgoraManager` 第 776 行完全一致！）
    private func startVolumeReportTimer() {
        stopVolumeReportTimer()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.isConnected else { return }
            if self.isRoomBroadcaster && !self.canPublishRoomAudio { _ = self.stopLocalAudioPublishing() }
            var combined = self.remoteSpeakersCache
            if self.isRoomBroadcaster && !(self.transport is CatLiveKitTransport) {
                let localVol = self.audioEngine.currentLocalVolume0To255
                if localVol > 0, !self.currentUid.isEmpty {
                    combined.append((uid: self.currentUid, volume0To255: localVol))
                }
            }

            let speaking = combined.filter { $0.volume0To255 > 15 }.map(\.uid)
            let all = combined.map(\.uid)
            self.delegate?.catRtcDidReportActiveSpeakers(speakingUids: speaking, allUids: all)
        }
        volumeReportTimer = timer
        timer.resume()
    }

    private func stopVolumeReportTimer() {
        volumeReportTimer?.cancel()
        volumeReportTimer = nil
    }

    @discardableResult
    private func stopLocalAudioPublishing() -> Bool {
        isRoomBroadcaster = false
        microphoneWanted = false
        voiceOnlyMuted = false
        mixer.setMicMuted(true)
        transport.setMicrophonePublishEnabled(false)
        liveMusic?.reset()
        if audioEngine.bgmDecoder.isActive {
            _ = audioEngine.bgmDecoder.stop()
        }
        return true
    }

    private func setupInterruptionCallbacks() {
        sessionRouter.onInterruptionBegan = { [weak self] in
            guard let self else { return }
            self.audioEngine.effectPool.setInterruptedPaused(true)
            if self.audioEngine.bgmDecoder.isActive && !self.audioEngine.bgmDecoder.paused {
                _ = self.audioEngine.bgmDecoder.pause()
            }
        }
        sessionRouter.onInterruptionEndedShouldResume = { [weak self] in
            guard let self, self.isConnected, self.teardownToken == nil else { return }
            self.lifecycleQueue.async { [weak self] in
                try? self?.sessionRouter.reactivateSessionSynchronously()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.audioEngine.effectPool.setInterruptedPaused(false)
                    if self.audioEngine.bgmDecoder.isActive && self.audioEngine.bgmDecoder.paused && self.canSendLocalAudio {
                        _ = self.audioEngine.bgmDecoder.resume()
                    }
                }
            }
        }
    }
}

/// 在主线程提交网关签发的会话。IM 只触发路由查询，不能代替网关授权。
public final class CatRTCDualEngineRouter {
    private let catEngine: CatRTCEngineProtocol
    private let agoraEngine: CatRTCEngineProtocol
    private var identity: (room: String, uid: String, app: String?, media: String?)?
    private var version: Int64?
    private var generation = UUID()
    public private(set) var activeProvider: CatRTCProvider = .catrtc

    public init(catEngine: CatRTCEngineProtocol, agoraEngine: CatRTCEngineProtocol) {
        self.catEngine = catEngine
        self.agoraEngine = agoraEngine
    }

    public var currentEngine: CatRTCEngineProtocol {
        activeProvider == .catrtc ? catEngine : agoraEngine
    }

    private func accept(_ session: CatRTCSessionConfig, switching: Bool) -> UUID? {
        let sameRoom = identity?.room == session.roomId && identity?.uid == session.uid &&
            identity?.app == session.appID && identity?.media == session.mediaRoomID
        guard !switching || sameRoom, session.routeVersion.map({ $0 > 0 }) ?? true else { return nil }
        if sameRoom, let current = version {
            guard let next = session.routeVersion,
                  next > current || (!switching && next == current && session.provider == activeProvider)
            else { return nil }
        }
        identity = (session.roomId, session.uid, session.appID, session.mediaRoomID)
        version = session.routeVersion
        generation = UUID()
        return generation
    }

    public func joinRoom(with session: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        guard let id = accept(session, switching: false) else {
            return completion(CatErrorCode.routeSuperseded)
        }
        let previous = currentEngine
        let switching = activeProvider != session.provider
        activeProvider = session.provider
        let join = { [weak self] in
            guard let self, self.generation == id else { return completion(CatErrorCode.routeSuperseded) }
            self.currentEngine.joinRoomAudio(config: session) { [weak self] code in
                completion(self?.generation == id ? code : CatErrorCode.routeSuperseded)
            }
        }
        if switching { previous.leaveChannel(completion: join) } else { join() }
    }

    /// 仅接受同房同用户的新版本。旧网关未返回版本时兼容原切换行为。
    public func hotSwitchProvider(to newSession: CatRTCSessionConfig, currentRole: CatRoleType, isMicMuted: Bool, completion: ((Int) -> Void)? = nil) {
        guard let id = accept(newSession, switching: true) else {
            completion?(CatErrorCode.routeSuperseded)
            return
        }
        let oldEngine = currentEngine
        activeProvider = newSession.provider
        let nextEngine = currentEngine

        oldEngine.leaveChannel { [weak self] in
            guard self?.generation == id else { completion?(CatErrorCode.routeSuperseded); return }
            nextEngine.joinRoomAudio(config: newSession) { [weak self] code in
                guard self?.generation == id else { completion?(CatErrorCode.routeSuperseded); return }
                if code == CatErrorCode.ok && currentRole == .broadcaster {
                    nextEngine.setRoleType(.broadcaster) { [weak self] ok in
                        guard self?.generation == id else { completion?(CatErrorCode.routeSuperseded); return }
                        if ok { nextEngine.setMuteLocalAudioStream(isMicMuted) }
                        completion?(ok ? code : CatErrorCode.publishUnauthorized)
                    }
                } else {
                    completion?(code)
                }
            }
        }
    }
}
