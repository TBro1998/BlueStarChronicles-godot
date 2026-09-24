"""M6 normal graphical entry acceptance: real OS input and read-only diagnostics.

Uses only uniquely named normal-entry sandboxes. Never seeds inventory/health or
sends gameplay RPCs. Failed runs preserve screenshots and the last domain state.
"""
import argparse
import json
import math
import time
from pathlib import Path
from tools.verify_entry_polish_ui import PolishRun, latest_sample, click_control
from tools.verify_m5_ui import scrap_total, physical_control_center


def reveal(run, key, pid=None):
    pid = pid or run.owner
    for attempt in range(25):
        sample = latest_sample(run, pid, time.time_ns() // 1000000)
        layout = sample['entry_layout']
        control, panel = layout['controls'][key], layout['management']
        if panel['top'] + 12 <= control['top'] and control['top'] + control['height'] <= panel['top'] + panel['height'] - 12:
            return control
        dims = json.loads((run.output / f'client-{pid}-dimensions.json').read_text())
        run.ui(f'reveal-{key}-{len(run.actions)}', '--move', dims['width']-90, dims['height']//2,
               '--wheel', -2 if control['y'] > panel['y'] else 2, pid=pid)
    raise TimeoutError('Cannot reveal ' + key)


def click(run, key, name, pid=None):
    pid = pid or run.owner
    control = reveal(run, key, pid)
    if control['disabled']:
        raise AssertionError(f'{key} disabled: {latest_sample(run, pid)["entry_layout"].get("medical_hint")}')
    click_control(run, pid, key, name)


def recover(run, check):
    saved_medical = run.state()['industry']
    run.save('before-sleep', run.state())
    run.capture_server('server-before-sleep.log')
    for pid in run.clients:
        run.ui(f'leave-{pid}', '--click', 120, 164, pid=pid)
    run.save('asleep', run.wait(lambda s: 'field' not in s, 150))
    time.sleep(4)
    check(run.state()['industry'] == saved_medical, 'Sleep preserves health and cumulative consumption')
    for pid in run.clients:
        stamp = time.time_ns() // 1000000
        run.lobby_click('refresh', pid=pid)
        run.lobby_click('enter', pid=pid, after=stamp)
        run.wait(lambda s: 'field' in s)
    run.wait_clients(after=stamp)
    check(run.state()['industry'] == saved_medical, 'Normal return after sleep preserves medical state')
    for pid in run.clients:
        sample = latest_sample(run, pid, stamp + 1000)
        check(sample['view']['industry'] == saved_medical, f'Client {pid} restores the complete medical state')
        run.ui(f'awake-{pid}', pid=pid)
    run.save('final', run.state())
    for i in range(len(run.clients)):
        text = (run.runtime_path.parent / f'client-{i}.log').read_text(encoding='utf-8')
        check('SCRIPT ERROR' not in text and '\nERROR:' not in text, f'Client {i} has no runtime errors')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--entered', action='store_true', help='Resume an archived setup; does not replace failed evidence')
    parser.add_argument('--recovery-only', action='store_true', help='Only verify already completed medical state through sleep; reports a separate scope')
    args = parser.parse_args()
    run = PolishRun(args.runtime, args.output)
    checks = []
    def check(ok, description):
        checks.append({'passed': bool(ok), 'description': description})
        run.save('checks', checks)
        if not ok: raise AssertionError(description)
    def medical(state): return state.get('industry', {})
    try:
        if args.recovery_only:
            run.dimensions()
            state = run.state()
            run.initial = {'total': scrap_total(state), 'residents': sorted(state['residents'])}
            check(medical(state).get('medical_alloy_spent', 0) >= 3 and len(medical(state)['players']) == 2
                  and all(p['health'] > 0 for p in medical(state)['players'].values()), 'Both players already medically restored')
            recover(run, check)
            run.save('summary', {'passed': True, 'checks': checks, 'scope': 'medical sleep recovery only; initial gameplay evidence is separate'})
            return
        if args.entered:
            run.dimensions()
            state = run.state()
            run.initial = {'total': scrap_total(state), 'residents': sorted(state['residents'])}
            run.ui('resume-management', '--key', 51)
        else:
            run.setup()
        run.wait(lambda s: s['inventory']['scrap'] >= 8)
        if not run.state().get('construction', {}).get('buildings'):
            run.ui('build-mode', '--move', 500, 450, '--key', 50)
            run.ui('plan', '--click', 700, 400)
        run.save('built', run.wait(lambda s: any(b['status']=='completed' for b in s.get('construction', {}).get('buildings', {}).values()), 60))
        run.ui('medical-management', '--move', 500, 450, '--key', 51)
        if not medical(run.state()).get('order', {}).get('enabled'):
            click(run, 'configure', 'configure-production')
        run.save('produced', run.wait(lambda s: s['inventory'].get('alloy', 0) >= 3, 240))
        # Finish escrow before medical measurements so inventory differences are exact.
        click(run, 'pause', 'pause-production')
        run.wait(lambda s: medical(s)['order']['phase']=='idle', 90)
        before = run.state()
        owner = before['owner']
        if medical(before)['defense']['status']=='ready':
            check(reveal(run,'heal')['disabled'], 'Full-health healing is disabled')
            click(run, 'defense', 'start-defense')
        if medical(run.state())['defense']['status']=='active':
            check(reveal(run,'revive')['disabled'], 'Medical commands are disabled during defense')
            run.save('dead', run.wait(lambda s: medical(s).get('players', {}).get(owner, {}).get('health',100)==0, 150))
            run.ui('dead-management-visible')
            run.save('retreated', run.wait(lambda s: medical(s)['defense']['status']!='active', 200))
        before = run.state()
        check(medical(before)['players'][owner]['health']==0, 'Owner died in actual defense and can still manage')
        spent = medical(before).get('medical_alloy_spent',0)
        click(run, 'revive', 'revive-self')
        revived = run.wait(lambda s: medical(s)['players'][owner]['health']==50, 15)
        check(revived['inventory']['alloy']==before['inventory']['alloy']-1 and medical(revived)['medical_alloy_spent']==spent+1, 'Revival charges exactly one material and restores 50 health')
        stamp = time.time_ns() // 1000000
        for pid in run.clients:
            sample = latest_sample(run,pid,stamp+1000)
            check(sample['view']['industry']['players'][owner]['health']==50, f'Client {pid} sees revived health')
            run.ui(f'revived-{pid}',pid=pid)
        run.ui('revived-action','--move',400,380,'--key',49)
        time.sleep(3)
        before_pos=run.players()[owner]['state']['position']
        run.ui('revived-move','--key',87,'--hold-seconds',.6)
        time.sleep(3)
        check(math.dist(before_pos,run.players()[owner]['state']['position'])>.5,'Revived owner can move through normal action input')
        run.ui('heal-management','--key',51)
        click(run,'heal','heal-self')
        healed=run.wait(lambda s: medical(s)['players'][owner]['health']==100,15)
        check(medical(healed)['medical_alloy_spent']==spent+2,'Healing consumes one more material and reaches 100')
        check(reveal(run,'heal')['disabled'],'Full-health button disables after confirmed healing')
        run.ui('observer-management','--key',51,pid=run.observer)
        check(reveal(run,'revive',run.observer)['disabled'],'Observer medical controls remain read-only')
        # Native popups receive OS mouse events, not WM key messages addressed
        # to the main window. Coordinates use the same 922x614 acceptance scale
        # as the resident picker in Run.setup.
        run.ui('target-management','--key',51)
        run.ui('target-menu-space', '--move', 750, 300, '--wheel', -30)
        other=[p for p in medical(run.state())['players'] if p!=owner][0]
        control = reveal(run, 'medical_picker')
        layout = latest_sample(run, run.owner)['entry_layout']
        dims = json.loads((run.output / f'client-{run.owner}-dimensions.json').read_text())
        x, y = physical_control_center(control, layout['viewport'], dims)
        index = sorted(medical(run.state())['players']).index(other)
        click(run, 'medical_picker', 'open-target-picker')
        row_y = round(y + control['height'] * dims['height'] / layout['viewport'][1] / 2 + 11 + 22 * index)
        run.ui('select-observer', '--click', x, row_y, '--native-events')
        check(medical(run.state())['players'][other]['health']==0,'Observer also died in defense')
        click(run,'revive','revive-observer')
        run.save('medical-complete',run.wait(lambda s: medical(s)['players'][other]['health']==50,15))
        stamp=time.time_ns()//1000000
        for pid in run.clients:
            sample=latest_sample(run,pid,stamp+1000)
            check(sample['view']['industry']['players'][other]['health']==50,f'Client {pid} sees observer revival')
        recover(run, check)
        run.save('summary',{'passed':True,'checks':checks,'scope':'normal graphical 2-player / 3-resident / 1-store medical and sleep recovery','initial_total':run.initial['total']})
    except Exception as exc:
        run.save('summary',{'passed':False,'checks':checks,'error':repr(exc)})
        try: run.save('failure-state',run.state())
        except Exception: pass
        raise


if __name__=='__main__': main()
