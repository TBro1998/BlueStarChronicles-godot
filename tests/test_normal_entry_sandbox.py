"""Normal-entry sandbox safety contracts; no Docker, UI input or real save writes."""
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from tools import normal_entry_sandbox as sandbox
from server.world_data.store import canonical


class NormalEntrySandboxTests(unittest.TestCase):
    def test_only_verified_geographic_cache_is_restored_not_a_colony(self):
        payload = sandbox.published_payload()
        self.assertEqual(payload['block_id'], sandbox.BLOCK)
        self.assertFalse(payload['playable_admission'])
        self.assertNotIn('residents', payload)
        self.assertNotIn('owner', payload)
        for part, field in [('terrain', 'snapshot'), ('water', 'solution')]:
            self.assertEqual(hashlib.sha256(canonical(payload[part][field])).hexdigest(), payload[part]['revision'])

    def test_extra_world_rejects_tampered_data_and_colony_state(self):
        import json
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'world.json'
            payload = sandbox.published_payload()
            path.write_text(json.dumps(payload), encoding='utf-8')
            self.assertEqual(sandbox.extra_payload(path), payload)
            payload['residents'] = {}
            path.write_text(json.dumps(payload), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'Only geographic'):
                sandbox.extra_payload(path)
            del payload['residents']
            payload['terrain']['revision'] = '0' * 64
            path.write_text(json.dumps(payload), encoding='utf-8')
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                sandbox.extra_payload(path)

    def test_client_project_keeps_real_main_scene_but_isolates_user_data(self):
        source = (sandbox.ROOT / 'project.godot').read_bytes()
        with tempfile.TemporaryDirectory() as directory, patch.object(sandbox.subprocess, 'run') as run:
            project = sandbox.stage_client(Path(directory), 'BlueStarChronicles-M1-test')
            text = (project / 'project.godot').read_text(encoding='utf-8')
            self.assertIn('config/name="BlueStarChronicles-M1-test"', text)
            self.assertIn('run/main_scene="res://scenes/map/map_selection.tscn"', text)
            self.assertNotIn('resident_probe', text)
            self.assertEqual(run.call_count, 7)
            self.assertTrue(any('assets' == Path(call.args[0][-1]).name for call in run.call_args_list))
            for call in run.call_args_list:
                self.assertEqual(call.args[0][2:4], ['mklink', '/J'])
            self.assertEqual(source, (sandbox.ROOT / 'project.godot').read_bytes())


    def test_fleet_driver_opts_in_through_user_data_only(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(sandbox.os.environ, {'APPDATA': directory}):
            probe = Path(directory) / 'Godot/app_userdata/BlueStarChronicles-Qtest0/probe'
            probe.mkdir(parents=True)
            (probe / 'status.json').write_text('{"old": true}', encoding='utf-8')
            self.assertEqual(sandbox.enable_probe_driver('BlueStarChronicles-Qtest0'), probe)
            self.assertTrue((probe / 'enabled').is_file())
            self.assertFalse((probe / 'status.json').exists())
            for bad in ['', 'a/b', 'a\\b', 'a:b']:
                with self.assertRaises(ValueError): sandbox.probe_directory(bad)


if __name__ == '__main__': unittest.main()
