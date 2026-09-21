"""Summarize bounded resident endurance evidence without inventing packet-level measurements."""
import argparse
import json
from pathlib import Path
import statistics


def log_records(path, prefix):
    if not path.exists(): return []
    rows = []
    for line in path.read_text(errors='replace').splitlines():
        if line.startswith(prefix):
            try: rows.append(json.loads(line[len(prefix):]))
            except ValueError: pass  # A live log may end with a partial line.
    return rows


def memory_bytes(value):
    amount = value.split('/')[0].strip()
    for unit, multiplier in [('GiB', 1024 ** 3), ('MiB', 1024 ** 2), ('KiB', 1024), ('B', 1)]:
        if amount.endswith(unit): return round(float(amount[:-len(unit)]) * multiplier)
    raise ValueError(f'Unsupported Docker memory unit: {value}')


def memory_summary(values):
    return {'first': values[0], 'last': values[-1], 'min': min(values), 'max': max(values),
            'first_10_median': statistics.median(values[:10]), 'last_10_median': statistics.median(values[-10:])}


def summarize(directory):
    directory = Path(directory)
    samples = [json.loads(line) for line in (directory / 'endurance.jsonl').read_text().splitlines() if line]
    if not samples: raise ValueError('No endurance samples')
    metrics_path = next(iter(sorted(directory.glob('*-godot.log'))), directory / 'server.log')
    metrics = log_records(metrics_path, 'CAPACITY_SAMPLE ')
    http = [row['field_http_ms'] for row in metrics if 'field_http_ms' in row]
    confirmations = {}
    for name in ['field_checkpoint_commit_ms', 'field_refill_commit_ms', 'player_checkpoint_commit_ms', 'player_sleep_commit_ms']:
        windows = [row[name] for row in metrics if name in row]
        confirmations[name] = {'count': sum(row['count'] for row in windows),
                               'max_ms': max((row['max'] for row in windows), default=None)}
    server_memory = [memory_bytes(row['server_memory']) if 'server_memory' in row else row['server_rss'] for row in samples]
    report = {'scope': 'isolated fixtures; ' + ('Docker release server' if metrics_path.name != 'server.log' else 'native Godot server') + '; not normal-map-entry acceptance',
              'samples': len(samples), 'last_sample_seconds': samples[-1]['seconds'],
              'inventory_start': samples[0]['inventory'], 'inventory_end': samples[-1]['inventory'],
              'budget_start': samples[0]['budget'], 'budget_end': samples[-1]['budget'],
              'resource_end': samples[-1]['resources'], 'task_revision_end': samples[-1]['task_revision'],
              'memory_bytes': {'owner': memory_summary([s['owner_rss'] for s in samples]),
                               'observer': memory_summary([s['observer_rss'] for s in samples]),
                               'server': memory_summary(server_memory)},
              'field_http': {'samples': sum(row['count'] for row in http),
                             'max_ms': max((row['max'] for row in http), default=None),
                             'max_window_p95_ms': max((row['p95'] for row in http), default=None)},
              'checkpoint_confirmations': confirmations,
              'metric_scope': 'confirmation includes serialization, HTTP retries and state installation; field HTTP is wall latency, not isolated SQLite CPU time; window p95 is not whole-run p95'}
    summary = directory / 'summary.json'
    report['run'] = json.loads(summary.read_text()) if summary.exists() else {'passed': False, 'incomplete': True}
    (directory / 'endurance-report.json').write_text(json.dumps(report, indent=2))
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    print(json.dumps(summarize(args.directory), indent=2))


if __name__ == '__main__':
    main()
