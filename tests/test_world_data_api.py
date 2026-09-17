"""Local HTTP contract tests; never contact public providers."""
import json
from http.server import ThreadingHTTPServer
from pathlib import Path
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from unittest.mock import Mock
from server.world_data.__main__ import handler_for, InstanceLock
from server.world_data.grid import Block
from server.world_data.pipeline import Jobs
from server.world_data.store import Store


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = Store(Path(self.temp.name)/'world.db')
        self.pipeline = Mock(store=self.store)
        self.jobs = Jobs(self.pipeline)
        self.token = 'test-only-credential-not-for-deployment'
        self.http = ThreadingHTTPServer(('127.0.0.1',0),handler_for(self.jobs,self.token))
        self.thread = threading.Thread(target=self.http.serve_forever)
        self.thread.start()
        self.url = f'http://127.0.0.1:{self.http.server_port}'

    def tearDown(self):
        self.http.shutdown()
        self.http.server_close()
        self.thread.join()
        self.jobs.close()
        self.temp.cleanup()

    def request(self, path, data=None, auth=True):
        headers = {'Authorization': 'Bearer '+self.token} if auth else {}
        req = urllib.request.Request(self.url+path, data=json.dumps(data).encode() if data else None,headers=headers)
        try: response = urllib.request.urlopen(req,timeout=5)
        except urllib.error.HTTPError as error: response = error
        with response: return response.status,json.load(response)

    def test_health_and_auth(self):
        self.assertEqual(self.request('/health')[0],200)
        self.assertEqual(self.request('/health',auth=False)[0],401)
        self.assertEqual(self.request('/not-an-api')[0],404)

    def test_existing_snapshot_is_not_refetched(self):
        block = Block.at(0,0)
        self.store.commit({'block_id':block.id,'resources':{'steel_total':100}})
        self.store.consume(block.id,25)
        status,result = self.request('/v1/blocks',{'longitude':0,'latitude':0})
        self.assertEqual(status,202)
        self.assertEqual(result['state'],'data_ready')
        status,result = self.request('/v1/blocks/'+block.id+'/snapshot')
        self.assertEqual(status,200)
        self.assertEqual(result['steel_remaining'],75)
        self.pipeline.acquire.assert_not_called()

    def test_water_revision_is_authenticated_and_immutable(self):
        block = Block.at(0, 0)
        base = self.store.commit({'block_id': block.id, 'resources': {'steel_total': 100}})
        derived = self.store.commit_water({'base_revision': base['revision'], 'block_id': block.id,
                                           'ready': False, 'issues': [{'code': 'test_unresolved'}]}, [])
        route = '/v1/water/' + derived['revision']
        self.assertEqual(self.request(route, auth=False)[0], 401)
        status, result = self.request(route)
        self.assertEqual(status, 200)
        self.assertEqual(result, derived)
        self.assertEqual(self.request('/v1/water/' + '0'*64)[0], 404)
        self.assertEqual(self.request('/v1/water/invalid')[0], 404)
        self.assertEqual(self.store.get(block.id), base)

    def test_reject_invalid_coordinates(self):
        self.assertEqual(self.request('/v1/blocks',{'longitude':0,'latitude':90})[0],400)
        self.assertEqual(self.request('/v1/blocks',{'longitude':0,'latitude':83})[0],400)

    def test_single_owner_lock(self):
        path = Path(self.temp.name)/'service.lock'
        owner = InstanceLock(path)
        try:
            with self.assertRaises((RuntimeError,OSError)):
                InstanceLock(path)
        finally: owner.close()
        second = InstanceLock(path)
        second.close()
