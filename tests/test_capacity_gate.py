import copy
import math
import unittest
from tools.assess_capacity import assess


def fixtures():
    rows = {'engine_physics_ms': {'p95': 2}, 'resident_step_ms': {'p95': .2},
            'navigation_ms': {'p95': .1}, 'field_http_ms': {'p95': 20},
            'field_checkpoint_commit_ms': {'p95': 25}, 'player_checkpoint_commit_ms': {'p95': 30}}
    runtime = {'passed': True, 'cases': []}
    for players in [1, 2, 4, 8]:
        for repetition in range(2):
            runtime['cases'].append({'blocks': 1, 'players_per_block': players, 'repeat': repetition,
                'passed': True, 'duration': 30, 'metrics': [[dict(copy.deepcopy(rows), players=players, phase='running', uptime_ms=t * 1000) for t in range(30)]],
                'stats': [{'elapsed': t, 'containers': [{'Name': 'fixture-block', 'MemUsage': '250MiB / 1GiB', 'NetIO': f'0B / {t * 1000}B'}]} for t in [1, 2, 3]]})
    residents = [{'results': [{'terrain_collision': terrain, 'residents': count, 'accounted': 100000,
                              'delivered': 5, 'samples': 2280, 'p95_ms': 1, 'max_ms': 3}
                             for terrain in [False, True] for count in [1, 3, 16, 64, 128, 256]]} for _ in range(3)]
    buildings = [{'display': 'windows', 'results': [
        {'buildings': count, 'colliders': count, 'snapshot_restored': True, 'collision_hit': True,
         'install': {'samples': 20, 'p95_ms': 5}, 'refresh': {'samples': 20, 'p95_ms': 1},
         'frame': {'samples': 300, 'p95_ms': 17}} for count in [1, 8, 32, 64]]} for _ in range(3)]
    return runtime, residents, buildings


class CapacityGateTests(unittest.TestCase):
    def test_success_does_not_grant_capacity(self):
        result = assess(*fixtures())
        self.assertTrue(result['passed'])
        self.assertEqual(len(result['cases']), 20)
        self.assertFalse(result['production_capacity_changed'])

    def test_missing_nan_short_failed_and_duplicate_runs_fail_closed(self):
        for damage in ['missing', 'nan', 'short', 'failed', 'duplicate', 'gap', 'membership', 'partial']:
            with self.subTest(damage=damage):
                runtime, residents, buildings = fixtures()
                case = runtime['cases'][0]
                if damage == 'missing':
                    for row in case['metrics'][0]: del row['navigation_ms']
                elif damage == 'partial': del case['metrics'][0][0]['resident_step_ms']
                elif damage == 'nan': case['metrics'][0][0]['engine_physics_ms']['p95'] = math.nan
                elif damage == 'short': case['duration'] = 29
                elif damage == 'failed': case['passed'] = False
                elif damage == 'gap': case['metrics'][0][1]['uptime_ms'] = 99999
                elif damage == 'membership': case['metrics'][0][1]['players'] = 0
                else: runtime['cases'][1]['repeat'] = 0
                result = assess(runtime, residents, buildings)
                self.assertFalse(result['passed'])
                self.assertFalse(result['cases'][0]['passed'])

    def test_network_peak_is_not_hidden_by_average(self):
        runtime, residents, buildings = fixtures()
        runtime['cases'][0]['stats'][2]['containers'][0]['NetIO'] = '0B / 300kB'
        row = assess(runtime, residents, buildings)['cases'][0]
        self.assertFalse(row['passed'])
        self.assertIn('tx_bytes_sec', row['violations'])

    def test_resident_conservation_and_building_graphics_are_required(self):
        runtime, residents, buildings = fixtures()
        residents[0]['results'][0]['accounted'] -= 1
        buildings[0]['display'] = 'headless'
        result = assess(runtime, residents, buildings)
        self.assertFalse(result['passed'])
        self.assertFalse(next(r for r in result['cases'] if r['dimension'] == 'residents_plain')['passed'])
        self.assertFalse(next(r for r in result['cases'] if r['dimension'] == 'buildings')['passed'])

    def test_one_slow_repeat_cannot_be_hidden_by_median(self):
        runtime, residents, buildings = fixtures()
        residents[2]['results'][0]['p95_ms'] = 2.1
        result = assess(runtime, residents, buildings)
        self.assertFalse(result['passed'])
        row = next(r for r in result['cases'] if r['dimension'] == 'residents_plain')
        self.assertEqual(row['metrics']['step_p95_ms'], 2.1)


if __name__ == '__main__': unittest.main()
