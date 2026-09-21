import copy
import unittest
from tools.monitor_normal_entry import conserved_snapshot


class NormalEntryConservationTests(unittest.TestCase):
    def state(self):
        return {'resources': {'scrap': 88}, 'inventory': {'scrap': 260}, 'residents': {'existing': {}},
                'field': {'generation': 'same', 'online': True, 'budget': 12,
                          'snapshot': {'stock': 9, 'dropped': 0, 'delivered': 2,
                                       'units': {'existing': {'cargo': 1, 'reserved': False}}}}}

    def test_existing_inventory_is_not_counted_as_new_delivery(self):
        initial, held = conserved_snapshot(self.state())
        self.assertEqual(initial['offset'], 258)
        self.assertEqual(held, 10)
        state = self.state()
        state['inventory']['scrap'] += 1
        state['field']['snapshot']['delivered'] += 1
        state['field']['snapshot']['units']['existing']['cargo'] = 0
        self.assertEqual(conserved_snapshot(state, initial)[1], 9)

    def test_duplicate_inventory_or_changed_generation_is_rejected(self):
        original = self.state()
        initial, _ = conserved_snapshot(original)
        for name in ['inventory', 'generation', 'online', 'roster']:
            state = copy.deepcopy(original)
            if name == 'inventory': state['inventory']['scrap'] += 1
            if name == 'generation': state['field']['generation'] = 'replacement'
            if name == 'online': state['field']['online'] = False
            if name == 'roster': state['residents']['duplicate'] = {}
            with self.subTest(name=name), self.assertRaises(AssertionError):
                conserved_snapshot(state, initial)
