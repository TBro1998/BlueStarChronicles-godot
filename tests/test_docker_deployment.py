"""Deployment contract checks; no Docker daemon or downloads required."""
import json
import re
from pathlib import Path
import tempfile
import unittest

from tools.prepare_docker import init_private, SCRIPTS, FIELD_SCRIPTS, RESOURCES, ROOT


class DockerDeploymentTests(unittest.TestCase):
    def test_private_configuration_matches_server_network_contract(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp) / 'private'
            init_private(directory)
            admission = json.loads((directory / 'admission.json').read_text())
            block = json.loads((directory / 'block.json').read_text())
            self.assertEqual(admission['host'], '0.0.0.0')
            self.assertEqual(admission['deployment'], 'docker-private')
            self.assertEqual(admission['nakama_url'], 'http://nakama:7350')
            self.assertEqual(admission['game_host'], '127.0.0.1')
            self.assertEqual(admission['server_secret'], block['server_secret'])
            self.assertGreaterEqual(len(block['server_secret']), 32)
            self.assertEqual(block['admission_url'], 'http://admission:8767')
            for name in ['client1.json', 'client2.json']:
                client = json.loads((directory / name).read_text())
                self.assertNotIn('server_secret', client)
                self.assertNotIn('deployment', client)
            before = (directory / 'admission.json').read_bytes()
            with self.assertRaises(FileExistsError): init_private(directory)
            self.assertEqual((directory / 'admission.json').read_bytes(), before)

    def test_postgres_18_uses_versioned_volume_and_parent_mount(self):
        for relative, volume in [('server/docker/compose.yml', 'identity-data-pg18'),
                                 ('server/nakama/docker-compose.yml', 'data-pg18')]:
            text = (ROOT / relative).read_text(encoding='utf-8')
            self.assertIn('postgres:18.6-alpine', text)
            self.assertIn(volume + ':/var/lib/postgresql', text)
            self.assertNotIn(':/var/lib/postgresql/data', text)

    def test_world_service_mounts_offline_osm_read_only(self):
        text = (ROOT / 'server/docker/multi.yml').read_text(encoding='utf-8')
        self.assertIn('source: ../data/osm', text)
        self.assertIn('target: /app/server/data/osm', text)
        self.assertIn('read_only: true', text)
        self.assertIn('create_host_path: false', text)

    def test_tile_cache_has_its_own_volume(self):
        # A nested mount is the only thing that keeps the GeoTIFFs alive when
        # tools/rebuild_backend.py removes world-data; without it every wipe re-downloads.
        text = (ROOT / 'server/docker/multi.yml').read_text(encoding='utf-8')
        self.assertIn('- world-tiles:/state/tiles', text)
        self.assertRegex(text, r'(?m)^  world-tiles:$')
        dockerfile = (ROOT / 'server/docker/world.Dockerfile').read_text(encoding='utf-8')
        # Docker copies the image directory's ownership into a fresh empty volume.
        self.assertIn('mkdir -p /state/tiles', dockerfile)
        self.assertIn('chown world:world /state /worlds /state/tiles', dockerfile)

    def test_independent_installations_do_not_share_credentials(self):
        with tempfile.TemporaryDirectory() as temp:
            secrets = []
            for name in ['a', 'b']:
                directory = Path(temp) / name
                init_private(directory)
                secrets.append(json.loads((directory / 'admission.json').read_text())['server_secret'])
            self.assertNotEqual(*secrets)

    def test_server_preloads_do_not_require_excluded_client_ui(self):
        # Client-only presentation must load lazily: dedicated staging excludes it.
        staged = set(SCRIPTS + FIELD_SCRIPTS)
        for script in staged:
            text = (ROOT / 'scripts' / (script + '.gd')).read_text(encoding='utf-8')
            for dependency in re.findall(r'''preload\(["']res://scripts/([^"']+)\.gd["']\)''', text):
                self.assertIn(dependency, staged, f'{script} preloads unstaged {dependency}')
            # A shader or a material is part of the import closure just as much as a script, and
            # a missing one fails the image the same way ("Preload file ... does not exist").
            for resource in re.findall(r'''preload\(["']res://scripts/([^"']+\.(?!gd["'])[A-Za-z0-9]+)["']\)''', text):
                self.assertIn(resource, RESOURCES, f'{script} preloads unstaged resource {resource}')

    def test_staged_resources_exist(self):
        for resource in RESOURCES:
            self.assertTrue((ROOT / 'scripts' / resource).is_file(), resource)

    def test_equipment_assembly_dependencies_are_staged(self):
        for script in ['art/chibi_player', 'art/plush_core', 'player/equipment',
                       'player/workshop_panel']:
            self.assertIn(script, SCRIPTS)
        for script in ['simulation/industry_authority', 'simulation/industry_executor',
                       'simulation/construction_authority']:
            self.assertIn(script, FIELD_SCRIPTS)

    def test_allowlisted_scripts_exist_and_include_actor_base_class(self):
        self.assertIn('network/arena_actor', SCRIPTS)
        self.assertIn('network/player_save', SCRIPTS)
        for script in SCRIPTS:
            self.assertTrue((ROOT / 'scripts' / (script + '.gd')).is_file(), script)
        project = (ROOT / 'server/docker/server.project.godot').read_text()
        for line in project.splitlines():
            if '="*res://' in line:
                path = line.split('="*res://', 1)[1].rstrip('"')
                self.assertTrue((ROOT / path).is_file(), path)
        for excluded in ['MCPRuntimeServer', 'GodotSteam', 'SimpleGrass', 'WindowTiler']:
            self.assertNotIn(excluded, project)


if __name__ == '__main__':
    unittest.main()
