"""Build the defence-works assets that replace the procedural placeholders.

blender --background --factory-startup --python tools/blender/build_defense.py -- --all
Targeted rebuild: --asset barricade|bunker|sentry (existing outputs need --overwrite).

One asset per 2x2m ground cell, origin at the ground reference like batch_01, so
`Art.prop`/`Defense.prop` can drop them straight onto a building body with no
offset. The collision contract is unchanged: these are visuals only and add no
authority colliders. Units: metres; Blender +Y front / Godot -Z.

Authored sizes (m, X x Y x Z):
  barricade  1.90 x 0.62 x 0.90   low barrier, rays clear the top
  bunker     1.90 x 1.86 x 2.00   full-height cover with a firing slit band
  sentry     1.60 x 1.60 x 2.62   mast plus lamp head, no weapon
"""
from __future__ import annotations

import argparse
import json
import math
import sys
from pathlib import Path

import bpy
from mathutils import Vector

ROOT = Path(__file__).resolve().parents[2]
# Same studio palette as batch_01; the two batches must read as one art set.
PALETTE = {
    'navy': ('152D3D', .45, .48), 'teal': ('367D82', .35, .4),
    'ivory': ('DBDDD0', .15, .55), 'steel': ('788D98', .72, .38),
    'dark': ('26313A', .25, .75), 'amber': ('E9AD44', .3, .42),
    'rust': ('9D563D', .6, .78), 'red': ('CE5849', .4, .5),
    'glass': ('67D6DC', .5, .2), 'concrete': ('7F8A86', .5, .82),
}
# Lamp lenses are their own emissive material. It lives in the palette so reset()
# recreates it per asset: a lazily created material is purged when the next
# asset's reset() clears the datablocks, leaving later assets unlit.
EMISSIVE = {'glow': ('FFC85A', (1, .70, .28, 1), 3.0)}
ASSETS = ['barricade', 'bunker', 'sentry']
MATS = {}
PARTS = []
SOCKETS = []
COLLISION = []
LAMPS = []


def linear(v):
    v = int(v, 16) / 255
    return v / 12.92 if v < .04045 else ((v + .055) / 1.055) ** 2.4


def reset(name):
    global MATS, PARTS, SOCKETS, COLLISION, LAMPS
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.name = name
    scene.unit_settings.system = 'METRIC'
    scene.unit_settings.scale_length = 1
    scene.render.fps = 24
    PARTS, SOCKETS, COLLISION = [], [], []
    LAMPS = []
    MATS = {}
    for key, (hex_color, emission, strength) in EMISSIVE.items():
        mat = bpy.data.materials.new('BSC_' + key)
        mat.use_nodes = True
        color = tuple(linear(hex_color[i:i+2]) for i in (0, 2, 4)) + (1,)
        mat.diffuse_color = color
        bsdf = mat.node_tree.nodes.get('Principled BSDF')
        bsdf.inputs['Base Color'].default_value = (1.0, .78, .35, 1)
        bsdf.inputs['Metallic'].default_value = 0
        bsdf.inputs['Roughness'].default_value = .45
        bsdf.inputs['Emission Color'].default_value = emission
        bsdf.inputs['Emission Strength'].default_value = strength
        MATS[key] = mat
    for key, (hex_color, metallic, roughness) in PALETTE.items():
        mat = bpy.data.materials.new('BSC_' + key)
        mat.use_nodes = True
        color = tuple(linear(hex_color[i:i+2]) for i in (0, 2, 4)) + (1,)
        mat.diffuse_color = color
        bsdf = mat.node_tree.nodes.get('Principled BSDF')
        bsdf.inputs['Base Color'].default_value = color
        bsdf.inputs['Metallic'].default_value = metallic
        bsdf.inputs['Roughness'].default_value = roughness
        MATS[key] = mat


def finish(obj, name, mat, bevel=0):
    obj.name = name
    if mat == 'glow': LAMPS.append(name)
    obj.data.materials.append(MATS[mat])
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if bevel:
        mod = obj.modifiers.new('Edge chamfer', 'BEVEL')
        mod.width = bevel
        mod.segments = 1
        bpy.context.view_layer.objects.active = obj
        bpy.ops.object.modifier_apply(modifier=mod.name)
    PARTS.append(obj)
    return obj


def box(name, at, size, mat='steel', bevel=.02, rot=None):
    bpy.ops.mesh.primitive_cube_add(size=1, location=at)
    obj = bpy.context.object
    obj.scale = size
    if rot: obj.rotation_euler = rot
    return finish(obj, name, mat, min(bevel, min(size) / 4))


def cyl(name, at, radius, depth, mat='steel', axis='Z', vertices=10):
    bpy.ops.mesh.primitive_cylinder_add(vertices=vertices, radius=radius, depth=depth, location=at)
    obj = bpy.context.object
    if axis == 'Y': obj.rotation_euler.x = math.pi / 2
    if axis == 'X': obj.rotation_euler.y = math.pi / 2
    return finish(obj, name, mat)


def beam(name, a, b, width, mat='steel'):
    a, b = Vector(a), Vector(b)
    obj = box(name, (a+b)/2, (width, width, (b-a).length), mat, width*.12)
    obj.rotation_euler = (b-a).to_track_quat('Z', 'Y').to_euler()
    return obj


def socket(name, at):
    obj = bpy.data.objects.new(name, None)
    bpy.context.collection.objects.link(obj)
    obj.location = at
    obj.empty_display_size = .10
    obj.empty_display_type = 'ARROWS'
    SOCKETS.append({'name': name, 'blender_position': list(at)})
    return obj


def collider(size, at=None):
    COLLISION.append({'type': 'box', 'size': list(size),
                      'center': list(at or (0, 0, size[2]/2))})


def hazard_band(name, x_center, y, z, length, height, count):
    """Amber and ivory chevrons: flat plates on the front face, no texture needed.

    Wide alternating stripes beat thin dashes: at gameplay distance a 0.11m dash
    on a 1.6m rail disappears, while four alternating blocks read as a hazard
    marking from the player's line of sight.
    """
    step = length / count
    for i in range(count):
        x = x_center - length / 2 + (i + .5) * step
        box(name + ' stripe', (x, y - .006, z), (step * .86, .022, height),
            'amber' if i % 2 == 0 else 'ivory', bevel=.005)


def barricade():
    """Low trestle barrier: concrete kerb, two posts, three hazard rails.

    0.90m tall by contract (2026-10-17): the collider is a separate 1.0m box, so
    the art must stay under it and leave the shoulder line clear for shot rays.
    The rails are open, not a shield plate, so the barrier still reads as an
    obstacle while a crosshair sees the ground behind it.
    """
    box('Kerb base', (0, 0, .10), (1.76, .52, .20), 'concrete', bevel=.03)
    box('Kerb cap', (0, 0, .21), (1.60, .42, .05), 'steel', bevel=.012)
    for x in [-.74, .74]:
        for y in [-.20, .20]:
            cyl('Anchor bolt', (x, y * .6, .235), .045, .04, 'amber', vertices=6)
    for x in [-.80, .80]:
        box('End post', (x, 0, .52), (.13, .20, .66), 'navy', bevel=.02)
        cyl('Post cap', (x, 0, .88), .075, .10, 'amber', vertices=8)
        box('Reflector', (x, -.115, .62), (.13, .02, .10), 'red', bevel=.004)
        beam('Post brace', (x, -.26, .22), (x, -.06, .80), .06, 'steel')
    # Three stacked rails with alternating dark backing and amber facing.
    for index, z in enumerate([.30, .53, .76]):
        box('Rail back', (0, .0, z), (1.62, .13, .15), 'steel', bevel=.012)
        hazard_band('Hazard', 0, -.068, z, 1.58, .12, 5 if index == 1 else 4)
        for x in [-.60, -.20, .20, .60]:
            box('Rail rivet', (x, -.078, z + .085), (.045, .018, .025), 'dark', bevel=.004)
    socket('FrontSocket', (0, -.40, .45)); socket('TopSocket', (0, 0, .95))
    collider((1.90, .62, .90))


def bunker():
    """Precast concrete cover: shell, firing slit on -Y, ring mount on top.

    Steps sit within the 1.9 x 1.86m base so the 2x2m cell keeps a clear margin
    and the full height stays exactly at 2.0m.
    """
    box('Plinth', (0, 0, .09), (1.90, 1.86, .18), 'dark', bevel=.025)
    box('Shell', (0, 0, 1.02), (1.78, 1.74, 1.68), 'concrete', bevel=.05)
    # Firing slit: a recessed dark band on the front face, plus a lintel so the
    # opening reads from a distance instead of looking like a painted stripe.
    box('Slit recess', (0, -.855, 1.30), (1.34, .09, .20), 'dark', bevel=.008)
    box('Slit lintel', (0, -.90, 1.45), (1.46, .10, .10), 'steel', bevel=.01)
    box('Slit sill', (0, -.90, 1.15), (1.46, .10, .09), 'steel', bevel=.01)
    for x in [-.30, 0, .30]:
        box('Slit brace', (x, -.905, 1.30), (.06, .05, .19), 'steel', bevel=.005)
    for x in [-.89, .89]:
        for y in [-.90, .90]:
            box('Corner post', (x, y, 1.02), (.12, .12, 1.66), 'steel', bevel=.015)
            cyl('Anchor bolt', (x * .82, y * .82, .20), .045, .05, 'amber', vertices=6)
    # Rear door and utility box: the side a player sees when walking their line.
    box('Rear door', (0, .885, .92), (.72, .07, 1.34), 'navy', bevel=.015)
    for z in [.62, 1.22]: box('Door rib', (0, .925, z), (.66, .04, .07), 'steel', bevel=.006)
    box('Utility box', (.58, .85, 1.42), (.30, .12, .42), 'teal', bevel=.015)
    box('Roof cap', (0, 0, 1.90), (1.86, 1.82, .20), 'concrete', bevel=.03)
    box('Roof lip', (0, 0, 1.965), (1.72, 1.66, .05), 'steel', bevel=.012)
    # Ring mount, deliberately empty: cover is not a weapon.
    cyl('Ring base', (0, 0, 1.94), .34, .04, 'navy', vertices=12)
    cyl('Ring collar', (0, 0, 1.955), .22, .03, 'amber', vertices=10)
    for i in range(6):
        angle = i * math.tau / 6
        box('Ring lug', (math.cos(angle) * .30, math.sin(angle) * .30, 1.96), (.067, .067, .028), 'steel', bevel=.006)
    for x, y in [(-.72, .55), (.66, -.60), (-.64, -.62)]:
        box('Rust patch', (x, y, .34), (.34, .05, .26), 'rust', bevel=.008,
            rot=(0, math.radians(6), 0))
    socket('SlitSocket', (0, -.95, 1.30)); socket('MountSocket', (0, 0, 1.99))
    socket('EntrySocket', (0, .95, .30))
    collider((1.90, 1.86, 2.00))


def sentry():
    """Mast and lamp head. Support only: it never carries a gun or deals damage."""
    box('Pad', (0, 0, .07), (1.20, 1.20, .14), 'dark', bevel=.02)
    for x, y in [(-.46, -.46), (.46, -.46), (-.46, .46), (.46, .46)]:
        cyl('Anchor bolt', (x, y, .16), .05, .06, 'amber', vertices=6)
    cyl('Mast foot', (0, 0, .22), .18, .16, 'steel', vertices=12)
    cyl('Mast', (0, 0, 1.15), .075, 1.80, 'steel', vertices=10)
    for i in range(3):
        angle = i * math.tau / 3 + math.pi / 6
        x, y = math.cos(angle) * .34, math.sin(angle) * .34
        beam('Guy strut', (x, y, .20), (0, 0, .98 if i % 2 == 0 else 1.20), .045, 'navy')
    # Lattice cage gives the mast thickness at gameplay distance.
    for z in [.82, 1.62]:
        box('Cage collar', (0, 0, z), (.20, .20, .06), 'navy', bevel=.01)
    for i in range(4):
        angle = i * math.tau / 4 + math.pi / 4
        beam('Cage rail', (math.cos(angle) * .09, math.sin(angle) * .09, .85),
             (math.cos(angle) * .09, math.sin(angle) * .09, 1.60), .028, 'steel')
    box('Control box', (0, .13, .30), (.34, .16, .30), 'teal', bevel=.015)
    box('Control face', (0, .215, .32), (.22, .02, .13), 'glass', bevel=.004)
    box('Head yoke', (0, 0, 2.12), (.26, .26, .12), 'navy', bevel=.015)
    head = box('Lamp head', (0, .02, 2.30), (.62, .34, .26), 'ivory', bevel=.03,
               rot=(math.radians(-14), 0, 0))
    head.name = 'Lamp head'
    # Brow sits above and behind the lens plane: pushed forward it would shade
    # the lenses out of the front view entirely.
    box('Lamp brow', (0, -.02, 2.465), (.66, .22, .06), 'navy', bevel=.01)
    for x in [-.20, 0, .20]:
        # Rim first, then the lens 1cm proud of it: at equal depth the darker
        # steel ring wins the depth test and the lens never shows.
        cyl('Lens rim', (x, -.285, 2.245), .118, .03, 'steel', axis='Y', vertices=12)
        cyl('Lamp lens', (x, -.315, 2.245), .095, .05, 'glow', axis='Y', vertices=12)
    # Short antenna and a warning beacon: no crew, remote relay.
    cyl('Antenna', (.24, .12, 2.30), .022, .64, 'steel', vertices=6)
    cyl('Beacon', (-.24, .12, 2.26), .055, .14, 'red', vertices=8)
    for z in [.46, .56]:
        box('Mast band', (0, 0, z), (.19, .19, .05), 'amber', bevel=.008)
    socket('HeadSocket', (0, 0, 2.30)); socket('RelaySocket', (.24, .12, 2.64))
    collider((1.20, 1.20, .14))


BUILDERS = {'barricade': barricade, 'bunker': bunker, 'sentry': sentry}


def combine(name):
    bpy.ops.object.select_all(action='DESELECT')
    for obj in PARTS: obj.select_set(True)
    bpy.context.view_layer.objects.active = PARTS[0]
    bpy.ops.object.join()
    mesh = bpy.context.object
    mesh.name = name + '_mesh'
    bpy.context.scene.cursor.location = (0, 0, 0)
    bpy.ops.object.origin_set(type='ORIGIN_CURSOR')
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    # Sit exactly on the ground reference: no hidden float, no sink into the
    # cell. The body in construction_site.gd hangs the mesh 1m below its origin,
    # so a ground-baked asset lands on the surface.
    low = min(v.co.z for v in mesh.data.vertices)
    for v in mesh.data.vertices: v.co.z -= low
    mesh.data.calc_loop_triangles()
    mesh['asset_id'] = name
    mesh['author'] = 'BlueStarChronicles procedural art'
    mesh['unit'] = 'metre'
    original = list(mesh.data.materials)
    unique = list(dict.fromkeys(original))
    indices = [unique.index(original[p.material_index]) for p in mesh.data.polygons]
    mesh.data.materials.clear()
    for mat in unique: mesh.data.materials.append(mat)
    for p, index in zip(mesh.data.polygons, indices): p.material_index = index
    return mesh


def render_preview(name, mesh, path, resolution, face='back'):
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'; scene.cycles.samples = 24
    scene.cycles.use_denoising = True
    scene.render.resolution_x = resolution; scene.render.resolution_y = resolution
    scene.render.resolution_percentage = 100
    scene.world = bpy.data.worlds.new('Studio world'); scene.world.use_nodes = True
    background = scene.world.node_tree.nodes.get('Background')
    background.inputs['Color'].default_value = (.13, .18, .23, 1)
    background.inputs['Strength'].default_value = .55
    corners = [mesh.matrix_world @ Vector(corner) for corner in mesh.bound_box]
    lo = Vector([min(v[i] for v in corners) for i in range(3)])
    hi = Vector([max(v[i] for v in corners) for i in range(3)])
    center = (lo+hi)/2; diameter = max(hi-lo)
    # Two fixed viewpoints: the build faces -Y (Godot -Z), so the default looks
    # from +X+Y at the rear/roof, and 'front' turns to +X-Y for the slit side.
    offset = Vector((1.25, 1.6, 1.25)) if face == 'back' else Vector((1.25, -1.6, 1.25))
    bpy.ops.object.camera_add(location=center+offset*max(diameter, 1))
    camera = bpy.context.object; camera.name = 'Preview_Camera'
    camera.rotation_euler = (center-camera.location).to_track_quat('-Z', 'Y').to_euler()
    camera.data.type = 'ORTHO'; camera.data.ortho_scale = max(diameter*1.55, .8); scene.camera = camera
    for n, loc, power, size in [('Key', (2, 3, 5), 650, 5), ('Rim', (-3, -2, 4), 450, 3)]:
        bpy.ops.object.light_add(type='AREA', location=center+Vector(loc)*max(diameter/2, 1))
        light = bpy.context.object; light.name = 'Preview_'+n
        light.data.energy = power*max(diameter/2, 1)**2
        light.data.shape = 'DISK'; light.data.size = size
        light.rotation_euler = (center-light.location).to_track_quat('-Z', 'Y').to_euler()
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = 'PNG'
    scene.render.filepath = str(path)
    bpy.ops.render.render(write_still=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--all', action='store_true')
    parser.add_argument('--asset', choices=ASSETS, action='append')
    parser.add_argument('--overwrite', action='store_true')
    parser.add_argument('--skip-render', action='store_true')
    parser.add_argument('--resolution', type=int, default=480)
    parser.add_argument('--preview-face', choices=['front', 'back'], default='back',
                        help='rear/roof view (default) or the -Y front face')
    parser.add_argument('--output-root', type=Path, default=ROOT)
    args = parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if not bpy.app.background:
        raise RuntimeError('Use a separate --background Blender process; never modify an interactive scene.')
    names = ASSETS if args.all else (args.asset or [])
    if not names: parser.error('Pass --all or --asset ID')
    out = args.output_root.resolve()
    source = out/'art/blender/defense'
    models = out/'assets/art/defense'
    previews = out/'art/previews/defense'
    for folder in [source, models, previews]: folder.mkdir(parents=True, exist_ok=True)
    (out/'art/.gdignore').write_text('')
    manifest_path = models/'manifest.json'
    manifest = (json.loads(manifest_path.read_text('utf-8')) if manifest_path.exists()
                else {'schema': 1, 'batch': 'defense', 'units': 'metres',
                      'godot_forward': '-Z', 'cell_m': 2, 'assets': {}})
    for name in names:
        glb = models/(name+'.glb'); blend = source/(name+'.blend')
        if (glb.exists() or blend.exists()) and not args.overwrite:
            raise FileExistsError(f'{name} already exists; pass --overwrite to regenerate owned files.')
    bpy.context.preferences.filepaths.save_version = 0
    for name in names:
        reset(name); BUILDERS[name](); mesh = combine(name)
        bpy.context.view_layer.update()
        corners = [mesh.matrix_world @ Vector(c) for c in mesh.bound_box]
        lo = [round(min(v[i] for v in corners), 4) for i in range(3)]
        hi = [round(max(v[i] for v in corners), 4) for i in range(3)]
        bpy.ops.object.select_all(action='SELECT')
        bpy.ops.export_scene.gltf(filepath=str(models/(name+'.glb')), export_format='GLB',
            use_selection=True, export_yup=True, export_extras=True, export_animations=False,
            export_apply=False, export_cameras=False, export_lights=False, export_materials='EXPORT')
        if not args.skip_render:
            # One view per .blend: the studio setup would otherwise be stacked
            # twice in the saved file. preview_defense.py renders every face by
            # reopening the source, which keeps a clean scene in each pass.
            render_preview(name, mesh, previews/(name+'.png'), args.resolution)
        bpy.context.preferences.filepaths.save_version = 0
        bpy.ops.wm.save_as_mainfile(filepath=str(source/(name+'.blend')))
        entry = {'glb': 'res://assets/art/defense/'+name+'.glb',
                 'source': 'art/blender/defense/'+name+'.blend',
                 'preview': 'art/previews/defense/'+name+'.png',
                 'triangles': len(mesh.data.loop_triangles),
                 'vertices': len(mesh.data.vertices),
                 'materials': len(mesh.data.materials),
                 'bones': [], 'animations': [], 'emissive_parts': list(LAMPS),
                 'sockets': list(SOCKETS), 'collision_proxies': list(COLLISION),
                 'bounds_blender': {'min': lo, 'max': hi},
                 'glb_bytes': (models/(name+'.glb')).stat().st_size}
        manifest['assets'][name] = entry
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2)+'\n', 'utf-8')
        print('BSC_ASSET_DONE', name, entry['triangles'], flush=True)
    print('BSC_DEFENSE_DONE', len(names), flush=True)


if __name__ == '__main__': main()
