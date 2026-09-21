"""Merge sanitized NETWORK_TRACE events; wall time aligns hosts, monotonic time orders each process.

An ENet disconnect signal alone is NOT evidence of a timeout. Keep unknown causes unknown.
"""
import argparse
import json
from pathlib import Path


def write_timeline(directory):
    directory = Path(directory)
    events = []
    for path in sorted(directory.glob('*.log')):
        for number, line in enumerate(path.read_text(errors='replace').splitlines(), 1):
            if not line.startswith('NETWORK_TRACE '):
                continue
            try:
                event = json.loads(line.removeprefix('NETWORK_TRACE '))
                if not isinstance(event, dict) or not isinstance(event.get('unix_ms'), (int, float)):
                    continue
            except (ValueError, TypeError):
                continue
            events.append(dict(event, source=path.name, line=number))
    events.sort(key=lambda event: (event['unix_ms'], event['source'], event['line']))
    target = directory / 'network-timeline.jsonl'
    target.write_text(''.join(json.dumps(event, ensure_ascii=False) + '\n' for event in events), encoding='utf-8')
    return events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    args = parser.parse_args()
    print(f'{len(write_timeline(args.directory))} events written')


if __name__ == '__main__':
    main()
