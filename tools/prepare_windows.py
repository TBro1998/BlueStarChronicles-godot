"""Stage an isolated Windows client export without touching the source project.

Requires an explicit official Windows release template, already downloaded and
SHA-256 verified. Copies only public game resources/plugins, never databases,
.cache, user data or private configuration. This is a controlled acceptance
build with a distinct user:// name, not a signed installer or production rollout.
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess

from tools.go_backend import ROOT


def stage(output: Path, template: Path, expected_sha256: str):
    if hashlib.sha256(template.read_bytes()).hexdigest() != expected_sha256:
        raise ValueError('Windows export template SHA-256 mismatch')
    output.mkdir(parents=True, exist_ok=False)
    project = output / 'project'
    project.mkdir()
    for directory in ('addons', 'scripts', 'scenes', 'shaders', 'assets'):
        shutil.copytree(ROOT / directory, project / directory,
                        ignore=shutil.ignore_patterns('.git', '.cache', '__pycache__', '*.tmp', '*.TMP'))
    # Only the published geographic bundle belongs to the client. Root data also
    # contains large offline OSM source files, which must never enter the package.
    shutil.copytree(ROOT / 'data/shanghai_preview', project / 'data/shanghai_preview')
    config = (ROOT / 'project.godot').read_text(encoding='utf-8')
    config = config.replace('config/name="BlueStarChronicles"', 'config/name="BlueStarChronicles-M5Export"')
    # Editor automation is not part of an exported game or a headless import.
    config = re.sub(r'\[editor_plugins\]\n.*?(?=\n\[)', '[editor_plugins]\n\nenabled=PackedStringArray()\n', config, flags=re.S)
    config = re.sub(r'^_mcp_game_helper=.*\n', '', config, flags=re.M)
    # Resolve autoload UIDs to explicit paths before the first import creates its
    # UID cache (same approach as the dedicated-server staging project).
    for uid_file in (project / 'addons').rglob('*.uid'):
        uid = uid_file.read_text(encoding='utf-8').strip()
        resource = 'res://' + uid_file.with_suffix('').relative_to(project).as_posix()
        config = config.replace('"*' + uid + '"', '"*' + resource + '"')
    config = config.replace('"*uid://bfq0snth8sj3h"', '"*res://addons/simplegrasstextured/singleton.tscn"')
    (project / 'project.godot').write_text(config, encoding='utf-8')
    shutil.copy2(ROOT / 'icon.svg', project / 'icon.svg')
    shutil.copy2(template, output / 'windows-template.exe')
    target = (output / 'windows-template.exe').as_posix()
    (project / 'export_presets.cfg').write_text(f'''[preset.0]
name="Windows Acceptance"
platform="Windows Desktop"
runnable=true
export_filter="all_resources"
include_filter="data/*.json,data/**/*.json,assets/**/*.json"
exclude_filter="addons/godot_ai/*,addons/gut/*"
export_path="../release/BlueStarChronicles.exe"

[preset.0.options]
custom_template/release="{target}"
binary_format/architecture="x86_64"
binary_format/embed_pck=false
texture_format/s3tc_bptc=true
texture_format/etc2_astc=false
codesign/enable=false
application/modify_resources=false
''', encoding='utf-8')
    manifest = {str(p.relative_to(project)).replace('\\', '/'): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in sorted(project.rglob('*')) if p.is_file()}
    (output / 'source-manifest.json').write_text(json.dumps({'template_sha256': expected_sha256, 'files': manifest}, indent=2))
    (output / 'release').mkdir()
    return project


def run(godot: str, output: Path, command: list[str], name: str):
    with (output / (name + '.log')).open('w', encoding='utf-8') as log:
        result = subprocess.run([godot, '--headless', '--path', str(output / 'project'), *command],
                                stdout=log, stderr=subprocess.STDOUT, timeout=300)
    text = (output / (name + '.log')).read_text(encoding='utf-8')
    if result.returncode != 0 or 'SCRIPT ERROR:' in text or 'ERROR:' in text:
        raise RuntimeError(f'{name} failed; preserve {output / (name + ".log")}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--template', type=Path, required=True)
    parser.add_argument('--template-sha256', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    stage(output, args.template.resolve(), args.template_sha256)
    run(args.godot, output, ['--editor', '--import'], 'import')
    run(args.godot, output, ['--export-release', 'Windows Acceptance',
                            str(output / 'release/BlueStarChronicles.exe')], 'export')
    print('WINDOWS_EXPORT_READY', output / 'release')


if __name__ == '__main__': main()
