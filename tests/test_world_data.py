import json
import math
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import Mock, patch
import numpy as np
from server.world_data.grid import Block
from server.world_data.store import Store
from server.world_data.network import Overpass, Response, Deferred, QueryTooLarge, retry_after, request
from server.world_data.osm import normalize, query_for, geometry_for, retain_playable_features
from server.world_data.rasters import RangeFile, TERRAIN_VERSION, terrain
from server.world_data.pipeline import Jobs, Pipeline


class NetworkConfigurationTests(unittest.TestCase):
    def test_proxy_mode_is_explicit_and_tls_is_not_disabled(self):
        response = Mock(status=200)
        response.headers = {'Content-Type': 'application/json'}
        response.read.return_value = b'{}'
        response.__enter__ = Mock(return_value=response)
        response.__exit__ = Mock(return_value=False)
        opener = Mock()
        opener.open.return_value = response
        with patch('server.world_data.network.urllib.request.build_opener', return_value=opener) as build:
            with patch.dict('os.environ', {'BSC_WORLD_PROXY_MODE': 'direct'}):
                self.assertEqual(request('https://example.org').status, 200)
                handler = build.call_args.args[0]
                self.assertEqual(handler.proxies, {})
                self.assertNotIn('context', opener.open.call_args.kwargs)
            with patch.dict('os.environ', {'BSC_WORLD_PROXY_MODE': 'system'}):
                request('https://example.org')
                build.assert_called_with()
            with patch.dict('os.environ', {'BSC_WORLD_PROXY_MODE': 'typo'}):
                with self.assertRaises(ValueError): request('https://example.org')


class GridTests(unittest.TestCase):
    def test_boundaries(self):
        self.assertEqual(Block.at(180, 0), Block.at(-180, 0))
        self.assertEqual(Block.at(-540, 0), Block.at(-180, 0))
        self.assertEqual(Block.at('121.45', '31.20').bbox, [121.4, 31.2, 121.5, 31.3])
        self.assertEqual(Block.at('-0.05', '-0.05').bbox, [-0.1, -0.1, 0, 0])
        self.assertEqual(len(Block.at(0, 0).query_boxes()), 144)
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
        self.assertIn('[timeout:60][maxsize:67108864]', q)
        self.assertIn('relation.local["type"="multipolygon"]', q)
        self.assertNotIn('nwr[', q)
        spatial = 'nwr(0.00000000,1.00000000,2.00000000,3.00000000)->.local;'
        self.assertIn(spatial, q)
        self.assertLess(q.index(spatial), q.index('nw.local['))
        self.assertEqual(q.count('0.00000000,1.00000000,2.00000000,3.00000000'), 1)
        self.assertIn('[~"^(building|highway|railway|landuse|natural|waterway|man_made|power|pipeline|amenity)$"~".*"]', q)
        self.assertNotIn('[date:', query_for((0, 1, 2, 3)))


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
        progress = Mock()
        pipeline.acquire(block, progress)
        progress.assert_any_call('osm', 1, 144)
        progress.assert_any_call('osm', 144, 144)
        progress.assert_any_call('normalizing', 0, 1)
        self.assertEqual(fake.query.call_count, 145)  # 144 successful + one failure
        self.assertEqual(self.store.staged(block.id), {})
        heights.assert_called_once()
        cover.assert_called_once()
        self.assertIn('[date:', fake.query.call_args.args[0])

    def test_large_query_subdivides_and_discards_partial_response(self):
        block = Block.at(0, 0)
        response = ({'elements': [], 'osm3s': {'timestamp_osm_base': '2026-01-01T00:00:00Z'}}, {})
        fake = Mock()
        fake.query.side_effect = [QueryTooLarge('timed out')] + [response] * 147
        pipeline = Pipeline(self.store, fake, 'test', Mock(return_value={'values_m': [1]}),
                            Mock(return_value={'has_water': False}))
        result = pipeline.acquire(block)
        self.assertEqual(len(result['snapshot']['osm']['sources']), 147)
        self.assertEqual(fake.query.call_count, 148)
        self.assertEqual(self.store.staged(block.id), {})

    def test_subdivision_is_bounded_and_pending_work_persists(self):
        fake = Mock()
        fake.query.side_effect = QueryTooLarge('timed out')
        block = Block.at(0, 0)
        pipeline = Pipeline(self.store, fake, 'test', Mock(return_value={'values_m': [1]}),
                            Mock(return_value={'has_water': False}))
        with self.assertRaisesRegex(ValueError, 'subdivision budget'):
            pipeline.acquire(block)
        self.assertEqual(fake.query.call_count, 3)
        stage = self.store.staged(block.id)
        self.assertEqual(stage['pending'][0][4], 2)
        self.assertEqual(stage['responses'], [])
        self.assertIsNone(self.store.get(block.id))

    def test_spatial_query_resumes_legacy_stage_at_subdivision_limit(self):
        block = Block.at(0, 0)
        timestamp = '2026-01-01T00:00:00Z'
        response = {'elements': [], 'osm3s': {'timestamp_osm_base': timestamp}}
        self.store.stage(block.id, {
            'version': 1, 'timestamp': timestamp,
            'terrain_sampling_version': TERRAIN_VERSION,
            'terrain': {'values_m': [1]}, 'landcover': {'has_water': False},
            'responses': [[response, {'query': 'legacy tagged query'}]],
            'pending': [[0, 0, 0.002, 0.002, 2]],
        })
        fake = Mock()
        fake.query.return_value = (response, {'query': 'spatial query'})
        heights, cover = Mock(), Mock()
        result = Pipeline(self.store, fake, 'test', heights, cover).acquire(block)
        heights.assert_not_called()
        cover.assert_not_called()
        fake.query.assert_called_once_with(query_for((0, 0, 0.002, 0.002), timestamp))
        sources = result['snapshot']['osm']['sources']
        self.assertEqual([source['query'] for source in sources],
                         ['legacy tagged query', 'spatial query'])
        self.assertEqual(self.store.staged(block.id), {})

    def test_legacy_staged_terrain_is_replaced_without_refreshing_osm(self):
        block = Block.at(0, 0)
        timestamp = '2026-01-01T00:00:00Z'
        self.store.stage(block.id, {
            'version': 1, 'timestamp': timestamp, 'pending': [],
            'responses': [[{'elements': []}, {'timestamp': timestamp}]],
            'terrain': {'values_m': [999]}, 'landcover': {'has_water': False},
        })
        heights = Mock(return_value={'values_m': [1], 'sampling_version': TERRAIN_VERSION})
        network, cover = Mock(), Mock()
        result = Pipeline(self.store, network, 'test', heights, cover).acquire(block)
        heights.assert_called_once()
        network.query.assert_not_called()
        cover.assert_not_called()
        self.assertEqual(result['snapshot']['terrain']['values_m'], [1])
        self.assertEqual(result['snapshot']['generator_version'], 'geographic-input-v2')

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
        self.assertEqual(fake.query.call_count, 144)
        result = self.store.get(block.id)
        self.assertFalse(result['snapshot']['playable'])
        self.assertEqual(result['snapshot']['generation_issues'], ['water_solver_not_implemented'])
        progress = Mock()
        result = pipeline.acquire(block, progress)
        self.assertFalse(result['snapshot']['playable'])
        self.assertEqual(result['snapshot']['generation_issues'], ['water_solver_not_implemented'])
        height_loader.assert_called_once()
        self.assertEqual(fake.query.call_count, 144)
        progress.assert_not_called()  # Locked snapshot bypasses all acquisition stages.


class GeometryTests(unittest.TestCase):
    def way(self):
        return {'type': 'way', 'id': 1, 'tags': {'building': 'yes'},
                'geometry': [{'lon': x, 'lat': y} for x, y in [(0.001,0.001),(0.002,0.001),(0.002,0.002),(0.001,0.002),(0.001,0.001)]]}

    def test_playable_feature_filter_keeps_ruins_water_and_paved_road_lines(self):
        ruin = {'properties': {'resource': 'ruin'}}
        water = {'properties': {'natural': 'water'}}
        road = {'properties': {'highway': 'residential', 'name': 'x', 'surface': 'asphalt'},
                'geometry': {'type': 'LineString', 'coordinates': [(0, 0), (1, 1)]}}
        footway = {'properties': {'highway': 'footway'},
                   'geometry': {'type': 'LineString', 'coordinates': [(0, 0), (1, 1)]}}
        signal = {'properties': {'highway': 'traffic_signals'},
                  'geometry': {'type': 'Point', 'coordinates': (0, 0)}}
        roadway = retain_playable_features([ruin, water, road, footway, signal])
        self.assertEqual(roadway[:2], [ruin, water])
        self.assertEqual(len(roadway), 3, 'footways and signal points are dropped')
        self.assertEqual(roadway[2]['properties'], {'highway': 'residential'}, 'a road keeps only its class')
        self.assertEqual(roadway[2]['geometry'], road['geometry'])


        block = Block.at(0, 0)
        response = ({'elements': [self.way()]}, {})
        result = normalize(block, [response, response])
        self.assertEqual(len(result['features']), 1)
        ruin = result['features'][0]
        self.assertEqual(ruin['id'], 'way/1')
        self.assertEqual(ruin['geometry'], {'type': 'Point', 'coordinates': (0.001, 0.001)})
        self.assertEqual(ruin['properties']['scrap'], 2)
        self.assertEqual(result['resources']['building_count'], 1)
        self.assertEqual(result['resources']['steel_total'], 2)
        self.assertEqual(normalize(block, [({'elements': []}, {})])['resources']['steel_total'], 0)

    def test_ruin_footprint_is_visual_extent_beside_the_owned_point(self):
        from server.world_data.osm import building_footprint, building_height
        way = self.way()
        way['tags'] = {'building': 'apartments', 'building:levels': '5'}
        ruin = normalize(Block.at(0, 0), [({'elements': [way]}, {})])['features'][0]
        # Ownership point and yield are unchanged; the rectangle only feeds client dressing.
        self.assertEqual(ruin['geometry'], {'type': 'Point', 'coordinates': (0.001, 0.001)})
        footprint = ruin['properties']['ruin_footprint']
        self.assertEqual(footprint['center'], [0.0015, 0.0015])
        self.assertAlmostEqual(footprint['length_m'], 111.3, delta=0.5)
        self.assertAlmostEqual(footprint['width_m'], 111.3, delta=0.5)
        self.assertEqual(ruin['properties']['ruin_height_m'], 15.0)
        # A rotated 40 x 10 m slab keeps its long axis; collinear nodes have no footprint.
        kx = 6378137.0 * math.radians(1.0)
        a = math.radians(30)
        corners = [(0, 0), (40, 0), (40, 10), (0, 10)]
        points = [((x*math.cos(a) - y*math.sin(a))/kx, (x*math.sin(a) + y*math.cos(a))/kx) for x, y in corners]
        rotated = building_footprint(points + points[:1])
        self.assertAlmostEqual(rotated['length_m'], 40, delta=0.05)
        self.assertAlmostEqual(rotated['width_m'], 10, delta=0.05)
        self.assertAlmostEqual(rotated['angle_deg'], 30, delta=0.2)
        self.assertIsNone(building_footprint([(0, 0), (0.001, 0), (0.002, 0)]))
        self.assertEqual(building_height({'height': '12 m'}), 12.0)
        self.assertEqual(building_height({'height': "30'"}), 9.1)
        self.assertIsNone(building_height({'building': 'yes', 'height': 'tall'}))

    def test_building_point_is_not_a_footprint(self):
        point = {'type': 'node', 'id': 42, 'lon': 0.01, 'lat': 0.01,
                 'tags': {'building': 'yes'}}
        result = normalize(Block.at(0, 0), [({'elements': [point]}, {})])
        self.assertEqual(result['features'], [])
        self.assertEqual(result['resources']['building_count'], 0)
        self.assertEqual(result['resources']['steel_total'], 0)

    def test_invalid_and_changed_geometry(self):
        way = self.way()
        changed = {**way, 'version': 2}
        with self.assertRaises(ValueError):
            normalize(Block.at(0,0), [({'elements':[way]},{}), ({'elements':[changed]}, {})])
        way['geometry'].pop()
        self.assertEqual(normalize(Block.at(0,0), [({'elements':[way]}, {})])['resources']['building_count'], 1)
        way['geometry'] = []
        with self.assertRaises(ValueError): normalize(Block.at(0,0), [({'elements':[way]}, {})])

    def test_building_relations_do_not_require_member_positions(self):
        relation = {'type': 'relation', 'id': 1820536,
                    'tags': {'building': 'school', 'building:part': 'yes', 'type': 'multipolygon'},
                    'members': [{'type': 'way', 'ref': 10, 'role': 'inner',
                                 'geometry': [{'lon': 0.01, 'lat': 0.01}]},
                                {'type': 'way', 'ref': 11, 'role': 'inner',
                                 'geometry': [{'lon': 0.06, 'lat': 0.01}]}]}
        block = Block.at(0.01, 0.01)
        for members in (relation['members'], [],
                        [{'type': 'relation', 'ref': 1820536, 'role': 'outer'}],
                        [{'type': 'node', 'ref': 999, 'role': 'label'}]):
            relation['members'] = members
            result = normalize(block, [({'elements': [relation, self.way()]}, {})])
            self.assertEqual(result['resources']['building_count'], 1)
            self.assertEqual(result['resources']['steel_total'], 2)

    def test_closed_relation_members_can_share_an_edge_and_start_node(self):
        rings = [[(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)],
                 [(0, 0), (1, 0), (1, -1), (0, -1), (0, 0)]]
        relation = {'type': 'relation', 'id': 1,
                    'tags': {'type': 'multipolygon', 'building': 'yes'},
                    'members': [{'type': 'way', 'ref': index, 'role': 'outer',
                                 'geometry': [{'lon': x, 'lat': y} for x, y in points]}
                                for index, points in enumerate(rings)]}
        shape = geometry_for(relation)
        self.assertTrue(shape.is_valid)
        self.assertEqual(shape.area, 2)

    def test_closed_and_fragmented_relation_rings(self):
        rings = [[(0, 0), (0, 1), (1, 1), (1, 0), (0, 0)],
                 [(2, 0), (3, 0), (3, 1)], [(3, 1), (2, 1), (2, 0)]]
        relation = {'type': 'relation', 'id': 1, 'tags': {'type': 'multipolygon'},
                    'members': [{'type': 'way', 'ref': index, 'role': 'outer',
                                 'geometry': [{'lon': x, 'lat': y} for x, y in points]}
                                for index, points in enumerate(rings)]}
        self.assertEqual(geometry_for(relation).area, 2)
        relation['members'].pop()
        with self.assertRaisesRegex(ValueError, 'Incomplete multipolygon'):
            geometry_for(relation)

    def test_self_intersecting_closed_relation_ring_is_not_repaired(self):
        points = [(0, 0), (2, 2), (0, 2), (2, 0), (0, 0)]
        relation = {'type': 'relation', 'id': 1, 'tags': {'type': 'multipolygon'},
                    'members': [{'type': 'way', 'ref': 1, 'role': 'outer',
                                 'geometry': [{'lon': x, 'lat': y} for x, y in points]}]}
        with self.assertRaisesRegex(ValueError, 'Invalid multipolygon ring'):
            geometry_for(relation)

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

    def test_copernicus_missing_tile_fails_without_fallback(self):
        downloader = Mock(return_value=Response(404, {}, b''))
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(ValueError):
                terrain(Block.at(121.47, 31.23), 'test', side=9, downloader=downloader, directory=directory)
        self.assertEqual(downloader.call_count, 1)
        self.assertIn('copernicus-dem-30m', downloader.call_args.args[0])


if __name__ == '__main__': unittest.main()
