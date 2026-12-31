# CatRTC 1.9.7 客户端接入指南 · 开发者平台与服务端签票

iOS、Android 与 Windows SDK 1.9.7 常规通话兼容 1.9.1 网关。AppID 应用继续独立路由，非租户整房切换需 1.9.3 网关和双引擎宿主。业务签票、麦位授权和水晶球接口保持兼容。Android 已在主 AAR 中隔离 LiveKit 的 Protobuf Lite，标准 Maven 接入只需更新版本。

这份指南面向负责账号鉴权、语聊房、回调和质量监控的后端开发者。客户端接入前，先在开发者工作台 `/developer` 确认应用环境、音质档位与配额。使用平台分配的 HTTPS 网关，下文示例中的域名和业务标识仅作演示。

## 1. 第一次接入

**客户端只配置三项**

| 字段 | 示例或来源 |
| --- | --- |
| AppID | 平台创建的应用编号，按字符串传递。测试与生产各用一套。 |
| gatewayURL | 可信 HTTPS 根地址，如 `https://rtc.example.com`。可带端口，不填私有路径、接口名、参数或片段。 |
| businessToken | 业务后端针对当前登录用户和房间签发的短期 `catrtc-join` JWT 原文，不含 `Bearer ` 前缀。 |

网关地址由应用可信配置提供，切勿从外部链接或票面决定请求目的地。网关需直接提供根目录下的 `/v2/rtc/` 接口，反向代理在服务端转发。旧的邀请链接仍按原协议工作，删掉路径不会把它转换成应用网关。

三端调用 `CatGatewayClient.fromBusinessToken`（C# 为 `FromBusinessToken`）。SDK 自动读取 UID、房间和场景，网关验签并核对权限。宿主无需填写 UID、拼接路径或手写鉴权头。票据更新后先调用 `updateBusinessToken`（C# 为 `UpdateBusinessToken`），成功后再续期媒体票。更换应用、用户、房间或场景时先离房，再创建新实例。已有 UID 和取票回调接口继续可用。

1. 为每个产品的测试环境和生产环境分别创建应用。同一产品、同一环境的 iOS、Android、Windows 端使用相同的 AppID。不同 AppID 的同名房间和同名账号彼此隔离。
2. 业务服务端验证当前登录账号、房间准入、订阅权限与麦位归属。由服务端选择应用及签名密钥，从账号会话取 UID，并根据已确认的业务权限决定是否允许发声。
3. 业务服务端为每次入房签发短期 Token。客户端仅需 AppID、网关根地址和业务 Token。通过 HTTPS 返回给已认证用户，响应设置 `Cache-Control: no-store`。
4. 客户端将三项配置传入 CatRTC SDK。SDK 使用业务 Token 换取媒体票，连接媒体房并上报质量。续期、重连、切换房间或麦位变化时，重新确认权限并取新票。主动撤销实时麦权时，由业务服务端同时调用房管接口。
5. 通过 `GET /v1/apps/{app}/rooms` 查看有效发布权限，在水晶球中核对双方的发布、订阅和远端解码情况。只验证入房成功无法判断双向音频是否可用。

| 凭证 | 用途 | 存放位置 |
|---|---|---|
| AppID | 识别产品和环境，始终按字符串传输 | 业务服务端与客户端 |
| AppSecret | 本地签发业务 Token | 业务服务端密钥管理系统 |
| Access Key ID 与 Access Key Secret | 按角色调用开发者管理 API | 服务端或获授权的工作台操作员 |
| 业务 Token | 绑定单应用、房间、用户、场景和权限 | 已认证用户的客户端，短期持有 |
| 媒体票 | 连接媒体房及提交遥测 | 由 SDK 管理 |
| Webhook Secret | 验证平台事件 | 回调接收服务 |

签票密钥、管理凭证与回调密钥相互独立。避免将任何长期密钥打包进客户端、前端资源或仓库。关闭请求头、票据、密钥响应和回调正文的自动日志。

## 2. 业务 Token 约定

默认场景为 `party_voice`。一对一语音选择 `1v1_voice`，并确保 SDK 请求传入相同场景。使用包内对应语言的构造器即可完成签名。

| 参数 | 要求 |
|---|---|
| `app_id` | 平台签发的 AppID。构造器接受 8 至 32 位 ASCII 字母或数字 |
| `app_secret` | 平台输出的 UTF-8 原文，至少 32 字节，直接作为签名密钥，勿作 Base64 解码 |
| `room_id` | 业务房间号，UTF-8 长度 1 至 72 字节，保留前缀 `ca17.` |
| `uid` | 已认证用户标识，UTF-8 长度 1 至 128 字节，保留前缀 `catrtc-worker-` |
| `can_publish` | 布尔值，允许发布音频。仅在分配麦位后授予 |
| `can_subscribe` | 布尔值，允许接收音频。普通听众可用 `false, true` |
| `ttl` | 有效期 1 至 3600 秒的整数。示例采用 300 秒 |

房号和 UID 均禁止控制字符、首尾空白和各自的保留前缀。服务器应同步系统时间。构造器的固定时钟参数仅用于测试。

JWT 头使用 `alg=HS256` 和 `typ=JWT`。声明中 `iss` 为 AppID，`aud` 固定为 `catrtc-join`，`sub` 为 UID，另含 `room_id`、`scene`、`can_publish`、`can_subscribe`、`iat` 和 `exp`。两个时间戳均为整数 Unix 秒。JWT 内容可被持有者读取，请勿加入个人信息和密钥。

## 3. 六种语言的签票示例

以下函数只接受已由服务端校验的房号与登录用户标识，签发只听票。示例统一读取运行环境中的 `CATRTC_APP_ID` 和 `CATRTC_APP_SECRET`。生产部署时可直接接入密钥管理系统。业务端需处理参数错误和缺少凭证的异常，拒绝签发并向客户端返回通用错误。

### Go 1.23+

示例文件为 `go/example/listener.go`。使用随包提供的本地模块 `catrtc/token`。在其他模块中使用时，可在业务项目 `go.mod` 内通过 `replace catrtc/token => ./vendor-local/catrtc-token` 指向解压后的 `go` 目录副本，并加入 `require catrtc/token v0.0.0`。

```go
package example

import (
    "os"

    catrtc "catrtc/token"
)

func Listener(room, uid string) (string, error) {
    return catrtc.BuildToken(os.Getenv("CATRTC_APP_ID"), os.Getenv("CATRTC_APP_SECRET"),
        room, uid, false, true, 300)
}
```

### Python 3.9+

将 `python/listener.py` 和 `python/catrtc_token.py` 放入 Python 模块搜索路径。

```python
import os
from catrtc_token import build_token


def listener(room: str, uid: str) -> str:
    return build_token(os.environ["CATRTC_APP_ID"], os.environ["CATRTC_APP_SECRET"],
                       room, uid, False, True, 300)
```

### Node.js 18+

同目录引入 `node/listener.js` 与 `node/catrtc-token.js`，示例使用 CommonJS。

```javascript
'use strict';
const {buildToken} = require('./catrtc-token.js');

exports.listener = (room, uid) => buildToken(
    process.env.CATRTC_APP_ID, process.env.CATRTC_APP_SECRET,
    room, uid, false, true, 300
);
```

### PHP 8+

将 `php/listener.php` 与 `php/CatRTCTokenBuilder.php` 放在同一目录。

```php
<?php
declare(strict_types=1);
require_once __DIR__ . '/CatRTCTokenBuilder.php';

function listener(string $room, string $uid): string {
    return CatRTCTokenBuilder::buildToken(
        getenv('CATRTC_APP_ID'), getenv('CATRTC_APP_SECRET'),
        $room, $uid, false, true, 300
    );
}
```

### Java 17+

将 `java/Listener.java` 和 `java/CatRTCTokenBuilder.java` 放在同一包并一起编译。示例使用默认包。

```java
import java.security.GeneralSecurityException;

public final class Listener {
    public static String issue(String room, String uid) throws GeneralSecurityException {
        return CatRTCTokenBuilder.buildToken(
            System.getenv("CATRTC_APP_ID"), System.getenv("CATRTC_APP_SECRET"),
            room, uid, false, true, 300);
    }
}
```

### C# 与 .NET 8

把 `csharp/Listener.cs` 和 `csharp/CatRtcTokenBuilder.cs` 加入服务端项目。

```csharp
using System;

public static class Listener
{
    public static string Issue(string room, string uid) =>
        CatRtcTokenBuilder.BuildToken(
            Environment.GetEnvironmentVariable("CATRTC_APP_ID") ?? "",
            Environment.GetEnvironmentVariable("CATRTC_APP_SECRET") ?? "",
            room, uid, false, true, 300);
}
```

### 跨语言自检

安装上面六套工具链后，在解压目录运行 `python3 verify.py`。脚本只使用固定的过期测试数据，逐字节核对两组签票结果，并检查六个非法输入。无需配置业务凭证。通过时最后两组 SHA-256 摘要应为

```text
ba67a2b7792622d3879bb19546ccbef3bce889afeb50e598f1d56de287e1f97d
fe946a00430a71d8505015062cb3c9ed167af7bfdc8852b48ee35b7319ec4290
```

## 4. 开发者管理 API

管理 API 只应从可信服务端经 HTTPS 调用。使用 JSON 对象传参，按下列格式携带个人或服务的应用凭证。不要把凭证放入 URL。

```http
GET /v1/apps HTTP/1.1
Host: rtc.example.com
Authorization: Bearer <access_key_id>.<access_key_secret>
```

成功时 HTTP 状态为 200，JSON 的 `code` 为 0，结果在 `data`。错误时检查 HTTP 状态、`code` 和 `message`。除明确标注为毫秒的字段外，管理时间戳使用 Unix 秒。以下相对路径均以 `/v1/apps/{app}` 为前缀，将 `{app}` 替换为目标 AppID。

| 角色 | 权限范围 |
|---|---|
| `viewer` | 查看本应用基础配置、成员在线状态、水晶球及用量 |
| `developer` | 包含只读能力，可调用调试签票接口 |
| `admin` | 另可管理本应用配置、团队凭证、签名密钥、回调、审计及房间 |
| `platform` | 平台运营权限，可跨应用管理、创建应用、调整配额、恢复平台停用的应用 |

### 应用、密钥与成员

| 方法和路径 | 输入与结果 |
|---|---|
| `GET /v1/apps` | 返回 `apps[]`、`role`、`access_key_id`。应用凭证只返回所属应用 |
| `POST /v1/apps` | 平台管理员创建应用。必填 `name`、`environment`，可选 `profile` 和三个配额字段。返回 `app`、`kid`、一次性 `app_secret` |
| `GET /v1/apps/{app}` | 返回 `app`、`role`、`access_key_id` |
| `PATCH /v1/apps/{app}` | 局部修改 `name`、`profile`、`enabled` 或获授权的配额，返回 `app` |
| `POST /secrets` | 发送 `{}` 新增密钥，返回 `app`、`kid`、一次性 `app_secret` |
| `DELETE /secrets/{kid}` | 撤销指定签名密钥，至少保留一把 |
| `GET /keys` | 返回 `keys[]`，含 `access_key_id`、`name`、`role`、`created_at` |
| `POST /keys` | 传入 `name` 和 `role` 创建具名凭证。返回密钥信息及一次性 `access_key_secret` |
| `PATCH /keys/{id}` | 传入 `role` 修改指定 Access Key ID 的权限 |
| `DELETE /keys/{id}` | 撤销指定 Access Key ID，返回 `revoked` |
| `GET /audit` | 最近 500 条记录，按时间倒序返回。每项含 `timestamp`、`app_id`、`actor`、`action`、`result` |

应用对象含 `app_id`、`name`、`environment`、`enabled`、`platform_disabled`、`profile`、`created_at`、`epoch` 及配额。管理员还可查看 `secrets[]` 的 `kid` 和创建时间、已配置的 `webhook_url` 与 `webhook_events`。环境只能在创建时指定为 `test` 或 `production`。音质档位可选 `music_stereo`（默认）、`voice_chat`、`studio_direct`，实际采样和路由以终端遥测为准。

默认 `max_users=1000`、`max_rooms=100`、`max_room_users=100`，分别限制应用内并发成员、占用房间数和单房成员数。每项允许 1 至 1000000。取到媒体票但尚未激活的成员可能暂占配额。名称限制为 1 至 64 个字符，禁止首尾空白和控制字符。每个应用最多 256 把具名管理凭证，名称须在应用内唯一，禁止修改或撤销自己正在使用的凭证。

**平滑轮换**　每个应用允许两把有效 AppSecret。先创建新密钥并安全保存，在全部业务服务中切换签发端，等待最后一张旧票过期，再按旧 `kid` 撤销。若密钥疑似泄漏，应尽快撤销受影响密钥并评估是否需要移除在线会话。撤销签名密钥会阻止旧票再次通过验签，已建立的媒体会话需按风险单独处理。

**停用与恢复**　将 `enabled` 设为 `false` 后，新签票与入房被阻止，平台尝试清退存量成员。若返回 503，请先读取应用状态，重试停用直到清退成功。停用尚未完成时恢复可能返回 409。若 `platform_disabled=true`，需要平台运营方恢复。

### 调试签票与房间操作

开发者可在联调时调用 `POST /tokens`。示例授予只听权限，响应 `data` 含 `token` 和 `expire_at`。正式业务推荐使用第 3 节中的本地构造器。

```json
{
  "room_id": "demo-room",
  "uid": "member-a",
  "scene": "party_voice",
  "ttl": 300,
  "can_publish": false,
  "can_subscribe": true
}
```

`GET /rooms` 返回 `rooms[]`。每个房间包含 `room_id`、`closed`、`users[]`。每位成员包含 `uid`、`can_publish`、`can_subscribe`、`muted`、`joined_at`、`last_seen` 和可选的 `call_id`。管理禁麦、用户本地闭麦、采集无声是三种不同状态，排查时需结合 SDK 遥测。

管理员通过 `POST /rooms/action` 操作房间，例如

```json
{"room_id":"demo-room","uid":"member-a","action":"mute"}
```

- `mute` 禁止用户发布。若媒体节点暂时不可达，平台保留禁麦限制并返回 503，请重试并核对房间及远端实际收流。
- `unmute` 解除管理禁麦，听众仍需获得具备发布授权的业务票。重复操作、仅占位成员以及无有效麦权变化的操作不会产生额外的麦权事件。
- `kick` 移除成员。若业务要求持续封禁，请在业务服务端同步禁止新签票。
- `close` 关闭房间并清退在线成员，`open` 恢复准入。两个操作均只需 `room_id` 与 `action`。恢复后重新签票。

## 5. 用量与水晶球

`GET /usage` 返回应用维度的实时状态与累计指标。活跃成员按房间和 UID 统计。同一用户在不同房间分别计数。无上报的成员可能在超时清理前短暂保留。

| 指标 | 解释 |
|---|---|
| `active_users`、`active_rooms`、`peak_users` | 当前在线、活跃房间和历史并发峰值 |
| `joins`、`leaves`、`stats` | 成员进入、离开、网关接受的有效 stats 样本数量 |
| `user_seconds` | 将同一会话相邻上报的有效间隔累加到成员时长。超过 3 秒的间隔不做插值 |
| `tx_bytes`、`rx_bytes` | 按上行或下行 kbps 乘采样间隔毫秒再除以 8，逐样本取整累加的估算值 |
| `started_at`、`as_of` | 统计起点与查询快照时间 |

上述采样时长和估算流量基于客户端上报。标记为补报的采样及其后的第一个间隔不计入流量。缺失速率无法推算实际流量，重传、协议开销和长时间断网可能使结果与网络账单不同。查询 `/usage` 时，`day`、`connected_ms`、`amount_micro_cny` 表示当天 UTC 账期的服务端统计。请通过第 9 节的签名回调账单核对。

可在 `/developer/inspector` 查看本应用的水晶球，或使用以下只读接口。时间范围参数 `from_ms`、`to_ms` 采用 Unix 毫秒。历史数据受可用采样、保留窗口和存储容量限制。

| GET 路径 | 查询参数与用途 |
|---|---|
| `/inspector/rooms` | 可选 `q`，检索当前房号或 UID |
| `/inspector/room` | 必填 `room_id`。读取成员、实时指标与诊断，尚无详情时 `data` 可为空 |
| `/inspector/recent` | 可选 `q`、`limit`（1 至 256，默认 100） |
| `/inspector/timeline` | 必填 `room_id`。最近一小时内的事件，可选时间范围与 `limit`（1 至 1000，默认 300） |
| `/inspector/history` | 必填 `room_id`。最近 24 小时内的采样，可选 `uid`、`sender_uid`、时间范围与 `limit`（1 至 1000，默认 300） |
| `/inspector/quality` | `days=7` 或 `days=30`，默认 7 天，按 UTC 日聚合 |

从 1.9.1 起，历史接口在 `samples` 之外提供 `media_ends` 和 `media_ends_truncated`。按应用、房间、UID、`participant_sid` 匹配经过网关验签的媒体结束事件。用 `call_id` 分组，用 `sample_seq` 检查缺报。重连时同一通话可以出现多个连接。没有 SID 的旧样本不强行关联。

`ended_at_ms` 按秒精度换算为 Unix 毫秒。查询起点向下取整到秒，结果截断时缩短查询区间。强行退出可能只有服务端结束记录，请勿补造 SDK 离房事件，也不要把前端连接表用作账单。

排查单向无声时，将接收方传入 `uid`，说话方传入不同的 `sender_uid`。例如 `/inspector/history?room_id=demo-room&uid=member-b&sender_uid=member-a`。返回的 `samples` 使用网关收报时间 `ts`（毫秒）对齐，发送端匹配需满足同节点、同路由版本且相差不超过 1500 毫秒。查看 `truncated` 判断结果是否截断，必要时缩小时间范围。核对同一时间窗、同一会话及相同采样序号，排除重传和重复样本。未采集的指标代表未知，不能视为零。远端解码电平只能说明 SDK 解码情况，扬声器是否实际可听仍需设备验证。

## 6. Webhook 签名与重试

管理员调用 `PUT /webhook`。仅支持可公开访问的 HTTPS 地址，端口为 443，不允许内嵌凭证、查询串、片段或重定向。未传 `events` 或传入空数组表示全部事件。每次保存有效地址均轮换密钥，响应包含 `app` 与一次性 `webhook_secret`，需同步更新接收端。发送 `{"url":""}` 可停用。

```json
{
  "url": "https://callbacks.example.com/catrtc",
  "events": ["room.join", "room.leave", "mic.grant", "mic.revoke"]
}
```

事件通过 POST 发送 JSON，字段为 `event_id`、`app_id`、`event`、`timestamp`、`data`。支持 `room.join`、`room.leave`、`mic.grant`、`mic.revoke`、`room.kick`、`room.close`、`room.open`、`moderation.result`、`route.changed`、`billing.alert`。数据按事件包含房间、用户、审核结果或路由变化等字段。事件正文的 `timestamp` 是事件时间，验签使用请求头中的投递时间。

以下 Python 示例使用未经解析或重新编码的原始请求体。先按接收端绑定的应用选择密钥，验签后再处理正文。

```python
import hashlib
import hmac
import json
import time


def verify_callback(raw: bytes, headers, app_id: str, secret: str):
    stamp = headers.get("X-CatRTC-Timestamp", "")
    signature = headers.get("X-CatRTC-Signature", "")
    if not (secret and stamp.isascii() and stamp.isdigit() and len(stamp) <= 12):
        raise ValueError("invalid callback")
    if abs(int(time.time()) - int(stamp)) > 300:
        raise ValueError("expired callback")
    signed = stamp.encode("ascii") + b"." + raw
    expected = hmac.new(secret.encode("utf-8"), signed, hashlib.sha256).hexdigest()
    if not signature.isascii() or not hmac.compare_digest(expected, signature):
        raise ValueError("invalid signature")
    event = json.loads(raw)
    if event["app_id"] != app_id or not event["event_id"]:
        raise ValueError("invalid event scope")
    return event
```

以 `(app_id, event_id)` 建立唯一约束，将事件和待处理任务可靠入库后快速返回 2xx，重复事件直接应答成功。订阅 `billing.alert` 可接收预算告警，载荷中包含 UTC 账期 `day`、类别 `kind` 与 `message`。每次投递超时 5 秒。发生传输错误、408、429 或 5xx 时，正常运行期间依次等待约 300 毫秒、1 秒、5 秒、30 秒、60 秒，合计最多尝试 6 次。重试沿用事件 ID 并更新投递时间和签名。

启用持久存储后，平台按应用排队，重启或主备接管时可续投，可能重复交付。单个应用最多排队 128 条，平台合计最多 512 条。队列已满、持久化异常、重试用尽、应用停用或轮换回调密钥时可能无法交付。可查 `/audit`，并定期与 `/rooms`、`/usage` 和 `/billing` 核对，重要业务状态以自身持久记录为准。

## 7. 常见错误

| HTTP 状态 | 处理建议 |
|---|---|
| 400 | 核对 JSON 字段、布尔类型、房号与 UID、场景、有效期和时间窗口 |
| 401 | 检查凭证类型、是否过期、所属应用、登录用户及服务端时钟。只向可信服务端申请新票 |
| 403 | 核对角色、应用启用状态、业务权限、禁麦或房间状态，避免循环重试 |
| 404 | 核对应用、密钥、视图和路径是否存在 |
| 409 | 检查密钥数量、成员名称、停用清退进度及当前应用状态 |
| 429 | 检查并发用户、房间或单房配额，等待名额恢复后退避重试 |
| 500、503 | 查询现有状态及审计日志，设置有上限的退避重试。创建凭证或轮换密钥遇到超时时，先确认请求是否已生效 |

上线前分别用两个测试 AppID 和相同房号、UID 做交叉验证，包括跨应用签票拒绝、房间数据不可互查、禁麦与移除仅影响当前应用、Webhook 身份匹配、用量与质量采样按应用核对。确认测试环境的 AppID 和密钥均未进入生产配置。

## 8. 企业账号与项目

同一企业可管理多个项目，每个 AppID 只归属一个企业。平台管理员分配项目后，再创建成员并显式勾选授权项目。成员仅能查看该企业内获授权的应用。同一个人的角色对获授权的项目一致，服务端 Access Key 仍只作用于单个应用。

| 接口 | 请求与结果 |
|---|---|
| `GET /v1/organizations`、`GET /v1/accounts` | 仅限平台管理员，返回企业或成员列表 |
| `POST /v1/organizations` | 提交 `name` 和字符串数组 `app_ids`。`PATCH /v1/organizations/{id}` 可更名或追加项目 |
| `POST /v1/accounts` | 提交 `email`、`organization_id`、`role`、`app_ids`。全平台邮箱唯一，角色可选 `admin`、`developer`、`viewer`。响应中的 `activation_code` 仅显示一次，有效期 24 小时 |
| `PATCH /v1/accounts/{id}` | 更新 `enabled`、`role`、`app_ids` 或提交 `{"reset":true}` 重置密码。变更会撤销该账号的所有登录会话 |
| `POST /v1/session` | 首次登录或重置后提交 `email`、新 `password` 与 `activation_code`。后续登录只需邮箱和密码。密码为 12 至 128 个字符 |
| `PATCH /v1/session` | 提交 `current_password`、`password` 修改密码，随后重新登录 |
| `DELETE /v1/session` | 撤销当前会话 |

使用 HTTPS 发送 JSON。账号登录成功时，`data.token` 是管理会话令牌，有效期 8 小时，具体到期时间见 `data.expires_at`。后续管理请求使用 `Authorization: Bearer <session_token>`。同一账号第 9 个有效登录会撤销前 8 个会话。登录态只保存在当前页面内存中。不得将会话令牌当作业务签票密钥或下发给移动端。

## 9. 日账单与工单

以下路径均相对 `/v1/apps/{app}`。查询日使用 UTC 的 `YYYY-MM-DD` 格式，省略时默认当天。账单列出服务时长与模拟金额，测试环境不执行扣款。

| 操作 | 接口与核对方法 |
|---|---|
| 日账单 | `GET /billing?day=2026-12-22`。`connected_ms` 是去重后的连接人毫秒，`billable_ms` 是扣除每日免费额度后的计费人毫秒。金额 `amount_micro_cny` 为整数微元，100 万微元等于 1 元 |
| 明细及导出 | `GET /billing/sessions?day=2026-12-22` 返回 `sessions`、`revision`。与账单对比版本，版本不同时刷新。`GET /billing/export?day=2026-12-22` 下载 CSV，末行是全日合计 |
| 调整套餐 | 仅平台管理员可 `POST /plan`，提交 `name`、`price_micro_cny_per_minute`、`included_ms`、`budget_micro_cny`、`alert_percent`。新应用默认零费。当日已有连接或待核对事件时次日生效，见 `effective_day` |
| 结算 | 仅平台管理员可 `POST /billing/settle`，传 `day` 和查询所得的 `revision`。只允许结算已经结束、无未闭合连接、无需复核的 UTC 账期。收到 409 时重新拉取明细，核对变更后再提交 |
| 预算与工单 | 查询账单返回当日 `alerts` 及该应用的全部 `tickets`。开发者及以上权限可 `POST /tickets` 提交 `subject`、`body`。应用管理员可 `PATCH /tickets`，传 `id`、`status`、`reply`。支持 `open`、`in_progress`、`closed`，请勿写入密钥或个人资料 |

按已验签的媒体节点连接与断开事件计算，事件时间精确到秒。相同 AppID、业务房间和 UID 的重叠连接只计一次，跨天区间按 UTC 午夜拆分。全日合计减去免费额度后，乘以每人分钟单价、除以 60,000，再四舍五入到整数微元。示例中 180,000 人毫秒减免 30,000 人毫秒，单价 240,000 微元，日金额为 600,000 微元，即 0.60 元。

平台标记 `provisional` 时检查 `open_sessions`、`pending_events`，避免把未完整配对的事件当成已确认费用。`settled` 表示快照已锁定，后续迟到事件产生冲突会出现 `requires_review`，应发起复核。预算告警只发送提醒，不中断服务。设为 0 可关闭预算提醒。

`sla.success_percent` 统计通过权限校验后网关签发媒体票的成功率，仅表示签票环节。通话音质请结合水晶球的远端解码、重连、采播停顿、丢包与补偿数据。`sampled_ms`、`tx_bytes`、`rx_bytes` 使用网关收到的有效采样估算。费率与媒体连接时长决定费用，不会按客户端补报次数收取费用。

在账单会话明细中选择「回放」，进入水晶球查看最近 24 小时内保存的遥测。按采样前后跳转、调整播放速度或定位异常。原始客户端时间 `sampled_at_ms` 仅用于排查，网关收报时间 `ts` 用于排序。`replayed` 和 `upload_attempt` 分别指出延迟补报和第几次上报。遥测回放不包含录音。

## 10. 部署范围

内置 HTTPS 入口面向开发者与应用客户端。平台管理员在受保护的管理入口操作企业、账号、套餐和结算。应用管理令牌、Webhooks 与媒体签票凭证各自独立。部署服务端时应为 HTTPS 和媒体 WSS 配置可信证书，并将内部回调、管理和媒体控制端口留在专网。主备模式依赖共享持久卷的独占写入锁，一次仅一个进程提供服务。升级前备份旧目录与独立保管的主密钥。新格式写入后，回滚旧版本需要恢复旧备份。

启用开发者 HTTPS 入口时，一并设置 `CATRTC_PUBLIC_ADDR`、`CATRTC_PUBLIC_HOST`、`CATRTC_PUBLIC_CERT` 和 `CATRTC_PUBLIC_KEY`。主机名不含端口，须与有效证书匹配。内部网关只绑定私网或回环地址。配置 `CATRTC_PLATFORM_FILE` 与独立保管的注册表主密钥和管理员令牌，将 `CATRTC_DEV_MIC_SYNC`、`CATRTC_DASHBOARD_ENABLED` 均关闭。平台管理员只经内网操作。

本轮使用本机证书、独立媒体节点、受控网络与测试价模拟账单。公网域名与证书链、异地共享存储、真实跨地域网络、正式收费均未验收。

为水晶球配置独立的 Redis 持久卷和 AOF。预先做好快照备份和恢复演练。切换写入实例后，按应用、房间、UID、通话和采样序号比对历史记录，再用媒体节点签名事件独立核算时长。节点突然中断可能缺少离房事件，失联旧会话会列入待核对记录，不能按推算时长结算。持久化无法补回启用之前已经丢失的采样。

媒体节点故障时，客户端按最新路由重新取票。所有节点不可用时请求可能返回 503，业务服务需允许在原权限有效期内重新鉴权。已有应用房间在有健康节点后可以继续恢复，新房间仍受熔断保护。主备切换和区域路由都可能存在短暂断音，应以接收端恢复解码判断通话恢复。
