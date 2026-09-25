"""Build and launch the Go backend; Python remains the developer orchestration layer."""
from __future__ import annotations
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import urllib.request

ROOT = Path(__file__).resolve().parents[1]


def build():
    override = os.environ.get('BSC_BACKEND_BINARY')
    if override:
        binary = Path(override).resolve()
        if not binary.is_file():
            raise FileNotFoundError(binary)
        return binary
    directory = ROOT / '.cache/go-backend'
    directory.mkdir(parents=True, exist_ok=True)
    binary = directory / ('bsc-backend.exe' if os.name == 'nt' else 'bsc-backend')
    sources = list((ROOT / 'server/go').rglob('*.go')) + [ROOT / 'server/go/go.mod', ROOT / 'server/go/go.sum', ROOT / 'server/go/internal/backend/rules.json']
    if not binary.exists() or any(p.stat().st_mtime_ns > binary.stat().st_mtime_ns for p in sources):
        temporary = directory / ('build-' + str(os.getpid()) + binary.suffix)
        subprocess.run(['go', 'build', '-trimpath', '-o', str(temporary), './cmd/bsc-backend'],
                       cwd=ROOT / 'server/go', check=True)
        temporary.replace(binary)
    return binary


def command(kind, config):
    return [str(build()), kind, '--config', str(config)]


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


@contextmanager
def admission_process(config, directory):
    """Start an isolated Go service and wait for health; never mutate production config."""
    directory = Path(directory)
    settings = {**config, 'host': '127.0.0.1', 'port': config.get('port', free_port())}
    settings.setdefault('gameplay_project', os.environ.get('BSC_GAMEPLAY_PROJECT', str(ROOT)))
    path = directory / 'go-admission.private.json'
    path.write_text(json.dumps(settings), encoding='utf-8')
    log = (directory / 'go-admission.log').open('a', encoding='utf-8')
    proc = None
    try:
        proc = subprocess.Popen(command('admission', path), cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        base = 'http://127.0.0.1:' + str(settings['port'])
        deadline = time.monotonic() + 15
        while True:
            if proc.poll() is not None:
                raise RuntimeError('Go admission exited; inspect ' + str(directory / 'go-admission.log'))
            try:
                with urllib.request.urlopen(base + '/health', timeout=1):
                    break
            except OSError:
                if time.monotonic() >= deadline:
                    raise TimeoutError('Go admission did not become healthy')
                time.sleep(0.05)
        yield base, proc
    finally:
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill(); proc.wait()
        log.close()
        path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('service', choices=['admission', 'scheduler', 'build'])
    parser.add_argument('--config')
    args = parser.parse_args()
    if args.service == 'build':
        print(build())
        return 0
    if not args.config:
        parser.error('--config is required')
    proc = subprocess.Popen(command(args.service, args.config), cwd=ROOT)
    try:
        return proc.wait()
    except KeyboardInterrupt:
        proc.terminate()
        return proc.wait()


if __name__ == '__main__':
    raise SystemExit(main())
