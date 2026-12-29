# Rungic Link：Rungic 这边

Rungic Link（电脑和手机配对后，在电脑上看和发短信、接打电话、打开手机的远程桌面）在自己的仓库
[kevinzhow/rungic-link](https://github.com/kevinzhow/rungic-link)：协议 v1、手机网关 `rungic-link`、电脑端应用、推送中继和它们的测试都在那边，
协议与实现的记录（本篇原来的内容，含“通话延迟”的实测）见那边的 [docs/123](https://github.com/kevinzhow/rungic-link/blob/main/docs/123-rungic-link.md)。

本篇只记 Rungic 这边：网关怎样装进系统、它用到哪些 Rungic 部件，以及 SwiftWire 组网入站 `rungic-link-mesh`。

## 网关的安装

- `packages/rungic-link/recipe.json` 固定 rungic-link 的一个提交，按整个提交的树哈希核对，取出时去掉用不到的 `app/`、`helper/`、
  `relay/` 等（`exclude`；和 rungic-cua 取上游的做法相同，见 [71](71-upstream-patch-queue.md)）。Rungic 用的 rungic-link 代码都从
  这一处来：镜像里的网关、Rungic APK 里的安卓服务（`services/`）、Linux 这边的客户端（`gateway/platform/`）。本仓库不留副本。
- rungic-agent-screen 把它列为 `upstream`，`build.sh` 用它的 `install.sh` 装到 `/usr`：`bin/rungic-link`、
  `bin/rungic-link-client`、`lib/rungic-link/rungic_link/*.py`、用户单元 `lib/systemd/user/rungic-link.service`
  （不启用：配对电脑要用户自己打开）。装到的位置和拆分前由 `agent/workspace/CMakeLists.txt` 装的相同。网关先用自己带的
  `lib/rungic-link/platform/`（平台桥的传输、本机服务的客户端、通话音频），不再用别的包装的同名文件；同一个提交，内容相同。
- 升级：rungic-link 合并后，把 recipe 的 `commit` 和 `tree`（`git rev-parse <提交>^{tree}`）换成新的。APK、
  rungic-plasma-bridges、rungic-agent-screen、rungic-voice-agent 一起跟着换（三个包都把它列为 `upstream`，固定的提交变了就重编）。
- 源码第一次要联网取，之后在 `.work/sources/rungic-link`，断网也能编。测试和工具用 `tools/pq.py pinned rungic-link` 取到解开的目录。
- 同时改两边时：先在 rungic-link 合并，再在这里换提交。

## 网关用到的 Rungic 部件

“源码”一列写 rungic-link 的，在 [kevinzhow/rungic-link](https://github.com/kevinzhow/rungic-link) 里，按固定的提交编进 Rungic 的包和 APK；
其余在本仓库。

| 部件 | 源码 | 装在 |
| --- | --- | --- |
| 平台桥的传输 `rungic_platform_transport` | rungic-link `gateway/platform/` | rungic-plasma-bridges，Python 的 dist-packages（给系统里的其他服务）；网关自己那份在 `/usr/lib/rungic-link/platform` |
| 不 root 的手机上的本机服务的客户端 `rungic_services`（[126](126-nonroot-services.md)） | rungic-link `gateway/platform/` | 同上 |
| 短信、电话、设备状态、NSD、文件：AndroidSmsBridge、CallDaemon、InCallBridge、AndroidNsdBridge、DeviceDaemon、SharedFiles | rungic-link `services/`；InCallBridge、AndroidNsdBridge 在 `android/` | Rungic APK |
| 通话音频 `cellular_audio` | rungic-link `gateway/platform/` | `/usr/lib/rungic-voice-agent`；网关自己那份在 `/usr/lib/rungic-link/platform` |
| 远程桌面 `rungic-remote` | `agent/workspace/rungic-remote` | `/usr/bin` |
| Android 屏的 Host `rungic-android-host`（[124](124-android-screen.md)） | rungic-link `gateway/platform/`；用户单元在 `agent/workspace/` | `/usr/libexec`，用户单元 |
| 局域网的端口转发（pasta，[116](116-own-network.md)） | `shared/platform/own-network.py` | `/usr/libexec/rungic-own-network` |

反过来，Agent 应用的“连接电脑”页（`agent/assistant/app/qml/LinkPairPage.qml`、`LinkComputerPage.qml`、`link.js`，语音服务里的 Link* 方法，测试 `tools/tests/test_link_pair_page.py`）用装好的网关的 `rungic_link/pairing_page.py`（`/usr/lib/rungic-link`）。

网关端口的规则只有一份，是网关的 `config_port`（1024–65535，没写时 47390）。`rungic-own-network` 的 `link_port`
守同一规则，只是读不了或不合规时用 47390；rungic-link 的网关测试在 `RUNGIC_SRC` 下核对两边一致。

## SwiftWire 组网入站：rungic-link-mesh

- SwiftWire 组网入站由 Rungic 自带的小服务 `rungic-link-mesh` 负责，不改 SwiftWire 自己的服务文件（不属于本仓库，重启它会断掉经它出网的服务）。它按网关配置读端口，按设备实际情况三选一，Agent 重启后重新判断：
  1. Agent 在容器内、套着自己的一层 pasta 网络（12-20 的 G100）：这层里有组网网卡 sw0（“no capture”只表示不接管全部流量）。服务进入 Agent 进程的网络命名空间，在 sw0 的地址上监听网关端口，原样转到 `10.0.2.2:<端口>`（这层 pasta 把它映射到容器）。这层对外可达的只有组网网卡，效果等同只对组网开放。12-20 实测：从 K17 经组网连入这层里的临时监听成功；这层经 `10.0.2.2` 能连到容器。
  2. Agent 直接在容器网络里有组网网卡：无需转发。
  3. SwiftWire 是安卓 VPN 应用：走局域网那层 pasta 的端口转发；该 VPN 应用是否把入站连接交给系统待实测。
  Linux Agent 没有 `expose`，也不需要。验收至少覆盖 G100 与 G100 S 两台设备（#rungic:#108）。

`agent/workspace/rungic-link-mesh`（装为 `/usr/libexec/rungic-link-mesh`），系统服务 `rungic-link-mesh.service`（root，默认不启用；随 rungic-agent-screen 由同一个 CMake 安装）。每 2 秒看一次：

- 找 Agent：`/proc/*/comm` 或 argv[0] 为 `swiftwire-agent` 的进程；有几个时取命名空间里有 sw0 的。用 `/proc/<pid>/net/dev`、`/proc/<pid>/net/route` 读它那个命名空间，不必进入。
- 判断（§3 的三种情况）：
  1. Agent 的网络命名空间不是容器的、里面有 sw0：**转发**。目标地址取该命名空间里不经 sw0 的默认路由的网关；pasta 默认把网关地址映射到宿主（容器）的回环。独立网络下是 10.0.2.2；共享网络下是安卓 Wi-Fi 的网关地址。没有这样的路由时用常量 `PASTA_GATEWAY = 10.0.2.2`。
  2. Agent 在容器的命名空间、有 sw0：不转发。独立网络下网关监听全部地址，组网直接可达；共享网络下网关只听回环，组网不可达，不支持。
  3. 没有 Agent：不转发，记一行。SwiftWire 是安卓 VPN 应用时走局域网那层 pasta；该 VPN 是否把入站交给系统仍待实测。
  - Agent 还没有 sw0：等。
- 转发进程：服务在 fork 与 exec 之间 `setns` 进入 Agent 的网络命名空间（先核对打开的命名空间就是刚看到的那个，防 PID 被复用），在那里只监听 sw0 自己的地址（IPv4 和非链路本地的 IPv6；每 2 秒重看，地址变了就跟上，端口暂时被占就再试），每条连接原样转到 `<目标>:<端口>`（同网关的 `relay`，原样双向转发），开始监听后降为 nobody。TLS 两端不变，转发不读内容。
  不监听全部地址（`0.0.0.0`）：47390 在系统的临时端口范围里，Agent 自己的对外连接碰巧分到它时，`0.0.0.0` 就绑不上，组网入站一直不通，直到那条连接断开（2026-12-29 G100 重启后就是这样）。容器里 `/proc/sys` 只读，不能用 `ip_local_reserved_ports` 预留。
- 只在网关已在容器里监听该端口时转发（读 `/proc/self/net/tcp`、`tcp6`）。万一 Agent 那层 pasta 开着 `-t auto`（把该命名空间里监听的端口反向转回容器），端口这时已被网关占住，不会被抢。
- Agent 重启（新 PID 或新命名空间）、目标或端口改变：换掉转发进程。转发进程自己退出：30 秒后再试。
- `rungic-link-mesh check`（root）打印一次判断：JSON 的 `kind`（relay/direct/absent/waiting）、`pid`、`netns`、`target`、`port`、`gatewayListening`。
- 组网进来的连接在网关看来都来自 127.0.0.1，配对失败的锁定（rungic-link 的 [docs/123](https://github.com/kevinzhow/rungic-link/blob/main/docs/123-rungic-link.md) §4）对所有组网来源共用一个计数。

### 启用与测试

- `sudo systemctl enable --now rungic-link-mesh.service`。改网关端口后 2 秒内跟上。
- `tools/tests/test_rungic_link_mesh.py`：用假的 `/proc` 判断三种情况和目标地址；服务跟随 Agent 重启、端口变化、
  网关不在，转发进程自行退出后 30 秒再试；转发原样传 300 KB 随机字节，后端不在时关闭该连接；对外连接占着网关端口时仍能监听；跟随组网地址变化；命名空间对不上时不进入；
  安装方式与默认不启用。
- `tools/tests/test_rungic_link_pin.py`：在固定的提交上跑 rungic-link 自己的安卓服务测试（`services/test.sh`）和 Android 屏的 Host、
  本机服务的客户端、通话音频、`rungic-gateway` 的测试；核对三个包装的就是固定的那些文件，本仓库没有它们的副本。

```sh
.work/venv/bin/python -m pytest -q -p no:cacheprovider tools/tests/test_rungic_link_mesh.py tools/tests/test_rungic_link_pin.py tools/tests/test_own_network.py
```

### 实机验收（未做）

- G100：`rungic-link-mesh check` 为 `relay`，`target` 为 10.0.2.2；启用服务后从另一台组网机器
  `rungic-link-client info <G100 组网地址>`；重启 SwiftWire Agent 后服务日志换到新 PID，仍可连；核对 Agent 那层
  pasta 的参数里有没有 `-t auto`。G100 S 上再看一遍判断结果（#rungic:#108）。
