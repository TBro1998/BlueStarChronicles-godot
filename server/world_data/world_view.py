"""Local world-view gateway; shares the internal acquisition queue, never its token.

This is a development world viewer, not multiplayer admission. Bind to loopback;
production deployment must place identity/admission checks in front of it.
"""
import json
import re
import threading
import time
from http.server import BaseHTTPRequestHandler

from .grid import Block
from .network import Deferred, transient_network_error
from .store import canonical
from .static_water import VERSION as STATIC_VERSION


class WorldEntries:
    def __init__(self, jobs):
        self.jobs = jobs
        self.lock = threading.Lock()
        self.entries = {}

    def submit(self, block):
        block.validate_coverage()
        with self.lock:
            previous = self.entries.get(block.id, {})
            if previous.get('state') in ('preparing', 'ready', 'failed'):
                return self._status(block, previous)
            if previous.get('state') == 'deferred' and previous.get('retry_at', 0) > time.time():
                return self._status(block, previous)
            acquisition = self.jobs.submit(block)
            if acquisition['state'] in ('failed', 'deferred'):
                self.entries[block.id] = dict(acquisition)
                return acquisition
            self.entries[block.id] = {'state': 'preparing', 'started_at': time.monotonic()}
            # Same executor as Jobs: one upstream queue and no racing water anchors.
            self.jobs.worker.submit(self._prepare, block)
            return self._status(block, self.entries[block.id])

    def _prepare(self, block):
        try:
            store = self.jobs.pipeline.store
            base = store.get(block.id)
            if base is None:
                acquisition = self.jobs.status(block)
                if acquisition.get('state') in ('failed', 'deferred'):
                    # The acquisition task runs before us on the same executor.
                    # Preserve its cooldown/category instead of freezing a transient
                    # raster timeout as a permanent world preparation failure.
                    with self.lock:
                        self.entries[block.id] = dict(acquisition)
                    return
                raise ValueError(acquisition.get('error', 'Geographic snapshot is not ready'))
            issues = base['snapshot'].get('generation_issues', [])
            water = None
            water_started = time.monotonic()
            if issues == ['water_solver_not_implemented']:
                water = store.water_solution_for(block.id, base['revision'])
                # A stored result from an older static solver is superseded, never served.
                if water is not None and water['solution'].get('solver_version') != STATIC_VERSION:
                    water = None
                if water is None:
                    water = self.jobs.pipeline.solve_water(block, mode='game-static')
                if not water['solution'].get('ready') or water['solution'].get('issues'):
                    raise ValueError('Water preparation incomplete: ' + json.dumps(water['solution'].get('issues', []), ensure_ascii=False))
            elif issues:
                raise ValueError('Geographic snapshot has unresolved generation issues')
            # Do not expose internal mutable inventory or credentials to the viewer.
            payload = {'block_id': block.id, 'mode': 'world-view', 'playable_admission': False,
                       'terrain': {'revision': base['revision'], 'snapshot': base['snapshot']},
                       'water': water, 'surroundings': self._surroundings(block)}
            result = {'state': 'ready', 'payload': payload,
                      'water_seconds': round(time.monotonic() - water_started, 3)}
        except Exception as error:
            if isinstance(error, Deferred) or transient_network_error(error):
                result = {'state': 'deferred', 'error': str(error),
                          'retry_at': max(time.time()+60, getattr(error, 'retry_at', 0))}
            else:
                result = {'state': 'failed', 'error': str(error)}
        with self.lock:
            self.entries[block.id] = result

    def _surroundings(self, block):
        """Preview-only ring, or None. Outside the locked snapshot and never a reason to fail a
        world: the client draws the block without it and nothing in play reads it."""
        try:
            return self.jobs.pipeline.surroundings(block)
        except Exception as error:
            print(f'world-view: surroundings for {block.id} unavailable: {error}')
            return None

    def _status(self, block, entry):
        result = {'block_id': block.id}
        result.update({k: v for k, v in entry.items() if k not in ('payload', 'started_at')})
        if entry.get('state') == 'preparing':
            acquisition = self.jobs.status(block)
            if acquisition['state'] != 'data_ready':
                result.update(acquisition)
            else:
                result['phase'] = 'water'
                result['elapsed_seconds'] = max(0.0, round(time.monotonic() - entry.get('started_at', time.monotonic()), 1))
        return result

    def status(self, block):
        with self.lock:
            return self._status(block, self.entries.get(block.id, {'state': 'missing'}))

    def payload(self, block):
        with self.lock:
            return self.entries.get(block.id, {}).get('payload')

    def summary(self, block):
        """Small authority bootstrap data; never send geometry to admission."""
        payload = self.payload(block)
        if payload is None:
            return None
        snapshot = payload['terrain']['snapshot']
        return {'block_id':block.id, 'state':'ready',
                'terrain_revision':payload['terrain']['revision'],
                'resources':{'scrap':int(snapshot['resources']['steel_total']),
                             'grain':10*sum(value == 40 for value in snapshot['landcover']['classes'])}}


def handler_for(entries):
    class Handler(BaseHTTPRequestHandler):
        def reply(self, status, data):
            body = canonical(data)
            self.send_response(status)
            self.send_header('Content-Type', 'application/json; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            self.dispatch(True)

        def do_GET(self):
            self.dispatch(False)

        def dispatch(self, post):
            try:
                if post and self.path == '/v1/worlds':
                    length = int(self.headers.get('Content-Length', '0'))
                    if not 0 < length <= 1024 or self.headers.get('Transfer-Encoding'):
                        raise ValueError('Expected a JSON body of at most 1024 bytes')
                    data = json.loads(self.rfile.read(length))
                    block = Block.at(data['longitude'], data['latitude'])
                    if data.get('block_id') != block.id:
                        raise ValueError('Selected block does not match coordinates')
                    self.reply(202, entries.submit(block))
                    return
                match = re.fullmatch(r'/v1/worlds/grid-v1/(\d{1,4})/(\d{1,4})(/data|/summary)?', self.path)
                if not post and match:
                    block = Block(int(match[1]), int(match[2]))
                    block.validate_coverage()
                    if match[3]:
                        payload = entries.summary(block) if match[3] == '/summary' else entries.payload(block)
                        self.reply(200 if payload else 409, payload or {'error': 'World is not ready'})
                    else:
                        self.reply(200, entries.status(block))
                    return
                self.reply(404, {'error': 'Unknown endpoint'})
            except (BrokenPipeError, ConnectionResetError, TimeoutError):
                # A canceled or stalled streaming client is not a preparation
                # failure. Headers may already be sent: never append a second
                # HTTP response (e.g. 500) to a truncated JSON body.
                return
            except Deferred as error:
                self.reply(503, {'error': str(error)})
            except (ValueError, KeyError, TypeError, ArithmeticError) as error:
                self.reply(400, {'error': str(error)})
            except Exception:
                self.reply(500, {'error': 'World preparation service failed'})

        def setup(self):
            super().setup()
            self.connection.settimeout(10)

        def log_message(self, fmt, *args):
            print('world-view:', fmt % args)
    return Handler
