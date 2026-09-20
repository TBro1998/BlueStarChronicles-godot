"""Crash/restart coverage for the offline global OSM builder."""
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from shapely.geometry import Point

from tools.osm_global_build import GlobalBuild, build_lock


class OSMResumeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / 'features.sqlite3'
        self.identity = {'path': 'test.osm.pbf', 'resume_version': 1}

    def build(self):
        return GlobalBuild(self.path, self.identity)

    def test_scan_checkpoint_rolls_back_uncommitted_features_and_relations(self):
        build = self.build()
        element = {'type': 'node', 'id': 1, 'tags': {'natural': 'water'}}
        build.keep(element, Point(0.025, 0.025))
        build.relation(20, [10])
        build.checkpoint()
        build.keep(dict(element, id=2), Point(0.075, 0.025))
        build.assembled(20)
        build.close()  # Equivalent to loss of the uncommitted transaction.
        build = self.build()
        try:
            self.assertEqual(build.count, 1)
            self.assertTrue(build.contains('node', 1))
            self.assertFalse(build.contains('node', 2))
            self.assertFalse(build.scan_complete)
            with self.assertRaisesRegex(ValueError, 'scan is not complete'):
                build.publish(self.root / 'output', {})
            build.assembled(20)
            build.finish_scan()
        finally:
            build.close()
        build = self.build()
        try:
            self.assertTrue(build.scan_complete)
            self.assertEqual(build.db.execute('SELECT assembled FROM relations').fetchone()[0], 1)
        finally:
            build.close()

    def test_input_mismatch_preserves_checkpoint(self):
        build = self.build()
        build.finish_scan()
        build.close()
        with self.assertRaisesRegex(ValueError, 'input/version mismatch'):
            GlobalBuild(self.path, dict(self.identity, path='changed.osm.pbf'))
        build = self.build()
        self.assertTrue(build.scan_complete)
        build.close()

    def test_lock_rejects_concurrent_build_and_releases_after_exception(self):
        with self.assertRaisesRegex(RuntimeError, 'simulated interruption'):
            with build_lock(self.root):
                with self.assertRaisesRegex(RuntimeError, 'Another OSM build'):
                    with build_lock(self.root):
                        self.fail('Concurrent writer acquired lock')
                raise RuntimeError('simulated interruption')
        with build_lock(self.root):
            pass

    def test_publish_resumes_committed_prefix_and_preserves_previous_atlas(self):
        build = self.build()
        self.addCleanup(build.close)
        build.db.executemany('INSERT INTO cells VALUES (?,0,\'node\',1)', ((i,) for i in range(1002)))
        build.finish_scan()
        output = self.root / 'output'
        output.mkdir()
        target = output / 'blocks.sqlite3'
        with sqlite3.connect(target) as db:
            db.execute('CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT)')
            db.execute("INSERT INTO metadata VALUES ('atlas', ?)",
                       (json.dumps({'complete': True, 'source': {'file': 'old'}}),))
        db.close()
        original = target.read_bytes()
        calls = []

        def normalize(block, sources):
            calls.append(block.column)
            if block.column == 1001:
                raise RuntimeError('simulated interruption')
            return {'features': []}

        with patch('tools.osm_global_build.normalize', side_effect=normalize):
            with self.assertRaisesRegex(RuntimeError, 'simulated interruption'):
                build.publish(output, {'file': 'new'})
        self.assertEqual(target.read_bytes(), original)
        with sqlite3.connect(output / 'blocks.sqlite3.building') as db:
            self.assertEqual(db.execute('SELECT count(*) FROM blocks').fetchone()[0], 1000)
        db.close()
        with patch('tools.osm_global_build.normalize', return_value={'features': []}) as resumed:
            build.publish(output, {'file': 'new'})
        self.assertEqual([call.args[0].column for call in resumed.call_args_list], [1000, 1001])
        with sqlite3.connect(target) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM blocks').fetchone()[0], 1002)
            atlas = json.loads(db.execute("SELECT value FROM metadata WHERE key='atlas'").fetchone()[0])
            self.assertTrue(atlas['complete'])
        db.close()
        with patch('tools.osm_global_build.normalize', side_effect=AssertionError('must skip')):
            build.publish(output, {'file': 'new'})
        self.assertFalse((output / 'blocks.sqlite3.building').exists())

    def test_cli_automatically_resumes_scan_and_skips_completed_scan(self):
        source = self.root / 'input.osm'
        source.write_text('''<osm version="0.6">
<node id="1" lat="0.025" lon="0.025"><tag k="natural" v="water"/></node>
<node id="2" lat="0.025" lon="0.075"><tag k="natural" v="water"/></node>
</osm>''', encoding='utf-8')
        output = self.root / 'output'
        index = self.root / 'index'
        arguments = [str(source), str(output), str(index)]
        # Run in separate processes, including the actual pyosmium parser and disk index.
        interrupted = '''
import sys
from tools.extract_osm_blocks import extract
from tools.osm_global_build import GlobalBuild
original = GlobalBuild.keep
def keep(self, element, geometry):
    if element['id'] == 2:
        raise RuntimeError('simulated interruption')
    original(self, element, geometry)
    self.checkpoint()
GlobalBuild.keep = keep
extract(sys.argv[1], [], sys.argv[2], sys.argv[3])
'''
        first = subprocess.run([sys.executable, '-c', interrupted, *arguments],
                               capture_output=True, text=True, timeout=30)
        self.assertNotEqual(first.returncode, 0)
        self.assertIn('simulated interruption', first.stderr)
        resumed = '''
import sys
from tools.extract_osm_blocks import extract
from tools.osm_global_build import GlobalBuild
original = GlobalBuild.keep
def keep(self, element, geometry):
    assert element['id'] != 1, 'saved feature was recomputed'
    original(self, element, geometry)
GlobalBuild.keep = keep
extract(sys.argv[1], [], sys.argv[2], sys.argv[3])
'''
        subprocess.run([sys.executable, '-c', resumed, *arguments], check=True, timeout=30)
        completed = '''
import sys, osmium
from tools.extract_osm_blocks import extract
def forbidden(*args, **kwargs):
    raise AssertionError('completed input was scanned again')
osmium.SimpleHandler.apply_file = forbidden
extract(sys.argv[1], [], sys.argv[2], sys.argv[3])
'''
        subprocess.run([sys.executable, '-c', completed, *arguments], check=True, timeout=30)
        # Even when publication still needs to run, a complete staging database
        # must be sufficient without invoking the OSM parser.
        (output / 'blocks.sqlite3').unlink()
        subprocess.run([sys.executable, '-c', completed, *arguments], check=True, timeout=30)
        # A clean extraction must produce exactly the same atlas data.
        clean = self.root / 'clean'
        subprocess.run([sys.executable, 'tools/extract_osm_blocks.py', '--input', str(source),
                        '--output', str(clean), '--index-dir', str(self.root / 'clean-index')],
                       check=True, timeout=30)
        def rows(path):
            with sqlite3.connect(path / 'blocks.sqlite3') as db:
                result = db.execute('SELECT * FROM blocks ORDER BY column,row').fetchall()
            db.close()
            return result
        self.assertEqual(rows(output), rows(clean))


if __name__ == '__main__':
    unittest.main()
