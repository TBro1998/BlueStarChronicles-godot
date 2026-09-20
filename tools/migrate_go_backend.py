"""Switch the existing private multi-block stack to prebuilt Go images.
Requires an idle development stack. Stops writers, backs up complete SQLite/WAL
state directories, verifies every journal with Go, then replaces only the two services.
No volumes, credentials, Nakama, world data or block images are replaced.
"""
import argparse
import json
from pathlib import Path
import secrets
import sqlite3
import subprocess
import time
from tools.go_backend import ROOT, build

COMPOSE = ['docker', 'compose', '--env-file', str(ROOT / '.cache/docker-private/compose.env')]
for filename in ['compose.yml', 'scheduled.yml', 'multi.yml']:
    COMPOSE += ['-f', str(ROOT / 'server/docker' / filename)]


def run(args):
    return subprocess.check_output(args, cwd=ROOT, text=True, encoding='utf-8', errors='replace', timeout=120).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apply', action='store_true', help='perform the idle-stack migration')
    args = parser.parse_args()
    for service in ['admission', 'scheduler']:
        run(['docker', 'image', 'inspect', '--format', '{{.Id}}', f'bsc-{service}:go-migration'])
    if not args.apply:
        print('Go images available. Use --apply to stop idle service writers, back up state and switch.')
        return 0
    binary = build()
    tag = time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
    output = ROOT / '.cache/go-migration' / tag
    output.mkdir(parents=True)
    names = {s: 'bsc-block-' + s + '-1' for s in ['admission', 'scheduler']}
    report = {'passed': False, 'backup': str(output), 'images': {}, 'journals': []}
    # Existing runtime may be Python or Go; SQLite checks run on stopped backup copies below.
    # Refuse any running dynamic block before stopping its authority services.
    running = run(['docker', 'ps', '--format', '{{.Names}}']).splitlines()
    if any(name.startswith('bsc-world-') or name in ['bsc-managed-shanghai', 'bsc-block-block-1'] for name in running):
        raise RuntimeError('Migration requires all block servers stopped; do not disconnect active players')
    for service, name in names.items():
        old = run(['docker', 'inspect', '--format', '{{.Image}}', name])
        rollback = f'bsc-{service}:before-go-{tag}'
        run(['docker', 'tag', old, rollback])
        report['images'][service] = {'previous': rollback, 'target': f'bsc-{service}:go-migration'}
    stopped = False
    switched = False
    try:
        run(COMPOSE + ['stop', 'admission', 'scheduler'])
        stopped = True
        for service, name in names.items():
            dest = output / service
            dest.mkdir()
            run(['docker', 'cp', name + ':/state/.', str(dest)])
            for path in sorted(dest.rglob('*')):
                if path.suffix not in ['.sqlite', '.sqlite3', '.db']:
                    continue
                with sqlite3.connect(path.as_uri() + '?mode=ro', uri=True) as db:
                    if db.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
                        raise RuntimeError('SQLite integrity check failed: ' + str(path))
                    tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                    if 'admitted' in tables:
                        active = db.execute("SELECT COUNT(*) FROM admitted WHERE active=1 AND generation IN (SELECT json_extract(payload,'$.generation') FROM deployment WHERE json_extract(payload,'$.lease_until')>?)", (time.time(),)).fetchone()[0]
                        if active:
                            raise RuntimeError('Active player sessions; aborting migration')
                    blocks = [r[0] for r in db.execute('SELECT block FROM colonies')] if 'colonies' in tables else []
                for block in blocks:
                    result = json.loads(run([str(binary), 'replay', '--database', str(path), '--block', block]))
                    report['journals'].append({'block': block, 'sequence': result['sequence'], 'chain': result['chain']})
        for service in names:
            run(['docker', 'tag', f'bsc-{service}:go-migration', f'bsc-{service}:local'])
        switched = True
        run(COMPOSE + ['up', '-d', '--no-deps', '--force-recreate', '--wait', 'scheduler', 'admission'])
        for service, name in names.items():
            exe = run(['docker', 'exec', name, '/bin/sh', '-c', 'command -v python || true'])
            if exe:
                raise RuntimeError('Unexpected Python runtime in Go image')
            port = 8767 if service == 'admission' else 8770
            run(['docker', 'exec', name, '/app/bsc-backend', 'health', f'http://127.0.0.1:{port}/health'])
        report['passed'] = True
        print('GO_MIGRATION_PASS', output)
    except Exception as exc:
        report['error'] = str(exc)
        if switched:
            run(COMPOSE + ['stop', 'admission', 'scheduler'])
            for service in names:
                run(['docker', 'tag', report['images'][service]['previous'], f'bsc-{service}:local'])
            run(COMPOSE + ['up', '-d', '--no-deps', '--force-recreate', '--wait', 'scheduler', 'admission'])
            report['rollback'] = 'previous images restored; compatible SQLite state retained'
        elif stopped:
            run(COMPOSE + ['start', 'scheduler', 'admission'])
            report['rollback'] = 'original containers restarted; no image switch'
        raise
    finally:
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
