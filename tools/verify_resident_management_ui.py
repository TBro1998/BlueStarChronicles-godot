"""M2 OS-input acceptance on an already entered isolated normal-entry sandbox.

Start tools.normal_entry_sandbox, use real menus to claim/register three residents
and enter both clients, then pass its runtime.json. No RPC hooks or save writes.
Coordinates target its default Windows 1152x768 window at 125% display scaling
(922x614 captured client). Screenshots and DB observations are kept in output.
"""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import time
from tools.go_backend import ROOT


def assert_management_conserved(state, total, residents):
    """Delivery counters restart after sleep; cumulative inventory does not."""
    field = state['field']
    snapshot = field['snapshot']
    assert field['online'] and set(state['residents']) == set(snapshot['units']) == set(residents)
    escrow = snapshot['stock'] + snapshot['dropped'] + sum(
        unit['cargo'] + int(unit['reserved']) for unit in snapshot['units'].values())
    assert escrow + snapshot['delivered'] == field['budget'], 'Field escrow changed'
    assert state['resources']['scrap'] + state['inventory']['scrap'] + escrow == total, 'World scrap changed'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    runtime = json.loads(args.runtime.read_text())
    admission = runtime['admission']
    if not admission.startswith('bsc-normal-') or not runtime['network'].startswith('bsc-normal-'):
        raise ValueError('Only an isolated normal-entry sandbox is supported')
    owner, observer = runtime['clients']
    output = args.output.resolve()
    if (output / 'summary.json').exists() or (output / 'progress.json').exists():
        raise FileExistsError('Use a new output directory; previous evidence must be preserved')
    output.mkdir(parents=True, exist_ok=True)
    checks = []

    def query(database, sql):
        return json.loads(subprocess.check_output(['docker', 'exec', admission, '/app/bsc-backend',
            'inspect', '--database', database, '--query', sql], text=True, timeout=15))

    def state():
        return json.loads(query('/state/blocks/domain.sqlite3', 'SELECT state FROM colonies')[0][0])

    def players():
        return {row[0]: json.loads(row[1]) for row in query('/state/players.sqlite3',
            'SELECT player,payload FROM player_records')}

    initial = state()
    ids = sorted(initial['residents'])
    assert len(ids) == 3, 'Register exactly three residents through the normal menu first'
    owner_id = initial['owner']
    total = (initial['resources']['scrap'] + initial['inventory']['scrap']
             + initial['field']['budget'] - initial['field']['snapshot']['delivered'])

    def check(ok, description):
        checks.append({'description': description, 'passed': bool(ok), 'unix_ms': time.time_ns() // 1000000})
        (output / 'progress.json').write_text(json.dumps(checks, indent=2))
        assert ok, description
        print('M2_NORMAL_CHECK', description, flush=True)

    def wait(predicate, seconds=90):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            current = state()
            assert_management_conserved(current, total, ids)
            if predicate(current): return current
            time.sleep(.3)
        raise TimeoutError('M2 normal UI state did not confirm')

    def ui(pid, label, click=None, key=None, hold=.05, repeat=1, native=False):
        command = [sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid),
            '--move', '500', '460', '--screenshot', str(output / (label + '.png')), '--repeat', str(repeat)]
        if click: command += ['--click', *map(str, click)]
        if key is not None: command += ['--key', str(key), '--hold-seconds', str(hold)]
        if native: command += ['--native-events']
        subprocess.run(command, check=True, cwd=ROOT)

    def select(index):
        ui(owner, f'list-{index}', click=(750, 204))
        # Native popup needs OS mouse events, not messages to the parent viewport.
        ui(owner, f'selected-{index}', click=(750, 235 + 22 * index), native=True)

    try:
        ui(owner, 'owner-management', key=51)
        ui(observer, 'observer-readonly', key=51)
        revision = state()['field']['task_revision']
        ui(observer, 'observer-disabled-click', click=(750, 296), repeat=3)
        check(state()['field']['task_revision'] == revision, 'observer UI cannot submit a write (server rejection covered separately)')
        for index, rid in enumerate(ids):
            select(index)
            before = state()
            if before['residents'][rid]['work'] != 'gather_scrap':
                ui(owner, f'assign-{index}-repeat', click=(750, 296), repeat=3)
                current = wait(lambda s: s['residents'][rid]['work'] == 'gather_scrap')
                check(current['field']['task_revision'] == before['field']['task_revision'] + 1,
                      f'list selection assigns only {rid}; repeated click commits once')
        select(0)
        before_players = players()
        ui(owner, 'locate-resident', click=(750, 386))
        time.sleep(3)
        check(math.dist(players()[owner_id]['state']['position'], before_players[owner_id]['state']['position']) < .1,
              'locating a resident does not teleport or directly control the player')
        before = state()
        ui(owner, 'action', key=49)
        before_players = players()
        ui(owner, 'player-moves', key=87, hold=1)
        time.sleep(3)
        after_players = players()
        check(math.dist(after_players[owner_id]['state']['position'], before_players[owner_id]['state']['position']) > 2,
              'normal action input moves the local player')
        check(all(math.dist(before_players[p]['state']['position'], after_players[p]['state']['position']) < .1
                  for p in before_players if p != owner_id), 'local movement does not control observer')
        wait(lambda s: s['inventory']['scrap'] > before['inventory']['scrap'])
        check(True, 'residents deliver while player uses action mode')
        revision = state()['field']['task_revision']
        for cycle in range(2):
            for key in [50, 51, 49]: ui(owner, f'mode-{cycle}-{key}', key=key)
        ui(owner, 'management-return', key=51)
        check(state()['field']['task_revision'] == revision, 'mode changes neither cancel nor resubmit tasks')
        select(0)
        carrying = wait(lambda s: s['field']['snapshot']['units'][ids[0]]['cargo'] == 1)
        ui(owner, 'stop-carrying-repeat', click=(750, 341), repeat=3)
        stopped = wait(lambda s: s['residents'][ids[0]]['work'] is None and s['field']['snapshot']['units'][ids[0]]['cargo'] == 0)
        check(stopped['field']['task_revision'] == carrying['field']['task_revision'] + 1,
              'repeated stop commits one task revision')
        check(stopped['inventory']['scrap'] >= carrying['inventory']['scrap'] + 1,
              'stop while carrying completes delivery; all resource checkpoints conserve')
        ui(owner, 'stopped', key=51)
        ui(owner, 'resume-repeat', click=(750, 296), repeat=3)
        resumed = wait(lambda s: s['residents'][ids[0]]['work'] == 'gather_scrap')
        check(resumed['field']['task_revision'] == stopped['field']['task_revision'] + 1,
              'resume commits once and production continues')
        ui(owner, 'owner-inventory')
        ui(observer, 'observer-inventory')
        before_epoch = players()[owner_id]['owner_epoch']
        ui(owner, 'leave-menu', click=(120, 164))
        leaving = state()
        wait(lambda s: s['inventory']['scrap'] > leaving['inventory']['scrap'])
        check(True, 'observer remains and production continues after owner leaves')
        ui(observer, 'observer-alone')
        # Menu authentication/data download is asynchronous; its loading layout is shorter.
        time.sleep(10)
        ui(owner, 'return-menu-before')
        ui(owner, 'return-click', click=(460, 401))
        deadline = time.monotonic() + 45
        while players()[owner_id]['owner_epoch'] <= before_epoch:
            if time.monotonic() >= deadline: raise TimeoutError('Owner did not rejoin; inspect return menu screenshot')
            time.sleep(.5)
        time.sleep(3)
        ui(owner, 'returned-management', key=51)
        current = state()
        check(sorted(current['residents']) == ids and current['field']['task_revision'] == resumed['field']['task_revision'],
              'leave/return preserves resident identities and task revisions')
        (output / 'state-final.json').write_text(json.dumps(current, indent=2))
        (output / 'players-final.json').write_text(json.dumps(players(), indent=2))
        (output / 'summary.json').write_text(json.dumps({'passed': True, 'checks': checks,
            'scope': 'OS inputs on normal map/colony clients; inspect return screenshot and session logs too',
            'total_scrap': total, 'runtime': str(args.runtime)}, indent=2))
    except Exception as exc:
        (output / 'summary.json').write_text(json.dumps({'passed': False, 'checks': checks, 'error': str(exc)}, indent=2))
        raise


if __name__ == '__main__':
    main()
