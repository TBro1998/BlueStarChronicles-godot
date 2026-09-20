"""Authenticated multi-block routing. Each block keeps its own admission SQLite state."""
import json
import threading
import time
import urllib.request
from pathlib import Path
from .service import Admissions, AdmissionError, canonical
from server.scheduler.multi import block_key, block_secret
from server.scheduler.service import SchedulerError


def validate_block(block):
    try: return block_key(block)
    except SchedulerError as exc: raise AdmissionError(404,'block_not_supported') from exc
from server.domain.journal import Journal
from server.domain.rules import DomainError


class ManagedAdmissions(Admissions):
    def register(self,data,secret):
        self.require_server(secret)
        current=self.journal.catch_up(self.config['block_id'])
        if 'field' not in current['state'] and current['state']['cursor'] + 60 <= int(time.time()):raise AdmissionError(503,'catchup_pending')
        result=super().register(data,secret)
        scheduled=self.scheduler_status()
        with self.lock:
            route=self.route
            if route['generation']!=result['generation']:raise AdmissionError(409,'generation_mismatch')
            route['port']=scheduled['port'];self.route=route
        return {k:v for k,v in route.items() if k!='lease_until'}


class MultiAdmissions:
    def __init__(self, config):
        self.config=config;self.lock=threading.RLock();self.services={}
        self.directory=Path(config['database']).parent/'blocks';self.directory.mkdir(exist_ok=True)
        self.identity_service=Admissions(config)
        self.journal=Journal(self.directory/'domain.sqlite3')
        for (block,) in self.journal.db.execute('SELECT block FROM colonies').fetchall():
            self.journal.replay(block) # Refuse to advance a corrupt projection/journal.
            self.service(block)
    def service(self, block):
        key=validate_block(block)
        with self.lock:
            if block not in self.services:
                settings={**self.config,'database':str(self.directory/(key+'.sqlite3')),'block_id':block,
                          'server_secret':block_secret(self.config['server_secret'],block)}
                self.services[block]=ManagedAdmissions(settings)
                self.services[block].journal=self.journal
            return self.services[block]
    def resolve(self, path):
        import re
        match=re.fullmatch(r'/b/(grid-v1/\d{1,4}/\d{1,4})(/v1/.*)',path)
        if not match:raise AdmissionError(404,'block_route_required')
        try: self.journal.read(match[1])
        except DomainError as exc: raise AdmissionError(409,'world_not_ready') from exc
        service=self.service(match[1]);service.domain_request=lambda data,token,write:self.domain(match[1],data,token,write)
        return service,match[2]
    def world(self, data, token, payload=False):
        self.identity_service.identity(token)
        block=data.get('block_id');validate_block(block)
        from server.world_data.grid import Block
        _,x,y=block.split('/');bounds=Block(int(x),int(y)).bbox
        if payload:
            result=self.request_world('/v1/worlds/'+block+'/data')
            if not isinstance(result.get('terrain'),dict):raise AdmissionError(409,'world_not_ready')
            return result
        result=self.request_world('/v1/worlds',{'block_id':block,'longitude':(bounds[0]+bounds[2])/2,'latitude':(bounds[1]+bounds[3])/2})
        if result['state']=='ready':
            world=self.request_world('/v1/worlds/'+block+'/data')
            resources=world['terrain']['snapshot']['resources']
            # Steel is converted to whole units once; never reset on resource API refresh.
            self.journal.create(block,{'scrap':int(resources['steel_total']),'grain':sum(1 for c in world['terrain']['snapshot']['landcover']['classes'] if c == 40) * 10})
            self.service(block)
        return result
    def request_world(self,path,data=None):
        request=urllib.request.Request('http://world-data:8766'+path,
            data=canonical(data).encode() if data is not None else None,
            headers={'Content-Type':'application/json','Authorization':'Bearer '+self.config['world_token']})
        try:
            with urllib.request.urlopen(request,timeout=10) as response:return json.load(response)
        except OSError as exc:raise AdmissionError(503,'world_data_unavailable') from exc
    def domain(self,block,data,token,write):
        actor=self.identity_service.identity(token)
        try:
            current=self.journal.read(block)
            if current['state']['owner'] not in (None,actor):raise AdmissionError(403,'owner_required')
            if write:
                current=self.journal.catch_up(block)
                if 'field' in current['state']:raise AdmissionError(409,'field_executor_active')
                if current['state']['cursor'] + 60 <= int(time.time()):raise AdmissionError(503,'catchup_pending')
                command=data.get('command',{})
                if not isinstance(command,dict):raise AdmissionError(400,'invalid_command')
                if command.get('type')=='claim':command={**command,'owner':actor}
                return self.journal.command(block,data.get('command_id'),command,actor=actor,expected=data.get('expected_sequence'))
            route=self.service(block).route
            current['mode']='active' if route and route['ready'] and route['lease_until']>time.time() else 'sleeping'
            current['executor']='field' if 'field' in current['state'] else 'master'
            current['generation']=route['generation'] if route else None
            return current
        except DomainError as exc:raise AdmissionError(409,str(exc)) from exc
    def reconcile_sleep(self):
        with self.lock:services=list(self.services.items())
        for block,service in services:
            try:service.reconcile_sleep()
            except Exception:pass
            try:
                # There is one rule executor: the master, for both active and sleeping blocks.
                # Godot controls physics only; it never independently credits production.
                self.journal.catch_up(block)
            except DomainError:pass
    def close(self):
        for service in self.services.values():service.close()
        self.identity_service.close();self.journal.close()
