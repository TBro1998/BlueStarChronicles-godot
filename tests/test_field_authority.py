import copy
import tempfile
import unittest
from pathlib import Path
from server.domain.journal import Journal
from server.domain.rules import DomainError


class FieldJournalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.now = 1000
        self.path = Path(self.temp.name) / 'domain.db'
        self.j = Journal(self.path, clock=lambda: self.now)
        self.j.create('block', {'scrap': 30})
        self.j.command('block', 'claim', {'type': 'claim', 'owner': 'owner'}, actor='owner')
        self.j.command('block', 'register', {'type': 'register', 'resident': 'alice'}, actor='owner')
        self.j.command('block', 'assign', {'type': 'assign', 'resident': 'alice', 'work': 'gather_scrap'}, actor='owner')
        self.acquire = {'type': 'field_acquire', 'generation': 'gen1', 'writer': 'writer1',
                        'world': {'heightfield': 'a' * 64}, 'layout': {'origin': [0, 0], 'source': [3, 8], 'depot': [28, 8], 'terrain': 'a' * 64}}
        self.j.field_command('block', 'acquire', self.acquire)

    def tearDown(self):
        self.j.close()
        self.temp.cleanup()

    def field(self):
        return self.j.read('block')['state']['field']

    def save(self, snapshot, command_id='save', revision=0, writer='writer1', generation='gen1'):
        return self.j.field_command('block', command_id, {'type': 'field_save', 'generation': generation,
            'writer': writer, 'revision': revision, 'snapshot': snapshot})

    def test_master_pauses_and_commands_cannot_bypass(self):
        before = self.j.read('block')
        self.now += 1000
        self.assertEqual(before, self.j.catch_up('block'))
        with self.assertRaisesRegex(DomainError, 'field_executor_active'):
            self.j.command('block', 'advance', {'type': 'advance', 'through': self.now}, system=True)
        with self.assertRaisesRegex(DomainError, 'field_executor_active'):
            self.j.command('block', 'consume', {'type': 'consume', 'item': 'food', 'quantity': 1}, actor='owner')

    def test_save_retry_restart_and_replay(self):
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['stock'] -= 1
        snapshot['delivered'] += 1
        self.save(snapshot)
        self.now += 1
        self.assertTrue(self.save(snapshot)['replayed'])
        self.assertEqual(self.j.read('block')['state']['inventory']['scrap'], 1)
        self.j.close()
        self.j = Journal(self.path, clock=lambda: self.now)
        self.assertEqual(self.field()['snapshot'], snapshot)
        self.j.replay('block')
        self.j.rebuild('block')
        self.assertEqual(self.field()['snapshot'], snapshot)

    def test_conservation_revision_and_lease_fences(self):
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['delivered'] = 1
        with self.assertRaisesRegex(DomainError, 'field_stock_not_conserved'):
            self.save(snapshot)
        snapshot['stock'] -= 1
        with self.assertRaisesRegex(DomainError, 'field_revision_conflict'):
            self.save(snapshot, revision=2)
        with self.assertRaisesRegex(DomainError, 'field_writer_fenced'):
            self.save(snapshot, writer='other')
        self.now += 16
        with self.assertRaisesRegex(DomainError, 'field_writer_fenced'):
            self.save(snapshot)

    def test_restart_generation_restores_and_fences_old_writer(self):
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['stock'] -= 1
        snapshot['units']['alice']['cargo'] = 1
        self.save(snapshot)
        self.j.field_command('block', 'takeover', {**self.acquire, 'generation': 'gen2', 'writer': 'writer2'})
        self.assertEqual(self.field()['snapshot'], snapshot)
        with self.assertRaisesRegex(DomainError, 'field_writer_fenced'):
            self.save(snapshot, 'stale', revision=1)

    def test_fallback_returns_escrow_without_catchup_double_credit(self):
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['stock'] -= 2
        snapshot['delivered'] = 1
        snapshot['units']['alice']['cargo'] = 1
        self.save(snapshot)
        with self.assertRaisesRegex(DomainError, 'field_writer_busy'):
            self.j.field_command('block', 'fallback', {'type': 'field_fallback'})
        self.now += 100
        self.j.field_command('block', 'fallback', {'type': 'field_fallback'})
        state = self.j.read('block')['state']
        self.assertNotIn('field', state)
        self.assertEqual(state['resources']['scrap'], 29)
        self.assertEqual(state['inventory']['scrap'], 1)
        self.assertEqual(state['cursor'], self.now)
        self.assertEqual(self.j.catch_up('block')['state'], state)
        self.j.replay('block')

    def test_concurrent_duplicate_saves_credit_only_once(self):
        from concurrent.futures import ThreadPoolExecutor
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['stock'] -= 1
        snapshot['delivered'] = 1
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.save(snapshot), range(8)))
        self.assertEqual(sum(not result['replayed'] for result in results), 1)
        self.assertEqual(self.j.read('block')['state']['inventory']['scrap'], 1)
        self.j.replay('block')

    def test_rejected_payload_leaves_journal_unchanged(self):
        before = self.j.read('block')
        snapshot = copy.deepcopy(self.field()['snapshot'])
        snapshot['units']['alice']['position'][0] = float('nan')
        with self.assertRaisesRegex(DomainError, 'invalid_field_number'):
            self.save(snapshot)
        self.assertEqual(self.j.read('block'), before)
        self.j.replay('block')

    def test_single_writer_and_world_pin(self):
        with self.assertRaisesRegex(DomainError, 'field_writer_busy'):
            self.j.field_command('block', 'other', {**self.acquire, 'writer': 'other'})
        with self.assertRaisesRegex(DomainError, 'field_world_migration_required'):
            self.j.field_command('block', 'world', {**self.acquire, 'world': {'heightfield': 'b' * 64}})


if __name__ == '__main__':
    unittest.main()
