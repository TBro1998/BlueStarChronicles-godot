"""Normal graphical player travel acceptance: OS input, read-only SQL, scoped faults.

Run against normal_entry_sandbox with exactly two geographic blocks and two
clients, --performance-probe, and the current gameplay images. Start from fresh
map screens. Never seeds gameplay state or invokes gameplay HTTP/RPC directly.
"""
import argparse
import json
from pathlib import Path
import subprocess
import time
from tools.verify_expedition_ui import ExpeditionRun
from tools.block_identity import block_key


class TravelRun(ExpeditionRun):
    def destination(self, block):
        # Physical coordinates match dimensions()'s 922x614 client. This is
        # real pointer/keyboard input; no direct invocation of travel methods.
        _, x, y = block.split('/')
        self.ui('travel-dialog-' + str(len(self.actions)), '--click', 120, 205)
        self.ui('longitude-' + str(len(self.actions)), '--click', 400, 242, '--text', float(x) / 20 - 180 + .025)
        self.ui('latitude-' + str(len(self.actions)), '--click', 400, 316, '--text', float(y) / 20 - 90 + .025)
        stamp = time.time_ns() // 1000000
        self.ui('depart-' + str(len(self.actions)), '--click', 374, 431)
        deadline = time.monotonic() + 150
        while time.monotonic() < deadline:
            profile = self.profile(self.owner_id)
            if profile.get('current_block') == block:
                self.await_running(self.owner)
                return stamp
            time.sleep(.5)
        raise TimeoutError('Destination did not receive player')

    def evidence(self, name):
        data = {}
        for key, database, sql in [
            ('handoffs', 'domain', 'SELECT player,payload FROM player_handoffs'),
            ('profiles', 'domain', 'SELECT player,payload FROM campaign_players'),
            ('assets', 'players', 'SELECT asset,payload FROM asset_snapshots'),
            ('transfers', 'players', 'SELECT asset,transfer_id,payload FROM asset_transfers'),
            ('players', 'players', 'SELECT player,payload FROM player_records'),
        ]:
            data[key] = self.query(sql, database)
        self.save(name, data)
        return data

    def run(self):
        self.setup_two()
        source, target = self.runtime['blocks']
        # Carry the entity's actual backpack; no menu loading or synthetic goods.
        backpack = self.profile(self.owner_id).get('backpack', {})
        self.save('backpack-before-travel', backpack)
        stamp = self.destination(target)
        self.wait_clients(count=2, after=stamp)
        self.evidence('target-arrival')
        assert self.profile(self.owner_id).get('backpack', {}) == backpack
        self.ui('target-two-players')
        # Fault scope is restricted by ExpeditionRun's sandbox-name guard.
        subprocess.run(['docker', 'stop', '--timeout', '1', self.runtime['admission']], check=True)
        time.sleep(5)
        subprocess.run(['docker', 'start', self.runtime['admission']], check=True)
        self.wait_clients(count=2, after=time.time_ns() // 1000000)
        server = self.runtime['network'] + '-block-' + block_key(target)
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            text = subprocess.check_output(['docker', 'logs', server], stderr=subprocess.STDOUT, text=True)
            if 'ADMISSION_DEGRADED' in text and 'ADMISSION_RECOVERED' in text: break
            time.sleep(.5)
        else: raise TimeoutError('Dedicated server did not confirm admission recovery')
        self.save('admission-recovered', {'passed': True})
        stamp = time.time_ns() // 1000000
        registrations = text.count('LIFE_REGISTERED')
        subprocess.run(['docker', 'kill', server], check=True)
        subprocess.run(['docker', 'start', server], check=True)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            restarted = subprocess.check_output(['docker', 'logs', server], stderr=subprocess.STDOUT, text=True)
            if restarted.count('LIFE_REGISTERED') > registrations: break
            time.sleep(.5)
        else: raise TimeoutError('Restarted target did not finish registration')
        for pid in self.clients:
            self.lobby_click('enter', pid=pid, after=stamp)
        self.wait_clients(count=2, after=stamp)
        self.evidence('crash-recovered')
        self.destination(source)
        assert self.profile(self.owner_id).get('backpack', {}) == backpack
        final = self.evidence('roundtrip')
        portable = [json.loads(payload) for _, payload in final['assets']]
        assert len(portable) == 2 and all(unit['status'] == 'consumed' and unit['snapshot'] is None for unit in portable)
        records = {player: json.loads(payload) for player, payload in final['players']}
        assert records[self.owner_id]['owner_block'] == source
        assert records[self.owner_id]['owner_generation']
        self.ui('roundtrip-complete')
        for block in (source, target):
            result = subprocess.check_output(['docker', 'exec', self.runtime['admission'], '/app/bsc-backend',
                'replay', '--database', 'domain', '--block', block], text=True)
            self.save('replay-' + block_key(block), json.loads(result))
        self.save('summary', {'passed': True, 'scope': 'two graphical clients, OS menu input, ENet roundtrip, admission interruption and target crash',
                              'production_modified': False, 'blocks': [source, target], 'backpack': backpack})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    run = TravelRun(args.runtime, args.output)
    if len(run.runtime['blocks']) != 2 or len(run.clients) != 2:
        parser.error('requires two blocks and two clients')
    try:
        run.run()
    except Exception as exc:
        run.save('summary', {'passed': False, 'error': str(exc), 'runtime': str(args.runtime)})
        raise


if __name__ == '__main__':
    main()
