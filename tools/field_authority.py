"""Inspect or retire field ownership with a private block-server configuration.
Release uses the last durable snapshot; stop the Godot writer first to avoid CAS races.
"""
import argparse
import json
from pathlib import Path
import secrets
import urllib.request
import urllib.error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--config', type=Path, required=True, help='Private JSON with admission_url and server_secret')
    parser.add_argument('--generation', required=True)
    parser.add_argument('--world', type=Path, required=True, help='Pinned world identity JSON')
    parser.add_argument('action', choices=['load', 'release', 'fallback'])
    args = parser.parse_args()
    config = json.loads(args.config.read_text(encoding='utf-8'))
    body = {'generation': args.generation, 'world': json.loads(args.world.read_text(encoding='utf-8'))}

    def request(action, data):
        req = urllib.request.Request(config['admission_url'] + '/v1/internal/field/' + action,
            data=json.dumps(data).encode(), headers={'Authorization': 'Bearer ' + config['server_secret'], 'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as response:
            return json.load(response)

    try:
        current = request('load', body)
        if args.action != 'load':
            field = current['state'].get('field')
            if field is None:
                print(json.dumps({'executor': 'master', 'already_released': True}))
                return 0
            body.update(command_id=secrets.token_hex(16))
            if args.action == 'release':
                body.update(writer=field['writer'], revision=field['revision'], snapshot=field['snapshot'])
            current = request(args.action, body)
        print(json.dumps(current, indent=2))
        return 0
    except urllib.error.HTTPError as exc:
        with exc:
            print(json.dumps({'status': exc.code, 'error': json.load(exc).get('error', 'request_failed')}))
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
