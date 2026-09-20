"""Summarize raw capacity artifacts without confusing window p95 with global p95."""
import argparse
import json
import re
import statistics
from pathlib import Path


def bytes_value(text):
    match = re.fullmatch(r'\s*([0-9.]+)\s*(B|kB|KB|MB|GB|KiB|MiB|GiB)\s*', text)
    if not match: raise ValueError('unrecognized byte quantity: ' + text)
    factors = {'B': 1, 'kB': 1000, 'KB': 1000, 'MB': 1000**2, 'GB': 1000**3, 'KiB': 1024, 'MiB': 1024**2, 'GiB': 1024**3}
    return float(match[1]) * factors[match[2]]


def summarize(runtime, resident_runs):
    if not runtime['passed']: raise ValueError('runtime verification did not pass')
    summary = {'environment': runtime['environment'], 'runtime_scope': runtime['scope'], 'runtime': [], 'residents': []}
    groups = {}
    for case in runtime['cases']:
        if not case['passed']: raise ValueError('failed case')
        groups.setdefault((case['blocks'], case['players_per_block']), []).append(case)
    for (blocks, players), cases in groups.items():
        rows = [r for c in cases for block in c['metrics'] for r in block]
        block_stats = [r for c in cases for sample in c['stats'] for r in sample['containers'] if r['Name'].endswith('-block')]
        go_stats = [r for c in cases for sample in c['stats'] for r in sample['containers'] if r['Name'].endswith('-go')]
        net_rates = []
        for c in cases:
            first, last = c['stats'][0], c['stats'][-1]
            initial = {r['Name']: r for r in first['containers']}
            dt = last['elapsed'] - first['elapsed']
            for r in last['containers']:
                if not r['Name'].endswith('-block'): continue
                old = initial[r['Name']]
                before = [bytes_value(v) for v in old['NetIO'].split('/')]
                after = [bytes_value(v) for v in r['NetIO'].split('/')]
                net_rates.append([(a-b)/dt for a,b in zip(after,before)])
        summary['runtime'].append({'blocks': blocks, 'players_per_block': players, 'repeats': len(cases),
            'window_count': len(rows), 'godot_cpu_percent_mean': statistics.mean(float(r['CPUPerc'].rstrip('%')) for r in block_stats),
            'go_cpu_percent_mean': statistics.mean(float(r['CPUPerc'].rstrip('%')) for r in go_stats),
            'godot_memory_mib_range': [min(bytes_value(r['MemUsage'].split('/')[0]) for r in block_stats)/1024**2,
                                      max(bytes_value(r['MemUsage'].split('/')[0]) for r in block_stats)/1024**2],
            'resident_step_max_window_p95_ms': max(r.get('resident_step_ms', {}).get('p95', 0) for r in rows),
            'engine_physics_max_window_p95_ms': max(r['engine_physics_ms']['p95'] for r in rows),
            'field_http_max_ms': max(r.get('field_http_ms', {}).get('max', 0) for r in rows),
            'resident_payload_mean_bytes_per_window': statistics.mean(r['counters'].get('resident_payload_bytes', 0) for r in rows),
            'block_net_rx_bytes_sec_mean': statistics.mean(r[0] for r in net_rates),
            'block_net_tx_bytes_sec_mean': statistics.mean(r[1] for r in net_rates)})
    groups = {}
    for run in resident_runs:
        for r in run['results']:
            if r['accounted'] != 100000 or r['delivered'] <= 0: raise ValueError('resident benchmark did not exercise conserved delivery')
            groups.setdefault((r['terrain_collision'], r['residents']), []).append(r)
    for (terrain, count), rows in groups.items():
        summary['residents'].append({'terrain_collision': terrain, 'count': count, 'repeats': len(rows),
            'median_p95_ms': statistics.median(r['p95_ms'] for r in rows),
            'worst_max_ms': max(r['max_ms'] for r in rows), 'samples_each': [r['samples'] for r in rows]})
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', required=True)
    parser.add_argument('--residents', nargs='+', required=True)
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    load = lambda p: json.loads(Path(p).read_text(encoding='utf-8'))
    result = summarize(load(args.runtime), [load(p) for p in args.residents])
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    Path(args.output).write_text(json.dumps(result, indent=2), encoding='utf-8')

if __name__ == '__main__': main()
