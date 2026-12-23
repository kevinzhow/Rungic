# rungic-docker: rootless Docker for the desktop users (docs/85).
D=$SRC/system/docker
install -Dm644 "$D/docker.service" "$DESTDIR/usr/lib/systemd/user/docker.service"
install -Dm644 "$D/rungic-docker-prepare.service" "$DESTDIR/usr/lib/systemd/system/rungic-docker-prepare.service"
install -Dm644 "$D/rungic-docker-reserved-ports.service" "$DESTDIR/usr/lib/systemd/system/rungic-docker-reserved-ports.service"
install -Dm755 "$D/dockerd-child" "$DESTDIR/usr/libexec/rungic-docker/dockerd-child"
install -Dm755 "$D/prepare" "$DESTDIR/usr/libexec/rungic-docker/prepare"
install -Dm755 "$D/reserved-ports" "$DESTDIR/usr/libexec/rungic-docker/reserved-ports"
install -Dm755 "$D/transparent-proxy" "$DESTDIR/usr/libexec/rungic-docker/transparent-proxy"
install -Dm644 "$D/environment.conf" "$DESTDIR/usr/lib/environment.d/60-rungic-docker.conf"
install -Dm644 "$D/profile.sh" "$DESTDIR/etc/profile.d/rungic-docker.sh"
