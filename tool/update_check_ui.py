#!/usr/bin/env python3
"""update_check_ui.py <from> <to> <out dir> -- the update as a person does it.

Part of update_check.sh, on the same emulator, with <from> just installed:
makes a profile through the first-start screens, opens Updates, turns on beta
versions, lets the app find and download <to>, taps Install and the button of
Android, and checks that the new version opens with the same callsign.
Every step leaves a screenshot. Exit 1 on the first step that does not happen.
"""
import re, subprocess, sys, time
import xml.etree.ElementTree as ET

FROM, TO, OUT = sys.argv[1:4]
PKG = 'com.xprs.app'
n = 0
W, H = 0, 0
MENU = r'^(Menu|Open navigation menu)$'


def sh(*a, t=60):
    try:
        return subprocess.run(['adb', *a], capture_output=True, timeout=t).stdout
    except subprocess.TimeoutExpired:
        return b''


def shell(c, t=60):
    return sh('shell', c, t=t).decode(errors='replace').replace('\r', '')


def shot(name):
    global n
    n += 1
    open(f'{OUT}/ui-{FROM}-{n:02d}-{name}.png', 'wb').write(
        sh('exec-out', 'screencap', '-p'))


def screen():
    """[(text, x, y)] of what is on the screen, top to bottom."""
    shell('rm -f /sdcard/u.xml; uiautomator dump /sdcard/u.xml')
    x = shell('cat /sdcard/u.xml')
    out = []
    try:
        for e in ET.fromstring(x[x.index('<'):]).iter('node'):
            t = e.get('text') or e.get('content-desc') or ''
            b = [int(v) for v in re.findall(r'\d+', e.get('bounds') or '')]
            if t and len(b) == 4:
                out.append((t, (b[0] + b[2]) // 2, (b[1] + b[3]) // 2, e))
    except (ValueError, ET.ParseError):
        pass
    return out


def swipe(up=True):
    """A page further down (or back up), whatever the size of the screen."""
    global W, H
    if not W:
        W, H = map(int, re.findall(r'(\d+)x(\d+)', shell('wm size'))[-1])
    a, b = (int(H * .75), int(H * .3)) if up else (int(H * .3), int(H * .75))
    shell(f'input swipe {W // 2} {a} {W // 2} {b} 300')


def find(pat, wait=30, scroll=False):
    end = time.time() + wait
    while True:
        s = screen()
        for t in s:
            if re.search(pat, t[0], re.M):
                return t
        if time.time() > end:
            return None
        if scroll:
            swipe()
        time.sleep(1.5)


def tap(pat, wait=30, scroll=False, must=True):
    t = find(pat, wait, scroll)
    if t:
        shell(f'input tap {t[1]} {t[2]}')
        time.sleep(2)
        return t
    if must:
        fail(f'nothing on the screen says "{pat}"')
    return None


def fail(why):
    shot('failed')
    print('on the screen:', [t[0][:80] for t in screen()])
    print(f'{why}')
    sys.exit(1)


def version():
    m = re.search(r'versionName=(\S+)', shell(f'dumpsys package {PKG}'))
    return m.group(1) if m else ''


def launch():
    shell(f'monkey -p {PKG} -c android.intent.category.LAUNCHER 1')


# The "App installed" window of an earlier round would be shown again.
shell('for p in com.google.android.packageinstaller com.android.packageinstaller; do am force-stop $p; done')

# What a person allows with a tap in the settings of Android.
shell(f'appops set {PKG} REQUEST_INSTALL_PACKAGES allow')
launch()
time.sleep(15)

# First start: the permissions, the callsign, the short tour.
call = ''
for _ in range(40):
    s = screen()
    text = '\n'.join(t[0] for t in s)
    if re.search(MENU, text, re.M):
        break
    m = re.search(r'\bX1[A-Z0-9]{3,5}\b', text)
    if m:
        call = m.group(0)
    # "Not now" first: the page that offers a backup of the key has an "Allow"
    # that waits for a passphrase.
    for pat in (r'^While using the app$', r'^Not now$', r'^Allow$',
                r'^Continue with fewer features$', r'^Continue$',
                r'^Get started$', r'^Next$', r'^Skip$', r'^OK$'):
        b = [t for t in s if re.search(pat, t[0], re.M)]
        if b:
            shot(re.sub(r'\W+', '-', pat).strip('-').lower())
            shell(f'input tap {b[-1][1]} {b[-1][2]}')
            break
    else:
        swipe()
    time.sleep(3)
else:
    fail('the first-start screens did not end')
if not call:
    fail('no callsign was shown')
shot('home')
print('profile', call)

# Updates.
tap(MENU)
tap(r'^Updates')
t = find(r'Beta versions', 30, scroll=True) or fail('no Beta versions switch')
if t[3].get('checked') != 'true':
    shell(f'input tap {t[1]} {t[2]}')
    time.sleep(3)
shot('updates')
swipe(up=False)
tap(r'^Check now', 20, must=False)
end, ready = time.time() + 900, False
while time.time() < end:
    s = screen()
    text = '\n'.join(t[0] for t in s)
    if 'not signed like this app' in text:
        fail('refused: not signed like this app')
    b = [t for t in s if re.search(rf'Install {re.escape(TO)}', t[0])]
    if b:
        ready = True
        break
    d = [t for t in s if re.search(r'^Download now', t[0], re.M)]
    if d:
        shot('available')
        shell(f'input tap {d[0][1]} {d[0][2]}')
    time.sleep(5)
if not ready:
    fail(f'{TO} was never ready to install')
shot('ready')
shell(f'input tap {b[-1][1]} {b[-1][2]}')
time.sleep(4)
shot('android-asks')
tap(r'^(Update|Install|UPDATE|INSTALL)$', 60)
end = time.time() + 240
while time.time() < end and version() != TO:
    time.sleep(3)
if version() != TO:
    fail(f'Android still says {version()}')
time.sleep(5)
shot('installed')
tap(r'^(Done|DONE)$', 20, must=False)
launch()
time.sleep(20)
if not find(rf'\b{call}\b', 60):
    fail(f'{call} is not there after the update')
shot('after')
tap(MENU)
if not find(rf'Version {re.escape(TO)}', 20):
    fail(f'the menu does not say Version {TO}')
shot('menu-after')
print(f'{call} is still there on {TO}')
