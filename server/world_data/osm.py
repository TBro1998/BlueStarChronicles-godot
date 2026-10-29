"""OSM full geometry validation, metric clipping and versioned resource inputs."""
import hashlib
import math
import re
from pyproj import CRS, Transformer
from shapely.geometry import MultiPoint, Polygon, LineString, Point, box, mapping, shape as geojson_shape
from shapely.ops import transform, polygonize_full, unary_union
from .grid import Block
from .store import canonical

RESOURCE_MODEL = 'steel-v3-building-way-count-provisional'
BUILDING_STEEL = 2.0


def is_building(tags):
    return tags.get('building') not in (None, '', 'no')


def needs_geometry(tags):
    return ('highway' in tags or tags.get('landuse') == 'industrial' or
            'waterway' in tags or tags.get('natural') in ('water', 'coastline', 'wetland'))


def building_point(element):
    """Representative position of a building way, not a polygon centroid."""
    if '_building_point' in element:
        return tuple(element['_building_point'])
    return min(coordinates(element.get('geometry')))


def building_footprint(points):
    """Minimum rotated rectangle of a building way: client ruin dressing, never collision or ownership."""
    unique = list(dict.fromkeys((float(x), float(y)) for x, y in points))
    if len(unique) < 3:
        return None
    lon0 = sum(p[0] for p in unique) / len(unique)
    lat0 = sum(p[1] for p in unique) / len(unique)
    # Same local equirectangular frame as WorldSamples; metres east and north of the mean node.
    ky = 6378137.0 * math.radians(1.0)
    kx = ky * math.cos(math.radians(lat0))
    rect = MultiPoint([((x - lon0) * kx, (y - lat0) * ky) for x, y in unique]).minimum_rotated_rectangle
    if rect.geom_type != 'Polygon':
        return None  # Collinear nodes have no area.
    corners = list(rect.exterior.coords)[:3]
    sides = [(corners[0], corners[1]), (corners[1], corners[2])]
    lengths = [math.dist(a, b) for a, b in sides]
    major = 0 if lengths[0] >= lengths[1] else 1
    (ax, ay), (bx, by) = sides[major]
    centre = rect.centroid
    return {'center': [round(lon0 + centre.x / kx, 7), round(lat0 + centre.y / ky, 7)],
            'length_m': round(lengths[major], 2), 'width_m': round(lengths[1 - major], 2),
            # Long axis, counter-clockwise from east; a rectangle repeats every 180 degrees.
            'angle_deg': round(math.degrees(math.atan2(by - ay, bx - ax)) % 180.0, 1)}


def building_height(tags):
    """Tagged height in metres (height, then levels x 3m); None lets the client pick a type default."""
    for key, scale in (('height', 1.0), ('building:height', 1.0), ('building:levels', 3.0)):
        value = str(tags.get(key, '')).strip().lower()
        match = re.match(r'([0-9]+(?:\.[0-9]+)?)', value)
        if not match:
            continue
        metres = float(match.group(1)) * scale
        if scale == 1.0 and ('ft' in value or "'" in value):
            metres *= 0.3048
        if 0 < metres <= 1000:
            return round(metres, 1)
    return None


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


# Road classes the client paints as cracked pavement. Footways, steps, stops, signals and crossings
# stay out: they are points or hairlines at one metre per voxel, and they would only bloat a snapshot.
PAVED_ROADS = frozenset((
    'motorway', 'trunk', 'primary', 'secondary', 'tertiary', 'unclassified', 'residential',
    'living_street', 'service', 'motorway_link', 'trunk_link', 'primary_link',
    'secondary_link', 'tertiary_link'))


def is_paved_road(feature):
    geometry = feature.get('geometry') or {}
    return (feature['properties'].get('highway') in PAVED_ROADS and
            geometry.get('type') in ('LineString', 'MultiLineString'))


def retain_playable_features(features):
    """Keep solver water geometry, building points used as gameplay ruins, and paved road lines.

    A road keeps only its `highway` class: the client turns the line into a strip of broken
    pavement, and every other tag would be dead weight in a content-hashed snapshot.
    """
    kept = []
    for feature in features:
        properties = feature['properties']
        if is_paved_road(feature):
            kept.append({**feature, 'properties': {'highway': properties['highway']}})
        elif (properties.get('resource') == 'ruin' or 'waterway' in properties or
              properties.get('natural') in ('water', 'coastline', 'wetland')):
            kept.append(feature)
    return kept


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
    for key, element in sorted(elements.items()):
        tags = element.get('tags', {})
        if tags.get('boundary') == 'administrative':
            continue
        if key[0] == 'way' and is_building(tags):
            point = building_point(element)
            if Block.at(*point) == block:
                building_count += 1
                # Retain an owned location even when the offline extractor omits
                # full building geometry. This is a gameplay ruin, not a survey.
                properties = {**tags, 'resource': 'ruin', 'scrap': int(BUILDING_STEEL)}
                footprint = element.get('_building_footprint')
                if footprint is None and element.get('geometry'):
                    try:
                        footprint = building_footprint(coordinates(element['geometry']))
                    except ValueError:
                        footprint = None
                # Visual-only extent: ownership, ids and the dig point stay on the representative node.
                if footprint is not None:
                    properties['ruin_footprint'] = footprint
                height = building_height(tags)
                if height is not None:
                    properties['ruin_height_m'] = height
                features.append({'type': 'Feature', 'id': f'way/{key[1]}',
                                 'properties': properties, 'geometry': mapping(Point(point))})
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
