"""Drain fixed control plane and enable multi-block mode, preserving its Shanghai checkpoint."""
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path
from tools.provision_scheduler import ROOT, COMPOSE, run
from tools.block_identity import block_key


def main():
    compose=COMPOSE+['-f',str(ROOT/'server/docker/scheduled.yml'),'-f',str(ROOT/'server/docker/multi.yml')]
    if run(['docker','exec','bsc-block-admission-1','/app/bsc-backend','active'])!='0':raise SystemExit('Refusing active players')
    subprocess.run(compose+['stop','scheduler','admission'],check=True)
    active=subprocess.check_output(compose+['run','--rm','--no-deps','--entrypoint','/app/bsc-backend','admission','active'],text=True).strip()
    if active!='0':raise SystemExit('Player joined during drain; control plane left stopped for operator')
    run(['docker','stop','bsc-managed-shanghai'])
    key=block_key('grid-v1/6029/2424')
    subprocess.run(compose+['run','--rm','--no-deps','--entrypoint','/app/bsc-backend','admission',
        'copy-database','--source','/state/admission.sqlite3','--target',f'/state/blocks/{key}.sqlite3'],check=True)
    subprocess.run(compose+['up','-d','world-data'],check=True)
    bundle=ROOT/'data/shanghai_preview';manifest=json.loads((bundle/'manifest.json').read_text(encoding='utf-8'))
    payload={'block_id':manifest['block_id'],'mode':'world-view','playable_admission':False}
    for filename,keyname,part,field in [('snapshot.json','snapshot_revision','terrain','snapshot'),('water.json','water_revision','water','solution')]:
        raw=(bundle/filename).read_bytes();assert hashlib.sha256(raw).hexdigest()==manifest[keyname]
        payload[part]={'revision':manifest[keyname],field:json.loads(raw)}
    with tempfile.TemporaryDirectory() as temp:
        path=Path(temp)/'payload.json';path.write_text(json.dumps(payload,ensure_ascii=False),encoding='utf-8')
        run(['docker','cp',str(path),'bsc-block-world-data-1:/worlds/'+key+'.json'])
    subprocess.run(compose+['up','-d','--force-recreate','--wait','--wait-timeout','120','scheduler','admission'],check=True)
    print('MULTI_ENABLED: legacy configuration/database retained, Shanghai checkpoint copied, original upstream payload reused')

if __name__=='__main__':main()
