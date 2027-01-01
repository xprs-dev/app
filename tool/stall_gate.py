#!/usr/bin/env python3
"""The stall gate: fails when the app held the thread that draws.

    tool/stall_gate.py run <adb serial>[:<local port>] [--steps FILE] [--seconds N]
    tool/stall_gate.py check        (release.sh: is there a pass for this code?)

`run` drives a phone through the same actions every time, after a fresh
start of the app, and reads what the app said about itself while it did
them (docs/performance.md 8.50):

    1. stop the app, start it, wait until its remote API answers
    2. open every installed wapp for a few seconds and go back
    3. the taps of --steps, when given (tool/stall_gate/<device>.json: send a
       mail, open a room, whatever the device has data for)

The log is read every 5 s during the whole run, and every line of it counts,
those of the start too.

It fails on any of:

    perf: main isolate held N ms ...       N >= 100   (stall_watch.dart)
    perf: frame N ms ...                   N >= 250   (launcher_app.dart)
    the remote API not answering within 10 s with a wapp open
    Choreographer: Skipped N frames        N >= 30    (logcat)

and writes build/stall_gate.json: the device, what it ran, every finding,
and the commits of the app, the core and reticulum-dart it was run for.
`check` passes when that record is a pass and none of `lib/` or `assets/`
changed in any of the three since; release.sh asks it before a release.

The phone should hold a profile of real size: a store that takes no time
with three test files is the case this gate exists for. The remote API must
be on (Settings > Remote control API). Nothing is sent anywhere by steps 1
and 2; a steps file says what its own taps send.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

HOLD_MS = 100
FRAME_MS = 250
SKIPPED = 30
HELD = re.compile(r'perf: main isolate held (\d+)\s*ms(.*)')
MORE = re.compile(r'perf: main isolate held more than .*')
FRAME = re.compile(r'perf: frame (\d+)\s*ms(.*)')
SKIP = re.compile(r'Skipped (\d+) frames')
PKG = 'com.xprs.app'
HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
RECORD = os.path.join(APP, 'build', 'stall_gate.json')
REPOS = {'app': APP,
         'core': os.path.join(APP, '..', 'core'),
         'reticulum-dart': os.path.join(APP, '..', 'reticulum-dart')}
WATCHED = ['lib', 'assets']


def git(repo, *args):
    return subprocess.run(['git', '-C', repo, *args], capture_output=True,
                          text=True)


def commits():
    return {n: git(p, 'rev-parse', 'HEAD').stdout.strip()
            for n, p in REPOS.items()}


class Phone:
    def __init__(self, serial, port):
        self.serial, self.port = serial, port
        self.late = []

    def adb(self, *args, check=False):
        return subprocess.run(['adb', '-s', self.serial, *args],
                              capture_output=True, text=True, check=check)

    def api(self, path, body=None, timeout=15):
        req = urllib.request.Request(
            f'http://127.0.0.1:{self.port}{path}',
            data=None if body is None else json.dumps(body).encode(),
            method='GET' if body is None else 'POST')
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read() or b'{}')

    def ask(self, what, path, body=None, timeout=30):
        """An API call that may be late: None, and a line in [late], when
        the app did not answer in [timeout] seconds."""
        t = time.time()
        try:
            return self.api(path, body, timeout)
        except Exception as e:
            self.late.append(f'no answer to {what} after '
                             f'{time.time() - t:.0f} s ({type(e).__name__})')
            return None

    def launch(self, name):
        """Opens a wapp. The API answers only when its page is left, so the
        ask runs beside this script and its answer is not waited for."""
        import threading

        self.left = threading.Event()

        def go(left):
            try:
                self.api('/api/launch', {'wapp': name}, 300)
            except Exception:
                pass
            left.set()
        threading.Thread(target=go, args=(self.left,), daemon=True).start()

    def leave(self, name):
        """Back, until the page says it was left (a wapp may use the first
        Back for a panel of its own). Three at most, then it is a finding:
        a page left open keeps ticking under everything measured after."""
        for _ in range(3):
            self.adb('shell', 'input', 'keyevent', '4')
            if self.left.wait(2.5):
                return
        self.late.append(f'the page of {name} did not close after Back three times')

    def watch(self):
        """Reads the log every 5 s for as long as the run takes: the ring of
        the app holds about a minute, and the stops of the start were gone when
        only the end of the run was read (2027-01-01)."""
        import threading

        self.seen, self.done, self.reads = {}, threading.Event(), 0

        def go():
            while True:
                try:
                    self.seen.update(dict.fromkeys(self.log()))
                    self.reads += 1
                except Exception:
                    pass
                if self.done.wait(5):
                    return
        self.watcher = threading.Thread(target=go, daemon=True)
        self.watcher.start()

    def log(self):
        d = self.api('/api/log?n=3000')
        return [str(x) for x in (d.get('lines', d) if isinstance(d, dict) else d)]


def wait_api(phone, seconds):
    """The API answers: one ask a second until the deadline (a start has no
    event this script could listen to)."""
    end = time.time() + seconds
    while time.time() < end:
        try:
            phone.api('/api/status', timeout=4)
            return True
        except Exception:
            time.sleep(1)
    return False


def run(args):
    parts = args.device.split(':')
    phone = Phone(parts[0], int(parts[1]) if len(parts) > 1 else 3461)
    steps = []
    if args.steps:
        with open(args.steps) as f:
            steps = json.load(f)
    ran = []
    phone.adb('forward', f'tcp:{phone.port}', 'tcp:3456', check=True)
    # With the screen off nothing is drawn and no key arrives: such a run
    # measured nothing (2027-01-01).
    phone.adb('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')
    phone.adb('shell', 'wm', 'dismiss-keyguard')
    phone.adb('shell', 'am', 'force-stop', PKG)
    since = phone.adb('shell', 'date', "+'%m-%d %H:%M:%S.000'").stdout.strip().strip("'")
    phone.adb('shell', 'monkey', '-p', PKG, '-c',
              'android.intent.category.LAUNCHER', '1')
    started = time.time()
    if not wait_api(phone, 120):
        print('FAIL: the app did not answer on its remote API within 120 s '
              '(is Settings > Remote control API on?)')
        return 2
    phone.watch()
    ran.append(f'start: API up after {time.time() - started:.0f} s')
    time.sleep(args.seconds)
    names = [w['name'] for w in (phone.ask('the wapp list', '/api/wapps') or {}).get('wapps', [])
             if w.get('kind', 'app') == 'app']
    for name in names:
        phone.launch(name)
        time.sleep(args.seconds)
        # Still answering with that wapp open?
        phone.ask(f'the status with {name} open', '/api/status', timeout=10)
        phone.leave(name)
        ran.append(f'open {name}')
    for s in steps:
        # {"do": "launch"|"tap"|"text"|"key"|"wait", ...}; "say" names it.
        do = s.get('do')
        if do == 'launch':
            phone.launch(s['wapp'])
        elif do == 'tap':
            phone.adb('shell', 'input', 'tap', str(s['x']), str(s['y']))
        elif do == 'text':
            phone.adb('shell', 'input', 'text', s['text'].replace(' ', '%s'))
        elif do == 'key':
            phone.adb('shell', 'input', 'keyevent', str(s['key']))
        time.sleep(float(s.get('wait', 1.5)))
        if s.get('say'):
            ran.append(s['say'])
    time.sleep(5)
    found = list(phone.late)
    if 'mAwake=true' not in phone.adb('shell', 'dumpsys', 'window').stdout:
        found.append('the screen was off at the end: keep the phone on its charger, '
                     'and awake')
    lines = []
    for _ in range(3):
        try:
            lines = phone.log()
            break
        except Exception:
            time.sleep(5)
    else:
        found.append('no answer to the log read, three times')
    phone.done.set()
    phone.watcher.join(20)
    if phone.reads < 3:
        found.append(f'the log was read {phone.reads} times during the run: '
                     'what stood in it is not known')
    # Every line of the run, the start included, each once.
    lines = sorted({**phone.seen, **dict.fromkeys(lines)})
    for l in lines:
        m = HELD.search(l)
        if m and int(m.group(1)) >= HOLD_MS:
            found.append(f'held {m.group(1)} ms {m.group(2).strip()[:140]}')
        m = MORE.search(l)
        if m:
            found.append(m.group(0)[6:])
        m = FRAME.search(l)
        if m and int(m.group(1)) >= FRAME_MS:
            found.append(f'frame {m.group(1)} ms {m.group(2).strip()[:80]}')
    cat = phone.adb('logcat', '-d', '-T', since, '-s', 'Choreographer:I').stdout
    for l in cat.splitlines():
        m = SKIP.search(l)
        if m and int(m.group(1)) >= SKIPPED:
            found.append(f'skipped {m.group(1)} frames')
    version = phone.adb('shell', 'dumpsys', 'package', PKG).stdout
    vc = re.search(r'versionCode=(\d+)', version)
    record = {
        'pass': not found,
        'at': time.strftime('%Y-%m-%d %H:%M:%S'),
        'device': phone.serial,
        'versionCode': vc.group(1) if vc else '',
        'commits': commits(),
        'ran': ran,
        'found': found,
    }
    os.makedirs(os.path.dirname(RECORD), exist_ok=True)
    with open(RECORD, 'w') as f:
        json.dump(record, f, indent=1)
    print(f'{len(ran)} steps on {phone.serial} (versionCode '
          f'{record["versionCode"]}); {len(found)} findings')
    for x in found[:40]:
        print(f'  {x}')
    print('ok' if not found else 'FAIL: the thread that draws was held')
    return 0 if not found else 1


def check(_):
    if not os.path.exists(RECORD):
        print('stall gate: no run recorded (tool/stall_gate.py run <serial>)')
        return 1
    with open(RECORD) as f:
        rec = json.load(f)
    if not rec.get('pass'):
        print(f'stall gate: the last run failed ({rec.get("at")}): '
              f'{len(rec.get("found", []))} findings')
        return 1
    for name, repo in REPOS.items():
        was = rec.get('commits', {}).get(name, '')
        if not was:
            print(f'stall gate: the record names no commit of {name}')
            return 1
        d = git(repo, 'diff', '--quiet', was, 'HEAD', '--', *WATCHED)
        if d.returncode != 0:
            print(f'stall gate: {name} changed under lib/ or assets/ since '
                  f'the run of {rec.get("at")} ({was[:9]}); run it again')
            return 1
    print(f'stall gate: passed {rec.get("at")} on {rec.get("device")}')
    return 0


def main():
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sub = p.add_subparsers(dest='cmd', required=True)
    r = sub.add_parser('run')
    r.add_argument('device')
    r.add_argument('--steps')
    r.add_argument('--seconds', type=float, default=5,
                   help='how long each wapp stays open')
    r.set_defaults(fn=run)
    c = sub.add_parser('check')
    c.set_defaults(fn=check)
    a = p.parse_args()
    return a.fn(a)


if __name__ == '__main__':
    sys.exit(main())
