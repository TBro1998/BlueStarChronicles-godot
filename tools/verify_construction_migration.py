"""Differential construction/industry rules plus real PostgreSQL HTTP commits."""
import argparse
import json
import os
from pathlib import Path
import secrets
import subprocess
import time
from tools.go_backend import ROOT, build, admission_process
from tools.postgres import local_database


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    args = parser.parse_args()
    output = ROOT / '.cache/construction-migration' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    vectors = output / 'vectors.json'
    industry_vectors = output / 'industry-vectors.json'
    env = {**os.environ, 'BSC_CONSTRUCTION_VECTORS': str(vectors), 'BSC_INDUSTRY_VECTORS': str(industry_vectors)}
    subprocess.run(['go', 'test', './internal/backend', '-run', '^TestExport(Construction|Industry)Parity$', '-count=1'], cwd=ROOT/'server/go', env=env, check=True)
    report = {'passed': False, 'scope': 'Godot construction reducer parity and PostgreSQL snapshot persistence'}
    private = output/'http.private.json'

    def godot(script, argument, name, marker):
        with (output/name).open('w', encoding='utf-8') as log:
            result = subprocess.run([args.godot, '--headless', '--path', str(ROOT), '--script', script, '--', str(argument)], stdout=log, stderr=subprocess.STDOUT, timeout=45)
        text = (output/name).read_text(encoding='utf-8')
        if result.returncode or marker not in text:
            raise RuntimeError('Godot verification failed: '+str(output/name))

    try:
        godot('tests/godot/test_construction_parity.gd', vectors, 'parity.log', 'CONSTRUCTION_PARITY cases=171 failures=0')
        godot('tests/godot/test_industry_parity.gd', industry_vectors, 'industry-parity.log', 'INDUSTRY_PARITY cases=1408 failures=0')
        journal = local_database(output/'domain')
        block = 'grid-v1/3014/1212'
        subprocess.run([str(build()), 'seed-field-fixture', '--database', journal, '--block', block], check=True)
        secret = secrets.token_urlsafe(32)
        config = {'database':local_database(output/'admission'), 'journal_database':journal, 'block_id':block,
                  'gameplay_godot': str(Path(args.godot).resolve()), 'gameplay_project': str(ROOT),
                  'server_secret':secret, 'game_host':'127.0.0.1', 'game_port':17937, 'capacity':2}
        with admission_process(config, output) as (url, _):
            world = {'protocol':'block-net-v1','block_id':block,'engine':'test-engine','snapshot':'a'*64,'water':'b'*64,'heightfield':'c'*64,'collision':'d'*64}
            private.write_text(json.dumps({'url':url,'secret':secret,'world':world}), encoding='utf-8')
            godot('tests/godot/test_construction_http.gd', private, 'http.log', 'CONSTRUCTION_HTTP failures=0')
        with (output/'replay.json').open('w') as stream:
            subprocess.run([str(build()), 'replay','--database',journal,'--block',block], check=True, stdout=stream)
        report['passed'] = True
        print('CONSTRUCTION_MIGRATION_PASS', output)
    finally:
        private.unlink(missing_ok=True)
        (output/'summary.json').write_text(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
