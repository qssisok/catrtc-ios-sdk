# CatRTC 语音 SDK 接入指南

适用于有自有业务账号、语聊房和麦位服务的应用。先让两位用户进入同一房间，再由业务服务端授权上麦。SDK 负责音频设备、媒体连接、发布订阅与质量采样。

| 平台 | 版本与安装方式 | 当前能力 |
| --- | --- | --- |
| iOS 15+ | CatRTCKit 1.0.1 · CocoaPods / SwiftPM | 语聊房真实收发、媒体音、上下麦、远端订阅、水晶球 |
| Android 8+ | [Maven / AAR](https://github.com/qssisok/catrtc-android-sdk) 1.0.0-alpha.1 | 网关、音频设备、Oboe 和本地混音预览 |
| Windows x64 | [NuGet](https://github.com/qssisok/catrtc-windows-sdk) 1.0.0-alpha.1 | .NET 8、网关、设备枚举、PCM 缓冲与混音预览 |

[在线开发者指南](https://qssisok.github.io/CatRTCKit/) · [iOS 发行版](https://github.com/qssisok/CatRTCKit/releases/tag/1.0.1) · [Android 发行版](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.0.0-alpha.1) · [Windows 发行版](https://github.com/qssisok/catrtc-windows-sdk/releases/tag/v1.0.0-alpha.1)

**本版本可在两台 iPhone 上验证同房通话。** Android 默认使用本地回环，Windows 原生层尚未连接远端媒体。两端允许做安装、网关与本地音频联调，暂不支持跨端语音通话。

## 01 · 接入前准备

1. 准备业务服务、CatRTC 网关、可达的 SFU 和两个不同的测试账号。SDK 包不提供托管的通话服务。请向你的服务运营方取得 HTTPS 网关地址。
2. 业务服务验证用户身份、房间成员资格与麦位。由可信服务签发短时会话，网关和 SFU 的服务端密钥只保留在服务端。代理层应覆盖客户端提交的身份与麦位提示。生产环境关闭开发模式的麦位同步。
3. 同一房间须路由至同一服务商和媒体集群。检查会话的 provider、roomId、uid、token、wsUrl。返回 agora 时交由已集成的声网引擎处理。不要向另一个引擎传递 CatRTC 的票据。
4. 将可达的 WSS 地址、音质档位和需要的加密参数一起交给客户端。启用帧加密时保证同房密钥与盐一致，验证配置完整性。不要在工单、埋点或日志里输出会话、密钥或完整请求地址。

## 02 · iOS 安装

使用 CocoaPods 1.16.2 和支持 Swift 6.2 工具链的 Xcode。将下列仓库加在 Podfile 顶部。保留项目原有的公共源及其他依赖，把目标名换成自己的工程名。

~~~ruby
source 'https://github.com/qssisok/CatRTCKit.git'
source 'https://cdn.cocoapods.org/'
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks!
  pod 'CatRTCKit', '1.0.1'
end
~~~

运行 `pod install --repo-update`，在 Xcode 打开生成的 xcworkspace。首次安装会从 LiveKit 官方发行页下载三个预编译依赖。已集成其他 LiveKit 或 WebRTC 二进制时，先检查是否存在重复框架。

使用 SwiftPM 时，在 Xcode 的 Add Package Dependencies 中添加 `https://github.com/qssisok/CatRTCKit.git`，选择 Exact Version 1.0.1 和产品 CatRTCKit。一个应用目标只选一种安装方式。

在 Info.plist 添加 `NSMicrophoneUsageDescription`，说明用户开麦后将向同房成员发送声音。局域网开发联调按需配置 `NSLocalNetworkUsageDescription`。发布环境使用 HTTPS 和 WSS。

## 03 · iOS 快速开始

下例展示房间内的完整调用顺序。保留一个 RoomAudio 强引用，在主线程调用。会话由接入方的业务层下发。把同一个实例绑定到当前房间，从进房到退房期间保持存活。

~~~swift
import Foundation
import AVFoundation
import CatRTCKit

@MainActor
final class RoomAudio {
    let engine: CatRTCEngineManager
    private var room: CatRTCSessionConfig?
    private var generation = UUID()
    private var intent = UUID()

    init(gatewayURL: URL, listener: CatRTCEventDelegate) {
        let gateway = CatGatewayClient(baseURL: gatewayURL)
        engine = CatRTCEngineManager(gatewayClient: gateway)
        engine.delegate = listener
    }

    func join(_ config: CatRTCSessionConfig, completion: @escaping (Int) -> Void) {
        guard room == nil, config.provider == .catrtc,
              !config.uid.isEmpty, !config.roomId.isEmpty,
              !config.token.isEmpty, config.wsUrl?.isEmpty == false else {
            completion(-1)
            return
        }
        generation = UUID()
        room = config
        engine.beginRoomAudioPublishing(roomId: config.roomId, uid: config.uid,
            sessionId: generation, isOnMic: false)
        engine.joinRoomAudio(config: config) { [weak self] code in
            if code != 0 { self?.leave {} }
            completion(code)
        }
    }

    // 发起心跳或麦位查询前分别保存此值，响应回到主线程后再应用。
    func requestStamp() -> (UUID, TimeInterval) {
        (generation, ProcessInfo.processInfo.systemUptime)
    }

    // 仅在业务心跳成功后调用。返回 true 时应立即重新拉取完整麦位。
    func heartbeatConfirmed(stamp: (UUID, TimeInterval)) -> Bool {
        guard let c = room, stamp.0 == generation else { return false }
        return engine.confirmRoomHeartbeat(roomId: c.roomId, uid: c.uid,
            sessionId: generation, requestedAt: stamp.1)
    }

    func checkLease() {
        guard let c = room else { return }
        if engine.checkAndExpireRoomPublishing(roomId: c.roomId, uid: c.uid,
            sessionId: generation) { mute() }
    }

    func seatSnapshot(onSeat: Bool, stamp: (UUID, TimeInterval)) {
        guard let c = room, stamp.0 == generation,
              engine.confirmRoomMicList(roomId: c.roomId, uid: c.uid,
                  sessionId: generation, isOnMic: onSeat,
                  requestedAt: stamp.1, isSnapshot: true) else { return }
        if !onSeat { mute() }
        engine.setRoleType(onSeat ? .broadcaster : .audience) { ok in
            if !ok { self.mute() }
        }
    }

    func unmute() async {
        guard room != nil, engine.canPublishRoomAudio else { return }
        let current = generation
        let attempt = UUID()
        intent = attempt
        let granted = await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission {
                continuation.resume(returning: $0)
            }
        }
        guard granted, current == generation, intent == attempt,
              engine.canPublishRoomAudio else { return }
        engine.setMuteLocalAudioStream(false)
    }

    func mute() {
        intent = UUID()
        engine.setMuteLocalAudioStream(true)
    }

    func leave(_ done: @escaping () -> Void) {
        mute()
        generation = UUID()
        engine.leaveChannel { [weak self] in
            self?.room = nil
            done()
        }
    }
}
~~~

1. 使用业务返回的配置调用 `join`。成功后自动订阅远端音轨，默认听众、闭麦。代理对象为弱引用，页面或房间管理器需持有 listener。
2. 用户申请上麦。业务服务确认席位并更新 SFU 发布权限后，在请求最新麦位列表前取 `requestStamp()`，收到结果后调用 `seatSnapshot(onSeat:stamp:)`。用户主动点开麦时执行 `await audio.unmute()`。
3. 闭麦调用 `mute()`，保留听众播放。下麦先闭麦，再请求业务服务释放麦位并撤销 SFU 授权。被移下麦位或被禁言也要立即停止本地发布。
4. 退房时结束房间保活和麦位轮询，调用 `leave`，等待完成回调再进下一房间。失败重试也要等待旧连接清理完成。

## 04 · 保活、续期与状态同步

以上例子需要接入业务层的真实心跳和麦位快照。不要以本地定时器代替服务端的成功响应。

| 时机 | 调用与预期 |
| --- | --- |
| 房间心跳成功 | 将心跳请求前的 requestStamp() 传给 heartbeatConfirmed(stamp:)。返回 true 时立即拉取新麦位快照。 |
| 麦位变化或轮询 | 使用最新服务端快照调用 confirmRoomMicList。增量消息使用 isSnapshot=false，不能替代过期恢复所需的快照。 |
| 定时检查 | 周期调用 checkLease()。任一确认超过 60 秒时停发并更新 UI。建议心跳间隔 15 秒，麦位快照间隔 30 秒。恢复后等待用户重新开麦。 |
| Token 即将过期 | 在 catRtcTokenPrivilegeWillExpire 中请求新票据。核对房间、账号、引擎和会话代次后调用 refreshAuthInfo(token:)。更换服务商、房间或加密上下文时重新进房。 |
| 重新上麦 | 已发布的连接被收回授权后，再开麦会重新查询当前授权并重建媒体连接。普通闭麦再打开沿用连接。 |
| 远端静音 | setMuteAllRemoteAudioStreams(true) 只影响本机接收播放。解除时传 false。 |
| 麦克风静音 | setMuteLocalAudioStream(true) 停止本地麦克风发布。它不替代服务端撤销权限。 |

## 05 · Android 接入

示例使用 AGP 8.5.2、Kotlin 1.9.24 和 JDK 17，Java 与 Kotlin 的 JVM 目标统一为 17。将以下代码合并到相应的配置块。支持 arm64-v8a 和 armeabi-v7a。加入 CatRTC 公开 Maven 源即可按版本安装，无需登录。

~~~kotlin
// settings.gradle.kts
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven {
            url = uri("https://qssisok.github.io/CatRTCKit/maven")
            content { includeGroup("com.keke.catrtc") }
        }
    }
}

// app/build.gradle.kts
android {
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("com.keke.catrtc:catrtc-android-sdk:1.0.0-alpha.1")
}
~~~

需要本地源时，从 [Android 发行页](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.0.0-alpha.1) 下载 `catrtc-maven.zip`，按 SHA256SUMS 校验并解压至项目根目录的 catrtc-maven 文件夹。将上面的 URL 表达式替换为 `uri(rootDir.resolve("catrtc-maven"))`。第三方依赖仍从 Google Maven 和 Maven Central 获取。

本地采集前动态申请 RECORD_AUDIO，Android 12 及以上使用蓝牙时申请 BLUETOOTH_CONNECT。网关请求放在后台线程。可先按 [Android 示例](https://github.com/qssisok/catrtc-android-sdk#readme) 验证会话。使用 CatRtcEngineImpl 时在离开页面前调用 leaveChannel。回环成功仅说明本地流程可用。

## 06 · Windows 接入

面向 .NET 8、Windows x64，目标框架 net8.0-windows10.0.20348.0。在项目目录的 PowerShell 中执行。使用项目级 NuGet 配置，保留 nuget.org 以还原 NAudio。已配置 CatRTC 源时只需执行最后一行。

~~~powershell
if (!(Test-Path .\nuget.config)) { dotnet new nugetconfig }
dotnet nuget add source https://qssisok.github.io/CatRTCKit/nuget/index.json --name CatRTC --configfile .\nuget.config
dotnet add package Keke.CatRTC.Net --version 1.0.0-alpha.1
~~~

也可以从 [Windows 发行页](https://github.com/qssisok/catrtc-windows-sdk/releases/tag/v1.0.0-alpha.1) 下载并校验 nupkg，再按 [PowerShell 安装步骤](https://github.com/qssisok/catrtc-windows-sdk#readme) 添加本地源。

~~~csharp
using Keke.CatRTC.Net;
await using var rtc = new CatRtcEngine();
foreach (var input in rtc.EnumerateInputDevices())
    Console.WriteLine(input.FriendlyName);
~~~

检查随包提供的 runtimes/win-x64/native/catrtc_ffi.dll。原生缓冲区与本地设备可单独验证，尚未实现远程音频收发。

## 07 · iOS 事件与错误处理

| 回调 | 业务处理 |
| --- | --- |
| catRtcDidJoinRoom | 核对频道和 UID，更新连接状态。此时尚不能确认双向通话。 |
| catRtcDidRemoteUserJoined / catRtcDidRemoteUserLeft | 更新房间内远端连接状态，麦位归属以业务服务为准。 |
| catRtcDidRemoteAudioMuted | 同步远端静音标记。 |
| catRtcDidReportActiveSpeakers | 按 UID 更新说话光圈，不能将光圈当作对端播放证据。 |
| catRtcTokenPrivilegeWillExpire | 走业务服务续期。 |
| catRtcDidOccurFatalError | 关闭本地开麦状态，保存脱敏错误详情，按场景恢复。 |

| 错误码 | 含义 | 建议操作 |
| --- | --- | --- |
| 0 | 当前操作成功 | 等待相关音轨和统计，继续验证。 |
| -1 / -5 | 未初始化或不允许发布 | 检查退房完成回调、麦位和 SFU 权限。 |
| 1001 / 1002 | 录音权限或音频设备、发布异常 | 先闭麦，检查系统权限、外设占用、发布授权和回调详情。 |
| 2001 / 2002 | 信令或媒体连接异常 | 检查 WSS、网络、票据和 SFU。重试前释放旧连接。 |
| 2003 | 票据异常 | 重新获取当前账号的临时票据，不重复使用旧票。 |

## 08 · 水晶球与验收

提供 gatewayClient 后，真实连接建立时自动上报。按房间 ID 和 UID 检查监控，分开看角色、静音、上下行、声音电平与解码。质量指标来自连续 RTP 计数差分。尚未取得有效统计时保留空值。RTP 码率包含冗余音频，可能高于音质档位的编码目标。

| 操作 | 两端与水晶球应看到的结果 |
| --- | --- |
| A、B 同房 | 两个不同 UID 在线，两端都收到远端加入事件。 |
| A 开麦、B 闭麦 | A 有上行，B 有下行，B 能听到 A。反方向也应测试。 |
| 双开 | 两端均有上行、下行和对端音频。轮流说话检查可懂度和回声。 |
| 闭麦再开麦 | 对应发送方向停止再恢复，反向收听不中断。 |
| 下麦再上麦 | 授权被收回后不能发送，重新授权并主动开麦后恢复。 |
| 离房 | 发布停止，房间在线人数减少，应用释放对应会话。 |

语聊房外放开麦时核对系统实际模式 Default、类别 PlayAndRecord、当前采样率和输入输出设备。纯收听时可能使用 Playback。检查媒体音量、AEC 和麦克风权限，不能仅凭 music_stereo 档位判断物理声道。单向无声时先比较发送端上行和接收端下行，再核对密钥、订阅、静音与本机播放路由。

## 09 · 版本与支持

[iOS 1.0.1](https://github.com/qssisok/CatRTCKit/releases/tag/1.0.1) 补齐 SwiftPM 测试目录，音频实现与 1.0.0 一致。使用官方预编译 LiveKit 2.21.0。Android 和 Windows 1.0.0-alpha.1 仅适用于开发联调。升级时先在测试房运行完整的双设备验收。回退时将依赖和锁文件一起恢复到已验证版本。

[反馈 iOS 问题](https://github.com/qssisok/CatRTCKit/issues) · [Android](https://github.com/qssisok/catrtc-android-sdk/issues) · [Windows](https://github.com/qssisok/catrtc-windows-sdk/issues)

反馈时提供 SDK 版本、设备型号、系统版本、复现时间、已脱敏的错误详情和操作步骤。请勿附带用户身份、音频内容、Token 或会话密钥。
