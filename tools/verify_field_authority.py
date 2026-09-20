"""Local real-HTTP/Godot authority check: checkpoint, crash, reopen DB, recover, fence.
Uses an isolated test colony and block server; no user identity or production service needed.
"""
import argparse
import json
from pathlib import Path
import secrets
import socket
import subprocess
import sqlite3
import time
from tools.go_backend import admission_process, build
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
    journal_path = output / 'domain.db'
    journal = Journal(journal_path)  # Seed a legacy fixture only before Go takes ownership.
    journal.create(BLOCK, {'scrap': 100})
    journal.command(BLOCK, 'claim', {'type': 'claim', 'owner': 'test-owner'}, actor='test-owner')
    for index in range(3):
        rid = 'resident-' + str(index)
        journal.command(BLOCK, 'register-' + rid, {'type': 'register', 'resident': rid}, actor='test-owner')
        journal.command(BLOCK, 'assign-' + rid, {'type': 'assign', 'resident': rid, 'work': 'gather_scrap'}, actor='test-owner')
    journal.close()
    service_config = {'database': str(output / 'admission.db'), 'server_secret': secret,
                      'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': game_port,
                      'port': http_port, 'journal_database': str(journal_path)}
    runtime = admission_process(service_config, output)
    runtime.__enter__()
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

    def read():
        with sqlite3.connect(journal_path.as_uri() + '?mode=ro', uri=True) as db:
            state, seq, chain = db.execute('SELECT state,seq,chain FROM colonies WHERE block=?', (BLOCK,)).fetchone()
            return {'state': json.loads(state), 'sequence': seq, 'chain': chain}

    def replay():
        return json.loads(subprocess.check_output([str(build()), 'replay', '--database', str(journal_path), '--block', BLOCK], text=True))

    def field():
        return read()['state'].get('field', {})

    try:
        first = launch('first')
        wait(lambda: field().get('snapshot', {}).get('delivered', 0) > 0, first)
        first.kill(); first.wait()
        committed = read()
        replay()
        runtime.__exit__(None, None, None)
        runtime = admission_process(service_config, output)
        runtime.__enter__()
        if read() != committed:
            raise RuntimeError('Database reopen changed committed state')
        second = launch('restored')
        wait(lambda: field().get('generation') != committed['state']['field']['generation'], second)
        restored = field()
        if restored['snapshot'] != committed['state']['field']['snapshot']:
            raise RuntimeError('Takeover did not preserve the exact checkpoint')
        wait(lambda: field().get('revision', 0) > restored['revision'], second)
        state = read()['state']
        if state['inventory']['scrap'] != state['field']['snapshot']['delivered']:
            raise RuntimeError('Delivery was credited more than once')
        replay()
        # Drop HTTP entirely: the field writer must stop, not run until its next restart.
        runtime.__exit__(None, None, None)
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
        runtime.__exit__(None, None, None)
        config_path.unlink(missing_ok=True)


if __name__ == '__main__':
    raise SystemExit(main())
