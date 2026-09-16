import io
import json
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock
import numpy as np
from PIL import Image
from server.world_data.grid import Block
from server.world_data.store import Store
from server.world_data.network import Overpass, Response, Deferred, retry_after
from server.world_data.osm import normalize, query_for, geometry_for
from server.world_data.rasters import RangeFile, terrain
from server.world_data.pipeline import Jobs, Pipeline


class GridTests(unittest.TestCase):
    def test_boundaries(self):
        self.assertEqual(Block.at(180, 0), Block.at(-180, 0))
        self.assertEqual(Block.at(-540, 0), Block.at(-180, 0))
        self.assertEqual(Block.at('121.45', '31.20').bbox, [121.45, 31.2, 121.5, 31.25])
        self.assertEqual(Block.at('-0.05', '-0.05').bbox, [-0.05, -0.05, 0, 0])
        self.assertEqual(len(Block.at(0, 0).query_boxes()), 36)
        for lat in [90, -91, float('nan'), float('inf')]:
            with self.assertRaises((ValueError, ArithmeticError)):
                Block.at(0, lat)
        with self.assertRaises(ValueError):
            Block.at(0, 83).validate_coverage()

    def test_queries(self):
        q = query_for((0, 1, 2, 3), '2026-01-01T00:00:00Z')
        self.assertNotIn('administrative', q)
        self.assertIn('out meta geom', q)
        self.assertIn('[date:', q)


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = Store(Path(self.temp.name)/'world.db')

    def test_snapshot_restore_and_consumption(self):
        snapshot = {'block_id': 'grid-v1/1/1', 'resources': {'steel_total': 100}}
        first = self.store.commit(snapshot)
        self.store.consume(snapshot['block_id'], 25)
        changed = {'block_id': snapshot['block_id'], 'resources': {'steel_total': 500}}
        restored = Store(self.store.path).commit(changed)
        self.assertEqual(restored['revision'], first['revision'])
        self.assertEqual(restored['steel_remaining'], 75)
        with self.assertRaises(ValueError): self.store.consume(snapshot['block_id'], 76)
        with self.store.connect() as db:
            db.execute("UPDATE snapshots SET payload='corrupt'")
        with self.assertRaises((ValueError, TypeError)): self.store.get(snapshot['block_id'])

    def test_budget_persisted(self):
        day = self.store.reserve_request(1, 100, 80)
        self.store.settle_bytes(day, 80, 20)
        with self.assertRaises(RuntimeError): Store(self.store.path).reserve_request(1, 100, 80)

    def test_429_is_not_shortened_or_bypassed(self):
        transport = Mock(return_value=Response(429, {'retry-after': '600'}, b''))
        overpass = Overpass(self.store, 'test', transport=transport, sleep=Mock(), clock=lambda: 1000)
        with self.assertRaises(Deferred): overpass.query('query')
        self.assertEqual(self.store.not_before(), 1600)
        with self.assertRaises(Deferred): overpass.query('query')
        self.assertEqual(transport.call_count, 1)

    def test_transient_retry_and_remark(self):
        clock = [1000.0]
        def sleep(seconds): clock[0] += seconds
        transport = Mock(side_effect=[Response(504, {}, b''), Response(200, {}, b'{"elements":[]}')])
        client = Overpass(self.store, 'test', transport=transport, sleep=sleep, clock=lambda: clock[0])
        self.assertEqual(client.query('q')[0]['elements'], [])
        self.assertEqual(transport.call_count, 2)
        self.store.defer_until(0)
        client.transport = Mock(return_value=Response(200, {}, b'{"remark":"timeout","elements":[]}'))
        with self.assertRaises(ValueError): client.query('q')

    def test_terminal_error_not_retried(self):
        transport = Mock(return_value=Response(403, {}, b''))
        with self.assertRaises(ValueError): Overpass(self.store, 'test', transport=transport).query('q')
        self.assertEqual(transport.call_count, 1)

    def test_interrupted_job_resumes_without_refresh(self):
        block = Block.at(0, 0)
        response = ({'elements': [], 'osm3s': {'timestamp_osm_base': '2026-01-01T00:00:00Z'}}, {})
        fake = Mock()
        fake.query.side_effect = [response, Deferred('offline')]
        heights, cover = Mock(return_value={'values_m': [1]}), Mock(return_value={'has_water': False})
        pipeline = Pipeline(self.store, fake, 'test', heights, cover)
        with self.assertRaises(Deferred): pipeline.acquire(block)
        self.assertIsNone(self.store.get(block.id))
        self.assertEqual(len(self.store.staged(block.id)['responses']), 1)
        fake.query.side_effect = None
        fake.query.return_value = response
        pipeline.acquire(block)
        self.assertEqual(fake.query.call_count, 37)  # 36 successful + one failure
        self.assertEqual(self.store.staged(block.id), {})
        heights.assert_called_once()
        cover.assert_called_once()
        self.assertIn('[date:', fake.query.call_args.args[0])

    def test_pipeline_and_job_dedup(self):
        block = Block.at(0, 0)
        fake = Mock()
        fake.query.return_value = ({'elements': [], 'osm3s': {'timestamp_osm_base': '2026-01-01T00:00:00Z'}}, {})
        height_loader = Mock(return_value={'values_m': [1]})
        cover_loader = Mock(return_value={'has_water': True})
        pipeline = Pipeline(self.store, fake, 'test', height_loader, cover_loader)
        jobs = Jobs(pipeline)
        try:
            for _ in range(5): jobs.submit(block)
        finally:
            jobs.close()
        self.assertEqual(fake.query.call_count, 36)
        result = self.store.get(block.id)
        self.assertFalse(result['snapshot']['playable'])
        self.assertEqual(result['snapshot']['generation_issues'], ['water_solver_not_implemented'])
        pipeline.acquire(block)
        height_loader.assert_called_once()
        self.assertEqual(fake.query.call_count, 36)


class GeometryTests(unittest.TestCase):
    def way(self):
        return {'type': 'way', 'id': 1, 'tags': {'building': 'yes'},
                'geometry': [{'lon': x, 'lat': y} for x, y in [(0.001,0.001),(0.002,0.001),(0.002,0.002),(0.001,0.002),(0.001,0.001)]]}

    def test_area_clipping_dedup_and_empty(self):
        block = Block.at(0, 0)
        response = ({'elements': [self.way()]}, {})
        result = normalize(block, [response, response])
        self.assertEqual(len(result['features']), 1)
        self.assertGreater(result['resources']['building_area_m2'], 12000)
        self.assertLess(result['resources']['building_area_m2'], 12500)
        self.assertEqual(normalize(block, [({'elements': []}, {})])['resources']['steel_total'], 0)

    def test_invalid_and_changed_geometry(self):
        way = self.way()
        changed = {**way, 'version': 2}
        with self.assertRaises(ValueError):
            normalize(Block.at(0,0), [({'elements':[way]},{}), ({'elements':[changed]}, {})])
        way['geometry'].pop()
        with self.assertRaises(ValueError): normalize(Block.at(0,0), [({'elements':[way]}, {})])

    def test_relation_holes_and_unclosed(self):
        def ring(role, points):
            return {'type':'way','ref':1,'role':role,'geometry':[{'lon':x,'lat':y} for x,y in points]}
        outer = ring('outer', [(0,0),(4,0),(4,4),(0,4),(0,0)])
        inner = ring('inner', [(1,1),(2,1),(2,2),(1,2),(1,1)])
        relation = {'type':'relation','id':2,'tags':{'type':'multipolygon','building':'yes'},'members':[outer,inner]}
        self.assertEqual(geometry_for(relation).area, 15)
        outside = ring('inner', [(5,5),(6,5),(6,6),(5,6),(5,5)])
        with self.assertRaises(ValueError): geometry_for({**relation,'members':[outer,outside]})
        outer['geometry'].pop()
        with self.assertRaises(ValueError): geometry_for(relation)


class RasterTests(unittest.TestCase):
    def test_range_file_seek_etag_and_budget(self):
        content = bytes(range(256))*512
        def transport(url, **kwargs):
            start,end = map(int, kwargs['headers']['Range'][6:].split('-'))
            end = min(end,len(content)-1)
            return Response(206, {'content-range':f'bytes {start}-{end}/{len(content)}','etag':'v1'},content[start:end+1])
        remote = RangeFile('url','test',transport=transport)
        remote.seek(65530)
        self.assertEqual(remote.read(30),content[65530:65560])
        self.assertEqual(remote.calls,2)
        remote.seek(-4,2)
        self.assertEqual(remote.read(100),content[-4:])
        with self.assertRaises(ValueError): remote.read()
        bad = lambda *a,**kw: Response(200,{},b'full file')
        with self.assertRaises(ValueError): RangeFile('url','test',transport=bad)
        tiny = RangeFile('url','test',transport=transport,max_bytes=65536)
        tiny.seek(65536)
        with self.assertRaises(ValueError): tiny.read(1)

    def test_terrarium_decode_and_seams(self):
        image = Image.new('RGB',(256,256),(128,10,128))
        stream = io.BytesIO(); image.save(stream,format='PNG')
        transport = Mock(return_value=Response(200,{},stream.getvalue()))
        left = terrain(Block.at(-0.05,0),'test',side=9,transport=transport)
        right = terrain(Block.at(0,0),'test',side=9,transport=transport)
        self.assertTrue(all(v==10.5 for v in left['values_m']))
        self.assertEqual(left['values_m'][8::9],right['values_m'][0::9])
        missing = io.BytesIO()
        Image.new('RGB',(256,256),(0,0,0)).save(missing,format='PNG')
        transport.return_value = Response(200,{},missing.getvalue())
        with self.assertRaises(ValueError): terrain(Block.at(0,0),'test',side=9,transport=transport)


if __name__ == '__main__': unittest.main()
