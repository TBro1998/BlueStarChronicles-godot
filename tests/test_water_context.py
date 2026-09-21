import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock
from server.world_data.store import Store
from server.world_data.grid import Block
from server.world_data.network import QueryTooLarge, Deferred
from server.world_data.water_context import acquire_context, snapshot_time, water_query
from test_water import envelope


class WaterContextTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = Store(Path(self.temp.name)/'world.db')
        raw = envelope()['snapshot']
        raw['osm']['sources'] = [{'timestamp':'2026-01-01T00:00:00Z','query':'first'}]
        self.base = self.store.commit(raw)
        self.neighbor = Block.at(.05,0)
        self.reply = ({'elements':[],'osm3s':{'timestamp_osm_base':'2026-01-02T00:00:00Z'}}, {})
        self.loader = Mock(return_value={'width':3,'height':3,'values_m':[10]*9})

    def test_context_is_pinned_separate_immutable_and_reused(self):
        client = Mock()
        client.query.return_value = self.reply
        before = self.store.get(self.base['snapshot']['block_id'])
        context = acquire_context(self.store,client,self.base,self.neighbor,'test',self.loader)
        self.assertIn('[date:"2026-01-01T00:00:00Z"]', client.query.call_args.args[0])
        self.assertEqual(context['snapshot']['kind'],'water_context')
        self.assertNotIn('landcover',context['snapshot'])
        self.assertIsNone(self.store.get(self.neighbor.id))
        self.assertEqual(self.store.get(before['snapshot']['block_id']),before)
        restored = acquire_context(Store(self.store.path),client,self.base,self.neighbor,'test',self.loader)
        self.assertEqual(restored,context)
        client.query.assert_called_once()
        self.loader.assert_called_once()

    def test_context_resumes_with_same_terrain_and_budgeted_subdivision(self):
        client = Mock()
        client.query.side_effect = [QueryTooLarge('large'),self.reply,Deferred('offline')]
        with self.assertRaises(Deferred):
            acquire_context(self.store,client,self.base,self.neighbor,'test',self.loader)
        client.query.side_effect = None
        client.query.return_value = self.reply
        result = acquire_context(self.store,client,self.base,self.neighbor,'test',self.loader)
        self.assertEqual(len(result['snapshot']['osm']['sources']),4)
        self.loader.assert_called_once()
        self.assertEqual(client.query.call_count,6)

    def test_context_replaces_legacy_staged_heights(self):
        key = f'water-context/{self.base["revision"]}/{self.neighbor.id}'
        self.store.stage(key, {'version': 1, 'timestamp': snapshot_time(self.base),
                               'pending': [], 'responses': [self.reply],
                               'terrain': {'values_m': [999]}})
        client = Mock()
        result = acquire_context(self.store, client, self.base, self.neighbor, 'test', self.loader)
        self.loader.assert_called_once()
        client.query.assert_not_called()
        self.assertEqual(result['snapshot']['terrain']['values_m'], [10]*9)

    def test_non_neighbor_does_not_request_and_subdivision_is_bounded(self):
        client = Mock()
        with self.assertRaises(ValueError):
            acquire_context(self.store,client,self.base,Block.at(.2,0),'test',self.loader)
        self.loader.assert_not_called()
        client.query.assert_not_called()
        client.query.side_effect = QueryTooLarge('large')
        with self.assertRaisesRegex(ValueError,'subdivision budget'):
            acquire_context(self.store,client,self.base,self.neighbor,'test',self.loader)
        self.assertEqual(client.query.call_count,3)

    def test_historical_query_time_not_response_database_time(self):
        self.base['snapshot']['osm']['sources'][0]['query'] = '[date:"2025-01-01T00:00:00Z"];'
        self.assertEqual(snapshot_time(self.base),'2025-01-01T00:00:00Z')
        query = water_query((0,1,2,3),snapshot_time(self.base))
        self.assertNotIn('building',query)
        self.assertIn('waterway',query)
        self.assertIn('coastline',query)
        self.base['snapshot']['osm']['sources'] = []
        with self.assertRaises(ValueError): snapshot_time(self.base)


if __name__ == '__main__':
    unittest.main()
