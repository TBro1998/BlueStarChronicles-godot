"""Real identity: single player -> late join -> abrupt disconnect -> same identity reconnect."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time

if __package__ in (None, ''):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.postgres import local_database
from tools.go_backend import command as backend_command
from tools.verify_block_network import request
from tools.udp_impairment import UDPImpairment


def authority_shutdown_reason(exit_code, text, seconds):
    """Accept only a traced deadline shutdown; persistence can expire before the lease."""
    errors = [line for line in text.splitlines() if 'ERROR:' in line]
    prefix = 'ERROR: BLOCK_FAIL '
    reason = errors[0].removeprefix(prefix) if len(errors) == 1 else ''
    allowed = reason == 'Checkpoint durability deadline exceeded' or reason.startswith('Admission lease lost: ')
    traced = False
    for line in text.splitlines():
        if not line.startswith('NETWORK_TRACE '):
            continue
        try:
            event = json.loads(line.removeprefix('NETWORK_TRACE '))
        except ValueError:
            continue
        if isinstance(event, dict) and event.get('event') == 'failure' and event.get('reason') == reason:
            traced = True
    if exit_code != 1 or not 0 <= seconds <= 20 or not allowed or not traced or not errors[0].startswith(prefix):
        raise RuntimeError('authority outage did not cleanly fail closed: ' + str(errors))
    return reason


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--visual', action='store_true')
    parser.add_argument('--graceful-leave', action='store_true', help='Exercise acknowledged leave before same-identity re-entry')
    parser.add_argument('--profile', choices=['local', 'mild', 'lossy'], default='local')
    parser.add_argument('--seed', type=int, default=202609)
    parser.add_argument('--fault', choices=['hold_baseline_ack', 'disconnect_baseline', 'disconnect_freeze', 'disconnect_clocks', 'disconnect_arming', 'authority_stop', 'authority_restart', 'authority_restart_leave'])
    parser.add_argument('--output-dir', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    run = secrets.token_hex(8)
    output = args.output_dir or root / '.cache/network-lifecycle' / (args.profile + ('-' + args.fault if args.fault else '')) / (str(args.seed) + '-' + run)
    output.mkdir(parents=True, exist_ok=False)
    print('LIFECYCLE_OUTPUT', output, flush=True)
    processes = {}
    private = []
    secret = secrets.token_urlsafe(48)
    url = 'http://127.0.0.1:8768'
    profiles = {'local': dict(delay_ms=0, jitter_ms=0, loss=0, reorder=0),
                'mild': dict(delay_ms=40, jitter_ms=15, loss=0.01, reorder=0.02),
                'lossy': dict(delay_ms=100, jitter_ms=40, loss=0.03, reorder=0.05)}
    parameters = dict(profiles[args.profile], seed=args.seed)
    proxy = UDPImpairment(17939, 17938, **parameters).start()
    started = time.monotonic()

    def launch(name, config, authority=False):
        path = output / (name + '.private.json')
        path.write_text(json.dumps(config), encoding='utf-8')
        private.append(path)
        logpath = output / (name + '.log')
        log = logpath.open('w', encoding='utf-8')
        if authority:
            cmd = backend_command('admission', path)
        else:
            cmd = [args.godot, '--path', str(root)]
            if name == 'server' or not args.visual: cmd += ['--headless']
            else: cmd += ['--resolution', '900x600']
            cmd += ['res://scenes/network/lifecycle_session.tscn', '--', str(path)]
        proc = subprocess.Popen(cmd, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        processes[name] = (proc, log, logpath)

    def text(name):
        return processes[name][2].read_text(encoding='utf-8', errors='replace')

    def wait(name, marker, timeout=110):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            for key, (proc, _, _) in processes.items():
                if key == 'client1' and 'client1-old' in processes: continue
                if 'ERROR:' in text(key): raise RuntimeError(key + ' runtime error: ' + text(key)[-2500:])
                if proc.poll() is not None and not key.endswith('-old'): raise RuntimeError(key + ' exited unexpectedly')
            if marker in text(name): return
            time.sleep(0.1)
        raise RuntimeError('timeout: ' + marker)

    def records(name, prefix):
        return [json.loads(line[len(prefix):]) for line in text(name).splitlines() if line.startswith(prefix)]

    try:
        authority_config = {'host': '127.0.0.1', 'port': 8768, 'nakama_url': 'http://127.0.0.1:7350',
                            'database': local_database(output / 'tickets.sqlite3'), 'server_secret': secret,
                            'block_id': 'grid-v1/6029/2424', 'game_host': '127.0.0.1', 'game_port': 17939, 'capacity': 2}
        launch('authority', authority_config, True)
        for _ in range(50):
            try:
                if request(url + '/health')[0] == 200: break
            except OSError: time.sleep(0.1)
        launch('server', {'role': 'server', 'port': 17938, 'admission_url': url, 'server_secret': secret, 'auto': True, 'persistent_state': True})
        wait('server', 'LIFE_REGISTERED')
        def client(name, device):
            launch(name, {'role': 'client', 'admission_url': url, 'device_id': device, 'auto': True,
                          'resident_probe': args.graceful_leave and name == 'client1',
                          'resident_probe_command': str(output / 'leave-command.txt'),
                          'fault': ({'disconnect_freeze': 'hold_freeze', 'disconnect_clocks': 'hold_clocks', 'disconnect_arming': 'hold_arming'}.get(args.fault, 'hold_baseline_ack')) if args.fault and not args.fault.startswith('authority_') and name == 'client2' else ''})
        device1 = 'life-player-a-' + run
        client('client1', device1)
        wait('server', 'LIFE_PROOF ')
        initial = records('server', 'LIFE_PROOF ')[-1]
        if initial['players'] != 1: raise RuntimeError('single player did not start independently')
        if args.fault == 'authority_stop':
            injected = time.monotonic()
            authority = processes['authority'][0]
            authority.kill(); authority.wait()
            deadline = time.monotonic() + 20
            while processes['server'][0].poll() is None and time.monotonic() < deadline: time.sleep(.1)
            elapsed_failure = time.monotonic() - injected
            reason = authority_shutdown_reason(processes['server'][0].poll(), text('server'), elapsed_failure)
            (output / 'summary.json').write_text(json.dumps({'passed': True, 'outcome': 'expected_shutdown',
                'fault': args.fault, 'parameters': parameters, 'shutdown_seconds': elapsed_failure,
                'shutdown_reason': reason, 'timeout_bound_seconds': 20}, indent=2), encoding='utf-8')
            print('LIFECYCLE_AUTHORITY_STOP_PASS bounded fail closed')
            return 0
        def stop_authority():
            proc, log, path = processes.pop('authority')
            proc.kill(); proc.wait(); log.close()
            processes['authority-old'] = (proc, log, path)

        def recover_authority():
            wait('server', 'ADMISSION_DEGRADED', timeout=10)
            launch('authority-restarted', authority_config, True)
            wait('server', 'ADMISSION_RECOVERED', timeout=10)
            if text('server').count('LIFE_REGISTERED') != 1:
                raise RuntimeError('recovery must not register a replacement generation')

        if args.fault == 'authority_restart':
            stop_authority()
            time.sleep(7)
            recover_authority()
            if len(records('server', 'LIFE_BASELINE ')) != 1:
                raise RuntimeError('HTTP recovery changed the existing player baseline')
        client('client2', 'life-player-b-' + run)
        if args.fault and not args.fault.startswith('authority_'):
            marker = {'disconnect_freeze': 'FREEZE', 'disconnect_clocks': 'CLOCKS', 'disconnect_arming': 'ARMING'}.get(args.fault, 'BASELINE_ACK')
            wait('client2', 'LIFE_FAULT_HOLD_' + marker)
            if args.fault.startswith('disconnect_'):
                proc, log, path = processes.pop('client2')
                proc.kill(); proc.wait(); log.close()
                processes['client2-old'] = (proc, log, path)
                wait('server', 'LIFE_RELEASED ')
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    proofs = records('server', 'LIFE_PROOF ')
                    if any(p['barrier'] >= 3 and p['players'] == 1 for p in proofs): break
                    time.sleep(.1)
                else: raise RuntimeError('remaining player did not recover after baseline participant disconnect')
                if 'ERROR:' in text('server') or 'ERROR:' in text('client1'):
                    raise RuntimeError('runtime error after interrupted baseline')
                (output / 'summary.json').write_text(json.dumps({'passed': True, 'outcome': 'recovered', 'fault': args.fault,
                    'parameters': parameters, 'barriers': records('server', 'LIFE_RUNNING '), 'proofs': proofs}, indent=2), encoding='utf-8')
                print('LIFECYCLE_INTERRUPTED_BASELINE_PASS remaining player recovered')
                return 0
            deadline = time.monotonic() + 25
            while processes['server'][0].poll() is None and time.monotonic() < deadline:
                time.sleep(0.1)
            server_code = processes['server'][0].poll()
            if server_code != 1 or 'Baseline barrier timed out; fail closed' not in text('server'):
                raise RuntimeError('stalled barrier did not fail closed within deadline')
            unexpected = [line for line in text('server').splitlines() if 'ERROR:' in line and 'Baseline barrier timed out; fail closed' not in line]
            if unexpected: raise RuntimeError('unexpected timeout cleanup errors: ' + str(unexpected))
            if any(r['barrier'] >= 2 for r in records('server', 'LIFE_RUNNING ')):
                raise RuntimeError('simulation resumed without baseline acknowledgement')
            (output / 'summary.json').write_text(json.dumps({'passed': True, 'outcome': 'expected_shutdown', 'expected_failure': args.fault,
                'server_exit_code': server_code, 'parameters': parameters, 'timeout_bound_seconds': 25}, indent=2), encoding='utf-8')
            print('LIFECYCLE_TIMEOUT_PASS missing baseline acknowledgement fails closed')
            return 0
        wait('client2', 'LIFE_RUNNING ')
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if len([r for r in records('server', 'LIFE_PROOF ') if r['players'] == 2]) >= 2: break
            time.sleep(0.1)
        else: raise RuntimeError('late join state proof failed')
        if args.fault == 'authority_restart_leave': stop_authority()
        if args.graceful_leave:
            (output / 'leave-command.txt').write_text('leave', encoding='utf-8')
            wait('client1', '"event":"departure_committed"', timeout=20)
        proc, log, path = processes.pop('client1')
        proc.kill()
        proc.wait()
        log.close()
        processes['client1-old'] = (proc, log, path)
        if args.fault == 'authority_restart_leave':
            time.sleep(7)
            recover_authority()
        wait('server', 'LIFE_RELEASED ')
        wait('server', '"barrier":3')
        # Wait for leave rebase before requesting a new ticket for the same real identity.
        wait('client2', '"barrier":3')
        client('client1-rejoined', device1)
        wait('server', '"epoch":2')
        wait('client1-rejoined', 'LIFE_RUNNING ')
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            proofs = records('server', 'LIFE_PROOF ')
            if any(p['epoch'] == 2 and p['player'] == initial['player'] for p in proofs): break
            time.sleep(0.1)
        else: raise RuntimeError('reconnected player state proof failed')
        baselines = records('server', 'LIFE_BASELINE ')
        restored = [b for b in baselines if b['player'] == initial['player'] and b['epoch'] == 2][-1]
        previous = [b for b in baselines if b['player'] == initial['player'] and b['epoch'] == 1][-1]
        saved = [b for b in records('server', 'LIFE_SAVED ') if b['player'] == initial['player']][-1]
        if any(abs(a-b) > 0.001 for a, b in zip(restored['position'], saved['position'])):
            raise RuntimeError('reconnected baseline differs from retained authoritative snapshot')
        if 'LIFE_STALE_ACK_REJECTED' not in text('server'):
            raise RuntimeError('obsolete acknowledgement rejection not observed')
        if restored['position'][0] <= baselines[0]['position'][0] + 5:
            raise RuntimeError('reconnection reset to spawn instead of moved server state')
        for name in processes:
            if 'ERROR:' in text(name): raise RuntimeError(name + ' runtime error')
        if proxy.error:
            raise RuntimeError('UDP impairment worker failed: ' + proxy.error)
        if args.profile != 'local' and (proxy.schedule.stats['dropped'] == 0 or proxy.schedule.stats['delayed_for_reorder'] == 0):
            raise RuntimeError('configured packet faults were not exercised')
        report = {'passed': True, 'outcome': 'recovered', 'scope': 'real Nakama, pinned Shanghai, global bounded rebase on membership change',
                  'fault': args.fault, 'graceful_leave': args.graceful_leave, 'admission_recovered': 'ADMISSION_RECOVERED' in text('server'),
                  'profile': args.profile, 'parameters': parameters, 'duration_seconds': time.monotonic() - started,
                  'barriers': records('server', 'LIFE_RUNNING '),
                  'initial': initial, 'restored': restored, 'previous_baseline': previous, 'proofs': proofs}
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print('LIFECYCLE_PASS single-player / late join / ' + ('acknowledged leave' if args.graceful_leave else 'abrupt disconnect') + ' / same-identity epoch-2 restore')
        return 0
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'error': str(exc)}, indent=2), encoding='utf-8')
        print('LIFECYCLE_FAIL', exc)
        return 1
    finally:
        stats = proxy.close()
        (output / 'impairment.json').write_text(json.dumps({'parameters': parameters, 'stats': stats}, indent=2), encoding='utf-8')
        if stats['error']:
            (output / 'summary.json').write_text(json.dumps({'passed': False, 'error': 'proxy_failed', 'stats': stats}, indent=2), encoding='utf-8')
        for proc, log, _ in processes.values():
            if proc.poll() is None: proc.kill(); proc.wait()
            log.close()
        for path in private: path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
