"""Standalone, deterministic vegetation generator. Run with Blender --background.
Metres, ground-centred origins; flat-shaded vertex colours, one surface per part.
Never accesses the user's interactive Blender. Existing outputs require --overwrite.
"""
from __future__ import annotations
import argparse
import json
import math
import random
import sys
from pathlib import Path

import bpy
from mathutils import Vector

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ['wheat', 'wheat_lod', 'maize', 'oak', 'pine', 'dead_tree', 'stump',
          'oak_lod', 'pine_lod', 'dead_tree_lod']
PALETTE = {'bark': '66503B', 'bark_light': '887052', 'cut': 'C5A475',
           'leaf': '60834B', 'leaf_light': '819957', 'leaf_dark': '3F633F',
           'pine': '365F4D', 'pine_light': '517C59', 'pine_dark': '284C40',
           'straw': 'B4984F', 'grain': 'D9BC69', 'grain_light': 'ECD18A',
           'corn_leaf': '547A38', 'corn_light': '7C9845'}
SPECS = {'wheat_height': 1.05, 'wheat_stems': 5, 'maize_height': 1.9,
         'oak_height': 6.5, 'oak_clusters': 11, 'pine_height': 7.5,
         'pine_layers': 5, 'dead_height': 5.4, 'seed': 2718}


def rgba(key):
    h = PALETTE[key]
    def linear(v):
        v = int(v, 16) / 255
        return v / 12.92 if v < .04045 else ((v + .055) / 1.055) ** 2.4
    return tuple(linear(h[i:i+2]) for i in (0, 2, 4)) + (1,)


class Mesh:
    def __init__(self):
        self.vertices, self.faces, self.colours = [], [], []

    def add(self, verts, faces, colour):
        offset = len(self.vertices)
        self.vertices.extend(verts)
        self.faces.extend([tuple(offset + i for i in f) for f in faces])
        self.colours.extend([rgba(colour)] * len(faces))

    def branch(self, a, b, r0, r1, colour='bark', sides=7):
        a, b = Vector(a), Vector(b)
        axis = (b-a).normalized()
        u = axis.cross(Vector((0, 1, 0))).normalized()
        if u.length < .01: u = axis.cross(Vector((1, 0, 0))).normalized()
        v = axis.cross(u)
        verts = [p + r*(math.cos(i*math.tau/sides)*u + math.sin(i*math.tau/sides)*v)
                 for p, r in [(a, r0), (b, r1)] for i in range(sides)]
        faces = [(i, (i+1)%sides, (i+1)%sides+sides, i+sides) for i in range(sides)]
        faces += [tuple(reversed(range(sides))), tuple(range(sides, 2*sides))]
        self.add(verts, faces, colour)

    def leaf(self, base, angle, length, width, rise, colour):
        # Bent, ridged diamond. Material is double-sided; no duplicate faces or alpha.
        b = Vector(base); d = Vector((math.cos(angle), math.sin(angle), 0))
        side = Vector((-d.y, d.x, 0))
        mid = b + d*length*.48 + Vector((0, 0, rise*.75))
        tip = b + d*length + Vector((0, 0, rise*.4))
        verts = [b, mid-side*width/2, mid+Vector((0,0,width*.17)), mid+side*width/2, tip]
        faces = [(0,1,2), (0,2,3), (1,4,2), (2,4,3)]
        self.add(verts, faces, colour)

    def ellipsoid(self, center, scale, colour, rng, sides=7, rings=3):
        # Irregular low-poly crown or grain, with non-coplanar faceted rings.
        c, s = Vector(center), Vector(scale)
        verts = [c + Vector((0,0,-s.z))]
        for j in range(1, rings+1):
            phi = math.pi*j/(rings+1)
            for i in range(sides):
                theta = math.tau*i/sides + (j%2)*.19
                p = Vector((math.sin(phi)*math.cos(theta)*s.x,
                            math.sin(phi)*math.sin(theta)*s.y, -math.cos(phi)*s.z))
                verts.append(c + p*rng.uniform(.87,1.12))
        verts.append(c+Vector((0,0,s.z)))
        faces = [(0, 1+(i+1)%sides, 1+i) for i in range(sides)]
        for j in range(rings-1):
            a = 1+j*sides; b = a+sides
            for i in range(sides):
                k = (i+1)%sides
                faces.extend([(a+i,a+k,b+i),(a+k,b+k,b+i)])
        top = len(verts)-1; a = 1+(rings-1)*sides
        faces.extend([(a+i,a+(i+1)%sides,top) for i in range(sides)])
        self.add(verts, faces, colour)

    def object(self, name, material):
        data = bpy.data.meshes.new(name)
        # Root flare may slope below its base ring: clip only the ground plane.
        data.from_pydata([(v[0], v[1], max(0.0, v[2])) for v in self.vertices], [], self.faces)
        data.update()
        colour = data.color_attributes.new(name='Col', type='FLOAT_COLOR', domain='CORNER')
        for face, value in zip(data.polygons, self.colours):
            for idx in face.loop_indices: colour.data[idx].color = value
        data.materials.append(material)
        obj = bpy.data.objects.new(name, data)
        bpy.context.collection.objects.link(obj)
        return obj


def wheat(rng, low=False):
    mesh = Mesh()
    for stem in range(SPECS['wheat_stems']):
        angle = stem*2.4
        x, y = .15*math.cos(angle), .15*math.sin(angle)
        h = SPECS['wheat_height']*rng.uniform(.80,1.03)
        top = Vector((x*1.4,y*1.4,h*.78))
        mesh.branch((x,y,0), top, .013,.008,'straw',3 if low else 4)
        for j in range(2):
            mesh.leaf((x,y,h*(.25+j*.20)), angle+j*2.6, .25,.045,.16,'straw')
        if low:
            # Keep all five stalks and their footprint: simplifying to one stalk
            # makes whole distant tiles look visibly less densely planted.
            mesh.ellipsoid(top+Vector((0,0,.10)),(.050,.044,.15),'grain',rng,4,1)
        else:
            for j in range(4):
                for side in [-1,1]:
                    p = top + Vector((side*.033,0,j*.052))
                    mesh.ellipsoid(p, (.035,.036,.055), 'grain' if j%2 else 'grain_light',rng,4,1)
            mesh.branch(top+Vector((0,0,.14)),top+Vector((.02,0,.29)),.007,0,'grain_light',3)
    return {'crop':mesh}


def maize(rng):
    mesh=Mesh(); h=SPECS['maize_height']
    mesh.branch((0,0,0),(.04,0,h),.033,.009,'corn_leaf',6)
    for i in range(7):
        mesh.leaf((.02,0,.25+i*.19), i*2.5,.64-i*.038,.18,.28,
                  'corn_leaf' if i%2 else 'corn_light')
    for side in [-1,1]:
        mesh.ellipsoid((side*.09,0,.85+(side+1)*.18),(.066,.067,.22),'grain',rng,7,3)
        mesh.leaf((side*.06,0,.66+(side+1)*.18),0 if side>0 else math.pi,.18,.15,.6,'corn_light')
    for i in range(5):
        a=i*math.tau/5
        mesh.branch((.04,0,h-.07),(.04+math.cos(a)*.16,math.sin(a)*.16,h+.15),.012,.003,'grain',4)
    return {'crop':mesh}


def tree(kind, rng, low=False):
    trunk, crown = Mesh(), Mesh()
    sides = 5 if low else 8
    if kind=='pine':
        h=SPECS['pine_height']
        trunk.branch((0,0,0),(.04,0,h*.92),.27,.035,sides=sides)
        for i in range(3 if low else SPECS['pine_layers']):
            count=3 if low else SPECS['pine_layers']
            t=i/max(count-1,1); z=1.5+t*3.75; radius=1.9*(1-t*.69)
            # Lobed tier outline, not smooth stacked cones.
            n=7 if low else 11
            verts=[Vector((math.cos(j*math.tau/n)*radius*rng.uniform(.84,1.1),
                           math.sin(j*math.tau/n)*radius*rng.uniform(.84,1.1),z+rng.uniform(-.16,.16))) for j in range(n)]
            verts += [Vector((0,0,min(h,z+2.3))), Vector((0,0,z-.08))]
            faces=[]
            for j in range(n): faces.extend([(j,(j+1)%n,n),((j+1)%n,j,n+1)])
            crown.add(verts,faces,['pine_dark','pine','pine_light'][i%3])
    else:
        dead=kind=='dead_tree'; h=SPECS['dead_height'] if dead else SPECS['oak_height']
        trunk.branch((0,0,0),(.13,-.04,h*.40),.38,.23,sides=sides)
        trunk.branch((.13,-.04,h*.40),(-.14,.10,h*(.92 if dead else .78)),.23,.045,sides=sides)
        # Root flare is part of trunk; all exported parts retain the ground origin.
        for i in range(4):
            a=i*math.tau/4+.3
            trunk.branch((.03,0,.60),(.65*math.cos(a),.65*math.sin(a),.035),.17,.045,sides=5)
        count=(4 if low else 7) if dead else (5 if low else SPECS['oak_clusters'])
        for i in range(count):
            a=i*2.399; z=h*(.39+.36*i/max(count-1,1))
            reach=(1.9 if not dead else 1.55)*(1-.38*i/max(count-1,1))
            start=Vector((.03,0,z-.48)); end=Vector((math.cos(a)*reach,math.sin(a)*reach,z+.40))
            crown.branch(start,end,.13 if not dead else .095,.022,sides=5)
            if dead:
                tip=end+Vector((math.cos(a+.7)*.5,math.sin(a+.7)*.5,.58))
                crown.branch(end*.5+start*.5,tip,.046,.006,'bark_light',4)
            else:
                crown.ellipsoid(end,(1.22,1.06,1.14),['leaf_dark','leaf','leaf_light'][i%3],rng,
                                6 if low else 8,2 if low else 3)
        if not dead: crown.ellipsoid((-.1,.1,h-.80),(1.33,1.22,1.06),'leaf_light',rng,6 if low else 8,2 if low else 3)
    return {'trunk':trunk, 'crown':crown}


def stump():
    mesh=Mesh()
    mesh.branch((0,0,0),(0,0,.29),.39,.30,'bark',9)
    mesh.branch((0,0,.290),(0,0,.296),.253,.253,'cut',9)
    mesh.branch((0,0,.297),(0,0,.299),.145,.145,'bark_light',9)
    mesh.branch((0,0,.300),(0,0,.302),.12,.12,'cut',9)
    for i in range(4):
        a=i*math.tau/4+.3
        mesh.branch((0,0,.16),(.62*math.cos(a),.62*math.sin(a),.035),.12,.035,sides=5)
    return {'stump':mesh}


def material():
    mat=bpy.data.materials.new('Vegetation_VertexColour'); mat.use_nodes=True
    mat.diffuse_color=(.3,.4,.15,1)
    mat.use_backface_culling=False
    bsdf=mat.node_tree.nodes.get('Principled BSDF')
    bsdf.inputs['Roughness'].default_value=.94
    colour=mat.node_tree.nodes.new('ShaderNodeVertexColor'); colour.layer_name='Col'
    mat.node_tree.links.new(colour.outputs['Color'],bsdf.inputs['Base Color'])
    return mat


def render(path, objects, resolution):
    scene=bpy.context.scene
    scene.render.engine='CYCLES'; scene.cycles.samples=24; scene.cycles.use_denoising=True
    scene.render.resolution_x=resolution; scene.render.resolution_y=resolution
    scene.render.resolution_percentage=100
    scene.world=bpy.data.worlds.new('Studio'); scene.world.use_nodes=True
    scene.world.node_tree.nodes.get('Background').inputs['Color'].default_value=(.18,.23,.29,1)
    scene.world.node_tree.nodes.get('Background').inputs['Strength'].default_value=.65
    points=[v.co for ob in objects for v in ob.data.vertices]
    lo=Vector([min(v[i] for v in points) for i in range(3)])
    hi=Vector([max(v[i] for v in points) for i in range(3)])
    center=(lo+hi)/2; size=max(hi-lo)
    bpy.ops.object.camera_add(location=center+Vector((1.1,-1.7,1.05))*size)
    camera=bpy.context.object; camera.name='Preview_Camera'
    camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler()
    camera.data.type='ORTHO'; camera.data.ortho_scale=size*1.38; scene.camera=camera
    for at, energy in [((2,-3,5),850),((-3,1,3),650)]:
        bpy.ops.object.light_add(type='AREA',location=center+Vector(at)*size/2)
        lamp=bpy.context.object; lamp.data.energy=energy*(size/2)**2; lamp.data.shape='DISK'; lamp.data.size=size*2
        lamp.rotation_euler=(center-lamp.location).to_track_quat('-Z','Y').to_euler()
    scene.render.film_transparent=True
    scene.render.filepath=str(path); scene.render.image_settings.file_format='PNG'
    bpy.ops.render.render(write_still=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--asset',action='append',choices=ASSETS)
    parser.add_argument('--overwrite',action='store_true')
    parser.add_argument('--skip-render',action='store_true')
    parser.add_argument('--resolution',type=int,default=640)
    parser.add_argument('--output-root',type=Path,default=ROOT)
    parser.add_argument('--seed',type=int,default=SPECS['seed'])
    parser.add_argument('--wheat-stems',type=int,default=SPECS['wheat_stems'])
    args=parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if not bpy.app.background: raise RuntimeError('Requires isolated --background Blender')
    if not 1 <= args.wheat_stems <= 12: parser.error('--wheat-stems must be 1..12')
    SPECS.update(seed=args.seed,wheat_stems=args.wheat_stems)
    root=args.output_root.resolve(); models=root/'assets/art/vegetation'; source=root/'art/blender/vegetation'; previews=root/'art/previews/vegetation'
    for folder in [models,source,previews]: folder.mkdir(parents=True,exist_ok=True)
    names=args.asset or ASSETS
    for name in names:
        if not args.overwrite and any(p.exists() for p in [models/(name+'.glb'),source/(name+'.blend')]):
            raise FileExistsError(f'{name} exists: use --overwrite for deliberate rebuilds')
    (root/'art/.gdignore').touch()
    path=models/'manifest.json'
    manifest=json.loads(path.read_text('utf-8')) if path.exists() else {'schema':1,'units':'metres','assets':{}}
    for name in names:
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.context.scene.unit_settings.system='METRIC'
        bpy.context.preferences.filepaths.save_version=0
        rng=random.Random(args.seed)
        kind=name.removesuffix('_lod')
        parts=wheat(rng,name.endswith('_lod')) if kind=='wheat' else maize(rng) if kind=='maize' else stump() if kind=='stump' else tree(kind,rng,name.endswith('_lod'))
        mat=material(); objects=[mesh.object(part,mat) for part,mesh in parts.items()]
        bpy.context.view_layer.update()
        stats={}
        for obj in objects:
            obj.select_set(True); obj.data.calc_loop_triangles()
            stats[obj.name]={'triangles':len(obj.data.loop_triangles),'vertices':len(obj.data.vertices)}
        glb=models/(name+'.glb')
        bpy.ops.export_scene.gltf(filepath=str(glb),export_format='GLB',use_selection=True,
                                  export_yup=True,export_animations=False,export_cameras=False,export_lights=False)
        points=[v.co for ob in objects for v in ob.data.vertices]
        bounds={'min':[min(v[i] for v in points) for i in range(3)],'max':[max(v[i] for v in points) for i in range(3)]}
        if not args.skip_render: render(previews/(name+'.png'),objects,args.resolution)
        bpy.ops.wm.save_as_mainfile(filepath=str(source/(name+'.blend')))
        manifest['assets'][name]={'glb':'res://assets/art/vegetation/'+name+'.glb',
                                 'source':'art/blender/vegetation/'+name+'.blend','parts':stats,
                                 'bounds_blender':bounds,'glb_bytes':glb.stat().st_size,
                                 'parameters':dict(SPECS),'palette':dict(PALETTE),
                                 'collision':'visual_only; existing authority interaction distances unchanged'}
        path.write_text(json.dumps(manifest,indent=2)+'\n','utf-8')
        print('VEGETATION_ASSET_OK',name,stats,flush=True)


if __name__=='__main__': main()
