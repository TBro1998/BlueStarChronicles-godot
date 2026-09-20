"""Restricted single-block Docker scheduler. Only a provisioned spec can be run."""
import http.client
import json
import os
import secrets
import socket
import sqlite3
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote


class SchedulerError(Exception):
    def __init__(self, code, status=409):
        self.code, self.status = code, status


class DockerConnection(http.client.HTTPConnection):
    def __init__(self): super().__init__('localhost', timeout=5)
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect('/var/run/docker.sock')


class Docker:
    def call(self, method, path, body=None):
        connection = DockerConnection()
        try:
            connection.request(method, '/v1.45' + path, json.dumps(body) if body is not None else None,
                               {'Content-Type': 'application/json'})
            response = connection.getresponse()
            data = response.read()
            if response.status == 404: return None
            if response.status >= 400: raise SchedulerError('docker_operation_failed', 503)
            return json.loads(data) if data else {}
        finally: connection.close()


class Scheduler:
    def __init__(self, config, docker=None, clock=time.time):
        self.config, self.docker, self.clock = config, docker or Docker(), clock
        self.lock = threading.Lock()
        self.db = sqlite3.connect(config['database'], check_same_thread=False, isolation_level=None)
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('CREATE TABLE IF NOT EXISTS job (id INTEGER PRIMARY KEY CHECK(id=1), payload TEXT NOT NULL)')

    def save(self, job):
        self.db.execute('INSERT OR REPLACE INTO job VALUES(1,?)', (json.dumps(job),))

    def inspect(self, job):
        container = self.docker.call('GET', '/containers/' + quote(self.config['name']) + '/json')
        if container:
            labels = container['Config'].get('Labels') or {}
            if labels.get('bsc.scheduler') != self.config['owner'] or labels.get('bsc.allocation') != job['allocation']:
                raise SchedulerError('container_ownership_conflict')
            if container['Image'] != self.config['spec']['Image']:
                raise SchedulerError('container_image_conflict')
        return container

    def suspend(self, block, allocation):
        if block != self.config['block_id']: raise SchedulerError('block_not_supported', 404)
        with self.lock:
            row = self.db.execute('SELECT payload FROM job WHERE id=1').fetchone()
            job = json.loads(row[0]) if row else None
            if not job or job['allocation'] != allocation:
                raise SchedulerError('allocation_mismatch')
            container = self.inspect(job)
            if job['state'] == 'failed': raise SchedulerError('block_start_failed')
            job['state'] = 'sleeping'
            self.save(job) # Reconciliation must finish this stop even if the caller disappears.
            self.stop_sleeping(container)
            return self.public(job, container)

    def stop_sleeping(self, container):
        if container and (container['State'].get('Running') or container['State'].get('Restarting')):
            self.docker.call('POST', '/containers/' + container['Id'] + '/stop?t=3')

    def status(self, block, ensure=False):
        if block != self.config['block_id']: raise SchedulerError('block_not_supported', 404)
        with self.lock:
            row = self.db.execute('SELECT payload FROM job WHERE id=1').fetchone()
            job = json.loads(row[0]) if row else None
            if not job:
                if not ensure: return {'state': 'sleeping', 'block_id': block}
                job = {'allocation': secrets.token_hex(16), 'started': self.clock(), 'state': 'starting'}
                self.save(job) # Persist intent BEFORE Docker mutation, so timeout/restart can reconcile.
            container = self.inspect(job)
            if job['state'] == 'sleeping':
                self.stop_sleeping(container)
                if not ensure: return self.public(job, container)
                # A new allocation fences delayed sleep requests from the retired process.
                if container:
                    self.docker.call('DELETE', '/containers/' + container['Id'])
                job = {'allocation': secrets.token_hex(16), 'started': self.clock(), 'state': 'starting'}
                self.save(job)
                container = None
            if job['state'] == 'failed':
                if container and (container['State'].get('Running') or container['State'].get('Restarting')):
                    self.docker.call('POST', '/containers/' + container['Id'] + '/stop?t=3')
                return self.public(job, container)
            if container is None and not ensure: return {'state': 'missing', 'block_id': block, 'allocation': job['allocation']}
            if container is None:
                if job['state'] == 'ready':
                    job = {'allocation': secrets.token_hex(16), 'started': self.clock(), 'state': 'starting'}
                    self.save(job)
                spec = json.loads(json.dumps(self.config['spec']))
                spec['Labels'] = {'bsc.scheduler': self.config['owner'], 'bsc.allocation': job['allocation']}
                spec['Env'] = spec.get('Env', []) + ['BSC_ALLOCATION=' + job['allocation']]
                self.docker.call('POST', '/containers/create?name=' + quote(self.config['name']), spec)
                container = self.inspect(job)
                if not container: raise SchedulerError('container_create_pending', 503)
            state = container['State']
            if container.get('RestartCount', 0) >= 5 or (job['state'] == 'starting' and self.clock() - job['started'] > 120):
                job['state'] = 'failed'
                self.save(job)
                self.docker.call('POST', '/containers/' + container['Id'] + '/stop?t=3')
                return self.public(job, container)
            if state.get('Running') and state.get('Health', {}).get('Status') == 'healthy':
                job['state'] = 'ready'
                self.save(job)
            elif not state.get('Running') and not state.get('Restarting') and ensure:
                # Explicit ensure is authorized to wake a manually stopped fixed block.
                job['state'], job['started'] = 'starting', self.clock()
                self.save(job)
                self.docker.call('POST', '/containers/' + container['Id'] + '/start')
            return self.public(job, container)

    def public(self, job, container):
        state = job['state']
        if state not in ('failed', 'sleeping') and container:
            status = container['State']
            state = 'ready' if status.get('Running') and status.get('Health', {}).get('Status') == 'healthy' else 'starting'
        return {'block_id': self.config['block_id'], 'state': state, 'allocation': job['allocation'],
                'container_id': container['Id'] if container else None}


def handler_for(service):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_): pass
        def do_GET(self):
            self.reply(200 if self.path == '/health' else 404, {'service': 'restricted-block-scheduler'})
        def do_POST(self):
            try:
                if not secrets.compare_digest(self.headers.get('Authorization', ''), 'Bearer ' + service.config['token']):
                    raise SchedulerError('scheduler_credentials_required', 403)
                if self.path not in ['/ensure', '/status', '/sleep']: raise SchedulerError('not_found', 404)
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 1024 or self.headers.get('Transfer-Encoding'): raise ValueError()
                data = json.loads(self.rfile.read(size))
                fields = {'block_id', 'allocation'} if self.path == '/sleep' else {'block_id'}
                if not isinstance(data, dict) or set(data) != fields: raise ValueError()
                result = service.suspend(data['block_id'], data['allocation']) if self.path == '/sleep' else service.status(data['block_id'], self.path == '/ensure')
                self.reply(200, result)
            except SchedulerError as exc: self.reply(exc.status, {'error': exc.code})
            except (ValueError, TypeError): self.reply(400, {'error': 'invalid_body'})
            except Exception: self.reply(503, {'error': 'scheduler_unavailable'})
        def setup(self):
            super().setup()
            self.connection.settimeout(8)
        def reply(self, status, data):
            body = json.dumps(data).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            try: self.wfile.write(body)
            except OSError: pass
    return Handler


def main():
    with open('/run/secrets/scheduler_config') as stream: config = json.load(stream)
    if config.get('multi_block'):
        from .multi import MultiScheduler
        service = MultiScheduler(config)
    else:
        service = Scheduler(config)
    # Reconcile existing intent without waking a never-requested block.
    def monitor():
        while True:
            try:
                if hasattr(service, 'reconcile'): service.reconcile()
                else: service.status(config['block_id'])
            except Exception: pass
            time.sleep(3)
    threading.Thread(target=monitor, daemon=True).start()
    ThreadingHTTPServer(('0.0.0.0', 8770), handler_for(service)).serve_forever()


if __name__ == '__main__':
    # Compatibility CLI only; Python Scheduler remains a migration test oracle.
    import argparse
    import subprocess
    from tools.go_backend import command
    parser = argparse.ArgumentParser()
    parser.add_argument('--config', default='/run/secrets/scheduler_config')
    args = parser.parse_args()
    raise SystemExit(subprocess.call(command('scheduler', args.config)))
