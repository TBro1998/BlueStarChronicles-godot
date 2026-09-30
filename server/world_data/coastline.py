"""Polygonize directed OSM coastlines: land on the left, sea on the right.

Only supplied snapshot coverage is used. No DEM/landcover flood fill, gap repair,
network requests or inference of an ocean from an empty offshore tile.
"""
from collections import Counter

import shapely
from shapely.geometry import GeometryCollection, LineString, shape
from shapely.geometry.polygon import orient
from shapely.ops import polygonize_full, unary_union

VERSION = 'osm-directed-coast-v1'
PRECISION = 1e-7  # Same coordinate precision as the static water solver.
MAX_SEGMENTS = 100_000
MAX_INPUT_COORDINATES = 200_000


def ocean_region(envelopes, target_area):
    """Return (ocean polygon, source ids), or raise on incomplete/ambiguous topology.

    Quantization joins only coordinates at the declared precision, not arbitrary
    nearby ends. Interior nodes must have exactly one incoming and outgoing edge.
    The coverage boundary closes clipped chains, but never an inland dangling end.
    Each polygon face must agree with every incident directed coastline edge.
    """
    coverage = shapely.set_precision(unary_union([
        shapely.geometry.box(*e['snapshot']['bbox']) for e in envelopes]), PRECISION)
    target_area = shapely.set_precision(target_area, PRECISION)
    edges, source_ids = set(), set()
    input_coordinates = 0
    for envelope in sorted(envelopes, key=lambda e: e['snapshot']['block_id']):
        for feature in envelope['snapshot']['osm']['features']:
            if feature['properties'].get('natural') != 'coastline':
                continue
            geometry = shape(feature['geometry'])
            input_coordinates += int(shapely.get_num_coordinates(geometry))
            if input_coordinates > MAX_INPUT_COORDINATES:
                raise ValueError('Coastline input coordinate budget exceeded')
            # Normalization can retain a coast which only touches a tile corner.
            # It supplies no side evidence and must not turn the tile into sea.
            if geometry.geom_type in ('Point', 'MultiPoint') and coverage.boundary.covers(geometry):
                continue
            if (geometry.geom_type not in ('LineString', 'MultiLineString') or
                    geometry.is_empty or not geometry.is_valid or
                    shapely.get_coordinate_dimension(geometry) != 2):
                raise ValueError('Coastline must be nonempty valid directed XY line geometry: ' + feature['id'])
            quantized = shapely.set_precision(geometry, PRECISION)
            if quantized.is_empty:
                raise ValueError('Coastline collapsed at declared precision: ' + feature['id'])
            geometry = quantized.intersection(coverage)
            parts = list(shapely.get_parts(geometry))
            for part in parts:
                if part.is_empty or part.geom_type == 'Point':
                    continue  # A boundary touch has no area to classify.
                if part.geom_type != 'LineString':
                    raise ValueError('Unsupported clipped coastline geometry: ' + feature['id'])
                points = list(part.coords)
                for a, b in zip(points, points[1:]):
                    if a == b:
                        continue
                    if (b, a) in edges:
                        raise ValueError('Opposite coastline directions overlap: ' + feature['id'])
                    edges.add((a, b))
                    if len(edges) > MAX_SEGMENTS:
                        raise ValueError('Coastline segment budget exceeded')
                source_ids.add(feature['id'])
    if not edges:
        return GeometryCollection(), []

    incoming = Counter(b for a, b in edges)
    outgoing = Counter(a for a, b in edges)
    boundary = coverage.boundary
    for point in sorted(incoming.keys() | outgoing.keys()):
        ins, outs = incoming[point], outgoing[point]
        on_boundary = boundary.distance(shapely.Point(point)) < PRECISION / 10
        if ins > 1 or outs > 1 or (not on_boundary and (ins != 1 or outs != 1)):
            raise ValueError(f'Coastline gap, branch or inconsistent direction at {point}')
    ordered = sorted(edges)
    lines = [LineString(edge) for edge in ordered]
    # An interior crossing/overlap is not a valid coast, even if polygonize could
    # fabricate faces from it. Endpoint contacts were checked above.
    network = shapely.MultiLineString(lines)
    if not network.is_simple:
        raise ValueError('Coastlines cross or overlap away from their endpoints')
    faces, cuts, dangles, invalid = polygonize_full(unary_union([boundary, *lines]))
    if not cuts.is_empty or not dangles.is_empty or not invalid.is_empty:
        raise ValueError('Coastline does not partition the supplied coverage')

    ocean = []
    for face in faces.geoms:
        if face.intersection(target_area).area == 0:
            continue
        # CCW exterior and CW holes both place this face on their LEFT.
        face = orient(face, sign=1.0)
        sides = set()
        for ring in [face.exterior, *face.interiors]:
            points = list(ring.coords)
            for a, b in zip(points, points[1:]):
                if (a, b) in edges:
                    sides.add('land')
                if (b, a) in edges:
                    sides.add('sea')
        if len(sides) != 1:
            raise ValueError('Coastline face has conflicting directions or no sea/land evidence')
        if sides == {'sea'}:
            ocean.append(face)
    return unary_union(ocean).intersection(target_area), sorted(source_ids)
