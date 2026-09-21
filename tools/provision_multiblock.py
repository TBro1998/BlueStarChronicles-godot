"""Provision multi-block control-plane configs without overwriting legacy credentials."""
import json
import secrets
from tools.provision_scheduler import ROOT,run,COMPOSE


def main():
    private=ROOT/'.cache/docker-private'
    paths=[private/name for name in ['admission-multi.json','scheduler-multi.json','world.json']]
    if any(p.exists() for p in paths):raise SystemExit('Multi-block config already exists; refusing credential rotation')
    admission=json.loads((private/'admission.json').read_text())
    scheduler=json.loads((private/'scheduler.json').read_text())
    token=secrets.token_hex(32)
    admission.update(multi_block=True,world_token=token)
    scheduler.update(multi_block=True,block_secret=admission['server_secret'],port_start=17950,port_end=17953)
    scheduler['spec']['Image']=json.loads(run(['docker','image','inspect','bsc-block:godot-4.7.2-local']))[0]['Id']
    world={'token':token,'user_agent':'BlueStarChronicles/0.1 (local development world preparation)',
           'osm_directory':'server/data/osm'}
    for path,config in zip(paths,[admission,scheduler,world]):path.write_text(json.dumps(config,indent=2),encoding='utf-8')
    print('MULTI_CONFIG_READY: existing configs and volumes retained; apply all three Compose files after draining players')

if __name__=='__main__':main()
