# 129 网关模式：网关在另一台 Linux 主机上，手机往外拨

2026-12-23。

- 依据：网关模式设计稿 §2–§10。
- Kevin 2026-12-23 08:36Z 答了设计稿 §13：插在网关的主机上时自动走数据线可以；网关模式、网关连接、
  登记三个词和设计稿 §11 第 1–5 条差别同意。
- Kevin 2026-12-23 11:08Z 定：网关始终跑着，配对始终打开，有设备请求就显示配对码（§3.4、§5）；自动切到数据线
  不用命令（§5）。
- 第 0 步（只经数据线、adb forward）见 [126](126-nonroot-services.md) §11。

用词照设计稿：

- **网关模式**：助手里的设置，本机服务交给另一台主机上的网关用。
- **网关连接**：助手往网关拨出去的连接。
- **登记**：手机和网关第一次互认，核对 6 位数字。不叫配对：配对指 Link 和网关。
- 配对连接、授权方式、本机服务照旧。

网关和它的协议是 [kevinzhow/rungic-link](https://github.com/kevinzhow/rungic-link) 的（`gateway/`，协议见那边的
docs/123）。本篇记网关模式的设计、两边的线上格式和 Rungic 这边的部分：`rungic-gateway` 命令、本机服务的客户端、
Android 画面的 Host（§8）。

## 1. 谁在哪

- 网关：另一台 Linux 主机（下文「网关的主机」，比如家里的一台）上的 rungic-link，原样；`RUNGIC_PHONE_LINK` 设了
  才多三个 ALPN（§3）。一个实例只接一台手机。
- 手机：本机服务（docs/126）和 Rungic 助手。助手往网关拨出去，只连本机 127.0.0.1 上四个固定端口
  （24860 电话、24861 设备、24862 剪贴板、24863 屏幕），别的一律拒绝。
- 令牌握手（docs/126 §3）在网关和本机服务之间端到端做，助手只转字节。

## 2. 身份

- 网关：现有的 identity（key.pem/cert.pem），id = SHA-256(证书 DER)。Link 认的就是它。
- 助手：自己生成的 P-256 密钥和自签名证书，放在 `Context.getNoBackupFilesDir()` 下（0600，allowBackup 仍关），
  装进普通 KeyStore 给 TLS 的 KeyManager 用；id = SHA-256(证书 DER)，小写十六进制，和 Link 的算法一样。
- **和设计稿 §3 不同**：设计稿写的是 Android Keystore 里的密钥；Kevin 2026-12-23 09:27Z 定为放在应用私有目录的
  文件，不用 Android Keystore（设计稿 v2 已改）。
- 助手证书要能被 OpenSSL 当信任锚：自签名、SHA256withECDSA、basicConstraints CA:TRUE、keyUsage
  digitalSignature+keyCertSign、notBefore 早一天、有效 100 年，CN=rungic-helper。
- 网关把手机记在实例目录的 `phone/phone.json`（0600），不进 peers.json。手机证书只在 rl-phone 的两个 ALPN 上被认，
  Link 的电脑只在 Link 的 ALPN 上被认。
- 网关的 TLS 请求客户端证书但不带 CA 列表：助手的 KeyManager 不看 issuers，总是给自己的证书。
- 网关不认这张证书（没登记，或者在网关的主机上 forget-phone 过）时 TLS 握手失败；TLS 1.3 下助手可能要到第一次读才
  看到 alert。助手在 rl-phone/1 上「握手后立刻收到 TLS alert 或连接被关」时显示「host-a 不认这台手机了」（host-a 是
  网关报的 `host`，§3.1）。

## 3. 线上格式

和 rungic-link 的 docs/123 §3、§5 一样：

- TLS 1.3，一行一个 JSON（UTF-8，`\n` 结尾，一行最多 1 MiB）。
- 请求带整数 `id` 和 `op`，回答 `{"id":n,"ok":true,…}` 或 `{"id":n,"ok":false,"error":{"code":…,"message":…}}`。
- 事件带 `event` 不带 `id`；ping/pong 是 `{"op":"ping"}`、`{"op":"pong"}`，不带 id。

三个新 ALPN，只在网关的环境里有 `RUNGIC_PHONE_LINK` 时才提供：

| ALPN | 用途 | 客户端证书 |
|---|---|---|
| `rl-phone-pair/1` | 登记 | 不带 |
| `rl-phone/1` | 控制连接，一条 | 登记过的手机 |
| `rl-phone-data/1` | 一条流，一条连接 | 登记过的手机 |

- 助手每次连接都核对网关证书：登记时记下 SHA-256(网关证书 DER)，以后只认它；对不上就停，不重试，显示「身份对不上」。
- 协商出来的 ALPN 不是自己要的那个（比如连到 G100 的网关、或没开 `RUNGIC_PHONE_LINK` 的网关），就是「不是能收手机的
  Rungic 网关」。

### 3.1 登记（rl-phone-pair/1）

照 rungic-link 的 docs/123 §4 的 commit-reveal，助手相当于电脑（先承诺），网关相当于手机：

1. `{"id":1,"op":"info"}` → `{"id":1,"ok":true,"v":1,"product":"rungic-gateway","name":"X70","host":"host-a",
   "gatewayId":"<hex>","registering":true,"phone":null}`。
   - `phone` 是已登记手机的名字或 null。
   - `name` 是 Link 看到的名字（登记后就是手机的名字）。
   - `host` 是网关的主机的名字：助手说「网关在哪台主机」时只用 `host`，不用 `name`。
2. `{"id":2,"op":"register.begin","name":"X70","model":"motorola …","cert":"<base64 DER>","commit":"<SHA-256(nH) hex>"}`
   → `{"id":2,"ok":true,"nonce":"<nG，64 位十六进制>"}`。错误码：
   - `not_pairing`：网关的主机上没在等登记（没运行 `rungic-gateway pair-phone`/`install`）；
   - `has_phone`：已经登记了别的手机，`error.phone` 是它的名字；同一张证书重新登记不算；
   - `busy`：另一台正在登记，或失败太多次（同一来源 10 分钟里 3 次，停 10 分钟）；
   - `invalid`：字段不对。
3. `{"id":3,"op":"register.reveal","nonce":"<nH hex>"}` → `{"id":3,"ok":true}`；承诺对不上回 `bad_commit` 并断开。
   两边都显示
   `code = uint32_be(SHA-256("rungic-link-phone-v1" ‖ gatewayId ‖ phoneId ‖ nG ‖ nH)[0..4]) mod 1000000`，六位，
   前面补 0。gatewayId、phoneId 是 32 字节摘要本身，nG、nH 是 32 字节原始随机数。标签和 Link 的
   `rungic-link-pair-v1` 不同，所以登记的数字和配对的数字不会一样。
4. 人在手机上点「一致」后，助手发 `{"id":4,"op":"register.confirm"}`；网关等主机上的 y/N（从 begin 起最多 120 秒）：
   - 同意：网关写 phone.json，回 `{"id":4,"ok":true,"name":"<网关名>"}`；
   - 主机上答 N 或超时：回 `declined` 并断开。
   - 手机上点「不一致」：助手直接断开，主机上的提问随之取消。
5. 助手只在第 4 步 ok 之后才存地址和网关指纹。

### 3.2 控制连接（rl-phone/1）

1. 助手先发 `{"id":1,"op":"hello","name":"X70","model":"…","via":"wifi"|"usb","tokenHash":"<SHA-256(令牌) hex>"|null,
   "helper":"<versionName>"}`。
2. 网关回 `{"id":1,"ok":true,"name":"<网关名>","host":"host-a","sendToken":true|false,"pairing":{"state":"open"}}`
   （暂停时 `{"state":"paused","until":<毫秒>}`，§3.4）。网关的令牌文件没有、或者内容的 SHA-256 和 `tokenHash`
   不同时，`sendToken` 为 true。
3. `sendToken` 为 true 时助手发 `{"id":2,"op":"token","token":"…"}` → `{"id":2,"ok":true}`。网关把它写进
   `RUNGIC_SERVICES_TOKEN_FILE`（0600，先写临时文件再改名），不写日志。
4. 之后：
   - 两边都在闲了 15 秒时发 ping；45 秒什么都没收到就断开。助手按 1、2、4、8、15、30、60 秒（封顶）加随机抖动重连，
     连续正常 60 秒后清零；换网络、插拔线时立刻重连。
   - 同一台手机的新控制连接顶掉旧的：网关关掉旧的控制连接和所有**空闲**的数据连接；已经在用的流不动。
   - 网关要数据连接时发事件 `{"event":"streams","want":n}`，助手再拨 n 条。
   - `{"event":"forgotten"}`：网关的主机上运行了 forget-phone，网关随后断开；助手停止重连，显示「host-a 不认这台
     手机了」。
5. 助手在控制连接上可以发的请求（首页「配对连接」一组和 §3.4 的确认页用；对应 `rungic-link` 控制 socket 已有的命令）：
   - `link.status` → `{"name","host","gatewayId","port","pairing":bool,"pairingState":{…},"connected":n}`；
   - `link.peers` → `{"peers":[{"id","name","platform","grants","pairedAt","lastSeen","lastPath","online"}]}`；
   - `link.confirm {"request":n,"accept":bool,"grants":[…]}` → ok；这个请求已经结束（超时、电脑走了）时回 `invalid`；
   - `link.pair.resume` → 取消暂停（§3.4），回 `{"pairing":{"state":"open"}}`；
   - `link.pair`、`link.pair.stop`：旧版助手的「配对新设备」页还会发，回 ok 和 `pairing`，别的什么都不做；
   - `link.forget {"peer":"<id>"}`、`link.grant {"peer":"<id>","grant":"sms|calls|android","allow":bool}`；
   - `phone.leave` → 网关删掉令牌文件和 phone.json，回 ok 后断开（助手的「停用网关模式」在连得到网关时用）。
6. 默认勾选照 Link：短信、电话默认开，`android` 默认关（protocol.OPT_IN）。网关没有 rungic-remote 时不提供 `desktop`。

### 3.3 数据连接（rl-phone-data/1）

1. 助手拨好就等着，不先发东西。网关把它放进这台手机的空闲池。助手总是保持两条空闲的；空闲 5 分钟的自己关掉重拨。
2. 网关要开流时在一条空闲连接上发 `{"open":"com.rungic.calls.v1"}`。
3. 助手：
   - 名字不是四个之一 → `{"ok":false,"error":"unknown_service"}` 并断开；
   - 连 127.0.0.1 上对应端口（3 秒）失败 → `{"ok":false,"error":"not_running"}` 并断开；
   - 连上 → `{"ok":true}`，之后两边只转原始字节，任一边关另一边也关。用掉一条就补拨一条。
4. 网关等 `{"ok":true}` 最多 3 秒，失败就换下一条；空闲池空了就在控制连接上发 `streams`，总共最多等 5 秒，超时这个
   请求失败（网关的各后端按 `unavailable` 报）。
5. 顺序：网关在收到 ok 之后才把这条流交给调用方，调用方是一条一条开的，所以同一服务的流按开的顺序到达服务。

### 3.4 电脑来配对：一直开着（Kevin 2026-12-23 11:08Z）

网关模式下不用先在手机上打开哪一页：助手连着网关时，Link 随时可以来配对（rl-pair/1，rungic-link 的 docs/123 §4，
数字照旧），网关把请求推给助手：

- `{"event":"confirm","request":n,"name":"<电脑名>","platform":"linux|macos|…","computerId":"<hex>","code":"123456",
  "grants":[…],"expires":<毫秒>}`。助手马上显示 6 位数字和「一致」「不一致」：
  - 弹一条横幅通知，点开是全屏的确认页；应用开着时直接出确认页。
  - 手机锁着时可以看数字，点「一致」要先解锁；通知上没有「一致」按钮。
- 人点「一致」/「不一致」后助手发 `link.confirm`。结束时网关推 `{"event":"paired"|"failed","name","computerId"}`
  （`failed` 包括不一致、超时、电脑那边放弃）。请求号在同一个网关上一直往上数，换了控制连接也不重复。
- 同一时间只有一个：另一台电脑这时来配对，回 `busy`（“another computer is pairing”）。
- 从 `pair.begin` 起 60 秒没点，算不一致（Link 显示「手机上选了“不一致”或超时」）。电脑那边放弃（断开，
  `pair.confirm` 之前或之后都算）时马上推 `failed`，确认页关掉，下一台电脑不用等这 60 秒。
- 连着 3 次不一致或超时（中间没有成功的）：暂停 10 分钟，推 `{"event":"pairing","state":"paused","until":<毫秒>}`。
  - 这期间 Link 来配对回 `busy`（“too many failed pairings; try again in N min”，Link 显示「手机暂停了配对（失败
    次数太多），10 分钟后再试」），请求不到手机上。
  - 时间到了、或者助手发 `link.pair.resume`，推 `{"event":"pairing","state":"open"}`，各来源的失败计数（docs/123 §4
    的 lockout）也清零。
- 助手没连着网关时 Link 来配对回 `unavailable`（“the phone is not connected to its gateway”），`info` 的 `pairing`
  为 false。
- 网关的主机上的 `rungic-gateway pair`（就是 `rungic-link pair`）开着时由它回答，不问手机：手机不在手边时用。
- 没有 `RUNGIC_PHONE_LINK` 的网关（G100 的 LXC）不变：只在手机上开着「连接电脑」时收配对，否则 `not_pairing`，
  超时 120 秒。

## 4. 网关进程里

- `rungic_services.connect`（本仓库 `shared/platform`）：环境里有 `RUNGIC_SERVICES_LINK`（一个 Unix socket 的路径）时，
  连它，发 `{"service":"<名字>"}\n`，读一行：`{"ok":true}` 之后照常做令牌握手；否则按回来的错误报连接失败。没有这个
  变量时一行不变（root 授权的抽象 socket、有线/无线授权的 TCP）。
- kevinzhow/rungic-link 的 `gateway/rungic_link/phone_link.py`：在网关进程里听这个 Unix socket（0600，目录 0700），
  对每个请求从空闲池取一条数据连接、开流、转字节。只在 `RUNGIC_PHONE_LINK` 设了时载入。
- 日志（journal，不写号码）：
  - 每次拨号的结果（列出了哪通、几秒，或者 10 秒内没列出来、中间状态请求失败的原因）；
  - 通话列表每次变化（每通的 id 前 8 位、方向、状态）；
  - Android 有通话（phoneState 不是 0）而通话后端一通都没列出时警告一次，好了再说一次；
  - 电话的请求被拒时的代码和原因；每条 rl-audio 的开、开成、被拒、结束（哪边先断、字节数）；
  - 轮询失败时说一次、好了再说一次。2026-12-23 12:02Z 的那通电话在 journal 里什么都没留下，所以加了这些。
- hello 和 `device.status` 多一个可选字段 `phoneLink {state: up|down, via: wifi|usb, since, host}`，状态变化时推事件
  `phone.link`（rungic-link 的 docs/123 §5）。网关连接断开时电话、短信、设备的请求回 `unavailable`。

## 5. 网关的主机上

`tools/rungic_gateway.py`（装好后是 `rungic-gateway`）。下面不以 `/` 开头的路径都在用户的主目录下。

- `install [--port N]`：
  - 把用到的代码复制到 `.local/lib/rungic-gateway/`（整个替换）：Rungic 的部分按本仓库的目录结构，网关在
    `rungic-link/` 下（`bin/rungic-link` 和 `rungic_link/`，按 rungic-link 自己的结构）。
  - 网关就是 `packages/rungic-link` 固定的那个提交，和 rungic-agent-screen 装进镜像的是同一份：`tools/pq.py source
    rungic-link` 取出来，按提交放在本检出的 `.work/build/rungic-gateway/` 下，只取一次。开发时
    `RUNGIC_LINK_SRC=<rungic-link 检出>` 用那个检出的 `gateway/`。
  - 写 `$XDG_CONFIG_HOME/systemd/user/rungic-gateway@.service`（默认 `.config`），`systemctl --user enable` 并
    `restart rungic-gateway@N`。
  - 这个用户的 linger 没开就 `loginctl enable-linger $USER`（开成了就在实例目录记一个 `linger-by-install`），这样不用
    登录、开机就跑；linger 要管理员才能开时照实说，并给出 `sudo loginctl enable-linger` 那一句。
  - 找这台主机的 adb，记在实例的 `adb.json`（单元的环境里没有 RUNGIC_ADB，主目录的 `bin` 也不在 PATH 上）。
  - 打印手机里填的地址（默认路由的源地址）和电脑里填的地址（主机在组网接口 `sw0` 上的地址，没有就是前一个），
    然后等手机来登记 5 分钟。
- `serve [--port N]`：单元的 ExecStart；也可以直接在前台跑。环境变量都在这里设（设计稿 §4 的那几行，§8）。
- `pair-phone`、`forget-phone`、`status`（多三行：数据线、Android 画面、一直运行）、`pair`（配对电脑，就是
  `rungic-link pair`，§3.4 的后备）、`uninstall [--purge]`（`disable --now` 各实例；linger 是 install 开的才关）。
  Android 画面的 `install-host`、`screen-host` 见 §6。
- `install` 发现 ufw 开着（`/etc/ufw/ufw.conf` 的 ENABLED=yes）且默认不让连进来时，打印一句放开这个端口的命令；
  规则本身只有 root 能读，所以只是提示。

数据线不用命令（Kevin 2026-12-23 同意「自动切到数据线」），网关只对它认得的 adb 序列号发命令（协调人同一天定）：

- 认得的有两种：
  - 登记时记下的：`pair-phone` 或 `install` 等登记时，手机登记成功后，对这台主机上每台 adb 设备问一次
    `adb -s <serial> shell content call --uri content://com.rungic.helper.grant --method gateway_id`（助手的
    GrantProvider，要 DUMP 权限，adb shell 有）；回答的 `id=` 等于 phone.json 的手机 id 的那台，记进
    `phone/serial.json`。只有用户在跑登记时才会问不认得的设备。
  - 手写在实例目录 `cable-serials.json`（`{"serials": ["…"]}`）里的。
- `forget-phone` 删掉记下的那个；换了登记的手机，记下的那个也不算了。
- `serve` 带一个子进程（随网关一起结束），用 `adb.json` 里的 adb，每 3 秒看一次 `adb devices`（只问 adb 服务器，
  不碰设备）。认得的设备插着时，每次插上问一次它的助手 id（不对时 10 分钟后再问），对上了就做
  `adb reverse --no-rebind tcp:47398 tcp:<端口>`，拔了再插 reverse 没了就补上。
- 别的设备（G100、测试机）一条命令都不收。`uninstall` 也只在认得的设备上撤掉指向这个实例的 reverse。
- 一台都不认得时 `status` 说为什么不走数据线、怎么办。
- 先比 adb 服务器的版本，服务器没起来就不看（从不起停 adb 服务器）；没有 `adb.json`（没 install 过，比如在 scope 里
  直接 serve）就不看数据线。
- 助手插着线、走着 Wi-Fi 时每 10 秒试一次 127.0.0.1:47398，通了就换过去。
- 设计稿写的是由 rungic_wired 按 wired.json 的 `gateway_port` 做；网关的主机上不一定跑 rungic_wired（X70 用的是无线
  授权），所以放在网关这边。

## 6. Android 画面：只走数据线（2026-12-23）

- Kevin 2026-12-23 15:56–16:19Z 定：只做另一台主机上的网关（不做手机里的网关）；看画面时手机上不加提示；只走
  数据线，v1 没有拔线、Wi-Fi 的路（设计稿里经助手转画面的那条不做）。
- 协调人定：网关模式下只有 `android` 也能看 Android 画面（不要 `desktop`）；网关的主机上的 RemoteSurface Host 用和
  G100 一样的 1.4.3（amd64）；`lan` 档照旧把手机锁在 90 Hz。

链路就是 docs/124 的，只把中间转 RDP 的那段放在网关的主机上：

```
Link ──配对连接 rl-rdp/1 {"screen":"android"}──► 主机上的网关 ──► 127.0.0.1:N+1 rungic-android-host（rungic-gateway-screen@N）
  │ desktop.session：登录、证书指纹、尺寸                         │ 加载 RemoteSurface Host（install-host 装的）做 RDP 服务
  ▼                                                               ▼ cable.json 的端口：adb forward tcp:<空闲> tcp:24863，令牌握手
网关 ──网关连接 screen-start──► 本机服务 ──► scrcpy 服务端（Shell）◄── 手机 127.0.0.1:24863 屏幕端口（本机服务，要令牌）
```

- **只走数据线**：画面不经网关连接。
  - 数据线子进程（§5）在登记的手机插着时另外维持一条 `adb -s <serial> forward tcp:0 tcp:24863`（已有的同一台手机
    到 24863 的 forward 直接用），把端口写进 cable.json 的 `screen {port, width, height}`。
  - 拔了、换了登记的手机，`screen` 是 `null`，换手机时撤掉旧的那条。
  - 从不 `forward localabstract:scrcpy_…`：那样不要令牌，主机上任何进程都能拿到画面。
  - 手机没插在这台主机上时，`desktop.session {screen:"android"}` 和 rl-rdp 的 Android 都回 `unavailable`「网关模式下
    看 Android 画面要插着数据线：把手机用数据线插到 <主机名> 上再试」，scrcpy 服务端也不起。
- **授权**：每个屏幕只要它自己那一项。
  - `android` 一项就能 `desktop.screens`、`desktop.session`、`desktop.unlock` 和 rl-rdp 的 Android。
  - Linux 桌面要 `desktop`，而且网关有它（装了 rungic-remote：网关的主机上一般没有，所以不列、会话和 rl-rdp 回
    `not_found`）。这一条在共享的网关代码里，G100 也一样（docs/124 §3）。
  - 助手确认配对时「允许它用」里的「Android 画面」默认关；配对以后助手里没有按电脑的开关（「配对连接」的每一行
    只有「移除」）。所以 Link 对没有 `android` 的网关模式手机提示：在助手的「配对连接」里移除这台电脑，再配对一次，
    配对时打开「Android 画面」。
- **尺寸**：每次插上用 `adb -s <serial> shell wm size` 读一次显示屏（有 Override 用 Override）。
  - 网关照 scrcpy 服务端的算法（Size.limit 把长边限到 lan 1920 / mesh 1600、短边按比例取整，再 round8）算
    `desktop.session` 的 `width`/`height`：X70 的 1264×2780 是 lan 872×1920（2026-12-23 03:51Z 实际收到的会话）、
    mesh 728×1600（推测，没在手机上看过）。
  - 没读到尺寸时用 G100 的 864×1920 / 720×1600，记一条警告。只按竖屏算，和 G100 的表一样。
- **Host**：`rungic-gateway install-host 包.tar.gz`（RemoteSurface 的 `host/dist` 打成的包）。
  - 装进 `$XDG_DATA_HOME/rungic-gateway/remote-surface-host/releases/<id>`，`current` 指过去；id 照 RemoteSurface 的
    `install-user.sh`：SHA256SUMS 的 SHA-256 前 16 位。
  - 先按 SHA256SUMS 逐个文件核对，再在这台主机上跑一次 `--help`（架构不对、缺库就不换 `current`）；已有的 release
    只核对，不覆盖。
  - 主机上已有的 Host（RemoteSurface 自己装在 `.local/share/remote-surface-host` 的那个）和系统的 RemoteSurface 包
    都不碰：系统的 `system-serve` 可能占着 0.0.0.0:3391、`apps-preview` 3392（2026-12-23 在实测的主机上看到），所以
    这里的 Host 在实例端口 + 1（47391），只听 127.0.0.1。
- **登录**：`install` 在实例的 `screen/` 里生成这个 Host 自己的证书、私钥和 `host.json`（用户 rungic、随机密码；
  目录 0700、文件 0600；从不打印；已有的保留），`desktop.session` 把它们给允许了 `android` 的电脑。
- **单元**：`install` 写 `rungic-gateway-screen@.service`（`PartOf=rungic-gateway@%i.service`，不随开机起）。
  - 电脑第一次打开 Android 画面时网关 `systemctl --user start rungic-gateway-screen@N`。
  - 网关自己的 `XDG_RUNTIME_DIR` 是实例的，而 systemd 259 的 `systemctl --user` 只经真正的 `/run/user/<uid>` 找用户的
    systemd（不退回 `DBUS_SESSION_BUS_ADDRESS`；在一台 Linux 主机上试过：「Failed to connect to user scope bus via
    local transport」），所以 `serve` 把它放在 `RUNGIC_USER_RUNTIME_DIR` 里交给网关。
  - `screen-host` 是这个单元的命令：`rungic-android-host --port N+1`，环境是实例的（令牌；`XDG_RUNTIME_DIR` 和网关
    同一个，控制 socket 在网关找的地方），加 `RUNGIC_ANDROID_HOST_CONFIG`、`RUNGIC_REMOTE_HOST`、
    `RUNGIC_SCREEN_CABLE`，不带 `RUNGIC_SERVICES_LINK`。没装 Host 或没有 `host.json` 时它说缺什么并退出。
- **网关的环境**（`serve` 设，§8）：`RUNGIC_ANDROID_HOST_CONFIG`、`RUNGIC_ANDROID_HOST_PORT`、
  `RUNGIC_ANDROID_HOST_UNIT`、`RUNGIC_SCREEN_CABLE`、`RUNGIC_USER_RUNTIME_DIR`。都不设时（G100）照旧：3391、
  `rungic-android-host.service`、rungic-remote 的 `host.json`、864×1920 / 720×1600。
- `status` 的「Android 画面」一行：没装 Host；只走数据线，手机插着时才能看；或经数据线（127.0.0.1 的端口、屏幕
  尺寸），Host 在 127.0.0.1:N+1。
- `uninstall` 先停 screen 单元、删它的单元文件、在认得的设备上撤掉画面的 forward；`--purge` 连 Host 一起删。
- **离线验收**（2026-12-23 16:58Z，一台 Linux 主机，没有手机）：
  - 用的是真的 `install-host`（amd64 1.4.3 的包）和 `screen-host`、进程里的网关（只允许 `android` 的电脑、网关不给
    `desktop`）、RemoteSurface 自己的客户端库（钉证书指纹、解 H.264）。
  - 本机服务换成一个做令牌握手、按原速放 X70 那段录像（2026-12-23 03:51Z，872×1920）的替身。
  - 结果：`desktop.session` 给 872×1920，客户端解出 228 帧 872×1920、15.6 帧/秒，Esc 到 scrcpy 是 KEYCODE 4，点一下
    是 872×1920 上的 (436, 960)。客户端要 864×1920 时收到的仍是 872×1920（Host 按画面定桌面大小）。

## 7. 和 LXC（G100）并存

见设计稿 §9。不设 §8 的变量时 ALPN 列表、`rungic_services.connect` 的路径、`endpoint` 的分路、配对的 6 位数字都和
现在一样：Rungic 这边的由 `tools/tests/test_rungic_gateway.py` 钉住，网关那边的由 rungic-link 的 `gateway/tests`。

## 8. 代码在哪、两边怎么接

Rungic（本仓库）：

- `tools/rungic_gateway.py`：`rungic-gateway` 命令（§5、§6，第 0 步见 docs/126 §11）。
- `shared/platform/rungic_services.py`：`RUNGIC_SERVICES_LINK`（§4），`connect(..., port=N)`（§6 的数据线）。
- `shared/platform/rungic_platform_transport.py`：`RUNGIC_PLATFORM_SOCKET=device-backend`（docs/126 §11）。
- `agent/workspace/rungic-android-host`：`RUNGIC_ANDROID_HOST_CONFIG`、`RUNGIC_REMOTE_HOST`、`RUNGIC_SCREEN_CABLE`（§6）。
- 测试：`tools/tests/test_rungic_gateway.py`、`tools/tests/test_rungic_services.py`。要网关的那些在
  `RUNGIC_LINK_SRC=<rungic-link 检出>` 时才跑，没设时跳过。

kevinzhow/rungic-link（`gateway/`）：

- `rungic_link/phone_link.py`（登记、网关连接、数据连接，§3、§4），`gateway.py`、`pairing.py`、`backends.py`
  （配对一直开着，§3.4；Android 画面的尺寸和 Host，§6）。
- `bin/rungic-link`：`rungic-gateway` 起网关用的就是它（`run`），它在 `bin/` 旁边找 `rungic_link/`。
- 测试在 `gateway/tests`。

`rungic-gateway` 交给网关的环境（`serve`；第 0 步的 `run` 只有前三组）：

- `XDG_CONFIG_HOME`、`XDG_STATE_HOME`、`XDG_RUNTIME_DIR`：实例的目录（`identity.Paths.from_env`）；
- `RUNGIC_SERVICES_TOKEN_FILE`、`RUNGIC_PLATFORM_SOCKET=device-backend`；
- `PYTHONPATH`：网关自己的目录在前，再是 Rungic 的 `shared/platform`、`agent/assistant`（`rungic_platform_transport`、
  `rungic_services`、`cellular_audio`）；
- `RUNGIC_PHONE_LINK`、`RUNGIC_SERVICES_LINK`（§4）；
- `RUNGIC_ANDROID_HOST_CONFIG`、`RUNGIC_ANDROID_HOST_PORT`、`RUNGIC_ANDROID_HOST_UNIT`、`RUNGIC_SCREEN_CABLE`、
  `RUNGIC_USER_RUNTIME_DIR`（§6）。

`packages/rungic-link` 固定的 rungic-link 提交（21edac2，kevinzhow/rungic-link#1）已经有网关模式。以后升级照
docs/123「网关的安装」：把 recipe 的 `commit` 和 `tree` 换成新的。`RUNGIC_LINK_SRC` 只在要用别的检出时设。
