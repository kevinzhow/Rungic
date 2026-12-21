#!/usr/bin/env python3
"""Probe only (docs/research/android-screen-share-probe.md): stands in for the RemoteSurface Host on 127.0.0.1:3390 while the probe runs,
so that the Mac reaches scrcpy-server through the real Rungic Link gateway (rl-rdp/1: TLS, pasta's
port forward, the gateway's relay). Each connection starts with one line:
  SCRCPY  joined to the Android-side relay on Android's 127.0.0.1:27183 (pasta -T auto), byte for byte
  CLOCK   answers each 8 bytes received with this clock's time.time_ns() (Android's kernel clock, as
          Linux shares the kernel): the Mac's offset to the phone's wall clock.
A video stream (it starts with the codec id) is also tapped on its way: each media packet's PTS and
the time it passed here go to /tmp/rungic-probe/tap-N.txt, to split the latency at this hop
(analyze.py).
Run as the desktop user with rungic-remote stopped:  python3 relay.py [port]"""
import socket
import struct
import sys
import threading
import time

LISTEN = ('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 3390)
UPSTREAM = ('127.0.0.1', 27183)


def line(sock):
    data = b''
    while not data.endswith(b'\n') and len(data) < 64:
        chunk = sock.recv(1)
        if not chunk:
            break
        data += chunk
    return data.strip()


class Tap:
    """Follows scrcpy's video framing in the bytes going by: codec id (4), session packet (12), then
    12-byte headers (PTS and flags u64, size u32) each followed by its payload."""
    count = 0

    def __init__(self):
        self.buffer = b''
        self.skip = 16                      # codec id and session packet
        self.out = None

    def feed(self, data, now):
        if self.out is None:
            if not data.startswith(b'h264'):
                self.skip = -1              # not a video stream: control
            else:
                Tap.count += 1
                self.out = open('/tmp/rungic-probe/tap-%d.txt' % Tap.count, 'w')
                # scrcpy's PTS is the capture time on CLOCK_MONOTONIC: this turns it into wall-clock time
                self.out.write('# realtime-monotonic %d\n' % (time.time_ns() - time.monotonic_ns()))
        if self.skip < 0:
            return
        self.buffer += data
        while True:
            if self.skip:
                n = min(self.skip, len(self.buffer))
                self.buffer = self.buffer[n:]
                self.skip -= n
                if self.skip:
                    return
            if len(self.buffer) < 12:
                return
            pts_flags, size = struct.unpack('>QI', self.buffer[:12])
            if not pts_flags >> 62:          # media, not config: PTS in microseconds
                self.out.write('%d %d\n' % (pts_flags & (1 << 61) - 1, now))
                self.out.flush()
            self.buffer = self.buffer[12:]
            self.skip = size


def pump(src, dst, tap=None):
    try:
        while True:
            data = src.recv(1 << 16)
            if not data:
                break
            if tap:
                tap.feed(data, time.time_ns())
            dst.sendall(data)
    except OSError:
        pass
    for s in (src, dst):
        try:
            s.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


def serve(client):
    client.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    kind = line(client)
    if kind == b'CLOCK':
        try:
            while len(client.recv(8, socket.MSG_WAITALL)) == 8:
                client.sendall(struct.pack('>q', time.time_ns()))
        except OSError:
            pass
        client.close()
    elif kind == b'SCRCPY':
        try:
            upstream = socket.create_connection(UPSTREAM, timeout=5)
        except OSError as e:
            print('upstream', e, flush=True)
            client.close()
            return
        upstream.settimeout(None)
        upstream.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        threading.Thread(target=pump, args=(client, upstream), daemon=True).start()
        pump(upstream, client, Tap())
    else:
        client.close()


def main():
    server = socket.socket()
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(LISTEN)
    server.listen(8)
    print('probe relay on %s:%d' % LISTEN, flush=True)
    while True:
        client, _ = server.accept()
        threading.Thread(target=serve, args=(client,), daemon=True).start()


if __name__ == '__main__':
    main()
