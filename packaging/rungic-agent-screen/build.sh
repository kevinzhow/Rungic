# rungic-agent-screen: desktop mode and the assistant's screen (docs/65, docs/research/91). The
# window's executable holds KWin's screencast and fake-input grants through its desktop files
# (X-KDE-Wayland-Interfaces, matched by executable path).
A=$SRC/agent/screen
# The workspaces (docs/research/91): launcher, input/stream/background helpers, their buses.
W=$SRC/agent/workspace
cmake -S "$W" -B "$W/build" -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_CXX_FLAGS=-g1
cmake --build "$W/build" -j"${JOBS:-4}"
DESTDIR="$DESTDIR" cmake --install "$W/build"
# Rungic Link's phone gateway (docs/123): kevinzhow/rungic-link's gateway/, pinned in packages/rungic-link.
sh "$SRC/upstream/rungic-link/gateway/install.sh" "$DESTDIR" /usr
# The push relay's address and certificate pin (rungic-link docs/125 §5.3): the gateway's code names none, and without
# this file a phone pushes no SMS or call.
install -Dm644 "$A/push.json" "$DESTDIR/usr/share/rungic-link/push.json"
# Android's own screen for a paired computer (docs/124): its Host, from the same tree; its user unit
# (rungic-android-host.service, started by the gateway when a computer opens it) comes with cmake --install.
# INTERIM bridge until RemoteSurface's Host has a scrcpy screen backend.
install -Dm755 "$SRC/upstream/rungic-link/gateway/platform/rungic-android-host" "$DESTDIR/usr/libexec/rungic-android-host"
cmake -S "$A" -B "$A/build" -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_CXX_FLAGS=-g1
cmake --build "$A/build" -j"${JOBS:-4}"
DESTDIR="$DESTDIR" cmake --install "$A/build"
install -Dm755 "$A/rungic-agent-screen" "$DESTDIR/usr/bin/rungic-agent-screen"
ln -sf rungic-agent-screen "$DESTDIR/usr/bin/rungic-desktop-mode"
for app in AgentScreen DesktopMode; do
    install -Dm644 "$A/com.rungic.$app.desktop" "$DESTDIR/usr/share/applications/com.rungic.$app.desktop"
done
# Its window's catalog and the quick setting's (plasma_<plugin id>) come with cmake --install (po/).
# One tile: desktop mode. The assistant's screen shows itself when the agent works there.
q=$DESTDIR/usr/share/plasma/quicksettings/com.rungic.quicksetting.desktopmode
install -Dm644 "$A/quicksetting/metadata.json" "$q/metadata.json"
install -Dm644 "$A/quicksetting/contents/ui/main.qml" "$q/contents/ui/main.qml"
