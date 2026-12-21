# Android 画面探针：G100 → Mac（scrcpy 5.1，2026-12-21）

方案第 0 阶段（设计稿 K17 `/var/tmp/Alice/rungic-android-share/design.md`，实现见 [docs/124](../124-android-screen.md)）。
目的：在真机上量 scrcpy 服务端经 Rungic Link 到 Mac 的延迟、帧率、码率、输入回路、手机 CPU 与温度，并做出一个能用的早期版本。
只记实测；未测的写明。工具与原始数据：K17 `/var/tmp/Alice/android-share-probe/`（README 说明每个文件）。

## 1. 环境

- 手机：G100（Motorola XT2533-4，Android 16），显示 1080×2400、120 Hz；编码器 `c2.qti.avc.encoder`（硬件）。
  KernelSU root；Linux 容器用独立网络（pasta，`-T auto` 让 Linux 的 127.0.0.1 到安卓回环）。USB 供电。
- 电脑：Mac mini（Apple M4），**Wi-Fi**（en1），与手机同一路由器；ffmpeg 9.0.2 解码。
- scrcpy 服务端 5.1 官方发布件（sha256 核对），参数 `video_codec=h264 max_size=1920 max_fps=60 video_bit_rate=8000000`
  → 864×1920。服务端已设 `KEY_PRIORITY=0`、`KEY_LATENCY=1`。
- 负载窗口：另一位 Agent 在 G100 容器里做重活时记在 K17 `/var/tmp/Alice/g100-load-windows.txt`；落在窗口里的测量作废，下表只列窗口外的。

## 2. 方法

- **时钟页**（探针 APK `com.rungic.shareprobe.clock`）：每帧把手机的 `uptimeMillis`（mod 2^32）画成 34 位条码（两行，第二行取反），
  触摸或按键时翻转一块色块。条码读出来就是「这一帧是什么时候画的」。
- **对时**：网关旁的探针服务（`linux/relay.py` CLOCK）回手机的单调时钟；Mac 取多次往返中最短的一半修正，误差 ±3–4 ms。
  手机与 Mac 的差在一小时内漂了约 4 ms（110.9 → 106.8 ms），每轮测量前后各对一次。
- **裸路径**（`mac/receiver.py`）：Mac 直接收 scrcpy 的 H.264（经 Rungic Link 网关的 TLS 流，或直连手机 Wi-Fi 地址），
  ffmpeg 解码，读每帧的条码 → 画出到 Mac 解码完成。Linux 侧的探针转发记下每帧到达容器的时间（tap 文件），可拆成各段。
- **真实路径**（`mac/screen_latency.py`）：Rungic Link 应用的 Android 视图在 Mac 屏幕上，avfoundation 录屏、裁出画面、读条码
  → 画出到 Mac 屏幕上可见。录屏本身有延迟：Safari 在 Mac 上画同样的条码（Mac 时钟），同法测出 p50 87 / p95 95 ms，
  这是这套方法在 Mac 一侧的底数（Safari 绘制 + 合成 + 录屏），真实路径的数字含它。
- **输入回路**：Mac 发触摸/按键/文字 → 时钟页翻转色块 → 那一帧在 Mac 解码完成。
- **手机负载**（`phone/monitor.sh`）：每 5 秒 `top` 第二帧、电池与 CPU 温度、thermal 状态。

## 3. 结果：裸路径（10:58–11:11Z，窗口外）

| 项 | p50 | p95 | 说明 |
|---|---|---|---|
| 画出 → Mac 解码完成（经网关，60 s） | 88.5 ms | 162 ms | 60.0 fps，3599 帧无丢失，约 0.6 Mb/s（时钟页内容） |
| 同上，直连手机 Wi-Fi 地址（15 s） | 103 ms | 173 ms | 与经网关只差几 ms：网关和 TLS 不是瓶颈（各轮之间本身差 ±10 ms） |
| 分段：画出 → 编码器出帧（PTS） | 32.5 | 33.6 | |
| 分段：编码器 → 到达 Linux 容器 | 30.0 | 47.5 | |
| 分段：Linux → 到达 Mac | 4.6 | 75 | 尾部是 Mac 的 Wi-Fi：9.7% 的帧 > 50 ms，约每 0.5 s 一阵 |
| 分段：到达 → 解码完成 | 19.9 | 32 | 每个包后补 AUD（`00 00 00 01 09 f0`）让 ffmpeg 立即出帧 |
| 不补 AUD（15 s） | 105 ms | 174 ms | 补 AUD 的同条件对照 88.5 / 159：少约 17 ms |
| Mac 硬件解码（VideoToolbox，15 s） | 108 ms | 175 ms | 不比软件解码快 |
| 高通低延迟参数 `vendor.qti-ext-enc-low-latency.enable`（20 s） | 81.5 ms | 151 ms | 在各轮的波动范围内，看不出差别 |

- **Ping**（同时段）：Mac → 路由器 平均 10.7、最大 86、标准差 17 ms；手机 → 路由器 平均 3.1、最大 10.9 ms。
  尾部延迟在 Mac 的 Wi-Fi 一侧；是否是 AWDL（AirDrop/接力）造成的没有核实：测量时 Mac 的 AirDrop 可被「所有人」发现、
  awdl0 是 active（只读查看，没有改 Kevin 的设置）。
- **输入回路**（Mac 发出 → 色块翻转的帧在 Mac 解码完成，含一次画面回程）：触摸 p50 104 / p95 133 ms（25/25 次收到），
  按键 p50 120 ms（10/10），文字注入 p50 100 ms（10/10）。

## 4. 结果：真实路径（Rungic Link 应用）

12:56Z，窗口外，60 s（`runs/screen-latency-android-60-1256.json`）。Mac 上 Rungic Link 应用的 Android 视图（窗口 400 点宽，
画面 307 点宽），时钟页在前台，显示 120 Hz（SurfaceFlinger activeMode 核对过）；对时在测量前（94.4 ± 3.8 ms）。

| 项 | p50 | p95 | 说明 |
|---|---|---|---|
| 画出 → Mac 屏幕上可见 | 136 ms | 153 ms | 最小 113、最大 242；60 s 里 2633 个新帧（约 44 fps 可见），条码全部可读 |
| 其中录屏这套方法的底数 | 87 ms | 95 ms | 见 §2；扣掉它，应用内的路径约 50 ms（p50），与裸路径的分段量级一致 |

- 同时的手机负载（`runs/mon-real-60-1255.txt`）：整机 378%（800% 满）；SurfaceFlinger 80、时钟页 58、media codec 34、
  Android 的 Host（过渡桥）28、scrcpy 服务端 28、kgsl 23、composer 22、网关 10、pasta 10、安卓侧转发 3（单核 %）。
- 只这一轮，结束后没来得及再对时（一小时内漂过约 4 ms）。手机刚做完另一位 Agent 的长时间编译，开始时已是 CPU 46.8 °C、
  电池 32 °C。窗口内测得的 p50 148 / p95 192 ms 作废。

## 5. 手机 CPU 与温度（窗口外，60 s）

| | 整机忙（800% 满） | 主要进程（单核 %） | CPU 最高温 | 电池 |
|---|---|---|---|---|
| 只开时钟页 | 230% | 时钟页 61、SurfaceFlinger 45、composer 24、kgsl 16 | 36.6 °C | 27.0 °C |
| 时钟页 + 传画面 | 333% | scrcpy 服务端 24、media codec 29、SurfaceFlinger 75、composer 21、kgsl 21、pasta 8、网关 5.5、两个探针转发各 2.3 | 38.7 → 40.7 °C | 27.0 → 27.0 °C |

thermal 状态一直是 0。传画面多出约 100% 单核：scrcpy 与编码器约 53，SurfaceFlinger 多合成一路虚拟显示约 30，
网络转发约 15。时钟页每帧都变，是最坏情况之一；静止画面时 SurfaceFlinger 不出新帧，码流趋近 0。
连续运行（Rungic Link 应用的路径，12:58Z 起，`runs/mon-real-partial-1258.txt`）：只跑了约 5 分钟（G100 让给别的测量），
整机 377%，CPU 最高温 46.5 → 45.8 °C、皮肤 39.9 → 39.7 °C、电池 32 → 32 °C，thermal 状态 0。
手机开始时已是热的（见 §4），所以这段只说明「传画面不会继续升温」，不是从冷机开始的曲线；10–15 分钟的完整长测未做。

## 6. 功能核对（早期版本，G100 上）

- 切换「Linux 桌面 → Android → 回来」、点按启动器图标打开应用、色块点按、F1 回主屏幕、灭屏唤醒后看到锁屏：都可用。
  录屏：K17 `/var/tmp/Alice/android-share-probe/rec/android-switch-demo.mp4`。
- 每次观看由安卓侧的转发按需启动一次 scrcpy 服务端（探针用 adb 起转发；正式版由设备后端启动，docs/124）。
- 切到 Linux 桌面会把 Rungic APK 调到前台，于是 Android 画面一开始看到的是 Rungic（照实显示）；F1 回主屏幕。

## 7. 踩过的坑

- `cleanup=true` 会删掉服务端自己的类路径文件（jar），之后的启动 ClassNotFound；正式版从 APK 运行并打补丁只删 `.jar`。
- ffmpeg `-fflags nobuffer` 丢帧（603 帧只解出 3 帧），不要用；AUD 才是让它不攒帧的办法。
- avfoundation 录屏要 `-pixel_format uyvy422 -fps_mode passthrough`；不加 passthrough 时 ffmpeg 无限复制帧，52 秒写了 68 GB。
- 会话包（12 字节，最高位置位）也会在流中间单独出现（只有头）；宽高在第 4–11 字节。
- 探针 APK 每次构建生成新签名，重装前要先卸载。

## 8. 之后：Martin 的调优（Rungic #110）

另一位 Agent（Martin）在 #108 之上做了手机侧调优（Rungic #110：编码器 `operating-rate:int=240`、`color-standard:int=4`、
投屏时显示锁 90 Hz、`lan` 档 90 fps、过渡 Host 的队列上限 4 帧），方法与数据见他的报告（K8
`/mnt/data/tmp/martin/rungic-latency/REPORT.md`）和 #110 的说明。以下是**他的测量**（G100 → Mac mini，Wi-Fi，各两轮），
我没有重测这几项：

| 项（Martin） | 调优前 | 调优后 |
|---|---|---|
| 送到 Mac 的帧率 | 59.8–60.0 fps | 88.3 fps |
| PTS → Mac（编码 + Wi-Fi）p50 | 37.7–37.9 ms | 23.7–24.6 ms |
| 画出 → Mac 硬件解码完成 p50 | 83.6–84.5 ms | 68.6–69.3 ms（p95 少 13 ms） |

我这边只多一个样本，方法同 §4（Mac 屏幕上的条码，含 87 / 95 ms 的录屏底数），14:10Z，#108 + #110 装在 G100 上、
经 Rungic Link 应用（`runs/screen-latency-android-60-1410-pr110.json`，对时前后 90.9 / 90.8 ms）：
画出 → Mac 屏幕上可见 **p50 114 / p95 129 ms**（§4 的 12:56Z 那轮是 136 / 153 ms）。两轮手机温度、时间都不同，
只说明方向一致、没有变差；Mac 屏上可见的新帧仍约 44 fps（受 Mac 一侧显示和录屏所限，看不出 60 → 90 fps）。
