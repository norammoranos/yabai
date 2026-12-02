"""Create two disposable windows on a native Space without other tiled windows.
Restores original Space, focus and mouse-follow setting, closes only fixture.
"""
import json
import plistlib
from pathlib import Path
import select
import shutil
import subprocess
import time
import tempfile

root = Path(__file__).resolve().parent
binary = str(Path.home() / '.local/bin/yabai')


def run(*args):
    return subprocess.check_output([binary, '-m', *map(str, args)], text=True, timeout=5)


def query(kind):
    return json.loads(run('query', '--' + kind))


spaces = query('spaces')
existing = query('windows')
original = next(s['index'] for s in spaces if s['has-focus'])
focused = next((w['id'] for w in existing if w['has-focus']), None)
candidates = [s for s in spaces if not s['is-native-fullscreen'] and s['type'] == 'bsp' and
              not any(w['space'] == s['index'] and w.get('has-ax-reference') and not
                      (w['is-floating'] or w['is-minimized'] or w['is-hidden']) for w in existing)]
empty = next((s for s in candidates if s['has-focus']), next(iter(candidates), None))
if not empty:
    raise SystemExit('Для проверки нужен пустой Space BSP.')
mode = run('config', 'focus_follows_mouse').strip()
process = None
bundle = tempfile.TemporaryDirectory(prefix='yabai-hidden-fixture-')
contents = Path(bundle.name) / 'Yabai Tile Fixture.app/Contents'
(contents / 'MacOS').mkdir(parents=True)
executable = contents / 'MacOS/hidden-tile-fixture'
shutil.copy2(root / 'bin/hidden-tile-fixture', executable)
(contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.ossettings.yabai-hidden-fixture',
    'CFBundleName': 'Yabai Tile Fixture', 'CFBundleExecutable': 'hidden-tile-fixture',
    'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1', 'NSHighResolutionCapable': True}))
results = []


def wait_for(predicate, timeout=3):
    deadline = time.monotonic() + timeout
    while True:
        rows = query('windows')
        if predicate(rows):
            return rows
        if time.monotonic() >= deadline:
            return rows
        time.sleep(.1)


try:
    run('config', 'focus_follows_mouse', 'off')
    if empty['index'] != original:
        run('space', '--focus', empty['index'])
    time.sleep(.3)
    process = subprocess.Popen([str(executable)], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if not select.select([process.stdout], [], [], 8)[0]:
        raise RuntimeError('Fixture did not launch')
    pid, a, b = map(int, process.stdout.readline().split())
    rows = wait_for(lambda rows: all(any(w['id'] == i and w['split-type'] != 'none' for w in rows) for i in (a, b)), timeout=8)
    initial = {w['id']: w for w in rows if w['id'] in (a, b)}
    if len(initial) != 2 or not all(w['split-type'] != 'none' for w in initial.values()):
        print(json.dumps({'fixture_pid': pid, 'fixture_windows': [{k:w.get(k) for k in
              ('id', 'app', 'space', 'role', 'subrole', 'has-ax-reference', 'split-type', 'is-visible', 'is-floating', 'can-move', 'can-resize')}
              for w in rows if w['pid'] == pid]}, indent=2))
        raise RuntimeError('Fixture not tiled')
    time.sleep(.3)
    initial = {w['id']: w for w in query('windows') if w['id'] in (a, b)}
    f1, f2 = initial[a]['frame'], initial[b]['frame']
    full = {'x': min(f1['x'], f2['x']), 'y': min(f1['y'], f2['y'])}
    full['w'] = max(f1['x'] + f1['w'], f2['x'] + f2['w']) - full['x']
    full['h'] = max(f1['y'] + f1['h'], f2['y'] + f2['h']) - full['y']

    def settled(rows, command, visible):
        current = {w['id']: w for w in rows if w['id'] in (a, b)}
        wa, wb = current.get(a), current.get(b)
        if not wa:
            return False
        if command == 'close':
            b_ok = wb is None or (not wb['is-visible'] and wb['split-type'] == 'none')
        else:
            b_ok = bool(wb and wb['is-visible'] == visible and (wb['split-type'] != 'none') == visible)
        if not b_ok:
            return False
        if command == 'hide':
            return not wa['is-visible'] and wa['split-type'] == 'none'
        if not visible:
            return wa['split-type'] == 'none' and all(abs(wa['frame'][k] - full[k]) <= 2 for k in full)
        return wa['is-visible'] and wa['split-type'] != 'none' and (
            min(wa['frame']['x'] + wa['frame']['w'], wb['frame']['x'] + wb['frame']['w']) - max(wa['frame']['x'], wb['frame']['x']) <= 2 or
            min(wa['frame']['y'] + wa['frame']['h'], wb['frame']['y'] + wb['frame']['h']) - max(wa['frame']['y'], wb['frame']['y']) <= 2)

    for command, visible in [('rawout', False), ('rawin', True), ('out', False), ('in', True),
                             ('min', False), ('demin', True), ('hide', False), ('unhide', True), ('close', False)]:
        process.stdin.write(command + '\n')
        process.stdin.flush()
        rows = wait_for(lambda rows: settled(rows, command, visible))
        current = {w['id']: w for w in rows if w['id'] in (a, b)}
        state = current.get(b)
        ok = settled(rows, command, visible)
        results.append({'operation': command, 'visible': state['is-visible'] if state else None,
                        'split': state['split-type'] if state else None,
                        'neighbor_frame': current.get(a, {}).get('frame'), 'pass': ok})
finally:
    if process:
        if process.poll() is None:
            process.stdin.write('quit\n')
            process.stdin.flush()
            process.wait(timeout=5)
        process.stdin.close()
        process.stdout.close()
    if json.loads(run('query', '--spaces', '--space'))['index'] != original:
        run('space', '--focus', original)
    if focused:
        run('window', focused, '--focus')
    run('config', 'focus_follows_mouse', 'off' if mode == 'disabled' else mode)
    bundle.cleanup()
print(json.dumps({'cases': results, 'pass': all(r['pass'] for r in results)}, ensure_ascii=False, indent=2))
raise SystemExit(0 if results and all(r['pass'] for r in results) else 1)
