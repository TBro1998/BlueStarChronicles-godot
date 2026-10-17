"""Build first-wave BlueStarChronicles assets in an isolated background Blender.

blender --background --factory-startup --python tools/blender/build_batch_01.py -- --all
Use --asset ID for a targeted rebuild; existing generated outputs require --overwrite.
No third-party models, textures or add-ons. Units: metres; Blender +Y front / Godot -Z.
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
PALETTE = {
    'navy': ('152D3D', .45, .48), 'teal': ('367D82', .35, .4),
    'ivory': ('DBDDD0', .15, .55), 'steel': ('788D98', .72, .38),
    'dark': ('26313A', .25, .75), 'amber': ('E9AD44', .3, .42),
    'rust': ('9D563D', .6, .78), 'red': ('CE5849', .4, .5),
    'glass': ('67D6DC', .5, .2), 'skin': ('B88969', .0, .85),
    'green': ('596D46', .0, .95), 'leaf': ('8C9B60', .0, .95),
    'dry': ('B4A277', .0, .98), 'rock': ('777A75', .0, .95),
}
ASSETS = [
    'commander', 'resident_worker', 'resident_technician', 'resident_medic',
    'enemy_melee', 'enemy_wreck', 'rifle', 'cutter', 'hammer', 'repair_tool',
    'scrap_store', 'processing_station', 'delivery_point', 'foundation',
    'construction_frame', 'construction_props', 'scrap_small', 'scrap_medium',
    'scrap_large', 'alloy', 'crate_raw', 'crate_finished', 'crate_general',
    'pallet', 'rack', 'rock_small', 'rock_medium', 'rock_large',
    'bush_a', 'bush_b', 'grass_sparse', 'grass_dense', 'grass_dry',
]
MATS = {}
PARTS = []
RIG = None
SOCKETS = []
COLLISION = []
ANIMATIONS = []


def linear(v):
    v = int(v, 16) / 255
    return v / 12.92 if v < .04045 else ((v + .055) / 1.055) ** 2.4


def reset(name):
    global MATS, PARTS, RIG, SOCKETS, COLLISION, ANIMATIONS
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.name = name
    scene.unit_settings.system = 'METRIC'
    scene.unit_settings.scale_length = 1
    scene.render.fps = 24
    PARTS, SOCKETS, COLLISION, ANIMATIONS = [], [], [], []
    RIG = None
    MATS = {}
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


def finish(obj, name, mat, bone=None, bevel=0):
    obj.name = name
    obj.data.materials.append(MATS[mat])
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    if bevel:
        mod = obj.modifiers.new('Edge chamfer', 'BEVEL')
        mod.width = bevel
        mod.segments = 1
        bpy.context.view_layer.objects.active = obj
        bpy.ops.object.modifier_apply(modifier=mod.name)
    if bone:
        group = obj.vertex_groups.new(name=bone)
        group.add(list(range(len(obj.data.vertices))), 1.0, 'REPLACE')
    PARTS.append(obj)
    return obj


def box(name, at, size, mat='steel', bone=None, bevel=.025, rot=None):
    bpy.ops.mesh.primitive_cube_add(size=1, location=at)
    obj = bpy.context.object
    obj.scale = size
    if rot: obj.rotation_euler = rot
    return finish(obj, name, mat, bone, min(bevel, min(size)/4))


def cyl(name, at, radius, depth, mat='steel', bone=None, axis='Z', vertices=10):
    bpy.ops.mesh.primitive_cylinder_add(vertices=vertices, radius=radius, depth=depth, location=at)
    obj = bpy.context.object
    if axis == 'Y': obj.rotation_euler.x = math.pi / 2
    if axis == 'X': obj.rotation_euler.y = math.pi / 2
    return finish(obj, name, mat, bone)


def ico(name, at, size, mat, seed=0, bone=None):
    bpy.ops.mesh.primitive_ico_sphere_add(subdivisions=1, radius=1, location=at)
    obj = bpy.context.object
    rng = random.Random(seed)
    for v in obj.data.vertices: v.co *= rng.uniform(.83, 1.16)
    obj.scale = size
    return finish(obj, name, mat, bone)


def beam(name, a, b, width, mat='steel', bone=None):
    a, b = Vector(a), Vector(b)
    obj = box(name, (a+b)/2, (width, width, (b-a).length), mat, bone, width*.12)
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


def rig(bones):
    global RIG
    arm = bpy.data.armatures.new('BSC_Skeleton')
    RIG = bpy.data.objects.new('Rig', arm)
    bpy.context.collection.objects.link(RIG)
    bpy.context.view_layer.objects.active = RIG
    RIG.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    for name, head, tail, parent in bones:
        bone = arm.edit_bones.new(name)
        bone.head, bone.tail = head, tail
        if parent: bone.parent = arm.edit_bones[parent]
    bpy.ops.object.mode_set(mode='OBJECT')
    RIG.select_set(False)
    for bone in RIG.pose.bones: bone.rotation_mode = 'XYZ'
    return RIG


def human(kind):
    bones = [('root', (0,0,0), (0,0,.2), None),
             ('hips', (0,0,.85), (0,0,1.04), 'root'),
             ('spine', (0,0,1.04), (0,0,1.40), 'hips'),
             ('head', (0,0,1.40), (0,0,1.74), 'spine')]
    for side, x in [('l', .29), ('r', -.29)]:
        bones += [('upper_arm_'+side, (x,0,1.40), (x,0,1.10), 'spine'),
                  ('forearm_'+side, (x,0,1.10), (x,0,.83), 'upper_arm_'+side),
                  ('hand_'+side, (x,0,.83), (x,0,.74), 'forearm_'+side),
                  ('thigh_'+side, (x*.5,0,.89), (x*.5,0,.49), 'hips'),
                  ('shin_'+side, (x*.5,0,.49), (x*.5,0,.13), 'thigh_'+side),
                  ('foot_'+side, (x*.5,0,.13), (x*.5,.18,.09), 'shin_'+side)]
    bones += [('weapon_socket', (-.29,0,.78), (-.29,.12,.78), 'hand_r'),
              ('cargo_socket', (0,.39,1.0), (0,.5,1.0), 'spine'),
              ('back_socket', (0,-.20,1.25), (0,-.30,1.25), 'spine')]
    rig(bones)
    coat = {'commander':'ivory','resident_worker':'amber','resident_technician':'teal','resident_medic':'ivory'}[kind]
    trim = 'teal' if kind == 'commander' else ('red' if kind == 'resident_medic' else 'ivory')
    box('Pelvis', (0,0,.91), (.43,.29,.22), 'navy', 'hips')
    box('Torso suit', (0,0,1.22), (.48,.30,.49), coat, 'spine', .06)
    box('Chest armor', (0,.173,1.27), (.37,.09,.27), trim, 'spine')
    box('Belt', (0,.02,1.005), (.46,.34,.08), 'dark', 'hips', .012)
    box('Buckle', (0,.204,1.005), (.095,.035,.07), 'amber', 'hips', .005)
    for x in [-.15,.15]:
        box('Utility pouch', (x,.203,1.065), (.10,.10,.11), 'navy', 'spine', .012)
    box('Neck', (0,0,1.49), (.15,.18,.12), 'dark', 'head')
    box('Head', (0,.01,1.63), (.29,.28,.29), 'skin', 'head', .045)
    if kind == 'commander':
        box('Helmet shell', (0,-.01,1.67), (.36,.32,.31), 'ivory', 'head', .07)
        box('Blue visor', (0,.17,1.655), (.29,.07,.125), 'glass', 'head', .025)
        box('Chin guard', (0,.15,1.535), (.28,.10,.09), 'navy', 'head')
        cyl('Comms', (.205,-.02,1.665), .085,.07, 'teal','head', 'X')
        box('Backpack', (0,-.24,1.25), (.32,.20,.38), 'teal','spine',.035)
        for x in [-.1,.1]: cyl('Oxygen', (x,-.36,1.24), .065,.29,'steel','spine')
    elif kind == 'resident_worker':
        box('Hardhat', (0,-.015,1.76), (.35,.32,.13), 'amber','head',.04)
        box('Hardhat brim', (0,.05,1.71), (.39,.39,.04), 'amber','head',.01)
    elif kind == 'resident_technician':
        box('Hair', (0,-.03,1.77), (.30,.25,.12), 'dark','head',.04)
        box('Goggles', (0,.16,1.66), (.27,.045,.07), 'glass','head',.01)
        box('Tool pack', (0,-.22,1.24), (.28,.16,.31), 'navy','spine')
    else:
        box('Cap', (0,0,1.77), (.32,.30,.10), 'ivory','head')
        # Non-cross neutral rescue marking: two red bars.
        for x in [-.07,.07]: box('Rescue stripe', (x,.229,1.27), (.04,.014,.19),'red','spine',.003)
        box('Medical satchel', (.30,-.05,1.03), (.16,.24,.25),'red','hips')
    for side, x in [('l',.29),('r',-.29)]:
        box('Shoulder '+side,(x,0,1.40),(.20,.33,.19),trim,'upper_arm_'+side,.04)
        box('Sleeve '+side,(x,0,1.25),(.17,.23,.27),coat,'upper_arm_'+side,.035)
        cyl('Elbow '+side,(x,0,1.10),.085,.20,'dark','forearm_'+side,'X')
        box('Bracer '+side,(x,0,.97),(.16,.22,.24),'navy','forearm_'+side)
        box('Glove '+side,(x,.005,.80),(.15,.18,.14),'dark','hand_'+side)
        box('Trouser '+side,(x*.5,0,.70),(.19,.25,.35),'navy','thigh_'+side)
        box('Kneepad '+side,(x*.5,.135,.48),(.18,.075,.17),trim,'shin_'+side)
        box('Shin '+side,(x*.5,0,.32),(.165,.22,.28),coat,'shin_'+side)
        box('Boot '+side,(x*.5,.065,.10),(.21,.36,.20),'dark','foot_'+side)
        box('Sole '+side,(x*.5,.067,.035),(.22,.37,.06),'steel','foot_'+side,.009)
    if kind == 'commander':
        # Weapon model follows the right hand; standalone rifle uses the same builder.
        first = len(PARTS)
        rifle(offset=(-.29,0,.78), bone='hand_r', scaled=.8)
        # In the hanging-hand rest pose the barrel points down. Raising the arm
        # then brings the rifle level, instead of aiming it into the sky.
        from mathutils import Matrix
        pivot = Vector((-.29,0,.78))
        rotate = Matrix.Rotation(-math.pi/2, 4, 'X')
        for obj in PARTS[first:]:
            obj.location = pivot + rotate.to_3x3() @ (obj.location-pivot)
            obj.rotation_euler = (rotate.to_3x3() @ obj.rotation_euler.to_matrix()).to_euler()
    collider((.7,.55,1.8))
    animate_human(kind)


def rifle(offset=(0,0,0), bone=None, scaled=1.0):
    def b(name, p, size, mat):
        return box(name, tuple(offset[i]+p[i]*scaled for i in range(3)), tuple(v*scaled for v in size),mat,bone,.01)
    b('Receiver',(0,.13,.05),(.13,.35,.16),'navy')
    b('Stock',(0,-.14,.06),(.12,.22,.13),'teal')
    b('Grip',(0,.015,-.06),(.075,.085,.19),'dark')
    b('Barrel',(0,.40,.05),(.07,.25,.07),'steel')
    b('Muzzle',(0,.54,.05),(.11,.06,.11),'dark')
    b('Sight',(0,.12,.16),(.06,.10,.05),'amber')
    if bone is None:
        socket('GripSocket',(0,0,0)); socket('MuzzleSocket',(0,.58,.05))


def animate_human(kind):
    clips = ['idle','walk','aim','shoot','hit','death'] if kind == 'commander' else ['idle','walk','carry_walk','pickup','putdown','process','build','evade']
    for clip in clips:
        frames = 25 if clip not in ['hit','shoot'] else 9
        loop = clip in ['idle','walk','carry_walk','aim','process','build','evade']
        action = bpy.data.actions.new(clip)
        RIG.animation_data_create()
        RIG.animation_data.action = action
        for frame in range(1,frames+1, 2):
            t = (frame-1)/(frames-1)
            wave = math.sin(t*2*math.pi)
            for p in RIG.pose.bones:
                p.rotation_euler = (0,0,0); p.location = (0,0,0)
            def turn(n, x=0, y=0, z=0):
                # Downward limb bones have a different rest basis from upright
                # spine bones. Author forward-reaching angles consistently.
                if n.startswith(('upper_arm', 'forearm')) or n in ['spine','head']: x = -x
                RIG.pose.bones[n].rotation_euler = (x,y,z)
            RIG.pose.bones['spine'].scale = (1,1,1)
            if clip == 'idle':
                turn('spine',.015*wave); turn('head',0,.03*wave)
            if clip in ['walk','carry_walk','evade']:
                fast = 1.5 if clip == 'evade' else 1
                for side, sign in [('l',1),('r',-1)]:
                    turn('thigh_'+side,.48*wave*sign*fast)
                    turn('shin_'+side,max(0,-wave*sign)*.6*fast)
                    turn('upper_arm_'+side,-.38*wave*sign)
                RIG.pose.bones['root'].location.z = .025*(1-math.cos(t*4*math.pi))
                if clip == 'evade': turn('spine',.20)
            if clip == 'carry_walk':
                for side in ['l','r']: turn('upper_arm_'+side,-.6); turn('forearm_'+side,-.9)
            if clip in ['aim','shoot']:
                turn('upper_arm_r',-1.45); turn('forearm_r',-.10)
                turn('upper_arm_l',-1.15,0,-.28); turn('forearm_l',-.65)
                if clip == 'shoot':
                    turn('spine',-.10*math.sin(math.pi*t)); turn('upper_arm_r',-1.45-.17*math.sin(math.pi*t))
            if clip in ['pickup','putdown']:
                bend = math.sin(math.pi*t)*.55
                turn('spine',bend)
                for side in ['l','r']: turn('upper_arm_'+side,-.9*math.sin(math.pi*t)); turn('shin_'+side,.25*math.sin(math.pi*t))
            if clip in ['process','build']:
                turn('spine',.13)
                turn('upper_arm_r',-1.1-.6*wave); turn('forearm_r',-.35)
                turn('upper_arm_l',-.8); turn('forearm_l',-.6)
            if clip == 'hit': turn('spine',-.28*math.sin(math.pi*t)); turn('head',-.12*math.sin(math.pi*t))
            if clip == 'death':
                turn('root',-math.pi/2*t)
                RIG.pose.bones['root'].location.z = .13*t
                turn('upper_arm_l',-.4*t); turn('upper_arm_r',-.6*t)
            for p in RIG.pose.bones:
                p.keyframe_insert('rotation_euler', frame=frame, group=p.name)
                p.keyframe_insert('location', frame=frame, group=p.name)
        action.use_fake_user = True
        track = RIG.animation_data.nla_tracks.new(); track.name = clip
        track.strips.new(clip,1,action)
        track.mute = True
        ANIMATIONS.append({'name':clip,'loop':loop,'duration':(frames-1)/24})
    RIG.animation_data.action = None
    for p in RIG.pose.bones: p.rotation_euler=(0,0,0); p.location=(0,0,0)


def enemy(wreck=False):
    rig([('root',(0,0,0),(0,0,.2),None),('core',(0,0,.75),(0,0,1.25),'root'),
         ('leg_l',(.52,0,.86),(.63,0,.16),'root'),('leg_r',(-.52,0,.86),(-.63,0,.16),'root'),
         ('claw_l',(.62,.12,1.1),(.62,.75,.8),'core'),('claw_r',(-.62,.12,1.1),(-.62,.75,.8),'core')])
    ico('Armored core',(0,0,1.12),(.62,.48,.49),'navy',bone='core')
    box('Top red plate',(0,-.03,1.45),(.65,.60,.11),'red','core')
    box('Sensor slit',(0,.445,1.20),(.50,.09,.10),'amber','core')
    box('Sensor brow',(0,.45,1.31),(.59,.14,.09),'steel','core')
    for sign,side in [(1,'l'),(-1,'r')]:
        x=.56*sign
        cyl('Hip joint',(x,0,.88),.17,.19,'steel','leg_'+side,'X')
        beam('Leg strut',(x,0,.83),(x*1.16,-.1,.30),.19,'red','leg_'+side)
        box('Crawler foot',(x*1.16,.07,.15),(.40,.65,.30),'dark','leg_'+side)
        for y in [-.14,.08,.3]: box('Foot tread',(x*1.16,y,.29),(.43,.07,.07),'steel','leg_'+side,.009)
        cyl('Claw joint',(x,.16,1.1),.14,.2,'steel','claw_'+side,'X')
        beam('Pincer arm',(x,.15,1.1),(x,.66,.82),.16,'red','claw_'+side)
        for dx in [-.12,.12]: beam('Pincer tine',(x+dx,.64,.83),(x+dx*.35,1.02,.71),.09,'ivory','claw_'+side)
    socket('TargetSocket',(0,0,1.1)); collider((1.6,1.4,1.55))
    if wreck:
        # Apply a damaged, tilted rest shape; no live rig in the wreck export.
        for obj in PARTS:
            obj.location.z *= .45
            obj.rotation_euler.y += .38
        return
    for clip in ['idle','move','attack','hit','destroy']:
        action=bpy.data.actions.new(clip); RIG.animation_data_create(); RIG.animation_data.action=action
        for frame in range(1,26,2):
            t=(frame-1)/24; w=math.sin(t*math.tau)
            for p in RIG.pose.bones: p.rotation_euler=(0,0,0); p.location=(0,0,0)
            if clip=='idle': RIG.pose.bones['core'].rotation_euler.z=.04*w
            if clip=='move':
                RIG.pose.bones['leg_l'].rotation_euler.x=.30*w; RIG.pose.bones['leg_r'].rotation_euler.x=-.30*w
                RIG.pose.bones['core'].location.z=.035*(1-math.cos(t*4*math.pi))
            if clip=='attack':
                for side in ['l','r']: RIG.pose.bones['claw_'+side].rotation_euler.x=-.8*math.sin(math.pi*t)
                RIG.pose.bones['core'].rotation_euler.x=.2*math.sin(math.pi*t)
            if clip=='hit': RIG.pose.bones['core'].rotation_euler.y=.22*math.sin(math.pi*t)
            if clip=='destroy':
                RIG.pose.bones['root'].rotation_euler.y=.9*t; RIG.pose.bones['root'].location.z=-.40*t
                for side in ['l','r']: RIG.pose.bones['claw_'+side].rotation_euler.x=t
            for p in RIG.pose.bones:
                p.keyframe_insert('rotation_euler',frame=frame,group=p.name); p.keyframe_insert('location',frame=frame,group=p.name)
        action.use_fake_user=True
        track=RIG.animation_data.nla_tracks.new(); track.name=clip; track.strips.new(clip,1,action); track.mute=True
        ANIMATIONS.append({'name':clip,'duration':1,'loop':clip in ['idle','move']})
    RIG.animation_data.action=None
    for p in RIG.pose.bones: p.rotation_euler=(0,0,0); p.location=(0,0,0)


def crate(kind='raw', at=(0,0,0), scale=1):
    accent={'raw':'amber','finished':'teal','general':'ivory'}[kind]
    def b(n,p,s,m): return box(n,tuple(at[i]+p[i]*scale for i in range(3)),tuple(v*scale for v in s),m,bevel=.018*scale)
    b('Cargo body',(0,0,.27),(.62,.48,.54),'navy')
    b('Lid',(0,0,.56),(.66,.52,.07),accent)
    for x in [-.27,.27]: b('Corner reinforcement',(x,0,.27),(.08,.53,.53),'steel')
    for y in [-.255,.255]:
        b('Handle',(0,y,.37),(.23,.035,.07),'dark')
        b('Cargo label',(0,y,.22),(.24,.04,.12),accent)
    b('Latch',(0,.28,.49),(.08,.045,.13),'amber')


def pallet(at=(0,0,0)):
    for x in [-.48,0,.48]: box('Pallet foot',(at[0]+x,at[1],at[2]+.055),(.14,.86,.11),'dark')
    for y in [-.34,-.17,0,.17,.34]: box('Pallet slat',(at[0],at[1]+y,at[2]+.14),(1.15,.135,.07),'steel',bevel=.009)


def rack():
    for x in [-.72,.72]:
        for y in [-.33,.33]: box('Rack upright',(x,y,1.0),(.10,.10,2.0),'teal')
    for z in [.13,.85,1.58]:
        box('Shelf',(0,0,z),(1.5,.76,.08),'steel')
        box('Shelf front',(0,.4,z),(1.58,.08,.12),'amber')
    beam('Rack diagonal',(-.72,-.34,.16),(.72,-.34,1.94),.055,'navy')
    crate('raw',(-.36,0,.89),.85); crate('finished',(.36,0,.17),.85)
    collider((1.6,.85,2.0))


def foundation():
    box('Concrete foundation',(0,0,.11),(3.9,1.9,.22),'dark',bevel=.045)
    box('Deck',(0,0,.235),(3.82,1.82,.07),'steel',bevel=.014)
    for x in [-1.83,1.83]:
        for y in [-.83,.83]: cyl('Anchor bolt',(x,y,.30),.065,.06,'amber',vertices=6)


def narrow(asset, factor, collider_size):
    """Scale the finished asset on X about the origin and restate its box proxy.

    The building art was authored for the old 4x2m footprint. Since 2026-10-17 a
    building occupies one 2x2m cell, so the authored width is compressed to fit
    instead of hand-editing every dimension in the helpers above. Sockets move
    with the geometry; the collider is restated rather than scaled so the
    authority's 2x2x2m box stays exact.
    """
    for obj in PARTS:
        # finish() applies scale only, so a rotated part (the hazard dashes) still
        # carries its rotation on the node. Bake rotation into the mesh first:
        # a node-level scale would be lost when combine() joins the parts, and
        # scaling raw vertex data would misfit every rotated box.
        bpy.ops.object.select_all(action='DESELECT')
        obj.select_set(True)
        bpy.context.view_layer.objects.active = obj
        bpy.ops.object.transform_apply(location=False, rotation=True, scale=True)
        for vertex in obj.data.vertices:
            vertex.co.x *= factor
        obj.location.x *= factor
    for entry in SOCKETS:
        entry['blender_position'][0] *= factor
    COLLISION.append({'type': 'box', 'size': list(collider_size),
                      'center': [0, 0, collider_size[2]/2]})


def frame():
    foundation()
    for x in [-1.7,1.7]:
        for y in [-.72,.72]:
            box('Frame post',(x,y,1.0),(.15,.15,1.75),'teal')
            box('Post foot',(x,y,.35),(.25,.25,.15),'amber')
    for y in [-.72,.72]:
        box('Roof beam',(0,y,1.87),(3.55,.17,.18),'teal')
    for x in [-1.7,1.7]: box('Roof crossbeam',(x,0,1.87),(.17,1.55,.18),'steel')
    beam('Rear brace',(-1.62,-.72,.4),(-.4,-.72,1.78),.075,'steel')


def stripes(at, count=7):
    for i in range(count):
        box('Hazard dash',(at[0]+i*.22,at[1],at[2]),(.115,.12,.022),'amber',bevel=.004,rot=(0,0,-.35))


def store():
    frame()
    for x in [-1.12,-.55,.02,.59,1.16]: box('Roof panel',(x,-.18,1.98),(.54,1.25,.12),'teal')
    box('Rear wall',(0,-.81,1.08),(3.5,.08,1.35),'navy')
    for x in [-1.76,1.76]: box('Side panel',(x,-.04,.84),(.085,1.49,1.10),'teal')
    box('Roof stripe',(0,.40,2.05),(2.9,.14,.03),'ivory',bevel=.005)
    box('Roof vent',(-.8,-.25,2.12),(.69,.55,.17),'dark')
    for x in [-1.03,-.88,-.73,-.58]: box('Vent fin',(x,-.25,2.215),(.06,.49,.025),'steel',bevel=.004)
    # Top-down storage symbol: three amber bars, no external font dependency.
    for x in [.47,.73,.99]: box('Storage ID',(x,-.17,2.055),(.16,.62,.025),'amber',bevel=.004)
    pallet((-.82,0,.28)); crate('raw',(-.86,.07,.46),1.2); crate('finished',(.66,-.05,.28),1.25)
    stripes((-1.42,.83,.285),13)
    socket('DeliverySocket',(0,1.3,0)); socket('WorkSocket',(2.8,0,0))
    # Authored 4m wide; one 2x2m cell now, so halve X and restate the proxy.
    # The collider keeps a small margin inside the 2m cell so neighbours never touch.
    narrow('scrap_store', 0.5, (1.94, 1.94, 2))


def processing():
    for x in [-.64,.64]:
        for y in [-.36,.36]: box('Bench leg',(x,y,.43),(.12,.12,.86),'navy')
    box('Bench top',(0,0,.92),(1.5,.95,.14),'steel')
    box('Press base',(.33,0,1.05),(.53,.59,.12),'teal')
    for x in [.08,.60]: cyl('Press rail',(x,-.12,1.38),.045,.70,'steel')
    box('Press crossbar',(.34,-.12,1.73),(.67,.29,.14),'teal')
    cyl('Hydraulic ram',(.34,-.12,1.48),.085,.40,'dark')
    box('Press head',(.34,-.08,1.22),(.43,.43,.12),'amber')
    box('Control console',(-.49,-.15,1.12),(.28,.27,.29),'navy')
    box('Display',(-.49,.0,1.16),(.19,.025,.11),'glass')
    cyl('Stop button',(-.48,.02,1.05),.034,.025,'red',axis='Y')
    box('Vise',(-.33,.25,1.05),(.28,.18,.16),'steel')
    stripes((-.59,.42,1.0),6)
    socket('OperatorSocket',(0,1.05,0)); socket('ToolSocket',(-.33,.25,1.18)); socket('OutputSocket',(-.58,0,1.03))
    collider((1.5,.95,1.0))


def delivery():
    box('Unloading base',(0,0,.12),(2.1,1.7,.24),'navy')
    box('Unload deck',(0,0,.25),(1.95,1.56,.05),'steel')
    for x in [-.95,.95]: box('Edge rail',(x,0,.31),(.08,1.6,.09),'amber')
    stripes((-.75,.69,.29),7)
    pallet((-.12,-.1,.28)); crate('general',(-.30,-.14,.46))
    cyl('Beacon post',(.83,-.60,.96),.06,1.4,'steel')
    cyl('Beacon housing',(.83,-.60,1.65),.14,.14,'navy')
    cyl('Beacon lens',(.83,-.60,1.81),.11,.21,'glass')
    socket('UnloadSocket',(0,1.2,0)); collider((2.1,1.7,.3))


def construction_props():
    for i in range(5): box('Steel beams',(-.25,i*.16-.3,.12),(1.65,.12,.17),'rust')
    for i in range(3): box('Plate stack',(.30,0,.26+i*.045),(.76,.67,.04),'steel',bevel=.006)
    for x in [-1.0,1.0]:
        for y in [-.34,.34]: cyl('Scaffold pole',(x,y,.82),.033,1.64,'steel')
    for z in [.65,1.35]: box('Scaffold plank',(0,0,z),(2.16,.80,.06),'amber')
    beam('Scaffold brace',(-1,-.34,.10),(1,-.34,1.60),.035,'steel')
    socket('CraneSocket',(0,0,1.5)); collider((2.2,.85,1.65))


def scrap(kind):
    seed={'small':12,'medium':23,'large':34}[kind]
    count={'small':12,'medium':24,'large':40}[kind]
    radius={'small':.46,'medium':.80,'large':1.2}[kind]
    rng=random.Random(seed)
    for i in range(count):
        ang=rng.random()*math.tau; r=radius*math.sqrt(rng.random())
        h=.08+(1-r/radius)*radius*.50
        at=(math.cos(ang)*r,math.sin(ang)*r,h)
        mat=['steel','rust','navy'][i%3]
        if i%3==0:
            obj=cyl('Broken pipe',at,.08,rng.uniform(.30,.60),mat,vertices=7)
            obj.rotation_euler=(rng.uniform(.8,1.5),rng.random(),ang)
        else:
            box('Salvaged plate',at,(rng.uniform(.20,.50),rng.uniform(.16,.34),.055),mat,bevel=.007,rot=(rng.uniform(-.35,.35),rng.uniform(-.35,.35),ang))
    collider((radius*2.4,radius*2.4,radius*.9))


def nature(name):
    seed=ASSETS.index(name); rng=random.Random(seed)
    if name.startswith('rock'):
        s={'rock_small':.38,'rock_medium':.72,'rock_large':1.15}[name]
        ico('Weathered rock',(0,0,s*.43),(s,s*.74,s*.65),'rock',seed)
        ico('Rock shoulder',(s*.4,-s*.2,s*.25),(s*.52,s*.49,s*.35),'rock',seed+1)
        # Bake vertices above ground; uneven undersides otherwise float or clip.
        collider((s*2,s*1.5,s*1.1))
    elif name.startswith('bush'):
        for i in range(7):
            a=i*math.tau/7; x=math.cos(a)*.30; y=math.sin(a)*.30
            beam('Branch',(0,0,.08),(x,y,.43),.035,'dry')
            ico('Foliage',(x,y,.41+rng.random()*.15),(.35,.30,.31),'green' if i%2 else 'leaf',seed+i)
    else:
        count=9 if name=='grass_sparse' else 22
        for i in range(count):
            x=rng.uniform(-.33,.33); y=rng.uniform(-.33,.33); h=rng.uniform(.20,.47)
            # Closed low-poly bent blade: readable from every rotating camera angle.
            vertices=[(x-.027,y,0),(x+.027,y,0),(x+.02,y+.015,h*.52),(x+.10,y+.04,h),
                      (x-.02,y+.015,h*.52),(x,y-.025,h*.4)]
            faces=[(0,1,2,4),(4,2,3),(1,5,2),(2,5,3),(3,5,4),(4,5,0),(0,5,1)]
            mesh=bpy.data.meshes.new('Blade'); mesh.from_pydata(vertices,[],faces); mesh.update()
            obj=bpy.data.objects.new('Grass blade',mesh); bpy.context.collection.objects.link(obj)
            bpy.context.view_layer.objects.active=obj
            finish(obj,'Grass blade','dry' if name=='grass_dry' else ('leaf' if i%3 else 'green'))


def build(name):
    if name=='commander' or name.startswith('resident_'): human(name)
    elif name.startswith('enemy'): enemy(name=='enemy_wreck')
    elif name=='rifle': rifle()
    elif name in ['cutter','hammer','repair_tool']:
        box('Handle',(0,0,.15),(.075,.09,.30),'dark')
        if name=='hammer': box('Hammer head',(0,0,.35),(.36,.14,.14),'steel')
        if name=='cutter':
            box('Cutter housing',(0,0,.32),(.18,.18,.23),'teal'); cyl('Cutting disk',(0,.15,.39),.16,.035,'steel',axis='Y')
        if name=='repair_tool':
            box('Repair body',(0,0,.32),(.14,.18,.20),'amber'); cyl('Driver tip',(0,.15,.33),.035,.24,'steel',axis='Y')
        socket('GripSocket',(0,0,.15)); socket('ToolTip',(0,.23,.36))
    elif name=='scrap_store': store()
    elif name=='processing_station': processing()
    elif name=='delivery_point': delivery()
    elif name=='foundation': foundation(); collider((4,2,.3))
    elif name=='construction_frame': frame(); collider((4,2,2))
    elif name=='construction_props': construction_props()
    elif name.startswith('scrap_'): scrap(name.split('_')[1])
    elif name=='alloy':
        for x in [-.16,.16]: box('Alloy ingot',(x,0,.12),(.28,.52,.24),'steel',bevel=.05)
        box('Stamped band',(0,0,.27),(.62,.09,.025),'teal',bevel=.004); collider((.62,.54,.29))
    elif name.startswith('crate_'):
        crate(name.split('_')[1]); socket('CarrySocket',(0,0,.27)); collider((.66,.55,.60))
    elif name=='pallet': pallet(); collider((1.15,.86,.18))
    elif name=='rack': rack()
    else: nature(name)


def combine(name):
    global RIG
    bpy.ops.object.select_all(action='DESELECT')
    for obj in PARTS: obj.select_set(True)
    bpy.context.view_layer.objects.active=PARTS[0]
    bpy.ops.object.join()
    mesh=bpy.context.object; mesh.name=name+'_mesh'
    bpy.context.scene.cursor.location=(0,0,0)
    bpy.ops.object.origin_set(type='ORIGIN_CURSOR')
    bpy.ops.object.transform_apply(location=True,rotation=True,scale=True)
    if name=='enemy_wreck':
        bpy.data.objects.remove(RIG,do_unlink=True); RIG=None
    if RIG:
        mesh.parent=RIG
        modifier=mesh.modifiers.new('Rigid segmented skin','ARMATURE'); modifier.object=RIG
    if not RIG and (name.startswith('rock') or name == 'enemy_wreck' or name.startswith('scrap') and name!='scrap_store'):
        low=min(v.co.z for v in mesh.data.vertices)
        for v in mesh.data.vertices: v.co.z-=low
    mesh.data.calc_loop_triangles()
    mesh['asset_id']=name; mesh['author']='BlueStarChronicles procedural art'; mesh['unit']='metre'
    # Collapse duplicated material slots left by joining many primitives.
    original=list(mesh.data.materials)
    unique=list(dict.fromkeys(original))
    indices=[unique.index(original[p.material_index]) for p in mesh.data.polygons]
    mesh.data.materials.clear()
    for mat in unique: mesh.data.materials.append(mat)
    for p, index in zip(mesh.data.polygons,indices): p.material_index=index
    return mesh


def render_preview(name, mesh, path, resolution):
    scene=bpy.context.scene
    # Eevee render setup stays only in the source .blend, never in exported GLB.
    scene.render.engine='CYCLES'; scene.cycles.samples=20
    scene.cycles.use_denoising=True
    scene.render.resolution_x=resolution; scene.render.resolution_y=resolution
    scene.render.resolution_percentage=100
    scene.world=bpy.data.worlds.new('Studio world'); scene.world.use_nodes=True
    scene.world.node_tree.nodes.get('Background').inputs['Color'].default_value=(.13,.18,.23,1)
    scene.world.node_tree.nodes.get('Background').inputs['Strength'].default_value=.55
    corners=[mesh.matrix_world @ Vector(corner) for corner in mesh.bound_box]
    lo=Vector([min(v[i] for v in corners) for i in range(3)])
    hi=Vector([max(v[i] for v in corners) for i in range(3)])
    center=(lo+hi)/2; diameter=max(hi-lo)
    bpy.ops.object.camera_add(location=center+Vector((1.25,1.6,1.25))*max(diameter,1))
    camera=bpy.context.object; camera.name='Preview_Camera'
    camera.rotation_euler=(center-camera.location).to_track_quat('-Z','Y').to_euler()
    camera.data.type='ORTHO'; camera.data.ortho_scale=max(diameter*1.55,.8); scene.camera=camera
    for n,loc,power,size in [('Key',(2,3,5),650,5),('Rim',(-3,-2,4),450,3)]:
        bpy.ops.object.light_add(type='AREA',location=center+Vector(loc)*max(diameter/2,1))
        light=bpy.context.object; light.name='Preview_'+n
        light.data.energy=power*max(diameter/2,1)**2; light.data.shape='DISK'; light.data.size=size
        light.rotation_euler=(center-light.location).to_track_quat('-Z','Y').to_euler()
    scene.render.film_transparent=True
    scene.render.image_settings.file_format='PNG'
    scene.render.filepath=str(path)
    bpy.ops.render.render(write_still=True)


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--all',action='store_true'); parser.add_argument('--asset',choices=ASSETS,action='append')
    parser.add_argument('--overwrite',action='store_true'); parser.add_argument('--skip-render',action='store_true')
    parser.add_argument('--resolution',type=int,default=480)
    parser.add_argument('--output-root',type=Path,default=ROOT)
    args=parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if not bpy.app.background: raise RuntimeError('Use a separate --background Blender process; never modify an interactive scene.')
    names=ASSETS if args.all else (args.asset or [])
    if not names: parser.error('Pass --all or --asset ID')
    out=args.output_root.resolve()
    source=out/'art/blender/batch_01'; models=out/'assets/art/batch_01'; previews=out/'art/previews/batch_01'
    for folder in [source,models,previews]: folder.mkdir(parents=True,exist_ok=True)
    (out/'art/.gdignore').write_text('')
    manifest_path=models/'manifest.json'
    manifest=json.loads(manifest_path.read_text('utf-8')) if manifest_path.exists() else {'schema':1,'batch':'01','units':'metres','godot_forward':'-Z','assets':{}}
    for name in names:
        glb=models/(name+'.glb'); blend=source/(name+'.blend')
        if (glb.exists() or blend.exists()) and not args.overwrite: raise FileExistsError(f'{name} already exists; pass --overwrite to regenerate owned files.')
    # Avoid .blend1 churn: only explicitly named generated outputs are overwritten.
    bpy.context.preferences.filepaths.save_version=0
    for name in names:
        reset(name); build(name); mesh=combine(name)
        bpy.context.view_layer.update()
        corners=[mesh.matrix_world @ Vector(c) for c in mesh.bound_box]
        lo=[min(v[i] for v in corners) for i in range(3)]; hi=[max(v[i] for v in corners) for i in range(3)]
        bones=[b.name for b in RIG.data.bones] if RIG else []
        bpy.ops.object.select_all(action='SELECT')
        bpy.ops.export_scene.gltf(filepath=str(models/(name+'.glb')),export_format='GLB',use_selection=True,
            export_yup=True,export_extras=True,export_animations=bool(ANIMATIONS),export_animation_mode='ACTIONS',
            export_force_sampling=True,export_frame_step=1,export_skins=True,export_all_influences=False,
            export_apply=False,export_cameras=False,export_lights=False,export_materials='EXPORT')
        if not args.skip_render: render_preview(name,mesh,previews/(name+'.png'),args.resolution)
        bpy.context.preferences.filepaths.save_version=0
        bpy.ops.wm.save_as_mainfile(filepath=str(source/(name+'.blend')))
        entry={'glb':'res://assets/art/batch_01/'+name+'.glb','source':'art/blender/batch_01/'+name+'.blend',
               'preview':'art/previews/batch_01/'+name+'.png','triangles':len(mesh.data.loop_triangles),
               'vertices':len(mesh.data.vertices),'materials':len(mesh.data.materials),'bones':bones,
               'animations':list(ANIMATIONS),'sockets':list(SOCKETS), 'collision_proxies':list(COLLISION),
               'bounds_blender':{'min':lo,'max':hi},'glb_bytes':(models/(name+'.glb')).stat().st_size}
        manifest['assets'][name]=entry
        manifest_path.write_text(json.dumps(manifest,ensure_ascii=False,indent=2)+'\n','utf-8')
        print('BSC_ASSET_DONE',name,entry['triangles'],len(ANIMATIONS),flush=True)
    print('BSC_BATCH_DONE',len(names),flush=True)

if __name__=='__main__': main()
