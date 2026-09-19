import copy
import tempfile
import unittest
from pathlib import Path
from server.scheduler.multi import MultiScheduler, block_key, block_secret
from server.scheduler.service import SchedulerError


class Docker:
    def __init__(self):self.containers={};self.creates=0
    def call(self,method,path,body=None):
        if '/create?' in path:
            name=path.split('name=')[1];self.creates+=1
            self.containers[name]={'Id':name,'Image':body['Image'],'Config':copy.deepcopy(body),'State':{'Running':False},'RestartCount':0};return {'Id':name}
        name=path.split('/')[2];container=self.containers.get(name)
        if method=='GET':return copy.deepcopy(container)
        if method=='DELETE':self.containers.pop(name,None);return {}
        if path.endswith('/start'):container['State']['Running']=True
        if '/stop?' in path:container['State']['Running']=False
        return {}


class MultiSchedulerTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.docker=Docker()
        config={'database':str(Path(self.tmp.name)/'scheduler.sqlite'),'owner':'owner','block_secret':'secret','port_start':18000,'port_end':18001,
                'spec':{'Image':'sha256:fixed','HostConfig':{'Mounts':[{'Target':'/run/secrets/block_config','Type':'bind','Source':'private-master'}]},'Env':[]}}
        self.service=MultiScheduler(config,self.docker)
    def tearDown(self):
        for service in self.service.services.values():service.db.close()
        self.service.db.close();self.tmp.cleanup()
    def test_two_blocks_isolated_and_sleep_releases_capacity(self):
        a=self.service.status('grid-v1/6029/2424',True)
        b=self.service.status('grid-v1/6030/2424',True)
        self.assertNotEqual(a['port'],b['port']);self.assertNotEqual(a['allocation'],b['allocation'])
        with self.assertRaises(SchedulerError):self.service.status('grid-v1/6031/2424',True)
        self.service.suspend(a['block_id'],a['allocation'])
        c=self.service.status('grid-v1/6031/2424',True)
        self.assertEqual(a['port'],c['port'])
        with self.assertRaises(SchedulerError):self.service.status(a['block_id'],True)
        self.service.suspend(b['block_id'],b['allocation'])
        wake=self.service.status(a['block_id'],True)
        self.assertEqual(wake['port'],b['port'])
        self.assertNotEqual(wake['allocation'],a['allocation'])
    def test_ids_coverage_and_secrets(self):
        for value in ['../../bad','grid-v1/7200/2400','grid-v1/0/0','grid-v1/06029/2424']:
            with self.assertRaises(SchedulerError):block_key(value)
        self.assertNotEqual(block_secret('master','a'),block_secret('master','b'))
        result=self.service.status('grid-v1/6029/2424',True)
        config=self.docker.containers[result['container_id']]['Config']
        self.assertIn('BSC_BLOCK_ID=grid-v1/6029/2424',config['Env'])
        self.assertTrue(config['HostConfig']['Mounts'][0]['ReadOnly'])
        self.assertFalse(any(m.get('Target')=='/run/secrets/block_config' for m in config['HostConfig']['Mounts']))

class MultiAdmissionTests(unittest.TestCase):
    def setUp(self):
        from server.admission.multi import MultiAdmissions
        self.tmp=tempfile.TemporaryDirectory()
        config={'database':str(Path(self.tmp.name)/'legacy.sqlite'),'server_secret':'master-secret'*4,'block_id':'grid-v1/6029/2424','game_host':'127.0.0.1','game_port':17940,'scheduler':{'token':'private'}}
        self.root=MultiAdmissions(config)
        self.root.identity_service.identity=lambda token:token
        self.blocks=['grid-v1/6029/2424','grid-v1/6030/2424']
        for i,block in enumerate(self.blocks):
            self.root.journal.create(block,{'scrap':100,'grain':100})
            service=self.root.service(block)
            service.scheduler_status=lambda ensure=False,i=i:{'state':'ready','allocation':str(i),'container_id':str(i),'port':17950+i}
    def tearDown(self):self.root.close();self.tmp.cleanup()
    def test_separate_routes_ports_and_credentials(self):
        from server.admission.service import AdmissionError
        for i,block in enumerate(self.blocks):
            service=self.root.service(block)
            world={'block_id':block,'protocol':'block-net-v1','engine':'test',**{k:'a'*64 for k in ['snapshot','water','heightfield','collision']}}
            service.register({'world':world,'allocation':str(i),'boot_id':'b'*32,'ready':True},service.config['server_secret'])
            self.assertEqual(service.route['port'],17950+i)
        a,b=[self.root.service(block) for block in self.blocks]
        with self.assertRaises(AdmissionError):b.heartbeat({'generation':b.route['generation'],'ready':True},a.config['server_secret'])
        self.assertNotEqual(a.route['generation'],b.route['generation'])
    def test_domain_ownership_and_block_isolation(self):
        from server.admission.service import AdmissionError
        a,b=self.blocks
        self.root.domain(a,{'command_id':'claim','command':{'type':'claim'}},'alice',True)
        self.root.domain(b,{'command_id':'claim','command':{'type':'claim'}},'bob',True)
        with self.assertRaises(AdmissionError):self.root.domain(a,{},'bob',False)
        result=self.root.domain(a,{'command_id':'claim','command':{'type':'claim'}},'alice',True)
        self.assertTrue(result['replayed'])
        self.assertEqual(self.root.domain(b,{},'bob',False)['state']['owner'],'bob')
    def test_invalid_or_unprepared_blocks_cannot_allocate(self):
        from server.admission.service import AdmissionError
        with self.assertRaises(AdmissionError):self.root.resolve('/b/grid-v1/6031/2424/v1/admissions')
        with self.assertRaises(AdmissionError):self.root.world({'block_id':'bad'},'alice')


if __name__=='__main__':unittest.main()
