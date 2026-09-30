"""Export pinned Shanghai inputs from a read-only SQLite connection; never use HTTP."""
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import argparse

ROOT = Path(__file__).resolve().parents[1]
BLOCK = 'grid-v1/3014/1212'
BASE = '618cc8539bd72c3154b0184b9f236b87ce4d3f14bdf6550fda354ba9f0580309'
WATER = '66beb5b9d2a5cef10f44a9dac0745eca3d3d83ebc648efc9836caeb2ff2b8034'


def export(database, output):
    with closing(sqlite3.connect(Path(database).resolve().as_uri() + '?mode=ro', uri=True)) as db:
        snapshot = db.execute('SELECT payload FROM snapshots WHERE block=? AND revision=?', (BLOCK, BASE)).fetchone()
        water = db.execute('SELECT payload FROM water_solutions WHERE revision=? AND base_revision=?', (WATER, BASE)).fetchone()
    payloads = {}
    for name, row, revision in [('snapshot', snapshot, BASE), ('water', water, WATER)]:
        if row is None or hashlib.sha256(row[0]).hexdigest() != revision:
            raise ValueError(f'Missing or corrupt pinned {name}; upstream refresh forbidden')
        payloads[name] = row[0]
    solution = json.loads(payloads['water'])
    if solution['solver_version'] != 'game-static-water-v1' or not solution['ready'] or solution['issues']:
        raise ValueError('Pinned static solution is not ready')
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    for name, payload in payloads.items():
        (output / f'{name}.json').write_bytes(payload)
    grid = solution['grid']
    width, height = grid['width'], grid['height']
    wet = {i for i, value in enumerate(grid['signed_distance_m']) if value < 0}
    probes = []
    while wet:
        start = min(wet)
        wet.remove(start)
        pending, component = [start], []
        while pending:
            index = pending.pop()
            component.append(index)
            x, z = index % width, index // width
            for nx, nz in ((x-1, z), (x+1, z), (x, z-1), (x, z+1)):
                neighbour = nz * width + nx
                if 0 <= nx < width and 0 <= nz < height and neighbour in wet:
                    wet.remove(neighbour)
                    pending.append(neighbour)
        deepest = min(component, key=lambda i: (grid['signed_distance_m'][i], i))
        probes.append({'node': [deepest % width, deepest // width], 'wet_nodes': len(component)})
    probes.sort(key=lambda p: (-p['wet_nodes'], p['node']))
    manifest = {'schema_version': 1, 'block_id': BLOCK, 'snapshot_revision': BASE,
                'water_revision': WATER, 'mode': 'game-static', 'network_required': False,
                'water_probes': probes, 'water_grid_size': [width, height]}
    (output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    return manifest


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--database', type=Path, default=ROOT / '.cache/world-online-validation/world.sqlite3')
    parser.add_argument('--output', type=Path, default=ROOT / 'data/shanghai_preview')
    args = parser.parse_args()
    print(json.dumps(export(args.database, args.output), indent=2))
