"""Private online world preparation service; publishes immutable payloads to a read-only game volume."""
import hashlib
import json
import os
import secrets
from pathlib import Path
from http.server import ThreadingHTTPServer
from .local_osm import LocalOSM
from .pipeline import Jobs, Pipeline
from .store import Store, canonical
from .world_view import WorldEntries, handler_for
from .__main__ import InstanceLock


class PublishedWorlds(WorldEntries):
    def __init__(self,jobs,directory):
        super().__init__(jobs);self.directory=Path(directory);self.directory.mkdir(exist_ok=True)
        # Restored public payloads must also restore locked source/water anchors before new acquisition.
        for path in self.directory.glob('*.json'):
            self.restore_payload(json.loads(path.read_bytes()))

    def restore_payload(self,payload):
        for part,field in [('terrain','snapshot'),('water','solution')]:
            if payload.get(part) and hashlib.sha256(canonical(payload[part][field])).hexdigest()!=payload[part]['revision']:
                raise ValueError('Published payload digest mismatch')
        store=self.jobs.pipeline.store
        base=store.commit(payload['terrain']['snapshot'])
        if base['revision']!=payload['terrain']['revision']:raise ValueError('Locked source revision conflict')
        if payload.get('water'):
            solution=payload['water']['solution']
            anchors={key:{'surface_m':profile['surface_m'],'policy':solution['solver_version']}
                     for profile in solution['profiles'] for key in profile.get('anchor_keys',[])}
            store.commit_static_water(solution,anchors)
    def _prepare(self,block):
        super()._prepare(block)
        payload=self.payload(block)
        if payload:
            key=hashlib.sha256(block.id.encode()).hexdigest()[:24]
            target=self.directory/(key+'.json')
            raw=canonical(payload)
            if target.exists() and target.read_bytes()!=raw:
                with self.lock:self.entries[block.id]={'state':'failed','error':'Locked payload changed; explicit migration required'}
                return
            temporary=target.with_suffix('.tmp')
            with temporary.open('wb') as stream:stream.write(raw);stream.flush();os.fsync(stream.fileno())
            temporary.replace(target)
    def status(self,block):
        result=super().status(block)
        key=hashlib.sha256(block.id.encode()).hexdigest()[:24]
        if result.get('state')=='ready' and not (self.directory/(key+'.json')).exists():
            return {'block_id':block.id,'state':'preparing'}
        return result

    def payload(self,block):
        payload=super().payload(block)
        if payload:
            for part,field in [('terrain','snapshot'),('water','solution')]:
                if payload.get(part) is not None:
                    entry=payload[part]
                    if hashlib.sha256(canonical(entry[field])).hexdigest()!=entry['revision']:
                        raise ValueError('Published payload digest mismatch')
        return payload

    def submit(self,block):
        # Published data remains reusable across worker restarts, never silently reacquired.
        block.validate_coverage()
        key=hashlib.sha256(block.id.encode()).hexdigest()[:24]
        target=self.directory/(key+'.json')
        if target.exists():
            data=json.loads(target.read_bytes())
            if self.jobs.pipeline.store.get(block.id) is None:self.restore_payload(data)
            with self.lock:self.entries[block.id]={'state':'ready','payload':data}
            self.payload(block)
            return {'block_id':block.id,'state':'ready'}
        result=super().submit(block)
        if result.get('state')=='ready' and not target.exists():
            return {'block_id':block.id,'state':'preparing'}
        return result


def main():
    config=json.loads(Path('/run/secrets/world_config').read_text())
    lock=InstanceLock('/state/service.lock')
    store=Store('/state/world.sqlite3')
    jobs=Jobs(Pipeline(store,None,config['user_agent'],
                       osm_loader=LocalOSM(config.get('osm_directory','server/data/osm'))))
    entries=PublishedWorlds(jobs,'/worlds')
    base=handler_for(entries)
    class Handler(base):
        def dispatch(self,post):
            if not secrets.compare_digest(self.headers.get('Authorization',''),'Bearer '+config['token']):
                self.reply(403,{'error':'credentials_required'});return
            if self.path=='/health' and not post:
                self.reply(200,{'service':'world-preparation'});return
            super().dispatch(post)
    server=ThreadingHTTPServer(('0.0.0.0',8766),Handler)
    try:server.serve_forever()
    finally:server.server_close();jobs.close();lock.close()

if __name__=='__main__':main()
