"""Authenticated colony commands; shared identity with tools.connect_block."""
import argparse
import json
from pathlib import Path
import secrets
from tools.prepare_docker import ROOT
from tools.verify_block_network import request
from server.scheduler.multi import block_key


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--block',required=True)
    parser.add_argument('--identity',default=str(ROOT/'.cache/multiblock/identity.private.json'))
    parser.add_argument('--command',help='JSON domain command; omitted for read-only state')
    parser.add_argument('--id',help='Stable idempotency key, retain it when retrying')
    args=parser.parse_args();block_key(args.block)
    device=json.loads(Path(args.identity).read_text())['device_id']
    code,auth=request('http://127.0.0.1:7352/v2/account/authenticate/device?create=true',{'id':device},basic='defaultkey')
    if code!=200:raise SystemExit('Authentication failed')
    base='http://127.0.0.1:8769/b/'+args.block
    if args.command:
        command_id=args.id or secrets.token_hex(16)
        print('COMMAND_ID',command_id,flush=True)
        body={'command_id':command_id,'command':json.loads(args.command)}
        code,result=request(base+'/v1/domain/command',body,bearer=auth['token'])
    else:code,result=request(base+'/v1/domain/read',{},bearer=auth['token'])
    print(json.dumps(result,ensure_ascii=False,indent=2))
    raise SystemExit(0 if code==200 else 1)

if __name__=='__main__':main()
