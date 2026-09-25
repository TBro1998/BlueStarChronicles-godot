"""Retired pre-release SQLite migration entrypoint; start a fresh PostgreSQL stack."""
import subprocess
from tools.go_backend import ROOT

COMPOSE = ['docker', 'compose', '--env-file', str(ROOT / '.cache/docker-private/compose.env')]
for filename in ['compose.yml', 'scheduled.yml', 'multi.yml']:
    COMPOSE += ['-f', str(ROOT / 'server/docker' / filename)]


def run(args):
    return subprocess.check_output(args, cwd=ROOT, text=True, encoding='utf-8', errors='replace', timeout=120).strip()


def main():
    raise SystemExit('Legacy save migration is retired. Initialize fresh PostgreSQL configuration; see server/go/README.md.')


if __name__ == '__main__':
    main()
