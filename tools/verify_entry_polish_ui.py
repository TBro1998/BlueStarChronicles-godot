"""Normal-entry UI polish acceptance, isolated Windows sandbox only.

Uses real mouse/key/window input, read-only UI metrics and domain queries. The
sandbox must use a short token TTL and two renderers. Identity outage stops only
the uniquely named sandbox Nakama container; it is always restarted in finally.
"""
from __future__ import annotations
import argparse
import ctypes
from ctypes import wintypes
import json
import time
import subprocess
from pathlib import Path
from tools.verify_m5_ui import Run, physical_control_center, wait_client_window
from tools.native_game_input import windows


class PolishRun(Run):
    def ui(self, name, *args, pid=None):
        # Foreground ownership may race other desktop applications. The input
        # tool refuses delivery; retain each attempt and retry only that refusal.
        import sys
        from tools.go_backend import ROOT
        for attempt in range(3):
            result = subprocess.run([sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid or self.owner),
                '--screenshot', str(self.output / (name + '.png')), *map(str, args)],
                cwd=ROOT, capture_output=True, text=True, timeout=20)
            (self.output / f'{name}-attempt-{attempt}.log').write_text(result.stdout + result.stderr, encoding='utf-8')
            if result.returncode == 0:
                self.actions.append({'action': name, 'unix_ms': time.time_ns() // 1000000, 'pid': pid or self.owner})
                self.save('actions', self.actions)
                return
            if 'refusing input to an unfocused client' not in result.stderr: break
            time.sleep(2)
        raise RuntimeError(f'OS input failed for {name}; attempts preserved')


def latest_sample(run, pid, after=0, mode=None):
    log = run.runtime_path.parent / f'client-{run.clients.index(pid)}.log'
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        rows = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                if line.startswith('CAPACITY_SAMPLE ')]
        if rows and rows[-1]['unix_ms'] > after and rows[-1].get('entry_layout') and (mode is None or rows[-1]['entry_layout']['mode'] == mode):
            return rows[-1]
        time.sleep(.25)
    raise TimeoutError('No fresh entry layout')


def resize(run, pid, logical_width, logical_height):
    latest_sample(run, pid)
    hwnd = wait_client_window(pid, windows)
    api = ctypes.WinDLL('user32')
    api.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
    api.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
    api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    api.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    api.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
    client, outer = wintypes.RECT(), wintypes.RECT()
    api.GetClientRect(hwnd, ctypes.byref(client))
    api.GetWindowRect(hwnd, ctypes.byref(outer))
    width, height = logical_width, logical_height
    stamp = time.time_ns() // 1000000
    api.SetWindowPos(hwnd, 0, 40, 60, width + outer.right - outer.left - client.right,
                     height + outer.bottom - outer.top - client.bottom, 0x14)
    time.sleep(1)
    api.GetClientRect(hwnd, ctypes.byref(client))
    run.save(f'client-{pid}-dimensions', {'width': client.right, 'height': client.bottom})
    return latest_sample(run, pid, stamp)


def click_control(run, pid, key, name):
    layout = latest_sample(run, pid)['entry_layout']
    dimensions = json.loads((run.output / f'client-{pid}-dimensions.json').read_text())
    x, y = physical_control_center(layout['controls'][key], layout['viewport'], dimensions)
    run.ui(name, '--click', x, y, pid=pid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--entered', action='store_true', help='Continue only the window matrix on an already entered isolated sandbox; preserve earlier entry evidence')
    parser.add_argument('--controls-only', action='store_true', help='Continue control/return checks after a separately archived window matrix; implies --entered')
    args = parser.parse_args()
    if args.controls_only: args.entered = True
    run = PolishRun(args.runtime, args.output)
    if not 5 <= run.runtime.get('token_ttl', 0) <= 30:
        raise ValueError('Use sandbox --token-ttl between 5 and 30')
    checks = []
    def check(ok, description):
        checks.append({'passed': bool(ok), 'description': description})
        run.save('checks', checks)
        if not ok: raise AssertionError(description)
    try:
        run.dimensions()
        if not args.entered:
            for pid in run.clients:
                run.ui(f'{pid}-map-zoom', '--click', 31, 90, '--repeat', 10, pid=pid)
                run.ui(f'{pid}-map-pick', '--click', 321, 320, pid=pid)
                run.ui(f'{pid}-colony', '--click', 731, 547, pid=pid)
            time.sleep(run.runtime['token_ttl'] + 3)
            run.lobby_click('claim')
            run.wait(lambda s: s['owner'] is not None)
            check(True, 'Expired idle menu recovers original identity and claims through normal button')
            identity = run.runtime['admission'].removesuffix('-admission') + '-nakama'
            try:
                subprocess.run(['docker', 'stop', identity], check=True, capture_output=True, timeout=20)
                run.lobby_click('register')
                time.sleep(12)
                run.ui('identity-outage-pending')
                check(len(run.state()['residents']) == 0, 'Identity outage does not register an unauthenticated resident')
            finally:
                subprocess.run(['docker', 'start', identity], check=True, capture_output=True, timeout=20)
            time.sleep(3)
            run.lobby_click('refresh')
            run.wait(lambda s: len(s['residents']) == 1)
            run.lobby_click('refresh')
            time.sleep(2)
            check(len(run.state()['residents']) == 1, 'Manual recovery retries pending registration exactly once')
            for count in (2, 3):
                run.lobby_click('register')
                run.wait(lambda s: len(s['residents']) == count)
            run.lobby_click('enter')
            run.wait(lambda s: 'field' in s and len(s['residents']) == 3)
            after = time.time_ns() // 1000000
            run.lobby_click('refresh', pid=run.observer)
            run.lobby_click('enter', pid=run.observer, after=after)
            run.wait_clients(after=after)
            run.save('entry-state', run.state())
            check(True, 'Both renderers enter the real terrain with two players and three residents')
        for pid in run.clients:
            for width, height in (() if args.controls_only else ((960, 640), (1152, 768), (1600, 900))):
                resize(run, pid, width, height)
                for mode in (1, 2, 3):
                    stamp = time.time_ns() // 1000000
                    run.ui(f'{pid}-{width}x{height}-mode-{mode}', '--move', 350, 380, '--key', 48 + mode, pid=pid)
                    sample = latest_sample(run, pid, stamp + 1000, mode=mode - 1)
                    layout = sample['entry_layout']
                    check(layout['mode'] == mode - 1, f'{pid} {width}x{height} mode {mode} keyboard routing')
                    panel = layout['management'] if mode == 3 else layout['build'] if mode == 2 else layout['toolbar']
                    check(panel['left'] >= 0 and panel['top'] >= 0 and panel['left'] + panel['width'] <= layout['viewport'][0] + 1
                          and panel['top'] + panel['height'] <= layout['viewport'][1] + 1,
                          f'{pid} {width}x{height} mode {mode} panel stays inside viewport')
                    run.save(f'{pid}-{width}x{height}-mode-{mode}-metrics', sample)
                dims = json.loads((run.output / f'client-{pid}-dimensions.json').read_text())
                run.ui(f'{pid}-{width}x{height}-management-bottom', '--move', dims['width'] - 90, dims['height'] // 2, '--wheel', -30, pid=pid)
                run.ui(f'{pid}-{width}x{height}-management-top', '--wheel', 30, pid=pid)
            resize(run, pid, 922, 614)
        for pid in run.clients:
            stamp = time.time_ns() // 1000000
            run.ui(f'{pid}-management-control-check', '--move', 400, 380, '--key', 51, pid=pid)
            latest_sample(run, pid, stamp + 1000, mode=2)
        # Verify writing and observation use existing permissions after resize.
        click_control(run, run.owner, 'gather', 'owner-gather')
        selected = latest_sample(run, run.owner)['entry_layout']['selected']
        run.wait(lambda s: s['residents'][selected]['work'] == 'gather_scrap')
        revision = run.state()['field']['task_revision']
        click_control(run, run.observer, 'gather', 'observer-disabled-gather')
        check(run.state()['field']['task_revision'] == revision, 'Observer remains read-only after renderer/window changes')
        click_control(run, run.owner, 'observe_button', 'observe-resident')
        before = run.players()
        time.sleep(3)
        import math
        check(all(math.dist(before[p]['state']['position'], run.players()[p]['state']['position']) < .1 for p in before),
              'Observe resident does not move player')
        for pid in run.clients:
            run.ui(f'{pid}-action-orbit', '--move', 350, 380, '--key', 49, pid=pid)
            run.ui(f'{pid}-rotate', '--key', 81, '--repeat', 6, pid=pid)
            run.ui(f'{pid}-zoom-min', '--wheel', 1, '--repeat', 80, pid=pid)
            time.sleep(1)
            check(latest_sample(run, pid)['camera_distance'] == 20, 'Wheel minimum reaches 20m')
            run.ui(f'{pid}-zoom-max', '--wheel', -1, '--repeat', 80, pid=pid)
            time.sleep(1)
            check(latest_sample(run, pid)['camera_distance'] == 150, 'Wheel maximum reaches 150m')
        # Hold a real key, switch OS focus to the other client, then return.
        import sys
        from tools.go_backend import ROOT
        run.ui('focus-owner-action', '--move', 400, 380, '--key', 49)
        before = run.players()
        owner_id = run.state()['owner']
        with (run.output / 'focus-held-input.log').open('w', encoding='utf-8') as log:
            held = subprocess.Popen([sys.executable, '-m', 'tools.native_game_input', '--pid', str(run.owner),
                '--move', '400', '380', '--key', '87', '--native-events', '--hold-seconds', '6'], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
            time.sleep(2)
            run.ui('focus-switch-observer', '--move', 400, 380, pid=run.observer)
            held.wait(timeout=15)
        check(held.returncode == 0, 'Held key was delivered to verified owner window')
        time.sleep(3)
        stopped = run.players()
        check(math.dist(before[owner_id]['state']['position'], stopped[owner_id]['state']['position']) > 1,
              'Action input moves the local player')
        check(all(math.dist(before[p]['state']['position'], stopped[p]['state']['position']) < .1 for p in before if p != owner_id),
              'Action input never moves another admitted player')
        run.ui('focus-return-owner', '--move', 400, 380)
        time.sleep(3)
        check(math.dist(stopped[owner_id]['state']['position'], run.players()[owner_id]['state']['position']) < .1,
              'OS focus loss and return do not resume held movement')
        # Leave and recover again after another real token expiry.
        owner_id = run.state()['owner']
        epoch = run.players()[owner_id]['owner_epoch']
        run.ui('leave-owner', '--click', 120, 164)
        time.sleep(run.runtime['token_ttl'] + 5)
        run.lobby_click('refresh')
        run.lobby_click('enter')
        deadline = time.monotonic() + 60
        while run.players()[owner_id]['owner_epoch'] <= epoch:
            if time.monotonic() >= deadline: raise TimeoutError('Reentry did not advance owner epoch')
            time.sleep(.5)
        check(len(run.state()['residents']) == 3, 'Expired menu return preserves original identity and resident roster')
        run.save('final-state', run.state())
        recovery = []
        for index in range(2):
            text = (run.runtime_path.parent / f'client-{index}.log').read_text(encoding='utf-8')
            check('SCRIPT ERROR' not in text and '\nERROR:' not in text, f'Client {index} has no script/runtime errors')
            recovery.extend(json.loads(line.split(' ', 1)[1]) for line in text.splitlines() if line.startswith('MENU_IDENTITY_RECOVERY '))
        check(any(row['recovered'] for row in recovery), 'Read-only trace confirms server rejection followed by identity recovery')
        run.save('summary', {'passed': True, 'checks': checks, 'recovery': recovery,
                            'scope': 'Normal graphical entry, OS input and read-only diagnostics; extreme cliffs verified separately',
                            'entry_reused': args.entered, 'matrix_reused': args.controls_only})
    except Exception as exc:
        run.save('summary', {'passed': False, 'checks': checks, 'error': repr(exc)})
        raise


if __name__ == '__main__':
    main()
