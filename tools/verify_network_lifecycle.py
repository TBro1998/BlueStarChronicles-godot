"""Real identity: single player -> late join -> abrupt disconnect -> same identity reconnect."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time
from tools.verify_block_network import request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--visual', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = root / '.cache/network-lifecycle'
    output.mkdir(parents=True, exist_ok=True)
    processes = {}
    private = []
    secret = secrets.token_urlsafe(48)
    run = secrets.token_hex(8)
    url = 'http://127.0.0.1:8768'

    def launch(name, config, authority=False):
        path = output / (name + '.private.json')
        path.write_text(json.dumps(config), encoding='utf-8')
        private.append(path)
        logpath = output / (name + '.log')
        log = logpath.open('w', encoding='utf-8')
        if authority:
            cmd = [sys.executable, '-m', 'server.admission', '--config', str(path)]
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
                if proc.poll() is not None and key != 'client1-old': raise RuntimeError(key + ' exited unexpectedly')
            if marker in text(name): return
            time.sleep(0.1)
        raise RuntimeError('timeout: ' + marker)

    def records(name, prefix):
        return [json.loads(line[len(prefix):]) for line in text(name).splitlines() if line.startswith(prefix)]

    try:
        launch('authority', {'host': '127.0.0.1', 'port': 8768, 'nakama_url': 'http://127.0.0.1:7350',
                            'database': str(output / 'tickets.sqlite3'), 'server_secret': secret,
                            'block_id': 'grid-v1/6029/2424', 'game_host': '127.0.0.1', 'game_port': 17938, 'capacity': 2}, True)
        for _ in range(50):
            try:
                if request(url + '/health')[0] == 200: break
            except OSError: time.sleep(0.1)
        launch('server', {'role': 'server', 'port': 17938, 'admission_url': url, 'server_secret': secret, 'auto': True})
        wait('server', 'LIFE_REGISTERED')
        def client(name, device):
            launch(name, {'role': 'client', 'admission_url': url, 'device_id': device, 'auto': True})
        device1 = 'life-player-a-' + run
        client('client1', device1)
        wait('server', 'LIFE_PROOF ')
        initial = records('server', 'LIFE_PROOF ')[-1]
        if initial['players'] != 1: raise RuntimeError('single player did not start independently')
        client('client2', 'life-player-b-' + run)
        wait('client2', 'LIFE_RUNNING ')
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline:
            if len([r for r in records('server', 'LIFE_PROOF ') if r['players'] == 2]) >= 2: break
            time.sleep(0.1)
        else: raise RuntimeError('late join state proof failed')
        proc, log, path = processes.pop('client1')
        proc.kill()
        proc.wait()
        log.close()
        processes['client1-old'] = (proc, log, path)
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
        report = {'passed': True, 'scope': 'real Nakama, pinned Shanghai, global bounded rebase on membership change',
                  'initial': initial, 'restored': restored, 'previous_baseline': previous, 'proofs': proofs}
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print('LIFECYCLE_PASS single-player / late join / abrupt disconnect / same-identity epoch-2 restore')
        return 0
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'error': str(exc)}, indent=2), encoding='utf-8')
        print('LIFECYCLE_FAIL', exc)
        return 1
    finally:
        for proc, log, _ in processes.values():
            if proc.poll() is None: proc.kill(); proc.wait()
            log.close()
        for path in private: path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
