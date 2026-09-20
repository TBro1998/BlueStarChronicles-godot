"""Versioned field-v1 journal transitions. Only authenticated block servers submit these.
The master validates conservation/CAS; it does not replay navigation or trust viewer input.
"""
import copy
import math
from .rules import require, identifier


def integer(value, low, high):
    require(type(value) is int and low <= value <= high, 'invalid_field_integer')
    return value


def number(value, low, high):
    require(type(value) in (int, float) and math.isfinite(value) and low <= value <= high, 'invalid_field_number')


def validate_layout(layout):
    require(isinstance(layout, dict) and set(layout) == {'origin', 'source', 'depot', 'terrain'}, 'invalid_field_layout')
    require(isinstance(layout['terrain'], str) and len(layout['terrain']) == 64, 'invalid_field_terrain')
    for key in ('origin', 'source', 'depot'):
        pair = layout[key]
        require(isinstance(pair, list) and len(pair) == 2, 'invalid_field_vector')
        for value in pair:
            if key == 'origin': number(value, -100000, 100000)
            else: integer(value, 0, 32)
    require(layout['source'] != layout['depot'], 'invalid_field_route')


def validate_snapshot(snapshot, field):
    require(isinstance(snapshot, dict) and set(snapshot) == {'schema', 'stock', 'delivered', 'dropped', 'units'}, 'invalid_field_snapshot')
    require(type(snapshot['schema']) is int and snapshot['schema'] == 1, 'invalid_field_schema')
    total = sum(integer(snapshot[k], 0, field['budget']) for k in ('stock', 'delivered', 'dropped'))
    require(isinstance(snapshot['units'], dict) and set(snapshot['units']) == set(field['residents']), 'field_roster_mismatch')
    for unit in snapshot['units'].values():
        require(isinstance(unit, dict) and set(unit) == {'position', 'health', 'cargo', 'reserved', 'cooldown'}, 'invalid_field_unit')
        require(isinstance(unit['position'], list) and len(unit['position']) == 2, 'invalid_field_position')
        for value in unit['position']: number(value, 0, 32)
        health = integer(unit['health'], 0, 100)
        cargo = integer(unit['cargo'], 0, 1)
        require(type(unit['reserved']) is bool, 'invalid_field_reservation')
        number(unit['cooldown'], 0, 1)
        require(not (cargo and unit['reserved']), 'field_double_carry')
        require(health > 0 or (cargo == 0 and not unit['reserved']), 'field_dead_cargo')
        total += cargo + int(unit['reserved'])
    require(total == field['budget'], 'field_stock_not_conserved')
    previous = field.get('snapshot')
    if previous:
        for rid, unit in snapshot['units'].items():
            require(unit['health'] <= previous['units'][rid]['health'], 'field_health_reversal')
        require(snapshot['delivered'] >= previous['delivered'] and snapshot['dropped'] >= previous['dropped'], 'field_counter_reversal')


def transition(state, cmd):
    now = integer(cmd.get('now'), 0, 2**53)
    kind = cmd['type']
    field = state.get('field')
    if kind == 'field_acquire':
        generation = identifier(cmd.get('generation'))
        writer = identifier(cmd.get('writer'))
        world = cmd.get('world')
        require(isinstance(world, dict) and isinstance(world.get('heightfield'), str), 'invalid_field_world')
        if field is None:
            require(state['owner'] is not None, 'owner_required')
            layout = cmd.get('layout')
            validate_layout(layout)
            require(layout['terrain'] == world['heightfield'], 'field_terrain_mismatch')
            residents = sorted(rid for rid, r in state['residents'].items() if r['work'] == 'gather_scrap')[:3]
            require(bool(residents), 'field_workers_required')
            budget = min(12, state['resources']['scrap'])
            require(budget > 0, 'field_resources_exhausted')
            state['resources']['scrap'] -= budget
            field = {'schema': 1, 'world': copy.deepcopy(world), 'layout': copy.deepcopy(layout),
                     'residents': residents, 'budget': budget, 'revision': 0}
            field['snapshot'] = {'schema': 1, 'stock': budget, 'delivered': 0, 'dropped': 0,
                'units': {rid: {'position': list(layout['source']), 'health': 100, 'cargo': 0,
                               'reserved': False, 'cooldown': 0.0} for rid in residents}}
            state['field'] = field
        else:
            require(field['world'] == world, 'field_world_migration_required')
            require(field['generation'] != generation or field['writer'] == writer or field['lease_until'] <= now, 'field_writer_busy')
        field.update(generation=generation, writer=writer, lease_until=now + 15)
    elif kind in ('field_save', 'field_release'):
        require(field is not None, 'field_not_active')
        require(field['generation'] == cmd.get('generation') and field['writer'] == cmd.get('writer') and field['lease_until'] > now, 'field_writer_fenced')
        require(type(cmd.get('revision')) is int and cmd['revision'] == field['revision'], 'field_revision_conflict')
        snapshot = cmd.get('snapshot')
        validate_snapshot(snapshot, field)
        state['inventory']['scrap'] += snapshot['delivered'] - field['snapshot']['delivered']
        field['snapshot'] = copy.deepcopy(snapshot)
        field['revision'] += 1
        field['lease_until'] = now + 15
        if kind == 'field_release':
            # Uncommitted deliveries cannot be minted on fallback. Recover all unshipped goods.
            state['resources']['scrap'] += field['budget'] - snapshot['delivered']
            del state['field']
            state['cursor'] = max(state['cursor'], now)
    elif kind == 'field_fallback':
        require(field is not None, 'field_not_active')
        require(field['lease_until'] <= now, 'field_writer_busy')
        state['resources']['scrap'] += field['budget'] - field['snapshot']['delivered']
        del state['field']
        state['cursor'] = max(state['cursor'], now)
    else:
        require(False, 'unknown_field_command')
    return state
