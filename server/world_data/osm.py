"""OSM full geometry validation, metric clipping and versioned resource inputs."""
import hashlib
import math
from pyproj import CRS, Transformer
from shapely.geometry import Polygon, LineString, Point, box, mapping, shape as geojson_shape
from shapely.ops import transform, polygonize_full, unary_union
from .grid import Block
from .store import canonical

RESOURCE_MODEL = 'steel-v2-building-count-provisional'
BUILDING_STEEL = 2.0


def is_building(tags):
    return tags.get('building') not in (None, '', 'no')


def needs_geometry(tags):
    return ('highway' in tags or tags.get('landuse') == 'industrial' or
            'waterway' in tags or tags.get('natural') in ('water', 'coastline', 'wetland'))


def building_point(element):
    if '_building_point' in element:
        return tuple(element['_building_point'])
    if element['type'] == 'way':
        return min(coordinates(element.get('geometry')))
    members = element.get('members', [])
    if not members or any(m.get('type') != 'way' for m in members):
        raise ValueError('Incomplete or unsupported building relation')
    points = []
    for member in members:
        member_points = coordinates(member.get('geometry'))
        if member.get('role', '') in ('', 'outer'):
            points.extend(member_points)
    if not points:
        raise ValueError('Building relation has no outer nodes')
    return min(points)

TAGS = ('building', 'highway', 'railway', 'landuse', 'natural', 'waterway',
        'man_made', 'power', 'pipeline', 'amenity')
ROAD_WEIGHTS = {'motorway': 4, 'trunk': 3, 'primary': 2, 'secondary': 1.5,
                'tertiary': 1.2, 'residential': 1, 'service': 0.5}


def query_for(bounds, timestamp=None):
    bbox = ','.join(f'{v:.8f}' for v in bounds)
    date = f'[date:"{timestamp}"]' if timestamp else ''
    tags = '|'.join(TAGS)
    tagged = f'[~"^({tags})$"~".*"]'
    # Materialize the spatial set before historical tag filtering. Repeating combined
    # bbox/tag queries can scan global attic tag indexes even for tiny windows.
    selectors = f'(nw.local{tagged};relation.local["type"="multipolygon"]{tagged};)'
    return ('[out:json][timeout:60][maxsize:67108864]' + date
            + f';nwr({bbox})->.local;' + selectors + ';out meta geom;')


def coordinates(geometry):
    if not geometry or any(p is None or 'lon' not in p or 'lat' not in p for p in geometry):
        raise ValueError('Incomplete OSM geometry')
    points = [(p['lon'], p['lat']) for p in geometry]
    if any(not math.isfinite(x) or not math.isfinite(y) or not -180 <= x <= 180
           or not -90 <= y <= 90 for x, y in points):
        raise ValueError('Invalid OSM coordinate')
    return points


def geometry_for(element):
    # Offline importer supplies assembled multipolygons (including holes).
    if '_geometry' in element:
        return geojson_shape(element['_geometry'])
    tags = element.get('tags', {})
    kind = element['type']
    if kind == 'node':
        return Point(coordinates([element])[0])
    if kind == 'way':
        points = coordinates(element.get('geometry'))
        area = (tags.get('area') != 'no' and tags.get('natural') != 'coastline'
                and points[0] == points[-1] and
                any(k in tags for k in ('building', 'landuse', 'natural', 'amenity')))
        return Polygon(points) if area else LineString(points)
    if kind == 'relation':
        # Route/site relations do not define a footprint; only area relations contribute.
        if tags.get('type') != 'multipolygon':
            return None
        rings = {'outer': [], 'inner': []}
        for member in element.get('members', []):
            role = member.get('role') or 'outer'
            if role not in rings:
                continue
            if member.get('type') != 'way':
                raise ValueError('Nested multipolygon requires explicit resolution')
            rings[role].append(LineString(coordinates(member.get('geometry'))))
        if not rings['outer']:
            raise ValueError('Multipolygon missing outer rings')
        polygons = {}
        for role, lines in rings.items():
            closed, open_lines = [], []
            # Valid closed members may share an edge/start node. Polygonizing them
            # together can report cuts; validate their rings before taking the union.
            for line in lines:
                if line.is_closed:
                    ring = Polygon(line)
                    if not ring.is_valid:
                        raise ValueError('Invalid multipolygon ring')
                    closed.append(ring)
                else:
                    open_lines.append(line)
            faces, cuts, dangles, invalid = polygonize_full(open_lines)
            if not cuts.is_empty or not dangles.is_empty or not invalid.is_empty:
                raise ValueError('Incomplete multipolygon ring')
            polygons[role] = unary_union(closed + list(faces.geoms))
        if not polygons['outer'].covers(polygons['inner']) and not polygons['inner'].is_empty:
            raise ValueError('Multipolygon inner ring lies outside outer rings')
        return polygons['outer'].difference(polygons['inner'])
    raise ValueError('Unsupported OSM element type')


def normalize(block, responses):
    elements = {}
    sources = []
    for response, source in responses:
        sources.append({**source, 'sha256': hashlib.sha256(canonical(response)).hexdigest()})
        for element in response['elements']:
            key = (element['type'], element['id'])
            if key in elements and canonical(elements[key]) != canonical(element):
                raise ValueError('OSM element changed across subqueries')
            elements[key] = element
    west, south, east, north = block.bbox
    projection = CRS.from_proj4(f'+proj=aeqd +lat_0={(south+north)/2} +lon_0={(west+east)/2} +datum=WGS84 +units=m')
    project = Transformer.from_crs('EPSG:4326', projection, always_xy=True).transform
    clip = box(west, south, east, north)
    features, roads, industrial = [], [], []
    building_count = 0
    water = False
    # Tagged member ways should not be counted a second time as relation footprints.
    building_members = {m['ref'] for e in elements.values() if e['type'] == 'relation'
                        and is_building(e.get('tags', {})) and e.get('tags', {}).get('type') == 'multipolygon'
                        for m in e.get('members', []) if m['type'] == 'way'}
    for key, element in sorted(elements.items()):
        tags = element.get('tags', {})
        if tags.get('boundary') == 'administrative':
            continue
        if is_building(tags) and key[0] in ('way', 'relation') and not (key[0] == 'way' and key[1] in building_members):
            point = building_point(element)
            if Block.at(*point) == block:
                building_count += 1
        if not needs_geometry(tags):
            continue
        shape = geometry_for(element)
        if shape is None:
            continue
        if not shape.is_valid:
            raise ValueError(f'Invalid OSM geometry {key}')
        clipped = shape.intersection(clip)
        if clipped.is_empty:
            continue
        water |= ('waterway' in tags or tags.get('natural') in ('water', 'coastline', 'wetland'))
        metric = transform(project, clipped)
        if 'highway' in tags and metric.geom_type in ('LineString', 'MultiLineString'):
            # Shared east/north boundary belongs only to the adjacent cell.
            owned = clipped.difference(LineString([(east, south), (east, north), (west, north)]))
            roads.append((transform(project, owned).length, ROAD_WEIGHTS.get(tags['highway'], 0.5)))
        if tags.get('landuse') == 'industrial':
            industrial.append(metric)
        features.append({'type': 'Feature', 'id': f'{key[0]}/{key[1]}',
                         'properties': tags, 'geometry': mapping(clipped)})
    length = sum(m for m, _ in roads)
    weighted = sum(m*w for m, w in roads)
    industrial_area = unary_union(industrial).area if industrial else 0.0
    # Provisional gameplay units, never described as surveyed real-world tonnes.
    total = round(building_count * BUILDING_STEEL + weighted * 0.1 + industrial_area * 0.01, 3)
    return {'features': features, 'sources': sources, 'has_water_features': water,
            'resources': {'model': RESOURCE_MODEL, 'unit': 'game_unit',
                          'building_count': building_count, 'road_length_m': length,
                          'weighted_road_length_m': weighted, 'industrial_area_m2': industrial_area,
                          'steel_total': total}}
