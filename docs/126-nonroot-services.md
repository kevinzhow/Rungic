# 126 不需要 root 的本机服务（有线授权、无线授权）

2026-12-23 · 第 1 片（本机服务以 Shell 身份运行、一条启动命令）。目标（Kevin 2026-12-23）：Rungic 的手机
功能在没有 root 的普通 Android 手机上可用，电话只管普通 SIM 通话。

用词（Kevin 2026-12-23）：**本机服务**是手机上干活的服务（电话、通话音频、短信、设备状态、剪贴板、屏幕），不管谁起的
都是同一套。**授权方式**是本机服务从哪里得到 Shell（或 root）权限、由谁来起，只有三种：**有线授权**（手机用 USB 接在
一台 Linux 电脑上，电脑的 adb 起服务）、**无线授权**（Rungic 助手连上自己手机的无线调试，自己起服务）、**root 授权**
（已经 root 的手机，比如 G100）。**网关**是手机上和 Rungic Link 配对、通信的一端，在不 root 的方案里跑在 Appine 里。
**配对连接**是 Rungic Link 和网关之间的连接，和授权方式无关。

本文是有线授权和无线授权下的本机服务：以 Shell（uid 2000）经 app_process 运行（§2），网关怎样连到它们收在一处
（§3），有线授权和无线授权用同一条启动命令（§4）。Rungic 助手、电脑一侧的有线授权是另外两片。

root 授权（G100）照旧：Magisk 的监督脚本（`system/android-calls`、`android-device`、`android-clipboard`）起本机服务，
代码按身份分路（§2），root 才有的功能照旧，连接方式照旧（§3）。

依据：能力摸底 `docs/research` 之外的实测（X70 Air Pro，Android 17，user 版，SELinux Enforcing，未 root）和本片的
实机记录不在仓库里；下文按记录的文件名（带 UTC 时间）引用。

## 1. 服务清单

行号是 origin/main 6ba428b0 上的。「Shell 下」一栏是本片在有线、无线授权下的做法。

| 服务（入口，socket） | 用 root 做什么 | Shell 下 | 依据 |
|---|---|---|---|
| CallDaemon（`com.rungic.telephony.CallDaemon`，`@com.rungic.calls.v1`，docs/63） | 只许 uid 0 运行（CallDaemon.java:299）；系统 Context（:307）；给 App 开 `manage_ongoing_calls`（:309），通话列表、接听、挂断、静音、DTMF 经 App 里的 InCallBridge（`@com.rungic.incall.v1`，对端须是 root，InCallBridge.java:109） | 同一进程里的 ShellCalls 代替 InCallBridge（§5）；通话音频照旧 | Shell 有 CALL_PHONE、ANSWER_PHONE_CALLS、CALL_AUDIO_INTERCEPTION、MODIFY_AUDIO_SETTINGS、READ_PRECISE_PHONE_STATE、READ_CALL_LOG（`20261223T012235Z-shell-permissions.txt`）；接听、挂断 `20261223T021701Z-incoming-answer-watch6.txt` |
| DeviceDaemon（`com.rungic.plasma.DeviceDaemon`，`@com.rungic.device.v1`） | 只许 uid 0（DeviceDaemon.java:183）；命令会话 `su --mount-master`（AndroidNetworkBridge.java:134），短信、电话状态的 `pm grant`（AndroidSmsBridge.java:36，AndroidTelephonyBridge.java:81），`svc data`（:76）；Linux 桌面的 desktop-boost / desktop-show / container-memory、键盘回车拉起 MainActivity（:98、:128） | 命令会话是 Shell 自己的 `sh`；Shell 已有这些权限，`pm grant` 不跑；Linux 桌面的三项回 `Needs root: <op>`；回车不拉 App；新增 `status`（§6） | 同上；`svc data`、`cmd wifi`、蓝牙在 Shell 下未测 |
| ├ 短信（sms list/read/send） | 外部 provider 只给 uid 0（SystemProvider.java:26） | Shell 也走外部 provider（ACCESS_CONTENT_PROVIDERS_EXTERNALLY）；发送仍是 SmsManager | Shell 有 READ_SMS、SEND_SMS 和这项权限（同上）；`20261223T013705Z-sms-calllog-write.txt` |
| ├ 屏幕（screen-start，scrcpy 服务端，docs/124） | `su 2000` 起服务端（AndroidScreen.java:97），`peer_uids=0:1000`（:75） | 自己就是 Shell，`sh -c` 起；`peer_uids=0:1000:2000`（两种身份都加了 Shell：有线、无线授权下连它的是设备后端的转发，uid 2000，§3） | `20261223T012953Z-scrcpy-mirror-input.txt` |
| ├ 文件（files-*） | 读 /data/media/0（SharedFiles.java:31、53、89），写 `su 2000`（:142） | 读写都经 /storage/emulated/0，`sh -c` | Shell 有 sdcard_rw 组（`20261223T012152Z-device-identity.txt`） |
| ClipboardDaemon（`com.rungic.clipboard.ClipboardDaemon`，`@com.rungic.clipboard.v1`） | 不用：监督脚本 `su 2000` 起（system/android-clipboard:37），本就是 Shell | 同一个类，启动器起；Android 17 上多一步（§2） | `20261223T012738Z-clipboard-shell.txt` |
| MediaDaemon（麦克风、相机、外放给 Linux 桌面） | root | 不起：没有 Linux 桌面 | — |
| PlatformBridge（App 里，`status` 等） | App 自己 | 没有 App 时由 DeviceDaemon 的 `status` 回答手机本身的部分（§6） | — |
| 通知 | 现在没有通知服务（docs/123 的「通知镜像」是以后的事） | 本片不做；Shell 可以 `NotificationListenerService.registerAsSystemService` 收到全部通知 | `20261223T012629Z-notifications-live.txt` |

## 2. 身份

`com.rungic.services.ServiceMode`：通话、设备后端在 root 授权下（环境里没有 `RUNGIC_GRANT`）以 uid 0 是 ROOT，由启动器起
（有 `RUNGIC_GRANT`）以 uid 2000 是 SHELL，别的都不运行（和 main 一样回 `IllegalArgumentException`）。各服务按它分路，
对外的请求和回答一样。身份不等于授权方式：root 授权下剪贴板后端也是 uid 2000（监督脚本 `su 2000` 起它），所以凡是
「只在没有 root 时」的分支都按授权方式（`Endpoint.loopback()`）分，不按自己的 uid。连接方式跟着授权方式走（§3）。

root 授权（有 root 的手机，LXC 模式）下和 main 一样，本分支不改它（2026-12-23 审核 B1–B5、C1、C3 后收紧）：抽象 socket
只放 root、uid 1000 和 App；屏幕服务端 `peer_uids=0:1000`；通话 `status`、设备 `device-status` 里没有 `mode`；设备后端
不回 `status`（照旧「Unsupported device operation」）；启动失败那行照旧只有异常的类名；剪贴板后端不先调
`WindowManagerGlobal`；网关一侧没有令牌变量时不引入 `rungic_services`，走 main 原来的代码。

Shell 下的 Context（`DeviceContext.shell()`），照 scrcpy 的 Workarounds 做，加一步；每一步都是 X70 上实际碰到的：

1. 先让进程报 `com.android.shell`（ActivityThread 的 mBoundApplication、mInitialApplication），再建第一个 Context：
   不带 Context 建的 AudioRecord / AudioTrack 用 ActivityThread 的包名，别的名字 audioserver 不给 uid 2000。
2. Context 是 com.android.shell 的应用 Context（`ContextImpl.createAppContext`）。从系统 Context 派生的 Context 留着
   系统 Context 的包名 `android`（系统 LoadedApk 的 uid 是 0，ContextImpl 的构造于是不换名），TelephonyRegistry 拒绝：
   `SecurityException: Package android does not belong to 2000`（`20261223T032429Z-first-start-failures.txt`）。
3. 系统线程（mSystemThread，systemMain 也这样）：应用进程的 PackageManager 读系统在 bind 时给的 SystemFeaturesCache，
   app_process 没有，`SystemFeaturesCache not initialized`（同一文件；X70 framework.jar 的
   `ApplicationPackageManager.isSystemFeaturesCacheAvailable` 只在非系统线程用它）。
4. Android 17 的 WindowManagerGlobal 先记下窗口服务，再从应用共享内存读动画倍率，app_process 没有共享内存，抛
   `ApplicationSharedMemory not initialized`；先调一次，之后它直接回记下的服务（`DeviceContext.primeWindowManager`，
   剪贴板后端的 KeyguardManager 也要这一步，root 路径上它本来就会这样调用一次）。

有一件做不到：ActivityManager 不给它不认识的进程登记广播接收器，连只取粘性广播也回 null（logcat
`registerReceiverWithFeature: no app for …`，`20261223T040450Z-final-apk-smoke.txt`）。影响见 §7。

隐藏的系统 API 照仓库做法用反射；要实现系统 API 的回调（PreciseCallState）时，类型声明放在 rungic-link 的
`services/stubs/`，`build-apk.sh` 只给 javac 看（`-sourcepath stubs -implicit:none`），不进 APK，运行时用手机自己的类。

## 3. 网关怎样连：`com.rungic.services.Endpoint`

各服务只从 `Endpoint.accept()` 拿连接（`Endpoint.Client`：输入、输出、超时、关闭，和原来用的 LocalSocket 同名），
不自己看对端，也不知道底下是什么。Endpoint 按起它的授权方式选一种：

- root 授权（环境里没有 `RUNGIC_GRANT`）：照旧，手机网络命名空间里的抽象 Unix socket（`@com.rungic.calls.v1` 等），
  按 SO_PEERCRED 的 uid 放行（`ServiceMode.client`）：root、uid 1000（Linux 一侧）和随服务来的 App，和 main 一样；
  Shell 不放（这里的服务不经 adb 转发）。
- 有线授权、无线授权（启动器起的服务，环境里有 `RUNGIC_GRANT=wired|wireless`）：127.0.0.1 上的 TCP，每个服务一个
  固定端口；连上后先握手（下面），双方都证明知道令牌，服务才把连接交给自己的协议，之后一个字节不变。不监听 127.0.0.1
  以外的地址，也不再开抽象 socket。

| 本机服务 | 端口（127.0.0.1） |
|---|---|
| 电话（calls，CallDaemon） | 24860 |
| 设备（device，DeviceDaemon） | 24861 |
| 剪贴板（clipboard，ClipboardDaemon） | 24862 |
| 屏幕（scrcpy 服务端，docs/124） | 24863 |

为什么是 TCP 加令牌、为什么双方都要证明：网关在 Appine 里，是一个 App，SELinux 不让 App 连 Shell 进程的 Unix socket；
127.0.0.1 上的 TCP App 能连，可手机上每个 App 都能连，也都能在服务绑定之前先占住端口（例如开机后、服务起来之前）。
所以服务只放知道令牌的客户端，客户端也只对证明了令牌的服务说话，令牌本身从不上线。

握手（`Token.java`，网关一侧是 `rungic_services.py`，都在 rungic-link：`services/`、`gateway/platform/`；两边的测试用同一组向量）：

1. 客户端发 32 字节随机数 nc。
2. 服务回 32 字节随机数 ns，再回 HMAC-SHA256(令牌, `rungic-services-v1 service` ‖ 0 ‖ 服务名 ‖ 0 ‖ nc ‖ ns)。
3. 客户端算出同一个值、定长比较（compare_digest / MessageDigest.isEqual），对了才发
   HMAC-SHA256(令牌, `rungic-services-v1 client` ‖ 0 ‖ 服务名 ‖ 0 ‖ nc ‖ ns)；不对就关，什么也不再发。
4. 服务比对客户端的证明，对了才开始服务原来的协议；不对、2 秒内没收齐都直接关，不回答。

服务名是抽象 socket 的名字（`com.rungic.calls.v1` 等，屏幕是 `scrcpy_72756e67`），一个服务的证明打不开另一个服务；
`service`、`client` 两个方向的标签让服务的证明不能当客户端的用。各段长度固定，没有长度字段可读错。占了端口的冒充者
只拿到客户端的随机数 nc；真服务对任何连上的人只给出带新 ns 的服务方向证明，拿去冒充客户端没用。

- 令牌（`Token`）：第一次 `start` 时生成，32 字节随机数的 base64url（43 个字符），存在 `/data/local/tmp/rungic/token`
  （0600，目录 0700，只有 Shell 和 root 读得到）。`stop`、再 `start`、重启手机都不换。起服务的一方用 `Launcher token`
  读出来；怎么交给 Appine 里的网关见 §10（提议，没做）。网关一侧用 `RUNGIC_SERVICES_TOKEN_FILE` 指向存令牌的文件；
  没有这个变量就是 root 授权：电话和屏幕的客户端走 main 原来的代码（连抽象 socket、查对端 uid），不引入
  `rungic_services`，装着旧的 rungic-plasma-bridges 也一样；rungic-voice-agent、rungic-agent-screen 依赖
  `rungic-plasma-bridges (>= 0.966)`（第一个带 `rungic_services.py` 的提交是 0.966，版本号是提交数）。
- 网关一侧所有连本机服务的地方都经 `rungic_services.connect`：电话（`cellular_audio.py`）、设备
  （`rungic_platform_transport.py` 的默认设备后端）、剪贴板（`shared/platform/clipboard.py`）、屏幕
  （`rungic-android-host` 连 scrcpy）；除剪贴板外都在 rungic-link 的 `gateway/platform/`。`shared/platform/own-network.py` 是 root 授权下 Linux 容器
  自己网络命名空间的中继，不经它。
- 屏幕：scrcpy 服务端仍只开自己的抽象 socket（`peer_uids`：root 授权下 `0:1000`，同 main；有线、无线授权下
  `0:1000:2000`，因为连它的是设备后端的转发，uid 2000，`ServiceMode.viewers`）。有线、无线授权下设备后端在
  24863 上收连接，握手过了，按到达顺序各接一条到 scrcpy 的 socket 上，两头原样转发（`Endpoint.forward`）；scrcpy 先
  视频后控制的顺序因此不变。root 授权下不开这个端口，Linux 一侧照旧直接连。
- 端口被别的进程先占了：服务起不来，监督进程按重启规则再试（§4），`status` 里这个服务 `ok:false`；网关连上的是
  冒充者，握手不过，网关报错，令牌不外泄。
- 电脑上测试：`adb forward tcp:N tcp:24860` 等，客户端照上面握手（本片的测试客户端用 `rungic_services`）。

## 4. 启动命令

```
CLASSPATH=<APK 路径> app_process / com.rungic.services.Launcher start wired|wireless <起服务的一方>
CLASSPATH=<APK 路径> app_process / com.rungic.services.Launcher status|stop|token
```

有线授权（电脑经 USB 的 `adb shell`）和无线授权（Rungic 助手经自己的无线调试）用同一条命令，以 Shell 运行。
`<APK 路径>` 是装着本机服务的 APK（装好的用 `pm path` 的结果，或推到 /data/local/tmp 的文件）。两方要用同一个 APK
路径：`start` 看到正在跑的服务来自别的路径，会先全部停掉、用自己的路径重起（这是换 APK 的办法，也就意味着两方的路径
不同时会互相顶掉，2026-12-23 实机上碰到过，§8）。`<起服务的一方>`：1 到 64 个字母、数字或 `._:@-`，由起的一方自己定
（例如电脑名、助手的安装 id），`status` 里原样显示。

`start`、`status`、`stop` 在标准输出打一行 JSON（`token` 只打令牌）：

```json
{"running":true,"supervisor":11288,"grant":"wired","starter":"host-a","since":"2026-12-23T04:33:56Z",
 "apk":"/data/local/tmp/…apk",
 "services":{"calls":{"ok":true,"mode":"shell","protocol":1,"pid":11305},
             "device":{"ok":true,"uid":2000,"pid":11304,"mode":"shell","protocol":1},
             "clipboard":{"ok":true,"uid":2000,"protocol":1,"pid":11303}},
 "endpoints":{"calls":"127.0.0.1:24860","device":"127.0.0.1:24861","clipboard":"127.0.0.1:24862",
              "screen":"127.0.0.1:24863"},
 "log":"/data/local/tmp/rungic/launcher.log"}
```

`grant`、`starter`、`since` 是正在跑的监督进程由谁、以哪种授权方式、从什么时候（UTC）起的；监督进程跑着时别人再
`start` 不改它们。

- `start wired|wireless <一方>`：没有令牌就先生成（§3）。没有监督进程（或它来自别的 APK 路径：先全部停掉）就起一个
  （`setsid … Launcher run`，自己的会话，标准输入是 /dev/null，输出进 `launcher.log`：adb 断开、USB 重插都不影响，也
  不拖住 adb 的会话）。监督进程拿到锁、写下自己是谁就返回（X70 上 0.3 到 1.4 秒，§8），不等各服务起来；之后用 `status` 看。换 APK 时先停旧的，
  最多再多 11 秒。另一方刚起的监督进程还没写下自己时，等它写完再比 APK，不重起它。
  已经在跑就只是重新确认（幂等，`"started":false`），并给停在重启上限的服务一次新的机会。
  监督进程在跑时（新起的或已经在跑的）再把令牌交给 Rungic 助手（§10），最多等 3 秒；助手没装、拒绝或不回答，只在
  `launcher.log` 记一行 `helper-token not delivered: …`（不带令牌），服务照样跑，退出码不变。
- `status`：监督进程、各服务的端口和每个服务对自己状态请求的回答（calls `status`、device `device-status`、clipboard
  `status`，都经 127.0.0.1 和令牌，和网关一样）。
- `stop`：先请设备后端停屏幕服务端（它恢复屏幕设置）、请通话后端放开通话音频（它恢复麦克风静音），再 SIGTERM 各服务，
  8 秒后 SIGKILL 剩下的，最后停监督进程。状态目录和令牌留着。
- `token`：打出令牌（排查用；交给网关走 §10 的 provider）。不要写进日志。
- 退出码：0 成功（`start`：监督进程在跑；`status`：每个服务都回答；`stop`：一个也不剩）；1 不是这样；2 用法错（或
  CLASSPATH 不是 APK）；3 不是 Shell，或建不了 /data/local/tmp/rungic；4 还没起过（`status` 时没有监督进程，`token`
  时还没有令牌）；5 `start` 时这台手机上 root 授权的本机服务在跑。
- root 授权不用这条命令（照旧是 Magisk 的监督脚本）；以 root 运行它回 3。有 root 的手机上 Magisk 的服务在跑时
  （/proc 里有 `app_process /system/bin <服务的类>`，就是监督脚本自己停服务时认的那个命令行），`start` 什么也不写，
  在标准错误说明哪几个在跑，回 5：一台手机只有一套本机服务。

监督进程（`run`）每个服务一个 app_process，结束了就再起：等 3、12、27、30 秒……，跑满一分钟算健康、重新计数，连续第
五次很快结束就不再起，直到下一次 `start`（`Restarts`，同 system/android-device）。APK 路径没了就不再起。

文件（/data/local/tmp/rungic，0700）：`launcher.log`（只记启动、退出、重启，UTC，超过 256 KiB 换成
`launcher.previous.log`）、`supervisor.json`（监督进程的 pid、APK、授权方式、起的一方、起始时间）、`launcher.lock`
（锁在就有监督进程）、`token`、`enabled`、每个服务一个目录（工作目录：`pid`、`service.log`，以及它自己的状态，如通话
后端的 `dial-tokens`、`mute-lease`）。

重启手机后 Shell 进程都没了，要再跑一次 `start`（有线授权：电脑看到手机插着就起；无线授权：助手开机后起）。

## 5. Shell 下的通话（ShellCalls）

app_process 不能当 InCallService。ShellCalls 在通话后端进程里，回答 InCallBridge 的同一组请求（CallProtocol），
CallDaemon 不管背后是哪一个：

- 通话列表：每张 SIM 的精确通话状态（PhoneStateListener `LISTEN_PRECISE_CALL_STATE`，READ_PRECISE_PHONE_STATE），
  `CallSlots` 把「来电、前台、后台」三格映射成 android.telecom.Call 的状态，接听、保持、恢复时 id 跟着通话走；号码来自
  通话状态广播（READ_CALL_LOG 时带号码）或这里拨出的号码。精确状态拿不到时退回粗状态（摘机即算通话中），status 里
  `callStates` 写 `coarse`。
  监听器 ShellCalls 自己留着引用：电话服务的 binder 存根只弱引用它（AOSP `PhoneStateListener.IPhoneStateListenerStub`），
  当场 new 了交给 `listen()` 的，GC 后就不再回调，登记却还在，一通电话也不列出。X70 2026-12-23 12:02Z 起正是这样（登记
  还在，网关日志 12:53Z、12:59Z）；那次 GC 本身没看到。`tools/tests/test_android_listeners.py` 查 android/app/src 里没有
  这样交出去的。
- 接听、挂断：TelecomManager `acceptRingingCall`、`endCall`。它们只认「正在响的」和「前台的」，所以只有一通电话时才做
  （挂断），只有一通在响时才接；两通时回 `multiple-calls`。
- 通话音频照旧（下行 `getCallDownlinkExtractionAudioRecord`，上行普通 AudioTrack 指定 TYPE_TELEPHONY 输出）。
- 麦克风租约：AudioManager 静音（MODIFY_AUDIO_SETTINGS），进入前的静音状态写在 `mute-lease`，后端没放开就死了，下次
  起来先恢复。
- DTMF：Shell 没有 InCallService，`Call.playDtmfTone` 用不了。ShellCalls 做 InCallBridge 的同样检查（这通是通话中、
  数字是 0–9、`*`、`#`，否则 `invalid-dtmf`），然后 CallDaemon 把这个键的双音（ITU-T Q.23 的频率，高频组比低频组高
  2 dB，前后 5 毫秒渐入渐出）放进上行，长 180 毫秒，和 InCallBridge 放音的时长一样（`Dtmf`）。走通话音频上行的同一个
  TYPE_TELEPHONY 输出，先放一小段静音确认路由。有音频会话时，从写入按键音起到它放完后 10 毫秒，会话上行的话音换成
  静音（`ToneGate`；按键音前面那一点由按键音自己那条音轨的缓冲留出），按键音替换话音而不是和它混在一起：X70 上话音和
  按键音混着时两个键丢了一个，改成替换后五个都解出（§8）。一次一个键，放完才回答。
  和 root 的不同之处：root 是让网络发 DTMF 信令（IMS 下是 RFC 4733 事件），这里是声音；对面的人和多数语音菜单听得出，
  只认信令的系统收不到（推测，没测）。
- `show-linux` 回 `linux-ui-unavailable`。

## 6. 设备后端的 `status`

App 的平台桥回答的 `status` 里，手机本身那部分（型号、Android 版本、时区、当前网络、电池）移到 `DeviceStatus`，平台桥
和设备后端共用；设备后端以 `{"op":"status"}` 回答。Shell 下拿不到电池的粘性广播：`registerReceiver(null, …)` 回 null，
直接调 ActivityManager 不带调用方也回 null（X70；API 37 模拟器，`20261223T060530Z`，§8）。改读 `dumpsys battery`
（BatteryService 自己的输出，Shell 有 DUMP），`BatteryDump` 取出粘性广播里的同样几项：`percent`（level×100/scale）、
`temperature`（十分之一度换成度）、`status`、`plugged`（AC、USB、无线、底座里第一个在供电的，1/2/4/8，和 BatteryService
定 EXTRA_PLUGGED 的顺序一样，这个顺序是按 AOSP 源码记的，未核）。字段和 root 时一样。

## 7. 和有 root 时的差别

照 Kevin 的规定，下面每一条都要他批准；「被迫」指系统不给 Shell 这条路。3、4、5、8 Kevin 2026-12-23 批准
（「可以」）；1、2 已改成和 root 时一样（X70 上验过，§8）；6 有 root 时也没有，不是差别；7 已改回，不再是差别。

1. DTMF：已做成和 root 一样能用（§5）：按键音放进上行，180 毫秒。剩下的不同：root 是网络信令，这里是声音（§5）。
2. 电池：已和 root 一样（§6），`percent`、`temperature`、`status`、`plugged` 都有。
3. 剪贴板后端收不到解锁、灭屏广播（同一原因），电脑的剪贴板 watch 在解锁后不立刻醒，等剪贴板变或 30 秒到期。
   Kevin 批准（2026-12-23）。
4. 没有 Linux 桌面：desktop-boost / desktop-show / container-memory、通话中的「显示 Linux」、媒体后端、锁屏时键盘
   回车拉起 Rungic 都没有（被迫）。Kevin 批准（2026-12-23）。
5. 两通电话（呼叫等待、双卡）时不能挂断，也不能接「不是唯一在响的」那通（被迫：TelecomManager 不指定哪一通）；
   「接听等待中的、挂掉原来的」在精确状态上看起来和「拒接等待中的」一样，这时 id 会错。Kevin 批准（2026-12-23）。
6. 通知：有 root 时也没有通知服务（§1；docs/123「通知镜像在后续版本定义」，origin/main 6ba428b0 上没有
   NotificationListenerService），所以不是差别。Shell 收得到全部通知（§1 的依据），有 root 的一方做时一起做。
7. 屏幕服务端的 peer_uids：只在有线、无线授权下加 Shell（设备后端的转发要它）；有 root 的手机上照旧 `0:1000`
   （2026-12-23 改回，§2），不是差别。
8. 手机重启后本机服务都没了，要等起服务的一方再 `start`（被迫：没有 root，Shell 进程不随开机起）：有线授权要插着线、
   电脑在跑；无线授权要助手开机后连上自己的无线调试，在那之前电脑上的电话、短信、屏幕都不可用。Kevin 批准
   （2026-12-23）。

## 8. 测试

离线：`ServiceModeTest`（谁能运行、谁能连；root 授权下是 main 的规则：连的只有 root、1000、App，屏幕 `0:1000`，
status 里没有 `mode`，Shell 不经启动器不运行）、`RestartsTest`（重启间隔与上限）、`CallSlotsTest`（来电、接听、保持、
呼叫等待、双卡、号码）、`TokenTest`（令牌生成一次、0600；握手：双方都对才放行，冒充者只拿到客户端的随机数，别的服务名、把服务的证明
送回去、短的随机数都不过），在 rungic-link 的 `services/test.sh` 里；那边的 `gateway/tests/test_rungic_services.py`（网关一侧：同一组证明向量、
冒充者只拿到随机数且每次不同、别的令牌或服务名在客户端发证明之前就被拒、设备和电话客户端经它连、端口表和服务名与
Android 一侧一致；没有令牌时照旧是抽象 socket 和 uid；没有令牌变量、`rungic_services` 引入不了时，电话和屏幕的客户端
仍走 main 的抽象 socket，没有后端时是 main 的 `ConnectionRefusedError`）。两边都先在故意改坏的版本上红过（客户端先发
证明再验服务）；root 授权的这几条在四个改坏的 ServiceMode 和 a0c36708 的两个客户端上红过
（`20261223T090040Z-coexist-red-green.txt`）。
`TokenTest` 还验交令牌：交到、助手没装、拒绝（日志里没有令牌）、反射包着的原因、不回答时只等到上限；`DtmfTest`（每个键
在 24、16、8 kHz 下 Goertzel 只听出这个键，180 毫秒，前后是静音，高频组较响，非数字回 `invalid-dtmf`）；`BatteryDumpTest`
（模拟器的 `dumpsys battery` 原样，AC 与 USB 同时在时是 AC，无线先于底座，level 对 scale，缺项或不是数字就没有电池）。
这三个也都先在改坏的版本上红过（`20261223T054818Z-handover-red-green.txt`、`20261223T060212Z-dtmf-red-green.txt`、
`20261223T061630Z-battery-handover-red-green.txt`）。

root 授权（LXC 模式）和 main 一样，没在 G100 上测（不在它上面部署）；2026-12-23 审核之后：

- 离线：全套 1401 通过，另两个（`test_power_policy`、`test_voice_agent_service`）在同一台主机上同时编 APK、起模拟器时失败，
  单独跑通过（2026-12-23T08:48Z 的记录）。共用代码那 14 个测试文件：main 233 个通过，本分支 242 个
  通过，差别只是 `test_rungic_services.py` 的 9 个（main 上没有这个文件；`20261223T090500Z-apkcmp-main-vs-branch/`）。
- APK 自己的类（两边都用 android/build-apk.sh、javac 21.0.13）：main 126 个，本分支 148 个，110 个相同，16 个改了，22 个
  新的；main 这次编出的和审核时编的逐个相同。改了的方法列表在 `methods-differing.txt`；行为上的比较在下面的模拟器上做。
- 有 root 的模拟器（租的 AVD，API 36 google_apis userdebug，SELinux enforcing，`adb root`；
  `20261223T091720Z-emulator-root-main-vs-branch/`，09:08–09:17Z）：装 App（uid 10216），照监督脚本那样起三个后端
  （通话、设备以 root `app_process /system/bin …`，剪贴板 `su 2000 -c`），main 和本分支各一次：
  - uid 0 和 App 连得上，回答的键两边一样（通话 `status` 13 个键、设备 `device-status` 5 个、剪贴板 `status` 3 个），都没有
    `mode`；uid 2000 两边都拿不到回答。设备 `status` 两边都回「Unsupported device operation」。
  - `screen-start` 起的服务端两边都是 `peer_uids=0:1000`。
  - 启动失败的那行两边一样：appUid 5 的设备后端「device backend unavailable: IllegalArgumentException」，Shell 不经启动器
    起的通话后端「call backend unavailable: IllegalArgumentException」。本分支在抽象 socket 被占时也只写类名
    「… unavailable: IOException」（第一轮）。
  - 剪贴板后端 `su 2000` 起（root 授权下不调 `WindowManagerGlobal`，代码按授权方式分），回答 `status`（审核的 C3）。
  - 这些后端在跑时，uid 2000 在 `u:r:shell:s0` 里（和 adb shell 一样）读得到它们的命令行，启动器 `start` 回 5、什么也没写。
    没有它们时同一个 `start` 起来，三个服务都回答，`stop` 0。
  - 模拟器只有 AOSP 的 /system/xbin/su，为了让后端照 Magisk 的写法 `su UID -c` 起屏幕服务端，放了一个转写的
    /debug_ramdisk/su（在 RootShell 的候选里）。G100 上 Shell 能不能读 Magisk 域进程的 /proc（守卫靠它）：未核。

实机，按键音替换话音（X70，有线授权经有线主机的 adb，APK 35d4a912，同样的脚本跑两次，2026-12-23T08:00Z、08:02Z，
`20261223T080045Z-x70-slot-tonegate/`、`20261223T080248Z-x70-slot-tonegate-run2/`）：

- 开始时本机服务是 Rungic 助手起的（5251f4b2，`wireless rungic-helper`），助手已被强行停止：先用那一版自己的启动器
  `stop`（0，之后 `status` 4，不剩 app_process），换上这一版 `start wired svc-test`，测完 `stop`，再把 5251f4b2
  放回原处、用原来的参数起（`status` 0）。
- 交令牌：助手被强行停止时 `start` 照样 0（0.74 秒），`launcher.log` 记 `helper-token not delivered:
  IllegalStateException: Provider com.rungic.helper.grant unavailable`，助手进程没有被拉起（推测：系统不为 Shell 的
  `getContentProviderExternal` 拉起被强行停止的应用；未核）。
- 电池：`{"percent":100,"temperature":26,"status":5,"plugged":2}`，和 `dumpsys battery`（USB、充满、100/100、260）一致。
- DTMF：每次一通 G100 打 X70 的电话，送 13 个键：没有会话、间隔 0.3 秒 1 5 9 # 0 *，间隔 1.5 秒 3 6，会话中上行正在放话时
  间隔 0.4 秒 2 8 4 7 #。两次 G100 的录音都解出 `159#0*362847#`，每个 180 到 190 毫秒（解码器 10 毫秒一格），没有多的键。
  会话中的五个键里那对频率占了全部能量，前后的话音是 −14 到 −20 dBFS（每 100 毫秒），话音在键之间照常（`dtmf-detail.txt`）。
- 多出的 5：两次都没再出现。放宽到「一对频率占四分之一能量」再扫，没有会话的间隔里只有紧挨着键尾的一格（20 毫秒），
  说话时有零星的 20 到 40 毫秒（最后一个键之后几秒也有，是话音本身）。重看 07:04Z 那次：那次键之间的上行是 −35 到
  −87 dBFS（这两次是 −107 到 −112，数字静音），每个键前后几百毫秒里都有更早那个键的频率（「5」前后是「1」那一行的
  697 Hz，占到八成；多出的 5 在「5」结束后 0.34 秒）。两版在没有会话时放按键音的代码一样（ca054571..77054131 只加了
  `ToneGate` 的开始和结束，没有会话时不起作用）。推测是对面送回来的回声（晚 0.3 到 0.8 秒、低二十多 dB），不是我们
  这边下一个音轨开始时重放旧的声音；未核，这两次没有回声，比不出来。

实机，DTMF、电池、交令牌（X70，有线授权经有线主机的 adb，APK 3164da51，2026-12-23T07:04Z，
`20261223T070030Z-x70-slot-dtmf-battery/`）：

- 交令牌：装着 Rungic 助手（8e251b68）时 `launcher.log` 记 `helper-token delivered`；`start` 0.63 秒返回。
- 电池：`status` 回 `{"percent":100,"temperature":25,"status":5,"plugged":2}`，和 `dumpsys battery`（USB 供电、充满、
  100、250）一致。
- DTMF（G100 打 X70，经通话服务接听）：没有音频会话时送 1 5 9 # 0 *，G100 录到的声音用 Goertzel 解出同样六个键，每个
  180 毫秒，另多一个 40 毫秒的 5（没送过；推测是网络丢包补偿或回声重复了尾巴）。音频会话中、上行正在放话时送 2、8：8
  解出（170 毫秒）；2 的两个频率在那 150 毫秒里占了七成能量，但被同时的话音盖过了解码器的 10 dB 门限，没算出来。不是
  数字回 `invalid-dtmf`，过期的 id 回 `stale-call`。挂断经服务，两台 callState=0，静音 false。

模拟器（租的 AVD，API 37 google_apis x86_64，userdebug，adb shell uid 2000；`20261223T060530Z-emulator-battery-provider.txt`、
`20261223T061113Z-emulator-handover-battery.txt`、`20261223T061523Z-emulator-handover-timing-dtmf-checks.txt`）：

- 电池：`registerReceiver(null, …)` 和不带调用方直接调 ActivityManager 都回 null，`dumpsys battery` 读得到。经设备服务的
  `status`：`{"percent":100,"temperature":25,"status":2,"plugged":1}`；`cmd battery set ac 0`、`usb 1`、`level 57`、
  `temp 312` 之后是 `{"percent":57,"temperature":31.2,"status":2,"plugged":2}`。
- 交令牌：`SystemProvider.call` 以 Shell 调设置 provider（`GET_global`）回 Bundle。助手没装时 `start` 照样 0，
  `launcher.log` 记 `helper-token not delivered: IllegalStateException: Provider com.rungic.helper.grant unavailable`。
  第一次试时交令牌的线程没有 Looper（只记下 `InvocationTargetException`），已改。模拟器上 `start` 4.1 到 4.6 秒才返回
  （模拟器本身慢，监督进程起来就要 3 秒；X70 上的时间待测）。
- DTMF：模拟来电（`adb emu gsm call`）接听后仍是 state 2，没接通，所以只验了检查：响铃时、不是数字都回 `invalid-dtmf`。
  模拟器没有 TYPE_TELEPHONY 输出，放音要在 X70 上测。同一次里响铃时挂断回 `call-operation-failed`（`endCall` 对模拟
  来电回 false；X70 上未核）。

实机，127.0.0.1 加双向握手（X70，有线授权经有线主机的 adb，2026-12-23T05:34Z，`20261223T053439Z-handshake-session/`，
APK 在 `/data/local/tmp/rungic/services.apk`）：

- 开始前 X70、G100 callState=0，X70 麦克风静音全 false（`dumpsys audio`），结束后同样。
- 没起时 `status` 退出 4；`start wired svc-test` 0.65 秒返回，4 秒后 `status` 三服务都回答。
- 错令牌：客户端在服务证明那一步就拒绝（24860、24861），自己的证明没发出；不握手直接发请求：一个字节也没回，2.0 秒后被关。
- 经握手：电话 `status`、设备 `device-status`、短信 list、剪贴板电脑→手机和手机→电脑；屏幕经 24863 收到 872×1920 的
  H.264，ffprobe 解出 330 帧，点按发出。
- 通话（G100 打 X70）：来电 state 2、`answer` 后 state 4、音频打开后静音 true；X70 送 10.6 秒话，G100 录到并转写为
  「你好,这是X70往通话里送进去的声音,如果你听到这句话,说明不用Root也能往电话里送声音」；X70 下行 26 秒，转写为
  「这里是G100,这句话是从G100送进通话的,12345」；经服务 `hangup` 后列表空、静音 false，两台 callState=0；`stop` 0，
  之后 `status` 4。

实机，127.0.0.1 加令牌（X70，有线授权经有线主机的 adb，2026-12-23T04:33Z，`20261223T043348Z-tcp-session/`；当时还是
「第一行是令牌」，握手是之后改的）：

- `start wired …` 1.4 秒返回（不带 pty），`adb shell -tt` 带 pty 0.5 秒返回；再由另一方 `start wireless …` 0.3 秒返回，
  `"started":false`，`grant`、`starter`、`since` 仍是第一方的。没起过时 `token` 退出 4，用法错 2。
- 四个端口只在 127.0.0.1 上监听（/proc/net/tcp6 里是 ::ffff:127.0.0.1，uid 2000），没有 `@com.rungic` 抽象 socket；
  令牌文件 0600。错令牌、无令牌在 24860、24861 上都被直接关掉，不回答。
- 经 TCP 和令牌：电话 `status`、设备 `status`、`device-status`、`telephony state`、短信 list、剪贴板电脑→手机和
  手机→电脑；屏幕经 24863 的转发收到 872×1920 的 H.264，ffprobe 解出 236 帧，点按发出。
- 通话（G100 打 X70）：来电 state 2、`answer` 后 state 4、音频打开后静音 true；X70 下行收到 4.7 秒；G100 听到 X70 送的
  话的开头（whisper：「你好X70網通話裡送進…」）。04:34:38 有线主机和 X70 之间的 USB 断了（adb 服务器日志「write terminated:
  Protocol error」），转发跟着断，挂断请求没送到；G100 一侧 04:35:06 挂断，callState=0；X70 从此不在 adb 上（USB 上还在），
  X70 的 callState、`stop` 和收尾当时没做成。

实机，抽象 socket（改 TCP 之前，X70，Shell，adb 转发；记录在 svc-ev）：

- 启动命令：`start` 后三服务都回答，再 `start` 同一个监督进程；`adb reconnect device` 后监督进程和三服务的 pid 不变；
  SIGKILL 通话后端，3 秒后被重新起；`stop`、再 `stop` 都是 0，不剩 app_process；没起时 `status` 是 4，用法错是 2
  （`20261223T033637Z-launcher-device-sms-clipboard.txt`、`20261223T040450Z-final-apk-smoke.txt`）。
- 通话（G100 打 X70）：status 报来电（state 2，带号码），`answer` 后 state 4，音频连接打开时静音为 true；用网关的
  `cellular_audio` 客户端（connect 换成 TCP）送 10.6 秒话，G100 那头录到并转写一致；X70 下行收到 G100 送的话并转写一致；
  `hangup` 后列表空、静音恢复 false，两台 callState=0。X70 经 `dial` 打 G100：state 1 → 4 → 10 → 空
  （`20261223T035613Z-calls.txt`、`20261223T035613Z-call-audio/transcripts.txt`）。
- 短信：list（只看条数和字段）、X70 发一条到 G100，G100 收件箱查到；设备 `status`、`telephony state`；剪贴板电脑→手机、
  手机→电脑（watch 醒来，读到手机写的文字）；屏幕：H.264 872×1920，9.4 秒 150 个包，屏幕中央的一次点按打开了那里的小部件（前台窗口随之变了）
  （`20261223T035058Z-screen-frames-tap.txt`、`20261223T035100Z-x70-screen-frames.png`）。

没测：G100（有 root）上的新代码（规定不在 G100 上部署）、Wi-Fi 与蓝牙的命令、`svc data`、文件写入和 APK 安装、重启后的
行为、App 作为客户端。

## 9. 未决

- 令牌怎么交到 Appine 里的网关（§10 的提议，要定）。网关在 Appine 里怎么装 `rungic-plasma-bridges` 的
  `rungic_services` 模块、怎么设 `RUNGIC_SERVICES_TOKEN_FILE`，跟 Appine 的打包一起定。
- 平台的 `status` 在没有 App 时由设备后端回答；网关目前从平台桥取（`RUNGIC_PLATFORM_SOCKET`），网关在 Appine 里时
  怎么配要一起定。网关在另一台主机上时用保留值 `RUNGIC_PLATFORM_SOCKET=device-backend`（§11）。
- 固定端口 24860–24863 是本片选的，和仓库里已用的 127.0.0.1 端口（3390、3391、6152、27183、50123）不重。
- §7 的每一条差别。

## 10. 令牌交给网关（B，启动器一侧已做）

令牌在 `/data/local/tmp/rungic/token`，只有 Shell 和 root 读得到；网关在 Appine 里（一个 App 的 uid），读不到。
下面三种做法，都不让令牌经过网络、日志或别的 App。

A. 助手经自己的 adb 读（`Launcher token`），用签名级权限的 ContentProvider 给我们自己签名的 Appine。要助手：一个
   provider 和一个 `protectionLevel="signature"` 的权限；要 Appine：申请这个权限、和助手用同一把签名（或助手在 Android 12
   起的 `knownSigner` 里列出 Appine 的证书摘要），Java 一侧取令牌、写进 Linux 一侧读得到的私有文件，给网关设
   `RUNGIC_SERVICES_TOKEN_FILE`。漏洞：「只用有线授权」时助手没有自己的 adb 连接，读不到令牌；令牌变了（Shell 的
   /data/local/tmp/rungic 被清掉、下次 `start` 生成新的）也要助手再读一次。
B. 启动器在每次 `start` 时把令牌交给助手：`start` 以 Shell 调助手的 provider（启动器里用 `ContentResolver.call`，
   令牌只在 Bundle 里经 Binder 走，不用 `content` 命令行，免得令牌出现在进程参数里；provider 用 `Binder.getCallingUid()`
   只收 uid 2000 或 0），助手存下，再照 A 用签名级权限交给 Appine。要助手：同 A，外加只收 Shell 写入的那个 call；
   要 Appine：同 A；要启动器：`start` 里一次 `ContentResolver.call`，失败只记日志、不带令牌。有线、无线授权一样走，
   助手不需要自己的 adb 连接，令牌变了下次 `start` 就送到；Appine 什么时候装、什么时候起都能来取。
C. 启动器在 `start` 时直接交给 Appine 的 provider（同样只收 uid 2000 或 0），不经助手。要 Appine：一个这样的
   provider；要启动器：同 B。不需要两边同一把签名，但 Appine 没装或在 `start` 之后才装，就要等下一次 `start`。

定了 B（2026-12-23）。启动器一侧：每次成功的 `start` 后，以 Shell 取得 `com.rungic.helper.grant`（和 `SystemProvider`
取短信 provider 同一条路），调 `call("set_services_token", null, extras)`，令牌在 extras 的 `"token"`（字符串，即
令牌文件的内容）。令牌只在 `start` 里生成，所以「每次成功的 `start` 都送」也就是令牌一变就送到。最多等 3 秒；结果只进
`launcher.log`（`helper-token delivered` 或 `helper-token not delivered: <异常类>: <消息>`，消息里出现令牌就换成
`<token>`）。助手一侧（这个方法、只收 uid 2000 或 0、交给 Appine）不在本分支。

我选 B 的理由：只靠 Shell 身份写入和签名级权限读出两样系统机制，两种授权方式同一条路，令牌的顺序问题（谁先装、谁先起、
令牌换了）都由「助手常在、每次 `start` 都送」解决。A（现在的倾向）在「只用有线授权」时不成立，要补上 B 的那一步。
以上关于签名级权限、`knownSigner`、Shell 身份下的 `ContentResolver.call` 和 `Binder.getCallingUid()` 的说法依据
Android 的公开文档，没在 X70 上试过（未核）。

助手被强行停止时交不到：2026-12-23 X70 上 `launcher.log` 记 `helper-token not delivered: IllegalStateException: Provider
com.rungic.helper.grant unavailable`（`svc-ev/20261223T080045Z-x70-slot-tonegate/session-s15.txt`，08:00:51Z）。所以助手
一侧还有 A 的那一步（rungic-link 的 `helper/`）：

- 助手经自己的 adb 起服务、或发现服务已在跑时，用 `Launcher token` 读出令牌存下（不进日志）。
- 无线调试平时关着，只在启动、停止本机服务时打开。另外只有一种情况会打开：本机服务在跑而助手没有令牌，启动方式允许
  无线授权（不是「只用有线授权」）、在 Wi-Fi 上。这时为读令牌打开，每缺一次令牌最多一次，读到读不到都关回去（协调人
  2026-12-23 定）。被强行停止的助手在用户打开它的页面时回来做这一步。X70 上 08:57:38Z 读到，无线调试开了约 1 秒
  （`hlp-ev/20261223T085654Z-s3j-token.txt`）。
- 没解决：「只用有线授权」时助手被强行停止，要到下一次 `start` 才拿到令牌。助手不打开无线调试；有线主机不知道助手缺
  令牌（`state` 不报这个，暂不改约定）。

## 11. 网关在另一台主机上（第 0 步：只经数据线）

2026-12-23，网关模式的第 0 步（设计稿 `20261223T081323Z-design.md`）。Kevin 2026-12-23 08:36Z 定：

- X70 只在家里用，不进组网，网关的主机不开公网入口；
- 插在网关的主机上时自动走数据线可以（第 1 步的助手）；
- 网关模式、网关连接、登记三个词和设计稿 §11 的差别 1–5 批准。

网关（kevinzhow/rungic-link 的 `gateway/`，照旧的程序）跑在手机插着的 Linux 主机上，不在手机里。这一步只经数据线：

- 主机的 adb 把本机服务的四个端口（§3）转到主机自己的 127.0.0.1 上同样的端口；
- 令牌从手机拷到网关实例的目录；
- `rungic_services` 照常连 127.0.0.1、照常握手，网关的代码不用改。手机上什么都不改，也不对网络开端口。

rungic-link 的 `gateway/bin/rungic-gateway`（在主机上，以普通用户运行；`--port N` 选实例，默认 47390）：

- `forward SERIAL [--name NAME]`：四条 `adb forward --no-rebind tcp:2486x tcp:2486x`，`adb exec-out cat` 令牌文件
  写进实例目录（0600，目录 0700，不打印、不进日志、不上命令行）。本机这些端口已被别的手机或程序占着就拒绝，什么都不动。
- `check`：经转发和令牌请电话、设备、剪贴板各回一次自己的状态（和 `Launcher status` 一样的请求）。
- `run [--name NAME]`：前台跑网关（放在 `systemd-run --user --scope` 里；这一步不装常驻单元）。还没 `forward` 时也能起，
  先配对电脑；网关每次连本机服务时才读令牌。
- `link pair|peers|status|forget …`：rungic-link 自己的命令，对这个实例。
- `unforward SERIAL`：只删这个实例的转发，删令牌。身份和配好的电脑留着。
- 跑的网关是这个命令所在的那份 rungic-link 的：见 docs/129 §5、§8。

实例按端口分目录，都经 XDG 变量交给 rungic-link（`identity.Paths.from_env`），只设在它起的进程里：

- 配置、身份、配好的电脑在 `$XDG_DATA_HOME/rungic-gateway/<端口>/config/rungic-link/`（`XDG_DATA_HOME` 默认是主目录的
  `.local/share`），令牌和手机在 `…/<端口>/phone/`；
- `actions.log` 在 `$XDG_STATE_HOME/rungic-gateway/<端口>/`，控制 socket 在 `$XDG_RUNTIME_DIR/rungic-gateway-<端口>/`；
- 实例的 `config.json` 第一次写 `listen` `0.0.0.0`（没有容器的网络模式时网关默认只听回环，`gateway.default_listen`）、
  端口和手机的型号，之后的改动保留；
- 另设 `RUNGIC_SERVICES_TOKEN_FILE` 和 `RUNGIC_PLATFORM_SOCKET=device-backend`：这个保留值让所有请求（包括 §6 的
  `status`，电池和网络从这里来）都去设备后端，主机上没有平台桥。局域网发现（`nsd-register`）因此回错误，网关记一行
  照常运行。

和 LXC 的网关（G100）互不影响：

- 它的 `.config/rungic-link`、`rungic-link.service`、`/usr/lib/rungic-link`、`$XDG_RUNTIME_DIR/rungic-link.sock`
  一个都不读不写；
- 它的单元不设上面三个变量，没设时 ALPN、`rungic_services.connect` 的路径、`endpoint` 的分路、配对数字都照旧
  （rungic-link 的 `gateway/tests/test_rungic_gateway.py` 钉住）；
- adb 照 `tools/rungic_wired.py`：先读服务器的版本（`host:version`），和本机 adb 不同就拒绝，从不起、停或重启主机的
  adb 服务器。

没装 rungic-remote 的网关配对时不给「远程桌面」这一项（网关的 `gateway.offered_grants`，G100 上装着，照旧全给）。

限制：

- 一台主机一台手机（主机的 127.0.0.1:24860–24863）；只在插着线时能用；
- Linux 桌面、亮屏不灭、局域网发现没有；远程画面和剪贴板要主机上有 rungic-android-host 和 RemoteSurface Host（第二步）；
- 主机拿着手机的令牌：谁管着主机，谁就能用这台手机的本机服务；
- 实机：未测（2026-12-23 写这一节时）。

第 1 步（网关模式：助手往外拨到网关的主机、登记、rungic-gateway install）见 docs/129。
