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
from tools.extract_osm_blocks import extract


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
        self.assertGreater(vectors['resources']['building_area_m2'], 0)
        self.assertGreater(vectors['resources']['road_length_m'], 0)
        self.assertTrue(vectors['has_water_features'])
        self.assertEqual(len(vectors['features']), 1)
        self.assertEqual(vectors['features'][0]['geometry']['type'], 'Polygon')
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
        self.assertEqual(global_loader.load(Block(7199, 3599))['features'], [])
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

    def test_global_grid_assignment_crosses_cells_and_matches_game_grid(self):
        from shapely.geometry import LineString, Point
        from tools.osm_global_build import intersecting_blocks
        blocks = set(intersecting_blocks(LineString([(0.025, 0.025), (0.075, 0.025)])))
        self.assertEqual(blocks, {Block(3600, 1800), Block(3601, 1800)})
        self.assertEqual(list(intersecting_blocks(Point(121.475, 31.225))), [Block(6029, 2424)])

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
