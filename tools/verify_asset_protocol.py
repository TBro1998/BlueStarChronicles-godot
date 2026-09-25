"""Real Godot -> Go HTTP -> PostgreSQL asset transfer with a lost response."""
import argparse
from contextlib import ExitStack
import json
from pathlib import Path
import secrets
import subprocess
import time
import urllib.request
from tools.go_backend import ROOT, admission_process
from tools.postgres import local_database


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    args = parser.parse_args()
    output = ROOT / '.cache/asset-protocol' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    players = local_database(output / 'players')
    endpoints = {}
    report = {'passed': False, 'scope': 'isolated asset protocol; not production gameplay migration'}
    private = output / 'test.private.json'
    try:
        with ExitStack() as stack:
            for role, block in [('source', 'grid-v1/6029/2424'), ('target', 'grid-v1/6030/2424')]:
                directory = output / role
                directory.mkdir()
                secret = secrets.token_urlsafe(32)
                settings = {'database': local_database(directory), 'player_database': players,
                            'asset_protocol': True, 'block_id': block, 'server_secret': secret,
                            'game_host': '127.0.0.1', 'game_port': 17937, 'capacity': 2}
                url, _ = stack.enter_context(admission_process(settings, directory))
                world = {'protocol': 'block-net-v1', 'block_id': block, 'engine': 'test-engine',
                         'snapshot': 'a' * 64, 'water': 'b' * 64, 'heightfield': 'c' * 64, 'collision': 'd' * 64}
                request = urllib.request.Request(url + '/v1/internal/register',
                    data=json.dumps({'world': world, 'ready': True}).encode(),
                    headers={'Content-Type': 'application/json', 'Authorization': 'Bearer ' + secret})
                with urllib.request.urlopen(request, timeout=5) as response:
                    route = json.load(response)
                endpoints[role] = {'url': url, 'secret': secret, 'generation': route['generation'], 'world': world}
            private.write_text(json.dumps(endpoints), encoding='utf-8')
            with (output / 'godot.log').open('w', encoding='utf-8') as log:
                process = subprocess.run([args.godot, '--headless', '--path', str(ROOT), '--script',
                    'tests/godot/test_asset_persistence_http.gd', '--', str(private)],
                    stdout=log, stderr=subprocess.STDOUT, timeout=45)
            text = (output / 'godot.log').read_text(encoding='utf-8')
            if process.returncode or 'ASSET_HTTP_TEST failures=0' not in text:
                raise RuntimeError('Asset protocol verification failed; see ' + str(output / 'godot.log'))
            report['passed'] = True
            print('ASSET_HTTP_PASS', output)
    finally:
        private.unlink(missing_ok=True)
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')


if __name__ == '__main__':
    main()
