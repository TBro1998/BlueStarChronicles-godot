"""Read-only diagnostics routing; no running Docker stack required."""
import json
import unittest
from unittest.mock import patch

from tools.backend_diagnostics import admission_state


class AdmissionDiagnosticsTests(unittest.TestCase):
    @patch('tools.backend_diagnostics.query')
    def test_single_block_default_is_preserved(self, query):
        route = {'generation': 'g1', 'world': {}, 'ready': True}
        query.return_value = [[json.dumps(route), '[]', None, None]]
        state = admission_state()
        self.assertEqual(query.call_args.kwargs['database'], '/state/admission.sqlite3')
        self.assertEqual(state['revision'], 0)
        self.assertEqual(state['players'], {})

    @patch('tools.backend_diagnostics.query')
    def test_multi_block_database_is_explicit(self, query):
        route = {'generation': 'g2', 'world': {'block_id': 'grid-v1/6029/2424'}, 'ready': False}
        players = {'player': {'position': [1, 2, 3]}}
        query.return_value = [[json.dumps(route), '[["player",2,1]]', 7, json.dumps(players)]]
        database = '/state/blocks/selected.sqlite3'
        state = admission_state(database=database)
        self.assertEqual(query.call_args.kwargs['database'], database)
        self.assertEqual(state['generation'], 'g2')
        self.assertEqual(state['revision'], 7)
        self.assertEqual(state['players'], players)
        self.assertEqual(state['active'], [['player', 2, 1]])

    @patch('tools.backend_diagnostics.query', return_value=[])
    def test_missing_deployment_is_not_treated_as_idle(self, query):
        with self.assertRaisesRegex(RuntimeError, 'No registered deployment'):
            admission_state()


if __name__ == '__main__':
    unittest.main()
