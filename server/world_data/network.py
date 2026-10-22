"""Bounded HTTP and serialized, budgeted Overpass requests."""
from dataclasses import dataclass
from email.utils import parsedate_to_datetime
import json
import http.client
import os
import ssl
import random
import threading
import time
import urllib.error
import urllib.parse
import urllib.request


PROXY_MODE = None


@dataclass
class Response:
    status: int
    headers: dict
    body: bytes


class Deferred(RuntimeError):
    def __init__(self, message, *, retry_at=0):
        super().__init__(message)
        self.retry_at = retry_at


def transient_network_error(error):
    # Certificate/configuration errors need intervention, not endless retries.
    if isinstance(error, urllib.error.HTTPError):
        return error.code in (408, 429, 500, 502, 503, 504)
    reason = error.reason if isinstance(error, urllib.error.URLError) else error
    if isinstance(reason, ssl.SSLCertVerificationError):
        return False
    return isinstance(error, (TimeoutError, ConnectionError, urllib.error.URLError,
                              http.client.IncompleteRead))


class QueryTooLarge(ValueError):
    """Discard partial output; retry only after spatial subdivision."""
    pass


def _opener():
    proxy_mode = PROXY_MODE if PROXY_MODE is not None else os.environ.get('BSC_WORLD_PROXY_MODE', 'system')

    if proxy_mode not in ('system', 'direct'):
        raise ValueError('proxy_mode must be system or direct')
    # Explicit opt-in only. Windows registry proxies can differ from shell/curl settings.
    # Both modes retain urllib's normal TLS certificate and hostname verification.
    return (urllib.request.build_opener(urllib.request.ProxyHandler({}))
            if proxy_mode == 'direct' else urllib.request.build_opener())


def request(url, *, data=None, headers=None, timeout=30, limit=8_000_000):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    opener = _opener()
    try:
        response = opener.open(req, timeout=timeout)
    except urllib.error.HTTPError as error:
        response = error
    with response:
        # Range is essential: never consume a whole COG if the upstream ignores it.
        if headers and 'Range' in headers and response.status != 206:
            if response.status in (408, 429, 500, 502, 503, 504):
                # Preserve retry policy/Retry-After without consuming an unbounded
                # error response or a whole raster from a server ignoring Range.
                return Response(response.status, {k.lower(): v for k, v in response.headers.items()}, b'')
            raise ValueError(f'Range request returned HTTP {response.status}')
        body = response.read(limit + 1)
        if len(body) > limit:
            raise QueryTooLarge('Response exceeds configured size limit')
        return Response(response.status, {k.lower(): v for k, v in response.headers.items()}, body)


def download(url, file, *, headers=None, timeout=30, max_bytes=128_000_000, total_timeout=900):
    """Stream one whole object into `file`.

    Bytes are written only for HTTP 200, so an error body can never reach a cache file.
    """
    req = urllib.request.Request(url, headers=headers or {})
    deadline = time.monotonic() + total_timeout
    try:
        response = _opener().open(req, timeout=timeout)
    except urllib.error.HTTPError as error:
        response = error
    with response:
        reply = {k.lower(): v for k, v in response.headers.items()}
        if response.status != 200:
            return Response(response.status, reply, b'')
        if int(reply.get('content-length', 0)) > max_bytes:
            raise ValueError('Download exceeds configured size limit')
        written = 0
        while True:
            block = response.read(1 << 20)
            if not block:
                break
            written += len(block)
            if written > max_bytes:
                raise ValueError('Download exceeds configured size limit')
            if time.monotonic() > deadline:
                raise TimeoutError('Download exceeded its total time limit')
            file.write(block)
        expected = reply.get('content-length')
        if expected is not None and written != int(expected):
            raise http.client.IncompleteRead(b'', int(expected) - written)
    return Response(200, reply, b'')


def retry_after(value, now):
    try:
        return max(0.0, float(value))
    except (TypeError, ValueError):
        try:
            return max(0.0, parsedate_to_datetime(value).timestamp() - now)
        except (TypeError, ValueError, OverflowError):
            return 60.0


class Overpass:
    def __init__(self, store, user_agent, endpoint='https://overpass-api.de/api/interpreter',
                 transport=request, sleep=time.sleep, clock=time.time):
        self.store, self.user_agent, self.endpoint = store, user_agent, endpoint
        self.transport, self.sleep, self.clock = transport, sleep, clock
        self.lock = threading.Lock()

    def query(self, query):
        with self.lock:
            if self.store.not_before() > self.clock():
                raise Deferred('Overpass endpoint is cooling down; retry later')
            deadline = self.clock() + 180
            last_error = 'Overpass unavailable'
            for attempt in range(4):
                if self.clock() >= deadline:
                    break
                reserved = 8_000_000
                day = self.store.reserve_request(1000, 100_000_000, reserved)
                received = None
                wait = random.uniform(0.8, 1.2) * min(60, 5 * 2**attempt)
                try:
                    response = self.transport(
                        self.endpoint, data=urllib.parse.urlencode({'data': query}).encode(),
                        headers={'User-Agent': self.user_agent,
                                 'Content-Type': 'application/x-www-form-urlencoded'},
                        timeout=min(75, deadline-self.clock()), limit=reserved)
                    received = len(response.body)
                    if response.status == 200:
                        result = json.loads(response.body)
                        remark = str(result.get('remark', ''))
                        if remark:
                            if 'timed out' in remark.lower() or 'out of memory' in remark.lower():
                                raise QueryTooLarge('Incomplete Overpass response: ' + remark)
                            raise ValueError('Incomplete Overpass response: ' + remark)
                        if not isinstance(result.get('elements'), list):
                            raise ValueError('Missing Overpass elements')
                        return result, {'url': self.endpoint, 'query': query,
                                        'timestamp': result.get('osm3s', {}).get('timestamp_osm_base')}
                    if response.status == 429:
                        wait = retry_after(response.headers.get('retry-after'), self.clock())
                    elif response.status < 500:
                        detail = response.body[:240].decode('utf-8', errors='replace').replace('\\n', ' ')
                        raise ValueError(f'Non-retryable Overpass HTTP {response.status}: {detail}')
                    last_error = f'Overpass HTTP {response.status}'
                except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as error:
                    last_error = str(error)
                finally:
                    # On a transport failure bytes are unknown: retain conservative reservation.
                    if received is not None:
                        self.store.settle_bytes(day, reserved, received)
                self.store.defer_until(self.clock() + wait)
                if attempt == 3 or self.clock() + wait >= deadline:
                    break
                self.sleep(wait)
            self.store.defer_until(self.clock() + 60)
            raise Deferred(last_error)
