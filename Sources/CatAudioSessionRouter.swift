// CatAudioSessionRouter.swift
// 按 kb/05-clients-ios-android-windows.md 第一节第 2 部分实现 iOS AVAudioSession 外设路由感知与中断串行恢复。

import Foundation
import AVFoundation

public enum CatAudioRouteKind: Equatable, Sendable {
    case builtInSpeakerphone // 手机扬声器外放
    case builtInReceiver     // 1v1 听筒贴耳通话
    case externalHeadsetOrSoundCard // 有线耳机 / 蓝牙 A2DP / USB 外置声卡：Mode=.default 旁路硬件 EQ 保真立体声
}

public struct CatAudioRouteStrategy: Equatable, Sendable {
    public let routeKind: CatAudioRouteKind
    public let bypassVoiceProcessingIO: Bool
    public let useDefaultModeForHighFidelity: Bool

    /// 纯函数策略推导（可在 macOS / iOS 单元测试中无硬件模拟全覆盖验证）
    public static func evaluate(
        hasExternalHeadsetOrUSBAudio: Bool,
        preferSpeakerphone: Bool,
        profile: CatAudioProfile,
        aecPolicyMode: String
    ) -> CatAudioRouteStrategy {
        if profile == .studioDirect || aecPolicyMode == "off" {
            return CatAudioRouteStrategy(
                routeKind: .externalHeadsetOrSoundCard,
                bypassVoiceProcessingIO: true,
                useDefaultModeForHighFidelity: true
            )
        }
        if hasExternalHeadsetOrUSBAudio {
            // 物理隔绝扬声器：关闭 VoiceProcessingIO 避免双讲吞字与系统语音 EQ 破坏立体声动态
            return CatAudioRouteStrategy(
                routeKind: .externalHeadsetOrSoundCard,
                bypassVoiceProcessingIO: true,
                useDefaultModeForHighFidelity: true
            )
        }
        return CatAudioRouteStrategy(
            routeKind: preferSpeakerphone ? .builtInSpeakerphone : .builtInReceiver,
            bypassVoiceProcessingIO: profile == .musicStereo,
            useDefaultModeForHighFidelity: profile == .musicStereo
        )
    }
}

public final class CatAudioSessionRouter {
    private var profile: CatAudioProfile = .musicStereo
    private var aecPolicyMode: String = "auto"
    private var preferSpeakerphone: Bool = true
    private var observersInstalled = false

    public var onInterruptionBegan: (() -> Void)?
    public var onInterruptionEndedShouldResume: (() -> Void)?
    public var onRouteStrategyChanged: ((CatAudioRouteStrategy) -> Void)?

    public init() {}

    public func configure(profile: CatAudioProfile, aecPolicyMode: String, preferSpeakerphone: Bool) {
        self.profile = profile
        self.aecPolicyMode = aecPolicyMode
        self.preferSpeakerphone = preferSpeakerphone
        installObserversIfNeeded()
        applyCurrentRouteStrategy()
    }

    public func setPreferSpeakerphone(_ isSpeaker: Bool) {
        self.preferSpeakerphone = isSpeaker
        applyCurrentRouteStrategy()
    }

    public func applyAudioEngineVoiceProcessingBypass(_ engine: AVAudioEngine, strategy: CatAudioRouteStrategy) {
        #if os(iOS)
        if #available(iOS 17.0, *) {
            if strategy.bypassVoiceProcessingIO {
                if engine.inputNode.isVoiceProcessingEnabled {
                    engine.inputNode.isVoiceProcessingBypassed = true
                }
            } else {
                try? engine.inputNode.setVoiceProcessingEnabled(true)
                engine.inputNode.isVoiceProcessingBypassed = false
            }
        }
        #endif
    }

    public func reactivateSessionSynchronously() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setActive(true)
        if #available(iOS 13.0, *) {
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
        #endif
    }

    private func installObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        #if os(iOS)
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        nc.addObserver(self, selector: #selector(handleRouteChange(_:)), name: AVAudioSession.routeChangeNotification, object: session)
        nc.addObserver(self, selector: #selector(handleInterruption(_:)), name: AVAudioSession.interruptionNotification, object: session)
        #endif
    }

    private func applyCurrentRouteStrategy() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let externalPortTypes: Set<AVAudioSession.Port> = [
            .headphones, .headsetMic, .usbAudio, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP
        ]
        let hasExternal = session.currentRoute.outputs.contains { externalPortTypes.contains($0.portType) }
        let strategy = CatAudioRouteStrategy.evaluate(
            hasExternalHeadsetOrUSBAudio: hasExternal,
            preferSpeakerphone: preferSpeakerphone,
            profile: profile,
            aecPolicyMode: aecPolicyMode
        )

        // 铁律 (kb/05 第一节第 2 部分)：耳机/声卡模式必须使用 Mode = .default (严禁 .voiceChat)，保留立体声音乐动态！
        let mode: AVAudioSession.Mode = strategy.useDefaultModeForHighFidelity ? .default : .voiceChat
        var options: AVAudioSession.CategoryOptions = [.allowBluetoothA2DP, .mixWithOthers]
        #if compiler(>=6.2)
        options.insert(.allowBluetoothHFP)
        #else
        options.insert(.allowBluetooth)
        #endif
        if strategy.routeKind == .builtInSpeakerphone {
            options.insert(.defaultToSpeaker)
        }
        try? session.setCategory(.playAndRecord, mode: mode, options: options)
        if !hasExternal {
            try? session.overrideOutputAudioPort(preferSpeakerphone ? .speaker : .none)
        }
        if #available(iOS 13.0, *) {
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        }
        onRouteStrategyChanged?(strategy)
        #else
        let strategy = CatAudioRouteStrategy.evaluate(
            hasExternalHeadsetOrUSBAudio: true,
            preferSpeakerphone: preferSpeakerphone,
            profile: profile,
            aecPolicyMode: aecPolicyMode
        )
        onRouteStrategyChanged?(strategy)
        #endif
    }

    #if os(iOS)
    @objc private func handleRouteChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.applyCurrentRouteStrategy()
        }
    }

    @objc private func handleInterruption(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            switch type {
            case .began:
                self.onInterruptionBegan?()
            case .ended:
                self.onInterruptionEndedShouldResume?()
            @unknown default:
                break
            }
        }
    }
    #endif

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
