"""Judge one baseline/fleet pair recorded by tools.fleet_workload.

Only the measured window of each run counts: server CAPACITY_SAMPLE rows and
host samples are sliced by the window's unix_ms, so setup, fleet assembly and
warmup never enter a rate. Wire figures come from the block container's exact
/proc/net/dev counters (Docker NetIO is kept for memory and as a cross-check).
The verdict is tools.assess_fleet_capacity.assess; a failure is recorded as
evidence, never relaxed.
"""
from __future__ import annotations
import argparse
import json
from pathlib import Path

from tools.assess_fleet_capacity import assess, census
from tools.summarize_m5 import parse_metrics, summarize_samples

PEAK_SECONDS = 10.0  # same interval as the M5 soak's 125.223 KB/s peak


def in_window(row, window):
    return window['start_unix_ms'] <= row.get('unix_ms', -1) <= window['end_unix_ms']


def wire_rates(samples, peak_seconds=PEAK_SECONDS):
    """Mean and peak send rate from exact cumulative counters.

    The peak uses the shortest span of at least peak_seconds ending at each
    sample, so a 2-3 s sampling cadence still yields 10 s intervals.
    """
    if len(samples) < 2 or any('net' not in s for s in samples): return None
    times = [s['seconds'] for s in samples]
    sent = [s['net']['tx_bytes'] for s in samples]
    for i in range(1, len(samples)):
        if times[i] <= times[i - 1] or sent[i] < sent[i - 1]: raise ValueError('Exact network counters regressed')
    peaks, j = [], 0
    for i in range(len(samples)):
        while j + 1 < i and times[i] - times[j + 1] >= peak_seconds: j += 1
        if times[i] - times[j] >= peak_seconds: peaks.append((sent[i] - sent[j]) / (times[i] - times[j]))
    if not peaks: return None
    return {'send_bytes_per_second': (sent[-1] - sent[0]) / (times[-1] - times[0]), 'peak_send_bytes_per_second': max(peaks),
            'peak_interval_seconds': peak_seconds}


def system_summary(samples):
    system = summarize_samples(samples)
    exact = wire_rates(samples)
    if system is None or exact is None: return None
    system['netio_send_bytes_per_second'] = system['server_send_bytes_per_second']
    system['server_send_bytes_per_second'] = exact['send_bytes_per_second']
    system['max_interval_send_bytes_per_second'] = exact['peak_send_bytes_per_second']
    system['peak_interval_seconds'] = exact['peak_interval_seconds']
    system['network_scope'] = 'block container /proc/net/dev tx bytes excluding loopback; ENet and HTTP mixed'
    return system


def worst_census(censuses, players):
    """The first census that does not show a loaded fleet, else the last one."""
    for observation in censuses or []:
        if not census(observation, players)['loaded']: return observation
    return censuses[-1] if censuses else None


def evidence(directory: Path):
    summary = json.loads((directory / 'summary.json').read_text(encoding='utf-8'))
    if not summary.get('completed') or 'window' not in summary:
        raise ValueError(f'{directory} did not complete its measured window')
    window = summary['window']
    samples = [json.loads(line) for line in (directory / 'samples.jsonl').read_text(encoding='utf-8').splitlines() if line.strip()]
    rows = parse_metrics((directory / 'server.log').read_text(encoding='utf-8'))
    return summary, {'image': summary.get('image'), 'players': summary.get('players'),
                     'system': system_summary([s for s in samples if in_window(s, window)]),
                     'server_rows': [r for r in rows if r.get('role', 'server') == 'server' and in_window(r, window)]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, required=True, help='fleet_workload output without --fleet')
    parser.add_argument('--fleet', type=Path, required=True, help='fleet_workload output with --fleet')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    base_summary, baseline = evidence(args.baseline)
    fleet_summary, fleet = evidence(args.fleet)
    if base_summary.get('fleet') or not fleet_summary.get('fleet'): parser.error('Pass the baseline run first and the fleet run second')
    result = assess(baseline, fleet, worst_census(fleet_summary.get('censuses'), fleet['players']))
    result.update(baseline_run=str(args.baseline), fleet_run=str(args.fleet), scope=fleet_summary.get('scope'),
                  orders=fleet_summary.get('orders'), systems={'baseline': baseline['system'], 'fleet': fleet['system']})
    with args.output.open('x', encoding='utf-8') as stream: json.dump(result, stream, indent=2)
    print(json.dumps({'passed': result['passed'], 'checks': result['checks'],
                      'fleet_peak_send_bytes_per_second': result['fleet_peak_send_bytes_per_second'],
                      'wire_increment_bytes_per_second': result['wire_increment_bytes_per_second']}, indent=2))
    return 0 if result['passed'] else 1


if __name__ == '__main__': raise SystemExit(main())
