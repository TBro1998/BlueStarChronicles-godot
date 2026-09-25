"""Kill a real Godot writer at the refill HTTP boundary; isolated SQLite and loopback only."""
import argparse
from contextlib import ExitStack
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import secrets
from tools.postgres import read_only
import subprocess
import threading
import time
from tools.postgres import local_database
from tools.go_backend import ROOT, build, admission_process
from tools.verify_field_authority import port, BLOCK
from tools.resident_endurance import assert_conserved


class RefillGate:
    def __init__(self, upstream, phase):
        self.upstream = upstream
        self.phase = phase
        self.reached = threading.Event()
        self.release = threading.Event()
        self.lock = threading.Lock()
        self.claimed = False
        self.payload = None
        self.status = None
        self.response = None
        gate = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_): pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
                with gate.lock:
                    intercept = self.path.endswith('/field/refill') and not gate.claimed
                    if intercept:
                        gate.claimed = True
                        gate.payload = json.loads(body)
                if intercept and gate.phase == 'before':
                    gate.reached.set()
                    gate.release.wait(30)
                    self.close_connection = True
                    return
                conn = http.client.HTTPConnection('127.0.0.1', gate.upstream, timeout=10)
                try:
                    conn.request('POST', self.path, body, {'Content-Type': 'application/json',
                                                         'Authorization': self.headers.get('Authorization', '')})
                    response = conn.getresponse()
                    data = response.read()
                    status = response.status
                finally:
                    conn.close()
                if intercept:
                    gate.status, gate.response = status, json.loads(data)
                    gate.reached.set()
                    gate.release.wait(30)
                    self.close_connection = True
                    return
                try:
                    self.send_response(status)
                    self.send_header('Content-Type', 'application/json')
                    self.send_header('Content-Length', str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                except (BrokenPipeError, ConnectionResetError): pass

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def close(self):
        self.release.set()
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--phase', choices=['before', 'after'], required=True)
    args = parser.parse_args()
    output = ROOT / '.cache/refill-http-crash' / (time.strftime('%Y%m%d-%H%M%S') + '-' + args.phase + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('REFILL_HTTP_OUTPUT', output, flush=True)
    binary = build()
    journal = local_database(output / 'domain')
    subprocess.run([str(binary), 'seed-field-fixture', '--database', str(journal), '--block', BLOCK], check=True)
    http_port, game_port = port(), port()
    secret = secrets.token_urlsafe(40)
    settings = {'database': local_database(output / 'admission.db'), 'journal_database': str(journal),
                'server_secret': secret, 'block_id': BLOCK, 'game_host': '127.0.0.1',
                'game_port': game_port, 'port': http_port}
    processes = []
    private = output / 'server.private.json'

    def state():
        with read_only(journal) as db:
            return json.loads(db.execute('SELECT state FROM colonies WHERE block=%s', (BLOCK,)).fetchone()[0])

    def wait(predicate, process, seconds=210):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if process.poll() is not None: raise RuntimeError('Godot exited before expected boundary')
            result = predicate()
            if result: return result
            time.sleep(.02)
        raise TimeoutError('Refill HTTP boundary not reached')

    def launch(name, proxy_port):
        private.write_text(json.dumps({'role': 'server', 'port': game_port, 'server_secret': secret,
            'admission_url': f'http://127.0.0.1:{proxy_port}', 'persistent_state': True,
            'field_simulation': True, 'online_residents': True, 'auto': False}))
        log = (output / (name + '.log')).open('w')
        process = subprocess.Popen([args.godot, '--headless', '--path', str(ROOT),
            'res://scenes/network/lifecycle_session.tscn', '--', str(private)], stdout=log, stderr=subprocess.STDOUT)
        processes.append((process, log))
        return process

    try:
        with ExitStack() as stack:
            stack.enter_context(admission_process(settings, output))
            gate = RefillGate(http_port, args.phase)
            stack.callback(gate.close)
            first = launch('first', gate.server.server_port)
            wait(gate.reached.is_set, first)
            first.kill()
            first.wait()
            gate.release.set()
            captured = state()
            assert_conserved(captured, 100, captured['residents'])
            command_id = gate.payload['command_id']
            with read_only(journal) as db:
                events = db.execute('SELECT COUNT(*) FROM events WHERE command_id=%s', (command_id,)).fetchone()[0]
            assert events == (1 if args.phase == 'after' else 0)
            if args.phase == 'after':
                assert gate.status == 200
                assert captured['resources']['scrap'] == 76
                assert captured['inventory']['scrap'] == 12
            else:
                assert captured['resources']['scrap'] == 88
            # Restart behind a gate which captures the next refill before forwarding.
            recovery = RefillGate(http_port, 'before')
            stack.callback(recovery.close)
            second = launch('restored', recovery.server.server_port)
            wait(lambda: state()['field']['generation'] != captured['field']['generation'], second)
            restored = state()
            assert restored['field']['snapshot'] == captured['field']['snapshot'], 'Takeover changed durable snapshot'
            assert restored['resources'] == captured['resources'], 'Takeover debited resources'
            wait(recovery.reached.is_set, second)
            continued = state()
            assert_conserved(continued, 100, captured['residents'])
            assert continued['inventory']['scrap'] >= captured['inventory']['scrap']
            assert continued['resources'] == captured['resources'], 'Unconfirmed next refill debited resources'
            second.kill()
            second.wait()
            recovery.release.set()
            subprocess.run([str(binary), 'replay', '--database', str(journal), '--block', BLOCK], check=True, stdout=subprocess.DEVNULL)
            for name in ['first', 'restored']:
                text = (output / (name + '.log')).read_text(errors='replace')
                assert 'ERROR:' not in text, name
            report = {'passed': True, 'phase': args.phase, 'refill_event_count_at_crash': events,
                      'inventory_at_crash': captured['inventory']['scrap'],
                      'inventory_after_recovery': continued['inventory']['scrap'],
                      'resources_at_crash': captured['resources']['scrap'],
                      'scope': 'real Godot process killed before forwarding refill / after Go commit before HTTP response; exact takeover snapshot and replay'}
            (output / 'summary.json').write_text(json.dumps(report, indent=2))
            print('REFILL_HTTP_PASS', json.dumps(report), flush=True)
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'phase': args.phase, 'error': repr(exc)}, indent=2))
        raise
    finally:
        for process, log in processes:
            if process.poll() is None: process.kill(); process.wait()
            log.close()
        private.unlink(missing_ok=True)


if __name__ == '__main__':
    main()
