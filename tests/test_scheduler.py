import copy
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from server.scheduler.service import Scheduler, SchedulerError


class FakeDocker:
    def __init__(self): self.container = None; self.creates = 0; self.starts = 0
    def call(self, method, path, body=None):
        if method == 'GET': return copy.deepcopy(self.container)
        if method == 'DELETE': self.container = None; return {}
        if '/create?' in path:
            self.creates += 1
            self.container = {'Id': 'fixed', 'Image': body['Image'], 'Config': body,
                              'State': {'Running': False}, 'RestartCount': 0}
            return {'Id': 'fixed'}
        if path.endswith('/start'):
            self.starts += 1; self.container['State']['Running'] = True
        if '/stop?' in path: self.container['State']['Running'] = False
        return {}


class SchedulerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.config = {'database': str(Path(self.temp.name) / 'state.sqlite3'), 'name': 'fixed',
                       'block_id': 'block', 'owner': 'owner', 'spec': {'Image': 'sha256:fixed'}}
        self.docker = FakeDocker(); self.now = 1000
        self.service = Scheduler(self.config, self.docker, lambda: self.now)
    def tearDown(self): self.service.db.close(); self.temp.cleanup()
    def test_status_does_not_start_and_unknown_blocks_cannot_allocate(self):
        self.assertEqual(self.service.status('block')['state'], 'sleeping')
        with self.assertRaises(SchedulerError): self.service.status('../../bad', True)
        self.assertEqual(self.docker.creates, 0)
    def test_concurrent_ensure_creates_only_one_container(self):
        with ThreadPoolExecutor(8) as pool:
            results = list(pool.map(lambda _: self.service.status('block', True), range(16)))
        self.assertEqual(len({r['allocation'] for r in results}), 1)
        self.assertEqual(self.docker.creates, 1)
        self.assertEqual(self.docker.starts, 1)
        self.assertTrue(all(r['state'] == 'starting' for r in results))
    def test_restart_reconciles_without_replacing_allocation(self):
        first = self.service.status('block', True)
        self.docker.container['State']['Health'] = {'Status': 'healthy'}
        self.service.db.close()
        self.service = Scheduler(self.config, self.docker, lambda: self.now)
        second = self.service.status('block', True)
        self.assertEqual(second['state'], 'ready')
        self.assertEqual(second['allocation'], first['allocation'])
        self.assertEqual(self.docker.creates, 1)
    def test_deleted_ready_container_gets_new_allocation(self):
        first = self.service.status('block', True)
        self.docker.container['State']['Health'] = {'Status': 'healthy'}
        self.service.status('block')
        self.docker.container = None
        second = self.service.status('block', True)
        self.assertNotEqual(first['allocation'], second['allocation'])
    def test_foreign_container_is_never_started_or_stopped(self):
        self.service.status('block', True)
        self.docker.container['Config']['Labels']['bsc.scheduler'] = 'foreign'
        with self.assertRaises(SchedulerError): self.service.status('block', True)
        self.assertEqual(self.docker.starts, 1)
    def test_start_deadline_fails_closed_and_does_not_retry_forever(self):
        self.service.status('block', True)
        self.now += 121
        self.assertEqual(self.service.status('block')['state'], 'failed')
        self.assertFalse(self.docker.container['State']['Running'])
        self.assertEqual(self.service.status('block', True)['state'], 'failed')
        self.assertEqual(self.docker.starts, 1)
    def test_create_response_lost_is_reconciled_without_duplicate(self):
        original = self.docker.call
        def uncertain(method, path, body=None):
            result = original(method, path, body)
            if '/create?' in path: raise TimeoutError('response lost after successful create')
            return result
        self.docker.call = uncertain
        with self.assertRaises(TimeoutError): self.service.status('block', True)
        self.docker.call = original
        result = self.service.status('block', True)
        self.assertEqual(result['container_id'], 'fixed')
        self.assertEqual(self.docker.creates, 1)
        self.assertEqual(self.docker.starts, 1)

    def test_failed_stop_is_retried_by_reconciliation(self):
        self.service.status('block', True)
        self.docker.container['RestartCount'] = 5
        original = self.docker.call
        def failing(method, path, body=None):
            if '/stop?' in path: raise TimeoutError('transient stop failure')
            return original(method, path, body)
        self.docker.call = failing
        with self.assertRaises(TimeoutError): self.service.status('block')
        self.docker.call = original
        self.assertEqual(self.service.status('block')['state'], 'failed')
        self.assertFalse(self.docker.container['State']['Running'])

    def test_sleep_survives_restart_and_wake_fences_delayed_stop(self):
        first = self.service.status('block', True)
        self.service.suspend('block', first['allocation'])
        self.service.db.close()
        self.service = Scheduler(self.config, self.docker, lambda: self.now)
        self.assertEqual(self.service.status('block')['state'], 'sleeping')
        self.assertFalse(self.docker.container['State']['Running'])
        with ThreadPoolExecutor(8) as pool:
            results = list(pool.map(lambda _: self.service.status('block', True), range(16)))
        self.assertEqual(len({r['allocation'] for r in results}), 1)
        self.assertNotEqual(results[0]['allocation'], first['allocation'])
        self.assertEqual(self.docker.creates, 2)
        with self.assertRaises(SchedulerError): self.service.suspend('block', first['allocation'])
        self.assertTrue(self.docker.container['State']['Running'])

    def test_sleep_stop_failure_is_persisted_and_retried(self):
        first = self.service.status('block', True)
        original = self.docker.call
        def failing(method, path, body=None):
            if '/stop?' in path: raise TimeoutError('daemon unavailable')
            return original(method, path, body)
        self.docker.call = failing
        with self.assertRaises(TimeoutError): self.service.suspend('block', first['allocation'])
        self.service.db.close()
        self.service = Scheduler(self.config, self.docker, lambda: self.now)
        self.docker.call = original
        self.assertEqual(self.service.status('block')['state'], 'sleeping')
        self.assertFalse(self.docker.container['State']['Running'])

    def test_restart_storm_stops_only_owned_container(self):
        self.service.status('block', True)
        self.docker.container['RestartCount'] = 5
        self.assertEqual(self.service.status('block')['state'], 'failed')
        self.assertFalse(self.docker.container['State']['Running'])


if __name__ == '__main__': unittest.main()
