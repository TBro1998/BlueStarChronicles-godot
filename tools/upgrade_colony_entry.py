"""Idle-only paired Go/Godot online-resident upgrade with cold state backups.
Does not delete volumes or touch the independent bsc-nakama stack.
Failure after activation deliberately does NOT auto-downgrade a journal containing
new field_refill events. Recover forward, or restore the entire cold backup offline.
"""
import argparse
import json
import secrets
import shutil
import sqlite3
import subprocess
import time
from tools.migrate_go_backend import COMPOSE, ROOT, run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    targets = {'block': 'bsc-block:colony-entry', 'admission': 'bsc-admission:colony-entry', 'scheduler': 'bsc-scheduler:colony-entry'}
    image_ids = {service: run(['docker', 'image', 'inspect', '--format', '{{.Id}}', tag]) for service, tag in targets.items()}
    if not args.apply:
        print('Images ready. --apply requires no running block servers and no active players.')
        return
    names = run(['docker', 'ps', '--format', '{{.Names}}']).splitlines()
    if any(n.startswith('bsc-world-') or n in ['bsc-managed-shanghai', 'bsc-block-block-1'] for n in names):
        raise RuntimeError('Wait for every block to sleep; active deployments are not migrated')
    if run(['docker','exec','bsc-block-admission-1','/app/bsc-backend','active','--directory','/state/blocks']) != '0':
        raise RuntimeError('Active players; refusing upgrade')
    stamp = time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
    output = ROOT / '.cache/colony-entry-upgrade' / stamp
    output.mkdir(parents=True)
    report = {'passed': False, 'backup': str(output), 'targets': image_ids, 'previous': {}, 'integrity': []}
    private = ROOT / '.cache/docker-private'
    shutil.copytree(private, output / 'private')
    spec_path = private / 'scheduler-multi.json'
    spec = json.loads(spec_path.read_text())
    for service in targets:
        old = spec['spec']['Image'] if service == 'block' else run(['docker','inspect','--format','{{.Image}}','bsc-block-'+service+'-1'])
        tag = 'bsc-' + service + ':before-entry-' + stamp
        run(['docker','tag',old,tag]); report['previous'][service] = tag
    stopped = False
    try:
        run(COMPOSE + ['stop','admission','scheduler'])
        stopped = True
        # Recheck after closing the admission race, using stopped container volumes.
        active = run(COMPOSE + ['run','--rm','--no-deps','--entrypoint','/app/bsc-backend','admission','active','--directory','/state/blocks'])
        if active != '0': raise RuntimeError('Player entered during drain; original services must be resumed')
        for service in ['admission','scheduler']:
            dest = output / service; dest.mkdir()
            run(['docker','cp','bsc-block-'+service+'-1:/state/.',str(dest)])
            # Linux writers are stopped; only inspect the copied files on Windows.
            for path in sorted(dest.rglob('*')):
                if path.suffix not in ['.sqlite','.sqlite3','.db']: continue
                with sqlite3.connect(path.as_uri()+'?mode=ro', uri=True) as db:
                    if db.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
                        raise RuntimeError('Bad SQLite backup: '+str(path))
                report['integrity'].append(str(path.relative_to(output)))
        with (output / 'identity.sql').open('wb') as stream:
            subprocess.run(['docker','exec','bsc-block-postgres-1','sh','-c','pg_dumpall -U "${POSTGRES_USER:-postgres}"'], check=True, stdout=stream)
        # After admission is stopped no new block can start. Remove only this
        # scheduler's stopped dynamic allocations, keeping all state volumes.
        ids = run(['docker','ps','-aq','--filter','label=bsc.scheduler='+spec['owner']]).splitlines()
        for container in ids:
            info = json.loads(run(['docker','inspect',container]))[0]
            if not info['Name'].startswith('/bsc-world-'): continue
            if info['State']['Running']: raise RuntimeError('A block started during drain; resume original services and wait for sleep')
            run(['docker','rm',container])
        spec['spec']['Image'] = image_ids['block']
        spec['spec']['Env'] = [e for e in spec['spec'].get('Env',[]) if not e.startswith('BSC_ONLINE_RESIDENTS=')] + ['BSC_ONLINE_RESIDENTS=1']
        tmp = spec_path.with_suffix('.tmp'); tmp.write_text(json.dumps(spec,indent=2)); tmp.replace(spec_path)
        for service, tag in targets.items():
            local = 'bsc-block:godot-4.7.2-local' if service == 'block' else 'bsc-'+service+':local'
            run(['docker','tag',tag,local])
        report['activated'] = True
        run(COMPOSE + ['up','-d','--no-deps','--force-recreate','--wait','--wait-timeout','120','scheduler','admission'])
        report['passed'] = True
        print('COLONY_ENTRY_UPGRADED', output)
    except Exception as exc:
        report['error'] = str(exc)
        if stopped and not report.get('activated'):
            shutil.copy2(output/'private/scheduler-multi.json',spec_path)
            run(COMPOSE + ['start','scheduler','admission'])
            report['recovery'] = 'original control plane resumed; no new images activated'
        else:
            report['recovery'] = 'do not downgrade new journals; recover forward or restore cold backup while all writers are stopped'
        raise
    finally:
        (output/'summary.json').write_text(json.dumps(report,indent=2),encoding='utf-8')


if __name__ == '__main__':
    main()
