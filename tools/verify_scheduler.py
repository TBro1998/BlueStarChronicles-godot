"""Live on-demand scheduler probe; does not stop active game sessions."""
import concurrent.futures
import json
from pathlib import Path
import secrets
import subprocess
import time
from tools.verify_block_network import request

ROOT = Path(__file__).resolve().parents[1]


def main():
    output = ROOT / '.cache/scheduler-verification' / (time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4))
    output.mkdir(parents=True)
    print('SCHEDULER_OUTPUT', output, flush=True)
    checks=[]
    try:
        code, auth = request('http://127.0.0.1:7352/v2/account/authenticate/device?create=true',
                             {'id': 'scheduler-probe-' + secrets.token_hex(8)}, basic='defaultkey')
        assert code == 200
        base='http://127.0.0.1:8769'
        block='grid-v1/3014/1212'
        assert request(base+'/v1/admissions', {'block_id':block},bearer='invalid')[0] == 401
        assert request(base+'/v1/blocks/status', {'block_id':'bad'},bearer=auth['token'])[0] == 404
        checks.append('identity and block allowlist gate allocation')
        # The world here only asks for startup, and must never receive a ticket.
        def enter(_): return request(base+'/v1/admissions',{'block_id':block,'world':{}},bearer=auth['token'])
        with concurrent.futures.ThreadPoolExecutor(8) as pool: results=list(pool.map(enter,range(16)))
        assert all(c==409 and b.get('error') in ['world_not_ready','world_mismatch'] for c,b in results), results
        deadline=time.monotonic()+100
        while time.monotonic()<deadline:
            code,status=request(base+'/v1/blocks/status',{'block_id':block},bearer=auth['token'])
            if code==200 and status['state']=='ready': break
            time.sleep(.5)
        else: raise RuntimeError('cold start did not become ready')
        checks.append('16 concurrent requests cold-start one container; no ticket before world/version ready')
        containers=subprocess.check_output(['docker','ps','-a','--filter','name=^/bsc-managed-shanghai$','--format','{{.ID}}'],text=True).splitlines()
        assert len(containers)==1
        info=json.loads(subprocess.check_output(['docker','inspect',containers[0]],text=True))[0]
        assert info['State']['Health']['Status']=='healthy'
        assert info['HostConfig']['RestartPolicy']['Name']=='unless-stopped'
        assert info['Config']['User']=='10001:10001'
        assert all(m['Destination']!='/var/run/docker.sock' for m in info['Mounts'])
        generation=status['generation']
        # Restart only scheduler; existing block and generation must survive.
        subprocess.run(['docker','restart','bsc-block-scheduler-1'],check=True,stdout=subprocess.DEVNULL)
        deadline=time.monotonic()+20
        while time.monotonic()<deadline:
            code,status=request(base+'/v1/blocks/status',{'block_id':block},bearer=auth['token'])
            if code==200 and status['state']=='ready': break
            time.sleep(.5)
        assert status['generation']==generation
        checks.append('scheduler restart reconciles persistent allocation without replacing running block')
        (output/'summary.json').write_text(json.dumps({'passed':True,'checks':checks,'container':containers[0],'generation':generation},indent=2))
        print('SCHEDULER_PASS',len(checks),flush=True)
        return 0
    except Exception as exc:
        (output/'summary.json').write_text(json.dumps({'passed':False,'checks':checks,'error':str(exc)},indent=2))
        print('SCHEDULER_FAIL',exc,flush=True)
        return 1


if __name__=='__main__': raise SystemExit(main())
