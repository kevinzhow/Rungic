# 124 在电脑上看和操作手机的 Android（Rungic Link）

2026-12-21 · 第 1 阶段（可用版）实现中。方案与取舍的出处：探针 [docs/research/android-screen-share-probe.md](research/android-screen-share-probe.md)
（方法、延迟、CPU 与温度的实测）；Rungic Link 本身见 [rungic-link 的 docs/123](https://github.com/kevinzhow/rungic-link/blob/main/docs/123-rungic-link.md)。

## 1. 是什么

Rungic Link 的远程桌面窗口顶上多一个切换：「Linux 桌面 | Android」。Android 是手机自己的主屏幕（display 0）：
主屏、任意 Android 应用、设置、锁屏，照手机上的样子显示，电脑上的点按、拖动、滚动和按键注入 Android。
Linux 桌面那一边不变（docs/123 §5.4）。

## 2. 组成

```
Mac（Rungic Link，RemoteSurfaceKit）
  │ rl-ctl/1 desktop.session {screen:"android", profile}        rl-rdp/1 {"screen":"android", "profile"}
  ▼
容器 · rungic-link 网关（uid 1000）
  │ ① 设备后端 screen-start {profile}                            ② 转到 127.0.0.1:3391
  ▼                                                               ▼
安卓 · DeviceDaemon（root）                                 rungic-android-host（Android 屏的 Host）
  │ su 2000：CLASSPATH=<APK> app_process / com.genymobile.scrcpy.Server …
  ▼                                                               │ 抽象 socket @scrcpy_72756e67
scrcpy 服务端（Shell 身份，APK 里的另一个 dex）◄──────────────────┘ （独立网络时经 rungic-own-network 转发）
  镜像 display 0 → MediaCodec（c2.qti.avc.encoder）→ H.264；注入触摸、按键、文字
```

- **scrcpy 服务端**（rungic-link 的 `services/scrcpy-server`）：上游 Genymobile/scrcpy v5.1 的 `server/` 子树，固定提交和树哈希，
  补丁队列四条：按 SDK 36 编译；`peer_uids` 选项（只接受这些 uid 的连接，我们给 `0:1000`；没有 root 时另加 Shell，docs/126）；类路径不是 `.jar` 时
  cleanup 不删它（我们从已安装的 APK 运行）；`mirror_refresh_rate` 选项（镜像期间锁定 `peak_refresh_rate` /
  `min_refresh_rate`，由独立的 `CleanUp` 看门狗在正常退出、`SIGTERM` 或 `SIGKILL` 时毫秒级恢复）。
  rungic-link 的 `services/build-apk.sh` 取补丁后的源码，照上游
  `build_without_gradle.sh` 的做法编译；`android/build-apk.sh` 在固定的提交上跑它，把编出的 dex 作为 `classesN.dex` 打进
  Rungic APK，许可证随 APK
  （`scrcpy-server-LICENSE.txt`）。`app_process` 用 APK 作类路径时会加载所有 `classesN.dex`（G100 实测）。
- **设备后端（`AndroidScreen.java`、`MirrorRefreshRestore.java`）**，新操作：
  - `screen-start {profile}`：`lan` = 长边 1920、90 fps、8 Mb/s、锁定 90 Hz 刷新率（`mirror_refresh_rate=90`）；
    `mesh` = 1600、30 fps、4 Mb/s；只收这两档，不收命令行。两档均传
    `video_codec_options=operating-rate:int=240,color-standard:int=4`（让高通编码器脱离 30 fps DVFS 档并输出标准
    BT.601 VUI，使 macOS VideoToolbox 保持原生 NV12 解码）。启动 `lan` 前在设备后端状态目录原子写入
    `mirror-refresh-rate.restore` 保存当前 `peak_refresh_rate` / `min_refresh_rate`（已有标记时不覆盖，避免异常重启后把
    90 Hz 写进基线）；正常退出、`screen-stop` 以及 `DeviceDaemon` 开机启动且无活跃会话时恢复原值（原为 `null` 时删除键）并删除标记，防止断电或重启后手机卡在 90 Hz。
    已有一个在等观看者时直接回它；还在服务上一位观看者的先停掉（一次一位）。以 `su 2000` 启动（与 ClipboardDaemon 同法，
    不在 APK 的 cgroup 里），等 `/proc/net/unix` 里出现监听的 `@scrcpy_72756e67`，5 秒为限。输出写到设备后端状态目录
    的 `screen.log`（每次覆盖；服务端只记设备、编码器和错误，不记画面内容）。
  - `screen-stop`：停掉我们的服务端（Shell 的 `app_process` 跑 `com.genymobile.scrcpy.Server` 且带我们的 scid）。
  - `display-state`：`interactive`、`locked`、`secure`、`serving`、`displayOn`（显示屏 0 自己亮着没有，§9）。
  - `display-wake`：点亮屏幕；不需验证的锁屏收起，有 PIN 的弹出输入界面；前台应用不变，不注入输入。显示屏 0 因距离
    传感器关着而手机醒着时按一次电源键（§9）。
  - `watch` 新主题 `display`：亮屏、灭屏、解锁的广播和 `KeyguardManager` 的锁定回调（Android 13+）。
- **服务端的参数**：`tunnel_forward=true peer_uids=0:1000 audio=false control=true video_codec=h264
  video_codec_options=operating-rate:int=240,color-standard:int=4`（`lan` 另加 `mirror_refresh_rate=90`）、`cleanup=true
  power_on=true stay_awake=false send_dummy_byte=true`。`cleanup` 让它在退出（含被杀）时恢复屏幕电源与刷新率等设置；`power_on` 让观看者连上时点亮屏幕
  （「打开即唤醒」，方案 D6）；不改「充电时保持亮屏」。
- **独立网络**（docs/116）：Linux 与安卓的网络命名空间不同，抽象 socket 不相通；`rungic-own-network` 的 `RELAYED`
  加上 `scrcpy_72756e67`，与设备后端、剪贴板同法。转发表在它启动时固定。这一项是过渡：Rungic 任务 #112 改走
  `/var/lib/rungic-host` 上的 AF_UNIX 通道后去掉。
- **Android 屏的 Host**（过渡，rungic-link 的 `gateway/platform/rungic-android-host` + 本仓库的 `rungic-android-host.service`，用户服务，
  网关在第一次 `desktop.session {screen:"android"}` 时启动）：把已安装的 RemoteSurface Host 1.4.3 可执行文件复制一份、
  去掉 PIE 标志后当库加载，用它的 `rsh_server_*` 在 127.0.0.1:3391 提供 RDP；每位观看者连上时连服务端的 socket
  （5 秒内重试；先连视频 socket、读到服务端接受它时写的那个字节，再连控制 socket：经转发时 connect 在服务端
  accept 之前就成功，两条连接又各自由转发线程接到安卓侧，不等这个字节，控制连接可能先到、被当成视频连接，
  服务端写视频写到没人读的控制连接上，几秒后「Video socket send timeout」退出），H.264 经 SPS VUI 兜底规整后交给 `rsh_server_submit`（关键帧前补 SPS/PPS；队列达到 `MAX_QUEUED_FRAMES=4` 时丢弃积压帧并按 1 秒冷却请求新关键帧，避免链路拥塞时形成关键帧风暴），RDP 输入翻成 scrcpy 控制消息：
  左键 = 手指，右键 = 返回，中键 = 主屏幕，滚轮 = 滚动，扫描码 → KeyEvent，Unicode → 文字注入；F1 主屏幕、F2 返回、
  F3 最近任务、Esc 返回。账号、密码和证书与 rungic-remote 的 Host 相同。RemoteSurface 的「scrcpy 屏」后端发布后换掉它。
  网关模式下（网关在另一台主机上）是同一个 rungic-android-host，另有自己的 Host、登录和端口，经数据线连手机的屏幕
  端口：docs/129 §6。

## 3. 协议（docs/123 的增量，v1 内向后兼容）

- **能力 `android`**：配对时默认勾选，不要的取消（2026-12-29 起；之前不默认勾选，`rungic-link pair` 单独问）；之后 `rungic-link allow <电脑> android` /
  `rungic-link deny <电脑> android`。停掉一项能力时这台电脑的所有连接断开，重连后就没有它。
- 每个屏幕只要它自己那一项（2026-12-23 起）：Linux 桌面要 `desktop`，Android 要 `android`；`desktop.*` 和 rl-rdp/1 有其中
  一项就能用，请求的是哪个屏幕再按那一项查。只有 `android` 的电脑（网关模式只给这一项，docs/129 §6）也能打开远程桌面里的
  Android。之前 Android 要两项都有；G100 配对时默认勾了 `desktop`，实际变化小。
- `desktop.screens` → `[{"id":"desktop","name":"我的桌面","kind":"linux"}, {"id":"android","name":"Android",
  "kind":"android","state":…}]`；Linux 桌面只列给有 `desktop`、而且网关有它（装了 rungic-remote）的电脑，Android 只列给有
  `android` 的电脑。`state`：`awake`、`asleep`（灭屏）、
  `locked`（要 PIN、图案或密码的锁屏；滑动解锁算 awake）、`unavailable`（设备后端不答或没有这些操作：旧 APK）。
- 推送 `{"event":"screens.state","screens":[{"id":"android","state":…}]}`：状态变了才推，只推给有 `android` 的电脑。
- `desktop.session {screen:"android", profile:"lan"|"mesh"}` → 与 Linux 相同的 `username`、`password`、`certSha256`，
  该档的 `width`/`height`（G100 864×1920 / 720×1600；网关模式按插着的手机的显示屏算，X70 872×1920 / 728×1600，
  docs/129 §6），`scalePercent` 100，另给 `state`。服务端不在这里启动。没有 `android` 回 `not_granted`；`desktop` 的会话
  在没有 rungic-remote 的网关上回 `not_found`。
- `rl-rdp/1 {"screen":"android","profile":…}`：没有 `android` 回 `not_granted`（不要 `desktop`）；网关先 `screen-start`，失败回
  `unavailable`「Android 画面服务没有启动」；然后转到 3391（网关模式：实例端口 + 1）。Android 屏不加 Linux 那边的亮屏租约（注入的输入就是
  Android 自己的用户活动）。`actions.log` 记 `android.view`。
- `android.wake` → `{"state"}`：不开画面也能点亮（设备后端 `display-wake`）。
- Mac 按当前连接的路径选 profile：组网（SwiftWire）用 `mesh`，其余 `lan`。

## 4. 电脑上

- 切换器只在 `desktop.screens` 列出两块屏时出现。
- Android 在看时灭了屏：断开，显示「Android 已休眠」和「唤醒并查看」（重新打开即唤醒），不显示旧画面。
- 锁屏有 PIN：照实显示锁屏，顶上一条「Android 已锁定」，「输入密码」沿用 Linux 桌面的逐键输入（`desktop.unlock` →
  设备后端 `keyguard-key`，不存、不记日志），解开后重新打开 Android。直接在画面上用键盘输数字也能解（scrcpy 注入）。

## 5. 安全

- 服务端的抽象 socket 对同一网络命名空间的所有进程可见（包括每个 Android 应用）：`peer_uids` 只放 root（独立网络时的
  转发进程、设备后端）和 uid 1000（共享网络时 Linux 的 tester），别的连接关掉、记一条警告，不算作观看者。
- 服务端只在网关为一条已允许 `android` 的 rl-rdp 流请它时才启动，服务一位观看者后退出。网关模式下网关的主机经
  `adb forward` 连手机屏幕端口（本机服务的 24863，要令牌握手），不 forward 抽象 socket（docs/129 §6）。
- `screen-start` 只收固定的两档 profile；设备后端只接受 root、uid 1000 和 Rungic 应用的连接（不变；没有 root 时的
  连接方式见 docs/126）。
- 安全窗口（FLAG_SECURE）保持黑色，不绕过（Shell 身份本来也建不了安全显示）。

## 6. 还没做（第 1 阶段之内）

- RemoteSurface 的 scrcpy 屏后端（替换 `rungic-android-host` 的 dlopen/PIE 做法），给 RemoteSurface 维护者评审。
- 手机屏幕默认熄灭（方案 D6、问题 4）：现在打开 Android 时手机屏幕跟着亮。
- 设备后端新操作的契约（`quality/contracts/`）。
- 安全窗口提示。（工具栏、快捷键、⌘V 粘贴、中文输入、旋转、剪贴板和文件见 §7。）

## 7. 输入、剪贴板与文件（第 2 轮，2026-12-22）

Kevin 的要求：远程桌面的 Android 要做到在电脑上跑 Android 模拟器的水平：虚拟的返回、主屏幕、菜单键，键盘映射，
剪贴板同步，拖文件进去，取文件出来。本节是设计，实现见 §7.7。

参照的现成做法：Android 模拟器的工具栏和快捷键（下表），scrcpy 桌面端（剪贴板消息、`adb install`/`push` 式的文件放入），
两者都是“电脑键盘的键 → Android KeyEvent，非 ASCII 字符另走一条路”。

### 7.1 工具栏与快捷键

画面右侧一列按钮，从上到下：电源、音量 +、音量 −、旋转、返回、主屏幕、最近任务、菜单，另有“文件”。按下与松开分开发
（按住电源 = 长按电源出关机菜单，按住音量连续调）。按钮的名字（有快捷键时带上）是提示，按输入方式而不按平台：鼠标悬停时出现，
移开才消失；手指点按或长按时出现，抬起 1.5 秒后自己消失。提示不挡下一次点按（2026-12-24 起；原先要点一下别处才消失，
那一下被提示吃掉，X70 上标签的 × 第一下没关上）。
“键盘”和“收起键盘”互换时换一个新提示：CharcoalTooltip 在显示中改字时会在 build 当中重建自己的浮层，debug 包因此红屏。

快捷键照 Android 模拟器在 macOS 上的默认键位。模拟器的帮助页（F1，macOS 为 ⌘/）列全表，官方网页只写了菜单键
（developer.android.com/studio/run/emulator 表 2：“Press Control+M (Command+M on macOS) to simulate the Menu button”）；
全表取自模拟器源码 `external/qemu`（`emu-master-dev`）`android/android-ui/modules/aemu-ui-qt/src/android/skin/qt/tool-window.cpp`
的 `default_shortcuts`（Qt 在 macOS 上把 `Ctrl` 当作 ⌘）：

| 模拟器动作 | 模拟器 macOS 键 | Rungic Link | Android 键 |
| --- | --- | --- | --- |
| BACK | ⌘⌫ | ⌘⌫ | `KEYCODE_BACK` 4 |
| HOME | ⌘⇧H | ⌘⇧H | `KEYCODE_HOME` 3 |
| OVERVIEW | ⌘O | ⌘O | `KEYCODE_APP_SWITCH` 187 |
| MENU | ⌘M | ⌘M | `KEYCODE_MENU` 82 |
| POWER | ⌘P | ⌘P | `KEYCODE_POWER` 26 |
| VOLUME_UP / DOWN | ⌘= / ⌘- | ⌘= / ⌘-（⌘+ 同 ⌘=） | 24 / 25 |
| ROTATE_LEFT / RIGHT | ⌘← / ⌘→ | ⌘← / ⌘→ | scrcpy `ROTATE_DEVICE` |
| ZOOM_IN / OUT、ENTER_ZOOM | ⌘↑ / ⌘↓、⌘Z | 不占：⌘Z 留给撤销，⌘↑/↓ 交给 Android | — |
| TAKE_SCREENSHOT、SHOW_PANE_* | ⌘S、⌘⇧… | 不占（交给 Android） | — |

原有的 F1 主屏幕、F2/Esc 返回、F3 最近任务、右键返回、中键主屏幕保留。模拟器的“旋转”是左右各转 90°；scrcpy 的
`ROTATE_DEVICE` 只在竖屏和横屏之间切换（开着自动旋转时冻结到另一方向，冻结着时恢复自动旋转），⌘← 和 ⌘→ 都是这一下。

**按键走哪条路：RDP 自己的按键**（扫描码），不走 rl-ctl。选它的理由：和打字在同一条有序的输入流里（⌘⌫ 与前后的字不会
乱序），按下、松开、按住天然成立（长按电源、按住音量、按住返回），不多一跳，Linux 桌面那边不受影响。代价是每个键要一个
扫描码；用 PC 键盘上**本来就是这个意思**的多媒体键（Set 1 扩展码），不另造：

| 键 | 扫描码 | Android |
| --- | --- | --- |
| 浏览器后退 | E0 6A | BACK 4 |
| 浏览器主页 | E0 32 | HOME 3 |
| 应用（菜单）键 | E0 5D | MENU 82 |
| 音量 + / − / 静音 | E0 30 / E0 2E / E0 20 | 24 / 25 / 164 |
| 电源 | E0 5E | POWER 26 |
| F3（最近任务，原有） | 3D | APP_SWITCH 187 |

旋转不是键，走 rl-ctl `android.rotate`（下节的本机控制口）。

### 7.2 键盘映射（Mac 键盘逐项核对）

现状（`rungic-android-host` 的 `KEYS`）：字母、数字、标点（`- = [ ] \ ; ' \` , . /`）、回车、退格、Tab、空格、方向、
Home/End/PgUp/PgDn、向前删除（Fn+Delete = Forward Delete 112）、Shift/Ctrl/Alt/Meta 都有。缺的与要改的：

- **Caps Lock、Insert、F4–F12、小键盘**（数字、运算符、小数点、Num Lock、Enter）、打印屏幕（SYSRQ 120）、Scroll Lock：补上。
- **⌘ 当 Ctrl**：Android 文本框认 Ctrl+C/X/V/A/Z，不认 Meta。电脑端把 ⌘ 换成 Ctrl 发，并且是“用到时才按下”：只按
  ⌘ 不发任何键，⌘ 加别的键时先发 Ctrl 按下；⌘ 加上表里的快捷键时不发 Ctrl（⌘⌫ 是返回，不是 Ctrl+退格删一个词）。
- **⌘V**：先把 Mac 剪贴板经 `android.clipboard.set {paste:true}` 放进手机再由 scrcpy 按 `KEYCODE_PASTE`（scrcpy 桌面端
  的做法），保证粘贴的是 Mac 上此刻的内容；⌘C/⌘X 照常发 Ctrl+C/X，手机剪贴板一变就经 §7.3 回到 Mac。
- **输入法与非 ASCII**：现在 Mac 的输入法根本用不上（画面拿走了所有按键，按键直接成了扫描码，拼音字母进了手机）。
  改为：画面持有键盘焦点时电脑端开一个文本输入连接，**产生字符的键**（字母、数字、标点、空格，不带 ⌘/Ctrl）交给
  Mac 输入法，输入法提交的文字以 RDP Unicode 事件发出；正在组字时所有键都交给输入法；其余键（方向、回车、退格、Tab、
  Esc、F 键、带 ⌘/Ctrl 的组合）照旧发扫描码。这样中文、日文、⌥ 组合出的重音字母、非美式布局（AZERTY 等）都按 Mac
  上看到的字符进手机。手机一侧：scrcpy 的 `INJECT_TEXT` 只能注入键盘字符表里有的字符（ASCII），所以 Host 把连续到达的
  Unicode 事件攒成一段（30 ms 内），全是 ASCII 走 `INJECT_TEXT`，否则走 `SET_CLIPBOARD` 带 `paste`（换掉手机剪贴板，见 §7.6）。
  RDP 的 Unicode 事件是 UTF-16 码元，代理对（表情）拼好再发；现在拆开发会在 Host 里编码失败。
- **按住重复**：Mac 的按键重复到达时是连续的按下；Host 给同一个键的连续按下递增 `repeat`（scrcpy 的 key 消息有这一项），
  Android 据此识别长按。
- 菜单栏的 ⌘ 键位（⌘M 最小化、⌘C/⌘V/⌘A/⌘Z 编辑菜单）会先被 Mac 菜单吃掉：画面持有键盘焦点时，窗口把带 ⌘ 的键直接交给
  Flutter，只留 ⌘Q、⌘H、⌘⌥H、⌘,、⌘` 和 ⌃⌘F 给系统。

### 7.3 剪贴板双向同步

用 scrcpy 自己的消息，不轮询手机：控制 socket 上 `SET_CLIPBOARD`（电脑 → 手机）与 `CLIPBOARD` 设备消息（手机剪贴板一变
scrcpy 就发，`clipboard_autosync` 默认开；它自己设的那次不回发）。现在 `rungic-android-host` 从不读控制 socket，这些消息
没人收。

```
Mac 剪贴板 ─(变化)→ rl-ctl android.clipboard.set ─→ 网关 ─→ $XDG_RUNTIME_DIR/rungic-android-host.sock ─→ Host ─→ scrcpy SET_CLIPBOARD
手机剪贴板 ─(scrcpy CLIPBOARD)→ Host ─→ 本机控制口 watch ─→ 网关 ─→ rl-ctl 推送 android.clipboard ─→ Mac 剪贴板
```

- **Host 的本机控制口**（新）：`$XDG_RUNTIME_DIR/rungic-android-host.sock`，0600，只收同一 uid（SO_PEERCRED），每行一个
  JSON：`clipboard-set {text, paste}`、`rotate`、`watch`（之后推 `{"event":"clipboard","text"}`）。没有观看者时回错误。
  RDP 本身的剪贴板通道（cliprdr）用不上：过渡期的 Host 只经 `rsh_server_*` 用 RemoteSurface 的 RDP 服务，这组 C 接口没有剪贴板。
- **隐私**：只在远程桌面的 Android 开着时同步。scrcpy 服务端只在有观看者时存在，Host 只在那时有控制 socket；网关只把
  `android.clipboard` 推给**正在看的那台电脑**，`android.clipboard.set` 也只收那台电脑的；画面一关，网关断开 watch。电脑端
  只在 Android 画面处于“在看”时把 Mac 剪贴板的变化发过去（读 `NSPasteboard.changeCount`，不读内容，变了才读一次文字），
  关了就停。日志不记剪贴板内容。RDP 剪贴板镜像对 Android 关掉（它会每 250 ms 读一次 Mac 剪贴板，发给一个收不到的地方）。
- 只同步纯文本；scrcpy 的上限 256 KiB（UTF-8），电脑端超出不发。打开 Android 时不主动对齐两边（不清掉手机上已有的内容），
  之后哪边变了就同步哪边。

### 7.4 文件：拖进去、取出来

**放进手机**：把文件拖到远程桌面窗口的 Android 画面上。`.apk` 安装（`pm install -r`），其他文件存进
`/sdcard/Download`（重名不覆盖，加 ` (1)`）。窗口底部一条进度：文件名、已传/总量；结束显示结果（“已存到 Download/…”
“已安装”或失败原因）。多个文件依次传。

**取出来**：工具栏“文件”打开一个面板，从共享存储根目录（`/sdcard`）一层层浏览，选中文件“存到 Mac”，存进 Mac 的
“下载”文件夹并可在 Finder 中显示；拖到 Finder 留到以后（需要原生的 file promise，本轮不做）。

**传输：新 ALPN `rl-file/1`**（docs/123 §7a），网关经设备后端（root）完成，每条连接一次传输。不放进 rl-ctl：文件可能有
几个 GB，单行 1 MiB 的控制连接会被它堵住（RDP 也是这样分开的）。

- 写入用 **Android Shell 的身份**（`su 2000`，和 scrcpy 服务端同法）：root 直接写 `/data/media/0` 会留下属主和 SELinux
  标签不对、媒体库不认的文件。存文件是 `cat > /sdcard/Download/<名>`，装 APK 是 `pm install -r -t -S <字节数>`（从标准输入读，
  不落临时文件），字节由设备后端从 socket 直接接给这个进程。这正是 `adb push`/`adb install` 的做法，也就是 §8 直接用 adb 时
  的同一组动作。AGENTS.md 记过 Magisk root 上下文的 `pm install` 有 Binder 失败，Shell 上下文没有。
- 读取（列目录、取文件）由设备后端以 root 读 `/data/media/0` 下的同一路径：只读，不涉及属主和标签。
- 设备后端的新操作：`files-list {path}`、`files-read {path}`（回一行头 `{"ok","name","size"}` 后接原始字节）、
  `files-write {name,size,target}`（请求行之后跟 `size` 个原始字节，处理完回一行结果）。路径限制同 docs/123 §7a；
  文件名只取最后一段，去掉控制字符和 `/`，不以点开头，最长 200 字节。
- 网关只是转发：TLS 上的字节原样接到设备后端的 socket（独立网络时经 rungic-own-network 的转发，和其他设备后端请求同路）。
- 能力：用 `android`，不另加。能看和操作 Android 画面的电脑本来就能打开“文件”应用、看到这些文件；另设一项能力在配对时
  多问一次，却挡不住什么。不要求画面开着（面板可以单独用），但界面只放在远程桌面的 Android 那边。

### 7.5 电脑端的接缝：经 Rungic Link 还是直接 adb

电脑端把“操作一台 Android”收成一个接口 `AndroidDevice`（`lib/src/app/android_device.dart`）：按键（`AndroidKey` 按下/松开）、
旋转、剪贴板（设、收）、文件（列、取、放）。本轮只有 `LinkAndroidDevice`：按键交给 RDP 画面（§7.1 的扫描码），其余走
rl-ctl 与 `rl-file/1`。界面（工具栏、快捷键、拖放、文件面板）只认这个接口；§8 的直接 adb 是同一接口的另一个实现。

### 7.6 已知限制

- 非 ASCII 文字经手机剪贴板粘贴进去，会换掉手机剪贴板里原来的内容（scrcpy 桌面端遇到这类字符直接放弃注入）。
- 安全窗口（FLAG_SECURE）照旧是黑的；拖进 APK 时 Android 可能弹“允许安装未知来源”，在画面上点允许即可（Shell 安装一般不弹）。
- 拖文件到 Finder、取整个文件夹、在手机上新建/删除/改名不做。
- 旋转只在竖屏、横屏之间切换（scrcpy 的语义）；画面尺寸随之变化，RDP 一侧是否跟上尺寸变化要实机核对。

### 7.7 实现（第 2 轮）

| 部分 | 文件 |
| --- | --- |
| Host：扫描码表、打字攒段、按住重复、scrcpy 剪贴板/旋转消息、本机控制口 | rungic-link 仓库：`gateway/platform/rungic-android-host` |
| 网关：`android.rotate`、`android.clipboard.set`、推送 `android.clipboard`、`android.files.list`、`rl-file/1` | rungic-link 仓库：`gateway/rungic_link/gateway.py`、`backends.py`（`AndroidBackend`）、`protocol.py` |
| 设备后端：`files-list/read/write` | rungic-link 仓库 `services/`：`SharedFiles.java`、`SharedPaths.java`（路径限制，纯 Java，`SharedPathsTest`），`DeviceDaemon.java` |
| 平台传输：流式请求 `open_device` | rungic-link 仓库：`gateway/platform/rungic_platform_transport.py` |
| 电脑端：`AndroidDevice`、`ClipboardSync`、`Transfers` | rungic-link 仓库：`app/lib/src/app/android_device.dart` |
| 电脑端：按键翻译（快捷键、⌘ 当 Ctrl、交给输入法的键） | `lib/src/app/android_keyboard.dart` |
| 电脑端：输入法连接、工具栏、文件面板、传输条、拖放提示 | `lib/src/ui/android_screen.dart`，接进 `desktop_page.dart` |
| Mac 原生：⌘ 键截获、拖放、剪贴板 changeCount、在 Finder 中显示（通道 `rungic_link/android`） | `macos/Runner/AndroidScreenNative.swift`、`MainFlutterWindow.swift`；两份 entitlements 加 `files.downloads.read-write` |

补充的细节：

- 画面本身（SessionView）不拿焦点（`canRequestFocus: false`），外面一层 `AndroidInput` 拿：它开 Flutter 的文本输入
  连接给 Mac 输入法，点画面就把焦点拿回来。
- macOS 对和 ⌘ 同按的键可能不发抬起，所以 ⌘ 抬起时，和它同按的键（快捷键与 Ctrl 组合）一并在手机上松开。
- 拖放：窗口内容是“桌面容器 → `FileDropView` → Flutter”，视频层仍插在容器里、`FileDropView` 之下；`FileDropView`
  自己不接鼠标（hitTest 跳过自己），只在 Android 画面“在看”时接收文件。
- 测试都在 rungic-link 仓库：`gateway/tests/test_rungic_android_host.py`（Host）、`services/tests/SharedPathsTest.java`（这两个本仓库
  在固定的提交上也跑，`tools/tests/test_rungic_link_pin.py`）、`gateway/tests/test_rungic_link_android.py`（网关、传输）与 `app/test/android_screen_test.dart`（快捷键、⌘ 当 Ctrl、输入法提交、工具栏按住、剪贴板同步、
  拖放分类、`rl-file/1` 推拉）。

## 8. 非 root 手机：电脑直接经 adb（设计，不实现）

目标：没有 root（也就没有 Rungic 的设备后端和 Linux 容器）的 Android 手机，在 Mac 上得到同样的画面、按键、剪贴板和文件，
做法与桌面版 scrcpy 一样：电脑是 adb 主机，scrcpy 的服务端由电脑推上去以 Shell 身份运行。

- **连接**：USB（开发者选项里的 USB 调试，首次在手机上确认电脑的 RSA 指纹），或 Android 11+ 的无线调试：手机“无线调试 →
  使用配对码配对”给出 `IP:配对端口` 和 6 位码，电脑 `adb pair`，之后 `adb connect IP:端口`（mDNS `_adb-tls-connect._tcp`
  可以自动找到）。Mac 端带一份 adb（platform-tools，Apache-2.0）或用用户已装的；只用默认 server 端口。
- **画面与输入**：电脑 `adb push scrcpy-server` 到 `/data/local/tmp`，`adb shell CLASSPATH=… app_process / com.genymobile.scrcpy.Server
  <版本> tunnel_forward=true control=true …`，`adb forward tcp:… localabstract:scrcpy_<scid>`，按 §2 的顺序连视频和控制 socket。
  H.264 在 Mac 上直接解码（VideoToolbox），不经 RDP：电脑端要一个读 scrcpy 视频流的 `SessionSurface` 实现（RemoteSurfaceKit 的
  画面接口），触摸、滚动、按键直接写 scrcpy 控制消息——`rungic-android-host` 现在做的翻译挪到电脑上。§7.1 的键直接是
  `INJECT_KEYCODE`，旋转是 `ROTATE_DEVICE`。
- **剪贴板**：同一条控制 socket 上的 `SET_CLIPBOARD`/`CLIPBOARD`，与 §7.3 相同，只是少了网关一跳。
- **文件**：`adb shell ls`/`stat`（或 sync 协议的 `LIST`）列目录，`adb pull`/`adb push` 取放，`adb install -r`（`pm install -S`
  流式）装 APK，都是 Shell 身份，与 §7.4 设备后端做的事一一对应。
- **差异**：没有 Linux 桌面和 Rungic Link 的其他功能（短信、电话）；手机锁屏 PIN 走 scrcpy 注入；USB 调试授权是用户在手机上的
  一次确认，不是 Rungic 的配对；adb 的连接本身就有 Shell 权限，要在界面上说明。G100 等有 root 的 Rungic 手机继续走 Rungic Link。
- **接缝**：`AndroidDevice` 的 `AdbAndroidDevice` 实现 + scrcpy 画面的 `SessionSurface`；工具栏、快捷键、拖放和文件面板不改。

## 9. 画面停在一帧、点了没反应：显示屏被关着（2026-12-22）

**现象**（G100，Kevin，07:26Z 与 07:40Z 两次）：打开 Android 画面，开头几秒有画面、按键（音量、主屏幕）也有效，之后画面停在
最后一帧（时钟停在 15:40），点按不再有反应，工具栏的键仍在注入。

**查到的**（手机 logcat 与 dumpsys，08:00–08:10Z 只读查看；Mac 的统一日志与 netstat）：

- 显示屏 0 一直是关的，手机却是醒着的：`dumpsys power` 是 `mWakefulness=Awake`、`mStayOn=true`（充电且
  `stay_on_while_plugged_in=2`），而 `DisplayPowerController[0]` 自 system 日志开头（15:25:42）起一直是
  `state=OFF`，`reason=screen_off`。日志里 15:26:38、15:40:45、15:47:44 等多次出现的那一行不是“又关了一次”，而是
  策略在 BRIGHT 与 DIM 之间变（有输入就 BRIGHT，60 秒没输入就 DIM），每次带出同一个 `state=OFF`；`stateReason=KEY`
  只是上一次亮屏的原因。应用在这期间写着 `Not drawing due to screen off`，所以没有新帧；镜像（虚拟显示屏 8/9）只在
  scrcpy 建虚拟显示屏、重置视频时短暂重绘几帧，这就是开头那几秒的画面。
- 关着它的是距离传感器：15:56:49 按下电源键时，`DisplayPowerProximityStateController[0]: Ignoring proximity`（只在传感器
  报“近”时才写这一行），随后 `onSensorChanged positive=true`、`setDisplayPowerMode mode=2`，显示屏亮了，手机没有睡；
  同时 Motorola 发出 `com.motorola.user_trigger_prox_recal` 重新校准。传感器（STK3A5X）校准前读数约 1700、报“近”
  （15:56:40 `last_ps:1[1701]`），校准后读数约 1660、报“远”（`last_ps:0[1660]`，校准行 `PRXCAL … PLT 1791 PHT 2004`）：
  读数几乎没变，结论却反了，推断“近”来自校准门限，不是手机上真盖着东西（没在手机旁核对）。
- `KEYCODE_WAKEUP`（224）和 `cmd power wakeup` 不起作用：手机本来就醒着。电源键起作用：显示屏因距离关着时，Android
  忽略传感器直到它变化，并点亮显示屏，不会让手机睡下。
- scrcpy 的 `power_on` 没有按过电源键：events 日志从 11:09 起只有 15:56:49 那一次 `intercept_power`（注入的电源键也会记）。
  它判断“屏亮着”用的是 `isDisplayInteractive(0)`，在这种状态下是 true，所以不按。`desktop.screens` 也报 `awake`，因为
  `display-state` 只看 `PowerManager.isInteractive()`。
- 链路本身没断：Mac 上 rl-rdp 连接 ESTABLISHED、收发队列为 0，07:50Z 前后两个方向仍有字节（约 870 B/s 下行、120 B/s 上行）；
  Mac 收到的最后一帧在 07:40:56Z（FigVideoQueue 统计），之后每 6 秒 0 帧。Alice 在 07:50–07:59Z 给 Host 临时加计数，
  确认 Host 收到了点按（kind 3、5，代数一致，会话在）；输入停在 Android：显示屏关着时连 `adb shell input -d 0 tap` 都不分发。

**没有核实的**：显示屏是什么时候、因为什么关上的（system 日志只从 15:25:42 开始）。最可能的是一通电话结束时，拨号界面放开
距离唤醒锁并要求“等到不近了再亮”（`RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY`），而传感器一直报“近”；这天 10:12–12:55 有几通
电话（`dumpsys telecom`），但没有那时的显示日志可以对上。

**改动**：

- 设备后端（`AndroidScreen.java`，判断在纯 Java 的 `DisplayPower.java`，`DisplayPowerTest`）：
  - `display-state` 加 `displayOn`：显示屏 0 自己的状态（`Display.getState()`），读不到时不给。
  - 显示屏 0 关着而手机醒着、且 `dumpsys display` 里显示屏 0 的 `mScreenOffBecauseOfProximity=true`：按一次电源键
    （`input keyevent 26`），10 秒内最多一次；通话中（音频模式为通话）不按，那时手机可能贴在耳边。手机睡着时照旧
    `cmd power wakeup`。别的原因关着的显示屏不按（电源键会让醒着的手机睡下），只记一行。
  - 时机：`screen-start` 起服务端之前（观看者到之前屏已亮，scrcpy 的 `power_on` 不再有机会和它抢）、`display-wake`、以及
    服务端在跑时每秒查一次。服务端在跑时另外持有一个暗屏唤醒锁（`SCREEN_DIM_WAKE_LOCK`，随进程释放），不充电时也不会
    因 60 秒没输入而灭屏；手机被人按电源键睡下时不去叫醒它（网关推 `asleep`，电脑结束观看）。
  - 每次动作在设备后端的 `lifecycle.log` 记一行：`display0 <start|wake|viewing> interactive=… state=… proximity=…
    action=… after=…`，同样的情况不重复记。
- 网关：`screen_state` 把 `displayOn=false` 当作 `asleep`（旧 APK 没有这个字段，照旧只看 `interactive`），电脑上显示
  “已休眠”和“唤醒并查看”，不再留着一张不会动的画面。
- Host：scrcpy 的控制连接写失败（scrcpy 退出，或 15 秒写不出去、可能写了半条消息）时断开这位观看者，不再每个事件记一行
  警告却保持连接；scrcpy 的画面在观看者还在时结束，也断开。事件循环不会因为其他异常停下。
- 每一跳的计数（只有数字，不记内容）：Host 每 10 秒一行（有观看者时即使全是 0 也记）
  `stats: N frames … queued Q unacked U; input rdp R, host key/pointer/text/xpointer/dropped …, scrcpy sent S failed F`
  ——rdp 是 RDP 服务收到的输入事件数，host 是交到这里的按类型计数，scrcpy 是写给 scrcpy 的控制消息累计；网关每条
  rl-rdp 每 10 秒一行 `rl-rdp android: up X B, down Y B in 10 s`，结束时一行总数。下次再停住，看哪一跳先变成 0。
