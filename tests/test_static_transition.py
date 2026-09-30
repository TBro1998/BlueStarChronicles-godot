import unittest
from unittest.mock import patch

import numpy as np

from server.world_data.static_transition import solve_transition


class StaticTransitionTests(unittest.TestCase):
    def test_linear_channel_hard_pins_range_and_repeatability(self):
        wet = np.ones((3,31), dtype=bool)
        pins = {(r,0):10.0 for r in range(3)} | {(r,30):20.0 for r in range(3)}
        before = dict(pins)
        result, info = solve_transition(wet, pins, (10,10))
        np.testing.assert_allclose(result, np.tile(np.linspace(10,20,31),(3,1)), atol=.0001)
        for rc, value in pins.items():
            self.assertEqual(result[rc], value)
        self.assertEqual(pins, before)
        self.assertLessEqual(info['maximum_slope'], .2)
        again, metadata = solve_transition(wet, pins, (10,10))
        np.testing.assert_array_equal(again, result)
        self.assertEqual(metadata, info)

    def test_branching_channel_smooths_between_inherited_levels(self):
        wet = np.zeros((21,21), dtype=bool)
        wet[0:11,3:6] = True
        wet[0:11,15:18] = True
        wet[9:12,3:18] = True
        wet[10:,9:12] = True
        pins = {(0,4):62.056,(0,16):72.547}
        result, _ = solve_transition(wet, pins, (20,20))
        self.assertTrue(np.all(result[wet] >= 62.056))
        self.assertTrue(np.all(result[wet] <= 72.547))
        self.assertGreater(result[10,10], 62.056)
        self.assertLess(result[10,10], 72.547)
        self.assertEqual(result[0,4], 62.056)
        self.assertEqual(result[0,16], 72.547)
        self.assertTrue(np.all(np.isfinite(result)))  # dry side extends nearest wet node

    def test_disconnected_pinned_channels_do_not_blend_through_land(self):
        wet = np.zeros((9,9), dtype=bool)
        wet[:,1] = True
        wet[:,7] = True
        result, _ = solve_transition(wet, {(0,1):10.,(8,7):20.}, (20,20))
        np.testing.assert_array_equal(result[:,1], np.full(9,10.))
        np.testing.assert_array_equal(result[:,7], np.full(9,20.))

    def test_unpinned_component_is_not_given_an_arbitrary_mean(self):
        wet = np.zeros((9,9), dtype=bool)
        wet[:,1] = True
        wet[:,7] = True
        with self.assertRaisesRegex(ValueError, 'without boundary pins'):
            solve_transition(wet, {(0,1):10.}, (20,20))

    def test_large_neighbor_level_jump_is_not_hidden_by_a_cliff(self):
        with self.assertRaisesRegex(ValueError, 'slope budget exceeded'):
            solve_transition(np.ones((2,2),dtype=bool), {(0,0):0.,(0,1):100.}, (10,10))

    def test_node_and_iteration_budgets_fail_closed(self):
        wet = np.ones((3,31),dtype=bool)
        pins = {(0,0):10.,(0,30):20.}
        with patch('server.world_data.static_transition.MAX_NODES',10):
            with self.assertRaisesRegex(ValueError, 'wet-node budget exceeded'):
                solve_transition(wet,pins,(20,20))
        with patch('server.world_data.static_transition.MAX_ITERATIONS',0):
            with self.assertRaisesRegex(ValueError, 'iteration budget exceeded'):
                solve_transition(wet,pins,(20,20))

    def test_bad_pins_spacing_and_dimensions_are_rejected(self):
        wet = np.ones((3,3),dtype=bool)
        for pins in [{}, {(4,0):1.}, {(0,0):float('nan')}, {(0,0):True}, {(0,0):1.234567}]:
            with self.subTest(pins=pins), self.assertRaises(ValueError):
                solve_transition(wet,pins,(20,20))
        for spacing in [(0,1),(float('inf'),1)]:
            with self.subTest(spacing=spacing), self.assertRaises(ValueError):
                solve_transition(wet,{(0,0):1.},spacing)
        with self.assertRaisesRegex(ValueError,'dimensions'):
            solve_transition(np.ones((602,2),dtype=bool),{(0,0):1.},(20,20))


if __name__ == '__main__':
    unittest.main()
