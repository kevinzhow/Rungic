# Rungic Link：iPhone 的后台来电与短信（第二阶段设计，未实现）

2026-12-22。[123](123-rungic-link.md)“电脑端：iPhone”是第一阶段：只管应用在前台时。iOS 会挂起后台应用，连接随之断开，所以 iPhone 不在前台时收不到来电和短信。本篇是第二阶段的设计：**手机网关 → 推送中继 → APNs → iPhone**。来电走 VoIP 推送（PushKit 唤醒应用，立刻报给 CallKit），短信走普通提醒推送。**没有实现，也没有在开发者后台开任何能力。** 文中的 API 名照 APNSwift/Vapor 的文档写，没在代码里核过，实现时以实际版本为准（标“没核”的地方）。

Kevin 定的约束（2026-12-22）：

- 中继跑在我们的服务器 dmit-gia 上（公网）：独立容器，有自己的标签和端口。
- 用 Swift + Vapor 写，APNs 用 Vapor 的 `vapor/apns`（基于 APNSwift），令牌认证（.p8）。

## 1. 为什么要中继

APNs 只接受持有团队 .p8 密钥的服务端发来的推送。这把密钥不能放到每台 Rungic 手机上（谁拿到手机镜像就能以我们的名义推送），所以手机网关只能请中继代发。

中继只知道三件事：
- 哪个网关；
- 它配对的哪台 iPhone 的推送令牌；
- 什么时候发了一条什么类型的推送。

它不知道号码，也不知道短信内容。

## 2. 组成

```
iPhone 应用 ──(rl-ctl/1，已配对的 TLS，§5)──▶ 手机网关 rungic-link ──(HTTPS，双向 TLS)──▶ 中继（dmit-gia）──(HTTP/2，.p8 JWT)──▶ APNs ──▶ iPhone
```

- **iPhone 应用**：
  - 向系统要两种令牌：PushKit 的 VoIP 令牌，和 `registerForRemoteNotifications` 的提醒令牌；
  - 连着网关时用 `push.register` 交给网关；
  - 收到 VoIP 推送时报来电给 CallKit，再连网关。
- **网关**：
  - 把令牌记在这台电脑的配对记录里（`peers.json`，0600）；
  - 这台 iPhone **没连着**时，有来电或新短信就请中继推送；连着时什么都不推（前台已经有了）。
- **中继**：
  - 记网关和令牌；
  - 按限额代发，处理 APNs 的回复。

## 3. 网关怎么向中继证明身份

- **网关**：用它已有的身份证书做 TLS 客户端证书（[123](123-rungic-link.md) §1 那张 P-256 自签名证书）。网关的 id 就是证书 DER 的 SHA-256，和配对用的是同一个，所以中继不需要另一套账号或密钥。Python 一侧只是 `ssl.SSLContext.load_cert_chain`，加 `http.client.HTTPSConnection(context=…)`。
- **中继**：也用一张长期的自签名证书。网关按它的 SHA-256 固定（随 Rungic 镜像发布，写在网关配置里），和 §1 的做法一样，不依赖 CA 和域名。所以 dmit-gia 只要开一个端口。
- **中继怎么验证客户端证书**：
  - TLS 必须由中继自己终止，前面不能有终止 TLS 的反向代理，否则拿不到客户端证书。
  - 在 TLS 握手里接受任何格式正确的客户端证书，再用证书 DER 的 SHA-256 查网关表。
  - Vapor 的 HTTP 服务器配置有自定义证书校验的回调（`customCertificateVerifyCallback`，没核）。
- **登记**（谁能成为网关）：
  - 方案 A（推荐，简单）：首次用一张新证书调用就登记，不用邀请码。但每个网关只能推给它自己登记的令牌，而令牌只能从配对过的 iPhone 拿到。最坏的滥用是有人拿我们的 .p8 往装了 Rungic Link 的自己的 iPhone 推送，靠 §7 的限额封顶。
  - 方案 B：中继管理员发一次性邀请码，首次调用时绑定证书。
  - 取哪种由 Kevin 定。

## 4. 中继的接口（网关调用）

都是 HTTPS + JSON，走双向 TLS（§3）。`{device}` 是这台 iPhone 应用的身份 id，即配对记录里电脑的 `id`。

| 方法 | 路径 | 体 | 作用 |
|---|---|---|---|
| `PUT` | `/v1/devices/{device}` | `{"voipToken": "<hex>", "alertToken": "<hex>", "topic": "com.kevinzhow.rungiclink", "environment": "production"}` | 登记或替换这台 iPhone 的令牌。`environment` 由应用自己报：开发构建为 `sandbox`，TestFlight 和 App Store 为 `production`。回 204。 |
| `DELETE` | `/v1/devices/{device}` | — | 取消配对（`peer.forget`）或应用关掉推送时删除。回 204。 |
| `POST` | `/v1/devices/{device}/call` | `{"call": "<通话 id>", "sealed": "<可选，§6>"}` | 来电：发 VoIP 推送。回 `{"apnsId": "…"}`。 |
| `POST` | `/v1/devices/{device}/sms` | `{"count": 1, "sealed": "<可选，§6>"}` | 新短信：发提醒推送。回 `{"apnsId": "…"}`，或合并时回 `{"coalesced": true}`。 |
| `GET` | `/v1/health` | — | 存活检查，不需要客户端证书，不返回任何数据。 |

错误码：
- `401`：没有客户端证书，或证书未登记且是方案 B。
- `404`：这个网关下没有这台设备。
- `410`：APNs 说令牌失效（`Unregistered`、`BadDeviceToken`）。中继已删除这台设备，网关把它标成“推送已失效”，下次 iPhone 连上时让它重新登记。
- `429`：超限额，带 `Retry-After`。
- `502`：APNs 出错。网关不重试来电（过时的来电推送没有意义），短信最多重试一次。

## 5. iPhone 应用一侧

- **令牌登记**：
  - 应用启动时建 `PKPushRegistry`，`desiredPushTypes = [.voIP]`；
  - 同时 `UNUserNotificationCenter.requestAuthorization` 后 `registerForRemoteNotifications`；
  - 拿到或换了令牌时，连着网关就发 rl-ctl/1 的新请求 `push.register {voipToken, alertToken, topic, environment, sealKey?}`，网关回 ok 后由网关去中继登记；
  - 令牌不经第三方，也不发给我们别的服务。
  - 这是协议的新操作，要同时改 [123](123-rungic-link.md) §5 和网关；需要 `calls` 或 `sms` 授权，只登记被授权的那种。
- **VoIP 推送 → PushKit → CallKit**：
  - 苹果的规定：在 `pushRegistry(_:didReceiveIncomingPushWith:for:completion:)` 里必须先 `reportNewIncomingCall`，再调完成回调；做不到的话系统会结束应用，多次之后不再投递 VoIP 推送。
  - 所以负载里不带号码时，先报一个“Rungic 来电”的占位（`CXHandle` 用通话 id，`localizedCallerName` 用“来电”），然后在后台连网关（局域网或 SwiftWire），从 `call.state` 拿到号码，再 `reportCall(with:updated:)`。
  - 之后接听、按键、挂断和第一阶段的 CallKit 路径相同。
  - 10 秒内连不上网关时，以 `failed` 结束这通 CallKit 通话，并发一条本地通知“连不上手机，来电没法在这里接”。
  - 来电在手机上结束了（对方挂断，或在手机上接了）：连着网关时从 `call.state` 得知；没连上时按上一条超时结束。不为“结束”另发推送，因为每条 VoIP 推送都必须报一通新来电。
- **短信提醒**：系统直接显示，标题“Rungic Link”，正文“新短信”或“N 条新短信”，同一个 `thread-id`（`sms`）。点开应用后连网关，读到真正的短信。只有选了 §6 的加密正文时，才需要通知服务扩展（Notification Service Extension）。
- **前提**：iPhone 在外面时，要能经局域网或 SwiftWire 连到手机网关，否则 VoIP 推送只能叫醒它说“连不上”。iOS 上有没有 SwiftWire 客户端（网络扩展）没核，这是第二阶段能否在外面接电话的关键依赖。
- **开发者后台与工程**（第二阶段时做，现在都没开）：
  - App ID `com.kevinzhow.rungiclink` 开 Push Notifications；
  - Xcode 里加 Push Notifications 能力（`aps-environment`）；
  - 在 Keys 里建一把启用 APNs 的 .p8（团队级，VoIP 推送也用它，不需要 VoIP 证书）；
  - `UIBackgroundModes` 里的 `voip` 第一阶段已有。

## 6. 推送里有什么（隐私）

- **默认不带任何内容**：
  - 来电只有通话 id，即网关生成的不透明 id，不是号码；
  - 短信只有条数。
  - 中继和 APNs 都看不到号码和正文。
- **可选，加密正文**（Kevin 决定开不开）：
  - iPhone 应用在 `push.register` 里附一把 32 字节随机密钥 `sealKey`。它经已配对的 TLS 连接交给网关，只存在网关的配对记录（0600）和 iPhone 的钥匙串（`AfterFirstUnlockThisDeviceOnly`，应用组共享给通知服务扩展），中继从来拿不到。每次重新登记就换一把。
  - 网关用 AES-GCM 加密：Python 用 `cryptography` 的 `AESGCM`（手机镜像里有没有这个库没核），iOS 用 CryptoKit 的 `AES.GCM.open`。都是框架原语，不自己写密码学。
  - 明文是 `{"from": "<号码>", "name": "<通讯录名>", "text": "<前 600 字节>", "at": <毫秒>}`，附加数据是设备 id；放进 `sealed`（base64 的 nonce‖密文‖tag）。
  - 中继原样放进负载的 `rl.sealed`。提醒推送带 `mutable-content: 1`，通知服务扩展解开后改写标题和正文；解不开就保留“新短信”。
  - 来电也可以带 `sealed` 的号码，PushKit 回调里直接解开，报给 CallKit 时就有号码。
- 负载上限：普通推送 4 KB，VoIP 5 KB。正文截到 600 字节，加密和 base64 之后远在上限内。

负载示例（不带内容时）：

```
VoIP：  apns-push-type: voip，apns-topic: com.kevinzhow.rungiclink.voip，apns-priority: 10，apns-expiration: 0
        {"rl": {"v": 1, "kind": "call", "call": "c-in-3"}}
提醒：  apns-push-type: alert，apns-topic: com.kevinzhow.rungiclink，apns-collapse-id: sms
        {"aps": {"alert": {"title": "Rungic Link", "body": "新短信"}, "sound": "default", "thread-id": "sms"}, "rl": {"v": 1, "kind": "sms", "count": 1}}
```

负载由 APNSwift 的通知类型和 `Codable` 生成（`APNSAlertNotification`、`APNSVoIPNotification`，没核），不手写 JSON。

## 7. 限额

中继一侧的限额：

- **每个网关**：来电推送每分钟 10 条、每天 200 条；短信推送按设备合并，30 秒内只发一条（后来的条数累加；`apns-collapse-id: sms` 让通知中心只留最新一条），每天 500 条；`PUT`/`DELETE` 每小时 30 次。
- **登记**：每个来源 IP 每小时最多 10 个新网关（方案 A）。
- **全局**：每秒 50 条推送。超过时排队最多 2 秒，再超回 429，保护 APNs 账号。
- 计数放内存（重启清零可以接受）。超限回 `429` 和 `Retry-After`。

网关一侧的规则：

- iPhone 连着时不推。
- 同一通来电只推一次。
- 中继回 `429` 时不重试来电。

## 8. 记什么日志

- **记**（每个请求一行 JSON）：
  - 时间、网关 id 前 8 位、设备 id 前 8 位、接口、推送类型；
  - APNs 回的状态码和 `apns-id`、耗时；
  - 是否合并、是否超限。
- **不记**：
  - 令牌（库里存全文，日志里只有它 SHA-256 的前 8 位）；
  - 负载、`sealed`、通话 id、号码、条数以外的任何短信信息；
  - 客户端证书本身。
- **来源 IP** 只在登记和超限拒绝时记，并截到 /24（IPv6 截到 /48）。
- 日志写在容器的卷里，按天轮转，留 14 天。
- .p8 密钥作为只读文件挂进容器（0400），key id 和 team id（ZF6B5F34CY）用环境变量，都不进日志和镜像。

## 9. 部署（dmit-gia）

- **容器**：
  - 名字 `rungic-push-relay`，标签 `rungic.push-relay=1`，自己的端口（例如 47400/tcp，开放前和 Kevin 确认）。
  - 卷：SQLite 数据库（Fluent，两张表：`gateways(id, certDER, created, lastSeen)` 和 `devices(gateway, device, voipToken, alertToken, topic, environment, updated)`）、日志、.p8。
- **镜像**：按 dmit-gia 的架构在同架构的机器上构建，不用模拟（本机规则）；dmit-gia 是什么架构没核。
- **APNs 环境**：按设备记录里的 `environment` 选 `api.push.apple.com` 或 `api.sandbox.push.apple.com`，两个客户端都建。

## 10. 第二阶段要改的地方（清单）

- 协议（[123](123-rungic-link.md) §5）：`push.register`、`push.unregister`；`hello` 里告诉 iPhone 推送状态（已登记、已失效）。
- 网关：配对记录存令牌和 `sealKey`；来电和新短信时调中继；`peer.forget` 时 `DELETE`；中继证书指纹的配置。
- 中继：本篇 §3–§9，加离线测试（假 APNs，检查限额、合并、410 的处理、日志里没有令牌和内容）。
- iOS 应用：PushKit、远程通知登记、占位来电与 10 秒超时；选了加密正文才需要通知服务扩展和应用组。
- 开发者后台：Push Notifications 能力和 .p8 密钥（§5）。

## 11. 没定或没核的

- 登记方案 A 或 B（§3），加密正文开不开（§6），中继端口（§9）。
- iOS 上的 SwiftWire 客户端，决定 iPhone 在外面时能不能接（§5）。
- Vapor 的客户端证书回调、APNSwift 的类型名，手机镜像里的 `cryptography`，dmit-gia 的架构（都没核）。
