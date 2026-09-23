import copy
import unittest
from tools.verify_construction_ui import assert_conserved


class IndustryAccountingTest(unittest.TestCase):
    def test_escrow_and_product_remain_conserved_through_sleep(self):
        state = {'resources': {'scrap': 80}, 'inventory': {'scrap': 16},
                 'construction': {'buildings': {'store': {'cost': 4, 'status': 'completed'}}}}
        assert_conserved(state, 100)
        state['inventory']['scrap'] -= 2
        state['industry'] = {'order': {'phase': 'input'}}
        assert_conserved(state, 100)
        state['industry']['order']['phase'] = 'output'
        assert_conserved(state, 100)
        broken = copy.deepcopy(state)
        broken['inventory']['alloy'] = 1
        with self.assertRaisesRegex(AssertionError, 'not conserved'):
            assert_conserved(broken, 100)
        state['industry']['order']['phase'] = 'idle'
        state['inventory']['alloy'] = 1
        state['dormant_field'] = {'units': {}}
        assert_conserved(state, 100)
