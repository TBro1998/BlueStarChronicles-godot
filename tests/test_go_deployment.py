"""Static deployment contracts for the Go backend migration."""
import ast
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch
from tools import backend_diagnostics, go_backend

ROOT = Path(__file__).resolve().parents[1]


class GoDeploymentTests(unittest.TestCase):
    def test_runtime_images_are_go_only_and_pinned(self):
        for name in ['admission', 'scheduler']:
            text = (ROOT / f'server/docker/{name}.Dockerfile').read_text(encoding='utf-8')
            self.assertIn('FROM golang:1.27.1-bookworm@sha256:69a7b9788769bec032d238959b61854e9ae87f57be9029ec04e9885fabf99195 AS build', text)
            self.assertIn('CGO_ENABLED=0 go build', text)
            self.assertIn('"/app/bsc-backend", "health"', text)
            self.assertIn(f'"/app/bsc-backend", "{name}"', text)
            self.assertNotIn('python', text.lower())
        self.assertIn('USER 10001:10001', (ROOT / 'server/docker/admission.Dockerfile').read_text(encoding='utf-8'))

    def test_rule_digest_matches_frozen_legacy_contract(self):
        source = ROOT / 'server/go/internal/backend'
        rules = json.loads((source / 'rules.json').read_text())
        expected = json.loads((source / 'testdata/legacy-python/fixtures.json').read_text())['rules_digest']
        raw = json.dumps(rules, sort_keys=True, separators=(',', ':')).encode()
        self.assertEqual(hashlib.sha256(raw).hexdigest(), expected)

    def test_retired_python_services_and_imports_are_absent(self):
        retired = ('server.admission', 'server.scheduler', 'server.domain')
        for name in retired:
            self.assertFalse((ROOT / name.replace('.', '/')).exists(), name)
        for directory in ['tools', 'tests', 'server/world_data']:
            for path in (ROOT / directory).rglob('*.py'):
                tree = ast.parse(path.read_text(encoding='utf-8'), filename=str(path))
                imports = []
                for node in ast.walk(tree):
                    if isinstance(node, ast.ImportFrom):
                        imports.append(node.module or '')
                    elif isinstance(node, ast.Import):
                        imports.extend(alias.name for alias in node.names)
                for module in imports:
                    self.assertFalse(any(module == name or module.startswith(name + '.') for name in retired), str(path))

    def test_diagnostics_preserve_state_shapes(self):
        rows = [['{"generation":"g","world":{"block_id":"grid-v1/3014/1212"},"ready":true}', '[["alice",42,1]]', 1]]
        players = [['alice', '{"state":{},"revision":3}']]
        with patch.object(backend_diagnostics, 'query', side_effect=[rows, players]):
            state = backend_diagnostics.admission_state()
        self.assertEqual(state['active'], [['alice', 42, 1]])
        self.assertEqual(state['revision'], 3)
        self.assertEqual(state['route']['generation'], 'g')

    def test_launcher_uses_go_binary(self):
        with patch.object(go_backend, 'build', return_value=Path('backend.exe')):
            self.assertEqual(go_backend.command('admission', 'private.json'),
                             ['backend.exe', 'admission', '--config', 'private.json'])
        for script in ['verify_block_network.py', 'verify_network_lifecycle.py']:
            result = subprocess.run([sys.executable, str(ROOT / 'tools' / script), '--help'],
                                    cwd=ROOT, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_build_context_includes_go_not_python_authority(self):
        text = (ROOT / 'tools/prepare_docker.py').read_text()
        self.assertIn("root / 'server/go'", text)
        self.assertNotIn("root / 'server/admission'", text)
        self.assertNotIn("root / 'server/scheduler'", text)


if __name__ == '__main__':
    unittest.main()
