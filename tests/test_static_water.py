import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
import numpy as np
from shapely.geometry import LineString, box, mapping
from server.world_data.static_water import solve_static, VERSION, component_members, OCEAN_SOURCE_ID
from server.world_data.store import Store, canonical
from server.world_data.pipeline import Pipeline
from server.world_data.grid import Block
from test_water import envelope, lake
from test_coastline import coast, island
from server.world_data.water_anchors import published_anchors
from server.world_data.water import Heights


def river_transition_fixture():
    # A mapped river area keeps the Dirichlet edge transition; only OSM river
    # centrelines are fitted with a bank profile.
    feature = {'id':'way/channel','properties':{'natural':'water','water':'river'},
               'geometry':mapping(box(.049,0,.051,.1))}
    base = envelope(features=[feature])
    north = f'node/{round(180.05*12000)}/{round(90.1*12000)}'
    south = f'node/{round(180.05*12000)}/{round(90*12000)}'
    anchors = {north:{'surface_m':10.,'policy':VERSION},
               south:{'surface_m':20.,'policy':VERSION},
               'osm/way/channel':{'surface_m':10.,'policy':VERSION}}
    return base, anchors


def river_line(start=(.05,0), end=(.05,.1)):
    return {'id':'way/river','properties':{'waterway':'river'},
            'geometry':mapping(LineString([start,end]))}


class StaticWaterTests(unittest.TestCase):
    def test_explicit_mode_resolves_unknown_water_and_classification(self):
        base=envelope(features=[lake(water='unknown',intermittent='yes')],classes=[10,10,10,10,80,10,10,10,10])
        solution,anchors=solve_static([base],base['snapshot']['block_id'])
        self.assertTrue(solution['ready'],solution['issues'])
        self.assertEqual(solution['solver_version'],VERSION)
        self.assertTrue(anchors)
        self.assertTrue(any(a['rule']=='static_wet_season' for a in solution['assumptions']))
        self.assertLess(solution['grid']['signed_distance_m'][300*601+300],0)
        self.assertEqual(canonical(solution),canonical(solve_static([base],base['snapshot']['block_id'])[0]))

    def test_tiny_pond_has_negative_nodes(self):
        base=envelope(features=[lake(bounds=(.012001,.012001,.012003,.012003))])
        result,_=solve_static([base],base['snapshot']['block_id'])
        self.assertTrue(result['ready'])
        self.assertTrue(any(v<0 for v in result['grid']['signed_distance_m']))

    def test_boundary_water_samples_stay_inside_dem_at_real_latitudes(self):
        # Projected straight shore segments bow outside geographic block edges
        # when converted back to longitude/latitude, especially away from 0 N.
        for west, south in ((116.0, 40.0), (151.0, -34.0), (20.0, 70.0)):
            bounds = (west, south, west + .1, south + .1)
            for source in ('osm', 'landcover'):
                with self.subTest(bounds=bounds, source=source):
                    base = envelope(bounds,
                                    features=[lake(bounds=bounds)] if source == 'osm' else [],
                                    classes=[80]*9 if source == 'landcover' else None)
                    result, anchors = solve_static([base], base['snapshot']['block_id'])
                    self.assertTrue(result['ready'], result['issues'])
                    self.assertEqual(len(result['profiles']), 1)
                    self.assertEqual(result['profiles'][0]['surface_m'], 10.0)
                    self.assertEqual(result['profiles'][0]['shore_range_m'], [10.0, 10.0])
                    self.assertTrue(anchors)
                    self.assertTrue(all(v < 0 for v in result['grid']['signed_distance_m']))

    def test_neighbor_boundary_levels_reuse_anchors(self):
        left=envelope(features=[lake(bounds=(.04,.02,.1,.08))])
        right=envelope((.1,0,.2,.1),features=[lake(bounds=(.1,.02,.16,.08))],heights=[30]*9)
        first,anchors=solve_static([left],left['snapshot']['block_id'])
        second,_=solve_static([right],right['snapshot']['block_id'],anchors)
        self.assertTrue(first['ready'])
        self.assertTrue(second['ready'])
        self.assertEqual(first['profiles'][0]['surface_m'],second['profiles'][0]['surface_m'])
        a=np.array(first['grid']['signed_distance_m']).reshape(601,601)[:,-1]
        b=np.array(second['grid']['signed_distance_m']).reshape(601,601)[:,0]
        np.testing.assert_array_equal(a<0,b<0)
        wet=(a<0)&(b<0)
        np.testing.assert_array_equal(a[wet],b[wet])

    def test_conflicting_locked_levels_are_not_overwritten(self):
        base=envelope(features=[lake('way/1'),lake('way/2')])
        saved={'osm/way/1':{'surface_m':10,'policy':VERSION},
               'osm/way/2':{'surface_m':15,'policy':VERSION}}
        result,_=solve_static([base],base['snapshot']['block_id'],saved)
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'],'static_shared_level_conflict')

    def test_river_conflict_preserves_boundary_pins_and_historical_references(self):
        base, saved = river_transition_fixture()
        before = canonical(saved)
        result, anchors = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual(result['profiles'][0]['kind'], 'static_transition')
        self.assertNotIn('surface_m', result['profiles'][0])
        self.assertEqual(result['anchor_policy'], 'pointwise-static-water-v1')
        self.assertEqual(published_anchors(result), anchors)
        self.assertEqual(canonical(saved), before)
        self.assertTrue(all(anchors[k] == v for k,v in saved.items()))
        grid = np.array(result['grid']['surface_m']).reshape(601,601)
        self.assertEqual(grid[0,300], 10.)
        self.assertEqual(grid[-1,300], 20.)
        self.assertAlmostEqual(grid[300,300], 15., places=3)
        self.assertTrue(np.all(np.diff(grid[:,300]) >= 0))
        self.assertEqual(canonical(result), canonical(solve_static([base], base['snapshot']['block_id'], saved)[0]))

    def test_transition_boundary_field_does_not_rewrite_historical_osm_reference(self):
        base, saved = river_transition_fixture()
        saved['osm/way/channel']['surface_m'] = 30.
        result, anchors = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual(result['profiles'][0]['surface_range_m'], [10.,20.])
        self.assertEqual(anchors['osm/way/channel'], saved['osm/way/channel'])
        self.assertEqual(published_anchors(result), anchors)

    def test_transition_group_budget_remains_bounded(self):
        base, saved = river_transition_fixture()
        with patch('server.world_data.static_water.MAX_STATIC_TRANSITIONS',0):
            result, _ = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'], 'static_transition_group_budget')

    def test_river_osm_conflict_without_actual_boundary_pins_still_refuses(self):
        base, _ = river_transition_fixture()
        second = dict(base['snapshot']['osm']['features'][0], id='way/second')
        base['snapshot']['osm']['features'].append(second)
        saved = {'osm/way/channel':{'surface_m':10.,'policy':VERSION},
                 'osm/way/second':{'surface_m':20.,'policy':VERSION}}
        result, _ = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'], 'static_shared_level_conflict')

    def test_transition_budget_failure_does_not_commit_partial_anchors(self):
        base, saved = river_transition_fixture()
        with tempfile.TemporaryDirectory() as directory:
            store = Store(Path(directory)/'world.db')
            store.commit(base['snapshot'])
            with store.connect() as db:
                db.executemany('INSERT INTO game_water_anchors VALUES (?,?)',
                               [(key,canonical(value)) for key,value in saved.items()])
            with patch('server.world_data.static_transition.MAX_NODES',1):
                result = Pipeline(store, Mock(), 'test').solve_water(Block.at(0,0), mode='game-static')
            self.assertFalse(result['solution']['ready'])
            self.assertEqual(result['solution']['issues'][0]['code'], 'static_transition_failed')
            self.assertEqual(store.game_water_anchors(), saved)

    def test_dense_split_stream_keeps_all_1269_source_ids(self):
        # Real urban blocks have many separately tagged segments of the same
        # network. Exceed the former 512-id limit without dropping any segment.
        count = 1269
        points = np.linspace(.01, .09, count + 1)
        features = [{'id': f'way/{i}', 'properties': {'waterway': 'stream'},
                     'geometry': mapping(LineString([(points[i], .05), (points[i+1], .05)]))}
                    for i in range(count)]
        base = envelope(features=features)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual({key for p in result['profiles'] for key in p['source_ids']},
                         {f['id'] for f in features})
        self.assertTrue(all('osm/' + f['id'] in anchors for f in features))
        self.assertLess(result['grid']['signed_distance_m'][300*601+300], 0)

    def test_river_centreline_follows_bank_terrain_downhill(self):
        # North bank 30 m, south bank 10 m: one flat level would float or cut 10 m.
        base = envelope(features=[river_line()], heights=[30.]*3+[20.]*3+[10.]*3)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        profile = result['profiles'][0]
        self.assertEqual(profile['kind'], 'flowing')
        self.assertNotIn('surface_m', profile)
        self.assertEqual(published_anchors(result), anchors)
        for reach in profile['reaches']:
            self.assertTrue(np.all(np.diff(reach['levels_m']) <= 0))
        grid = {k: np.array(result['grid'][k]).reshape(601,601)
                for k in ('surface_m','signed_distance_m','ground_offset_m')}
        column = grid['surface_m'][5:-5,300]
        self.assertTrue(np.all(np.diff(column) <= 1e-6))
        self.assertGreater(column[0]-column[-1], 15)
        # The surface tracks the source banks along the whole channel.
        source = np.linspace(30, 10, 601)[5:-5]
        self.assertLess(np.max(np.abs(column-source)), 1.5)
        self.assertEqual(canonical(result), canonical(solve_static([base], base['snapshot']['block_id'])[0]))

    def test_banks_meet_water_without_floating_edge_or_cliff(self):
        base = envelope(features=[river_line()], heights=[30.]*3+[20.]*3+[10.]*3)
        result, _ = solve_static([base], base['snapshot']['block_id'])
        grid = {k: np.array(result['grid'][k]).reshape(601,601)
                for k in ('surface_m','signed_distance_m','ground_offset_m')}
        source = np.repeat(np.interp(np.arange(601), [0,300,600], [30,20,10])[:,None], 601, axis=1)
        ground = source + grid['ground_offset_m']
        wet = grid['signed_distance_m'] < 0
        rows = slice(10, -10)
        edge = ~wet & (np.roll(wet,1,axis=1) | np.roll(wet,-1,axis=1))
        # Dry ground beside the channel is never below the water it holds.
        self.assertTrue(np.all((ground >= grid['surface_m']-1e-3)[rows][edge[rows]]))
        # Wet ground lies below the surface, and the bed is at most the game depth.
        self.assertTrue(np.all((ground <= grid['surface_m'])[rows][wet[rows]]))
        self.assertTrue(np.all((grid['surface_m']-ground <= 2.0+1e-3)[rows][wet[rows]]))
        # No adjustment survives beyond the published bank radius.
        far = grid['signed_distance_m'] >= result['policy']['bank_radius_m']
        self.assertTrue(np.all(grid['ground_offset_m'][far] == 0))

    def test_cut_valley_wall_is_a_continuous_slope_not_a_cliff(self):
        # A narrow channel in a 100 m deep, 1:1 valley: the old fixed band cut
        # the wall to the berm and left a 100 m step where the band ended.
        columns = 601
        valley = np.minimum(np.abs(np.arange(columns)-300)*(6378137*np.radians(.1)/600), 100.)+10
        heights = np.tile(np.interp(np.linspace(0, columns-1, 3), np.arange(columns), valley), 3).tolist()
        base = envelope(features=[river_line()], heights=heights)
        result, _ = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        g = result['grid']
        wet = np.array(g['signed_distance_m']).reshape(601,601) < 0
        side = np.array(Heights([base]).at(*np.meshgrid(np.linspace(0,.1,601), np.linspace(.1,0,601)))).reshape(601,601)
        ground = side + np.array(g['ground_offset_m']).reshape(601,601)
        spacing = np.array([6378137*np.radians(.1)/600, 6378137*np.radians(.1)/600])
        slopes = [np.abs(np.diff(ground, axis=a))[(~wet[1:]&~wet[:-1]) if a == 0 else (~wet[:,1:]&~wet[:,:-1])]/spacing[a]
                  for a in (0, 1)]
        source_slopes = [np.abs(np.diff(side, axis=a)).max()/spacing[a] for a in (0, 1)]
        limit = max(result['policy']['cut_slope'], result['policy']['fill_slope'], *source_slopes)
        self.assertLessEqual(max(s.max() for s in slopes), limit*1.1)

    def test_neighbor_river_edges_share_levels_and_ground(self):
        lower = envelope(features=[river_line()], heights=[30.]*3+[20.]*3+[10.]*3)
        upper = envelope((0,.1,.1,.2), features=[river_line((.05,.1),(.05,.2))],
                         heights=[50.]*3+[40.]*3+[30.]*3)
        first, anchors = solve_static([lower], lower['snapshot']['block_id'])
        second, _ = solve_static([upper], upper['snapshot']['block_id'], anchors)
        self.assertTrue(first['ready'], first['issues'])
        self.assertTrue(second['ready'], second['issues'])
        a = np.array(first['grid']['surface_m']).reshape(601,601)[0,:]
        b = np.array(second['grid']['surface_m']).reshape(601,601)[-1,:]
        wet = np.array(first['grid']['signed_distance_m']).reshape(601,601)[0,:] < 0
        np.testing.assert_array_equal(a[wet], b[wet])

    def test_locked_river_edge_is_matched_and_fades_with_bounded_gradient(self):
        # A steep neighbour fitted from its own context ends 18 m lower at the edge.
        base = envelope(features=[river_line()], heights=[30.]*3+[20.]*3+[10.]*3)
        south = f'node/{round(180.05*12000)}/{round(90*12000)}'
        saved = {south:{'surface_m':-8.,'policy':VERSION}}
        result, anchors = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertTrue(result['ready'], result['issues'])
        profile = result['profiles'][0]
        self.assertAlmostEqual(profile['maximum_pin_correction_m'], 18., delta=1.)
        self.assertEqual(anchors[south], saved[south])
        column = np.array(result['grid']['surface_m']).reshape(601,601)[:,300]
        self.assertEqual(column[-1], -8.)
        spacing = 6378137*np.radians(.1)/600
        self.assertLess(np.max(np.abs(np.diff(column)))/spacing, .05+.04)
        # Far upstream of the faded correction the bank profile is untouched.
        self.assertLess(abs(column[0]-30.), 1.5)

    def test_inconsistent_locked_river_edge_is_reported_not_diked(self):
        # Flat 10 m banks cannot hold a locked 70 m neighbour edge.
        base = envelope(features=[river_line()])
        south = f'node/{round(180.05*12000)}/{round(90*12000)}'
        saved = {south:{'surface_m':70.,'policy':VERSION}}
        result, _ = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'], 'river_boundary_level_mismatch')

    def test_pond_on_a_river_stays_level_while_the_river_falls(self):
        # One small pond must not flatten a whole sloping river network.
        pond = lake(bounds=(.045,.045,.055,.055))
        base = envelope(features=[river_line(), pond], heights=[30.]*3+[20.]*3+[10.]*3)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        profile = result['profiles'][0]
        self.assertEqual(profile['kind'], 'flowing')
        self.assertEqual(sorted(profile['source_ids']), ['way/1','way/river'])
        surface = np.array(result['grid']['surface_m']).reshape(601,601)
        level = profile['still_levels']['way/1']
        self.assertTrue(np.all(surface[275:325,275:325] == level))
        self.assertEqual(anchors['osm/way/1']['surface_m'], level)
        self.assertGreater(surface[20,300]-surface[-20,300], 15)
        self.assertEqual(published_anchors(result), anchors)

    def test_river_into_sea_keeps_zero_sea_and_upstream_profile(self):
        # Land west of the coast rises northward; the river reaches the sea at y=.05.
        coastline = coast([(.06,0),(.06,.1)])
        river = river_line((.03,.1),(.03,.05))
        river['geometry'] = mapping(LineString([(.03,.1),(.03,.05),(.07,.05)]))
        base = envelope(features=[coastline, river], heights=[30.]*3+[2.]*3+[2.]*3)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        profile = next(p for p in result['profiles'] if p.get('water_kind') == 'ocean_connected')
        self.assertEqual(profile['kind'], 'flowing')
        self.assertEqual(anchors[OCEAN_SOURCE_ID], {'surface_m':0.0,'policy':VERSION})
        surface = np.array(result['grid']['surface_m']).reshape(601,601)
        self.assertEqual(surface[300,500], 0.0)
        # Upstream is not pressed down to the sea datum.
        self.assertGreater(surface[30,180], 20)

    def test_previous_solver_anchors_are_ignored_for_republish(self):
        base = envelope(features=[lake()])
        saved = {'osm/way/1':{'surface_m':900,'policy':'game-static-water-v1'}}
        result, anchors = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual(result['profiles'][0]['surface_m'], 10.0)
        self.assertEqual(anchors['osm/way/1']['policy'], VERSION)
        self.assertTrue(any(a['rule'] == 'stale_anchor_policy_ignored' for a in result['assumptions']))

    def test_component_spatial_index_matches_exact_all_pairs(self):
        sources = {f'way/{i}': box(i, 0, i+.8, 1) for i in range(1269)}
        # Include a pure boundary touch, a hole and an empty landcover-only group.
        sources['holed'] = box(-10, -10, -1, -1).difference(box(-8, -8, -3, -3))
        components = [box(0, 0, 1, 1), box(600.8, 0, 601, 1),
                      box(-7, -7, -4, -4), box(3000, 0, 3001, 1)]
        expected = [sorted(key for key, body in sources.items() if body.intersects(c))
                    for c in components]
        self.assertEqual(component_members(sources, components), expected)
        self.assertEqual(component_members({}, components), [[], [], [], []])

    def test_feature_and_geometry_limits_remain_fail_closed(self):
        base = envelope(features=[lake('way/1'), lake('way/2')])
        for constant, limit, error in [
            ('MAX_STATIC_FEATURES', 1, r'feature budget exceeded: 2 > 1'),
            ('MAX_STATIC_INPUT_COORDINATES', 4, r'input coordinate budget exceeded: 5 > 4'),
            ('MAX_STATIC_SOURCE_COORDINATES', 4, r'source coordinate budget exceeded: 5 > 4'),
        ]:
            with self.subTest(constant=constant), patch('server.world_data.static_water.' + constant, limit):
                with self.assertRaisesRegex(ValueError, error):
                    solve_static([base], base['snapshot']['block_id'])

    def test_polygon_tagged_as_coast_is_rejected(self):
        feature=lake()
        feature['properties']['natural']='coastline'
        base=envelope(features=[feature])
        result,_=solve_static([base],base['snapshot']['block_id'])
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'],'static_coastline_invalid_topology')

    def test_ocean_uses_zero_game_datum_not_coastal_dem(self):
        base = envelope(features=[coast([(.05,0),(.05,.1)])], heights=[75]*9)
        before = canonical(base)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual(result['profiles'][0]['water_kind'], 'ocean_connected')
        self.assertEqual(result['profiles'][0]['surface_m'], 0)
        self.assertEqual(anchors[OCEAN_SOURCE_ID], {'surface_m':0, 'policy':VERSION})
        self.assertLess(result['grid']['signed_distance_m'][300*601+450], 0)
        self.assertGreater(result['grid']['signed_distance_m'][300*601+150], 0)
        self.assertEqual(canonical(base), before)
        self.assertEqual(canonical(result), canonical(solve_static([base], base['snapshot']['block_id'])[0]))

    def test_island_survives_coarse_coastal_cover_and_keeps_inland_lake(self):
        base = envelope(features=[island(), lake(bounds=(.045,.045,.055,.055))], classes=[80]*9)
        result, _ = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        grid = result['grid']
        self.assertLess(grid['signed_distance_m'][60*601+60], 0)  # sea
        self.assertGreater(grid['signed_distance_m'][300*601+240], 0)  # island, x=.04
        self.assertLess(grid['signed_distance_m'][300*601+300], 0)  # explicit inland lake
        self.assertEqual(grid['surface_m'][60*601+60], 0)
        self.assertEqual(grid['surface_m'][300*601+300], 10)

    def test_land_only_coast_does_not_force_inland_cover_to_sea_level(self):
        base = envelope(features=[coast([(0,.1),(0,0)])],
                        classes=[10,10,10,10,80,10,10,10,10], heights=[-12]*9)
        result, anchors = solve_static([base], base['snapshot']['block_id'])
        self.assertTrue(result['ready'], result['issues'])
        self.assertNotIn(OCEAN_SOURCE_ID, anchors)
        self.assertEqual(result['profiles'][0]['surface_m'], -12)

    def test_ocean_neighbors_share_zero_level_and_wet_boundary(self):
        lower = envelope(features=[coast([(.05,0),(.05,.1)])])
        upper = envelope((0,.1,.1,.2), features=[coast([(.05,.1),(.05,.2)])], heights=[80]*9)
        first, anchors = solve_static([lower], lower['snapshot']['block_id'])
        second, _ = solve_static([upper], upper['snapshot']['block_id'], anchors)
        self.assertTrue(first['ready'], first['issues'])
        self.assertTrue(second['ready'], second['issues'])
        for field in ('signed_distance_m','surface_m','depth_m'):
            a = np.array(first['grid'][field]).reshape(601,601)[0,:]
            b = np.array(second['grid'][field]).reshape(601,601)[-1,:]
            wet = np.array(first['grid']['signed_distance_m']).reshape(601,601)[0,:] < 0
            if field == 'signed_distance_m':
                np.testing.assert_array_equal(a < 0, b < 0)
            np.testing.assert_array_equal(a[wet], b[wet])

    def test_ocean_cannot_override_locked_nonzero_water_levels(self):
        base = envelope(features=[coast([(.05,0),(.05,.1)]), lake(bounds=(.06,.04,.08,.06))])
        saved = {'osm/way/1': {'surface_m':12,'policy':VERSION}}
        before = canonical(saved)
        result, _ = solve_static([base], base['snapshot']['block_id'], saved)
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'], 'static_ocean_level_conflict')
        self.assertEqual(result['issues'][0]['levels_m'], [0,12])
        self.assertEqual(canonical(saved), before)

    def test_bad_coast_does_not_commit_any_partial_water_anchors(self):
        with tempfile.TemporaryDirectory() as directory:
            store = Store(Path(directory)/'world.db')
            base = store.commit(envelope(features=[coast([(.05,.03),(.05,.1)]), lake()])['snapshot'])
            result = Pipeline(store, Mock(), 'test').solve_water(Block.at(0,0), mode='game-static')
            self.assertFalse(result['solution']['ready'])
            self.assertEqual(store.game_water_anchors(), {})
            self.assertIsNone(store.water_solution_for(base['snapshot']['block_id'], base['revision']))

    def test_mode_does_not_modify_base_or_strict_profiles_and_restores(self):
        with tempfile.TemporaryDirectory() as directory:
            store=Store(Path(directory)/'world.db')
            base=store.commit(envelope(features=[lake()])['snapshot'])
            store.consume(base['snapshot']['block_id'],25)
            before=store.get(base['snapshot']['block_id'])
            pipeline=Pipeline(store,Mock(),'test')
            block=Block.at(0,0)
            result=pipeline.solve_water(block,mode='game-static')
            self.assertTrue(result['solution']['ready'])
            self.assertEqual(store.get(block.id),before)
            self.assertEqual(store.water_profiles(),{})
            self.assertEqual(Store(store.path).get_water(result['revision']),result)
            self.assertEqual(pipeline.solve_water(block,mode='game-static'),result)
            with self.assertRaises(ValueError): pipeline.solve_water(block,mode='typo')
            key=next(iter(store.game_water_anchors()))
            with self.assertRaisesRegex(ValueError,'anchor conflict'):
                store.commit_static_water(result['solution'],{key:{'surface_m':900,'policy':VERSION}})
            self.assertNotEqual(store.game_water_anchors()[key]['surface_m'],900)


if __name__=='__main__': unittest.main()
