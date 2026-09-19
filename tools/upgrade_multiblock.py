"""Upgrade only an entirely empty multi-block stack; retains world and domain volumes."""
import json
import subprocess
from tools.provision_scheduler import ROOT,COMPOSE,run


def main():
    compose=COMPOSE+['-f',str(ROOT/'server/docker/scheduled.yml'),'-f',str(ROOT/'server/docker/multi.yml')]
    probe="import pathlib,sqlite3,json;count=0\nfor p in pathlib.Path('/state/blocks').glob('*.sqlite3'):\n if p.name=='domain.sqlite3':continue\n d=sqlite3.connect(p);r=d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone();g=json.loads(r[0])['generation'] if r else '';count+=d.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1',(g,)).fetchone()[0];d.close()\nprint(count)"
    if run(['docker','exec','bsc-block-admission-1','python','-c',probe])!='0':raise SystemExit('Refusing active players')
    subprocess.run(compose+['stop','scheduler','admission'],check=True)
    count=subprocess.check_output(compose+['run','--rm','--no-deps','--entrypoint','python','admission','-c',probe],text=True).strip()
    if count!='0':raise SystemExit('Player joined during drain; operator must restart control plane')
    private=ROOT/'.cache/docker-private/scheduler-multi.json';config=json.loads(private.read_text())
    names=run(['docker','ps','-aq','--filter','label=bsc.scheduler='+config['owner']]).splitlines()
    for id in names:
        info=json.loads(run(['docker','inspect',id]))[0]
        if not info['Name'].startswith('/bsc-world-'):continue # Preserve legacy fixed container.
        run(['docker','stop',id]);run(['docker','rm',id])
    config['spec']['Image']=json.loads(run(['docker','image','inspect','bsc-block:godot-4.7.2-local']))[0]['Id']
    temporary=private.with_suffix('.tmp');temporary.write_text(json.dumps(config,indent=2));temporary.replace(private)
    subprocess.run(compose+['up','-d','--force-recreate','--wait','--wait-timeout','120','scheduler','admission'],check=True)
    print('MULTIBLOCK_UPGRADED: data retained; worlds wake on next admission')

if __name__=='__main__':main()
