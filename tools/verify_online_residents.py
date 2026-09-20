"""Real Nakama + Go + Godot online residents, isolated saves; optional interactive demo."""
import argparse
from contextlib import contextmanager
import json
import secrets
import sqlite3
import subprocess
import time
from tools.go_backend import ROOT, build, admission_process
from tools.verify_field_authority import port, BLOCK
from tools.verify_block_network import request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--visual', action='store_true')
    parser.add_argument('--docker', action='store_true', help='Use isolated Linux Go and Godot images on a temporary Docker network')
    parser.add_argument('--manual', action='store_true', help='Two interactive clients; Ctrl-C stops the isolated stack')
    args = parser.parse_args()
    output = ROOT / '.cache/online-residents' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('ONLINE_RESIDENTS_OUTPUT', output, flush=True)
    devices = ['resident-owner-' + secrets.token_hex(8), 'resident-observer-' + secrets.token_hex(8)]
    nakama_port = 7350 if args.docker else 7352
    identity_url = f'http://127.0.0.1:{nakama_port}'
    code, auth = request(identity_url + '/v2/account/authenticate/device?create=true', {'id': devices[0]}, basic='defaultkey')
    assert code == 200
    code, account = request(identity_url + '/v2/account', bearer=auth['token'])
    assert code == 200
    owner = account['user']['id']
    binary = build()
    journal = output / 'domain.db'
    subprocess.run([str(binary), 'seed-field-fixture', '--database', str(journal), '--block', BLOCK, '--owner', owner, '--idle'], check=True)
    http_port, game_port = port(), port()
    url = f'http://127.0.0.1:{http_port}'
    secret = secrets.token_urlsafe(40)
    service = {'database': str(output / 'admission.db'), 'journal_database': str(journal),
               'server_secret': secret, 'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': game_port,
               'port': http_port, 'nakama_url': identity_url, 'capacity': 2}
    processes, private = [], []
    checks = []
    network = 'bsc-resident-test-' + secrets.token_hex(4)
    admission_name, block_name = network + '-go', network + '-godot'

    @contextmanager
    def runtime():
        if not args.docker:
            with admission_process(service, output): yield
            return
        config = dict(service, deployment='docker-private', host='0.0.0.0', port=8767,
                      nakama_url='http://nakama:7350', database='/state/admission.db', journal_database='/state/domain.db')
        config_path = output / 'admission.private.json'; config_path.write_text(json.dumps(config)); private.append(config_path)
        subprocess.run(['docker', 'network', 'create', network], check=True, stdout=subprocess.DEVNULL)
        try:
            subprocess.run(['docker', 'run', '-d', '--name', admission_name, '--network', network, '--network-alias', 'admission',
                '--add-host', 'nakama:host-gateway', '-p', f'127.0.0.1:{http_port}:8767',
                '-v', f'{output}:/state', '--entrypoint', '/app/bsc-backend', 'bsc-admission:online-residents', 'admission', '--config', '/state/admission.private.json'],
                check=True, stdout=subprocess.DEVNULL)
            for _ in range(60):
                try:
                    if request(url + '/health')[0] == 200: break
                except OSError: pass
                time.sleep(.5)
            else: raise RuntimeError('Linux Go admission startup timeout')
            yield
        finally:
            for name in [block_name, admission_name]:
                log = subprocess.run(['docker', 'logs', name], capture_output=True, text=True)
                (output / (name + '.log')).write_text(log.stdout + log.stderr)
                subprocess.run(['docker', 'rm', '-f', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            subprocess.run(['docker', 'network', 'rm', network], stdout=subprocess.DEVNULL, check=True)

    def launch(name, config, graphical=False):
        path = output / (name + '.private.json'); path.write_text(json.dumps(config)); private.append(path)
        log = (output / (name + '.log')).open('w')
        command = [args.godot] + ([] if graphical else ['--headless']) + ['--path', str(ROOT),
            'res://scenes/network/lifecycle_session.tscn', '--', str(path)]
        if args.docker and name == 'server':
            config.update(deployment='docker-private', host='0.0.0.0', port=17937, admission_url='http://admission:8767')
            path.write_text(json.dumps(config))
            command = ['docker', 'run', '--name', block_name, '--network', network, '-p', f'127.0.0.1:{game_port}:17937/udp',
                       '-v', f'{path}:/run/secrets/block_config:ro', 'bsc-block:online-residents']
        proc = subprocess.Popen(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        processes.append((proc, log))
        return proc

    def stop(proc):
        if proc.poll() is None: proc.kill(); proc.wait()

    def records(name, prefix):
        path = output / (name + '.log')
        if not path.exists(): return []
        return [json.loads(line[len(prefix):]) for line in path.read_text(errors='replace').splitlines() if line.startswith(prefix)]

    def state():
        if args.docker:
            raw = subprocess.check_output(['docker', 'exec', admission_name, '/app/bsc-backend', 'inspect',
                '--database', '/state/domain.db', '--query', 'SELECT state FROM colonies'], text=True, timeout=20)
            return json.loads(json.loads(raw)[0][0])
        with sqlite3.connect(journal.as_uri() + '?mode=ro', uri=True) as db:
            return json.loads(db.execute('SELECT state FROM colonies WHERE block=?', (BLOCK,)).fetchone()[0])

    def wait(fn, seconds=80):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            result = fn()
            if result: return result
            if server.poll() is not None: raise RuntimeError('Server exited; inspect logs')
            time.sleep(.2)
        raise TimeoutError('Online resident verification timed out')

    def client(index, work=None):
        config = {'role': 'client', 'admission_url': url, 'nakama_port': nakama_port, 'device_id': devices[index],
                  'auto': False, 'resident_probe': not args.manual, 'resident_capture': str(output / f'client-{index}.png')}
        if work is not None: config['resident_probe_work'] = work
        return config

    try:
        with runtime():
            server = launch('server', {'role': 'server', 'port': game_port, 'admission_url': url, 'server_secret': secret,
                'persistent_state': True, 'field_simulation': True, 'online_residents': True, 'auto': False})
            wait(lambda: state().get('field', {}).get('online'))
            first = launch('owner', client(0, None if args.manual else 'gather_scrap'), args.visual or args.manual)
            if not args.manual: wait(lambda: records('owner', 'RESIDENT_TASK_RESULT '))
            second = launch('observer', client(1, None if args.manual else 'gather_scrap'), args.visual or args.manual)
            if args.manual:
                print('INTERACTIVE: select a resident, assign gathering, use Observe resident. Ctrl-C to stop.', flush=True)
                while first.poll() is None and second.poll() is None: time.sleep(1)
                return 0
            wait(lambda: records('observer', 'RESIDENT_TASK_RESULT '))
            assert records('owner', 'RESIDENT_TASK_RESULT ')[0]['error'] == ''
            assert records('observer', 'RESIDENT_TASK_RESULT ')[0]['error'] == 'owner_required'
            checks.append('owner assigns via authenticated ENet; observer cannot assign')
            wait(lambda: state()['field']['snapshot']['delivered'] >= 2)
            wait(lambda: any(v['delivered'] >= 2 for v in records('observer', 'RESIDENT_VIEW ')))
            owner_views = records('owner', 'RESIDENT_VIEW ')
            observer_views = records('observer', 'RESIDENT_VIEW ')
            common = {v['checkpoint']: v for v in owner_views}
            pairs = [(common[v['checkpoint']], v) for v in observer_views if v['checkpoint'] in common and v['delivered'] > 0]
            assert pairs and all(a['inventory'] == b['inventory'] and a['delivered'] == b['delivered'] for a, b in pairs)
            assert any(u['cargo'] == 1 for v in owner_views for u in v['units'].values())
            assert len({str(v['units']['resident-0']['position']) for v in owner_views}) > 2
            checks.append('two clients observe movement, carried goods and the same committed inventory')
            saved = state()
            assert saved['inventory']['scrap'] == saved['field']['snapshot']['delivered']
            assert saved['field']['task_revision'] == 1
            checks.append('one task assignment and exact-once delivery accounting')
            stop(first)
            time.sleep(3)
            rejoined = launch('rejoined', client(0, 'idle'), args.visual)
            wait(lambda: records('rejoined', 'RESIDENT_TASK_RESULT '))
            assert records('rejoined', 'RESIDENT_TASK_RESULT ')[0]['error'] == ''
            wait(lambda: state()['residents']['resident-0']['work'] is None)
            wait(lambda: state()['field']['snapshot']['units']['resident-0']['cargo'] == 0)
            before = state()['inventory']['scrap']
            time.sleep(5)
            after = state()
            assert after['inventory']['scrap'] == before == after['field']['snapshot']['delivered']
            assert after['field']['task_revision'] == 2
            assert max(v['checkpoint'] for v in records('rejoined', 'RESIDENT_VIEW ')) >= saved['field']['revision']
            checks.append('same identity reconnects, restores task/inventory and stops without discarding carried goods')
            replay_command = [str(binary), 'replay', '--database', str(journal), '--block', BLOCK]
            if args.docker:
                replay_command = ['docker', 'exec', admission_name, '/app/bsc-backend', 'replay', '--database', '/state/domain.db', '--block', BLOCK]
            subprocess.run(replay_command, check=True, stdout=subprocess.DEVNULL)
            checks.append('entire authoritative event journal replays')
            for name in ['server', 'owner', 'observer', 'rejoined']:
                text = (output / (name + '.log')).read_text(errors='replace')
                assert 'SCRIPT ERROR:' not in text and 'ERROR:' not in text, name
            (output / 'summary.json').write_text(json.dumps({'passed': True, 'checks': checks, 'inventory': after['inventory']}, indent=2))
            print('ONLINE_RESIDENTS_PASS', len(checks), flush=True)
            return 0
    except KeyboardInterrupt:
        return 0 if args.manual else 1
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'checks': checks, 'error': str(exc)}, indent=2))
        raise
    finally:
        for proc, log in reversed(processes): stop(proc); log.close()
        for path in private: path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
