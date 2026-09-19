"""Offline release integrity, source preservation and clean restore tests."""
import hashlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from tools import install_netfox as installer


def archive(extra=None):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as bundle:
        bundle.writestr('release/addons/netfox/plugin.cfg', '[plugin]\nversion="1.35.3"\n')
        bundle.writestr('release/addons/netfox/LICENSE', 'MIT fixture')
        bundle.writestr('release/addons/netfox/example.gd', 'extends Node\n')
        if extra:
            bundle.writestr(extra, 'bad')
    data = buffer.getvalue()
    return data, hashlib.sha256(data).hexdigest()


class NetfoxInstallerTests(unittest.TestCase):
    def test_clean_restore_offline_check_and_preserve_local_changes(self):
        data, digest = archive()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / 'project'
            cache = Path(directory) / 'cache'
            cache.mkdir()
            (cache / 'netfox.v1.35.3.zip').write_bytes(data)
            with patch.object(installer, 'PACKAGES', {'netfox': (digest, {'netfox'})}):
                self.assertEqual(installer.restore(root, cache), 3)
                self.assertEqual(installer.restore(root, cache, check=True), 3)
                source = root / 'addons/netfox/example.gd'
                source.write_text('local edit', encoding='utf-8')
                license_path = root / 'addons/netfox/LICENSE'
                license_path.unlink()
                with self.assertRaisesRegex(ValueError, 'Preserving modified'):
                    installer.restore(root, cache)
                self.assertFalse(license_path.exists(), 'must validate all packages before writing')
                self.assertEqual(source.read_text(), 'local edit')
                with self.assertRaisesRegex(ValueError, 'mismatch'):
                    installer.restore(root, cache, check=True)
                installer.restore(root, cache, force=True)
                installer.restore(root, cache, check=True)

    def test_corrupt_release_rejected(self):
        data, digest = archive()
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            installer.release_files(data + b'tampered', digest, {'netfox'})

    def test_traversal_rejected_even_with_matching_hash(self):
        data, digest = archive('release/addons/netfox/../../../escape')
        with self.assertRaisesRegex(ValueError, 'Unsafe'):
            installer.release_files(data, digest, {'netfox'})

    def test_missing_manifest_rejected(self):
        data, digest = archive()
        with self.assertRaises(KeyError):
            installer.release_files(data, digest, {'netfox', 'netfox.internals'})

    def test_offline_check_never_downloads(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(installer.urllib.request, 'urlopen') as request:
                with self.assertRaisesRegex(ValueError, 'Missing offline'):
                    installer.restore(Path(directory), Path(directory) / 'cache', check=True)
                request.assert_not_called()
