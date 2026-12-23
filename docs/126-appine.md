# Appine：不用 root 跑 Plasma 桌面（接入第一步）

2026-12-23。Kevin（#rungic 4b7b69df）："Appine 开发版不是有图形界面了吗，我们接入，如果需要修改 Appine 代码就修改"。[Appine](https://github.com/mthli/appine)（AGPL-3.0-or-later）是一个普通 Android 应用，里面跑 Linux 用户态：用户态内核（带二进制翻译）、自带的 Wayland 合成器（`/run/appine/wayland-0`）、ALSA 播放（走 AAudio）和 Venus Vulkan。它不需要 root，也不需要容器特权。本篇记录把 Rungic 的 Plasma 放到 Appine 上的第一步：固定的上游版本、我们的补丁、构建方法，以及在 X70（moto XT2603-1，Android 17）上测到的结果。

## 1. 上游与补丁队列

`packages/appine/recipe.json` 固定 master `b364ef16`（tree `6c469f14`）。上游 CI run 51096180809 正是用这个提交构建的调试包：产物 sha256:39dfdac8…，APK sha256 fe570eb6…。补丁放在 `debian/patches/rungic/`，用 `tools/pq.py prepare/export appine` 维护（[71](71-upstream-patch-queue.md)）：

| 补丁 | 内容 | 状态 |
|---|---|---|
| 01-wp-presentation | wp_presentation v2。合成进 VSync 帧、`eglSwapBuffers` 之后发 `presented`（宿主 CLOCK_MONOTONIC）；内容被新提交顶掉、Surface 不在或界面不可见时发 `discarded` | Pending（可以送上游） |
| 02-wp-single-pixel-buffer | wp_single_pixel_buffer_manager_v1：1×1 纯色缓冲，按 viewport 缩放画成色块 | Pending |
| 03-pointer-constraints | zwp_pointer_constraints_v1（锁定/限制及其生命周期）与 zwp_relative_pointer_manager_v1 | Pending |
| 04-gui-default-on | 图形显示默认打开 | Rungic 构建专用 |
| 05-desktop-display-defaults | 用户没设置时：缩放 1.0、直接触控、沉浸式全屏 | Rungic 构建专用 |
| 06-build-identity | 包名后缀 `.rungic`，名称 "Appine (Rungic)"。我们的调试签名与上游 CI 不同，必须能并装 | Rungic 构建专用 |
| 07-alsa-capture | 录音：ALSA 采集设备 `pcmC0D0c`（16 个子流，READI/read/mmap，Linux 的开始、溢出、暂停、排空规则），安卓端每个子流开一个 AAudio 输入流（VOICE_RECOGNITION）。清单声明 RECORD_AUDIO，但应用不弹授权框：没授权时打开设备返回 EACCES，在系统设置里给麦克风权限（或 `pm grant`）后下一次打开即生效。后台录音没做 | Pending（可以送上游） |

为什么要补 01–03：KWin 6.6.6 的嵌套 Wayland 后端发现宿主缺 wp_single_pixel_buffer_manager_v1、zwp_pointer_constraints_v1 或 wp_presentation 中的任何一个，就拒绝启动（KWin `src/backends/wayland/wayland_display.cpp:252-271`）。我们的 `--android-host` 后端也先调用同一个检查（`packages/kwin/debian/patches/rungic/android-backend.patch:406-410`）。上游 master 只广播 11 个 global，这三个都没有（X70 上用 wayland-info 测过；源码 `core/wayland/src/protocol.rs:46-102`）。KWin 要等到 `presented` 才认为一帧结束，只有帧回调不够（`wayland_output.cpp:211-231,327-333`）。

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

![图 1 第 0 步：Xwayland 里的 KWin 与 Plasma](images/126/step0-xwayland-kwin-plasma.jpg)
![图 2 第 1 步：嵌套 KWin 与 Plasma](images/126/step1-kwin-nested-plasma.jpg)
![图 3 第 1 步：--android-host 与 foot](images/126/step1-android-host-foot.jpg)
![图 4 第 1 步：--android-host 与 Plasma](images/126/step1-android-host-plasma.jpg)

## 5. 待办与差距

- Rungic 这边：写一个不靠 systemd 的会话启动脚本（`desktop/session` 依赖 `systemctl --user`，Appine 不跑 systemd）；GPU 环境用 CPU 合成；PulseAudio 改接 Appine 的 ALSA（`module-alsa-sink`），不再走 Termux 隧道。
- Appine 这边，以后再做：dmabuf/PRIME 与客体 GL（L）；录音已有补丁 07，还没上真机；通用的宿主 socket 注册，让 `platform.sock` 和 `\0com.rungic.device.v1` 不改代码就能用（M）。
- 需要 root 的功能（锁屏、投屏、通话音频、DeviceDaemon）在 Appine 版里关闭。
- 许可证：凡是和 Appine 一起编进 APK 的 Rungic 代码，都要用与 AGPL 兼容的许可证（Kevin 定）。
