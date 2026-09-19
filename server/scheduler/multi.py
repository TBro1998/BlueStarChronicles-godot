"""Single-host multi-block wrapper around the proven per-allocation scheduler."""
import copy
import hashlib
import hmac
import json
import sqlite3
import threading
from pathlib import Path
from .service import Scheduler, SchedulerError


def block_key(block):
    from server.world_data.grid import Block
    try:
        _,x,y=block.split('/')
        parsed=Block(int(x),int(y));parsed.validate_coverage()
        if parsed.id!=block:raise ValueError()
    except (ValueError,TypeError,AttributeError):raise SchedulerError('block_not_supported',404)
    return hashlib.sha256(block.encode()).hexdigest()[:24]


def block_secret(master, block):return hmac.new(master.encode(),block.encode(),hashlib.sha256).hexdigest()


class MultiScheduler:
    def __init__(self, config, docker=None):
        self.config=config;self.docker=docker;self.lock=threading.RLock();self.services={}
        self.directory=Path(config['database']).parent/'blocks';self.directory.mkdir(exist_ok=True)
        self.db=sqlite3.connect(self.directory/'registry.sqlite',check_same_thread=False,isolation_level=None)
        self.db.execute('CREATE TABLE IF NOT EXISTS registry(block TEXT PRIMARY KEY, port INTEGER NOT NULL)')
    def service(self, block, port):
        key=block_key(block)
        config=copy.deepcopy(self.config)
        config.update(database=str(self.directory/(key+'.sqlite')),block_id=block,name='bsc-world-'+key)
        spec=config['spec']
        spec['HostConfig']['PortBindings']={'17937/udp':[{'HostIp':'127.0.0.1','HostPort':str(port)}]}
        spec['HostConfig']['Mounts']=[m for m in spec['HostConfig'].get('Mounts',[]) if m.get('Target')!='/run/secrets/block_config']
        spec['HostConfig']['Mounts'].append({'Type':'volume','Source':'bsc-block_world-payloads','Target':'/worlds','ReadOnly':True})
        spec['Env']=[e for e in spec.get('Env',[]) if not e.startswith(('BSC_BLOCK_ID=','BSC_SERVER_SECRET=','BSC_WORLD_PAYLOAD='))]+[
            'BSC_BLOCK_ID='+block,'BSC_SERVER_SECRET='+block_secret(config['block_secret'],block),'BSC_WORLD_PAYLOAD=/worlds/'+key+'.json']
        existing=self.services.get(block)
        if existing and existing.config['spec']['HostConfig']['PortBindings']==spec['HostConfig']['PortBindings']:return existing
        if existing:existing.db.close()
        service=Scheduler(config,self.docker);self.services[block]=service;return service
    def status(self, block, ensure=False):
        block_key(block)
        with self.lock:
            row=self.db.execute('SELECT port FROM registry WHERE block=?',(block,)).fetchone()
            if not row and not ensure:return {'block_id':block,'state':'sleeping'}
            if ensure:
                busy=set()
                for other,port in self.db.execute('SELECT block,port FROM registry').fetchall():
                    if other!=block and self.service(other,port).status(other)['state'] not in ('sleeping','failed','missing'):busy.add(port)
                ports=list(range(self.config.get('port_start',17950),self.config.get('port_end',17957)+1))
                if len(busy)>=len(ports):raise SchedulerError('host_capacity',503)
                port=row[0] if row and row[0] not in busy else next(p for p in ports if p not in busy)
                self.db.execute('INSERT OR REPLACE INTO registry VALUES(?,?)',(block,port))
            else:port=row[0]
            result=self.service(block,port).status(block,ensure)
            return {**result,'port':port,'host':'127.0.0.1'}
    def suspend(self,block,allocation):
        with self.lock:
            row=self.db.execute('SELECT port FROM registry WHERE block=?',(block,)).fetchone()
            if not row:raise SchedulerError('allocation_mismatch')
            return self.service(block,row[0]).suspend(block,allocation)
    def reconcile(self):
        with self.lock:blocks=self.db.execute('SELECT block FROM registry').fetchall()
        for (block,) in blocks:
            try:self.status(block)
            except Exception:pass
