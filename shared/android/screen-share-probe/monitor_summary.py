#!/usr/bin/env python3
"""Probe only (docs/research/android-screen-share-probe.md): averages a phone/monitor.sh log: whole-phone CPU (800% = 8 cores), the
processes that matter for sharing, and the temperatures (first and last sample, max).
  monitor_summary.py MON.txt [MON.txt ...]"""
import collections
import re
import sys

WATCH = (('scrcpy-server', 'genymobile'), ('android relay', 'shareprobe.Relay'),
         ('clock app', 'shareprobe.clock'), ('surfaceflinger', 'surfaceflinger'),
         ('composer', 'display.composer'), ('media codec', 'media.c2|codec2|mediacodec'),
         ('gateway', 'rungic-link run|rungic_link|rungic-link$'), ('linux relay', 'rungic-probe/relay.py'),
         ('pasta', '^pasta'), ('android host', 'rungic-android-host'), ('system_server', 'system_server'), ('kgsl', 'kgsl'))


def main(path):
    samples, busy, temps = 0, [], collections.defaultdict(list)
    procs = collections.defaultdict(float)
    battery = []
    for line in open(path):
        if line.startswith('==='):
            samples += 1
        elif line.startswith('  temperature:'):
            battery.append(int(line.split()[1]) / 10)
        elif 'Temperature{' in line:
            m = re.search(r'mValue=([\d.]+).*mName=(\w+)', line)
            temps[m.group(2)].append(float(m.group(1)))
        elif re.match(r'\d+%cpu', line):
            idle = int(re.search(r'(\d+)%idle', line).group(1))
            busy.append(int(line.split('%')[0]) - idle)
        else:
            m = re.match(r'\s*(\d+)\s+(\S+)\s+([\d.]+)\s+\S+\s+(.*)', line)
            if m:
                for name, pattern in WATCH:
                    if re.search(pattern, m.group(4)):
                        procs[name] += float(m.group(3))
    n = len(busy)
    print('%s: %d samples; whole phone busy %.0f%% of 800%% (min %d, max %d)' % (
        path, n, sum(busy) / n, min(busy), max(busy)))
    print('  per process (mean %% of one core, top-25 only): ' + ', '.join(
        '%s %.1f' % (name, procs[name] / n) for name, _ in WATCH if procs[name]))
    cpu = [max(v) for v in zip(*[temps['CPU%d' % i] for i in range(8)])]
    print('  CPU max temp first %.1f last %.1f peak %.1f; skin first %.1f last %.1f; battery %.1f -> %.1f' % (
        cpu[0], cpu[-1], max(cpu), temps['skin'][0], temps['skin'][-1], battery[0], battery[-1]))


if __name__ == '__main__':
    for p in sys.argv[1:]:
        main(p)
