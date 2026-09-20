"""Local real-HTTP/Godot authority check: checkpoint, crash, reopen DB, recover, fence.
Uses an isolated test colony and block server; no user identity or production service needed.
"""
import argparse
import json
from pathlib import Path
import secrets
import socket
import subprocess
import threading
import time
from http.server import ThreadingHTTPServer
from server.admission.service import Admissions, handler_for
from server.domain.journal import Journal

ROOT = Path(__file__).resolve().parents[1]
BLOCK = 'grid-v1/6029/2424'


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    args = parser.parse_args()
    output = ROOT / '.cache/field-authority' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    secret = secrets.token_urlsafe(40)
    http_port, game_port = port(), port()
    service = Admissions({'database': str(output / 'admission.db'), 'server_secret': secret,
                         'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': game_port})
    journal_path = output / 'domain.db'
    service.journal = Journal(journal_path)
    journal = service.journal
    journal.create(BLOCK, {'scrap': 100})
    journal.command(BLOCK, 'claim', {'type': 'claim', 'owner': 'test-owner'}, actor='test-owner')
    for index in range(3):
        rid = 'resident-' + str(index)
        journal.command(BLOCK, 'register-' + rid, {'type': 'register', 'resident': rid}, actor='test-owner')
        journal.command(BLOCK, 'assign-' + rid, {'type': 'assign', 'resident': rid, 'work': 'gather_scrap'}, actor='test-owner')
    http = ThreadingHTTPServer(('127.0.0.1', http_port), handler_for(service))
    thread = threading.Thread(target=http.serve_forever, daemon=True)
    thread.start()
    processes = []
    config_path = output / 'server.private.json'
    config_path.write_text(json.dumps({'role': 'server', 'port': game_port, 'admission_url': f'http://127.0.0.1:{http_port}',
        'server_secret': secret, 'persistent_state': True, 'field_simulation': True, 'auto': False}))

    def launch(name):
        log = (output / (name + '.log')).open('w')
        proc = subprocess.Popen([args.godot, '--headless', '--path', str(ROOT), 'res://scenes/network/lifecycle_session.tscn', '--', str(config_path)],
                                cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        processes.append((proc, log))
        return proc

    def wait(condition, proc, seconds=55):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            if proc.poll() is not None:
                raise RuntimeError('Godot exited; inspect ' + str(output))
            result = condition()
            if result:
                return result
            time.sleep(0.1)
        raise RuntimeError('Field verification timeout; inspect ' + str(output))

    def field():
        return service.journal.read(BLOCK)['state'].get('field', {})

    try:
        first = launch('first')
        wait(lambda: field().get('snapshot', {}).get('delivered', 0) > 0, first)
        first.kill(); first.wait()
        # Drain and serialize with request handler before closing/reopening the journal.
        with service.lock:
            committed = service.journal.read(BLOCK)
            service.journal.replay(BLOCK)
            service.journal.close()
            service.journal = Journal(journal_path)
            if service.journal.read(BLOCK) != committed:
                raise RuntimeError('Database reopen changed committed state')
        second = launch('restored')
        wait(lambda: field().get('generation') != committed['state']['field']['generation'], second)
        restored = field()
        if restored['snapshot'] != committed['state']['field']['snapshot']:
            raise RuntimeError('Takeover did not preserve the exact checkpoint')
        wait(lambda: field().get('revision', 0) > restored['revision'], second)
        state = service.journal.read(BLOCK)['state']
        if state['inventory']['scrap'] != state['field']['snapshot']['delivered']:
            raise RuntimeError('Delivery was credited more than once')
        before = service.journal.read(BLOCK)
        if service.journal.catch_up(BLOCK) != before:
            raise RuntimeError('Abstract executor advanced during field ownership')
        service.journal.replay(BLOCK)
        # Drop HTTP entirely: the field writer must stop, not run until its next restart.
        http.shutdown(); http.server_close()
        until = time.monotonic() + 18
        while second.poll() is None and time.monotonic() < until:
            time.sleep(0.1)
        if second.poll() != 1:
            raise RuntimeError('HTTP outage did not fail closed')
        restored_log = (output / 'restored.log').read_text(errors='replace')
        if 'Field checkpoint failed; simulation stopped' not in restored_log:
            raise RuntimeError('Unexpected failure during outage')
        report = {'passed': True, 'recovered_revision': restored['revision'], 'delivered': state['field']['snapshot']['delivered'],
                  'scope': 'real HTTP, Godot authority, real terrain, process crash, SQLite reopen, recovery, outage fail closed'}
        (output / 'summary.json').write_text(json.dumps(report, indent=2))
        print('FIELD_AUTHORITY_PASS', output)
        return 0
    finally:
        for proc, log in processes:
            if proc.poll() is None:
                proc.kill(); proc.wait()
            log.close()
        http.shutdown(); http.server_close()
        service.journal.close(); service.close()
        config_path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
