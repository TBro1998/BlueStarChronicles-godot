import unittest
from tests import test_admission as fixtures
from server.admission.checkpoints import checkpoint


class CheckpointTests(unittest.TestCase):
    setUp = fixtures.AdmissionTests.setUp
    tearDown = fixtures.AdmissionTests.tearDown
    restart = fixtures.AdmissionTests.restart
    rejected = fixtures.AdmissionTests.rejected
    issue = fixtures.AdmissionTests.issue
    def body(self, **updates):
        return {'generation': self.route['generation'], 'world': self.world, 'revision': 0,
                'players': {'alice': {'position': [1600, 7, 126], 'velocity': [0, 0, 0], 'jump_held': False}}, **updates}

    def test_checkpoint_survives_new_generation_and_service_restart(self):
        saved = checkpoint(self.service, self.body(), self.secret, True)
        self.assertEqual(saved['revision'], 1)
        self.restart()
        self.route = self.service.register({'world': self.world, 'ready': False}, self.secret)
        restored = checkpoint(self.service, self.body(), self.secret)
        self.assertEqual(restored['players'], self.body()['players'])
        self.assertEqual(restored['revision'], 1)
        self.rejected('world_not_ready', self.issue)

    def test_replay_same_write_is_idempotent_but_stale_different_write_conflicts(self):
        checkpoint(self.service, self.body(), self.secret, True)
        self.assertEqual(checkpoint(self.service, self.body(), self.secret, True)['revision'], 1)
        self.rejected('checkpoint_revision_conflict', lambda: checkpoint(self.service, self.body(players={}), self.secret, True))
        self.assertEqual(checkpoint(self.service, self.body(revision=1), self.secret, True)['revision'], 2)

    def test_expired_and_replaced_writers_cannot_commit(self):
        old = self.body()
        self.route = self.service.register({'world': self.world, 'ready': False}, self.secret)
        self.rejected('generation_mismatch', lambda: checkpoint(self.service, old, self.secret, True))
        self.now += 20
        self.rejected('lease_expired', lambda: checkpoint(self.service, self.body(), self.secret, True))

    def test_corruption_and_world_change_fail_closed(self):
        checkpoint(self.service, self.body(), self.secret, True)
        self.service.db.execute("UPDATE checkpoints SET payload='{}'")
        self.rejected('checkpoint_corrupt', lambda: checkpoint(self.service, self.body(), self.secret))
        self.world = {**self.world, 'collision': 'f' * 64}
        self.route = self.service.register({'world': self.world, 'ready': False}, self.secret)
        self.rejected('checkpoint_world_mismatch', lambda: checkpoint(self.service, self.body(), self.secret))

    def test_invalid_state_is_not_committed(self):
        for value in [float('nan'), float('inf'), True, '1', 100001]:
            body = self.body()
            body['players']['alice']['position'][0] = value
            self.rejected('invalid_checkpoint', lambda: checkpoint(self.service, body, self.secret, True))
        self.rejected('server_credentials_required', lambda: checkpoint(self.service, self.body(), 'bad', True))
        self.assertEqual(checkpoint(self.service, self.body(), self.secret)['revision'], 0)

    def enable_sleep(self):
        self.config['scheduler'] = {'token': 'test'}
        self.service.scheduler_status = lambda ensure=False: {'state': 'ready', 'allocation': 'allocation', 'container_id': 'container'}
        route = self.service.route
        route['allocation'] = 'allocation'
        self.service.route = route

    def test_sleep_atomically_commits_snapshot_and_retires_route(self):
        self.enable_sleep()
        result = checkpoint(self.service, self.body(), self.secret, True, True)
        self.assertTrue(result['sleeping'])
        self.assertFalse(self.service.route['ready'])
        self.assertEqual(self.service.route['lease_until'], 0)
        self.rejected('world_not_ready', self.issue)
        self.rejected('lease_expired', lambda: self.service.heartbeat(self.body(ready=True), self.secret))
        self.rejected('world_not_ready', lambda: self.service.register({'world': self.world, 'ready': False, 'allocation': 'allocation', 'boot_id': 'b'*32}, self.secret))
        self.restart()
        self.assertTrue(self.service.route['sleeping'])
        self.assertEqual(self.service.db.execute('SELECT revision FROM checkpoints').fetchone()[0], result['revision'])

    def test_sleep_rejects_tickets_and_active_members(self):
        self.enable_sleep()
        ticket = self.issue()
        self.rejected('sleep_blocked', lambda: checkpoint(self.service, self.body(), self.secret, True, True))
        self.service.redeem({'ticket': ticket['ticket'], 'generation': self.route['generation'], 'world': self.world, 'ready': True, 'peer': 42}, self.secret)
        self.rejected('sleep_blocked', lambda: checkpoint(self.service, self.body(), self.secret, True, True))
        self.service.release(self.body(player_id='alice', peer=42, epoch=1), self.secret)
        self.assertTrue(checkpoint(self.service, self.body(), self.secret, True, True)['sleeping'])

    def test_ticket_issue_and_sleep_are_mutually_exclusive(self):
        from concurrent.futures import ThreadPoolExecutor
        from server.admission.service import AdmissionError
        self.enable_sleep()
        def attempt(call):
            try: return call()
            except AdmissionError as exc: return {'error': exc.code}
        with ThreadPoolExecutor(2) as pool:
            ticket = pool.submit(attempt, self.issue)
            sleep = pool.submit(attempt, lambda: checkpoint(self.service, self.body(), self.secret, True, True))
        outcomes = [ticket.result(), sleep.result()]
        self.assertEqual(sum('error' not in item for item in outcomes), 1)
        self.assertIn(next(item['error'] for item in outcomes if 'error' in item), ['sleep_blocked', 'world_not_ready'])

    def test_sleep_write_failure_does_not_retire_route(self):
        self.enable_sleep()
        self.service.db.execute("CREATE TRIGGER reject_retire BEFORE INSERT ON deployment BEGIN SELECT RAISE(ABORT, 'disk failure'); END")
        with self.assertRaises(Exception): checkpoint(self.service, self.body(), self.secret, True, True)
        self.assertTrue(self.service.route['ready'])
        self.assertNotIn('sleeping', self.service.route)
        self.assertEqual(self.service.db.execute('SELECT COUNT(*) FROM checkpoints').fetchone()[0], 0)

    def test_sql_failure_preserves_previous_snapshot(self):
        checkpoint(self.service, self.body(), self.secret, True)
        self.service.db.execute("CREATE TRIGGER reject_save BEFORE INSERT ON checkpoints BEGIN SELECT RAISE(ABORT, 'disk failure'); END")
        with self.assertRaises(Exception): checkpoint(self.service, self.body(revision=1, players={}), self.secret, True)
        self.assertEqual(checkpoint(self.service, self.body(), self.secret)['players'], self.body()['players'])
