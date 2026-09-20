"""Minimal authoritative admission service. Nakama validates identities; ENet carries gameplay."""
from __future__ import annotations
import hashlib
import json
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class AdmissionError(Exception):
    def __init__(self, status, code):
        self.status, self.code = status, code
        super().__init__(code)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), allow_nan=False)


class Admissions:
    def __init__(self, config, identity=None, clock=time.time):
        self.config = config
        self.identity = identity or self.nakama_identity
        self.clock = clock
        self.lock = threading.Lock()
        self.db = sqlite3.connect(config['database'], check_same_thread=False, isolation_level=None)
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('PRAGMA synchronous=FULL')
        self.db.executescript('''
            CREATE TABLE IF NOT EXISTS checkpoints (
                block TEXT PRIMARY KEY, revision INTEGER NOT NULL, world TEXT NOT NULL,
                payload TEXT NOT NULL, digest TEXT NOT NULL, saved_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS deployment (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1), payload TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS tickets (
                digest TEXT PRIMARY KEY, player TEXT NOT NULL, generation TEXT NOT NULL,
                world TEXT NOT NULL, expires REAL NOT NULL, consumed INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS admitted (
                generation TEXT NOT NULL, player TEXT NOT NULL, peer INTEGER NOT NULL,
                PRIMARY KEY(generation, player), UNIQUE(generation, peer));
        ''')
        ticket_columns = {row[1] for row in self.db.execute('PRAGMA table_info(tickets)')}
        if 'target_epoch' not in ticket_columns:
            self.db.execute('ALTER TABLE tickets ADD COLUMN target_epoch INTEGER NOT NULL DEFAULT 1')
        columns = {row[1] for row in self.db.execute('PRAGMA table_info(admitted)')}
        if 'epoch' not in columns:
            self.db.execute('ALTER TABLE admitted ADD COLUMN epoch INTEGER NOT NULL DEFAULT 1')
        if 'active' not in columns:
            self.db.execute('ALTER TABLE admitted ADD COLUMN active INTEGER NOT NULL DEFAULT 1')
        # Persist the original lease, never extend it merely because HTTP restarted.

    @property
    def route(self):
        row = self.db.execute('SELECT payload FROM deployment WHERE singleton=1').fetchone()
        return json.loads(row[0]) if row else None

    @route.setter
    def route(self, value):
        self.db.execute('INSERT OR REPLACE INTO deployment(singleton,payload) VALUES(1,?)',
                        (canonical(value),))

    def close(self):
        self.db.close()

    def nakama_identity(self, token):
        if not isinstance(token, str) or not 1 <= len(token) <= 8192:
            raise AdmissionError(401, 'identity_required')
        request = urllib.request.Request(self.config['nakama_url'].rstrip('/') + '/v2/account',
                                         headers={'Authorization': 'Bearer ' + token})
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                account = json.load(response)
            player = account['user']['id']
            if not isinstance(player, str) or not player:
                raise ValueError('invalid account')
            return player
        except urllib.error.HTTPError as exc:
            raise AdmissionError(401 if exc.code in (401, 403) else 503, 'identity_rejected') from exc
        except (OSError, ValueError, KeyError, TypeError) as exc:
            raise AdmissionError(503, 'identity_unavailable') from exc

    def require_server(self, secret):
        if not isinstance(secret, str) or not secrets.compare_digest(secret, self.config['server_secret']):
            raise AdmissionError(403, 'server_credentials_required')

    def scheduler_status(self, ensure=False):
        settings = self.config.get('scheduler')
        if not settings: return None
        request = urllib.request.Request('http://scheduler:8770/' + ('ensure' if ensure else 'status'),
            data=canonical({'block_id': self.config['block_id']}).encode(),
            headers={'Content-Type': 'application/json', 'Authorization': 'Bearer ' + settings['token']})
        try:
            with urllib.request.urlopen(request, timeout=6) as response: result = json.load(response)
            if result.get('state') == 'failed': raise AdmissionError(503, 'block_start_failed')
            return result
        except (OSError, ValueError, KeyError) as exc:
            raise AdmissionError(503, 'scheduler_unavailable') from exc

    def reconcile_sleep(self):
        with self.lock:
            route = self.route
            settings = self.config.get('scheduler')
            if not settings or not route or not route.get('sleeping'): return
            allocation = route['allocation']
        # Never hold the admission lock over a Docker stop. A concurrent wake uses a new allocation.
        request = urllib.request.Request('http://scheduler:8770/sleep',
            data=canonical({'block_id': self.config['block_id'], 'allocation': allocation}).encode(),
            headers={'Content-Type': 'application/json', 'Authorization': 'Bearer ' + settings['token']})
        with urllib.request.urlopen(request, timeout=6) as response:
            json.load(response)

    def block_status(self, data, session):
        self.identity(session)
        if data.get('block_id') != self.config['block_id']: raise AdmissionError(404, 'block_not_supported')
        state = self.scheduler_status() or {'state': 'sleeping'}
        with self.lock:
            route = self.route
            ready = route and route['ready'] and route['lease_until'] > self.clock()
            if self.config.get('scheduler'):
                ready = ready and route.get('allocation') == state.get('allocation') and state['state'] == 'ready'
            return {'block_id': self.config['block_id'], 'state': 'ready' if ready else ('starting' if state['state'] == 'ready' else state['state']),
                    'generation': route['generation'] if ready else None}

    def register(self, data, secret):
        self.require_server(secret)
        world = data.get('world')
        if not isinstance(world, dict) or world.get('block_id') != self.config['block_id']:
            raise AdmissionError(400, 'invalid_world')
        for name in ('snapshot', 'water', 'heightfield', 'collision'):
            value = world.get(name)
            if not isinstance(value, str) or len(value) != 64 or any(c not in '0123456789abcdef' for c in value):
                raise AdmissionError(400, 'invalid_revision')
        if world.get('protocol') != 'block-net-v1' or not isinstance(world.get('engine'), str):
            raise AdmissionError(400, 'invalid_protocol')
        scheduled = self.scheduler_status() if self.config.get('scheduler') else None
        if scheduled is not None and (data.get('allocation') != scheduled.get('allocation') or not scheduled.get('container_id')):
            raise AdmissionError(409, 'deployment_not_authorized')
        if scheduled is not None and (not isinstance(data.get('boot_id'), str) or len(data['boot_id']) != 32):
            raise AdmissionError(400, 'invalid_boot_id')
        with self.lock:
            previous = self.route
            if scheduled is not None and previous and previous.get('sleeping') and previous.get('allocation') == data['allocation']:
                raise AdmissionError(409, 'world_not_ready')
            if scheduled is not None and previous and previous['lease_until'] > self.clock():
                if previous.get('allocation') == data['allocation'] and previous.get('boot_id') == data['boot_id']:
                    previous['lease_until'] = self.clock() + 20
                    previous['ready'] = data.get('ready') is True
                    self.route = previous
                    return {k: v for k, v in previous.items() if k != 'lease_until'}
                raise AdmissionError(409, 'world_not_ready')
            self.route = {'generation': secrets.token_hex(16), 'world': world,
                          'allocation': data.get('allocation'), 'boot_id': data.get('boot_id'),
                          'host': self.config['game_host'], 'port': self.config['game_port'],
                          'idle_sleep_seconds': max(10, min(3600, int(self.config.get('idle_sleep_seconds', 60)))) if scheduled else 0,
                          'lease_until': self.clock() + 20, 'ready': data.get('ready') is True}
            return {k: v for k, v in self.route.items() if k != 'lease_until'}

    def heartbeat(self, data, secret):
        self.require_server(secret)
        with self.lock:
            route = self.route
            if not route or data.get('generation') != route['generation']:
                raise AdmissionError(409, 'generation_mismatch')
            if route['lease_until'] <= self.clock():
                raise AdmissionError(409, 'lease_expired')
            route['lease_until'] = self.clock() + 20
            route['ready'] = data.get('ready') is True
            self.route = route
            return {'ok': True}

    def live_route(self):
        if not self.route or not self.route['ready'] or self.route['lease_until'] <= self.clock():
            raise AdmissionError(409, 'world_not_ready')
        return self.route

    def issue(self, data, session):
        player = self.identity(session)  # Never accept a caller-supplied player ID.
        if data.get('block_id') != self.config['block_id']: raise AdmissionError(409, 'block_mismatch')
        scheduled = self.scheduler_status(ensure=True)
        if scheduled is not None and scheduled['state'] != 'ready':
            raise AdmissionError(409, 'world_not_ready')
        with self.lock:
            route = self.live_route()
            if scheduled is not None and route.get('allocation') != scheduled.get('allocation'):
                raise AdmissionError(409, 'world_not_ready')
            if data.get('block_id') != route['world']['block_id']:
                raise AdmissionError(409, 'block_mismatch')
            if data.get('world') != route['world']:
                raise AdmissionError(409, 'world_mismatch')
            ticket = secrets.token_urlsafe(32)
            expires = self.clock() + self.config.get('ticket_ttl', 45)
            self.db.execute('DELETE FROM tickets WHERE expires < ?', (self.clock() - 60,))
            previous = self.db.execute('SELECT epoch FROM admitted WHERE generation=? AND player=?', (route['generation'], player)).fetchone()
            target_epoch = previous[0] + 1 if previous else 1
            self.db.execute('INSERT INTO tickets(digest,player,generation,world,expires,target_epoch) VALUES(?,?,?,?,?,?)',
                            (hashlib.sha256(ticket.encode()).hexdigest(), player, route['generation'], canonical(route['world']), expires, target_epoch))
            return {'ticket': ticket, 'expires': expires, 'generation': route['generation'],
                    'world': route['world'], 'host': route['host'], 'port': route['port']}

    def redeem(self, data, secret):
        self.require_server(secret)
        token, peer = data.get('ticket'), data.get('peer')
        if not isinstance(token, str) or not 20 <= len(token) <= 256 or type(peer) is not int or peer <= 1:
            raise AdmissionError(400, 'invalid_redemption')
        with self.lock:
            route = self.live_route()
            if data.get('ready') is not True:
                raise AdmissionError(409, 'collision_not_ready')
            if data.get('generation') != route['generation']:
                raise AdmissionError(409, 'generation_mismatch')
            if data.get('world') != route['world']:
                raise AdmissionError(409, 'world_mismatch')
            digest = hashlib.sha256(token.encode()).hexdigest()
            row = self.db.execute('SELECT player,generation,world,expires,consumed,target_epoch FROM tickets WHERE digest=?', (digest,)).fetchone()
            if not row or row[3] <= self.clock():
                raise AdmissionError(401, 'ticket_invalid_or_expired')
            if row[4]:
                raise AdmissionError(409, 'ticket_replayed')
            if row[1] != route['generation'] or row[2] != canonical(route['world']):
                raise AdmissionError(409, 'ticket_binding_mismatch')
            self.db.execute('BEGIN IMMEDIATE')
            try:
                previous = self.db.execute('SELECT peer,epoch,active FROM admitted WHERE generation=? AND player=?', (route['generation'], row[0])).fetchone()
                if previous and previous[2]:
                    raise AdmissionError(409, 'identity_or_peer_already_admitted')
                count = self.db.execute('SELECT COUNT(*) FROM admitted WHERE generation=? AND active=1', (route['generation'],)).fetchone()[0]
                if count >= self.config.get('capacity', 2):
                    raise AdmissionError(409, 'block_full')
                epoch = previous[1] + 1 if previous else 1
                if row[5] != epoch:
                    raise AdmissionError(409, 'ticket_session_stale')
                if previous:
                    self.db.execute('UPDATE admitted SET peer=?,epoch=?,active=1 WHERE generation=? AND player=?', (peer, epoch, route['generation'], row[0]))
                else:
                    self.db.execute('INSERT INTO admitted(generation,player,peer,epoch,active) VALUES(?,?,?,?,1)', (route['generation'], row[0], peer, epoch))
                self.db.execute('UPDATE tickets SET consumed=1 WHERE digest=? AND consumed=0', (digest,))
                self.db.execute('COMMIT')
            except Exception as exc:
                self.db.execute('ROLLBACK')
                if isinstance(exc, sqlite3.IntegrityError):
                    raise AdmissionError(409, 'identity_or_peer_already_admitted') from exc
                raise
            return {'player_id': row[0], 'peer': peer, 'epoch': epoch, 'generation': route['generation'], 'world': route['world']}

    def release(self, data, secret):
        self.require_server(secret)
        if type(data.get('peer')) is not int or type(data.get('epoch')) is not int or not isinstance(data.get('player_id'), str):
            raise AdmissionError(400, 'invalid_release')
        with self.lock:
            route = self.live_route()
            if data.get('generation') != route['generation']:
                raise AdmissionError(409, 'generation_mismatch')
            # Compare-and-release: a delayed old disconnect cannot evict the new session.
            row = self.db.execute('SELECT peer,epoch FROM admitted WHERE generation=? AND player=?',
                                  (route['generation'], data.get('player_id'))).fetchone()
            if not row or row != (data.get('peer'), data.get('epoch')):
                raise AdmissionError(409, 'stale_session')
            self.db.execute('UPDATE admitted SET active=0 WHERE generation=? AND player=? AND peer=? AND epoch=?',
                            (route['generation'], data['player_id'], data['peer'], data['epoch']))
            return {'released': True, 'epoch': row[1]}


def handler_for(service):
    root = service
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.reply(200, {'service': 'block-admission-v1'}) if self.path == '/health' else self.reply(404, {'error': 'not_found'})

        def do_POST(self):
            service = root
            try:
                length = int(self.headers.get('Content-Length', '0'))
                if not 0 < length <= (65536 if '/v1/internal/checkpoint/' in self.path else 16384) or self.headers.get('Transfer-Encoding'):
                    raise AdmissionError(400, 'invalid_body')
                data = json.loads(self.rfile.read(length))
                if not isinstance(data, dict):
                    raise AdmissionError(400, 'invalid_body')
                auth = self.headers.get('Authorization', '')
                token = auth[7:] if auth.startswith('Bearer ') else ''
                if hasattr(root, 'resolve'):
                    if self.path in ['/v1/worlds/prepare', '/v1/worlds/data']:
                        self.reply(200, root.world(data, token, self.path.endswith('/data')))
                        return
                    service, self.path = root.resolve(self.path)
                if self.path in ['/v1/domain/read', '/v1/domain/command'] and hasattr(service, 'domain_request'):
                    result = service.domain_request(data, token, self.path.endswith('/command'))
                elif self.path == '/v1/admissions':
                    result = service.issue(data, token)
                elif self.path == '/v1/blocks/status':
                    result = service.block_status(data, token)
                elif self.path in ['/v1/internal/checkpoint/load', '/v1/internal/checkpoint/save', '/v1/internal/checkpoint/sleep']:
                    from .checkpoints import checkpoint
                    result = checkpoint(service, data, token, not self.path.endswith('/load'), self.path.endswith('/sleep'))
                elif self.path.startswith('/v1/internal/field/') and hasattr(service, 'journal'):
                    from .field import field_request
                    result = field_request(service, data, token, self.path.rsplit('/', 1)[-1])
                elif self.path == '/v1/internal/register':
                    result = service.register(data, token)
                elif self.path == '/v1/internal/heartbeat':
                    result = service.heartbeat(data, token)
                elif self.path == '/v1/internal/release':
                    result = service.release(data, token)
                elif self.path == '/v1/internal/redeem':
                    result = service.redeem(data, token)
                else:
                    raise AdmissionError(404, 'not_found')
                self.reply(200, result)
            except AdmissionError as exc:
                self.reply(exc.status, {'error': exc.code})
            except (ValueError, TypeError, UnicodeError):
                self.reply(400, {'error': 'invalid_body'})
            except Exception:
                self.reply(500, {'error': 'internal_error'})

        def reply(self, status, data):
            body = canonical(data).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            try:
                self.wfile.write(body)
            except OSError:
                pass

        def setup(self):
            super().setup()
            self.connection.settimeout(8)

        def log_message(self, *_args):
            pass  # Never log bearer sessions or tickets.
    return Handler


def validate_deployment(config):
    host = config.get('host', '127.0.0.1')
    if config.get('deployment') == 'docker-private':
        if host != '0.0.0.0' or config.get('nakama_url') != 'http://nakama:7350':
            raise ValueError('Docker private deployment requires the fixed internal listener and identity service')
        # Compose publishes only to host loopback; public HTTP is not supported.
        if config.get('game_host') != '127.0.0.1':
            raise ValueError('Docker milestone only advertises host loopback UDP')
    elif host != '127.0.0.1':
        raise ValueError('This milestone only permits loopback HTTP. Deploy TLS before remote use.')
    if len(config.get('server_secret', '')) < 32:
        raise ValueError('Provision a random server-only secret of at least 32 characters')
    return host


def serve(config):
    host = validate_deployment(config)
    if config.get('multi_block'):
        from .multi import MultiAdmissions
        service = MultiAdmissions(config)
    else:
        service = Admissions(config)
    server = ThreadingHTTPServer((host, config['port']), handler_for(service))
    stopping = threading.Event()
    def monitor():
        while not stopping.is_set():
            try: service.reconcile_sleep()
            except Exception: pass # Durable retirement remains pending; retry after restart/outage.
            stopping.wait(3)
    worker = threading.Thread(target=monitor, daemon=True)
    worker.start()
    try:
        server.serve_forever()
    finally:
        stopping.set()
        worker.join(timeout=8)
        server.server_close()
        service.close()
