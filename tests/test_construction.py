import copy
import unittest
from tools.verify_construction_ui import assert_conserved


class ConstructionAccountingTest(unittest.TestCase):
    def test_live_and_sleep_escrow_include_paid_buildings(self):
        state = {'resources': {'scrap': 80}, 'inventory': {'scrap': 8},
                 'construction': {'buildings': {'one': {'cost': 4, 'status': 'constructing'},
                                               'old': {'cost': 4, 'status': 'cancelled'}}},
                 'field': {'budget': 10, 'snapshot': {'stock': 6, 'dropped': 1, 'delivered': 2,
                           'units': {'worker': {'cargo': 1, 'reserved': False}}}}}
        self.assertEqual(assert_conserved(state, 100), 4)
        broken = copy.deepcopy(state)
        broken['inventory']['scrap'] += 4
        with self.assertRaisesRegex(AssertionError, 'not conserved'):
            assert_conserved(broken, 100)
        del state['field']
        state['resources']['scrap'] += 7
        state['dormant_field'] = {'units': {'worker': {'cargo': 1, 'reserved': False}}}
        self.assertEqual(assert_conserved(state, 100), 4)
        state['construction']['buildings']['one']['status'] = 'completed'
        self.assertEqual(assert_conserved(state, 100), 4)
        state['construction']['buildings']['one']['status'] = 'cancelled'
        state['inventory']['scrap'] += 4
        self.assertEqual(assert_conserved(state, 100), 0)
