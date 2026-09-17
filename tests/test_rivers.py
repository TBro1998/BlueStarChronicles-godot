import unittest
from shapely.geometry import LineString, box, mapping, shape
from server.world_data.rivers import river_network
from server.world_data.water import solve
from test_water import envelope, lake


def line(body_id, coordinates):
    return {'id': body_id, 'properties': {'waterway': 'river'},
            'geometry': mapping(LineString(coordinates))}


def grouped(features):
    result = {}
    for feature in features:
        entry = result.setdefault(feature['id'], {'tags': feature['properties'], 'shapes': []})
        entry['shapes'].append(shape(feature['geometry']))
    return result


class RiverNetworkTests(unittest.TestCase):
    def test_cross_block_axis_stitches_and_pairs_surface(self):
        features = [lake('way/surface', (.01,.02,.09,.03), water='river'),
                    line('way/axis', [(.01,.025),(.05,.025)]),
                    line('way/axis', [(.05,.025),(.09,.025)])]
        result = river_network(grouped(features), box(0,0,.1,.05).boundary)
        self.assertEqual(result['issues'], [])
        self.assertEqual(result['pairs']['way/surface']['axis_ids'], ['way/axis'])
        self.assertAlmostEqual(shape(result['pairs']['way/surface']['axis']).length, .08)

    def test_branching_surface_is_ambiguous(self):
        features = [lake('way/surface', water='river'),
                    line('way/main', [(.01,.025),(.04,.025)]),
                    line('way/branch', [(.025,.01),(.025,.025)])]
        result = river_network(grouped(features), box(0,0,.05,.05).boundary)
        self.assertNotIn('way/surface', result['pairs'])
        self.assertEqual(result['issues'][0]['code'], 'river_surface_axis_ambiguous')
        self.assertTrue(any(node['degree'] == 3 for node in result['nodes']))

    def test_clipped_multiline_axis_can_pair_its_local_surface(self):
        features = [lake('way/surface', (.01,.02,.04,.03), water='river'),
                    line('way/axis',[(.01,.025),(.04,.025)]),
                    line('way/axis',[(.06,.025),(.09,.025)])]
        result = river_network(grouped(features), box(0,0,.1,.05).boundary)
        self.assertEqual(result['issues'], [])
        self.assertEqual(result['pairs']['way/surface']['axis_ids'], ['way/axis'])

    def test_parallel_axes_are_not_selected_arbitrarily(self):
        features = [lake('way/surface', water='river'),
                    line('way/a', [(.01,.02),(.04,.02)]),
                    line('way/b', [(.01,.03),(.04,.03)])]
        result = river_network(grouped(features), box(0,0,.05,.05).boundary)
        self.assertEqual(result['pairs'], {})
        self.assertEqual(result['issues'][0]['code'], 'river_surface_axis_ambiguous')

    def test_missing_axis_and_clipped_axis_are_reported(self):
        result = river_network(grouped([lake('way/surface', water='river')]), box(0,0,.05,.05).boundary)
        self.assertEqual(result['issues'][0]['code'], 'river_surface_axis_missing')
        base = envelope(features=[lake('way/surface', (.01,.02,.05,.03), water='river'),
                                  line('way/axis', [(.01,.025),(.05,.025)])])
        result, _ = solve([base], base['snapshot']['block_id'], side=31)
        self.assertFalse(result['ready'])
        self.assertTrue(result['river_network']['pairs'])
        self.assertIn('water_neighborhood_required', [p['code'] for p in result['issues']])

    def test_real_surface_footprint_is_preserved(self):
        surface = lake('way/surface', (.01,.02,.04,.03), water='river')
        axis = line('way/axis', [(.0101,.025),(.0399,.025)])
        base = envelope(features=[surface,axis])
        result, profiles = solve([base], base['snapshot']['block_id'], side=101)
        self.assertTrue(result['ready'], result['issues'])
        river = next(p for p in profiles if p['id'] == 'way/surface')
        self.assertTrue(shape(river['footprint']).equals(shape(surface['geometry'])))
        self.assertEqual(river['width_method'], 'osm_surface_polygon')
        self.assertEqual(river['level_method'], 'polygon_banks_q25_monotone')
        self.assertTrue(all(value == 10 for value in river['levels_m']))

    def test_two_locked_blocks_solve_same_cross_boundary_river(self):
        left = envelope(features=[lake('way/surface',(.01,.02,.05,.03),water='river'),
                                  line('way/axis',[(.0101,.025),(.05,.025)])])
        right = envelope((.05,0,.1,.05), features=[lake('way/surface',(.05,.02,.09,.03),water='river'),
                                                line('way/axis',[(.05,.025),(.0899,.025)])])
        a, profiles = solve([left,right], left['snapshot']['block_id'], side=51)
        b, _ = solve([right,left], right['snapshot']['block_id'], {p['id']:p for p in profiles}, side=51)
        self.assertTrue(a['ready'], a['issues'])
        self.assertTrue(b['ready'], b['issues'])
        self.assertEqual(a['profiles'], b['profiles'])
        restored, _ = solve([right], right['snapshot']['block_id'], {p['id']:p for p in profiles}, side=51)
        self.assertTrue(restored['ready'], restored['issues'])
        self.assertEqual(b['profiles'], restored['profiles'])
        for key in ('surface_m','depth_m','signed_distance_m'):
            self.assertEqual(a['grid'][key][50::51], b['grid'][key][0::51])


if __name__ == '__main__':
    unittest.main()
