"""Standalone, deterministic ruin scatter kit. Run with Blender --background.
Metres, ground-centred origins; flat-shaded vertex colours, one surface per asset.
The continuous rubble ground is generated in Godot from OSM footprints, so adjacent buildings
merge into one debris field. These small pieces are scattered on top of it: visual only, never
colliders, and never a readable house. Never accesses the user's interactive Blender.
Existing outputs require --overwrite.
"""
from __future__ import annotations
import argparse
import json
import math
import random
import sys
from pathlib import Path

import bpy
from mathutils import Euler, Vector

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ['ruin_chunks', 'ruin_slab', 'ruin_wall', 'ruin_beams', 'ruin_overgrowth', 'ruin_scrap']
PALETTE = {'plaster': 'BDB29C', 'plaster_dark': '958A76', 'brick': '8E5540', 'brick_dark': '6A3E30',
           'concrete': '98998F', 'concrete_dark': '696C66', 'rust': '8A4D2E', 'rust_dark': '5A3826',
           'steel': '58636A', 'timber': '66503A', 'dirt': '675B48', 'dirt_dark': '4E4538',
           'moss': '62804A', 'moss_dark': '42603A'}
CHUNKS = ['concrete', 'concrete', 'concrete_dark', 'plaster', 'plaster_dark', 'brick', 'brick_dark']
SPECS = {'chunks_spread': 1.6, 'slab': [2.4, 1.5, .22], 'wall': [3.0, .3, 1.9], 'beam_length': 3.2,
         'scrap_spread': 1.3, 'seed': 4242}


def rgba(key):
    h = PALETTE[key]
    def linear(v):
        v = int(v, 16) / 255
        return v / 12.92 if v < .04045 else ((v + .055) / 1.055) ** 2.4
    return tuple(linear(h[i:i+2]) for i in (0, 2, 4)) + (1,)


class Mesh:
    def __init__(self, rng):
        self.vertices, self.faces, self.colours, self.rng = [], [], [], rng

    def add(self, verts, faces, colours):
        offset = len(self.vertices)
        self.vertices.extend(verts)
        self.faces.extend([tuple(offset + i for i in f) for f in faces])
        self.colours.extend([rgba(c) for c in colours] if isinstance(colours, list) else [rgba(colours)] * len(faces))

    def dome(self, center, rx, ry, height, sides, rings, colours):
        """Small irregular faceted dome (moss clump, scrap base); open base sits on the rubble."""
        c, rng = Vector(center), self.rng
        verts = []
        for k in range(rings):
            f = 1 - k/rings
            for i in range(sides):
                a = i/sides*math.tau + rng.uniform(-.1, .1)
                r = f * rng.uniform(.8, 1.12)
                z = 0 if k == 0 else height*(1 - f*f)*rng.uniform(.8, 1.15)
                verts.append(c + Vector((math.cos(a)*rx*r, math.sin(a)*ry*r, z)))
        verts.append(c + Vector((rng.uniform(-.2, .2)*rx, rng.uniform(-.2, .2)*ry, height)))
        faces = [(k*sides + i, k*sides + (i+1) % sides, (k+1)*sides + (i+1) % sides, (k+1)*sides + i)
                 for k in range(rings-1) for i in range(sides)]
        apex = rings*sides
        faces += [((rings-1)*sides + i, (rings-1)*sides + (i+1) % sides, apex) for i in range(sides)]
        self.add(verts, faces, [rng.choice(colours) for _ in faces])

    def rock(self, center, size, colour, rotation=None, jitter=.28):
        """Box with independently jittered corners: an irregular broken chunk, never a clean block."""
        rng = self.rng
        c, s = Vector(center), Vector(size)/2
        r = Euler(rotation if rotation else (rng.uniform(-.6, .6), rng.uniform(-.6, .6), rng.uniform(0, math.tau))).to_matrix()
        corners = [Vector((x*s.x*(1 + rng.uniform(-jitter, jitter)), y*s.y*(1 + rng.uniform(-jitter, jitter)),
                           z*s.z*(1 + rng.uniform(-jitter, jitter))))
                   for z in (-1, 1) for y in (-1, 1) for x in (-1, 1)]
        # Split every side into triangles: jittered quads are non-planar.
        quads = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
        faces = [t for a, b, cc, d in quads for t in ((a, b, cc), (a, cc, d))]
        self.add([c + r @ v for v in corners], faces, colour)

    def beam(self, a, b, width, colour, sides=4):
        a, b = Vector(a), Vector(b)
        axis = (b-a).normalized()
        u = axis.cross(Vector((0, 0, 1)))
        u = (u if u.length > .01 else axis.cross(Vector((1, 0, 0)))).normalized()
        v = axis.cross(u)
        verts = [p + width/2*(math.cos(i*math.tau/sides + math.pi/sides)*u + math.sin(i*math.tau/sides + math.pi/sides)*v)
                 for p in (a, b) for i in range(sides)]
        faces = [(i, (i+1) % sides, (i+1) % sides + sides, i + sides) for i in range(sides)]
        faces += [tuple(reversed(range(sides))), tuple(range(sides, 2*sides))]
        self.add(verts, faces, colour)

    def rebar(self, at, count):
        at = Vector(at)
        for _ in range(count):
            a = self.rng.uniform(0, math.tau)
            bend = at + Vector((math.cos(a)*.3, math.sin(a)*.3, self.rng.uniform(.4, .8)))
            self.beam(at, bend, .045, 'rust')
            a += self.rng.uniform(.6, 1.4)
            self.beam(bend, bend + Vector((math.cos(a)*.35, math.sin(a)*.35, -.12)), .04, 'rust_dark')

    def object(self, name, material):
        data = bpy.data.meshes.new(name)
        # Clamping buries anything below the datum flat on the rubble surface.
        data.from_pydata([(v[0], v[1], max(0.0, v[2])) for v in self.vertices], [], self.faces)
        data.update()
        colour = data.color_attributes.new(name='Col', type='FLOAT_COLOR', domain='CORNER')
        for face, value in zip(data.polygons, self.colours):
            for idx in face.loop_indices: colour.data[idx].color = value
        data.materials.append(material)
        obj = bpy.data.objects.new(name, data)
        bpy.context.collection.objects.link(obj)
        return obj


def chunks(m):
    # Loose masonry lumps: the most common piece, breaking up the generated rubble surface.
    spread = SPECS['chunks_spread']
    for i in range(9):
        a, d = m.rng.uniform(0, math.tau), math.sqrt(m.rng.random())*spread*.5
        size = m.rng.uniform(.25, .6) if i else .75
        m.rock((math.cos(a)*d, math.sin(a)*d, size*.18),
               (size*m.rng.uniform(.9, 1.6), size*m.rng.uniform(.7, 1.2), size*m.rng.uniform(.35, .7)),
               m.rng.choice(CHUNKS))
    return {'ruin': m}


def slab(m):
    # A pancaked floor slab, tipped and half-buried, with torn reinforcement.
    length, width, thick = SPECS['slab']
    m.rock((0, 0, .3), (length, width, thick), 'concrete', (m.rng.uniform(.2, .3), .45, .2), .1)
    m.rock((length*.42, -width*.35, .12), (.8, .6, thick*.9), 'concrete_dark', (.1, -.3, 1.1), .2)
    m.rebar((-length*.35, width*.1, .55), 3)
    m.rebar((length*.25, width*.3, .2), 2)
    return {'ruin': m}


def wall(m):
    """Broken wall remnant: jagged, leaning chunks with a ragged top, too short to read as a building."""
    length, thick, height = SPECS['wall']
    count = 5
    for i in range(count):
        t = (i + .5)/count - .5
        h = height*m.rng.uniform(.3, 1) if 0 < i < count-1 else height*m.rng.uniform(.2, .45)
        m.rock((t*length, 0, h/2 - .1), (length/count*1.08, thick, h),
               'brick' if i % 2 else 'brick_dark', (m.rng.uniform(-.1, .1), m.rng.uniform(-.06, .06) + .08, m.rng.uniform(-.1, .1)), .18)
    # Plaster fragments still clinging to one face.
    for i in range(3):
        m.rock((m.rng.uniform(-.4, .4)*length, thick*.55, m.rng.uniform(.3, .9)), (.5, .06, .4),
               m.rng.choice(['plaster', 'plaster_dark']), (.1, .08, m.rng.uniform(-.2, .2)), .2)
    m.rebar((length*.35, 0, height*.5), 2)
    return {'ruin': m}


def beams(m):
    # Collapsed steel frame members and a pipe lying across the rubble.
    length = SPECS['beam_length']
    m.beam((-length/2, -.3, .15), (length/2, .2, .35), .22, 'rust', 4)
    m.beam((-length*.3, -length*.35, .1), (length*.25, length*.4, .75), .18, 'steel', 4)
    m.beam((-length*.45, .6, .12), (length*.2, .9, .12), .28, 'rust_dark', 8)
    m.rock((length*.3, -.5, .08), (.9, .4, .06), 'rust', (.05, .1, .6), .15)
    return {'ruin': m}


def overgrowth(m):
    # Low moss and shrub clumps reclaiming the rubble; small facets, never cubes.
    for i, (x, y, r) in enumerate([(0, 0, .75), (.8, .45, .45), (-.6, .55, .4), (.35, -.7, .35)]):
        m.dome((x, y, 0), r, r*m.rng.uniform(.75, 1.05), r*m.rng.uniform(.55, .8), 8, 2,
               ['moss', 'moss', 'moss_dark'] if i % 2 else ['moss_dark', 'moss_dark', 'moss'])
    return {'ruin': m}


def scrap(m):
    # Dig marker: a rust-dominated scrap heap, so harvestable ruins read apart from dead rubble.
    spread = SPECS['scrap_spread']
    m.dome((0, 0, 0), spread*.5, spread*.42, .45, 10, 2, ['dirt_dark', 'dirt', 'rust_dark'])
    for i in range(6):
        a, d = m.rng.uniform(0, math.tau), m.rng.uniform(0, spread*.4)
        m.rock((math.cos(a)*d, math.sin(a)*d, .35), (m.rng.uniform(.4, .7), m.rng.uniform(.3, .5), .06),
               m.rng.choice(['rust', 'rust_dark', 'steel']), None, .15)
    m.beam((-spread*.4, .1, .3), (spread*.35, -.15, .5), .16, 'rust', 8)
    m.beam((-.1, -spread*.3, .3), (.2, spread*.3, .7), .09, 'steel', 4)
    return {'ruin': m}


def material():
    mat = bpy.data.materials.new('Ruin_VertexColour'); mat.use_nodes = True
    mat.diffuse_color = (.45, .42, .38, 1)
    bsdf = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    bsdf.inputs['Roughness'].default_value = .95
    colour = mat.node_tree.nodes.new('ShaderNodeVertexColor'); colour.layer_name = 'Col'
    mat.node_tree.links.new(colour.outputs['Color'], bsdf.inputs['Base Color'])
    return mat


def render(path, objects, resolution):
    scene = bpy.context.scene
    scene.render.engine = 'CYCLES'; scene.cycles.samples = 24; scene.cycles.use_denoising = True
    scene.render.resolution_x = resolution; scene.render.resolution_y = resolution
    scene.render.resolution_percentage = 100
    scene.world = bpy.data.worlds.new('Studio'); scene.world.use_nodes = True
    background = next(n for n in scene.world.node_tree.nodes if n.type == 'BACKGROUND')
    background.inputs['Color'].default_value = (.18, .23, .29, 1)
    background.inputs['Strength'].default_value = .65
    points = [v.co for ob in objects for v in ob.data.vertices]
    lo = Vector([min(v[i] for v in points) for i in range(3)])
    hi = Vector([max(v[i] for v in points) for i in range(3)])
    center = (lo+hi)/2; size = max(hi-lo)
    # Pitched like the in-game top-down camera (about 55 degrees down).
    bpy.ops.object.camera_add(location=center + Vector((.9, -1.25, 1.6))*size)
    camera = bpy.context.object; camera.name = 'Preview_Camera'
    camera.rotation_euler = (center-camera.location).to_track_quat('-Z', 'Y').to_euler()
    camera.data.type = 'ORTHO'; camera.data.ortho_scale = size*1.3; scene.camera = camera
    for at, energy in [((2, -3, 5), 850), ((-3, 1, 3), 650)]:
        bpy.ops.object.light_add(type='AREA', location=center + Vector(at)*size/2)
        lamp = bpy.context.object; lamp.data.energy = energy*(size/2)**2; lamp.data.shape = 'DISK'; lamp.data.size = size*2
        lamp.rotation_euler = (center-lamp.location).to_track_quat('-Z', 'Y').to_euler()
    scene.render.film_transparent = True
    scene.render.filepath = str(path); scene.render.image_settings.file_format = 'PNG'
    bpy.ops.render.render(write_still=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--asset', action='append', choices=ASSETS)
    parser.add_argument('--overwrite', action='store_true')
    parser.add_argument('--skip-render', action='store_true')
    parser.add_argument('--resolution', type=int, default=640)
    parser.add_argument('--output-root', type=Path, default=ROOT)
    parser.add_argument('--seed', type=int, default=SPECS['seed'])
    args = parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if not bpy.app.background: raise RuntimeError('Requires isolated --background Blender')
    SPECS['seed'] = args.seed
    root = args.output_root.resolve()
    models, source, previews = root/'assets/art/ruins', root/'art/blender/ruins', root/'art/previews/ruins'
    for folder in [models, source, previews]: folder.mkdir(parents=True, exist_ok=True)
    names = args.asset or ASSETS
    for name in names:
        if not args.overwrite and any(p.exists() for p in [models/(name+'.glb'), source/(name+'.blend')]):
            raise FileExistsError(f'{name} exists: use --overwrite for deliberate rebuilds')
    (root/'art/.gdignore').touch()
    path = models/'manifest.json'
    manifest = json.loads(path.read_text('utf-8')) if path.exists() else {'schema': 1, 'units': 'metres', 'assets': {}}
    # Retired variants leave the manifest; their files are removed by hand, never by this script.
    manifest['assets'] = {k: v for k, v in manifest['assets'].items() if k in ASSETS}
    builders = {'ruin_chunks': chunks, 'ruin_slab': slab, 'ruin_wall': wall, 'ruin_beams': beams,
                'ruin_overgrowth': overgrowth, 'ruin_scrap': scrap}
    for name in names:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.context.scene.unit_settings.system = 'METRIC'
        bpy.context.preferences.filepaths.save_version = 0
        # Per-asset stream: rebuilding one asset never shifts another asset's rubble.
        parts = builders[name](Mesh(random.Random(f'{args.seed}:{name}')))
        mat = material(); objects = [mesh.object(part, mat) for part, mesh in parts.items()]
        bpy.context.view_layer.update()
        stats = {}
        for obj in objects:
            obj.select_set(True); obj.data.calc_loop_triangles()
            stats[obj.name] = {'triangles': len(obj.data.loop_triangles), 'vertices': len(obj.data.vertices)}
        glb = models/(name+'.glb')
        bpy.ops.export_scene.gltf(filepath=str(glb), export_format='GLB', use_selection=True,
                                  export_yup=True, export_animations=False, export_cameras=False, export_lights=False)
        points = [v.co for ob in objects for v in ob.data.vertices]
        bounds = {'min': [min(v[i] for v in points) for i in range(3)], 'max': [max(v[i] for v in points) for i in range(3)]}
        if not args.skip_render: render(previews/(name+'.png'), objects, args.resolution)
        bpy.ops.wm.save_as_mainfile(filepath=str(source/(name+'.blend')))
        manifest['assets'][name] = {'glb': 'res://assets/art/ruins/'+name+'.glb',
                                    'source': 'art/blender/ruins/'+name+'.blend', 'parts': stats,
                                    'bounds_blender': bounds, 'glb_bytes': glb.stat().st_size,
                                    'parameters': dict(SPECS), 'palette': dict(PALETTE),
                                    'collision': 'visual_only; scattered on client rubble ground; dig range stays 4m from the OSM building point'}
        path.write_text(json.dumps(manifest, indent=2)+'\n', 'utf-8')
        print('RUIN_ASSET_OK', name, stats, flush=True)


if __name__ == '__main__': main()
