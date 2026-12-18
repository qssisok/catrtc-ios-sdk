# CatRTC 语音 SDK 接入指南

适用于有自有业务账号、语聊房和麦位服务的应用。先让两位用户进入同一房间，再由业务服务端授权上麦。SDK 负责音频设备、媒体连接、发布订阅与质量采样。

| 平台 | 版本与安装方式 | 当前能力 |
| --- | --- | --- |
| iOS 15+ | CatRTCKit 1.0.2 · CocoaPods / SwiftPM | 语聊房真实收发、媒体音、上下麦、远端订阅、水晶球 |
| Android 8+ | [Maven / AAR](https://github.com/qssisok/catrtc-android-sdk) 1.0.1 | 与 iOS、Windows 同房双向语音、媒体音、上下麦、远端订阅、水晶球 |
| Windows x64 | [NuGet](https://github.com/qssisok/catrtc-windows-sdk) 1.0.1 | .NET 8、WASAPI 共享媒体音、外放回声消除、加密收发、麦位控制和水晶球 |

[在线开发者指南](https://qssisok.github.io/catrtc-ios-sdk/) · [iOS 发行版](https://github.com/qssisok/catrtc-ios-sdk/releases/tag/1.0.2) · [Android 发行版](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.0.1) · [Windows 发行版](https://github.com/qssisok/catrtc-windows-sdk/releases/tag/v1.0.1)

**三端可进入同一语聊房。** iOS、Android 和 Windows 的安装与示例见第 02、05、06 节。第 08 节说明如何按方向核对通话与监控，以及本次验证的设备范围。

## 01 · 接入前准备

1. 准备业务服务、CatRTC 网关、可达的 SFU 和两个不同的测试账号。SDK 包不提供托管的通话服务。请向你的服务运营方取得 HTTPS 网关地址。
2. 业务服务验证用户身份、房间成员资格与麦位。由可信服务签发短时会话，网关和 SFU 的服务端密钥只保留在服务端。代理层应覆盖客户端提交的身份与麦位提示。生产环境关闭开发模式的麦位同步。
3. 同一房间须路由至同一服务商和媒体集群。检查会话的 provider、roomId、uid、token、wsUrl。返回 agora 时交由已集成的声网引擎处理。不要向另一个引擎传递 CatRTC 的票据。
4. 将可达的 WSS 地址、音质档位和需要的加密参数一起交给客户端。启用帧加密时保证同房密钥与盐一致，验证配置完整性。不要在工单、埋点或日志里输出会话、密钥或完整请求地址。

## 02 · iOS 安装

CatRTCKit 通过自己的 Specs 仓库发版，无需写入 CocoaPods 官方 Trunk。已有项目可保留 Podfile.lock，升级时按需更新指定依赖。新项目可优先选 SwiftPM。

使用 CocoaPods 1.16.2 和支持 Swift 6.2 工具链的 Xcode。将下列仓库加在 Podfile 顶部。保留项目原有的公共源及其他依赖，把目标名换成自己的工程名。

~~~ruby
source 'https://github.com/qssisok/catrtc-ios-sdk.git'
source 'https://cdn.cocoapods.org/'
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks!
  pod 'CatRTCKit', '1.0.2'
end
~~~

运行 `pod install --repo-update`，在 Xcode 打开生成的 xcworkspace。首次安装会从 LiveKit 官方发行页下载三个预编译依赖。已集成其他 LiveKit 或 WebRTC 二进制时，先检查是否存在重复框架。

使用 SwiftPM 时，在 Xcode 的 Add Package Dependencies 中添加 `https://github.com/qssisok/catrtc-ios-sdk.git`，选择 Exact Version 1.0.2 和产品 CatRTCKit。一个应用目标只选一种安装方式。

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

在 `settings.gradle.kts` 的 `dependencyResolutionManagement.repositories` 中加入以下公开源，无需登录。保留 google() 与 mavenCentral()。JitPack 限定用于音频路由依赖。

~~~kotlin
maven {
    url = uri("https://qssisok.github.io/catrtc-ios-sdk/maven")
    content { includeGroup("com.keke.catrtc") }
}
maven {
    url = uri("https://jitpack.io")
    content { includeGroup("com.github.davidliu") }
}
~~~

在应用模块的 build.gradle.kts 中合并以下配置。示例使用 AGP 8.5.2、Kotlin 1.9.24 和 JDK 17。开启 AndroidX，compileSdk 至少为 34，minSdk 至少为 26。Maven 会解析 LiveKit Android 2.32.0、WebRTC、Oboe、OkHttp 和协程等依赖。单独复制 AAR 时需自行补齐。

~~~kotlin
android {
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("com.keke.catrtc:catrtc-android-sdk:1.0.1")
}
~~~

需要本地源时，从 [Android 发行页](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.0.1) 下载 `catrtc-maven.zip`，按 SHA256SUMS 校验并解压至项目根目录的 catrtc-maven 文件夹。将第一个仓库的 URL 表达式替换为 `uri(rootDir.resolve("catrtc-maven"))`。第三方依赖仍从 Google Maven、Maven Central 和上述 JitPack 源获取。

**语聊房接入**

1. 使用经业务层认证的 HTTPS 网关。服务端校验身份、房间和麦位，覆盖客户端提交的身份提示，生产环境禁用开发麦位功能。不要在应用内保存服务端密钥。
2. 在后台线程通过业务服务取得 CatRtcSessionConfig。可用 CatGatewayClient.fetchTokenSession(uid, roomId) 对接已转发身份的网关。校验返回的 UID、房间及服务商。其他服务商的会话应交给对应引擎。
3. 创建 RoomAudio，传入同一网关客户端、CatRtcEventListener 实现和采样处理函数。调用 join，收到 0 后以听众身份收听。避免在回调中做阻塞操作。
4. 用户点击上麦后，申请 RECORD_AUDIO 运行时权限。Android 12 及以上访问蓝牙设备信息时申请 BLUETOOTH_CONNECT。等待业务服务确认 SFU 已授权，再调用 takeSeat。主播默认可以保持闭麦，由用户主动开麦。
5. 闭麦调用 mute(true)，恢复时传 false。下麦立即停止本地发布，并让业务服务收回发布权限。退出页面或切换房间前调用 leave，等回调完成后再入房。

~~~kotlin
import android.content.Context
import com.keke.catrtc.*
import com.keke.catrtc.network.CatGatewayClient

class RoomAudio(
    context: Context,
    gateway: CatGatewayClient,
    listener: CatRtcEventListener,
    sample: (CatMediaSample) -> Unit
) {
    private val rtc = CatRtcEngineImpl(
        context.applicationContext, gatewayClient = gateway
    ).apply {
        setEventListener(listener)
        onMediaSample = sample
    }

    fun join(config: CatRtcSessionConfig, result: (Int) -> Unit) {
        require(config.provider == "catrtc")
        rtc.joinRoomAudio(config, result)
    }

    fun takeSeat(accepted: (Boolean) -> Unit) =
        rtc.setRoleType(CatRole.BROADCASTER, accepted)

    fun mute(muted: Boolean) = rtc.setMuteLocalAudioStream(muted)

    fun dropSeat(done: (Boolean) -> Unit) {
        mute(true)
        rtc.setRoleType(CatRole.AUDIENCE, done)
    }

    fun refresh(token: String) = rtc.refreshAuthInfo(token)
    fun leave(done: () -> Unit) = rtc.leaveChannel(done)
}
~~~

**状态、错误和监控**

角色回调成功表示本地接受了角色变更。真正发布后，onMediaSample 中的 muted 为 false。对端用 decodedFrames 和 decodedLevel 检查是否有声。每秒采样，txKbps 和 rxKbps 为 RTP 差分码率。空值表示暂时没有可用测量。传入 gatewayClient 后自动上报水晶球，按房间和 UID 对照上下行。监控不上传语音内容。

| 回调或错误码 | 接入动作 |
| --- | --- |
| onRemoteUserJoined / onRemoteUserLeft | 更新成员列表，远端音频自动订阅。 |
| onRemoteAudioMuted | 同步远端麦克风状态，结合业务麦位事件显示席位。 |
| onTokenPrivilegeWillExpire | 在后台为同一用户和房间申请新票据，调用 refresh 更新监控票据和提醒。媒体信令由 LiveKit 管理。身份、密钥或服务商变化时退房重进。 |
| onConnectionFatalError | 记录错误码和脱敏原因，先处理权限或网络问题，避免循环重试。 |
| -5 / 1001 / 1002 | 分别检查发布授权、系统录音权限和音频设备。授权恢复后需重新主动开麦。 |
| 2001 / 2002 | 分别检查入房连接和已建立的媒体连接，确认网关、地址、身份、网络和同房加密配置。 |

语聊房使用 joinRoomAudio，使用媒体音量，申请 48 kHz。通过 AudioManager 的 MODE_NORMAL、活动播放的 USAGE_MEDIA 和当前音频设备核对实际路由。joinAudio 面向一对一通话。请勿同时运行其他录音引擎。Oboe 本地混音、音效和声卡控制暂未接入房间发布轨道。

**如何排查有上行但对端无声**

1. 先看业务麦位、发言权限和 muted。闭麦、下麦或权限被收回时不会补偿或自动开麦。完整重连后 SDK 会再次核对本地开麦意图。
2. 在语聊房开麦时，对比同一秒的 captureLevel 与 audioLevel。前者取自采集回调，后者从 1.0.1 起取自音频处理后、编码前的电平，取值 0 至 100。两者都低时先查麦克风、系统权限和是否有其他应用占用。空值表示没有测量。
3. 如果采集有声、处理后接近零，记录远端播放内容、路由、aecEnabled、echoRecoveryCount，结合对端 decodedLevel 和 decodedFrames 定位。持续强纯音或 10 毫秒重复波形可能让软件回声消除过度压制近端语音。1.0.1 在 48 kHz 单声道、参考稳定且连续过度抑制时，去除周期性分量后补偿近端信号。回声消除保持开启，正常帧不修改。建议在目标设备复核音乐、移动外放与轻声双讲。
4. 水晶球按 UID 核对 audio_level、aec_enabled、码率、路由、麦位与静音状态。aecEnabled 表示采集轨的回声消除配置，不能用来估算衰减量。captureLevel、每个采样周期补偿的 10 毫秒帧数 echoRecoveryCount 及远端解码计数只在本地回调中提供。新增诊断值不参与 Kotlin 数据类的 copy 和相等性比较，持久化时请单独提取。

**跨端验证范围**　Android 15 模拟器和 iPhone 真机在独立测试房完成了媒体路由、麦位控制、静音、加密收发和监控核对。模拟器的虚拟麦克风在长时间采集时曾返回全零样本，独立 AudioRecord 应用中也能复现。连续双向测试使用测试应用在安卓录音回调叠加的已知语音，正式包不带测试音。请在目标真机上复核长时采集、外放回声和听感。

## 06 · Windows 接入

面向 .NET 8、Windows x64，目标框架 net8.0-windows10.0.20348.0。在项目目录的 PowerShell 中执行。使用项目级 NuGet 配置，保留 nuget.org 以还原 Livekit.Rtc.Dotnet 和 NAudio。已配置 CatRTC 源时只需执行最后一行。

~~~powershell
if (!(Test-Path .\nuget.config)) { dotnet new nugetconfig }
dotnet nuget add source https://qssisok.github.io/catrtc-ios-sdk/nuget/index.json --name CatRTC --configfile .\nuget.config
dotnet add package Keke.CatRTC.Net --version 1.0.1
~~~

也可从 [Windows 发行页](https://github.com/qssisok/catrtc-windows-sdk/releases/tag/v1.0.1) 下载 nupkg，用 SHA256SUMS 校验后加入本地源。部署时保留 dotnet publish -c Release -r win-x64 的完整输出，包含 livekit_ffi.dll。桌面应用需有麦克风权限。

以网关 HTTPS 根地址、UID 和房间 ID 为控制台参数。生产环境由业务服务端验证登录态和麦位，按需给 CatGatewayClient 传入配置了业务鉴权的 HttpClient。业务授予发布权限后，依次输入 seat、open。测试过程中可用 mute、open、down 和 quit 控制状态。

~~~csharp
using System;
using Keke.CatRTC.Net;
using Keke.CatRTC.Net.Protocol;

if (args.Length != 3) throw new ArgumentException("需要网关地址、UID 和房间 ID");
using var gateway = new CatGatewayClient(new Uri(args[0]));
await using var rtc = new CatRtcEngine(gateway);

rtc.OnConnectionFatalError += (code, reason) =>
    Console.Error.WriteLine($"RTC {code} {reason}");
rtc.OnTelemetryError += kind => Console.Error.WriteLine($"遥测异常 {kind}");
rtc.OnMediaSample += s => Console.WriteLine(
    $"{s.Role} muted={s.Muted} mode={s.AudioMode} aec={s.AecEnabled} tx={s.TxKbps:F1} rx={s.RxKbps:F1} kbps");

var config = await gateway.FetchJoinConfigAsync(args[1], args[2]);
if (config.Provider != "catrtc")
    throw new InvalidOperationException("请按业务返回的服务商路由");
int result = await rtc.JoinRoomAudioAsync(config);
if (result != CatErrorCode.Ok)
    throw new InvalidOperationException($"进房失败 {result}");

try
{
    Console.WriteLine("业务授权后输入 seat 上麦，open 开麦，mute 闭麦，down 下麦，quit 退房");
    while (Console.ReadLine() is string command && command != "quit")
    {
        bool ok = command switch
        {
            "seat" => await rtc.SetRoleTypeAsync(CatRole.Broadcaster),
            "open" => await rtc.SetMicrophoneMutedAsync(false),
            "mute" => await rtc.SetMicrophoneMutedAsync(true),
            "down" => await rtc.SetRoleTypeAsync(CatRole.Audience),
            _ => false
        };
        Console.WriteLine(ok ? "操作完成" : "操作失败，请检查麦位授权和设备");
    }
}
finally
{
    await rtc.LeaveChannelAsync();
}
~~~

| 阶段 | 集成要点 |
| --- | --- |
| 进房 | 听众仅播放。需要选择设备时，在进房前设置共享模式输入与输出 ID，切换设备时先退房。 |
| 上麦与开麦 | SetRoleTypeAsync 切换本地角色。SetMicrophoneMutedAsync(false) 等待实际发布权限和第一帧采集。返回 true 后才标记为已开麦。 |
| 闭麦与下麦 | 闭麦停采集、保留麦位。下麦停止发布，继续收听。宿主还应释放业务麦位，重新上麦须再次获权。 |
| 续期和切房 | OnTokenPrivilegeWillExpire 触发后为同一房间和 UID 换取新 Token，调用 RefreshAuthInfo 更新遥测凭据和到期提醒。信令续期由 LiveKit 管理。切房前等待退房完成。 |
| 回调 | OnMediaSample 返回本地统计，OnRemoteAudioSample 按 UID 给出远端解码帧和电平。OnTelemetryError 表示上报或统计异常。更新界面时切回 UI 线程。 |

房间默认使用 WASAPI 共享模式和 Multimedia 端点。在线麦克风及混音采用 48 kHz 单声道，实际设备格式单独记录。ASIO、独占模式、进程内录、伴奏和音效暂未接入在线发布轨道。[Windows API 与迁移说明](https://github.com/qssisok/catrtc-windows-sdk#readme)

**Windows 外放与音质**

1. 共享外放时默认启用 WebRTC 回声消除，参考信号取自送入播放缓冲的最终混音。处理只作用于麦克风，不额外开启自动增益、降噪和高通。媒体音量仍由系统控制。
2. 使用 `OnMediaSample` 检查 `AecEnabled`。开麦并收到近期播放参考后为 true。耳机、听筒和显式 `StudioDirect` 旁路。未发布时为空。外放时若一直为 false，先检查档位、输出端点及混音帧是否在增长。
3. 1.0.1 将手动创建 `CatRtcConfig` 时的默认档位改为 `MusicStereo`。网关显式下发的档位仍然优先。已有声卡或机架负责消回声的应用应显式选择 `StudioDirect`，避免重复处理。档位名不代表麦克风的实际声道数。
4. 验收时依次测远端单讲、近端轻声、双讲，在接收端比较回声和近端清晰度。切换耳机后先重新加入房间，确认旁路状态。长延迟和强反射可能令轻声变弱，音乐或演唱场景建议佩戴耳机试听。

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

Android 使用系统媒体音量。用 adb shell dumpsys audio 核对当前应用正在播放的 AudioTrack 的 USAGE_MEDIA，确认 MODE_NORMAL。Android 13 以下可能无法取得实际输出路由，空值按未知处理。

iOS 语聊房外放开麦时核对系统实际模式 Default、类别 PlayAndRecord、当前采样率和输入输出设备。纯收听时可能使用 Playback。本次 iPhone 开麦时系统采样率为 48 kHz，远端混音回调为 32 kHz，分别按实际值记录。检查媒体音量、AEC 和麦克风权限，不能仅凭 music_stereo 档位判断物理声道。单向无声时先比较发送端上行和接收端下行，再核对密钥、订阅、静音与本机播放路由。

Windows 在有真实输出设备时核对 WASAPI_SHARED_MULTIMEDIA、输出端点和系统媒体音量。开麦后检查输入与采样率。按 UID 查看远端解码电平，再查看本地混音输出帧和电平。设备无法提供的字段应为空。网关需要校验遥测凭证与房间、UID 的对应关系。

三端验收时让每端轮流单独发声，另外两端都应收到该 UID 的解码音频。然后三端同时开麦，每端依次闭麦、开麦、下麦、重新上麦。用同一时间段的上行、对端下行和逐轨声音交叉检查。多人同时说话时，下行包含多路流。

**验证范围**　[Windows x64 云测](https://github.com/qssisok/catrtc-windows-sdk/actions/runs/50257509476)覆盖两路加密音频、混音、麦位控制和模拟回声。30、57、90 毫秒延迟的合成信号测试中，回声衰减为 39.6 至 40.8 dB。该数据不能代表物理设备声学表现。跨端测试在 Mac 上载入同一 NuGet 包的 .NET 媒体核心，使用中文语音和模拟回声输入，与 Android 模拟器和 iPhone 真机进入同一房间。测试端点不填报 Windows 设备与路由字段。请在目标设备实测声卡、音量键、回声与听感。

## 09 · 版本与支持

**iOS 1.0.2**　修复下麦后重新上麦可能留在闭麦状态的问题。服务端确认麦位后再发起开麦操作。SDK 重建已撤权的发布连接时会核验当前业务意图和新连接权限。收到真实撤权时立即停发，需再次授权和主动开麦。请按实际发布状态显示麦克风图标。使用 CocoaPods 的旧项目请更新 Podfile 中的指定版本并运行 `pod update CatRTCKit --repo-update`。

**Android、Windows 1.0.1**　Android 新增周期性播放下的语音保护，`audioLevel` 改为编码前电平。若监控需要原始录音电平，应读取本地 `captureLevel`。Windows 新增共享外放回声消除。两端请重新编译宿主，检查依赖锁文件、路由与静音状态。

[iOS 1.0.1](https://github.com/qssisok/catrtc-ios-sdk/releases/tag/1.0.1) 补齐 SwiftPM 测试目录，音频实现与 1.0.0 一致。使用官方预编译 LiveKit 2.21.0。Android 1.0.0 默认使用在线房间，升级自预览版时传入 Android 应用上下文和网关，移除回环注入。Windows 1.0.0 接入在线房间。升级自 alpha 时重新编译，去掉旧版 catrtc_ffi.dll 的复制步骤，核对业务授权、开麦结果和遥测。升级时先在测试房运行完整的多端验收。回退时将依赖和锁文件一起恢复到已验证版本。

[反馈 iOS 问题](https://github.com/qssisok/catrtc-ios-sdk/issues) · [Android](https://github.com/qssisok/catrtc-android-sdk/issues) · [Windows](https://github.com/qssisok/catrtc-windows-sdk/issues)

反馈时提供 SDK 版本、设备型号、系统版本、复现时间、已脱敏的错误详情和操作步骤。请勿附带用户身份、音频内容、Token 或会话密钥。
