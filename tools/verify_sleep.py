"""Live empty-block sleep/wake test. Uses its own identity and refuses existing players."""
import argparse
import concurrent.futures
import json
import secrets
import subprocess
import time
from tools.provision_scheduler import ROOT, run
from tools.verify_block_network import request


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    args=parser.parse_args()
    output=ROOT/'.cache/sleep-verification'/(time.strftime('%Y%m%d-%H%M%S')+'-'+secrets.token_hex(4))
    output.mkdir(parents=True)
    print('SLEEP_OUTPUT',output,flush=True)
    children=[];private=[];checks=[]
    def state():
        code="import sqlite3,json;d=sqlite3.connect('/state/admission.sqlite3');r=json.loads(d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone()[0]);s=d.execute('SELECT revision,payload FROM checkpoints').fetchone();print(json.dumps({'route':r,'active':d.execute('SELECT player FROM admitted WHERE generation=? AND active=1',(r['generation'],)).fetchall(),'revision':s[0] if s else 0,'players':json.loads(s[1]) if s else {}}))"
        return json.loads(run(['docker','exec','bsc-block-admission-1','python','-c',code]))
    def info():
        return json.loads(run(['docker','inspect','bsc-managed-shanghai']))[0]
    def logs():
        r=subprocess.run(['docker','logs','bsc-managed-shanghai'],capture_output=True,text=True)
        return r.stdout+r.stderr
    def records():
        return [json.loads(x[len('LIFE_BASELINE '):]) for x in logs().splitlines() if x.startswith('LIFE_BASELINE ')]
    def wait(fn, timeout=120):
        deadline=time.monotonic()+timeout
        while time.monotonic()<deadline:
            result=fn()
            if result:return result
            time.sleep(.5)
        raise RuntimeError('sleep/wake verification timeout')
    def client(name,auto=False):
        path=output/(name+'.private.json');private.append(path)
        path.write_text(json.dumps({'role':'client','admission_url':'http://127.0.0.1:8769','nakama_port':7352,'device_id':device,'auto':auto}))
        log=(output/(name+'.log')).open('w')
        process=subprocess.Popen([args.godot,'--headless','--path',str(ROOT),'res://scenes/network/lifecycle_session.tscn','--',str(path)],stdout=log,stderr=subprocess.STDOUT)
        children.append((process,log));return process
    def stop(process):
        if process.poll() is None: process.kill();process.wait()
    try:
        if state()['active']:raise RuntimeError('Refusing existing active sessions')
        device='sleep-'+secrets.token_hex(10)
        code,auth=request('http://127.0.0.1:7352/v2/account/authenticate/device?create=true',{'id':device},basic='defaultkey')
        assert code==200
        base='http://127.0.0.1:8769';block='grid-v1/6029/2424'
        def status():return request(base+'/v1/blocks/status',{'block_id':block},bearer=auth['token'])[1]
        def enter(_=None):return request(base+'/v1/admissions',{'block_id':block,'world':{}},bearer=auth['token'])
        enter();wait(lambda:status().get('state')=='ready')
        n=len(records())
        first=client('moving',True)
        wait(lambda:len(records())>n)
        first_baseline=records()[-1];player=first_baseline['player']
        wait(lambda:player in state()['players'] and state()['players'][player]['position'][0]>first_baseline['position'][0]+5)
        stop(first);wait(lambda:not state()['active'])
        # Stay connected beyond the idle budget; active sessions must block sleep.
        n=len(records());holder=client('holding')
        wait(lambda:len(records())>n)
        generation=state()['route']['generation']
        idle=state()['route']['idle_sleep_seconds']
        assert idle>0
        end=time.monotonic()+idle+5
        while time.monotonic()<end:
            assert holder.poll() is None
            assert state()['route']['generation']==generation and info()['State']['Running']
            time.sleep(2)
        checks.append('active player survives longer than idle budget')
        print('SLEEP_ACTIVE_GUARD_PASS',flush=True)
        stop(holder);wait(lambda:not state()['active'])
        # Create a valid unused ticket late in the idle window: sleep must defer it too.
        time.sleep(max(1,idle-15))
        code,ticket=request(base+'/v1/admissions',{'block_id':block,'world':state()['route']['world']},bearer=auth['token'])
        assert code==200
        time.sleep(20)
        assert info()['State']['Running'] and not state()['route'].get('sleeping')
        checks.append('unconsumed valid ticket prevents sleep')
        wait(lambda:state()['route'].get('sleeping') and not info()['State']['Running'],idle+65)
        asleep=state();old=info();expected=asleep['players'][player]['position']
        assert asleep['revision']==asleep['route']['sleep_revision'] and not asleep['active']
        (output/'before-sleep.log').write_text(logs())
        checks.append('empty block commits final snapshot and explicitly stops container')
        print('SLEEP_COMMIT_PASS',flush=True)
        subprocess.run(['docker','restart','bsc-block-admission-1','bsc-block-scheduler-1'],check=True,stdout=subprocess.DEVNULL)
        wait(lambda:status().get('state')=='sleeping',30)
        time.sleep(7)
        assert not info()['State']['Running']
        checks.append('control services restart without waking sleeping block')
        with concurrent.futures.ThreadPoolExecutor(8) as pool:list(pool.map(enter,range(16)))
        wait(lambda:status().get('state')=='ready')
        fresh=info();assert fresh['Id']!=old['Id']
        assert fresh['Config']['Labels']['bsc.allocation']!=old['Config']['Labels']['bsc.allocation']
        rejoined=client('restored');wait(lambda:bool(records()))
        baseline=records()[-1]
        assert baseline['player']==player and all(abs(a-b)<.001 for a,b in zip(baseline['position'],expected))
        assert state()['route']['generation']!=generation
        checks.append('16 concurrent wake requests produce one new allocation and same identity restores committed position')
        assert 'ERROR:' not in logs()
        (output/'summary.json').write_text(json.dumps({'passed':True,'checks':checks,'old_generation':generation,'new_generation':state()['route']['generation'],'sleep_revision':asleep['revision'],'checkpoint':expected,'restored':baseline['position']},indent=2))
        print('SLEEP_WAKE_PASS',len(checks),flush=True)
        return 0
    except Exception as exc:
        (output/'summary.json').write_text(json.dumps({'passed':False,'checks':checks,'error':str(exc)},indent=2))
        print('SLEEP_WAKE_FAIL',repr(exc),flush=True);return 1
    finally:
        for process,log in children:stop(process);log.close()
        (output/'server.log').write_text(logs())
        for path in private:path.unlink(missing_ok=True)


if __name__=='__main__':raise SystemExit(main())
