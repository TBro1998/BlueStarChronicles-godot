"""Real Godot rule parity, private worker IPC and PostgreSQL persistence regression.

Includes formal player split/prepare/accept/merge over real Godot HTTP.
Graphical UI and full ENet travel acceptance remain separate checks.
"""
import argparse
import json
import os
from pathlib import Path
import secrets
import subprocess
import time
from tools.go_backend import ROOT
from tools.prepare_docker import stage_gameplay


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', type=Path, required=True)
    args = parser.parse_args()
    if not os.environ.get('BSC_TEST_DATABASE_URL'):
        parser.error('BSC_TEST_DATABASE_URL is required (real PostgreSQL; do not skip storage tests)')
    executable = args.godot.resolve()
    output = ROOT / '.cache/gameplay-migration' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    stage_gameplay(ROOT, output / 'worker')
    vectors = output / 'vectors.json'
    env = {**os.environ, 'BSC_GAMEPLAY_VECTORS': str(vectors),
           'BSC_GAMEPLAY_GODOT': str(executable), 'BSC_GAMEPLAY_PROJECT': str(output / 'worker')}
    report = {'passed': False, 'scope': 'menu, gathering, dormant rules and formal player asset HTTP; graphical/ENet acceptance separate'}

    def run(name, argv, cwd, timeout=180, marker=None):
        path = output / name
        with path.open('w', encoding='utf-8') as log:
            result = subprocess.run(argv, cwd=cwd, env=env, stdout=log, stderr=subprocess.STDOUT, timeout=timeout)
        text = path.read_text(encoding='utf-8')
        if result.returncode or 'SCRIPT ERROR:' in text or (marker and marker not in text):
            raise RuntimeError('verification failed: ' + str(path))

    try:
        run('export.log', ['go', 'test', './internal/backend', '-run', '^TestExportGameplayParity$', '-count=1', '-v'], ROOT / 'server/go')
        count = len(json.loads(vectors.read_text())['vectors'])
        run('parity.log', [str(executable), '--headless', '--path', str(ROOT), '--script', 'tests/godot/test_gameplay_parity.gd', '--', str(vectors)], ROOT,
            marker=f'GAMEPLAY_PARITY cases={count} failures=0')
        run('go.log', ['go', 'test', './...', '-count=1', '-v'], ROOT / 'server/go')
        run('vet.log', ['go', 'vet', './...'], ROOT / 'server/go')
        report.update(passed=True, parity_cases=count, worker_ipc=True, postgres=True, formal_player_transfer_http=True)
        print('GAMEPLAY_MIGRATION_PASS', output)
    finally:
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')


if __name__ == '__main__':
    main()
