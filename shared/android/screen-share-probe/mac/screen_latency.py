#!/usr/bin/env python3
"""Probe only (docs/research/android-screen-share-probe.md): the latency of the real path, as the Mac's screen shows it. While the Rungic
Link app shows the Android screen with the clock activity in front (RDP from the Android Host on
3391, decoded and drawn by RemoteSurfaceKit), this captures the Mac's screen with ffmpeg
(AVFoundation, 60 fps), reads the barcode in each captured frame and compares it with the Mac's
clock at the moment the frame is read, on the phone's clock (--offset from receiver.py --clock-only):

  latency = captured on the Mac (Mac clock + offset) - drawn on the phone

This includes the Mac's own compositing and screen capture (so it is an upper bound on "phone
draw -> Mac glass" by about a frame of capture delay) and excludes the panel's scan-out.
The Android view's place on the screen: --view X Y WIDTH (screen pixels of the 1080-wide picture).
Run in the GUI session (Screen Recording permission). Python 3.9+, ffmpeg on PATH. ffmpeg must not
make constant frame rate here (-fps_mode passthrough): with AVFoundation's timestamps it repeated
frames without end (tens of GB a minute).
  screen_latency.py --offset MS --view 206 128 388 [--seconds 60]"""
import argparse
import json
import statistics
import subprocess
import time

X0, BIT, ROW1_MID, ROW2_MID = 30, 30, 250, 350           # ClockActivity, phone pixels


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--offset', type=float, required=True, help='phone clock - Mac clock, ms')
    parser.add_argument('--view', type=float, nargs=3, required=True, metavar=('X', 'Y', 'WIDTH'))
    parser.add_argument('--seconds', type=float, default=60)
    parser.add_argument('--screen', default='0')
    args = parser.parse_args()
    vx, vy, vw = args.view
    s = vw / 1080
    top, bottom = int(vy + 190 * s), int(vy + 410 * s) + 1
    left, right = int(vx), int(vx + vw) + 1
    w, h = right - left, bottom - top
    w += w % 2
    h += h % 2
    ffmpeg = subprocess.Popen(
        ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-f', 'avfoundation', '-capture_cursor', '0',
         '-framerate', '60', '-pixel_format', 'uyvy422', '-i', args.screen + ':none', '-fps_mode', 'passthrough', '-vf', 'crop=%d:%d:%d:%d,format=gray' % (w, h, left, top),
         '-f', 'rawvideo', 'pipe:1'], stdout=subprocess.PIPE, bufsize=0)
    size = w * h
    samples = [(int(vx + (X0 + BIT * i + BIT / 2) * s) - left, int(vy + ROW1_MID * s) - top,
                int(vy + ROW2_MID * s) - top) for i in range(34)]
    latencies, unreadable, repeated, frames, last = [], 0, 0, 0, None
    started = time.time()
    while time.time() - started < args.seconds:
        frame = b''
        while len(frame) < size:
            chunk = ffmpeg.stdout.read(size - len(frame))
            if not chunk:
                break
            frame += chunk
        if len(frame) < size:
            raise SystemExit('ffmpeg stopped (see its error above)')
        now_ms = time.time() * 1000 + args.offset
        frames += 1
        if frames > 300 * (time.time() - started) + 300:
            ffmpeg.kill()             # AVFoundation's odd timestamps once made ffmpeg repeat frames without end
            raise SystemExit('ffmpeg delivers far more than 60 frames a second')
        bits = 0
        for x, y1, y2 in samples:
            a, b = frame[y1 * w + x] > 128, frame[y2 * w + x] > 128
            if a == b:
                bits = None
                break
            bits = bits << 1 | a
        if bits is None or bits >> 32 != 0b10:
            unreadable += 1
            continue
        value = bits & 0xffffffff
        if value == last:
            repeated += 1
            continue
        last = value
        full = (int(now_ms) & ~0xffffffff) | value
        if full - now_ms > 2 ** 31:
            full -= 2 ** 32
        if time.time() - started > 2:
            latencies.append(now_ms - full)
    ffmpeg.kill()
    v = sorted(latencies)
    at = lambda p: round(v[min(len(v) - 1, int(round(p / 100 * (len(v) - 1))))], 1) if v else None
    print(json.dumps({'captured_frames': frames, 'new_frames_measured': len(v), 'unreadable': unreadable,
                      'repeated': repeated, 'seconds': round(time.time() - started, 1),
                      'draw_to_mac_screen_ms': {'min': at(0), 'p50': at(50), 'p95': at(95), 'max': at(100),
                                                'mean': round(statistics.mean(v), 1) if v else None}}))


if __name__ == '__main__':
    main()
