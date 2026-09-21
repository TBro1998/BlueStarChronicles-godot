"""Seeded loopback UDP impairment proxy: each client address gets a distinct upstream socket.

Impairment decisions are reproducible for a fixed packet arrival sequence, not OS scheduling.
"""
import heapq
import random
import selectors
import socket
import threading
import time


class Schedule:
    def __init__(self, seed=1, delay_ms=0, jitter_ms=0, loss=0, reorder=0):
        if delay_ms < 0 or jitter_ms < 0 or not 0 <= loss <= 1 or not 0 <= reorder <= 1:
            raise ValueError('invalid impairment parameters')
        self.rng = random.Random(seed)
        self.delay = delay_ms / 1000
        self.jitter = jitter_ms / 1000
        self.loss = loss
        self.reorder = reorder
        self.stats = dict(received=0, dropped=0, delayed_for_reorder=0, delivered=0, bytes=0)

    def due(self, now):
        self.stats['received'] += 1
        if self.rng.random() < self.loss:
            self.stats['dropped'] += 1
            return None
        delay = max(0, self.delay + self.rng.uniform(-self.jitter, self.jitter))
        if self.rng.random() < self.reorder:
            delay += max(0.03, self.delay * 2)
            self.stats['delayed_for_reorder'] += 1
        return now + delay


class UDPImpairment:
    def __init__(self, listen_port, target_port, **parameters):
        self.schedule = Schedule(**parameters)
        self.selector = selectors.DefaultSelector()
        self.front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.front.bind(('127.0.0.1', listen_port))
        self.front.setblocking(False)
        self.selector.register(self.front, selectors.EVENT_READ, None)
        self.target = ('127.0.0.1', target_port)
        self.clients = {}
        self.control_lock = threading.Lock()
        self.blocked = set()
        self.blackholed = 0
        self.queue = []
        self.serial = 0
        self.stop_event = threading.Event()
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.error = None

    def start(self):
        self.thread.start()
        return self

    def block_client(self, index):
        """Silently drop both directions for one connection, including queued datagrams."""
        with self.control_lock:
            address = list(self.clients)[index]
            self.blocked.add(address)
            return address

    def is_blocked(self, address):
        with self.control_lock:
            return address in self.blocked

    def run(self):
        try:
            while not self.stop_event.is_set():
                for key, _ in self.selector.select(0.002):
                    try:
                        data, address = key.fileobj.recvfrom(65535)
                    except (ConnectionResetError, BlockingIOError):
                        # Windows reports ICMP port-unreachable after an intentionally killed client.
                        # It is not a failure of other clients or of the proxy loop.
                        continue
                    if key.fileobj is self.front:
                        if address not in self.clients:
                            upstream = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                            upstream.bind(('127.0.0.1', 0))
                            upstream.setblocking(False)
                            with self.control_lock:
                                self.clients[address] = upstream
                            self.selector.register(upstream, selectors.EVENT_READ, address)
                        client_address = address
                        destination, output = self.target, self.clients[address]
                    else:
                        client_address = key.data
                        destination, output = key.data, self.front
                    if self.is_blocked(client_address):
                        self.blackholed += 1
                        continue
                    due = self.schedule.due(time.monotonic())
                    if due is not None:
                        self.serial += 1
                        heapq.heappush(self.queue, (due, self.serial, output, destination, data, client_address))
                while self.queue and self.queue[0][0] <= time.monotonic():
                    _, _, output, destination, data, client_address = heapq.heappop(self.queue)
                    if self.is_blocked(client_address):
                        self.blackholed += 1
                        continue
                    try:
                        output.sendto(data, destination)
                    except ConnectionResetError:
                        continue
                    self.schedule.stats['delivered'] += 1
                    self.schedule.stats['bytes'] += len(data)
        except Exception as exc:
            self.error = repr(exc)

    def close(self):
        self.stop_event.set()
        self.thread.join(timeout=3)
        for connection in self.clients.values(): connection.close()
        self.front.close()
        self.selector.close()
        return dict(self.schedule.stats, error=self.error, pending=len(self.queue), blackholed=self.blackholed)
