"""Drain fixed control plane and enable multi-block mode, preserving its Shanghai checkpoint."""
import hashlib
import json
import subprocess
import tempfile
from pathlib import Path
from tools.provision_scheduler import ROOT, COMPOSE, run
from server.scheduler.multi import block_key


def main():
    compose=COMPOSE+['-f',str(ROOT/'server/docker/scheduled.yml'),'-f',str(ROOT/'server/docker/multi.yml')]
    probe="import sqlite3,json;d=sqlite3.connect('/state/admission.sqlite3');r=d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone();g=json.loads(r[0])['generation'] if r else '';print(d.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1',(g,)).fetchone()[0])"
    if run(['docker','exec','bsc-block-admission-1','python','-c',probe])!='0':raise SystemExit('Refusing active players')
    subprocess.run(compose+['stop','scheduler','admission'],check=True)
    active=subprocess.check_output(compose+['run','--rm','--no-deps','--entrypoint','python','admission','-c',probe],text=True).strip()
    if active!='0':raise SystemExit('Player joined during drain; control plane left stopped for operator')
    run(['docker','stop','bsc-managed-shanghai'])
    key=block_key('grid-v1/6029/2424')
    code=f"import sqlite3,pathlib;p=pathlib.Path('/state/blocks');p.mkdir(exist_ok=True);t=p/'{key}.sqlite3';assert not t.exists(),'Refusing overwrite of migrated block';s=sqlite3.connect('/state/admission.sqlite3');d=sqlite3.connect(t);s.backup(d);d.close();s.close()"
    subprocess.run(compose+['run','--rm','--no-deps','--entrypoint','python','admission','-c',code],check=True)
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
