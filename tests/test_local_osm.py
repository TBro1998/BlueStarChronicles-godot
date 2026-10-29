import json
from pathlib import Path
import tempfile
import subprocess
import sys
import unittest
from unittest.mock import Mock

from server.world_data.grid import Block
from server.world_data.local_osm import LocalOSM, write_block
from server.world_data.pipeline import Pipeline
from server.world_data.store import Store
from tools.extract_osm_blocks import extract, validate_geometry


class OfflineOSMTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.block = Block.at(0.025, 0.025)

    def test_pbf_extract_and_runtime_without_overpass(self):
        import osmium
        xml = self.root / 'source.osm'
        xml.write_text('''<osm version="0.6">
<node id="1" lat="0.01" lon="0.01"/>
<node id="2" lat="0.01" lon="0.02"/>
<node id="3" lat="0.02" lon="0.02"/>
<node id="4" lat="0.02" lon="0.01"/>
<way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/><nd ref="1"/><tag k="building" v="yes"/></way>
<way id="11"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
<relation id="20"><member type="way" ref="10" role="outer"/><tag k="type" v="multipolygon"/><tag k="natural" v="water"/></relation>
</osm>''', encoding='utf-8')
        pbf = self.root / 'input.osm.pbf'
        with osmium.SimpleWriter(str(pbf)) as writer, osmium.io.Reader(str(xml)) as reader:
            osmium.apply(reader, writer)
        subprocess.run([sys.executable, 'tools/extract_osm_blocks.py', '--input', str(pbf),
                        '--block', self.block.id, '--output', str(self.root / 'output'),
                        '--index-dir', str(self.root)], check=True, timeout=30)
        loader = LocalOSM(self.root / 'output')
        vectors = loader.load(self.block)
        self.assertEqual(vectors['resources']['building_count'], 1)
        self.assertGreater(vectors['resources']['road_length_m'], 0)
        self.assertTrue(vectors['has_water_features'])
        # Playable features retain the owned building ruin, water and paved road lines;
        # a road keeps only its class, the client paints it as broken pavement.
        features = {feature['id']: feature for feature in vectors['features']}
        self.assertEqual(set(features), {'way/10', 'way/11', 'relation/20'})
        self.assertEqual(features['way/11']['geometry']['type'], 'LineString')
        self.assertEqual(features['way/11']['properties'], {'highway': 'residential'})
        self.assertEqual(features['way/10']['geometry']['type'], 'Point')
        self.assertEqual(features['way/10']['properties']['resource'], 'ruin')
        self.assertEqual(features['relation/20']['geometry']['type'], 'Polygon')
        self.assertEqual(features['relation/20']['properties']['natural'], 'water')
        network = Mock()
        store = Store(self.root / 'world.db')
        pipeline = Pipeline(store, network, 'test', terrain_loader=Mock(return_value={}),
                            cover_loader=Mock(return_value={'has_water': False}), osm_loader=loader)
        result = pipeline.acquire(self.block)
        self.assertEqual(result['snapshot']['resources'], vectors['resources'])
        network.query.assert_not_called()
        self.assertEqual(pipeline.acquire(self.block), result)
        # Default CLI mode requires no block IDs and publishes a global atlas.
        global_output = self.root / 'global'
        subprocess.run([sys.executable, 'tools/extract_osm_blocks.py', '--input', str(pbf),
                        '--output', str(global_output), '--index-dir', str(self.root)],
                       check=True, timeout=30)
        global_loader = LocalOSM(global_output)
        self.assertEqual(global_loader.load(self.block)['resources'], vectors['resources'])
        self.assertTrue(global_loader.load(self.block)['has_water_features'])
        self.assertEqual(global_loader.load(Block(0, 0))['resources']['steel_total'], 0)
        self.assertEqual(global_loader.load(Block(3599, 1799))['features'], [])
        import sqlite3
        with sqlite3.connect(global_output / 'blocks.sqlite3') as db:
            db.execute("UPDATE metadata SET value='{}' WHERE key='atlas'")
        db.close()
        with self.assertRaisesRegex(ValueError, 'Incomplete'):
            global_loader.load(Block(0, 0))
        path = loader.path_for(self.block)
        data = json.loads(path.read_text())
        data['data']['osm']['resources']['steel_total'] += 1
        path.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, 'checksum'):
            loader.load(self.block)

    def test_invalid_polygon_repair_is_explicit_and_rejects_collapsed_geometry(self):
        from shapely.geometry import Polygon, LineString
        element = {'type': 'way', 'id': 175673160}
        bowtie = Polygon([(0, 0), (2, 2), (0, 2), (2, 0), (0, 0)])
        with self.assertRaisesRegex(ValueError, 'way/175673160: Self-intersection'):
            validate_geometry(bowtie, element)
        repaired = validate_geometry(bowtie, element, True)
        self.assertTrue(repaired.is_valid)
        self.assertEqual(repaired.geom_type, 'MultiPolygon')
        self.assertAlmostEqual(repaired.area, 2)
        for collapsed in (Polygon([(0, 0), (1, 0), (2, 0), (0, 0)]),
                          LineString([(0, 0), (0, 0)])):
            with self.assertRaisesRegex(ValueError, 'Invalid OSM geometry'):
                validate_geometry(collapsed, element, True)

    def test_repaired_polygon_is_used_in_subset_and_global_output(self):
        xml = self.root / 'invalid.osm'
        xml.write_text('''<osm version="0.6">
<node id="1" lat="0.01" lon="0.01"/>
<node id="2" lat="0.02" lon="0.02"/>
<node id="3" lat="0.02" lon="0.01"/>
<node id="4" lat="0.01" lon="0.02"/>
<way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/><nd ref="1"/><tag k="landuse" v="industrial"/></way>
</osm>''', encoding='utf-8')
        results = []
        for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
            output = self.root / mode
            command = [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                       '--output', str(output), '--index-dir', str(self.root / (mode + '-index')),
                       *selection]
            failed = subprocess.run(command, capture_output=True, text=True, timeout=30)
            self.assertNotEqual(failed.returncode, 0)
            self.assertIn('Self-intersection', failed.stderr)
            # A changed repair policy uses a separate checkpoint identity.
            command += ['--repair-invalid', '--index-dir', str(self.root / (mode + '-repair-index'))]
            result = subprocess.run(command, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('Repaired OSM geometry: way/10', result.stderr)
            vectors = LocalOSM(output).load(self.block)
            self.assertGreater(vectors['resources']['industrial_area_m2'], 0)
            self.assertEqual(vectors['sources'][0]['geometry_policy'], 'make-valid-area-v1')
            results.append(vectors['resources'])
            if mode == 'global':
                mismatch = subprocess.run([arg for arg in command if arg != '--repair-invalid'],
                                          capture_output=True, text=True, timeout=30)
                self.assertNotEqual(mismatch.returncode, 0)
                self.assertIn('resume input/version mismatch', mismatch.stderr)
        self.assertEqual(*results)

    def test_open_tunnel_relation_does_not_block_member_roads(self):
        # Real relation/19143231 has two disjoint open tunnel ways, not a surface.
        template = '''<osm version="0.6">
<node id="1" lat="0.01" lon="0.01"/>
<node id="2" lat="0.02" lon="0.01"/>
<node id="3" lat="0.01" lon="0.02"/>
<node id="4" lat="0.02" lon="0.02"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="trunk"/></way>
<way id="11"><nd ref="3"/><nd ref="4"/><tag k="highway" v="trunk"/></way>
<relation id="19143231"><member type="way" ref="10" role=""/>
<member type="way" ref="11" role=""/><tag k="type" v="multipolygon"/>{tag}</relation>
</osm>'''
        for kind, tag in (('tunnel', '<tag k="man_made" v="tunnel"/>'),
                          ('water', '<tag k="natural" v="water"/>'),
                          ('building', '<tag k="building" v="yes"/>')):
            xml = self.root / (kind + '.osm')
            xml.write_text(template.format(tag=tag), encoding='utf-8')
            for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
                output = self.root / (kind + mode)
                result = subprocess.run(
                    [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                     '--output', str(output), '--index-dir', str(output / 'index'),
                     '--repair-invalid', *selection],
                    capture_output=True, text=True, timeout=30)
                if kind in ('tunnel', 'building'):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    resources = LocalOSM(output).load(self.block)['resources']
                    self.assertGreater(resources['road_length_m'], 2000)
                    self.assertEqual(resources['building_count'], 0)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('relation/19143231', result.stderr)
                    self.assertIn('area_id=38286463', result.stderr)
                    self.assertFalse((output / 'blocks.sqlite3').exists())
                    self.assertFalse(LocalOSM(output).path_for(self.block).exists())

    def test_building_way_count_owns_one_cell_and_preserves_roads(self):
        xml = self.root / 'count.osm'
        xml.write_text('''<osm version="0.6">
<node id="1" lon="0.1" lat="0.01"/><node id="2" lon="0.13" lat="0.02"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="building" v="yes"/><tag k="highway" v="service"/></way>
<way id="11"><nd ref="2"/><nd ref="1"/><tag k="building" v="no"/></way>
<way id="12"><nd ref="2"/><nd ref="1"/><tag k="building:part" v="yes"/></way>
<relation id="20"><member type="way" ref="10" role="outer"/>
<tag k="type" v="multipolygon"/><tag k="building" v="yes"/></relation>
</osm>''', encoding='utf-8')
        left, right = self.block, Block(1801, 900)
        for mode, selection in (('subset', ['--block', left.id, '--block', right.id]), ('global', [])):
            output = self.root / mode
            subprocess.run([sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                            '--output', str(output), '--index-dir', str(output / 'index'), *selection],
                           check=True, capture_output=True, timeout=30)
            loader = LocalOSM(output)
            self.assertEqual(loader.load(left)['resources']['building_count'], 0)
            resources = loader.load(right)['resources']
            self.assertEqual(resources['building_count'], 1)
            self.assertGreater(resources['road_length_m'], 0)
            self.assertEqual(resources['model'], 'steel-v3-building-way-count-provisional')
            self.assertNotIn('building_area_m2', resources)
            if mode == 'global':
                self.assertEqual(loader.load(Block(0, 0))['resources']['model'], resources['model'])

    def test_building_shape_and_relation_members_are_not_required(self):
        xml = self.root / 'buildings.osm'
        template = '''<osm version="0.6">
<node id="1" lon="0.01" lat="0.01"/><node id="2" lon="0.02" lat="0.02"/>
<node id="3" lon="0.01" lat="0.02"/><node id="4" lon="0.02" lat="0.01"/>
<way id="10"><nd ref="1"/><nd ref="2"/><nd ref="3"/><nd ref="4"/><nd ref="1"/><tag k="building" v="yes"/></way>
{relation}</osm>'''
        xml.write_text(template.format(relation=''), encoding='utf-8')
        extract(xml, [self.block], self.root / 'good')
        self.assertEqual(LocalOSM(self.root / 'good').load(self.block)['resources']['building_count'], 1)
        xml.write_text(template.format(relation='''<relation id="20"><member type="way" ref="999" role="outer"/>
<tag k="type" v="multipolygon"/><tag k="building" v="yes"/></relation>'''), encoding='utf-8')
        extract(xml, [self.block], self.root / 'missing-relation-member')
        self.assertEqual(LocalOSM(self.root / 'missing-relation-member').load(self.block)['resources']['building_count'], 1)

    def test_building_relations_are_ignored_but_water_validation_remains(self):
        template = '''<osm version="0.6">
<node id="1" lon="0.11" lat="0.01"/><node id="2" lon="0.01" lat="0.01"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="building" v="yes"/></way>
<relation id="1820536"><member type="way" ref="10" role="inner"/>{extra}
<tag k="type" v="multipolygon"/><tag k="building" v="school"/>
<tag k="building:part" v="yes"/>{tags}</relation></osm>'''
        for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
            for case, extra, tags in (
                    ('good', '', ''),
                    ('missing', '<member type="way" ref="999" role="inner"/>', ''),
                    ('water', '', '<tag k="natural" v="water"/>')):
                xml = self.root / f'{mode}-{case}.osm'
                xml.write_text(template.format(extra=extra, tags=tags), encoding='utf-8')
                output = self.root / f'{mode}-{case}'
                result = subprocess.run(
                    [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                     '--output', str(output), '--index-dir', str(output / 'index'), *selection],
                    capture_output=True, text=True, timeout=30)
                if case != 'water':
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn('Indexing building relation', result.stdout)
                    self.assertEqual(LocalOSM(output).load(self.block)['resources']['building_count'], 1)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse((output / 'blocks.sqlite3').exists())
                    self.assertFalse(LocalOSM(output).path_for(self.block).exists())

    def test_skip_unassembled_relations_is_explicit_and_resumable(self):
        import sqlite3
        for case, member in (('open', 10), ('missing', 999)):
            xml = self.root / f'{case}.osm'
            xml.write_text(f'''<osm version="0.6">
<node id="1" lon="0.01" lat="0.01"/><node id="2" lon="0.02" lat="0.02"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
<relation id="20045092"><member type="way" ref="{member}" role="outer"/>
<tag k="type" v="multipolygon"/><tag k="natural" v="water"/></relation>
</osm>''', encoding='utf-8')
            for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
                with self.subTest(case=case, mode=mode):
                    output = self.root / f'{case}-{mode}'
                    command = [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                               '--output', str(output), '--index-dir', str(output / 'strict-index'),
                               '--repair-invalid', *selection]
                    strict = subprocess.run(command, capture_output=True, text=True, timeout=30)
                    self.assertNotEqual(strict.returncode, 0)
                    self.assertFalse((output / 'blocks.sqlite3').exists())
                    self.assertFalse(LocalOSM(output).path_for(self.block).exists())
                    command[command.index('--index-dir') + 1] = str(output / 'lenient-index')
                    command.append('--skip-unassembled-relations')
                    result = subprocess.run(command, capture_output=True, text=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('Skipped unassembled OSM relation/20045092', result.stderr)
                    self.assertGreater(LocalOSM(output).load(self.block)['resources']['road_length_m'], 0)
                    if mode == 'global':
                        with sqlite3.connect(output / 'blocks.sqlite3') as db:
                            source = json.loads(db.execute(
                                "SELECT value FROM metadata WHERE key='atlas'").fetchone()[0])['source']
                        db.close()
                        again = subprocess.run(command, capture_output=True, text=True, timeout=30)
                        self.assertEqual(again.returncode, 0, again.stderr)
                        self.assertIn('OSM scan already complete', again.stdout)
                        self.assertIn('Already published', again.stdout)
                        mismatch = subprocess.run(command[:-1], capture_output=True, text=True, timeout=30)
                        self.assertNotEqual(mismatch.returncode, 0)
                        self.assertIn('resume input/version mismatch', mismatch.stderr)
                    else:
                        source = json.loads(LocalOSM(output).path_for(self.block).read_text())['data']['source']
                    self.assertEqual(source['relation_policy'], 'skip-unassembled-v1')
                    self.assertEqual(source['skipped_relation_count'], 1)

    def test_highway_multipolygon_relation_does_not_block_member_roads(self):
        xml = self.root / 'pedestrian.osm'
        xml.write_text('''<osm version="0.6">
<node id="1" lon="0.01" lat="0.01"/><node id="2" lon="0.02" lat="0.02"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="highway" v="pedestrian"/></way>
<relation id="6995652"><member type="way" ref="10" role="outer"/>
<member type="way" ref="999" role="inner"/><tag k="type" v="multipolygon"/>
<tag k="highway" v="pedestrian"/></relation>
</osm>''', encoding='utf-8')
        for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
            output = self.root / ('pedestrian-' + mode)
            result = subprocess.run(
                [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                 '--output', str(output), '--index-dir', str(output / 'index'), *selection],
                capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            resources = LocalOSM(output).load(self.block)['resources']
            self.assertGreater(resources['road_length_m'], 0)
            self.assertEqual(resources['building_count'], 0)

    def test_building_ways_count_independently_of_relation_roles(self):
        template = '''<osm version="0.6">
<node id="1" lon="0.11" lat="0.01"/><node id="2" lon="0.12" lat="0.01"/>
<node id="3" lon="0.01" lat="0.01"/><node id="4" lon="0.02" lat="0.01"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="building" v="yes"/></way>
<way id="11"><nd ref="3"/><nd ref="4"/><tag k="building" v="yes"/></way>
<relation id="2618245"><member type="way" ref="10" role="{role}"/>
<member type="way" ref="{ref}" role="custom label"/>
<tag k="type" v="multipolygon"/><tag k="building" v="university"/></relation></osm>'''
        right = Block(1801, 900)
        for mode, selection in (('subset', ['--block', self.block.id, '--block', right.id]), ('global', [])):
            for case, role, ref in (('outer', 'outer', 11), ('fallback', 'custom', 11),
                                    ('missing', 'outer', 999)):
                xml = self.root / f'{mode}-{case}.osm'
                xml.write_text(template.format(role=role, ref=ref), encoding='utf-8')
                output = self.root / f'{mode}-{case}'
                result = subprocess.run(
                    [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                     '--output', str(output), '--index-dir', str(output / 'index'), *selection],
                    capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr)
                loader = LocalOSM(output)
                self.assertEqual(loader.load(self.block)['resources']['building_count'], 1)
                self.assertEqual(loader.load(right)['resources']['building_count'], 1)

    def test_nested_node_and_cyclic_building_relations_are_ignored(self):
        xml = self.root / 'relations.osm'
        xml.write_text('''<osm version="0.6">
<node id="1" lon="0.01" lat="0.01"><tag k="building" v="yes"/></node>
<node id="2" lon="0.02" lat="0.01"/>
<way id="10"><nd ref="1"/><nd ref="2"/><tag k="building" v="yes"/></way>
<relation id="20"><member type="relation" ref="21" role="outer"/>
<tag k="building" v="yes"/><tag k="type" v="multipolygon"/></relation>
<relation id="21"><member type="relation" ref="20" role="outer"/>
<member type="way" ref="10" role="part"/><member type="node" ref="999" role="label"/>
<tag k="building" v="yes"/><tag k="type" v="multipolygon"/></relation>
<relation id="22"><member type="node" ref="1" role="outer"/>
<tag k="building" v="yes"/><tag k="type" v="multipolygon"/></relation>
</osm>''', encoding='utf-8')
        for mode, selection in (('subset', ['--block', self.block.id]), ('global', [])):
            output = self.root / mode
            result = subprocess.run(
                [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
                 '--output', str(output), '--index-dir', str(output / 'index'), *selection],
                capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(LocalOSM(output).load(self.block)['resources']['building_count'], 1)
            self.assertNotIn('Indexing building relation', result.stdout)

    def test_building_way_with_missing_nodes_still_fails(self):
        xml = self.root / 'missing-node.osm'
        xml.write_text('''<osm version="0.6"><way id="10"><nd ref="999"/>
<tag k="building" v="yes"/></way></osm>''', encoding='utf-8')
        result = subprocess.run(
            [sys.executable, 'tools/extract_osm_blocks.py', '--input', str(xml),
             '--output', str(self.root / 'out'), '--index-dir', str(self.root / 'index')],
            capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / 'out' / 'blocks.sqlite3').exists())

    def test_legacy_relation_counts_remain_readable(self):
        resources = dict(model='steel-v2-building-count-provisional', unit='game_unit', building_count=3,
                         road_length_m=0, weighted_road_length_m=0, industrial_area_m2=0, steel_total=6)
        write_block(self.root, self.block,
                    dict(features=[], has_water_features=False, resources=resources), {})
        self.assertEqual(LocalOSM(self.root).load(self.block)['resources'], resources)
        import sqlite3
        with sqlite3.connect(self.root / 'blocks.sqlite3') as db:
            db.executescript('CREATE TABLE metadata(key TEXT, value TEXT); '
                             'CREATE TABLE blocks(column INTEGER,row INTEGER,revision TEXT,payload BLOB);')
            meta = dict(schema_version=1, complete=True, grid='grid-v1', columns=3600, rows=1800,
                        source={'extractor': 'osm-blocks-v3-building-count'})
            db.execute('INSERT INTO metadata VALUES (?,?)', ('atlas', json.dumps(meta)))
        db.close()
        empty = LocalOSM(self.root).load(self.block)['resources']
        self.assertEqual(empty['model'], resources['model'])
        self.assertEqual(empty['building_count'], 0)

    def test_legacy_area_resources_remain_readable(self):
        resources = dict(model='steel-v1-provisional', unit='game_unit', building_area_m2=100,
                         road_length_m=0, weighted_road_length_m=0, industrial_area_m2=0, steel_total=2)
        write_block(self.root, self.block,
                    dict(features=[], has_water_features=False, resources=resources), {})
        self.assertEqual(LocalOSM(self.root).load(self.block)['resources'], resources)

    def test_global_grid_assignment_crosses_cells_and_matches_game_grid(self):
        from shapely.geometry import LineString, Point
        from tools.osm_global_build import intersecting_blocks
        blocks = set(intersecting_blocks(LineString([(0.05, 0.05), (0.15, 0.05)])))
        self.assertEqual(blocks, {Block(1800, 900), Block(1801, 900)})
        self.assertEqual(list(intersecting_blocks(Point(121.475, 31.225))), [Block(3014, 1212)])

    def test_missing_file_fails_before_online_rasters(self):
        terrain = Mock()
        pipeline = Pipeline(Store(self.root / 'world.db'), Mock(), 'test', terrain_loader=terrain,
                            osm_loader=LocalOSM(self.root / 'missing'))
        with self.assertRaisesRegex(ValueError, 'extract_osm_blocks'):
            pipeline.acquire(self.block)
        terrain.assert_not_called()

    def test_wrong_block_rejected_even_with_valid_hash(self):
        other = Block.at(1, 1)
        path = write_block(self.root, other, {}, {})
        target = LocalOSM(self.root).path_for(self.block)
        target.parent.mkdir(parents=True)
        target.write_bytes(path.read_bytes())
        with self.assertRaisesRegex(ValueError, 'block/schema'):
            LocalOSM(self.root).load(self.block)
