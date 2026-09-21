"""Read-only normal-entry endurance monitor. Does not seed, assign, or reset colony data."""
import argparse
import json
import secrets
import subprocess
import time
from tools.go_backend import ROOT
from tools.resident_endurance import working_set


def conserved_snapshot(state, initial=None):
    field = state['field']
    snapshot = field['snapshot']
    escrow = snapshot['stock'] + snapshot['dropped'] + sum(u['cargo'] + int(u['reserved']) for u in snapshot['units'].values())
    total = state['resources']['scrap'] + state['inventory']['scrap'] + escrow
    offset = state['inventory']['scrap'] - snapshot['delivered']
    if initial is None:
        initial = {'total': total, 'offset': offset, 'residents': sorted(state['residents']),
                   'generation': field['generation'], 'budget': field['budget'], 'inventory': state['inventory']['scrap']}
    assert field['online'] and field['generation'] == initial['generation'], 'Occupied block slept or deployment changed'
    assert sorted(state['residents']) == sorted(snapshot['units']) == initial['residents'], 'Resident roster changed'
    assert escrow + snapshot['delivered'] == field['budget'], 'Field escrow not conserved'
    assert total == initial['total'] and offset == initial['offset'], 'Resource debit or delivery not conserved'
    return initial, escrow


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--block', required=True)
    parser.add_argument('--server', required=True)
    parser.add_argument('--observer-pid', type=int, required=True)
    parser.add_argument('--seconds', type=int, default=1800)
    args = parser.parse_args()
    parts = args.block.split('/')
    if len(parts) != 3 or parts[0] != 'grid-v1' or not all(part.isdigit() for part in parts[1:]):
        parser.error('Expected grid-v1 numeric block')
    if args.seconds < 1: parser.error('--seconds must be positive')
    output = ROOT / '.cache/normal-entry-endurance' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('NORMAL_ENTRY_OUTPUT', output, flush=True)
    initial = None
    samples = []
    start = time.monotonic()
    try:
        while True:
            raw = subprocess.check_output(['docker', 'exec', 'bsc-block-admission-1', '/app/bsc-backend', 'inspect',
                '--database', '/state/blocks/domain.sqlite3', '--query', f"SELECT state FROM colonies WHERE block='{args.block}'"], text=True, timeout=20)
            state = json.loads(json.loads(raw)[0][0])
            field = state['field']
            initial, escrow = conserved_snapshot(state, initial)
            row = {'unix_ms': time.time_ns() // 1000000, 'seconds': round(time.monotonic() - start, 3),
                   'inventory': state['inventory']['scrap'], 'resources': state['resources']['scrap'],
                   'escrow': escrow, 'budget': field['budget'], 'revision': field['revision'],
                   'task_revision': field['task_revision'], 'observer_rss': working_set(args.observer_pid),
                   'server_memory': subprocess.check_output(['docker', 'stats', '--no-stream', '--format', '{{.MemUsage}}', args.server], text=True, timeout=20).strip()}
            if samples:
                assert row['inventory'] >= samples[-1]['inventory']
                assert row['revision'] > samples[-1]['revision'], 'Checkpoints stopped advancing'
            samples.append(row)
            with (output / 'samples.jsonl').open('a') as stream: stream.write(json.dumps(row) + '\n')
            if time.monotonic() - start >= args.seconds: break
            time.sleep(10)
        assert samples[-1]['budget'] >= initial['budget'] + 24, 'Did not cross two refill batches'
        report = {'passed': True, 'scope': 'normal main-scene clients; live colony read-only conservation monitor, manual UI evidence separate',
                  'wall_seconds': time.monotonic() - start, 'samples': len(samples), 'initial': initial, 'last': samples[-1]}
        (output / 'summary.json').write_text(json.dumps(report, indent=2))
        print('NORMAL_ENTRY_PASS', json.dumps(report), flush=True)
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'error': repr(exc), 'samples': len(samples)}, indent=2))
        raise


if __name__ == '__main__':
    main()
