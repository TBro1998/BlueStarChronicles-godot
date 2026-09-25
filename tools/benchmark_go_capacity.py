"""Run repeatable Linux Go capacity benchmarks on an isolated named volume."""
import argparse
import os
from pathlib import Path
import secrets
import subprocess
from tools.go_backend import ROOT

IMAGE = 'golang:1.27.1-bookworm@sha256:69a7b9788769bec032d238959b61854e9ae87f57be9029ec04e9885fabf99195'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', default=str(ROOT / '.cache/capacity-go-volume'))
    args = parser.parse_args()
    if not os.environ.get('BSC_TEST_DATABASE_URL'):
        parser.error('BSC_TEST_DATABASE_URL must address an isolated PostgreSQL database reachable from Docker')
    output = Path(args.output).resolve(); output.mkdir(parents=True, exist_ok=True)
    volume = 'bsc-capacity-bench-' + secrets.token_hex(6)
    subprocess.run(['docker', 'volume', 'create', volume], check=True, stdout=subprocess.DEVNULL)
    try:
        command = '''set -eu
cp -a /src /tmp/backend
cd /tmp/backend
rm -f /usr/bin/python* /usr/local/bin/python*
for exe in python python2 python3; do if command -v "$exe"; then exit 1; fi; done
export TMPDIR=/bench
go test ./internal/backend -run '^$' -bench 'Benchmark(Field|Journal|Postgres|Sleeping)' -benchmem -benchtime=2s -count=3 > /results/bench.log
go test ./internal/backend -run '^$' -bench 'BenchmarkFieldHTTPBlocks/16$' -benchtime=5s -cpuprofile=/results/cpu.pprof -mutexprofile=/results/mutex.pprof -blockprofile=/results/block.pprof > /results/profile.log
for profile in cpu mutex block; do go tool pprof -top /results/$profile.pprof > /results/$profile.txt; done
'''
        subprocess.run(['docker', 'run', '--rm', '-e', 'BSC_TEST_DATABASE_URL', '-v', f'{ROOT / "server/go"}:/src:ro', '-v', f'{output}:/results',
                        '-v', volume + ':/bench', IMAGE, 'sh', '-ec', command], check=True)
    finally:
        subprocess.run(['docker', 'volume', 'rm', volume], check=True, stdout=subprocess.DEVNULL)
    print('GO_CAPACITY_PASS', output)

if __name__ == '__main__': main()
