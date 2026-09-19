"""Sequential real-network matrix. Each attempt is preserved; no automatic retry hides failure."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--seeds', type=int, nargs='+', default=[202609, 202610, 202611])
    parser.add_argument('--profiles', nargs='+', choices=['local', 'mild', 'lossy'], default=['mild', 'lossy'])
    parser.add_argument('--skip-faults', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = root / '.cache/network-matrix' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(3))
    output.mkdir(parents=True)
    cases = [(p, s, None) for p in args.profiles for s in args.seeds]
    if not args.skip_faults:
        cases += [('mild', args.seeds[0], f) for f in ['disconnect_freeze', 'disconnect_baseline', 'disconnect_clocks', 'disconnect_arming', 'hold_baseline_ack', 'authority_stop']]
    rows = []
    print('MATRIX_OUTPUT', output, flush=True)
    for index, (profile, seed, fault) in enumerate(cases):
        case = output / f'{index:02d}-{profile}-{seed}-{fault or "normal"}'
        command = [sys.executable, '-m', 'tools.verify_network_lifecycle', '--godot', args.godot,
                   '--profile', profile, '--seed', str(seed), '--output-dir', str(case)]
        if fault: command += ['--fault', fault]
        with (output / f'{index:02d}.log').open('w', encoding='utf-8') as log:
            process = subprocess.Popen(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
            # Runner owns per-operation deadlines and child cleanup. Avoid killing the
            # parent on a timer, which would orphan its game processes.
            code = process.wait()
        summary_path = case / 'summary.json'
        summary = json.loads(summary_path.read_text()) if summary_path.exists() else {'passed': False, 'error': 'missing report'}
        impairment_path = case / 'impairment.json'
        impairment = json.loads(impairment_path.read_text()) if impairment_path.exists() else {'stats': {'error': 'missing impairment report'}}
        passed = code == 0 and summary.get('passed') is True and not impairment['stats']['error']
        rows.append({'profile': profile, 'seed': seed, 'fault': fault, 'passed': passed,
                     'exit_code': code, 'report': str(summary_path), 'outcome': summary.get('outcome'),
                     'pause_ms': [b['pause_ms'] for b in summary.get('barriers', [])],
                     'error': summary.get('error'), 'packets': impairment['stats']})
        pauses = sorted(v for row in rows for v in row['pause_ms'])
        report = {'passed': all(r['passed'] for r in rows) and len(rows) == len(cases), 'planned': len(cases),
                  'completed': len(rows), 'passed_cases': sum(r['passed'] for r in rows),
                  'recoveries': sum(r['passed'] and r['outcome'] == 'recovered' for r in rows),
                  'expected_shutdowns': sum(r['passed'] and r['outcome'] == 'expected_shutdown' for r in rows),
                  'observed_pause_ms': {'count': len(pauses), 'min': min(pauses, default=0), 'max': max(pauses, default=0)},
                  'cases': rows}
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print(f'MATRIX_CASE {index+1}/{len(cases)} {profile} {seed} {fault or "normal"}: {"PASS" if passed else "FAIL"}', flush=True)
    return 0 if all(row['passed'] for row in rows) else 1


if __name__ == '__main__':
    raise SystemExit(main())
