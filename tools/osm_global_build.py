"""Disk-backed global grid-v1 OSM build. Empty cells are represented by a sealed atlas."""
from contextlib import contextmanager
import hashlib
import json
import math
import sqlite3
import sys
from pathlib import Path
from shapely.geometry import box
from server.world_data.grid import Block, COLUMNS, ROWS, STEP
from server.world_data.osm import normalize, retain_playable_features
from server.world_data.store import canonical

STEP_DEGREES = float(STEP)


def intersecting_blocks(geometry):
    """Conservative bbox candidates followed by exact intersection, including grid edges."""
    west, south, east, north = geometry.bounds
    x0 = max(0, math.floor((west + 180) / STEP_DEGREES) - 1)
    x1 = min(COLUMNS - 1, math.floor((east + 180) / STEP_DEGREES))
    y0 = max(0, math.floor((south + 90) / STEP_DEGREES) - 1)
    y1 = min(ROWS - 1, math.floor((north + 90) / STEP_DEGREES))
    for column in range(x0, x1 + 1):
        for row in range(y0, y1 + 1):
            block = Block(column, row)
            if geometry.intersects(box(*block.bbox)):
                yield block


@contextmanager
def build_lock(directory):
    """OS-managed lock: automatically released even if the process is killed."""
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / 'build.lock').open('a+b') as handle:
        handle.seek(0, 2)
        if handle.tell() == 0:
            handle.write(b'\0')
            handle.flush()
        handle.seek(0)
        import os
        try:
            if os.name == 'nt':
                import msvcrt
                msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            raise RuntimeError(f'Another OSM build is using {directory}') from error
        try:
            yield
        finally:
            handle.seek(0)
            if os.name == 'nt':
                msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


class GlobalBuild:
    def __init__(self, path, identity):
        self.db = sqlite3.connect(path)
        try:
            self.db.executescript('''
                PRAGMA journal_mode=DELETE;
                PRAGMA cache_size=-32768;
                PRAGMA temp_store=FILE;
                CREATE TABLE IF NOT EXISTS progress(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE IF NOT EXISTS elements (kind TEXT, id INTEGER, payload BLOB, PRIMARY KEY(kind,id));
                CREATE TABLE IF NOT EXISTS cells (column INTEGER, row INTEGER, kind TEXT, id INTEGER,
                                    PRIMARY KEY(column,row,kind,id)) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS relations (id INTEGER PRIMARY KEY, assembled INTEGER DEFAULT 0);
            ''')
            expected = canonical(identity).decode('utf-8')
            previous = self.db.execute("SELECT value FROM progress WHERE key='identity'").fetchone()
            if previous and previous[0] != expected:
                raise ValueError(f'OSM resume input/version mismatch. Remove {Path(path).parent} '
                                 'to start a new build, or use a different --index-dir.')
            self.db.execute("INSERT OR IGNORE INTO progress VALUES ('identity', ?)", (expected,))
            self.db.commit()
            saved = self.db.execute("SELECT value FROM progress WHERE key='feature_count'").fetchone()
            self.count = int(saved[0]) if saved else 0
            self.resuming = self.count > 0
        except BaseException:
            self.db.close()
            raise

    @property
    def scan_complete(self):
        return self.db.execute("SELECT 1 FROM progress WHERE key='scan_complete'").fetchone() is not None

    def contains(self, kind, ident):
        return self.resuming and self.db.execute(
            'SELECT 1 FROM elements WHERE kind=? AND id=?', (kind, ident)).fetchone() is not None

    def checkpoint(self):
        self.db.execute("INSERT OR REPLACE INTO progress VALUES ('feature_count', ?)", (str(self.count),))
        self.db.commit()

    def finish_scan(self):
        self.db.execute("INSERT OR REPLACE INTO progress VALUES ('scan_complete', '1')")
        self.checkpoint()

    def keep(self, element, geometry):
        self.db.execute('INSERT OR REPLACE INTO elements VALUES (?,?,?)',
                        (element['type'], element['id'], canonical(element)))
        self.db.executemany('INSERT OR IGNORE INTO cells VALUES (?,?,?,?)',
                            ((block.column, block.row, element['type'], element['id'])
                             for block in intersecting_blocks(geometry)))
        self.count += 1
        if self.count % 10000 == 0:
            self.checkpoint()
            print(f'OSM features staged: {self.count:,}', flush=True)

    def relation(self, ident):
        self.db.execute('INSERT OR IGNORE INTO relations(id) VALUES (?)', (ident,))

    def assembled(self, ident):
        self.db.execute('INSERT INTO relations VALUES (?,1) ON CONFLICT(id) DO UPDATE SET assembled=1', (ident,))

    def publish(self, directory, source):
        if not self.scan_complete:
            raise ValueError('OSM scan is not complete; cannot publish atlas')
        missing = self.db.execute('SELECT count(*) FROM relations WHERE assembled=0').fetchone()[0]
        allow_missing = source.get('relation_policy') == 'skip-unassembled-v1'
        if missing and not allow_missing:
            raise ValueError(f'{missing} multipolygons could not be assembled; atlas not published')
        if allow_missing:
            source = dict(source, skipped_relation_count=missing)
            for (ident,) in self.db.execute('SELECT id FROM relations WHERE assembled=0 ORDER BY id'):
                print(f'WARNING: Skipped unassembled OSM relation/{ident}; '
                      'water or industrial geometry may be missing.', file=sys.stderr, flush=True)
            print(f'Unassembled OSM relations omitted: {missing:,}', flush=True)
        directory = Path(directory)
        directory.mkdir(parents=True, exist_ok=True)
        target = directory / 'blocks.sqlite3'
        # Both the build identity and each committed prefix survive interruption.
        expected = canonical(source).decode('utf-8')
        if target.exists():
            with sqlite3.connect(target) as existing:
                row = existing.execute("SELECT value FROM metadata WHERE key='atlas'").fetchone()
            existing.close()
            meta = json.loads(row[0]) if row else {}
            if meta.get('complete') is True and meta.get('source') == source:
                print(f'Already published {target}; no work needed.', flush=True)
                return
        building = directory / 'blocks.sqlite3.building'
        result = sqlite3.connect(building)
        count = 0
        try:
            result.executescript('''
                PRAGMA cache_size=-32768;
                CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE IF NOT EXISTS blocks(column INTEGER,row INTEGER,revision TEXT,payload BLOB,
                                    PRIMARY KEY(column,row)) WITHOUT ROWID;
            ''')
            previous = result.execute("SELECT value FROM metadata WHERE key='build_source'").fetchone()
            if previous and previous[0] != expected:
                raise ValueError(f'OSM output resume input/version mismatch. Remove {building} to rebuild.')
            result.execute("INSERT OR IGNORE INTO metadata VALUES ('build_source', ?)", (expected,))
            result.commit()
            count = result.execute('SELECT count(*) FROM blocks').fetchone()[0]
            last = result.execute('SELECT column,row FROM blocks ORDER BY column DESC,row DESC LIMIT 1').fetchone()
            last = last or (-1, -1)
            print(f'Resuming block generation: {count:,} blocks committed.', flush=True)
            for column, row in self.db.execute(
                    'SELECT DISTINCT column,row FROM cells WHERE (column,row) > (?,?) ORDER BY column,row', last):
                block = Block(column, row)
                rows = self.db.execute('''SELECT e.payload FROM cells c JOIN elements e
                    ON e.kind=c.kind AND e.id=c.id
                    WHERE c.column=? AND c.row=? ORDER BY e.kind,e.id''', (column, row))
                selected = []
                for (raw,) in rows:
                    element = json.loads(raw)
                    selected.append(element)
                vectors = normalize(block, [({'elements': selected}, source)])
                # Keep water geometry for solvers and building points for ruin presentation.
                vectors['features'] = retain_playable_features(vectors['features'])
                payload = canonical({'schema_version': 1, 'block_id': block.id,
                                     'bbox': block.bbox, 'source': source, 'osm': vectors})
                result.execute('INSERT INTO blocks VALUES (?,?,?,?)',
                               (column, row, hashlib.sha256(payload).hexdigest(), payload))
                count += 1
                if count % 1000 == 0:
                    result.commit()
                    print(f'OSM blocks generated: {count:,}', flush=True)
            # Completion is written last. Absent rows are empty only in this sealed format.
            meta = {'schema_version': 1, 'complete': True, 'grid': 'grid-v1',
                    'columns': COLUMNS, 'rows': ROWS, 'populated_blocks': count, 'source': source}
            result.execute('INSERT OR REPLACE INTO metadata VALUES (?,?)', ('atlas', canonical(meta).decode('utf-8')))
            result.commit()
        finally:
            result.close()
        building.replace(target)
        print(f'Published {target}: {count:,} populated blocks, {COLUMNS * ROWS:,} grid cells covered.', flush=True)

    def close(self):
        self.db.close()
