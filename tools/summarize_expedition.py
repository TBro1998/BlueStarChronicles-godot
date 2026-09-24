"""Read-only M8 cold-backup accounting, old-asset checks and hash replay."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path
from tools.go_backend import ROOT
from tools.verify_m5_ui import scrap_total


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--database', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        raise FileExistsError('Preserve earlier evidence: '+str(args.output))
    database = args.database.resolve()
    if not database.is_relative_to((ROOT/'.cache/normal-entry-sandbox').resolve()):
        raise ValueError('Only an isolated sandbox cold backup is accepted')
    before = hashlib.sha256(database.read_bytes()).hexdigest()
    def tool(command, *extra):
        result = subprocess.run(['go', '-C', str(ROOT/'server/go'), 'run', './cmd/bsc-backend',
                                 command, '--database', str(database), *extra],
                                check=True, capture_output=True, text=True, encoding='utf-8', timeout=90)
        return json.loads(result.stdout)
    rows = tool('inspect', '--query', 'SELECT block,state FROM colonies ORDER BY block')
    profiles = {p: json.loads(s) for p, s in tool('inspect', '--query', 'SELECT player,payload FROM campaign_players')}
    checks, replay = [], {}
    exports, imports, costs, grants = 0, 0, 0, 0
    for block, raw in rows:
        state = json.loads(raw)
        genesis = tool('inspect', '--query', "SELECT command FROM events WHERE seq=0 AND block='"+block+"'")
        initial = json.loads(genesis[0][0])['state']['resources']['scrap']
        assert scrap_total(state) == initial, (block, 'scrap conservation', scrap_total(state), initial)
        c = state['campaign']
        exports += c.get('exported_scrap', 0)
        imports += c.get('imported_scrap', 0)
        costs += c.get('outpost_scrap_spent', 0)
        grants += c.get('issued_scrap', 0)
        replay[block] = tool('replay', '--block', block)
        checks.append(block+': per-block material conservation and complete event replay')
    cargo = sum(p.get('items', {}).get('scrap', 0) for p in profiles.values())
    assert exports-imports == cargo, ('global cargo', exports, imports, cargo)
    assert grants == 12*sum(p.get('ship_supply_grants', 0) for p in profiles.values()), 'supply grant mismatch'
    assert len(profiles) == 2, 'identity count changed'
    for player, profile in profiles.items():
        ships = [json.loads(raw)['campaign']['assets'].get(player, {}) for _, raw in rows]
        active = sum(a.get('kind') == 'ship' and a.get('status') == 'active' for a in ships)
        assert active == (1 if profile['ship_status'] == 'active' else 0), 'active ship duplicated'
    checks.extend(['global cargo exports/imports conserved', 'starter supplies match recorded ship grants',
                   'exactly two identities and at most one active ship per player'])
    assert hashlib.sha256(database.read_bytes()).hexdigest() == before, 'read-only inspection modified backup'
    report = {'passed': True, 'database_sha256': before, 'checks': checks, 'replay': replay,
              'profiles': profiles, 'exports': exports, 'imports': imports, 'cargo': cargo,
              'outpost_scrap_spent': costs, 'issued_scrap': grants}
    args.output.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding='utf-8')
    print(json.dumps({'passed': True, 'checks': len(checks), 'blocks': len(rows)}))


if __name__ == '__main__':
    main()
