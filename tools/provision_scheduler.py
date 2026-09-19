"""Provision the fixed scheduler from the trusted manual deployment (no client-supplied spec).
Run after preparing/building the manual stack. Refuses to interrupt active players.
"""
import json
from pathlib import Path
import secrets
import subprocess

ROOT = Path(__file__).resolve().parents[1]
COMPOSE = ['docker', 'compose', '--env-file', str(ROOT / '.cache/docker-private/compose.env'),
           '-f', str(ROOT / 'server/docker/compose.yml')]


def run(args):
    return subprocess.check_output(args, text=True, cwd=ROOT).strip()


def main():
    private = ROOT / '.cache/docker-private'
    target = private / 'scheduler.json'
    if target.exists():
        raise SystemExit('Scheduler configuration exists; reuse it, do not rotate allocation ownership.')
    admission_id = run(COMPOSE + ['ps', '-q', 'admission'])
    probe = "import sqlite3,json;d=sqlite3.connect('/state/admission.sqlite3');r=d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone();g=json.loads(r[0])['generation'] if r else '';print(d.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1',(g,)).fetchone()[0])"
    if run(['docker', 'exec', admission_id, 'python', '-c', probe]) != '0':
        raise SystemExit('Active players: drain the manual block before provisioning scheduling')
    block_id = run(COMPOSE + ['ps', '-q', 'block'])
    old = json.loads(run(['docker', 'inspect', block_id]))[0]
    if old['Config']['Labels'].get('com.docker.compose.project') != 'bsc-block':
        raise SystemExit('Not the expected manual project')
    spec = {k: old['Config'][k] for k in ['User', 'Env', 'Entrypoint', 'WorkingDir', 'Healthcheck', 'ExposedPorts']}
    spec['Image'] = old['Image'] # immutable local content digest, not mutable image tag
    allowed = ['Init', 'Binds', 'Mounts', 'ReadonlyRootfs', 'Tmpfs', 'CapDrop', 'SecurityOpt', 'Memory',
               'NanoCpus', 'PidsLimit', 'RestartPolicy', 'LogConfig', 'PortBindings']
    spec['HostConfig'] = {k: old['HostConfig'][k] for k in allowed if old['HostConfig'].get(k) is not None}
    spec['HostConfig']['NetworkMode'] = 'bsc-block_control'
    spec['NetworkingConfig'] = {'EndpointsConfig': {'bsc-block_control': {}}}
    # Reject accidental provisioning of privileged or broadly mounted templates.
    binds = spec['HostConfig'].get('Binds', [])
    mounts = spec['HostConfig'].get('Mounts', [])
    if binds or len(mounts) != 1 or mounts[0].get('Target') != '/run/secrets/block_config' or mounts[0].get('ReadOnly') is not True:
        raise SystemExit('Unexpected block mounts')
    if old['HostConfig']['Privileged'] or spec['User'] != '10001:10001':
        raise SystemExit('Unsafe block template')
    token = secrets.token_urlsafe(48)
    config = {'token': token, 'block_id': 'grid-v1/6029/2424', 'database': '/state/scheduler.sqlite3',
              'name': 'bsc-managed-shanghai', 'owner': secrets.token_hex(16), 'spec': spec}
    target.write_text(json.dumps(config, indent=2), encoding='utf-8')
    path = private / 'admission.json'
    admission = json.loads(path.read_text())
    admission['scheduler'] = {'token': token}
    path.write_text(json.dumps(admission, indent=2), encoding='utf-8')
    # Explicit stop frees the fixed UDP port and prevents Docker restarting the manual block.
    subprocess.run(COMPOSE + ['stop', 'block'], check=True, cwd=ROOT)
    print('SCHEDULER_PROVISIONED: apply compose.yml + scheduled.yml; manual block stopped, volumes retained')


if __name__ == '__main__': main()
