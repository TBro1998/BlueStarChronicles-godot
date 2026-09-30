import copy
import math
import unittest
from tools.assess_fleet_capacity import assess, counter_rates


def run(send, vehicle_bytes, image='sha256:abc', players=4, seconds=300):
    counters = {'resident_publishes': 5, 'resident_messages': 5 * players, 'resident_payload_bytes': 40000 + vehicle_bytes}
    if vehicle_bytes: counters['resident_vehicle_payload_bytes'] = vehicle_bytes
    return {'image': image, 'players': players,
            'system': {'span_seconds': seconds, 'max_sample_gap_seconds': 3.0,
                       'server_send_bytes_per_second': send, 'max_interval_send_bytes_per_second': send * 1.1},
            'server_rows': [{'steady': True, 'window_ms': 1000, 'counters': dict(counters)} for _ in range(seconds)]}


def fixtures():
    fleet = {'vehicles': {f'v{owner}{i}': {'owner': f'player-{owner}', 'status': 'ready'} for owner in range(4) for i in range(3)}}
    return run(100000, 0), run(104000, 8400), fleet


class FleetCapacityTests(unittest.TestCase):
    def test_a_measured_fleet_inside_the_budget_passes_with_its_scope_stated(self):
        result = assess(*fixtures())
        self.assertTrue(result['passed'], result['checks'])
        self.assertEqual(result['wire_increment_bytes_per_second'], 4000)
        self.assertEqual(result['variant_vehicle_bytes_per_peer_second'], 2100)
        self.assertIn('attribution only', result['variant_scope'])

    def test_damaged_evidence_fails_closed(self):
        expected = {'empty_fleet': 'fleet_loaded', 'no_census': 'fleet_loaded', 'uneven_owners': 'fleet_loaded',
                    'still_building': 'fleet_loaded', 'other_image': 'same_image', 'no_image': 'same_image',
                    'short': 'sample_coverage', 'gap': 'sample_coverage', 'no_samples': 'sample_coverage',
                    'no_rows': 'sample_coverage', 'baseline_had_vehicles': 'baseline_has_no_fleet',
                    'cadence': 'run_agreement', 'three_players': 'same_roster'}
        for damage, check in expected.items():
            with self.subTest(damage=damage):
                baseline, fleet, observation = fixtures()
                if damage == 'empty_fleet': observation = {'vehicles': {}}
                elif damage == 'no_census': observation = None
                elif damage == 'uneven_owners': observation['vehicles']['v00']['owner'] = 'player-1'
                elif damage == 'still_building':
                    for id in ['v00', 'v01', 'v10']: observation['vehicles'][id]['status'] = 'building'
                elif damage == 'other_image': fleet['image'] = 'sha256:def'
                elif damage == 'no_image': baseline['image'] = fleet['image'] = ''
                elif damage == 'short': fleet['system']['span_seconds'] = 100
                elif damage == 'gap': baseline['system']['max_sample_gap_seconds'] = 30
                elif damage == 'no_samples': fleet['system'] = None
                elif damage == 'no_rows': fleet['server_rows'] = []
                elif damage == 'baseline_had_vehicles': baseline['server_rows'][7]['counters']['resident_vehicle_payload_bytes'] = 90
                elif damage == 'cadence':
                    for row in fleet['server_rows']: row['counters']['resident_messages'] = 12
                else: baseline, fleet = run(100000, 0, players=3), run(104000, 8400, players=3)
                result = assess(baseline, fleet, observation)
                self.assertFalse(result['passed'])
                self.assertFalse(result['checks'][check], result['checks'])
                self.assertIn('not established', result['capacity_claim'])

    def test_the_variant_counter_cannot_clear_the_wire_budget(self):
        baseline, fleet, observation = fixtures()
        fleet['system']['max_interval_send_bytes_per_second'] = 128001
        result = assess(baseline, fleet, observation)
        self.assertFalse(result['checks']['absolute_tier'])
        self.assertTrue(result['checks']['increment_matches_benchmark'])
        self.assertFalse(result['passed'])

    def test_an_over_budget_run_is_not_excused_by_a_small_increment(self):
        baseline, fleet, observation = fixtures()
        baseline['system']['max_interval_send_bytes_per_second'] = 127000
        fleet['system']['max_interval_send_bytes_per_second'] = 131000
        result = assess(baseline, fleet, observation)
        self.assertTrue(result['checks']['increment_differenced'])
        self.assertFalse(result['checks']['absolute_tier'])
        self.assertEqual(result['baseline_peak_send_bytes_per_second'], 127000)

    def test_increment_bounds(self):
        for send, vehicle_bytes, check in [(100000, 8400, 'increment_differenced'), (90000, 8400, 'increment_differenced'),
                                           (111000, 8400, 'increment_differenced'), (104000, 0, 'vehicle_increment_present'),
                                           (104000, 2000, 'increment_matches_benchmark'), (104000, 20000, 'increment_matches_benchmark'),
                                           (104000, 20000, 'vehicle_increment_present')]:
            with self.subTest(send=send, vehicle_bytes=vehicle_bytes, check=check):
                baseline, _, observation = fixtures()
                result = assess(baseline, run(send, vehicle_bytes), observation)
                self.assertEqual(result['checks'][check], send == 100000, result)
                self.assertEqual(result['passed'], False if send != 100000 else result['passed'])

    def test_warmup_windows_and_bad_counters(self):
        rows = [{'steady': False, 'window_ms': 1000, 'counters': {'resident_vehicle_payload_bytes': 66672}},
                {'steady': True, 'window_ms': 1000, 'counters': {'resident_vehicle_payload_bytes': 8000}},
                {'steady': True, 'window_ms': 1000, 'counters': {}}]
        rates, seconds = counter_rates(rows)
        self.assertEqual((rates['resident_vehicle_payload_bytes'], seconds), (4000, 2))
        bad = copy.deepcopy(rows)
        bad[1]['counters']['resident_vehicle_payload_bytes'] = math.nan
        with self.assertRaises(ValueError): counter_rates(bad)



class FleetEvidenceTests(unittest.TestCase):
    def test_every_player_gets_three_distinct_non_walker_templates_and_the_block_a_mix(self):
        from tools.fleet_workload import TEMPLATES, templates_for
        chosen = [templates_for(i) for i in range(4)]
        self.assertTrue(all(len(set(t)) == 3 and 'walker' not in t for t in chosen))
        self.assertEqual({t for ts in chosen for t in ts}, set(TEMPLATES))

    def test_factory_candidates_stay_inside_the_grid_and_within_reach(self):
        from tools.fleet_workload import factory_candidates
        for cell in ([16, 16], [2, 2], [30, 30], [3, 29]):
            candidates = list(factory_candidates(cell))
            self.assertTrue(candidates)
            for (x, y), rotation in candidates:
                self.assertTrue(2 <= x <= 30 and 2 <= y <= 30 and rotation in (0, 1))
                self.assertLessEqual(math.hypot(x - cell[0], y - cell[1]) * 2, 7.3)
                self.assertGreaterEqual(max(abs(x - cell[0]), abs(y - cell[1])), 2)

    def test_goal_cycle_alternates_far_points_and_falls_back_to_other_pairs(self):
        from tools.fleet_workload import GOAL_PAIRS, goal_cycle
        cycle = goal_cycle(1)
        self.assertEqual(cycle[:2], [list(p) for p in GOAL_PAIRS[1]])
        self.assertEqual(len(cycle), 2 * len(GOAL_PAIRS))
        self.assertGreater(math.dist(*cycle[:2]), 20)
        self.assertEqual(goal_cycle(5), goal_cycle(1))

    def test_census_and_torn_status(self):
        from tools.fleet_workload import parse_status, vehicle_census
        state = {'industry': {'vehicles': {'v1': {'owner': 'a', 'status': 'ready', 'pos': [1, 2, 3]}}}}
        self.assertEqual(vehicle_census(state), {'vehicles': {'v1': {'owner': 'a', 'status': 'ready'}}})
        self.assertEqual(vehicle_census({}), {'vehicles': {}})
        self.assertIsNone(parse_status('{"answers": 1, "err'))
        self.assertIsNone(parse_status('[]'))
        self.assertEqual(parse_status('{"answers": 2}')['answers'], 2)

    def test_proc_net_dev_excludes_loopback(self):
        from tools.fleet_workload import parse_net_dev
        text = '\n'.join(["Inter-|   Receive                                                |  Transmit",
                          " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed",
                          "    lo:  900 9 0 0 0 0 0 0  900 9 0 0 0 0 0 0",
                          "  eth0: 1000 10 0 0 0 0 0 0 5000 50 0 0 0 0 0 0", ""])
        self.assertEqual(parse_net_dev(text), {'rx_bytes': 1000, 'tx_bytes': 5000})

    def test_window_slicing_and_exact_ten_second_peak(self):
        from tools.fleet_acceptance import in_window, wire_rates, worst_census
        window = {'start_unix_ms': 100, 'end_unix_ms': 200}
        self.assertEqual([in_window({'unix_ms': t}, window) for t in (99, 100, 200, 201)], [False, True, True, False])
        self.assertFalse(in_window({}, window))
        # 1000 B/s steady, with one 3 s burst of 10000 B/s starting at t=30.
        samples, sent = [], 0
        for step in range(0, 61, 3):
            samples.append({'seconds': float(step), 'net': {'tx_bytes': sent}})
            sent += 30000 if step == 30 else 3000
        rates = wire_rates(samples)
        self.assertAlmostEqual(rates['send_bytes_per_second'], (sent - 3000) / 60)
        # The burst is spread over the >=10 s span (12 s here), not reported as 10000 B/s.
        self.assertAlmostEqual(rates['peak_send_bytes_per_second'], (30000 + 3 * 3000) / 12)
        self.assertIsNone(wire_rates(samples[:3]))
        self.assertIsNone(wire_rates([{'seconds': 0}, {'seconds': 20}]))
        samples[4]['net']['tx_bytes'] = 0
        with self.assertRaises(ValueError): wire_rates(samples)
        loaded = fixtures()[2]
        partial = {'vehicles': dict(list(loaded['vehicles'].items())[:6])}
        self.assertIs(worst_census([loaded, partial], 4), partial)
        self.assertIs(worst_census([loaded, loaded], 4), loaded)
        self.assertIsNone(worst_census([], 4))


if __name__ == '__main__': unittest.main()
