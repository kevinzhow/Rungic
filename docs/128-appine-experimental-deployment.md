# [实验性] Appine GPU 部署与运维指南

> **实验性方案（Experimental）**：本指南记录在非 root 手机上通过 [Appine](https://github.com/mthli/appine)（AGPL-3.0-or-later）运行 Rungic Plasma Mobile 的 GPU 加速部署与运维流程。该路径运行在 Appine 用户态 Linux 内核、Virtio-GPU Venus 与嵌套 KWin（`nested` 后端）之上，**当前不替代** Rungic 基于 root + LXC（`--android-host`）的正式发行路径。接入背景与第 0/1/2 步软件渲染探索见 [127-appine.md](127-appine.md)。

## 1. 适用范围与已知边界

已验证硬件：Motorola X70 Air Pro（Snapdragon 8 Elite / Adreno 829，Android 17）。

以下边界尚未验证或存在已知限制：

- **GPU 与内核页大小**：Mali、Xclipse GPU 与 16 KiB 页大小内核尚未测试，本指南的实测结论仅覆盖 Adreno 829（4 KiB 页）。
- **KWin 后端选择**：GPU 模式必须使用 `nested`（`KWin::Wayland::WaylandBackend`），不能使用 `--android-host`。`AndroidBackend` 写死 `/dev/kgsl-3d0` 与 `/mnt/android-wayland/rungic-gpu-alloc` 租约 socket，在非 software 路径下没有 GBM 回退；Appine 提供的是标准 `/dev/dri/renderD128` 与 Wayland/GBM 栈。
- **Adreno 纹理图集限制**：Adreno 829 闭源驱动（`0842.43.1`）在 Qt Quick 向 `4096x2048`（32 MiB）纹理图集批量提交子图拷贝时会触发 KGSL 内存暴涨并导致 `lowmemorykiller` 杀死 `:venus`。GPU 环境默认设置 `QSG_ATLAS_SIZE_LIMIT=0` 以规避该问题。
- **Plasma Mobile 快捷设置已知缺陷**：下拉顶部快捷设置抽屉（以及偶发应用切换回桌面）时，`raiselockscreenplugin` 会触发 `kde_lockscreen_overlay_v1: surface is already mapped` 协议错误并导致 `plasmashell` 退出。当前由容器内 `rap-plasmashell-watchdog` 在 2–3 秒内自动拉起 `/usr/bin/plasmashell --no-respawn` 缓解，根因修复留作后续跟进。
- **无 root 功能裁剪与许可证**：依赖 root 的能力（锁屏集成、Miracast 投屏、通话音频、DeviceDaemon）在 Appine 模式中保持关闭。凡与 Appine 一起编译进 APK 的代码，须符合 AGPL 兼容要求。

## 2. 架构与补丁队列（`packages/appine`）

### 2.1 上游基线与补丁清单

`packages/appine/recipe.json` 固定上游 `mthli/appine` master `db6f52ca`（tree `45888318`，版本 `1.4.0+git20261223.db6f52ca`）。早期补丁 `01–03`、`08` 已合入上游（`mthli/appine#27`、`#28`、`#29`、`#31`），已从队列移除。当前 `packages/appine/debian/patches/series` 按以下顺序维护 15 个补丁（`04–19`）：

| 补丁 | 作用 | 归类与上游状态 |
|---|---|---|
| `09-venus-dmabuf-emulation` | 在仅有 AHB 的宿主（如 Adreno）上模拟 `VK_EXT_external_memory_dma_buf`、`VK_KHR_external_memory_fd` 与 LINEAR modifier | 上游 PR 待合入：`mthli/appine#33` |
| `10-guest-dmabuf-prime` | 渲染节点 PRIME、可共享 blob、客体 dma-buf 文件与 sync file，支持跨上下文 `GPU_IMPORT` | 上游 PR 待合入：`mthli/appine#33` |
| `11-linux-dmabuf-egl-import` | 合成器 `zwp_linux_dmabuf_v1` v4，将客体 dma-buf 背后的 AHB 零拷贝导入为 `EGLImage` | 上游 PR 待合入：`mthli/appine#33` |
| `12-dmabuf-export-failure` | 导出分配不匹配 AHB 时向客体返回错误并记日志，避免终止整个 Venus 上下文 | 上游 PR 待合入：`mthli/appine#33` |
| `13-dmabuf-ahb-memory-type` | AHB 拒绝客体所选内存类型时，改用同堆同属性的兼容内存类型导入 | 上游 PR 待合入：`mthli/appine#33` |
| `04-gui-default-on` | 首次启动默认开启实验性 Wayland 图形显示 | Rungic 专用（不提交上游） |
| `05-desktop-display-defaults` | 默认直接触控与沉浸式全屏（缩放默认值随后由 `19` 改回手机 `Auto`） | Rungic 专用（不提交上游） |
| `06-build-identity` | 调试包应用 ID 后缀 `.rungic`、名称 `Appine (Rungic)`，可与上游包并装 | Rungic 专用（不提交上游） |
| `07-alsa-capture` | ALSA 录音设备 `pcmC0D0c` 经 AAudio 输入采音 | 上游已合入：`mthli/appine#30`（合入于 `db6f52ca` 之后，升级基线后可删） |
| `14-drm-ioctl-size` | 按 ioctl 编号和调用方 `_IOC_SIZE` 拷贝参数，兼容 Mesa 26.2 扩展的 `drm_virtgpu_resource_create_blob` | 上游 PR 待合入：`mthli/appine#38`（合并替代 `#34`） |
| `15-blob-size-roundup` | 渲染节点将 blob 大小向上取整到整页，匹配 Linux `virtio_gpu_vram_create` | 上游 PR 待合入：`mthli/appine#38`（合并替代 `#35`） |
| `16-create-blob-cmd` | 在创建 blob 前先执行 `RESOURCE_CREATE_BLOB` 附带命令，匹配 Linux 行为 | 上游 PR 待合入：`mthli/appine#38`（合并替代 `#36`） |
| `17-dmabuf-default-on` | 满足条件的宿主默认开启 Venus dma-buf 模拟，仅在 `debug.appine.venus.dmabuf=0` 时关闭 | 延后跟进（依赖 `#33` 的 `gpu::dmabuf_switch()`，`#33` 合入后再提交） |
| `18-android-blob-ahb-memory-types` | 探测 AHB BLOB 支持的内存类型位图，过滤不兼容的 `HOST_VISIBLE` 类型并在 `vkAllocateMemory` 前拦截 | 上游 PR 待合入：`mthli/appine#37` |
| `19-handset-display-scale` | 将默认缩放改回 `Auto`，选项扩展至 `3.5`，按手机显示策略（[85-phone-display-size-policy.md](85-phone-display-size-policy.md)）发送 `wp_fractional_scale_v1` | Rungic 专用（不提交上游） |

### 2.2 容器组件（`packages/appine/container/`）

Appine 专用组件全部隔离在 `packages/appine/`，不进入 LXC 正式发布（由 `tools/tests/test_appine_isolation.py` 守卫）：

- `Dockerfile`：多阶段构建。`venus-builder` 阶段下载 `https://archive.mesa3d.org/mesa-26.2.8.tar.xz` 并校验 SHA256 `58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf`，仅编译纯 virtio Venus ICD（`-Dvulkan-drivers=virtio -Dgallium-drivers= -Dplatforms=x11,wayland`），安装到 `/usr/local/lib/aarch64-linux-gnu/libvulkan_virtio.so` 与 `/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json`。运行阶段安装 `libgles2`、`libvulkan1` 与通过 `rungic-release.pref` 钉死版本的 Rungic 桌面包（`kwin-wayland 4:6.6.6-0ubuntu0.1+rungic12`、`plasma-mobile 6.6.5-0ubuntu0.1+rungic9`、`rungic-plasma-session 0.841`），在 `/etc/xdg/kdeglobals` 配置默认终端为 GPU 加速的 `qmlkonsole`（保留 `foot` 可用），并在构建期校验库依赖完整。
- `appine/gpu-env`、`gpu-env-gpu`、`gpu-env-sw`：统一解析 `gpu` / `sw` 模式，优先级为 `RAP_GPU_MODE` 环境变量 > `${XDG_RUNTIME_DIR:-/run/user/1000}/rap-gpu-mode` 状态文件 > `/dev/dri/renderD128` 与 Venus ICD 存在性。`gpu-env-gpu` 导出 `VK_DRIVER_FILES`、`VK_ICD_FILENAMES`、`MESA_LOADER_DRIVER_OVERRIDE=zink`、`QSG_ATLAS_SIZE_LIMIT=0`、`KWIN_COMPOSE=O2ES`、`QSG_RHI_BACKEND=opengl`，并清除 `XWAYLAND_NO_GLAMOR` 以启用 Xwayland Glamor / `zwp_linux_dmabuf_v1`。
- `appine/plasmashell`、`appine/plasmashellrc`：安装到 `/usr/local/bin/plasmashell` 与 `/etc/xdg/plasmashellrc`（`[QtQuickRendererSettings] SceneGraphBackend=vulkan`）。GPU 模式下 wrapper 仅对 `plasmashell` 清除 `QSG_RHI_BACKEND`，使 `plasmashell` 走原生 Vulkan RHI（避免 Qt Wayland EGL + Mesa Zink `kopper` 启动闪屏竞态并提升 120 Hz 帧率），同时非 systemd 模式下由 `plasmashell` fork 出的子应用（如 `kalk`、`plasma-settings`）保持 OpenGL ES（Zink）默认路径及预热着色器缓存。
- `appine/rap-gpu-probe`：显式打开 `/dev/dri/renderD128`，依次验证 `libGLESv2.so.2`、GBM 256×256 BO 分配与 dma-buf 导出、EGL GBM surfaceless GLES2 上下文，并拒绝空字符串或 `llvmpipe`/`softpipe`/`swrast` 渲染器。
- `appine/rap-display-scale`：读取 `/mnt/android-wayland/android-display.ini` 与可选 `RAP_DISPLAY_SCALE`，计算手机缩放系数及逻辑初始宽高（X70 上为 `361x794 @ 3.5` 或 `794x361 @ 3.5`），防止 `WaylandBackend::createOutputs` 将物理像素再乘以 `--scale` 造成超大缓冲分配。
- `appine/rap-plasmashell-watchdog`：监控非 systemd 会话中的 `plasmashell`。识别容器 PID 1（`sleep infinity`）下未回收的僵尸进程，等待 KWin D-Bus `supportInformation` 报出 `Number of Screens: [1-9]`，在 GPU 模式下清除残留的 `SceneGraphBackend=software`，经 `/usr/local/bin/plasmashell --no-respawn` 拉起（保留特权 Wayland 接口并继续使用 Vulkan RHI），并在连续 5 次 10 秒内快速退出后带指数退避停止。
- `appine/rap-session-nosystemd`：初始化系统 D-Bus、`/run/user/1000`、`/tmp/.X11-unix`、共享目录与 PulseAudio（`appine/pulse.pa`）；执行 2 秒超时的 `rap-gpu-probe` 写入 `rap-gpu-mode`；生成首次 GPU 崩溃时自动切回 `sw` 的 `/usr/local/bin/kwin_wayland_wrapper`；跨 `setpriv --reset-env` 透传 `TZ`、`RAP_GPU_MODE` 与 `RAP_DISPLAY_SCALE`。

## 3. 端到端构建与部署流程

### 3.1 构建并安装 `.rungic` 调试 APK

在 x86_64 Linux 主机上构建（Android `aapt2` 仅提供 x86_64 版本），工具链与上游 `.github/workflows/android.yml` 一致（Rust 1.90.0 + `aarch64-linux-android`、`cargo-ndk`、JDK 21、Android NDK 29+、`cmake` 3.22+、Zig 0.17.0）：

1. 校验补丁队列并展开打好补丁的源码树：

   ```sh
   python3 tools/pq.py lint appine
   python3 tools/pq.py source appine --output <APPINE_SRC_DIR>
   ```

2. 获取上游构建依赖：

   ```sh
   cd <APPINE_SRC_DIR>
   scripts/fetch-rootfs
   scripts/fetch-ghostty
   scripts/fetch-virglrenderer
   ```

   如果 GitLab 对 `virglrenderer-1.3.0.tar.gz` 返回校验失败，按 [127-appine.md](127-appine.md) 第 2 节从上游 `1.3.0` 标签重建完全一致的归档后再继续。

3. 编译 arm64-v8a 调试包并安装到手机：

   ```sh
   cd <APPINE_SRC_DIR>/android
   ./gradlew assembleDebug --max-workers=4
   adb -s <SERIAL> install -r app/build/outputs/apk/debug/app-debug.apk
   ```

   安装后的包名为 `io.github.mthli.appine.rungic`。如需重置旧版本遗留的缩放偏好（让补丁 19 的 `Auto` 生效），确认应用的 `shared_prefs/settings.xml` 中没有手动锁定的 `display_scale` 键值。

### 3.2 构建原生 arm64 容器镜像并导入客体

容器镜像必须在原生 `aarch64` 主机上构建，再通过流式 `docker load` 导入手机客体内的 `dockerd`，避免在客体根目录留下临时压缩包：

1. 准备 Rungic overlay 本地仓库子集（放在构建上下文的 `repo/` 目录）：

   ```sh
   python3 packages/appine/container/appine/pick-overlay.py <RUNGIC_APT_REPO> packages/appine/container/repo
   ```

2. 在 arm64 主机构建并导出镜像（保留上一版本标签以便回退）：

   ```sh
   docker build -t rap/rungic-plasma:<TAG> packages/appine/container/
   docker save rap/rungic-plasma:<TAG> | gzip -c > rap-rungic-plasma-<TAG>.tar.gz
   ```

3. 启动手机上的 Appine，经 ADB 端口转发连入客体 SSH，启动 `dockerd` 并流式加载镜像：

   ```sh
   adb -s <SERIAL> forward tcp:12232 tcp:2222
   ssh -p 12232 root@127.0.0.1 'pgrep -x dockerd >/dev/null || setsid nohup dockerd >/tmp/rungic-dockerd.log 2>&1 </dev/null &'
   gzip -dc rap-rungic-plasma-<TAG>.tar.gz | ssh -p 12232 root@127.0.0.1 'docker load'
   ```

### 3.3 启动与配置 `rungic-desktop`

先写入物理分辨率文件 `/run/appine/android-display.ini`（供 `rap-display-scale` 计算初始逻辑尺寸），再以 `nested` 模式启动容器：

```sh
# 在手机客体内执行（将 <PHYS_W> / <PHYS_H> 替换为 `adb shell wm size` 读到的物理宽高，例如 X70 为 1264 / 2780）
[ -f /run/appine/android-display.ini ] || printf 'width=%s\nheight=%s\n' <PHYS_W> <PHYS_H> > /run/appine/android-display.ini
mkdir -p /root/rap-shared

docker rm -f rungic-desktop 2>/dev/null || true
docker run -d --name rungic-desktop --privileged --tmpfs /run --network host \
  -e TZ=Asia/Shanghai \
  -v /run/appine:/mnt/android-wayland \
  -v /root/rap-shared:/mnt/android-shared \
  rap/rungic-plasma:<TAG> \
  sh -c '/usr/local/libexec/rap-session-nosystemd nested > /var/log/rap-launch.log 2>&1 & exec sleep infinity'
```

常用运行时开关：

- **强制软件或 GPU 模式**：在 `docker run` 中传入 `-e RAP_GPU_MODE=sw` 或 `-e RAP_GPU_MODE=gpu`（不传时由 `rap-gpu-probe` 自动探测，失败自动回退 `sw`）。
- **覆盖初始缩放**：传入 `-e RAP_DISPLAY_SCALE=3.0`（范围 `1.0`–`4.0`；运行期实际缩放仍由 Appine 宿主 `wp_fractional_scale_v1` 决定，可在悬浮工具栏调整）。
- **紧急关闭 Venus dma-buf 模拟**：无需重编 APK 或容器，在宿主机执行：

  ```sh
  adb -s <SERIAL> shell setprop debug.appine.venus.dmabuf 0
  ```

  重启 Appine 应用后即关闭 dma-buf 模拟并回退到软件渲染路径；清除属性或重启手机后恢复默认开启（补丁 17）。

## 4. 部署后验证与排障清单

### 4.1 验证清单

1. **GPU 探针与启动模式**：

   ```sh
   docker exec rungic-desktop cat /run/user/1000/rap-gpu-mode
   docker exec rungic-desktop cat /var/log/rap-session/launcher.log
   ```

   预期输出：`rap-gpu-mode` 为 `gpu`；`launcher.log` 包含 `rap-gpu-probe: ok renderer=zink Vulkan 1.4(Virtio-GPU Venus (...))` 与 `KWin backend nested`。

2. **KWin 渲染器与 3.5x 缩放**：

   ```sh
   docker exec -u 1000 rungic-desktop env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
     dbus-send --session --print-reply --dest=org.kde.KWin /KWin org.kde.KWin.supportInformation \
     | grep -E 'Number of Screens:|Geometry:|Scale:|Compositing Type:|OpenGL renderer string:'
   ```

   预期输出：`Number of Screens: 1`、`Scale: 3.5`（X70 竖屏 `Geometry: 0,0,361x757`、横屏 `0,0,757x361`）、`Compositing Type: OpenGL ES 2.0`、`OpenGL renderer string: zink Vulkan 1.4(Virtio-GPU Venus (Adreno (TM) 829) ...)`。

3. **Appine 零拷贝帧路径与内存稳定性**：

   ```sh
   adb -s <SERIAL> shell setprop debug.appine.display.stats 1
   adb -s <SERIAL> logcat -d -s appine-display lowmemorykiller | tail -n 30
   adb -s <SERIAL> shell dumpsys meminfo io.github.mthli.appine.rungic:venus | head -n 25
   ```

   预期输出：`appine-display` 统计中 `import` 占比接近 100%、`copy=0`、`import_failures=0`；`lowmemorykiller` 无杀 `:venus` 记录；`:venus` PSS 稳定在数百 MiB 级别（X70 实测约 234–253 MiB）。

4. **锁屏/解锁与 watchdog 存活**：

   锁屏 4 秒后解锁，确认画面直接恢复且无黑屏，容器内 `kwin_wayland`、`plasmashell` 与 `rap-plasmashell-watchdog` 均处于运行状态。

### 4.2 常见问题与快速回退

- **启动退回软件模式（`rap-gpu-mode` 为 `sw`）**：先读 `/var/log/rap-session/launcher.log` 查看 `rap-gpu-probe` 失败步骤（例如 `/dev/dri/renderD128` 缺失或 `debug.appine.venus.dmabuf=0`）；若探针通过但首次 `kwin_wayland` 非零退出，`kwin_wayland_wrapper` 会记录回退日志并自动切到 `sw`，此时查看 `/var/log/rap-session/session.log`。
- **界面仍为 1.0x 极小字号**：检查 Appine 悬浮工具栏是否显示 `自动`（Auto），并确认已安装包含补丁 19 的 APK 且 `shared_prefs/settings.xml` 中没有残留手动 `display_scale=1.0`。
- **快捷设置下拉后短暂黑屏**：查看 `/var/log/rap-session/session.log` 是否出现 `kde_lockscreen_overlay_v1: surface is already mapped`；正常情况下 `rap-plasmashell-watchdog` 会在 2–3 秒内自动拉起 `plasmashell`。
- **即时软件回退**：用 `-e RAP_GPU_MODE=sw` 重建 `rungic-desktop` 容器，或执行 `adb shell setprop debug.appine.venus.dmabuf 0` 后重启 Appine。
- **镜像版本回退**：保留旧镜像标签，执行 `docker rm -f rungic-desktop` 后用上一稳定标签重新 `docker run` 即可，无需重装 APK。

## 5. X70 实测数据

### 5.1 成对软件 vs GPU 基准（Round 6，成对 `n=2`）

测试条件：Motorola X70 Air Pro（Adreno 829，Android 17），`nested` KWin，`scale=1`，`2780x1264`，25 秒稳定后执行 5.8 秒四次滑动负载；2 组干净交替对照（`plasma-sw` / `plasma-gpu` 各 2 次，外加 1 次带 1 秒内存采样的 GPU 验证），启用 `QSG_ATLAS_SIZE_LIMIT=0`，手势窗口内不执行 `dumpsys` 或轮询。该组数据为 `n=2` 成对测量，未覆盖更长交互负载或 5 组以上采样。

| 指标 | `plasma-sw`（2 次范围） | `plasma-gpu`（2 次范围） | 变化（`sw` 到 `gpu`） |
|---|---|---|---|
| KWin / Qt Quick 后端 | `QPainter` / `software` | `OpenGL ES 2.0` / `OpenGL 4.6`（Zink/Venus） | 软件切至 GPU |
| 活跃帧间隔均值（`< 150 ms`） | `22.4`–`24.7 ms`（`40.4`–`44.6 fps`） | `17.1`–`17.9 ms`（`55.9`–`58.5 fps`） | `-20%` 至 `-31%` |
| 活跃帧 `p50` / `p99` | `24 ms` / `42`–`58 ms` | `16 ms` / `33 ms` | 贴近 60 Hz 垂直同步上限 |
| 活跃帧 `> 33 ms` 卡顿帧 | `5`–`10` 帧（`4.9%`–`10.5%`） | `1` 帧（`0.7%`–`0.8%`） | `-80%` 至 `-90%` |
| Appine 零拷贝导入（`import` / 总帧） | `0 / 708`、`0 / 583`（`0%`） | `742 / 743`、`456 / 457`（`99.8%`） | `copy=0`，`import_failures=0`，免拷贝 `7.66`–`10.56 GB` |
| 宿主 Appine 总 CPU（主进程 + `:venus`） | `105%`–`110%` | `55%`–`57%` | `-48%` |
| 客体 `plasmashell` CPU | `91%`–`98%` | `16%` | `-83%` |
| 宿主 GPU 内存（未设 vs 设置 `QSG_ATLAS_SIZE_LIMIT=0`） | 无图集暴涨 | `11,171 MiB` 降至 `827 MiB`（验证运行） | 降低 `13.5x`，`0` 次 `lmkd` 杀进程 |

### 5.2 3.5x 手机缩放与默认开启 dma-buf 实测（Step 2b，单次运行）

测试条件：X70 升级至含补丁 14–19 的 `.rungic` APK 与新容器镜像，`getprop debug.appine.venus.dmabuf` 为空（验证补丁 17 默认开启），原生竖屏 `1264x2780`（有效区 `1264x2650`，`Scale: 3.5`，`Geometry: 0,0,361x757`），连续执行 3 段交互录屏（Folio 抽屉与设置滚动、计算器点按 `7×6+8=50`、Foot 终端核验）。该组遥测为**单次交互运行**且伴随并发 H.264 `screenrecord` 编码，不与 5.1 节的无录屏成对基准直接混比：

- **默认 dma-buf 零拷贝**：录屏窗口 12 个采样区间共 `1,345` 帧，其中 `1,344` 帧走零拷贝导入（`99.93%`）、`1` 帧 mixed（仅上传 4 字节）、`0` 帧 copy、`0` 次导入失败，避免 `17.27 GiB` 像素上传。
- **SurfaceFlinger BLAST 图层帧时序**：`totalFrames=1,119`，`droppedFrames=0`，`jankyFrames=0`；活跃动画帧（`<= 100 ms`，`n=1,081`）均值 `17.28 ms`（`57.9 fps`），`p50 11 ms`，`p90 22 ms`，`p99 58 ms`。
- **内存与稳定性**：22 分钟完整会话内 Appine 主进程与 `:venus` PID 均未重启，`0` 次 `lmkd` 杀进程；录屏结束后 `:venus` PSS 为 `245.0 MiB`（Graphics `181,385 KB`），系统 `MemAvailable` 为 `8,149.0 MiB`。
- **触控与恢复**：3.5x 下首次点按即可准确命中设置入口与计算器按键；4 秒锁屏/解锁后桌面无黑屏直接恢复；下拉快捷设置触发 `kde_lockscreen_overlay_v1` 错误时，`rap-plasmashell-watchdog` 在 2–3 秒内自动拉起 `plasmashell`。
