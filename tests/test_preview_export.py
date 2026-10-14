"""Offline preview export integrity and deterministic output."""
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from tools import export_shanghai_preview as preview


class PreviewExportTests(unittest.TestCase):
    def fixture(self, root):
        snapshot = b'{"fixture":true}'
        base = hashlib.sha256(snapshot).hexdigest()
        solution = {'solver_version': 'game-static-water-v2', 'ready': True, 'issues': [],
                    'grid': {'width': 3, 'height': 3,
                             'signed_distance_m': [-2, 1, 1, 1, 1, 1, 1, 1, -3]}}
        water = json.dumps(solution).encode()
        revision = hashlib.sha256(water).hexdigest()
        database = root / 'world.sqlite3'
        with closing(sqlite3.connect(database)) as db, db:
            db.execute('CREATE TABLE snapshots(block, revision, payload)')
            db.execute('CREATE TABLE water_solutions(revision, base_revision, payload)')
            db.execute('INSERT INTO snapshots VALUES(?,?,?)', (preview.BLOCK, base, snapshot))
            db.execute('INSERT INTO water_solutions VALUES(?,?,?)', (revision, base, water))
        return database, base, revision

    def test_export_is_read_only_and_repeatable(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            database, base, water = self.fixture(root)
            before = database.read_bytes()
            with patch.multiple(preview, BASE=base, WATER=water):
                result = preview.export(database, root / 'a')
                preview.export(database, root / 'b')
            self.assertEqual(before, database.read_bytes())
            self.assertFalse(result['network_required'])
            self.assertEqual(len(result['water_probes']), 2)
            for file in (root / 'a').iterdir():
                self.assertEqual(file.read_bytes(), (root / 'b' / file.name).read_bytes())

    def test_corruption_fails_without_export(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            database, base, water = self.fixture(root)
            with closing(sqlite3.connect(database)) as db, db:
                db.execute("UPDATE water_solutions SET payload = X'00'")
            with patch.multiple(preview, BASE=base, WATER=water):
                with self.assertRaisesRegex(ValueError, 'corrupt pinned water'):
                    preview.export(database, root / 'out')
            self.assertFalse((root / 'out').exists())

    def test_missing_database_is_not_created(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaises(sqlite3.OperationalError):
                preview.export(root / 'missing.sqlite3', root / 'out')
            self.assertFalse((root / 'missing.sqlite3').exists())
