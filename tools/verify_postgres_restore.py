"""Verify PostgreSQL backup/restore bytes and constraints in isolated databases."""
import argparse
import hashlib
import json
import secrets
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--container', default='bsc-postgres-dev')
    parser.add_argument('--user', default='bsc')
    args = parser.parse_args()
    source = 'verify_' + secrets.token_hex(6)
    target = source + '_restore'

    def pg(command, *flags, data=None):
        return subprocess.run(['docker', 'exec', '-i', args.container, command, '-U', args.user, *flags],
                              input=data, capture_output=True, check=True).stdout

    payload = json.dumps({'schema': 1, 'inventory': {'scrap': 7}, 'label': '测试', 'ratio': 1.0},
                         sort_keys=True, separators=(',', ':'), ensure_ascii=True)
    digest = hashlib.sha256(payload.encode()).hexdigest()
    try:
        pg('createdb', source)
        pg('createdb', target)
        sql = f"""CREATE TABLE saves(id text primary key, payload text not null, digest text not null);
INSERT INTO saves VALUES ('player', '{payload}', '{digest}');
CREATE TABLE receipts(id text primary key, request_hash text not null);
INSERT INTO receipts VALUES ('request', '{digest}');"""
        pg('psql', '-v', 'ON_ERROR_STOP=1', '-d', source, data=sql.encode())
        archive = pg('pg_dump', '-Fc', '--no-owner', '--no-privileges', source)
        pg('pg_restore', '--exit-on-error', '--no-owner', '-d', target, data=archive)
        restored = pg('psql', '-At', '-d', target, '-c', "SELECT payload FROM saves WHERE id='player'").decode().strip()
        if restored != payload or hashlib.sha256(restored.encode()).hexdigest() != digest:
            raise AssertionError('restored canonical bytes changed')
        count = pg('psql', '-At', '-d', target, '-c', 'SELECT count(*) FROM receipts').decode().strip()
        if count != '1':
            raise AssertionError('receipt lost')
        collision = subprocess.run(['docker', 'exec', args.container, 'psql', '-U', args.user,
                                    '-v', 'ON_ERROR_STOP=1', '-d', target, '-c',
                                    "INSERT INTO receipts VALUES ('request','different')"], capture_output=True)
        if collision.returncode == 0:
            raise AssertionError('restored uniqueness constraint lost')
        print('POSTGRES_RESTORE_PASS: canonical bytes, digest, receipts, unique constraints')
    finally:
        for database in [target, source]:
            pg('dropdb', '--if-exists', database)


if __name__ == '__main__':
    main()
