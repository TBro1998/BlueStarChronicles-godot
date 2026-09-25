"""Isolated runtime capacity matrix. Each block has its own Go fixture service;
shared-Go/SQLite contention is measured separately by BenchmarkFieldHTTPBlocks.
No production settings, live saves, clocks, or capacity caps are changed.
"""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import time
from tools.postgres import local_database
from tools.go_backend import ROOT, build
from tools.verify_field_authority import port
from tools.capacity_identity import isolated_identity


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--worlds', nargs='+', required=True)
    parser.add_argument('--seconds', type=int, default=30)
    parser.add_argument('--repeat', type=int, default=2)
    parser.add_argument('--block-image', default='bsc-block:capacity-current')
    parser.add_argument('--backend-image', default='bsc-admission:capacity-current')
    args = parser.parse_args()
    if not 15 <= args.seconds <= 120 or not 1 <= args.repeat <= 3: parser.error('15..120 seconds; 1..3 repeats')
    worlds = []
    for path in args.worlds:
        payload = json.loads(Path(path).read_text(encoding='utf-8'))
        worlds.append((payload['terrain']['snapshot']['block_id'], Path(path).resolve()))
    if len({b for b, _ in worlds}) != len(worlds) or len(worlds) > 4: parser.error('1..4 distinct immutable blocks required')
    output = ROOT / '.cache/capacity' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('CAPACITY_OUTPUT', output, flush=True)
    binary = build()
    def docker(*cmd): return subprocess.check_output(['docker', *cmd], text=True, encoding='utf-8', timeout=60).strip()
    info = json.loads(docker('info', '--format', '{{json .}}'))
    images = {image: docker('image', 'inspect', '--format', '{{.Id}}', image)
              for image in [args.block_image, args.backend_image]}
    report = {'passed': False, 'images': images, 'source_revision': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(), 'scope': 'real independent blocks; separate Go fixture per block; shared Go contention measured by Go benchmark',
        'environment': {k: info.get(k) for k in ['NCPU', 'MemTotal', 'OperatingSystem', 'KernelVersion', 'ServerVersion']}, 'cases': []}
    matrix = [(1, n) for n in [1, 2, 4, 8]] + [(n, 1) for n in range(2, len(worlds) + 1)]
    identity_context = isolated_identity(docker)
    try:
        identity = identity_context.__enter__()
        for repetition in range(args.repeat):
            for blocks, players in matrix:
                case = output / f'r{repetition}-b{blocks}-p{players}'; case.mkdir()
                containers, networks, clients, logs, block_names, admissions = [], [], [], [], [], []
                stats = []
                try:
                    for index, (block, world) in enumerate(worlds[:blocks]):
                        directory = case / str(index); directory.mkdir()
                        prefix = 'bsc-capacity-' + secrets.token_hex(4)
                        admission, server = prefix + '-go', prefix + '-block'
                        secret = secrets.token_urlsafe(40)
                        http_port, game_port = port(), port()
                        base = f'http://127.0.0.1:{http_port}'
                        subprocess.run([str(binary), 'seed-field-fixture', '--database', local_database(directory / 'domain'), '--block', block], check=True)
                        config = {'deployment': 'docker-private', 'host': '0.0.0.0', 'port': 8767, 'nakama_url': 'http://nakama:7350',
                            'database': local_database(directory / 'admission').replace('127.0.0.1', 'host.docker.internal'), 'journal_database': local_database(directory / 'domain').replace('127.0.0.1', 'host.docker.internal'), 'block_id': block,
                            'server_secret': secret, 'game_host': '127.0.0.1', 'game_port': game_port, 'capacity': 8}
                        (directory / 'admission.private.json').write_text(json.dumps(config))
                        server_config = {'deployment': 'docker-private', 'role': 'server', 'host': '0.0.0.0', 'port': 17937,
                            'admission_url': 'http://admission:8767', 'server_secret': secret, 'persistent_state': True,
                            'field_simulation': True, 'online_residents': True, 'performance_probe': True,
                            'block_id': block, 'world_payload': '/state/world.json', 'auto': False}
                        (directory / 'server.private.json').write_text(json.dumps(server_config))
                        # Named volume avoids cross-OS WAL observation and host filesystem effects.
                        docker('network', 'create', prefix); networks.append(prefix)
                        docker('volume', 'create', prefix)
                        docker('create', '--name', admission, '--network', prefix, '--network-alias', 'admission',
                            '-p', f'127.0.0.1:{http_port}:8767', '-v', prefix + ':/state', '--entrypoint', '/app/bsc-backend',
                            args.backend_image, 'admission', '--config', '/state/admission.private.json')
                        containers.append(admission); admissions.append((admission, block))
                        docker('network', 'connect', identity['network'], admission)
                        docker('cp', str(directory) + '/.', admission + ':/state/')
                        docker('cp', str(world), admission + ':/state/world.json')
                        docker('run', '--rm', '--user', '0', '-v', prefix + ':/state', '--entrypoint', '/bin/sh', args.backend_image, '-c', 'chown -R 10001:10001 /state')
                        docker('start', admission)
                        docker('run', '-d', '--name', server, '--network', prefix, '-p', f'127.0.0.1:{game_port}:17937/udp',
                            '-v', prefix + ':/state:ro', '--entrypoint', '/usr/bin/stdbuf', args.block_image,
                            '-oL', '-eL', '/app/block.x86_64', '--headless', '--', '/state/server.private.json')
                        containers.append(server); block_names.append(server)
                        for player in range(players):
                            cfg = {'role': 'client', 'admission_url': base, 'nakama_port': identity['port'], 'device_id': prefix + f'-{player}',
                                'block_id': block, 'world_payload': str(world), 'auto': False}
                            path = directory / f'client-{player}.private.json'; path.write_text(json.dumps(cfg))
                            logfile = directory / f'client-{player}.log'; log = logfile.open('w'); logs.append(log)
                            child = subprocess.Popen([args.godot, '--headless', '--path', str(ROOT), 'res://scenes/network/lifecycle_session.tscn', '--', str(path)], stdout=log, stderr=subprocess.STDOUT)
                            clients.append((child, logfile))
                            deadline = time.monotonic() + 90
                            while time.monotonic() < deadline:
                                if 'LIFE_RUNNING' in logfile.read_text(errors='replace'): break
                                if child.poll() is not None: raise RuntimeError('client exited: ' + str(logfile))
                                time.sleep(.3)
                            else: raise TimeoutError('join: ' + str(logfile))
                    time.sleep(3)
                    before = {}
                    for name in block_names:
                        rows = [json.loads(line[16:]) for line in docker('logs', name).splitlines() if line.startswith('CAPACITY_SAMPLE ')]
                        before[name] = max((r['uptime_ms'] for r in rows), default=0)
                    start = time.monotonic()
                    while time.monotonic() - start < args.seconds:
                        raw = docker('stats', '--no-stream', '--format', '{{json .}}', *containers)
                        stats.append({'elapsed': time.monotonic() - start, 'containers': [json.loads(line) for line in raw.splitlines()]})
                        if any(child.poll() is not None for child, _ in clients): raise RuntimeError('client disconnected during measurement')
                    metrics = []
                    for name in block_names:
                        text = docker('logs', name)
                        if 'ERROR:' in text: raise RuntimeError('server runtime error')
                        rows = [json.loads(line[16:]) for line in text.splitlines() if line.startswith('CAPACITY_SAMPLE ')]
                        rows = [r for r in rows if r['uptime_ms'] > before[name]]
                        if len(rows) < args.seconds // 2 or any(r['players'] != players or r['phase'] != 'running' for r in rows):
                            raise RuntimeError('insufficient stable runtime samples')
                        metrics.append(rows)
                    for child, logfile in clients:
                        if 'ERROR:' in logfile.read_text(errors='replace'): raise RuntimeError('client error: ' + str(logfile))
                    for admission, block in admissions:
                        docker('exec', admission, '/app/bsc-backend', 'replay', '--database', 'domain', '--block', block)
                    result = {'repeat': repetition, 'blocks': blocks, 'players_per_block': players,
                        'duration': time.monotonic() - start, 'stats': stats, 'metrics': metrics, 'passed': True}
                    (case / 'summary.json').write_text(json.dumps(result, indent=2)); report['cases'].append(result)
                    print('CAPACITY_CASE_PASS', repetition, blocks, players, flush=True)
                except Exception as exc:
                    failed = {'repeat': repetition, 'blocks': blocks, 'players_per_block': players, 'passed': False, 'error': str(exc)}
                    report['cases'].append(failed)
                    (case / 'summary.json').write_text(json.dumps(failed, indent=2))
                    raise
                finally:
                    for child, _ in clients:
                        if child.poll() is None: child.kill(); child.wait()
                    for log in logs: log.close()
                    for name in containers:
                        text = subprocess.run(['docker', 'logs', name], capture_output=True, text=True)
                        (case / (name + '.log')).write_text(text.stdout + text.stderr)
                    for name in reversed(containers): subprocess.run(['docker', 'rm', '-f', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    for name in networks:
                        subprocess.run(['docker', 'network', 'rm', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                        subprocess.run(['docker', 'volume', 'rm', name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    for path in case.rglob('*.private.json'): path.unlink()
                (output / 'summary.json').write_text(json.dumps(report, indent=2))
        report['passed'] = True
    except Exception as exc:
        report['error'] = str(exc)
        raise
    finally:
        (output / 'summary.json').write_text(json.dumps(report, indent=2))
        identity_context.__exit__(None, None, None)
    return 0

if __name__ == '__main__': raise SystemExit(main())
