"""Explicit offline migration of published static water to the current solver version.

Published world payloads are immutable and the game_water_anchors table is
write-once, so a solver version change can never take effect in place. This
tool must run while the world service is stopped. It:

1. moves every published payload whose static water was derived by an older
   solver into a timestamped backup directory (never deletes it);
2. removes anchor rows whose policy is not the current solver version, after
   copying them into the same backup.

Source snapshots, resource balances and current-version payloads are untouched.
The affected blocks are re-derived with the current solver on their next request.
Run without --apply first to see what would change.
"""
import argparse
import json
from pathlib import Path
import shutil
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from server.world_data.__main__ import InstanceLock
from server.world_data.static_water import VERSION
from server.world_data.store import Store, canonical


def stale_payloads(worlds):
    result = []
    for path in sorted(Path(worlds).glob('*.json')):
        payload = json.loads(path.read_bytes())
        water = payload.get('water')
        if water and water['solution'].get('solver_version') != VERSION:
            result.append((path, payload['block_id'], water['solution'].get('solver_version')))
    return result


def migrate(state, worlds, backup_root, apply=False):
    store = Store(Path(state) / 'world.sqlite3')
    payloads = stale_payloads(worlds)
    anchors = {key: value for key, value in store.game_water_anchors().items()
               if value.get('policy') != VERSION}
    report = {'solver_version': VERSION, 'applied': apply,
              'payloads': [{'file': path.name, 'block_id': block, 'solver_version': version}
                           for path, block, version in payloads],
              'stale_anchor_count': len(anchors)}
    if not apply or not (payloads or anchors):
        return report
    backup = Path(backup_root) / time.strftime('static-water-%Y%m%d-%H%M%S')
    (backup / 'worlds').mkdir(parents=True)
    # Anchors are copied before any deletion so a failed migration can be replayed.
    (backup / 'anchors.json').write_bytes(canonical(anchors))
    shutil.copy2(Path(state) / 'world.sqlite3', backup / 'world.sqlite3')
    for path, _, _ in payloads:
        shutil.move(str(path), str(backup / 'worlds' / path.name))
    with store.connect() as db:
        db.execute('BEGIN IMMEDIATE')
        db.executemany('DELETE FROM game_water_anchors WHERE key=?', [(key,) for key in sorted(anchors)])
    report['backup'] = str(backup)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--state', required=True, help='World service state directory containing world.sqlite3')
    parser.add_argument('--worlds', required=True, help='Published world payload directory')
    parser.add_argument('--backup', required=True, help='Directory to receive the timestamped backup')
    parser.add_argument('--apply', action='store_true', help='Perform the migration; default is a dry run')
    args = parser.parse_args()
    if not (Path(args.state) / 'world.sqlite3').is_file():
        parser.error('State directory has no world.sqlite3')
    # The service holds this lock; refuse to migrate under a running service.
    lock = InstanceLock(Path(args.state) / 'service.lock')
    try:
        print(json.dumps(migrate(args.state, args.worlds, args.backup, args.apply), indent=2, ensure_ascii=False))
    finally:
        lock.close()


if __name__ == '__main__':
    main()
