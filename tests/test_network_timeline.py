import json
from pathlib import Path
import tempfile
import unittest

from tools.network_timeline import write_timeline


class NetworkTimelineTests(unittest.TestCase):
    def test_merge_preserves_unknown_cause_and_source(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            a = {'unix_ms': 20, 'mono_ms': 5, 'event': 'transport_peer_disconnected',
                 'cause': 'unknown_enet_signal'}
            b = {'unix_ms': 10, 'mono_ms': 99, 'event': 'active_reject', 'reason': 'admission_timeout'}
            (path / 'server.log').write_text('NETWORK_TRACE ' + json.dumps(a) + '\n')
            (path / 'client.log').write_text('noise\nNETWORK_TRACE ' + json.dumps(b) + '\n')
            events = write_timeline(path)
            self.assertEqual([e['unix_ms'] for e in events], [10, 20])
            self.assertEqual(events[0]['source'], 'client.log')
            self.assertEqual(events[0]['line'], 2)
            self.assertEqual(events[1]['cause'], 'unknown_enet_signal')
            self.assertEqual(len((path / 'network-timeline.jsonl').read_text().splitlines()), 2)

    def test_partial_and_non_event_lines_do_not_break_failure_archive(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            (path / 'server.log').write_text('NETWORK_TRACE {\nNETWORK_TRACE []\nNETWORK_TRACE {}\n')
            self.assertEqual(write_timeline(path), [])
