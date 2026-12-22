# Rungic Link：iPhone 的后台来电与短信（第二阶段）

2026-12-22。[123](123-rungic-link.md)“电脑端：iPhone”是第一阶段，只管应用在前台时：iOS 挂起后台应用，连接随之断开。第二阶段让 iPhone 不在前台时也收得到来电和短信：**手机网关 → 推送中继（dmit-gia）→ APNs → iPhone**。来电走 VoIP 推送，PushKit 唤醒应用、立刻报给 CallKit，再连网关；短信走提醒推送，发件人和正文由网关加密，iPhone 上的通知服务扩展解开后显示，中继和 Apple 只见密文。

本篇写的是做成了什么。没在真机上试过的见 §11。

Kevin 定的约束（2026-12-22）：中继用 Swift + Vapor，APNs 用 `vapor/apns`（APNSwift），令牌认证（.p8）；跑在 dmit-gia 上，独立容器，自己的标签和端口。Alice 定的（同日）：登记用方案 A（网关第一次调用就登记，不要邀请码，靠 §8 的限额兜底）；短信推送带发件人和正文，端到端加密（§7）。

## 1. 为什么要中继

APNs 只接受持有团队 .p8 密钥的服务端发来的推送。这把密钥不能放到每台 Rungic 手机上（谁拿到手机镜像就能以我们的名义推送），所以网关请中继代发。中继只知道哪个网关、它的 iPhone 的推送令牌、什么时候推了哪一类；不知道号码，也读不到短信。

## 2. 组成

```
iPhone 应用 ──(rl-ctl/1，已配对的 TLS)──▶ 手机网关 rungic-link ──(HTTPS/1.1，双向 TLS 1.3)──▶ 中继 179.253.226.27:47400 ──(HTTP/2，.p8 JWT)──▶ APNs ──▶ iPhone
```

| 部分 | 代码 |
|---|---|
| 中继 | `services/rungic-push-relay/`（Swift 6.2，Vapor 4.122.4，vapor/apns 5.1.0，APNSwift 7.1.0）；接口细节见它的 `README.md` |
| 网关 | `agent/workspace/rungic_link/push.py`（加密、中继客户端、什么时候推给谁），`gateway.py`（`push.*` 三个请求），`identity.py`（配对记录里的推送登记） |
| iPhone 原生 | `ios/Runner/LinkPush.swift`（PushKit、APNs 令牌、前后台）、`ios/Runner/CallKitCalls.swift`（推送来的来电）、`ios/Shared/PushSeal.swift`（共享钥匙串里的密钥、解密，应用和扩展共用）、`ios/NotificationService/`（通知服务扩展）、`ios/Runner/AppDelegate.swift` 与 `SceneDelegate.swift`（显式引擎） |
| Dart | `lib/src/app/push_registration.dart`，`NativeBridge.pushInfo` / `pushEvents` / `onPushAway`，`CallCenter.woken` |

## 3. 网关怎么向中继证明身份

- **网关**用它已有的身份证书（[123](123-rungic-link.md) §1 的 P-256 自签名证书）做 TLS 客户端证书；中继把证书 DER 的 SHA-256 当网关 id，和配对用的是同一个。Python 一侧是 `ssl.SSLContext.load_cert_chain` 加 `http.client.HTTPSConnection`。
- **中继**用一张长期的自签名证书（`CN=rungic-push-relay`，有效到 2126 年），网关按 DER 的 SHA-256 固定：`push.py` 的 `RELAY_PIN = 40acfdbf9ade507e562a1ac691fcf7dd4105b914c550351960f364c52d1346ed`。握手后先比指纹，不对就 `pin_mismatch`，一个字节都不发。不依赖 CA 和域名。
- **中继怎么收客户端证书**：TLS 由 Vapor 自己终止，前面不能有终止 TLS 的代理。`HTTPServer.Configuration.customCertificateVerifyCallbackWithMetadata` 接受任何非空的客户端证书链，处理请求时从 `Request.peerCertificateChain` 取叶证书算 id。只开 HTTP/1.1：Vapor 在 HTTP/2 的流通道里取不到对端证书链（读源码看到的，没跑过 HTTP/2）。没有客户端证书的连接在握手时就被拒绝。
- **登记（方案 A）**：一个新证书第一次发来合法请求时建网关记录；每个来源 IP 每小时最多 10 个新网关。每个网关只能推给它自己登记的设备，而设备令牌只能从配对过的 iPhone 拿到。最坏的滥用是有人用自己的网关往装了 Rungic Link 的自己的 iPhone 推，靠 §8 的限额封顶。dmit-gia 上 Docker 的端口转发保留了来源地址（2026-12-22T12:45:15Z 的登记日志记的是 K8 的公网 /24，不是 Docker 网桥）。

## 4. 中继的接口

都是 JSON，走双向 TLS。`{device}` 是 iPhone 应用的身份 id（64 位小写十六进制），即配对记录里那台电脑的 `id`。

| 请求 | 体 | 回答 |
|---|---|---|
| `PUT /v1/devices/{device}` | `{"voipToken", "alertToken", "topic": "com.kevinzhow.rungiclink", "environment": "production"\|"sandbox"}`，令牌至少一个 | 204 |
| `DELETE /v1/devices/{device}` | | 204（没有也 204） |
| `POST /v1/devices/{device}/call` | `{"call": "<通话 id>", "sealed": "<§7>"}` | `{"apnsId"}`；没有 VoIP 令牌时 404 |
| `POST /v1/devices/{device}/sms` | `{"count": 1, "sealed": "<§7>"}` | `{"apnsId"}`；没有提醒令牌时 404 |
| `GET /v1/health` | | `{"ok": true}`，不登记网关 |

错误是 `{"error": {"code", "message"}}`：`400 invalid`；`401`（没有客户端证书，实际在握手时就断了）；`404 not_found`（这个网关下没有这台设备或这种令牌）；`410 token_invalid`（APNs 回 `BadDeviceToken`、`Unregistered` 或 `DeviceTokenNotForTopic`，中继已删掉这个令牌，消息里是 APNs 的原因）；`429 rate_limited`（带 `Retry-After`）；`502 apns_error`；`503 unavailable`（连不上 APNs）。

推送（由 APNSwift 的 `APNSVoIPNotification`、`APNSAlertNotification` 和 `Codable` 生成，不手写 JSON）：

```
VoIP：  apns-push-type voip，topic com.kevinzhow.rungiclink.voip，priority 10，expiration 0
        {"rl": {"v": 1, "kind": "call", "call": "c-in-3", "sealed": "…"}}
提醒：  apns-push-type alert，topic com.kevinzhow.rungiclink，priority 10，24 小时后过期，没有 collapse id
        {"aps": {"alert": {"title": "Rungic Link", "body": "新短信"}, "sound": "default", "thread-id": "sms", "mutable-content": 1},
         "rl": {"v": 1, "kind": "sms", "count": 1, "sealed": "…"}}
```

设计稿里的“30 秒内合并短信”没有做：每条短信带着自己加密的正文，各是一条通知。

## 5. 网关

### 5.1 rl-ctl/1 的三个新请求

都需要 `calls` 或 `sms` 授权（否则 `not_granted`），见 [123](123-rungic-link.md) §5.5：

- `push.register {voipToken?, alertToken?, topic, environment, sealKey, away?}` → `{"relay": true|false}`。令牌是小写十六进制，`sealKey` 是 32 字节的 base64。网关把它们记进 `peers.json`（0600）里这台 iPhone 的 `push`，并按 `away` 设这条连接的状态。iPhone 每次连上都发；只有令牌、topic 或环境变了、上次没登记成、或者推送时中继回过 404（它丢了这台设备）时，网关才去 `PUT` 中继（中继每小时只许 30 次），记录里的 `relayed` 说中继有没有。`relay` 说中继现在有没有这台设备。
- `push.unregister` → `{}`：删掉登记，并 `DELETE` 中继。
- `push.away {away}` → `{}`：iPhone 到后台（`true`）或回到前台（`false`）。连接还开着但 iOS 会挂起应用，所以“在后台”和“没连着”一样要推。

`peer.forget`（手机上忘掉这台 iPhone）时也 `DELETE` 中继。控制命令 `peers` 和 `rungic-link peers` 只显示有没有两种令牌、环境和 `relayed`，不显示令牌和密钥；日志里也没有。

### 5.2 什么时候推

- 推给登记了推送、有对应授权、并且**现在够不着**的 iPhone：没有它的连接，或它的连接标了 `away`。
- 来电：`call.state` 里新出现的响铃来电（方向不是 `out`），每通只推一次（记最近 256 个通话 id）。短信：每条 `sms.received`。
- 没有电脑连着时，原来事件源都停；现在只要有 iPhone 登记了推送，短信和来电的轮询就继续跑（只这两个）。网关关闭时不再重启它们（以前关闭过程中连接一断会把刚停的事件源又启动起来，测试里看到过“Task was destroyed but it is pending”）。
- 中继回 410：删掉网关这边对应的令牌，两种都没了就删掉登记；回 404：把 `relayed` 置假，下次 `push.register` 再登记。来电不重试；中继连不上只记一行日志。

### 5.3 配置

默认就推，中继和指纹是 `push.py` 里的常量。`~/.config/rungic-link/config.json` 的 `"push": false` 关掉；`"push": {"relay": "host:port", "pin": "<64 位十六进制>"}` 换中继。

## 6. iPhone 应用

### 6.1 显式引擎

VoIP 推送可能在应用没运行时把它拉起来，这时没有窗口场景。第一阶段的 Flutter 引擎是场景里的 storyboard 建的，没有场景就不跑，Dart 就连不了网关。现在 `AppDelegate` 在 `didFinishLaunching` 里自己建 `FlutterEngine(name: "rungic_link")` 并 `run()`，注册插件、建 `RungicLinkNative`（PushKit 的注册表也在这里建，苹果要求启动时就建）；`SceneDelegate` 有场景时建窗口，放 `FlutterViewController(engine:)`。`Info.plist` 去掉了 `UIMainStoryboardFile` 和场景里的 `UISceneStoryboardFile`。

### 6.2 令牌与登记

- `LinkPush` 建 `PKPushRegistry`（`.voIP`），并 `registerForRemoteNotifications`。令牌转成小写十六进制，变了就告诉 Flutter（`pushChanged`）。
- Flutter 的 `PushRegistration`：每次连上（有 `calls` 或 `sms` 授权时）调 `pushInfo(本机身份 id)`，拿到令牌、topic、环境、`sealKey` 和应用此刻是否在后台，原样发 `push.register`。旧网关不认识这个请求时回错误，什么都不变。
- 环境：`Info.plist` 的 `RLPushEnvironment`，来自构建设置 `RL_PUSH_ENVIRONMENT`：Debug 为 `sandbox`，Release 和 Profile 为 `production`（TestFlight 和 App Store 装的是 Release，令牌属于正式环境）。用 Release 配置但开发签名装到真机（比如 `flutter run --release`）时令牌其实属于 sandbox，会被 APNs 以 `BadDeviceToken` 拒掉、令牌被删；这种装法测推送请用 Debug。
- 前后台：`didEnterBackground` 和 `willEnterForeground` 时原生调 Flutter 的 `pushAway`，Flutter 发 `push.away`；原生开一个后台任务，等 Flutter 回了再结束，iOS 给的几秒内发得出去。

### 6.3 来电：PushKit → CallKit

- 苹果的规定：每条 VoIP 推送都要在回调返回前 `reportNewIncomingCall`，否则系统结束应用，多次之后不再投递。`CallKitCalls.reportPushed` 立刻报：负载里加密的号码解得开就用号码，解不开就显示“来电”；然后告诉 Flutter（`pushWake {call, seq}`），Flutter 马上连网关（`connectNow`），连上后重新要一次通话列表（`CallCenter.woken`）。
- 应用被 VoIP 推送冷启动时，推送可能在 Dart 设好通道处理器之前就到（推测）：Flutter 给还没人听的通道每个只留最新一条消息（`ChannelBuffers.kDefaultBufferSize = 1`），之后若有 `pushChanged` 就把它挤掉；`main()` 等待身份和目录时送到的 `pushWake` 也没有 `PushRegistration` 在听。所以原生记下最新的一次推送（`pushWoken` 回 `{call, seq}`），`PushRegistration` 启动时问一次；连接本来就在启动时建立，只需要让第一份列表算作推送之后的。冷启动这条路没在真机上走过。
- 这通通话先是“待确认”：只有 Flutter 连上后给的列表里有它才确认（这时用手机给的号码更新 CallKit）。列表里没有它，只有在这份列表是推送之后才要的（`seen ≥ seq`）时才以“对方挂断”结束：挂起的应用的 socket 里可能还躺着推送之前的旧列表，那份列表当然还没有这通来电。
- 确认前在 CallKit 上按了接听或拒接：先记下，确认后再发给手机（一分钟后作废）；拒接后这通通话不再报给 CallKit。
- 10 秒内没确认：以 `failed` 结束这通 CallKit 通话，发一条本地通知“连不上手机，这通来电没法在这里接”。
- 同一通来电已经在 CallKit 上（应用还连着、先从列表里报过）时，推送仍要报一次：用同一个 UUID，CallKit 回“已存在”，什么都不变。被拒过的来电再来推送：报一次再立刻结束。

### 6.4 短信：通知服务扩展

- 目标 `NotificationService`，bundle `com.kevinzhow.rungiclink.notificationservice`，iOS 15。提醒推送带 `mutable-content: 1`，系统把它交给扩展。
- 扩展从共享钥匙串读密钥，解开 `rl.sealed`：有通讯录名字时标题是名字、副标题是号码，否则标题是号码；正文是短信（前 600 字节）。解不开（还没有密钥、密钥不对、数据坏了）就原样显示“Rungic Link / 新短信”。
- 密钥：每个应用身份一把 32 字节的随机密钥（CryptoKit `SymmetricKey`），第一次 `pushInfo` 时生成，存在钥匙串访问组 `<团队>.com.kevinzhow.rungiclink.shared`，`AfterFirstUnlockThisDeviceOnly`（开机解锁过一次后可读，锁屏时来的短信也解得开；不进备份）。应用和扩展都有这个访问组，不需要 App Group。应用的钥匙串访问组第一项仍是 `<团队>.com.kevinzhow.rungiclink`，原来的身份私钥不受影响。团队前缀从 `Info.plist` 的 `AppIdentifierPrefix`（构建时展开）读。

### 6.5 配置与开发者后台

- `ios/Runner/Runner.entitlements`：`aps-environment`（文件里是 `development`，App Store 导出时 Xcode 换成 `production`）和上面的两个钥匙串访问组；`ios/NotificationService/NotificationService.entitlements`：共享访问组。
- `UIBackgroundModes`：`audio`、`remote-notification`、`voip`。
- 扩展装在 Runner 的“Embed Foundation Extensions”里，放在 Flutter 的“Thin Binary”脚本之前。扩展的版本号和应用一样取 Flutter 的 `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER`（它的构建配置以 `Flutter/Debug.xcconfig`、`Release.xcconfig` 为基础）。
- 构建号 2（`pubspec.yaml` 的 `0.1.0+2`）。
- 开发者后台：Xcode 自动签名（`-allowProvisioningUpdates`）注册了扩展的 App ID 和它的 App Store 描述文件；App ID `com.kevinzhow.rungiclink` 的推送能力在构建 1 时就已开着。见 §10.3。

## 7. 推送里有什么（加密）

- 中继和 APNs 只见：通话 id（网关生成的不透明 id）、短信条数、`sealed`。
- `sealed` 是 AES-256-GCM，格式是 CryptoKit 的 combined：`base64(nonce 12 字节 ‖ 密文 ‖ tag 16 字节)`；附加数据是 iPhone 的身份 id（ASCII 十六进制），所以别的设备的密文拿来也解不开。
- 明文是 JSON：短信 `{"from": "<号码>", "name": "<通讯录名，可缺>", "text": "<前 600 字节，按字符截>", "at": <毫秒>}`；来电 `{"number": "<号码>"}`。
- 网关一侧：手机镜像里的 Python 没有 `cryptography`，`openssl enc` 不做 AEAD（K8 上 `enc: AEAD ciphers not supported`），所以 `push.py` 经 ctypes 调系统 libcrypto 的 `EVP_aes_256_gcm`（`_Gcm`）。测试用 GCM 规范的测试向量 16 和 `cryptography` 的 `AESGCM` 交叉核对。iOS 一侧是 CryptoKit 的 `AES.GCM.open`。
- 负载上限是提醒 4 KB、VoIP 5 KB；600 字节的正文加密再 base64 后远在上限内，中继另把 `sealed` 限在 3000 个字符。

## 8. 限额

中继（内存里的固定窗口，重启清零；超了回 429 和 `Retry-After`）：

- 每个网关：来电推送每分钟 10、每天 200；短信推送每分钟 30、每天 500；`PUT` 加 `DELETE` 每小时 30。
- 每个来源 IP：每小时 10 个新网关。
- 全局：每秒 50 条推送。

网关：iPhone 连着并在前台时不推；同一通来电只推一次；不重试来电。

## 9. 日志

- 中继的标准输出每个请求一行 JSON：时间、网关 id 前 8 位、设备 id 前 8 位、接口、状态、APNs 状态和原因、`apns-id`、耗时、是否超限。来源 IP 只在新建网关和超限时记，截到 /24（IPv6 /48）。不记令牌、`sealed`、通话 id、证书和密钥。Vapor 自己的消息在标准错误。Docker 的 json-file 日志每个 10 MB、留 5 个（设计稿里的“按天轮转留 14 天”没做）。
- 网关的日志只有“push sms to <名字>: sent / 410 token_invalid / relay unreachable”这类，不带令牌和密钥。

## 10. 部署

### 10.1 dmit-gia 上的中继

| 项 | 值 |
|---|---|
| 地址 | `179.253.226.27:47400`（IPv4 和 IPv6 都监听）；端口选前看过 `ss -ltn` 和 `docker ps`，没有占用 |
| 证书指纹 | `40acfdbf9ade507e562a1ac691fcf7dd4105b914c550351960f364c52d1346ed`（从 K17 经公网 `openssl s_client` 取到的一样） |
| 容器 | `rungic-push-relay`，镜像 `rungic-push-relay:dev`（`sha256:7cd7e3d6187a…`，在 K8 上构建，`docker save` 传过去），标签 `alice.rungic-push=1`，`--memory 256m`，`--restart unless-stopped`，日志 json-file 10 MB × 5；启动时占内存约 3 MB |
| 数据 | 卷 `rungic-push-relay-data`（标签同上）挂在 `/data`，`relay.json` 0600，属容器里的 `relay` 用户（uid 999） |
| 秘密 | `/opt/rungic-push-relay/`（0700 root）下 `tls/`（证书和私钥，私钥 0600）与 `apns/`（`AuthKey_MW3PX977CD.p8`，0600），两个子目录 0700、属 uid 999，只读挂进容器。.p8 只从 K17 经 ssh 标准输入写进去，没进镜像、仓库和日志 |
| 环境变量 | `RELAY_TLS_CERT`、`RELAY_TLS_KEY`、`APNS_KEY_PATH`、`APNS_KEY_ID=MW3PX977CD`、`APNS_TEAM_ID=ZF6B5F34CY`、`APNS_TOPIC=com.kevinzhow.rungiclink` |

没动别的容器（`gost-*`、`condescending_meitner`）、1595 的 SwiftWire 中继和主机网络配置；主机 nft 的 input 策略本来就是 accept，没有加规则。

更新：在 K8 上 `docker build -t rungic-push-relay:dev services/rungic-push-relay`，`docker save | gzip` 传到 dmit-gia `docker load`，再 `docker rm -f rungic-push-relay` 后用同样参数 `docker run`。数据在卷里，证书不变，网关的指纹不用改。换证书就要同时改 `push.py` 的 `RELAY_PIN` 并重新部署网关。

### 10.2 网关

改的是 `rungic_link/` 下的 `push.py`（新）、`gateway.py`、`identity.py`、`cli.py`、`__init__.py`，部署到手机上时放进 `/usr/lib/rungic-link/rungic_link/` 再重启用户服务 `rungic-link.service`。

### 10.3 开发者后台

构建 2 的归档和导出（2026-12-22，Mac mini，`xcodebuild archive` 与 `-exportArchive`，都带 `-allowProvisioningUpdates`，App Store Connect 方式导出到文件夹，没有上传）时 Xcode 在团队 ZF6B5F34CY 下做了这些（导出的分发日志 `IDEDistributionProvisioning.log` 里的请求，和描述文件里的日期）：

- 13:28:37Z 注册 App ID `com.kevinzhow.rungiclink.notificationservice`（名字 `XC com kevinzhow rungiclink notificationservice`，只有默认的 In-App Purchase 能力；扩展不需要推送能力）。
- 13:28:38Z 为它建 App Store 描述文件 `iOS Team Store Provisioning Profile: com.kevinzhow.rungiclink.notificationservice`（uuid `b0efe26a-…`）。
- 归档时扩展的 App ID 还没有，扩展用的是团队通配开发描述文件 `iOS Team Provisioning Profile: *`，它的创建时间是 13:26:33Z（这次归档时建或重建的；日志里没有这条请求，按日期推断）。
- App ID `com.kevinzhow.rungiclink` 这次没变：用的开发描述文件（uuid `004e7e69-…`，10:58:52Z 建）和 App Store 描述文件（`f0978d30-…`，10:59:54Z 建）是构建 1 时的，里面已经有 `aps-environment`（开发是 `development`，App Store 是 `production`），即推送能力在构建 1 时就已开在这个 App ID 上。

导出的 IPA 里应用的 `aps-environment` 是 `production`，两边的钥匙串访问组都在，`beta-reports-active` 为真。

## 11. 检查与证据

- **中继**：`swift test` 27 个（XCTVapor，假 APNs；一个走真实的双向 TLS）：登记、令牌校验、只看得到自己的设备、410 删令牌、502/503、各项限额和 `Retry-After`、`relay.json` 0600、日志里没有令牌和 `sealed`。2026-12-22T12:42:52Z 在 K8 的 `swift:6.2-noble` 容器里重跑过，全过。
- **APNs 认证**：`rungic-push-relay apns-check` 用全零令牌推一次，四种组合 2026-12-22T12:44:34–35Z 都回 `{"reason":"BadDeviceToken","status":400}`（production / sandbox × alert / voip），不是认证错误：密钥、团队和两个 topic 都被接受。
- **网关**：`tools/tests/test_rungic_link_push.py`：加密（规范向量、篡改、附加数据、和 `cryptography` 交叉）、登记字段、中继客户端（真 TLS 的替身中继：出示网关证书、指纹不对什么都不发）、登记只在变了时告诉中继、在后台和断开时推来电和短信且前台连着不推、410 删令牌、忘掉 iPhone 时告诉中继、配置开关。`RUNGIC_PUSH_RELAY_E2E=1` 时多跑一个对真中继的测试：2026-12-22T12:45:15Z，中继新建了这个网关（日志 `newGateway`），来电和短信推到 APNs sandbox，APNs 回 `BadDeviceToken`，中继回 410，网关删掉了两个令牌。
- **Dart**：`test/push_registration_test.dart`（每次连上都登记、没令牌或没授权不登记、前后台告诉网关、VoIP 推送后马上连并重新要列表、报给 CallKit 的列表带 `seen`），`test/capabilities_test.dart` 跟着改了 `calls` 的参数。
- **模拟器**（iOS 27.3，Mac mini，2026-12-22，集成测试和驱动脚本不提交）：真网关（契约替身做手机）经真中继、真 APNs sandbox 推到模拟器。模拟器拿到了 APNs 和 PushKit 两种令牌。下面的时间是 push5 这一轮（UTC；push3 在 13:05–13:07Z 跑过同样的前五步，结果相同）。证据在 Mac mini `/Volumes/Data/tmp/Alice/rl-ios/evidence/push5/`（截图、设备日志、网关日志），副本在 K17 `/var/tmp/Alice/rl-ios-push/push5/`。
  - 应用在后台（还连着、已告诉网关 `away`）时手机收到短信：网关推出，通知服务扩展解开，横幅显示标题“招商银行”、副标题“95555”、正文“您的验证码是 731905，5 分钟内有效。…”（13:15:25Z 推出，截图 p02-relay-banner-3）。
  - 经中继推一条用别的密钥加密的：扩展照样被调起，显示“Rungic Link / 新短信”（13:15:42Z，p03）。
  - `xcrun simctl push` 的模拟推送：通知显示“Rungic Link / 新短信”，但这个版本的模拟器**不为 simctl 的推送调起通知服务扩展**（设备日志里没有 ServiceExtension 的记录），所以解密只能用真 APNs 推送看（13:16:02Z，p04）。
  - 来电在应用在后台、连接还开着时响铃：VoIP 推送到了，PushKit 回调用已有的 UUID 报给 CallKit，CallKit 回“已存在”，Flutter 收到 `pushWake`（13:16:16.97Z）。模拟器没有来电界面，callservicesd 随即结束了这通 CallKit 通话（和第一阶段一样），挂断到了网关（13:16:17Z）。
  - 来电在连接断开时响铃（断开证据脚本的隧道，网关上已没有这台 iPhone 的连接）：VoIP 推送到了，PushKit 回调里解开了加密的号码，以新的 UUID 报给 CallKit，显示名是“13800138001”（设备日志 13:16:49.93Z）；callservicesd 随即结束它（13:16:50.02Z），这时还连不上手机，挂断被记下；隧道恢复后应用重新连上（13:17:31Z），通话列表里有这通来电，记下的挂断随即发到网关（`call.hangup c-in-2`，13:17:31Z）。
  - 通知权限：iOS 在应用启动时弹的权限框 simctl 授不了，证据脚本用一个不提交的 XCUITest 在 SpringBoard 上点“允许”。
  - 回到前台：重新连上，`push.away false`，短信页里有新短信（13:17:46Z，p06）。
  - 前一轮（push4，13:09–13:12Z）没走到推送：配对连接在模拟器上 14 秒后才到网关、被中止（网关日志 `handshake … ConnectionAbortedError`，同一时间设备日志有 `Keyboard queue task timeout`），测试在“比对数字”处超时；原样重跑（push5）通过。推测是模拟器卡顿，没再查。
  - 加了 `pushWoken`（§6.3）之后重跑一轮（push6，13:30–13:37Z，证据同目录 `push6/`）：配对、登记、连着时的 VoIP 推送（`pushWake seq=1`，13:34:47Z）、断开时的 VoIP 推送（显示名“13800138001”，13:35:22Z；重连后记下的挂断送到网关，13:36:03Z）和回到前台都和 push5 一样。这一轮通知权限框在应用转到后台时才被点，没点上（设备日志 `UNAuthorizationStatus=NotDetermined`，通知被系统丢掉），所以短信横幅那三步没有显示；这是证据脚本的时机问题，应用的通知路径以 push5 为准。

## 12. 没有验证的

- 真机上的一切：TestFlight 构建（production 环境）的令牌登记和推送送达；锁屏时 VoIP 推送拉起应用、CallKit 来电界面、在锁屏上接听后连网关和通话声音；10 秒连不上时的“失败”和本地通知（模拟器上 CallKit 自己先把通话结束了，走不到）；被系统杀掉的应用被 VoIP 推送冷启动（显式引擎这条路）。
- 通知服务扩展在真机锁屏时读钥匙串（`AfterFirstUnlockThisDeviceOnly`）。
- iPhone 在外面（不在局域网）时能不能连上网关：取决于用户选的路线（SwiftWire），iOS 上有没有 SwiftWire 客户端没核。连不上时来电只能以“失败”结束。
- 中继长期运行（内存、日志量）、多个网关同时用；Docker 端口转发对 IPv6 来源地址的处理。
