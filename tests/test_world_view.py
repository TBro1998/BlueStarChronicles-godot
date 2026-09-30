"""World preparation polling must expose acquisition progress without resubmitting jobs."""
import unittest
import json
import threading
import urllib.request
import urllib.error
from http.server import ThreadingHTTPServer
from types import SimpleNamespace
from unittest.mock import Mock

from server.world_data.grid import Block
from server.world_data.world_view import WorldEntries, handler_for


class WorldViewTests(unittest.TestCase):
    def setUp(self):
        self.block = Block(3203, 1268)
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

    def test_summary_contains_only_bootstrap_resources(self):
        self.entries.entries[self.block.id] = {'state':'ready','payload':{
            'terrain':{'revision':'a'*64,'snapshot':{
                'resources':{'steel_total':123.9},'landcover':{'classes':[40,10,40]},
                'osm':{'features':[{'large':'geometry-must-not-be-forwarded'}]}}},
            'water':{'large':'grid-must-not-be-forwarded'}}}
        result = self.entries.summary(self.block)
        self.assertEqual(result, {'block_id':self.block.id,'state':'ready','terrain_revision':'a'*64,
                                  'resources':{'scrap':123,'grain':20}})
        self.assertLess(len(json.dumps(result)),256)
        self.assertNotIn('geometry',json.dumps(result))
        self.assertIsNone(self.entries.summary(Block(1,1)))

    def test_summary_http_endpoint_and_missing_world(self):
        self.entries.entries[self.block.id] = {'state':'ready','payload':{
            'terrain':{'revision':'a'*64,'snapshot':{'resources':{'steel_total':5},
                        'landcover':{'classes':[40]}}}}}
        server = ThreadingHTTPServer(('127.0.0.1',0),handler_for(self.entries))
        worker = threading.Thread(target=server.serve_forever)
        worker.start()
        try:
            with urllib.request.urlopen(f'http://127.0.0.1:{server.server_port}/v1/worlds/{self.block.id}/summary') as response:
                self.assertEqual(json.load(response)['resources'], {'scrap':5,'grain':10})
            with self.assertRaises(urllib.error.HTTPError) as error:
                urllib.request.urlopen(f'http://127.0.0.1:{server.server_port}/v1/worlds/grid-v1/3202/1268/summary')
            self.assertEqual(error.exception.code,409)
            error.exception.close()
        finally:
            server.shutdown();server.server_close();worker.join()

    def test_canceled_or_timed_out_download_does_not_send_a_second_response(self):
        handler = object.__new__(handler_for(self.entries))
        handler.path = '/v1/worlds/' + self.block.id + '/data'
        for error in (BrokenPipeError(), ConnectionResetError(), TimeoutError()):
            handler.reply = Mock(side_effect=error)
            handler.dispatch(False)
            handler.reply.assert_called_once()

    def test_ready_submit_does_not_include_payload(self):
        self.entries.entries[self.block.id] = {'state': 'ready', 'payload': {'large': 'world'}}
        self.assertEqual(self.entries.submit(self.block), {'block_id': self.block.id, 'state': 'ready'})
        self.jobs.status.assert_not_called()


if __name__ == '__main__':
    unittest.main()
