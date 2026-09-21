"""Repeat isolated resident exit faults; never turn a failed run into a pass on retry."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time
from tools.go_backend import ROOT


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--repeat', type=int, default=2)
    parser.add_argument('--modes', nargs='+', choices=['kill', 'leave', 'window', 'network', 'simultaneous'],
                        default=['kill', 'leave', 'window', 'network', 'simultaneous'])
    parser.add_argument('--udp-profile', choices=['local', 'mild', 'lossy'], default='local')
    parser.add_argument('--docker', action='store_true')
    parser.add_argument('--block-image', default='bsc-block:reliability-trace')
    args = parser.parse_args()
    if args.repeat < 1: parser.error('--repeat must be positive')
    output = ROOT / '.cache/resident-exit-matrix' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('EXIT_MATRIX_OUTPUT', output, flush=True)
    results = []
    for iteration in range(args.repeat):
        for mode in args.modes:
            command = [sys.executable, '-m', 'tools.verify_online_residents', '--godot', args.godot,
                       '--network-trace', '--visual', '--exit-mode', mode, '--block-image', args.block_image,
                       '--udp-profile', args.udp_profile, '--seed', str(202609 + iteration)]
            if args.docker: command.append('--docker')
            started = time.monotonic()
            log_path = output / f'{iteration + 1}-{mode}.log'
            with log_path.open('w') as log:
                proc = subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
            text = log_path.read_text(errors='replace')
            directories = [line.removeprefix('ONLINE_RESIDENTS_OUTPUT ') for line in text.splitlines()
                           if line.startswith('ONLINE_RESIDENTS_OUTPUT ')]
            result = {'iteration': iteration + 1, 'mode': mode, 'udp_profile': args.udp_profile, 'exit_code': proc.returncode,
                      'seconds': round(time.monotonic() - started, 3), 'directory': directories[-1] if directories else None}
            if result['directory']:
                summary = Path(result['directory']) / 'summary.json'
                result['passed'] = proc.returncode == 0 and summary.exists() and json.loads(summary.read_text()).get('passed') is True
            else:
                result['passed'] = False
            results.append(result)
            complete = len(results) == args.repeat * len(args.modes)
            (output / 'summary.json').write_text(json.dumps({'passed': complete and all(r['passed'] for r in results),
                'complete': complete, 'runs': results}, indent=2))
            print(json.dumps(result), flush=True)
    return 0 if all(r['passed'] for r in results) else 1


if __name__ == '__main__':
    raise SystemExit(main())
