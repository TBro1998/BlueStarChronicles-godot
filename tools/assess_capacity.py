"""Strict diagnostic budgets. Passing never grants production admission capacity."""
import argparse
import json
import math
from pathlib import Path
from tools.summarize_capacity import bytes_value


def number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        raise ValueError('missing, negative or non-finite metric')
    return value


def assess(runtime, residents, buildings):
    cases = []

    def add(dimension, tier, measure):
        row = {'dimension': dimension, 'tier': tier, 'passed': False}
        try:
            metrics, limits = measure()
            row.update(metrics=metrics, limits=limits)
            row['violations'] = [key for key, limit in limits.items() if number(metrics[key]) > limit]
            row['passed'] = not row['violations']
        except (KeyError, ValueError, TypeError, IndexError, ZeroDivisionError) as exc:
            row['error'] = str(exc)
        cases.append(row)

    for players in [1, 2, 4, 8]:
        def player_measure(players=players):
            if runtime['passed'] is not True:
                raise ValueError('runtime execution failed')
            runs = [c for c in runtime['cases'] if c['blocks'] == 1 and c['players_per_block'] == players]
            if len(runs) != 2 or {c['repeat'] for c in runs} != {0, 1}:
                raise ValueError('requires two independent repetitions')
            metrics = {'physics_p95_ms': 0, 'resident_p95_ms': 0, 'navigation_p95_ms': 0,
                       'http_p95_ms': 0, 'field_commit_p95_ms': 0, 'player_commit_p95_ms': 0, 'memory_mib': 0, 'tx_bytes_sec': 0}
            for run in runs:
                if run['passed'] is not True or number(run['duration']) < 30:
                    raise ValueError('failed or short runtime case')
                rows = run['metrics'][0]
                if len(rows) < 15:
                    raise ValueError('insufficient runtime windows')
                if any(r['phase'] != 'running' or r['players'] != players for r in rows):
                    raise ValueError('unstable membership during measurement')
                timestamps = [number(r['uptime_ms']) for r in rows]
                if any(not 0 < b - a <= 2500 for a, b in zip(timestamps, timestamps[1:])):
                    raise ValueError('runtime sample gap or duplicate timestamp')
                for key, source in [('physics_p95_ms', 'engine_physics_ms'), ('resident_p95_ms', 'resident_step_ms'),
                                    ('navigation_p95_ms', 'navigation_ms'), ('http_p95_ms', 'field_http_ms'),
                                    ('field_commit_p95_ms', 'field_checkpoint_commit_ms'), ('player_commit_p95_ms', 'player_checkpoint_commit_ms')]:
                    # A navigation/HTTP operation need not occur every second, but must occur during the run.
                    if source in ['engine_physics_ms', 'resident_step_ms'] and any(source not in r for r in rows):
                        raise ValueError('missing continuous metric: ' + source)
                    values = [number(r[source]['p95']) for r in rows if source in r]
                    if not values:
                        raise ValueError('missing operation samples: ' + source)
                    metrics[key] = max(metrics[key], max(values))
                previous = None
                for sample in run['stats']:
                    current = {r['Name']: r for r in sample['containers'] if r['Name'].endswith('-block')}
                    if len(current) != 1:
                        raise ValueError('missing or extra server stats')
                    for name, data in current.items():
                        metrics['memory_mib'] = max(metrics['memory_mib'], number(bytes_value(data['MemUsage'].split('/')[0])) / 1024**2)
                        if previous:
                            dt = number(sample['elapsed'] - previous[0])
                            delta = bytes_value(data['NetIO'].split('/')[1]) - bytes_value(previous[1][name]['NetIO'].split('/')[1])
                            metrics['tx_bytes_sec'] = max(metrics['tx_bytes_sec'], number(delta / dt))
                    previous = (sample['elapsed'], current)
                if len(run['stats']) < 2:
                    raise ValueError('insufficient network intervals')
            return metrics, {'physics_p95_ms': 8, 'resident_p95_ms': 2, 'navigation_p95_ms': 1,
                             'http_p95_ms': 100, 'field_commit_p95_ms': 100, 'player_commit_p95_ms': 100, 'memory_mib': 512, 'tx_bytes_sec': 128000}
        add('players', players, player_measure)

    for terrain in [False, True]:
        for count in [1, 3, 16, 64, 128, 256]:
            def resident_measure(terrain=terrain, count=count):
                if len(residents) != 3:
                    raise ValueError('requires three resident runs')
                rows = []
                for run in residents:
                    matched = [r for r in run['results'] if r['residents'] == count and r['terrain_collision'] is terrain]
                    if len(matched) != 1:
                        raise ValueError('missing or duplicate resident tier')
                    r = matched[0]
                    if r['accounted'] != 100000 or number(r['delivered']) <= 0 or r['samples'] != 2280:
                        raise ValueError('invalid conserved delivery/sample count')
                    rows.append(r)
                return {'step_p95_ms': max(number(r['p95_ms']) for r in rows),
                        'step_max_ms': max(number(r['max_ms']) for r in rows)}, {'step_p95_ms': 2}
            add('residents_terrain' if terrain else 'residents_plain', count, resident_measure)

    for count in [1, 8, 32, 64]:
        def building_measure(count=count):
            if len(buildings) != 3:
                raise ValueError('requires three graphical building runs')
            metrics = {'install_p95_ms': 0, 'refresh_p95_ms': 0, 'frame_p95_ms': 0}
            for run in buildings:
                if run['display'] == 'headless':
                    raise ValueError('headless is not graphical frame evidence')
                rows = [r for r in run['results'] if r['buildings'] == count]
                if len(rows) != 1:
                    raise ValueError('missing or duplicate building tier')
                row = rows[0]
                if row['colliders'] != count or row['snapshot_restored'] is not True or row['collision_hit'] is not True:
                    raise ValueError('building correctness check failed')
                for key, minimum in [('install', 20), ('refresh', 1), ('frame', 300)]:
                    if number(row[key]['samples']) < minimum:
                        raise ValueError('insufficient building samples')
                    metrics[key + '_p95_ms'] = max(metrics[key + '_p95_ms'], number(row[key]['p95_ms']))
            return metrics, {'install_p95_ms': 16.67, 'refresh_p95_ms': 2, 'frame_p95_ms': 33.34}
        add('buildings', count, building_measure)
    return {'scope': 'diagnostic only; no production capacity granted', 'production_capacity_changed': False,
            'passed': all(c['passed'] for c in cases), 'cases': cases}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', required=True)
    parser.add_argument('--residents', nargs='+', required=True)
    parser.add_argument('--buildings', nargs='+', required=True)
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    load = lambda path: json.loads(Path(path).read_text(encoding='utf-8'))
    result = assess(load(args.runtime), list(map(load, args.residents)), list(map(load, args.buildings)))
    with Path(args.output).open('x', encoding='utf-8') as stream:
        json.dump(result, stream, indent=2, allow_nan=False)
    return 0 if result['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
