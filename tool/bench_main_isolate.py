#!/usr/bin/env python3
"""Fails when the app held its main isolate (on Android, the thread that draws
and takes touches) too long while it was watched: performance.md 8.45.

    tool/bench_main_isolate.py <adb serial>[:<local port>] [minutes]

Reads the phone's log over the remote API (Settings > Remote control API on)
for the given minutes (default 3) and counts the stall watch's own lines
(core/lib/src/platform/stall_watch.dart):

    perf: main isolate held 1900ms by ...
    perf: main isolate busy 34% (20.4s/min, ...)

Fails on any hold of 100 ms or more, or any minute more than 25% busy.
Do what is being measured while it runs (start the app, open Telegram
rooms, switch Telegram on); run it before releasing Telegram, receive-door
or Chat changes.
"""
import json
import re
import subprocess
import sys
import time
import urllib.request

HOLD_MS = 100
BUSY_PCT = 25
HELD = re.compile(r'perf: main isolate held (\d+)\s*ms(.*)')
BUSY = re.compile(r'perf: main isolate busy (\d+)%')


def api(port, path):
    with urllib.request.urlopen(f'http://127.0.0.1:{port}{path}', timeout=15) as r:
        return json.loads(r.read() or b'{}')


def lines(port):
    d = api(port, '/api/log?n=3000')
    return [str(x) for x in (d.get('lines', d) if isinstance(d, dict) else d)]


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    parts = sys.argv[1].split(':')
    serial, port = parts[0], int(parts[1]) if len(parts) > 1 else 3460
    minutes = float(sys.argv[2]) if len(sys.argv) > 2 else 3
    subprocess.run(['adb', '-s', serial, 'forward', f'tcp:{port}', 'tcp:3456'],
                   check=True, capture_output=True)
    seen = set(lines(port))
    holds, busy = [], []
    end = time.time() + minutes * 60
    while time.time() < end:
        time.sleep(15)
        for l in lines(port):
            if l in seen:
                continue
            seen.add(l)
            m = HELD.search(l)
            if m:
                holds.append((int(m.group(1)), m.group(2).strip()[:100]))
            m = BUSY.search(l)
            if m:
                busy.append(int(m.group(1)))
    bad_holds = [h for h in holds if h[0] >= HOLD_MS]
    bad_busy = [b for b in busy if b > BUSY_PCT]
    print(f'{len(holds)} holds reported, longest '
          f'{max((h[0] for h in holds), default=0)} ms; busy per minute: {busy}')
    for ms, by in sorted(bad_holds, reverse=True)[:10]:
        print(f'  held {ms} ms {by}')
    if bad_holds or bad_busy:
        print(f'FAIL: {len(bad_holds)} holds of {HOLD_MS} ms or more, '
              f'{len(bad_busy)} minutes over {BUSY_PCT}% busy')
        return 1
    print('ok')
    return 0


if __name__ == '__main__':
    sys.exit(main())
