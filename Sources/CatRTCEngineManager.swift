// CatRTCEngineManager.swift
// CatRTCKit 核心管理器与双引擎透明路由器 (QYGRtcEngineRouter 底座)。
// 100% 延续 keke-iOS (QYGAgoraManager / QYGRoomBaseRTC) 的主线程状态机、独立生命周期销毁队列与 60s 麦位续期双保险。

import Foundation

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
    public var mixer: CatDualTrackMixer { audioEngine.mixer }
    public let sessionRouter = CatAudioSessionRouter()

    public private(set) var currentChannelId: String = ""
    public private(set) var currentUid: String = ""
    public private(set) var currentProfile: CatAudioProfile = .musicStereo
    public private(set) var isAIEchoCancellationEnabled: Bool = false

    /// 当连续 2 次连接/重连失败且 `/v2/rtc/fallback` 返回新声网会话时自动回调路由器执行热切。
    public var onServerTriggeredAgoraFallback: ((CatRTCSessionConfig) -> Void)?

    private var connectionID = UUID()
    private var connectionTask: Task<Void, Never>?
    private var currentToken = ""
    private var microphoneWanted = false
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
        return currentChannelId == state.roomId && state.canPublish(at: ProcessInfo.processInfo.systemUptime)
    }

    private var canSendLocalAudio: Bool {
        canPublishRoomAudio && (roomPublishingState == nil || isRoomBroadcaster)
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
        return roomPublishingState?.confirmHeartbeat(requestedAt: requestedAt, now: ProcessInfo.processInfo.systemUptime) ?? false
    }

    public func confirmRoomMicList(roomId: String, uid: String, sessionId: UUID, isOnMic: Bool, requestedAt: TimeInterval, isSnapshot: Bool) -> Bool {
        guard isCurrentRoomAudioSession(roomId: roomId, uid: uid, sessionId: sessionId) else { return false }
        return roomPublishingState?.confirmMicList(isOnMic: isOnMic, requestedAt: requestedAt, now: ProcessInfo.processInfo.systemUptime, isSnapshot: isSnapshot) ?? false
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

    public func joinAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        joinInternal(config: config, is1v1Communication: true, completion: completion)
    }

    public func joinRoomAudio(config: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        joinInternal(config: config, is1v1Communication: false, completion: completion)
    }

    public func refreshAuthInfo(token: String) {
        guard !token.isEmpty else { return }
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
        activeSessionConfig = nil
        frameCryptor = nil
        microphoneWanted = false
        mixer.setMicMuted(true)
        isConnected = false
        isRoomBroadcaster = false
        roomPublishingState = nil
        consecutiveConnectFailures = 0
        remoteSpeakersCache.removeAll()
        tokenExpiryMonitor.cancel()
        stopVolumeReportTimer()
        _ = audioEngine.bgmDecoder.stop()
        audioEngine.effectPool.stopAll()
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

    public func setMuteLocalAudioStream(_ mute: Bool) {
        let effectiveMute = mute || !canSendLocalAudio
        _ = setMuteLocalMicIgnoreMusic(effectiveMute)
    }

    @discardableResult
    public func setMuteLocalMicIgnoreMusic(_ mute: Bool) -> Int32 {
        guard isConnected else { return Int32(CatErrorCode.engineUninitialized) }
        let effectiveMute = mute || !canSendLocalAudio
        microphoneWanted = !effectiveMute
        mixer.setMicMuted(effectiveMute)
        transport.setMicrophonePublishEnabled(!effectiveMute)
        return Int32(CatErrorCode.ok)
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
        let code = audioEngine.bgmDecoder.start(urlOrPath: urlString, loopMode: playMode)
        callBack?(code, nil)
    }

    public func stopAudioMixing(_ callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected || audioEngine.bgmDecoder.isActive else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = audioEngine.bgmDecoder.stop()
        callBack?(code, nil)
    }

    public func pauseAudioMixing(_ callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = audioEngine.bgmDecoder.pause()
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
        let code = audioEngine.bgmDecoder.resume()
        callBack?(code, nil)
    }

    public func adjustAudioMixingVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        mixer.setBGMPlayoutVolume(volume)
        mixer.setBGMPublishVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func adjustAudioMixingPlayoutVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        mixer.setBGMPlayoutVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func adjustAudioMixingPublishVolume(_ volume: Int, callBack: ((Int32, Any?) -> Void)?) {
        mixer.setBGMPublishVolume(volume)
        callBack?(Int32(CatErrorCode.ok), nil)
    }

    public func getAudioMixingCurrentPosition(_ callBack: ((Int32, Int) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), 0)
            return
        }
        let posMs = audioEngine.bgmDecoder.currentPositionMs()
        callBack?(Int32(CatErrorCode.ok), posMs)
    }

    public func setAudioMixingPosition(_ posMs: Int, callBack: ((Int32, Any?) -> Void)?) {
        guard isConnected else {
            callBack?(Int32(CatErrorCode.engineUninitialized), nil)
            return
        }
        let code = audioEngine.bgmDecoder.seek(positionMs: posMs)
        callBack?(code, nil)
    }

    // MARK: - 本地小游戏音效 (SudGIP 独立本地监听音轨, publish=false)

    @discardableResult
    public func playEffect(key: String, filePath: String, loops: Int, volume: Int) -> Bool {
        guard isConnected else { return false }
        return audioEngine.effectPool.playEffect(key: key, filePath: filePath, loops: loops, volume: volume)
    }

    public func setEffectVolume(key: String, volume: Int) {
        audioEngine.effectPool.setVolume(key: key, volume: volume)
    }

    public func stopEffect(key: String) {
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
        guard isConnected, teardownToken == nil, let cfg = activeSessionConfig else { return }
        // 按 kb/01 第三节状态机执行 <= 8s 自动闪断重连，若连续 2 次失败则自动上报 /v2/rtc/fallback
        let attempt = connectionID
        connectionTask = Task { @MainActor [weak self] in
            guard let self, self.connectionID == attempt, !Task.isCancelled else { return }
            do {
                try await self.connectWithBackupFallback(
                    primaryURL: cfg.wsUrl ?? "",
                    backupURL: cfg.backupWsUrl ?? "",
                    token: self.currentToken,
                    profile: self.currentProfile,
                    cryptor: self.frameCryptor
                )
                guard self.connectionID == attempt, !Task.isCancelled else { return }
                self.consecutiveConnectFailures = 0
                self.startInspector()
                if self.microphoneWanted && self.canSendLocalAudio {
                    self.transport.setMicrophonePublishEnabled(true)
                }
            } catch {
                guard self.connectionID == attempt, !Task.isCancelled else { return }
                await self.handleConnectionFailure(config: cfg, code: code, detail: detail)
            }
        }
    }

    // MARK: - Internal Lifecycle & Timers

    private func joinInternal(config: CatRTCSessionConfig, is1v1Communication: Bool, completion: @escaping (Int) -> Void) {
        guard teardownToken == nil else {
            completion(CatErrorCode.engineUninitialized)
            return
        }

        connectionTask?.cancel()
        let attempt = UUID()
        currentToken = config.token
        connectionID = attempt
        let startedUptime = ProcessInfo.processInfo.systemUptime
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
                    primaryURL: primaryURL,
                    backupURL: backupURL,
                    token: config.token,
                    profile: config.audioProfile,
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
                request: CatGatewayFallbackRequest(roomId: config.roomId, errorCode: code, detail: detail)
            ), decision.triggered, let newAgoraSession = decision.newSession {
                await MainActor.run {
                    self.onServerTriggeredAgoraFallback?(newAgoraSession)
                }
            }
        }
    }

    private func connectWithBackupFallback(
        primaryURL: String,
        backupURL: String,
        token: String,
        profile: CatAudioProfile,
        cryptor: CatFrameCryptor?
    ) async throws {
        do {
            try await transport.connect(url: primaryURL, token: token, profile: profile, cryptor: cryptor)
        } catch {
            guard !Task.isCancelled, !backupURL.isEmpty, backupURL != primaryURL else {
                throw error
            }
            try await transport.connect(url: backupURL, token: token, profile: profile, cryptor: cryptor)
        }
    }

    private func startInspector() {
        guard let gatewayClient, let live = transport as? CatLiveKitTransport else { return }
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
        mixer.setMicMuted(true)
        transport.setMicrophonePublishEnabled(false)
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

/// 双引擎透明代理路由器（对应 kb/05 第一节第 1 部分的 QYGRtcEngineRouter）：
/// 根据服务端下发的 `provider` ("catrtc" | "agora") 自动路由调用，并支持收到 IM `CMD_RTC_SWITCH_PROVIDER` 时 < 1.5s 无感热切声网。
public final class CatRTCDualEngineRouter {
    private let catEngine: CatRTCEngineProtocol
    private let agoraEngine: CatRTCEngineProtocol
    public private(set) var activeProvider: CatRTCProvider = .catrtc

    public init(catEngine: CatRTCEngineProtocol, agoraEngine: CatRTCEngineProtocol) {
        self.catEngine = catEngine
        self.agoraEngine = agoraEngine
    }

    public var currentEngine: CatRTCEngineProtocol {
        activeProvider == .catrtc ? catEngine : agoraEngine
    }

    public func joinRoom(with session: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        if activeProvider != session.provider {
            let previousEngine = currentEngine
            activeProvider = session.provider
            previousEngine.leaveChannel { [weak self] in
                self?.currentEngine.joinRoomAudio(config: session, completion: completion)
            }
            return
        }
        currentEngine.joinRoomAudio(config: session, completion: completion)
    }

    /// 收到 IM 广播 `CMD_RTC_SWITCH_PROVIDER` 或 `/v2/rtc/fallback` 返回新 Agora 会话时一键热切引擎（公屏/礼物/麦位 UI 不断）。
    public func hotSwitchProvider(to newSession: CatRTCSessionConfig, currentRole: CatRoleType, isMicMuted: Bool, completion: ((Int) -> Void)? = nil) {
        let oldEngine = currentEngine
        activeProvider = newSession.provider
        let nextEngine = currentEngine

        oldEngine.leaveChannel {
            nextEngine.joinRoomAudio(config: newSession) { code in
                if code == CatErrorCode.ok && currentRole == .broadcaster {
                    nextEngine.setRoleType(.broadcaster) { ok in
                        if ok {
                            nextEngine.setMuteLocalAudioStream(isMicMuted)
                        }
                        completion?(code)
                    }
                } else {
                    completion?(code)
                }
            }
        }
    }
}
