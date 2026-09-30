"""Judge a 4-player fleet soak against the 128 KB/s send budget.

Vehicles are a separate capacity dimension (DEVELOPMENT_PLAN rule 7), so this
never feeds summarize_m5.report()'s tier verdict. Input is one baseline run
(no vehicles) and one fleet run (12 vehicles) from the same image, plus a
census of the authoritative vehicle catalogue read during the fleet run.

Two meters with different jobs:
- Docker NetIO differencing (fleet minus baseline) is the only wire figure and
  the only one that can pass or fail the budget.
- resident_vehicle_payload_bytes counts uncompressed Variant bytes per
  recipient. It proves the vehicle traffic exists and is attributed to the
  vehicle rows; it never clears a budget on its own.
Every check fails closed: a missing figure is a failed check, not a pass.
"""
from __future__ import annotations
import math

BENCHMARK_PER_PEER = 2090.0  # B/s, uncompressed, CAPACITY.md vehicle table
VARIANT_SCOPE = 'uncompressed Variant bytes per recipient; attribution only, not ENet wire bytes'


def counter_rates(rows):
    """Mean per-second rate of every counter across steady server windows."""
    steady = [r for r in rows if r.get('steady') and r.get('window_ms', 0) > 0]
    seconds = sum(r['window_ms'] for r in steady) / 1000.0
    if seconds <= 0: return {}, 0.0
    totals = {}
    for row in steady:
        for key, value in row.get('counters', {}).items():
            if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
                raise ValueError('Invalid counter: ' + key)
            totals[key] = totals.get(key, 0) + value
    return {key: value / seconds for key, value in totals.items()}, seconds


def census(observation, players):
    vehicles = list(observation.get('vehicles', {}).values()) if isinstance(observation, dict) else []
    owners = {}
    for v in vehicles: owners[v.get('owner')] = owners.get(v.get('owner'), 0) + 1
    ready = sum(v.get('status') not in ('building', 'arriving', 'wrecked') for v in vehicles)
    return {'vehicles': len(vehicles), 'owners': owners, 'ready': ready,
            'loaded': len(vehicles) == 12 and len(owners) == players and all(n == 3 for n in owners.values()) and ready >= 10}


def assess(baseline, fleet, observation, budget=128000.0, incremental_cap=10000.0,
           benchmark_band=(0.5, 2.0), agreement=0.05, min_span=240.0, max_gap=5.0):
    players = fleet.get('players')
    systems = [baseline.get('system'), fleet.get('system')]
    base_rates, base_seconds = counter_rates(baseline.get('server_rows', []))
    fleet_rates, fleet_seconds = counter_rates(fleet.get('server_rows', []))
    loaded = census(observation, players)
    checks = {}
    checks['same_image'] = bool(baseline.get('image')) and baseline.get('image') == fleet.get('image')
    checks['same_roster'] = players == 4 and baseline.get('players') == players
    checks['sample_coverage'] = all(s is not None and s['span_seconds'] >= min_span and s['max_sample_gap_seconds'] <= max_gap
                                    for s in systems) and min(base_seconds, fleet_seconds) >= min_span * 0.9
    checks['fleet_loaded'] = loaded['loaded']
    checks['baseline_has_no_fleet'] = base_seconds > 0 and base_rates.get('resident_vehicle_payload_bytes', 0) == 0
    peak = systems[1]['max_interval_send_bytes_per_second'] if systems[1] else None
    checks['absolute_tier'] = peak is not None and peak <= budget
    vehicle_rate = fleet_rates.get('resident_vehicle_payload_bytes', 0.0)
    per_peer = vehicle_rate / players if players else 0.0
    checks['vehicle_increment_present'] = fleet_seconds > 0 and 0 < vehicle_rate <= incremental_cap
    low, high = benchmark_band
    checks['increment_matches_benchmark'] = low * BENCHMARK_PER_PEER <= per_peer <= high * BENCHMARK_PER_PEER
    wire = None
    if all(systems):
        wire = systems[1]['server_send_bytes_per_second'] - systems[0]['server_send_bytes_per_second']
    # Docker counters are rounded; a small negative difference is noise, a large
    # one means the runs are not comparable.
    noise = 0.02 * systems[0]['server_send_bytes_per_second'] if systems[0] else 0.0
    checks['increment_differenced'] = wire is not None and -noise <= wire <= incremental_cap
    cadence = {}
    for key in ('resident_publishes', 'resident_messages'):
        a, b = base_rates.get(key, 0.0), fleet_rates.get(key, 0.0)
        cadence[key] = {'baseline': a, 'fleet': b}
        cadence[key]['agrees'] = a > 0 and abs(b - a) / a <= agreement
    checks['run_agreement'] = all(c['agrees'] for c in cadence.values())
    return {'passed': all(checks.values()), 'checks': checks, 'budget_bytes_per_second': budget,
            'fleet_peak_send_bytes_per_second': peak,
            'baseline_peak_send_bytes_per_second': systems[0]['max_interval_send_bytes_per_second'] if systems[0] else None,
            'wire_increment_bytes_per_second': wire,
            'wire_scope': 'Docker NetIO fleet minus baseline mean send rate; rounded counters, ENet and HTTP mixed',
            'variant_vehicle_bytes_per_second': vehicle_rate, 'variant_vehicle_bytes_per_peer_second': per_peer,
            'variant_scope': VARIANT_SCOPE, 'benchmark_per_peer': BENCHMARK_PER_PEER,
            'cadence': cadence, 'census': loaded,
            'capacity_claim': '4 players + 12 vehicles within budget' if all(checks.values()) else 'not established; keep the fleet limitation'}
