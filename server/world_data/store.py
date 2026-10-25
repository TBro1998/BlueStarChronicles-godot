"""SQLite ownership, immutable inputs, mutable resource balance, request budgets."""
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import sqlite3
import time


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False,
                      allow_nan=False).encode('utf-8')


class Store:
    def __init__(self, path):
        self.path = str(path)
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        with self.connect() as db:
            db.executescript('''
                CREATE TABLE IF NOT EXISTS snapshots (
                    block TEXT PRIMARY KEY, revision TEXT NOT NULL, payload BLOB NOT NULL,
                    steel_remaining REAL NOT NULL CHECK(steel_remaining >= 0));
                CREATE TABLE IF NOT EXISTS usage (
                    day TEXT PRIMARY KEY, requests INTEGER NOT NULL, bytes INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS control (key TEXT PRIMARY KEY, value REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS staging (block TEXT PRIMARY KEY, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS game_water_anchors (
                    key TEXT PRIMARY KEY, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS water_contexts (
                    base_revision TEXT NOT NULL, block TEXT NOT NULL, revision TEXT NOT NULL,
                    payload BLOB NOT NULL, PRIMARY KEY(base_revision,block));
                CREATE TABLE IF NOT EXISTS water_profiles (
                    id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS water_solutions (
                    revision TEXT PRIMARY KEY, base_revision TEXT NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS surroundings (
                    block TEXT NOT NULL, version TEXT NOT NULL, revision TEXT NOT NULL,
                    payload BLOB NOT NULL, PRIMARY KEY(block,version));
            ''')

    @contextmanager
    def connect(self):
        db = sqlite3.connect(self.path, timeout=30)
        try:
            with db:
                yield db
        finally:
            db.close()

    def get(self, block_id):
        with self.connect() as db:
            row = db.execute('SELECT revision,payload,steel_remaining FROM snapshots WHERE block=?',
                             (block_id,)).fetchone()
        if row is None:
            return None
        revision, payload, remaining = row
        if hashlib.sha256(payload).hexdigest() != revision:
            raise ValueError('Snapshot hash mismatch; upstream refresh forbidden')
        return {'revision': revision, 'snapshot': json.loads(payload), 'steel_remaining': remaining}

    def commit(self, snapshot):
        payload = canonical(snapshot)
        revision = hashlib.sha256(payload).hexdigest()
        with self.connect() as db:
            db.execute('INSERT OR IGNORE INTO snapshots VALUES (?,?,?,?)',
                       (snapshot['block_id'], revision, payload, snapshot['resources']['steel_total']))
            db.execute('DELETE FROM staging WHERE block=?', (snapshot['block_id'],))
        return self.get(snapshot['block_id'])

    def game_water_anchors(self):
        with self.connect() as db:
            return {key:json.loads(payload) for key,payload in db.execute('SELECT key,payload FROM game_water_anchors')}

    def commit_static_water(self, solution, anchors):
        payload = canonical(solution)
        revision = hashlib.sha256(payload).hexdigest()
        with self.connect() as db:
            db.execute('BEGIN IMMEDIATE')
            if not db.execute('SELECT 1 FROM snapshots WHERE revision=? AND block=?',
                              (solution['base_revision'],solution['block_id'])).fetchone():
                raise ValueError('Unknown static water base revision')
            if solution['ready']:
                for key,value in sorted(anchors.items()):
                    raw = canonical(value)
                    row = db.execute('SELECT payload FROM game_water_anchors WHERE key=?',(key,)).fetchone()
                    if row and row[0] != raw:
                        raise ValueError('Static water anchor conflict; migration required')
                    db.execute('INSERT OR IGNORE INTO game_water_anchors VALUES (?,?)',(key,raw))
            db.execute('INSERT OR IGNORE INTO water_solutions VALUES (?,?,?)',
                       (revision,solution['base_revision'],payload))
        return {'revision':revision,'solution':json.loads(payload)}

    def get_water_context(self, base_revision, block_id):
        with self.connect() as db:
            row = db.execute('SELECT revision,payload FROM water_contexts WHERE base_revision=? AND block=?',
                             (base_revision, block_id)).fetchone()
        if row is None:
            return None
        revision, payload = row
        if not isinstance(payload, bytes) or hashlib.sha256(payload).hexdigest() != revision:
            raise ValueError('Water context hash mismatch')
        return {'revision': revision, 'snapshot': json.loads(payload)}

    def commit_water_context(self, base_revision, snapshot):
        payload = canonical(snapshot)
        revision = hashlib.sha256(payload).hexdigest()
        with self.connect() as db:
            if not db.execute('SELECT 1 FROM snapshots WHERE revision=?', (base_revision,)).fetchone():
                raise ValueError('Unknown water context base revision')
            db.execute('INSERT OR IGNORE INTO water_contexts VALUES (?,?,?,?)',
                       (base_revision, snapshot['block_id'], revision, payload))
            db.execute('DELETE FROM staging WHERE block=?',
                       (f'water-context/{base_revision}/{snapshot["block_id"]}',))
        return self.get_water_context(base_revision, snapshot['block_id'])

    def water_profiles(self):
        with self.connect() as db:
            rows = db.execute('SELECT id,revision,payload FROM water_profiles').fetchall()
        result = {}
        for body_id, revision, payload in rows:
            if not isinstance(payload, bytes) or hashlib.sha256(payload).hexdigest() != revision:
                raise ValueError('Water profile hash mismatch')
            result[body_id] = json.loads(payload)
        return result

    def commit_water(self, solution, profiles):
        # Atomic shared parameters + immutable derived result. Base inputs and balance never change.
        payload = canonical(solution)
        revision = hashlib.sha256(payload).hexdigest()
        with self.connect() as db:
            db.execute('BEGIN IMMEDIATE')
            if not db.execute('SELECT 1 FROM snapshots WHERE revision=? AND block=?',
                              (solution['base_revision'], solution['block_id'])).fetchone():
                raise ValueError('Unknown water base revision')
            for profile in profiles:
                raw = canonical(profile)
                expected = hashlib.sha256(raw).hexdigest()
                row = db.execute('SELECT revision FROM water_profiles WHERE id=?', (profile['id'],)).fetchone()
                if row and row[0] != expected:
                    raise ValueError('Shared water profile conflict; explicit migration required')
                db.execute('INSERT OR IGNORE INTO water_profiles VALUES (?,?,?)',
                           (profile['id'], expected, raw))
            db.execute('INSERT OR IGNORE INTO water_solutions VALUES (?,?,?)',
                       (revision, solution['base_revision'], payload))
        return {'revision': revision, 'solution': json.loads(payload)}

    def water_solution_for(self, block_id, base_revision):
        with self.connect() as db:
            row = db.execute('SELECT revision,payload FROM water_solutions '
                             'WHERE base_revision=? AND json_extract(payload,\'$.block_id\')=? '
                             'ORDER BY rowid DESC LIMIT 1', (base_revision, block_id)).fetchone()
        if row is None:
            return None
        revision, payload = row
        if not isinstance(payload, bytes) or hashlib.sha256(payload).hexdigest() != revision:
            raise ValueError('Water solution hash mismatch')
        solution = json.loads(payload)
        if not solution.get('ready') or solution.get('issues'):
            return None
        return {'revision': revision, 'solution': solution}

    def get_water(self, revision):
        with self.connect() as db:
            row = db.execute('SELECT payload FROM water_solutions WHERE revision=?', (revision,)).fetchone()
        if row is None:
            return None
        if not isinstance(row[0], bytes) or hashlib.sha256(row[0]).hexdigest() != revision:
            raise ValueError('Water solution hash mismatch')
        return {'revision': revision, 'solution': json.loads(row[0])}

    # Preview-only terrain ring. A cache, not an input: losing a row only costs a rebuild, so a
    # corrupt row is dropped and rebuilt instead of stopping the world it decorates.
    def get_surroundings(self, block_id, version):
        with self.connect() as db:
            row = db.execute('SELECT revision,payload FROM surroundings WHERE block=? AND version=?',
                             (block_id, version)).fetchone()
            if row is None:
                return None
            revision, payload = row
            if not isinstance(payload, bytes) or hashlib.sha256(payload).hexdigest() != revision:
                db.execute('DELETE FROM surroundings WHERE block=? AND version=?', (block_id, version))
                return None
        return json.loads(payload)

    def put_surroundings(self, block_id, version, value):
        payload = canonical(value)
        with self.connect() as db:
            db.execute('INSERT OR REPLACE INTO surroundings VALUES (?,?,?,?)',
                       (block_id, version, hashlib.sha256(payload).hexdigest(), payload))

    def stage(self, block_id, value):
        with self.connect() as db:
            db.execute('INSERT INTO staging VALUES (?,?) ON CONFLICT(block) DO UPDATE SET payload=excluded.payload',
                       (block_id, canonical(value)))

    def staged(self, block_id):
        with self.connect() as db:
            row = db.execute('SELECT payload FROM staging WHERE block=?', (block_id,)).fetchone()
        return json.loads(row[0]) if row else {}

    def consume(self, block_id, amount):
        if not isinstance(amount, (int, float)) or not 0 < amount < float('inf'):
            raise ValueError('Invalid resource amount')
        with self.connect() as db:
            result = db.execute('UPDATE snapshots SET steel_remaining=steel_remaining-? '
                                'WHERE block=? AND steel_remaining>=?', (amount, block_id, amount))
            if result.rowcount != 1:
                raise ValueError('Unknown block or insufficient steel')
        return self.get(block_id)['steel_remaining']

    def reserve_request(self, max_requests, max_bytes, reserve_bytes):
        # Reserve before network access; failed responses count too. UTC budgets survive restart.
        day = time.strftime('%Y-%m-%d', time.gmtime())
        with self.connect() as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('INSERT OR IGNORE INTO usage VALUES (?,0,0)', (day,))
            requests, used = db.execute('SELECT requests,bytes FROM usage WHERE day=?', (day,)).fetchone()
            if requests >= max_requests or used + reserve_bytes > max_bytes:
                raise RuntimeError('Overpass daily budget exhausted')
            db.execute('UPDATE usage SET requests=requests+1, bytes=bytes+? WHERE day=?',
                       (reserve_bytes, day))
        return day

    def settle_bytes(self, day, reserved, received):
        with self.connect() as db:
            db.execute('UPDATE usage SET bytes=bytes+? WHERE day=?', (received-reserved, day))

    def defer_until(self, timestamp):
        with self.connect() as db:
            db.execute("INSERT INTO control VALUES ('overpass_not_before',?) ON CONFLICT(key) "
                       'DO UPDATE SET value=MAX(value,excluded.value)', (timestamp,))

    def not_before(self):
        with self.connect() as db:
            row = db.execute("SELECT value FROM control WHERE key='overpass_not_before'").fetchone()
        return row[0] if row else 0
