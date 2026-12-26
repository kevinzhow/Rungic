# Rungic's Plasma Mobile session (Ubuntu 26.04 + the Rungic overlay of 2026-10-08) for a Docker
# container inside Appine (docs/127 §5). Build natively on arm64. The context needs repo/: the newest
# version of each overlay package plus their Packages index, made by
#   python3 appine/pick-overlay.py <Rungic apt repo> repo
# and appine/rungic-release.pref pins exactly those versions, as a deploy's rungic-release pins do
# (without the pins apt took Ubuntu's newer kwin 6.6.7 over kwin rungic12). Package selection follows
# system/ubuntu-packages.txt and tools/ci/install_rootfs.sh, trimmed to the desktop core.
FROM ubuntu:26.04 AS venus-builder
ARG MESA_VERSION=26.2.8
ARG MESA_SHA256=58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf
ENV DEBIAN_FRONTEND=noninteractive
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      build-essential meson ninja-build pkg-config python3 python3-mako python3-yaml python3-packaging \
      bison flex glslang-tools xz-utils file binutils curl ca-certificates \
      libdrm-dev libexpat1-dev zlib1g-dev libzstd-dev libdisplay-info-dev \
      libwayland-dev libwayland-bin wayland-protocols \
      libx11-dev libx11-xcb-dev libxcb1-dev libxcb-dri3-dev libxcb-present-dev libxcb-xfixes0-dev \
      libxcb-sync-dev libxcb-randr0-dev libxcb-shm0-dev libxshmfence-dev libxext-dev libxfixes-dev \
      libxrandr-dev libxxf86vm-dev \
      </dev/null; \
    rm -rf /var/lib/apt/lists/*
RUN set -eux; \
    mkdir -p /tmp/mesa-build; \
    cd /tmp/mesa-build; \
    curl -fsSL "https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz" -o mesa.tar.xz; \
    printf '%s  mesa.tar.xz\n' "${MESA_SHA256}" | sha256sum -c -; \
    tar -xJf mesa.tar.xz; \
    meson setup build "mesa-${MESA_VERSION}" \
      --prefix=/usr/local --libdir=lib/aarch64-linux-gnu \
      -Dvulkan-drivers=virtio -Dgallium-drivers= -Dplatforms=x11,wayland \
      -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dllvm=disabled -Dvalgrind=disabled \
      -Dbuildtype=release; \
    ninja -C build src/virtio/vulkan/libvulkan_virtio.so src/virtio/vulkan/virtio_icd.aarch64.json; \
    install -Dm0755 build/src/virtio/vulkan/libvulkan_virtio.so \
      /out/usr/local/lib/aarch64-linux-gnu/libvulkan_virtio.so; \
    install -Dm0644 build/src/virtio/vulkan/virtio_icd.aarch64.json \
      /out/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json; \
    python3 -c 'import json; d = json.load(open("/out/usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json")); assert d["ICD"]["library_path"] == "/usr/local/lib/aarch64-linux-gnu/libvulkan_virtio.so", d'; \
    rm -rf /tmp/mesa-build
COPY appine/kwin-zink-shm-fast.c /usr/src/kwin-zink-shm-fast.c
RUN set -eux; \
    gcc -O2 -shared -fPIC -Wall -Wextra -Werror /usr/src/kwin-zink-shm-fast.c -ldl -lpthread \
      -o /out/usr/local/lib/aarch64-linux-gnu/libkwin_zink_shm_fast.so; \
    rm -f /usr/src/kwin-zink-shm-fast.c

FROM ubuntu:26.04
ENV DEBIAN_FRONTEND=noninteractive
COPY repo /var/lib/rungic-apt
COPY appine/rungic-release.pref /etc/apt/preferences.d/rungic-release
RUN set -eux; \
    printf 'deb [trusted=yes] file:/var/lib/rungic-apt ./\n' > /etc/apt/sources.list.d/rungic-local.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends rungic-plasma-config </dev/null; \
    apt-get install -y --no-install-recommends \
      systemd-sysv udev dbus dbus-user-session libpam-systemd locales sudo \
      kwin-wayland kwin-common kwin-data libkwin6 xwayland kwin-style-breeze breeze kde-style-breeze \
      plasma-mobile plasma-mobile-tweaks plasma-settings plasma-keyboard qmlkonsole kclock kalk \
      rungic-plasma-session rungic-plasma-config polkit-kde-agent-1 powerdevil kscreen ksystemstats kio-extras \
      qml6-module-org-kde-quickcharts qml6-module-org-kde-pipewire plasma-nano \
      python3-dbus python3-gi bindfs fuse3 pulseaudio pulseaudio-utils pipewire wireplumber alsa-utils \
      fonts-noto-cjk curl ca-certificates xdg-desktop-portal xdg-desktop-portal-kde libqt6virtualkeyboard6 \
      at-spi2-core foot procps iproute2 psmisc less \
      libegl-mesa0 libgbm1 libgl1-mesa-dri libglx-mesa0 libgles2 libvulkan1 mesa-libgallium \
      </dev/null; \
    dpkg-query -W -f '${Package}\t${Version}\n' > /var/lib/rungic-apt/installed.tsv; \
    test "$(dpkg-query -W -f '${Version}' kwin-wayland)" = 4:6.6.6-0ubuntu0.1+rungic12; \
    awk '/^Package:/{p=$2} /^Pin: version/{print p, $3}' /etc/apt/preferences.d/rungic-release | \
      while read n v; do i=$(dpkg-query -W -f '${Version}' "$n" 2>/dev/null) || continue; \
        [ -z "$i" ] || [ "$i" = "$v" ] || { echo "pin mismatch: $n $i != $v"; exit 1; }; done; \
    apt-get clean; rm -rf /var/lib/apt/lists/* /var/lib/rungic-apt/*.deb
# The desktop account as Rungic's image builder makes it (uid 1000 "rungic"); the Docker
# image's own uid 1000 ("ubuntu") goes, as it does not exist in Rungic's mmdebstrap root.
RUN set -eux; \
    userdel --remove ubuntu; \
    useradd --create-home --uid 1000 --user-group --shell /bin/bash rungic; \
    for group in sudo audio video input render; do \
      getent group "$group" >/dev/null || groupadd --system "$group"; usermod -aG "$group" rungic; done; \
    passwd -l root; passwd -l rungic; \
    localedef -i en_US -f UTF-8 en_US.UTF-8; localedef -i zh_CN -f UTF-8 zh_CN.UTF-8; \
    apt-get check; test -z "$(dpkg --audit)"
# Reproducible Mesa 26.2.8 pure-virtio Venus ICD for Appine's virtio-gpu render node.
COPY --from=venus-builder /out/usr/local /usr/local
RUN set -eux; \
    ldconfig; \
    test -f /usr/lib/aarch64-linux-gnu/libGLESv2.so.2; \
    test -f /usr/local/lib/aarch64-linux-gnu/libvulkan_virtio.so; \
    test -f /usr/local/share/vulkan/icd.d/virtio_icd.aarch64.json; \
    ldd_out=$(ldd /usr/local/lib/aarch64-linux-gnu/libvulkan_virtio.so); \
    printf '%s\n' "$ldd_out"; \
    ! printf '%s\n' "$ldd_out" | grep -q 'not found'
# Appine GPU/SW dispatch: Venus+Zink GLES2 when probed healthy, QPainter+software fallback otherwise.
COPY appine/gpu-env /etc/plasma/gpu-env
COPY appine/gpu-env-gpu /etc/plasma/gpu-env-gpu
COPY appine/gpu-env-sw /etc/plasma/gpu-env-sw
COPY appine/kwin_wayland /usr/local/bin/kwin_wayland
COPY appine/plasmashell /usr/local/bin/plasmashell
COPY appine/plasmashellrc /etc/xdg/plasmashellrc
COPY appine/rap-display-scale /usr/local/libexec/rap-display-scale
COPY appine/rap-gpu-probe /usr/local/libexec/rap-gpu-probe
COPY appine/rap-plasmashell-watchdog /usr/local/libexec/rap-plasmashell-watchdog
COPY appine/rap-session-nosystemd /usr/local/libexec/rap-session-nosystemd
COPY appine/pulse.pa /etc/plasma/pulse.pa
RUN kwriteconfig6 --file /etc/xdg/kdeglobals --group General --key TerminalApplication qmlkonsole \
 && kwriteconfig6 --file /etc/xdg/kdeglobals --group General --key TerminalService org.kde.qmlkonsole.desktop
RUN mkdir -p /var/lib/rungic-host && head -c 256 /dev/urandom > /var/lib/rungic-host/audio-cookie && chown 1000:1000 /var/lib/rungic-host/audio-cookie && chmod 0600 /var/lib/rungic-host/audio-cookie
RUN chmod 0755 /usr/local/bin/kwin_wayland /usr/local/bin/plasmashell /usr/local/libexec/rap-display-scale /usr/local/libexec/rap-gpu-probe /usr/local/libexec/rap-plasmashell-watchdog /usr/local/libexec/rap-session-nosystemd
