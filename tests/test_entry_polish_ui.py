"""Read-only acceptance sampling and guarded input retries; no live UI or services."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
from tools.verify_entry_polish_ui import PolishRun, latest_sample


class EntryPolishTests(unittest.TestCase):
    def test_sample_waits_for_requested_mode_instead_of_accepting_stale_metrics(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log = root / 'client-0.log'
            run = SimpleNamespace(runtime_path=root / 'runtime.json', clients=[42])
            def row(mode):
                return 'CAPACITY_SAMPLE ' + json.dumps({'unix_ms': 2000, 'entry_layout': {'mode': mode}}) + '\n'
            log.write_text(row(1), encoding='utf-8')
            with patch('tools.verify_entry_polish_ui.time.sleep', side_effect=lambda _: log.write_text(row(2), encoding='utf-8')) as wait:
                result = latest_sample(run, 42, after=1000, mode=2)
            self.assertEqual(result['entry_layout']['mode'], 2)
            self.assertEqual(wait.call_count, 1)

    def test_only_foreground_refusal_can_retry_input(self):
        with tempfile.TemporaryDirectory() as directory:
            run = PolishRun.__new__(PolishRun)
            run.output, run.owner, run.actions = Path(directory), 42, []
            denied = subprocess.CompletedProcess([], 1, '', 'refusing input to an unfocused client')
            success = subprocess.CompletedProcess([], 0, '', '')
            with patch('tools.verify_entry_polish_ui.subprocess.run', side_effect=[denied, success]) as execute, patch('tools.verify_entry_polish_ui.time.sleep'):
                run.ui('mode', '--key', 51)
            self.assertEqual(execute.call_count, 2)
            self.assertEqual(len(run.actions), 1)
            self.assertTrue((run.output / 'mode-attempt-0.log').exists())
            failure = subprocess.CompletedProcess([], 1, '', 'unknown error after possible input delivery')
            with patch('tools.verify_entry_polish_ui.subprocess.run', return_value=failure) as execute:
                with self.assertRaises(RuntimeError): run.ui('command', '--click', 100, 100)
            self.assertEqual(execute.call_count, 1, 'Never replay a possibly delivered economic command')


if __name__ == '__main__': unittest.main()
