import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock
import numpy as np
from server.world_data.static_water import solve_static, VERSION
from server.world_data.store import Store, canonical
from server.world_data.pipeline import Pipeline
from server.world_data.grid import Block
from test_water import envelope, lake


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
            bounds = (west, south, west + .05, south + .05)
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
        left=envelope(features=[lake(bounds=(.02,.01,.05,.04))])
        right=envelope((.05,0,.1,.05),features=[lake(bounds=(.05,.01,.08,.04))],heights=[30]*9)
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

    def test_coast_does_not_become_inland_game_water(self):
        feature=lake()
        feature['properties']['natural']='coastline'
        base=envelope(features=[feature])
        result,_=solve_static([base],base['snapshot']['block_id'])
        self.assertFalse(result['ready'])
        self.assertEqual(result['issues'][0]['code'],'static_coastline_requires_explicit_ocean_region')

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
