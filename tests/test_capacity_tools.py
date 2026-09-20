import unittest
from tools.summarize_capacity import bytes_value, summarize


class CapacitySummaryTests(unittest.TestCase):
    def test_docker_si_and_binary_units_remain_distinct(self):
        self.assertEqual(bytes_value('1 MB'), 1000000)
        self.assertEqual(bytes_value('1MiB'), 1048576)
        self.assertEqual(bytes_value('250kB'), 250000)
        with self.assertRaises(ValueError): bytes_value('bad')

    def test_failed_run_cannot_be_reported_as_capacity(self):
        with self.assertRaises(ValueError): summarize({'passed': False}, [])

    def test_window_percentiles_and_network_deltas(self):
        def sample(t, tx):
            return {'elapsed': t, 'containers': [
                {'Name': 'fixture-block', 'CPUPerc': '25%', 'MemUsage': '200MiB / 1GiB', 'NetIO': f'1kB / {tx}kB'},
                {'Name': 'fixture-go', 'CPUPerc': '1%', 'MemUsage': '10MiB / 1GiB', 'NetIO': '0B / 0B'}]}
        runtime = {'passed': True, 'scope': 'fixture', 'environment': {}, 'cases': [
            {'passed': True, 'blocks': 1, 'players_per_block': 2, 'stats': [sample(1, 10), sample(3, 14)],
             'metrics': [[{'engine_physics_ms': {'p95': 2}, 'resident_step_ms': {'p95': .1},
                          'field_http_ms': {'max': 30}, 'counters': {'resident_payload_bytes': 8000}}]]}]}
        residents = [{'results': [{'terrain_collision': True, 'residents': 3, 'accounted': 100000,
                                   'delivered': 3, 'p95_ms': .1, 'max_ms': .2, 'samples': 2280}]}]
        result = summarize(runtime, residents)
        self.assertEqual(result['runtime'][0]['block_net_tx_bytes_sec_mean'], 2000)
        self.assertEqual(result['runtime'][0]['resident_step_max_window_p95_ms'], .1)
        self.assertEqual(result['runtime'][0]['godot_memory_mib_range'], [200, 200])
        residents[0]['results'][0]['delivered'] = 0
        with self.assertRaises(ValueError): summarize(runtime, residents)


if __name__ == '__main__': unittest.main()
