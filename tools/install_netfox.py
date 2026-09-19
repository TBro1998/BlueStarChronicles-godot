"""Restore the official netfox 1.35.3 release (hashes from GitHub release metadata).

Does not overwrite differing local source unless --force is explicitly supplied.
--check is offline and compares installed release files against cached archives.
"""
from __future__ import annotations
import argparse
import configparser
import hashlib
import io
import os
from pathlib import Path, PurePosixPath
import urllib.request
import zipfile

VERSION = "1.35.3"
PACKAGES = {
    "netfox": ("aba89f4e43031cadd643483904dd0844ea89368f72815cad343d02a21f795fb7", {"netfox", "netfox.internals"}),
    "netfox.extras": ("4179ac82d607ec907db5cac710ad837ae08a08440e15a509b570bb50be75f71e", {"netfox.extras"}),
    "netfox.noray": ("bc116730febcc1f00075f93edb5c238f8bb9fbab5b4f54c3841ab8f0e248da66", {"netfox.noray"}),
}


def release_files(data: bytes, digest: str, addons: set[str]) -> dict[str, bytes]:
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError("netfox release SHA-256 mismatch")
    files = {}
    with zipfile.ZipFile(io.BytesIO(data)) as bundle:
        for item in bundle.infolist():
            parts = PurePosixPath(item.filename).parts
            if ".." in parts or item.filename.startswith("/") or "\\" in item.filename:
                raise ValueError("Unsafe archive path")
            if "addons" not in parts or item.is_dir():
                continue
            index = parts.index("addons")
            rel = parts[index:]
            if len(rel) < 3 or rel[1] not in addons or any(":" in p for p in rel):
                continue
            # Generated editor imports are not part of the installed source contract.
            if rel[-1].endswith(".import"):
                continue
            files["/".join(rel)] = bundle.read(item)
    for addon in addons:
        cfg = configparser.ConfigParser()
        cfg.read_string(files[f"addons/{addon}/plugin.cfg"].decode("utf-8"))
        if cfg["plugin"]["version"].strip('"') != VERSION:
            raise ValueError(f"Wrong version: {addon}")
        if f"addons/{addon}/LICENSE" not in files:
            raise ValueError(f"Missing license: {addon}")
    return files


def restore(root: Path, cache: Path, *, force: bool = False, check: bool = False) -> int:
    expected = {}
    cache.mkdir(parents=True, exist_ok=True)
    for package, (digest, addons) in PACKAGES.items():
        filename = f"{package}.v{VERSION}.zip"
        archive = cache / filename
        if not archive.exists():
            if check:
                raise ValueError(f"Missing offline verification archive: {archive}")
            url = f"https://github.com/foxssake/netfox/releases/download/v{VERSION}/{filename}"
            proxy = os.environ.get("BSC_GH_PROXY", "").rstrip("/")
            urls = [url] + ([f"{proxy}/{url}"] if proxy else [])
            for index, candidate in enumerate(urls):
                try:
                    with urllib.request.urlopen(candidate, timeout=90) as response:
                        data = response.read()
                    release_files(data, digest, addons)  # verify before caching
                    archive.write_bytes(data)
                    break
                except Exception:
                    if index == len(urls) - 1:
                        raise
        expected.update(release_files(archive.read_bytes(), digest, addons))
    different = [p for p, data in expected.items() if (root / p).exists() and (root / p).read_bytes() != data]
    missing = [p for p in expected if not (root / p).exists()]
    if check and (different or missing):
        raise ValueError(f"netfox mismatch: {len(missing)} missing, {len(different)} modified: {(missing + different)[:12]}")
    if different and not force:
        raise ValueError(f"Preserving modified local files; back up and use --force to overwrite: {different[:12]}")
    if not check:
        for relative in missing + different:
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(expected[relative])
    print(f"NETFOX_INSTALL_PASS version={VERSION} files={len(expected)} check={check}")
    return len(expected)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--cache", type=Path)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--force", action="store_true")
    group.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        restore(args.root, args.cache or Path(os.environ.get("BSC_CACHE_DIR", args.root / ".cache/addons")), force=args.force, check=args.check)
    except Exception as exc:
        print(f"NETFOX_INSTALL_FAIL: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
