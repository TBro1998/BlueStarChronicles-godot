"""Real concurrent two-block clients, isolated ports/leases and cross-block credential rejection."""
import json
import secrets
import subprocess
import time
from tools.connect_block import prepare
from tools.prepare_docker import ROOT
from tools.verify_block_network import request
from server.scheduler.multi import block_key


def main():
    import argparse
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot',required=True)
    parser.add_argument('--blocks',nargs=2,default=['grid-v1/6029/2424','grid-v1/6024/2426'])
    args=parser.parse_args()
    output=ROOT/'.cache/multiblock-verification'/(time.strftime('%Y%m%d-%H%M%S')+'-'+secrets.token_hex(4));output.mkdir(parents=True)
    print('MULTIBLOCK_OUTPUT',output,flush=True)
    children=[];checks=[];blocks=args.blocks
    try:
        configs=[]
        for index,block in enumerate(blocks):
            config,token=prepare(block,'multi-probe-'+secrets.token_hex(10),output/str(index),timeout=1800)
            configs.append((config,token));checks.append('real immutable world payload ready: '+block)
        for i,(config,token) in enumerate(configs):
            log=(output/(str(i)+'.log')).open('w')
            process=subprocess.Popen([args.godot,'--headless','--path',str(ROOT),'res://scenes/network/lifecycle_session.tscn','--',str(config)],stdout=log,stderr=subprocess.STDOUT)
            children.append((process,log))
        deadline=time.monotonic()+110
        while time.monotonic()<deadline:
            texts=[(output/(str(i)+'.log')).read_text(errors='replace') for i in range(2)]
            if all('LIFE_RUNNING' in text for text in texts):break
            if any(p.poll() is not None for p,_ in children):raise RuntimeError('client exited before world ready')
            time.sleep(.5)
        else:raise TimeoutError('clients failed to enter independent worlds')
        containers=[];routes=[]
        for block,(_,token) in zip(blocks,configs):
            container=json.loads(subprocess.check_output(['docker','inspect','bsc-world-'+block_key(block)],text=True))[0]
            assert container['State']['Health']['Status']=='healthy'
            containers.append(container)
            code,status=request('http://127.0.0.1:8769/b/'+block+'/v1/blocks/status',{'block_id':block},bearer=token)
            assert code==200 and status['state']=='ready';routes.append(status)
        ports=[c['HostConfig']['PortBindings']['17937/udp'][0]['HostPort'] for c in containers]
        assert ports[0]!=ports[1] and routes[0]['generation']!=routes[1]['generation']
        checks.append('simultaneous real Windows clients enter independent Linux worlds/ports/generations')
        # Never print the env or credentials: use only a wrong-block credential for rejection.
        env=dict(x.split('=',1) for x in containers[0]['Config']['Env'] if '=' in x)
        code,result=request('http://127.0.0.1:8769/b/'+blocks[1]+'/v1/internal/heartbeat',{'generation':routes[1]['generation'],'ready':True},bearer=env['BSC_SERVER_SECRET'])
        assert code==403;checks.append('block A service credential cannot heartbeat block B')
        for i,container in enumerate(containers):
            logs=subprocess.run(['docker','logs',container['Id']],capture_output=True,text=True)
            text=logs.stdout+logs.stderr;(output/('server-'+str(i)+'.log')).write_text(text)
            assert 'ERROR:' not in text and 'ERROR:' not in texts[i]
        (output/'summary.json').write_text(json.dumps({'passed':True,'checks':checks,'blocks':blocks,'ports':ports,'routes':routes},indent=2));print('MULTIBLOCK_PASS',len(checks),flush=True);return 0
    except Exception as exc:
        (output/'summary.json').write_text(json.dumps({'passed':False,'checks':checks,'error':str(exc)},indent=2));print('MULTIBLOCK_FAIL',str(exc),flush=True);return 1
    finally:
        for p,log in children:
            if p.poll() is None:p.kill();p.wait()
            log.close()
        for path in output.rglob('*.private.json'):path.unlink()

if __name__=='__main__':raise SystemExit(main())
