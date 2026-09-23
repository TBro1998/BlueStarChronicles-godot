"""Management accounting must work both before and after field sleep/wake."""
import copy
import unittest
from tools.verify_resident_management_ui import assert_management_conserved


class ManagementConservationTests(unittest.TestCase):
    def state(self):
        return {'resources': {'scrap': 100}, 'inventory': {'scrap': 80},
                'residents': {'a': {}, 'b': {}, 'c': {}},
                'field': {'online': True, 'budget': 12, 'snapshot': {
                    'stock': 4, 'dropped': 0, 'delivered': 5, 'units': {
                        'a': {'cargo': 1, 'reserved': False},
                        'b': {'cargo': 0, 'reserved': True},
                        'c': {'cargo': 0, 'reserved': True}}}}}

    def test_prior_deliveries_survive_counter_restart(self):
        current = self.state()
        # 75 delivered in earlier field lifetimes, 5 in this one, 7 in escrow.
        assert_management_conserved(current, 187, ['a', 'b', 'c'])
        first_lifetime = copy.deepcopy(current)
        first_lifetime['inventory']['scrap'] = 5
        assert_management_conserved(first_lifetime, 112, ['a', 'b', 'c'])

    def test_rejects_duplicate_inventory_missing_cargo_and_changed_roster(self):
        for mutation in ['inventory', 'cargo', 'roster']:
            with self.subTest(mutation=mutation):
                current = self.state()
                if mutation == 'inventory': current['inventory']['scrap'] += 1
                if mutation == 'cargo': current['field']['snapshot']['units']['a']['cargo'] = 0
                if mutation == 'roster': del current['residents']['c']
                with self.assertRaises(AssertionError):
                    assert_management_conserved(current, 187, ['a', 'b', 'c'])
