"""Build all global grid-v1 blocks from OSM PBF (default); optional selected-block compatibility.

python tools/extract_osm_blocks.py --input D:/maps/planet.osm.pbf
Requires: pip install -r tools/requirements-osm.txt
Global builds automatically resume from .cache/osm-index/osm-global (no flag needed).
Interrupted scans replay the PBF; completed scans resume block generation directly.
"""
from contextlib import ExitStack
import argparse
import json
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from shapely import make_valid
from shapely.geometry import box, mapping, shape
from shapely.ops import unary_union
from shapely.validation import explain_validity
from shapely.strtree import STRtree
from server.world_data.grid import Block
from server.world_data.osm import (TAGS, normalize, retain_playable_features, is_building, needs_geometry,
                                   building_footprint)
from server.world_data.local_osm import write_block


def parse_block(value):
    parts = value.split('/')
    if len(parts) != 3 or parts[0] != 'grid-v1':
        raise ValueError('Expected grid-v1/column/row')
    block = Block(int(parts[1]), int(parts[2]))
    block.validate_coverage()
    return block


def validate_geometry(geom, element, repair_invalid=False):
    if geom.is_valid and not geom.is_empty:
        return geom
    ident = f'{element["type"]}/{element["id"]}'
    reason = explain_validity(geom)
    if repair_invalid and geom.geom_type in ('Polygon', 'MultiPolygon'):
        repaired = make_valid(geom)

        def polygons(part):
            if part.geom_type == 'Polygon':
                yield part
            elif hasattr(part, 'geoms'):
                for child in part.geoms:
                    yield from polygons(child)

        # Collapsed line/point fragments cannot contribute to area statistics.
        surface = unary_union(list(polygons(repaired)))
        if not surface.is_empty and surface.is_valid and surface.area > 0:
            print(f'Repaired OSM geometry: {ident}: {reason}; '
                  f'{geom.geom_type} -> {surface.geom_type} '
                  '(area components only)', file=sys.stderr, flush=True)
            return surface
    raise ValueError(f'Invalid OSM geometry: {ident}: {reason}; '
                     'use --repair-invalid for repairable polygons. '
                     'Collapsed geometry and incomplete references require source correction.')


def relevant_relation(tags):
    """Only assemble relation surfaces consumed by industrial or water metrics."""
    return (tags.get('landuse') == 'industrial' or 'waterway' in tags or
            tags.get('natural') in ('water', 'coastline', 'wetland'))


def extract(input_path, blocks, output, index_dir=None, repair_invalid=False, skip_unassembled_relations=False):
    from tools.osm_global_build import build_lock
    blocks = list(blocks or [])
    with ExitStack() as cleanup:
        work_dir = None
        if not blocks:
            work_dir = Path(index_dir or '.cache/osm-index') / 'osm-global'
            cleanup.enter_context(build_lock(work_dir))
            cleanup.enter_context(build_lock(output))
        return _extract(input_path, blocks, output, index_dir, work_dir, cleanup, repair_invalid,
                        skip_unassembled_relations)


def _extract(input_path, blocks, output, index_dir, work_dir, cleanup, repair_invalid,
             skip_unassembled_relations):
    import osmium
    from tools.osm_global_build import GlobalBuild
    blocks = sorted(set(blocks or []), key=lambda block: (block.column, block.row))
    global_mode = not blocks
    source_path = Path(input_path).resolve()
    before = source_path.stat()
    source = {'kind': 'local-pbf', 'file': source_path.name, 'bytes': before.st_size,
              'mtime_ns': before.st_mtime_ns, 'extractor': 'osm-blocks-v8-building-footprints',
              'attribution': '© OpenStreetMap contributors; ODbL 1.0'}
    if repair_invalid:
        source['geometry_policy'] = 'make-valid-area-v1'
    if skip_unassembled_relations:
        source['relation_policy'] = 'skip-unassembled-v1'
    staging = None
    if global_mode:
        staging = GlobalBuild(work_dir / 'features.sqlite3',
                              {'path': str(source_path), 'source': source, 'resume_version': 1})
        cleanup.callback(staging.close)
        print(f'Global grid-v1 build; automatic resume directory: {work_dir}', flush=True)
        if staging.scan_complete:
            print('OSM scan already complete; resuming publication without reading PBF.', flush=True)
            staging.publish(output, source)
            return
        if staging.resuming:
            print(f'Replaying PBF; skipping {staging.count:,} saved features. '
                  'Node locations and relations must be reconstructed.', flush=True)
    tree = STRtree([box(*block.bbox) for block in blocks])
    elements = [{} for _ in blocks]
    factory = osmium.geom.GeoJSONFactory()
    # Relations are assembled by libosmium before clipping; never truncate ways at bbox.
    wanted_relations = set()
    assembled_relations = set()

    class Handler(osmium.SimpleHandler):
        def keep(self, element, geometry):
            geometry = json.loads(geometry)
            geom = shape(geometry)
            if not global_mode and len(tree.query(geom)) == 0:
                return
            geom = validate_geometry(geom, element, repair_invalid)
            indices = tree.query(geom, predicate='intersects') if not global_mode else []
            if not global_mode and len(indices) == 0:
                return
            element['_geometry'] = mapping(geom)
            if global_mode:
                staging.keep(element, geom)
                return
            for index in indices:
                elements[int(index)][(element['type'], element['id'])] = element

        def node(self, node):
            tags = dict(node.tags)
            if any(tag in tags for tag in TAGS):
                if global_mode and staging.contains('node', node.id):
                    return
                self.keep({'type': 'node', 'id': node.id, 'tags': tags}, factory.create_point(node))

        def way(self, way):
            tags = dict(way.tags)
            if not is_building(tags) and not needs_geometry(tags):
                return
            if global_mode and staging.contains('way', way.id):
                return
            element = {'type': 'way', 'id': way.id, 'tags': tags}
            if is_building(tags):
                if not way.nodes:
                    raise ValueError(f'Building way/{way.id} has no nodes')
                element['_building_point'] = min((n.lon, n.lat) for n in way.nodes)
                # Client ruin dressing only; ownership and the ruin id keep using the point.
                footprint = building_footprint([(n.lon, n.lat) for n in way.nodes])
                if footprint is not None:
                    element['_building_footprint'] = footprint
            if not needs_geometry(tags):
                self.keep(element, json.dumps({'type': 'Point', 'coordinates': element['_building_point']}))
                return
            if len(way.nodes) < 2:
                raise ValueError(f'Incomplete OSM way {way.id}')
            area = (way.is_closed() and tags.get('area') != 'no' and tags.get('natural') != 'coastline'
                    and any(tag in tags for tag in ('building', 'landuse', 'natural', 'amenity')))
            geometry = json.loads(factory.create_linestring(way))
            if area:
                geometry = {'type': 'Polygon', 'coordinates': [geometry['coordinates']]}
            self.keep(element, json.dumps(geometry))

        def relation(self, relation):
            tags = dict(relation.tags)
            if tags.get('type') == 'multipolygon' and relevant_relation(tags):
                if global_mode:
                    staging.relation(relation.id)
                    return
                wanted_relations.add(relation.id)

        def area(self, area):
            if area.from_way():
                return  # Way polygons were already collected.
            tags = dict(area.tags)
            # libosmium removes type=multipolygon from assembled area tags.
            if relevant_relation(tags):
                if global_mode and staging.contains('relation', area.orig_id()):
                    staging.assembled(area.orig_id())
                    return
                try:
                    geometry = factory.create_multipolygon(area)
                except RuntimeError as error:
                    if skip_unassembled_relations:
                        if global_mode:
                            staging.relation(area.orig_id())
                        else:
                            wanted_relations.add(area.orig_id())
                        print(f'WARNING: Cannot assemble OSM relation/{area.orig_id()} '
                              f'(area_id={area.id}): {error}; omitting relation geometry.',
                              file=sys.stderr, flush=True)
                        return
                    raise ValueError(f'Cannot assemble OSM relation/{area.orig_id()} '
                                     f'(area_id={area.id}): {error}. '
                                     'Check member ways and closed rings; --repair-invalid '
                                     'cannot repair an unassembled area.') from error
                tags.pop('building', None)  # Relations never contribute building counts.
                self.keep({'type': 'relation', 'id': area.orig_id(), 'tags': tags, 'members': []}, geometry)
                if global_mode:
                    staging.assembled(area.orig_id())
                else:
                    assembled_relations.add(area.orig_id())

    work = None
    if index_dir or global_mode:
        if global_mode:
            work = work_dir
        else:
            Path(index_dir).mkdir(parents=True, exist_ok=True)
            work = Path(tempfile.mkdtemp(prefix='osm-index-', dir=index_dir))
        # The location index is scratch data, not a resumable checkpoint. Some
        # libosmium builds retain its file handle until process exit (Windows).
        for stale in work.glob('nodes-*.idx'):
            try:
                stale.unlink()
            except PermissionError:
                pass
        import os
        fd, name = tempfile.mkstemp(prefix='nodes-', suffix='.idx', dir=work)
        os.close(fd)
        index = Path(name).as_posix()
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
        staging.finish_scan()
        staging.publish(output, source)
        return
    missing = wanted_relations - assembled_relations
    if missing and not skip_unassembled_relations:
        raise ValueError(f'{len(missing)} multipolygons could not be assembled; use a complete regional extract. No files published.')
    for ident in sorted(missing):
        print(f'WARNING: Skipped unassembled OSM relation/{ident}; '
              'water or industrial geometry may be missing.', file=sys.stderr, flush=True)
    if skip_unassembled_relations:
        source['skipped_relation_count'] = len(missing)
    prepared = []
    for block, bucket in zip(blocks, elements):
        selected = [element for _, element in sorted(bucket.items())]
        vectors = normalize(block, [({'elements': selected}, source)])
        # Keep water geometry for solvers and building points for ruin presentation.
        vectors['features'] = retain_playable_features(vectors['features'])
        prepared.append((block, vectors))
    for block, vectors in prepared:
        print(write_block(output, block, vectors, source), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', required=True, type=Path)
    parser.add_argument('--block', action='append', default=[], help='Optional legacy subset; omit to build every global block automatically')
    parser.add_argument('--blocks-file', type=Path, help='UTF-8 file: one block ID per line; # comments allowed')
    parser.add_argument('--output', type=Path, default=Path('server/data/osm'))
    parser.add_argument('--index-dir', type=Path, default=Path('.cache/osm-index'), help='Work directory (default: .cache/osm-index); retain osm-global inside it for automatic resume')
    parser.add_argument('--repair-invalid', action='store_true',
                        help='Repair invalid polygons with make_valid; retain area components, reject fully collapsed geometry')
    parser.add_argument('--skip-unassembled-relations', action='store_true',
                        help='Omit unassembled relations with warnings; water/industrial geometry may be lost')
    args = parser.parse_args()
    try:
        ids = list(args.block)
        if args.blocks_file:
            ids += [line.split('#', 1)[0].strip() for line in args.blocks_file.read_text(encoding='utf-8-sig').splitlines()]
        extract(args.input, [parse_block(value) for value in ids if value], args.output, args.index_dir,
                repair_invalid=args.repair_invalid,
                skip_unassembled_relations=args.skip_unassembled_relations)
    except (ValueError, OSError, RuntimeError, ImportError) as error:
        parser.exit(1, f'OSM extraction failed: {error}\n')


if __name__ == '__main__':
    main()
