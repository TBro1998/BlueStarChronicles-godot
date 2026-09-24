import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from tools import prepare_windows


class WindowsStagingTests(unittest.TestCase):
    def test_only_published_data_is_packaged_and_autoload_uids_resolve(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / 'source'
            root.mkdir()
            for name in ('addons', 'scripts', 'scenes', 'shaders', 'assets/art/batch_01', 'data/shanghai_preview'):
                (root / name).mkdir(parents=True)
            (root / 'assets/art/batch_01/manifest.json').write_text('{"schema":1}')
            (root / 'assets/art/batch_01/commander.glb').write_bytes(b'glb fixture')
            (root / 'data/planet.osm.pbf').write_bytes(b'must not ship')
            (root / 'data/shanghai_preview/world.json').write_text('{}')
            (root / 'addons/clock.gd').write_text('extends Node\n')
            (root / 'addons/clock.gd.uid').write_text('uid://clock')
            (root / 'icon.svg').write_text('<svg/>')
            (root / 'project.godot').write_text('''config_version=5
[application]
config/name="BlueStarChronicles"
[autoload]
Clock="*uid://clock"
_mcp_game_helper="*res://addons/godot_ai/runtime/game_helper.gd"
[editor_plugins]
enabled=PackedStringArray("res://addons/godot_ai/plugin.cfg")
[physics]
3d/physics_engine="Jolt Physics"
''')
            template = Path(directory) / 'template.exe'
            template.write_bytes(b'template fixture')
            output = Path(directory) / 'export'
            with patch.object(prepare_windows, 'ROOT', root):
                project = prepare_windows.stage(output, template, hashlib.sha256(template.read_bytes()).hexdigest())
            config = (project / 'project.godot').read_text()
            self.assertIn('Clock="*res://addons/clock.gd"', config)
            self.assertNotIn('_mcp_game_helper', config)
            self.assertIn('config/name="BlueStarChronicles-M5Export"', config)
            self.assertFalse((project / 'data/planet.osm.pbf').exists())
            self.assertTrue((project / 'data/shanghai_preview/world.json').is_file())
            self.assertTrue((project / 'assets/art/batch_01/commander.glb').is_file())
            self.assertTrue((project / 'assets/art/batch_01/manifest.json').is_file())
            self.assertIn('assets/**/*.json', (project / 'export_presets.cfg').read_text())
            with patch.object(prepare_windows, 'ROOT', root):
                with self.assertRaises(FileExistsError):
                    prepare_windows.stage(output, template, hashlib.sha256(template.read_bytes()).hexdigest())

    def test_wrong_template_digest_rejected_before_creating_project(self):
        with tempfile.TemporaryDirectory() as directory:
            template = Path(directory) / 'template.exe'
            template.write_bytes(b'wrong')
            output = Path(directory) / 'export'
            with self.assertRaises(ValueError): prepare_windows.stage(output, template, '0' * 64)
            self.assertFalse(output.exists())


if __name__ == '__main__': unittest.main()
