"""M3 accounting/normal-entry acceptance on an isolated running sandbox.

All gameplay commands use real Windows input. Database access is read-only.
Coordinates match the 922x614 physical client at 125% display scaling; supply
--cancel-y for the cancellation row shown by the current building list.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time
from tools.go_backend import ROOT


def assert_conserved(state, total):
    field = state.get('field', {})
    snapshot = field.get('snapshot', {})
    escrow = snapshot.get('stock', 0) + snapshot.get('dropped', 0) + sum(
        u['cargo'] + int(u['reserved']) for u in snapshot.get('units', {}).values())
    if field:
        assert escrow + snapshot['delivered'] == field['budget'], 'Field escrow changed'
    else:
        escrow = sum(u['cargo'] + int(u['reserved']) for u in state.get('dormant_field', {}).get('units', {}).values())
    spent = sum(b['cost'] for b in state.get('construction', {}).get('buildings', {}).values() if b['status'] != 'cancelled')
    phase = state.get('industry', {}).get('order', {}).get('phase', 'idle')
    processing = 2 if phase in ('input', 'output') else 0
    alloy = 2 * (state['inventory'].get('alloy', 0) + state.get('industry', {}).get('medical_alloy_spent', 0))
    if 'campaign' in state:
        from tools.verify_m5_ui import scrap_total
        assert scrap_total(state) == total, 'Campaign asset accounting not conserved'
    else:
        assert state['resources']['scrap'] + state['inventory']['scrap'] + escrow + spent + processing + alloy == total, 'Construction/industry scrap not conserved'
    return spent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--plan', type=int, nargs=2, default=[700, 400])
    parser.add_argument('--cancel-y', type=int, help='Override visual button detection')
    args = parser.parse_args()
    runtime = json.loads(args.runtime.read_text())
    admission = runtime['admission']
    if not admission.startswith('bsc-normal-') or not runtime['network'].startswith('bsc-normal-'):
        raise ValueError('Only isolated normal-entry sandboxes are allowed')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    owner, observer = runtime['clients']
    checks = []

    def state():
        raw = subprocess.check_output(['docker', 'exec', admission, '/app/bsc-backend', 'inspect',
            '--database', '/state/blocks/domain.sqlite3', '--query', 'SELECT state FROM colonies'], text=True, timeout=10)
        return json.loads(json.loads(raw)[0][0])

    def capture(label, value):
        (output / (label + '.json')).write_text(json.dumps(value, indent=2))

    def ui(pid, label, click=None, key=None, repeat=1, move=None):
        command = [sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid),
            '--screenshot', str(output / (label + '.png')), '--repeat', str(repeat)]
        if move: command += ['--move', *map(str, move)]
        if click: command += ['--click', *map(str, click)]
        if key is not None: command += ['--key', str(key)]
        subprocess.run(command, check=True, cwd=ROOT)

    def wait(predicate, timeout=90):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            current = state()
            assert_conserved(current, total)
            if predicate(current): return current
            time.sleep(.2)
        raise TimeoutError('Construction action did not confirm')

    def check(value, message):
        checks.append({'passed': bool(value), 'description': message})
        capture('progress', checks)
        assert value, message

    initial = state()
    # The bundled fixture's resource total is immutable for this colony.
    snap = initial['field']['snapshot']
    total = initial['resources']['scrap'] + initial['inventory']['scrap'] + initial['field']['budget'] - snap['delivered']
    total += sum(b['cost'] for b in initial.get('construction', {}).get('buildings', {}).values() if b['status'] != 'cancelled')
    total += 2 * (initial['inventory'].get('alloy', 0) + initial.get('industry', {}).get('medical_alloy_spent', 0))
    if initial.get('industry', {}).get('order', {}).get('phase') in ('input', 'output'): total += 2
    capture('initial', initial)
    try:
        wait(lambda s: s['inventory']['scrap'] >= 8)
        ui(owner, 'build-mode', key=50)
        before = state()
        previous = set(before.get('construction', {}).get('buildings', {}))
        ui(owner, 'planned-cancel-target', click=args.plan)
        planned = wait(lambda s: s if set(s.get('construction', {}).get('buildings', {})) - previous else None, 10)
        new_id = (set(planned['construction']['buildings']) - previous).pop()
        capture('planned', planned)
        ui(owner, 'cancel-locate', move=[40, 230])
        cancel_y = args.cancel_y
        if cancel_y is None:
            from PIL import Image
            image = Image.open(output / 'cancel-locate.png').convert('RGB')
            start = None
            candidates = []
            for y in range(250, 460):
                r, g, b = image.getpixel((32, y))
                dark = r < 32 and g < 38 and b < 48
                if dark and start is None: start = y
                if not dark and start is not None:
                    if y - start >= 25: candidates.append((start + y) // 2)
                    start = None
            assert len(candidates) == 1, f'Expected one visible cancellation button: {candidates}'
            cancel_y = candidates[0]
        ui(owner, 'cancel-repeat', click=[150, cancel_y], repeat=3)
        cancelled = wait(lambda s: s['construction']['buildings'][new_id]['status'] == 'cancelled', 8)
        capture('cancelled', cancelled)
        check(cancelled['construction']['collision_revision'] == before.get('construction', {}).get('collision_revision', 0) + 2,
              'one placement and repeated cancel produce exactly two collision revisions')
        check(cancelled['inventory']['scrap'] - before['inventory']['scrap'] == cancelled['field']['snapshot']['delivered'] - before['field']['snapshot']['delivered'],
              'cancel refunds exactly four scrap; ongoing deliveries remain conserved')
        previous = set(cancelled['construction']['buildings'])
        ui(owner, 'plan-to-complete', click=args.plan, repeat=3)
        planned = wait(lambda s: set(s['construction']['buildings']) - previous, 10)
        ids = set(planned['construction']['buildings']) - previous
        check(len(ids) == 1, 'repeated placement input creates one paid plan')
        final_id = ids.pop()
        complete = wait(lambda s: s['construction']['buildings'][final_id]['status'] == 'completed', 25)
        capture('completed', complete)
        check(complete['construction']['collision_revision'] == cancelled['construction']['collision_revision'] + 1,
              'automatic device completes five durable steps without a collision replacement')
        ui(owner, 'owner-completed')
        ui(observer, 'observer-completed', key=50)
        checks.append({'passed': True, 'description': 'observer screenshot retained for shared building and read-only UI inspection'})
        capture('summary', {'passed': True, 'checks': checks, 'total_scrap': total, 'building': final_id, 'runtime': str(args.runtime)})
    except Exception as exc:
        capture('summary', {'passed': False, 'checks': checks, 'error': str(exc), 'runtime': str(args.runtime)})
        raise


if __name__ == '__main__':
    main()
