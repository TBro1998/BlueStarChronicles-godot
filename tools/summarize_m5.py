"""Summarize M5 evidence for the declared tier without accepting missing samples.

Window percentiles are NOT recomputed into a fictitious whole-run percentile.
All extrema include slow windows. Steady windows (10s after running) and other
windows are reported separately. Raw source files remain the source of truth.
"""
from __future__ import annotations
import argparse
import json
import math
from pathlib import Path
import re

BUDGETS = {'engine_physics_ms': 8., 'resident_step_ms': 2., 'navigation_ms': 1.,
           'field_checkpoint_commit_ms': 100., 'player_checkpoint_commit_ms': 100.,
           'field_refill_commit_ms': 100.}


def parse_metrics(text):
    rows = []
    for line in text.splitlines():
        if 'CAPACITY_SAMPLE ' in line:
            row = json.loads(line.split('CAPACITY_SAMPLE ', 1)[1])
            if row.get('window_ms', 0) <= 0: continue
            rows.append(row)
    return rows


def metric_summary(rows, metric):
    values = [r[metric] for r in rows if metric in r and r[metric]['count'] > 0]
    for value in values:
        if any(isinstance(value[key], bool) or not isinstance(value[key], (int, float)) or not math.isfinite(value[key]) or value[key] < 0
               for key in ('count', 'p50', 'p95', 'max')):
            raise ValueError('Invalid non-finite/negative runtime metric: ' + metric)
    if not values: return None
    return {'windows': len(values), 'observations': sum(v['count'] for v in values),
            'max_window_p50_ms': max(v['p50'] for v in values),
            'max_window_p95_ms': max(v['p95'] for v in values), 'max_ms': max(v['max'] for v in values)}


def summarize_runtime(rows):
    steady = [r for r in rows if r.get('steady')]
    keys = sorted({k for r in rows for k, v in r.items() if isinstance(v, dict) and {'count', 'p95', 'p50', 'max'} <= v.keys()})
    return {'samples': len(rows), 'steady_samples': len(steady),
            'all_windows': {k: metric_summary(rows, k) for k in keys},
            'steady_windows': {k: metric_summary(steady, k) for k in keys},
            'gpu_resource_bytes_peak': max((r.get('render', {}).get('gpu_resource_bytes', 0) for r in rows), default=None),
            'render_objects_peak': max((r.get('render', {}).get('objects', 0) for r in rows), default=None),
            'resident_frustum_peak': max((r.get('resident_visibility', {}).get('in_frustum', 0) for r in rows), default=None),
            'far_camera_samples': sum(r.get('camera_distance') == 44 for r in rows),
            'near_camera_samples': sum(r.get('camera_distance') == 16 for r in rows)}


def matching_views(owner, observer):
    def index(rows):
        result = {}
        for row in rows:
            if not row.get('running') or not row.get('view'): continue
            view = row['view']
            key = (view['checkpoint'], view.get('task_revision'), view.get('construction', {}).get('revision'),
                   view.get('industry', {}).get('revision'))
            previous = result.get(key)
            if previous is not None and previous != view:
                raise ValueError('One client changed a view without a revision change')
            result[key] = view
        return result
    a, b = index(owner), index(observer)
    shared = a.keys() & b.keys()
    mismatches = [key for key in shared if a[key] != b[key]]
    return {'matching_revisions': len(shared) - len(mismatches), 'mismatches': sorted(mismatches)}


def byte_count(value):
    match = re.fullmatch(r'\s*([\d.]+)\s*(B|kB|KB|MB|GB|KiB|MiB|GiB)\s*', value)
    if not match: raise ValueError('Unrecognized Docker size: ' + value)
    powers = {'B': 1, 'kB': 1000, 'KB': 1000, 'MB': 1000**2, 'GB': 1000**3,
              'KiB': 1024, 'MiB': 1024**2, 'GiB': 1024**3}
    return float(match[1]) * powers[match[2]]


def summarize_samples(samples):
    if not samples: return None
    sends = [byte_count(row['docker']['NetIO'].split('/')[1]) for row in samples]
    receives = [byte_count(row['docker']['NetIO'].split('/')[0]) for row in samples]
    seconds = samples[-1]['seconds'] - samples[0]['seconds']
    if seconds <= 0: raise ValueError('Sampling interval is empty')
    rates = []
    for i in range(1, len(samples)):
        dt = samples[i]['seconds'] - samples[i - 1]['seconds']
        if dt <= 0 or sends[i] < sends[i - 1] or receives[i] < receives[i - 1]:
            raise ValueError('Time/cumulative network counters regressed')
        rates.append((sends[i] - sends[i - 1]) / dt)
    client_count = len(samples[0]['clients_rss'])
    if client_count not in (2, 4) or any(len(row['clients_rss']) != client_count for row in samples):
        raise ValueError('Incomplete client memory roster')
    return {'samples': len(samples), 'span_seconds': seconds,
            'max_sample_gap_seconds': max(samples[i]['seconds'] - samples[i-1]['seconds'] for i in range(1, len(samples))),
            'client_rss_first': samples[0]['clients_rss'], 'client_rss_last': samples[-1]['clients_rss'],
            'client_rss_peak': [max(row['clients_rss'][i] for row in samples) for i in range(client_count)],
            'server_memory_peak': max(byte_count(row['docker']['MemUsage'].split('/')[0]) for row in samples),
            'server_send_bytes_per_second': (sends[-1] - sends[0]) / seconds,
            'server_receive_bytes_per_second': (receives[-1] - receives[0]) / seconds,
            'max_interval_send_bytes_per_second': max(rates),
            'network_scope': 'Docker rounded cumulative counters; includes ENet and HTTP; not packet categories'}


def observer_continuity(rows, samples, minimum_players=1):
    if len(samples) < 2: return False
    start, end = samples[0]['unix_ms'], samples[-1]['unix_ms']
    observed = sorted(r['unix_ms'] for r in rows if start <= r.get('unix_ms', 0) <= end
                      and r.get('running') and r.get('players', 0) >= minimum_players and r.get('view'))
    if not observed: return False
    # The observer must remain in the real field throughout the measured soak;
    # shared revisions alone can pass even if it joined only briefly.
    points = [start, *observed, end]
    return max(b - a for a, b in zip(points, points[1:])) <= 5000


def report(soak, server_text, client_texts, samples):
    server_rows = parse_metrics(server_text)
    client_rows = [parse_metrics(text) for text in client_texts]
    server = summarize_runtime(server_rows)
    clients = [summarize_runtime(rows) for rows in client_rows]
    system = summarize_samples(samples)
    expected_players = soak.get('players', 2)
    if expected_players not in (2, 4) or len(client_rows) != expected_players:
        raise ValueError('Missing clients for the declared acceptance tier')
    agreements = [matching_views(client_rows[0], rows) for rows in client_rows[1:]]
    views = {'matching_revisions': min(a['matching_revisions'] for a in agreements),
             'mismatches': [m for a in agreements for m in a['mismatches']], 'per_observer': agreements}
    checks = {}
    checks['ui_soak'] = soak.get('passed') is True and 1800 <= soak.get('wall_seconds', 0) <= 3600
    checks['sample_coverage'] = system is not None and system['span_seconds'] >= 1750 and system['max_sample_gap_seconds'] <= 45
    checks['runtime_coverage'] = server['steady_samples'] >= 1500 and all(c['steady_samples'] >= 1200 for c in clients)
    checks['client_agreement'] = views['matching_revisions'] >= 30 and not views['mismatches']
    checks['observer_continuity'] = all(observer_continuity(rows, samples, expected_players - 1) for rows in client_rows[1:])
    checks['full_roster_coverage'] = all(sum(r.get('running', False) and r.get('players') == expected_players for r in rows) >= 1200 for rows in client_rows)
    checks['memory_roster'] = system is not None and len(system['client_rss_peak']) == expected_players
    checks['no_runtime_errors'] = not any(re.search(r'(?:SCRIPT ERROR:|ERROR:|BLOCK_FAIL|LIFE_FAIL)', text)
                                           for text in [server_text, *client_texts])
    for metric, budget in BUDGETS.items():
        measured = server['steady_windows'].get(metric)
        checks['server_' + metric] = measured is not None and measured['max_window_p95_ms'] <= budget
    for i, client in enumerate(clients):
        measured = client['steady_windows'].get('frame_interval_ms')
        checks[f'client_{i}_frame'] = measured is not None and measured['max_window_p95_ms'] <= 33.34
        checks[f'client_{i}_gpu'] = client['gpu_resource_bytes_peak'] is not None and 0 < client['gpu_resource_bytes_peak'] <= 2 * 1024**3
    checks['zoom_coverage'] = clients[0]['far_camera_samples'] >= 8 and clients[0]['near_camera_samples'] >= 8
    checks['memory'] = system is not None and max(system['client_rss_peak']) <= 2 * 1024**3 and system['server_memory_peak'] <= 512 * 1024**2
    checks['bandwidth'] = system is not None and system['max_interval_send_bytes_per_second'] <= 128000
    return {'current_tier_passed': all(checks.values()), 'm5_complete': False,
            'tested_tier': {'players': expected_players, 'residents': 3, 'completed_buildings': 1},
            'capacity_expansion': 'only the declared tier is evaluated; no higher capacity implied',
            'checks': checks, 'server': server, 'clients': clients, 'system': system, 'client_agreement': views,
            'percentile_definition': 'largest p95 among one-second windows, not whole-run p95',
            'gpu_definition': 'Godot render resource allocations, not physical per-process dedicated VRAM'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', type=Path, required=True)
    parser.add_argument('--sandbox', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    runtime = json.loads((args.sandbox / 'runtime.json').read_text())
    soak = json.loads((args.run / 'summary.json').read_text())
    samples = [json.loads(line) for line in (args.run / 'samples.jsonl').read_text().splitlines()]
    before_sleep = args.run / 'server-before-sleep.log'
    after_wake = args.run / 'server-after-wake.log'
    if before_sleep.exists() and after_wake.exists():
        server = before_sleep.read_text(encoding='utf-8') + '\n' + after_wake.read_text(encoding='utf-8')
    else:
        server = (args.sandbox / (runtime['block_container'] + '.log')).read_text(encoding='utf-8')
    clients = [(args.sandbox / f'client-{i}.log').read_text(encoding='utf-8') for i in range(len(runtime['clients']))]
    result = report(soak, server, clients, samples)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('x', encoding='utf-8') as stream: json.dump(result, stream, indent=2)
    print(json.dumps({'checks': result['checks'], 'current_tier_passed': result['current_tier_passed'], 'm5_complete': False}, indent=2))
    return 0 if result['current_tier_passed'] else 1


if __name__ == '__main__': raise SystemExit(main())
