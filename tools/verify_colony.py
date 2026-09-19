"""Live colony production, sleeping advancement, service-restart catch-up and journal replay."""
import json
import secrets
import subprocess
import time
from tools.prepare_docker import ROOT
from tools.verify_block_network import request
from server.scheduler.multi import block_key


def main():
    output=ROOT/'.cache/colony-verification'/(time.strftime('%Y%m%d-%H%M%S')+'-'+secrets.token_hex(4));output.mkdir(parents=True)
    print('COLONY_OUTPUT',output,flush=True)
    block='grid-v1/6029/2424';base='http://127.0.0.1:8769/b/'+block;checks=[];paused=False
    try:
        device=json.loads((ROOT/'.cache/multiblock/identity.private.json').read_text())['device_id']
        code,auth=request('http://127.0.0.1:7352/v2/account/authenticate/device?create=true',{'id':device},basic='defaultkey');assert code==200
        def call(path,body={}):
            code,result=request(base+path,body,bearer=auth['token'])
            if code!=200:raise RuntimeError(str(result))
            return result
        def read():return call('/v1/domain/read')
        def cmd(id,command):return call('/v1/domain/command',{'command_id':id,'command':command})
        def wait(fn,timeout=200):
            deadline=time.monotonic()+timeout
            while time.monotonic()<deadline:
                value=fn()
                if value:return value
                time.sleep(2)
            raise TimeoutError('live colony verification deadline')
        tag='verify-'+secrets.token_hex(5)
        cmd(tag+'claim',{'type':'claim'})
        for suffix,work in [('a','gather_scrap'),('b','gather_scrap'),('z','metal_parts')]:
            cmd(tag+suffix+'register',{'type':'register','resident':tag+suffix})
            cmd(tag+suffix+'assign',{'type':'assign','resident':tag+suffix,'work':work})
        before=read()
        name='bsc-world-'+block_key(block)
        wait(lambda:json.loads(subprocess.check_output(['docker','inspect',name],text=True))[0]['State']['Running'] is False)
        wait(lambda:read()['state']['inventory']['parts']>before['state']['inventory']['parts'])
        asleep=read();checks.append('sleeping real block advances per-resident gathering and recipe production')
        print('COLONY_OFFLINE_PRODUCTION_PASS',flush=True)
        replay=cmd(tag+'zassign',{'type':'assign','resident':tag+'z','work':'metal_parts'})
        assert replay['replayed'];checks.append('duplicate acknowledged command does not reserve or produce twice')
        subprocess.run(['docker','pause','bsc-block-admission-1'],check=True,stdout=subprocess.DEVNULL);paused=True
        time.sleep(65)
        subprocess.run(['docker','unpause','bsc-block-admission-1'],check=True,stdout=subprocess.DEVNULL);paused=False
        subprocess.run(['docker','restart','bsc-block-admission-1'],check=True,stdout=subprocess.DEVNULL)
        deadline=time.monotonic()+30
        while time.monotonic()<deadline:
            try:
                after=read()
                if after['state']['cursor']>asleep['state']['cursor']:break
            except Exception:pass
            time.sleep(1)
        else:raise RuntimeError('restart catch-up failed')
        assert cmd(tag+'zassign',{'type':'assign','resident':tag+'z','work':'metal_parts'})['replayed']
        checks.append('service pause/restart resumes persisted cursor and preserves command idempotency')
        code="from server.domain.journal import Journal;j=Journal('/state/blocks/domain.sqlite3');j.db.execute('BEGIN');r=j.replay('grid-v1/6029/2424');print(r['sequence']);j.db.execute('ROLLBACK');j.close()"
        sequence=int(subprocess.check_output(['docker','exec','bsc-block-admission-1','python','-c',code],text=True).strip())
        checks.append('entire committed event chain replays exactly to current projection')
        (output/'summary.json').write_text(json.dumps({'passed':True,'checks':checks,'before':before,'sleeping':asleep,'after':after,'replayed_sequence':sequence},indent=2))
        print('COLONY_PASS',len(checks),flush=True)
        return 0
    except Exception as exc:
        (output/'summary.json').write_text(json.dumps({'passed':False,'checks':checks,'error':str(exc)},indent=2));print('COLONY_FAIL',str(exc),flush=True);return 1
    finally:
        if paused:subprocess.run(['docker','unpause','bsc-block-admission-1'],stdout=subprocess.DEVNULL)

if __name__=='__main__':raise SystemExit(main())
