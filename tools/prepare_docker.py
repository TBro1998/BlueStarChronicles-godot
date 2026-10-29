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
import re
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
    # The voxel edit log ships with the session: `lifecycle_session.gd` preloads it and the
    # server side of the block owns the authoritative copy of it. Missing from this list is a
    # build failure, not a runtime one: the import step resolves every preload the staged
    # scripts make, so an absent file fails the image before anything can run.
    'network/voxel_sync',
    'network/block_actor', 'network/block_checkpoint', 'network/player_save', 'network/player_transfer', 'network/arena_actor', 'network/arena_input', 'network/block_terrain',
    'art/batch_01', 'art/batch_actor', 'art/chibi_player', 'art/plush_core', 'art/vehicle_art',
    'art/defense',
    'player/equipment', 'player/equipment_visual', 'player/workshop_panel', 'player/vehicle_panel', 'network/vehicle_presentation', 'network/vehicle_sync',
    'vehicle/vehicle_parts', 'vehicle/vehicle_rules', 'vehicle/vehicle_damage', 'vehicle/vehicle_drive', 'vehicle/vehicle_builder', 'vehicle/vehicle_templates', 'vehicle/vehicle_designer',
    'world/block_entry', 'world/block_world_data', 'world/world_samples', 'world/world_travel', 'world/ruin_catalog', 'world/road_catalog',
    # The voxel world and its harvest layer: the client draws grass, trees and wrecks as
    # blocks, and the authority fells them through the same surface. `voxel_mine` is here for
    # the same reason as `network/voxel_sync`: three allowlisted scripts preload it, so an
    # import without it cannot resolve those scripts at all.
    'world/voxel/voxel_block_catalog', 'world/voxel/voxel_block_library', 'world/voxel/voxel_world_generator',
    'world/voxel/voxel_world_node', 'world/voxel/voxel_world_stream', 'world/voxel/voxel_surface', 'world/voxel/voxel_harvest',
    'world/voxel/voxel_mine',
    # `voxel_world_node` preloads the field that draws plants, even though a server never builds it.
    'world/voxel/plant_field',
    # The smooth ground is a signed distance field with a blocky object layer over it:
    # `voxel_world_node` preloads the layer and the terrain material, and the ground generator
    # loads the object generator by path, so all three are part of the same import closure.
    'world/voxel/voxel_object_generator', 'world/voxel/voxel_object_layer', 'world/voxel/voxel_terrain_material',
    # The block catalogue now preloads its shape names and the library reads its tile table, so
    # both are part of the same import closure: missing either fails the image at the `--import`
    # step with "Could not preload resource", not at runtime. `voxel_block_vegetation` is the
    # modelled plants the library also asks for; it is staged unconditionally because the library
    # preloads it, even though the field worker never reads a plant.
    'world/voxel/voxel_block_shapes', 'world/voxel/voxel_block_tiles', 'world/voxel/voxel_block_vegetation',
    # `block_session.gd` preloads the grass field it draws on top of the terrain blocks, so an
    # image without it fails at import rather than at runtime.
    'world/voxel/grass_field',
    # Flowing water runs on the server (`lifecycle_session.gd` preloads it), and swimming is part
    # of the actor's rollback tick (`arena_actor.gd` preloads it): both are authority code.
    'world/voxel/voxel_water', 'player/swimming',
    'world/geographic_terrain', 'world/presentation_budget', 'world/geographic_water_mesh', 'map/map_coordinates', 'simulation/construction_site', 'simulation/industry_authority',
    # Ground camera and map entry: added with the 2026-10-16/17 view change.
    'player/top_down_controller', 'player/view_mode', 'player/mouse_look', 'map/map_selection',
    # `block_session.gd` preloads this by path, so the import step cannot resolve the session
    # without it: the failure is "Could not resolve class BlockSession" on whatever file
    # extends it, which names the victim rather than the missing dependency.
    'player/pointer_authority',
    'map/expedition_navigation', 'map/osm_map',
    'player/armor_slots', 'player/backpack_cell', 'player/backpack_hud', 'player/play_mode_state', 'player/world_picker',
    'simulation/resident_rules', 'simulation/resource_ledger',
]


# Non-script resources under `scripts/` that staged scripts preload. A `.gd` dependency is caught
# by the allowlist test; these are not scripts, so they are listed here and copied by `stage`, and
# the same test checks every preloaded one is named. `grass_material.tres` is the grass field's
# path-only material, `voxel_water.gdshader` the water the block library gives every water id.
RESOURCES = ['art/grass_material.tres', 'art/voxel_water.gdshader', 'art/voxel_terrain.gdshader', 'art/voxel_hidden.gdshader']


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


def _preloaded_scripts(path):
    """Every `res://scripts/...gd` this file names in a `preload`, as relative paths."""
    text = path.read_text(encoding='utf-8')
    return sorted(set(re.findall(r'res://scripts/([A-Za-z0-9_/]+\.gd)', text)))


def stage_gameplay(root, gameplay):
    """Stage only pure reducers; no autoloads, rendering assets or plugins.

    The file set is the preload closure of the worker, not a hand-written list. The list used
    to be hand-written and it silently rotted: `gameplay_authority.gd` started preloading
    `resource_ledger.gd` and the staged worker stopped compiling, while `--check-only` still
    exited 0, so the image built with a rules worker that could not load. A closure computed
    from the sources cannot fall behind them.
    """
    entry = root / 'scripts/simulation/gameplay_worker.gd'
    pending, seen = [entry], set()
    while pending:
        source = pending.pop()
        relative = source.relative_to(root / 'scripts')
        if relative in seen:
            continue
        seen.add(relative)
        destination = gameplay / 'scripts' / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)
        for reference in _preloaded_scripts(source):
            dependency = root / 'scripts' / reference
            if not dependency.is_file():
                raise FileNotFoundError(dependency)
            pending.append(dependency)
    (gameplay / 'project.godot').write_text(
        'config_version=5\n[application]\nconfig/name="BSC Gameplay Worker"\n', encoding='utf-8')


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
    # The voxel world is the session's terrain now, so the block image needs the extension or
    # nothing that touches a `VoxelNode` compiles: `VoxelWorldNode` has no base class, and the
    # import step turns that into a failed build. Only the Linux x86_64 libraries are staged,
    # matching the Terrain3D treatment: the image is one platform, and shipping the macOS,
    # Android and iOS binaries would add tens of megabytes for nothing.
    voxel = project / 'addons' / 'zylann.voxel'
    (voxel / 'bin').mkdir(parents=True)
    shutil.copy2(root / 'addons/zylann.voxel/LICENSE.md', voxel / 'LICENSE.md')
    source_extension = (root / 'addons/zylann.voxel/voxel.gdextension').read_text(encoding='utf-8')
    # Keep the entry symbol, compatibility floor and icon block; replace the library table.
    header = source_extension.split('[libraries]')[0]
    icons = ''
    if '[icons]' in source_extension:
        icons = '[icons]' + source_extension.split('[icons]', 1)[1]
    (voxel / 'voxel.gdextension').write_text(header + '''[libraries]
linux.debug.x86_64 = "./bin/libvoxel.linux.editor.x86_64.so"
linux.release.x86_64 = "./bin/libvoxel.linux.template_release.x86_64.so"

''' + icons, encoding='utf-8')
    # The library file names must match the table above exactly: the exporter copies each
    # `linux.release` entry by path, so a staged file under any other name fails the export
    # with "Failed to copy shared object" rather than a missing-library message.
    for mode in ['editor', 'template_release']:
        shutil.copy2(root / 'addons/zylann.voxel/bin' / f'libvoxel.linux.{mode}.x86_64.so',
                     voxel / 'bin' / f'libvoxel.linux.{mode}.x86_64.so')
    # The extension's editor icons are referenced by the .gdextension icon block; an import
    # that cannot find them warns, and the build treats warnings on that path as noise.
    if (root / 'addons/zylann.voxel/editor').is_dir():
        shutil.copytree(root / 'addons/zylann.voxel/editor/icons', voxel / 'editor/icons')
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
    # The block atlas, and the vegetation GLBs the block library packs into models. Both are read
    # by `voxel_block_library.gd` at build time, and `ResourceLoader.exists()` answers false for a
    # missing file rather than failing: the server would come up drawing flat-colour blocks with
    # no error anywhere. Copying them is what keeps the two ends looking like the same world.
    shutil.copytree(root / 'assets/art/voxel', project / 'assets/art/voxel',
                    ignore=shutil.ignore_patterns('*.import'))
    if (root / 'assets/art/vegetation').is_dir():
        shutil.copytree(root / 'assets/art/vegetation', project / 'assets/art/vegetation',
                        ignore=shutil.ignore_patterns('*.import'))
    # `grass_field.gd` preloads the SimpleGrassTextured node script and the versioned path-only
    # copy of its material, so both are in the session's import closure even though the
    # authority never builds a grass field. The plugin is staged but not enabled, and without
    # the `SimpleGrass` autoload: nothing on the server instantiates a `Grass` node.
    shutil.copytree(root / 'addons/simplegrasstextured', project / 'addons/simplegrasstextured',
                    ignore=shutil.ignore_patterns('.git', '*.tmp', '*.TMP'))
    for resource in RESOURCES:
        destination = project / 'scripts' / resource
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(root / 'scripts' / resource, destination)
    shutil.copy2(root / 'server/docker/server.project.godot', project / 'project.godot')
    # The preloaded grass material compiles its shader at import, and that shader reads the
    # plugin's global uniforms: without them the import logs "Global uniform ... does not
    # exist" and the build fails. Taken from the client's project file so the two cannot drift.
    shader_globals = re.search(r'^\[shader_globals\]\n.*?(?=^\[|\Z)',
                               (root / 'project.godot').read_text(encoding='utf-8'), re.S | re.M)
    if shader_globals is None: raise ValueError('project.godot has no [shader_globals] section')
    with (project / 'project.godot').open('a', encoding='utf-8') as stream:
        stream.write('\n' + shader_globals.group(0))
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
