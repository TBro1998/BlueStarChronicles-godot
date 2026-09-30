"""Drive a 4-player vehicle-fleet (or matching no-fleet baseline) sandbox run.

Launch the sandbox with --players 4 --performance-probe --fleet-driver. Entry
uses the real map/colony menus and OS input (tools.verify_m5_ui.Run). Every
player deploys their own ship, then one setup-only fixture tops up each active
ship's inventory (seed-vehicle-fixture, block still asleep). In the field every
game action goes through the client's own command path via the file probe
(lifecycle_session._run_probe_command): each player plans their own vehicle
factory, then with --fleet queues three vehicles and keeps them moving with
vehicle_order. Every wait reads the client's confirmed status file or the
authoritative database; nothing sleeps on an assumed duration.

Both runs build the factories, register three gathering residents and use the
same measurement window, so fleet minus baseline isolates the vehicles. The
verdict is tools.fleet_acceptance; this driver only records evidence.
"""
from __future__ import annotations
import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import time

from tools.resident_endurance import working_set
from tools.verify_m5_ui import Run

# Walker carries turrets and parked armed vehicles fire at hostile players, so
# a walker fleet would measure a battle, not a fleet.
TEMPLATES = ('transport', 'harvester', 'hovercraft', 'rotorcraft')
GOAL_PAIRS = (((6, 6), (26, 26)), ((6, 26), (26, 6)), ((16, 4), (16, 28)), ((4, 16), (28, 16)))
# Factory offsets from the player's cell: centre within 8 m (queue_vehicle
# reach), footprint clear of the player. Rotation 1 turns the long side.
FACTORY_OFFSETS = ((0, 3, 0), (0, -3, 0), (3, 0, 1), (-3, 0, 1), (2, 3, 0), (-2, 3, 0), (2, -3, 0), (-2, -3, 0),
                   (3, 2, 1), (-3, 2, 1), (3, -2, 1), (-3, -2, 1))
RETRY = {'busy_or_unavailable', 'build_revision_conflict', 'industry_revision_conflict'}
PER_PLAYER = 3


def templates_for(index):
    """Three distinct non-walker templates per player, rotated so the block holds a mix."""
    return [TEMPLATES[(index + k) % len(TEMPLATES)] for k in range(PER_PLAYER)]


def factory_candidates(cell):
    for dx, dy, rotation in FACTORY_OFFSETS:
        x, y = cell[0] + dx, cell[1] + dy
        if 2 <= x <= 30 and 2 <= y <= 30: yield [x, y], rotation


def goal_cycle(slot):
    """Alternate between two far-apart cells, then the other pairs if unreachable."""
    pairs = GOAL_PAIRS[slot % len(GOAL_PAIRS):] + GOAL_PAIRS[:slot % len(GOAL_PAIRS)]
    return [list(point) for pair in pairs for point in pair]


def vehicle_census(state):
    """Authoritative catalogue as the assessor reads it: {id: {owner, status}}."""
    vehicles = state.get('industry', {}).get('vehicles', {})
    return {'vehicles': {id: {'owner': v.get('owner'), 'status': v.get('status')} for id, v in vehicles.items()}}


def parse_status(text):
    """The client rewrites status.json in place; a torn read is not an answer."""
    try:
        status = json.loads(text)
    except json.JSONDecodeError:
        return None
    return status if isinstance(status, dict) and 'answers' in status else None


def parse_net_dev(text):
    """Container interface totals from /proc/net/dev, loopback excluded."""
    rx = tx = 0
    for line in text.splitlines()[2:]:
        name, _, fields = line.partition(':')
        if not fields or name.strip() == 'lo': continue
        values = fields.split()
        rx += int(values[0]); tx += int(values[8])
    return {'rx_bytes': rx, 'tx_bytes': tx}


class FleetRun(Run):
    def __init__(self, runtime, output):
        super().__init__(runtime, output)
        self.probes = [Path(p) for p in self.runtime.get('probe_directories', [])]
        if len(self.clients) != 4 or len(self.probes) != 4:
            raise ValueError('Launch sandbox with --players 4 --fleet-driver')
        self.factories = {}

    # --- probe channel -------------------------------------------------
    def status(self, index, predicate=lambda s: True, seconds=60):
        path = self.probes[index] / 'status.json'
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.check_monitor()
            status = parse_status(path.read_text(encoding='utf-8')) if path.exists() else None
            if status is not None and predicate(status): return status
            time.sleep(.25)
        raise TimeoutError(f'Client {index} status did not confirm')

    def send(self, index, command, seconds=30):
        """One request through the client's own command path; returns its error ('' = accepted)."""
        before = self.status(index, lambda s: s['running'] and s['ready'] and not s['pending'], seconds)
        staging = self.probes[index] / 'command.tmp'
        staging.write_text(json.dumps(command), encoding='utf-8')
        os.replace(staging, self.probes[index] / 'command.json')
        after = self.status(index, lambda s: s['answers'] > before['answers'] and not s['pending'], seconds)
        self.actions.append({'action': 'probe', 'client': index, 'command': command, 'error': after['error'],
                             'unix_ms': time.time_ns() // 1000000})
        return after['error']

    def request(self, index, command, attempts=20):
        for _ in range(attempts):
            error = self.send(index, command)
            if error not in RETRY: return error
            self.status(index, lambda s: not s['pending'])
        return error

    # --- setup ---------------------------------------------------------
    def assets(self):
        state = self.query('SELECT state FROM colonies')
        if not state: return {}
        campaign = json.loads(state[0][0]).get('campaign', {})
        return {k: v for k, v in campaign.get('assets', {}).items() if v.get('status') == 'active'}

    def wait_assets(self, count, seconds=90):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if len(self.assets()) >= count: return
            time.sleep(.5)
        raise TimeoutError(f'{count} ships were not deployed')

    def setup(self, gather=True):
        self.dimensions()
        for pid in self.clients:
            self.ui(f'{pid}-map-zoom', '--click', 31, 90, '--repeat', 10, pid=pid)
            self.ui(f'{pid}-map-pick', '--click', 321, 320, pid=pid)
            self.ui(f'{pid}-colony', '--click', 731, 547, pid=pid)
        after = time.time_ns() // 1000000
        self.lobby_click('claim')
        self.wait_assets(1)
        for _ in range(3):
            ready_after = after
            after = time.time_ns() // 1000000
            self.lobby_click('register', after=ready_after)
        # Every player owns their own ship: queue_vehicle charges the actor's asset.
        for count, pid in enumerate(self.observers, start=2):
            after = time.time_ns() // 1000000
            self.lobby_click('refresh', pid=pid)
            self.lobby_click('claim', pid=pid, after=after)
            self.wait_assets(count)
        # Setup only, while nobody is in the block: materials, not vehicles.
        subprocess.run(['docker', 'exec', self.runtime['admission'], '/app/bsc-backend', 'seed-vehicle-fixture',
                        '--block', self.runtime['blocks'][0], '--assets', '4'], check=True, timeout=30)
        self.save('seeded', json.loads(self.query('SELECT state FROM colonies')[0][0]))
        after = time.time_ns() // 1000000
        self.lobby_click('enter', after=after)
        self.wait(lambda s: 'field' in s and len(s['residents']) == 3)
        for pid in self.observers:
            after = time.time_ns() // 1000000
            self.lobby_click('refresh', pid=pid)
            self.lobby_click('enter', pid=pid, after=after)
        self.wait_clients(after=after)
        for index in range(4): self.status(index, lambda s: s['running'] and s['ready'] and 'cell' in s, 90)
        self.started = time.monotonic()
        if gather:
            # The same resident load as the M5 soak, in both runs.
            state = self.state()
            self.ui('management', '--move', 500, 450, '--key', 51)
            for index, rid in enumerate(sorted(state['residents'])):
                self.ui(f'list-{index}', '--click', 750, 204)
                self.ui(f'select-{index}', '--click', 750, 235 + 22 * index, '--native-events')
                self.ui(f'gather-{index}', '--click', 750, 296, '--repeat', 3)
                self.wait(lambda s: s['residents'][rid]['work'] == 'gather_scrap', 20)

    def own_factory(self, status):
        return next((id for id, b in status['buildings'].items()
                     if b['owner'] == status['own_id'] and b['type'] == 'vehicle_factory'), None)

    def build_factories(self):
        for index in range(4):
            status = self.status(index, lambda s: 'cell' in s)
            errors = []
            for cell, rotation in factory_candidates(status['cell']):
                error = self.request(index, {'kind': 'construction', 'action': 'plan', 'cell': cell, 'rotation': rotation,
                                             'building': '', 'building_type': 'vehicle_factory'})
                errors.append([cell, rotation, error])
                if not error: break
                if error == 'insufficient_inventory': break
            else:
                raise RuntimeError(f'Client {index} could not place a factory: {errors}')
            if errors[-1][2]: raise RuntimeError(f'Client {index} factory rejected: {errors}')
            self.save(f'factory-{index}', errors)
        # The block steps one constructing building at a time; wait for all four.
        for index in range(4):
            status = self.status(index, lambda s: (f := self.own_factory(s)) and s['buildings'][f]['status'] == 'completed', 240)
            self.factories[index] = self.own_factory(status)

    def build_fleet(self):
        remaining = {index: templates_for(index) for index in range(4)}
        for index, templates in remaining.items():
            for slot, template in enumerate(templates):
                error = self.request(index, {'kind': 'vehicle', 'action': 'save_blueprint', 'slot': slot, 'template': template})
                if error: raise RuntimeError(f'Client {index} blueprint {template}: {error}')
        end = time.monotonic() + 600
        while any(remaining.values()):
            if time.monotonic() > end: raise TimeoutError('Fleet was not queued in time')
            for index, templates in remaining.items():
                if not templates: continue
                status = self.status(index, lambda s: not s['pending'])
                own = [v for v in status['vehicles'].values() if v['owner'] == status['own_id']]
                if any(v['status'] == 'building' for v in own): continue
                error = self.request(index, {'kind': 'vehicle', 'action': 'queue_vehicle', 'building': self.factories[index],
                                             'template': templates[0]})
                if error == 'vehicle_factory_busy': continue
                if error: raise RuntimeError(f'Client {index} queue {templates[0]}: {error}')
                templates.pop(0)
            time.sleep(.5)
        for index in range(4):
            self.status(index, lambda s: sum(v['owner'] == s['own_id'] and v['status'] == 'ready'
                                             for v in s['vehicles'].values()) == PER_PLAYER, 240)

    def keep_moving(self, goals):
        """Re-order every stopped ready vehicle; each client only orders its own."""
        orders = 0
        for index in range(4):
            status = self.status(index, lambda s: not s['pending'])
            for id, v in sorted(status['vehicles'].items()):
                if v['owner'] != status['own_id'] or v['status'] != 'ready' or v['moving'] or not v['mobile']: continue
                cycle = goals.setdefault(id, goal_cycle(len(goals)))
                for _ in range(len(cycle)):
                    goal = cycle.pop(0); cycle.append(goal)
                    error = self.request(index, {'kind': 'vehicle', 'action': 'vehicle_order', 'vehicle': id, 'goal': goal})
                    if error != 'vehicle_no_route': break
                orders += 1
        return orders

    # --- measurement ---------------------------------------------------
    def sample(self, interval):
        """Docker counters as summarize_m5.summarize_samples reads them, at a short interval."""
        while not self.stop.is_set():
            block = self.runtime['block_container']
            # Exact kernel counters: NetIO keeps three significant digits, far
            # too coarse for a ~9 KB/s increment over 10 s intervals.
            net = parse_net_dev(subprocess.check_output(['docker', 'exec', block, 'cat', '/proc/net/dev'], text=True, timeout=15))
            stats = subprocess.check_output(['docker', 'stats', '--no-stream', '--format', '{{json .}}', block],
                                            text=True, timeout=15).strip()
            row = {'unix_ms': time.time_ns() // 1000000, 'seconds': time.monotonic() - self.started,
                   'clients_rss': [working_set(p) for p in self.clients], 'docker': json.loads(stats), 'net': net}
            with (self.output / 'samples.jsonl').open('a', encoding='utf-8') as stream:
                stream.write(json.dumps(row) + '\n')
            self.stop.wait(interval)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--fleet', action='store_true', help='Build 12 vehicles; omit for the matching baseline')
    parser.add_argument('--seconds', type=int, default=300, help='Measured window after warmup')
    parser.add_argument('--warmup', type=int, default=30, help='Excluded seconds after the fleet first moves (join burst, cold LimboHSM)')
    parser.add_argument('--interval', type=float, default=1.0, help='Pause between docker stats calls (each call takes ~1-2 s)')
    parser.add_argument('--keep-sandbox', action='store_true', help='Do not ask the sandbox to finish afterwards')
    args = parser.parse_args()
    if not 240 <= args.seconds <= 3600: parser.error('--seconds must be 240..3600')
    run = FleetRun(args.runtime, args.output.resolve())
    result = {'fleet': args.fleet, 'players': 4, 'runtime': str(args.runtime), 'completed': False,
              'scope': 'normal entry; 4 players each with own ship and factory; 3 gathering residents' +
                       ('; 12 vehicles (3 per player, no walker) re-ordered whenever stopped' if args.fleet else '; no vehicles')}
    goals = {}
    try:
        run.setup()
        run.build_factories()
        if args.fleet:
            run.build_fleet()
            run.keep_moving(goals)
        result['image'] = subprocess.check_output(['docker', 'inspect', '--format', '{{.Image}}',
                                                   run.runtime['block_container']], text=True, timeout=15).strip()
        warm_end = time.monotonic() + args.warmup
        while time.monotonic() < warm_end:
            if args.fleet: run.keep_moving(goals)
            time.sleep(.5)
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            result['window'] = {'start_unix_ms': time.time_ns() // 1000000}
            sampler = pool.submit(run.sample, args.interval)
            orders, census_due, censuses = 0, time.monotonic() + args.seconds / 2, []
            try:
                end = time.monotonic() + args.seconds
                while time.monotonic() < end:
                    if sampler.done(): sampler.result()
                    if args.fleet: orders += run.keep_moving(goals)
                    if census_due and time.monotonic() >= census_due:
                        censuses.append(vehicle_census(run.state())); census_due = None
                    time.sleep(.5)
                censuses.append(vehicle_census(run.state()))
            finally:
                run.stop.set()
            sampler.result()
            result['window']['end_unix_ms'] = time.time_ns() // 1000000
        result.update(orders=orders, censuses=censuses)
        run.save('census', censuses[-1])
        run.capture_server('server.log')
        result['completed'] = True
    except Exception as exc:
        result['error'] = repr(exc)
        try: run.capture_server('server-failure.log')
        except Exception as capture_error: result['log_capture_error'] = repr(capture_error)
        raise
    finally:
        run.stop.set()
        run.save('actions', run.actions)
        run.save('summary', result)
        if not args.keep_sandbox:
            (args.runtime.parent / 'control.txt').write_text('finish', encoding='utf-8')
    return 0


if __name__ == '__main__': raise SystemExit(main())
