"""Versioned colony rules shared by live advancement and offline catch-up.
Integer game seconds and item quantities; sorted resident order is part of rules v1.
"""
import copy
import json
import hashlib
from pathlib import Path

RULES = json.loads(Path(__file__).with_name('rules.json').read_text(encoding='utf-8'))
RULES_DIGEST = hashlib.sha256(json.dumps(RULES, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
ITEMS = {'scrap', 'parts', 'grain', 'food'}


class DomainError(ValueError): pass


def require(condition, message):
    if not condition: raise DomainError(message)


def identifier(value):
    require(isinstance(value, str) and 1 <= len(value) <= 80 and all(c.isalnum() or c in '_-' for c in value), 'invalid_identifier')
    return value


def quantity(value):
    require(type(value) is int and 0 < value <= 1000000, 'invalid_quantity')
    return value


def initial(now, resources=None):
    require(type(now) is int and now >= 0, 'invalid_time')
    resources = resources or {}
    require(set(resources) <= {'scrap', 'grain'} and all(type(v) is int and v >= 0 for v in resources.values()), 'invalid_resources')
    return {'schema': 1, 'rules': RULES['version'], 'rules_digest': RULES_DIGEST, 'cursor': now, 'owner': None,
            'residents': {}, 'inventory': {k: 0 for k in sorted(ITEMS)},
            'resources': {k: resources.get(k, 0) for k in ['scrap', 'grain']}, 'reservations': {}}


def cancel(state, resident):
    reserved = state['reservations'].pop(resident, {})
    for item, count in reserved.items(): state['inventory'][item] += count
    state['residents'][resident]['progress'] = 0


def apply(state, command):
    """Pure transition: failures leave the caller's state unchanged."""
    state = copy.deepcopy(state)
    kind = command.get('type')
    if kind in ('field_acquire', 'field_save', 'field_release', 'field_fallback'):
        from .field_rules import transition
        return transition(state, command)
    require('field' not in state, 'field_executor_active')
    if kind == 'claim':
        owner = identifier(command.get('owner'))
        require(state['owner'] in (None, owner), 'colony_owned')
        if state['owner'] is None: state['inventory']['food'] += RULES['starter_food']
        state['owner'] = owner
    elif kind == 'register':
        resident = identifier(command.get('resident'))
        require(resident not in state['residents'] and len(state['residents']) < 500, 'resident_exists_or_capacity')
        state['residents'][resident] = {'hunger': 0, 'fatigue': 0, 'work': None, 'progress': 0, 'status': 'idle'}
    elif kind == 'assign':
        resident = command.get('resident')
        require(resident in state['residents'], 'resident_missing')
        work = command.get('work')
        require(work is None or work in ('gather_scrap', 'gather_grain') or work in RULES['recipes'], 'invalid_work')
        cancel(state, resident)
        state['residents'][resident].update(work=work, status='idle')
    elif kind == 'unregister':
        resident = command.get('resident')
        require(resident in state['residents'], 'resident_missing')
        cancel(state, resident)
        del state['residents'][resident]
    elif kind == 'consume':
        item = command.get('item'); count = quantity(command.get('quantity'))
        require(item in ITEMS and state['inventory'][item] >= count, 'insufficient_inventory')
        state['inventory'][item] -= count
    elif kind == 'advance':
        target = command.get('through')
        require(type(target) is int and target >= state['cursor'], 'time_reversal')
        steps = (target - state['cursor']) // RULES['step_seconds']
        require(steps <= 240, 'catchup_batch_limit')
        for _ in range(steps):
            for rid in sorted(state['residents']): step_resident(state, rid)
            state['cursor'] += RULES['step_seconds']
    else: raise DomainError('unknown_command')
    return state


def step_resident(state, rid):
    r = state['residents'][rid]; inventory = state['inventory']
    r['hunger'] = min(RULES['max_need'], r['hunger'] + RULES['needs_per_step'])
    if r['hunger'] >= 60 and inventory['food']:
        inventory['food'] -= 1
        r['hunger'] = max(0, r['hunger'] - RULES['food_relief'])
    if r['hunger'] >= 100:
        r['status'] = 'hungry'; return
    if r['fatigue'] >= 80 or (r['status'] == 'resting' and r['fatigue'] > 20):
        r['fatigue'] = max(0, r['fatigue'] - RULES['rest_per_step'])
        r['status'] = 'resting'; return
    work = r['work']
    if work is None:
        r['fatigue'] = max(0, r['fatigue'] - RULES['rest_per_step']); r['status'] = 'idle'; return
    if work.startswith('gather_'):
        item = work.removeprefix('gather_')
        if state['resources'][item] <= 0: r['status'] = 'resource_exhausted'; return
        state['resources'][item] -= 1; inventory[item] += 1
    else:
        recipe = RULES['recipes'][work]
        if rid not in state['reservations']:
            if any(inventory[k] < v for k,v in recipe['inputs'].items()):
                r['status'] = 'waiting_materials'; return
            for item,count in recipe['inputs'].items(): inventory[item] -= count
            state['reservations'][rid] = copy.deepcopy(recipe['inputs'])
        r['progress'] += 1
        if r['progress'] >= recipe['steps']:
            state['reservations'].pop(rid)
            for item,count in recipe['outputs'].items(): inventory[item] += count
            r['progress'] = 0
    r['fatigue'] = min(100, r['fatigue'] + RULES['fatigue_per_step'])
    r['status'] = 'working'
