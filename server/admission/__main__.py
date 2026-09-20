"""Compatibility CLI: production admission is implemented in Go.
The adjacent Python classes are retained only as migration regression oracles.
"""
import argparse
import subprocess
from pathlib import Path
from tools.go_backend import command


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, required=True)
    args = parser.parse_args()
    process = subprocess.Popen(command('admission', args.config))
    try:
        return process.wait()
    except KeyboardInterrupt:
        process.terminate()
        return process.wait()


if __name__ == '__main__':
    raise SystemExit(main())
