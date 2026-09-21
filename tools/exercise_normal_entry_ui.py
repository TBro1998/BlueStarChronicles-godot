"""Exercise real normal-entry buttons on a named Windows client; no RPC/task test hooks."""
import argparse
import json
import secrets
import subprocess
import sys
import time
from tools.go_backend import ROOT


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--owner-pid', required=True, type=int)
    parser.add_argument('--observer-pid', required=True, type=int)
    parser.add_argument('--cycles', default=4, type=int)
    parser.add_argument('--interval', default=180, type=int)
    args = parser.parse_args()
    if args.cycles < 1 or args.interval < 1: parser.error('cycles and interval must be positive')
    output = ROOT / '.cache/normal-entry-ui' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('NORMAL_UI_OUTPUT', output, flush=True)

    def state():
        raw = subprocess.check_output(['docker', 'exec', 'bsc-block-admission-1', '/app/bsc-backend', 'inspect',
            '--database', '/state/blocks/domain.sqlite3', '--query', "SELECT state FROM colonies WHERE block='grid-v1/6024/2426'"], text=True, timeout=20)
        return json.loads(json.loads(raw)[0][0])

    def wait(predicate, seconds=80):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            current = state()
            if predicate(current): return current
            time.sleep(.25)
        raise TimeoutError('Normal UI action did not confirm in database')

    def input_client(pid, name, click=None):
        command = [sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid),
                   '--screenshot', str(output / (name + '.png'))]
        if click: command += ['--click', *map(str, click)]
        subprocess.run(command, check=True, cwd=ROOT)

    initial = state()
    resident = sorted(initial['residents'])[0]
    actions = []
    for cycle in range(args.cycles):
        time.sleep(args.interval)
        before = wait(lambda s: s['field']['snapshot']['units'][resident]['cargo'] == 1)
        input_client(args.owner_pid, f'{cycle}-carrying')
        input_client(args.owner_pid, f'{cycle}-stop-click', (960, 365))
        stopped = wait(lambda s: s['residents'][resident]['work'] is None and s['field']['snapshot']['units'][resident]['cargo'] == 0)
        assert stopped['inventory']['scrap'] >= before['inventory']['scrap'] + 1
        input_client(args.owner_pid, f'{cycle}-stopped')
        input_client(args.owner_pid, f'{cycle}-resume-click', (960, 309))
        resumed = wait(lambda s: s['residents'][resident]['work'] == 'gather_scrap')
        assert resumed['field']['task_revision'] == before['field']['task_revision'] + 2
        input_client(args.owner_pid, f'{cycle}-leave', (120, 196))
        # Remain out for longer than one resident round trip. Observer keeps the block active.
        leaving_inventory = state()['inventory']['scrap']
        time.sleep(35)
        observed = wait(lambda s: s['inventory']['scrap'] > leaving_inventory)
        assert observed['field']['generation'] == initial['field']['generation']
        input_client(args.observer_pid, f'{cycle}-observer-alone')
        input_client(args.owner_pid, f'{cycle}-return', (560, 502))
        time.sleep(8)
        input_client(args.owner_pid, f'{cycle}-rejoined')
        current = state()
        assert sorted(current['residents']) == sorted(initial['residents'])
        actions.append({'cycle': cycle, 'unix_ms': time.time_ns() // 1000000,
                        'inventory': current['inventory']['scrap'], 'task_revision': current['field']['task_revision']})
        (output / 'progress.json').write_text(json.dumps(actions, indent=2))
        print('NORMAL_UI_CYCLE', json.dumps(actions[-1]), flush=True)
    (output / 'summary.json').write_text(json.dumps({'passed': True, 'cycles': actions,
        'scope': 'OS mouse events on existing normal main-scene clients; real user save advances'}, indent=2))


if __name__ == '__main__':
    main()
