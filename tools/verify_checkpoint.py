"""Crash an active test-only block, reconnect the same real identity and verify persisted baseline."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import time
from tools.provision_scheduler import ROOT, COMPOSE, run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    args = parser.parse_args()
    output = ROOT / '.cache/checkpoint-verification' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('CHECKPOINT_OUTPUT', output, flush=True)
    children=[]; private=[]
    def state():
        code="import sqlite3,json;d=sqlite3.connect('/state/admission.sqlite3');r=json.loads(d.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone()[0]);s=d.execute('SELECT revision,payload FROM checkpoints').fetchone();print(json.dumps({'generation':r['generation'],'ready':r['ready'],'active':d.execute('SELECT player FROM admitted WHERE generation=? AND active=1',(r['generation'],)).fetchall(),'revision':s[0] if s else 0,'players':json.loads(s[1]) if s else {}}))"
        return json.loads(run(['docker','exec','bsc-block-admission-1','python','-c',code]))
    def logs():
        r=subprocess.run(['docker','logs','bsc-managed-shanghai'],capture_output=True,text=True)
        return r.stdout+r.stderr
    def records(prefix): return [json.loads(x[len(prefix):]) for x in logs().splitlines() if x.startswith(prefix)]
    def wait(fn, timeout=90):
        until=time.monotonic()+timeout
        while time.monotonic()<until:
            value=fn()
            if value:return value
            time.sleep(.3)
        raise RuntimeError('checkpoint verification timeout')
    def client(name, auto):
        path=output/(name+'.private.json');private.append(path)
        path.write_text(json.dumps({'role':'client','admission_url':'http://127.0.0.1:8769','nakama_port':7352,'device_id':device,'auto':auto}))
        logpath=output/(name+'.log');log=logpath.open('w')
        process=subprocess.Popen([args.godot,'--headless','--path',str(ROOT),'res://scenes/network/lifecycle_session.tscn','--',str(path)],stdout=log,stderr=subprocess.STDOUT)
        children.append((process,log))
        return process
    try:
        initial=state()
        if initial['active']:raise RuntimeError('Refusing active human sessions')
        device='checkpoint-'+secrets.token_hex(10)
        offset=len(records('LIFE_BASELINE '))
        first=client('moving',True)
        wait(lambda:len(records('LIFE_BASELINE '))>offset)
        baseline=records('LIFE_BASELINE ')[-1];player=baseline['player']
        wait(lambda:player in state()['players'] and state()['players'][player]['position'][0] > baseline['position'][0]+5)
        # Freeze the application between frames before recording the exact last committed snapshot.
        run(['docker','pause','bsc-managed-shanghai'])
        try:
            time.sleep(1)
            committed=state()
            code='for p in /proc/[0-9]*/comm; do read -r n < "$p" || continue; if [ "$n" = "block.x86_64" ]; then p=${p#/proc/}; kill -KILL "${p%/comm}"; exit; fi; done; exit 1'
        finally: run(['docker','unpause','bsc-managed-shanghai'])
        result=subprocess.run(['docker','exec','bsc-managed-shanghai','sh','-c',code],capture_output=True)
        if result.returncode not in [0,137,143]:raise RuntimeError('crash injection failed')
        wait(lambda:state()['generation'] != committed['generation'] and state()['ready'])
        # Snapshot may include one final in-flight commit; take the restored durable payload, no new clients yet.
        restored=state()
        if restored['players'][player]['position'][0] < committed['players'][player]['position'][0]-0.01:
            raise RuntimeError('durable snapshot rolled back')
        if first.poll() is None:first.kill();first.wait()
        offset=len(records('LIFE_BASELINE '))
        second=client('restored',False) # Do not issue fresh movement while comparing spawn baseline.
        wait(lambda:len(records('LIFE_BASELINE '))>offset)
        baseline2=records('LIFE_BASELINE ')[-1]
        expected=restored['players'][player]['position']
        if baseline2['player'] != player or any(abs(a-b)>0.001 for a,b in zip(baseline2['position'],expected)):
            raise RuntimeError('reconnected baseline differs from committed checkpoint')
        time.sleep(2)
        if second.poll() is not None:raise RuntimeError('restored client exited')
        if 'ERROR:' in (output/'restored.log').read_text(errors='replace'):
            raise RuntimeError('restored client reported runtime error')
        if 'ERROR:' in logs(): raise RuntimeError('unexpected server error during checkpoint recovery')
        report={'passed':True,'old_generation':committed['generation'],'new_generation':restored['generation'],
                'revision':restored['revision'],'player':player,'spawn':baseline['position'],'checkpoint':expected,'restored':baseline2['position'],
                'scope':'real identity, active process crash, durable player checkpoint, fresh transport session'}
        (output/'summary.json').write_text(json.dumps(report,indent=2))
        print('CHECKPOINT_RECOVERY_PASS',flush=True)
        return 0
    except Exception as exc:
        (output/'summary.json').write_text(json.dumps({'passed':False,'error':str(exc)},indent=2))
        print('CHECKPOINT_RECOVERY_FAIL',exc,flush=True)
        return 1
    finally:
        for process,log in children:
            if process.poll() is None:process.kill();process.wait()
            log.close()
        (output/'server.log').write_text(logs())
        for path in private:path.unlink(missing_ok=True)


if __name__=='__main__':raise SystemExit(main())
