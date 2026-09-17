import copy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock
import numpy as np
from shapely.geometry import Polygon, LineString, mapping
from server.world_data.store import Store, canonical
from server.world_data.water import solve, digest
from server.world_data.pipeline import Pipeline
from server.world_data.grid import Block


def envelope(bbox=(0, 0, .05, .05), features=None, classes=None, heights=None):
    data = {'schema_version': 1, 'block_id': Block.at(bbox[0], bbox[1]).id, 'bbox': list(bbox),
            'terrain': {'width': 3, 'height': 3, 'values_m': heights or [10.0]*9},
            'landcover': {'width': 3, 'height': 3, 'classes': classes or [10]*9},
            'osm': {'features': features or []}, 'resources': {'steel_total': 100},
            'generation_issues': ['water_solver_not_implemented'], 'playable': False}
    return {'revision': digest(data), 'snapshot': data, 'steel_remaining': 100}


def lake(body_id='way/1', bounds=(.01, .01, .04, .04), **tags):
    w, s, e, n = bounds
    return {'id': body_id, 'properties': {'natural': 'water', 'water': 'lake', **tags},
            'geometry': mapping(Polygon([(w,s),(e,s),(e,n),(w,n),(w,s)]))}


class WaterTests(unittest.TestCase):
    def test_lake_flat_water_depth_and_determinism(self):
        base = envelope(features=[lake()])
        solution, profiles = solve([base], base['snapshot']['block_id'], side=21)
        self.assertTrue(solution['ready'], solution['issues'])
        self.assertEqual(profiles[0]['surface_m'], 10)
        self.assertEqual(profiles[0]['depth_m'], 2)
        self.assertLess(solution['grid']['signed_distance_m'][220], 0)
        self.assertEqual(canonical(solution), canonical(solve([base], base['snapshot']['block_id'], side=21)[0]))

    def test_clipped_water_waits_for_neighbor_then_reuses_shared_profile(self):
        left = envelope(features=[lake(bounds=(.02,.01,.05,.04))])
        right = envelope((.05,0,.1,.05), features=[lake(bounds=(.05,.01,.08,.04))])
        blocked, _ = solve([left], left['snapshot']['block_id'], side=21)
        self.assertIn('water_neighborhood_required', [i['code'] for i in blocked['issues']])
        solved, profiles = solve([left, right], left['snapshot']['block_id'], side=21)
        self.assertTrue(solved['ready'], solved['issues'])
        neighbor, new = solve([right], right['snapshot']['block_id'], {p['id']:p for p in profiles}, side=21)
        self.assertTrue(neighbor['ready'], neighbor['issues'])
        self.assertEqual(new, [])
        self.assertEqual(solved['profiles'], neighbor['profiles'])
        for key in ('surface_m', 'depth_m', 'signed_distance_m'):
            a = np.array(solved['grid'][key]).reshape(21,21)[:, -1]
            b = np.array(neighbor['grid'][key]).reshape(21,21)[:, 0]
            np.testing.assert_allclose(a, b, atol=1e-4)

    def test_water_unknown_coast_and_seasonal_are_blocked(self):
        for tags, code in [({'water':'river'}, 'river_axis_or_water_kind_required'),
                           ({'tidal':'yes'}, 'tidal_datum_required'),
                           ({'intermittent':'yes'}, 'seasonal_water_model_required')]:
            base = envelope(features=[lake(**tags)])
            result, _ = solve([base], base['snapshot']['block_id'], side=21)
            self.assertFalse(result['ready'])
            self.assertIn(code, [i['code'] for i in result['issues']])
        coast = {'id':'way/2','properties':{'natural':'coastline'},
                 'geometry':mapping(LineString([(.01,.01),(.04,.04)]))}
        base = envelope(features=[coast])
        result, _ = solve([base], base['snapshot']['block_id'], side=21)
        self.assertIn('coastline_datum_and_topology_required', [i['code'] for i in result['issues']])

    def test_cover_water_must_be_explained_but_wetlands_are_ecology(self):
        for category, ready in [(80,False),(90,True),(95,True)]:
            base = envelope(classes=[category]*9)
            result, _ = solve([base], base['snapshot']['block_id'], side=21)
            self.assertEqual(result['ready'], ready)
        base = envelope(features=[lake()], classes=[10,10,10,10,80,10,10,10,10])
        result, _ = solve([base], base['snapshot']['block_id'], side=21)
        self.assertTrue(result['ready'])

    def test_river_monotone_profile_and_defaults_are_explicit(self):
        river = {'id':'way/3','properties':{'waterway':'river','width':'30'},
                 'geometry':mapping(LineString([(.025,.005),(.025,.045)]))}
        base = envelope(features=[river], heights=[14,14,14,12,12,12,10,10,10])
        result, profiles = solve([base], base['snapshot']['block_id'], side=101)
        self.assertTrue(result['ready'], result['issues'])
        self.assertTrue(np.all(np.diff(profiles[0]['levels_m']) <= 0))
        self.assertEqual(profiles[0]['width_method'], 'osm_metres')
        self.assertEqual(profiles[0]['depth_method'], 'game_default_1.5m')

    def test_inconsistent_shore_and_neighbor_seams_fail(self):
        base = envelope(features=[lake()], heights=[100,100,100,10,10,10,0,0,0])
        result, _ = solve([base], base['snapshot']['block_id'], side=21)
        self.assertIn('shore_elevation_inconsistent', [i['code'] for i in result['issues']])
        left = envelope(features=[lake(bounds=(.02,.01,.05,.04))])
        right = envelope((.05,0,.1,.05), features=[lake(bounds=(.05,.01,.08,.04))], heights=[30]*9)
        result, _ = solve([left,right], left['snapshot']['block_id'], side=21)
        self.assertFalse(result['ready'])

    def test_lake_holes_and_negative_elevation_are_preserved(self):
        feature = lake()
        feature['geometry']['coordinates'] = [*feature['geometry']['coordinates'], [
            (.02,.02),(.02,.03),(.03,.03),(.03,.02),(.02,.02)]]
        base = envelope(features=[feature], heights=[-12]*9)
        result, profiles = solve([base], base['snapshot']['block_id'], side=21)
        self.assertTrue(result['ready'], result['issues'])
        self.assertEqual(profiles[0]['surface_m'], -12)
        self.assertGreater(result['grid']['signed_distance_m'][220], 0)
        self.assertEqual(profiles[0]['kind'], 'standing')

    def test_shared_profile_cannot_silently_change_geometry_or_version(self):
        base = envelope(features=[lake()])
        _, profiles = solve([base], base['snapshot']['block_id'], side=21)
        altered = envelope(features=[lake(bounds=(.01,.01,.035,.04))])
        result, _ = solve([altered], altered['snapshot']['block_id'], {'way/1':profiles[0]}, side=21)
        self.assertIn('water_source_revision_conflict', [i['code'] for i in result['issues']])
        profiles[0]['solver_version'] = 'future-version'
        result, _ = solve([base], base['snapshot']['block_id'], {'way/1':profiles[0]}, side=21)
        self.assertIn('water_solver_version_conflict', [i['code'] for i in result['issues']])

    def test_junction_conflict_is_checked_before_raster_sampling(self):
        first, second = lake('way/1'), lake('way/2', bounds=(.025,.02,.045,.045))
        base = envelope(features=[first,second])
        _, profiles = solve([base], base['snapshot']['block_id'], side=21)
        profiles[1]['surface_m'] += 2
        result, _ = solve([base], base['snapshot']['block_id'], {p['id']:p for p in profiles}, side=21)
        self.assertIn('water_junction_level_conflict', [i['code'] for i in result['issues']])

    def test_derived_revision_preserves_base_and_consumed_balance(self):
        with tempfile.TemporaryDirectory() as directory:
            store = Store(Path(directory)/'world.db')
            base = store.commit(envelope(features=[lake()])['snapshot'])
            store.consume(base['snapshot']['block_id'], 25)
            before = store.get(base['snapshot']['block_id'])
            fake = Mock()
            pipeline = Pipeline(store, fake, 'test', Mock(), Mock())
            result = pipeline.solve_water(Block.at(0,0))
            self.assertTrue(result['solution']['ready'])
            self.assertEqual(store.get(base['snapshot']['block_id']), before)
            self.assertEqual(Store(store.path).get_water(result['revision']), result)
            fake.query.assert_not_called()
            self.assertEqual(pipeline.solve_water(Block.at(0,0)), result)
            changed = copy.deepcopy(result['solution']['profiles'][0])
            changed['surface_m'] = 20
            with self.assertRaisesRegex(ValueError, 'Shared water profile conflict'):
                store.commit_water(result['solution'], [changed])
            with store.connect() as db:
                db.execute("UPDATE water_solutions SET payload='corrupt'")
            with self.assertRaisesRegex(ValueError, 'hash mismatch'):
                store.get_water(result['revision'])


if __name__ == '__main__':
    unittest.main()
