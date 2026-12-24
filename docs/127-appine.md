# Appine：不用 root 跑 Plasma 桌面（接入第一步）

2026-12-23。Kevin（#rungic 4b7b69df）："Appine 开发版不是有图形界面了吗，我们接入，如果需要修改 Appine 代码就修改"。[Appine](https://github.com/mthli/appine)（AGPL-3.0-or-later）是一个普通 Android 应用，里面跑 Linux 用户态：用户态内核（带二进制翻译）、自带的 Wayland 合成器（`/run/appine/wayland-0`）、ALSA 播放（走 AAudio）和 Venus Vulkan。它不需要 root，也不需要容器特权。本篇记录把 Rungic 的 Plasma 放到 Appine 上的第一步：固定的上游版本、我们的补丁、构建方法，以及在 X70（moto XT2603-1，Android 17）上测到的结果。

## 1. 上游与补丁队列

`packages/appine/recipe.json` 固定 master `db6f52ca`（tree `45888318`，版本 `1.4.0+git20261223.db6f52ca`；2026-12-24 之前是 `b364ef16`）。上游 CI run 51337720316（Android 工作流，推送 master）正是用这个提交构建的调试包：产物 sha256:14d089b9…，APK sha256 5bc76e98…。补丁放在 `debian/patches/rungic/`，用 `tools/pq.py prepare/export appine` 维护（[71](71-upstream-patch-queue.md)）。series 的顺序是 09–13、04–07、14、15、16：先打上游 PR #33，再打我们自己的，最后是还没开 PR 的上游修正 14、15、16。09–13、04–07 与 X70 上的构建 8edfe35c 相同（§6），14、15、16 是之后加的。

| 补丁 | 内容 | 状态 |
|---|---|---|
| 09-venus-dmabuf-emulation | #33 的 0f0350bc：Venus 解码器在有 AHB、没有 dma-buf 的宿主（如 Adreno）上用 AHB 模拟 `VK_EXT_external_memory_dma_buf`、`VK_KHR_external_memory_fd` 和 `VK_EXT_image_drm_format_modifier`（只给 LINEAR）。开关是安卓属性 `debug.appine.venus.dmabuf`，默认关 | Submitted（#33，未合入） |
| 10-guest-dmabuf-prime | #33 的 39f787b3：渲染节点的 PRIME、可共享的 blob、客体 dma-buf 文件和 sync file；安卓 worker 按客体给的标志建 blob，并能导入另一个上下文的 dma-buf（`GPU_IMPORT`）。同一个开关 | Submitted（#33，未合入） |
| 11-linux-dmabuf-egl-import | #33 的 5b972b54：合成器的 zwp_linux_dmabuf_v1 v4（global 16）；安卓显示把客体 dma-buf 背后的 AHB 导入成 EGLImage，每个新帧在 GPU 上拷进图层纹理，不经 CPU。同一个开关；另一个属性 `debug.appine.display.stats` 打开帧路径计数 | Submitted（#33，未合入） |
| 12-dmabuf-export-failure | #33 的 4c005961：导出的分配配不上 AHB 时，经它的 blob 把错误交给客体，不再在 vkFreeMemory 时结束整个 Venus 上下文；失败时记一行日志，写明失败的步骤 | Submitted（#33，未合入） |
| 13-dmabuf-ahb-memory-type | #33 的 cabd324b：AHB 不接受客体选的内存类型时（X70 的 BLOB AHB 只允许类型 1 和 4），改用堆和属性都相同的类型导入 | Submitted（#33，未合入） |
| 04-gui-default-on | 图形显示默认打开 | Rungic 构建专用 |
| 05-desktop-display-defaults | 用户没设置时：缩放 1.0、直接触控、沉浸式全屏 | Rungic 构建专用 |
| 06-build-identity | 包名后缀 `.rungic`，名称 "Appine (Rungic)"。我们的调试签名与上游 CI 不同，必须能并装 | Rungic 构建专用 |
| 07-alsa-capture | 录音：ALSA 采集设备 `pcmC0D0c`（16 个子流，READI/read/mmap，Linux 的开始、溢出、暂停、排空规则），安卓端每个子流开一个 AAudio 输入流（VOICE_RECOGNITION）。清单声明 RECORD_AUDIO，但应用不弹授权框：没授权时打开设备返回 EACCES，在系统设置里给麦克风权限（或 `pm grant`）后下一次打开即生效。后台录音没做 | Pending；上游 PR #30 未合入 |
| 14-drm-ioctl-size | 渲染节点的 DRM ioctl 按类型和编号找命令，参数按调用方的 `_IOC_SIZE` 和方向拷贝，与 Linux 的 `drm_ioctl` 相同：调用方的结构比内核的短，后面按 0 读；比内核的长，多出的字节不读也不写。原先只认请求号完全相同的 ioctl。Mesa 26.2 的头文件按 Linux 7.2 给 `drm_virtgpu_resource_create_blob` 加了 `blob_hints` 和 `pad2`（48 字节变 56 字节），Ubuntu 26.04 的 Mesa 26.2.4 Venus 发出的 `RESOURCE_CREATE_BLOB` 因此得到 ENOTTY，`vkCreateInstance` 报 VK_ERROR_OUT_OF_HOST_MEMORY。Venus 不设 `blob_hints`（为 0），忽略这两个字段与 7.2 之前的 Linux 相同 | Pending；上游分支 clawd20130/appine `fix/drm-ioctl-size`（21ee893d，基于 db6f52ca），PR 未开 |
| 15-blob-size-roundup | 渲染节点把 blob 的大小向上取整到整页，与 Linux 的 `virtio_gpu_vram_create` 相同：宿主的 blob、`RESOURCE_INFO` 和 mmap 的上限都用取整后的大小，调用方结构里的大小不变；0 和取整后超过 u32 的大小仍是 EINVAL。原先不是 4096 倍数的大小一律 EINVAL。Mesa 26.2 去掉了 Venus 自己按 4096 取整的代码（a929ce62），只按 `VIRTGPU_PARAM_BLOB_ALIGNMENT` 取整（d546dcb2），Appine 对这个参数答 0，所以实例环按原大小 131268 字节（192 + 128 KiB + 4）申请。X70 上只打 14 的构建 f1bb06ff，`vkCreateInstance` 仍报 VK_ERROR_OUT_OF_HOST_MEMORY（2026-12-24 02:10Z），这正是建环失败时的返回值（读代码得出，手机上没追到这次 ioctl） | Pending；上游分支 clawd20130/appine `fix/blob-size-roundup`（16516f26，基于 db6f52ca），PR 未开 |
| 16-create-blob-cmd | 渲染节点执行 `RESOURCE_CREATE_BLOB` 带的命令：`cmd_size` 须是 4 的倍数且不超过 EXECBUFFER 的上限 `MAX_COMMAND`，命令读进来后先在 0 号环上提交给上下文（不要栅栏、不带缓冲区），再建 blob，与 Linux 的 `virtio_gpu_resource_create_blob_ioctl` 相同；读不到命令是 EFAULT，`pad` 仍须为 0，`cmd_size` 为 0 时不看 `cmd`。原先 `cmd_size` 或 `cmd` 非 0 一律 EINVAL。Mesa 26.2 把等内存分配完成的 24 字节 `vkWaitRingSeqnoMESA` 放进建 blob 的请求（4e8595da），26.1.6 还是先单独发一个 EXECBUFFER。Venus 只在宿主还没执行到环上的这次分配时才带这个命令：可映射的内存在第一次 vkMapMemory 时才建 blob，带不带取决于时机；要导出的内存在 vkAllocateMemory 里紧接着就建，几乎总带（读 26.2.4 的 `vn_device_memory.c` 得出，手机上没见过） | Pending；上游分支 clawd20130/appine `fix/create-blob-cmd`（b42a4628，基于 db6f52ca），PR 未开 |

09–13 是上游 PR #33（clawd20130/appine 的 `feat/venus-dmabuf-display`，head cabd324b，基于 db6f52ca）的 5 个提交，一个提交一条补丁，改动与上游相同；补丁头写明 PR 和提交号。#33 合入后删掉 09–13，04–07 不用动。

14 是上游提交 21ee893d rebase 到 09–13 之后的版本：两者都改 `core/kernel/src/syscall/gpu.rs`，队列里的 14 还把 #33 的两个 PRIME 命令列进 `COMMANDS`，三个测试改用 #33 在 `gpu_tests.rs` 里的测试框架。#33 和这个修正谁后合入，谁就要在上游 rebase；修正合入后删掉 14。

15 是上游提交 16516f26 rebase 到 09–14 之后的版本，测试同样改用 #33 的测试框架。上游的 15 不依赖 14，但两者和 #33 都改 `gpu.rs` 的 `create` 并新建 `gpu_tests.rs`，后合入的要 rebase。修正合入后删掉 15。

16 是上游提交 b42a4628 rebase 到 09–15 之后的版本，测试同样改用 #33 的测试框架（假宿主按顺序记下提交和创建）。上游的 16 不依赖 14、15，但三者和 #33 都改 `gpu.rs` 的 `create` 并新建 `gpu_tests.rs`，后合入的要 rebase。修正合入后删掉 16。

已进上游、2026-12-24 从队列删掉的补丁（编号不再使用，04–07 不重新编号）：

| 原补丁 | 内容 | 上游 |
|---|---|---|
| 01-wp-presentation | wp_presentation v2：合成进 VSync 帧、`eglSwapBuffers` 之后发 `presented`；被顶掉或界面不可见时发 `discarded` | #27：380577fb，维护者另加修正 2e32f806（discard superseded presentation feedback accurately） |
| 02-wp-single-pixel-buffer | wp_single_pixel_buffer_manager_v1：1×1 纯色缓冲，按 viewport 缩放 | #28：6e03a293 |
| 03-pointer-constraints | zwp_pointer_constraints_v1 与 zwp_relative_pointer_manager_v1 | #29：a6e5dbc8，维护者另加修正 5b595468（tighten pointer constraint unlock, warp, and release） |
| 08-unix-so-timestamp | AF_UNIX 数据报和 seqpacket 套接字的 `SO_TIMESTAMP`/`SO_TIMESTAMPNS`，journald 因此能启动（§5） | #31：afb09da4；维护者另加文档提交 09c6a5bc |

为什么需要 01–03（现在上游已有）：KWin 6.6.6 的嵌套 Wayland 后端发现宿主缺 wp_single_pixel_buffer_manager_v1、zwp_pointer_constraints_v1 或 wp_presentation 中的任何一个，就拒绝启动（KWin `src/backends/wayland/wayland_display.cpp:252-271`）。我们的 `--android-host` 后端也先调用同一个检查（`packages/kwin/debian/patches/rungic/android-backend.patch:406-410`）。b364ef16 只广播 11 个 global，这三个都没有（X70 上用 wayland-info 测过；源码 `core/wayland/src/protocol.rs:46-102`）。KWin 要等到 `presented` 才认为一帧结束，只有帧回调不够（`wayland_output.cpp:211-231,327-333`）。

核对（2026-12-24，K8）：`tools/pq.py source appine` 在 db6f52ca 上打完 09–13、04–07（quilt 逐条打上，`--fuzz=0` 重打也没有偏移和模糊），得到的源码树与 X70 上构建 8edfe35c 的源码树相比，只差 `.agents/`（8edfe35c 没打 07 的 `.agents/` 部分）和构建产物；文件类型和可执行位也相同。

## 2. 构建

在 x86_64 上构建（Google 的 aapt2 只有 x86_64 Linux 版）。工具链与上游 CI（`.github/workflows/android.yml`）相同：Rust 1.90.0 加 aarch64-linux-android 目标、cargo-ndk、JDK 21、NDK 29.0.14206865、cmake 3.22.1、Zig 0.17.0。

```sh
python3 tools/pq.py source appine --output DIR      # 上游 + 补丁
cd DIR && scripts/fetch-rootfs && scripts/fetch-ghostty && scripts/fetch-virglrenderer
cd android && ./gradlew assembleDebug --max-workers=4   # app/build/outputs/apk/debug/app-debug.apk
```

2026-12-23 起，GitLab 对 `virglrenderer/-/archive/1.3.0/virglrenderer-1.3.0.tar.gz` 返回的是 bzip2 数据（sha256 088040d1…），`fetch-virglrenderer` 的校验因此失败。上游 CI 能过，是因为它有 actions/cache 缓存。上游固定的文件可以从标签原样重建，得到的字节完全相同（sha256 065bc56e…）：

```sh
git init -q --bare vr.git && git -C vr.git fetch -q --depth=1 https://gitlab.freedesktop.org/virgl/virglrenderer.git refs/tags/1.3.0:refs/tags/1.3.0
mkdir -p DIR/target/virglrenderer && git -C vr.git archive --format=tar --prefix=virglrenderer-1.3.0/ 1.3.0 | gzip -cn > DIR/target/virglrenderer/virglrenderer-1.3.0.tar.gz
```

K8 上，在 8G 内存上限、4 个 worker 的条件下，从零构建约 4 分钟（2026-12-23 05:14–05:18Z，未打补丁的上游版本）。

## 3. X70 上的实测（上游 CI 调试包，2026-12-23 04:2xZ）

- 合成器：wl_shm 只支持 XR24/AR24；有 wl_seat（pointer、keyboard、touch）、xdg_wm_base v6、viewporter、fractional-scale、text-input-v3。没有 linux-dmabuf 和 wl_drm。
- GPU：`/dev/dri/renderD128` 上的 Venus 能用，报出 `Virtio-GPU Venus (Adreno (TM) 829)`，Mesa 26.1.6。EGL/GL 只有 llvmpipe；gbm 报 `virtio_gpu: driver missing`；强制用 Zink 也落回 llvmpipe；`vkcube --wsi wayland` 段错误。所以 KWin 和 Qt 只能用 CPU 合成（`KWIN_COMPOSE=Q`，`QT_QUICK_BACKEND=software`）。
- 音频：声卡 "Appine Virtual Audio"，播放设备 pcmC0D0p 有 16 个子流。没有录音设备。

## 4. X70 上的运行结果（2026-12-23 05:49–06:13Z）

**第 0 步：上游 CI 调试包，不改 Appine。**
- foot 能在 Appine 窗口里出像素。
- 输入：轻点经虚拟触控板变成 wl_pointer 的 enter/button；`input text` 变成 wl_keyboard 按键（r、a、p、Shift+K）。
- 上游合成器上起嵌套 KWin，报 `kwin_wayland_backend: wp_single_pixel_buffer_manager_v1 isn't supported by the host compositor` 后退出。
- 绕道方案可以出桌面：Appine 的 rootful Xwayland（`appine-x11`，没有 glamor，走软件）→ `kwin_wayland --x11-display`（QPainter）→ plasmashell（`QT_QUICK_BACKEND=software`）。Plasma 画出了壁纸和面板（图 1）。
- 音频：`aplay -D hw:0,0` 播 48 kHz 立体声 S16，2 s 的文件用时 1.94 s。Android 一侧看到 AAudio 播放器，uid 10383，USAGE_MEDIA，48000 Hz。`arecord` 打不开设备（没有录音设备）。

**第 1 步：打上补丁的构建（`io.github.mthli.appine.rungic`，APK sha256 72c8bbab…，与上游调试包并装）。**
- 首次启动不用改设置，图形显示就是开的（补丁 04）。
- wayland-info 列出 15 个 global，新增 wp_presentation v2、wp_single_pixel_buffer_manager_v1、zwp_pointer_constraints_v1、zwp_relative_pointer_manager_v1。
- Alpine 的 KWin 6.6.6 能嵌套起来，只警告缺 xdg_toplevel_icon 和 keyboard_shortcuts_inhibit。plasmashell 跑在它上面（图 2）。
- 用我们的 KWin 6.6.6+rungic12（`kwin-wayland`、`kwin-common`、`libkwin6`、`kwin-data`，arm64 包）测 `--android-host`：
  - 环境：guest 内的 Docker 29.9.3 跑 `ubuntu:26.04`，`--network host`，`-v /run/appine:/mnt/android-wayland`，apt 安装依赖约 4.5 分钟。
  - 命令：`KWIN_COMPOSE=Q kwin_wayland --wayland-display=/mnt/android-wayland/wayland-0 --android-host` 能起来，日志只报缺 idle-inhibit（"idle inhibition stays local"）。
  - foot（图 3）和 Alpine 的 plasmashell（图 4）都能显示在它上面。KWin 的 socket 放在共享的 `/run/appine` 下，guest 里的 plasmashell 才连得上。
- CPU：
  - 启动期间 Android 的 cpuinfo 统计到 Appine 进程 26%（嵌套 KWin + Plasma）和 60%（`--android-host` 启动）；guest 里 top 显示 plasmashell 72%、kwin_wayland 40%。
  - 桌面静止时，SurfaceView 图层在 10 s 内没有新帧（`dumpsys SurfaceFlinger --latency`）。
  - 有动画时的帧时间还没测。
- 还不对的：
  - 全屏时系统会弹一次“目前处于全屏模式”提示。
  - 上游 KWin 在缩放 1.0 下面板很小；我们的 `--android-host` 按宿主输出缩放，面板大小正常。
  - Plasma 缺 `org.kde.quickcharts` 等 QML 模块，个别小部件加载失败，只是缺包。
  - 没有 Breeze 窗口装饰。

截图不进仓库（`docs/images/` 只放 README 用的图），放在 K17 的 `/var/tmp/Alice/rungic-appine/ev/shots/doc127/`：

- 图 1 第 0 步，Xwayland 里的 KWin 与 Plasma：`step0-xwayland-kwin-plasma.jpg`
- 图 2 第 1 步，嵌套 KWin 与 Plasma：`step1-kwin-nested-plasma.jpg`
- 图 3 第 1 步，`--android-host` 与 foot：`step1-android-host-foot.jpg`
- 图 4 第 1 步，`--android-host` 与 Plasma：`step1-android-host-plasma.jpg`

## 5. Rungic 自己的 Plasma Mobile 会话（X70，2026-12-23 07:29–07:42Z，软件渲染）

镜像的做法在 `packages/appine/container/`：Ubuntu 26.04 加 Rungic 2026-10-08 的 overlay，每个包取最新版，并按版本钉死。不钉的话，apt 会装上 Ubuntu 更新的 kwin 6.6.7，而不是 kwin rungic12。

**镜像**

- 在树莓派上原生 arm64 构建：`docker images` 显示 1.83 GB（X70 客体里的 Docker 29 显示 3.86 GB），zstd 压缩后 644 MB。在 .rungic 的客体里 `docker load` 用了 29 秒。
- 主要版本：kwin-wayland 4:6.6.6-0ubuntu0.1+rungic12、plasma-mobile 6.6.5+rungic9、rungic-plasma-session 0.841。
- plasma-workspace 不在 Rungic 的 overlay 里，用的是 Ubuntu 的 4:6.6.7-0ubuntu0.1。
- 应用是装了补丁 01–07 的构建（eee72f71）。

**渲染**

KWin 报告 `Compositing Type: QPainter`，plasmashell 带 `QT_QUICK_BACKEND=software`。llvmpipe 和 Venus 都没有用到：Rungic 的 Mesa 只编了 freedreno 和 zink。

**systemd 当容器的 1 号进程**（`--privileged --cgroupns=private`）

- Rungic 的单元不用改，会话就能起来：KWin `--android-host`、移动壳 `org.kde.plasma.mobileshell`、用户 systemd 状态 running（图 5）。
- 失败的只有 journald 这一组：journald、journal-flush 和两个 journal socket。
  - 原因（读代码得出；X70 这次只看到单元失败，错误码 92 是 03:08Z 那次看到的）：Appine 的 AF_UNIX 不支持 `SO_TIMESTAMP`，`core/kernel/src/net.rs` 的 `SockOpts::set` 对它返回 ENOPROTOOPT。systemd 259 的 journald 把这个当成致命错误（`journald-native.c:498-500`、`journald-syslog.c:520-522`）。
  - 后果：日志进不了 journal，会话的输出要另外重定向才看得到。
  - 补丁 08 补上了 `SO_TIMESTAMP`（现在已在上游，#31）。装了 01–08 的构建（APK sha256 fa8e2a75…）在 X70 上测过（2026-12-23 08:16:53Z）：系统状态 running，没有失败的单元，journald 在运行，`journalctl` 有 243 行，`--list-boots` 输出 2 行。`logger` 写的一条（syslog）和 `logger --journald` 写的一条（native）都带 `_SOURCE_REALTIME_TIMESTAMP`，分别比 `__REALTIME_TIMESTAMP` 早 147 µs 和 74 µs。journald 只在收到 SCM_TIMESTAMP 时写这个字段（`journald-manager.c:1156-1159`），所以时间戳确实送到了。会话照常起来（KWin `--android-host`、plasmashell）。
- 第一次启动会话失败了，原因在共享目录：
  - bindfs 以 shell 的 uid 2000 运行（`system/shared-storage`），所以充当安卓共享存储的那个目录要让 uid 2000 可写。安卓上的 /sdcard 本来就是这样。
  - 否则 `rungic-user-dirs` 的 mkdir 会失败，会话在 4 次重启后停下。
  - Appine 里 FUSE 和 bindfs 都能用。

**不用 systemd**

`appine/rap-session-nosystemd` 以 root 在容器里运行，依次准备：

- 系统总线
- 运行目录 `/run/user/1000`
- `/tmp/.X11-unix`
- 共享目录
- 会话总线
- PulseAudio

然后运行 Rungic 自己的 `desktop/session`。

- 没有用户 systemd 时，startplasma 走 Plasma 的经典启动：plasma_session 按名字启动 `kwin_wayland_wrapper --xwayland`。PATH 前面放了一个同名包装，把它换成 Rungic 的 KWin（`desktop/kwin`）。
- X70 上 Xwayland、ksmserver、kded6 和移动壳都起来了（图 6）。
- 没有 `/tmp/.X11-unix` 时 Xwayland 起不来，ksmserver 也跟着起不来，plasmashell 就一直等不到启动。这一点是在树莓派上试出来的。

**声音**

- 补丁 07 在 X70 上能录音：客体里 `arecord -D hw:0,0` 录 5 秒，同时放一段 1 kHz 的音，录音里的 1 kHz 分量从不到 1 升到约 325。
- 容器里的 PulseAudio 接 Appine 的 ALSA 卡，放音和录音都通：放 1 kHz 时同时录，1 kHz 分量约 330。
- 带 `tsched=0` 时，Appine 拒绝软件参数（ENODEV），所以 `pulse.pa` 用默认参数。
  - 原因（X70 上探测，08:13Z）：`tsched=0` 让 PulseAudio 设 `period_event=1`（`alsa-util.c:463-497`），alsa-lib 于是为这个 PCM 打开一个 PCM 类定时器（`pcm_hw.c:433-455`、`timer_hw.c` 的 `SNDRV_TIMER_IOCTL_SELECT`）。Appine 的 `/dev/snd/timer` 只实现全局系统定时器，别的定时器一律返回 ENODEV（`core/kernel/src/syscall/audio/timer.rs` 的 `check_system_timer_id`）。实测 `snd_pcm_sw_params` 在 `period_event=0` 时返回 0，`period_event=1` 时返回 -19；`snd_timer_open` 打开全局类定时器（CLASS=1）返回 0，声卡类（CLASS=2）返回 -19；PCM 类（CLASS=3）没有直接打开过，按 `check_system_timer_id` 的代码也是 ENODEV。
  - 所以这不是软件参数处理的错，而是 Appine 缺 PCM 定时器。补上要做按子流、每个周期触发、随流启动的定时器，估计 150–300 行加测试（推测），不小。默认的 tsched 能用，先不补。

**帧时间与 CPU**

测法：在主屏上做 4 次上下滑动，共 5.9 秒，读 SurfaceFlinger 对 Appine 那个 SurfaceView 层的 timestats。每种只测了一次。

| 运行 | KWin 后端 | 缩放 | 帧数 | 动画中帧间隔，均值 / 中位 / p90 | Appine 进程 CPU | 客体 plasmashell / kwin |
|---|---|---|---|---|---|---|
| systemd | `--android-host` | 3.5 | 68 | 52 / 50 / 58 ms（约 19 fps） | 164% | 178% / 45% |
| 不用 systemd | `--android-host` | 3.5 | 74 | 41 / 42 / 50 ms（约 25 fps） | 151% | 124% / 22% |
| 不用 systemd | 嵌套 | 1 | 85 | 26 / 24 / 42 ms（约 39 fps） | 104% | 93% / 9% |

- 均值和分位数去掉了两次滑动之间界面静止的间隔（250–1000 ms，每次 3–4 个）。帧数是 timestats 的 totalFrames，三次都没有丢帧。
- Appine 进程 CPU 是 5.8 秒内 `/proc/<pid>/stat` 的平均；客体两列是手势中途一次 `top` 的快照。
- 嵌套那次 KWin 没有安卓输出策略，缩放是 1，界面小得多（图 7），所以它不能和前两次直接比。
- 计时结束后又单独上滑一次，3 秒后截图，仍是主屏，应用抽屉没有停在打开状态。滑动时动的究竟是什么，没核。
- `dumpsys SurfaceFlinger --latency` 对这个层在 Android 17 上不出数据，所以改用 timestats。

截图（同一目录）：

- 图 5 systemd 下的 Rungic 移动壳（`--android-host`）：`step2-systemd-mobile-shell.jpg`
- 图 6 不用 systemd 的 Rungic 移动壳（`--android-host`）：`step2-nosystemd-mobile-shell.jpg`
- 图 7 嵌套 KWin，缩放 1：`step2-nested-mobile-shell-scale1.jpg`
- 补丁 08 之后、journald 在运行时 systemd 下的移动壳（08:17Z）：`/var/tmp/Alice/rungic-appine/ev/shots/20261223T0817Z-s3-journald-session.png`

## 6. 硬件渲染：为什么现在用不上 GPU（X70，2026-12-23 08:12:57–08:14:14Z）

证据在 K17 的 `/var/tmp/Alice/rungic-appine/ev/`：`20261223T081257Z-S3a-gpu-alsa.txt`、`20261223T081408Z-S3b-zink-nodrm.txt`，完整扩展列表 `20261223T0813Z-s3-guest-vulkaninfo.txt`（客体）和 `20261223T0813Z-s3-host-vkjson.json`（安卓 `cmd gpu vkjson`）。客体是 .rungic 里的 Alpine，Mesa 26.1.6。

- EGL 走渲染节点时到不了 Zink：`MESA_LOADER_DRIVER_OVERRIDE=zink` 时 eglinfo 报 "DRI2: failed to load driver"，退回 llvmpipe（surfaceless 和 gbm 都一样）。原因在 Mesa：`zink_drm_create_screen` 要求设备有 `VK_KHR_external_memory_fd`（`zink_screen.c:3908-3911`），这句提示用 `debug_printf`，发布版不打印。
- 不经 DRM fd 时 Zink 本身能用：`GALLIUM_DRIVER=zink eglinfo -p surfaceless` 报 `zink Vulkan 1.4(Virtio-GPU Venus (Adreno (TM) 829))`，OpenGL 4.6、GLES 3.2。
- 客体 Venus 有 151 个设备扩展，缺 `VK_KHR_external_memory_fd`、`VK_EXT_external_memory_dma_buf`、`VK_EXT_image_drm_format_modifier`。Venus 只在渲染端（Appine 的解码器）报出 dma_buf 时才给前两个（`vn_physical_device.c:1039-1049,1207-1213`）。宿主 Adreno 829 的驱动没有 dma_buf 和 drm modifier 扩展，有 `VK_KHR_external_memory_fd` 和 `VK_ANDROID_external_memory_android_hardware_buffer`。
- Rungic 镜像里没有 Venus 驱动：Rungic 的 Mesa 只编 `-Dvulkan-drivers=freedreno`（`desktop/mesa-meson-options:7`），镜像里没有 Vulkan ICD。任何 GPU 方案都要一个只给 Appine 用的 Venus ICD，不能改 LXC 版用的 Mesa。

剩下的路：

- R2，不改 Appine：客户端用 Zink 画，Mesa 的 Wayland 软件路径（wl_shm）每帧拷回 CPU。只帮 GL 客户端，KWin 仍是 QPainter。X70 上测过（2026-12-23 09:21Z，证据 `ev/20261223T092058Z-S5-r2b-gears-pty.txt`）：
  - `GALLIUM_DRIVER=zink eglinfo -p wayland` 报 `zink Vulkan 1.4(Virtio-GPU Venus (Adreno (TM) 829))`，Wayland 平台上 Zink 能起来。
  - es2gears_wayland（Appine 把窗口铺满 2780x1264）：Zink 20 秒 2350 帧（约 118 fps，稳定在 120 左右），llvmpipe 1015 帧（约 51 fps）。
  - 运行中 10.5 秒的 CPU（Android `/proc/<pid>/stat`，以一个核为 100%）：Zink 时 Appine 主进程 102%、`:venus` 9%；llvmpipe 时主进程 341%、`:venus` 0%。
  - 但 Zink 时屏幕上是黑的（运行中截图 `ev/shots/20261223T092115Z-s5-r2-zink-midrun.png`），llvmpipe 正常（`ev/shots/20261223T092140Z-s5-r2-llvmpipe-midrun.png`）。
  - 09:53Z 和 10:01Z 又查了两次（证据 `ev/20261223T095315Z-S6-r2-black-diag.txt`、`ev/20261223T100107Z-S7-r2-diag2.txt`）：
    - `MESA_VK_WSI_DEBUG=linear` 和 `noshm` 也都是黑的，截图和默认设置的逐字节相同。
    - 打开 `VN_DEBUG=result,init` 加 `MESA_LOG_LEVEL=debug`（发布版默认只打 info 级，不加这个看不到 Venus 的日志）：失败的 VkResult 只有 6 次 `vn_GetPhysicalDeviceImageFormatProperties2: VK_ERROR_FORMAT_NOT_SUPPORTED`，分配、映射、交换链、present 都没有报错。
    - 离屏渲染是对的：surfaceless 的 pbuffer 上 glClear(0.25, 0.5, 0.75, 1) 再 glReadPixels，Zink（Venus）和 llvmpipe 读回的 4096 个像素都是 (64, 128, 191, 255)。
    - 所以 GPU 执行和 Zink 自己的读回没问题，坏在 WSI 的软件 present 路径：GPU 图像先拷进 host-visible 缓冲区，再 memcpy 到 wl_shm（Mesa `wsi_common.c:3207`、`wsi_common_wayland.c:3217`）。原来猜的"解码器不给 dedicated 分配做映射"不太像：WSI 建交换链时就映射这块内存，被拒绝的话 `vn_MapMemory2` 会报错（`vn_device_memory.c:457-460`），日志里没有。具体坏在哪一步没查清（推测：GPU 写的内容没到客体映射的那份内存）。
  - 所以 R2 现在不能用。R1 做成后 Venus 走 dma-buf 的 WSI 路径，不经过这段 CPU 拷贝（推测）。
- R1，用 AHardwareBuffer 模拟 dma-buf：解码器报 dma_buf（drm modifier 只给 LINEAR），内核加 PRIME 和 dma-buf 文件，合成器加 linux-dmabuf 并把 AHardwareBuffer 导入成 EGLImage。粗估 2.5–3.5k 行（推测）。风险：Adreno 的图像要 UBWC，LINEAR 费带宽；隐式同步；两层翻译的性能没测。
  - 分四步：1 解码器模拟 dma-buf 扩展，2 内核 PRIME 和 dma-buf 文件（含 sync_file），3 合成器 linux-dmabuf，4 打包。每步都能单独合入，中间不坏东西。
  - 开关：安卓系统属性 `debug.appine.venus.dmabuf`，默认关。`adb shell setprop debug.appine.venus.dmabuf 1` 打开，设成 `0` 关闭，不用重编、不用重装、不用 root。Appine 每次启动机器时在主进程读一次，传给解码器（GPU_OPEN），以后也传给内核和合成器，所以改了要等 Appine 重启才生效；重启手机后属性清空，回到关。关的时候解码器的行为和上游 master 逐字节相同（有测试）。
  - 第 1 步已写完（上游仓库的本地提交 b68e08f8，分支 rungic/r1-decoder-dmabuf，还没推送）：只给 LINEAR，支持 6 种单平面格式和 B8G8R8A8/R8G8B8A8 的 SRGB。离线测试在 x86_64 和 arm64 上都过了，手机上还没跑。
  - 2026-12-24：第 1–3 步和两个修正已提交上游 PR #33（0f0350bc、39f787b3、5b972b54、4c005961、cabd324b，基于 db6f52ca，未合入），在我们的队列里是补丁 09–13（§1）。手机上的结果写在 cabd324b 的提交说明里（用的是 rebase 到 db6f52ca 之前的构建，没核）：开关打开时 es2gears_wayland 在 zink 下 120.1 fps，10 秒 1171 帧全部走导入；嵌套 KWin 用 zink 合成 60.2 fps，598 帧中 597 帧走导入。
  - X70 上现在装的是构建 8edfe35c（APK sha256 8edfe35c…，K8 2026-12-23 22:14Z 构建，`/mnt/data/tmp/Alice/rap-r3-run/build-apk.sh`）：源码是 cabd324b 加 04–07，07 去掉了 `.agents/` 部分，没有 01–03 和 08（已在上游）。2026-12-23 23:44Z 安装，`debug.appine.venus.dmabuf=1`；这是调试属性，重启手机后清空，回到关。

## 7. 待办与差距

- Rungic 这边：§5 的容器做法里，不用 systemd 的启动脚本、CPU 合成的 GPU 环境、接 Appine ALSA 的 `pulse.pa` 都已经有了，journald 由补丁 08（现在是上游 #31）解决。还缺：共享目录接到真正的安卓存储；应用抽屉打开时的帧时间要重测。
- Appine 这边，以后再做：硬件渲染（§6；dma-buf 模拟是 #33，补丁 09–13，开关默认关）；录音补丁 07 已在 X70 上录到声音（§5），上游 PR #30 未合入，后台录音没做；通用的宿主 socket 注册，让 `platform.sock` 和 `\0com.rungic.device.v1` 不改代码就能用（M）。
- 需要 root 的功能（锁屏、投屏、通话音频、DeviceDaemon）在 Appine 版里关闭。
- 许可证：凡是和 Appine 一起编进 APK 的 Rungic 代码，都要用与 AGPL 兼容的许可证（Kevin 定）。
