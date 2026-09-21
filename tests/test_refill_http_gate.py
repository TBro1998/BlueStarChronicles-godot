import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import unittest
from tools.verify_refill_http_crash import RefillGate


class RefillGateTests(unittest.TestCase):
    def exercise(self, phase):
        received = []
        class Upstream(BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def do_POST(self):
                received.append(self.rfile.read(int(self.headers['Content-Length'])))
                response = b'{"committed":true}'
                self.send_response(200)
                self.send_header('Content-Length', str(len(response)))
                self.end_headers()
                self.wfile.write(response)
        upstream = ThreadingHTTPServer(('127.0.0.1', 0), Upstream)
        worker = threading.Thread(target=upstream.serve_forever, daemon=True)
        worker.start()
        gate = RefillGate(upstream.server_port, phase)
        done = threading.Event()
        result = []
        def request():
            connection = http.client.HTTPConnection('127.0.0.1', gate.server.server_port, timeout=3)
            try:
                connection.request('POST', '/v1/internal/field/refill', json.dumps({'command_id': 'stable'}),
                                   {'Content-Type': 'application/json'})
                result.append(connection.getresponse().status)
            except http.client.RemoteDisconnected:
                result.append('response_lost')
            finally:
                connection.close()
                done.set()
        client = threading.Thread(target=request)
        client.start()
        try:
            self.assertTrue(gate.reached.wait(2))
            self.assertFalse(done.is_set(), 'Response escaped the fault gate')
            self.assertEqual(len(received), int(phase == 'after'))
            self.assertEqual(gate.payload['command_id'], 'stable')
            if phase == 'after':
                self.assertEqual(gate.status, 200)
                self.assertEqual(gate.response, {'committed': True})
            gate.release.set()
            self.assertTrue(done.wait(2))
            self.assertEqual(result, ['response_lost'])
        finally:
            gate.close()
            upstream.shutdown()
            upstream.server_close()
            client.join(4)
            worker.join(4)

    def test_before_does_not_forward(self): self.exercise('before')
    def test_after_commits_but_never_returns_response(self): self.exercise('after')
