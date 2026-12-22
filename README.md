# CatRTC 语音 SDK 接入指南

适用于有自有业务账号、语聊房和麦位服务的应用。先让两位用户进入同一房间，再由业务服务端授权上麦。SDK 负责音频设备、媒体连接、发布订阅与质量采样。

| 平台 | 版本与安装方式 | 当前能力 |
| --- | --- | --- |
| iOS 15+ | CatRTCKit 1.6.0 · CocoaPods / SwiftPM | 媒体音、双声道伴奏、同一音轨动态调码率与残余回声处理 |
| Android 8+ | [Maven / AAR](https://github.com/qssisok/catrtc-android-sdk) 1.6.0 | 媒体音、双讲回声消除、语音降噪与弱网恢复 |
| Windows x64 | [NuGet](https://github.com/qssisok/catrtc-windows-sdk) 1.6.0 | .NET 8、WASAPI 共享媒体音、回声消除与伴奏 |

[在线开发者指南](https://qssisok.github.io/catrtc-ios-sdk/) · [iOS 发行版](https://github.com/qssisok/catrtc-ios-sdk/releases/tag/1.6.0) · [Android 发行版](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.6.0) · [Windows 发行版](https://github.com/qssisok/catrtc-windows-sdk/releases/tag/v1.6.0)

**三端可进入同一语聊房。** 按第 02、05、06 节安装并接入。第 08 节给出水晶球对账步骤，第 10 节包含 iOS 伴奏、变声与耳返示例。

## 01 · 接入前准备

1. 准备业务服务、CatRTC 网关、可达的 SFU 和两个不同的测试账号。SDK 包不提供托管的通话服务。请向你的服务运营方取得 HTTPS 网关地址。
2. 业务服务验证用户身份、房间成员资格与麦位。由可信服务签发短时会话，网关和 SFU 的服务端密钥只保留在服务端。代理层应覆盖客户端提交的身份与麦位提示。生产环境关闭开发模式的麦位同步。
3. 同一房间须路由至同一服务商和媒体集群。检查会话的 provider、roomId、uid、token、wsUrl。返回 agora 时交由已集成的声网引擎处理。不要向另一个引擎传递 CatRTC 的票据。
4. 将可达的 WSS 地址、音质档位和需要的加密参数一起交给客户端。启用帧加密时保证同房密钥与盐一致，验证配置完整性。不要在工单、埋点或日志里输出会话、密钥或完整请求地址。

**业务服务接入**

| 时机 | 接口和数据 |
| --- | --- |
| 登录与进房 | 业务后端先核验登录态和房间准入，再在内网调用 `POST /internal/v1/room/ticket`。请求头 X-CatRTC-Internal-Token 只在服务之间传递。提交 room_id、uid、scene，语聊房使用 party_voice。将 data.ticket 和 data.expire_at 返回给对应用户。 |
| 获取媒体会话 | 业务票有效期 5 分钟。宿主按账号和房间提供票据原文，过期前刷新。SDK 在 HTTPS 请求中带上 Bearer 业务票。用 `POST /v2/rtc/token` 取得媒体会话。遥测使用当前房间的 RTC 票。 |
| 上下麦 | 业务端对同一麦位原子仲裁。确认成功后调用 `POST /internal/v1/mic/grant`。下麦、被踢或超时走 `POST /internal/v1/mic/revoke`。闭麦仍可保留席位。 |
| 房间保活 | 后端每 30 秒调用 `POST /internal/v1/room/heartbeat`，提交 room_id、host_uid 和完整 active_mic_uids。空数组清空麦位，缺少该字段不会刷新麦位租约。默认租约 120 秒。生产环境不能依赖客户端遥测续租。 |
| 全房切换 | 收到通知后查询 `GET /v2/rtc/route?room_id=…`。仅按同房间更新版本切换，失败上报 `POST /v2/rtc/fallback` 带当前 route_version。单端网络失败时留在原服务商执行重连。 |

切换时先停发，核验同房同用户的新会话，再移交目标引擎。仅在业务麦位、SFU 授权和用户开麦意图都有效时恢复发布。宿主负责集成备用引擎。客户端不要携带内部管理密钥或通过本地开关补授权。

**1.6.0 多地域接入**

网关集群共享带有效期的节点状态。单个网关短时探测失败时，优先采用仍可到达节点的同伴的有效观测。新节点启动或故障节点恢复后，需要连续三次成功探测。排空节点停止接收新房，允许存量房继续。切换前再次核对房间版本、目标节点状态与容量，避免并发请求把一个房间带往不同节点。共享存储本身的高可用需另行部署。

1. 先升级网关与控制台，给每个媒体节点配置唯一节点 ID、地域和客户端可达的 WSS 地址。所有网关共用房间路由存储，同一房间各成员使用同一绑定。保留最后可用的回退提供商。节点人数是健康探测时的快照，容量预留要考虑突发入房。
2. 首位用户可传首选地域。调度器会核对节点健康、容量和是否停止新接入。已绑定的房间继续使用当前节点。单地域部署可省略偏好。客户端只使用受信网关返回的路由和票据，不自行切换媒体服务器。
3. 重新取票时重新核对账号、房间、路由版本和麦位权限。业务签票回调需要在会话期间保持可用。若网关选择其他提供商，先停止原发布，再交给对应引擎。不要向新节点重放旧票。已恢复的节点承接新房，活跃房无需立即切回。
4. 上线前演练主节点断开和仅管理面失联。分别确认同房成员迁到同一新版本、闭麦用户仍静音、无麦权用户无法发布、解码恢复和旧版本上报被隔离。生产部署还需验证独立故障域、跨网访问、容量余量、信令及业务服务容灾。

**加密语聊房的信令配置**

iOS 和 Android 优先让发布和订阅共享一个连接，便于协商 Opus 上行重传。iOS 在非语聊房或未加密时沿用原策略。反向代理应将 `/rtc/v1` 和 `/rtc` 的 WebSocket 升级请求及其校验路径 `/rtc/v1/validate`、`/rtc/validate` 发往同一媒体节点。请保留请求参数和原始状态码。

旧节点不提供新版入口时，HTTP 404 可使客户端回退到旧入口。遇到 401 或 403 应检查凭证和发布权限，不要统一改写为 404。回退后需重新核对上行重传协商。请在弱网环境同时观察上行首次发送丢包、实际重传和对端补偿，避免把零重传误判成零丢包。

**接收与重传策略**

业务仍调用原有入房、上下麦、闭麦和伴奏接口。先升级媒体节点、网关，再更新三端 SDK 及原生依赖。已有业务可以继续选用原音质档位。

- 接收端由每条订阅自己的 NetEq 调度播放。到包间隔异常、丢包补偿增多时，支持的接收器按轨增加缓冲下限。网络恢复后逐级释放。宿主不要在播放端再加固定延迟。上行码率和下行延迟分别调节。
- 网关运营方需在支持该版本的媒体节点启用音频重传预算。上行限制请求补发的序列号，下行限制重发字节。连续丢包下优先传递新音频，未及时恢复的缺口由解码器补偿。部署时同步比较实际重传、补偿和缓冲，只有原始发送码率下降不能证明修复有效。
- 外放时保持媒体音路径。在伴奏混入前对麦克风做回声消除和端侧神经降噪。模型内置预处理仍生效。专业直通模式会关闭人声处理，建议配合耳机或外置回声处理设备。硬件路由与降噪状态分别检查。

**发送码率策略**

无需业务定时改码率。应用仍然选择音质档位，SDK 根据当前发送轨的 RTCP 反馈和实际重传开销调整当前音频轨的编码上限。语聊房继续使用媒体音量，不随丢包切换通话模式。接收端独立处理晚到包、抖动和音频缺口。加密语聊房使用 Opus，避免重复 RED 封装。接收端可利用已协商的带内纠错和 NACK 重传，在数据迟到或无法恢复时采用播放补偿。重传取决于双方协商、媒体节点和往返时延。音频连续输出不代表每个原始包都已恢复。

| 音质档位 | 正常 good | 受限 strained | 较差 poor |
| --- | --- | --- | --- |
| 语音 | 48 kbps | 36 kbps | 24 kbps |
| 音乐 | 128 kbps | 96 kbps | 64 kbps |
| 声卡直通 | 192 kbps | 144 kbps | 96 kbps |

1. 上行丢包达到 3% 或 RTT 达到 250 ms，连续两次有效反馈后从正常档进入受限档。达到 10% 或 500 ms 时立即进入较差档。
2. 仅使用当前发送轨的有效报告。重新上麦后，旧发送器的反馈不参与判断。连续六次健康反馈后回升一级。反馈间隔随网络变化，六次不等于固定六秒。缺失 RTCP 时仍可因连续重传压力降档，但不会仅凭低重传回升。
3. 重连后验证发言权、静音选择与实际声道，再观察新轨道。仅下行有损时先查接收端，不根据本地扬声器的表现手动调低本机上行。
4. 升级时同时更新动态库、SDK 和监控网关。仅更新宿主代码可能仍加载旧的原生音频组件。建议清理旧版打包缓存后用一对测试账号核对收发。

**重传压力保护**

当实际发送达到 16 kbps，且同轨同一窗口内 0 ≤ 重传量 ≤ 发送量时，按 `tx_retransmit_kbps / tx_bitrate_kbps` 判断负担。连续两次达到 18% 进入受限档，连续两次达到 25% 进入较差档。保护触发后，仍达到 8% 的窗口阻止升档。无有效重传读数时沿用 RTCP 判断。单条重传告警用于定位风险，不等同于已切档。

例如发送 100 kbps，连续两窗各有 25 kbps 重传，即使上行丢包反馈为零，音乐轨的目标也会降到 64 kbps。观察重传回落后连续六次健康反馈升到 96 kbps，再经六次健康反馈升到 128 kbps。调档不会切换到通话音量。

**声道协商**

先升级房间使用的媒体服务，再升级网关和 SDK。普通语聊或带宽受限时可选单声道。音乐房请让主备 SFU 都支持在发布及更新 `catrtc-music-stereo` 麦克风轨时保留 Opus 立体声能力。通过双频回放验证后，网关才能向对应会话返回 `catrtc_config.stereo_supported=true`。混合部署时按房间的实际节点声明，不能全局假定支持。

| 条件 | 上行策略 | 水晶球 |
| --- | --- | --- |
| 语音档或进房前主动关闭立体声 | 请求单声道，左右伴奏等权下混 | `requested_channels=1`，无降级原因 |
| 音乐或声卡档，服务端未声明支持 | 兼容旧网关，发送单声道 | 请求 2，`channel_fallback=server` |
| 服务端支持，但采集处理链不支持 | 继续发送单声道 | 请求 2，`channel_fallback=capture` |
| 有证据表明媒体协商回落到一路 | 按实际协商发流 | 请求 2，`channel_fallback=negotiation` |
| 处理链和协商都支持 | 保留伴奏左右声道，单声道人声居中 | 有上行帧时 `tx_channels=2`，按 UID 核对 `rx_channels` |

只需在入房前设置偏好。iOS、Android 使用 `setMusicStereoEnabled(false)`，Windows 使用 `SetMusicStereoEnabled(false)`，传 true 恢复默认偏好。宿主手动构造配置时应透传同一份签票的路由版本、服务器能力与加密参数。更换媒体节点后重新取票建连，检查所有订阅的实际解码声道。

## 02 · iOS 安装

CatRTCKit 通过自己的 Specs 仓库发版，无需写入 CocoaPods 官方 Trunk。已有项目可保留 Podfile.lock，升级时按需更新指定依赖。新项目可优先选 SwiftPM。

使用 CocoaPods 1.16.2 和支持 Swift 6.2 工具链的 Xcode。将下列仓库加在 Podfile 顶部。保留项目原有的公共源及其他依赖，把目标名换成自己的工程名。

~~~ruby
source 'https://github.com/qssisok/catrtc-ios-sdk.git'
source 'https://cdn.cocoapods.org/'
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks!
  pod 'CatRTCKit', '1.6.0'
end
~~~

运行 `pod install --repo-update`，在 Xcode 打开生成的 xcworkspace。升级旧项目时执行 `pod update CatRTCKit CatRTCBindingLiveKit CatRTCBindingLiveKitWebRTC --repo-update`，并提交新的锁文件。安装会下载上游 LiveKit 2.21.0、RustLiveKitFFI 0.13.4 和 CatRTC 的 WebRTC 发行包。请移除重复的同名框架或其他来源的 WebRTC，避免链接到固定单声道的旧实现。

使用 SwiftPM 时，在 Xcode 的 Add Package Dependencies 中添加 `https://github.com/qssisok/catrtc-ios-sdk.git`，选择 Exact Version 1.6.0 和产品 CatRTCKit。一个应用目标只选一种安装方式。

在 Info.plist 添加 `NSMicrophoneUsageDescription`，说明用户开麦后将向同房成员发送声音。局域网开发联调按需配置 `NSLocalNetworkUsageDescription`。发布环境使用 HTTPS 和 WSS。

iPhone 的音乐档使用媒体音量。外放时应看到 `PlayAndRecord` 与 `Default`。内置麦克风支持立体声指向模式时 SDK 会尝试启用，外接输入沿用自身通道。单声道麦克风仍可叠加立体声伴奏。模拟器和 Mac 切片使用上游实现，适用于验证回退。使用 `CatGatewayClient` 自动读取能力。手动构造 `CatRTCSessionConfig` 时，按签票传入 `stereoSupported`，缺省按旧服务处理。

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

    init(gatewayURL: URL, listener: CatRTCEventDelegate,
         ticket: @escaping CatGatewayClient.TicketProvider,
         routeChanged: @escaping (CatRoomRoute) -> Void) {
        let gateway = CatGatewayClient(baseURL: gatewayURL, businessTicketProvider: ticket)
        engine = CatRTCEngineManager(gatewayClient: gateway)
        engine.delegate = listener
        engine.onRoomRouteChanged = routeChanged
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

    func listen(to uid: String, volume: Int, muted: Bool) -> Bool {
        guard room != nil, engine.setRemoteUserVolume(uid: uid, volume: volume) else { return false }
        return engine.setMuteRemoteAudioStream(uid: uid, mute: muted)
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

对单个用户调用 `audio.listen(to: uid, volume: 25, muted: false)`。音量范围 0 至 100。个人静音保留其音量，全局静音解除时仍应用个人选择。通过 `engine.onRemoteAudioSample` 逐路观察解码电平和本地播放设置。

使用底层 `CatLiveKitTransport` 自行管理房间时，在服务端确认麦位后调用 `reconcileSeatPermission(_:)`。闭麦时若本地权限滞后，SDK 会只读复核。该调用不会申请麦位或开启麦克风。意外断连时若原来只发伴奏，完整重建后保持闭麦，等待用户主动开麦并重新选择歌曲。

**iPhone 音频处理**

iPhone 真机组件按当前发送流的 SSRC 找到音频轨，修改同一发送器的参数并回读。参数不可用时保留 WebRTC 原生控制，模拟器、Mac 与 Catalyst 不提供此真机扩展。语聊房采用软件回声消除与降噪，在混入音乐之前跟踪人声噪声底。附加回声处理仅在连续采集帧与新鲜的播放参考高度相关时减去相应分量。宿主已有播放处理器时不会覆盖它。专业直通档旁路人声处理。发生噪声或回声时请先排除重复播放、重复开麦和多台外放设备相互串音。

## 04 · 保活、续期与状态同步

**iOS 地域偏好与观测**　初次签票时可传 `CatGatewayTokenRequest(roomId: roomID, preferredRegion: region)`。响应可读取 `region`、`nodeID` 和 `routeVersion`。仅当业务已获授权且确实知道运营商品牌时，设置 `gateway.telemetryCarrier`，UTF-8 不超过 48 字节。无需访问 SIM。底层传输直连时需向 `connect` 传入签票的路由版本，并调用 `startTelemetry` 绑定原网关，才能接收迁移提示。

接入带 routeVersion 的语聊房会话后，SDK 每 10 秒复核路由。服务商改变时先闭麦并触发 onRoomRouteChanged。宿主应及时释放旧连接，使用新票据进入目标引擎。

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

**1.6.0 · Android 8.0+ · arm64-v8a / armeabi-v7a · JDK 17**

用两个不同的 UID 加入同一语聊房，即可在 Android、iOS 和 Windows 之间收发语音。上麦后由用户控制麦克风，下麦后继续收听。网关与 SFU 由接入方部署。

**安装**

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

在应用模块的 build.gradle.kts 中合并以下配置。示例使用 AGP 8.5.2、Kotlin 1.9.24 和 JDK 17。开启 AndroidX，compileSdk 至少为 34，minSdk 至少为 26。Maven 会解析 LiveKit Android 2.32.0、WebRTC 150.7871.10、Oboe 1.9.3、OkHttp 和协程等依赖。单独复制 AAR 时需自行补齐。

~~~kotlin
android {
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("com.keke.catrtc:catrtc-android-sdk:1.6.0")
}
~~~

需要本地源时，从 [Android 发行页](https://github.com/qssisok/catrtc-android-sdk/releases/tag/v1.6.0) 下载 `catrtc-maven.zip`，按 SHA256SUMS 校验并解压至项目根目录的 catrtc-maven 文件夹。将第一个仓库的 URL 表达式替换为 `uri(rootDir.resolve("catrtc-maven"))`。第三方依赖仍从 Google Maven、Maven Central 和上述 JitPack 源获取。

**语聊房接入**

1. 使用经业务层认证的 HTTPS 网关。服务端校验身份、房间和麦位，覆盖客户端提交的身份提示，生产环境禁用开发麦位功能。不要在应用内保存服务端密钥。
2. 用 `CatGatewayClient("https://rtc.example.com") { ticketStore.currentTicket() }` 获取网关实例。由业务服务完成登录和房间准入校验，再向客户端签发短期业务票据。闭包每次返回当前房间的有效票据原文，不带 Bearer 前缀。取票、复网、查询路由与降级上报都会重新调用。业务凭证过期时请刷新，开发用的麦位提示与生产票据不能混用。遥测只使用 RTC 会话凭证。
3. 在后台线程调用 `gateway.fetchTokenSession(uid, roomId)`。以返回的房间、账号、服务商、声道能力和路由版本为准，其他服务商的会话应交给对应引擎。
4. 创建 RoomAudio，传入同一网关客户端、CatRtcEventListener 实现和采样处理函数。调用 join，收到 0 后以听众身份收听。避免在回调中做阻塞操作。
5. 用户点击上麦后，申请 RECORD_AUDIO 运行时权限。Android 12 及以上访问蓝牙设备信息时申请 BLUETOOTH_CONNECT。等待业务服务确认 SFU 已授权，再调用 takeSeat。主播默认可以保持闭麦，由用户主动开麦。
6. 闭麦调用 mute(true)，恢复时传 false。下麦立即停止本地发布，并让业务服务收回发布权限。退出页面或切换房间前调用 leave，等回调完成后再入房。

~~~kotlin
import android.content.Context
import com.keke.catrtc.*
import com.keke.catrtc.network.CatGatewayClient

// 在后台线程取票。可不指定首选地域。
fun requestSession(gateway: CatGatewayClient, uid: String, roomId: String, preference: String?) =
    gateway.fetchTokenSession(uid, roomId, preferredRegion = preference)

fun describeNetwork(s: CatMediaSample): String = listOfNotNull(
    s.joinMs?.let { "入房 ${it} ms" },
    s.firstAudioMs?.let { "首次远端音频 ${it} ms" },
    s.reconnectCount?.let { "已重连 ${it} 次" },
    s.emittedSamples?.let { "发出 ${it} 个接收样本" },
    s.audioHealth,
    s.captureGapMs?.let { "采集间隔 ${it} ms" },
    s.playoutGapMs?.let { "播放前间隔 ${it} ms" },
    s.schedulerGapMs?.let { "调度迟到 ${it} ms" },
    s.networkState,
    s.txTargetKbps?.let { "发送上限 ${it} kbps" },
    s.txKbps?.let { "发送实测 ${it.toInt()} kbps" },
    s.concealedSamples?.let { "补偿 ${it} 个样本" },
    s.jitterBufferMs?.let { "实际缓冲 ${it} ms" },
    s.jitterTargetMs?.let { "目标缓冲 ${it} ms" },
    s.txRetransmitKbps?.let { "上行重传 ${it} kbps" },
    s.rxNackCount?.let { "下行 NACK ${it} 次" },
    s.neuralNsEnabled?.let { if (it) "本期执行了神经降噪" else "本期未执行神经降噪" },
    s.nsEnabled?.let { if (it) "人声降噪已开" else "人声降噪已关" }
).joinToString(" · ")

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

    val music = MusicControls(rtc)

    fun join(config: CatRtcSessionConfig, result: (Int) -> Unit) {
        require(config.provider == "catrtc")
        rtc.joinRoomAudio(config, result)
    }

    fun takeSeat(accepted: (Boolean) -> Unit) =
        rtc.setRoleType(CatRole.BROADCASTER, accepted)

    fun mute(muted: Boolean) = rtc.setMuteLocalAudioStream(muted)

    fun muteRemote(uid: String, muted: Boolean) = rtc.setMuteRemoteAudioStream(uid, muted)
    fun volume(uid: String, value: Int) = rtc.setRemoteUserVolume(uid, value)
    fun muteAll(muted: Boolean) = rtc.setMuteAllRemoteAudioStreams(muted)
    fun observePeerAudio(handler: (CatRemoteAudioSample) -> Unit) {
        rtc.onRemoteAudioSample = handler
    }
    fun observeRoute(handler: (com.keke.catrtc.network.CatRoomRoute) -> Unit) {
        rtc.onRoomRouteChanged = handler
    }
    fun refreshRoute() = rtc.refreshRoomRoute()
    fun resumeMedia() = rtc.resumeMediaAfterInterruption()

    fun dropSeat(done: (Boolean) -> Unit) {
        mute(true)
        rtc.setRoleType(CatRole.AUDIENCE, done)
    }

    fun refresh(token: String) = rtc.refreshAuthInfo(token)
    fun leave(done: () -> Unit) = rtc.leaveChannel(done)
}
~~~

**1.6.0 采集与播放连续性**

接入 `joinRoomAudio` 后自动监测。已有 1.5.0 项目更新依赖并重新编译即可。为开启自动恢复，把可持续签发当前身份、房间和麦权的 `CatGatewayClient` 传给引擎。通过 `onMediaSample` 读取下表字段，升级网关后可按 `callId` 和 `sampleSeq` 对照水晶球。

| CatMediaSample | 水晶球 | 说明 |
| --- | --- | --- |
| `publishWaitMs` | `publish_wait_ms` | 已连接且应发送时，当前音轨等待首个可确认的 RTP 包进度的时间。对当前发送源做两次独立计数，确认发送包数增长后省略。不能将缺少发送包简单判为麦克风静音。 |
| `captureGapMs` | `capture_gap_ms` | 有授权且已打开麦克风时，本地音轨 PCM 回调的最大间隔（毫秒），包括最近一帧至采样时的等待。 |
| `playoutGapMs` | `playout_gap_ms` | 有可听的远端订阅时，播放前 PCM 回调的最大间隔（毫秒）。不能证明设备扬声器实际出声。 |
| `schedulerGapMs` | `scheduler_gap_ms` | 工作线程与主线程每 100 ms 一次心跳，本周期超出预定间隔的最大毫秒数。 |
| `captureRestarts`、`playoutRestarts` | `capture_restarts`、`playout_restarts` | 因该方向停顿重建并已确认新回调的累计次数。新通话归零，普通重连不计。 |
| `audioHealth` | `audio_health` | `healthy`、`scheduler_late`、`capture_stalled`、`playout_stalled`、`recovering`。表示本周期观察到的事件，结合相邻窗口和恢复计数判断当前状态。 |

音频电平为零的有效帧仍算进度。闭麦、仅伴奏、失去麦权时不监测人声采集。静音全部远端、没有可听订阅时不监测播放。音频焦点中断和连接中断时暂停两项监测。无适用数据的间隔留空。

当调度迟到至少 250 ms，SDK 先等待 1 秒稳定期。正常调度下，回调停顿至少 750 ms（启动首帧允许 2.5 秒）会触发网关重新取票，同一次通话最多每 15 秒尝试一次。签票期间如果帧已恢复、权限或用户操作发生变化，SDK 会重新判断。持续故障时，SDK 用新票重建房间和音频设备，双向音频会短暂中断，沿用原通话 ID。恢复发布前重新核对麦权、系统录音权限、静音选择和回声处理状态。网关不可用时保留现有连接并继续监测。宿主无需针对单条告警重复入房。

**1.5.0 通话质量与跨节点恢复**

从 1.4.0 升级时，更新依赖并重新编译宿主和所有调用取票方法、会话配置构造或 `copy` 的模块。旧网关可继续接入，展示新增指标、跨地域分配和主动迁移需同步升级服务端。

使用同一个 `CatGatewayClient` 获取会话并创建引擎。`preferredRegion` 只向网关建议新房地域，已有房间按网关绑定加入。会话的 `region` 和 `nodeId` 是可选的逻辑标识，接入方不能据此拼接地址。网关根据已验证的凭证确认地域、节点和路由版本。

收到成功遥测回执里的 `data.rejoin_required = true` 时，SDK 通过原网关重新取票，同一时间只触发一次切换。新票的房间和用户必须匹配，跨节点切换还要求路由版本更新。旧房间先停止发送，成功连接新房间后根据新麦权和用户当前静音状态决定是否恢复发布。离房、换房或凭证已更新后的陈旧回执会被忽略。普通续票继续使用原接口。旧网关未提供迁移指令时保留原有断线恢复机制。

| CatMediaSample | 水晶球 | 核对方法 |
| --- | --- | --- |
| `carrier` | `carrier` | 只有宿主获用户授权后设置 `gateway.telemetryCarrier = brand` 才会随事件上报。品牌名称最多 48 个 UTF-8 字节。赋值 `null` 后停止上报，SDK 不读取 SIM 信息或推断运营商。 |
| `callId` | `call_id` | 一次显式入房对应一个随机 UUID。自动恢复沿用，同一用户退出后再入房会更换。 |
| `sampleSeq` | `sample_seq` | 入房事件占用序号 1，周期采样和离房事件继续递增。上报未送达会出现缺号，不能直接当成音频丢包。 |
| `joinMs` | `join_ms` | 从 SDK 发起连接到确认首次进入媒体房的单调时钟耗时，单位为毫秒。 |
| `firstAudioMs` | `first_audio_ms` | 从同一起点到首次远端 PCM 解码回调的耗时，包含等待他人发布的时间。静音帧也计入，未收到帧则缺省。 |
| `reconnectCount` | `reconnect_count` | 仅累计已完成的媒体重连。首次连接、失败的重试和单独续票均不计入。 |
| `emittedSamples` | `emitted_samples` | 当前接收轨道的 WebRTC 抖动缓冲发出样本数增量之和。首次观测、换轨、缺测或计数器重置时缺省。 |

用 `callId` 和 `sampleSeq` 对齐客户端同一事件与水晶球记录。计算补偿占比时，在两种计数都有实测值的相同窗口内，用 `concealedSamples` 的总和除以 `emittedSamples` 的总和。分母为零时不计算。首帧回调并不能确认用户已经听到扬声器声音。

**弱网和语音处理**

从 1.3.0 升级时，只需更新依赖并重新编译。原有入房、授权、麦位和音乐控制调用保持不变。在 `onMediaSample` 回调里读取新字段，例如用示例的 `describeNetwork(sample)` 展示本期可用数据。旧网关和旧看板需同步升级才能展示全部新增指标。

| CatMediaSample | 水晶球 | 说明 |
| --- | --- | --- |
| `jitterBufferMs` | `jitter_buffer_ms` | 接收端本周期的平均实际缓冲时长，单位为毫秒。 |
| `jitterTargetMs` | `jitter_target_ms` | 接收端本周期的平均目标缓冲时长，单位为毫秒。 |
| `txRetransmitKbps` | `tx_retransmit_kbps` | 本次发布音轨实际重传字节增量折算的上行 kbps。 |
| `rxNackCount` | `rx_nack_count` | 接收端本周期发送的 NACK 报告次数。一份报告可请求多个包，不能据此计算恢复包数。 |
| `neuralNsEnabled` | `neural_ns_enabled` | 本周期发声时至少有一帧麦克风数据实际执行神经推理。静音、静音帧旁路、模型不可用或只用传统算法时为 false，无采集时可为空。 |
| `txTargetKbps` | `tx_target_kbps` | 当前音频 RTP 发送器实际回读的编码上限。与包含冗余、编码波动和拥塞控制影响的实测 `txKbps` 分开显示。 |
| `networkState` | `network_state` | 根据新鲜上行 RTCP 或持续重传压力选择的档位。没有可用证据的周期留空。 |
| `nsEnabled` | `ns_enabled` | 当前人声降噪是否工作。仅发伴奏时为 false，未发布时留空。 |
| `concealedSamples` | `concealed_samples` | 所有活动接收音轨本周期由解码端补偿的样本数增量。首次观测、订阅集合变化、计数器重置或缺失时留空。数值 0 表示本周期实测没有补偿。 |

**缓冲与重传**　WebRTC 的 NetEq 按到包情况动态调整播放缓冲，启用积压时加速追赶。Android 的当前 WebRTC 接口未开放逐接收器的目标延迟设置。上述毫秒数由所有活动接收流的累计时长增量之和除以实际发出样本数增量之和，再换算并四舍五入。首次采样、换流、计数缺失或回退时相应结果为空。未发出样本时无时延均值。目标和实际缓冲都不代表端到端时延。

接收者核对两种缓冲值、NACK 和补偿样本数，发送者核对当前轨道的重传和总码率。同房其他人的下行重传由媒体节点负责。SDK 不把对端的 NACK 当成本机上行重传。媒体节点上的重传限流需要对应服务端支持。缺测保留空值，实测增量为零才显示 0。

**弱网恢复**　SDK 在同一条发送轨上修改编码预算，保留媒体音路由、声道选择和麦位状态。音乐档的 `good / strained / poor` 分别对应 128 / 96 / 64 kbps，语音档为 48 / 36 / 24，声卡档为 192 / 144 / 96。单次上行丢包率达到 10% 或往返时延达到 500 ms 时进入 poor。连续两份报告达到 3% 或 250 ms 时从 good 转为 strained。连续六份健康报告上调一级。重上麦或恢复发布后，SDK 只使用当前发送器、本次发布开始后的反馈。在第一份有效报告到达前，`txLossPct` 留空。发送器只有在参数回读成功后才报告上限。读取或修改失败时保留现有发送轨。

1.6.0 还独立监测上行重传。当前音轨实测发送总码率至少为 16 kbps 时，重传码率占比连续两个窗口达到 18% 时至少进入 strained，连续两个窗口达到 25% 时进入 poor。重传计数可独立触发降档。因重传触发保护后，占比仍达 8% 时暂停升档。低于 8% 后仍需六份新鲜、健康的 RTCP 报告才能回升一级。无有效重传测量时沿用 RTCP 规则，重复的 RTCP 报告不计数。

在加密媒体房中，首次发布前短暂等待并发订阅绑定。麦克风回调、开麦授权和信令连接都不能证明已成功发包。SDK 只用当前发布和发送源的 RTP 发包增量确认媒体就绪，正常静音电平不会触发恢复。若连续 5 秒仍无进展且有多个有效观察机会，SDK 将向网关重新获取当前权限，再复核发包进度。未出现迟到的首包且仍有发布意图时，才会重建传输。该路径最多尝试两次，失败后通过 `onConnectionFatalError` 报告 `ICE_MEDIA_FAILED` 和 `audio_publish_timeout`。没有注入网关时由宿主处理该错误。彻底闭麦、下麦和离房均会取消等待，仅闭人声且继续发送伴奏时保持对发送进度的监测。

加密媒体房关闭上行 RED 封装并请求单连接模式，以便在发布和订阅两个方向协商 Opus NACK。请确保信令反向代理将 `/rtc/v1` 和 `/rtc` 的 WebSocket 升级请求转发到相同的媒体节点。旧节点仅支持双连接时，未提供的 `/rtc/v1` 路径应返回 HTTP 404，LiveKit Android 2.32.0 才会自动切回 `/rtc`。401、403 需排查凭证和权限，其他拒绝需修复代理或服务端配置。不要把鉴权错误改写为 404，避免掩盖鉴权失败。详见 [LiveKit 单连接兼容说明](https://github.com/livekit/client-sdk-android/pull/1081)。回退后上行可能没有 NACK，SDK 按当前发布轨的实测 RTCP 报告调档。上线前请验证加密、开闭麦与重连，按 [Opus NACK 协商规则](https://github.com/livekit/client-sdk-android/pull/1072) 检查音频段双方是否都支持 NACK，并在可控丢包环境中核实实测重传码率与对端补偿样本。未加密房保留原有 RED 请求。两种场景都保留 Opus 带内纠错协商和 WebRTC 丢包补偿。NACK 重传取决于接收端与媒体节点的实际协商。排查时应同时核对接收端的 NACK、丢包、FEC 和补偿计数。上行目标与实测码率之差无法说明重传是否成功。适配层使用 LiveKit Android 2.32.0 的 JVM 音频发送器接口。强制覆盖 LiveKit 或 WebRTC 版本前，需重新验证动态调整、回读和断网重连。

**人声处理**　双声道音乐档下，麦克风先通过独立回声消除，再进入本地降噪和音效处理，最后才混入左右伴奏。回声参考来自真实远端播放和本地伴奏。算法在最近的播放历史中检索主反射，连续确认清晰的时延变化后切换参考点并重建自适应滤波。双讲和有歧义的周期信号不会单独触发切换。设备路由变化、静音和撤麦时重置处理历史。

降噪使用 [Xiph RNNoise v0.1](https://github.com/xiph/rnnoise/tree/v0.1) 内置模型和 SpeexDSP 频谱估计，结合谐波连续性、语音概率和噪声底保护近讲人声。两条处理支路共享一帧 10 ms 的对齐延迟。模型不可用时保留可用的传统降噪。语音和兼容单声道路径使用 WebRTC 回声消除，48 kHz 单声道处理可用时再单独处理人声。声卡直通绕过 3A，网关 `device3APolicy.aiNsLevel = 0` 关闭降噪。库的来源和本地修改见 [CMake 构建文件](https://github.com/qssisok/catrtc-android-sdk/blob/v1.6.0/src/main/cpp/CMakeLists.txt)，AAR 的 assets 包含两个第三方许可。

运行 `sh src/test/cpp/run.sh` 可以复现受控音频测试，包括多次反射、32 → 290 → 58 ms 路径切换、近讲起音和持续双讲。它使用合成信号测量回声衰减、信号相关性和语音增益。实机扬声器、系统音效和非线性失真需要在目标设备另行复核。

**娱乐音频**

从 1.1.0 升级时，请同步更新依赖并重新编译宿主和使用会话配置、远端采样的模块。优先使用网关返回的完整会话配置，自建配置时保留 `stereoSupported`。房间音乐控制和入房使用同一个 `CatRtcEngineImpl` 实例。音乐混音仅供 `joinRoomAudio` 房间使用。

**如何选择声道**　语音档请求单声道，音乐和声卡档默认请求立体声。仅当会话明确返回 `stereo_supported=true` 时尝试双声道发布。需要限制上行带宽时，在 `joinRoomAudio` 前调用 `setMusicStereoEnabled(false)`。伴奏左右等权合成单声道，音乐档仍保留立体声接收和本地立体声伴奏。设置对同一引擎的后续进房及重连持续生效，离房后传 `true` 可恢复。已在房间内调用返回 `false`，不会重启录音。

上麦、等待授权并开麦后再开始播放。以下示例在主线程调用，传入本机私有目录的 PCM16 WAV 文件路径。支持单声道或双声道、8 至 48 kHz，建议使用 48 kHz。SDK 在后台读入音频数据，单曲 PCM 上限 64 MiB，使用低内存设备时建议缩短音源。负数循环播放，0 和 1 都播放一次。加载失败返回 -4，未授权返回 -5。返回 0 表示文件加载成功，发布与解码需另看采样。

~~~kotlin
class MusicControls(private val rtc: CatRtcEngineImpl) {
    fun beforeJoin(stereo: Boolean = true): Boolean = rtc.setMusicStereoEnabled(stereo)

    fun start(wavPath: String, done: (Int) -> Unit) {
        rtc.adjustAudioMixingPlayoutVolume(65)
        rtc.adjustAudioMixingPublishVolume(80)
        rtc.setVoiceEffect(CatVoiceEffect.BRIGHT)
        rtc.setReverb(CatReverb.ROOM)
        rtc.playBackgroundMusic(wavPath, 1, done)
    }

    fun monitor(enabled: Boolean): Boolean {
        rtc.setInEarMonitoringVolume(35)
        return rtc.enableInEarMonitoring(enabled)
    }

    fun muteVocal(muted: Boolean) = rtc.setMuteLocalMicIgnoreMusic(muted)
    fun pause() = rtc.pauseAudioMixing()
    fun resume() = rtc.resumeAudioMixing()
    fun seek(ms: Int) = rtc.setAudioMixingPositionMs(ms)
    fun position() = rtc.getAudioMixingCurrentPositionMs()

    fun reset() {
        rtc.stopAudioMixing()
        rtc.enableInEarMonitoring(false)
        rtc.setVoiceEffect(CatVoiceEffect.ORIGINAL)
        rtc.setReverb(CatReverb.OFF)
    }
}
~~~

- 本地和推流音量独立调整，范围均为 0 至 100。仅闭人声时，麦克风样本与混响尾音被屏蔽，已授权的伴奏仍可发布。单轨混音依赖 Android 录音时钟，系统仍可能显示录音指示。调用 `setMuteLocalAudioStream(true)` 禁止整个上行，本地伴奏继续。此时仅恢复人声会返回 -5，须由用户显式恢复整个上行。下麦、失去发布权或离房停止伴奏和耳返。
- 变声可选 ORIGINAL、BRIGHT、DEEP，混响可选 OFF、ROOM、HALL。耳返默认关闭，只播放本机处理后的人声。仅确认有线耳机或 USB 耳机为媒体输出时允许开启。无法确认路由返回 false。Android 12 及以前需要在本机伴奏播放期间确认路由。外放、蓝牙和普通 USB 音箱均不启用耳返。
- `onMediaSample` 的 `music` 包含伴奏状态、进度、两个音量、实际混入发布轨的标记、耳返和音效及实际送编码的 PCM 声道数。仅闭人声时 `muted` 为 true，人声电平缺省。对端解码结果通过接收端 `onRemoteAudioSample` 核对。声道数缺省表示当期没有可用帧。
**声道、回声与监控**

1. 上行、下行和播放端点分别测量。`requestedChannels` 表示本地请求，`music?.txChannels` 是实际送编码的 PCM 声道数，`remoteAudio[i].rxChannels` 来自对应远端的解码回调，`playoutChannels` 来自 AudioTrack 的实际播放回调。缺省表示当期没有有效测量。两个声道也可能承载完全相同的样本，核验时应让源文件左右声道播放不同频率，并在对端分别测量两种频率的左右能量。
2. 兼容 SFU 须在发布和更新名为 `catrtc-music-stereo` 的麦克风音轨时保留双声道设置。请求双声道但只能使用单声道时检查 `channelFallback`。旧网关缺少能力或明确不支持时为 `server`，设备、处理链或强制回声策略不支持时为 `capture`，双声道采集后实际协商为单声道时为 `negotiation`。用户主动选择单声道不算降级。采集链不可用时保留 WebRTC 单声道回声消除。重新建连会按新会话重新判断。
3. 音乐档使用自动回声策略且双声道可用时，独立原生滤波器先处理麦克风，再混入左右伴奏。回声参考取自 WebRTC 实际播放 PCM 和已写入本地播放器的 PCM。不会在混合后的总线上重复做回声消除，混入音乐期间也不会对整个音乐总线降噪。单声道路径继续使用 WebRTC 消除回声，随后处理人声并混入伴奏。声卡直通和服务端明确关闭回声消除时不启用该处理。
4. `captureLevel` 测量原始录音。双声道下 `audioLevel` 测量回声处理、变声和混响后的人声，不包含伴奏。独立原生路径的 `echoProcessedFrames` 是本周期通过滤波器的采样帧数，仅供本机诊断。麦克风单独静音时仍可处理被清零的采集帧。不能从框架音轨自身的回声开关推断整条链路的状态。
5. WebRTC 的 Opus 立体声解码开关是进程级设置。此版在每次创建房间（含断网后重建、切换备用地址）前通过 `initializeFieldTrials` 启用 `WebRTC-Audio-OpusDecodeStereoByDefault`，保留所依赖 LiveKit 的默认选项。该入口已被 WebRTC 标记弃用。宿主若自行配置同一 WebRTC 库，或升级 LiveKit，请复测首进房、退房重进与断网重连后解码和实际播放的左右分离。
6. 原生滤波器使用 [SpeexDSP 1.2.1](https://www.speex.org/downloads/) 的多通道回声消除模块。[许可](https://github.com/qssisok/catrtc-android-sdk/blob/v1.6.0/src/main/cpp/speexdsp/COPYING)随源码及 AAR 内的 `assets/catrtc-speexdsp-LICENSE.txt` 分发。支持 arm64-v8a、armeabi-v7a。开发机运行 `sh src/test/cpp/run.sh` 可检查合成延迟回声与双讲人声，仍需在目标设备上实测外放。

**1.1.0 接入与升级**

升级时请重新编译宿主及使用会话类型的模块。会话新增 `routeVersion`。提供网关后，语聊房每 10 秒复核一次服务端路由，退房后自动停止。收到切换通知或应用返回前台时调用 `refreshRoomRoute()` 立即复核。也可以在后台调用 `gateway.fetchRoute(uid, roomId)` 独立查询。当收到服务商变化的更新版本时，SDK 关闭旧媒体并回调 `onRoomRouteChanged`。宿主应重新取同房同账号的最新票据，交给目标引擎或 `CatRtcDualEngineRouter.hotSwitchProvider`。调用 `reportFallback` 时附上当前 `routeVersion`。请求超时、单人断网和客户端错误不触发自行换引擎。媒体重连时只查询当前授权，重连后遵循最新开闭麦选择。

- 选择某个 UID，只在本机调整其播放音量。音量范围 0 至 100，默认 100。单人静音保留原音量，解除全体静音后仍尊重个人静音。对方重新订阅和同房断线重连时保留设置，离房清空。
- `onRemoteAudioSample` 每秒按 UID 回调订阅音频的解码帧数、解码电平、有效静音和个人音量。`muted` 为本机全局或个人静音，远端主动闭麦请看 `onRemoteAudioMuted`。解码有声时，本地播放仍可能被静音。
- 语聊房使用系统媒体输出设备，不强制切换通话模式。短暂焦点丢失会暂停收听和发送，焦点恢复后只在角色、授权和开麦选择仍有效时恢复。永久失焦后，在前台由用户操作调用 `resumeMediaAfterInterruption()` 请求恢复收听，用户主动开麦后再发送。通过 `onMediaInterruption` 监听状态。

**状态、错误和监控**

角色回调成功表示本地接受了角色变更。发送人声时，onMediaSample 中的 muted 为 false。闭人声后仍可能发布伴奏，请同时检查 music?.bgmPublishing。对端用 decodedFrames 和 decodedLevel 检查是否有声。每秒采样，txKbps 和 rxKbps 为 RTP 差分码率。空值表示暂时没有可用测量。传入 gatewayClient 后自动上报水晶球，按房间和 UID 对照上下行。监控不上传语音内容。

| 回调或错误码 | 接入动作 |
| --- | --- |
| onRemoteUserJoined / onRemoteUserLeft | 更新成员列表，远端音频自动订阅。 |
| onRemoteAudioMuted | 同步远端麦克风状态，结合业务麦位事件显示席位。 |
| onTokenPrivilegeWillExpire | 在后台为同一用户和房间申请新票据，调用 refresh 更新监控票据和提醒。媒体信令由 LiveKit 管理。身份、密钥或服务商变化时退房重进。 |
| onConnectionFatalError | 记录错误码和脱敏原因，先处理权限或网络问题，避免循环重试。 |
| -5 / 1001 / 1002 | 分别检查发布授权、系统录音权限和音频设备。授权恢复后需重新主动开麦。 |
| 2004 | 服务端确认已切换引擎且未设置 onRoomRouteChanged 时通知宿主，重新查询房间路由和票据。 |
| 2001 / 2002 | 分别检查入房连接和已建立的媒体连接，确认网关、地址、身份、网络和同房加密配置。 |

语聊房使用 joinRoomAudio，使用媒体音量，申请 48 kHz。通过 AudioManager 的 MODE_NORMAL、活动播放的 USAGE_MEDIA 和当前音频设备核对实际路由。joinAudio 面向一对一通话。请勿同时运行其他录音引擎。Oboe 本地混音、音效和声卡控制暂未接入房间发布轨道。

**如何排查有上行但对端无声**

1. 先看业务麦位、发言权限和 muted。闭麦、下麦或权限被收回时不会补偿或自动开麦。完整重连后 SDK 会再次核对本地开麦意图。
2. 在语聊房开麦时，对比同一秒的 captureLevel 与 audioLevel。前者取自采集回调，后者从 1.0.1 起取自音频处理后、编码前的电平，取值 0 至 100。两者都低时先查麦克风、系统权限和是否有其他应用占用。空值表示没有测量。
3. 如果采集有声、处理后接近零，记录远端播放内容、路由、aecEnabled、echoRecoveryCount，结合对端 decodedLevel 和 decodedFrames 定位。持续强纯音或 10 毫秒重复波形可能让软件回声消除过度压制近端语音。1.0.1 在 48 kHz 单声道、参考稳定且连续过度抑制时，去除周期性分量后补偿近端信号。回声消除保持开启，正常帧不修改。建议在目标设备复核音乐、移动外放与轻声双讲。
4. 水晶球按 UID 核对 audio_level、aec_enabled、码率、路由、麦位与静音状态。aecEnabled 在独立回声路径表示本周期确实处理过采集帧，在 WebRTC 路径表示采集轨的回声消除配置，不能用来估算衰减量。自 1.1.0 起，水晶球按实际采样上报 capture_level 和 remote_audio（最多 64 人）。renderLevel 与 renderFrames 是本机 WebRTC 混音参考，空值表示没有测量，不能代表实际扬声器声压。每周期补偿的 10 毫秒帧数 echoRecoveryCount 仅供本地诊断。新增诊断值不参与 Kotlin 数据类的 copy 和相等性比较，持久化时请单独提取。

**跨端验证范围**　Android 15 模拟器和 iPhone 真机在独立测试房完成了媒体路由、麦位控制、静音、加密收发和监控核对。1.2.0 在模拟器与 Windows 同一 .NET 媒体核心之间用左右不同频率的伴奏核对了双向声道分离，并在模拟器端核对了最终 AudioTrack 播放回调。模拟器的虚拟麦克风在长时间采集时曾返回全零样本，独立 AudioRecord 应用中也能复现。连续双向测试使用测试应用在安卓录音回调叠加的已知语音，正式包不带测试音。请在目标真机上复核长时采集、外放回声和听感。

[三端指南](https://qssisok.github.io/catrtc-ios-sdk/) · [提交问题](https://github.com/qssisok/catrtc-android-sdk/issues)

## 06 · Windows 接入

**Keke.CatRTC.Net 1.6.0 · .NET 8 · Windows x64**

在 Windows 桌面应用中加入 CatRTC 语聊房，收听远端音轨，获得麦位授权后发布麦克风音频。与 Android、iOS 同房时，各端使用同一房间 ID、同一服务商和一致的房间加密配置，每个终端使用独立的 UID 和短期 Token。

**安装**

将应用项目设为 `net8.0-windows10.0.20348.0`，以 `win-x64` 运行和发布。在项目目录打开 PowerShell，添加免登录的 CatRTC NuGet 源，并保留 nuget.org 以还原依赖。已配置新源时只需执行最后一行。旧版使用同名源时，将第一条源管理命令换为 `dotnet nuget update source CatRTC --source https://qssisok.github.io/catrtc-ios-sdk/nuget/index.json --configfile .\nuget.config`。

~~~powershell
if (!(Test-Path .\nuget.config)) { dotnet new nugetconfig }
dotnet nuget add source https://qssisok.github.io/catrtc-ios-sdk/nuget/index.json --name CatRTC --configfile .\nuget.config
dotnet add package Keke.CatRTC.Net --version 1.6.0
~~~

NuGet 会还原 Livekit.Rtc.Dotnet 0.1.8 和 NAudio、NAudio.Wasapi、NAudio.Asio 2.2.1。部署时保留 `dotnet publish -c Release -r win-x64` 的完整输出，包括 `livekit_ffi.dll`、`catrtc_livekit_ffi.dll` 和 `catrtc_rnnoise.dll`。也可从 [GitHub Releases](https://github.com/qssisok/catrtc-windows-sdk/releases) 下载对应版本的 nupkg，按 SHA256SUMS 校验后加入本地 NuGet 源。

**进房与麦位操作**

示例用于 .NET 控制台项目。将参数依次设为业务网关 HTTPS 根地址、当前用户 UID 和房间 ID。网关需支持 CatRTC 的取票和遥测接口。示例从进程环境变量 `CATRTC_ROOM_TICKET` 读取短期业务票，仅供联调。正式项目将 `BusinessTicketProvider` 替换为用登录会话向业务后端换取最新房间票的异步方法。生产环境由服务端核验身份和麦位，客户端不保存签名密钥。

~~~csharp
using System;
using System.Threading.Tasks;
using Keke.CatRTC.Net;
using Keke.CatRTC.Net.Protocol;

if (args.Length != 3) throw new ArgumentException("需要网关地址、UID 和房间 ID");
using var gateway = new CatGatewayClient(new Uri(args[0]))
{
    // 可选。只对新建房间提供地域偏好。请换成部署方提供的地域标识。
    PreferredRegion = Environment.GetEnvironmentVariable("CATRTC_PREFERRED_REGION"),
    BusinessTicketProvider = ct => Task.FromResult(
        Environment.GetEnvironmentVariable("CATRTC_ROOM_TICKET")
        ?? throw new InvalidOperationException("缺少房间业务票"))
};
await using var rtc = new CatRtcEngine(gateway);

rtc.OnConnectionFatalError += (code, reason) =>
    Console.Error.WriteLine($"RTC {code} {reason}");
rtc.OnTelemetryError += kind => Console.Error.WriteLine($"遥测异常 {kind}");
rtc.OnMediaSample += s => Console.WriteLine(
    $"{s.Role} muted={s.Muted} mode={s.AudioMode} tx={s.TxKbps:F1} rx={s.RxKbps:F1} kbps " +
    $"target={s.TxTargetKbps} state={s.NetworkState} ns={s.NsEnabled} concealed={s.ConcealedSamples} " +
    $"requested={s.RequestedChannels} sent={s.TxChannels} output={s.PlayoutChannels} fallback={s.ChannelFallback}");

var config = await gateway.FetchJoinConfigAsync(args[1], args[2]);
if (config.Provider != "catrtc")
    throw new InvalidOperationException("请按业务返回的服务商路由");
// 沿用网关的音质档位。音乐和声卡档需要单声道上行时传 false。
if (!rtc.SetMusicStereoEnabled(true))
    throw new InvalidOperationException("请在进房前选择声道");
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

- **进房**默认是听众，自动订阅、播放远端音频，不打开麦克风。已有业务服务端下发的 `CatRtcConfig` 时可直接传给 `JoinRoomAudioAsync`。启用房间加密时须同时传入密钥与盐。请勿记录完整配置或 Token。
- **上麦和开麦**分两步。先由业务服务授予麦位及麦克风发布权限，再调用 `seat` 对应的方法切换本地角色。仅当 `open` 返回 `true` 时才将界面更新为开麦。未获发布权限可能收到 `-5`。
- **闭麦和下麦**都停止采集并保持收听。闭麦保留麦位，可再次开麦。下麦取消发布并切回听众，宿主还需调用自己的业务接口释放麦位。服务端撤销发布权限后，需要重新获权、上麦、开麦。
- **仅关闭远端播放**可调用 `SetMuteAllRemoteAudioStreams(true)`，恢复时传 `false`。远端仍可被订阅和解码。
- **长会话**在进房前订阅 `OnTokenPrivilegeWillExpire`。收到提醒后向业务服务获取同房、同 UID 的新凭证并调用 `rtc.RefreshAuthInfo(newToken)`。这会更新网关请求凭证和到期提醒，媒体重连凭证由 LiveKit 管理。房间或密钥变化时应退房后重新进房。
- 事件可能在工作线程触发。更新界面时切回 UI 线程，避免阻塞回调。切房前等待 `LeaveChannelAsync()` 完成，最终释放引擎后再释放网关。

**按用户调音与屏蔽**

~~~csharp
bool changed = rtc.SetRemoteUserVolume("1002", 25);
bool silenced = rtc.SetMuteRemoteAudioStream("1002", true);
bool restored = rtc.SetMuteRemoteAudioStream("1002", false);
~~~

调节只影响当前听众，取值是 0 至 100 的线性音量，默认 100。例中恢复后音量为 25。全局和个人静音任何一个为真都不播放该路，静音期间继续解码。操作返回 `false` 表示未入房、UID 无效、指向自己或音量超出范围。可以在收到音轨前设置，换轨、重连和设备恢复时沿用该房间的选择，离房时清空。

**授权与重连**

- 网关每次取票、查询路由、上报连接失败时都会调用 `BusinessTicketProvider`，通过 HTTPS 发送短期业务票。水晶球使用 RTC 票据。开发联调的 `developmentSeat` 只在未配置业务票的隔离网关生效。
- 监听 `OnRecoveryStateChanged` 区分重连和设备恢复。网络故障优先使用 LiveKit 原生重连。连接超时、信令断开、媒体失败等明确的临时断连在配置网关后会尝试重新取票，限时 30 秒。离房、踢出或重复身份不触发重入。房间或发言权限变更后不能依靠旧的开麦指令恢复。
- `PreferredRegion` 在签票请求中对应 `preferred_region`，已存在的房间仍沿用网关绑定。可从 `CatRtcConfig.Region` 和 `NodeId` 查看签票结果，旧网关返回空值。请勿在客户端拼接节点地址。
- 成功遥测返回 `data.rejoin_required=true`，或者原生重连期间网关确认同房有新版 CatRTC 路由时，引擎合并并发请求，向原网关重新取票。仅接受当前用户、当前房间且满足版本要求的授权。自动恢复沿用通话标识和首次测量，重新检查麦位权限，保留闭麦和下麦操作。原生失联和换票期间停止采集、丢弃本地发送队列。恢复时仅重新打开此前已成功开麦、且当前仍有授权及开麦意愿的会话。重连中可闭麦或下麦。只需关闭人声时调用 `SetMuteLocalMicIgnoreMusic(true)`，这项选择也会跨设备重建和自动重连保留。收到 `Reconnected` 后再尝试新的开麦操作。重新建连可能短时中断语音。旧网关未返回迁移指令时仍支持断线恢复。
- `ReportFallbackAsync(config, errorCode, detail)` 附带当前路由版本。订阅 `OnRoomRouteChanged` 后，每 10 秒检查新路由。网关已标识媒体节点时，同服务商迁移由引擎自动处理。原生重连期间每 2 秒检查一次。需要宿主处理的更高版本路由通过事件通知，再由宿主调用 `FetchRouteAsync(uid, roomId)` 核对房间和 `FetchJoinConfigAsync` 获取新配置。请求超时不触发自行选点。
- 双引擎宿主使用 `CatRtcDualEngineRouter` 依次调用 `JoinRoomAsync`、`HotSwitchProviderAsync` 和 `LeaveRoomAsync`。只在网关确认更新的 `RouteVersion` 时更换引擎。将切换后的有效麦位和用户闭麦选择传给路由器。重复通知不会反复重进，过期或跨房间的切换返回 `-1`。另一服务商的适配由宿主提供。

**媒体音与设备**

房间使用 **WASAPI 共享模式**，默认输入和输出均按 Windows 的 `Role.Multimedia` 选择。入房前可通过 `EnumerateInputDevices()`、`EnumerateOutputDevices()` 获取活动设备，选择共享模式输入并调用 `SetInputDevice(id, WindowsAudioDriverType.WasapiShared)` 和 `SetOutputDevice(id)`。手动切换设备需先退房。WASAPI 端点中断时 SDK 尝试重新打开播放设备，并检查麦位、用户当前开闭麦选择和发布权后再恢复采集。已指定设备时只尝试同一设备。即使设备没有报告异常，SDK 也会检查采集和播放回调是否推进。两个连续的半秒观察窗没有回调时尝试重建。数字静音和播放补零均算作正常回调。调度明显迟到时重新观察。恢复事件确认了设备回调，实际硬件听感仍需现场验证。失败时检查 1002，避免反复自动开麦。

- 在 Windows 隐私设置中允许桌面应用使用麦克风。进房需要有效输出设备，开麦还需要可用输入设备。遇到 `1001` 检查权限，遇到 `1002` 检查设备状态、占用和音频格式。
- 房间内以 48 kHz PCM 处理人声和伴奏，本机的共享端点格式取决于设备。手工创建配置时默认使用 `MusicStereo`。需要覆盖网关档位时，在进房前调用 `rtc.SetAudioProfile(CatAudioProfile.MusicStereo)`。
- **共享外放路径启用 WebRTC 回声消除（AEC）。** 以送往输出端的最终单声道或双声道混音为参考，丢弃过期参考。后级在 180 ms 内搜索残留回声的延迟，只有远端占主导且相关性强时才衰减残留。近端说话时快速释放衰减。系统用多帧播放参考跟踪最多四条反射路径。检测到双讲且近端声音持续被过度压低时，从麦克风帧减去匹配的延迟播放分量，再根据实测衰减与对齐后的处理结果平滑混合。参考过期后清除保护状态。耳机和听筒旁路 AEC。语音和音乐档对麦克风使用 WebRTC 自适应降噪，随后运行本地 RNNoise 神经网络。每帧 480 个单声道样本，按语音概率和近端能量与对齐后的原声混合，增加 10 ms 算法延迟。模型无法加载时保留 WebRTC 降噪。SDK 未额外开启 WebRTC 自动增益和高通滤波。RNNoise 自带的高通预处理仍然生效。伴奏在处理后混入，`StudioDirect` 旁路 AEC 和降噪。蓝牙设备的实际模式和音质取决于系统、驱动和设备。

**弱网与恢复**

上麦后自动使用新鲜的发送端 RTCP 反馈。上行丢包达到 3% 或上行往返时延达到 250 ms，连续两次从正常转为受限。丢包达到 10% 或时延达到 500 ms，立即转为较差。

从 1.6.0 起，即使重传成功使 RTCP 显示零丢包，引擎也会评估本地发送成本。只有同一发送源相邻统计的发送速率至少 16 kbps、重传字节增量有效时，才计算 `TxRetransmitKbps / TxKbps`。连续两窗均达到 18% 时最多使用受限档，均达到 25% 时最多使用较差档。单次尖峰不触发此保护。恢复时需要连续六个新鲜健康的上行 RTCP 窗，每次升一档。重传保护生效后，在有重传测量的窗口中占比还需低于 8%，直到恢复正常档。缺少重传观测时沿用 RTCP 规则。单独收到重传观测可以降档，不能升档。接收方的补偿、丢包或 ICE 往返时延都不会触发上行调档。

调整作用于当前 RTP 发送器，不重发轨道，不改变声道或音频设备。采集仍以 48 kHz 处理。

| 音质档位 | 正常 good | 受限 strained | 较差 poor |
| --- | ---: | ---: | ---: |
| VoiceChat | 48 | 36 | 24 |
| MusicStereo | 128 | 96 | 64 |
| StudioDirect | 192 | 144 | 96 |

表中单位为 kbps，表示编码目标上限。开销、冗余和变长编码会使 RTP 实测值与目标不同。加密语聊房禁用 RED 封装，保留 Opus 带内纠错协商。此限制由固定版本的 LiveKit 原生发布器在加密时执行。单连接模式会为 Opus 提议 NACK，只有服务端也接受时才请求重传。重传能否赶上播放时间受网络延迟和缓冲影响。未加密房可请求 RED，实际策略由双方协商决定。接收端由 WebRTC 处理抖动与丢包补偿。补偿采样数无法证明某一特定的冗余或纠错算法生效。

接收端由 NetEq 持续调整缓冲。每个订阅独立观察网络抖动、补偿样本和 NACK。连续两次达到以下任一条件时，将该轨的最小缓冲提高 40 ms，上限 120 ms。连续五次恢复正常降低 40 ms，降至零时解除下限。

- 抖动达到 30 ms。
- 本周期补偿达到 1,440 个样本。
- 收到的音轨需要请求重传，且本周期补偿达到 480 个样本。

下限请求不代表实测延迟。实际值请用接收方的缓冲指标核对。服务端的重传预算需在兼容媒体节点启用。服务端重传预算与客户端编码目标分别生效。评估带宽时，`TxKbps` 已包含 RTP 负载重传，不能再加 `TxRetransmitKbps`。

在 Windows x64 宿主中先初始化 CatRTC，避免提前调用 LiveKit 原生方法或为其注册其他 DLL 解析器。SDK 使用独立文件名的扩展运行库。未能加载扩展时沿用上游运行库和初始档位，不上报未经读回的码率。此时 NetEq 仍运行，额外的缓冲下限和扩展网络指标不可用。如果网络状态变化但缺少目标，请检查发布目录、进程架构与加载顺序。

**伴奏与人声处理**

获得麦位授权且开麦成功后执行以下示例。人声与伴奏共用同一条麦克风轨，听众可以用按用户调音接口控制两者的总音量。

~~~csharp
rtc.AdjustAudioMixingPlayoutVolume(35);
rtc.AdjustAudioMixingPublishVolume(70);
int status = await Task.Run(() => rtc.PlayBackgroundMusic("song.wav", loopCount: -1));
if (status != CatErrorCode.Ok) throw new InvalidOperationException($"伴奏启动失败 {status}");
rtc.SetVoiceEffect(CatVoiceEffect.Bright);
rtc.SetReverb(CatReverb.Room);
rtc.SetInEarMonitoringVolume(30);
bool listening = rtc.EnableInEarMonitoring(true);
~~~

- 支持本地 PCM16 WAV 文件，单声道或双声道，8 至 96 kHz，最长 10 分钟。预解码为 48 kHz 双声道，约需 11 MiB/分钟。建议在后台执行文件加载。播放一次传 1，无限循环传 -1。缺失文件、格式或参数错误返回 -2，未进房返回 -1，未成功开麦或发布权失效返回 -5。
- `PauseAudioMixing()` 暂停，`SetAudioMixingPositionMs(30000)` 跳到第 30 秒，`GetAudioMixingPositionMs()` 获取本轮进度，`ResumeAudioMixing()` 恢复，`StopAudioMixing()` 停止。本地与推流音量独立，范围 0 至 100，默认各 80。已在播放设备或网络队列中的少量样本可能延迟消失。
- `SetMuteLocalMicIgnoreMusic(true)` 只关人声并清除混响尾音，伴奏继续推送，采集设备仍打开。传 false 恢复人声。若需停止采集和所有上行，等待 `SetMicrophoneMutedAsync(true)`，本地伴奏继续播放。取消授权或下麦后，伴奏和耳返都停止。
- 人声先做回声处理，再经变声和混响，最后混入伴奏。用 `CatVoiceEffect.Original` 恢复原声，另有 `Bright` 和 `Deep`。混响有 `CatReverb.Off`、`Room`、`Hall`。耳返仅在开麦且 Windows 明确识别耳机时可用，默认关闭，音量范围 0 至 100。返回 false 时请检查设备。仅关闭耳返请传 `EnableInEarMonitoring(false)`。
- `OnMediaSample` 增加 `BgmState`、`BgmPositionMs`、`BgmLocalVolume`、`BgmPublishVolume`、`BgmPublishing`、`VoiceEffect`、`Reverb` 和 `EarMonitoring`。仅关人声时 `Muted` 为 true，人声采集与音量为空，此时仍可能有上行码率。`BgmPublishing` 表示本周期有非零增益伴奏帧实际混入发布轨。

**声道协商和验收**

- `VoiceChat` 固定单声道。`MusicStereo` 与 `StudioDirect` 默认请求 48 kHz 双声道，单声道麦克风保持居中。只需要单声道上行时，在 `JoinRoomAudioAsync` 前调用 `rtc.SetMusicStereoEnabled(false)`。下次进房前可传 true 恢复。房间内修改返回 false。
- 网关通过 `catrtc_config.stereo_supported` 声明本次授权支持双声道。使用 `FetchJoinConfigAsync` 可自动解析，手动创建配置时仅在服务端明确确认后设置 `StereoSupported = true`。兼容 SFU 需在发布和更新 `catrtc-music-stereo` 麦克风音轨时保留立体声能力。能力缺失或为 false 时，上行将左右声道等权下混。音乐档的本地监听和远端订阅仍保留双声道处理。刷新 Token 不改变当前轨，重新取票并建房间连接时按新授权选择声道。
- `OnMediaSample` 的 `RequestedChannels` 是请求值，`TxChannels` 是本周期编码器实际接收的 PCM 声道数。`ChannelFallback` 为 `server` 表示请求双声道而服务端未声明支持。其他端报告 `capture` 表示采集或处理链降级，`negotiation` 表示媒体协商已确认回落。主动选单声道时无降级原因。无上行帧时不报 `TxChannels`。
- `RemoteAudio` 按 UID 提供 `RxChannels`，有解码帧才报告实际回调的 PCM 布局。`PlayoutChannels` 根据已收到渲染回调的 WASAPI 输出端点混音格式上报，未知、无设备或超过两声道时省略。双声道回调可能含两路完全相同的数据，设备格式也无法说明扬声器的实际听感。
- 端到端验收要在远端区分左右声道。测试使用左 700 Hz、右 1900 Hz。启动本地兼容 SFU 后，设置 `CATRTC_REQUIRE_STEREO=1` 运行 `SelfChecks --room-smoke` 校验双向分离度。未设置时测试模拟未声明能力的授权，检查双方下混后仍可听到两种频率。测试使用注入音源和输出，实机外放与耳机仍需单独验收。

**水晶球与本地诊断**

传入 `CatGatewayClient` 后，引擎使用当前房间 Token 以 Bearer 方式向 `v2/rtc/telemetry` 依次发送 `join`、周期性 `stats` 和 `leave`。无网关的 `new CatRtcEngine()` 仍可用业务下发的配置进房并接收本地快照，不会自动上传。采样目标间隔约一秒，网络或状态切换可能导致间隔变长。

每次显式进房生成新的随机 `CallId`，对应 `call_id`。自动恢复期间保持不变，也不会额外上报离房。每条事件含 `SampleSeq`（`sample_seq`），从进房事件的 1 开始递增，断网时允许缺号。需要按运营商分析时，宿主可在取得授权后设置 `CatGatewayClient.Carrier`。只提供品牌名，最多 48 个 UTF-8 字节。默认省略 `carrier`，SDK 不读取 SIM，也不推测运营商。

- `JoinMs`（`join_ms`）和 `FirstAudioMs`（`first_audio_ms`）均从 SDK 开始连接计时，分别到首次连上媒体房、首次收到非空远端解码帧。后者包含等待对方开麦的时间，静音帧也计入。两个值使用单调时钟，自动重连不重置。首帧前省略后者。
- `ReconnectCount`（`reconnect_count`）累计已完成的媒体重连，排除首次连接、刷新凭证和单独重建设备。
- `EmittedSamples`（`emitted_samples`）为本周期各接收流 `jitterBufferEmittedCount` 增量之和，与补偿计数使用相同接收轨和时间窗。统计补偿比例时，只累加两个字段齐全且分母为正的配对记录，用补偿总数除以输出总数。首窗、换轨、计数回退或运行库缺少实测值时省略分母。

| 核对项 | 读数含义 |
| --- | --- |
| 角色、静音与电平 | 按房间、UID、时间段对照 `OnMediaSample`。上麦后可以保持闭麦。开麦说话时查看 `AudioLevel`（0–100）和上行码率。 |
| 设备与路由 | `AudioMode` 为 `WASAPI_SHARED_MULTIMEDIA` 时表示共享媒体路径。`Input` 和 `Route` 反映可识别的端点类别。`SampleRateHz` 为系统共享混音格式的采样率，采集期间取输入，否则取输出。 |
| 回声消除 | 开麦时查看 `AecEnabled`。仅当回声处理器工作且收到新鲜播放参考时为 true。旁路或参考中断时为 false，未发布时为空。`AudioLevel` 取自发送前的处理结果。 |
| 发送策略 | `TxTargetKbps` 对应 `tx_target_kbps`，取发送器读回值。对照实际 `TxKbps`。新反馈驱动的 `NetworkState` 对应 `network_state`，缺测留空。`UplinkRttMs` 仅用于本地诊断。 |
| 降噪与丢包补偿 | `NsEnabled` 对应 `ns_enabled`，未采集人声时为空。`ConcealedSamples` 对应 `concealed_samples`，为当前周期各有效接收流实际补偿的样本数增量。首个窗口、计数回绕或数据不完整时为空。 |
| 神经降噪 | `NeuralNsEnabled` 对应 `neural_ns_enabled`。本周期麦克风帧经 RNNoise 处理时为 true，旁路时为 false，没有采集或人声静音时留空。模型内部可跳过静音帧推理。 |
| 抖动缓冲 | `JitterBufferMs` 和 `JitterTargetMs` 对应 `jitter_buffer_ms`、`jitter_target_ms`。将本周期实际与目标缓冲累计时长分别除以发出样本增量，按各轨样本量加权，单位为毫秒。没有发出样本时留空。 |
| 重传 | `TxRetransmitKbps` 对应 `tx_retransmit_kbps`，根据发送方重传字节差分计算。`RxNackCount` 对应 `rx_nack_count`，为接收方本周期发出的 NACK 报告总数。不能用它代替实际补回的包数。换轨、计数回绕或底层未提供时留空。 |
| 网络 | 收发码率按 RTP 字节增量计算。上行丢包取远端反馈，下行丢包按接收与丢失包增量计算。RTT 优先取选中候选对，抖动优先取接收端。首次采样、静音、换轨或统计不可用时，部分字段可能为空，不应补零。 |
| 声道 | 对照 `requested_channels`、`tx_channels`、`remote_audio[].rx_channels`、`playout_channels` 和 `channel_fallback`。例如服务端未声明能力时，音乐档可出现请求 2、上行 1、远端回调 2、降级原因 `server`。 |
| 伴奏与人声 | 用 `bgm_state`、`bgm_position_ms` 查看进度，以 `bgm_publishing` 核实伴奏是否进入发布轨。仅关人声时可同时出现 `muted=true` 和 `bgm_publishing=true`。 |
| 原始采集 | `CaptureLevel` 为回声消除前电平，`AudioLevel` 为处理后电平。未取得原始样本时保留空值。低于约 −60 dBFS 的信号会显示为 0。排查无声时请同时查看处理前后电平、远端解码帧和丢包补偿，避免将低电平当作断流。 |
| 逐用户接收 | `OnMediaSample` 回调中的 `RemoteAudio` 按 UID 汇总各轨本周期的 PCM 帧数和解码电平，并附有效静音状态、个人音量。水晶球每次发送最多 64 个用户。静音时解码电平仍可非零。 |
| 本地播放 | 每用户 `RenderedFrames` 与 `RenderedLevel` 统计调节音量后进入混音器的贡献。顶层同名字段反映设备回调实际读取的混音，排除补零。播放计量仅在本地，输出设备是否实际发声仍需听测。 |

联调时让各端轮流说话，核对发送端采集、上行以及接收端下行、解码、播放和实际听感。逐端执行闭麦、重开、下麦和重新上麦，观察对应方向变化及反向收听是否持续。多人的下行码率是汇总值，应结合逐轨回调排查。收到 `OnTelemetryError` 时检查统计可用性、网关响应和凭证。

**回声与音质验收**

Windows x64 自动测试用延迟和反射路径模拟外放回声，分别测量回声衰减、近端独讲和双讲的人声变化。双讲测试还会独立检查输出中的远端相关分量和静音后的残留。强外放测试按秒检查独立近讲、带回声双讲和仅有回声的情况。远端声音接近满幅时，引擎会结合多帧延迟相关性判断是否需要保护较轻的近端讲话。实际设备上建议用两台分隔的终端轮流说话、再同时说话。检查远端回传声、近端吞字和音乐动态。请在目标声卡、扬声器和驱动组合上另做听测，避免叠加宿主的第二套回声消除。

**版本迁移**

1. 更新包版本，清理旧发布目录，重新还原并发布。移除手动复制的旧 `catrtc_ffi.dll`，使用 NuGet 提供的 LiveKit 原生运行库。
2. 改用有效的在线会话配置。需要确认开闭麦结果时，使用具体类型 `CatRtcEngine` 的 `SetMicrophoneMutedAsync`。兼容接口 `SetMuteLocalAudioStream` 不返回异步结果。注入网关后无需重复手工上报。
3. 从 1.1.0 升级时检查网关的双声道能力和开闭麦逻辑。要保留原有单声道上行，可在进房前调用 `SetMusicStereoEnabled(false)`。房间已支持本地 WAV 伴奏、变声、混响和耳返。ASIO、WASAPI 独占和进程内录仍仅用于独立离线组件，房间引擎的相关兼容接口可能返回 `CatErrorCode.Unsupported`、`false` 或不执行操作。

[三端接入与版本说明](https://qssisok.github.io/catrtc-ios-sdk/) · [提交问题](https://github.com/qssisok/catrtc-windows-sdk/issues)

**从源码构建**

在仓库根目录使用 Python 3.12 运行 `python NativeAudio/prepare.py artifacts/native Keke.CatRTC.Net.1.6.0.nupkg`，从已下载的版本包恢复原生库并校验 SHA-256。省略最后一个参数时使用已认证的 GitHub CLI 下载锁定的构建产物，过期后改从对应 Release 恢复。再执行 `dotnet pack CatRTC.Net.csproj -c Release -o artifacts`。

[原生构建流程](https://github.com/qssisok/catrtc-windows-sdk/blob/v1.6.0/.github/workflows/native-audio.yml) 固定了上游 LiveKit 提交、Rust 工具链、WebRTC 压缩包和 [Xiph RNNoise v0.1](https://github.com/xiph/rnnoise/tree/v0.1) 源码校验值。模型编译在独立的本地库内，无需运行时下载。`NativeAudio/` 包含修改源码、构建和校验脚本。NuGet 的 `build-spec/` 和 `licenses/` 包含对应代码、构建信息和第三方许可。`osx-arm64` 运行库仅供相同 .NET 媒体核心联调，Windows 端点仍须在 Windows 上验证。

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
| 2004 | 路由已过期或与当前会话冲突 | 忽略旧回调，重新核对当前房间和引擎。 |

## 08 · 水晶球与验收

**1.6.0 智能诊断与采播连续性**

在控制台右上角切换「暗黑」或「明亮」，选择保存在当前浏览器。在「质量分析」按平台、设备或 SDK 版本选定分组，点击「告警分布」中的原因，查看近 7 天或 30 天的每日触发次数。按房间和 UID 打开「通话调查」，选择具体会话和「采播连续性」。点击「智能诊断」中的事件，可回到峰值前后约 15 秒并自动切换收发视角。重置缩放后可复查完整时段。若序号连续但数据仍有空白，选择「最长上报间隔」查看同一会话相邻统计之间超过 3 秒的缺口。上报缺口时长不能直接当成音频静音时长。

同一会话按当前查询范围内的序号核算，晚到的采样会填补缺号。历史保留实际收报顺序，迟到和重复各自计数。迟到的旧状态不会覆盖实时视图，也不重复加入诊断、趋势与每日汇总。对账时请先比对会话与采样序号，再核对有回执的请求。

| 证据 | 排查路径 |
| --- | --- |
| `publish_wait_ms` | Android 在已连接且应当发布时等待本轮上行首个 RTP 包的时长。达到 5 秒会触发 `publish_wait`。即使麦克风有输入，也要核对发布权限、媒体协商和发送计数。只闭人声时，伴奏已启动且上行音量大于零，首个混音帧送出前也可能观测到等待。以当前发布下同一发送源的两次 RTP 发包计数增量确认，确认后该字段省略。若超时触发重建，SDK 会保留触发时刻的样本和序号排队上报。 |
| `scheduler_gap_ms` | 调度额外迟到 ≥ 250 ms 时优先检查进程负载与系统挂起，该窗口不重复判定采播停顿。 |
| `capture_gap_ms`、`playout_gap_ms` | 预期有 PCM 的回调最大间隔，包含仍在等待的时间。间隔 ≥ 750 ms 时检查对应方向。采集告警仅针对开麦主播。播放前回调不能证明硬件出声。 |
| `capture_restarts`、`playout_restarts`、`audio_health` | Android 单次进房确认回调已恢复的采播重启计数，以及 SDK 的采播健康状态。主动闭麦、单纯电平为零或未上报不计作停顿。未支持的端留空。 |
| `diagnosed`、`diagnostic_codes` | 网关按证据生成。除采播与调度，还覆盖恢复中、上下行丢包 ≥ 8%、重传负担 ≥ 18%、有效补偿 ≥ 10%、RTT ≥ 220 ms 及外放开麦且明确关闭 AEC 的风险。检测风险不代表实际听到回声。 |
| `diagnosis_n`、`issue_n` | 可诊断和触发任一诊断的采样数。同一条的多项证据只计一次告警采样。明细按会话、连续序号和路由合并同类证据，超过 3 秒的空缺会断开。日汇总按有效报告计数，不能用事件段数代替。 |

示例排查顺序为先确认麦位、闭麦和订阅意图，再查进程调度与 PCM 回调，最后检查码率、补偿和解码。设备已收到连续播放前 PCM 而仍听不到声音时，请检查音量、实际路由和外部声卡。

**从异常定位到通话**

1. 在「质量分析」中选近 7 天或 30 天，按 SDK 版本、平台、设备、网络、运营商或地域查看分组及每天走势。时间以 UTC 收报日计。没有采样的日期显示空缺。网关升级前的历史不会自动补算。地域来自本次票据，未采集的运营商归入未上报。
2. 在「通话调查」按房号和 UID 定位时间段，选择接收端视角的「通话质量」。定位告警点，对照码率、抖动、实际缓冲、补偿、闭麦与首次解码。用采样序号确认中断前后的连续性，保留现场缺口。
3. 在「单向排查」指定说话人和听众。依次核对采集、发送、双端匹配、指定轨解码与播放前音量，再交换收发方向。路径估算采用两端到 SFU 的 RTT 各半与听众实测缓冲之和，只用于排查网络和缓冲，不含设备及编解码时间。需要口到耳时延时另做声学回环测量。

| 字段 | 口径与判读 |
| --- | --- |
| `call_id`、`sample_seq` | 显式进房产生会话 ID。自动恢复沿用原 ID，序号递增。缺号不等于丢音频包。 |
| `join_ms`、`first_audio_ms` | 从发起媒体连接到连接成功、首次远端 PCM 的单调时钟间隔。首次解码包含等待上麦，静音帧也可能已解码。 |
| `reconnect_count` | 成功恢复媒体连接的累计次数。只续期不增加。 |
| `emitted_samples`、`concealed_samples` | 同一周期、同一组接收轨的缓冲输出与补偿采样点。总补偿率按有效周期的补偿和除以输出和计算。只计算 0 ≤ 补偿量 ≤ 输出量且输出量 > 0 的成对样本。其余周期保留原始值，单列缺测或无效量。 |
| `quality_score` | 网关传输评分需要 RTT、抖动、下行丢包及有效补偿占比，缺测留空。补偿率达到 10% 的周期计为卡顿风险。该分数描述接收链路，不能证明本端已成功发声，也不能代表主观 MOS。若有上行首包告警，即使评分为 100，也请核对发送端发包与对端解码。 |
| `node_id`、`region`、`route_version` | 网关按有效签票记录。旧路由要求重新签票的响应不计为新节点收到的质量上报。 |


**按房间定位一段通话**

1. 在受信任的控制台进入「实时监控」，按房间 ID 或 UID 查询。在线走势取自当前浏览器收到的实时快照。最近通话列出网关本次运行中近一小时出现过的房间。
2. 进入「通话调查」，选择用户、收发方向和时间。拖动图表放大，单击采样查看当时的声道与处理状态，点击告警定位前后 15 秒。可同时选择至多五项指标和两种单位。「复制时段链接」保留当前用户、时间段、指标和定位点，接收者仍需控制台访问权限。历史 SDK 版本取自该次遥测的签票声明，旧记录留空。抖动分位数由窗口内有效的逐次抖动报告计算，不能解释为逐包分布。
3. 选择接收轨对应的发送端，进入「单向排查」。查看两端的时间差、上行、接收音量和解码电平。若发送端采样未对齐，先核对时钟和上报间隔。输出设备的实际音量与环境回声仍需实机核听。电平为 0 也可能是信号低于量化阈值。请同时检查解码帧、静音状态、音量和补偿样本。
4. 自定义时间单次最多一小时。回溯离房成员需输入房间和 UID，采样保留范围取决于网关存储。导出的 JSON 含业务标识和设备信息，仅在受控环境保存。无效区间、统计中断和未采集字段显示为空，数值 0 表示确有观测。

**弱网排查**

按房间、用户、发布轨和时间范围核对。老客户端或未暴露统计的媒体组件可能缺少某项指标。缺失值保持为空。

| 指标 | 如何判断 |
| --- | --- |
| `network_state` | 当前发送策略所在档位。缺少新反馈时可能为空。 |
| `tx_target_kbps` | 已设置的编码上限。与原生编码器根据带宽选取的瞬时目标可能不同。 |
| `tx_bitrate_kbps` / `rx_bitrate_kbps` | RTP 字节增量折算出的实际收发速率。可变码率、静音、加密和重传会使速率偏离编码上限。连续丢包且重传延迟较高时，实际发送量可能暂时超过编码上限的两倍。容量规划请依据实际传输量，并单独计入网络及中继开销。 |
| `tx_loss_pct` / `rx_loss_pct` | 由接收方反馈的上行丢包和本机接收统计。分析时区分方向和报告周期。 |
| `jitter_buffer_ms` / `jitter_target_ms` | 接收音频实际平均缓冲与目标平均缓冲。累计时长差除以对应输出样本数差，多轨按样本数加权。单位 ms，不能视为嘴到耳延迟。 |
| `rx_nack_count` | 本周期接收端发出的 NACK 报告数。报告可能含多个包号，或对同一缺包再次请求。 |
| `tx_retransmit_kbps` | 本周期发送端 RTP 重传字节增量折算的 kbps。媒体节点下行重发另查节点统计。重传先于反馈到达时，RTCP 报告的上行丢包率可为零。不同平台可能未协商上行重传，需查看实际重传字节。 |
| `neural_ns_enabled` | 该周期麦克风帧实际经过模型处理时为真。旁路或回退时可为假。闭麦、无采集及旧版本可能为空。 |
| `concealed_samples` | 接收端在本周期为填补音频缺口生成的样本数。多条订阅时汇总，不能当作成功恢复的原始包数。 |
| `ns_enabled` / `aec_enabled` | 人声降噪和回声处理状态。效果需用远端音频、近端人声保留量与回声残留另测。 |

**常见现象与检查方法**

| 现象 | 优先检查 |
| --- | --- |
| 已知链路丢包，发送方仍显示良好 | 核对反馈来源、接收端重传与缓存命中。RTCP 可能只报告重传后仍缺失的包。仅下行受损时发送方可以保持原档。 |
| 码率下降后恢复较慢 | 对照同一发布轨的有效反馈次数。排查持续丢包、RTT 峰值和重新建连。 |
| 远端补偿样本增加 | 先排除闭麦、暂停、上下麦、切换音轨及主动停发，再检查接收端丢包、抖动和设备回调。 |
| 一个人听不见，其他人正常 | 对同一说话人分别查询两个接收端。核对解码帧数、本地静音、收听音量、输出设备及媒体音量。 |
| 显示双声道但听不出左右分离 | 先确认上游音源确有左右差异，再用分离的双频信号核对接收端两路 PCM。 |

在独立测试环境先记录健康基线，依次加入上行随机丢包、连续丢包、下行丢包和双向延时。每次恢复后检查上限逐级回升、真实发送量回升、各路仍在解码、声道保持正确，再比对水晶球实时、时序和历史。整段断网需另测重连和麦位保护。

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

iOS 语聊房外放开麦时核对系统实际模式 Default、类别 PlayAndRecord、当前采样率和输入输出设备。纯收听时可能使用 Playback。请分别记录系统硬件采样率、解码回调与混音输出格式。检查媒体音量、AEC 和麦克风权限，不能仅凭 music_stereo 档位判断物理声道。单向无声时先比较发送端上行和接收端下行，再核对密钥、订阅、静音与本机播放路由。

Windows 在有真实输出设备时核对 WASAPI_SHARED_MULTIMEDIA、输出端点和系统媒体音量。开麦后检查输入与采样率。按 UID 查看远端解码电平，再查看本地混音输出帧和电平。设备无法提供的字段应为空。网关需要校验遥测凭证与房间、UID 的对应关系。

三端验收时让每端轮流单独发声，另外两端都应收到该 UID 的解码音频。然后三端同时开麦，每端依次闭麦、开麦、下麦、重新上麦。用同一时间段的上行、对端下行和逐轨声音交叉检查。多人同时说话时，下行包含多路流。

**按方向定位无声**

在水晶球按房间、接收 UID、发送 UID 和时间范围查询。管理端调用 `GET /api/dashboard/inspector/history`，参数为 room_id、uid、sender_uid、from_ms、to_ms、limit。时间使用 Unix 毫秒。默认 300 条，最多 1000 条，truncated 为真时缩小时间范围。Redis 模式最多保留 24 小时，每房 3600 条、每接收 UID 7200 条。内存模式全局最多 4096 条，重启后清空。管理接口仅限受信任后端，禁止放入客户端。

1. 从发送端查角色、闭麦、capture_level、audio_level 和上行码率。没有设备或缺少数据时保留空值。
2. 从接收端查 remote_audio 中该发送 UID 的 decoded_frames 和 audio_level。它们反映本地音量生效前的解码，不代表扬声器音量。
3. 同时检查该路 muted、volume 及实际系统输出。全局静音、单人静音或系统中断都可能影响播放。
4. 水晶球按网关接收时间配对相距不超过 1500 毫秒的样本。缺失配对会标明缺少采样。断网期间检查离线和数据时效，不补造电平或码率。

**验证立体声与伴奏音量**

1. 使用左、右不同频率的双声道 WAV，关闭发送端的伴奏本地监听，避免音乐通过外放再次进入麦克风。依次测试双讲、仅闭人声、完整闭麦、恢复开麦。比较接收端对应频率的功率，并检查相反声道的串音。
2. 对齐接收 UID、发送 UID、房间和采样时间。`tx_channels` 为编码前 PCM，`remote_audio[].rx_channels` 为解码回调，`playout_channels` 为播放端点。未知值留空。双声道输出可能播放同一份单声道内容，需分别验证左右两路。
3. 断网后区分无轨、仍有回调但样本全零、有效音频恢复。重新连接后检查每路解码声道并重播测试音。检查 `muted`、`bgm_publishing`、采集电平、解码电平和实际输出，避免把伴奏当作人声或把静音包计为回声消除效果。

**1.6.0 验证范围**

iOS 使用两台 iPhone 真机，Android 使用模拟器，Windows x64 在云端构建并做媒体自测，同房联调使用 Mac 运行相同的 .NET 媒体核心。终测持续 41 分 31 秒，覆盖上下麦、只闭人声、总闭麦、伴奏、断网重连和 14 段网络损伤。Android 受控输入保留系统采集回调，使用测试音替换采集内容。SDK 调整了 15 次编码目标，编码器均确认。iOS 和 Android 维持媒体音路由，测试环境内按会话与采样序号核对的 9,881 条统计与实时、历史和趋势一致。断网期间没有成功送达的统计不计入该数。

极端突发丢包叠加延迟时仍可能出现可听缺口，高负载下的调度迟到也会使音量短时下降。排查时请同时核对客户端采播间隔、发送包数和接收补偿。网关收报、设备采样和 HTTP 回执使用不同时间点，仅按时间就近匹配可能对错样本。

容灾使用本地双节点模拟。容量测试分别覆盖 2,000 个逻辑用户的签票及统计、300 个媒体连接的独立回环压测，未验证公网容量。生产上线前请在自己的签票与审核环境中验证跨地域迁移，并用 Android 真机和 Windows 实体声卡检查蓝牙、外放回声及双讲听感。

## 09 · 版本与支持

**三端 1.6.0**　新增重传压力保护，iOS 与 Android 在加密语聊房优先协商单连接，Android 补充采播监测和恢复，Windows 增加设备停顿恢复和强外放下的近端人声保护。升级配套网关后可查看采播证据、告警趋势和节点状态。先部署网关，再更新 SDK 并重新编译宿主。

**三端 1.5.0**　新增会话首帧、重连计数与接收补偿分母，支持按地域调度及网关通知后的重新签票。iOS 沿用 1.4.0 的同一份原生媒体依赖。应用需重新编译。

**三端 1.4.0**　新增逐轨动态接收缓冲、配套节点重传预算、RNNoise 神经降噪、复杂回声处理和五项观测值。应用需重新编译。旧原生依赖缺少对应接收器能力，升级时请一并更新。iOS 真机使用定制的 WebRTC 切片，模拟器和 Mac 保留上游接收策略。

**三端 1.3.0**　新增按上行反馈调节编码预算、接收补偿统计、人声自适应降噪和双讲回声处理。升级后保留现有进房和麦位 API，请重编译集成模块，并同步升级网关监控字段。

**三端 1.2.0**　新增独立伴奏音量、只闭人声、变声、混响、受保护的耳返与逐轨声道监控。iPhone 支持音乐上行保留左右声道，Android 将人声回声消除放到伴奏混合之前并在重连时恢复立体声解码，Windows 支持按服务能力选择立体声或单声道。升级时更新依赖锁、重新编译宿主并验证重上麦及弱网恢复。

**三端 1.1.0**　新增短期业务票、房间路由复核、按用户静音与音量、逐路解码指标和方向诊断。Android 增加音频焦点恢复，Windows 增加设备中断恢复。升级网关后再升级客户端，并重新编译宿主。iOS 仓库统一命名为 catrtc-ios-sdk。Pod 名、Swift 产品名和 import 仍为 CatRTCKit。SwiftPM 的 product 依赖使用 package: "catrtc-ios-sdk"。同步更新依赖 URL 和锁文件，避免同时引入旧地址。

**iOS 1.0.2**　修复下麦后重新上麦可能留在闭麦状态的问题。服务端确认麦位后再发起开麦操作。SDK 重建已撤权的发布连接时会核验当前业务意图和新连接权限。收到真实撤权时立即停发，需再次授权和主动开麦。请按实际发布状态显示麦克风图标。使用 CocoaPods 的旧项目请更新 Podfile 中的指定版本并运行 `pod update CatRTCKit --repo-update`。

**Android、Windows 1.0.1**　Android 新增周期性播放下的语音保护，`audioLevel` 改为编码前电平。若监控需要原始录音电平，应读取本地 `captureLevel`。Windows 新增共享外放回声消除。两端请重新编译宿主，检查依赖锁文件、路由与静音状态。

[iOS 1.0.1](https://github.com/qssisok/catrtc-ios-sdk/releases/tag/1.0.1) 补齐 SwiftPM 测试目录，音频实现与 1.0.0 一致。使用官方预编译 LiveKit 2.21.0。Android 1.0.0 默认使用在线房间，升级自预览版时传入 Android 应用上下文和网关，移除回环注入。Windows 1.0.0 接入在线房间。升级自 alpha 时重新编译，去掉旧版 catrtc_ffi.dll 的复制步骤，核对业务授权、开麦结果和遥测。升级时先在测试房运行完整的多端验收。回退时将依赖和锁文件一起恢复到已验证版本。

[反馈 iOS 问题](https://github.com/qssisok/catrtc-ios-sdk/issues) · [Android](https://github.com/qssisok/catrtc-android-sdk/issues) · [Windows](https://github.com/qssisok/catrtc-windows-sdk/issues)

反馈时提供 SDK 版本、设备型号、系统版本、复现时间、已脱敏的错误详情和操作步骤。请勿附带用户身份、音频内容、Token 或会话密钥。

## 10 · iOS 伴奏与人声处理

**播放一首歌**

先获取真实麦位和发布授权，完成上麦并打开麦克风。以下调用放在主线程，传入已下载到应用可读目录的本地文件。跨端联调推荐使用 48 kHz、PCM16、双声道 WAV。播放进度单位是毫秒，音量范围是 0 至 100，默认本机与上行各 80。

~~~swift
import CatRTCKit

func playSong(_ rtc: CatRTCEngineManager, path: String) {
    rtc.startMonitoring { state, _, _ in
        if state == .ended { print("播放结束") }
        if state == .failed { print("无法解码伴奏") }
    }
    rtc.adjustAudioMixingPlayoutVolume(40, callBack: nil)
    rtc.adjustAudioMixingPublishVolume(75, callBack: nil)
    rtc.playBackgroundMusic(path, playMode: 1) { code, _ in
        guard code == 0 else {
            print("伴奏未启动，错误码 \(code)")
            return
        }
        rtc.setVoiceEffect(.bright)
        rtc.setReverb(.room)
    }
}

func startHeadphoneMonitor(_ rtc: CatRTCEngineManager) -> Bool {
    rtc.setInEarMonitoringVolume(25)
    return rtc.enableInEarMonitoring(true)
}
~~~

传 1 播放一遍，传 -1 循环。返回 0 表示播放器接受了请求。未获得麦位返回 -5，未初始化返回 -1，文件无法打开或设备启动失败返回 1002。收到失败或结束回调时更新播放界面。使用 `CatLiveKitTransport` 自行管理会话的宿主通过 `transport.music` 控制相同的处理器。使用业务上麦状态及 `transport.canPublish` 双重检查权限，并在下麦时主动关闭发布和停止音乐。

| 用户操作 | iOS 调用 | 观察结果 |
| --- | --- | --- |
| 只关闭人声 | `setMuteLocalMicIgnoreMusic(true)` | 屏蔽麦克风和混响尾音，伴奏继续。录音设备仍在运行。返回 -5 时检查发布状态 |
| 恢复人声 | `setMuteLocalMicIgnoreMusic(false)` | 只对已授权且已经打开的轨道生效 |
| 禁止所有上行 | `setMuteLocalAudioStream(true)` | 停止发流，本地伴奏继续。再次开麦须由用户明确操作 |
| 暂停、跳转、继续 | `pauseAudioMixing(nil)`、`setAudioMixingPosition(15000, callBack: nil)`、`resumeAudioMixing(nil)` | 暂停期间进度保持，恢复后从第 15 秒继续 |
| 恢复原声 | `setVoiceEffect(.original)`、`setReverb(.off)` | 可选变声为 bright 和 deep，混响为 room 和 hall |
| 结束播放 | `stopAudioMixing(nil)` | 清空待送出的伴奏。远端可能有少量已入队帧 |
| 下麦 | `setRoleType(.audience) { _ in }` | 停止伴奏、耳返与发布，同时由业务服务撤销麦权 |

耳返默认关闭。iOS 只在已开麦且输出为有线耳机时接受开启请求，失败返回 false，切至扬声器或闭麦后关闭。耳返只播放处理后的人声。请用真实耳机核验延迟、音量和拔线保护。

**如何核对听感与水晶球**

1. 把播放音量调为 0，推流音量设为 80。仅关闭人声后，发送端应有 `muted=true`、`bgm_playing=true` 和 `bgm_publishing=true`。在接收端按 UID 检查 `remote_audio` 的解码帧数和电平。
2. 保持人声关闭，将推流音量调至 0。等播放队列和一个完整采样周期结束，再检查接收电平是否归零。对照 `bgm_state`、`bgm_position_ms`、`bgm_local_volume` 和 `bgm_publish_volume`。暂停或停止当秒仍可能包含切换前的伴奏帧。
3. `voice_effect`、`reverb` 记录预设。`ear_monitoring` 以实际本机监听为准。`tx_channels` 表示本周期交给编码器的 PCM 声道数，没有数据时留空。双频分离需在接收端分别测量两路解码 PCM，并单独验证硬件输出。

**原生依赖与复现**

iOS 设备切片基于 [LiveKit WebRTC 150.7871.10](https://github.com/livekit/webrtc-xcframework/releases/tag/150.7871.10)。[构建脚本](https://github.com/qssisok/catrtc-ios-sdk/tree/1.6.0/Native) 固定上游源码、补丁及预编译归档校验值。在安装了 Xcode、Python 3.11+ 和构建依赖的 Mac 上，可在 SDK 根目录运行 `python3 Native/build_apple.py /tmp/catrtc-apple-build`。请使用独立的新目录。构建后核对接口、设备切片及真机采集。已发布文件使用发行页所列 SHA-256 校验。


**iOS 人声处理与许可**

音乐档保留左右声道。iOS 设备上，人声处理在 WebRTC 处理后用播放参考拟合直达和反射路径。随后在 48 kHz、10 ms 采集块中逐声道运行 [RNNoise v0.1](https://github.com/xiph/rnnoise/tree/v0.1)，保留一帧延迟来对齐干湿声。音频格式不匹配时保留已有处理。伴奏独立混入，无需送入降噪模型。分发时保留 SDK 中的 [许可与第三方声明](https://github.com/qssisok/catrtc-ios-sdk/blob/1.6.0/LICENSE)。
