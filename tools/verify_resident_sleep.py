"""Isolated real Docker scheduler + Go + Godot resident sleep/wake acceptance.
Never changes the existing development stack, clocks, or save files.
"""
import argparse
import json
import secrets
import subprocess
import time
from tools.postgres import local_database, database_scope
from tools.go_backend import ROOT, build
from tools.verify_field_authority import port, BLOCK
from tools.verify_block_network import request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--block-image', default='bsc-block:online-residents')
    parser.add_argument('--backend-image', default='bsc-admission:online-residents')
    args = parser.parse_args()
    run_id = time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
    output = ROOT / '.cache/resident-sleep' / run_id
    output.mkdir(parents=True)
    print('RESIDENT_SLEEP_OUTPUT', output, flush=True)
    name = 'bsc-resident-sleep-' + secrets.token_hex(4)
    admission, scheduler, block = name + '-go', name + '-scheduler', name + '-block'
    volume = name + '-state'
    secret, token = secrets.token_urlsafe(40), secrets.token_urlsafe(40)
    http_port, udp_port = port(), port()
    base = f'http://127.0.0.1:{http_port}'
    device = name + '-owner'
    code, auth = request('http://127.0.0.1:7350/v2/account/authenticate/device?create=true', {'id': device}, basic='defaultkey')
    assert code == 200
    code, account = request('http://127.0.0.1:7350/v2/account', bearer=auth['token'])
    assert code == 200
    subprocess.run([str(build()), 'seed-field-fixture', '--database', local_database(output / 'domain'), '--owner', account['user']['id'], '--idle'], check=True)
    children, checks = [], []

    def docker(*cmd):
        return subprocess.check_output(['docker', *cmd], text=True, encoding='utf-8', timeout=60).strip()

    def query(sql, database='admission'):
        dsn = database_scope(local_database(output / 'admission'), 'players') if database == 'players' else local_database(output / database)
        return json.loads(docker('exec', admission, '/app/bsc-backend', 'inspect', '--database', dsn.replace('127.0.0.1', 'host.docker.internal'), '--query', sql))

    def state(): return json.loads(query('SELECT state FROM colonies', 'domain')[0][0])
    def route():
        rows = query('SELECT payload FROM deployment')
        return json.loads(rows[0][0]) if rows else {}

    def wait(fn, seconds=90):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            result = fn()
            if result: return result
            time.sleep(.5)
        raise TimeoutError('resident sleep acceptance timeout')

    def launch(label, work=None):
        config = {'role': 'client', 'admission_url': base, 'nakama_port': 7350, 'device_id': device,
                  'auto': False, 'resident_probe': True}
        if work: config['resident_probe_work'] = work
        path = output / (label + '.private.json'); path.write_text(json.dumps(config))
        log = (output / (label + '.log')).open('w')
        child = subprocess.Popen([args.godot, '--headless', '--path', str(ROOT), 'res://scenes/network/lifecycle_session.tscn', '--', str(path)], stdout=log, stderr=subprocess.STDOUT)
        children.append((child, log))
        return child

    def stop(child):
        if child.poll() is None: child.kill(); child.wait()

    def total(s):
        value = s['inventory']['scrap'] + s['resources']['scrap']
        if 'field' in s: value += s['field']['budget'] - s['field']['snapshot']['delivered']
        for unit in s.get('dormant_field', {}).get('units', {}).values(): value += unit['cargo'] + int(unit['reserved'])
        return value

    report = {'passed': False, 'checks': checks, 'block_image': args.block_image, 'backend_image': args.backend_image}
    try:
        docker('network', 'create', name)
        docker('volume', 'create', volume)
        image = docker('image', 'inspect', args.block_image, '--format', '{{.Id}}')
        configs = {
            'block.private.json': {'deployment': 'docker-private', 'role': 'server', 'host': '0.0.0.0', 'port': 17937,
                'admission_url': 'http://admission:8767', 'server_secret': secret, 'persistent_state': True,
                'field_simulation': True, 'online_residents': True, 'auto': False},
            'admission.private.json': {'deployment': 'docker-private', 'host': '0.0.0.0', 'port': 8767,
                'nakama_url': 'http://nakama:7350', 'database': local_database(output / 'admission').replace('127.0.0.1', 'host.docker.internal'), 'journal_database': local_database(output / 'domain').replace('127.0.0.1', 'host.docker.internal'),
                'server_secret': secret, 'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': udp_port,
                'idle_sleep_seconds': 10, 'scheduler': {'token': token}, 'capacity': 2},
            'scheduler.private.json': {'host': '0.0.0.0', 'port': 8770, 'token': token, 'database': local_database(output / 'scheduler').replace('127.0.0.1', 'host.docker.internal'),
                'block_id': BLOCK, 'name': block, 'owner': name,
                'spec': {'Image': image, 'Env': [], 'ExposedPorts': {'17937/udp': {}},
                    'HostConfig': {'NetworkMode': name, 'RestartPolicy': {'Name': 'unless-stopped'},
                        'PortBindings': {'17937/udp': [{'HostIp': '127.0.0.1', 'HostPort': str(udp_port)}]},
                        'Mounts': [{'Type': 'volume', 'Source': volume, 'Target': '/state', 'ReadOnly': True}]},
                    'Entrypoint': ['stdbuf', '-oL', '-eL', '/app/block.x86_64', '--headless', '--', '/state/block.private.json']}}
        }
        for filename, config in configs.items(): (output / filename).write_text(json.dumps(config))
        docker('create', '--name', admission, '--network', name, '--network-alias', 'admission', '--add-host', 'nakama:host-gateway',
               '-p', f'127.0.0.1:{http_port}:8767', '-v', volume + ':/state', '--entrypoint', '/app/bsc-backend',
               args.backend_image, 'admission', '--config', '/state/admission.private.json')
        docker('cp', str(output) + '/.', admission + ':/state/')
        docker('run', '--rm', '--user', '0', '-v', volume + ':/state', '--entrypoint', '/bin/sh',
               args.backend_image, '-c', 'chown -R 10001:10001 /state')
        docker('run', '-d', '--name', scheduler, '--network', name, '--network-alias', 'scheduler',
               '-v', volume + ':/state', '-v', '/var/run/docker.sock:/var/run/docker.sock', '--user', '0',
               '--entrypoint', '/app/bsc-backend', args.backend_image, 'scheduler', '--config', '/state/scheduler.private.json')
        docker('start', admission)
        def healthy():
            try: return request(base + '/health')[0] == 200
            except OSError: return False
        wait(healthy)
        first = launch('first', 'gather_scrap')
        wait(lambda: state().get('field', {}).get('task_revision') == 1)
        wait(lambda: state()['field']['snapshot']['delivered'] > 0)
        generation = route()['generation']
        time.sleep(12)
        assert route()['generation'] == generation and not route().get('sleeping')
        checks.append('active player prevents resident sleep beyond idle budget')
        stop(first)
        wait(lambda: route().get('sleeping'))
        wait(lambda: not json.loads(docker('inspect', block))[0]['State']['Running'])
        asleep = state()
        (output / 'before-sleep-server.log').write_text(docker('logs', block))
        assert 'field' not in asleep and 'dormant_field' in asleep and total(asleep) == 100
        assert asleep['residents']['resident-0']['work'] == 'gather_scrap'
        old_container = json.loads(docker('inspect', block))[0]['Id']
        old_player_save = {player: json.loads(payload) for player, payload in
                           query('SELECT player,payload FROM player_records', 'players')}[account['user']['id']]
        assert json.loads(query('SELECT payload FROM checkpoints')[0][0]) == {}
        checks.append('final player and resident snapshots hand off; scheduler explicitly stops container')
        docker('restart', admission, scheduler)
        wait(healthy)
        assert not json.loads(docker('inspect', block))[0]['State']['Running']
        wait(lambda: state()['cursor'] > asleep['cursor'], 85)
        advanced = state()
        assert advanced['inventory']['scrap'] > asleep['inventory']['scrap'] and total(advanced) == 100
        checks.append('Go restart preserves sleep and advances real elapsed time with conserved inventory')
        second = launch('returned', 'idle')
        wait(lambda: route().get('generation') != generation and route().get('ready'))
        wait(lambda: state().get('field', {}).get('task_revision') == 1)
        wait(lambda: state()['field']['snapshot']['units']['resident-0']['cargo'] == 0)
        fresh = state()
        assert fresh['residents']['resident-0']['work'] is None and total(fresh) == 100
        assert fresh['inventory']['scrap'] >= advanced['inventory']['scrap']
        assert json.loads(docker('inspect', block))[0]['Id'] != old_container
        baseline = [json.loads(line[len('LIFE_BASELINE '):]) for line in (output / 'returned.log').read_text(errors='replace').splitlines() if line.startswith('LIFE_BASELINE ')]
        assert baseline
        expected = old_player_save['state']['position']
        assert all(abs(a-b) < .001 for a,b in zip(expected, baseline[-1]['position']))
        checks.append('new allocation restores player checkpoint and resident orders; no lost or duplicated goods')
        stable = fresh['inventory']['scrap']; time.sleep(5)
        assert state()['inventory']['scrap'] == stable
        docker('exec', admission, '/app/bsc-backend', 'replay', '--database', local_database(output / 'domain').replace('127.0.0.1', 'host.docker.internal'), '--block', BLOCK)
        for log_name in ['first.log', 'returned.log', 'before-sleep-server.log']:
            text = (output / log_name).read_text(errors='replace')
            assert 'ERROR:' not in text, log_name
        assert 'ERROR:' not in docker('logs', block)
        checks.append('stopped task stays stopped and full journal replay succeeds')
        report.update(passed=True, before=asleep['inventory'], after=state()['inventory'], old_generation=generation, new_generation=route()['generation'])
        print('RESIDENT_SLEEP_PASS', len(checks), flush=True)
    except Exception as exc:
        report['error'] = str(exc)
        raise
    finally:
        for child, log in children: stop(child); log.close()
        for container in [block, admission, scheduler]:
            logs = subprocess.run(['docker', 'logs', container], capture_output=True, text=True)
            (output / (container + '.log')).write_text(logs.stdout + logs.stderr)
        for container in [admission, scheduler, block]:
            subprocess.run(['docker', 'rm', '-f', container], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['docker', 'network', 'rm', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(['docker', 'volume', 'rm', volume], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for path in output.glob('*.private.json'): path.unlink()
        (output / 'summary.json').write_text(json.dumps(report, indent=2))
    return 0

if __name__ == '__main__': raise SystemExit(main())
