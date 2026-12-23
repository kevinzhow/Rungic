# Plasma容器内的rootless Docker：试验记录与打包方案

2026-09-28，G100 S（XT2537-4）上的Plasma LXC容器（Ubuntu 26.04），内核即整包所用GKI配置（见末节“整包内核对 Docker 的支持”）。目的：用Ubuntu软件包在Linux侧提供Docker，取代原19篇Android侧的独立Alpine运行时（约340MB，未进整包；已于2026-09-29删除，19篇随后删除，见git历史）。“已核实”为本机实测。

## 结论

- 容器内**rootful Docker不可用**：Plasma容器与Android共用网络命名空间，并去掉了`net_admin`/`net_raw`（`plasma/plasma.config`）。容器即使`--network none`也要在自己的netns里把`lo`拉起、写网络sysctl，host网络在沙箱初始化时同样被拒（`failed to create default sandbox`、`error during container init: operation not permitted`）。
- **rootless Docker可用**：进程在自建的user namespace中拥有完整能力（仅限其中），能在自己的netns里拉起`lo`、建bridge与veth；overlayfs在userns中于ext4上读写正常。不必把`net_admin`还给整个容器，也不碰Android网络。
- 实测（Docker 29.1.3、containerd 2.2.2、Compose 2.40.3、rootlesskit 2.0.2、slirp4netns 1.3.3，均为Ubuntu包）：`hello-world`；镜像已有目录写入；bridge网络出网；`-p 18080:80`在容器内与Android的`127.0.0.1:18080`均可访问；Compose自定义网络内按服务名互访（内置DNS 127.0.0.11）——全部通过。
- **不支持单容器资源限制**：Android把memory/cpu/cpuset/blkio放在cgroup v1，cgroup v2没有控制器，Docker的`--memory`等不生效（`No memory limit support`）。Docker整体仍受Plasma容器的内存上限约束。原19篇的Android侧Docker同样受此布局限制（推断）。

## 需要的环境条件（试验中逐一核实）

| 条件 | 原因 | 试验中的做法 | 打包时的做法 |
|---|---|---|---|
| `/dev/net/tun` | slirp4netns/pasta的用户态网络需要TUN；容器设备白名单没有`c 10:200` | `lxc-cgroup -n plasma devices.allow "c 10:200 rwm"`，容器内`mknod /dev/net/tun c 10 200` | `plasma.config`加`devices.allow`与绑定Android的`/dev/tun`。在Android网络中建TUN接口仍需`net_admin`，容器做不到，只能用于自建netns |
| 完整可见的proc/sysfs | Plasma容器是`proc:mixed sys:ro`，嵌套命名空间挂新proc需要一个未被覆盖的实例（LXC nesting的做法） | 容器root挂`/dev/.lxc/proc`、`/dev/.lxc/sys` | `plasma.config`的`lxc.mount.entry`（同LXC `nesting.conf`）。这两个路径上的proc/sys可写，是嵌套的代价，普通程序不写这里 |
| 可写的`/proc/sys/net`（仅rootless Docker自己） | Docker要在容器netns里写`disable_ipv6`等；容器的`/proc/sys`只读 | 只在rootlesskit子进程的mount namespace里`mount --bind /dev/.lxc/proc/sys/net /proc/sys/net` | 服务启动后自动执行 |
| iptables（legacy） | 内核无nftables；Ubuntu默认`iptables-nft` | `update-alternatives`切到`iptables-legacy` | 包的postinst |
| `"iptables": false`＋自加MASQUERADE | 内核缺`xt_addrtype`，Docker的NAT跳转规则失败（原19篇同） | 在rootless netns内`iptables -t nat -A POSTROUTING -s 172.16.0.0/12 ! -o docker0 -j MASQUERADE`（`XTABLES_LOCKFILE`指向`$XDG_RUNTIME_DIR`） | 服务启动后自动执行；端口发布走`docker-proxy`，内置DNS仍可用 |
| slirp4netns＋builtin端口驱动 | pasta在rootlesskit中为实验性，且只能配implicit端口驱动；implicit下端口不可达 | `DOCKERD_ROOTLESS_ROOTLESSKIT_NET=slirp4netns`、`…PORT_DRIVER=builtin` | user unit的drop-in |
| 数据目录在ext4 | `/home`是Android的f2fs（`/data`），overlayfs不接受 | `data-root=/var/lib/rungic-docker/<用户>` | 同左，由root预建并归该用户 |
| subuid/subgid | rootless需要从属UID/GID段 | `usermod --add-subuids 165536-231071 …` | 账户创建（`plasma/account`）时分配 |
| 不用`--pidns` | rootlesskit加`--pidns`后，runc用`busctl --user status`判定rootless失败，转去系统systemd被拒 | 不加 | 不加 |
| user unit | `dockerd-rootless-setuptool.sh`把内置的`ip_tables`误判为缺失，其`--skip-iptables`又会给dockerd加`--iptables=false`以外的限制 | 按官方模板手写`~/.config/systemd/user/docker.service` | 包内提供user unit（systemd `--user`） |

其余：安装`docker.io`会启用rootful的`docker.service`/`containerd.service`，在本容器中不可用，已`systemctl disable`。

## 安全边界的一次误判（已更正）

曾把可写的`/proc/sys/net`直接绑定到容器的`/proc/sys/net`，并以为容器root缺`net_admin`就不能写Android的网络参数。实测可以写：内核对uid 0放行网络sysctl的写入。若保留，容器内systemd启动时会把Ubuntu的默认网络参数（`rp_filter`、`ping_group_range`等）写进Android。测试写入的`net.ipv4.conf.lo.forwarding=1`与原值相同（Android的`ip_forward`与各接口forwarding均为1），没有造成改变；随即撤销该绑定，改为只在rootless Docker的mount namespace内绑定，并实测：容器内`/proc/sys`恢复只读；rootless一侧进程写Android的网络参数被拒（`Permission denied`）。

## 打包与部署（2026-09-28，release 20260928.5，提交`edd3f055`）

- **`rungic-docker`**（`plasma/docker`，host构建，已进release的project清单）：依赖`docker.io docker-compose-v2 rootlesskit slirp4netns uidmap iptables util-linux procps`。
  - 用户单元`/usr/lib/systemd/user/docker.service`：slirp4netns＋builtin端口驱动；数据目录`/var/lib/rungic-docker/%U`（按UID，账户改名不丢数据）；`ExecStartPre`检查目录归属。
  - `DOCKERD=/usr/libexec/rungic-docker/dockerd-child`：在RootlessKit子命名空间里只给自己绑定可写的`/proc/sys/net`（来源`/dev/.lxc/proc`），打开转发，给经`tap0`出去的流量加MASQUERADE，读取`/etc/profile.d/proxy.sh`的代理，再以`--iptables=false --ip6tables=false --data-root`启动dockerd。
  - 系统服务`rungic-docker-prepare.service`（开机）：建`/dev/net/tun`（0666），为UID 1000–59999的登录账户补从属UID/GID段（从现有最大段之后分配），建数据目录。
  - postinst切换`iptables`/`ip6tables`到legacy；`environment.d`与`profile.d`设置`DOCKER_HOST`。
- **`plasma.config`**：`devices.allow c 10:200`；`lxc.mount.entry`挂`/dev/.lxc/proc`、`/dev/.lxc/sys`（同LXC `nesting.conf`）。随release的Android侧文件部署，deploy检测到后重启容器；整包的宿主种子取同一文件。
- **设置→服务**（`policy.json`）：新增“Docker（rootless）”（用户单元，默认关闭，风险remote）与“Docker 系统服务（rootful）”（`docker.service`、`docker.socket`、`containerd.service`，默认屏蔽并说明原因）。KCM此前对用户单元只做`daemon-reload`，现在开关可选组时对其用户单元执行`systemctl --user --no-block start/stop`，当场生效。
- **账户设置**：`usermod --login`不会迁移`/etc/subuid`、`/etc/subgid`中按登录名记录的段（实测；G100 S上遗留的`linux:100000:65536`即初始账户`linux`改名后的残留）。`plasma/account/setup.py`改名成功后迁移这两项（新名已有段则不动）；新增两项单元测试，现有测试改用临时文件。

部署：`rungic_release.py deploy 20260928.5 --snapshot never --acceptance none`（按记忆不用快照回滚），更换5个包并重启容器。

实机验收（G100 S，经与服务页相同的后端操作开启：`systemctl --global enable docker.service`、用户`daemon-reload`、`--no-block start`）：
- 系统侧：`/dev/net/tun`、`/dev/.lxc/{proc,sys}`、`rungic-docker-prepare`运行、从属ID段、`/var/lib/rungic-docker/1000`、iptables legacy、三个rootful单元为`/dev/null`。
- Docker：`rootless`＋`seccomp`＋`cgroupns`，overlayfs；`hello-world`、镜像已有目录写入、bridge出网、`-p 18080:80`（容器内与Android均可访问）、Compose服务名互访——通过。用户systemd与plasmashell环境中有`DOCKER_HOST`。
- 安全边界：桌面`/proc/sys`仍只读、写入被拒；rootless的mount namespace内`/proc/sys/net`可写，但其进程写Android网络参数被拒；Android的`lo.forwarding`保持1。
- `rungic-integrity`：清理试验遗留的rootful配置（`/etc/docker/daemon.json`、`/etc/containerd/config.toml`、两个代理drop-in，均不属任何包）后为`clean`。
- 设置→服务界面实测（设置应用须由用户systemd启动，与桌面启动方式一致；从调试入口直接启动时polkit找不到会话，不弹密码框）：
  - 发现KAuth的D-Bus调用使用默认25秒超时，而polkit密码框就在这次调用中等待：输入晚于25秒时页面报`could not contact the helper … reply timeout expired`，但辅助程序随后照常改了单元状态；页面因此不执行用户单元的启停与`daemon-reload`，出现“已关闭但仍在运行”、页面显示与实际不符。此问题也影响SSH开关（83篇未验证项）。修复：`Action::setTimeout`设为10分钟（提交`7ff996ca`，`rungic-plasma-services` 0.340）。
  - 修复后：开启——先弹确认（策略中的警告），确认后弹密码框，37秒后输入，全局启用、用户服务当场启动，页面“运行中”无报错；关闭——会话内免再次输入密码，全局停用、用户服务当场停止，页面“已关闭”。
  - 0.340仅以`dpkg -i`单独装到G100 S验证：合并远端后的release还需要另一台机器构建的KWin（`rungic8`）、kscreen（`rungic5`）等包，本机池中没有，未构建新release；在此之前`rungic-integrity`会报该包与release 20260928.5不一致。
- 未做：整包清数据刷入验收。
- 2026-09-29 按用户要求清除G100 S上原19篇的Android侧Docker（无需保留的数据）：用其`disable`与`stop`正常停止（容器正常退出，`RUNGIC_DOCKER_*`链与9000/9010策略路由随之撤除），卸下loop设备，删除`/data/adb/rungic-docker`（约787MB，含8GiB稀疏数据镜像）、`service.d/rungic-docker.sh`、存储中的`Docker`示例目录与Termux的`docker`/`docker-service`包装及检查文件。其SELinux策略只在运行时加载，重启后不再加载。`/data/adb/rungic-cutover`是改名切换的回滚备份，与Docker无关，保留。

试验留下的手工状态（用户级unit与`daemon.json`、按名字的数据目录、rootful配置）已在部署前后清理；从属ID段沿用试验时为`kevinzhow`分配的`165536`段。

## 整包内核对 Docker 的支持（2026-09-28，自原 19 篇迁入）

结论：一键整包使用的自编 GKI（`packages/gki-android15-6.6/recipe.json` 的 ACK `86c6642d` + `kernel/targets/gki/lxc_defconfig`）已具备 Docker 用到的全部内核功能，无需为 Docker 改内核。这是离线推导，不是实机读出。

- 方法：按该提交稀疏取出 Kconfig 与 `gki_defconfig`，用 kconfiglib 14.1（本机缺 flex/bison，不能编 `scripts/kconfig`；把 Kconfig 新写法 `modules` 改回等价的 `option modules`）生成完整配置，再合并 LXC 片段；与 G100 S 当时运行内核的 `/proc/config.gz` 比较，只差编译器版本、BTF/pahole、LTO 与 `TRIM_UNUSED_KSYMS` 等工具链项，功能项一致。产物在 `.work/diag/docker-kernel/`。
- 逐项核对：namespaces（含 NET/USER）、cgroups（MEMCG、CPUSETS、CGROUP_BPF、FREEZER）、SECCOMP_FILTER、VETH、BRIDGE、iptables filter/NAT/MASQUERADE、conntrack、OVERLAY_FS、BLK_DEV_LOOP、EXT4、KEYS 在整包内核与运行内核中均为 `y`。
- Moby `contrib/check-config.sh` 对两者给出相同的缺项清单（bridge netfilter、`xt_addrtype`、IPVS、nftables、CGROUP_PIDS/DEVICE 等），上文“需要的环境条件”已绕开其中的网络部分。
- 边界：由固定源码与片段推导的配置；G100 刷入后应以其 `/proc/config.gz` 复核。

## 普通用户写不了镜像目录：安卓内核的 overlayfs 缺陷（2026-12-20，G100）

现象：在 G100 上编 miaojiandao-api 的镜像，Dockerfile 的 `apt-get update` 报 `Couldn't create temporary file /tmp/apt.conf.XXXX`。容器里 root 能写镜像原有的 `/tmp`（1777），`nobody`、`_apt` 写不了（EACCES）；同一目录 root 先写过一次（已复制到上层）后，普通用户就能写。上面 E1 的"镜像已有目录写入"当时只用 root 验过。

根因（已核实）：安卓通用内核 android15-6.6 的 `fs/overlayfs/params.c` 里，`ovl_init_fs_context` 给 `redirect_dir`、`index`、`metacopy` 等设了模块默认值，唯独没设安卓补丁加的 `override_creds`，`ofs` 用 `kzalloc` 分配，于是它恒为关闭；`/sys/module/overlay/parameters/override_creds` 显示的 `Y` 不起作用。override_creds 关闭时，复制上层用的是发起写入的用户的权限，而上层与工作目录属于挂载者，普通用户就被拒。

复现与验证（不经 Docker，`unshare --map-auto --map-root-user -m` 里手动挂 overlay，lower 里一个 1777 目录，`setpriv --reuid 1000` 建文件）：`userxattr` 失败，`userxattr,override_creds=on` 成功，`override_creds=off` 失败；容器 root（不进 userns）结果相同。

修复：Docker 自己起的 containerd 不能加挂载参数，`dockerd-child` 改为先启动 containerd（配置写在 `$XDG_RUNTIME_DIR/rungic-containerd/`，root 仍是 `$RUNGIC_DOCKER_DATA/containerd/daemon`，原有镜像保留），overlay 快照器 `mount_options = ["override_creds=on"]`，再以 `dockerd --containerd` 连接。实测：存储为 containerd 的 overlayfs 快照器，`nobody` 与 `_apt` 在 `ubuntu:noble` 的 `/tmp` 建文件通过，`apt-get update` 通过。

曾试过的 fuse-overlayfs（`daemon.json` 设 `storage-driver`）也能绕开权限问题，但 Swift 编译时 CPU 七成耗在内核与 FUSE 转发上，放弃。内核侧的根本修复是在 `ovl_init_fs_context` 补上 `ofs->config.override_creds = ovl_override_creds_def;`，需要自编内核，未做。

另：Docker 29 的 `docker build` 需要 buildx 插件，`rungic-docker` 依赖加上 `docker-buildx`。

## 编译机的内存上限（2026-12-20，G100）

Linux 内存上限的默认档是 4096 MiB（内存加交换 5120 MiB，见 `install.memory-limit`）。G100 作为 CI 编 Swift release 镜像时在这个上限触发 OOM（`oom_memcg=/rungic-plasma`），当时安卓的 zram 交换还剩约 7 GB。做编译机时在设备面板选"不限"（`rungic-plasma memory-limit unlimited`），内存与交换都不设上限。

## 系统盘不设固定上限（2026-12-20，G100，Kevin：“没有绝对限制，平等使用手机的存储空间”）

G100 的系统盘镜像来自 CI2，只有 16 GiB，Swift release 构建写满（`No space left on device`）。镜像是 `/data` 上的稀疏文件，做法是让它的大小等于 `/data`，实际只占已写入的部分：

- `rootfs-image grow [SIZE]`（容器已停、没有快照）：把镜像文件扩到 SIZE，默认是 `/data` 的大小，并留下 `images/grow-pending`。
- 下次 `rungic-plasma start` 时在线扩 ext4：安卓自带的 e2fsck/resize2fs 是 1.46.6，不认识镜像的 `orphan_file` 特性（`unsupported feature(s): FEATURE_C12`），不能离线检查或扩容；改由容器自己的 resize2fs（Ubuntu 26.04，1.47.2）从容器的 mount 与 PID 命名空间里（否则 `/proc/self` 解析不了，resize2fs 判断不了挂载）对临时建的设备节点在线扩容，成功后删掉标记。
- 根分区挂载加 `discard`：删除的文件把块还给 `/data`，镜像不会只增不减。
- 有快照时不能扩（快照与 COW 只覆盖原大小），先 `commit` 或 `rollback`。

G100 实测（Kevin 同意丢掉 10-08 升级前的快照）：stop → commit → 文件扩到 233871224832 字节（`/data` 的大小）→ start → 在线扩容，`/` 由 16G 变为 215G，已用 6.8G；`discard` 生效。

## 通用 arm64 CI 机：特权容器与透明代理（2026-12-21，G100）

G100 上的 GitHub Actions runner `g100-cn-arm64`（Myoland，标签 self-hosted/Linux/ARM64）要能接任何要 `[self-hosted, linux, ARM64]` 的作业。SwiftWire 的 Linux arm64 Agent（run 50771588428，09:37Z）在 `docker buildx create --driver docker-container` 处失败。查下来：特权容器起不来（第 1 节，已解决）；BuildKit 构建器与 RUN 步骤没有出网、DNS 被污染（第 2 节，已解决，另去掉了 G100 上注入的客户端代理）；docker-container 构建器里普通用户写不了镜像目录（第 4 节，已由自编内核解决，2026-12-22 刷入 G100）。2026-12-23 SwiftWire v0.2.125 的作业又碰到两处环境问题：测试里 bind() 得到 EPERM（第 6 节，已解决），容器里读不到 `net.core.rmem_max`/`wmem_max`（第 7 节，要改内核或测试，未解决）。

### 1. 特权容器：嵌套 sysfs 要可写（已解决）

现象：`docker run --privileged` 与 BuildKit 的 docker-container 构建器（它就是特权容器）都报 `error mounting "sysfs" to rootfs at "/sys": operation not permitted`。

原因：在 user namespace 里挂一个可写的新 sysfs，内核要求这个 mount namespace 里已经有一个完整可见、挂载可写的 sysfs。容器的 `/sys` 是 `sys:ro`，嵌套用的 `/dev/.lxc/sys` 在 G100 上也是只读的（`plasma.config` 的那一行没有写 `ro`，容器 root 新挂一个 sysfs 得到的是可写的；是 LXC 启动时的哪一步让它只读，没查）。只读有两层：这一处挂载的标志，和 sysfs 超级块的标志。`/sys` 与 `/dev/.lxc/sys` 是同一个超级块（同一设备号 `0:267`，实测），手机重启后它也是只读的（2026-12-22 重启后实测 `remount,bind,rw` 之后 `/proc/mounts` 里超级块仍是 `ro`，privileged 仍报上面的错）。RootlessKit 在 Docker 启动时复制这些挂载，复制品的只读标志被锁定，所以要在用户的 Docker 启动之前改好。

实测：把 `/dev/.lxc/sys` 改回只读、重启 Docker，`--privileged` 报上面的错；`rungic-docker-prepare` 改成可写、再重启 Docker，通过。正在运行的 Docker 看不到之后的改动，要重启。

修复：`prepare`（`rungic-docker-prepare.service`，在 `systemd-user-sessions.service` 之前，因而也在 `user@UID.service` 与用户的 Docker 之前；装包时 postinst 也会重启它）执行 `mount -o remount,bind,rw /dev/.lxc/sys`（这一处挂载的标志），再执行 `mount -o remount,rw /dev/.lxc/sys`（超级块的标志）。`/sys` 自己的挂载标志不变，仍是只读（实测在 `/sys` 下建文件报 `Read-only file system`）。最初只做了 bind 那一步，当时的超级块恰好是可写的，手机重启后才暴露。没有给容器新权力：容器 root 保留 `CAP_SYS_ADMIN`（`lxc.cap.drop` 里没有它），本来就能自己重挂；sysfs 文件的权限不变，实测容器 root 在其中建文件被拒，tester 写 `kernel/mm/transparent_hugepage/enabled` 被拒；rootless Docker 的 root 映射到 tester，同样写不了属于真 root 的文件。

### 2. 透明代理：BuildKit 构建器与 RUN 步骤的出网（已解决，可选开启）

现象：buildx 建的 docker-container 构建器不继承任何代理设置（BuildKit 容器的环境里没有 `*_PROXY`），buildx 也没有给新构建器统一加 driver-opt 或环境变量的配置，`buildkitd.toml` 没有代理项；于是 BuildKit 拉镜像超时，它执行的 RUN 步骤同样没有出网。本地 DNS 被污染：`registry-1.docker.io` 解析成 Facebook 的 IPv6 地址，`auth.docker.io` 解析成 `31.13.94.37`。

做法：用户单元设 `RUNGIC_DOCKER_TRANSPARENT_PROXY=1` 时，`dockerd-child` 在 RootlessKit 的网络命名空间里运行 `transparent-proxy`：

- redsocks（Ubuntu 包）把 TCP 以 HTTP CONNECT 交给手机的代理（取自 `/etc/profile.d/proxy.sh`，按地址连接）；
- dnscrypt-proxy（Ubuntu 包）把 DNS 以 DoH 经同一代理发给 1.1.1.1 与 8.8.8.8（stamp 里带地址，本地不解析任何名字），AAAA 回空（RootlessKit 网络没有 IPv6）；
- iptables nat：网桥进来的流量（PREROUTING，`! -i tap0`）与本命名空间自己的流量（OUTPUT：dockerd 给自建网络转发的 DNS、host 网络的容器、`--network host` 的构建）进 `RUNGIC_PROXY` 链；到代理本身与私有网段（其他容器、局域网）的直连；
- 两个进程在 `$XDG_RUNTIME_DIR/rungic-docker-proxy/`（0700）里写配置，代理密码只在那里；随用户的 Docker 起停，退出后自动重启。它们的系统服务由服务策略屏蔽（`docker-proxy-system`），装包时不会启用。

一个坑：dnscrypt-proxy 监听 `0.0.0.0` 时按路由选回包源地址。OUTPUT 里用 REDIRECT（改写成 127.0.0.1）时回包源是 `10.0.2.100`，与连接跟踪记下的不符，不会被改回 `10.0.2.3:53`，客户端（dockerd 的内置 DNS）收不到；改为 DNAT 到 tap0 的地址后正常。网桥上用 REDIRECT 没有这个问题（回包源就是网桥地址）。

为什么选这个：它覆盖所有容器、BuildKit 本身与它的 RUN 步骤，作业不用任何代理设置，也绕开了 DNS 污染；用的是 Ubuntu 包。其他办法各缺一块：buildx 无法给新构建器统一注入代理；镜像源只解决拉镜像，不解决 RUN 里的 apt、git、curl、SwiftPM；sing-box、mihomo 这类带 TUN 与 fake-ip 的客户端不在 Ubuntu 源里。

边界：
- 容器里解析不到局域网里的域名（DNS 走 DoH）；按地址访问局域网与其他容器不受影响。
- `no_proxy` 里的直连域名（`ports.ubuntu.com`、`*.amazonaws.com.cn` 等）在容器里也走代理出口。
- 除 DNS 外的 UDP 不经代理（QUIC 会退回 TCP）。
- 代理必须能 CONNECT 到任意端口（含 80，明文 HTTP 也以隧道转发），G100 的 SwiftWire 代理可以。

G100 上另外做的：`~/.docker/config.json` 删掉 `proxies`（备份 `config.json.bak-20261221-proxies`）。Docker CLI 会把它注入每个容器的环境和每次构建的 build-arg，而 SwiftWire 的代理对非 CONNECT 的明文 HTTP 请求回 405，结果 `http://deb.debian.org` 的 `apt-get update` 失败（SwiftWire Dockerfile 的 boringtun-build 一步，默认构建器也一样）。去掉之后这些流量走透明代理，以 CONNECT 隧道转发，通过。

### 3. 验证

在 G100 上（G100 本机，tester，环境同 runner：读 `/etc/profile.d/proxy.sh`，`DOCKER_HOST` 指向 rootless Docker）：
- `docker run --privileged`、`docker buildx create --driver docker-container --bootstrap` 通过；构建器容器里没有代理变量。
- 去掉代理变量的容器（默认网桥）：`registry-1.docker.io` 解析为真实地址；`http://ports.ubuntu.com`、`https://www.google.com` 可达。自建网络（内置 DNS 127.0.0.11）：外部名字与服务名都能解析，容器间直连。
- docker-container 构建器：从 docker.io 拉 alpine 与 debian；RUN 里 `apk add`、`curl https://github.com`、`git ls-remote`、Debian 的 `apt-get update` 下载都通过（旧内核上 apt 随后撞上第 4 节的问题；新内核上 `apt-get update` 通过）。
- 默认构建器：Debian 镜像里 `apt-get update && apt-get install`、`curl https://github.com` 通过，RUN 里没有代理变量。

### 4. docker-container 构建器里普通用户写不了镜像目录（已解决：自编内核）

上面“普通用户写不了镜像目录”一节的内核缺陷在 BuildKit 自己的快照器里再次出现：docker-container 构建器里的 buildkitd 自己挂 overlayfs，不带 `override_creds=on`，Debian 镜像里 `apt-get update` 以 `_apt` 写 `/tmp` 失败（`Couldn't create temporary file /tmp/apt.conf.XXXX`），SwiftWire 的 Dockerfile 第一步就是这样。默认构建器（dockerd 内的 BuildKit，用 `dockerd-child` 起的 containerd）没有这个问题。

运行侧改不了：
- buildkitd v0.35.2（`moby/buildkit:buildx-stable-1`）没有配置 overlay 挂载参数的地方（二进制里没有链接 `overlay.WithMountOptions`）。
- buildx 每次建构建器都先拉 `moby/buildkit:buildx-stable-1`，只有拉取失败才用本地镜像（`pulling failed, using local image`），本地改过的同名镜像会被覆盖；也没有改默认镜像的环境变量或配置。
- `~/.docker/buildx/buildkitd.default.toml` 会被新构建器采用（实测），可以换快照器，但 rootful 镜像里没有 `fuse-overlayfs`（实测 `fuse-overlayfs: not found`），`native` 每一步复制整个父快照（Swift 镜像几 GB，一个作业几十步）。

当时可行的方向：内核补上 `ovl_init_fs_context` 里的 `ofs->config.override_creds = ovl_override_creds_def;`（根本修复）；或给 buildkitd 打补丁的镜像，经构建器的 `--driver-opt image=` 使用（只对指定了它的构建器有效）。

修复（2026-12-22）：走内核。补丁 `packages/gki-android15-6.6/debian/patches/rungic/0002-overlayfs-apply-override_creds-default.patch`，只加上面那一行，不改结构与导出符号（KMI 不变）。
- 构建：与 G100 原内核同一 ACK 提交（`recipe.json` 的 `86c6642d`，`ab14676406`），配置取手机的 `/proc/config.gz`，打 0001 与 0002，arm64 原生在 Mac mini 的 Docker 里编（不用 QEMU）。`uname -r` 与原内核相同：`6.6.87-android15-8-g86c6642d582e-ab14676406-4k`，模块不用重编，443 个原厂模块照常加载。
- 部署：先 `fastboot boot` 试启动，通过后写入 `boot_a`（boot 镜像 sha256 `5c36c774…`，写后回读一致）。KernelSU（LKM，在 `init_boot`）、SELinux Enforcing、LXC、rootless Docker、runner 服务正常。
- 验证：正常重启两次；第二次重启后不做任何手动操作，tester 用 docker-container 构建器构建 `FROM ubuntu:24.04` + `RUN apt-get update`，`_apt` 下载通过（`APT_UPDATE_OK`）。
- 回退：手机上的原 `boot_a` 备份写回（`dd` 或 `fastboot flash boot_a`）；原分区备份在手机 `/data/local/tmp/alice-g100-kernel/` 与 yz、K17 的 `/var/tmp/Alice/g100-kernel/backup/`。

`dockerd-child` 给 containerd 显式加的 `override_creds=on` 保留：换回原厂内核时仍要它。

### 5. SwiftWire arm64 Agent 在 G100 本机复现（2026-12-21 11:42–12:48Z）

按 release.yml 的 `linux-agent-arm64`（v0.2.118，`5acd4d4`）在 G100 上以 tester、runner 的环境跑两条 `docker buildx build`（`--target test --load`，再 `--target agent-artifact --output type=local`），构建器用默认的 docker 驱动（第 4 节：docker-container 构建器在第一步 apt 就失败）。两个基础镜像已在上一次尝试中拉好。

| | G100（本机复现） | pi-office（run 50771588428 第 2 次，同一提交） |
|---|---|---|
| 编译（`swift build --build-tests`） | 2279 s | 2003 s |
| 用例测试（SwiftWireUseCaseTests） | 348 s，420 个里 2 个失败 | 328 s，1 个失败 |
| 测试那一步合计 | 2949 s（约 49 分钟，含 boringtun、resolve） | 约 41 分钟（作业 10:09–10:50） |
| agent-artifact（静态 musl Agent） | 955 s，通过；`file`、`verify-portable-linux-agent.sh`、`version --json` 检查通过 | 没跑到 |

- 失败的两个用例：`RouterDeviceExitUseCaseTests.swift:688`（`connect` 得到 ECONNRESET，路由器重置非公网目的地的连接）与 `SignalSuspectUseCaseTests.swift:135`（`abortTime` 时限）；pi-office 失败的是同文件的连接上限用例（:757）。测试一步 `--network=none`，不经过透明代理。用例 runner 失败后 `&&` 链停止，组件测试（SwiftWireTests）没有执行。
- 资源（整机，5 秒一次）：可用内存最低 1122 MB（开始时约 5.5 GB），交换用量由 2.0 GB 升到 4.3 GB；单个 swift-frontend 最高 4.2 GB RSS；CPU 温度最高 79.1 °C；1 分钟负载最高 18.5。
- runner 主机缺 `file`、`gh`、`jq`（作业的检查与发布步骤要用；`readelf`、`nm` 已有），已用 apt 装上。

### 6. 作业里 bind() 得到 EPERM：安卓的端口封锁（2026-12-23，已解决：`rungic-docker-reserved-ports`）

现象：SwiftWire v0.2.125 的 Linux arm64 Agent（run 51246290799）第 1 次 `RouterLANProxyUseCaseTests.swift:584` 报 `cannot listen on 127.0.0.9:41093: Operation not permitted`，第 2 次 `LinuxProxyDefaultExitTests.swift:100` 对 `127.0.0.9:42699` 报同样的错，第 3 次两处都通过；同一作业里别的 127.0.0.9 监听都正常。这两处测试先在 127.0.0.1 上绑端口 0 拿一个空闲端口、关掉，再按这个端口号绑定（`freePorts`），只设了 `SO_REUSEADDR`（可选 `IP_FREEBIND`），不需要额外的能力。

根因（已核实）：
- 安卓 root shell（安卓的网络命名空间）里绑 41093、42699 同样 EPERM，换成 127.0.0.1 也一样；40000、43017 等端口能绑。问题在端口，不在地址。
- netd 在 cgroup v2 的根上挂了 `bind4/inet4_bind`（程序 id 23，`attach_flags=0`，独占：子 cgroup 不能再挂，也不能替换），它查 `blocked_ports_map`（`/sys/fs/bpf/netd_shared/map_netd_blocked_ports_map`，1024 个 64 位字，每个端口一位，按网络字节序的端口编号），命中就拒绝。cgroup 程序与网络命名空间无关：Plasma 容器、rootless Docker、BuildKit 的 RUN 步骤都在它下面。
- 表里有 75 个端口：5060、7275，40002–44910 之间零散的约 40 个，以及 50012–50059 中成对的一段；41093、42699 都在其中。持有这张表的是 system_server（ConnectivityService，`AConnectivityNative_blockPortForBind`），写入者是高通基带的端口代理 `nicmd`（`/vendor/lib64/libnicm_modemproxy.so` 里有 `SocketStore::blockPortForBind`、`writeIpLocalReservedPorts`、`reserveWellKnownPorts`，固定保留 5060、7275）。基带与安卓共用地址，基带自己的套接字占用的端口，安卓这边就不许再绑。表会变：06:53 与 07:00（UTC）两次读取之间，43398 换成了 44139。
- nicmd 也把同一份列表写进安卓网络命名空间的 `net.ipv4.ip_local_reserved_ports`，所以在安卓里，内核分配端口（绑端口 0、`connect`）时会跳过它们，“绑 0 再重绑”不会出问题。但这个设置每个网络命名空间各有一份，新命名空间里是空的：Plasma 容器自己的网络命名空间（容器现在有自己的网络，`eth0` 10.0.2.15）、RootlessKit 的命名空间、`unshare -n` 新建的都是空的。于是在容器里，内核可能把被封锁的端口分出去，再按端口号绑定时被 bind4 程序拒绝。
- 复现（G100，tester 用 `unshare -rn` 新建的命名空间，先绑 127.0.0.1:0，再绑 127.0.0.9 的同一端口，共 3 万次）：68 次 EPERM（约 0.23%，与 75 个端口占临时端口范围 28232 个的比例相符），其中有 41093；把表写进这个命名空间的 `ip_local_reserved_ports` 之后，同样 3 万次为 0。

为什么不在别处修：
- runner 的 cgroup 绕不开 bind4 程序（独占挂载）。清 netd 的表也不行：那是基带在用的端口，等于放松整个系统。
- 作业的测试步骤是 SwiftWire Dockerfile 里的 `RUN --network=none`，在共用的 docker-container 构建器 `swiftwire-ci-shared-arm64` 里执行（`scripts/ci-docker-builder.sh` 建立这个构建器并跨作业保留；第 5 节复现时用的是默认构建器）。新的网络命名空间由构建器镜像里 BuildKit 自带的 runc 建立：BuildKit 没有给 RUN 步骤加 sysctl 的配置，runc 在镜像里，运行侧插不进去；新命名空间也不继承安卓的设置。

修复：`rungic-docker` 新增系统服务 `rungic-docker-reserved-ports`（`/usr/libexec/rungic-docker/reserved-ports`，Python）。它每秒读一次 netd 的表：表的固定路径在容器外，所以按 id 找名为 `blocked_ports_m` 的表，只读打开，需要 CAP_SYS_ADMIN，容器 root 有。然后找出每个 rootless dockerd 所在 user namespace 里所有进程的网络命名空间，包括 dockerd 自己的、各容器的、BuildKit RUN 步骤的（含 docker-container 构建器里的）。对还没同步的命名空间，fork 一个子进程进入它的 user 与 network namespace，经嵌套用的 `/dev/.lxc/proc/sys/net/ipv4/ip_local_reserved_ports` 写入（sysctl 写入的是写入者所在的网络命名空间）。命名空间自己保留的端口不动；表变了，就把上次写入的那部分换成新的。没有 rootless dockerd 时每 5 秒看一次，手机上没有这张表时每分钟一次。看进程的办法：每个进程在出现的那一轮看一次、下一轮再看一次（fork 之后可能马上 exec dockerd 或 unshare 新命名空间），每 10 秒全部重看一遍。处理过的命名空间，服务一直持有它的一个 fd，直到里面没有进程：内核把最小的空闲 inode 号给新命名空间，前一个命名空间刚结束，下一个常拿到同一个号（实测 4026535400 先是 07:55 构建开始时 BuildKit 的一个容器，后是 08:20 测试步骤的命名空间），不持有的话，两轮之间结束又新建的命名空间会被当成已经写过：不持有 fd 的旧版下，接连启动的 10 个 `--network none` 容器都拿到 4026535400，其中 5 个 4 秒内一直没有写入；持有之后号在两个之间交替，10 个都写好了（08:42–08:43Z）。

- 范围：只写 rootless Docker 的网络命名空间。不碰安卓的网络，不碰 Plasma 容器自己的网络命名空间（容器没有 net_admin，本来也写不了），也不碰 Docker 以外的 user namespace（浏览器沙箱等）。容器里再建的 user namespace（rootless BuildKit、容器里的 `unshare -rn`）不在 dockerd 的 user namespace 里，其中的网络命名空间也不写，仍有这个问题。`ip_local_reserved_ports` 只影响内核自动分配端口，显式绑定不受影响。
- 不用重启 Docker 或 runner：服务从外面写，已经在跑的容器也会跟上。
- 剩下的窗口：新命名空间建好到服务写入之间，一般不到 1 秒：接连启动 10 个 `--network none` 容器，从容器里的 shell 起来到列表就位 0.01–0.56 s（08:43Z）。进程出现一秒多以后才 unshare 出新命名空间的，最多要等 10 秒的全部重看。基带在测试中途新占的端口，最多约 1 秒后跟上。
- 开销（G100 实测，08:44Z 起 60 秒，`/proc/<pid>/schedstat`）：每秒约 5.0 ms CPU，63 次唤醒；每个处理过的命名空间多占一个 fd，最多晚一轮释放。原先每轮把约 85 个进程全看一遍，每秒 11–12 ms：服务每秒醒来一次时缓存是冷的，这一遍约 8.8 ms，读表约 1.5 ms；Plasma 容器每秒起好几个进程（10 秒 78 个），“没有新进程就不看”几乎从不成立，所以改成上面的只看新进程。
- 内核里的另一种修法（未做）：让 `inet_is_local_reserved_port()` 同时查 `init_net` 的保留端口，所有命名空间就会实时跟随安卓的列表，没有上面的窗口，但要重编内核、刷机。

验证（2026-12-23 07:55–08:30Z，G100，tester，runner 空闲时）：SwiftWire main `6e71a1fb`（v0.2.125 加上 #108 的测试修正），与 release.yml `linux-agent-arm64` 测试那一步相同的 `docker buildx build --builder swiftwire-ci-shared-arm64 --platform linux/arm64 --target test`，构建参数相同，不加 `--load`。编译与测试共 35 分钟。
- 用例测试（SwiftWireUseCaseTests）：424 个全部通过，含先前 EPERM 的 `RouterLANProxyUseCaseTests`（UC-ROUTER-010），以及 #108 修正过的 `SignalSilenceWatchdogUseCaseTests`（UC-CONNECT-052）。
- 组件测试（SwiftWireTests）：2431 个里 2 个失败。`RelaySocketBufferBudgetTests.swift:56-57`，是第 7 节的内核问题，预期之中。`AndroidExitTCPStreamPortalTests.swift:158`：`connect` 得到 ECONNRESET（`.socket(104)`），不是 EPERM，与端口封锁无关；同一 runner 上 run 51246290799 第 2 次作业里这个用例通过。先前 EPERM 的 `LinuxProxyDefaultExitTests` 通过。
- 整个日志里没有 EPERM（`Operation not permitted`）。08:27Z 检查测试步骤的网络命名空间（`--network=none`，runc 新建），封锁表的端口都在它的 `ip_local_reserved_ports` 里；构建器容器与 RootlessKit 的命名空间也一样。这次的服务还是持有 fd 之前的版本（测试步骤的命名空间拿到的是 07:55 一个容器用过的号，这一次服务仍写入了）；持有 fd 的版本用上面接连启动的容器验证。

### 7. 容器里读不到 net.core.rmem_max / wmem_max（2026-12-23，未解决：要改内核或测试）

现象：同一 run 第 2 次的 `RelaySocketBufferBudgetTests.swift:56-57`（`theKernelLimitsAreReadWhereTheKernelHasThem`）：`(kernelMaximum("rmem_max") ?? 0) > 0` 失败，wmem_max 相同；x86_64 runner（kevinzhow-MINI-S）上通过。`kernelMaximum` 读的是 `/proc/sys/net/core/<名字>`，读不到就返回 nil，所以这里是文件不存在，不是值为 0。

根因（已核实）：G100 的内核（ACK android15-6.6，`86c6642d`）在 `net/core/sysctl_net_core.c` 里把 `wmem_max`、`rmem_max`、`wmem_default`、`rmem_default` 放在 `net_core_table` 里，这张表只注册给 `init_net`。`/proc/sys/net` 按读取者所在的网络命名空间显示，所以只有安卓的网络命名空间看得到这几项：安卓 root shell 里有（16777216 与 8388608）；Plasma 容器（自己的网络命名空间）、`unshare -n`、tester 的 `unshare -rn`、RootlessKit 的命名空间里，`/proc/sys/net/core` 下只有 `rps_default_mask somaxconn txrehash xfrm_*`。上游 `19249c0724f2`（“net: make net.core.{r,w}mem_{default,max} namespaced”，Matteo Croce，2024-05，v6.11）之后，它们才在每个命名空间里只读可见。K17（内核 7.0）的新命名空间里能看到；x86_64 runner 能通过，推测也是这个原因（该机的内核版本没有核对）。

运行侧没有办法：在非 init 的命名空间里，这几个文件根本不存在，绑定挂载也无处可挂。唯一的变通是用假文件盖住整个 `/proc/sys/net/core`，连 somaxconn 等真实的值也一起盖住，不做。可选的做法：
- 内核：把 `19249c0724f2` 回移到 6.6。上游补丁因后来的 net_hotdata 改动不能直接打上；手工回移只改这一个文件里的表和 `sysctl_core_net_init`，不改导出符号与结构。之后重编、试启动、刷 `boot_a`，需要重启手机。回移稿在 K17 的 `/var/tmp/Alice/g100-net/ksrc/`，未编译。
- 测试：在这样的内核上读不到时不算失败；或者 `kernelMaximum` 读不到 sysctl 时，用 `SO_RCVBUF`/`SO_SNDBUF` 设一个很大的值再读回（内核会截到 `rmem_max`/`wmem_max` 的两倍）。这一项归 SwiftWire。
