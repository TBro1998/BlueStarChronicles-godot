import contextlib
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from server.world_data.grid import Block
from server.world_data.store import Store
from tools import verify_world_online


class OnlineReportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.report_path = self.directory / 'report.json'
        self.argv = ['verify_world_online', '--longitude', '0.001', '--latitude', '0.001',
                     '--data-dir', self.temp.name, '--godot', 'test-godot']

    def run_verifier(self, process):
        with patch('sys.argv', self.argv), patch.object(
                verify_world_online.subprocess, 'run', process), contextlib.redirect_stdout(io.StringIO()):
            verify_world_online.main()

    def test_failed_process_replaces_stale_success_report(self):
        self.report_path.write_text('{"acceptance":"heightfield_sample_generated"}', encoding='utf-8')
        with self.assertRaises(SystemExit) as error:
            self.run_verifier(Mock(return_value=Mock(returncode=1)))
        self.assertEqual(error.exception.code, 1)
        report = json.loads(self.report_path.read_text(encoding='utf-8'))
        self.assertEqual(report['acceptance'], 'failed')
        self.assertEqual(report['godot_exit_code'], 1)
        self.assertFalse(report['snapshot_reused'])
        self.assertFalse(report['restart_verified'])

    def test_wait_budget_is_bounded_before_starting_service(self):
        self.argv += ['--wait-seconds', '7201']
        process = Mock()
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
            self.run_verifier(process)
        self.assertEqual(error.exception.code, 2)
        process.assert_not_called()
        self.assertFalse((self.directory / 'world.sqlite3').exists())

    def test_timeout_writes_failure_report(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            self.run_verifier(Mock(side_effect=subprocess.TimeoutExpired('test-godot', 1900)))
        report = json.loads(self.report_path.read_text(encoding='utf-8'))
        self.assertEqual(report['acceptance'], 'failed')
        self.assertIsNone(report['godot_exit_code'])
        self.assertIn('timed out', report['error'])
        self.assertFalse(report['restart_verified'])

    def test_locked_water_snapshot_reports_data_acceptance_and_restored_balance(self):
        block = Block.at(0.001, 0.001)
        store = Store(self.directory / 'world.sqlite3')
        original = store.commit({
            'block_id': block.id, 'terrain': {'values_m': [1]},
            'landcover': {'classes': [80]}, 'osm': {'features': [], 'sources': []},
            'resources': {'steel_total': 100}, 'playable': False,
            'generation_issues': ['water_solver_not_implemented'],
        })
        store.consume(block.id, 25)
        process = Mock(return_value=Mock(returncode=0))
        self.run_verifier(process)
        self.assertEqual(process.call_args.kwargs['timeout'], 3700)
        self.assertEqual(process.call_args.args[0][-2:], ['--wait-seconds', '3600'])
        report = json.loads(self.report_path.read_text(encoding='utf-8'))
        self.assertEqual(report['acceptance'], 'data_ready_generation_blocked')
        self.assertTrue(report['restart_verified'])
        self.assertTrue(report['snapshot_reused'])
        self.assertFalse(report['playable'])
        self.assertEqual(report['revision'], original['revision'])
        self.assertEqual(report['steel_remaining'], 75)


if __name__ == '__main__':
    unittest.main()
