"""Internal HTTP API. Run a SINGLE process to preserve the global Overpass queue."""
import argparse
import hmac
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import threading
from .grid import Block
from .network import Overpass, Deferred
from .pipeline import Jobs, Pipeline
from .store import Store, canonical


class InstanceLock:
    def __init__(self, path):
        self.file = open(path, 'a+b')
        try:
            if os.fstat(self.file.fileno()).st_size == 0:
                self.file.write(b'0')
                self.file.flush()
            self.file.seek(0)
            if os.name == 'nt':
                import msvcrt
                msvcrt.locking(self.file.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(self.file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            self.file.close()
            raise RuntimeError('Another world-data process owns this data directory')

    def close(self):
        self.file.close()


def handler_for(jobs, token):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def reply(self, status, data):
            body = canonical(data)
            self.send_response(status)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            self.dispatch(False)

        def do_POST(self):
            self.dispatch(True)

        def dispatch(self, post):
            # Deployment token belongs to the master/block servers, never to public game clients.
            if not hmac.compare_digest(self.headers.get('Authorization', ''), 'Bearer ' + token):
                self.close_connection = True
                self.reply(401, {'error': 'Unauthorized'})
                return
            try:
                if self.path == '/health' and not post:
                    self.reply(200, {'status': 'ok', 'schema_version': 1})
                    return
                if post and self.path == '/v1/blocks':
                    length = int(self.headers.get('Content-Length', '0'))
                    if not 0 < length <= 1024 or self.headers.get('Transfer-Encoding'):
                        raise ValueError('Expected a JSON body of at most 1024 bytes')
                    data = json.loads(self.rfile.read(length))
                    block = Block.at(data['longitude'], data['latitude'])
                    self.reply(202, jobs.submit(block))
                    return
                water_match = re.fullmatch(r'/v1/water/([a-f0-9]{64})', self.path)
                if not post and water_match:
                    result = jobs.pipeline.store.get_water(water_match[1])
                    self.reply(200 if result else 404, result or {'error': 'Unknown water revision'})
                    return
                match = re.fullmatch(r'/v1/blocks/grid-v1/(\d{1,4})/(\d{1,4})(/snapshot)?', self.path)
                if not post and match:
                    block = Block(int(match[1]), int(match[2]))
                    if match[3]:
                        result = jobs.pipeline.store.get(block.id)
                        self.reply(200 if result else 404, result or {'error': 'No locked snapshot'})
                    else:
                        self.reply(200, jobs.status(block))
                    return
                self.reply(404, {'error': 'Unknown endpoint'})
            except Deferred as error:
                self.reply(503, {'error': str(error)})
            except (ValueError, KeyError, TypeError, ArithmeticError) as error:
                self.close_connection = True
                self.reply(400, {'error': str(error)})
            except Exception:
                self.reply(500, {'error': 'Internal data service error; snapshot not replaced'})

        def setup(self):
            super().setup()
            self.connection.settimeout(10)

        def log_message(self, fmt, *args):
            # Never log Authorization headers or POST payloads.
            print('world-data:', fmt % args)
    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--data-dir', default='.cache/world-data')
    parser.add_argument('--world-port', type=int, default=8766,
                        help='Loopback world-view gateway port (0 disables it)')
    args = parser.parse_args()
    token = os.environ.get('BSC_WORLD_TOKEN', '')
    user_agent = os.environ.get('BSC_WORLD_USER_AGENT', '')
    if len(token) < 24 or not user_agent.startswith('BlueStarChronicles/'):
        parser.error('Set BSC_WORLD_TOKEN (24+ characters) and BSC_WORLD_USER_AGENT=BlueStarChronicles/0.1 (contact URL/email)')
    directory = Path(args.data_dir)
    directory.mkdir(parents=True, exist_ok=True)
    instance = InstanceLock(directory / 'service.lock')
    store = Store(directory / 'world.sqlite3')
    jobs = Jobs(Pipeline(store, Overpass(store, user_agent), user_agent))
    server = ThreadingHTTPServer((args.host, args.port), handler_for(jobs, token))
    gateway = None
    gateway_thread = None
    if args.world_port:
        from .world_view import WorldEntries, handler_for as world_handler
        gateway = ThreadingHTTPServer(('127.0.0.1', args.world_port), world_handler(WorldEntries(jobs)))
        gateway_thread = threading.Thread(target=gateway.serve_forever, daemon=True)
        gateway_thread.start()
        print(f'World-view gateway listening on 127.0.0.1:{args.world_port}')
    print(f'World data internal API listening on {args.host}:{args.port}')
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        if gateway is not None:
            gateway.shutdown()
            gateway.server_close()
            gateway_thread.join()
        jobs.close()
        instance.close()


if __name__ == '__main__':
    main()
