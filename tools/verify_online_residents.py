"""Real Nakama + Go + Godot online residents, isolated saves; optional interactive demo."""
import argparse
from contextlib import contextmanager
import json
import secrets
from tools.postgres import read_only
import subprocess
import time
from tools.postgres import local_database
from tools.go_backend import ROOT, build, admission_process
from tools.verify_field_authority import port, BLOCK
from tools.verify_block_network import request
from tools.udp_impairment import UDPImpairment
from tools.network_timeline import write_timeline


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--nakama-port', type=int, help='Explicit isolated identity port; default follows native/Docker mode')
    parser.add_argument('--visual', action='store_true')
    parser.add_argument('--top-down', action='store_true', help='Exercise normal-entry camera/modes in this isolated lifecycle test (not a normal menu acceptance run)')
    parser.add_argument('--docker', action='store_true', help='Use isolated Linux Go and Godot images on a temporary Docker network')
    parser.add_argument('--manual', action='store_true', help='Two interactive clients; Ctrl-C stops the isolated stack')
    parser.add_argument('--block-image', default='bsc-block:online-residents', help='Isolated Docker server image; does not update the development stack')
    parser.add_argument('--backend-image', default='bsc-admission:online-residents', help='Isolated Go server image')
    parser.add_argument('--network-trace', action='store_true', help='Sample ENet RTT/loss once per second in addition to lifecycle events')
    parser.add_argument('--udp-profile', choices=['local', 'mild', 'lossy'], default='local')
    parser.add_argument('--seed', type=int, default=202609)
    parser.add_argument('--exhaustion', action='store_true', help='Use 13 finite scrap; consume full and partial batches, then stop/reconnect at zero')
    parser.add_argument('--soak-seconds', type=int, default=0, help='Wall-clock dual-client production run before exit fault; samples every 5 seconds')
    parser.add_argument('--exit-mode', choices=['kill', 'leave', 'window', 'network', 'simultaneous'], default='kill')
    args = parser.parse_args()
    if args.exhaustion and args.soak_seconds: parser.error('Run exhaustion and endurance separately')
    if args.soak_seconds < 0: parser.error('--soak-seconds must be non-negative')
    if args.exit_mode == 'window' and not args.visual:
        parser.error('--exit-mode window requires --visual')
    output = ROOT / '.cache/online-residents' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('ONLINE_RESIDENTS_OUTPUT', output, flush=True)
    run = {'passed': False, 'complete': False,
           'server_runtime': 'linux-docker-release' if args.docker else 'native-godot',
           'udp_profile': args.udp_profile, 'seed': args.seed, 'exit_mode': args.exit_mode,
           'top_down': args.top_down, 'visual': args.visual, 'godot': args.godot,
           'block_image': args.block_image if args.docker else None,
           'backend_image': args.backend_image if args.docker else None,
           'error': 'Run did not reach completion; inspect logs', 'checks': []}
    # Write before authentication/build/startup, so even preflight failures retain the seed.
    (output / 'summary.json').write_text(json.dumps(run, indent=2))
    devices = ['resident-owner-' + secrets.token_hex(8), 'resident-observer-' + secrets.token_hex(8)]
    nakama_port = args.nakama_port if args.nakama_port is not None else (7350 if args.docker else 7352)
    if not 1 <= nakama_port <= 65535: parser.error('--nakama-port must be 1..65535')
    identity_url = f'http://127.0.0.1:{nakama_port}'
    code, auth = request(identity_url + '/v2/account/authenticate/device?create=true', {'id': devices[0]}, basic='defaultkey')
    assert code == 200
    code, account = request(identity_url + '/v2/account', bearer=auth['token'])
    assert code == 200
    owner = account['user']['id']
    binary = build()
    journal = local_database(output / 'domain')
    seed_command = [str(binary), 'seed-field-fixture', '--database', str(journal), '--block', BLOCK, '--owner', owner, '--idle']
    if args.exhaustion: seed_command += ['--scrap', '13']
    subprocess.run(seed_command, check=True)
    http_port, game_port = port(), port()
    profiles = {'local': dict(delay_ms=0, jitter_ms=0, loss=0, reorder=0),
                'mild': dict(delay_ms=40, jitter_ms=15, loss=.01, reorder=.02),
                'lossy': dict(delay_ms=100, jitter_ms=40, loss=.03, reorder=.05)}
    proxy = UDPImpairment(0, game_port, seed=args.seed, **profiles[args.udp_profile]).start() if args.exit_mode == 'network' or args.udp_profile != 'local' else None
    advertised_port = proxy.front.getsockname()[1] if proxy else game_port
    url = f'http://127.0.0.1:{http_port}'
    secret = secrets.token_urlsafe(40)
    service = {'database': local_database(output / 'admission.db'), 'journal_database': str(journal),
               'server_secret': secret, 'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': advertised_port,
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
                      nakama_url=f'http://nakama:{nakama_port}', database=service['database'].replace('127.0.0.1', 'host.docker.internal'), journal_database=journal.replace('127.0.0.1', 'host.docker.internal'))
        config_path = output / 'admission.private.json'; config_path.write_text(json.dumps(config)); private.append(config_path)
        subprocess.run(['docker', 'network', 'create', network], check=True, stdout=subprocess.DEVNULL)
        try:
            subprocess.run(['docker', 'run', '-d', '--name', admission_name, '--network', network, '--network-alias', 'admission',
                '--add-host', 'nakama:host-gateway', '-p', f'127.0.0.1:{http_port}:8767',
                '-v', f'{output}:/state', '--entrypoint', '/app/bsc-backend', args.backend_image, 'admission', '--config', '/state/admission.private.json'],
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
                       '-v', f'{path}:/run/secrets/block_config:ro', args.block_image]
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
                '--database', 'domain', '--query', 'SELECT state FROM colonies'], text=True, timeout=20)
            return json.loads(json.loads(raw)[0][0])
        with read_only(journal) as db:
            return json.loads(db.execute('SELECT state FROM colonies WHERE block=%s', (BLOCK,)).fetchone()[0])

    def active_sessions():
        query = 'SELECT player,epoch FROM admitted WHERE active=1 ORDER BY player'
        if args.docker:
            raw = subprocess.check_output(['docker', 'exec', admission_name, '/app/bsc-backend', 'inspect',
                '--database', 'admission', '--query', query], text=True, timeout=20)
            return json.loads(raw)
        with read_only(service['database']) as db:
            return db.execute(query).fetchall()

    def wait(fn, seconds=80):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            result = fn()
            if result: return result
            if server.poll() is not None: raise RuntimeError('Server exited; inspect logs')
            time.sleep(.2)
        raise TimeoutError('Online resident verification timed out')

    def probe_command(index, action):
        target = output / f'command-{index}.txt'
        temporary = target.with_suffix('.tmp')
        temporary.write_text(action)
        temporary.replace(target)

    def client(index, work=None):
        config = {'role': 'client', 'admission_url': url, 'nakama_port': nakama_port, 'device_id': devices[index],
                  'auto': False, 'top_down': args.top_down, 'network_trace': args.network_trace, 'resident_probe': not args.manual,
                  'resident_probe_command': str(output / f'command-{index}.txt'),
                  'resident_capture': str(output / f'client-{index}.png')}
        if work is not None: config['resident_probe_work'] = work
        return config

    try:
        with runtime():
            server = launch('server', {'role': 'server', 'port': game_port, 'admission_url': url, 'server_secret': secret,
                'persistent_state': True, 'field_simulation': True, 'online_residents': True, 'auto': False,
                'network_trace': args.network_trace, 'performance_probe': args.soak_seconds > 0})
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
            expected_task_revision = 1
            if args.soak_seconds:
                from tools.resident_endurance import assert_conserved, working_set
                initial = state()
                total = initial['resources']['scrap'] + initial['field']['budget']
                resident_ids = set(initial['residents'])
                start = time.monotonic()
                next_action = start + 120
                paused_at = None
                previous_delivery = initial['inventory']['scrap']
                samples = []
                while time.monotonic() - start < args.soak_seconds:
                    assert first.poll() is None and second.poll() is None, 'Client exited during endurance test'
                    current = state()
                    row = assert_conserved(current, total, resident_ids)
                    assert row['inventory'] >= previous_delivery, 'Inventory regressed'
                    previous_delivery = row['inventory']
                    row.update(unix_ms=time.time_ns() // 1000000, seconds=round(time.monotonic() - start, 3),
                               owner_rss=working_set(first.pid), observer_rss=working_set(second.pid))
                    if args.docker:
                        row['server_memory'] = subprocess.check_output(['docker', 'stats', '--no-stream',
                            '--format', '{{.MemUsage}}', block_name], text=True, timeout=20).strip()
                    else:
                        row['server_rss'] = working_set(server.pid)
                    for name in ['owner', 'observer']:
                        views = records(name, 'RESIDENT_VIEW ')
                        assert views and current['field']['revision'] - views[-1]['checkpoint'] < 8, f'{name} stopped observing'
                    samples.append(row)
                    with (output / 'endurance.jsonl').open('a') as stream:
                        stream.write(json.dumps(row) + '\n')
                    now = time.monotonic()
                    action = None
                    if paused_at is not None and now - paused_at >= 10:
                        action = 'gather_scrap'
                        paused_at = None
                        next_action = now + 120
                    elif paused_at is None and now >= next_action and any(u['cargo'] for u in current['field']['snapshot']['units'].values()):
                        action = 'idle'
                        paused_at = now
                    if action:
                        count = len(records('owner', 'RESIDENT_TASK_RESULT '))
                        probe_command(0, action)
                        wait(lambda: len(records('owner', 'RESIDENT_TASK_RESULT ')) > count)
                        assert records('owner', 'RESIDENT_TASK_RESULT ')[-1]['error'] == ''
                        expected_task_revision += 1
                    time.sleep(5)
                if paused_at is not None:
                    count = len(records('owner', 'RESIDENT_TASK_RESULT '))
                    probe_command(0, 'gather_scrap')
                    wait(lambda: len(records('owner', 'RESIDENT_TASK_RESULT ')) > count)
                    assert records('owner', 'RESIDENT_TASK_RESULT ')[-1]['error'] == ''
                    expected_task_revision += 1
                if args.soak_seconds >= 1800:
                    assert samples[-1]['budget'] >= initial['field']['budget'] + 24, 'Endurance run did not cross enough batches'
                    assert expected_task_revision > 1, 'No carried-goods pause/resume exercised'
                checks.append(f'{args.soak_seconds}s production: every sampled checkpoint conserved; {expected_task_revision - 1} confirmed pause/resume commands; memory recorded')
            if args.exhaustion:
                from tools.resident_endurance import assert_conserved
                initial = state()
                deadline = time.monotonic() + 700
                while True:
                    current = state()
                    row = assert_conserved(current, 13, initial['residents'])
                    if row['inventory'] == 13 and row['escrow'] == 0: break
                    assert time.monotonic() < deadline, 'Finite resources never exhausted'
                    assert first.poll() is None and second.poll() is None
                    time.sleep(2)
                wait(lambda: any(u.get('activity') == 'resource_exhausted'
                                 for u in records('observer', 'RESIDENT_VIEW ')[-1]['units'].values()))
                checks.append('13 finite scrap exhausted across full and partial batch; observer displays resource_exhausted')
            saved = state()
            assert saved['inventory']['scrap'] == saved['field']['snapshot']['delivered']
            assert saved['field']['task_revision'] == expected_task_revision
            checks.append('expected task revision and exact-once delivery accounting')
            observer_barrier = records('observer', 'LIFE_RUNNING ')[-1]['barrier']
            injection = {'event': 'fault_injected', 'unix_ms': time.time_ns() // 1000000, 'mode': args.exit_mode}
            (output / 'harness.log').write_text('NETWORK_TRACE ' + json.dumps(injection) + '\n')
            if args.exit_mode == 'leave':
                probe_command(0, 'leave')
                wait(lambda: any(v['event'] == 'local_leave' for v in records('owner', 'NETWORK_TRACE ')))
            elif args.exit_mode == 'window':
                from tools.client_window import close_window
                close_window(first.pid)
                wait(lambda: first.poll() is not None)
                assert first.returncode == 0, 'Window close was not orderly'
            elif args.exit_mode == 'network':
                proxy.block_client(0)
            else:
                stop(first)
            observer_name = 'observer'
            if args.exit_mode == 'simultaneous':
                stop(second)
                # Wait for durable member release, not merely process exit.
                def empty_members():
                    if args.docker:
                        text = subprocess.check_output(['docker', 'logs', block_name], text=True, stderr=subprocess.STDOUT)
                    else:
                        text = (output / 'server.log').read_text(errors='replace')
                    return 'LIFE_EMPTY_READY' in text
                wait(empty_members, seconds=20)
                second = launch('observer-returned', client(1), args.visual)
                observer_name = 'observer-returned'
            wait(lambda: any(v['barrier'] > observer_barrier and v['players'] == 1
                             for v in records(observer_name, 'LIFE_RUNNING ')), seconds=20)
            if args.exhaustion:
                checkpoint = saved['field']['revision']
                wait(lambda: any(v['checkpoint'] > checkpoint and v['resources']['scrap'] == 0
                                 for v in records(observer_name, 'RESIDENT_VIEW ')))
            else:
                wait(lambda: any(v['delivered'] > saved['field']['snapshot']['delivered']
                                 for v in records(observer_name, 'RESIDENT_VIEW ')))
            assert second.poll() is None, 'Observer exited after owner left'
            assert state()['field']['online'], 'Occupied block lost online field authority'
            if args.exit_mode == 'network':
                assert first.poll() is None or any(v['event'] == 'transport_server_disconnected'
                                                  for v in records('owner', 'NETWORK_TRACE '))
                assert proxy.blackholed > 0
                stop(first)
            observation = 'zero-resource checkpoints' if args.exhaustion else 'new deliveries'
            if args.exit_mode == 'simultaneous':
                checks.append(f'both clients leave; empty barrier completes; observer reconnects and observes {observation}')
            else:
                checks.append(f'{args.exit_mode}: observer stays online, rebuilds baseline and observes {observation}')
            rejoined = launch('rejoined', client(0, 'idle'), args.visual)
            wait(lambda: records('rejoined', 'RESIDENT_TASK_RESULT '))
            assert records('rejoined', 'RESIDENT_TASK_RESULT ')[0]['error'] == ''
            wait(lambda: state()['residents']['resident-0']['work'] is None)
            wait(lambda: state()['field']['snapshot']['units']['resident-0']['cargo'] == 0)
            before = state()['inventory']['scrap']
            time.sleep(5)
            after = state()
            assert after['inventory']['scrap'] == before == after['field']['snapshot']['delivered']
            assert after['field']['task_revision'] == expected_task_revision + 1
            assert set(after['residents']) == set(saved['residents'])
            assert set(after['field']['snapshot']['units']) == set(saved['field']['snapshot']['units'])
            assert any(v['epoch'] == 2 and v['players'] == 2 for v in records('rejoined', 'LIFE_RUNNING '))
            assert second.poll() is None, 'Observer lost during owner reconnection'
            sessions = active_sessions()
            assert len(sessions) == 2 and len({row[0] for row in sessions}) == 2, 'Duplicate/missing active sessions'
            assert next(row[1] for row in sessions if row[0] == owner) == 2, 'Owner epoch did not advance exactly once'
            assert max(v['checkpoint'] for v in records('rejoined', 'RESIDENT_VIEW ')) >= saved['field']['revision']
            checks.append('same identity reconnects, restores task/inventory and stops without discarding carried goods')
            replay_command = [str(binary), 'replay', '--database', str(journal), '--block', BLOCK]
            if args.docker:
                replay_command = ['docker', 'exec', admission_name, '/app/bsc-backend', 'replay', '--database', 'domain', '--block', BLOCK]
            subprocess.run(replay_command, check=True, stdout=subprocess.DEVNULL)
            checks.append('entire authoritative event journal replays')
            log_names = ['server', 'owner', 'observer', 'rejoined']
            if observer_name != 'observer': log_names.append(observer_name)
            if args.docker:
                for name in [block_name, admission_name]:
                    log = subprocess.run(['docker', 'logs', name], capture_output=True, text=True, check=True)
                    (output / (name + '.log')).write_text(log.stdout + log.stderr)
                    log_names.append(name)
            for name in log_names:
                text = (output / (name + '.log')).read_text(errors='replace')
                if name == 'owner' and args.exit_mode == 'network':
                    text = text.replace('ERROR: BLOCK_FAIL Server disconnected', 'EXPECTED_TRANSPORT_LOSS')
                assert 'SCRIPT ERROR:' not in text and 'ERROR:' not in text, name
            if proxy:
                assert proxy.error is None, f'UDP proxy failed: {proxy.error}'
                if args.udp_profile != 'local':
                    assert proxy.schedule.stats['dropped'] > 0 and proxy.schedule.stats['delayed_for_reorder'] > 0, 'Weak-network profile not exercised'
            run.update(passed=True, complete=True, checks=checks, inventory=after['inventory'])
            run.pop('error', None)
            (output / 'summary.json').write_text(json.dumps(run, indent=2))
            print('ONLINE_RESIDENTS_PASS', len(checks), flush=True)
            return 0
    except KeyboardInterrupt:
        return 0 if args.manual else 1
    except Exception as exc:
        run.update(passed=False, complete=True, checks=checks, error=str(exc), error_type=type(exc).__name__)
        (output / 'summary.json').write_text(json.dumps(run, indent=2))
        raise
    finally:
        for proc, log in reversed(processes): stop(proc); log.close()
        if proxy:
            stats = proxy.close()
            (output / 'proxy.json').write_text(json.dumps(stats, indent=2))
        write_timeline(output)
        for path in private: path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
