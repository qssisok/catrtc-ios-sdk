# CatRTC 1.7.0 开发者平台与服务端签票

这份指南面向负责账号鉴权、语聊房、回调和质量监控的后端开发者。客户端接入前，先在开发者工作台 `/developer` 确认应用环境、音质档位与配额。使用平台分配的 HTTPS 网关，下文示例中的域名和业务标识仅作演示。

## 1. 第一次接入

1. 为每个产品的测试环境和生产环境分别创建应用。同一产品、同一环境的 iOS、Android、Windows 端使用相同的 AppID。不同 AppID 的同名房间和同名账号彼此隔离。
2. 业务服务端验证当前登录账号、房间准入、订阅权限与麦位归属。由服务端选择应用及签名密钥，从账号会话取 UID，并根据已确认的业务权限决定是否允许发声。
3. 业务服务端为每次入房签发短期 Token。客户端只接收 AppID、房间号、UID、业务 Token 及到期时间等必要字段。通过 HTTPS 返回给已认证用户，响应设置 `Cache-Control: no-store`。
4. 客户端将 AppID、网关地址、UID 和取票逻辑交给 CatRTC 客户端 SDK。SDK 使用业务 Token 换取媒体票，连接媒体房并上报质量。续期、重连、切换房间或麦位变化时，重新确认权限并取新票。主动撤销实时麦权时，由业务服务端同时调用房管接口。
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

计量基于客户端上报。缺失速率无法推算实际流量，重传、协议开销和长时间断网可能使结果与网络账单不同。请将其用于运营核对，财务结算应另核对计费记录。

可在 `/developer/inspector` 查看本应用的水晶球，或使用以下只读接口。时间范围参数 `from_ms`、`to_ms` 采用 Unix 毫秒。历史数据受可用采样、保留窗口和存储容量限制。

| GET 路径 | 查询参数与用途 |
|---|---|
| `/inspector/rooms` | 可选 `q`，检索当前房号或 UID |
| `/inspector/room` | 必填 `room_id`。读取成员、实时指标与诊断，尚无详情时 `data` 可为空 |
| `/inspector/recent` | 可选 `q`、`limit`（1 至 256，默认 100） |
| `/inspector/timeline` | 必填 `room_id`。最近一小时内的事件，可选时间范围与 `limit`（1 至 1000，默认 300） |
| `/inspector/history` | 必填 `room_id`。最近 24 小时内的采样，可选 `uid`、`sender_uid`、时间范围与 `limit`（1 至 1000，默认 300） |
| `/inspector/quality` | `days=7` 或 `days=30`，默认 7 天，按 UTC 日聚合 |

排查单向无声时，将接收方传入 `uid`，说话方传入不同的 `sender_uid`。例如 `/inspector/history?room_id=demo-room&uid=member-b&sender_uid=member-a`。返回的 `samples` 使用网关收报时间 `ts`（毫秒）对齐，发送端匹配需满足同节点、同路由版本且相差不超过 1500 毫秒。查看 `truncated` 判断结果是否截断，必要时缩小时间范围。核对同一时间窗、同一会话及相同采样序号，排除重传和重复样本。未采集的指标代表未知，不能视为零。远端解码电平只能说明 SDK 解码情况，扬声器是否实际可听仍需设备验证。

## 6. Webhook 签名与重试

管理员调用 `PUT /webhook`。仅支持可公开访问的 HTTPS 地址，端口为 443，不允许内嵌凭证、查询串、片段或重定向。未传 `events` 或传入空数组表示全部事件。每次保存有效地址均轮换密钥，响应包含 `app` 与一次性 `webhook_secret`，需同步更新接收端。发送 `{"url":""}` 可停用。

```json
{
  "url": "https://callbacks.example.com/catrtc",
  "events": ["room.join", "room.leave", "mic.grant", "mic.revoke"]
}
```

事件通过 POST 发送 JSON，字段为 `event_id`、`app_id`、`event`、`timestamp`、`data`。支持 `room.join`、`room.leave`、`mic.grant`、`mic.revoke`、`room.kick`、`room.close`、`room.open`、`moderation.result`、`route.changed`。数据按事件包含房间、用户、审核结果或路由变化等字段。事件正文的 `timestamp` 是事件时间，验签使用请求头中的投递时间。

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

以 `(app_id, event_id)` 建立唯一约束，将事件和待处理任务可靠入库后快速返回 2xx，重复事件直接应答成功。每次投递超时 5 秒。遇传输错误、408、429 或 5xx，平台分别等待约 300 毫秒和 1 秒后重试，合计最多三次。重试保持事件 ID，重新计算投递时间和签名。

回调为尽力投递，队列有界且保存在内存。平台重启、队列满、应用停用或轮换回调密钥时可能丢失待投递事件。定期与 `/rooms`、`/usage`、`/audit` 核对状态，重要业务以自身持久记录为准。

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
