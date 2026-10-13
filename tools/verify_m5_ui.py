"""M5 normal-entry Windows UI soak; isolated Docker sandboxes only.

Uses actual map/colony menus and OS input, read-only SQL, and opt-in runtime
metrics. No fixtures, test RPCs or inventory writes. Coordinates are explicitly
for a 922x614 physical client (1152x768 at Windows 125%); refuse other sizes.
Every invocation needs a new output directory. Failed evidence is preserved.
"""
from __future__ import annotations
import argparse
import concurrent.futures
import ctypes
from ctypes import wintypes
import json
import math
from pathlib import Path
import subprocess
import sys
import threading
import time

from tools.go_backend import ROOT
from tools.resident_endurance import working_set
from tools.verify_construction_ui import assert_conserved


def scrap_equivalent(items):
    return items.get('scrap', 0) + 2 * items.get('alloy', 0)


def scrap_total(state):
    """Block scrap ledger in scrap equivalents (1 alloy = 2 scrap).

    Portable backpacks are outside the block: digging into one, withdrawing
    from a base and paying for an outpost core from one move scrap across the
    boundary and are recorded by their own block counters.
    """
    field = state.get('field', {})
    snap = field.get('snapshot', {})
    escrow = (snap.get('stock', 0) + snap.get('dropped', 0) +
              sum(u['cargo'] + int(u['reserved']) for u in snap.get('units', {}).values()))
    if not field:
        escrow = sum(u['cargo'] + int(u['reserved']) for u in state.get('dormant_field', {}).get('units', {}).values())
    buildings = state.get('construction', {}).get('buildings', {})
    spent = sum(b['cost'] for b in buildings.values()
                if b['status'] != 'cancelled' and b.get('type') != 'outpost_core')
    industry = state.get('industry', {})
    processing = 2 if industry.get('order', {}).get('phase') in ('input', 'output') else 0
    inventories = [state['inventory']]
    adjustment = 0
    if 'campaign' in state:
        campaign = state['campaign']
        inventories = [a['inventory'] for a in campaign['assets'].values()]
        vehicles = industry.get('vehicles', {}).values()
        adjustment = (campaign.get('lost_scrap_equivalent', 0) - campaign.get('issued_scrap', 0)
                      + campaign.get('exported_scrap', 0) - campaign.get('imported_scrap', 0)
                      + campaign.get('outpost_scrap_spent', 0)
                      + 2 * (industry.get('repair_alloy_spent', 0) - industry.get('defense_rewards', 0))
                      + industry.get('armor_scrap_spent', 0)
                      + industry.get('vehicle_scrap_spent', 0) + 2 * industry.get('vehicle_alloy_spent', 0)
                      + sum(v.get('cargo', {}).get('scrap', 0) for v in vehicles)
                      + industry.get('dug_scrap', 0)
                      + scrap_equivalent(industry.get('resident_spawn_spent', {}))
                      + scrap_equivalent(industry.get('stash_withdrawn', {}))
                      - scrap_equivalent(industry.get('stash_deposited', {})))
    return (state['resources']['scrap'] + sum(scrap_equivalent(i) for i in inventories)
            + escrow + spent + processing + 2*industry.get('medical_alloy_spent', 0) + adjustment)


def delivery_advanced(before, after):
    """Production may immediately consume delivered scrap; inventory is not a counter."""
    old, new = before.get('field', {}), after.get('field', {})
    return bool(old and new and old['generation'] == new['generation'] and
                new['revision'] > old['revision'] and
                new['snapshot']['delivered'] > old['snapshot']['delivered'])


def assert_sample(state, initial):
    assert_conserved(state, initial['total'])
    assert sorted(state['residents']) == initial['residents'], 'Resident roster changed'
    field = state['field']
    assert field['online'] and field['generation'] == initial['generation'], 'Occupied block slept or redeployed'
    assert sorted(field['snapshot']['units']) == initial['residents']


def physical_control_center(control, viewport, dimensions):
    """Convert read-only Godot logical layout into this window's OS coordinates."""
    if len(viewport) != 2 or min(viewport) <= 0: raise ValueError('Invalid logical viewport')
    x = round(control['x'] * dimensions['width'] / viewport[0])
    y = round(control['y'] * dimensions['height'] / viewport[1])
    if not 0 <= x < dimensions['width'] or not 0 <= y < dimensions['height']:
        raise ValueError('Control is outside the actual client window')
    return x, y


def wait_client_window(pid, enumerate_windows, timeout=90):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        matches = [handle for handle, process, _ in enumerate_windows() if process == pid]
        if matches:
            return matches[0]
        time.sleep(.25)
    raise TimeoutError(f'Graphical client window did not appear for PID {pid}')


class Run:
    def __init__(self, runtime, output):
        self.runtime_path, self.output = runtime, output
        self.runtime = json.loads(runtime.read_text())
        if not all(self.runtime[k].startswith('bsc-normal-') for k in ('admission', 'network', 'block_container')):
            raise ValueError('Only isolated normal-entry sandboxes are supported')
        if not self.runtime.get('performance_probe'):
            raise ValueError('Launch sandbox with --performance-probe')
        self.clients = self.runtime['clients']
        if len(self.clients) not in (2, 4) or len(set(self.clients)) != len(self.clients):
            raise ValueError('Requires two or four distinct graphical clients')
        self.owner, self.observer = self.clients[:2]
        self.observers = self.clients[1:]
        self.output.mkdir(parents=True, exist_ok=False)
        self.actions = []
        self.initial = None
        self.started = None
        self.stop = threading.Event()
        self.monitor_error = None

    def check_monitor(self):
        if self.monitor_error is not None: raise RuntimeError('Soak monitor failed: ' + repr(self.monitor_error))

    def map_click(self, button='confirm', pid=None, after=0):
        """Click a control on the strategic map, waiting for fresh layout evidence.

        Entry is no longer a colony menu: the map's confirm button is the only way
        into a block, and both map and M-key overlay report through MAP_UI_READY.
        """
        pid = pid or self.owner
        index = self.runtime['clients'].index(pid)
        log = self.runtime_path.parent / f'client-{index}.log'
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            self.check_monitor()
            rows = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                    if line.startswith('MAP_UI_READY ')]
            if rows and rows[-1]['unix_ms'] > after:
                row = rows[-1]
                control = row['buttons'][button]
                if not control['disabled']:
                    viewport = row['viewport']
                    # Godot canvas_items uses its logical viewport, OS input uses physical pixels.
                    dimensions = json.loads((self.output / f'client-{pid}-dimensions.json').read_text())
                    x, y = physical_control_center(control, viewport, dimensions)
                    stamp = time.time_ns() // 1000000
                    self.ui(f'map-{button}-{len(self.actions)}', '--click', x, y, pid=pid)
                    return stamp
            time.sleep(.5)
        raise TimeoutError(f'Map {button} never became ready for PID {pid}')

    def wait_clients(self, count=None, after=0):
        count = len(self.clients) if count is None else count
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            self.check_monitor()
            latest = []
            for index in range(len(self.clients)):
                log = self.runtime_path.parent / f'client-{index}.log'
                rows = [json.loads(line.split('CAPACITY_SAMPLE ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                        if line.startswith('CAPACITY_SAMPLE ')]
                latest.append(rows[-1] if rows else {})
            if all(r.get('unix_ms', 0) > after and r.get('running') and r.get('players') == count
                   and r.get('view') for r in latest): return
            time.sleep(.5)
        raise TimeoutError('All normal-entry clients did not confirm the active roster')

    def save(self, name, data):
        (self.output / (name + '.json')).write_text(json.dumps(data, indent=2), encoding='utf-8')

    def query(self, sql, database='domain'):
        return json.loads(subprocess.check_output(['docker', 'exec', self.runtime['admission'], '/app/bsc-backend',
            'inspect', '--database', database, '--query', sql], text=True, timeout=15))

    def state(self):
        result = json.loads(self.query('SELECT state FROM colonies')[0][0])
        if self.initial: assert_conserved(result, self.initial['total'])
        return result

    def players(self):
        return {r[0]: json.loads(r[1]) for r in self.query('SELECT player,payload FROM player_records', 'players')}

    def ui(self, name, *args, pid=None):
        subprocess.run([sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid or self.owner),
            '--screenshot', str(self.output / (name + '.png')), *map(str, args)], check=True, cwd=ROOT, timeout=20)
        self.actions.append({'action': name, 'unix_ms': time.time_ns() // 1000000, 'pid': pid or self.owner})
        self.save('actions', self.actions)

    def wait(self, predicate, seconds=120):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.check_monitor()
            state = self.state()
            if predicate(state): return state
            time.sleep(.5)
        raise TimeoutError('Normal UI state did not confirm; inspect last screenshot and logs')

    def dimensions(self):
        from tools.native_game_input import windows
        api = ctypes.WinDLL('user32')
        api.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
        api.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
        api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        api.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        api.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int,
                                    ctypes.c_int, ctypes.c_int, wintypes.UINT]
        for index, pid in enumerate(self.clients):
            hwnd = wait_client_window(pid, windows)
            # OS pointer injection on this host cannot reach negative monitor X.
            # Place only the explicitly identified sandbox windows on primary.
            api.SetWindowPos(hwnd, 0, 30 + (index % 2) * 1000, 60 + (index // 2) * 650, 0, 0, 0x15)
            time.sleep(.5)
            rect, outer = wintypes.RECT(), wintypes.RECT()
            api.GetClientRect(hwnd, ctypes.byref(rect))
            api.GetWindowRect(hwnd, ctypes.byref(outer))
            api.SetWindowPos(hwnd, 0, 0, 0, 922 + outer.right - outer.left - rect.right,
                             614 + outer.bottom - outer.top - rect.bottom, 0x16)
            time.sleep(.5)
            api.GetClientRect(hwnd, ctypes.byref(rect))
            # Fractional DPI scaling can round the 1152-pixel width down by one.
            if (rect.right, rect.bottom) not in ((922, 614), (921, 614)):
                raise ValueError(f'Expected 921/922x614, got {rect.right}x{rect.bottom}; adapt coordinates before running')
            self.save(f'client-{pid}-dimensions', {'width': rect.right, 'height': rect.bottom})

    def setup(self):
        self.dimensions()
        # Arriving is what admits a player: pick the block, confirm, and the ship
        # deploys automatically. No claim, register or enter-menu step exists.
        after = 0
        for pid in self.clients:
            self.ui(f'{pid}-map-zoom', '--click', 31, 90, '--repeat', 10, pid=pid)
            self.ui(f'{pid}-map-pick', '--click', 321, 320, pid=pid)
            after = self.map_click('confirm', pid=pid, after=after)
        self.wait(lambda s: 'field' in s)
        # Separate staged user directories already provide distinct identities.
        for pid in self.observers:
            after = self.map_click('confirm', pid=pid, after=after)
        self.wait_clients(after=after)
        state = self.state()
        self.initial = {'total': scrap_total(state), 'residents': sorted(state['residents']),
                        'generation': state['field']['generation']}
        self.save('initial', state)
        self.started = time.monotonic()
        self.ui('management', '--move', 500, 450, '--key', 51)
        for index, rid in enumerate(self.initial['residents']):
            self.ui(f'list-{index}', '--click', 750, 204)
            self.ui(f'select-{index}', '--click', 750, 235 + 22 * index, '--native-events')
            self.ui(f'gather-{index}', '--click', 750, 296, '--repeat', 3)
            self.wait(lambda s: s['residents'][rid]['work'] == 'gather_scrap', 20)

    def monitor(self):
        try:
            return self._monitor()
        except Exception as exc:
            self.monitor_error = exc
            self.capture_server('server-monitor-failure.log')
            raise

    def _monitor(self):
        rows = 0
        previous = None
        while not self.stop.is_set():
            state = self.state()
            assert_sample(state, self.initial)
            current = state['field']['revision']
            if previous is not None: assert current > previous, 'Field checkpoints stopped advancing'
            previous = current
            stats = subprocess.check_output(['docker', 'stats', '--no-stream', '--format', '{{json .}}',
                self.runtime['block_container']], text=True, timeout=15).strip()
            row = {'unix_ms': time.time_ns() // 1000000, 'seconds': time.monotonic() - self.started,
                   'state': state, 'clients_rss': [working_set(p) for p in self.clients],
                   'docker': json.loads(stats)}
            try:
                row['gpu_total_used_mib'] = subprocess.check_output(['nvidia-smi', '--query-gpu=memory.used',
                    '--format=csv,noheader,nounits'], text=True, timeout=10).strip()
            except (OSError, subprocess.SubprocessError): row['gpu_total_used_mib'] = None
            with (self.output / 'samples.jsonl').open('a', encoding='utf-8') as stream:
                stream.write(json.dumps(row) + '\n')
            rows += 1
            self.stop.wait(10)
        return rows

    def build_and_defend(self):
        self.wait(lambda s: s['inventory']['scrap'] >= 8)
        self.ui('build-mode', '--move', 500, 450, '--key', 50)
        self.ui('plan', '--click', 700, 400)
        state = self.wait(lambda s: any(b['status'] == 'completed' for b in s.get('construction', {}).get('buildings', {}).values()), 40)
        self.save('built', state)
        self.ui('industry-controls', '--key', 51, '--move', 740, 300, '--wheel', -6)
        self.ui('configure', '--click', 741, 280)
        self.save('produced', self.wait(lambda s: s['inventory'].get('alloy', 0) >= 1, 180))
        subprocess.run([sys.executable, '-m', 'tools.verify_industry_ui', '--runtime', str(self.runtime_path),
            '--output', str(self.output / 'defense')], check=True, cwd=ROOT, timeout=200)
        self.actions.append({'action': 'defense-won-and-resumed', 'unix_ms': time.time_ns() // 1000000})
        self.save('actions', self.actions)

    def move_observers(self, prefix):
        moved = []
        for index, pid in enumerate(self.observers):
            self.ui(f'{prefix}-observer-{index}-action', '--move', 500, 450, '--key', 49, pid=pid)
            before = self.players()
            self.ui(f'{prefix}-observer-{index}-move', '--key', 87, '--hold-seconds', .5, pid=pid)
            time.sleep(3)
            after = self.players()
            changed = [key for key in before if key in after and math.dist(before[key]['state']['position'], after[key]['state']['position']) > .5]
            assert len(changed) == 1 and changed[0] != self.state()['owner'], 'Observer input must move exactly its own character'
            assert changed[0] not in moved, 'Different clients controlled the same character'
            moved.extend(changed)
            self.ui(f'{prefix}-observer-{index}-return', '--key', 83, '--hold-seconds', .5, pid=pid)
            time.sleep(3)
            self.ui(f'{prefix}-observer-{index}-manage', '--key', 51, pid=pid)
        self.save(prefix + '-independent-controls', {'distinct_moved_players': moved, 'passed': True})

    def cycle(self, index):
        prefix = f'cycle-{index}'
        self.move_observers(prefix)
        self.ui(prefix + '-action', '--move', 500, 450, '--key', 49)
        before = self.players()
        owner_id = self.state()['owner']
        self.ui(prefix + '-move', '--key', 87, '--hold-seconds', .5)
        time.sleep(3)
        after = self.players()
        assert math.dist(before[owner_id]['state']['position'], after[owner_id]['state']['position']) > .5
        self.ui(prefix + '-move-back', '--key', 83, '--hold-seconds', .5)
        self.ui(prefix + '-near', '--move', 500, 450, '--wheel', 1, '--repeat', 20)
        time.sleep(3)
        self.ui(prefix + '-far', '--wheel', -1, '--repeat', 20)
        time.sleep(3)
        self.ui(prefix + '-build', '--key', 50)
        self.ui(prefix + '-manage', '--key', 51, '--move', 740, 300, '--wheel', 20)
        # The third resident runs industry; use the first resident for carrying pause/resume.
        self.ui(prefix + '-list', '--click', 750, 204)
        self.ui(prefix + '-select', '--click', 750, 235, '--native-events')
        rid = self.initial['residents'][0]
        self.wait(lambda s: s['field']['snapshot']['units'][rid]['cargo'] == 1)
        self.ui(prefix + '-stop', '--click', 750, 341, '--repeat', 3)
        self.wait(lambda s: s['residents'][rid]['work'] is None and s['field']['snapshot']['units'][rid]['cargo'] == 0)
        self.ui(prefix + '-resume', '--click', 750, 296, '--repeat', 3)
        self.wait(lambda s: s['residents'][rid]['work'] == 'gather_scrap')
        saved = self.state()
        epoch = self.players()[owner_id]['owner_epoch']
        self.ui(prefix + '-leave', '--click', 120, 164)
        self.wait(lambda s: delivery_advanced(saved, s))
        self.ui(prefix + '-observer', '--move', 500, 450, '--key', 51, pid=self.observer)
        after = self.map_click('confirm')
        self.wait_clients(after=after)
        assert self.players()[owner_id]['owner_epoch'] > epoch, 'Owner epoch did not advance in occupied generation'
        returned = self.state()
        assert returned['industry']['players'] == saved['industry']['players']
        assert returned['industry']['defense'] == saved['industry']['defense']
        assert returned['construction'] == saved['construction']
        self.save(prefix + '-returned', returned)
        self.ui(prefix + '-returned-view', '--move', 500, 450, '--key', 51)

    def capture_server(self, filename):
        text = subprocess.check_output(['docker', 'logs', self.runtime['block_container']],
                                       stderr=subprocess.STDOUT, text=True, timeout=20)
        (self.output / filename).write_text(text, encoding='utf-8')

    def sleep_wake(self):
        # Capture before sleep removes the old container, preserving its full tick timeline.
        self.capture_server('server-before-sleep.log')
        before = self.state()
        self.save('before-sleep', before)
        self.ui('leave-owner-final', '--click', 120, 164)
        for index, pid in enumerate(self.observers):
            self.ui(f'leave-observer-{index}-final', '--click', 120, 164, pid=pid)
        sleeping = self.wait(lambda s: 'field' not in s, 130)
        self.save('asleep', sleeping)
        time.sleep(4)
        stable = self.state()
        assert sleeping['industry'] == stable['industry'], 'Industry advanced during sleep'
        assert stable['industry']['players'] == before['industry']['players']
        self.save('asleep-stable', stable)
        after = self.map_click('confirm')
        self.wait(lambda s: 'field' in s, 180)
        for pid in self.observers:
            after = self.map_click('confirm', pid=pid, after=after)
        self.wait_clients(after=after)
        awake = self.state()
        assert awake['industry']['players'] == before['industry']['players']
        assert awake['industry']['defense'] == before['industry']['defense']
        assert awake['construction'] == before['construction']
        self.save('awake', awake)
        self.ui('awake-owner', '--move', 500, 450, '--key', 51)
        for index, pid in enumerate(self.observers):
            self.ui(f'awake-observer-{index}', '--move', 500, 450, '--key', 51, pid=pid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--seconds', type=int, default=1800)
    args = parser.parse_args()
    if not 1800 <= args.seconds <= 3600: parser.error('M5 requires 1800..3600 seconds')
    run = Run(args.runtime, args.output.resolve())
    result = {'passed': False, 'scope': 'normal map/colony entry, OS inputs, isolated empty database', 'runtime': str(args.runtime), 'players': len(run.clients)}
    try:
        run.setup()
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            monitor = pool.submit(run.monitor)
            try:
                run.build_and_defend()
                for index in range(4):
                    due = run.started + 300 + index * 400
                    while time.monotonic() < due:
                        if monitor.done(): monitor.result()
                        time.sleep(1)
                    run.cycle(index)
                while time.monotonic() - run.started < args.seconds:
                    if monitor.done(): monitor.result()
                    time.sleep(1)
                result['wall_seconds'] = time.monotonic() - run.started
            finally:
                run.stop.set()
            result['samples'] = monitor.result()
        run.save('endurance-final', run.state())
        run.sleep_wake()
        run.capture_server('server-after-wake.log')
        result.update(passed=True, checks=['normal entry', '3 residents', 'build', 'continuous processing',
            'defense won and labor resumed', '4 mixed operation rounds', '4 owner returns', 'conservation at every sample',
            'sleep freezes industry', 'wake preserves life buildings and defense'], initial=run.initial)
    except Exception as exc:
        result['error'] = repr(exc)
        try: run.capture_server('server-failure.log')
        except Exception as capture_error: result['log_capture_error'] = repr(capture_error)
        raise
    finally:
        run.stop.set()
        run.save('summary', result)
    return 0


if __name__ == '__main__': raise SystemExit(main())
