"""Explicitly authorized bsc-block development smoke, using normal OS input.

Requires a fresh PostgreSQL gameplay database, a backup manifest and two newly
staged client identities. Never seeds inventory or edits gameplay SQL. Unlike
sandbox runners this deliberately changes the development deployment; pass
--development-upgrade to acknowledge that scope. Existing sandbox guards remain.
"""
import argparse
import json
from pathlib import Path
import subprocess
import threading
import time
from tools.block_identity import block_key
from tools.verify_player_travel_ui import TravelRun
from tools.verify_medical_ui import click
from tools.verify_m5_ui import scrap_total


def scaled_pointer_args(args, actual, reference):
    """Scale only pointer coordinates; preserve text, key codes and wheel values."""
    if min(*actual, reference['width'], reference['height']) <= 0:
        raise ValueError('Invalid window dimensions')
    adjusted = list(args)
    for flag in ('--click', '--move'):
        if flag in adjusted:
            index = adjusted.index(flag)
            adjusted[index + 1] = round(float(adjusted[index + 1]) * actual[0] / reference['width'])
            adjusted[index + 2] = round(float(adjusted[index + 2]) * actual[1] / reference['height'])
    return adjusted


class DevelopmentRun(TravelRun):
    def __init__(self, runtime, output, resume=None, recovery=None):
        self.runtime_path, self.output = runtime, output
        self.runtime = json.loads(runtime.read_text())
        if self.runtime.get('scope') != 'authorized-development-upgrade':
            raise ValueError('Requires explicit development-upgrade runtime')
        expected = {'admission': 'bsc-block-admission-1', 'scheduler': 'bsc-block-scheduler-1',
                    'world': 'bsc-block-world-data-1', 'network': 'bsc-block_control', 'block_prefix': 'bsc-world-'}
        if any(self.runtime.get(k) != v for k, v in expected.items()):
            raise ValueError('Unexpected development deployment names')
        for key in ('admission', 'scheduler', 'world'):
            info = json.loads(subprocess.check_output(['docker', 'inspect', self.runtime[key]]))[0]
            if info['Config']['Labels'].get('com.docker.compose.project') != 'bsc-block':
                raise ValueError('Unexpected Compose ownership')
        backup = Path(self.runtime['backup_dir'])
        if not all((backup / name).is_file() for name in ('backup-manifest.json', 'restore-check.json', 'game-before.dump')):
            raise ValueError('Missing verified upgrade backups')
        if not json.loads((backup / 'restore-check.json').read_text()).get('passed'):
            raise ValueError('Identity restore not verified')
        self.clients = self.runtime['clients']
        if len(self.clients) != 2 or len(set(self.clients)) != 2 or len(self.runtime['blocks']) != 2:
            raise ValueError('Exactly two clients and blocks required')
        if not self.runtime.get('performance_probe'):
            raise ValueError('Read-only runtime metrics required')
        self.resume = resume
        self.recovery = recovery
        if resume:
            setup = json.loads((resume / 'setup.json').read_text())
            if not setup.get('passed') or set(setup['blocks']) != set(self.runtime['blocks']):
                raise ValueError('Resume requires matching archived normal UI setup')
            self.owner_id = setup['owner']
        elif self.query('SELECT block FROM colonies'):
            raise ValueError('Requires fresh development gameplay database; preserve existing colonies')
        self.owner, self.observer = self.clients
        self.observers = [self.observer]
        self.output.mkdir(parents=True, exist_ok=False)
        self.actions = []
        self.initial = self.started = self.monitor_error = None
        self.stop = threading.Event()

    def ui(self, name, *args, pid=None):
        # Godot may apply a deferred DPI resize after window normalization.
        # Convert reference coordinates at delivery time, using the actual client
        # rectangle; this covers both fixed map coordinates and layout-derived ones.
        import ctypes
        from ctypes import wintypes
        from tools.native_game_input import windows
        from tools.verify_m5_ui import wait_client_window
        pid = pid or self.owner
        api = ctypes.WinDLL('user32')
        api.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
        api.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
        api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        rect = wintypes.RECT()
        api.GetClientRect(wait_client_window(pid, windows), ctypes.byref(rect))
        reference = json.loads((self.output / f'client-{pid}-dimensions.json').read_text())
        adjusted = scaled_pointer_args(args, (rect.right, rect.bottom), reference)
        self.save('actual-window-' + name, {'pid': pid, 'width': rect.right, 'height': rect.bottom,
                                           'reference': reference, 'input': adjusted})
        return super().ui(name, *adjusted, pid=pid)

    def server(self, block):
        name = self.runtime['block_prefix'] + block_key(block)
        info = json.loads(subprocess.check_output(['docker', 'inspect', name]))[0]
        labels = info['Config'].get('Labels', {})
        scheduler = json.loads(Path('.cache/docker-private/scheduler-multi.json').read_text())
        if labels.get('bsc.scheduler') != scheduler['owner']:
            raise ValueError('Unexpected dedicated server owner')
        return name

    def run(self):
        if self.resume:
            self.dimensions()
        else:
            self.setup_two()
        source, target = self.runtime['blocks']
        if self.recovery:
            asleep = json.loads((self.recovery / 'source-asleep.json').read_text())
            for pid in self.clients:
                log = self.runtime_path.parent / f'client-{self.clients.index(pid)}.log'
                rows = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                        if line.startswith('COLONY_UI_READY ')]
                failures = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                            if line.startswith('NETWORK_TRACE ') and '"return_after_failure"' in line]
                failed_at = failures[-1]['unix_ms'] if failures else 0
                if rows and rows[-1]['block'] == target and rows[-1]['unix_ms'] > failed_at:
                    self.lobby_click('refresh', pid=pid)
                else:
                    self.ui('retry-menu-' + str(pid), '--click', 461, 565, pid=pid)
                self.lobby_click('enter', pid=pid)
            self.wait_clients(count=2)
            self.complete_travel(source, target, scrap_total(asleep),
                                 asleep['campaign']['assets'][self.owner_id]['inventory'])
            return
        initial = self.state()
        total = scrap_total(initial)
        delivered = initial['field']['snapshot']['delivered']
        self.wait(lambda s: s['field']['snapshot']['delivered'] > delivered, 120)
        self.save('gathered', self.state())
        if not self.resume:
            self.build(0, 700, 400)
        self.ui('manage-production', '--move', 500, 450, '--key', 51)
        click(self, 'stop', 'stop-gathering')
        self.wait(lambda s: all(u['cargo'] == 0 and not u['reserved'] for u in s['field']['snapshot']['units'].values()), 90)
        click(self, 'configure', 'start-processing')
        self.wait(lambda s: s['campaign']['assets'][self.owner_id]['inventory'].get('alloy', 0) > 0, 120)
        click(self, 'pause', 'pause-production')
        self.wait(lambda s: s['industry']['order'].get('phase') == 'idle', 90)
        self.save('production', self.state())
        assert scrap_total(self.state()) == total, 'Production conservation failed'
        backpack = self.profile(self.owner_id).get('backpack', {})
        self.save('backpack-before-travel', backpack)
        stamp = self.destination(target)
        self.wait_clients(count=2, after=stamp)
        assert self.profile(self.owner_id).get('backpack', {}) == backpack
        self.evidence('target-arrival')
        # Wait for the genuinely empty source to persist sleep before return.
        self.wait(lambda s: 'field' not in s, 150)
        asleep = self.state()
        self.save('source-asleep', asleep)
        warehouse = asleep['campaign']['assets'][self.owner_id]['inventory']
        assert scrap_total(asleep) == total, 'Source sleep conservation failed'
        self.complete_travel(source, target, total, warehouse)

    def complete_travel(self, source, target, total, warehouse):
        backpack = self.profile(self.owner_id).get('backpack', {})
        self.save('backpack-before-recovery', backpack)
        admission = self.runtime['admission']
        try:
            subprocess.run(['docker', 'stop', '--timeout', '1', admission], check=True)
            time.sleep(5)
        finally:
            subprocess.run(['docker', 'start', admission], check=True)
        self.wait_clients(count=2, after=time.time_ns() // 1000000)
        server = self.server(target)
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            text = subprocess.check_output(['docker', 'logs', server], stderr=subprocess.STDOUT, text=True)
            if 'ADMISSION_DEGRADED' in text and 'ADMISSION_RECOVERED' in text:
                break
            time.sleep(.5)
        else:
            raise TimeoutError('Admission recovery not confirmed')
        self.save('admission-recovered', {'passed': True})
        registrations = text.count('LIFE_REGISTERED')
        stamp = time.time_ns() // 1000000
        try:
            subprocess.run(['docker', 'kill', server], check=True)
        finally:
            subprocess.run(['docker', 'start', server], check=True)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            text = subprocess.check_output(['docker', 'logs', server], stderr=subprocess.STDOUT, text=True)
            if text.count('LIFE_REGISTERED') > registrations:
                break
            time.sleep(.5)
        else:
            raise TimeoutError('Target failed to register after restart')
        for pid in self.clients:
            # The first menu request can race backend restart. Use its ordinary
            # retry button if fresh ready metrics have not appeared yet.
            time.sleep(2)
            log = self.runtime_path.parent / f'client-{self.clients.index(pid)}.log'
            ready = [json.loads(line.split(' ', 1)[1]) for line in log.read_text(encoding='utf-8').splitlines()
                     if line.startswith('COLONY_UI_READY ')]
            if not ready or ready[-1]['unix_ms'] <= stamp:
                self.ui('retry-after-restart-' + str(pid), '--click', 461, 565, pid=pid)
            self.lobby_click('enter', pid=pid, after=stamp)
        self.wait_clients(count=2, after=stamp)
        self.evidence('crash-recovered')
        self.destination(source)
        assert self.profile(self.owner_id).get('backpack', {}) == backpack
        self.wait(lambda s: 'field' in s)
        awake = self.state()
        assert awake['campaign']['assets'][self.owner_id]['inventory'] == warehouse
        assert scrap_total(awake) == total, 'Wake conservation failed'
        self.save('source-awake', awake)
        final = self.evidence('roundtrip')
        assets = [json.loads(payload) for _, payload in final['assets']]
        assert len(assets) == 2 and all(a['status'] == 'consumed' and a['snapshot'] is None for a in assets)
        records = {p: json.loads(v) for p, v in final['players']}
        assert records[self.owner_id]['owner_block'] == source
        self.ui('roundtrip-complete')
        for block in (source, target):
            result = subprocess.check_output(['docker', 'exec', admission, '/app/bsc-backend',
                'replay', '--database', 'domain', '--block', block], text=True)
            self.save('replay-' + block_key(block), json.loads(result))
        self.save('summary', {'passed': True, 'scope': 'actual upgraded bsc-block development deployment',
            'development_modified': True, 'blocks': [source, target], 'players': 2, 'backpack': backpack,
            'segmented': bool(self.resume),
            'setup_evidence': str(self.resume or self.output),
            'production_and_outbound_evidence': str(self.recovery or self.output),
            'checks': ['normal menus', 'resident gathering', 'warehouse construction', 'processing',
                       'cross-block roundtrip', 'source sleep/wake', 'admission outage recovery',
                       'dedicated server restart and two-player reconnect', 'inventory conservation',
                       'portable asset consumption', 'two-block replay']})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--development-upgrade', action='store_true', required=True)
    parser.add_argument('--resume-production', type=Path, help='Archived failed setup; preserve its evidence and continue in a new output directory')
    parser.add_argument('--resume-recovery', type=Path, help='Archived production, transfer and source sleep evidence; repeat faults and complete return')
    args = parser.parse_args()
    if args.resume_recovery and not args.resume_production:
        parser.error('--resume-recovery requires the original --resume-production setup archive')
    run = DevelopmentRun(args.runtime, args.output, args.resume_production, args.resume_recovery)
    try:
        run.run()
    except Exception as exc:
        run.save('summary', {'passed': False, 'error': repr(exc), 'development_modified': True})
        raise


if __name__ == '__main__':
    main()
