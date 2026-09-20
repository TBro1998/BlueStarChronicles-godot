"""Read-only container diagnostics for Go service images (no embedded Python)."""
import json
import subprocess


def query(container, sql, database='/state/admission.sqlite3'):
    result = subprocess.run(['docker', 'exec', container, '/app/bsc-backend', 'inspect',
                             '--database', database, '--query', sql],
                            check=True, capture_output=True, text=True, encoding='utf-8', timeout=30)
    return json.loads(result.stdout)


def admission_state(container='bsc-block-admission-1', database='/state/admission.sqlite3'):
    # One SELECT supplies one consistent SQLite read snapshot.
    rows = query(container, """SELECT payload,
        (SELECT json_group_array(json_array(player,peer,epoch)) FROM admitted
         WHERE generation=json_extract(deployment.payload,'$.generation') AND active=1),
        (SELECT revision FROM checkpoints WHERE block=json_extract(deployment.payload,'$.world.block_id')),
        (SELECT payload FROM checkpoints WHERE block=json_extract(deployment.payload,'$.world.block_id'))
        FROM deployment WHERE singleton=1""", database=database)
    if not rows:
        raise RuntimeError('No registered deployment')
    route, active, revision, players = rows[0]
    route = json.loads(route)
    return {'route': route, 'generation': route['generation'], 'world': route['world'],
            'ready': route['ready'], 'active': json.loads(active),
            'revision': revision or 0, 'players': json.loads(players) if players else {}}
