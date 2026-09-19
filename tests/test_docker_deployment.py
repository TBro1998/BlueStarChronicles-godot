"""Deployment contract checks; no Docker daemon or downloads required."""
import json
from pathlib import Path
import tempfile
import unittest

from server.admission.service import validate_deployment
from tools.prepare_docker import init_private, SCRIPTS, ROOT


class DockerDeploymentTests(unittest.TestCase):
    def test_private_configuration_matches_server_network_contract(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp) / 'private'
            init_private(directory)
            admission = json.loads((directory / 'admission.json').read_text())
            block = json.loads((directory / 'block.json').read_text())
            self.assertEqual(validate_deployment(admission), '0.0.0.0')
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

    def test_independent_installations_do_not_share_credentials(self):
        with tempfile.TemporaryDirectory() as temp:
            secrets = []
            for name in ['a', 'b']:
                directory = Path(temp) / name
                init_private(directory)
                secrets.append(json.loads((directory / 'admission.json').read_text())['server_secret'])
            self.assertNotEqual(*secrets)

    def test_no_implicit_public_listener_or_arbitrary_private_identity(self):
        base = {'server_secret': 's' * 48, 'host': '127.0.0.1'}
        self.assertEqual(validate_deployment(base), '127.0.0.1')
        for extra in [
            {'host': '0.0.0.0'},
            {'deployment': 'docker-private', 'host': '127.0.0.1'},
            {'deployment': 'docker-private', 'host': '0.0.0.0', 'nakama_url': 'https://example.com'},
            {'deployment': 'docker-private', 'host': '0.0.0.0', 'nakama_url': 'http://nakama:7350', 'game_host': '0.0.0.0'},
            {'server_secret': ''},
        ]:
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                validate_deployment({**base, **extra})

    def test_allowlisted_scripts_exist_and_include_actor_base_class(self):
        self.assertIn('network/arena_actor', SCRIPTS)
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
