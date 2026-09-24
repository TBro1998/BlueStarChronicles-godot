"""M8 lifecycle-node recovery via normal UI and isolated service restarts.

Gameplay uses OS input. SQL is read-only. Only the named sandbox's containers
may be restarted. Requires both clients in the home block after medicine travel.
"""
import argparse
import json
import subprocess
import time
from pathlib import Path
from tools.verify_expedition_ui import ExpeditionRun
from tools.verify_medical_ui import click
from tools.verify_entry_polish_ui import latest_sample


class RecoveryRun(ExpeditionRun):
    def snapshot(self, name):
        profiles = {actor: self.profile(actor) for actor in self.actors}
        self.save(name, {'state': self.state(), 'profiles': profiles})
        return profiles

    def assert_profiles(self, before, after):
        for actor in self.actors:
            for key in ('health', 'life', 'ship_block', 'ship_status', 'items', 'respawns'):
                assert after[actor].get(key) == before[actor].get(key), (actor, key)

    def cycle(self, label, subject):
        before = self.snapshot(label+'-before')
        pid = self.owner if subject == self.actors[0] else self.observer
        self.depart(pid)
        self.map_travel(175, 237, pid=pid)
        self.lobby_click('enter', pid=pid)
        self.await_running(pid)
        self.assert_profiles(before, {actor: self.profile(actor) for actor in self.actors})
        self.depart(pid)
        self.map_travel(321, 320, pid=pid)
        self.lobby_click('enter', pid=pid)
        self.wait_clients()
        self.checks.append(label+': cross-block return keeps life, health and items')
        for client in self.clients:
            self.depart(client)
        deadline = time.monotonic()+160
        while time.monotonic() < deadline:
            states = [json.loads(s) for (s,) in self.query('SELECT state FROM colonies')]
            if all('field' not in state for state in states):
                break
            time.sleep(1)
        else:
            raise TimeoutError('Both blocks did not sleep')
        self.assert_profiles(before, self.snapshot(label+'-asleep'))
        subprocess.run(['docker', 'restart', self.runtime['admission'], self.runtime['scheduler']],
                       check=True, capture_output=True, timeout=60)
        time.sleep(3)
        for client in self.clients:
            self.lobby_click('refresh', pid=client)
            self.lobby_click('enter', pid=client)
        self.wait_clients()
        after = self.snapshot(label+'-awake')
        self.assert_profiles(before, after)
        for client in self.clients:
            sample = latest_sample(self, client, time.time_ns()//1000000)
            for actor in self.actors:
                assert sample['view']['industry']['players'][actor] == after[actor]
        self.checks.append(label+': both clients agree after two-block sleep and service restart')
        self.save('checks', self.checks)

    def disconnect_cycle(self, label):
        before = self.snapshot(label+'-disconnect-before')
        container = self.runtime['block_container']
        if not container.startswith('bsc-normal-'):
            raise ValueError('Refuse to disrupt a non-sandbox server')
        stamp = time.time_ns()//1000000
        subprocess.run(['docker', 'pause', container], check=True, capture_output=True, timeout=15)
        try:
            time.sleep(20)  # Exceed both client ENet timeout/backoff windows.
        finally:
            subprocess.run(['docker', 'unpause', container], check=True, capture_output=True, timeout=15)
        for pid in self.clients:
            self.ui(label+'-disconnected-'+str(pid), pid=pid)
            # Normal entry automatically returns to its menu on disconnect.
            if not hasattr(self, 'lobby_after'): self.lobby_after = {}
            self.lobby_after[pid] = stamp
            self.lobby_click('refresh', pid=pid)
            self.lobby_click('enter', pid=pid)
        self.wait_clients()
        after = self.snapshot(label+'-reconnected')
        self.assert_profiles(before, after)
        for pid in self.clients:
            sample = latest_sample(self, pid, time.time_ns()//1000000)
            for actor in self.actors:
                assert sample['view']['industry']['players'][actor] == after[actor]
        self.checks.append(label+': ENet timeout and normal reconnect preserve both profiles')
        self.save('checks', self.checks)

    def verify(self, resume=None, disconnect_only=False):
        self.dimensions()
        self.block = self.runtime['blocks'][0]
        state = self.state()
        a = next(k for k, p in state['industry']['players'].items() if p.get('items', {}).get('medicine', 0) > 0)
        b = next(k for k in state['campaign']['assets'] if k != a)
        self.actors = [a, b]
        self.checks = []
        if disconnect_only:
            self.disconnect_cycle(resume or 'current')
            return
        if resume:
            self.cycle(resume, b if resume == 'escaping' else a)
            return
        self.ui('attacker-action', '--move', 500, 450, '--key', 49, pid=self.observer)
        self.shoot_target('player', a, lambda: self.profile(a)['life'] == 'downed', pid=self.observer)
        self.cycle('downed', a)
        self.disconnect_cycle('downed')
        self.ui('downed-manage', '--move', 500, 450, '--key', 51)
        click(self, 'die', 'death-choice')
        self.wait(lambda s: s['industry']['players'][a]['life'] == 'dead', 20)
        self.cycle('dead', a)
        self.disconnect_cycle('dead')
        self.ui('dead-manage', '--move', 500, 450, '--key', 51)
        click(self, 'respawn', 'respawn-after-recovery')
        self.wait(lambda s: s['industry']['players'][a]['life'] == 'alive', 20)
        self.cycle('respawned', a)
        self.disconnect_cycle('respawned')
        self.ui('ship-assault', '--move', 500, 450, '--key', 49)
        self.shoot_target('base', b, lambda: self.profile(b)['ship_status'] == 'escaping')
        self.cycle('escaping', b)
        self.disconnect_cycle('escaping')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--disconnect-only', action='store_true')
    parser.add_argument('--resume-node', choices=('downed', 'dead', 'respawned', 'escaping'))
    args = parser.parse_args()
    run = RecoveryRun(args.runtime, args.output)
    try:
        run.verify(args.resume_node, args.disconnect_only)
        run.save('summary', {'passed': True, 'checks': run.checks,
                            'scope': 'Only recorded checks; node resume and disconnect can be separate stages'})
    except Exception as exc:
        run.save('summary', {'passed': False, 'checks': getattr(run, 'checks', []), 'error': repr(exc)})
        raise


if __name__ == '__main__':
    main()
