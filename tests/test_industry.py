import copy
import unittest
from tools.verify_construction_ui import assert_conserved


class IndustryAccountingTest(unittest.TestCase):
    def test_campaign_supply_rewards_repairs_and_lost_assets(self):
        from tools.verify_m5_ui import scrap_total
        state = {'resources': {'scrap': 100}, 'inventory': {'scrap': 0},
                 'campaign': {'issued_scrap': 24, 'assets': {
                     'alice': {'inventory': {'scrap': 12, 'alloy': 0}},
                     'bob': {'inventory': {'scrap': 12, 'alloy': 0}}}},
                 'industry': {'defense_rewards': 0, 'repair_alloy_spent': 0}}
        assert_conserved(state, 100)
        alice = state['campaign']['assets']['alice']['inventory']
        alice['alloy'] += 2
        state['industry']['defense_rewards'] += 2
        assert_conserved(state, 100)
        alice['alloy'] -= 2
        state['industry']['repair_alloy_spent'] += 2
        assert_conserved(state, 100)
        state['campaign']['lost_scrap_equivalent'] = 12
        state['campaign']['issued_scrap'] += 12
        assert_conserved(state, 100)
        alice['scrap'] += 1
        self.assertNotEqual(scrap_total(state), 100)
        with self.assertRaisesRegex(AssertionError, 'not conserved'):
            assert_conserved(state, 100)

    def test_expedition_export_import_and_outpost_spend(self):
        home = {'resources': {'scrap': 100}, 'inventory': {}, 'campaign': {
            'issued_scrap': 12, 'exported_scrap': 8,
            'assets': {'alice': {'inventory': {'scrap': 4}}}}}
        enemy = {'resources': {'scrap': 100}, 'inventory': {}, 'campaign': {
            'imported_scrap': 8, 'outpost_scrap_spent': 4,
            'assets': {'alice': {'inventory': {'scrap': 4}}}}}
        assert_conserved(home, 100)
        assert_conserved(enemy, 100)
        enemy['campaign']['assets']['alice']['inventory']['scrap'] += 4
        with self.assertRaisesRegex(AssertionError, 'not conserved'):
            assert_conserved(enemy, 100)

    def test_medical_consumption_remains_conserved_and_duplicate_charge_fails(self):
        from tools.verify_m5_ui import scrap_total
        state = {'resources': {'scrap': 80}, 'inventory': {'scrap': 16, 'alloy': 2},
                 'industry': {'medical_alloy_spent': 0}}
        assert_conserved(state, 100)
        self.assertEqual(scrap_total(state), 100)
        for _ in range(2):
            state['inventory']['alloy'] -= 1
            state['industry']['medical_alloy_spent'] += 1
            assert_conserved(state, 100)
            self.assertEqual(scrap_total(state), 100)
        state['industry']['medical_alloy_spent'] += 1
        with self.assertRaisesRegex(AssertionError, 'not conserved'):
            assert_conserved(state, 100)
        self.assertNotEqual(scrap_total(state), 100)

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
