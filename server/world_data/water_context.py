"""Opt-in, budgeted water-only neighboring inputs pinned to the original OSM time."""
from .grid import Block
from .network import QueryTooLarge
from .osm import normalize
from .rasters import TERRAIN_VERSION, terrain


def snapshot_time(base):
    sources = base['snapshot']['osm']['sources']
    import re
    if not sources:
        raise ValueError('Base snapshot has no pinned OSM timestamp')
    date = re.search(r'\[date:"([^"\n]+)"\]', sources[0].get('query', ''))
    timestamp = date.group(1) if date else sources[0].get('timestamp')
    if not isinstance(timestamp, str):
        raise ValueError('Base snapshot has no pinned OSM timestamp')
    # Historical responses report the server's current database time in metadata;
    # the date directive, not that response timestamp, determines their contents.
    if not re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ', timestamp):
        raise ValueError('Invalid pinned OSM time')
    return timestamp


def water_query(bounds, timestamp):
    bbox = ','.join(f'{value:.8f}' for value in bounds)
    return (f'[out:json][timeout:60][maxsize:67108864][date:"{timestamp}"];'
            f'nwr({bbox})->.local;('
            'nw.local["waterway"];nw.local["natural"~"^(water|wetland|coastline)$"];'
            'relation.local["type"="multipolygon"]["natural"~"^(water|wetland)$"];'
            'relation.local["type"="multipolygon"]["waterway"];);out meta geom;')


def acquire_context(store, overpass, base, block, user_agent, terrain_loader=terrain):
    target = Block.at(base['snapshot']['bbox'][0], base['snapshot']['bbox'][1])
    if max(abs(block.column-target.column), abs(block.row-target.row)) != 1:
        raise ValueError('Water context must be an immediate neighbor')
    block.validate_coverage()
    old = store.get_water_context(base['revision'], block.id)
    if old:
        return old
    timestamp = snapshot_time(base)
    key = f'water-context/{base["revision"]}/{block.id}'
    stage = store.staged(key)
    if not stage:
        west, south, east, north = block.bbox
        stage = {'version': 1, 'timestamp': timestamp,
                 'pending': [[south,west,north,east,0]], 'responses': []}
    if stage.get('version') != 1 or stage.get('timestamp') != timestamp:
        raise ValueError('Water context staging revision conflict')
    if 'terrain' not in stage or stage.get('terrain_sampling_version') != TERRAIN_VERSION:
        stage['terrain'] = terrain_loader(block, user_agent)
        stage['terrain_sampling_version'] = TERRAIN_VERSION
        store.stage(key, stage)
    while stage['pending']:
        south, west, north, east, depth = stage['pending'][0]
        try:
            response = overpass.query(water_query((south,west,north,east), timestamp))
        except QueryTooLarge:
            if depth >= 2 or len(stage['pending'])+len(stage['responses'])+3 > 16:
                raise ValueError('Water context subdivision budget exhausted')
            x, y = (west+east)/2, (south+north)/2
            stage['pending'][:1] = [[south,west,y,x,depth+1], [south,x,y,east,depth+1],
                                   [y,west,north,x,depth+1], [y,x,north,east,depth+1]]
            store.stage(key, stage)
            continue
        stage['responses'].append(response)
        stage['pending'].pop(0)
        store.stage(key, stage)
    vectors = normalize(block, stage['responses'])
    # Not a playable world snapshot: no landcover, resources or admission state.
    snapshot = {'schema_version': 1, 'kind': 'water_context', 'block_id': block.id,
                'base_revision': base['revision'], 'bbox': block.bbox,
                'osm_timestamp': timestamp, 'terrain': stage['terrain'], 'osm': vectors}
    return store.commit_water_context(base['revision'], snapshot)
