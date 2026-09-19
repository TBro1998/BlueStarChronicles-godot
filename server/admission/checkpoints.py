"""Versioned authoritative player checkpoints; SQLite transaction is the commit boundary."""
import hashlib
import json
import math
from .service import AdmissionError, canonical


def validate_players(players):
    if not isinstance(players, dict) or len(players) > 128:
        raise AdmissionError(400, 'invalid_checkpoint')
    for player, state in players.items():
        if not isinstance(player, str) or not 1 <= len(player) <= 128 or not isinstance(state, dict) or set(state) != {'position', 'velocity', 'jump_held'}:
            raise AdmissionError(400, 'invalid_checkpoint')
        for field in ['position', 'velocity']:
            vector = state[field]
            if not isinstance(vector, list) or len(vector) != 3 or any(type(x) not in (int, float) or not math.isfinite(x) or abs(x) > 100000 for x in vector):
                raise AdmissionError(400, 'invalid_checkpoint')
        if type(state['jump_held']) is not bool:
            raise AdmissionError(400, 'invalid_checkpoint')


def checkpoint(service, data, secret, write=False, sleep=False):
    service.require_server(secret)
    with service.lock:
        route = service.route
        if not route or route['generation'] != data.get('generation'):
            raise AdmissionError(409, 'generation_mismatch')
        if route['lease_until'] <= service.clock():
            raise AdmissionError(409, 'lease_expired')
        if data.get('world') != route['world']:
            raise AdmissionError(409, 'world_mismatch')
        block = route['world']['block_id']
        row = service.db.execute('SELECT revision,world,payload,digest FROM checkpoints WHERE block=?', (block,)).fetchone()
        revision = row[0] if row else 0
        if row:
            if row[1] != canonical(route['world']):
                raise AdmissionError(409, 'checkpoint_world_mismatch')
            if hashlib.sha256(row[2].encode()).hexdigest() != row[3]:
                raise AdmissionError(500, 'checkpoint_corrupt')
        if not write:
            players = json.loads(row[2]) if row else {}
            validate_players(players)
            return {'schema': 1, 'revision': revision, 'players': players}
        if sleep:
            if not service.config.get('scheduler'):
                raise AdmissionError(409, 'sleep_not_enabled')
            active = service.db.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1', (route['generation'],)).fetchone()[0]
            tickets = service.db.execute('SELECT COUNT(*) FROM tickets WHERE generation=? AND consumed=0 AND expires>?', (route['generation'], service.clock())).fetchone()[0]
            if active or tickets:
                raise AdmissionError(409, 'sleep_blocked')
        players = data.get('players')
        validate_players(players)
        expected = data.get('revision')
        if type(expected) is not int or expected < 0:
            raise AdmissionError(400, 'invalid_checkpoint_revision')
        payload = canonical(players)
        digest = hashlib.sha256(payload.encode()).hexdigest()
        # Lost success response: replay only exactly the preceding committed write.
        if not sleep and row and expected == revision - 1 and digest == row[3]:
            return {'revision': revision, 'saved': True}
        if expected != revision:
            raise AdmissionError(409, 'checkpoint_revision_conflict')
        service.db.execute('BEGIN IMMEDIATE')
        try:
            service.db.execute('INSERT OR REPLACE INTO checkpoints VALUES(?,?,?,?,?,?)',
                (block, revision + 1, canonical(route['world']), payload, digest, service.clock()))
            if sleep:
                route.update(ready=False, lease_until=0, sleeping=True, sleep_revision=revision + 1)
                service.route = route # Final checkpoint and retirement are ONE transaction.
            service.db.execute('COMMIT')
        except Exception:
            service.db.execute('ROLLBACK')
            raise
        return {'revision': revision + 1, 'saved': True, 'sleeping': sleep}
