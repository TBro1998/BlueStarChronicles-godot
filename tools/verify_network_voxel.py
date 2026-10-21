"""Real two-process voxel sync: client A places a block, client B must hold it.

`verify_voxel_sync.gd` proves the log and the encoding in one process. What it cannot prove is
that an edit travels between two real clients over a real connection, which is the part that
runs on the deployment. This harness boots the same three processes as
`verify_network_lifecycle.py` -- admission authority, block server, two clients -- and then
drives one edit through the same `place` action the pointer uses.

The proof is a block value, not a counter: each client writes what it holds at the watched
metre into its probe status file, so the assertion is that the client that never sent the
command reads the block the other one placed.

Run: python -m tools.verify_network_voxel --godot <path to godot>
"""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import sys
import time

if __package__ in (None, ''):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools.postgres import local_database
from tools.go_backend import command as backend_command, build
from tools.verify_block_network import request

BLOCK = 'grid-v1/3014/1212'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--output-dir', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    run = secrets.token_hex(8)
    output = args.output_dir or root / '.cache/network-voxel' / (time.strftime('%Y%m%d-%H%M%S') + '-' + run)
    output.mkdir(parents=True, exist_ok=False)
    print('VOXEL_SYNC_OUTPUT', output, flush=True)
    processes = {}
    secret = secrets.token_urlsafe(48)
    url = 'http://127.0.0.1:8768'

    def launch(name, config, authority=False):
        path = output / (name + '.private.json')
        path.write_text(json.dumps(config), encoding='utf-8')
        log = (output / (name + '.log')).open('w', encoding='utf-8')
        if authority:
            cmd = backend_command('admission', path)
        else:
            cmd = [args.godot, '--path', str(root), '--headless',
                   'res://scenes/network/lifecycle_session.tscn', '--', str(path)]
        processes[name] = (subprocess.Popen(cmd, cwd=root, stdout=log, stderr=subprocess.STDOUT), log, path)
        return path

    def text(name):
        return (output / (name + '.log')).read_text(encoding='utf-8', errors='replace')

    def wait(name, marker, timeout=110):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            for key, (proc, _, _) in processes.items():
                if 'ERROR:' in text(key):
                    raise RuntimeError(key + ' runtime error: ' + text(key)[-2500:])
                if proc.poll() is not None:
                    raise RuntimeError(key + ' exited unexpectedly')
            if marker in text(name):
                return
            time.sleep(0.1)
        raise RuntimeError('timeout waiting for ' + marker + ' in ' + name)

    def status(name):
        path = output / (name + '.status.json')
        try:
            return json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return {}

    def command(name, payload):
        (output / (name + '-command.txt')).write_text(json.dumps(payload), encoding='utf-8')

    def await_status(name, predicate, timeout=30, label=''):
        deadline = time.monotonic() + timeout
        last = {}
        while time.monotonic() < deadline:
            last = status(name)
            if last and predicate(last):
                return last
            time.sleep(0.25)
        raise RuntimeError('timeout waiting for ' + (label or name) + ': ' + json.dumps(last)[:800])

    try:
        # The field routes (`/v1/internal/field/*`) only exist when admission has a journal
        # database, and a seeded colony is what gives a player an owner and an inventory.
        # Without both, the first symptom is `Field authority startup failed`, which names the
        # field layer rather than the missing configuration.
        journal = local_database(output / 'domain')
        seed_device = 'voxel-seed-' + run
        code, auth = request('http://127.0.0.1:7350/v2/account/authenticate/device?create=true',
                             {'id': seed_device}, basic='defaultkey')
        if code != 200:
            raise RuntimeError('Nakama authentication failed for the fixture owner')
        code, account = request('http://127.0.0.1:7350/v2/account', bearer=auth['token'])
        if code != 200:
            raise RuntimeError('Nakama account lookup failed')
        owner = account['user']['id']
        subprocess.run([str(build()), 'seed-field-fixture', '--database', str(journal),
                        '--block', BLOCK, '--owner', owner, '--idle'], check=True)
        authority = {'host': '127.0.0.1', 'port': 8768, 'nakama_url': 'http://127.0.0.1:7350',
                     'database': local_database(output / 'tickets.sqlite3'),
                     'journal_database': str(journal), 'server_secret': secret,
                     # The ticket names the port a client dials. `verify_network_lifecycle.py` puts a UDP
                     # impairment proxy on 17939 and points this at it; there is no proxy here, so the
                     # ticket must name the server's own port or every client fails to connect.
                     # Admission runs the reducers through a Godot worker process. Without a
                     # path here it falls back to bare `godot` on PATH, which this machine does
                     # not have; the failure surfaces much later as
                     # `gameplay_executor_unavailable` on the first field command.
                     'gameplay_godot': args.godot, 'gameplay_project': str(root),
                     'block_id': BLOCK, 'game_host': '127.0.0.1', 'game_port': 17938, 'capacity': 2}
        launch('authority', authority, True)
        for _ in range(50):
            try:
                if request(url + '/health')[0] == 200:
                    break
            except OSError:
                time.sleep(0.1)
        # `field_simulation` is what makes the server publish a resident view at all: without it
        # every client's `resident_view` stays empty, `request_place` refuses early, and this
        # harness would report a view timeout instead of a sync result.
        launch('server', {'role': 'server', 'port': 17938, 'admission_url': url,
                          'server_secret': secret, 'auto': True, 'persistent_state': True,
                          'field_simulation': True, 'online_residents': True})
        wait('server', 'LIFE_REGISTERED')

        # `auto: false` keeps the actor standing where the server spawned it. With the scripted
        # client driving, a walking actor is a moving target: the metre chosen from its position
        # a second earlier is out of pickaxe reach by the time the swing lands.
        def client(name, device):
            return launch(name, {'role': 'client', 'admission_url': url, 'device_id': device, 'auto': False,
                                 'probe_commands': True,
                                 'resident_probe_command': str(output / (name + '-command.txt')),
                                 'probe_status': str(output / (name + '.status.json'))})

        # Client 1 is the colony owner the fixture seeded; client 2 is a different identity on
        # purpose, because it has to receive an edit it never asked for.
        client('client1', seed_device)
        client('client2', 'voxel-player-b-' + run)
        wait('server', '"players":2')
        for name in ('client1', 'client2'):
            wait(name, 'LIFE_RUNNING ')
            await_status(name, lambda s: s.get('ready') is True, label=name + ' view ready')

        # The metre is chosen from where the server actually put the actor, not guessed: the
        # reducer refuses a metre further than `VoxelWorldNode.DIG_REACH` away, and the spawn
        # point depends on the fixture. One metre below the feet is solid ground.
        # Wait until the actor has stopped walking to its spawn: the position is read again just
        # before the swing, because a metre chosen from a stale coordinate is metres away from
        # where the pickaxe actually is, and `Equipment` reach is 3 m.
        await_status('client1', lambda s: s.get('position') is not None, label='client1 position')
        settled = None
        for _ in range(40):
            first = (status('client1').get('position') or [0, 0, 0])
            time.sleep(0.5)
            second = (status('client1').get('position') or [0, 0, 0])
            if first == second:
                settled = second
                break
        if settled is None:
            raise RuntimeError('client1 never stopped moving; cannot pick a metre in reach')
        feet = settled
        # The metre to watch is the *surface* block one metre to the side, at the feet's own
        # whole-metre height. Two things constrain this, and both are the game's rules rather
        # than the harness's convenience:
        #
        # - `in_sector` judges a swing on the horizontal offset, so aiming straight down at the
        #   metre under the feet is dropped before it reaches the reducer;
        # - `clear_line` refuses a target the ray cannot reach, so a metre *below* the surface is
        #   refused because the surface block is in the way. A player aiming at a face aims at
        #   the topmost solid metre, which is what `floori(feet.y)` names.
        # `feet[1]` is the standing height (a float just above the surface), so the solid metre
        # under the player is `floori(feet[1]) - 1`: the player stands *on* the block below.
        watched = [int(feet[0]) + 1, int(feet[1]) - 1, int(feet[2])]
        for name in ('client1', 'client2'):
            command(name, {'kind': 'watch', 'metre': watched})

        before = {}
        for name in ('client1', 'client2'):
            before[name] = await_status(name, lambda s: 'voxel' in s, label=name + ' watched metre')
        if before['client1'].get('voxel') != before['client2'].get('voxel'):
            raise RuntimeError('the two clients disagree about the metre before any edit: '
                               + json.dumps({k: v.get('voxel') for k, v in before.items()}))
        if not before['client1'].get('voxel'):
            raise RuntimeError('the watched metre is already air, so an edit there would prove nothing: '
                               + json.dumps(watched))

        # A pickaxe has to be equipped first: `resolve_melee` only collects metres for a mining
        # swing. Two commands, because the session refuses a second request while one is in
        # flight -- exactly as a player's clicks queue.
        command('client1', {'kind': 'equipment', 'item': 'pickaxe', 'slot': 0})
        await_status('client1', lambda s: s.get('answers', 0) >= 1, label='equip answer')
        command('client1', {'kind': 'voxel', 'action': 'mine', 'metre': watched})
        mined = await_status('client1', lambda s: s.get('answers', 0) >= 2, timeout=30,
                             label='mine answer')
        if mined.get('error', ''):
            raise RuntimeError('swing rejected: ' + json.dumps(mined)[:600])

        # The proof: client 2 never sent anything, and now reads air where it read a block.
        moved = await_status('client2', lambda s: s.get('voxel') == 0, timeout=30,
                             label='client2 receiving the edit')
        after = {name: (status(name).get('voxel')) for name in ('client1', 'client2')}
        if after['client2'] != 0 or after['client1'] != 0:
            raise RuntimeError('the edit never reached the other client: ' + json.dumps(after))

        report = {'passed': True, 'block': BLOCK, 'metre': watched,
                  'before': {k: v.get('voxel') for k, v in before.items()}, 'after': after,
                  'client1_answer': {'answers': mined.get('answers'), 'error': mined.get('error', '')},
                  'client2_observed_at': moved.get('unix_ms')}
        (output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print('VOXEL_SYNC_PASS metre', watched, 'became air on both clients')
        return 0
    except Exception as exc:
        (output / 'failure.txt').write_text(str(exc), encoding='utf-8')
        print('VOXEL_SYNC_FAIL', exc, flush=True)
        return 1
    finally:
        for name, (proc, log, _) in processes.items():
            proc.kill()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass
            log.close()


if __name__ == '__main__':
    raise SystemExit(main())
