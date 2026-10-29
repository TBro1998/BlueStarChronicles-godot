"""Versioned, checksummed per-block OSM products. No network fallback."""
import hashlib
from contextlib import closing
import json
import sqlite3
from pathlib import Path
from .grid import COLUMNS, ROWS
from .osm import RESOURCE_MODEL
from .store import canonical


COUNT_MODELS = (RESOURCE_MODEL, 'steel-v2-building-count-provisional')


class LocalOSM:
    def __init__(self, directory):
        self.directory = Path(directory)

    def path_for(self, block):
        return self.directory / 'grid-v1' / str(block.column) / f'{block.row}.json'

    def load(self, block):
        path = self.path_for(block)
        atlas = self.directory / 'blocks.sqlite3'
        if atlas.is_file():
            # Read-only mode: a typo or interrupted build must never create an empty DB.
            try:
                with closing(sqlite3.connect(atlas.resolve().as_uri() + '?mode=ro', uri=True)) as db:
                    entry = db.execute("SELECT value FROM metadata WHERE key='atlas'").fetchone()
                    meta = json.loads(entry[0]) if entry else {}
                    if (meta.get('schema_version') != 1 or meta.get('complete') is not True or
                        meta.get('grid') != 'grid-v1' or meta.get('columns') != COLUMNS or meta.get('rows') != ROWS):
                        raise ValueError('Incomplete or invalid global OSM atlas')
                    row = db.execute('SELECT revision,payload FROM blocks WHERE column=? AND row=?',
                                     (block.column, block.row)).fetchone()
                if row is None:
                    # Only a completed global atlas can certify a cell as empty.
                    extractor = meta['source'].get('extractor')
                    model = (RESOURCE_MODEL if extractor in ('osm-blocks-v5-way-count', 'osm-blocks-v6-way-count', 'osm-blocks-v7-building-ruins',
                                                             'osm-blocks-v8-building-footprints', 'osm-blocks-v9-paved-roads') else
                             'steel-v2-building-count-provisional' if extractor in (
                                 'osm-blocks-v3-building-count', 'osm-blocks-v4-recursive-count') else
                             'steel-v1-provisional')
                    counted = model in COUNT_MODELS
                    return {'features': [], 'sources': [meta['source']], 'has_water_features': False,
                            'resources': {'model': model, 'unit': 'game_unit',
                                          ('building_count' if counted else 'building_area_m2'): 0, 'road_length_m': 0.0,
                                          'weighted_road_length_m': 0.0, 'industrial_area_m2': 0.0,
                                          'steel_total': 0.0}}
                envelope = {'revision': row[0], 'data': json.loads(row[1])}
            except (sqlite3.DatabaseError, KeyError, TypeError, json.JSONDecodeError) as error:
                raise ValueError('Invalid global OSM atlas') from error
        else:
            if not path.is_file():
                raise ValueError(f'缺少离线 OSM 区块文件：{path}；请先运行 tools/extract_osm_blocks.py')
            envelope = json.loads(path.read_text(encoding='utf-8'))
        try:
            data = envelope['data']
            if hashlib.sha256(canonical(data)).hexdigest() != envelope['revision']:
                raise ValueError('Offline OSM checksum mismatch')
            if data['schema_version'] != 1 or data['block_id'] != block.id or data['bbox'] != block.bbox:
                raise ValueError('Offline OSM block/schema mismatch')
            vectors = data['osm']
            if not isinstance(vectors['features'], list) or not isinstance(vectors['has_water_features'], bool):
                raise ValueError('Invalid offline OSM features')
            resources = vectors['resources']
            model = resources.get('model')
            if model not in (*COUNT_MODELS, 'steel-v1-provisional'):
                raise ValueError('Unsupported offline OSM resource model')
            building_key = 'building_count' if model in COUNT_MODELS else 'building_area_m2'
            if model in COUNT_MODELS and type(resources.get(building_key)) is not int:
                raise ValueError('Invalid offline OSM building count')
            for key in (building_key, 'road_length_m', 'weighted_road_length_m', 'industrial_area_m2', 'steel_total'):
                value = resources[key]
                if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value < float('inf'):
                    raise ValueError('Invalid offline OSM statistics')
            return vectors
        except (KeyError, TypeError, json.JSONDecodeError) as error:
            raise ValueError(f'Invalid offline OSM file: {path}') from error


def write_block(directory, block, vectors, source):
    data = {'schema_version': 1, 'block_id': block.id, 'bbox': block.bbox,
            'source': source, 'osm': vectors}
    raw = canonical({'revision': hashlib.sha256(canonical(data)).hexdigest(), 'data': data})
    path = LocalOSM(directory).path_for(block)
    path.parent.mkdir(parents=True, exist_ok=True)
    # Complete files are published atomically; a crash never leaves a partial JSON.
    temporary = path.with_suffix('.json.tmp')
    temporary.write_bytes(raw)
    temporary.replace(path)
    return path
