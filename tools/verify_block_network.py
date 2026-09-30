"""Real Nakama identity -> main-server ticket -> pinned Shanghai ENet deployment.

Requires the existing Nakama Docker stack. No identity mocks or offline fallback.
"""
from __future__ import annotations
import argparse
import base64
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.request

if __package__ in (None, ''):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.postgres import local_database
from tools.go_backend import command as backend_command


def request(url, body=None, bearer='', basic=''):
    headers = {'Content-Type': 'application/json'}
    if bearer:
        headers['Authorization'] = 'Bearer ' + bearer
    if basic:
        headers['Authorization'] = 'Basic ' + base64.b64encode((basic + ':').encode()).decode()
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=10) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as exc:
        return exc.code, json.load(exc)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--port', type=int, default=17937)
    parser.add_argument('--admission-port', type=int, default=8767)
    parser.add_argument('--visual', action='store_true')
    parser.add_argument('--manual', action='store_true')
    parser.add_argument('--fault', choices=['version', 'not_ready', 'ticket'])
    args = parser.parse_args()
    if args.fault and args.manual:
        parser.error('--fault cannot be combined with --manual')
    if not 1024 <= args.port <= 65535 or not 1024 <= args.admission_port <= 65535:
        parser.error('ports must be 1024..65535')
    root = Path(__file__).resolve().parents[1]
    run_id = secrets.token_hex(8)
    output = root / '.cache/block-network' / (args.fault or ('manual' if args.manual else 'visual' if args.visual else 'headless')) / (time.strftime('%Y%m%d-%H%M%S') + '-' + run_id)
    output.mkdir(parents=True, exist_ok=False)
    print('BLOCK_NETWORK_OUTPUT', output, flush=True)
    secret = secrets.token_urlsafe(48)
    url = f'http://127.0.0.1:{args.admission_port}'
    configs = []
    processes = []
    results = []

    def config_file(name, data):
        path = output / (name + '.private.json')
        path.write_text(json.dumps(data), encoding='utf-8')
        configs.append(path)
        return path

    def launch(name, command):
        path = output / (name + '.log')
        log = path.open('w', encoding='utf-8')
        try:
            proc = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
        except Exception:
            log.close()
            raise
        processes.append((name, proc, log, path))
        return proc, path

    try:
        status, auth = request('http://127.0.0.1:7350/v2/account/authenticate/device?create=true',
                               {'id': 'bsc-block-probe-' + run_id}, basic='defaultkey')
        if status != 200 or 'token' not in auth:
            raise RuntimeError('Real Nakama authentication unavailable; start Docker stack first')
        authority_config = config_file('authority', {
            'host': '127.0.0.1', 'port': args.admission_port, 'nakama_url': 'http://127.0.0.1:7350',
            'database': local_database(output / 'tickets.sqlite3'), 'server_secret': secret,
            'block_id': 'grid-v1/3014/1212', 'game_host': '127.0.0.1', 'game_port': args.port,
            'capacity': 2, 'ticket_ttl': 45,
        })
        authority, _ = launch('authority', backend_command('admission', authority_config))
        for _ in range(50):
            if authority.poll() is not None:
                raise RuntimeError('Admission service startup failed')
            try:
                if request(url + '/health')[0] == 200:
                    break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError('Admission service timeout')
        # Authentication and readiness fail closed before a block is registered.
        probes = [request(url + '/v1/admissions', {}, bearer='invalid-session')[0] == 401,
                  request(url + '/v1/admissions', {'block_id': 'grid-v1/3014/1212'}, bearer=auth['token'])[1].get('error') == 'world_not_ready',
                  request(url + '/v1/internal/register', {}, bearer='wrong-secret')[0] == 403]
        if not all(probes):
            raise RuntimeError('Admission authentication/readiness preflight failed')
        for name, role in [('server', 'server'), ('client1', 'client'), ('client2', 'client')]:
            if args.fault and name == 'client2':
                continue
            data = {'role': role, 'port': args.port, 'admission_url': url, 'auto': not args.manual}
            if role == 'server': data['server_secret'] = secret
            else:
                data['device_id'] = 'bsc-block-' + name + '-' + run_id
                if args.fault: data['fault'] = args.fault
            path = config_file(name, data)
            command = [args.godot, '--path', str(root)]
            if role == 'server' or not (args.visual or args.manual): command.append('--headless')
            else: command += ['--resolution', '960x640', '--position', '20,60' if name == 'client1' else '1000,60']
            command += ['res://scenes/network/block_session.tscn', '--', str(path)]
            launch(name, command)
            if role == 'server': time.sleep(0.5)
        deadline = time.monotonic() + 180
        games = processes[1:]
        while True:
            if args.fault and games[-1][1].poll() is not None:
                break
            if all(proc.poll() is not None for _, proc, _, _ in games): break
            if any(proc.poll() not in (None, 0) for _, proc, _, _ in games): break
            if args.manual and any(proc.poll() is not None for _, proc, _, _ in games): break
            if not args.manual and time.monotonic() > deadline: break
            time.sleep(0.1)
        for name, proc, log, path in games:
            killed = proc.poll() is None
            if killed: proc.kill()
            code = proc.wait()
            log.close()
            text = path.read_text(encoding='utf-8', errors='replace')
            errors = [line for line in text.splitlines() if 'ERROR:' in line or 'BLOCK_FAIL' in line]
            if args.fault:
                expected = {'version': 'world_or_generation_mismatch', 'not_ready': 'collision_not_ready', 'ticket': 'ticket_invalid_or_expired'}[args.fault]
                passed = (killed and f'BLOCK_REJECTED {expected}' in text and 'actors=0 running=false' in text and 'BLOCK_STARTED' not in text) if name == 'server' else code == 0 and f'BLOCK_DENIAL_PASS {expected}' in text
            else:
                passed = code == 0 and not killed and f'BLOCK_PASS {"server" if name == "server" else "client"}' in text
            passed = passed and not errors
            results.append({'process': name, 'passed': passed, 'exit_code': code, 'terminated_by_runner': killed, 'errors': errors, 'log': str(path)})
            print(name, 'PASS' if passed else 'FAIL')
            for line in text.splitlines():
                if line.startswith('BLOCK_') or 'ERROR:' in line: print(line)
        summary = {'scope': 'real Nakama identity + one-use admission + pinned Shanghai immutable terrain; loopback, two players only',
                   'fault': args.fault, 'visual': args.visual, 'results': results}
        (output / 'summary.json').write_text(json.dumps(summary, indent=2), encoding='utf-8')
        return 0 if results and all(r['passed'] for r in results) else 1
    except KeyboardInterrupt:
        return 0 if args.manual else 1
    except Exception as exc:
        print('BLOCK_RUNNER_FAIL', type(exc).__name__, str(exc))
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'error': str(exc), 'results': results}, indent=2), encoding='utf-8')
        return 1
    finally:
        for _, proc, log, _ in processes:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            log.close()
        for path in configs:
            path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
