"""Deterministic admission contract tests; identity mock is only used in these unit tests."""
import concurrent.futures
import tempfile
import unittest
from pathlib import Path

from server.admission.service import Admissions, AdmissionError


class AdmissionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.now = 1000.0
        self.secret = 'server-secret-' * 4
        self.config = {'database': str(Path(self.temp.name) / 'tickets.sqlite3'), 'server_secret': self.secret,
                       'block_id': 'grid-v1/6029/2424', 'game_host': '127.0.0.1', 'game_port': 17937,
                       'capacity': 2, 'ticket_ttl': 45}
        def identity(session):
            if session not in ('alice-session', 'bob-session', 'eve-session'):
                raise AdmissionError(401, 'identity_rejected')
            return session.split('-')[0]
        self.service = Admissions(self.config, identity, lambda: self.now)
        self.world = {'protocol': 'block-net-v1', 'block_id': self.config['block_id'], 'engine': 'test-engine',
                      'snapshot': 'a' * 64, 'water': 'b' * 64, 'heightfield': 'c' * 64, 'collision': 'd' * 64}
        self.route = self.service.register({'world': self.world, 'ready': True}, self.secret)

    def tearDown(self):
        self.service.close()
        self.temp.cleanup()

    def issue(self, session='alice-session', **extra):
        return self.service.issue({'block_id': self.world['block_id'], 'world': self.world, **extra}, session)

    def redemption(self, ticket, peer=42, **extra):
        return {'ticket': ticket['ticket'], 'generation': self.route['generation'],
                'world': self.world, 'ready': True, 'peer': peer, **extra}

    def rejected(self, code, call):
        with self.assertRaises(AdmissionError) as caught:
            call()
        self.assertEqual(caught.exception.code, code)

    def test_identity_is_verified_and_cannot_be_spoofed(self):
        self.rejected('identity_rejected', lambda: self.issue('invalid'))
        ticket = self.issue(player_id='eve')
        result = self.service.redeem(self.redemption(ticket), self.secret)
        self.assertEqual(result['player_id'], 'alice')
        self.assertEqual(result['peer'], 42)

    def test_internal_endpoints_require_server_secret(self):
        self.rejected('server_credentials_required', lambda: self.service.register({'world': self.world}, 'wrong'))
        self.rejected('server_credentials_required', lambda: self.service.redeem(self.redemption(self.issue()), 'wrong'))
        self.rejected('server_credentials_required', lambda: self.service.heartbeat({}, 'wrong'))

    def test_issue_wrong_block_or_world(self):
        self.rejected('block_mismatch', lambda: self.issue(block_id='grid-v1/0/0'))
        self.rejected('world_mismatch', lambda: self.issue(world={**self.world, 'collision': 'e' * 64}))

    def test_not_ready_and_expired_server_lease(self):
        self.service.heartbeat({'generation': self.route['generation'], 'ready': False}, self.secret)
        self.rejected('world_not_ready', self.issue)
        self.service.heartbeat({'generation': self.route['generation'], 'ready': True}, self.secret)
        self.now += 21
        self.rejected('world_not_ready', self.issue)

    def test_ticket_is_opaque_and_database_only_stores_hash(self):
        ticket = self.issue()
        self.assertNotIn('alice', ticket['ticket'])
        self.assertNotIn(ticket['ticket'], str(self.service.db.execute('SELECT * FROM tickets').fetchall()))

    def test_expired_or_forged_ticket_rejected(self):
        ticket = self.issue()
        for _ in range(4):
            self.now += 10
            self.service.heartbeat({'generation': self.route['generation'], 'ready': True}, self.secret)
        self.now += 6
        self.service.heartbeat({'generation': self.route['generation'], 'ready': True}, self.secret)
        self.rejected('ticket_invalid_or_expired', lambda: self.service.redeem(self.redemption(ticket), self.secret))
        ticket['ticket'] = 'x' * 43
        self.rejected('ticket_invalid_or_expired', lambda: self.service.redeem(self.redemption(ticket), self.secret))

    def test_wrong_version_and_not_ready_do_not_consume_ticket(self):
        ticket = self.issue()
        self.rejected('world_mismatch', lambda: self.service.redeem(self.redemption(ticket, world={}), self.secret))
        self.rejected('collision_not_ready', lambda: self.service.redeem(self.redemption(ticket, ready=False), self.secret))
        self.assertEqual(self.service.redeem(self.redemption(ticket), self.secret)['player_id'], 'alice')

    def test_restart_generation_rejects_old_ticket(self):
        ticket = self.issue()
        old = self.redemption(ticket)
        self.route = self.service.register({'world': self.world, 'ready': True}, self.secret)
        self.rejected('generation_mismatch', lambda: self.service.redeem(old, self.secret))
        self.rejected('ticket_binding_mismatch', lambda: self.service.redeem(self.redemption(ticket), self.secret))

    def test_one_use_even_under_concurrent_redemption(self):
        ticket = self.issue()
        def redeem(peer):
            try:
                self.service.redeem(self.redemption(ticket, peer), self.secret)
                return 'success'
            except AdmissionError as exc:
                return exc.code
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            outcomes = list(pool.map(redeem, [42, 43, 44, 45]))
        self.assertEqual(outcomes.count('success'), 1)
        self.assertEqual(outcomes.count('ticket_replayed'), 3)

    def test_same_identity_cannot_claim_two_peers(self):
        self.service.redeem(self.redemption(self.issue()), self.secret)
        self.rejected('identity_or_peer_already_admitted', lambda: self.service.redeem(self.redemption(self.issue(), 43), self.secret))

    def test_capacity_enforced(self):
        self.service.redeem(self.redemption(self.issue(), 42), self.secret)
        self.service.redeem(self.redemption(self.issue('bob-session'), 43), self.secret)
        self.rejected('block_full', lambda: self.service.redeem(self.redemption(self.issue('eve-session'), 44), self.secret))

    def restart(self):
        self.service.close()
        self.service = Admissions(self.config, lambda _: 'alice', lambda: self.now)

    def test_restart_preserves_unexpired_deployment_and_session(self):
        first = self.service.redeem(self.redemption(self.issue()), self.secret)
        pending = self.issue()
        self.now += 8
        self.restart()
        self.assertEqual(self.service.route['generation'], self.route['generation'])
        self.assertEqual(self.service.route['lease_until'], 1020)
        self.service.heartbeat({'generation': self.route['generation'], 'ready': True}, self.secret)
        self.release(first)
        second = self.service.redeem(self.redemption(pending, 43), self.secret)
        self.assertEqual(second['epoch'], 2)

    def test_restart_cannot_extend_expired_lease(self):
        self.now += 20
        self.restart()
        self.rejected('world_not_ready', self.issue)
        self.rejected('lease_expired', lambda: self.service.heartbeat(
            {'generation': self.route['generation'], 'ready': True}, self.secret))

    def test_restart_retains_consumption_and_idempotent_release(self):
        ticket = self.issue()
        first = self.service.redeem(self.redemption(ticket), self.secret)
        self.release(first)
        self.restart()
        self.assertTrue(self.release(first)['released'])
        self.rejected('ticket_replayed', lambda: self.service.redeem(self.redemption(ticket), self.secret))

    def test_replacement_generation_fences_restarted_old_server(self):
        old = self.route['generation']
        self.service.register({'world': self.world, 'ready': True}, self.secret)
        self.restart()
        self.rejected('generation_mismatch', lambda: self.service.heartbeat(
            {'generation': old, 'ready': True}, self.secret))

    def test_restart_preserves_not_ready(self):
        self.service.heartbeat({'generation': self.route['generation'], 'ready': False}, self.secret)
        self.restart()
        self.rejected('world_not_ready', self.issue)

    def test_invalid_peer_type(self):
        ticket = self.issue()
        for peer in [1, -1, '42', True]:
            self.rejected('invalid_redemption', lambda: self.service.redeem(self.redemption(ticket, peer), self.secret))

    def release(self, admitted):
        return self.service.release({'generation': self.route['generation'], 'player_id': admitted['player_id'],
                                     'peer': admitted['peer'], 'epoch': admitted['epoch']}, self.secret)

    def test_release_reconnect_increments_epoch(self):
        first = self.service.redeem(self.redemption(self.issue()), self.secret)
        self.release(first)
        second = self.service.redeem(self.redemption(self.issue(), 43), self.secret)
        self.assertEqual(second['player_id'], first['player_id'])
        self.assertEqual(second['epoch'], 2)
        self.rejected('stale_session', lambda: self.release(first))
        self.assertEqual(self.service.db.execute('SELECT active FROM admitted WHERE player=?', (second['player_id'],)).fetchone()[0], 1)

    def test_unused_old_session_ticket_cannot_resume(self):
        old = self.issue()
        first = self.service.redeem(self.redemption(self.issue()), self.secret)
        self.release(first)
        self.rejected('ticket_session_stale', lambda: self.service.redeem(self.redemption(old, 43), self.secret))
        second = self.service.redeem(self.redemption(self.issue(), 43), self.secret)
        self.assertEqual(second['epoch'], 2)

    def test_released_slot_no_longer_counts_against_capacity(self):
        first = self.service.redeem(self.redemption(self.issue()), self.secret)
        self.service.redeem(self.redemption(self.issue('bob-session'), 43), self.secret)
        self.release(first)
        third = self.service.redeem(self.redemption(self.issue('eve-session'), 44), self.secret)
        self.assertEqual(third['player_id'], 'eve')

    def test_release_is_idempotent_and_server_only(self):
        first = self.service.redeem(self.redemption(self.issue()), self.secret)
        self.assertTrue(self.release(first)['released'])
        self.assertTrue(self.release(first)['released'])
        self.rejected('server_credentials_required', lambda: self.service.release({}, 'wrong'))
        self.rejected('invalid_release', lambda: self.service.release({'peer': True, 'epoch': 1, 'player_id': 'alice'}, self.secret))

    def test_scheduled_registration_is_idempotent_and_fences_live_boot(self):
        self.config['scheduler'] = {'token': 'test'}
        self.service.scheduler_status = lambda ensure=False: {'state': 'starting', 'allocation': 'allocation', 'container_id': 'container'}
        self.now += 21
        data = {'world': self.world, 'ready': True, 'allocation': 'allocation', 'boot_id': 'a' * 32}
        first = self.service.register(data, self.secret)
        self.now += 2
        self.assertEqual(self.service.register(data, self.secret)['generation'], first['generation'])
        self.rejected('world_not_ready', lambda: self.service.register({**data, 'boot_id': 'b' * 32}, self.secret))
        self.rejected('deployment_not_authorized', lambda: self.service.register({**data, 'allocation': 'old'}, self.secret))
        self.now += 21
        self.assertNotEqual(self.service.register({**data, 'boot_id': 'b' * 32}, self.secret)['generation'], first['generation'])

    def test_identity_and_block_validation_precede_scheduling(self):
        called = []
        self.service.scheduler_status = lambda ensure=False: called.append(ensure)
        self.rejected('identity_rejected', lambda: self.issue('invalid'))
        self.rejected('block_mismatch', lambda: self.issue(block_id='unknown'))
        self.assertEqual(called, [])

    def test_invalid_registration_revisions(self):
        self.rejected('invalid_revision', lambda: self.service.register({'world': {**self.world, 'collision': 'not-a-hash'}, 'ready': True}, self.secret))
