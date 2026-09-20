"""Disk-backed building relation membership and representative-node positions."""
import json
import sqlite3


class BuildingIndex:
    def __init__(self, path):
        self.db = sqlite3.connect(path)
        self.db.executescript('''
            PRAGMA cache_size=-8192;
            CREATE TABLE relations(id INTEGER PRIMARY KEY, tags TEXT);
            CREATE TABLE members(relation INTEGER, way INTEGER, is_outer INTEGER,
                                 PRIMARY KEY(relation,way));
            CREATE INDEX member_way ON members(way);
            CREATE TABLE anchors(way INTEGER PRIMARY KEY, lon REAL, lat REAL);
        ''')

    def close(self):
        self.db.close()

    def add(self, relation):
        members = list(relation.members)
        if not members or any(m.type != 'w' or m.role not in ('', 'outer', 'inner') for m in members):
            raise ValueError(f'Unsupported building members: relation/{relation.id}')
        if not any(m.role in ('', 'outer') for m in members):
            raise ValueError(f'Building relation/{relation.id} has no outer member')
        self.db.execute('INSERT INTO relations VALUES (?,?)', (relation.id, json.dumps(dict(relation.tags))))
        self.db.executemany('INSERT OR REPLACE INTO members VALUES (?,?,?)',
                            ((relation.id, m.ref, int(m.role != 'inner')) for m in members))

    def includes(self, way_id):
        return self.db.execute('SELECT 1 FROM members WHERE way=? LIMIT 1', (way_id,)).fetchone() is not None

    def locate(self, way):
        if not way.nodes:
            raise ValueError(f'Building member way/{way.id} has no nodes')
        lon, lat = min((n.lon, n.lat) for n in way.nodes)
        self.db.execute('INSERT OR REPLACE INTO anchors VALUES (?,?,?)', (way.id, lon, lat))

    def point(self, ident):
        point = self.db.execute('''SELECT a.lon,a.lat FROM members m JOIN anchors a ON a.way=m.way
            WHERE m.relation=? AND m.is_outer=1 ORDER BY a.lon,a.lat LIMIT 1''', (ident,)).fetchone()
        if point is None:
            raise ValueError(f'Building relation/{ident} has no available outer nodes')
        return list(point)

    def elements(self):
        missing = self.db.execute('''SELECT m.relation,m.way FROM members m
            LEFT JOIN anchors a ON m.way=a.way WHERE a.way IS NULL LIMIT 1''').fetchone()
        if missing:
            raise ValueError(f'Incomplete building relation/{missing[0]}: missing way/{missing[1]}')
        for ident, tags in self.db.execute('SELECT id,tags FROM relations ORDER BY id'):
            point = self.point(ident)
            yield {'type': 'relation', 'id': ident, 'tags': json.loads(tags), 'members': [],
                   '_building_point': list(point)}
