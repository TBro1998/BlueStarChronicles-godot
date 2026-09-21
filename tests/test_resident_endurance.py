import copy
import os
import unittest
from tools.resident_endurance import assert_conserved, working_set


class ResidentEnduranceTests(unittest.TestCase):
    def state(self):
        return {'residents': {'a': {}, 'b': {}}, 'resources': {'scrap': 88}, 'inventory': {'scrap': 3},
                'field': {'online': True, 'budget': 12, 'revision': 5, 'task_revision': 1,
                          'snapshot': {'stock': 6, 'dropped': 1, 'delivered': 3,
                                       'units': {'a': {'cargo': 1, 'reserved': False},
                                                 'b': {'cargo': 0, 'reserved': True}}}}}

    def test_counts_carried_reserved_and_dropped_goods(self):
        row = assert_conserved(self.state(), 100, ['a', 'b'])
        self.assertEqual(row['escrow'], 9)
        self.assertEqual(row['cargo'], 2)

    def test_rejects_each_conservation_violation(self):
        for change in ['roster', 'inventory', 'resources', 'stock', 'online']:
            state = copy.deepcopy(self.state())
            if change == 'roster': state['residents']['c'] = {}
            elif change in ['inventory', 'resources']: state[change]['scrap'] += 1
            elif change == 'stock': state['field']['snapshot']['stock'] += 1
            else: state['field']['online'] = False
            with self.subTest(change=change), self.assertRaises(AssertionError):
                assert_conserved(state, 100, ['a', 'b'])

    @unittest.skipUnless(os.name == 'nt', 'Windows working-set sampler')
    def test_native_memory_is_not_godot_release_static_zero(self):
        self.assertGreater(working_set(os.getpid()), 0)
