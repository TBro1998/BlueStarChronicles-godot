"""Verify the manual Docker stack: real Windows clients, Linux export and Docker restarts.

Requires the dedicated bsc-block Compose stack, with no human players connected.
Only this project's admission/block processes are faulted. Leaves services running;
removes only verification clients/private temporary configuration, never volumes.
"""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
COMPOSE = ['docker', 'compose', '--env-file', str(ROOT / '.cache/docker-private/compose.env'),
           '-f', str(ROOT / 'server/docker/compose.yml')]


def command(args, check=True):
    result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, encoding='utf-8', errors='replace', timeout=30)
    if check and result.returncode:
        raise RuntimeError(f'command failed ({args[0]}): {result.stderr[-2000:]}')
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--scheduled', action='store_true', help='verify the on-demand managed block')
    args = parser.parse_args()
    if args.scheduled: COMPOSE.extend(['-f', str(ROOT / 'server/docker/scheduled.yml')])
    output = ROOT / '.cache/docker-verification' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('DOCKER_VERIFY_OUTPUT', output, flush=True)
    clients, private, checks = {}, [], []
    containers = {service: command(COMPOSE + ['ps', '-q', service]).strip() for service in ['admission', 'block']}
    if args.scheduled:
        containers['block'] = command(['docker', 'inspect', '--format', '{{.Id}}', 'bsc-managed-shanghai']).strip()
    if not all(containers.values()): raise RuntimeError('Start the manual Compose stack before verification')

    def inspect(service):
        # Never emit full inspect/config/environment; those can include credentials.
        raw = command(['docker', 'inspect', '--format', '{{json .State}}|{{.RestartCount}}|{{.HostConfig.RestartPolicy.Name}}', containers[service]])
        state, count, policy = raw.strip().split('|')
        return json.loads(state), int(count), policy

    def logs(service):
        result = subprocess.run(['docker', 'logs', containers[service]], capture_output=True,
                                text=True, encoding='utf-8', errors='replace', timeout=15)
        return result.stdout + result.stderr

    def records(prefix):
        return [json.loads(line[len(prefix):]) for line in logs('block').splitlines() if line.startswith(prefix)]

    def state():
        code = "import sqlite3,json; d=sqlite3.connect('/state/admission.sqlite3'); r=json.loads(d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone()[0]); print(json.dumps({'generation':r['generation'],'world':r['world'],'active':d.execute('SELECT player,peer,epoch FROM admitted WHERE generation=? AND active=1',(r['generation'],)).fetchall()}))"
        return json.loads(command(['docker', 'exec', containers['admission'], 'python', '-c', code]))

    def wait(predicate, description, timeout=60, check_clients=True):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if check_clients:
                for name, (proc, _, path) in clients.items():
                    text = path.read_text(encoding='utf-8', errors='replace')
                    if proc.poll() is not None or 'ERROR:' in text:
                        raise RuntimeError(name + ' failed: ' + text[-2500:])
            if predicate(): return
            time.sleep(.25)
        raise RuntimeError('timeout: ' + description)

    def launch(name, device):
        path = output / (name + '.private.json')
        path.write_text(json.dumps({'role': 'client', 'admission_url': 'http://127.0.0.1:8769',
            'nakama_port': 7352, 'device_id': device, 'auto': True}), encoding='utf-8')
        private.append(path)
        logpath = output / (name + '.log')
        log = logpath.open('w', encoding='utf-8')
        process = subprocess.Popen([args.godot, '--headless', '--path', str(ROOT),
            'res://scenes/network/lifecycle_session.tscn', '--', str(path)], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        clients[name] = (process, log, logpath)

    def stop_clients():
        for proc, log, _ in clients.values():
            if proc.poll() is None: proc.kill(); proc.wait(timeout=10)
            log.close()
        clients.clear()

    def crash(service):
        # tini is PID 1; kill its application child to exercise unexpected exit.
        if service == 'admission':
            code = "import pathlib,os,signal; p=[int(x.name) for x in pathlib.Path('/proc').iterdir() if x.name.isdigit() and x.name != '1' and x.joinpath('cmdline').exists() and b'python\\x00-m\\x00server.admission\\x00' in x.joinpath('cmdline').read_bytes()]; assert len(p)==1,p; os.kill(p[0],signal.SIGKILL)"
            fault_command = ['docker', 'exec', containers[service], 'python', '-c', code]
        else:
            code = 'for p in /proc/[0-9]*/comm; do read -r name < "$p" || continue; if [ "$name" = "block.x86_64" ]; then pid=${p#/proc/}; pid=${pid%/comm}; kill -KILL "$pid"; exit; fi; done; exit 1'
            fault_command = ['docker', 'exec', containers[service], '/bin/sh', '-c', code]
        result = subprocess.run(fault_command, capture_output=True, text=True, timeout=15)
        # Docker may terminate the exec session when tini exits after its child.
        if result.returncode not in (0, 137, 143):
            raise RuntimeError(f'{service} fault injection failed ({result.returncode}): {result.stderr}')

    try:
        wait(lambda: all(inspect(s)[0].get('Health', {}).get('Status') == 'healthy' for s in containers), 'healthy stack')
        if state()['active']: raise RuntimeError('Verification requires an empty block, not active human sessions')
        for service in containers:
            if inspect(service)[2] != 'unless-stopped': raise RuntimeError('missing restart policy')
        baseline = len(records('LIFE_PROOF '))
        run = secrets.token_hex(8)
        launch('client1', 'docker-proof-a-' + run)
        wait(lambda: len(records('LIFE_PROOF ')) > baseline, 'first client state proof')
        launch('client2', 'docker-proof-b-' + run)
        wait(lambda: len([r for r in records('LIFE_PROOF ')[baseline:] if r['players'] == 2]) >= 2, 'two-client cross-OS state proof')
        before = state()
        checks.append('Windows clients -> published UDP -> Linux release export; real Nakama and matching terrain/collision')
        block_count = inspect('block')[1]
        admission_count = inspect('admission')[1]
        barrier_count = len(records('LIFE_RUNNING '))
        crash('admission')
        wait(lambda: inspect('admission')[1] > admission_count and inspect('admission')[0].get('Health', {}).get('Status') == 'healthy', 'Docker automatic admission restart', timeout=15)
        after = state()
        if after != before: raise RuntimeError('admission restart changed generation, world or active sessions')
        # Force a transient outage longer than a heartbeat without stopping Docker's process.
        # The paused process cannot respond; unpause within the existing authority lease.
        command(['docker', 'pause', containers['admission']])
        try:
            wait(lambda: 'ADMISSION_DEGRADED' in logs('block'), 'heartbeat degradation during paused authority', timeout=10)
        finally:
            command(['docker', 'unpause', containers['admission']])
        wait(lambda: 'ADMISSION_RECOVERED' in logs('block'), 'heartbeat recovery', timeout=10)
        if inspect('block')[1] != block_count or state() != before or len(records('LIFE_RUNNING ')) != barrier_count:
            raise RuntimeError('transient admission interruption replaced block or sessions')
        checks.append('Admission process killed: Docker restart, persistent generation/sessions; paused authority recovers without rebase')
        proofs = records('LIFE_PROOF ')[baseline:]
        stop_clients()
        wait(lambda: not state()['active'] and 'LIFE_EMPTY_READY' in logs('block'), 'release verification clients')
        previous_generation = state()['generation']
        # Ensure the container is past Docker's successful-start monitoring window.
        crash('block')
        wait(lambda: inspect('block')[1] > block_count and inspect('block')[0].get('Health', {}).get('Status') == 'healthy', 'Docker automatic block restart', timeout=90)
        wait(lambda: state()['generation'] != previous_generation, 'fresh generation after new process')
        if state()['active']: raise RuntimeError('new process inherited stale active sessions')
        block_count = inspect('block')[1]
        checks.append('Empty block process killed: Docker restart, terrain ready, new generation; no world-save recovery claimed')
        baseline = len(records('LIFE_PROOF '))
        launch('after-restart', 'docker-proof-c-' + run)
        wait(lambda: len(records('LIFE_PROOF ')) > baseline, 'fresh client enters restarted Linux block')
        proofs += records('LIFE_PROOF ')[baseline:]
        stop_clients()
        wait(lambda: not state()['active'], 'release final client')
        # Admission container replacement must also retain its named-volume database.
        before = state()
        command(COMPOSE + ['up', '-d', '--no-deps', '--force-recreate', 'admission'])
        containers['admission'] = command(COMPOSE + ['ps', '-q', 'admission']).strip()
        wait(lambda: inspect('admission')[0].get('Health', {}).get('Status') == 'healthy', 'recreated admission healthy', timeout=15)
        if state() != before: raise RuntimeError('container replacement lost persisted route')
        wait(lambda: inspect('block')[1] == block_count and inspect('block')[0].get('Health', {}).get('Status') == 'healthy', 'block still healthy after admission recreation', timeout=10)
        if 'ERROR:' in logs('block'):
            raise RuntimeError('unexpected block runtime errors; inspect archived block.log')
        checks.append('Admission container recreated using named volume; route retained')
        report = {'passed': True, 'checks': checks, 'proofs': proofs,
                  'scope': 'fixed Shanghai / host loopback / Windows clients + Linux Docker / empty-block process restart, no persisted gameplay recovery',
                  'block_restart_count': inspect('block')[1], 'block_generation': state()['generation']}
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print('DOCKER_VERIFY_PASS', len(checks), 'checks', flush=True)
        return 0
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'checks': checks, 'error': str(exc)}, indent=2), encoding='utf-8')
        print('DOCKER_VERIFY_FAIL', exc, flush=True)
        return 1
    finally:
        stop_clients()
        for service in containers:
            (output / (service + '.log')).write_text(logs(service), encoding='utf-8')
        for path in private: path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
