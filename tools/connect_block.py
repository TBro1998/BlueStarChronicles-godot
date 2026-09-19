"""Prepare a supported land block and launch the real client against multi-block admission."""
import argparse
import json
from pathlib import Path
import secrets
import subprocess
import time
from tools.verify_block_network import request
from tools.prepare_docker import ROOT
from server.scheduler.multi import block_key


def prepare(block,device,output,timeout=1800):
    block_key(block);output=Path(output);output.mkdir(parents=True,exist_ok=True)
    code,auth=request('http://127.0.0.1:7352/v2/account/authenticate/device?create=true',{'id':device},basic='defaultkey')
    if code!=200:raise RuntimeError('Nakama authentication failed')
    deadline=time.monotonic()+timeout
    while time.monotonic()<deadline:
        try:
            code,status=request('http://127.0.0.1:8769/v1/worlds/prepare',{'block_id':block},bearer=auth['token'])
        except (OSError,TimeoutError):
            time.sleep(2)
            continue # Preparation is idempotent; never retry single-use ticket redemption here.
        if code in (502,503,504):
            time.sleep(2)
            continue
        if code!=200:raise RuntimeError('World prepare rejected: '+str(status.get('error')))
        if status['state']=='ready':break
        if status['state'] in ('failed','deferred'):raise RuntimeError('World data unavailable: '+str(status.get('error',status['state'])))
        time.sleep(2)
    else:raise TimeoutError('World preparation deadline exceeded')
    code,payload=request('http://127.0.0.1:8769/v1/worlds/data',{'block_id':block},bearer=auth['token'])
    if code!=200:raise RuntimeError('World payload not ready')
    data=output/'world.json';data.write_text(json.dumps(payload,ensure_ascii=False),encoding='utf-8')
    config={'role':'client','admission_url':'http://127.0.0.1:8769/b/'+block,'nakama_port':7352,
            'device_id':device,'auto':False,'block_id':block,'world_payload':str(data.resolve())}
    private=output/'client.private.json';private.write_text(json.dumps(config),encoding='utf-8')
    return private,auth['token']


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--block',required=True)
    parser.add_argument('--godot')
    parser.add_argument('--prepare-only',action='store_true')
    parser.add_argument('--identity',default=str(ROOT/'.cache/multiblock/identity.private.json'))
    args=parser.parse_args();path=Path(args.identity)
    if path.exists():device=json.loads(path.read_text())['device_id']
    else:
        path.parent.mkdir(parents=True,exist_ok=True);device='multi-'+secrets.token_hex(12)
        path.write_text(json.dumps({'device_id':device}))
    private,_=prepare(args.block,device,ROOT/'.cache/multiblock'/block_key(args.block))
    print('MULTI_WORLD_READY',args.block)
    if args.prepare_only:return
    if not args.godot:parser.error('--godot required unless --prepare-only')
    raise SystemExit(subprocess.call([args.godot,'--path',str(ROOT),'res://scenes/network/lifecycle_session.tscn','--',str(private)]))

if __name__=='__main__':main()
