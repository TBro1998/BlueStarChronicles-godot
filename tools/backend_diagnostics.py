"""Read-only container diagnostics for Go service images (no embedded Python)."""
import json
import subprocess
from pathlib import PurePosixPath


def query(container, sql, database='/state/admission.sqlite3'):
    result = subprocess.run(['docker', 'exec', container, '/app/bsc-backend', 'inspect',
                             '--database', database, '--query', sql],
                            check=True, capture_output=True, text=True, encoding='utf-8', timeout=30)
    return json.loads(result.stdout)


def admission_state(container='bsc-block-admission-1', database='/state/admission.sqlite3', player_database=None):
    # These are two independently consistent snapshots, not a cross-database
    # transaction. Players are read ONLY from global authority, never checkpoints.
    rows = query(container, """SELECT payload,
        (SELECT json_group_array(json_array(player,peer,epoch)) FROM admitted
         WHERE generation=json_extract(deployment.payload,'$.generation') AND active=1),
        (SELECT revision FROM checkpoints WHERE block=json_extract(deployment.payload,'$.world.block_id'))
        FROM deployment WHERE singleton=1""", database=database)
    if not rows:
        raise RuntimeError('No registered deployment')
    route, active, block_revision = rows[0]
    route = json.loads(route)
    if player_database is None:
        directory = PurePosixPath(database).parent
        if directory.name == 'blocks':
            directory = directory.parent
        player_database = str(directory / 'players.sqlite3')
    block = route['world']['block_id'].replace("'", "''")
    records = query(container, "SELECT player,payload FROM player_records "
                    f"WHERE json_extract(payload,'$.current_block_id')='{block}'", database=player_database)
    records = {player: json.loads(payload) for player, payload in records}
    players = {player: record['state'] for player, record in records.items() if record['state'] is not None}
    revisions = {player: record['revision'] for player, record in records.items()}
    return {'route': route, 'generation': route['generation'], 'world': route['world'],
            'ready': route['ready'], 'active': json.loads(active), 'block_revision': block_revision or 0,
            'revision': max(revisions.values(), default=0), 'player_revisions': revisions, 'players': players}
