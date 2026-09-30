import copy
import unittest
from unittest.mock import patch

import shapely
from shapely.geometry import LineString, MultiLineString, Point, Polygon, box, mapping

from server.world_data.coastline import ocean_region
from test_water import envelope


def coast(points, body_id='way/coast'):
    return {'id': body_id, 'properties': {'natural': 'coastline'},
            'geometry': mapping(LineString(points))}


def island(w=.03, s=.03, e=.07, n=.07, body_id='way/island'):
    return coast([(w,s), (e,s), (e,n), (w,n), (w,s)], body_id)


class CoastlineTests(unittest.TestCase):
    def region(self, features, bounds=(0,0,.1,.1)):
        base = envelope(bounds, features=features)
        return ocean_region([base], box(*bounds))[0]

    def test_directed_open_coast_has_land_left_and_sea_right(self):
        north = self.region([coast([(.05,0), (.05,.1)])])
        south = self.region([coast([(.05,.1), (.05,0)])])
        self.assertAlmostEqual(north.area, .005)
        self.assertTrue(north.covers(Point(.075,.05)))
        self.assertFalse(north.covers(Point(.025,.05)))
        self.assertTrue(south.equals(box(0,0,.05,.1)))

    def test_boundary_to_boundary_bay_closes_on_correct_boundary_arc(self):
        sea = self.region([coast([(0,.08), (.05,.08), (.05,.02), (0,.02)])])
        self.assertTrue(sea.covers(Point(.025,.05)))
        self.assertFalse(sea.covers(Point(.075,.05)))
        self.assertAlmostEqual(sea.area, .003)

    def test_closed_island_is_a_hole_not_a_lake(self):
        sea = self.region([island()])
        self.assertAlmostEqual(sea.area, .01-.04*.04)
        self.assertFalse(sea.covers(Point(.05,.05)))
        self.assertTrue(sea.covers(Point(.01,.01)))
        self.assertEqual(len(sea.interiors), 1)

    def test_nested_island_and_clockwise_marine_lagoon(self):
        inner = island(.04,.04,.06,.06, 'way/lagoon')
        inner['geometry']['coordinates'] = list(reversed(inner['geometry']['coordinates']))
        sea = self.region([island(), inner])
        self.assertTrue(sea.covers(Point(.05,.05)))
        self.assertFalse(sea.covers(Point(.035,.05)))
        self.assertAlmostEqual(sea.area, .01-.04*.04+.02*.02)

    def test_fragment_order_and_duplicates_do_not_change_region(self):
        a = coast([(.05,0),(.05,.04)], 'way/a')
        b = coast([(.05,.04),(.05,.1)], 'way/b')
        expected = self.region([a,b])
        actual = self.region([b,a,copy.deepcopy(a)])
        self.assertTrue(expected.equals(actual))
        feature = {'id':'way/multi', 'properties':{'natural':'coastline'},
                   'geometry':mapping(MultiLineString([a['geometry']['coordinates'], b['geometry']['coordinates']]))}
        self.assertTrue(expected.equals(self.region([feature])))

    def test_coverage_clips_a_full_directed_way(self):
        self.assertTrue(self.region([coast([(.05,-1),(.05,1)])]).equals(box(.05,0,.1,.1)))

    def test_neighbor_coast_can_classify_a_tile_without_local_coast(self):
        left = envelope()
        right = envelope((.1,0,.2,.1), features=[coast([(.15,.1),(.15,0)])])
        sea, _ = ocean_region([left,right], box(0,0,.1,.1))
        self.assertTrue(sea.equals(box(0,0,.1,.1)))

    def test_shared_snapshot_boundary_is_not_an_artificial_coast(self):
        lower = envelope(features=[coast([(.05,0),(.05,.1)])])
        upper = envelope((0,.1,.1,.2), features=[coast([(.05,.1),(.05,.2)])])
        sea, _ = ocean_region([upper,lower], box(0,0,.1,.1))
        self.assertTrue(sea.equals(box(.05,0,.1,.1)))

    def test_coast_along_coverage_edge_classifies_only_interior_side(self):
        self.assertTrue(self.region([coast([(0,0),(0,.1)])]).equals(box(0,0,.1,.1)))
        self.assertTrue(self.region([coast([(0,.1),(0,0)])]).is_empty)

    def test_no_coast_does_not_infer_ocean(self):
        sea, ids = ocean_region([envelope(classes=[80]*9, heights=[-20]*9)], box(0,0,.1,.1))
        self.assertTrue(sea.is_empty)
        self.assertEqual(ids, [])

    def test_point_only_boundary_touch_does_not_infer_ocean(self):
        feature = coast([(0,0),(.1,0)])
        feature['geometry'] = mapping(Point(0,0))
        self.assertTrue(self.region([feature]).is_empty)
        feature['geometry'] = mapping(Point(.05,.05))
        with self.assertRaisesRegex(ValueError, 'directed XY line'):
            self.region([feature])

    def test_dangling_gap_branch_and_inconsistent_chain_are_rejected(self):
        cases = [
            [coast([(.05,.01),(.05,.1)])],
            [coast([(.05,0),(.05,.04)]), coast([(.05,.041),(.05,.1)], 'way/2')],
            [coast([(.05,0),(.05,.05)]), coast([(.05,.1),(.05,.05)], 'way/2')],
            [coast([(.05,0),(.05,.05),(.05,.1)]), coast([(.05,.05),(.1,.05)], 'way/2')],
        ]
        for features in cases:
            with self.subTest(features=features), self.assertRaisesRegex(ValueError, 'gap, branch|inconsistent'):
                self.region(features)

    def test_opposite_duplicates_and_crossings_are_rejected(self):
        for features in [
            [coast([(.05,0),(.05,.1)]), coast([(.05,.1),(.05,0)], 'way/2')],
            [coast([(.05,0),(.05,.1)]), coast([(0,.05),(.1,.05)], 'way/2')],
        ]:
            with self.subTest(features=features), self.assertRaisesRegex(ValueError, 'overlap|cross'):
                self.region(features)

    def test_conflicting_face_directions_are_rejected(self):
        # Land cannot be simultaneously left of both parallel northbound coasts.
        with self.assertRaisesRegex(ValueError, 'conflicting directions'):
            self.region([coast([(.03,0),(.03,.1)]), coast([(.07,0),(.07,.1)], 'way/2')])

    def test_polygon_self_crossing_and_collapsed_inputs_are_rejected(self):
        geometries = [mapping(box(.02,.02,.08,.08)),
                      mapping(LineString([(.02,.02),(.08,.08),(.02,.08),(.08,.02),(.02,.02)])),
                      mapping(LineString([(.05,.05),(.050000001,.050000001)]))]
        for geometry in geometries:
            with self.subTest(geometry=geometry), self.assertRaises(ValueError):
                self.region([{'id':'way/bad','properties':{'natural':'coastline'},'geometry':geometry}])

    def test_segment_and_coordinate_budgets_are_enforced(self):
        feature = coast([(.05,0),(.05,.05),(.05,.1)])
        for constant, limit in [('MAX_SEGMENTS',1), ('MAX_INPUT_COORDINATES',2)]:
            with self.subTest(constant=constant), patch('server.world_data.coastline.'+constant, limit):
                with self.assertRaisesRegex(ValueError, 'budget exceeded'):
                    self.region([feature])

    def test_real_coordinates_and_input_are_preserved(self):
        base = envelope((139.6,35.3,139.7,35.4),
                        features=[coast([(139.65,35.3),(139.65,35.4)])])
        before = copy.deepcopy(base)
        sea, ids = ocean_region([base], box(*base['snapshot']['bbox']))
        self.assertTrue(sea.covers(Point(139.675,35.35)))
        self.assertFalse(sea.covers(Point(139.625,35.35)))
        self.assertEqual(base, before)
        self.assertEqual(ids, ['way/coast'])


if __name__ == '__main__':
    unittest.main()
