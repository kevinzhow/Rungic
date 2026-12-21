#!/usr/bin/env python3
"""Probe only (docs/research/android-screen-share-probe.md): splits the latency of one run at every hop, all on the phone's wall clock.
  analyze.py FRAMES TAP     FRAMES from receiver.py --frames, TAP the run's tap-N.txt from linux/relay.py
  drawn    the clock activity's onDraw (the barcode)
  captured scrcpy's PTS: the virtual display's frame time (CLOCK_MONOTONIC, made wall clock with the
           offset relay.py wrote at the start)
  linux    the packet passed the Linux-side relay (after encode, scrcpy-server, the Android relay, pasta)
  arrived  the packet's last byte read on the Mac (after the gateway, TLS and Wi-Fi)
  decoded  the frame came out of ffmpeg on the Mac"""
import statistics
import sys


def stats(values):
    values = sorted(values)
    at = lambda p: values[min(len(values) - 1, int(round(p / 100 * (len(values) - 1))))]
    return 'p50 %6.1f  p95 %6.1f  min %6.1f  max %6.1f  mean %6.1f' % (
        at(50), at(95), values[0], values[-1], statistics.mean(values))


def main():
    frames = [tuple(float(x) for x in line.split()) for line in open(sys.argv[1]) if line.strip()]
    tap, offset = {}, None
    for line in open(sys.argv[2]):
        if line.startswith('# realtime-monotonic'):
            offset = int(line.split()[-1])
        elif line.strip():
            pts, at = line.split()
            tap[int(pts)] = int(at) / 1e6
    rows = []
    for pts, drawn, arrived, decoded in frames:
        if int(pts) in tap:
            captured = (pts * 1000 + offset) / 1e6
            rows.append((drawn, captured, tap[int(pts)], arrived, decoded))
    print('%d frames matched of %d' % (len(rows), len(frames)))
    names = ('drawn', 'captured', 'linux', 'arrived', 'decoded')
    for i in range(4):
        print('%-8s -> %-8s %s' % (names[i], names[i + 1], stats([r[i + 1] - r[i] for r in rows])))
    print('%-8s -> %-8s %s' % ('drawn', 'decoded', stats([r[4] - r[0] for r in rows])))


if __name__ == '__main__':
    main()
