"""The failure archive must retain the exact case even before a server starts."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from tools import verify_online_residents, verify_resident_exits


class ResidentExitEvidenceTests(unittest.TestCase):
    def test_authentication_failure_keeps_seed_and_case(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            argv = ['verify', '--godot', 'missing-godot', '--seed', '771',
                    '--udp-profile', 'lossy', '--exit-mode', 'network']
            with patch.object(verify_online_residents, 'ROOT', root), \
                    patch('sys.argv', argv), \
                    patch.object(verify_online_residents, 'request', side_effect=OSError('identity offline')):
                with self.assertRaisesRegex(OSError, 'identity offline'):
                    verify_online_residents.main()
            reports = list(root.glob('.cache/online-residents/*/summary.json'))
            self.assertEqual(len(reports), 1)
            report = json.loads(reports[0].read_text())
            self.assertFalse(report['passed'])
            self.assertFalse(report['complete'])
            self.assertEqual(report['seed'], 771)
            self.assertEqual(report['exit_mode'], 'network')
            self.assertEqual(report['udp_profile'], 'lossy')

    def test_matrix_keeps_failure_when_later_iteration_passes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            calls = []

            def run(command, **kwargs):
                index = len(calls)
                calls.append(command)
                output = root / f'case-{index}'
                output.mkdir()
                (output / 'summary.json').write_text(json.dumps({'passed': index == 1}))
                kwargs['stdout'].write(f'ONLINE_RESIDENTS_OUTPUT {output}\n')
                # Even a misleading zero process exit cannot override the failed report.
                return type('Result', (), {'returncode': 0})()

            argv = ['verify', '--godot', 'godot', '--repeat', '2', '--modes', 'network',
                    '--seed', '880', '--headless', '--docker', '--backend-image', 'test:backend']
            with patch.object(verify_resident_exits, 'ROOT', root), \
                    patch('sys.argv', argv), patch.object(verify_resident_exits.subprocess, 'run', side_effect=run):
                self.assertEqual(verify_resident_exits.main(), 1)
            report = json.loads(next(root.glob('.cache/resident-exit-matrix/*/summary.json')).read_text())
            self.assertTrue(report['complete'])
            self.assertFalse(report['passed'])
            self.assertEqual([r['passed'] for r in report['runs']], [False, True])
            self.assertEqual([r['seed'] for r in report['runs']], [880, 881])
            for command in calls:
                self.assertNotIn('--visual', command)
                self.assertIn('--docker', command)
                self.assertEqual(command[command.index('--backend-image') + 1], 'test:backend')
            self.assertEqual(report['runs'][0]['command'], calls[0])

    def test_headless_window_case_is_rejected_before_launch(self):
        with patch('sys.argv', ['verify', '--godot', 'godot', '--headless', '--modes', 'window']), \
                patch.object(verify_resident_exits.subprocess, 'run') as launch:
            with self.assertRaises(SystemExit) as error:
                verify_resident_exits.main()
            self.assertEqual(error.exception.code, 2)
            launch.assert_not_called()


if __name__ == '__main__':
    unittest.main()
