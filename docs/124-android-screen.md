# 124 在电脑上看和操作手机的 Android（Rungic Link）

2026-12-21 · 第 1 阶段（可用版）实现中。方案与取舍的出处：探针 [docs/research/android-screen-share-probe.md](research/android-screen-share-probe.md)
（方法、延迟、CPU 与温度的实测）；Rungic Link 本身见 [docs/123](123-rungic-link.md)。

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

- **scrcpy 服务端**（`packages/scrcpy-server`）：上游 Genymobile/scrcpy v5.1 的 `server/` 子树，固定提交和树哈希，
  补丁队列四条：按 SDK 36 编译；`peer_uids` 选项（只接受这些 uid 的连接，我们给 `0:1000`）；类路径不是 `.jar` 时
  cleanup 不删它（我们从已安装的 APK 运行）；`mirror_refresh_rate` 选项（镜像期间锁定 `peak_refresh_rate` /
  `min_refresh_rate`，由独立的 `CleanUp` 看门狗在正常退出、`SIGTERM` 或 `SIGKILL` 时毫秒级恢复）。
  `android/build-apk.sh` 用 `pq.py source` 取补丁后的源码，照上游
  `build_without_gradle.sh` 的做法编译，作为 `classesN.dex` 打进 Rungic APK，许可证随 APK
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
  - `display-state`：`interactive`、`locked`、`secure`、`serving`。
  - `display-wake`：点亮屏幕；不需验证的锁屏收起，有 PIN 的弹出输入界面；前台应用不变，不注入输入。
  - `watch` 新主题 `display`：亮屏、灭屏、解锁的广播和 `KeyguardManager` 的锁定回调（Android 13+）。
- **服务端的参数**：`tunnel_forward=true peer_uids=0:1000 audio=false control=true video_codec=h264
  video_codec_options=operating-rate:int=240,color-standard:int=4`（`lan` 另加 `mirror_refresh_rate=90`）、`cleanup=true
  power_on=true stay_awake=false send_dummy_byte=true`。`cleanup` 让它在退出（含被杀）时恢复屏幕电源与刷新率等设置；`power_on` 让观看者连上时点亮屏幕
  （「打开即唤醒」，方案 D6）；不改「充电时保持亮屏」。
- **独立网络**（docs/116）：Linux 与安卓的网络命名空间不同，抽象 socket 不相通；`rungic-own-network` 的 `RELAYED`
  加上 `scrcpy_72756e67`，与设备后端、剪贴板同法。转发表在它启动时固定。这一项是过渡：Rungic 任务 #112 改走
  `/var/lib/rungic-host` 上的 AF_UNIX 通道后去掉。
- **Android 屏的 Host**（过渡，`agent/workspace/rungic-android-host` + `rungic-android-host.service`，用户服务，
  网关在第一次 `desktop.session {screen:"android"}` 时启动）：把已安装的 RemoteSurface Host 1.4.3 可执行文件复制一份、
  去掉 PIE 标志后当库加载，用它的 `rsh_server_*` 在 127.0.0.1:3391 提供 RDP；每位观看者连上时连服务端的 socket
  （5 秒内重试；先连视频 socket、读到服务端接受它时写的那个字节，再连控制 socket：经转发时 connect 在服务端
  accept 之前就成功，两条连接又各自由转发线程接到安卓侧，不等这个字节，控制连接可能先到、被当成视频连接，
  服务端写视频写到没人读的控制连接上，几秒后「Video socket send timeout」退出），H.264 经 SPS VUI 兜底规整后交给 `rsh_server_submit`（关键帧前补 SPS/PPS；队列达到 `MAX_QUEUED_FRAMES=4` 时丢弃积压帧并按 1 秒冷却请求新关键帧，避免链路拥塞时形成关键帧风暴），RDP 输入翻成 scrcpy 控制消息：
  左键 = 手指，右键 = 返回，中键 = 主屏幕，滚轮 = 滚动，扫描码 → KeyEvent，Unicode → 文字注入；F1 主屏幕、F2 返回、
  F3 最近任务、Esc 返回。账号、密码和证书与 rungic-remote 的 Host 相同。RemoteSurface 的「scrcpy 屏」后端发布后换掉它。

## 3. 协议（docs/123 的增量，v1 内向后兼容）

- **能力 `android`**：配对时列出但不默认勾选（`rungic-link pair` 单独问）；之后 `rungic-link allow <电脑> android` /
  `rungic-link deny <电脑> android`。停掉一项能力时这台电脑的所有连接断开，重连后就没有它。
- `desktop.screens` → `[{"id":"desktop","name":"我的桌面","kind":"linux"}, {"id":"android","name":"Android",
  "kind":"android","state":…}]`；Android 只列给有 `android` 的电脑。`state`：`awake`、`asleep`（灭屏）、
  `locked`（要 PIN、图案或密码的锁屏；滑动解锁算 awake）、`unavailable`（设备后端不答或没有这些操作：旧 APK）。
- 推送 `{"event":"screens.state","screens":[{"id":"android","state":…}]}`：状态变了才推，只推给有 `android` 的电脑。
- `desktop.session {screen:"android", profile:"lan"|"mesh"}` → 与 Linux 相同的 `username`、`password`、`certSha256`，
  该档的 `width`/`height`（864×1920 / 720×1600），`scalePercent` 100，另给 `state`。服务端不在这里启动。
- `rl-rdp/1 {"screen":"android","profile":…}`：没有 `android` 回 `not_granted`；网关先 `screen-start`，失败回
  `unavailable`「Android 画面服务没有启动」；然后转到 3391。Android 屏不加 Linux 那边的亮屏租约（注入的输入就是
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
- 服务端只在网关为一条已允许 `android` 的 rl-rdp 流请它时才启动，服务一位观看者后退出。
- `screen-start` 只收固定的两档 profile；设备后端只接受 root、uid 1000 和 Rungic 应用的连接（不变）。
- 安全窗口（FLAG_SECURE）保持黑色，不绕过（Shell 身份本来也建不了安全显示）。

## 6. 还没做（第 1 阶段之内）

- RemoteSurface 的 scrcpy 屏后端（替换 `rungic-android-host` 的 dlopen/PIE 做法），给 RemoteSurface 维护者评审。
- 手机屏幕默认熄灭（方案 D6、问题 4）：现在打开 Android 时手机屏幕跟着亮。
- 设备后端新操作的契约（`quality/contracts/`）。
- 工具栏（返回、主屏幕、最近任务、音量、电源）、⌘V 粘贴、中文输入（经剪贴板）、旋转、安全窗口提示。
