"""Stage an allowlisted Linux server project and initialize private local Docker configs.

No Docker access, project mutation, or deletion of existing credentials. Official Godot
artifacts are SHA-256 pinned; only the Linux template member is fetched from the large ZIP.
"""
from __future__ import annotations
import argparse
import hashlib
import io
import json
from pathlib import Path
import secrets
import shutil
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = '4.7.2-stable'
BASE = f'https://github.com/godotengine/godot-builds/releases/download/{VERSION}/'
EDITOR = f'Godot_v{VERSION}_linux.x86_64.zip'
EDITOR_SHA256 = 'cadd3204e728a35d3f13adb7fd0d7902636b79f6b95c40c265eb73b6c35329e4'
TEMPLATE_SHA256 = 'd9f79ab89b5ae369aeed11c6052d402e8218cd503bf85b4a235f9c30c46a7c63'
ARCHIVE_SIZE = 1281349702
SCRIPTS = [
    'network/block_session', 'network/lifecycle_session', 'network/block_http', 'network/online_residents', 'network/industry_presentation', 'network/runtime_metrics',
    'network/block_actor', 'network/block_checkpoint', 'network/player_save', 'network/player_transfer', 'network/arena_actor', 'network/arena_input', 'network/block_terrain',
    'art/batch_01', 'art/batch_actor', 'art/chibi_player', 'art/plush_core', 'art/vehicle_art',
    'art/defense',
    'player/equipment', 'player/equipment_visual', 'player/workshop_panel', 'player/vehicle_panel', 'network/vehicle_presentation', 'network/vehicle_sync',
    'vehicle/vehicle_parts', 'vehicle/vehicle_rules', 'vehicle/vehicle_damage', 'vehicle/vehicle_drive', 'vehicle/vehicle_builder', 'vehicle/vehicle_templates', 'vehicle/vehicle_designer',
    'world/block_entry', 'world/block_world_data', 'world/world_samples', 'world/world_travel', 'world/ruin_catalog',
    # The voxel world and its harvest layer: the client draws grass, trees and wrecks as
    # blocks, and the authority fells them through the same surface.
    'world/voxel/voxel_block_catalog', 'world/voxel/voxel_block_library', 'world/voxel/voxel_world_generator',
    'world/voxel/voxel_world_node', 'world/voxel/voxel_world_stream', 'world/voxel/voxel_surface', 'world/voxel/voxel_harvest',
    'world/geographic_terrain', 'world/presentation_budget', 'world/geographic_water_mesh', 'map/map_coordinates', 'simulation/construction_site', 'simulation/industry_authority',
    # Ground camera and map entry: added with the 2026-10-16/17 view change.
    'player/top_down_controller', 'player/view_mode', 'map/map_selection',
    'map/expedition_navigation', 'map/osm_map',
    'player/armor_slots', 'player/backpack_cell', 'player/backpack_hud', 'player/play_mode_state', 'player/world_picker',
    'simulation/resident_rules', 'simulation/resource_ledger',
]


FIELD_SCRIPTS = ['simulation/' + name for name in [
    'field_authority', 'construction_authority', 'industry_authority', 'industry_executor', 'field_simulation', 'field_system', 'field_unit', 'field_terrain_navigation']] + ['vehicle/vehicle_brain']  # LimboAI chores; LimboAI is only staged with the field


def sha256(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


class TemplateArchive(io.RawIOBase):
    """Seekable HTTP range reader; reject servers ignoring or truncating ranges."""
    def __init__(self):
        self.position = 0

    def seekable(self): return True
    def tell(self): return self.position

    def seek(self, offset, whence=0):
        self.position = offset if whence == 0 else self.position + offset if whence == 1 else ARCHIVE_SIZE + offset
        if not 0 <= self.position <= ARCHIVE_SIZE: raise ValueError('invalid archive seek')
        return self.position

    def read(self, size=-1):
        size = min(size if size >= 0 else ARCHIVE_SIZE - self.position, ARCHIVE_SIZE - self.position)
        if size <= 0: return b''
        start, end = self.position, self.position + size - 1
        request = urllib.request.Request(BASE + f'Godot_v{VERSION}_export_templates.tpz',
                                         headers={'Range': f'bytes={start}-{end}'})
        with urllib.request.urlopen(request, timeout=180) as response:
            if response.status != 206 or response.headers.get('Content-Range') != f'bytes {start}-{end}/{ARCHIVE_SIZE}':
                raise ValueError('server did not honor template archive range')
            data = response.read(size + 1)
        if len(data) != size: raise ValueError('truncated template range')
        self.position += size
        return data


def artifacts(cache):
    cache.mkdir(parents=True, exist_ok=True)
    editor = cache / EDITOR
    if not editor.exists():
        temporary = editor.with_suffix('.part')
        print('Downloading pinned Linux editor', flush=True)
        urllib.request.urlretrieve(BASE + EDITOR, temporary)
        if sha256(temporary) != EDITOR_SHA256: raise ValueError('editor checksum mismatch')
        temporary.replace(editor)
    if sha256(editor) != EDITOR_SHA256: raise ValueError('editor checksum mismatch')
    template = cache / 'linux_release.x86_64'
    if not template.exists():
        print('Downloading pinned Linux export template member', flush=True)
        with zipfile.ZipFile(TemplateArchive()) as archive:
            data = archive.read('templates/linux_release.x86_64')
        if hashlib.sha256(data).hexdigest() != TEMPLATE_SHA256: raise ValueError('template checksum mismatch')
        template.write_bytes(data)
    if sha256(template) != TEMPLATE_SHA256: raise ValueError('template checksum mismatch')
    return editor, template


def stage_gameplay(root, gameplay):
    """Stage only pure reducers; no autoloads, rendering assets or plugins."""
    (gameplay / 'scripts/simulation').mkdir(parents=True, exist_ok=True)
    (gameplay / 'project.godot').write_text(
        'config_version=5\n[application]\nconfig/name="BSC Gameplay Worker"\n', encoding='utf-8')
    (gameplay / 'scripts/world').mkdir(parents=True, exist_ok=True)
    shutil.copy2(root / 'scripts/world/ruin_catalog.gd', gameplay / 'scripts/world')
    (gameplay / 'scripts/player').mkdir(parents=True, exist_ok=True)
    shutil.copy2(root / 'scripts/player/equipment.gd', gameplay / 'scripts/player')
    (gameplay / 'scripts/vehicle').mkdir(parents=True, exist_ok=True)
    for name in ['vehicle_parts', 'vehicle_rules', 'vehicle_damage']:
        shutil.copy2(root / 'scripts/vehicle' / (name + '.gd'), gameplay / 'scripts/vehicle')
    for name in ['gameplay_worker', 'gameplay_authority', 'construction_authority', 'industry_authority']:
        shutil.copy2(root / 'scripts/simulation' / (name + '.gd'), gameplay / 'scripts/simulation')


def stage(root, output, editor, template, *, field=False):
    # Only this generated directory is replaceable; never copy .git/.cache/private configs.
    if output.exists(): shutil.rmtree(output)
    project = output / 'project'
    project.mkdir(parents=True)
    for addon in ['netfox', 'netfox.internals', 'com.heroiclabs.nakama']:
        shutil.copytree(root / 'addons' / addon, project / 'addons' / addon,
                        ignore=shutil.ignore_patterns('.git', '*.tmp', '*.TMP'))
    terrain = project / 'addons/terrain_3d'
    (terrain / 'bin').mkdir(parents=True)
    shutil.copy2(root / 'addons/terrain_3d/LICENSE.txt', terrain / 'LICENSE.txt')
    (terrain / 'terrain.gdextension').write_text('''[configuration]
entry_symbol = "terrain_3d_init"
compatibility_minimum = 4.4
[libraries]
linux.debug.x86_64 = "res://addons/terrain_3d/bin/libterrain.linux.debug.x86_64.so"
linux.release.x86_64 = "res://addons/terrain_3d/bin/libterrain.linux.release.x86_64.so"
''', encoding='utf-8')
    for mode in ['debug', 'release']:
        name = f'libterrain.linux.{mode}.x86_64.so'
        shutil.copy2(root / 'addons/terrain_3d/bin' / name, terrain / 'bin' / name)
    if field:
        shutil.copytree(root / 'addons/gecs', project / 'addons/gecs',
                        ignore=shutil.ignore_patterns('.git', 'docs', '*.tmp', '*.TMP'))
        limbo = project / 'addons/limboai'
        (limbo / 'bin').mkdir(parents=True)
        shutil.copy2(root / 'addons/limboai/LICENSE.md', limbo)
        (limbo / 'bin/limboai.gdextension').write_text('''[configuration]
entry_symbol = "limboai_init"
compatibility_minimum = 4.4
[libraries]
linux.debug.x86_64 = "res://addons/limboai/bin/liblimboai.linux.editor.x86_64.so"
linux.release.x86_64 = "res://addons/limboai/bin/liblimboai.linux.template_release.x86_64.so"
''', encoding='utf-8')
        for mode in ['editor', 'template_release']:
            name = f'liblimboai.linux.{mode}.x86_64.so'
            shutil.copy2(root / 'addons/limboai/bin' / name, limbo / 'bin' / name)
    for script in SCRIPTS + (FIELD_SCRIPTS if field else []):
        for suffix in ['.gd', '.gd.uid']:
            source = root / 'scripts' / (script + suffix)
            if not source.exists():
                if suffix == '.gd.uid': continue
                raise FileNotFoundError(source)
            dest = project / 'scripts' / (script + suffix)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, dest)
    scene = project / 'scenes/network'
    scene.mkdir(parents=True)
    shutil.copy2(root / 'scenes/network/lifecycle_session.tscn', scene)
    shutil.copytree(root / 'data/shanghai_preview', project / 'data/shanghai_preview')
    shutil.copytree(root / 'assets/art/batch_01', project / 'assets/art/batch_01',
                    ignore=shutil.ignore_patterns('*.import'))
    # Defence works ride along: a headless block holds the construction site's
    # imported meshes, and construction_site.gd preloads the catalogue.
    shutil.copytree(root / 'assets/art/defense', project / 'assets/art/defense',
                    ignore=shutil.ignore_patterns('*.import'))
    shutil.copy2(root / 'server/docker/server.project.godot', project / 'project.godot')
    if field:
        project_file = project / 'project.godot'
        project_file.write_text(project_file.read_text().replace('[autoload]', '[autoload]\nECS="*res://addons/gecs/ecs/ecs.gd"'), encoding='utf-8')
    shutil.copy2(root / 'server/docker/export_presets.cfg', project / 'export_presets.cfg')
    with zipfile.ZipFile(editor) as archive:
        (output / 'godot-editor').write_bytes(archive.read(f'Godot_v{VERSION}_linux.x86_64'))
    shutil.copy2(template, output / 'godot-template')
    # Rules worker has no autoloads, render assets, terrain or client plugins.
    # Admission owns its private stdin/stdout transport; never expose a port.
    stage_gameplay(root, output / 'gameplay')
    shutil.copytree(root / 'server/go', output / 'server/go',
                    ignore=shutil.ignore_patterns('*_test.go', 'testdata'))
    for package in ['world_data']:
        shutil.copytree(root / 'server' / package, output / 'server' / package,
                        ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
    for name in ['block.Dockerfile', 'admission.Dockerfile', 'scheduler.Dockerfile', 'world.Dockerfile', 'block-health.sh']:
        shutil.copy2(root / 'server/docker' / name, output / name)
    manifest = {str(p.relative_to(output)).replace('\\', '/'): sha256(p)
                for p in sorted(output.rglob('*')) if p.is_file()}
    (output / 'build-manifest.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')


def init_private(directory):
    """All-or-nothing first initialization; never silently rotate a live deployment secret."""
    if directory.exists():
        raise FileExistsError(f'{directory}: private configuration already exists; keep it across restarts')
    directory.mkdir(parents=True, mode=0o700)
    secret, database_secret = secrets.token_urlsafe(48), secrets.token_urlsafe(32)
    game_database_secret = secrets.token_urlsafe(32)
    database_url = f'postgresql://bsc:{game_database_secret}@game-postgres:5432/bsc?sslmode=disable&search_path=bsc_admission'
    configs = {
        'admission.json': {'deployment': 'docker-private', 'host': '0.0.0.0', 'port': 8767,
            'nakama_url': 'http://nakama:7350', 'database': database_url,
            'server_secret': secret, 'block_id': 'grid-v1/3014/1212',
            'game_host': '127.0.0.1', 'game_port': 17940, 'capacity': 2},
        'block.json': {'deployment': 'docker-private', 'role': 'server', 'host': '0.0.0.0',
            'port': 17937, 'admission_url': 'http://admission:8767', 'server_secret': secret, 'auto': False},
        'client1.json': {'role': 'client', 'admission_url': 'http://127.0.0.1:8769',
            'nakama_port': 7352, 'device_id': 'docker-player-a-' + secrets.token_hex(8), 'auto': False},
        'client2.json': {'role': 'client', 'admission_url': 'http://127.0.0.1:8769',
            'nakama_port': 7352, 'device_id': 'docker-player-b-' + secrets.token_hex(8), 'auto': False},
    }
    for name, config in configs.items():
        (directory / name).write_text(json.dumps(config, indent=2), encoding='utf-8')
    (directory / 'compose.env').write_text(
        f'BSC_DATABASE_PASSWORD={database_secret}\nBSC_GAME_DATABASE_PASSWORD={game_database_secret}\n', encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--init', action='store_true', help='create private deployment configuration once')
    parser.add_argument('--field', action='store_true', help='include online resident GECS/LimboAI Linux executor')
    args = parser.parse_args()
    editor, template = artifacts(ROOT / '.cache/docker-downloads')
    output = ROOT / '.cache/docker-build'
    stage(ROOT, output, editor, template, field=args.field)
    if args.init: init_private(ROOT / '.cache/docker-private')
    print('DOCKER_STAGE_READY', output)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
