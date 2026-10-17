"""Procedural low-poly vehicle parts and vehicle factory. Run with Blender --background.

blender --background --factory-startup --python tools/blender/build_vehicle_parts.py -- [--asset ID] [--overwrite]

Geometry is authored in Godot space (+X right, +Y up, -Z forward) and converted to
Blender as (x, -z, y), so glTF export_yup restores the authored Godot coordinates.
Grid cell = 0.5 m; every part origin is the centre of its local cell (0,0,0).
vehicle_factory is a building: origin at ground centre, footprint 2 m (X) x 2 m (Z),
one 2 m construction cell (2026-10-17 placement decision).
All assets live in one source file (one collection per asset); every build re-creates
all collections deterministically, --asset only limits which GLBs/previews are written.
Flat-shaded vertex colours, one material. Existing GLB/.blend outputs need --overwrite.
"""
from __future__ import annotations
import argparse
import contextlib
import itertools
import json
import math
import struct
import sys
from pathlib import Path

import bmesh
import bpy
from mathutils import Vector

ROOT = Path(__file__).resolve().parents[2]
CELL = 0.5
PALETTE = {
    'structure': '6F7480', 'structure_dark': '4B505A', 'structure_light': '9AA0A8',
    'armor': '8D949E', 'armor_dark': '6D747E', 'armor_light': 'B3B9C1',
    'amber': 'D8A63C', 'amber_light': 'F2CD6E', 'rust': 'C96B32', 'rust_dark': '8A4526',
    'tyre': '2F3A44', 'tyre_dark': '222A32', 'rim': 'A7ADB5', 'black': '1E2226',
    'teal': '3F8F7A', 'teal_dark': '2D6A5B', 'teal_light': '5DAE96', 'red': 'A8332F',
    'glass': '1C2A36', 'glass_light': '2D4A63', 'concrete': '8E8C86', 'concrete_dark': '6E6C67',
}
# Godot local cell lists (x right, y up, z back). Order is the game catalogue order.
PARTS = {
    'frame': [(0, 0, 0)],
    'beam': [(0, 0, 0), (0, 0, 1), (0, 0, 2)],
    'deck': [(0, 0, 0), (1, 0, 0), (0, 0, 1), (1, 0, 1)],
    'slope': [(0, 0, 0)],
    'armor': [(0, 0, 0)],
    'core': [(0, 0, 0)],
    'engine': [(0, 0, 0), (0, 0, 1)],
    'battery': [(0, 0, 0)],
    'wheel': [(0, 0, 0), (0, 1, 0), (0, 0, 1), (0, 1, 1)],
    'wheel_steer': [(0, 0, 0), (0, 1, 0), (0, 0, 1), (0, 1, 1)],
    'track': [(0, 0, 0), (0, 0, 1), (0, 0, 2), (0, 0, 3)],
    'leg': [(0, 0, 0), (0, 1, 0), (0, 2, 0)],
    'hover': [(0, 0, 0), (1, 0, 0), (0, 0, 1), (1, 0, 1)],
    'rotor': [(0, 0, 0)],
    'cargo': [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0), (0, 0, 1), (1, 0, 1), (0, 1, 1), (1, 1, 1)],
    'harvester': [(0, 0, 0), (0, 0, -1)],
    'turret': [(0, 0, 0)],
    'cockpit': [(0, 0, 0), (0, 0, 1)],
}
ASSETS = list(PARTS) + ['vehicle_factory']
# Connection faces, mirroring scripts/vehicle/vehicle_parts.gd (tests compare the exported
# CONN_ empties against Parts.faces): None = every outer face; else (cell, outward direction).
_TOP4 = [((x, 0, z), (0, 1, 0)) for x, z in ((0, 0), (1, 0), (0, 1), (1, 1))]
FACES = {
    'slope': [((0, 0, 0), (0, -1, 0)), ((0, 0, 0), (0, 0, 1))],
    'wheel': [((0, y, z), (1, 0, 0)) for y, z in ((0, 0), (1, 0), (0, 1), (1, 1))],
    'track': [((0, 0, z), (1, 0, 0)) for z in range(4)] + [((0, 0, z), (0, 1, 0)) for z in range(4)],
    'leg': [((0, 2, 0), d) for d in ((0, 1, 0), (1, 0, 0), (-1, 0, 0), (0, 0, 1), (0, 0, -1))],
    'hover': _TOP4,
    'rotor': [((0, 0, 0), (0, -1, 0))],
    'harvester': [((0, 0, 0), (0, 0, 1)), ((0, 0, 0), (0, -1, 0))],
    'turret': [((0, 0, 0), (0, -1, 0))],
}
FACES['wheel_steer'] = FACES['wheel']
# Named attachment points / pivots (Godot part space) exported as MOUNT_<name> empties.
MOUNTS = {
    'wheel': {'axle': (0, .25, .25)}, 'wheel_steer': {'axle': (0, .25, .25), 'steer': (.219, .25, .25)},
    'track': {'sprocket': (0, 0, 1.5), 'idler': (0, 0, 0)}, 'leg': {'hip': (0, 1.0, 0), 'foot': (0, -.245, 0)},
    'hover': {'thrust': (.25, -.25, .25)}, 'rotor': {'spin': (0, .12, 0)},
    'engine': {'exhaust': (.12, .245, .64)}, 'core': {'crystal': (0, .22, 0)},
    'cargo': {'cargo': (.25, .25, .25)}, 'harvester': {'pivot': (0, .12, -.03), 'head': (0, 0, -.45)},
    'turret': {'yaw': (0, -.14, 0), 'muzzle': (0, 0, -.345)}, 'cockpit': {'seat': (0, .05, .2)},
    'vehicle_factory': {'exit': (-.6, 0, .8)},
}
SPECS = {'cell': CELL, 'detail_tolerance': 0.03, 'turret_forward_tolerance': 0.1,
         'wheel_radius': 0.487, 'wheel_segments': 16, 'track_segments': 28,
         'factory_footprint': [2.0, 2.0], 'factory_bounds_y': [0.0, 3.5]}
TRI_BUDGET = {'wheel': 1200, 'wheel_steer': 1200, 'track': 1200, 'leg': 1200, 'hover': 1200, 'rotor': 1200,
              'vehicle_factory': 4000}
# Assembly check ("transport" layout): (part, Godot cell origin, rotation about Y in degrees).
ASSEMBLY = [
    ('deck', (0, 0, 0), 0), ('deck', (0, 0, 2), 0), ('deck', (0, 0, 4), 0),
    ('wheel_steer', (-1, -1, 0), 0), ('wheel_steer', (2, -1, 1), 180),
    ('wheel', (-1, -1, 4), 0), ('wheel', (2, -1, 5), 180),
    ('harvester', (0, 0, -1), 0), ('slope', (1, 0, -1), 0),
    ('cockpit', (0, 1, 0), 0), ('core', (1, 1, 0), 0), ('turret', (1, 2, 0), 0),
    ('engine', (1, 1, 1), 0), ('battery', (0, 1, 2), 0), ('cargo', (0, 1, 3), 0),
    ('slope', (0, 1, 5), 180), ('armor', (1, 1, 5), 0),
]
# Air/water check: four hover pads under a deck floor, cockpit and core, two rotors aft.
ASSEMBLY_AIR = [
    ('hover', (0, 0, 0), 0), ('hover', (2, 0, 0), 0), ('hover', (0, 0, 2), 0), ('hover', (2, 0, 2), 0),
    ('deck', (0, 1, 0), 0), ('deck', (2, 1, 0), 0), ('deck', (0, 1, 2), 0), ('deck', (2, 1, 2), 0),
    ('cockpit', (1, 2, 0), 0), ('core', (2, 2, 0), 0), ('battery', (2, 2, 1), 0), ('engine', (0, 2, 0), 0),
    ('rotor', (0, 2, 3), 0), ('rotor', (3, 2, 3), 0), ('armor', (3, 2, 0), 0),
]
X, Y, Z = Vector((1, 0, 0)), Vector((0, 1, 0)), Vector((0, 0, 1))


def rgba(key):
    h = PALETTE[key]
    def linear(v):
        v = int(v, 16) / 255
        return v / 12.92 if v < .04045 else ((v + .055) / 1.055) ** 2.4
    return tuple(linear(h[i:i+2]) for i in (0, 2, 4)) + (1,)


def newell(pts):
    n = Vector((0, 0, 0))
    for i, a in enumerate(pts):
        b = pts[(i+1) % len(pts)]
        n.x += (a.y-b.y)*(a.z+b.z); n.y += (a.z-b.z)*(a.x+b.x); n.z += (a.x-b.x)*(a.y+b.y)
    return n


def basis(axis):
    axis = Vector(axis).normalized()
    ref = X if abs(axis.x) < .9 else Y
    u = axis.cross(ref).normalized()
    return axis, u, axis.cross(u)


BOX_FACES = [(0, 1, 3, 2), (4, 5, 7, 6), (0, 4, 5, 1), (2, 6, 7, 3), (0, 4, 6, 2), (1, 5, 7, 3)]


class Mesh:
    """Raw verts/faces in Godot space with one flat colour per face.

    Geometry goes into groups. The unnamed group is the part body and is exported
    as the part object itself; a named group is geometry that turns at a pivot and
    is exported as its own `MOV_<part>__<group>` child object with its origin on the
    pivot, so the presentation layer can rotate it without touching the body. Authors
    write every group in *part* space, exactly like the body: `object()` subtracts
    the pivot origin when it builds the child, and `points()` reads the pieces back
    in part space for the cell check and the collision proxy, so a group never has
    to reason about pivot-local coordinates.
    """

    def __init__(self):
        # A Mesh is itself the unnamed accumulator, so the body is built with no
        # special case: `add()` writes here unless a group is open.
        self.vertices: list = []
        self.faces: list = []
        self.colours: list = []
        # group name -> [(pivot, that piece's own accumulator)], one entry per piece.
        # A group is one *motion*, not one object: three road wheels share an angular
        # velocity but not an origin, so each piece becomes its own child whose origin
        # is its own pivot. The runtime turns every piece about its own origin; a
        # shared parent would make the road wheels orbit the idler instead of spinning.
        self.pieces: dict[str, list] = {}
        self._group = ''                    # what add() currently writes into

    def add(self, verts, faces, colour, convex=True):
        verts = [Vector(v) for v in verts]
        if convex:  # orient every face away from the piece centroid
            c = sum(verts, Vector()) / len(verts); fixed = []
            for f in faces:
                pts = [verts[i] for i in f]
                fc = sum(pts, Vector()) / len(pts)
                fixed.append(tuple(reversed(f)) if newell(pts).dot(fc-c) < 0 else tuple(f))
            faces = fixed
        # Every helper funnels through here, so writing to the live accumulator is
        # the one place a group has to be honoured.
        t = self._live()
        offset = len(t.vertices)
        t.vertices.extend(verts)
        t.faces.extend([tuple(offset+i for i in f) for f in faces])
        t.colours.extend([rgba(colour)] * len(faces))

    def _live(self):
        return self.pieces[self._group][-1][1] if self._group else self

    def points(self):
        """Every vertex of the part -- body and all movable pieces -- in part space.

        A part's geometry may live entirely in a group (a bare rotor hub is all
        blades), and the cell check and the collision proxy must see the whole thing, so
        this walks the pieces rather than just the body.
        """
        pts = [Vector(v) for v in self.vertices]
        for pieces in self.pieces.values():
            for _, piece in pieces:
                pts += [Vector(v) for v in piece.vertices]
        return pts

    def scale_axis(self, axis, factor):
        """Scale one authored axis about the origin, body and movable pieces alike.

        The vehicle factory is modelled at its old 4 x 2 m footprint because every
        dimension in it is written out by hand. Narrowing to one 2 x 2 m cell is a
        single deterministic transform, applied after the geometry is authored, so
        the authored proportions, door side and truss layout all survive.
        """
        for acc in [self] + [piece for pieces in self.pieces.values() for _, piece in pieces]:
            for v in acc.vertices:
                v[axis] *= factor
        return self

    def pivot(self, at):
        """Start a new piece at pivot `at` (part space) for the open group.

        A group repeats one motion at several places -- three road wheels, an idler
        and a sprocket -- so this opens a fresh accumulator where the geometry after
        it lands, exported as its own child with its origin on `at`.
        """
        if not self._group:
            raise RuntimeError('pivot() outside a turner() group')
        self.pieces[self._group].append((tuple(at), Mesh()))
        return self

    @contextlib.contextmanager
    def turner(self, group, pivot=None):
        """Route geometry into a movable group turning at `pivot` (part space).

        The block is written in part space like everything else; the pivot is
        recorded here and subtracted only when the child object is built, so the
        geometry lands exactly where the author wrote it. Call `pivot()` inside the
        block to start each further piece of a group that turns in several places,
        or pass no pivot here and open every piece with `pivot()`.
        """
        if group in self.pieces:
            raise RuntimeError(f'group {group!r} opened twice')
        if self._group:
            raise RuntimeError(f'group {group!r} opened inside {self._group!r}')
        # Open the group before seeding its first piece: pivot() writes into whatever
        # group is open, so the two have to happen in that order.
        self.pieces[group] = []
        previous, self._group = self._group, group
        if pivot is not None: self.pivot(pivot)
        try:
            yield self
        finally:
            empty = [i for i, (_, m) in enumerate(self.pieces[group]) if not m.vertices]
            if empty or not self.pieces[group]:
                # Every pivot() must be filled by the geometry that follows it, or a
                # silent empty child would ship a MOUNT_ with nothing turning on it.
                raise RuntimeError(f'group {group!r}: piece {empty} has no geometry')
            self._group = previous

    def obox(self, center, axes, half, colour):
        c = Vector(center); u, v, w = [Vector(a) for a in axes]
        verts = [c + u*half[0]*sx + v*half[1]*sy + w*half[2]*sz
                 for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)]
        self.add(verts, BOX_FACES, colour)

    def box(self, lo, hi, colour, bevel=0.0):
        lo, hi = Vector(lo), Vector(hi)
        if bevel <= 0:
            return self.obox((lo+hi)/2, (X, Y, Z), (hi-lo)/2, colour)
        bevel = min(bevel, *((hi-lo)*.45))
        idx, verts, faces = {}, [], []
        for s in itertools.product((0, 1), repeat=3):
            corner = [hi[k] if s[k] else lo[k] for k in range(3)]
            for a in range(3):
                p = list(corner)
                for k in range(3):
                    if k != a: p[k] += -bevel if s[k] else bevel
                idx[s+(a,)] = len(verts); verts.append(p)
        for a in range(3):
            o = [k for k in range(3) if k != a]
            def key(sa, s1, s2, face):
                s = [0, 0, 0]; s[a] = sa; s[o[0]] = s1; s[o[1]] = s2
                return idx[tuple(s)+(face,)]
            for sa in (0, 1):
                faces.append([key(sa, s1, s2, a) for s1, s2 in ((0, 0), (1, 0), (1, 1), (0, 1))])
            for s1 in (0, 1):
                for s2 in (0, 1):
                    faces.append([key(0, s1, s2, o[0]), key(0, s1, s2, o[1]),
                                  key(1, s1, s2, o[1]), key(1, s1, s2, o[0])])
        for s in itertools.product((0, 1), repeat=3):
            faces.append([idx[s+(0,)], idx[s+(1,)], idx[s+(2,)]])
        self.add(verts, faces, colour)

    def beam(self, p0, p1, width, thick, colour, side=X):
        """Box from p0 to p1; width along `side`, thickness along the third axis."""
        p0, p1 = Vector(p0), Vector(p1); d = (p1-p0).normalized()
        side = (Vector(side) - d*d.dot(side)).normalized(); third = d.cross(side)
        self.obox((p0+p1)/2, (side, d, third), (width/2, (p1-p0).length/2, thick/2), colour)

    def cyl(self, a, b, r, colour, sides=8, r2=None, phase=None):
        a, b = Vector(a), Vector(b); axis, u, v = basis(b-a)
        ph = math.pi/sides if phase is None else phase
        r2 = r if r2 is None else r2
        def ring(p, rad):
            return [p + rad*(math.cos(ph+i*math.tau/sides)*u + math.sin(ph+i*math.tau/sides)*v)
                    for i in range(sides)]
        verts = ring(a, r) + ring(b, r2)
        faces = [(i, (i+1) % sides, (i+1) % sides+sides, i+sides) for i in range(sides)]
        faces += [tuple(range(sides)), tuple(range(sides, 2*sides))]
        self.add(verts, faces, colour)

    def cone(self, base, apex, r, colour, sides=6, phase=0.0):
        base, apex = Vector(base), Vector(apex); axis, u, v = basis(apex-base)
        verts = [base + r*(math.cos(phase+i*math.tau/sides)*u + math.sin(phase+i*math.tau/sides)*v)
                 for i in range(sides)] + [apex]
        faces = [(i, (i+1) % sides, sides) for i in range(sides)] + [tuple(range(sides))]
        self.add(verts, faces, colour)

    def loops(self, rings, colour):
        """Closed sweep: `rings` is a cyclic list of equally sized closed loops."""
        n, k = len(rings[0]), len(rings)
        verts = [p for ring in rings for p in ring]; faces = []
        for a in range(k):
            b = (a+1) % k
            for i in range(n):
                j = (i+1) % n
                faces.append((a*n+i, a*n+j, b*n+j, b*n+i))
        self.add(verts, faces, colour, convex=False)

    def tube(self, center, axis, r_in, r_out, half_w, colour, sides=16, phase=None):
        c = Vector(center); axis, u, v = basis(axis)
        ph = math.pi/sides if phase is None else phase
        def ring(rad, w):
            return [c + axis*w + rad*(math.cos(ph+i*math.tau/sides)*u + math.sin(ph+i*math.tau/sides)*v)
                    for i in range(sides)]
        self.loops([ring(r_out, -half_w), ring(r_out, half_w), ring(r_in, half_w), ring(r_in, -half_w)], colour)

    def extrude(self, poly, offset, colour, convex=True):
        poly = [Vector(p) for p in poly]; n = len(poly)
        verts = poly + [p + Vector(offset) for p in poly]
        faces = [(i, (i+1) % n, (i+1) % n+n, i+n) for i in range(n)]
        faces += [tuple(reversed(range(n))), tuple(range(n, 2*n))]
        self.add(verts, faces, colour, convex)

    def prism_x(self, zy, x0, x1, colour, convex=True):
        """Extrude a profile given as (z, y) points along Godot X."""
        self.extrude([(x0, y, z) for z, y in zy], (x1-x0, 0, 0), colour, convex)

    def mesh_data(self, name, material, offset=None):
        """Blender mesh from this accumulator, optionally shifted so a pivot lands on the origin."""
        shift = Vector(offset) if offset else Vector()
        data = bpy.data.meshes.new(name)
        data.from_pydata([(v.x - shift.x, -v.z + shift.z, v.y - shift.y) for v in self.vertices], [], self.faces)
        data.update()
        if any(p.area < 1e-9 for p in data.polygons):
            raise RuntimeError(f'{name}: degenerate face')
        colour = data.color_attributes.new(name='Col', type='FLOAT_COLOR', domain='CORNER')
        for face, value in zip(data.polygons, self.colours):
            for i in face.loop_indices: colour.data[i].color = value
        bm = bmesh.new(); bm.from_mesh(data)
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
        bm.to_mesh(data); bm.free()
        for p in data.polygons: p.use_smooth = False
        data.update()
        data.materials.append(material)
        return data

    def object(self, name, material, collection):
        """Body object, plus one child object per movable piece.

        Each piece's vertices are shifted by its own pivot and the child is placed on
        that pivot under the body, so the geometry lands exactly where the author
        wrote it and only the hierarchy changes: the runtime turns every `MOV_` node
        about its own origin. Returns (body, {group: [child, ...]}), pieces in pivot
        order.
        """
        body = bpy.data.objects.new(name, self.mesh_data(name, material))
        collection.objects.link(body)
        children = {}
        for group, pieces in self.pieces.items():
            for i, (at, piece) in enumerate(pieces):
                # A single-piece group -- the usual case -- gets an unsuffixed name; the
                # multi-piece ones are index-ordered.
                node = f'MOV_{name}__{group}' + ('' if len(pieces) == 1 else f'_{i:02d}')
                child = bpy.data.objects.new(node, piece.mesh_data(node, material, at))
                collection.objects.link(child)
                child['movable_group'] = group
                child['pivot_index'] = i
                child.parent = body
                child.matrix_parent_inverse.identity()
                child.location = to_blender(at)
                child.rotation_euler = (0.0, 0.0, 0.0)
                child.scale = (1.0, 1.0, 1.0)
                children.setdefault(group, []).append(child)
        return body, children


def mirror_x(fn):
    for s in (-1, 1): fn(s)


# ---------------------------------------------------------------- parts (Godot space)
def frame():
    m = Mesh(); a, b = .235, .175
    m.box((-.22,)*3, (.22,)*3, 'structure_dark', .02)
    for axis in range(3):
        o = [k for k in range(3) if k != axis]
        for s1, s2 in itertools.product((-1, 1), repeat=2):
            lo, hi = [0]*3, [0]*3
            lo[axis], hi[axis] = -.23, .23
            lo[o[0]], hi[o[0]] = sorted((s1*b, s1*a)); lo[o[1]], hi[o[1]] = sorted((s2*b, s2*a))
            m.box(lo, hi, 'structure')
    for s in itertools.product((-1, 1), repeat=3):
        m.box([min(k*.155, k*.245) for k in s], [max(k*.155, k*.245) for k in s], 'structure_light', .014)
    return m


def armor():
    m = Mesh()
    m.box((-.232,)*3, (.232,)*3, 'armor_dark', .045)
    for axis, s in itertools.product(range(3), (-1, 1)):
        lo, hi = [-.16]*3, [.16]*3
        lo[axis], hi[axis] = sorted((s*.215, s*.248))
        m.box(lo, hi, 'armor', .02)
        if axis == 1 and s == -1: continue
        o = [k for k in range(3) if k != axis]
        for r1, r2 in itertools.product((-1, 1), repeat=2):
            c = [0, 0, 0]; c[axis] = s*.25; c[o[0]] = r1*.112; c[o[1]] = r2*.112
            h = [.013]*3; h[axis] = .006
            m.obox(c, (X, Y, Z), h, 'armor_light')
    return m


def slope():
    m = Mesh()
    tri = [(-.245, -.245), (.245, -.245), (.245, .245)]
    m.prism_x(tri, -.235, .235, 'armor_dark')
    t, n = Vector((0, 1, 1)).normalized(), Vector((0, 1, -1)).normalized()
    m.obox(n*.008, (X, t, n), (.19, .29, .011), 'armor')
    for ti in (-.25, .25):
        for x in (-.15, 0, .15):
            m.obox(t*ti + n*.023, (X, t, n), (.014, .014, .006), 'armor_light')
    cz, cy = sum(p[0] for p in tri)/3, sum(p[1] for p in tri)/3
    inner = [(cz+(z-cz)*.62, cy+(y-cy)*.62) for z, y in tri]
    mirror_x(lambda s: m.prism_x(inner, s*.232, s*.245, 'armor'))
    return m


def core():
    m = Mesh()
    m.box((-.24, -.245, -.24), (.24, -.19, .24), 'structure_dark', .015)
    m.box((-.215, -.19, -.215), (.215, .1, .215), 'structure', .03)
    for s in (-1, 1):
        for y in (-.1, -.04, .02):
            m.box((min(s*.205, s*.228), y, -.13), (max(s*.205, s*.228), y+.025, .13), 'structure_dark')
    m.box((-.2, -.16, .205), (.2, .07, .228), 'teal', .01)              # rear service panel
    m.cyl((0, .1, 0), (0, .14, 0), .17, 'structure_dark', 8)
    m.cone((0, .19, 0), (0, .245, 0), .1, 'amber_light', 6)             # crystal
    m.cone((0, .19, 0), (0, .135, 0), .1, 'amber', 6)
    for sx, sz in itertools.product((-1, 1), repeat=2):
        m.box((sx*.13-.015, .14, sz*.13-.015), (sx*.13+.015, .205, sz*.13+.015), 'structure_light')
    m.cyl((0, -.04, -.214), (0, -.04, -.232), .095, 'structure_dark', 8)  # front lens
    m.cyl((0, -.04, -.232), (0, -.04, -.244), .066, 'amber_light', 8)
    m.cyl((.175, .1, .175), (.175, .225, .175), .012, 'structure_light', 5)  # antenna stub
    m.box((.162, .222, .162), (.188, .245, .188), 'amber')
    return m


def engine():
    m = Mesh()
    m.box((-.24, -.245, -.245), (.24, -.19, .745), 'structure_dark', .015)
    m.box((-.19, -.19, -.2), (.19, .08, .7), 'structure', .03)
    for s in (-1, 1):
        for i in range(6):
            z = -.11 + i*.14
            m.box((min(s*.185, s*.236), -.15, z-.015), (max(s*.185, s*.236), .05, z+.015), 'structure_dark')
        m.box((min(s*.02, s*.17), .08, -.15), (max(s*.02, s*.17), .15, .46), 'rust', .015)
        for z in (-.08, .15, .38):
            m.box((min(s*.03, s*.16), .15, z-.018), (max(s*.03, s*.16), .172, z+.018), 'rust_dark')
    m.cyl((0, .125, -.12), (0, .125, .5), .035, 'structure_light', 6)
    m.cyl((0, -.05, -.2), (0, -.05, -.245), .1, 'rust_dark', 8)          # front pulley
    m.cyl((0, -.05, .7), (0, -.05, .745), .14, 'structure_dark', 8)      # flywheel housing
    m.cyl((.12, .1, .5), (.12, .1, .64), .035, 'black', 6)               # exhaust elbow
    m.cyl((.12, .06, .64), (.12, .205, .64), .04, 'black', 8)
    m.cyl((.12, .205, .64), (.12, .245, .64), .05, 'rust', 8)
    return m


def battery():
    m = Mesh()
    m.box((-.245, -.245, -.245), (.245, -.2, .245), 'structure_dark', .012)
    m.box((-.22, -.2, -.22), (.22, .14, .22), 'rust', .025)
    for s in (-1, 1):
        for c in (-.12, 0, .12):
            m.box((c-.016, -.19, min(s*.205, s*.234)), (c+.016, .11, max(s*.205, s*.234)), 'rust_dark')
            m.box((min(s*.205, s*.234), -.19, c-.016), (max(s*.205, s*.234), .11, c+.016), 'rust_dark')
    m.box((-.2, .14, -.2), (.2, .17, .2), 'structure_dark', .012)
    for x, col in ((-.1, 'amber'), (.1, 'structure_light')):
        m.cyl((x, .17, 0), (x, .2, 0), .05, 'black', 8)
        m.cyl((x, .2, 0), (x, .242, 0), .035, col, 8)
    m.box((-.15, .02, -.24), (.15, .07, -.224), 'amber')
    return m


def deck():
    m = Mesh(); c = .25
    m.box((-.23, -.22, -.23), (.73, .19, .73), 'structure_dark', .02)
    for x0, x1 in ((-.245, -.17), (.67, .745)):
        m.box((x0, -.245, -.245), (x1, .2, .745), 'structure')
    for z0, z1 in ((-.245, -.17), (.67, .745)):
        m.box((-.17, -.235, z0), (.67, .195, z1), 'structure')
    m.box((-.235, .19, -.235), (.735, .234, .735), 'armor', .012)
    diag = [Vector((1, 0, 1)).normalized(), Vector((1, 0, -1)).normalized()]
    for i, j in itertools.product(range(4), repeat=2):
        u = diag[(i+j) % 2]
        m.obox((-.125+i*.25, .238, -.125+j*.25), (u, Y, u.cross(Y)), (.055, .006, .017), 'armor_light')
    for x, z in itertools.product((-.2, .7), repeat=2):
        m.box((x-.015, .232, z-.015), (x+.015, .245, z+.015), 'structure_light')
    m.box((c-.006, .232, -.2), (c+.006, .237, .7), 'structure_dark')
    m.box((-.2, .232, c-.006), (.7, .237, c+.006), 'structure_dark')
    for x in (-.245, .745):  # amber tie-down tabs on the long sides
        for z in (0, .5):
            x0, x1 = (x-.006, x) if x < 0 else (x, x+.006)
            m.box((x0, -.05, z-.05), (x1, .05, z+.05), 'amber')
    return m


def beam():
    m = Mesh(); a, b = .235, .17
    for sx, sy in itertools.product((-1, 1), repeat=2):
        m.box((min(sx*a, sx*b), min(sy*a, sy*b), -.235), (max(sx*a, sx*b), max(sy*a, sy*b), 1.235), 'structure')
    for z0, z1 in ((-.245, -.2), (1.2, 1.245)):
        m.box((-.24, -.24, z0), (.24, .24, z1), 'structure_dark', .015)
    for zc in (.25, .75):
        for s in (-1, 1):
            m.box((-.17, min(s*.18, s*.225), zc-.02), (.17, max(s*.18, s*.225), zc+.02), 'structure_dark')
            m.box((min(s*.18, s*.225), -.17, zc-.02), (max(s*.18, s*.225), .17, zc+.02), 'structure_dark')
    for k in range(3):
        z0, z1 = -.2+k*.5, .3+k*.5 if k < 2 else 1.2
        z1 = min(z1, 1.2); z0 = max(z0, -.2)
        flip = k % 2
        for s in (-1, 1):
            p0, p1 = (-.17, z0), (.17, z1)
            if flip: p0, p1 = (.17, z0), (-.17, z1)
            m.beam((p0[0], s*.2025, p0[1]), (p1[0], s*.2025, p1[1]), .04, .03, 'structure_light', side=Y.cross(Vector((p1[0]-p0[0], 0, p1[1]-p0[1])).normalized()))
            m.beam((s*.2025, p0[0], p0[1]), (s*.2025, p1[0], p1[1]), .04, .03, 'structure_light', side=X.cross(Vector((0, p1[0]-p0[0], p1[1]-p0[1])).normalized()))
    return m


def wheel(steer=False):
    m = Mesh(); n = SPECS['wheel_segments']; c = Vector((0, .25, .25))
    with m.turner('axle', MOUNTS['wheel']['axle']):
        m.tube(c, X, .3, .43, .19, 'tyre', n)
        for i in range(n):
            ang = math.tau*(i+.5)/n
            radial = Vector((0, math.sin(ang), math.cos(ang))); tang = X.cross(radial)
            x0, x1 = (-.19, .06) if i % 2 else (-.06, .19)
            m.obox(c + radial*.4525 + X*(x0+x1)/2, (X, radial, tang), ((x1-x0)/2, .0325, .046), 'tyre_dark')
        m.cyl(c - X*.17, c + X*.17, .305, 'rim', n)
        m.cyl(c - X*.17, c - X*.215, .13, 'structure_light', 8)            # outer hubcap (-X)
        for i in range(5):
            ang = math.tau*i/5; radial = Vector((0, math.sin(ang), math.cos(ang)))
            m.obox(c + radial*.078 - X*.219, (X, radial, X.cross(radial)), (.007, .014, .014), 'structure_dark')
            a2 = ang + math.pi/5; r2 = Vector((0, math.sin(a2), math.cos(a2)))
            m.obox(c + r2*.215 - X*.176, (X, r2, X.cross(r2)), (.008, .085, .022), 'structure')
        m.cyl(c + X*.17, c + X*.2, .16, 'structure_dark', 8)               # hub flange (+X)
        if steer:
            for s in (-1, 1):  # amber sidewall stripe on both faces
                m.tube(c + X*s*.192, X, .33, .385, .006, 'amber', n)
    # The axle stub is the spindle the wheel turns on: it belongs to the hull side.
    m.cyl(c + X*.2, c + X*.245, .075, 'structure', 8)                      # axle stub (+X)
    if steer:  # knuckle and king-pins are the hub, not the wheel: they must not turn
        m.box((.2, .1, .19), (.238, .4, .31), 'structure_dark', .01)       # steering knuckle
        m.cyl((.219, .04, .25), (.219, .1, .25), .03, 'amber', 6)          # king-pin caps
        m.cyl((.219, .4, .25), (.219, .46, .25), .03, 'amber', 6)
        m.box((.205, .22, -.02), (.24, .28, .19), 'amber')                 # steering arm
    return m


def track():
    m = Mesh(); R, t = .2, .04; length = 1.5
    ns, ms = 8, 8  # samples per straight run / end arc (32 links around the loop)
    samples = []  # (centre z, centre y, angle): direction (cos along z, sin along y)
    for i in range(ns): samples.append((length*i/ns, 0, math.pi/2, 'top'))
    for j in range(ms): samples.append((length, 0, math.pi/2 - math.pi*j/ms, 'arc'))
    for i in range(ns): samples.append((length - length*i/ns, 0, -math.pi/2, 'bottom'))
    for j in range(ms): samples.append((0, 0, -math.pi/2 - math.pi*j/ms, 'arc'))
    def pts(r, x):
        return [Vector((x, cy + r*math.sin(a), cz + r*math.cos(a))) for cz, cy, a, _ in samples]
    w = .21
    m.loops([pts(R+t/2, -w), pts(R+t/2, w), pts(R-t/2, w), pts(R-t/2, -w)], 'tyre')
    for k, (cz, cy, a, _) in enumerate(samples):
        radial = Vector((0, math.sin(a), math.cos(a))); tang = X.cross(radial)
        m.obox(Vector((0, cy, cz)) + radial*.2275, (X, radial, tang), (.2, .0155, .024), 'structure')
    # The belt is a closed loop of 32 links, so it cannot turn as a rigid body and stays
    # with the hull; what turns is the running gear inside it -- three road wheels, the
    # front idler and the rear sprocket -- which all share one angular velocity, each
    # piece spinning about its own axle.
    with m.turner('run'):
        for z in (.375, .75, 1.125):  # road wheels
            m.pivot((0, -.05, z))
            m.cyl((-.16, -.05, z), (.16, -.05, z), .13, 'structure_light', 10)
            m.cyl((-.16, -.05, z), (-.19, -.05, z), .05, 'amber', 6)
        m.pivot(MOUNTS['track']['idler'])  # front idler
        m.cyl((-.14, 0, 0), (.14, 0, 0), .17, 'structure_dark', 10)
        m.pivot(MOUNTS['track']['sprocket'])  # rear sprocket
        teeth = 10
        gear = []
        for i in range(teeth*2):
            a = math.pi*i/teeth; r = .175 if i % 2 == 0 else .14
            gear.append((length + r*math.cos(a), r*math.sin(a)))
        m.prism_x(gear, -.13, .13, 'structure_dark', convex=False)
        m.cyl((-.14, 0, length), (.14, 0, length), .17, 'structure_dark', 10)
    for zc in (0, length):  # axle bosses: they hold the running gear, they do not turn
        m.cyl((-.13, 0, zc), (-.17, 0, zc), .06, 'rust', 6)
    m.box((.2, -.11, -.05), (.245, .11, 1.55), 'structure', .012)         # +X mounting plate
    for z in (0, .5, 1.0, 1.5):
        m.box((.24, .06, z-.015), (.25, .09, z+.015), 'structure_light')
        m.box((.24, -.09, z-.015), (.25, -.06, z+.015), 'structure_light')
    m.box((.205, .19, -.05), (.245, .245, 1.55), 'structure_dark')        # top mounting rail
    return m


def leg():
    m = Mesh()
    hip, knee, ankle = Vector((0, 1.0, 0)), Vector((0, .5, -.13)), Vector((0, -.08, .03))
    m.box((-.235, 1.2, -.235), (.235, 1.245, .235), 'structure_dark', .012)
    for x, z in itertools.product((-.18, .18), repeat=2):
        m.box((x-.015, 1.245, z-.015), (x+.015, 1.252, z+.015), 'structure_light')
    m.box((-.16, 1.08, -.16), (.16, 1.2, .16), 'structure', .015)
    m.cyl(hip - X*.2, hip + X*.2, .085, 'structure_dark', 10)
    mirror_x(lambda s: m.cyl(hip + X*s*.2, hip + X*s*.225, .05, 'amber', 8))
    m.beam(hip, knee, .2, .12, 'teal')
    m.cyl((0, 1.03, .1), (0, .56, .02), .028, 'structure_light', 6)        # thigh piston
    m.cyl(knee - X*.13, knee + X*.13, .08, 'structure_dark', 10)
    m.box((-.07, knee.y-.05, knee.z-.1), (.07, knee.y+.05, knee.z-.05), 'amber')
    m.beam(knee, ankle, .16, .1, 'structure')
    m.cyl((0, .45, -.02), (0, .02, .12), .025, 'structure_light', 6)       # shin piston
    m.cyl(ankle - X*.1, ankle + X*.1, .06, 'structure_dark', 8)
    m.box((-.17, -.245, -.2), (.17, -.17, .2), 'structure_dark', .02)       # foot sole
    m.box((-.13, -.17, -.12), (.13, -.13, .14), 'teal', .012)
    for x in (-.1, .1):
        m.box((x-.05, -.245, -.245), (x+.05, -.19, -.195), 'structure')     # toes (forward)
    m.box((-.06, -.245, .195), (.06, -.2, .24), 'structure')                # heel
    return m


def hover():
    """2x2-cell air-cushion pad: top plate connects, rubber skirt and lift fan underneath."""
    m = Mesh(); c = Vector((.25, 0, .25))
    m.box((-.245, .19, -.245), (.745, .245, .745), 'structure_dark', .012)   # top mounting plate
    for x, z in itertools.product((-.18, .68), repeat=2):
        m.box((x-.015, .245, z-.015), (x+.015, .25, z+.015), 'structure_light')
    m.box((-.215, -.07, -.215), (.715, .19, .715), 'teal', .035)             # plenum hull
    for s in (-1, 1):  # side louvres and amber hazard band, both X and Z faces
        for i in range(4):
            t = -.1 + i*.13 + .25
            m.box((min(c.x+s*.47, c.x+s*.477), .0, t-.035), (max(c.x+s*.47, c.x+s*.477), .13, t+.035), 'teal_dark')
            m.box((t-.035, .0, min(c.z+s*.47, c.z+s*.477)), (t+.035, .13, max(c.z+s*.47, c.z+s*.477)), 'teal_dark')
        m.box((min(c.x+s*.462, c.x+s*.48), .15, -.2), (max(c.x+s*.462, c.x+s*.48), .175, .7), 'amber')
        m.box((-.2, .15, min(c.z+s*.462, c.z+s*.48)), (.7, .175, max(c.z+s*.462, c.z+s*.48)), 'amber')
    m.tube(c + Y*-.15, Y, .37, .485, .09, 'tyre', 20)                          # rubber skirt
    m.tube(c + Y*-.232, Y, .43, .47, .012, 'tyre_dark', 20)                    # skirt lip
    m.cyl(c + Y*-.07, c + Y*-.12, .34, 'structure_dark', 16)                   # fan duct floor
    m.cyl(c + Y*-.12, c + Y*-.2, .07, 'structure', 8)                          # fan hub
    for i in range(6):
        a = math.tau*i/6; r = Vector((math.cos(a), 0, math.sin(a))); t = Y.cross(r)
        m.obox(c + Y*-.16 + r*.2, (r, Y, t), (.13, .012, .04), 'structure_light')
    m.cyl(c + Y*-.2, c + Y*-.215, .3, 'teal_light', 16)                        # glow disc
    for x, z in itertools.product((-.19, .69), repeat=2):
        m.box((x-.03, .08, z-.03), (x+.03, .15, z+.03), 'amber_light')         # corner lamps
    return m


def rotor():
    """Ducted lift fan in one cell: bottom mount, open top (the rule keeps the cell above clear)."""
    m = Mesh()
    m.box((-.235, -.245, -.235), (.235, -.19, .235), 'structure_dark', .012)
    m.box((-.12, -.19, -.12), (.12, -.1, .12), 'structure', .015)             # motor housing
    m.cyl((0, -.1, 0), (0, .09, 0), .045, 'structure_light', 8)                # mast
    m.tube((0, .12, 0), Y, .215, .245, .055, 'teal', 20)                       # duct ring
    m.tube((0, .172, 0), Y, .222, .25, .006, 'amber', 20)                      # duct lip stripe
    for i in range(4):  # struts from the base corners to the duct
        a = math.tau*i/4 + math.pi/4; r = Vector((math.cos(a), 0, math.sin(a)))
        m.beam(r*.2 + Y*-.19, r*.225 + Y*.07, .035, .025, 'structure_dark', side=Y.cross(r))
    with m.turner('spin', MOUNTS['rotor']['spin']):  # hub and blades turn; duct and mast stay
        m.cyl((0, .09, 0), (0, .15, 0), .055, 'structure_dark', 10)           # hub
        m.cone((0, .15, 0), (0, .2, 0), .055, 'amber', 10)
        for i in range(3):  # pitched blades inside the duct
            a = math.tau*i/3; r = Vector((math.cos(a), 0, math.sin(a))); t = Y.cross(r)
            pitch = (t*math.cos(.35) + Y*math.sin(.35)).normalized()
            m.obox(Vector((0, .125, 0)) + r*.13, (r, pitch.cross(r).normalized(), pitch), (.075, .006, .03),
                   'structure_light')
    for i in range(4):
        a = math.tau*i/4; r = Vector((math.cos(a), 0, math.sin(a)))
        m.box(r*.232 + Vector((-.015, .09, -.015)), r*.232 + Vector((.015, .15, .015)), 'amber_light')
    return m


def cargo():
    m = Mesh(); c = .25
    m.box((-.245, -.245, -.245), (.745, -.19, .745), 'structure_dark', .012)
    m.box((-.225, -.19, -.225), (.725, .68, .725), 'teal', .02)
    m.box((-.24, .68, -.24), (.74, .735, .74), 'teal_dark', .015)
    m.box((c-.2, .735, c-.04), (c+.2, .745, c+.04), 'structure_light')     # lid handle
    for x, z in itertools.product((-.245, .745), repeat=2):
        x0, x1 = sorted((x, x + (.07 if x < 0 else -.07))); z0, z1 = sorted((z, z + (.07 if z < 0 else -.07)))
        m.box((x0, -.19, z0), (x1, .68, z1), 'structure')
    for s in (-1, 1):
        face = c + s*.47
        for off in (-.3, -.15, .15, .3):
            m.box((c+off-.022, -.17, min(face, face+s*.018)), (c+off+.022, .66, max(face, face+s*.018)), 'teal_light')
            m.box((min(face, face+s*.018), -.17, c+off-.022), (max(face, face+s*.018), .66, c+off+.022), 'teal_light')
        m.box((c-.08, .3, min(face, face+s*.012)), (c+.08, .46, max(face, face+s*.012)), 'amber')
        m.box((min(face, face+s*.012), .3, c-.08), (max(face, face+s*.012), .46, c+.08), 'amber')
    return m


def harvester():
    m = Mesh(); pivot, head = Vector((0, .12, -.03)), Vector((0, 0, -.45))
    m.box((-.24, -.24, .2), (.24, .24, .245), 'structure_dark', .015)
    m.box((-.2, -.245, -.15), (.2, .08, .2), 'teal', .025)
    mirror_x(lambda s: m.box((min(s*.13, s*.19), 0, -.12), (max(s*.13, s*.19), .2, .08), 'teal_dark'))
    m.cyl(pivot - X*.2, pivot + X*.2, .07, 'structure_dark', 8)
    m.beam(pivot, head, .18, .1, 'structure')
    m.cyl((0, -.02, .05), (0, -.08, -.3), .025, 'structure_light', 6)
    with m.turner('head', MOUNTS['harvester']['head']):  # the cutter drum turns on the arm
        m.cyl(head - X*.17, head + X*.17, .14, 'structure_dark', 12)
        teeth = 12
        for i in range(teeth):
            a = math.tau*i/teeth; radial = Vector((0, math.sin(a), math.cos(a))); tang = X.cross(radial)
            for x0, x1 in ((-.16, -.02), (.02, .16)):
                m.obox(head + radial*.18 + X*(x0+x1)/2, (X, radial, tang), ((x1-x0)/2, .05, .022), 'structure_light')
        mirror_x(lambda s: m.cyl(head + X*s*.17, head + X*s*.2, .09, 'teal', 8))
        mirror_x(lambda s: m.cyl(head + X*s*.2, head + X*s*.215, .045, 'amber', 6))
    return m


def turret():
    m = Mesh()
    m.cyl((0, -.245, 0), (0, -.17, 0), .235, 'structure_dark', 16)          # ring: stays with the hull
    m.cyl((0, -.17, 0), (0, -.14, 0), .2, 'structure_light', 16)            # collar: ends at the yaw axis
    with m.turner('yaw', MOUNTS['turret']['yaw']):  # everything above the collar turns
        body = [(.2, -.14), (.2, .08), (-.05, .12), (-.17, .02), (-.17, -.14)]
        m.prism_x(body, -.17, .17, 'armor')
        cz, cy = sum(p[0] for p in body)/5, sum(p[1] for p in body)/5
        inner = [(cz+(z-cz)*.72, cy+(y-cy)*.72) for z, y in body]
        mirror_x(lambda s: m.prism_x(inner, s*.168, s*.182, 'red'))
        m.box((-.12, -.07, -.21), (.12, .07, -.165), 'armor_dark', .012)   # mantlet
        for x in (-.055, .055):
            m.cyl((x, 0, -.2), (x, 0, -.33), .025, 'black', 8)
            m.cyl((x, 0, -.33), (x, 0, -.345), .033, 'structure_dark', 8)
        m.box((.06, .095, -.02), (.14, .16, .08), 'structure_dark', .01)   # sight
        m.box((.08, .11, -.03), (.12, .145, -.018), 'red')
        m.box((-.12, -.06, .199), (.12, .02, .212), 'red')
    return m


def cockpit():
    m = Mesh()
    m.box((-.235, -.245, -.235), (.235, 0, .735), 'teal', .025)
    cab = [(.73, 0), (.73, .2), (.62, .235), (.05, .235), (-.22, .06), (-.22, 0)]
    m.prism_x(cab, -.215, .215, 'armor')
    a, b = Vector((0, .06, -.22)), Vector((0, .235, .05))
    t = (b-a).normalized(); n = X.cross(t)
    if n.z > 0: n = -n
    m.obox((a+b)/2 + n*.004, (X, t, n), (.19, (b-a).length/2-.02, .008), 'glass')
    m.box((-.17, .232, .075), (.17, .244, .3), 'glass_light')              # roof glass (top-front)
    side = [(-.17, .035), (.35, .035), (.35, .2), (.02, .2), (-.17, .077)]
    mirror_x(lambda s: m.prism_x(side, s*.21, s*.226, 'glass'))
    for x in (-.16, .16):
        m.box((x-.045, -.1, -.245), (x+.045, -.045, -.232), 'amber_light')  # headlights
    m.box((-.1, .232, .42), (.1, .245, .62), 'structure', .008)            # roof hatch
    m.box((-.14, .2, .7), (.14, .245, .735), 'amber')                      # rear light bar
    m.box((-.2, -.2, .73), (.2, -.03, .745), 'structure_dark')             # rear hatch
    return m


def vehicle_factory():
    m = Mesh(); ridge_z, eave_y, ridge_y = -.2, 2.35, 2.95
    m.box((-2, 0, -1), (2, .06, .6), 'concrete')
    m.box((-1.6, 0, .6), (.4, .02, 1.0), 'concrete_dark')                  # exit apron
    for i in range(10):
        x0 = -1.6 + i*.2
        m.box((x0, .02, .64), (x0+.2, .032, .98), 'amber' if i % 2 == 0 else 'black')
    cols = [(-1.94, -.94), (-.65, -.94), (.65, -.94), (1.94, -.94), (-1.94, .54), (.42, .54), (1.94, .54)]
    for x, z in cols:
        m.box((x-.06, .06, z-.06), (x+.06, 2.4, z+.06), 'structure_dark')
    m.box((-1.95, .06, -.98), (1.9, 2.36, -.92), 'structure')             # back wall
    for i in range(10):
        x = -1.75 + i*.38
        m.box((x-.03, .06, -1.0), (x+.03, 2.36, -.98), 'structure_light')
    m.box((-1.99, .06, -.92), (-1.93, 2.36, .52), 'structure')            # -X wall
    for z in (-.6, -.2, .2):
        m.box((-2.0, .06, z-.03), (-1.99, 2.36, z+.03), 'structure_light')
    m.box((-1.99, .06, .52), (-1.5, 2.36, .58), 'structure')              # front wall pieces
    m.box((.36, .06, .52), (1.9, 2.36, .58), 'structure')
    m.box((-1.5, 1.75, .52), (.36, 2.36, .58), 'structure')
    m.box((-1.5, .06, .52), (.36, .08, .58), 'structure_dark')             # door threshold
    m.box((-1.46, 1.2, .54), (.32, 1.75, .565), 'structure_light')         # roll-up shutter
    for y in (1.3, 1.42, 1.54, 1.66):
        m.box((-1.46, y, .565), (.32, y+.015, .57), 'structure_dark')
    m.cyl((-1.55, 1.86, .66), (.4, 1.86, .66), .1, 'structure_dark', 8)   # roll housing
    for x0 in (-1.57, .36):
        m.box((x0, .06, .58), (x0+.06, 1.75, .62), 'amber')
    m.box((-.9, 2.0, .58), (-.2, 2.22, .6), 'amber')                        # sign
    m.box((.36, 1.95, .58), (1.9, 2.1, .6), 'teal')                        # teal band
    m.box((-1.99, 1.95, -1.0), (1.9, 2.1, -.998), 'teal')
    m.box((1.93, .06, -.92), (1.99, .6, .52), 'structure_dark')           # +X open end parapet
    m.box((1.93, .6, -.92), (1.99, .66, .52), 'amber')
    # gable roof over x -2..1, open trusses over the bay x 1..2
    for sgn, z_eave in ((1, .7), (-1, -1.0)):
        prof = [(z_eave, eave_y - .02), (ridge_z, ridge_y), (ridge_z, ridge_y+.07), (z_eave, eave_y+.05)]
        m.prism_x(prof, -2.0, 1.0, 'teal')
        slope = Vector((0, ridge_y-eave_y, ridge_z-z_eave)).normalized()
        normal = X.cross(slope)
        if normal.y < 0: normal = -normal
        run = math.hypot(ridge_y-eave_y, ridge_z-z_eave)
        mid = Vector((0, (eave_y+ridge_y)/2 + .015, (z_eave+ridge_z)/2))
        for i in range(11):
            x = -1.85 + i*.27
            m.obox(mid + X*x + normal*.05, (X, slope, normal), (.035, run/2-.07, .025), 'teal_dark')
    m.prism_x([(.7, eave_y-.02), (ridge_z, ridge_y), (-1.0, eave_y-.02)], -1.99, -1.93, 'structure')
    m.box((-2.0, ridge_y+.04, ridge_z-.08), (1.0, ridge_y+.11, ridge_z+.08), 'structure_light')
    for x in (-1.2, .1):
        m.box((x-.25, ridge_y+.02, ridge_z-.22), (x+.25, ridge_y+.2, ridge_z+.22), 'amber', .03)  # roof vents
    m.cyl((-1.6, 2.4, -.75), (-1.6, 3.3, -.75), .09, 'structure_dark', 8)  # vent stack
    m.cyl((-1.6, 3.3, -.75), (-1.6, 3.36, -.75), .12, 'rust', 8)
    for x in (1.45, 1.94):  # exposed trusses in the open bay
        for z_eave in (.6, -.94):
            m.beam((x, eave_y, z_eave), (x, ridge_y, ridge_z), .06, .08, 'structure_dark', side=X)
        m.box((x-.03, eave_y-.04, -.94), (x+.03, eave_y+.04, .6), 'structure_dark')
        m.box((x-.03, eave_y, ridge_z-.03), (x+.03, ridge_y, ridge_z+.03), 'structure_dark')
    for z in (.3, -.7):
        y = eave_y + (ridge_y-eave_y)*(1 - abs(z-ridge_z)/.9) + .05
        m.box((1.0, y-.03, z-.03), (1.97, y+.03, z+.03), 'structure_dark')
    # gantry crane (amber) in the open bay
    for z in (-.85, .45):
        m.box((-1.9, 2.1, z-.04), (1.9, 2.18, z+.04), 'structure_dark')
    m.box((1.25, 2.18, -.9), (1.45, 2.3, .5), 'amber', .02)
    for z in (-.85, .45):
        m.box((1.2, 2.12, z-.07), (1.5, 2.22, z+.07), 'rust_dark')
    m.box((1.26, 2.02, -.34), (1.44, 2.18, -.08), 'structure_dark', .015)
    m.cyl((1.35, 2.02, -.21), (1.35, 1.25, -.21), .015, 'black', 4)
    m.box((1.29, 1.1, -.27), (1.41, 1.25, -.15), 'amber', .015)
    # vehicle chassis silhouette in the bay (long axis along X)
    m.box((.7, .3, -.55), (1.85, .45, .15), 'teal', .02)
    for x, z in itertools.product((.92, 1.65), (-.66, .26)):
        m.cyl((x, .24, z-.06), (x, .24, z+.06), .18, 'tyre', 10)
    m.box((1.45, .45, -.45), (1.8, .75, .05), 'armor', .02)
    m.box((1.78, .55, -.4), (1.81, .7, 0), 'glass')
    m.box((.8, .45, -.4), (1.25, .65, 0), 'structure', .02)
    # workshop clutter along the back wall
    m.box((-1.85, .06, -.9), (-1.2, .95, -.6), 'amber', .02)               # tool cabinet
    m.box((-1.1, .06, -.9), (-.3, .8, -.55), 'structure_dark', .02)        # workbench
    m.box((-.1, .06, -.9), (.3, .5, -.5), 'teal_dark', .02)                # parts crate
    m.box((-1.8, .06, -.1), (-1.0, .1, .4), 'amber')                       # floor marking pad
    # One 2x2 m construction cell: authored at the old 4 m width, then halved on X.
    return m.scale_axis(0, 0.5)


BUILDERS = {'frame': frame, 'beam': beam, 'deck': deck, 'slope': slope, 'armor': armor, 'core': core,
            'engine': engine, 'battery': battery, 'wheel': wheel, 'wheel_steer': lambda: wheel(True),
            'track': track, 'leg': leg, 'hover': hover, 'rotor': rotor, 'cargo': cargo, 'harvester': harvester, 'turret': turret,
            'cockpit': cockpit, 'vehicle_factory': vehicle_factory}


# ---------------------------------------------------------------- checks
def allowed_bounds(name):
    if name == 'vehicle_factory':
        return [-1, 0, -1], [1, SPECS['factory_bounds_y'][1], 1], 1e-4
    cells = PARTS[name]
    lo = [min(c[k] for c in cells)*CELL - CELL/2 for k in range(3)]
    hi = [max(c[k] for c in cells)*CELL + CELL/2 for k in range(3)]
    tol = SPECS['detail_tolerance']
    if name == 'turret': lo[2] -= SPECS['turret_forward_tolerance'] - tol
    return lo, hi, tol


def check_points(name, points):
    """Every vertex (Godot space) must be inside the cell union +- tolerance."""
    if name == 'vehicle_factory':
        lo, hi, tol = allowed_bounds(name)
        return all(lo[k]-tol <= p[k] <= hi[k]+tol for p in points for k in range(3))
    tol = SPECS['detail_tolerance']
    for p in points:
        ok = False
        for c in PARTS[name]:
            lo = [c[k]*CELL - CELL/2 - tol for k in range(3)]; hi = [c[k]*CELL + CELL/2 + tol for k in range(3)]
            if name == 'turret': lo[2] -= SPECS['turret_forward_tolerance'] - tol
            if all(lo[k] <= p[k] <= hi[k] for k in range(3)): ok = True; break
        if not ok: return False
    return True


def glb_info(path):
    data = path.read_bytes()
    magic, version, size = struct.unpack_from('<4sII', data)
    assert (magic, version, size) == (b'glTF', 2, len(data)), path
    length, chunk = struct.unpack_from('<II', data, 12)
    assert chunk == 0x4E4F534A, path
    gltf = json.loads(data[20:20+length])
    lo, hi, tris, markers, movable, proxy = [1e9]*3, [-1e9]*3, 0, [], [], None
    for node in gltf['nodes']:
        assert 'matrix' not in node, path
        name = node['name']
        if 'mesh' not in node:  # CONN_/MOUNT_ empties: positioned children of the part node
            assert name.startswith(('CONN_', 'MOUNT_')), f'{path}: stray node {name}'
            markers.append(name); continue
        at = node.get('translation', [0, 0, 0])
        if name.startswith('MOV_'):  # a movable piece sits on its pivot; translation is its job
            movable.append(name)
        else:
            assert all(abs(a) < 1e-6 for a in at), path
        # Rotation and scale stay rejected wherever they appear: a pivoted child that also
        # carried one would rotate about an axis or by a distance the runtime does not know.
        assert all(abs(a-b) < 1e-6 for a, b in zip(node.get('rotation', [0, 0, 0, 1]), [0, 0, 0, 1])), path
        assert all(abs(a-1) < 1e-6 for a in node.get('scale', [1, 1, 1])), path
        for prim in gltf['meshes'][node['mesh']]['primitives']:
            acc = gltf['accessors'][prim['attributes']['POSITION']]
            if name.startswith('COL_'):
                proxy = {'min': acc['min'], 'max': acc['max'],
                         'triangles': gltf['accessors'][prim['indices']]['count'] // 3}
                continue
            assert 'COLOR_0' in prim['attributes'], f'{path}: missing COLOR_0'
            # A movable child's accessor is in child space, already shifted by -pivot, so the
            # node's own translation has to come back before it can fold into the part AABB.
            lo = [min(a, b+t) for a, b, t in zip(lo, acc['min'], at)]
            hi = [max(a, b+t) for a, b, t in zip(hi, acc['max'], at)]
            tris += gltf['accessors'][prim['indices']]['count'] // 3
    assert proxy is not None, f'{path}: missing COL_ proxy'
    return {'min': lo, 'max': hi, 'triangles': tris, 'bytes': len(data), 'markers': sorted(markers),
            'movable': sorted(movable), 'proxy': proxy}


DIR_NAMES = {(1, 0, 0): 'px', (-1, 0, 0): 'nx', (0, 1, 0): 'py', (0, -1, 0): 'ny', (0, 0, 1): 'pz', (0, 0, -1): 'nz'}


def to_blender(v):
    return Vector((v[0], -v[2], v[1]))


def to_godot(v):
    """Inverse of to_blender, for reading a Blender coordinate back as part space."""
    return Vector((v[0], v[2], -v[1]))


def bound_box_godot(obj):
    """(min, max) of `obj` and its descendants in Godot part space."""
    pts = [obj.matrix_world @ Vector(c) for c in obj.bound_box]
    for child in obj.children_recursive:
        if child.type == 'MESH':
            pts += [child.matrix_world @ Vector(c) for c in child.bound_box]
    pts = [to_godot(p) for p in pts]
    return ([min(p[k] for p in pts) for k in range(3)],
            [max(p[k] for p in pts) for k in range(3)])


def connection_faces(name):
    """Outer connection faces (cell, direction) of `name`; faces between its own cells are skipped."""
    if name not in PARTS: return []
    if name in FACES: return FACES[name]
    own = set(PARTS[name])
    return [(c, d) for c in PARTS[name] for d in DIR_NAMES
            if tuple(c[k]+d[k] for k in range(3)) not in own]


def add_markers(name, coll, points):
    """COL_ box proxy and CONN_/MOUNT_ empties, all parented to the part object.

    Returns (extra, mounts), the MOUNT_ empties keyed by their mount name. They are
    made from the part's points alone, so the caller parents them once it has built
    the part object.
    """
    proxy = Mesh(); proxy.box([min(p[k] for p in points) for k in range(3)],
                              [max(p[k] for p in points) for k in range(3)], 'black')
    data = bpy.data.meshes.new('COL_'+name+'_shape')
    data.from_pydata([(v.x, -v.z, v.y) for v in proxy.vertices], [], proxy.faces); data.update()
    col = bpy.data.objects.new(f'COL_{name}_proxy', data); col.display_type = 'WIRE'; col.hide_render = True
    col['role'] = 'collision proxy (box, Godot part space)'
    coll.objects.link(col)
    extra, mounts = [col], {}
    for i, (cell, d) in enumerate(connection_faces(name)):
        e = bpy.data.objects.new(f'CONN_{name}__{i:02d}_{DIR_NAMES[tuple(d)]}', None)
        e.empty_display_type = 'SINGLE_ARROW'; e.empty_display_size = CELL*.4
        e.location = to_blender([(cell[k] + d[k]*.5)*CELL for k in range(3)])
        e.rotation_euler = to_blender(d).to_track_quat('Z', 'Y').to_euler()
        e['cell'] = list(cell); e['direction'] = list(d)
        coll.objects.link(e); extra.append(e)
    for key, at in MOUNTS.get(name, {}).items():
        e = bpy.data.objects.new(f'MOUNT_{name}__{key}', None)
        e.empty_display_type = 'PLAIN_AXES'; e.empty_display_size = .08
        e.location = to_blender(at)
        coll.objects.link(e); extra.append(e); mounts[key] = e
    return extra, mounts


# ---------------------------------------------------------------- rendering
def material():
    mat = bpy.data.materials.new('Vehicle_VertexColour'); mat.use_nodes = True
    mat.diffuse_color = (.45, .47, .5, 1)
    mat.use_backface_culling = False
    bsdf = next(n for n in mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    bsdf.inputs['Roughness'].default_value = .78
    bsdf.inputs['Metallic'].default_value = .15
    colour = mat.node_tree.nodes.new('ShaderNodeVertexColor'); colour.layer_name = 'Col'
    mat.node_tree.links.new(colour.outputs['Color'], bsdf.inputs['Base Color'])
    return mat


def setup_scene(scene, rx, ry):
    scene.render.engine = 'CYCLES'; scene.cycles.samples = 24; scene.cycles.use_denoising = True
    scene.render.resolution_x, scene.render.resolution_y = rx, ry
    scene.render.resolution_percentage = 100
    scene.unit_settings.system = 'METRIC'
    world = bpy.data.worlds.new('Studio_'+scene.name); world.use_nodes = True
    bg = next(n for n in world.node_tree.nodes if n.type == 'BACKGROUND')
    bg.inputs['Color'].default_value = (.18, .23, .29, 1); bg.inputs['Strength'].default_value = .65
    scene.world = world
    scene.render.film_transparent = True
    scene.render.image_settings.file_format = 'PNG'
    cam = bpy.data.objects.new('Preview_Camera_'+scene.name, bpy.data.cameras.new('Preview_Camera'))
    cam.data.type = 'ORTHO'; scene.collection.objects.link(cam); scene.camera = cam
    lights = []
    for i in range(2):
        data = bpy.data.lights.new(f'Preview_Light_{i}', 'AREA'); data.shape = 'DISK'
        ob = bpy.data.objects.new(f'Preview_Light_{i}_'+scene.name, data)
        scene.collection.objects.link(ob); lights.append(ob)
    scene['preview_lights'] = [ob.name for ob in lights]


def render(scene, path, corners, direction):
    """Frame the Blender-space `corners` with an ortho camera looking along -direction."""
    lo = Vector([min(c[i] for c in corners) for i in range(3)])
    hi = Vector([max(c[i] for c in corners) for i in range(3)])
    center, size = (lo+hi)/2, max(hi-lo)
    d = Vector(direction).normalized(); cam = scene.camera
    quat = (-d).to_track_quat('-Z', 'Y'); cam.rotation_euler = quat.to_euler()
    right, up = quat @ X, quat @ Y
    rs = [(c-center).dot(right) for c in corners]; us = [(c-center).dot(up) for c in corners]
    w, h = max(rs)-min(rs), max(us)-min(us)
    aspect = scene.render.resolution_x / scene.render.resolution_y
    cam.location = center + right*(max(rs)+min(rs))/2 + up*(max(us)+min(us))/2 + d*size*3
    cam.data.ortho_scale = max(w, h*aspect) * 1.12 if aspect >= 1 else max(w/aspect, h) * 1.12 * aspect
    cam.data.clip_end = size*10
    side = d.cross(Z).normalized()
    for name, (at, energy) in zip(scene['preview_lights'],
                                  [(d*2.2 - side*1.6 + Z*4.5, 850), (d*1.2 + side*3 + Z*1.5, 520)]):
        lamp = bpy.data.objects[name]
        lamp.location = center + at*size/2
        lamp.data.energy = energy*(size/2)**2; lamp.data.size = size*2
        lamp.rotation_euler = (center-lamp.location).to_track_quat('-Z', 'Y').to_euler()
    scene.render.filepath = str(path)
    bpy.ops.render.render(write_still=True, scene=scene.name)


def blender_corners(lo, hi, matrix=None):
    out = []
    for c in itertools.product(*zip(lo, hi)):
        v = Vector(c)
        out.append(matrix @ v if matrix else v)
    return out


def instance(scene, collection, location, rotation_z=0.0, name=None):
    ob = bpy.data.objects.new(name or ('Inst_'+collection.name), None)
    ob.instance_type = 'COLLECTION'; ob.instance_collection = collection
    ob.location = location; ob.rotation_euler = (0, 0, rotation_z)
    scene.collection.objects.link(ob)
    return ob


def label(scene, text, location, size, mat, angle=math.pi):
    curve = bpy.data.curves.new('Label_'+text, 'FONT'); curve.body = text
    curve.size = size; curve.align_x = 'CENTER'; curve.extrude = .002
    ob = bpy.data.objects.new('Label_'+text, curve); ob.data.materials.append(mat)
    ob.location = location; ob.rotation_euler = (0, 0, angle)
    scene.collection.objects.link(ob)


# ---------------------------------------------------------------- main
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--asset', action='append', choices=ASSETS)
    parser.add_argument('--overwrite', action='store_true')
    parser.add_argument('--skip-render', action='store_true')
    parser.add_argument('--resolution', type=int, default=640)
    parser.add_argument('--output-root', type=Path, default=ROOT)
    args = parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
    if not bpy.app.background: raise RuntimeError('Requires isolated --background Blender')
    root = args.output_root.resolve()
    models, source, previews = root/'assets/art/vehicle', root/'art/blender/vehicle', root/'art/previews/vehicle'
    blend = source/'vehicle_parts.blend'
    names = args.asset or ASSETS
    existing = [p for p in [blend] + [models/(n+'.glb') for n in names] if p.exists()]
    if existing and not args.overwrite:
        raise FileExistsError(f'{[str(p) for p in existing]} exist: use --overwrite for deliberate rebuilds')
    for folder in [models, source, previews]: folder.mkdir(parents=True, exist_ok=True)
    (root/'art/.gdignore').touch()

    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.context.preferences.filepaths.save_version = 0
    main_scene = bpy.context.scene; main_scene.name = 'VehicleParts'
    setup_scene(main_scene, args.resolution, args.resolution)
    mat = material()
    objects, collections, stats, failures, extras = {}, {}, {}, [], {}
    for name in ASSETS:  # always rebuild every collection so the shared .blend stays complete
        coll = bpy.data.collections.new(name); main_scene.collection.children.link(coll)
        mesh = BUILDERS[name]()
        pts = mesh.points()
        extra, _ = add_markers(name, coll, pts)
        obj, children = mesh.object(name, mat, coll)
        obj['cells_godot'] = json.dumps(PARTS.get(name, []))
        for ob in extra: ob.parent = obj
        objects[name], collections[name] = obj, coll
        extras[name] = extra + [c for group in children.values() for c in group]
        obj.data.calc_loop_triangles()
        # Movable children are part of the part, so their triangles count too; their
        # vertices are already in `pts` (mesh.points() walks the pieces in part space).
        movable = [c for group in children.values() for c in group]
        for child in movable: child.data.calc_loop_triangles()
        stats[name] = {'triangles': len(obj.data.loop_triangles) + sum(len(c.data.loop_triangles) for c in movable),
                       'vertices': len(obj.data.vertices) + sum(len(c.data.vertices) for c in movable),
                       'inside_cells': check_points(name, pts)}
    bpy.context.view_layer.update()

    path = models/'manifest.json'
    manifest = json.loads(path.read_text('utf-8')) if path.exists() else {}
    manifest.update({'schema': 1, 'units': 'metres', 'grid_cell': CELL,
                     'coordinates': 'Godot: +X right, +Y up, -Z forward; part origin = centre of local cell (0,0,0)',
                     'source': 'art/blender/vehicle/vehicle_parts.blend (one collection per asset)',
                     'palette': dict(PALETTE)})
    manifest.setdefault('assets', {})
    rows = []
    for name in names:
        obj = objects[name]
        for ob in bpy.context.view_layer.objects: ob.select_set(False)
        obj.select_set(True); bpy.context.view_layer.objects.active = obj
        for ob in extras[name]: ob.select_set(True)
        glb = models/(name+'.glb')
        bpy.ops.export_scene.gltf(filepath=str(glb), export_format='GLB', use_selection=True,
                                  export_yup=True, export_animations=False, export_cameras=False,
                                  export_lights=False)
        info = glb_info(glb)
        lo, hi, tol = allowed_bounds(name)
        # Markers and movable pieces are checked separately: the empties are what the
        # runtime looks up by name, the pieces are what it turns.
        want = sorted(ob.name for ob in extras[name]
                      if not ob.name.startswith(('COL_', 'MOV_')))
        want_mov = sorted(ob.name for ob in extras[name] if ob.name.startswith('MOV_'))
        ok = stats[name]['inside_cells'] and info['triangles'] == stats[name]['triangles'] and \
            info['markers'] == want and info['movable'] == want_mov and info['proxy']['triangles'] == 12 and \
            all(lo[k]-tol-1e-5 <= info['min'][k] and info['max'][k] <= hi[k]+tol+1e-5 for k in range(3))
        budget = TRI_BUDGET.get(name, 600)
        rows.append((name, info['triangles'], budget, info['min'], info['max'], lo, hi, ok))
        if not ok: failures.append(name)
        entry = {'glb': 'res://assets/art/vehicle/'+name+'.glb', 'collection': name,
                 'triangles': info['triangles'], 'vertices': stats[name]['vertices'],
                 'bounds_godot': {'min': [round(v, 4) for v in info['min']], 'max': [round(v, 4) for v in info['max']]},
                 'glb_bytes': info['bytes'],
                 'collision_proxy': {'node': f'COL_{name}_proxy', 'shape': 'box',
                                     'min': [round(v, 4) for v in info['proxy']['min']],
                                     'max': [round(v, 4) for v in info['proxy']['max']]},
                 'mounts': {k: list(v) for k, v in MOUNTS.get(name, {}).items()}}
        if name in PARTS:
            entry['connections'] = [{'cell': list(c), 'direction': list(d)} for c, d in connection_faces(name)]
        if name in PARTS:
            entry['cells'] = [list(c) for c in PARTS[name]]
        else:
            entry.update(kind='building', footprint_m=SPECS['factory_footprint'], origin='ground centre',
                         exit_side='+Z (roll-up door and striped apron)')
        manifest['assets'][name] = entry
    manifest['assets'] = {k: manifest['assets'][k] for k in ASSETS if k in manifest['assets']}
    path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False)+'\n', 'utf-8')

    print('\nVEHICLE BOUNDS (Godot space, metres)')
    print(f'{"asset":<16}{"tris":>6}{"budget":>7}  {"min":<26}{"max":<26}{"allowed":<40}ok')
    fmt = lambda v: '(' + ', '.join(f'{x:+.3f}' for x in v) + ')'
    for name, tris, budget, mn, mx, lo, hi, ok in rows:
        flag = 'OK' if ok else 'FAIL'
        if tris > budget: flag += ' OVER_BUDGET'
        print(f'{name:<16}{tris:>6}{budget:>7}  {fmt(mn):<26}{fmt(mx):<26}{fmt(lo)+".."+fmt(hi):<40}{flag}')
    if failures:
        raise RuntimeError(f'Bounds/cell check failed: {failures}')

    if not args.skip_render:
        front_left, factory_view = (-1.1, 1.6, 1.05), (1.25, -1.6, 1.45)
        for name in names:
            for n2, coll in collections.items(): coll.hide_render = n2 != name
            # The object's own bound box already includes the movable children, whose world
            # transforms are settled by the view-layer update; reading body vertices alone
            # would frame the part without its rotor or its wheels.
            lo, hi = bound_box_godot(objects[name])
            render(main_scene, previews/(name+'.png'), blender_corners(to_blender(lo), to_blender(hi)),
                   factory_view if name == 'vehicle_factory' else front_left)
        for coll in collections.values(): coll.hide_render = False

        text_mat = bpy.data.materials.new('Label_White'); text_mat.use_nodes = True
        tb = next(n for n in text_mat.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
        tb.inputs['Base Color'].default_value = (.9, .9, .9, 1)
        sheet = bpy.data.scenes.new('ContactSheet'); setup_scene(sheet, 1800, 1200)
        # Grid rows run along the camera's screen axes so the sheet reads as a table.
        view = Vector((-.75, 1.2, 1.25)); toward = Vector((view.x, view.y, 0)).normalized()
        right = (-toward).cross(Z)
        corners, cols = [], 6
        for i, name in enumerate(PARTS):
            pts = [v.co for v in objects[name].data.vertices]
            lo = Vector([min(p[k] for p in pts) for k in range(3)]); hi = Vector([max(p[k] for p in pts) for k in range(3)])
            slot = right*(i % cols)*1.9 - toward*(i // cols)*2.5
            loc = slot - Vector(((lo.x+hi.x)/2, (lo.y+hi.y)/2, lo.z))
            instance(sheet, collections[name], loc)
            corners += [c + loc for c in blender_corners(lo, hi)]
            label(sheet, name, slot + toward*1.05, .2, text_mat, math.atan2(right.y, right.x))
            corners.append(slot + toward*1.25)
        render(sheet, previews/'contact_sheet.png', corners, view)

        asm = bpy.data.scenes.new('AssemblyCheck'); setup_scene(asm, 1400, 1000)
        corners = []
        for i, (name, cell, rot) in enumerate(ASSEMBLY):
            loc = Vector((cell[0]*CELL, -cell[2]*CELL, cell[1]*CELL))
            ob = instance(asm, collections[name], loc, math.radians(rot), f'Asm_{i:02d}_{name}')
            pts = [v.co for v in objects[name].data.vertices]
            lo = [min(p[k] for p in pts) for k in range(3)]; hi = [max(p[k] for p in pts) for k in range(3)]
            corners += blender_corners(lo, hi, ob.matrix_basis)
        render(asm, previews/'assembly_check.png', corners, (-1.2, 1.1, .95))
        render(asm, previews/'assembly_check_rear.png', corners, (1.3, -1.0, 1.1))

        air = bpy.data.scenes.new('AssemblyAir'); setup_scene(air, 1400, 1000)
        corners = []
        for i, (name, cell, rot) in enumerate(ASSEMBLY_AIR):
            loc = Vector((cell[0]*CELL, -cell[2]*CELL, cell[1]*CELL))
            ob = instance(air, collections[name], loc, math.radians(rot), f'Air_{i:02d}_{name}')
            pts = [v.co for v in objects[name].data.vertices]
            lo = [min(p[k] for p in pts) for k in range(3)]; hi = [max(p[k] for p in pts) for k in range(3)]
            corners += blender_corners(lo, hi, ob.matrix_basis)
        render(air, previews/'assembly_air.png', corners, (-1.2, 1.1, .95))
        render(air, previews/'assembly_air_below.png', corners, (1.1, -1.0, -.55))

    bpy.ops.wm.save_as_mainfile(filepath=str(blend))
    print('VEHICLE_ASSETS_OK', len(names), 'assets;', sum(r[1] for r in rows), 'triangles', flush=True)


if __name__ == '__main__': main()
