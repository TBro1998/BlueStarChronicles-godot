"""Run the real map/colony menus against an isolated, empty Docker installation.

No test command/RPC hooks and no seeded colony or identity. Only the checked-in,
SHA-256-verified upstream Shanghai geographic cache is restored. Normal UI must
claim/register/assign work. A separate project name isolates every user:// file.
Creates only unique container/volume names; refuses occupied normal-entry ports.
Write 'finish' to the printed output directory's control.txt to stop early.
"""
from __future__ import annotations
import argparse
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import time
from tools.go_backend import ROOT
from tools.block_identity import block_key
from tools.verify_block_network import request

BLOCK = 'grid-v1/3014/1212'


def published_payload():
    bundle = ROOT / 'data/shanghai_preview'
    manifest = json.loads((bundle / 'manifest.json').read_text(encoding='utf-8'))
    if manifest['block_id'] != BLOCK:
        raise ValueError('Unexpected geographic block')
    payload = {'block_id': BLOCK, 'mode': 'world-view', 'playable_admission': False}
    for filename, key, part, field in [('snapshot.json', 'snapshot_revision', 'terrain', 'snapshot'),
                                        ('water.json', 'water_revision', 'water', 'solution')]:
        raw = (bundle / filename).read_bytes()
        if hashlib.sha256(raw).hexdigest() != manifest[key]:
            raise ValueError('Geographic cache digest mismatch: ' + filename)
        payload[part] = {'revision': manifest[key], field: json.loads(raw)}
    return payload


def extra_payload(path: Path):
    """Restore geographic content only; validate immutable source digests."""
    from server.world_data.store import canonical
    payload = json.loads(path.read_text(encoding='utf-8'))
    block_key(payload['block_id'])
    if set(payload) != {'block_id', 'mode', 'playable_admission', 'terrain', 'water'}:
        raise ValueError('Only geographic payloads may be restored')
    for part, field in [('terrain', 'snapshot'), ('water', 'solution')]:
        if payload[part][field].get('block_id') != payload['block_id']:
            raise ValueError('Geographic block identity mismatch')
        if hashlib.sha256(canonical(payload[part][field])).hexdigest() != payload[part]['revision']:
            raise ValueError('Geographic payload digest mismatch: ' + part)
    return payload


def stage_client(output: Path, name: str):
    """Source junctions (run-only, no editor); unique config/name isolates user data."""
    project = output / 'client-project'
    project.mkdir()
    for directory in ['addons', 'scripts', 'scenes', 'assets', 'data', 'shaders', '.godot']:
        source = ROOT / directory
        if not source.is_dir():
            raise FileNotFoundError(source)
        subprocess.run(['cmd', '/c', 'mklink', '/J', str(project / directory), str(source)],
                       check=True, stdout=subprocess.DEVNULL)
    text = (ROOT / 'project.godot').read_text(encoding='utf-8')
    original = 'config/name="BlueStarChronicles"'
    if text.count(original) != 1 or any(c in name for c in '"/\\'):
        raise ValueError('Cannot safely isolate project identity')
    (project / 'project.godot').write_text(text.replace(original, f'config/name="{name}"'), encoding='utf-8')
    shutil.copy2(ROOT / 'icon.svg', project / 'icon.svg')
    if (ROOT / 'icon.svg.import').exists():
        shutil.copy2(ROOT / 'icon.svg.import', project / 'icon.svg.import')
    return project


def probe_directory(name: str) -> Path:
    """user:// of a staged client (Windows default: no custom user dir)."""
    if not name or any(c in name for c in '"/\\:'):
        raise ValueError('Cannot derive client user data directory')
    return Path(os.environ['APPDATA']) / 'Godot' / 'app_userdata' / name / 'probe'


def enable_probe_driver(name: str) -> Path:
    """Opt one staged client into the file-driven probe (block_session.gd).

    Lives in the client's own user://, never in project.godot, so the staged
    project stays identical to a normal one. Stale command/status files from a
    reused name are removed so a driver never reads an old answer.
    """
    directory = probe_directory(name)
    directory.mkdir(parents=True, exist_ok=True)
    for stale in ('command.json', 'status.json'):
        (directory / stale).unlink(missing_ok=True)
    (directory / 'enabled').write_text('1', encoding='utf-8')
    return directory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--extra-world', type=Path, action='append', default=[], help='Verified real geographic payloads; never colony state')
    parser.add_argument('--seconds', type=int, default=1800)
    parser.add_argument('--block-image', default='bsc-block:m1-acceptance')
    parser.add_argument('--backend-image', default='bsc-admission:m1-acceptance')
    parser.add_argument('--performance-probe', action='store_true', help='Opt-in bounded metrics on both clients and Linux server')
    parser.add_argument('--fleet-driver', action='store_true', help='Opt-in file-driven probe commands on every client (tools.fleet_workload); requires --performance-probe')
    parser.add_argument('--players', type=int, choices=(2, 4), default=2, help='Isolated acceptance roster; does not change production defaults')
    parser.add_argument('--world-image', default='bsc-world-data:m1-acceptance')
    parser.add_argument('--token-ttl', type=int, default=7200, help='Isolated identity lifetime; short TTL exercises menu recovery')
    parser.add_argument('--renderers', nargs='+', choices=('forward_plus', 'gl_compatibility'), default=['forward_plus'], help='Per-client renderers (one value applies to all)')
    args = parser.parse_args()
    if os.name != 'nt': parser.error('This runner stages Windows client junctions')
    if args.seconds < 30: parser.error('--seconds must be >= 30')
    if args.fleet_driver and not args.performance_probe: parser.error('--fleet-driver requires --performance-probe')
    if args.token_ttl < 5: parser.error('--token-ttl must be >= 5')
    if len(args.renderers) not in (1, args.players): parser.error('Supply one renderer or one per player')
    payloads = [published_payload()] + [extra_payload(p) for p in args.extra_world]
    if len({p['block_id'] for p in payloads}) != len(payloads): parser.error('Duplicate geographic block')
    for port in [7352, 8769] + list(range(17961, 17961 + len(payloads))):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM if port >= 17961 else socket.SOCK_STREAM) as sock:
            sock.bind(('127.0.0.1', port)) # Fail rather than stop another installation.
    # Windows console binary is a launcher: its PID is not the GUI window PID.
    # Use the sibling executable so automation/cleanup address the actual client.
    godot = Path(args.godot).resolve()
    if godot.name.endswith('_console.exe'):
        sibling = godot.with_name(godot.name.replace('_console.exe', '.exe'))
        if sibling.is_file(): godot = sibling
    run = time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
    output = ROOT / '.cache/normal-entry-sandbox' / run
    output.mkdir(parents=True)
    print('NORMAL_SANDBOX_OUTPUT', output, flush=True)
    name = 'bsc-normal-' + secrets.token_hex(5)
    containers = [name + '-' + suffix for suffix in ['postgres', 'nakama', 'world', 'admission', 'scheduler']]
    pg, identity, world, admission, scheduler = containers
    volumes = [name + '-' + suffix for suffix in ['postgres-state', 'world-state', 'worlds', 'admission-state', 'scheduler-state']]
    pg_volume, world_state, worlds, admission_state, scheduler_state = volumes
    children, streams = [], []
    report = {'scope': 'real normal map/colony entry on isolated empty installation; geographic cache restored, no seeded colony',
              'block': BLOCK, 'production_modified': False, 'completed': False}

    def docker(*command, timeout=120):
        return subprocess.check_output(['docker', *command], text=True, encoding='utf-8', timeout=timeout).strip()

    def save_config(filename, body):
        path = output / (filename + '.private.json')
        path.write_text(json.dumps(body), encoding='utf-8')
        return path

    try:
        images = {key: docker('image', 'inspect', value, '--format', '{{.Id}}') for key, value in
                  [('block', args.block_image), ('backend', args.backend_image), ('world', args.world_image)]}
        report['images'] = images
        docker('network', 'create', name)
        for volume in volumes: docker('volume', 'create', volume)
        password, token, secret, scheduler_token = [secrets.token_urlsafe(32) for _ in range(4)]
        docker('run', '-d', '--name', pg, '--network', name, '--network-alias', 'postgres',
               '-v', pg_volume + ':/var/lib/postgresql', '-e', 'POSTGRES_DB=nakama', '-e', 'POSTGRES_PASSWORD=' + password,
               'postgres:18.6-alpine')
        for _ in range(30):
            result = subprocess.run(['docker', 'exec', pg, 'pg_isready', '-U', 'postgres', '-d', 'nakama'], capture_output=True)
            if result.returncode == 0: break
            time.sleep(1)
        else: raise TimeoutError('Isolated PostgreSQL did not start')
        docker('exec', pg, 'psql', '-U', 'postgres', '-d', 'nakama', '-c',
               "CREATE ROLE bsc LOGIN PASSWORD '" + password + "'")
        docker('exec', pg, 'createdb', '-U', 'postgres', '-O', 'bsc', 'bsc')
        game_database = 'postgresql://bsc:' + password + '@postgres:5432/bsc?sslmode=disable&search_path='
        database = 'postgres:' + password + '@postgres:5432/nakama'
        docker('run', '-d', '--name', identity, '--network', name, '--network-alias', 'nakama', '-p', '127.0.0.1:7352:7350',
               '--entrypoint', '/bin/sh', 'heroiclabs/nakama:3.41.0', '-ec',
               f'/nakama/nakama migrate up --database.address {database} && exec /nakama/nakama --name isolated-normal --database.address {database} --session.token_expiry_sec {args.token_ttl} --session.refresh_token_expiry_sec 604800')
        world_config = save_config('world', {'token': token, 'user_agent': 'BlueStarChronicles normal-entry isolated verification'})
        docker('create', '--name', world, '--network', name, '--network-alias', 'world-data',
               '-v', world_state + ':/state', '-v', worlds + ':/worlds',
               '-v', str(world_config) + ':/run/secrets/world_config:ro', images['world'])
        for payload in payloads:
            payload_path = output / (block_key(payload['block_id']) + '.json')
            payload_path.write_text(json.dumps(payload, ensure_ascii=False), encoding='utf-8')
            docker('cp', str(payload_path), world + ':/worlds/' + payload_path.name)
        docker('start', world)
        admission_config = save_config('admission', {
            'deployment': 'docker-private', 'host': '0.0.0.0', 'port': 8767, 'multi_block': True,
            'database': game_database + 'bsc_admission', 'server_secret': secret, 'world_token': token,
            'nakama_url': 'http://nakama:7350', 'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': 17961,
            'idle_sleep_seconds': 60, 'scheduler': {'token': scheduler_token}, 'capacity': args.players})
        scheduler_config = save_config('scheduler', {
            'host': '0.0.0.0', 'port': 8770, 'multi_block': True, 'database': game_database + 'bsc_scheduler',
            'token': scheduler_token, 'block_secret': secret, 'owner': name, 'block_id': BLOCK,
            'container_prefix': name + '-block-', 'world_payload_volume': worlds, 'port_start': 17961, 'port_end': 17960 + len(payloads),
            'spec': {'Image': images['block'], 'Env': ['BSC_ONLINE_RESIDENTS=1'] + (['BSC_PERFORMANCE_PROBE=1'] if args.performance_probe else []), 'ExposedPorts': {'17937/udp': {}},
                     'HostConfig': {'NetworkMode': name, 'RestartPolicy': {'Name': 'unless-stopped'}}}})
        docker('run', '-d', '--name', scheduler, '--network', name, '--network-alias', 'scheduler',
               '-v', scheduler_state + ':/state', '-v', str(scheduler_config) + ':/run/secrets/scheduler_config:ro',
               '-v', '/var/run/docker.sock:/var/run/docker.sock', '--user', '0',
               '--health-cmd', '/app/bsc-backend health http://127.0.0.1:8770/health',
               '--entrypoint', '/app/bsc-backend',
               images['backend'], 'scheduler', '--config', '/run/secrets/scheduler_config')
        docker('run', '-d', '--name', admission, '--network', name, '--network-alias', 'admission', '-p', '127.0.0.1:8769:8767',
               '-v', admission_state + ':/state', '-v', str(admission_config) + ':/run/secrets/admission_config:ro', images['backend'])
        for _ in range(60):
            try:
                if request('http://127.0.0.1:8769/health')[0] == 200 and request('http://127.0.0.1:7352/healthcheck')[0] == 200: break
            except OSError: pass
            time.sleep(1)
        else: raise TimeoutError('Isolated normal services did not become healthy')
        # Separate short user-data names also prevent concurrent shader-cache
        # creation races and Windows MAX_PATH failures in shader subdirectories.
        project_name = 'BlueStarChronicles-Q' + secrets.token_hex(3)
        projects = []
        for index in range(args.players):
            client_output = output / f'client-{index}'
            client_output.mkdir()
            projects.append(stage_client(client_output, project_name + str(index)))
        manifest = {'run': run, 'output': str(output), 'projects': [str(p) for p in projects], 'project_name': project_name,
                    'admission': admission, 'scheduler': scheduler, 'world': world, 'network': name,
                    'blocks': [p['block_id'] for p in payloads],
                    'performance_probe': args.performance_probe, 'players': args.players,
                    'token_ttl': args.token_ttl, 'renderers': args.renderers,
                    'block_container': name + '-block-' + block_key(BLOCK), 'volumes': volumes, 'clients': [],
                    'probe_directories': [str(enable_probe_driver(project_name + str(i))) for i in range(args.players)] if args.fleet_driver else []}
        client_env = os.environ.copy()
        if args.performance_probe: client_env['BSC_PERFORMANCE_PROBE'] = '1'
        for index in range(args.players):
            log = (output / f'client-{index}.log').open('w', encoding='utf-8'); streams.append(log)
            renderer = args.renderers[index % len(args.renderers)]
            child = subprocess.Popen([str(godot), '--path', str(projects[index]), '--resolution', '1152x768',
                                      '--rendering-method', renderer,
                                      '--position', f'{30 + (index % 2) * 1000},{60 + (index // 2) * 650}'], stdout=log, stderr=subprocess.STDOUT, env=client_env)
            children.append(child)
            manifest['clients'].append(child.pid)
        (output / 'runtime.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
        print('NORMAL_SANDBOX_READY', json.dumps({'clients': manifest['clients'], 'admission': admission}), flush=True)
        deadline = time.monotonic() + args.seconds
        while time.monotonic() < deadline:
            if any(child.poll() is not None for child in children):
                raise RuntimeError('Normal client exited early; preserve logs')
            control = output / 'control.txt'
            if control.exists() and control.read_text().strip() == 'finish':
                report['completed'] = True
                break
            time.sleep(1)
        else: report['error'] = 'Interactive verification window timed out'
    except Exception as exc:
        report['error'] = str(exc)
        raise
    finally:
        for child in children:
            if child.poll() is None: child.terminate(); child.wait(timeout=10)
        for log in streams: log.close()
        # Collect only this run's containers, including dynamically allocated block servers.
        dynamic = subprocess.run(['docker', 'ps', '-aq', '--filter', 'label=bsc.scheduler=' + name], capture_output=True, text=True)
        all_containers = dynamic.stdout.split() + containers
        for container in all_containers:
            logs = subprocess.run(['docker', 'logs', container], capture_output=True, text=True, encoding='utf-8', errors='replace')
            inspected = subprocess.run(['docker', 'inspect', '--format', '{{.Name}}', container], capture_output=True, text=True)
            log_name = inspected.stdout.strip().lstrip('/') if inspected.returncode == 0 else container
            (output / (log_name + '.log')).write_text(logs.stdout + logs.stderr, encoding='utf-8')
        # Identity restore is separate from domain rollback. Keep the private dump
        # only inside this ignored sandbox directory, never in a public report.
        with (output / 'identity-backup.dump').open('wb') as dump:
            backup = subprocess.run(['docker', 'exec', pg, 'pg_dump', '-U', 'postgres', '-d', 'nakama', '-Fc'],
                                    stdout=dump, stderr=subprocess.PIPE)
        report['identity_backup'] = backup.returncode == 0
        if backup.returncode != 0:
            report['completed'] = False
            report['backup_error'] = 'identity dump failed; preserve sandbox logs'
            (output / 'identity-backup-error.log').write_bytes(backup.stderr)
        # Authoritative business data now lives in PostgreSQL, not /state.
        # Keep an actual database archive before allowing volume cleanup.
        with (output / 'game-backup.dump').open('wb') as dump:
            backup = subprocess.run(['docker', 'exec', pg, 'pg_dump', '-U', 'postgres', '-d', 'bsc', '-Fc'],
                                    stdout=dump, stderr=subprocess.PIPE)
        report['game_backup'] = backup.returncode == 0
        if backup.returncode != 0:
            report['completed'] = False
            (output / 'game-backup-error.log').write_bytes(backup.stderr)
        # Preserve container-local operator files separately from database data.
        for container, label in [(admission, 'admission-state'), (scheduler, 'scheduler-state')]:
            stopped = subprocess.run(['docker', 'stop', container], capture_output=True)
            (output / label).mkdir(exist_ok=True)
            copied = subprocess.run(['docker', 'cp', container + ':/state/.', str(output / label)], capture_output=True)
            report[label + '_backup'] = stopped.returncode == 0 and copied.returncode == 0
            if not report[label + '_backup']:
                report['completed'] = False
                (output / (label + '-backup-error.log')).write_bytes(stopped.stderr + copied.stderr)
        for container in all_containers: subprocess.run(['docker', 'rm', '-f', '-v', container], capture_output=True)
        subprocess.run(['docker', 'network', 'rm', name], capture_output=True)
        backups_ok = report.get('identity_backup', False) and report.get('game_backup', False) and all(
            report.get(label + '_backup', False) for label in ('admission-state', 'scheduler-state'))
        if backups_ok:
            for volume in volumes: subprocess.run(['docker', 'volume', 'rm', volume], capture_output=True)
        else:
            report['retained_volumes'] = volumes
        for path in output.glob('*.private.json'): path.unlink()
        (output / 'sandbox-report.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    return 0 if report['completed'] else 1


if __name__ == '__main__': raise SystemExit(main())
