import socket
import time
import unittest
from tools.udp_impairment import Schedule, UDPImpairment


class ImpairmentTests(unittest.TestCase):
    def test_seed_repeats_decisions_for_same_packet_sequence(self):
        settings = dict(seed=42, delay_ms=40, jitter_ms=15, loss=.1, reorder=.2)
        a, b = Schedule(**settings), Schedule(**settings)
        self.assertEqual([a.due(100) for _ in range(1000)], [b.due(100) for _ in range(1000)])
        self.assertGreater(a.stats['dropped'], 0)
        self.assertGreater(a.stats['delayed_for_reorder'], 0)

    def test_zero_profile_and_total_loss(self):
        self.assertEqual(Schedule().due(10), 10)
        self.assertIsNone(Schedule(loss=1).due(10))

    def test_invalid_settings(self):
        for values in [dict(delay_ms=-1), dict(jitter_ms=-1), dict(loss=2), dict(reorder=-1)]:
            with self.assertRaises(ValueError): Schedule(**values)

    def test_blackhole_is_bidirectional_and_does_not_affect_other_client(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as server, \
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as owner, \
                socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as observer:
            server.bind(('127.0.0.1', 0))
            server.settimeout(.2)
            owner.settimeout(.2)
            observer.settimeout(2)
            proxy = UDPImpairment(0, server.getsockname()[1]).start()
            try:
                owner.sendto(b'owner', proxy.front.getsockname())
                _, upstream = server.recvfrom(100)
                proxy.block_client(0)
                owner.sendto(b'drop-up', proxy.front.getsockname())
                with self.assertRaises(socket.timeout): server.recvfrom(100)
                server.sendto(b'drop-down', upstream)
                with self.assertRaises(socket.timeout): owner.recvfrom(100)
                observer.sendto(b'observer', proxy.front.getsockname())
                packet, sender = server.recvfrom(100)
                self.assertEqual(packet, b'observer')
                server.sendto(b'still-online', sender)
                self.assertEqual(observer.recvfrom(100)[0], b'still-online')
            finally:
                stats = proxy.close()
            self.assertIsNone(stats['error'])
            self.assertGreaterEqual(stats['blackholed'], 2)

    def test_distinct_clients_and_bidirectional_forwarding(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as server:
            server.bind(('127.0.0.1', 0))
            server.settimeout(2)
            proxy = UDPImpairment(0, server.getsockname()[1], delay_ms=2).start()
            try:
                upstream = []
                for value in [b'a', b'b']:
                    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                        client.settimeout(2)
                        client.sendto(value, proxy.front.getsockname())
                        packet, sender = server.recvfrom(100)
                        upstream.append(sender)
                        self.assertEqual(packet, value)
                        server.sendto(value + b'-reply', sender)
                        self.assertEqual(client.recvfrom(100)[0], value + b'-reply')
                self.assertNotEqual(upstream[0], upstream[1])
            finally:
                stats = proxy.close()
            self.assertIsNone(stats['error'])
            self.assertEqual(stats['delivered'], 4)
