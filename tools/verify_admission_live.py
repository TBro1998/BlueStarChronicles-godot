"""Run real-Nakama HTTP admission contract probes against an isolated temporary service.

Synthetic world metadata is used here; the Godot runner tests real Shanghai geometry.
"""
from __future__ import annotations
import json
from pathlib import Path
import secrets
import tempfile
import threading
from http.server import ThreadingHTTPServer

from server.admission.service import Admissions, handler_for
from tools.verify_block_network import request


def main():
    run_id = secrets.token_hex(8)
    code, auth = request('http://127.0.0.1:7350/v2/account/authenticate/device?create=true',
                         {'id': 'bsc-admission-live-' + run_id}, basic='defaultkey')
    if code != 200 or 'token' not in auth:
        raise RuntimeError('Nakama authentication failed')
    now = [1000.0]  # Test-controlled admission clock; Nakama still checks real session expiry.
    with tempfile.TemporaryDirectory() as directory:
        secret = secrets.token_urlsafe(48)
        config = {'database': str(Path(directory) / 'tickets.sqlite3'), 'server_secret': secret,
                  'block_id': 'grid-v1/6029/2424', 'game_host': '127.0.0.1', 'game_port': 17937,
                  'nakama_url': 'http://127.0.0.1:7350', 'capacity': 2, 'ticket_ttl': 45}
        service = Admissions(config, clock=lambda: now[0])
        server = ThreadingHTTPServer(('127.0.0.1', 0), handler_for(service))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        base = f'http://127.0.0.1:{server.server_port}'
        checks = []
        world = {'block_id': config['block_id'], 'protocol': 'block-net-v1', 'engine': 'live-http-fixture',
                 'snapshot': 'a' * 64, 'water': 'b' * 64, 'heightfield': 'c' * 64, 'collision': 'd' * 64}
        try:
            def expect(name, path, body, token, status, error=None):
                code, result = request(base + path, body, bearer=token)
                if code != status or (error and result.get('error') != error):
                    raise RuntimeError(f'{name}: expected {status}/{error}, got {code}/{result.get("error")}')
                checks.append(name)
                return result
            issue_body = {'block_id': world['block_id'], 'world': world, 'player_id': 'spoofed'}
            expect('invalid Nakama token', '/v1/admissions', issue_body, 'not-a-session', 401)
            expect('unregistered world', '/v1/admissions', issue_body, auth['token'], 409, 'world_not_ready')
            expect('wrong server secret', '/v1/internal/register', {'world': world}, 'wrong', 403)
            route = expect('register', '/v1/internal/register', {'world': world, 'ready': True}, secret, 200)
            expect('world mismatch at issuance', '/v1/admissions', {**issue_body, 'world': {}}, auth['token'], 409, 'world_mismatch')
            ticket = expect('real identity ticket', '/v1/admissions', issue_body, auth['token'], 200)
            redeem = {'ticket': ticket['ticket'], 'generation': route['generation'], 'world': world, 'ready': True, 'peer': 42}
            expect('client cannot redeem', '/v1/internal/redeem', redeem, auth['token'], 403)
            expect('collision not ready', '/v1/internal/redeem', {**redeem, 'ready': False}, secret, 409, 'collision_not_ready')
            expect('collision version mismatch', '/v1/internal/redeem', {**redeem, 'world': {}}, secret, 409, 'world_mismatch')
            accepted = expect('redeem once', '/v1/internal/redeem', redeem, secret, 200)
            if accepted['player_id'] == 'spoofed':
                raise RuntimeError('Identity spoof accepted')
            expect('replay refused', '/v1/internal/redeem', redeem, secret, 409, 'ticket_replayed')
            route = expect('new deployment generation', '/v1/internal/register', {'world': world, 'ready': True}, secret, 200)
            stale = expect('issue expiring ticket', '/v1/admissions', issue_body, auth['token'], 200)
            for _ in range(4):
                now[0] += 10
                service.heartbeat({'generation': route['generation'], 'ready': True}, secret)
            now[0] += 6
            expect('renew lease', '/v1/internal/heartbeat', {'generation': route['generation'], 'ready': True}, secret, 200)
            expect('expired ticket', '/v1/internal/redeem', {**redeem, 'ticket': stale['ticket'], 'generation': route['generation']}, secret, 401, 'ticket_invalid_or_expired')
            expect('forged ticket', '/v1/internal/redeem', {**redeem, 'ticket': 'x' * 43, 'generation': route['generation']}, secret, 401, 'ticket_invalid_or_expired')
            now[0] += 21
            expect('lease expired', '/v1/admissions', issue_body, auth['token'], 409, 'world_not_ready')
        finally:
            server.shutdown()
            server.server_close()
            thread.join()
            service.close()
        output = Path(__file__).resolve().parents[1] / '.cache/block-network/admission-live.json'
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps({'passed': True, 'identity': 'real Nakama /v2/account',
                                      'world': 'synthetic protocol fixture', 'clock': 'controlled admission clock',
                                      'checks': checks}, indent=2), encoding='utf-8')
        print('ADMISSION_LIVE_PASS', len(checks), 'checks; real Nakama; controlled expiry clock')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
