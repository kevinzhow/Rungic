# Rungic Link：电脑配对与连接协议（v1）

## 范围与来源

2026-12-20，用户要求做一个电脑端常驻工具（先 macOS，以后 Windows、Linux）：和 Rungic 手机配对后，在电脑上收发短信、接打电话、看相册，并能进入远程桌面；配对要同时支持局域网和 SwiftWire 组网。设计稿与决定记录见 Raft #rungic:#105（形态为屏幕右上角菜单栏；第一期为配对、短信、电话、远程桌面，相册第二期；电脑端界面与协议用 Flutter，平台相关部分用原生代码；远程桌面用从 RemoteSurface 拆出的 RemoteSurfaceKit）。

本篇只定义**手机网关与电脑端之间的协议**，是两端分头实现的共同契约。状态：**手机网关第一片已实现并通过离线测试，未经实机验收**（见文末“实现（第一片）”）；电脑端未实现。不能据本篇宣称功能可用。

复用的现有能力（复用优先）：

- 短信：`AndroidSmsBridge`（`op: sms`，见 [107](107-android-sms.md)）。
- 通话：`CallDaemon`（抽象 socket `com.rungic.calls.v1`：`status`、`dial`、`hangup`、`answer`、`dtmf`、`audio` 双向 24 kHz PCM）与 `InCallBridge`（`com.rungic.incall.v1`），见 [63](63-call-proxy.md) 与 `agent/assistant/skills/rungic-messages-calls/calls.md`。
- 远程桌面：`agent/workspace/rungic-remote`（RemoteSurface Host，`127.0.0.1:3390`，账号 `rungic` 与随机密码）。
- 网络：独立网络模式的 pasta（[116](116-own-network.md)）；G100 上的 SwiftWire Agent 在容器内自己的一层 pasta 网络中运行，只开本机代理。

网关 `rungic-link` 运行在 Linux 容器的桌面用户下，不需要 root；需要 root 的操作仍由安卓侧已有守护进程完成，网关只经它们已有的本地 socket 调用。

## 1. 身份

- 每一端有一把长期 P-256 密钥和一张自签名证书（有效期 100 年，CN 任意），生成一次后永不重签：`openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 -subj /CN=rungic-link`。**身份 = 证书 DER 的 SHA-256**，下文记作 `id`，以小写十六进制表示。（用整张证书而不是公钥信息，是为了两端都不必解析 ASN.1：Python `getpeercert(binary_form=True)` 与 Dart `X509Certificate.der` 直接可得。）
- 手机：密钥与证书在 `~/.config/rungic-link/identity/`（0600）。已配对电脑列表在 `~/.config/rungic-link/peers.json`（0600）：`id`、名称、平台、允许的能力、配对时间、最近一次连接的时间与路径。
- 电脑：私钥放系统安全存储（macOS 钥匙串，仅本机、不同步；Windows DPAPI；Linux Secret Service）。已配对手机记录 `id`、名称、已知地址列表（局域网地址、组网名，不存组网 IP）和手机最后报告的端口。
- 证书不靠 CA 校验，只比对 `id`。地址可以随时变化，身份不变。

## 2. 发现与地址

- **局域网**：手机经安卓 NSD 注册 `_rungic-link._tcp`，端口为网关当前端口，TXT：`v=1`、`id=<id 前 16 位>`、`name=<手机名称>`。容器内 pasta 不收发组播，所以注册由安卓侧完成（给平台桥加一个注册/注销操作）。
- **SwiftWire**：电脑读本机 SwiftWire Agent 的 Peer 列表，或由用户填写组网名（例如 `g100.wire.net`），每次连接前现解析地址，用配对记录里的端口（没有记录时用默认 47390）做 `info` 探测（见 §4）。
- **手填**：IP 或域名。
- 电脑对一台已配对手机的所有已知地址**并行发起连接，先完成 TLS 且 `id` 匹配的胜出**，局域网地址比组网地址早 300 ms 发起。网络变化时断开重连，重新竞速。

## 3. 传输

- 一个 TCP 端口，默认 **47390**，网关配置项 `port` 可改；当前端口由 NSD 记录和 `hello`（§5）告诉电脑。TLS 1.3，双向证书。
- 用 **ALPN** 区分连接用途，每种用途一条独立的 TLS 连接，避免大流量拖慢实时流：

| ALPN | 用途 | 需要已配对 |
| --- | --- | --- |
| `rl-pair/1` | `info` 探测、配对 | 否 |
| `rl-ctl/1` | 请求、响应与推送 | 是 |
| `rl-audio/1` | 一路通话音频 | 是，且允许“电话” |
| `rl-rdp/1` | 一路远程桌面 RDP 字节流 | 是，且允许“远程桌面” |
| `rl-media/1` | 相册（第二期，本篇只占位） | 是，且允许“相册” |

- 客户端证书：`rl-pair/1` 连接**不出示**客户端证书（证书放在 `pair.begin` 里）；其余连接**必须出示**。网关的 TLS 设置为“可选客户端证书”，信任锚就是已配对电脑的证书本身（自签名证书可直接作信任锚，`peers.json` 变化时重建 TLS 设置）：出示了未配对证书的连接在握手时即失败。握手后网关再核对：非 `rl-pair/1` 必须带证书、该能力已被允许；不满足时发一行错误（§5 格式，`code: not_paired` 或 `not_granted`）后关闭。12-20 已用 Python 3 `ssl` 与 openssl 生成的证书验证这一组合（已配对通过，未配对和无证书分别在握手时拒绝）。
- 网关只监听容器内地址。局域网：独立网络模式的 pasta 转发网关端口进入容器（目前只转发 22，需增加）。
- SwiftWire 组网入站由 Rungic 自带的小服务 `rungic-link-mesh` 负责，不改 SwiftWire 自己的服务文件（不属于本仓库，重启它会断掉经它出网的服务）。它按网关配置读端口，按设备实际情况三选一，Agent 重启后重新判断：
  1. Agent 在容器内、套着自己的一层 pasta 网络（12-20 的 G100）：这层里有组网网卡 sw0（“no capture”只表示不接管全部流量）。服务进入 Agent 进程的网络命名空间，监听网关端口的所有地址，原样转到 `10.0.2.2:<端口>`（这层 pasta 把它映射到容器）。这层对外可达的只有组网网卡，效果等同只对组网开放。12-20 实测：从 K17 经组网连入这层里的临时监听成功；这层经 `10.0.2.2` 能连到容器。
  2. Agent 直接在容器网络里有组网网卡：无需转发。
  3. SwiftWire 是安卓 VPN 应用：走局域网那层 pasta 的端口转发；该 VPN 应用是否把入站连接交给系统待实测。
  Linux Agent 没有 `expose`，也不需要。验收至少覆盖 G100 与 G100 S 两台设备（#rungic:#108）。

## 4. 配对（`rl-pair/1`）

帧格式同 §5（每行一个 JSON）。电脑是发起方。配对过程中电脑接受任意服务端证书，但记下其 `id`；电脑在 `pair.begin` 里附上自己证书的 DER，手机由此得到电脑的 `id`。电脑此时并未证明持有私钥，但之后的每条连接都要用该证书完成 TLS 客户端认证，中间人换掉证书会让 6 位数字对不上，原样转发则之后无法冒充。

1. 电脑 → `{"id":1,"op":"info"}`；手机 → `{"id":1,"ok":true,"v":1,"product":"rungic-link","name":"G100","phoneId":"<id>","pairing":true}`。`pairing` 表示手机此刻是否在“连接电脑”界面。只探测时到此关闭。
2. 电脑生成 32 字节随机数 `nM`，发 `{"id":2,"op":"pair.begin","name":"Kevin 的 MacBook","platform":"macos","cert":"<base64 证书 DER>","commit":"<hex SHA-256(nM)>"}`。手机不在“连接电脑”界面时回 `code: not_pairing`。
3. 手机生成 32 字节随机数 `nP`，回 `{"id":2,"ok":true,"nonce":"<hex nP>"}`。
4. 电脑发 `{"id":3,"op":"pair.reveal","nonce":"<hex nM>"}`。手机核对 `SHA-256(nM)` 等于第 2 步的 `commit`，不等则回 `code: bad_commit` 并结束。
5. 两端各自计算 6 位数字：`code = uint32_be(SHA-256("rungic-link-pair-v1" ‖ phoneId ‖ macId ‖ nP ‖ nM)[0..4]) mod 1000000`，左补零。`phoneId`、`macId` 为 32 字节原始摘要，`‖` 为字节拼接。两端同时显示。
6. 手机上显示电脑名称、6 位数字和可勾选的能力（短信、电话、远程桌面，相册第二期出现；默认全选），用户核对一致后点“一致”。电脑上用户也点“一致”，电脑发 `{"id":4,"op":"pair.confirm"}`。
7. 手机在**两边都确认后**写入 `peers.json`，回 `{"id":4,"ok":true,"grants":["sms","calls","desktop"]}`。任一边取消（手机点“不一致”或超时 120 秒），手机回 `code: rejected` 并关闭。电脑收到成功后保存手机 `id` 与本次地址。

说明：先承诺后揭示的随机数让中间人无法在看到对方随机数后挑选密钥去凑同一串数字，每次尝试猜中的概率为百万分之一（与蓝牙“数字比较”配对同理）。同一个来源 10 分钟内配对失败 3 次后，手机暂停接受配对 10 分钟。

移除：手机端“已连接的电脑”中移除一台，即从 `peers.json` 删去并立刻断开其所有连接；电脑端移除只删本地记录，并发 `{"op":"peer.forget"}`（若在线）。

## 5. 控制连接（`rl-ctl/1`）

**帧**：UTF-8，每行一个 JSON 对象，`\n` 结尾，单行不超过 1 MiB。与 Rungic 现有本地 socket 的 NDJSON 一致。

- 请求：`{"id":<整数>,"op":"<名称>",...参数}`；`id` 由电脑分配，连接内唯一。
- 成功：`{"id":<同上>,"ok":true,...结果}`。
- 失败：`{"id":<同上>,"ok":false,"error":{"code":"<代码>","message":"<给人看的说明>"}}`。
- 推送：`{"event":"<名称>",...}`，没有 `id`。
- 心跳：任一方 30 秒无数据时发 `{"op":"ping"}`，对方回 `{"op":"pong"}`（无 `id`）；90 秒无任何数据视为断开。

**错误代码**：`invalid`（参数错）、`not_paired`、`not_granted`、`unavailable`（底层服务不在，例如平台桥未连接）、`busy`、`failed`（底层执行失败，`message` 带原因）、`not_found`、`emergency`（紧急号码，请用手机拨打）。

连接建立后网关先推一条 `{"event":"hello","v":1,"name":"G100","port":47390,"grants":[...],"device":{...}}`，`device` 同 `device.status` 结果；`port` 是网关当前端口，电脑存入配对记录。端口改了以后，电脑在局域网（NSD）或组网上连通一次即可更新；两条路都没有新记录时退回默认端口。

### 5.1 设备

- `device.status` → `battery`（0–100）、`charging`、`network`（`wifi`/`cellular`/`none`）、`signal`（0–4，可缺）、`sims`（`[{"subscription":1,"label":"中国电信","defaultSms":true,"defaultVoice":true}]`）。
- 推送 `device.status`：上述字段任一变化时，最多每 30 秒一次。

### 5.2 短信（需要 `sms`）

- `sms.threads {limit?=50, before?}` → `threads: [{"address","last":{消息},"count","unread"}]`，按最后一条时间倒序；`before` 为毫秒时间戳，用于翻页。
- `sms.list {address, before?, limit?=50}` → `messages: [消息]`、`truncated`。
- **消息**：`{"id","address","text","date"(毫秒),"box":"inbox"|"sent","read"}`，字段含义同 [107](107-android-sms.md) 的 `list`。
- `sms.send {to, text, subscription?}` → 结果字段同 107 的 `send`（`status`、`parts`、`sentParts`、`subscription`、`submittedAt`、`delivery`）。网关**不重试**；电脑端只在用户点“发送”时调用，不提供批量发送。
- 推送 `sms.received {message}`：新收到的短信。实现在安卓侧监听短信库变化（ContentObserver），不新增 RECEIVE_SMS，不改默认短信应用，不标已读。
- 推送 `sms.sent {message}`：手机上（或任一电脑上）新发出的短信，便于多端同步。

### 5.3 电话（需要 `calls`）

- `call.status` → `calls: [通话]`、`accounts`（语音卡）。
- **通话**：`{"id","number","direction":"in"|"out","state":"ringing"|"dialing"|"active"|"holding"|"ended","since"(毫秒)}`。
- `call.dial {number, account?}` → `{"call":{通话}}`。紧急号码回 `code: emergency`（沿用 `CallDaemon` 的拒绝逻辑）。
- `call.answer {call}`（仅 `ringing`）、`call.hangup {call}`、`call.dtmf {call, digit}`、`call.mute {call, muted}`。
- 推送 `call.state {calls}`：任一通话状态变化时立即推送（来电响铃时电脑弹通知）。实现基于 `InCallBridge` 的通话回调，不靠轮询。
- 电脑要接管通话声音时开一条 `rl-audio/1`（§6）。没有开音频连接时，声音照常在手机上。

### 5.4 远程桌面（需要 `desktop`）

- `desktop.screens` → `screens: [{"id":"desktop","name":"我的桌面"}, ...]`。第一期只有 `desktop`；助理屏 `ws-N` 等 RemoteSurface 的按屏切换协议合并后再加入。
- `desktop.session {screen?="desktop"}` → `{"username","password","certSha256","width","height"}`。网关按需执行 `rungic-remote on`（只绑 `127.0.0.1`），密码只经这条加密连接交给电脑。`certSha256` 是 RDP 服务证书指纹，电脑端交给 RemoteSurfaceKit 固定，不再询问用户。

## 6. 通话音频（`rl-audio/1`）

1. 电脑发一行 `{"call":"<通话 id>","format":"s16le","rate":24000,"channels":1}`。
2. 网关调用 `CallDaemon` 的 `audio`，成功后回一行 `{"ok":true,"format":"s16le","rate":24000,"channels":1}`；失败回 §5 格式的错误并关闭。
3. 之后双向都是原始 PCM 字节流：手机 → 电脑为对方的声音（通话下行），电脑 → 手机为电脑麦克风的声音（送入通话上行）。建议每次写 20 ms（960 字节）。
4. 任一方关闭连接即结束接管，声音回到手机。通话结束时网关关闭连接。

回声消除在电脑端做（macOS 用 AVAudioEngine 的语音处理）。局域网带宽约 48 KB/s 每方向；组网上若出现卡顿，再在本篇增加 Opus（新 ALPN `rl-audio/2`），不改变 v1。

## 7. 远程桌面字节流（`rl-rdp/1`）

1. 电脑发一行 `{"screen":"desktop"}`。
2. 网关连接 `127.0.0.1:3390`，成功回一行 `{"ok":true}`，失败回错误并关闭。
3. 之后双向原样转发字节，直到任一方关闭。RDP 自身的 TLS 与账号密码照常进行（§5.4）。
4. 电脑端在 `127.0.0.1` 上开一个临时端口接这条连接，RemoteSurfaceKit 连接该本地端口。

RemoteSurface 的可选 UDP 视频在这条路上不可用，v1 只走 TCP。

## 8. 安全要求

- 网关拒绝未配对证书访问 `rl-pair/1` 以外的用途；`peers.json` 中能力未允许时拒绝对应请求。
- `sms.send`、`call.dial` 只由电脑端用户的明确操作触发；网关记录每次调用（时间、电脑名称、号码，不记短信正文）到 `~/.local/state/rungic-link/actions.log`，手机“已连接的电脑”页可查看。
- 网关和日志不得记录短信正文、通话音频、RDP 密码。
- 网关端口不在容器外的其他接口直接监听；对外只经两层 pasta 转发（局域网那层、SwiftWire 那层）。

## 9. 未决与待验

- SwiftWire 组网入站：情况 1 的 sw0 入站与回连容器已实测；转发服务本身、情况 3 待实测。G100 组网地址是否固定未核，所以电脑端只存组网名。
- 真实去电、来电接通与通话音频只在 G100 上验证过音频接口本身（[63](63-call-proxy.md)）；`answer` 接通蜂窝来电未验收。
- 手机端“连接电脑”确认界面放在安卓应用还是 Plasma，由实现任务决定；要求手机在两个环境下都能看到并确认。
- 相册（`rl-media/1`）、通话记录、通知镜像在后续版本定义。

## 实现（第一片）

2026-12-21，手机网关 `rungic-link` 第一片：§1–§8 的网关一侧，离线测试通过；**未在手机上运行过**，实机验收见本节末。电脑端应用不在本片。

### 代码位置

- `agent/workspace/rungic_link/`（纯 Python 标准库，手机容器的 Python 没有 `cryptography`）：`protocol.py`（帧、错误码、ALPN 与能力）、`identity.py`（§1 身份与 `peers.json`）、`pairing.py`（§4 配对与 `Confirmer` 接口）、`backends.py`（现有接口）、`events.py`（推送来源）、`gateway.py`（TLS 服务、ALPN 分派、rl-ctl/rl-audio/rl-rdp、本机控制 socket）、`cli.py`（`rungic-link` 命令）、`client.py`（参考客户端 `rungic-link-client`）。
- 启动脚本 `agent/workspace/rungic-link`、`rungic-link-client`，用户服务 `agent/workspace/rungic-link.service`。放在 `rungic-remote` 旁边：网关驱动它，并沿用它的安装方式（`agent/workspace/CMakeLists.txt`，随 rungic-agent-screen 包装到 `/usr/bin`、`/usr/lib/rungic-link`、`/usr/lib/systemd/user`；包依赖加 `openssl`）。
- 复用：设备状态读平台桥 `status`（电量、充电、网络）和设备后台 `telephony state`（信号），短信走 `AndroidSmsBridge`（`op: sms`，与 `rungic-sms` 同一条 `rungic_platform_transport` 路径），通话走语音助理的 `cellular_audio`（`/usr/lib/rungic-voice-agent`，连 CallDaemon 并核对其 uid 0；没装时电话请求回 `unavailable`），远程桌面读 `rungic-remote` 的 `host.json` 与证书。

### 运行

- 服务**默认不启用**（不在包的 `units` 里，也没有进 `desktop/services/policy.json`）：`systemctl --user enable --now rungic-link.service`。设置在 `~/.config/rungic-link/config.json`：`name`（默认主机名）、`listen`、`port`（默认 47390）。
- 监听地址：Linux 用独立网络（`/var/lib/rungic-host/network-mode` 为 `own`，见 116）时监听容器自己的全部地址；共享安卓网络时只听 `127.0.0.1`，免得直接开在手机的网卡上（§8）。不绑定 SwiftWire 等组网地址，组网入站经转发进入容器。
- `rungic-link pair`：经 `$XDG_RUNTIME_DIR/rungic-link.sock`（0600，只接受同一用户）让网关进入配对模式，显示电脑名称、6 位数字和能力，问 y/n；命令结束即退出配对模式。`rungic-link peers` 列出，`rungic-link forget <id 前缀>` 移除并立刻断开，`rungic-link status` 看监听与连接。
- 调试客户端：`rungic-link-client info|pair|call|events|rdp|audio HOST[:PORT]`，身份在 `~/.config/rungic-link-client/`，配对后每条连接核对手机 `id`。

### 临时做法：推送靠轮询

安卓还没有向 Linux 推送短信和通话变化（§5.2 的 ContentObserver、§5.3 的 InCallBridge 回调都没写），第一片的推送由网关轮询现有接口代替，只在有电脑连着时运行：

- `sms.received`/`sms.sent`：每 3 秒按时间水位查一次短信（`since` = 水位 − 120 秒，按 `(id, box)` 去重，这样发件箱在无线电回报后转入已发送也只报一次）；首次查询只定水位，不补报旧消息。
- `call.state`：每 1 秒查 CallDaemon `status`；`call.status` 与轮询共用一个跟踪器，同一变化只推一次。
- `device.status`：每 10 秒查一次，有变化时最多每 30 秒推一次。

它们都实现 `events.EventSource`；推送写好后换掉 `events.py` 里对应的轮询器，协议层不动。

### 与契约有出入或契约未写明的地方

- **hello 带 `port`、端口可配置**：按协调方转来的协议修订（protocol 分支 7f73fe3，本分支尚未包含该提交）实现：`hello` 多一个 `port` 字段，端口取自 `config.json` 的 `port`。
- **`device.status`**：只给拿得到的字段。`sims` 暂缺（Linux 一侧没有带 subscription 和默认短信/语音卡的 SIM 列表）；`charging` 表示接着外电（`plugged != 0`）；网络只区分 `wifi`/`cellular`/`none`，以太网等其他类型不给 `network`。推送格式取 `{"event":"device.status","device":{...}}`，与 hello 一致（§5.1 没写形状）。
- **短信**：平台桥 `list` 每次最多 100 条、没有 `before`，且草稿和发件箱也占名额。`sms.threads` 由最近 100 条分组（号码按 `SmsState.sameNumber` 归并），`count`、`unread` 只在这 100 条内，另给 `truncated`；`sms.list` 的 `before` 翻页也只在该号码最近 100 条内，超出时 `truncated`。草稿、发件箱、失败（`box` 不是 inbox/sent）不列出。翻得更远需要平台桥加 `before`。
- **通话**：InCallBridge 只给 `id`、`state`、`number`。`direction` 由网关第一次看到的状态推断（响铃为 `in`，拨号中或从电脑拨出为 `out`；网关启动时已接通的通话没有 `direction`），`since` 是网关看到该状态的时间；从列表消失的通话在 `call.state` 里报一次 `ended`。CallDaemon 受理拨号时通话还没进列表，`call.dial` 最多等 10 秒找到新通话后回 `{"call":{...}}`，找不到回 `{"call":null}`。`call.mute` 回 `unavailable`（InCallBridge 的 `mute` 只有 root 能调，CallDaemon 不转发）。
- **远程桌面**：`desktop.session` 不给 `width`、`height`（Host 的屏幕列表里没有可靠来源）；`rungic-remote` 未运行时才执行 `rungic-remote on`（运行中的不重启，免得踢掉正在看的人）；它的 `host.json` 若已改成别的地址，rl-rdp 连不上 `127.0.0.1:3390` 会回 `unavailable`。`certSha256` 为小写十六进制。
- **配对**：`pair.reveal` 成功回 `{"id":3,"ok":true}`（§4 未写）。手机先点“不一致”或超时时电脑还没发 `pair.confirm`，网关回 `{"id":null,"ok":false,"error":{"code":"rejected"}}` 后关闭。锁定按来源地址计（3 次失败：`bad_commit`、手机拒绝、超时、显示数字后断开），锁定期间 `pair.begin` 回 `busy`；只有配对模式下才计时 120 秒（从 `pair.begin` 起）。`platform` 取 `macos`/`windows`/`linux`/`android`/`ios`/`other`；电脑证书须能被 OpenSSL 当作信任锚载入，否则 `invalid`。`peers.json` 每项另存证书本身（base64 DER），供重建 TLS 信任锚。
- **控制连接**：网关 30 秒没收到数据就发一次 `ping`，90 秒没收到任何数据断开。没有 `id` 的 `{"op":"peer.forget"}` 直接移除；带 `id` 时先回成功再断开。超过 1 MiB 的行回 `invalid` 后断开，其余坏行回 `invalid`（`id` 为 null）并继续。
- **actions.log**：除 §8 要求的 `sms.send`（号码）和 `call.dial`（号码），还记配对、移除和 `desktop.session`（不含密码）。
- **契约文件**：`quality/contracts/telephony.json` 补上 CallDaemon 的 `dial`、`answer`、`hangup`、`dtmf`、`audio`（不在手机上发送），`platform-bridge.json` 的 `status` 补充电量与网络字段的示例。`sms-list` 的请求示例把 `from` 写成必带，而 `sms.threads` 需要不带 `from` 列出全部；平台桥本身接受不带，契约是否放宽留给契约维护者决定，测试里明确断言了这一处差异。

### 离线测试

`tools/tests/test_rungic_link.py`：配对公式的固定向量（821944 由 printf/xxd/`openssl dgst` 独立算出）、承诺不符、锁定、能力、帧错误、短信分组与翻页、通话状态与操作映射、轮询水位、设备状态；再在 127.0.0.1 上起真实网关（TLS 1.3，openssl 生成一次性身份），用参考客户端走 info → 配对（自动确认）→ 用配对证书连 rl-ctl → device.status/sms.list，平台桥与 CallDaemon 用 `tools/contracts.py` 的契约替身；未配对证书在握手时被拒、无证书得 `not_paired`；rl-rdp 原样转发到本机回显服务，rl-audio 与替身 CallDaemon 双向转接 PCM；`rungic-link pair/peers/forget` 经控制 socket 配对、列出与断开；端口来自配置、hello 带端口。

```sh
.work/venv/bin/python -m pytest -q -p no:cacheprovider tools/tests/test_rungic_link.py
# 22 passed（约 3 秒）
python3 tools/feature_inventory.py check --strict
# 168 features, 0 errors; warnings: 42 device-only, 4 untested（均为既有欠账）
```

### 实机验收（未做）

- 在 G100 上装包、启用服务，`rungic-link status` 看监听地址；确认独立网络模式下容器内 47390 只经 pasta 转发可达（目前只转发 22，需在安卓侧增加），SwiftWire 需 `expose 47390` 与 pasta `-T 47390`（§3、§9）。
- 从电脑用 `rungic-link-client` 配对、`call device.status`、`sms.threads`；收一条真实短信看 `sms.received` 的时延（应在 3 秒左右）。
- 真实来电：`call.state` 响铃、`call.answer` 接通（§9 指出 answer 接通蜂窝来电尚未验收）、rl-audio 接管后双方声音；CallDaemon 读上行时 5 秒超时，电脑端须持续送 PCM（静音也送）。
- `desktop.session` 后用 RDP 客户端经 `rungic-link-client rdp` 连入；核对 `certSha256` 与 RemoteSurface Host 实际证书一致。
