"""Explicit empty-block upgrade to the already built image, retaining durable volumes.
Refuses active players. Stops admission/scheduler first to prevent concurrent new joins.
"""
import json
import subprocess
from tools.provision_scheduler import ROOT, COMPOSE, run


def main():
    compose = COMPOSE + ['-f', str(ROOT / 'server/docker/scheduled.yml')]
    private = ROOT / '.cache/docker-private/scheduler.json'
    config = json.loads(private.read_text())
    image = json.loads(run(['docker', 'image', 'inspect', 'bsc-block:godot-4.7.2-local']))[0]['Id']
    admission_id = run(COMPOSE + ['ps', '-q', 'admission'])
    probe = "import sqlite3,json;d=sqlite3.connect('/state/admission.sqlite3');r=d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone();g=json.loads(r[0])['generation'] if r else '';print(d.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1',(g,)).fetchone()[0])"
    if run(['docker', 'exec', admission_id, 'python', '-c', probe]) != '0':
        raise SystemExit('Refusing upgrade: active players')
    subprocess.run(compose + ['stop', 'scheduler'], check=True)
    subprocess.run(compose + ['stop', 'admission'], check=True)
    check = subprocess.check_output(compose + ['run', '--rm', '--no-deps', '--entrypoint', 'python', 'admission', '-c', probe], text=True).strip()
    if check != '0':
        subprocess.run(compose + ['up', '-d', '--wait'], check=True)
        raise SystemExit('A player joined during drain; upgrade canceled')
    existing = json.loads(run(['docker', 'inspect', config['name']]))[0]
    if existing['Config'].get('Labels', {}).get('bsc.scheduler') != config['owner']:
        raise SystemExit('Refusing to replace foreign container; control services left stopped')
    run(['docker', 'stop', config['name']])
    run(['docker', 'rm', config['name']])
    config['spec']['Image'] = image
    temporary = private.with_suffix('.tmp')
    temporary.write_text(json.dumps(config, indent=2))
    temporary.replace(private)
    subprocess.run(compose + ['up', '-d', '--force-recreate', '--wait', '--wait-timeout', '120', 'scheduler', 'admission'], check=True)
    print('EMPTY_BLOCK_UPGRADED: next authenticated admission request starts the new image; volumes preserved')


if __name__ == '__main__': main()
