import copy
import json
import tempfile
import threading
import unittest
import urllib.request
import urllib.error
from http.server import ThreadingHTTPServer
from pathlib import Path
from server.admission.service import Admissions, handler_for
from server.domain.journal import Journal


class FieldHTTPTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.now = 1000
        root = Path(self.temp.name)
        self.service = Admissions({'database': str(root / 'admission.db'), 'server_secret': 'test-secret',
            'block_id': 'test', 'game_host': '127.0.0.1', 'game_port': 17938}, clock=lambda: self.now)
        self.service.journal = Journal(root / 'domain.db', clock=lambda: self.now)
        j = self.service.journal
        j.create('test', {'scrap': 30})
        for cid, cmd in [('claim', {'type': 'claim', 'owner': 'owner'}),
                         ('register', {'type': 'register', 'resident': 'alice'}),
                         ('assign', {'type': 'assign', 'resident': 'alice', 'work': 'gather_scrap'})]:
            j.command('test', cid, cmd, actor='owner')
        self.world = {'block_id': 'test', 'heightfield': 'a' * 64, 'snapshot': 'b' * 64,
                      'water': 'c' * 64, 'collision': 'd' * 64, 'protocol': 'block-net-v1', 'engine': 'test'}
        self.route = self.service.register({'world': self.world, 'ready': True}, 'test-secret')
        self.body = {'world': self.world, 'generation': self.route['generation'], 'writer': 'writer',
                     'command_id': 'acquire', 'layout': {'origin': [0, 0], 'source': [3, 8], 'depot': [28, 8], 'terrain': 'a' * 64}}
        self.http = ThreadingHTTPServer(('127.0.0.1', 0), handler_for(self.service))
        self.thread = threading.Thread(target=self.http.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.http.shutdown(); self.http.server_close(); self.thread.join()
        self.service.journal.close(); self.service.close(); self.temp.cleanup()

    def post(self, action, body=None, secret='test-secret'):
        req = urllib.request.Request(f'http://127.0.0.1:{self.http.server_port}/v1/internal/field/{action}',
            data=json.dumps(self.body if body is None else body).encode(),
            headers={'Authorization': 'Bearer ' + secret, 'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req) as response:
                return response.status, json.load(response)
        except urllib.error.HTTPError as response:
            with response:
                return response.code, json.load(response)

    def test_auth_world_generation_and_expired_route(self):
        self.assertEqual(self.post('acquire', secret='client-token')[0], 403)
        self.assertEqual(self.post('acquire', {**self.body, 'world': {}})[1]['error'], 'world_mismatch')
        self.assertEqual(self.post('acquire', {**self.body, 'generation': 'old'})[1]['error'], 'generation_mismatch')
        self.now += 21
        self.assertEqual(self.post('load')[1]['error'], 'lease_expired')

    def test_lost_response_retry_does_not_extend_lease_or_credit_twice(self):
        code, result = self.post('acquire')
        self.assertEqual(code, 200)
        self.assertEqual(result['lease_remaining_seconds'], 15)
        snapshot = copy.deepcopy(result['state']['field']['snapshot'])
        snapshot['stock'] -= 1; snapshot['delivered'] += 1
        body = {**self.body, 'command_id': 'save', 'revision': 0, 'snapshot': snapshot}
        code, saved = self.post('save', body)
        self.assertEqual(code, 200)
        self.now += 10
        code, replay = self.post('save', body)
        self.assertEqual(code, 200)
        self.assertTrue(replay['receipt']['replayed'])
        self.assertEqual(replay['lease_remaining_seconds'], 5)
        self.assertEqual(replay['state']['inventory']['scrap'], 1)
        self.assertEqual(self.post('save', {**body, 'snapshot': {}})[1]['error'], 'command_id_conflict')
        old_generation = self.body['generation']
        self.service.register({'world': self.world, 'ready': True}, 'test-secret')
        self.assertEqual(self.post('save', {**body, 'generation': old_generation})[1]['error'], 'generation_mismatch')

    def test_release_and_expired_fallback_are_idempotent(self):
        _, acquired = self.post('acquire')
        body = {**self.body, 'command_id': 'release', 'revision': 0, 'snapshot': acquired['state']['field']['snapshot']}
        self.assertEqual(self.post('release', body)[0], 200)
        self.assertTrue(self.post('release', body)[1]['receipt']['replayed'])
        state = self.service.journal.read('test')['state']
        self.assertEqual(state['resources']['scrap'], 30)
        self.assertNotIn('field', state)
        # A fresh acquisition has its own identity and cannot revive the old command.
        self.assertEqual(self.post('acquire', {**self.body, 'command_id': 'acquire2'})[0], 200)
        self.now += 16
        fallback = {**self.body, 'command_id': 'fallback'}
        code, result = self.post('fallback', fallback)
        self.assertEqual(code, 200)
        self.assertNotIn('field', result['state'])
        self.assertTrue(self.post('fallback', fallback)[1]['receipt']['replayed'])


if __name__ == '__main__':
    unittest.main()
