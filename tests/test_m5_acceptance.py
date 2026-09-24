import copy
import json
import unittest
from unittest.mock import Mock, patch
from tools.summarize_m5 import byte_count, matching_views, metric_summary, observer_continuity, parse_metrics, report, summarize_samples
from tools.verify_m5_ui import assert_sample, physical_control_center, scrap_total


class M5AccountingTests(unittest.TestCase):
    def test_client_window_startup_is_bounded_and_pid_scoped(self):
        from tools.verify_m5_ui import wait_client_window
        windows = Mock(side_effect=[[(1, 999, 'unrelated')], [(2, 42, 'game')]])
        with patch('tools.verify_m5_ui.time.sleep'):
            self.assertEqual(wait_client_window(42, windows), 2)
        with self.assertRaises(TimeoutError): wait_client_window(42, lambda: [], timeout=0)

    def test_logical_lobby_controls_scale_to_os_pixels_and_reject_outside(self):
        dimensions = {'width': 922, 'height': 614}
        self.assertEqual(physical_control_center({'x': 576, 'y': 361}, [1152, 768], dimensions), (461, 289))
        with self.assertRaises(ValueError):
            physical_control_center({'x': 1200, 'y': 361}, [1152, 768], dimensions)
        with self.assertRaises(ValueError):
            physical_control_center({'x': 10, 'y': 10}, [0, 0], dimensions)

    def state(self):
        return {'resources': {'scrap': 80}, 'inventory': {'scrap': 5, 'alloy': 2}, 'residents': {'r': {}},
                'field': {'online': True, 'generation': 'g', 'budget': 12, 'revision': 2,
                          'snapshot': {'stock': 4, 'dropped': 0, 'delivered': 7,
                                       'units': {'r': {'cargo': 1, 'reserved': False}}}},
                'construction': {'buildings': {'b': {'cost': 4, 'status': 'completed'}}},
                'industry': {'order': {'phase': 'input'}}}

    def test_world_conservation_includes_buildings_processing_and_products(self):
        state = self.state()
        self.assertEqual(scrap_total(state), 100)
        initial = {'total': 100, 'residents': ['r'], 'generation': 'g'}
        assert_sample(state, initial)
        # Move one real input escrow into one real output, never duplicate both.
        state['industry']['order']['phase'] = 'idle'
        state['inventory']['alloy'] += 1
        assert_sample(state, initial)
        state['inventory']['alloy'] += 1
        with self.assertRaises(AssertionError): assert_sample(state, initial)

    def test_same_total_does_not_hide_generation_or_field_escrow_failure(self):
        state = self.state()
        initial = {'total': 100, 'residents': ['r'], 'generation': 'g'}
        state['field']['generation'] = 'new'
        with self.assertRaises(AssertionError): assert_sample(state, initial)
        state['field']['generation'] = 'g'
        state['field']['budget'] += 1
        with self.assertRaises(AssertionError): assert_sample(state, initial)

    def test_delivery_progress_is_not_hidden_by_simultaneous_processing(self):
        from tools.verify_m5_ui import delivery_advanced
        before = self.state()
        after = copy.deepcopy(before)
        after['field']['revision'] += 1
        after['field']['snapshot']['delivered'] += 2
        after['inventory']['alloy'] += 1
        self.assertTrue(delivery_advanced(before, after))
        after['field']['generation'] = 'different'
        self.assertFalse(delivery_advanced(before, after))
        after = copy.deepcopy(before)
        after['inventory']['scrap'] += 1
        self.assertFalse(delivery_advanced(before, after))

    def test_sleep_counts_remaining_cargo_not_retired_stock(self):
        state = self.state()
        state['dormant_field'] = {'units': state['field']['snapshot']['units']}
        state['resources']['scrap'] += state['field']['snapshot']['stock']
        del state['field']
        self.assertEqual(scrap_total(state), 100)


class M5ReportTests(unittest.TestCase):
    def test_window_p95_keeps_slow_outliers_and_does_not_average_percentiles(self):
        rows = [{'tick': {'count': 60, 'p50': 1, 'p95': 2, 'max': 3}},
                {'tick': {'count': 2, 'p50': 1, 'p95': 90, 'max': 100}}]
        result = metric_summary(rows, 'tick')
        self.assertEqual(result['max_window_p95_ms'], 90)
        self.assertEqual(result['observations'], 62)
        self.assertIsNone(metric_summary(rows, 'missing'))
        rows[0]['tick']['p95'] = float('nan')
        with self.assertRaises(ValueError): metric_summary(rows, 'tick')

    def test_missing_evidence_never_passes(self):
        result = report({'passed': True, 'wall_seconds': 1800}, '', ['', ''], [])
        self.assertFalse(result['current_tier_passed'])
        self.assertFalse(result['checks']['runtime_coverage'])
        self.assertFalse(result['checks']['server_navigation_ms'])
        self.assertFalse(result['m5_complete'])

    def test_observer_brief_join_does_not_count_as_dual_client_soak(self):
        samples = [{'unix_ms': 0}, {'unix_ms': 20000}]
        rows = [{'unix_ms': i * 1000, 'running': True, 'players': 2, 'view': {'checkpoint': i}}
                for i in range(21)]
        self.assertTrue(observer_continuity(rows, samples))
        self.assertFalse(observer_continuity(rows[:4], samples))
        rows[10]['running'] = False
        self.assertTrue(observer_continuity(rows, samples))
        for row in rows[5:15]: row['running'] = False
        self.assertFalse(observer_continuity(rows, samples))

    def test_corrupt_metrics_are_rejected_not_skipped(self):
        with self.assertRaises(json.JSONDecodeError): parse_metrics('CAPACITY_SAMPLE {bad}\n')

    def test_client_views_compare_same_revisions(self):
        view = {'checkpoint': 3, 'task_revision': 1, 'inventory': {'scrap': 2},
                'industry': {'revision': 7}, 'construction': {'revision': 2}}
        owner = [{'running': True, 'view': view}]
        observer = copy.deepcopy(owner)
        self.assertEqual(matching_views(owner, observer)['matching_revisions'], 1)
        observer[0]['view']['inventory']['scrap'] = 3
        self.assertEqual(len(matching_views(owner, observer)['mismatches']), 1)
        observer[0]['view']['checkpoint'] = 4
        self.assertEqual(matching_views(owner, observer)['mismatches'], [])

    def test_four_client_report_checks_every_observer(self):
        from tools.summarize_m5 import BUDGETS
        metric = {'count': 60, 'p50': 1, 'p95': 2, 'max': 3}
        def rows(observer):
            result = []
            for i in range(1801):
                row = {'unix_ms': i * 1000, 'window_ms': 1000, 'steady': True,
                       'running': True, 'players': 4, 'camera_distance': 16 if i % 2 else 44,
                       'render': {'gpu_resource_bytes': 1000}, 'frame_interval_ms': metric,
                       'view': {'checkpoint': i, 'inventory': {'scrap': 2}}}
                for key in BUDGETS: row[key] = dict(metric, p95=.5)
                if observer == 3 and i == 900: row['view']['inventory']['scrap'] = 3
                result.append('CAPACITY_SAMPLE ' + json.dumps(row))
            return '\n'.join(result)
        samples = [{'unix_ms': i * 1000, 'seconds': i, 'clients_rss': [1, 2, 3, 4],
                    'docker': {'NetIO': f'{i}kB / {i * 2}kB', 'MemUsage': '250MiB / 32GiB'}} for i in range(0, 1801, 10)]
        good = rows(0)
        soak = {'passed': True, 'wall_seconds': 1800, 'players': 4}
        self.assertTrue(report(soak, good, [good] * 4, samples)['current_tier_passed'])
        bad = report(soak, good, [good, good, good, rows(3)], samples)
        self.assertFalse(bad['checks']['client_agreement'])
        with self.assertRaises(ValueError): report(soak, good, [good] * 2, samples)
        short = '\n'.join(good.splitlines()[:10])
        self.assertFalse(report(soak, good, [good, good, good, short], samples)['checks']['observer_continuity'])
        samples[-1]['clients_rss'] = [1, 2]
        with self.assertRaises(ValueError): summarize_samples(samples)

    def test_counter_reset_or_empty_interval_is_not_network_success(self):
        rows = [{'seconds': 1, 'clients_rss': [1, 2], 'docker': {'NetIO': '10kB / 20kB', 'MemUsage': '2MiB / 32GiB'}},
                {'seconds': 11, 'clients_rss': [2, 3], 'docker': {'NetIO': '20kB / 40kB', 'MemUsage': '3MiB / 32GiB'}}]
        self.assertEqual(summarize_samples(rows)['server_send_bytes_per_second'], 2000)
        rows[1]['docker']['NetIO'] = '1kB / 2kB'
        with self.assertRaises(ValueError): summarize_samples(rows)
        self.assertEqual(byte_count('1.5MiB'), 1.5 * 1024**2)
        with self.assertRaises(ValueError): byte_count('unknown')


if __name__ == '__main__': unittest.main()
