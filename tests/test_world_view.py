"""World preparation polling must expose acquisition progress without resubmitting jobs."""
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

from server.world_data.grid import Block
from server.world_data.world_view import WorldEntries


class WorldViewTests(unittest.TestCase):
    def setUp(self):
        self.block = Block(6406, 2537)
        self.jobs = SimpleNamespace(submit=Mock(), status=Mock(), worker=Mock())
        self.entries = WorldEntries(self.jobs)

    def test_initial_submit_exposes_acquisition_state(self):
        state = {'block_id': self.block.id, 'state': 'queued'}
        self.jobs.submit.return_value = state
        self.jobs.status.return_value = state
        self.assertEqual(self.entries.submit(self.block), state)
        self.jobs.worker.submit.assert_called_once()

    def test_repeated_submit_reports_progress_without_new_work(self):
        self.entries.entries[self.block.id] = {'state': 'preparing'}
        for completed in [25, 26]:
            state = {'block_id': self.block.id, 'state': 'fetching',
                     'phase': 'osm', 'completed': completed, 'total': 36}
            self.jobs.status.return_value = state
            self.assertEqual(self.entries.submit(self.block), state)
        self.jobs.submit.assert_not_called()
        self.jobs.worker.submit.assert_not_called()

    def test_repeated_submit_exposes_failure_while_prepare_is_queued(self):
        self.entries.entries[self.block.id] = {'state': 'preparing'}
        for state in ['failed', 'deferred']:
            result = {'block_id': self.block.id, 'state': state,
                      'error': 'Upstream unavailable', 'retry_at': 12345}
            self.jobs.status.return_value = result
            self.assertEqual(self.entries.submit(self.block), result)
        self.jobs.submit.assert_not_called()

    def test_acquired_snapshot_reports_water_preparation(self):
        self.entries.entries[self.block.id] = {'state': 'preparing'}
        self.jobs.status.return_value = {'block_id': self.block.id, 'state': 'data_ready'}
        result = self.entries.submit(self.block)
        self.assertEqual(result['block_id'], self.block.id)
        self.assertEqual(result['state'], 'preparing')
        self.assertEqual(result['phase'], 'water')
        self.assertGreaterEqual(result['elapsed_seconds'], 0)

    def test_ready_submit_does_not_include_payload(self):
        self.entries.entries[self.block.id] = {'state': 'ready', 'payload': {'large': 'world'}}
        self.assertEqual(self.entries.submit(self.block), {'block_id': self.block.id, 'state': 'ready'})
        self.jobs.status.assert_not_called()


if __name__ == '__main__':
    unittest.main()
