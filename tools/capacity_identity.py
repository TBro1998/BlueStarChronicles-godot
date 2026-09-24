"""Disposable identity service for capacity diagnostics; never uses existing users."""
from contextlib import contextmanager
import secrets
import subprocess
import time
import urllib.request
from tools.verify_field_authority import port


@contextmanager
def isolated_identity(docker):
    name = 'bsc-capacity-identity-' + secrets.token_hex(6)
    pg, identity = name + '-pg', name + '-nakama'
    http_port = port()
    password = secrets.token_hex(24)
    network_created = False
    created = []
    try:
        docker('network', 'create', name)
        network_created = True
        docker('create', '--name', pg, '--network', name, '--network-alias', 'postgres',
               '--tmpfs', '/var/lib/postgresql', '-e', 'POSTGRES_DB=nakama',
               '-e', 'POSTGRES_PASSWORD=' + password, 'postgres:18.6-alpine')
        created.append(pg)
        docker('start', pg)
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            result = subprocess.run(['docker', 'exec', pg, 'pg_isready', '-U', 'postgres', '-d', 'nakama'], capture_output=True)
            if result.returncode == 0:
                break
            time.sleep(.5)
        else:
            raise TimeoutError('isolated capacity identity database startup')
        address = 'postgres:' + password + '@postgres:5432/nakama'
        docker('create', '--name', identity, '--network', name, '--network-alias', 'nakama',
               '-p', f'127.0.0.1:{http_port}:7350', '--entrypoint', '/bin/sh', 'heroiclabs/nakama:3.41.0', '-ec',
               f'/nakama/nakama migrate up --database.address {address} && exec /nakama/nakama --name capacity --database.address {address} --session.token_expiry_sec 7200')
        created.append(identity)
        docker('start', identity)
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            try:
                with urllib.request.urlopen(f'http://127.0.0.1:{http_port}/healthcheck', timeout=2):
                    break
            except OSError:
                time.sleep(.5)
        else:
            raise TimeoutError('isolated capacity identity startup')
        yield {'network': name, 'port': http_port}
    finally:
        for container in reversed(created):
            subprocess.run(['docker', 'rm', '-f', '-v', container], capture_output=True, timeout=60)
        if network_created:
            subprocess.run(['docker', 'network', 'rm', name], capture_output=True, timeout=60)
