"""Build all global grid-v1 blocks from OSM PBF (default); optional selected-block compatibility.

python tools/extract_osm_blocks.py --input D:/maps/planet.osm.pbf
Requires: pip install -r tools/requirements-osm.txt
"""
import argparse
import json
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from shapely.geometry import box, shape
from shapely.strtree import STRtree
from server.world_data.grid import Block
from server.world_data.osm import TAGS, normalize
from server.world_data.local_osm import write_block


def parse_block(value):
    parts = value.split('/')
    if len(parts) != 3 or parts[0] != 'grid-v1':
        raise ValueError('Expected grid-v1/column/row')
    block = Block(int(parts[1]), int(parts[2]))
    block.validate_coverage()
    return block


def extract(input_path, blocks, output, index_dir=None):
    import osmium
    from tools.osm_global_build import GlobalBuild
    blocks = sorted(set(blocks or []), key=lambda block: (block.column, block.row))
    global_mode = not blocks
    staging = None
    if global_mode:
        Path(index_dir or '.cache/osm-index').mkdir(parents=True, exist_ok=True)
        work_dir = Path(tempfile.mkdtemp(prefix='osm-global-', dir=index_dir or '.cache/osm-index'))
        staging = GlobalBuild(work_dir / 'features.sqlite3')
        print(f'Global grid-v1 build; staging directory: {work_dir}', flush=True)
    tree = STRtree([box(*block.bbox) for block in blocks])
    elements = [{} for _ in blocks]
    factory = osmium.geom.GeoJSONFactory()
    # Relations are assembled by libosmium before clipping; never truncate ways at bbox.
    building_members = set()
    wanted_relations = set()
    assembled_relations = set()

    class Handler(osmium.SimpleHandler):
        def keep(self, element, geometry):
            geometry = json.loads(geometry)
            geom = shape(geometry)
            indices = tree.query(geom, predicate='intersects') if not global_mode else []
            if not global_mode and len(indices) == 0:
                return
            if not geom.is_valid:
                raise ValueError(f'Invalid OSM geometry: {element["type"]}/{element["id"]}')
            element['_geometry'] = geometry
            if global_mode:
                staging.keep(element, geom)
                return
            for index in indices:
                elements[int(index)][(element['type'], element['id'])] = element

        def node(self, node):
            tags = dict(node.tags)
            if any(tag in tags for tag in TAGS):
                self.keep({'type': 'node', 'id': node.id, 'tags': tags}, factory.create_point(node))

        def way(self, way):
            tags = dict(way.tags)
            if not any(tag in tags for tag in TAGS):
                return
            if len(way.nodes) < 2:
                raise ValueError(f'Incomplete OSM way {way.id}')
            area = (way.is_closed() and tags.get('area') != 'no' and tags.get('natural') != 'coastline'
                    and any(tag in tags for tag in ('building', 'landuse', 'natural', 'amenity')))
            geometry = json.loads(factory.create_linestring(way))
            if area:
                geometry = {'type': 'Polygon', 'coordinates': [geometry['coordinates']]}
            self.keep({'type': 'way', 'id': way.id, 'tags': tags}, json.dumps(geometry))

        def relation(self, relation):
            tags = dict(relation.tags)
            if tags.get('type') == 'multipolygon' and any(tag in tags for tag in TAGS):
                if global_mode:
                    staging.relation(relation.id, [member.ref for member in relation.members
                                     if member.type == 'w'] if 'building' in tags else [])
                    return
                wanted_relations.add(relation.id)
                if 'building' in tags:
                    building_members.update(member.ref for member in relation.members if member.type == 'w')

        def area(self, area):
            if area.from_way():
                return  # Way polygons were already collected.
            tags = dict(area.tags)
            if any(tag in tags for tag in TAGS):
                if global_mode:
                    staging.assembled(area.orig_id())
                else:
                    assembled_relations.add(area.orig_id())
                self.keep({'type': 'relation', 'id': area.orig_id(), 'tags': tags, 'members': []},
                          factory.create_multipolygon(area))

    source_path = Path(input_path).resolve()
    before = source_path.stat()
    source = {'kind': 'local-pbf', 'file': source_path.name, 'bytes': before.st_size,
              'mtime_ns': before.st_mtime_ns, 'extractor': 'osm-blocks-v1',
              'attribution': '© OpenStreetMap contributors; ODbL 1.0'}
    work = None
    if index_dir:
        Path(index_dir).mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix='osm-index-', dir=index_dir))
        index = (work / 'nodes.idx').as_posix()
        idx = f'sparse_file_array,{index}'
        print('Streaming OSM input; assembling relations and using a persistent disk node index.', flush=True)
    else:
        index = ''
        idx = 'sparse_mem_array'
        print('Streaming OSM input; assembling relations and using an in-memory node index.', flush=True)
    handler = Handler()
    try:
        handler.apply_file(str(source_path), locations=True, idx=idx)
    finally:
        del handler
        import gc
        gc.collect()
    after = source_path.stat()
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise ValueError('OSM input changed during extraction')
    if global_mode:
        try:
            staging.publish(output, source)
        finally:
            staging.close()
        return
    missing = wanted_relations - assembled_relations
    if missing:
        raise ValueError(f'{len(missing)} multipolygons could not be assembled; use a complete regional extract. No files published.')
    prepared = []
    for block, bucket in zip(blocks, elements):
        # Relation footprints supersede tagged member buildings, including inner rings.
        selected = [element for (kind, ident), element in sorted(bucket.items())
                    if not (kind == 'way' and ident in building_members and 'building' in element['tags'])]
        vectors = normalize(block, [({'elements': selected}, source)])
        # Keep only derived water geometry required by existing water solvers.
        vectors['features'] = [feature for feature in vectors['features']
                               if 'waterway' in feature['properties'] or
                               feature['properties'].get('natural') in ('water', 'coastline', 'wetland')]
        prepared.append((block, vectors))
    for block, vectors in prepared:
        print(write_block(output, block, vectors, source), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--block', action='append', default=[], help='Optional legacy subset; omit to build every global block automatically')
    parser.add_argument('--blocks-file', type=Path, help='UTF-8 file: one block ID per line; # comments allowed')
    parser.add_argument('--output', type=Path, default=Path('server/data/osm'))
    parser.add_argument('--index-dir', type=Path, default=Path('.cache/osm-index'), help='Disk node index directory (default: .cache/osm-index); removable after process exit')
    args = parser.parse_args()
    try:
        ids = list(args.block)
        if args.blocks_file:
            ids += [line.split('#', 1)[0].strip() for line in args.blocks_file.read_text(encoding='utf-8-sig').splitlines()]
        extract(args.input, [parse_block(value) for value in ids if value], args.output, args.index_dir)
    except (ValueError, OSError, RuntimeError, ImportError) as error:
        parser.exit(1, f'OSM extraction failed: {error}\n')


if __name__ == '__main__':
    main()
