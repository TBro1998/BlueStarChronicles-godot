"""PostgreSQL connection URL helpers shared by deployment and operator tools."""
from urllib.parse import parse_qs, urlencode, urlsplit, urlunsplit
import re
import os
import hashlib


def local_database(label):
    """Stable isolated namespace for a verification run; never a local DB file."""
    base = os.environ.get('BSC_TEST_DATABASE_URL')
    if not base:
        raise RuntimeError('BSC_TEST_DATABASE_URL is required; start the development PostgreSQL instance')
    scope = 'verify_' + hashlib.sha256(str(label).encode()).hexdigest()[:16]
    return database_scope(base, scope)


def read_only(database):
    import psycopg
    url = urlsplit(database)
    query = parse_qs(url.query)
    schema = query.pop('search_path', ['bsc'])[0]
    if not re.fullmatch(r'[a-z][a-z0-9_]{0,62}', schema):
        raise ValueError('invalid database namespace')
    dsn = urlunsplit(url._replace(query=urlencode(query, doseq=True)))
    return psycopg.connect(dsn, autocommit=True,
                           options=f'-c search_path={schema} -c default_transaction_read_only=on')


def database_scope(database, scope, *, replace=False):
    url = urlsplit(database)
    if url.scheme not in ('postgres', 'postgresql') or not url.hostname or not url.path:
        raise ValueError('database must be a PostgreSQL URL')
    query = parse_qs(url.query)
    base = query.get('search_path', ['bsc'])[0]
    namespace = scope if replace else base + '_' + scope
    if not re.fullmatch(r'[a-z][a-z0-9_]{0,62}', namespace):
        raise ValueError('invalid database namespace')
    query['search_path'] = [namespace]
    return urlunsplit(url._replace(query=urlencode(query, doseq=True)))
