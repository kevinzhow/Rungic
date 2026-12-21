#!/usr/bin/env python3
"""Probe only (docs/research/android-screen-share-probe.md): the computer's end of the Android screen-share probe, on the Mac.

Opens scrcpy-server's video and control sockets either through the Rungic Link gateway (rl-rdp/1, as
the real feature would: --mode link) or straight to the Android-side relay on the phone's Wi-Fi
address (--mode direct, the baseline without Linux and the gateway). Decodes the H.264 with ffmpeg
and reads back the clock activity's barcode (the phone's wall clock at draw time):

  latency = decoded on the Mac (Mac clock) - drawn on the phone (phone clock - offset)

where the offset comes from the CLOCK service of linux/relay.py through the gateway (the sample with
the smallest round trip; its half round trip bounds the error). Taps (--taps N) go down the control
socket as scrcpy touch events on the activity's block (or key or text events, --input), and the loop
is the Mac time from sending the tap to decoding the frame where the block flipped. Prints one JSON object of results.
Python 3.9 or later with TLS 1.3 (the Mac's /usr/bin/python3 has LibreSSL without it: Homebrew's
python3.12), ffmpeg on PATH.
"""
import argparse
import json
import os
import socket
import ssl
import statistics
import struct
import subprocess
import sys
import threading
import time

ALPN_RDP = 'rl-rdp/1'
X0, BIT, ROW1, ROW2, ROW_END, BLOCK_TOP, BLOCK_END = 30, 30, 200, 300, 400, 450, 950   # ClockActivity
CROP_TOP, CROP_END, SHRINK = 150, 1000, 4
SCRCPY_VERSION = '5.1'
AUD = b'\x00\x00\x00\x01\x09\xf0'   # H.264 access unit delimiter: the frame before it is complete


def tls_stream(args, preamble):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE           # the gateway checks us; the probe trusts the LAN
    context.set_alpn_protocols([ALPN_RDP])
    context.load_cert_chain(os.path.join(args.identity, 'cert.pem'), os.path.join(args.identity, 'key.pem'))
    raw = socket.create_connection((args.phone, args.port), timeout=10)
    raw.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    sock = context.wrap_socket(raw)
    sock.sendall(b'{"screen":"desktop"}\n')
    answer = b''
    while not answer.endswith(b'\n'):
        answer += sock.recv(1)
    if b'"ok":true' not in answer.replace(b' ', b''):
        raise SystemExit('gateway refused: ' + answer.decode(errors='replace'))
    sock.sendall(preamble + b'\n')
    sock.settimeout(None)
    return sock


def open_stream(args):
    if args.mode == 'link':
        return tls_stream(args, b'SCRCPY')
    sock = socket.create_connection((args.phone, args.direct_port), timeout=10)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    sock.settimeout(None)
    return sock


def clock_offset(args, samples=60):
    """phone clock - Mac clock in ns, from the sample with the smallest round trip."""
    sock = tls_stream(args, b'CLOCK')
    best = None
    for _ in range(samples):
        t0 = time.time_ns()
        sock.sendall(struct.pack('>q', t0))
        data = b''
        while len(data) < 8:
            data += sock.recv(8 - len(data))
        t1 = time.time_ns()
        phone = struct.unpack('>q', data)[0]
        rtt = t1 - t0
        if best is None or rtt < best[0]:
            best = (rtt, phone - (t0 + t1) // 2)
        time.sleep(0.02)
    sock.close()
    return best[1], best[0]


def exactly(sock, n):
    data = bytearray()
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return bytes(data)


def touch(control, action, x, y, w, h):
    # type 2 INJECT_TOUCH_EVENT: action u8, pointer id i64 (-2: generic finger), x, y i32, screen w, h u16,
    # pressure u16 fixed point, action button i32, buttons i32
    control.sendall(struct.pack('>BBqiiHHHii', 2, action, -2, x, y, w, h, 0xffff if action == 0 else 0, 0, 0))


def key(control, action, keycode):
    # type 0 INJECT_KEYCODE: action u8, keycode i32, repeat i32, meta state i32
    control.sendall(struct.pack('>BBiii', 0, action, keycode, 0, 0))


def text(control, value):
    # type 1 INJECT_TEXT: length u32, UTF-8
    data = value.encode()
    control.sendall(struct.pack('>BI', 1, len(data)) + data)


def display_power(control, on):
    # type 10 SET_DISPLAY_POWER: on u8 (the phone's own panel; mirroring goes on)
    control.sendall(struct.pack('>BB', 10, 1 if on else 0))


def pct(values, p):
    if not values:
        return None
    values = sorted(values)
    return round(values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))], 1)


def summary(values):
    return {'n': len(values), 'min': pct(values, 0), 'p50': pct(values, 50), 'p95': pct(values, 95),
            'max': pct(values, 100), 'mean': round(statistics.mean(values), 1) if values else None}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--phone', required=True)
    parser.add_argument('--port', type=int, default=47390)
    parser.add_argument('--direct-port', type=int, default=27184)
    parser.add_argument('--mode', choices=('link', 'direct'), default='link')
    parser.add_argument('--identity', required=True, help='a paired test identity: cert.pem, key.pem')
    parser.add_argument('--seconds', type=float, default=30)
    parser.add_argument('--taps', type=int, default=0, help='input events, 1.5 s apart, each flips the block')
    parser.add_argument('--input', choices=('touch', 'key', 'text'), default='touch',
                        help='what a tap is: a touch on the block, KEYCODE_SPACE, or the text "a"')
    parser.add_argument('--panel-off', action='store_true',
                        help="turn the phone's own panel off 2 s in (scrcpy's display power), on at the end")
    parser.add_argument('--hwaccel', action='store_true', help='ffmpeg -hwaccel videotoolbox')
    parser.add_argument('--save', help='also write the H.264 elementary stream here')
    parser.add_argument('--frames', help='also write one line per decoded frame here (phone clock, ms): '
                        'pts_us drawn arrived decoded')
    parser.add_argument('--no-aud', action='store_true',
                        help="don't end each packet with an access unit delimiter (ffmpeg's parser then "
                             'holds every frame until the next one starts)')
    parser.add_argument('--clock-only', action='store_true', help='print the clock offset and stop')
    args = parser.parse_args()

    offset, offset_rtt = clock_offset(args)
    if args.clock_only:
        print(json.dumps({'clock_offset_ms': round(offset / 1e6, 2), 'clock_offset_error_ms': round(offset_rtt / 2e6, 2),
                          'at': time.time()}))
        return
    video = open_stream(args)
    control = open_stream(args)
    def drain_control():                   # scrcpy's device messages (clipboard): not used
        try:
            while control.recv(4096):
                pass
        except OSError:
            pass
    threading.Thread(target=drain_control, daemon=True).start()
    codec = exactly(video, 4)
    session = exactly(video, 12)
    width, height = struct.unpack('>II', session[4:])
    scale = width / 1080.0
    top = int(CROP_TOP * scale) & ~1
    crop_h = (int((CROP_END - CROP_TOP) * scale) // (2 * SHRINK)) * 2 * SHRINK
    out_w, out_h = (width // SHRINK) & ~1, crop_h // SHRINK
    # not -fflags nobuffer: with the raw H.264 demuxer it drops all but a few frames (ffmpeg 9.0.2)
    ffmpeg = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-threads', '1', '-flags', 'low_delay',
              '-probesize', '32', '-analyzeduration', '0']
    if args.hwaccel:
        ffmpeg += ['-hwaccel', 'videotoolbox']
    ffmpeg += ['-f', 'h264', '-i', 'pipe:0', '-fps_mode', 'passthrough',
               '-vf', 'crop=%d:%d:0:%d,scale=%d:%d:flags=area' % (width, crop_h, top, out_w, out_h),
               '-f', 'rawvideo', '-pix_fmt', 'gray', 'pipe:1']
    decoder = subprocess.Popen(ffmpeg, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
    save = open(args.save, 'wb') if args.save else None
    frames_out = open(args.frames, 'w') if args.frames else None

    arrivals = []          # (mac ns, size) of each non-config packet, in decode order
    stats = {'bytes': 0, 'packets': 0, 'config': 0, 'keyframes': 0}
    done = threading.Event()

    def read_video():
        try:
            while not done.is_set():
                header = exactly(video, 12)
                pts_flags, size = struct.unpack('>QI', header)
                if pts_flags >> 63:           # a new session (rotation): not expected in the probe
                    continue
                payload = exactly(video, size)
                now = time.time_ns()
                config = bool(pts_flags >> 62 & 1)
                stats['bytes'] += size + 12
                stats['packets'] += 1
                stats['config'] += config
                stats['keyframes'] += bool(pts_flags >> 61 & 1)
                if not config:
                    arrivals.append((now, pts_flags & (1 << 61) - 1))
                decoder.stdin.write(payload + (b'' if config or args.no_aud else AUD))
                if save:
                    save.write(payload)
        except (EOFError, OSError, ValueError):
            pass

    threading.Thread(target=read_video, daemon=True).start()

    def sample(frame, x_screen, y_screen):
        x = int(x_screen * scale / SHRINK)
        y = int((y_screen * scale - top) / SHRINK)
        return frame[y * out_w + x]

    def decode_bits(frame):
        bits = 0
        for i in range(34):
            x = X0 + i * BIT + BIT // 2
            a = sample(frame, x, (ROW1 + ROW2) // 2) > 128
            b = sample(frame, x, (ROW2 + ROW_END) // 2) > 128
            if a == b:
                return None
            bits = bits << 1 | a
        if bits >> 32 != 0b10:
            return None
        return bits & 0xffffffff

    frame_size = out_w * out_h
    latencies, arrival_lat, decode_ms, loops = [], [], [], []
    unreadable, duplicates, decoded = 0, 0, 0
    last_value = None
    block = {'state': None, 'changed_at': None}
    started = time.time()
    first_ns = None
    panel_off_at = started + 2 if args.panel_off else None
    pending_tap = None
    next_tap = started + 3
    taps_left = args.taps
    index = 0
    while time.time() - started < args.seconds or (taps_left and time.time() - started < args.seconds + 30):
        frame = b''
        while len(frame) < frame_size:
            chunk = decoder.stdout.read(frame_size - len(frame))
            if not chunk:
                break
            frame += chunk
        if len(frame) < frame_size:
            break
        now = time.time_ns()
        arrival, pts = arrivals[index] if index < len(arrivals) else (None, None)
        index += 1
        decoded += 1
        first_ns = first_ns or now
        value = decode_bits(frame)
        state = sample(frame, 540, (BLOCK_TOP + BLOCK_END) // 2) > 128
        if pending_tap is not None and state != pending_tap[1]:
            loops.append((now - pending_tap[0]) / 1e6)
            pending_tap = None
        block['state'] = state
        if value is None:
            unreadable += 1
        elif value == last_value:
            duplicates += 1
        else:
            last_value = value
            mac_ms = (now + offset) / 1e6                       # the Mac's time on the phone's clock
            full = (int(mac_ms) & ~0xffffffff) | value
            if full - mac_ms > 2 ** 31:
                full -= 2 ** 32
            if time.time() - started > 2:                       # after the start-up frames
                latencies.append(mac_ms - full)
                if arrival is not None:
                    arrival_lat.append((arrival + offset) / 1e6 - full)
                    decode_ms.append((now - arrival) / 1e6)
                    if frames_out:
                        frames_out.write('%d %d %.2f %.2f\n' % (pts, full, (arrival + offset) / 1e6, mac_ms))
        if panel_off_at and time.time() >= panel_off_at:
            display_power(control, False)
            panel_off_at = None
        if taps_left and pending_tap is None and time.time() >= next_tap:
            x, y = width // 2, int((BLOCK_TOP + BLOCK_END) / 2 * scale)
            pending_tap = (time.time_ns(), state)
            if args.input == 'touch':
                touch(control, 0, x, y, width, height)
                touch(control, 1, x, y, width, height)
            elif args.input == 'key':
                key(control, 0, 62)
                key(control, 1, 62)
            else:
                text(control, 'a')
            taps_left -= 1
            next_tap = time.time() + 1.5
    elapsed = (time.time_ns() - first_ns) / 1e9 if first_ns else 0
    if args.panel_off:
        display_power(control, True)
        time.sleep(0.5)
    done.set()
    result = {
        'mode': args.mode, 'codec': codec.decode(errors='replace'), 'video': [width, height],
        'hwaccel': args.hwaccel, 'aud': not args.no_aud, 'seconds': round(elapsed, 1),
        'clock_offset_ms': round(offset / 1e6, 1), 'clock_offset_error_ms': round(offset_rtt / 2e6, 1),
        'decoded_frames': decoded, 'fps_decoded': round(decoded / elapsed, 1) if elapsed else None,
        'fps_new_content': round(len(latencies) / max(elapsed - 2, 1e-9), 1) if elapsed > 2 else None,
        'unreadable_frames': unreadable, 'repeated_frames': duplicates,
        'mbit_s': round(stats['bytes'] * 8 / 1e6 / elapsed, 2) if elapsed else None,
        'packets': stats['packets'], 'keyframes': stats['keyframes'],
        'draw_to_decoded_ms': summary(latencies),
        'draw_to_packet_arrival_ms': summary(arrival_lat),
        'packet_to_decoded_ms': summary(decode_ms),
        'panel_off': args.panel_off, 'input': args.input,
        'tap_to_flip_decoded_ms': summary(loops), 'taps_sent': args.taps, 'taps_seen': len(loops),
    }
    print(json.dumps(result, indent=1))
    for s in (video, control):
        try:
            s.close()
        except OSError:
            pass
    decoder.kill()


if __name__ == '__main__':
    main()
