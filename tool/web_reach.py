#!/usr/bin/env python3
"""What the web build pulls in that it cannot compile.

Walks the imports from lib/main.dart as the web takes them (conditional imports
included) and fails when it meets a package or library the JavaScript build
refuses. A `flutter build web` says so after four minutes, on CI, after the
push (2026-12-29: `station_host.dart` imported the shelf of torrents, and with it
zx's archives, whose 64-bit constants JavaScript cannot hold). This says so in a
second, with the way it got there.

    python3 tool/web_reach.py
"""
import collections
import os
import re
import sys

APP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOTS = {
    'package:xprs/': APP + '/lib/',
    'package:xprs_core/': APP + '/../core/lib/',
    'package:reticulum/': APP + '/../reticulum-dart/lib/',
}
# The archives of zx: xxhash64 and the zpaq code. The database (zx/zxdb.dart) is fine.
REFUSED = {'package:zx/zx.dart'}
LINE = re.compile(r"^(?:import|export|part)\s+'([^']+)'((?:\s*if\s*\([^)]*\)\s*'[^']+')*)", re.M)
COND = re.compile(r"if\s*\(([^)]*)\)\s*'([^']+)'")


def resolve(cur, uri):
    for prefix, root in ROOTS.items():
        if uri.startswith(prefix):
            return os.path.normpath(root + uri[len(prefix):])
    if uri.startswith(('package:', 'dart:')):
        return uri
    return os.path.normpath(os.path.join(os.path.dirname(cur), uri))


def main():
    start = APP + '/lib/main.dart'
    came = {start: None}
    todo = collections.deque([start])
    bad = 0
    while todo:
        f = todo.popleft()
        if not os.path.exists(f):
            continue
        for m in LINE.finditer(open(f, encoding='utf-8').read()):
            uri = m[1]
            for c in COND.finditer(m[2] or ''):
                if re.search(r'js_interop|library\.html|library\.js', c[1]):
                    uri = c[2]
                    break
            t = resolve(f, uri)
            if t in REFUSED:
                bad += 1
                print(f'{t} is in the web build, by:')
                at = f
                while at:
                    print('   ' + os.path.relpath(at, APP))
                    at = came[at]
            if t in came:
                continue
            came[t] = f
            if t.startswith('/'):
                todo.append(t)
    print(f'web_reach: {len(came)} files, ' + (f'{bad} refused' if bad else 'clean'))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
