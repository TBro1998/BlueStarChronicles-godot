"""Generate legacy Python databases and deterministic rule vectors for Go migration tests.
This is a test oracle, never a production service entry point.
"""
import copy
import json
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from server.admission.service import Admissions, canonical
from server.admission.checkpoints import checkpoint
from server.domain.rules import initial, apply, DomainError, RULES_DIGEST
from server.domain.journal import Journal
from server.scheduler.service import Scheduler


def generate(directory):
    out = Path(directory)
    out.mkdir(parents=True, exist_ok=True)
    world = dict(protocol='block-net-v1', block_id='grid-v1/6029/2424', engine='test-engine',
                 snapshot='a'*64, water='b'*64, heightfield='c'*64, collision='d'*64)
    config = dict(database=str(out/'admission.sqlite3'), server_secret='secret-'*8,
                  block_id=world['block_id'], game_host='127.0.0.1', game_port=17937,
                  capacity=2, ticket_ttl=45)
    a = Admissions(config, lambda _: 'alice', lambda: 1000.0)
    route = a.register(dict(world=world, ready=True), config['server_secret'])
    ticket = a.issue(dict(block_id=world['block_id'], world=world), 'session')
    players = {'alice': {'position': [1.0, -0.0, 1e-5], 'velocity': [0, 1.5, 0], 'jump_held': False}}
    checkpoint(a, dict(world=world, generation=route['generation'], players=players, revision=0), config['server_secret'], True)
    a.close()
    j = Journal(out/'domain.sqlite3', lambda: 1000.0)
    j.create(world['block_id'], {'scrap': 1000, 'grain': 300})
    cmds = [('claim', {'type':'claim','owner':'alice'}), ('register', {'type':'register','resident':'居民甲'}),
            ('assign', {'type':'assign','resident':'居民甲','work':'gather_scrap'})]
    for ident,cmd in cmds: j.command(world['block_id'], ident, cmd, actor='alice')
    j.catch_up(world['block_id'], 1120)
    layout = {'origin': [-0.0, 1e-5], 'source': [1, 2], 'depot': [20, 20], 'terrain': world['heightfield']}
    j.field_command(world['block_id'], 'acquire', dict(type='field_acquire', generation='gen', writer='writer', world=world, layout=layout))
    snap = copy.deepcopy(j.read(world['block_id'])['state']['field']['snapshot'])
    snap['stock'] -= 1; snap['delivered'] += 1
    snap['units']['居民甲'].update(position=[1.0, 2.5], cooldown=1e-5)
    j.field_command(world['block_id'], 'save', dict(type='field_save', generation='gen', writer='writer', revision=0, snapshot=snap))
    projection = j.replay(world['block_id'])
    j.close()
    s = Scheduler(dict(database=str(out/'scheduler.sqlite'), block_id=world['block_id']))
    s.save(dict(allocation='allocation', started=1000.0, state='sleeping'))
    s.db.close()
    # Both successful and rejected transitions are checked against the original implementation.
    state = initial(1000, {'scrap':5000, 'grain':5000})
    vectors = []
    def step(cmd):
        nonlocal state
        before = copy.deepcopy(state)
        try:
            result = apply(state, cmd)
            vectors.append(dict(state=before, command=cmd, result=result, canonical=canonical(result)))
            state = result
        except DomainError as error:
            vectors.append(dict(state=before, command=cmd, error=str(error)))
    step({'type':'claim','owner':'alice'})
    for rid in ['alpha','beta','居民甲']:
        step({'type':'register','resident':rid})
    randomizer = random.Random(314159)
    for i in range(200):
        if i%3:
            step({'type':'advance','through':state['cursor']+randomizer.randint(1,5)*60})
        else:
            step({'type':'assign','resident':randomizer.choice(list(state['residents'])),
                  'work':randomizer.choice([None,'gather_scrap','gather_grain','metal_parts','meal'])})
    step({'type':'consume','item':'food','quantity':1000000})
    step({'type':'assign','resident':'missing','work':'meal'})
    step({'type':'assign','resident':'alpha','work':'gather_scrap'})
    step(dict(type='field_acquire', now=10000, generation='gen', writer='writer', world=world, layout=layout))
    if 'field' in state:
        snapshot=copy.deepcopy(state['field']['snapshot'])
        snapshot['stock']-=1; snapshot['delivered']+=1
        step(dict(type='field_save', now=10001, generation='gen', writer='writer', revision=0, snapshot=snapshot))
        bad=copy.deepcopy(snapshot);bad['delivered']+=1
        step(dict(type='field_save', now=10002, generation='gen', writer='writer', revision=1, snapshot=bad))
        step(dict(type='field_fallback', now=10003))
        step(dict(type='field_release', now=10002, generation='gen', writer='writer', revision=1, snapshot=snapshot))
    corpus = ['汉字😀\x7f', {'html':'<>&','values':[1,1.0,-0.0,1e-5,1e16,1e15,1.23456789e-7]}, True, None]
    result=dict(config=config,world=world,route=route,ticket=ticket,players=players,projection=projection,
                rules_digest=RULES_DIGEST,vectors=vectors,canonical=[dict(value=v,text=canonical(v)) for v in corpus])
    (out/'fixtures.json').write_text(json.dumps(result,ensure_ascii=True),encoding='utf-8')

if __name__ == '__main__': generate(sys.argv[1])
