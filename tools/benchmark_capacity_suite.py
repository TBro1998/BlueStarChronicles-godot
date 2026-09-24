"""Run isolated capacity diagnostics sequentially, retaining every failure and source hash."""
import argparse
import hashlib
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
    parser.add_argument('--world', required=True)
    parser.add_argument('--block-image', default='bsc-block:capacity-current')
    parser.add_argument('--backend-image', default='bsc-admission:capacity-current')
    args = parser.parse_args()
    output = ROOT / '.cache/capacity-round' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    manifest = {str(p.relative_to(ROOT)).replace('\\', '/'): hashlib.sha256(p.read_bytes()).hexdigest()
                for directory in ['scripts', 'tools', 'server/go'] for p in (ROOT / directory).rglob('*')
                if p.is_file() and p.suffix in ['.gd', '.py', '.go']}
    (output / 'source-manifest.json').write_text(json.dumps(manifest, indent=2))
    report = {'source_revision': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
              'runs': [], 'passed': False, 'scope': 'isolated diagnostics, not full gameplay capacity'}
    print('CAPACITY_SUITE_OUTPUT', output, flush=True)
    try:
        for scene, graphical in [('residents', False), ('buildings', True)]:
            for repeat in range(3):
                name = f'{scene}-{repeat}'
                command = [args.godot] + ([] if graphical else ['--headless']) + ['--path', str(ROOT), '--resolution', '1152x768',
                           f'res://tools/benchmark_{scene}.tscn', '--', str(output / (name + '.json'))]
                with (output / (name + '.log')).open('w') as log:
                    result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=240)
                text = (output / (name + '.log')).read_text(errors='replace')
                passed = result.returncode == 0 and 'ERROR:' not in text and (output / (name + '.json')).exists()
                report['runs'].append({'name': name, 'exit_code': result.returncode, 'passed': passed})
                if not passed:
                    raise RuntimeError('diagnostic failed: ' + name)
                print('CAPACITY_SUITE_CASE', name, flush=True)
        with (output / 'runtime.log').open('w') as log:
            result = subprocess.run([sys.executable, '-m', 'tools.benchmark_capacity', '--godot', args.godot,
                                    '--worlds', args.world, '--seconds', '30', '--repeat', '2',
                                    '--block-image', args.block_image, '--backend-image', args.backend_image],
                                    cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, timeout=1500)
        runtime_log = (output / 'runtime.log').read_text(errors='replace')
        runtime = Path(next(line.removeprefix('CAPACITY_OUTPUT ') for line in runtime_log.splitlines() if line.startswith('CAPACITY_OUTPUT '))) / 'summary.json'
        report['runtime'] = str(runtime)
        if result.returncode:
            raise RuntimeError('runtime benchmark failed; see runtime.log')
        from tools.assess_capacity import assess
        load = lambda p: json.loads(p.read_text(encoding='utf-8'))
        assessment = assess(load(runtime), [load(output / f'residents-{r}.json') for r in range(3)],
                            [load(output / f'buildings-{r}.json') for r in range(3)])
        (output / 'assessment.json').write_text(json.dumps(assessment, indent=2, allow_nan=False))
        report['passed'] = assessment['passed']
    except Exception as exc:
        report['error'] = str(exc)
        raise
    finally:
        (output / 'summary.json').write_text(json.dumps(report, indent=2))
    return 0 if report['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
