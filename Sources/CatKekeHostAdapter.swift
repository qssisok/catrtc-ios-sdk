// CatKekeHostAdapter.swift
// 为宿主工程 keke-iOS (guoguo/Service/RTC/QYGRtcProtocol.swift) 提供零侵入 1:1 语义桥接器，
// 对齐 levelRtcCompletion / adjustRecordingSignalVolume / playLiteGameSound / voiceSpeakArray 等全部历史签名。

import Foundation

public protocol KekeHostRtcCallbackBridge: AnyObject {
    func didJoinedOfUid(_ uid: String)
    func didOfflineOfUid(_ uid: String)
    func didAudioMuted(_ muted: Bool, byUid uid: UInt)
    func voiceSpeakArray(_ array: [String])
    func allVoiceSpeakArr(_ array: [String])
    func reJoinChannelWhenErrorOccur()
}

/// 宿主工程 `QYGRtcEngineRouter` 可直接持有的适配器：将 `CatRTCEventDelegate` 1:1 转发至 `RtcToolCallBackDelegate`。
public final class CatKekeHostAdapter: CatRTCEventDelegate {
    public let engine: CatRTCEngineManager
    public weak var hostDelegate: KekeHostRtcCallbackBridge?

    public init(engine: CatRTCEngineManager = CatRTCEngineManager()) {
        self.engine = engine
        self.engine.delegate = self
    }

    // MARK: - 与 keke-iOS RtcPublicProtocol 历史命名 1:1 映射方法

    public func levelRtcCompletion(_ completion: (() -> Void)?) {
        engine.leaveChannel(completion: completion)
    }

    @discardableResult
    public func adjustRecordingSignalVolume(_ mute: Bool) -> Int32 {
        engine.setMuteLocalMicIgnoreMusic(mute)
    }

    @discardableResult
    public func playLiteGameSound(key: String, urlString: String, times: Int, volume: Int = 100) -> Bool {
        let loops = times == 0 ? -1 : max(times, 1)
        return engine.playEffect(key: key, filePath: urlString, loops: loops, volume: volume)
    }

    public func setLiteGameSoundVolume(key: String, volume: Int) {
        engine.setEffectVolume(key: key, volume: volume)
    }

    public func stopLiteGameSound(key: String) {
        engine.stopEffect(key: key)
    }

    // MARK: - CatRTCEventDelegate -> KekeHostRtcCallbackBridge

    public func catRtcDidJoinRoom(channelId: String, uid: String, elapsedMs: Int) {}

    public func catRtcDidRemoteUserJoined(uid: String) {
        hostDelegate?.didJoinedOfUid(uid)
    }

    public func catRtcDidRemoteUserLeft(uid: String, reason: Int) {
        hostDelegate?.didOfflineOfUid(uid)
    }

    public func catRtcDidRemoteAudioMuted(uid: UInt, muted: Bool) {
        hostDelegate?.didAudioMuted(muted, byUid: uid)
    }

    public func catRtcDidReportActiveSpeakers(speakingUids: [String], allUids: [String]) {
        hostDelegate?.voiceSpeakArray(speakingUids)
        if !allUids.isEmpty {
            hostDelegate?.allVoiceSpeakArr(allUids)
        }
    }

    public func catRtcTokenPrivilegeWillExpire() {
        hostDelegate?.reJoinChannelWhenErrorOccur()
    }

    public func catRtcDidOccurFatalError(code: Int, message: String) {
        hostDelegate?.reJoinChannelWhenErrorOccur()
    }
}
