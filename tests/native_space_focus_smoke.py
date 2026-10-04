#!/usr/bin/env python3
"""Opt-in live regression: selects desktops, restores the original selection.

Run while no one switches Spaces. Requires enabled native Desktop shortcuts
on macOS 27. Tests distant and empty desktop selection through the real IPC.
"""
import argparse
import json
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--binary', default=str(Path.home() / '.local/bin/yabai'))
parser.add_argument('--all-displays', action='store_true', help='Check every ordinary desktop on each connected display.')
parser.add_argument('--expect-layout', help='Required ordinary Space counts in display index order, e.g. 3,3,3 or 9. Refuse a partial topology before switching.')
args = parser.parse_args()


def spaces():
    return json.loads(subprocess.check_output([args.binary, '-m', 'query', '--spaces'], timeout=3))


def select(target):
    started = time.monotonic()
    result = subprocess.run([args.binary, '-m', 'space', '--focus', str(target['index'])],
                            capture_output=True, text=True, timeout=2)
    live = spaces()
    actual = next(s for s in live if s['has-focus'])
    # Display focus is delivered asynchronously by macOS. In particular an
    # already visible empty desktop has no Space transition to wait on, so the
    # query's cached has-focus notification may trail IPC completion by ~100ms.
    deadline = time.monotonic() + .5
    while not result.returncode and actual['id'] != target['id'] and time.monotonic() < deadline:
        time.sleep(.01)
        live = spaces()
        actual = next(s for s in live if s['has-focus'])
    elapsed = time.monotonic() - started
    if result.returncode or actual['id'] != target['id']:
        raise RuntimeError(f"FAIL target={target['index']} actual={actual['index']}: " + result.stdout.strip() + result.stderr.strip())
    for original in before:
        if original['display'] != target['display']:
            current = next(s for s in live if s['id'] == original['id'])
            if current['is-visible'] != original['is-visible']:
                raise RuntimeError('FAIL: another display changed its visible Space')
    print(f"PASS target={target['index']} empty={not target['windows']} elapsed={elapsed:.2f}s")


initial = spaces()
displays = json.loads(subprocess.check_output([args.binary, '-m', 'query', '--displays'], timeout=3))
counts = [sum(s['display'] == d['index'] and not s['is-native-fullscreen'] for s in initial)
          for d in sorted(displays, key=lambda d: d['index'])]
layout = ','.join(map(str, counts))
if args.expect_layout:
    try:
        expected = [int(n) for n in args.expect_layout.split(',')]
        if any(n < 1 for n in expected): raise ValueError
    except ValueError:
        parser.error('--expect-layout requires positive comma-separated counts')
    if counts != expected:
        raise SystemExit(f'FAIL layout expected={args.expect_layout} actual={layout} (ordinary Spaces per display)')
print(f'Topology: ordinary Spaces per display={layout}', flush=True)
baseline = next(s for s in initial if s['has-focus'])
if args.all_displays and any(s['is-visible'] and s['is-native-fullscreen'] for s in initial):
    raise SystemExit('Leave fullscreen on every display first; this backend cannot restore fullscreen Spaces.')
local = sorted((s for s in initial if s['display'] == baseline['display'] and not s['is-native-fullscreen']), key=lambda s: s['index'])
if baseline['is-native-fullscreen'] or len(local) < 2:
    raise SystemExit('Requires an ordinary desktop and another desktop on its display.')
targets = sorted((s for s in initial if not s['is-native-fullscreen']), key=lambda s: s['index']) if args.all_displays else [local[0], local[-1]]
empty = next((s for s in local if not s['windows']), None)
if empty and not args.all_displays:
    targets.append(empty)
try:
    for target in targets:
        before = spaces()
        if next(s for s in before if s['has-focus'])['id'] != target['id']:
            select(target)
finally:
    # Restore every display, then the original active display. Preserve a
    # fullscreen baseline on other displays by rejecting that topology up front.
    restore = [s for s in initial if s['is-visible']] + [baseline] if args.all_displays else [baseline]
    for target in restore:
        before = spaces()
        if next(s for s in before if s['has-focus'])['id'] != target['id']:
            select(target)
