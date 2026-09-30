"""Transient raster failures stay bounded and resumable across the GDAL boundary."""
import ssl
import tempfile
import time
import unittest
import urllib.error
from types import SimpleNamespace
from unittest.mock import MagicMock, Mock, patch

from server.world_data.grid import Block
from server.world_data.network import Deferred, Response, request
from server.world_data.pipeline import Jobs, Pipeline
from server.world_data.store import Store
from server.world_data.rasters import RangeFile
from server.world_data.world_view import WorldEntries


def chunk(start=0, etag='v1'):
    return Response(206, {'content-range': f'bytes {start}-{start+3}/8', 'etag': etag}, b'abcd')


class RasterRecoveryTests(unittest.TestCase):
    def test_timeout_retries_exact_range_and_keeps_valid_cache(self):
        transport = Mock(side_effect=[chunk(), TimeoutError('read timed out'), chunk(4)])
        sleep = Mock()
        with RangeFile('https://example.test/map.tif', 'test', transport=transport,
                       chunk_size=4, sleep=sleep) as remote:
            remote.seek(4)
            self.assertEqual(remote.read(4), b'abcd')
            self.assertEqual(remote.calls, 3)
            self.assertEqual(remote.used, 8)
            self.assertEqual(remote.budget_used, 12)  # Unknown partial read reserved.
            remote.seek(0)
            self.assertEqual(remote.read(4), b'abcd')
            self.assertEqual(transport.call_count, 3)
            self.assertEqual(transport.call_args_list[1], transport.call_args_list[2])
            self.assertEqual(transport.call_args.kwargs['headers']['If-Match'], 'v1')
            self.assertEqual(set(remote.hashes), {'0', '1'})
        sleep.assert_called_once_with(1.0)

    def test_persistent_timeout_is_deferred_after_three_attempts(self):
        transport = Mock(side_effect=TimeoutError('The read operation timed out'))
        sleep = Mock()
        with self.assertRaises(Deferred) as failure:
            RangeFile('https://example.test/map.tif', 'test', transport=transport,
                      chunk_size=4, sleep=sleep, clock=lambda: 100)
        self.assertEqual(transport.call_count, 3)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [1, 2])
        self.assertEqual(failure.exception.retry_at, 160)
        self.assertIn('example.test', str(failure.exception))

    def test_retry_after_cools_down_without_sleeping_worker_for_minutes(self):
        transport = Mock(return_value=Response(429, {'retry-after': '180'}, b''))
        sleep = Mock()
        with self.assertRaises(Deferred) as failure:
            RangeFile('url', 'test', transport=transport, sleep=sleep, clock=lambda: 100)
        self.assertEqual(failure.exception.retry_at, 280)
        self.assertEqual(transport.call_count, 1)
        sleep.assert_not_called()

    def test_503_can_recover_but_bad_ranges_etags_and_tls_are_not_retried(self):
        transport = Mock(side_effect=[Response(503, {}, b''), chunk()])
        with RangeFile('url', 'test', transport=transport, chunk_size=4, sleep=Mock()):
            pass
        self.assertEqual(transport.call_count, 2)
        for response in [Response(200, {}, b'whole raster'), Response(404, {}, b''),
                         Response(206, {'content-range': 'bytes 0-3/8'}, b'a')]:
            transport = Mock(return_value=response)
            with self.assertRaises(ValueError):
                RangeFile('url', 'test', transport=transport, chunk_size=4, sleep=Mock())
            self.assertEqual(transport.call_count, 1)
        transport = Mock(side_effect=urllib.error.URLError(ssl.SSLCertVerificationError('bad certificate')))
        with self.assertRaises(urllib.error.URLError):
            RangeFile('url', 'test', transport=transport, sleep=Mock())
        self.assertEqual(transport.call_count, 1)
        transport = Mock(side_effect=[chunk(), chunk(4, 'changed')])
        with self.assertRaisesRegex(ValueError, 'object changed'):
            with RangeFile('url', 'test', transport=transport, chunk_size=4, sleep=Mock()) as remote:
                remote.seek(4)
                remote.read(4)
        self.assertEqual(transport.call_count, 2)

    def test_failures_cannot_bypass_range_budget(self):
        transport = Mock(side_effect=TimeoutError())
        with self.assertRaisesRegex(ValueError, 'budget exceeded'):
            RangeFile('url', 'test', transport=transport, chunk_size=4, max_bytes=8, sleep=Mock())
        self.assertEqual(transport.call_count, 2)

    def test_gdal_swallowing_or_wrapping_error_cannot_publish_pixels(self):
        for wrapped in [False, True]:
            transport = Mock(side_effect=[chunk(), TimeoutError(), TimeoutError(), TimeoutError()])
            with self.assertRaises(Deferred):
                with RangeFile('url', 'test', transport=transport, chunk_size=4, sleep=Mock()) as remote:
                    remote.seek(4)
                    try:
                        remote.read(4)
                    except Deferred:
                        if wrapped:
                            raise ValueError('GDAL read failed')
                        # Simulate GDAL swallowing the opener exception.
            self.assertEqual(transport.call_count, 4)
            self.assertTrue(remote.closed)

    def test_range_request_keeps_transient_status_without_reading_error_body(self):
        for status in [429, 503]:
            response = MagicMock()
            response.__enter__.return_value = response
            response.status, response.headers = status, {'Retry-After': '120'}
            with patch('server.world_data.network.urllib.request.build_opener') as opener:
                opener.return_value.open.return_value = response
                result = request('https://example.test/map.tif', headers={'Range': 'bytes=0-3'})
            self.assertEqual(result, Response(status, {'retry-after': '120'}, b''))
            response.read.assert_not_called()


class PreparationRecoveryTests(unittest.TestCase):
    def test_retry_reuses_completed_terrain_stage(self):
        block = Block(3169, 1249)
        terrain = Mock(return_value={'values_m': [1]})
        cover = Mock(side_effect=[Deferred('landcover timed out'), {'has_water': False}])
        vectors = Mock()
        vectors.load.return_value = {'has_water_features': False, 'resources': {'steel_total': 0}}
        with tempfile.TemporaryDirectory() as directory:
            store = Store(directory + '/world.sqlite3')
            pipeline = Pipeline(store, None, 'test', terrain, cover, vectors)
            with self.assertRaises(Deferred):
                pipeline.acquire(block)
            self.assertIn('terrain', store.staged(block.id))
            self.assertNotIn('landcover', store.staged(block.id))
            self.assertIsNone(store.get(block.id))
            pipeline.acquire(block)
            self.assertIsNotNone(store.get(block.id))
            self.assertEqual(store.staged(block.id), {})
        terrain.assert_called_once()
        self.assertEqual(cover.call_count, 2)

    def test_real_serial_queue_preserves_cooldown_and_retries_once(self):
        block = Block(3169, 1249)
        store = SimpleNamespace(get=Mock(return_value=None), not_before=Mock(return_value=0))
        attempts = []
        def acquire(block, progress):
            attempts.append(block.id)
            progress('terrain', 0, 1)
            if len(attempts) == 1:
                raise Deferred('upstream read timed out', retry_at=time.time()+120)
            store.get.return_value = {'revision': 'test', 'snapshot': {'generation_issues': []}}
        jobs = Jobs(SimpleNamespace(store=store, acquire=acquire))
        entries = WorldEntries(jobs)
        try:
            entries.submit(block)
            jobs.worker.submit(lambda: None).result(timeout=5)
            first = entries.status(block)
            self.assertEqual(first['state'], 'deferred')
            self.assertEqual(first['phase'], 'terrain')
            self.assertGreater(first['retry_at'], time.time()+100)
            for _ in range(3):
                self.assertEqual(entries.submit(block), first)
            self.assertEqual(len(attempts), 1)
            with jobs.lock:
                jobs.jobs[block.id]['retry_at'] = 0
            with entries.lock:
                entries.entries[block.id]['retry_at'] = 0
            entries.submit(block)
            entries.submit(block)
            jobs.worker.submit(lambda: None).result(timeout=5)
            self.assertEqual(entries.status(block)['state'], 'ready')
            self.assertEqual(len(attempts), 2)
        finally:
            jobs.close()

    def test_raw_timeout_deferred_but_invalid_data_remains_failed(self):
        block = Block(3169, 1249)
        for error, state in [(TimeoutError('read timed out'), 'deferred'),
                             (ValueError('invalid elevation'), 'failed')]:
            store = SimpleNamespace(get=Mock(return_value=None), not_before=Mock(return_value=0))
            jobs = Jobs(SimpleNamespace(store=store, acquire=Mock(side_effect=error)))
            entries = WorldEntries(jobs)
            try:
                entries.submit(block)
                jobs.worker.submit(lambda: None).result(timeout=5)
                self.assertEqual(entries.status(block)['state'], state)
                self.assertIsNone(entries.payload(block))
                self.assertEqual(entries.submit(block)['state'], state)
            finally:
                jobs.close()


if __name__ == '__main__':
    unittest.main()
