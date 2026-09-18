"""Disk-backed global grid-v1 OSM build. Empty cells are represented by a sealed atlas."""
import hashlib
import json
import math
import sqlite3
from pathlib import Path
from shapely.geometry import box
from server.world_data.grid import Block
from server.world_data.osm import normalize
from server.world_data.store import canonical


def intersecting_blocks(geometry):
    """Conservative bbox candidates followed by exact intersection, including grid edges."""
    west, south, east, north = geometry.bounds
    x0 = max(0, math.floor((west + 180) * 20) - 1)
    x1 = min(7199, math.floor((east + 180) * 20))
    y0 = max(0, math.floor((south + 90) * 20) - 1)
    y1 = min(3599, math.floor((north + 90) * 20))
    for column in range(x0, x1 + 1):
        for row in range(y0, y1 + 1):
            block = Block(column, row)
            if geometry.intersects(box(*block.bbox)):
                yield block


class GlobalBuild:
    def __init__(self, path):
        self.db = sqlite3.connect(path)
        self.db.executescript('''
            PRAGMA journal_mode=DELETE;
            PRAGMA cache_size=-32768;
            PRAGMA temp_store=FILE;
            CREATE TABLE elements (kind TEXT, id INTEGER, payload BLOB, PRIMARY KEY(kind,id));
            CREATE TABLE cells (column INTEGER, row INTEGER, kind TEXT, id INTEGER,
                                PRIMARY KEY(column,row,kind,id)) WITHOUT ROWID;
            CREATE TABLE relations (id INTEGER PRIMARY KEY, assembled INTEGER DEFAULT 0);
            CREATE TABLE building_members (id INTEGER PRIMARY KEY);
        ''')
        self.count = 0

    def keep(self, element, geometry):
        self.db.execute('INSERT OR REPLACE INTO elements VALUES (?,?,?)',
                        (element['type'], element['id'], canonical(element)))
        self.db.executemany('INSERT OR IGNORE INTO cells VALUES (?,?,?,?)',
                            ((block.column, block.row, element['type'], element['id'])
                             for block in intersecting_blocks(geometry)))
        self.count += 1
        if self.count % 10000 == 0:
            self.db.commit()
            print(f'OSM features staged: {self.count:,}', flush=True)

    def relation(self, ident, members):
        self.db.execute('INSERT OR IGNORE INTO relations(id) VALUES (?)', (ident,))
        self.db.executemany('INSERT OR IGNORE INTO building_members VALUES (?)', ((ref,) for ref in members))

    def assembled(self, ident):
        self.db.execute('INSERT INTO relations VALUES (?,1) ON CONFLICT(id) DO UPDATE SET assembled=1', (ident,))

    def publish(self, directory, source):
        self.db.commit()
        missing = self.db.execute('SELECT count(*) FROM relations WHERE assembled=0').fetchone()[0]
        if missing:
            raise ValueError(f'{missing} multipolygons could not be assembled; atlas not published')
        directory = Path(directory)
        directory.mkdir(parents=True, exist_ok=True)
        target = directory / 'blocks.sqlite3'
        # An interrupted build never replaces the previous complete atlas.
        import tempfile
        import os
        fd, name = tempfile.mkstemp(prefix='blocks-', suffix='.building', dir=directory)
        os.close(fd)
        building = Path(name)
        result = sqlite3.connect(building)
        count = 0
        try:
            result.executescript('''
                PRAGMA cache_size=-32768;
                CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT);
                CREATE TABLE blocks(column INTEGER,row INTEGER,revision TEXT,payload BLOB,
                                    PRIMARY KEY(column,row)) WITHOUT ROWID;
            ''')
            for column, row in self.db.execute('SELECT DISTINCT column,row FROM cells ORDER BY column,row'):
                block = Block(column, row)
                rows = self.db.execute('''SELECT e.payload FROM cells c JOIN elements e
                    ON e.kind=c.kind AND e.id=c.id
                    WHERE c.column=? AND c.row=? ORDER BY e.kind,e.id''', (column, row))
                selected = []
                for (raw,) in rows:
                    element = json.loads(raw)
                    if (element['type'] == 'way' and 'building' in element['tags'] and
                        self.db.execute('SELECT 1 FROM building_members WHERE id=?', (element['id'],)).fetchone()):
                        continue
                    selected.append(element)
                vectors = normalize(block, [({'elements': selected}, source)])
                vectors['features'] = [f for f in vectors['features'] if 'waterway' in f['properties'] or
                                       f['properties'].get('natural') in ('water', 'coastline', 'wetland')]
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
                    'columns': 7200, 'rows': 3600, 'populated_blocks': count, 'source': source}
            result.execute('INSERT INTO metadata VALUES (?,?)', ('atlas', canonical(meta).decode('utf-8')))
            result.commit()
        finally:
            result.close()
        building.replace(target)
        print(f'Published {target}: {count:,} populated blocks, 25,920,000 grid cells covered.', flush=True)

    def close(self):
        self.db.close()
