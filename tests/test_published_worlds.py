import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch, Mock
from server.world_data import deployment
from server.world_data.local_osm import LocalOSM
from server.world_data.deployment import PublishedWorlds
from server.world_data.store import Store, canonical
from server.world_data.grid import Block
from server.world_data.pipeline import Pipeline, Jobs
from server.world_data.static_water import OCEAN_SOURCE_ID
from test_water import envelope
from test_coastline import coast
from test_static_water import river_transition_fixture
from server.world_data.water_anchors import published_anchors


class PublishedWorldTests(unittest.TestCase):
    def test_deployment_uses_offline_osm_without_overpass(self):
        for directory in [None, '/custom/osm']:
            with self.subTest(directory=directory):
                config = {'token': 'test-only', 'user_agent': 'BlueStarChronicles/test'}
                if directory is not None:
                    config['osm_directory'] = directory
                with patch.object(Path, 'read_text', return_value=json.dumps(config)), \
                     patch.object(deployment, 'InstanceLock'), \
                     patch.object(deployment, 'Store'), \
                     patch.object(deployment, 'Jobs') as jobs, \
                     patch.object(deployment, 'PublishedWorlds'), \
                     patch.object(deployment, 'ThreadingHTTPServer'), \
                     patch('server.world_data.network.Overpass', side_effect=AssertionError('Online OSM forbidden')):
                    deployment.main()
                pipeline = jobs.call_args.args[0]
                self.assertIsNone(pipeline.overpass)
                self.assertIsInstance(pipeline.osm_loader, LocalOSM)
                self.assertEqual(pipeline.osm_loader.directory, Path(directory or 'server/data/osm'))

    def test_failed_coast_reprepares_and_published_ocean_survives_restart(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            store = Store(root/'world.sqlite3')
            base = store.commit(envelope(features=[coast([(.05,0),(.05,.1)])])['snapshot'])
            block = Block.at(0,0)
            # Reuse a locked geographic snapshot which previously failed; no
            # upstream fetch, source replacement or migration of valid water.
            store.commit_static_water({'base_revision':base['revision'],'block_id':block.id,
                                       'ready':False,'issues':[{'code':'old_coast_refusal'}]}, {})
            jobs = Jobs(Pipeline(store, Mock(), 'test'))
            try:
                entries = PublishedWorlds(jobs, root/'worlds')
                entries._prepare(block)
                self.assertEqual(entries.status(block)['state'], 'ready')
                water = entries.payload(block)['water']
                self.assertTrue(water['solution']['ready'])
                self.assertEqual(store.get(block.id), base)
                expected_anchors = store.game_water_anchors()
                self.assertEqual(expected_anchors[OCEAN_SOURCE_ID]['surface_m'], 0)
                # Published payload is sufficient to restore its source and
                # zero-m sea anchors to a fresh store, without re-solving.
                restored = Store(root/'restored.sqlite3')
                restored_jobs = SimpleNamespace(pipeline=SimpleNamespace(store=restored))
                with patch('server.world_data.static_water.solve_static', side_effect=AssertionError('No regeneration')):
                    restart = PublishedWorlds(restored_jobs, root/'worlds')
                    self.assertEqual(restart.submit(block)['state'], 'ready')
                    self.assertEqual(restart.payload(block)['water'], water)
                self.assertEqual(restored.game_water_anchors(), expected_anchors)
                self.assertEqual(restored.get(block.id), base)
            finally:
                jobs.close()

    def test_transition_payload_restores_distinct_node_levels_without_resolving(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            base, saved = river_transition_fixture()
            store = Store(root/'world.sqlite3')
            store.commit(base['snapshot'])
            with store.connect() as db:
                db.executemany('INSERT INTO game_water_anchors VALUES (?,?)',
                               [(key,canonical(value)) for key,value in saved.items()])
            jobs = Jobs(Pipeline(store, Mock(), 'test'))
            try:
                entries = PublishedWorlds(jobs, root/'worlds')
                block = Block.at(0,0)
                entries._prepare(block)
                self.assertEqual(entries.status(block)['state'], 'ready')
                water = entries.payload(block)['water']
                self.assertEqual(water['solution']['profiles'][0]['kind'], 'static_transition')
                expected = store.game_water_anchors()
                restored = Store(root/'restored.sqlite3')
                with patch('server.world_data.static_water.solve_static', side_effect=AssertionError('No regeneration')):
                    restart = PublishedWorlds(SimpleNamespace(pipeline=SimpleNamespace(store=restored)), root/'worlds')
                    self.assertEqual(restart.submit(block)['state'], 'ready')
                    self.assertEqual(restart.payload(block)['water'], water)
                self.assertEqual(restored.game_water_anchors(), expected)
                self.assertGreater(len({v['surface_m'] for v in expected.values()}), 1)
                for key,value in saved.items():
                    self.assertEqual(restored.game_water_anchors()[key],value)
                invalid = json.loads(json.dumps(water['solution']))
                invalid.pop('anchor_values')
                with self.assertRaisesRegex(ValueError, 'explicit pointwise anchors'):
                    published_anchors(invalid)
                invalid = json.loads(json.dumps(water['solution']))
                invalid['anchor_values'].pop(next(iter(expected)))
                with self.assertRaisesRegex(ValueError, 'keys mismatch'):
                    published_anchors(invalid)
                invalid = json.loads(json.dumps(water['solution']))
                invalid['anchor_values'][next(iter(expected))]['surface_m'] = True
                with self.assertRaisesRegex(ValueError, 'Invalid published'):
                    published_anchors(invalid)
            finally:
                jobs.close()

    def test_restored_payload_restores_source_and_water_anchors(self):
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary);worlds=root/'worlds';worlds.mkdir()
            block=Block(3014,1212)
            source={'block_id':block.id,'resources':{'steel_total':10}}
            revision=hashlib.sha256(canonical(source)).hexdigest()
            water={'base_revision':revision,'block_id':block.id,'ready':True,'solver_version':'game-static-water-v1',
                   'profiles':[{'anchor_keys':['osm/test'],'surface_m':3}]}
            payload={'block_id':block.id,'terrain':{'revision':revision,'snapshot':source},
                     'water':{'revision':hashlib.sha256(canonical(water)).hexdigest(),'solution':water}}
            target=worlds/(hashlib.sha256(block.id.encode()).hexdigest()[:24]+'.json')
            target.write_bytes(canonical(payload))
            store=Store(root/'world.sqlite3')
            entries=PublishedWorlds(SimpleNamespace(pipeline=SimpleNamespace(store=store)),worlds)
            self.assertEqual(entries.submit(block)['state'],'ready')
            self.assertEqual(store.get(block.id)['revision'],revision)
            self.assertEqual(store.game_water_anchors()['osm/test']['surface_m'],3)
            payload['terrain']['snapshot']['resources']['steel_total']=999
            target.write_bytes(canonical(payload))
            with self.assertRaises(ValueError):PublishedWorlds(SimpleNamespace(pipeline=SimpleNamespace(store=store)),worlds)

    def test_old_solver_payload_migrates_and_republishes_with_current_solver(self):
        from tools.migrate_static_water import migrate
        from server.world_data.static_water import VERSION
        from test_water import lake
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            state, worlds = root/'state', root/'worlds'
            state.mkdir(); worlds.mkdir()
            store = Store(state/'world.sqlite3')
            base = store.commit(envelope(features=[lake()])['snapshot'])
            block = Block.at(0,0)
            old = {'base_revision':base['revision'],'block_id':block.id,'ready':True,'issues':[],
                   'solver_version':'game-static-water-v1',
                   'profiles':[{'anchor_keys':['osm/way/1'],'surface_m':3}]}
            store.commit_static_water(old, published_anchors(old))
            payload = {'block_id':block.id,'terrain':{'revision':base['revision'],'snapshot':base['snapshot']},
                       'water':{'revision':hashlib.sha256(canonical(old)).hexdigest(),'solution':old}}
            target = worlds/(hashlib.sha256(block.id.encode()).hexdigest()[:24]+'.json')
            target.write_bytes(canonical(payload))
            dry = migrate(state, worlds, root/'backup')
            self.assertFalse(dry['applied'])
            self.assertTrue(target.exists())
            self.assertEqual(dry['stale_anchor_count'], 1)
            report = migrate(state, worlds, root/'backup', apply=True)
            self.assertFalse(target.exists())
            self.assertTrue((Path(report['backup'])/'worlds'/target.name).exists())
            self.assertEqual(json.loads((Path(report['backup'])/'anchors.json').read_bytes()),
                             {'osm/way/1':{'surface_m':3,'policy':'game-static-water-v1'}})
            self.assertEqual(store.game_water_anchors(), {})
            self.assertEqual(store.get(block.id), base)
            jobs = Jobs(Pipeline(store, Mock(), 'test'))
            try:
                entries = PublishedWorlds(jobs, worlds)
                entries._prepare(block)
                self.assertEqual(entries.status(block)['state'], 'ready')
                water = entries.payload(block)['water']['solution']
                self.assertEqual(water['solver_version'], VERSION)
                self.assertIn('ground_offset_m', water['grid'])
                self.assertEqual(store.game_water_anchors()['osm/way/1']['policy'], VERSION)
            finally:
                jobs.close()
            self.assertEqual(migrate(state, worlds, root/'backup', apply=True)['payloads'], [])

if __name__=='__main__':unittest.main()
