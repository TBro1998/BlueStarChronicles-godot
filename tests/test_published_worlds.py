import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from server.world_data.deployment import PublishedWorlds
from server.world_data.store import Store, canonical
from server.world_data.grid import Block


class PublishedWorldTests(unittest.TestCase):
    def test_restored_payload_restores_source_and_water_anchors(self):
        with tempfile.TemporaryDirectory() as temporary:
            root=Path(temporary);worlds=root/'worlds';worlds.mkdir()
            block=Block(6029,2424)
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

if __name__=='__main__':unittest.main()
