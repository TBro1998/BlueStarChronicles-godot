"""Bounded inland water inputs. No network access and no implicit snapshot migration."""
import hashlib
import math
import numpy as np
import shapely
from pyproj import CRS, Transformer
from shapely.geometry import box, mapping, shape, LineString
from shapely.ops import transform, unary_union, linemerge
from .store import canonical

VERSION = 'inland-water-v1'
STILL = {'lake', 'pond', 'reservoir', 'basin'}
FLOWING = {'river', 'stream', 'canal', 'ditch', 'drain'}
MAX_CONTEXTS = 9
MAX_SHORE_SAMPLES = 2048
MAX_BODY_LENGTH_M = 50000
MAX_SHORE_SPREAD_M = 8.0


def digest(value):
    return hashlib.sha256(canonical(value)).hexdigest()


def projection(geometry):
    center = geometry.centroid
    crs = CRS.from_proj4(f'+proj=aeqd +lat_0={center.y:.7f} +lon_0={center.x:.7f} +datum=WGS84 +units=m')
    forward = Transformer.from_crs('EPSG:4326', crs, always_xy=True).transform
    inverse = Transformer.from_crs(crs, 'EPSG:4326', always_xy=True).transform
    return crs.to_string(), forward, inverse


def tags_for(feature):
    tags = feature['properties']
    return {key: tags[key] for key in ('natural', 'water', 'waterway', 'width', 'intermittent',
                                      'tidal', 'tunnel', 'layer', 'fixme') if key in tags}


class Heights:
    def __init__(self, envelopes):
        self.tiles = []
        for envelope in sorted(envelopes, key=lambda item: item['snapshot']['block_id']):
            snapshot = envelope['snapshot']
            data = snapshot['terrain']
            w, h = data['width'], data['height']
            values = np.asarray(data['values_m'], dtype=float).reshape(h, w)
            if w < 2 or h < 2 or not np.isfinite(values).all():
                raise ValueError('Invalid water elevation input')
            self.tiles.append((snapshot['bbox'], values))

    def at(self, longitude, latitude):
        longitude, latitude = np.broadcast_arrays(longitude, latitude)
        result = np.full(longitude.shape, np.nan)
        for (west, south, east, north), values in self.tiles:
            valid = ((longitude >= west-1e-10) & (longitude <= east+1e-10)
                     & (latitude >= south-1e-10) & (latitude <= north+1e-10))
            x = np.clip((longitude-west)/(east-west), 0, 1)*(values.shape[1]-1)
            y = np.clip((north-latitude)/(north-south), 0, 1)*(values.shape[0]-1)
            x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int)
            x1, y1 = np.minimum(x0+1, values.shape[1]-1), np.minimum(y0+1, values.shape[0]-1)
            fx, fy = x-x0, y-y0
            sampled = ((values[y0, x0]*(1-fx)+values[y0, x1]*fx)*(1-fy)
                       + (values[y1, x0]*(1-fx)+values[y1, x1]*fx)*fy)
            overlap = valid & np.isfinite(result)
            if np.any(np.abs(result[overlap]-sampled[overlap]) > 0.1):
                raise ValueError('Neighbor elevation seam exceeds 0.1 m')
            result = np.where(valid & ~np.isfinite(result), sampled, result)
        if not np.isfinite(result).all():
            raise ValueError('Water elevation neighborhood is incomplete')
        return result


def ring_points(geometry, inverse):
    polygons = list(geometry.geoms) if geometry.geom_type == 'MultiPolygon' else [geometry]
    rings = [ring for polygon in polygons for ring in [polygon.exterior, *polygon.interiors]]
    counts = [max(8, math.ceil(ring.length/20)) for ring in rings]
    if sum(counts) > MAX_SHORE_SAMPLES:
        raise ValueError('water_shore_sample_budget')
    points = [ring.interpolate(i/count, normalized=True) for ring, count in zip(rings, counts)
              for i in range(count)]
    return inverse(np.array([p.x for p in points]), np.array([p.y for p in points]))


def fit_body(body_id, geometry, tags, heights, revisions):
    crs, forward, inverse = projection(geometry)
    metric = transform(forward, geometry)
    if tags.get('tidal') == 'yes':
        raise ValueError('tidal_datum_required')
    if tags.get('intermittent') == 'yes':
        raise ValueError('seasonal_water_model_required')
    if 'fixme' in tags:
        raise ValueError('water_source_requires_review')
    profile = {'id': body_id, 'solver_version': VERSION, 'source_geometry': mapping(geometry),
               'source_tags': tags, 'source_revisions': revisions, 'crs': crs}
    if metric.geom_type in ('Polygon', 'MultiPolygon'):
        if tags.get('water') not in STILL:
            raise ValueError('river_axis_or_water_kind_required')
        longitude, latitude = ring_points(metric, inverse)
        samples = heights.at(longitude, latitude)
        if np.percentile(samples, 90)-np.percentile(samples, 10) > MAX_SHORE_SPREAD_M:
            raise ValueError('shore_elevation_inconsistent')
        profile.update(kind='standing', surface_m=round(float(np.percentile(samples, 25)), 3),
                       depth_m=2.0, footprint=mapping(geometry),
                       level_method='shore_dem_q25', depth_method='game_default_2m')
    elif metric.geom_type in ('LineString', 'MultiLineString') and tags.get('waterway') in FLOWING:
        if metric.geom_type == 'MultiLineString':
            metric = linemerge(metric)
        if metric.geom_type != 'LineString' or not metric.is_simple or metric.is_closed:
            raise ValueError('river_network_topology_required')
        if not 2 <= metric.length <= MAX_BODY_LENGTH_M:
            raise ValueError('river_extent_budget')
        default_width = 12.0 if tags['waterway'] == 'river' else 4.0
        try:
            width = float(tags.get('width', default_width))
        except (TypeError, ValueError):
            raise ValueError('invalid_river_width')
        if not math.isfinite(width) or not 1 <= width <= 500:
            raise ValueError('invalid_river_width')
        count = max(3, math.ceil(metric.length/30)+1)
        if count > MAX_SHORE_SAMPLES:
            raise ValueError('water_shore_sample_budget')
        stations = np.linspace(0, metric.length, count)
        points = [metric.interpolate(float(distance)) for distance in stations]
        coords = np.array([(p.x, p.y) for p in points])
        tangent = np.gradient(coords, axis=0)
        lengths = np.linalg.norm(tangent, axis=1)
        if (lengths < 1e-6).any():
            raise ValueError('river_network_topology_required')
        normal = np.column_stack((-tangent[:, 1], tangent[:, 0]))/lengths[:, None]
        banks = []
        for sign in (-1, 1):
            bank = coords + normal*(width/2+2)*sign
            banks.append(heights.at(*inverse(bank[:, 0], bank[:, 1])))
        raw = np.minimum(*banks)
        smooth = np.array([np.median(raw[max(0, i-2):i+3]) for i in range(count)])
        if smooth[0] < smooth[-1]:
            metric = LineString(list(metric.coords)[::-1])
            smooth = smooth[::-1]
        levels = np.minimum.accumulate(smooth)
        if np.max(np.abs(levels-smooth)) > MAX_SHORE_SPREAD_M:
            raise ValueError('river_profile_inconsistent')
        if np.max(np.abs(np.diff(levels))/np.diff(stations)) > 0.2:
            raise ValueError('river_gradient_exceeds_model')
        footprint = transform(inverse, metric.buffer(width/2))
        profile.update(kind='flowing', depth_m=1.5, footprint=mapping(footprint),
                       axis_m=mapping(metric), stations_m=np.round(stations, 6).tolist(),
                       levels_m=np.round(levels, 3).tolist(), width_m=width,
                       width_method='osm_metres' if 'width' in tags else 'game_default',
                       level_method='bank_dem_median_monotone', depth_method='game_default_1.5m')
    else:
        raise ValueError('unsupported_water_geometry')
    return profile


def solve(envelopes, target_id, existing_profiles=None, side=601):
    if not 1 <= len(envelopes) <= MAX_CONTEXTS or not 3 <= side <= 601:
        raise ValueError('Water context/grid budget exceeded')
    existing_profiles = existing_profiles or {}
    targets = [e for e in envelopes if e['snapshot']['block_id'] == target_id]
    if len(targets) != 1 or len({e['snapshot']['block_id'] for e in envelopes}) != len(envelopes):
        raise ValueError('Expected unique water context blocks including target')
    target = targets[0]
    west, south, east, north = target['snapshot']['bbox']
    for envelope in envelopes:
        w, s, e, n = envelope['snapshot']['bbox']
        if w < west-(east-west)-1e-9 or e > east+(east-west)+1e-9 or s < south-(north-south)-1e-9 or n > north+(north-south)+1e-9:
            raise ValueError('Water contexts must be immediate neighbors')
    revisions = sorted(e['revision'] for e in envelopes)
    context = unary_union([box(*e['snapshot']['bbox']) for e in envelopes])
    heights = Heights(envelopes)
    grouped, problems, skipped = {}, [], []
    def issue(code, body_id=None, **details):
        problems.append({'code': code, **({'body_id': body_id} if body_id else {}), **details})
    for envelope in sorted(envelopes, key=lambda e: e['snapshot']['block_id']):
        for feature in envelope['snapshot']['osm']['features']:
            tags = tags_for(feature)
            natural, waterway = tags.get('natural'), tags.get('waterway')
            if natural == 'coastline':
                issue('coastline_datum_and_topology_required', feature['id'])
                continue
            if natural != 'water' and waterway not in FLOWING:
                continue
            if tags.get('tunnel') not in (None, 'no') or tags.get('layer') == '-1':
                skipped.append({'body_id': feature['id'], 'reason': 'subsurface_waterway'})
                continue
            geometry = shapely.set_precision(shape(feature['geometry']), 1e-7)
            entry = grouped.setdefault(feature['id'], {'tags': tags, 'shapes': []})
            if entry['tags'] != tags:
                issue('water_source_revision_conflict', feature['id'])
            entry['shapes'].append(geometry)
    if len(grouped) > 256:
        raise ValueError('Water body budget exceeded (256 per context)')
    from .rivers import river_network, fit_river_surface, profile_levels
    network = river_network(grouped, context.boundary)
    for problem in network['issues']:
        geometry = unary_union(grouped[problem['body_id']]['shapes'])
        if geometry.intersects(box(west, south, east, north)):
            problems.append(problem)
    profiles, new_profiles = [], []
    target_box = box(west, south, east, north)
    for body_id, entry in sorted(grouped.items()):
        geometry = unary_union(entry['shapes'])
        if not geometry.intersects(target_box):
            continue
        if not geometry.is_valid or geometry.is_empty:
            issue('invalid_water_geometry', body_id)
            continue
        existing = existing_profiles.get(body_id)
        if existing:
            if existing.get('solver_version') != VERSION:
                issue('water_solver_version_conflict', body_id)
                continue
            expected = shapely.set_precision(shape(existing['source_geometry']).intersection(context), 1e-7)
            if existing['source_tags'] != entry['tags'] or not expected.equals(geometry):
                issue('water_source_revision_conflict', body_id)
                continue
            if existing.get('pairing'):
                saved = existing['pairing']
                conflict = False
                for axis_id, axis_geometry in saved['axis_geometries'].items():
                    expected_axis = shapely.set_precision(shape(axis_geometry).intersection(context), 1e-7)
                    if expected_axis.is_empty:
                        continue
                    current_axis = grouped.get(axis_id)
                    if current_axis is None or current_axis['tags'] != saved['axis_tags'][axis_id]:
                        conflict = True
                        break
                    if not expected_axis.equals(unary_union(current_axis['shapes'])):
                        conflict = True
                        break
                current_pair = network['pairs'].get(body_id)
                if current_pair and set(current_pair['axis_ids']) - set(saved['axis_ids']):
                    conflict = True
                if conflict or current_pair is None:
                    issue('river_axis_revision_conflict', body_id)
                    continue
            profiles.append(existing)
            continue
        # Never close a clipped river or lake along a query/block boundary.
        if geometry.distance(context.boundary) < 1e-7:
            issue('water_neighborhood_required', body_id)
            continue
        try:
            pair = network['pairs'].get(body_id)
            if pair:
                if any(grouped[key]['tags'].get('tidal') == 'yes' for key in pair['axis_ids']):
                    raise ValueError('tidal_datum_required')
                if any(grouped[key]['tags'].get('intermittent') == 'yes' for key in pair['axis_ids']):
                    raise ValueError('seasonal_water_model_required')
                if any('fixme' in grouped[key]['tags'] for key in pair['axis_ids']):
                    raise ValueError('water_source_requires_review')
                profile = fit_river_surface(body_id, geometry, entry['tags'], pair, heights,
                                            revisions, fit_body)
            else:
                profile = fit_body(body_id, geometry, entry['tags'], heights, revisions)
            if not context.covers(shape(profile['footprint'])):
                raise ValueError('water_neighborhood_required')
            profiles.append(profile)
            new_profiles.append(profile)
        except ValueError as error:
            issue(str(error), body_id)
    # A solved river polygon owns its covered centerlines. Do not overlay a second
    # default-width river with independently fitted water levels over the real face.
    paired_coverage = {}
    for profile in profiles:
        for axis_id in profile.get('pairing', {}).get('axis_ids', []):
            paired_coverage.setdefault(axis_id, []).append(shape(profile['footprint']))
    covered_axes = {axis_id for axis_id, faces in paired_coverage.items()
                    if axis_id in grouped and unary_union(faces).buffer(1e-9).covers(unary_union(grouped[axis_id]['shapes']))}
    profiles = [p for p in profiles if p['id'] not in covered_axes]
    new_profiles = [p for p in new_profiles if p['id'] not in covered_axes]
    redundant_axis_errors = {'water_neighborhood_required', 'river_extent_budget', 'river_network_topology_required',
                             'river_profile_inconsistent', 'river_gradient_exceeds_model',
                             'Water elevation neighborhood is incomplete'}
    problems = [p for p in problems if not (p.get('body_id') in covered_axes
                                           and p['code'] in redundant_axis_errors)]
    # Check geometric junctions independently of grid samples: narrow crossings can
    # otherwise disappear between nodes and silently acquire inconsistent levels.
    for index, profile in enumerate(profiles):
        for other in profiles[index+1:]:
            overlap = shape(profile['footprint']).intersection(shape(other['footprint']))
            if overlap.is_empty:
                continue
            positions = [overlap.representative_point(), *[
                shapely.Point(x, y) for x, y in list(shapely.get_coordinates(overlap))[::max(1, len(shapely.get_coordinates(overlap))//16)]]]
            def levels_at(item):
                return profile_levels(item, [p.x for p in positions], [p.y for p in positions])
            if np.max(np.abs(levels_at(profile)-levels_at(other))) > 0.25:
                issue('water_junction_level_conflict', profile['id'], other_body_id=other['id'])
    lon, lat = np.meshgrid(np.linspace(west, east, side), np.linspace(north, south, side))
    distance = np.full(lon.shape, 1000000.0)
    surface = np.zeros(lon.shape)
    depth = np.zeros(lon.shape)
    owner = np.zeros(lon.shape, dtype=int)
    footprints = []
    for index, profile in enumerate(profiles, 1):
        footprint = shape(profile['footprint'])
        footprints.append(footprint)
        w, s, e, n = footprint.bounds
        pad = max(east-west, north-south)/(side-1)*2
        region = (lon >= w-pad) & (lon <= e+pad) & (lat >= s-pad) & (lat <= n+pad)
        if not region.any():
            continue
        forward = Transformer.from_crs('EPSG:4326', profile['crs'], always_xy=True).transform
        polygon = transform(forward, footprint)
        x, y = forward(lon[region], lat[region])
        points = shapely.points(x, y)
        inside = shapely.covers(polygon, points)
        signed = shapely.distance(points, polygon.boundary)*np.where(inside, -1.0, 1.0)
        levels = profile_levels(profile, lon[region], lat[region])
        overlap = inside & (distance[region] < 0)
        if np.any(np.abs(surface[region][overlap]-levels[overlap]) > 0.25):
            issue('water_junction_level_conflict', profile['id'])
        take = signed < distance[region]
        distance[region] = np.where(take, signed, distance[region])
        surface[region] = np.where(take, levels, surface[region])
        depth[region] = np.where(take, profile['depth_m'], depth[region])
        owner[region] = np.where(take, index, owner[region])
        if not inside.any():
            issue('water_below_grid_resolution', profile['id'])
    cover = target['snapshot']['landcover']
    classes = np.asarray(cover['classes']).reshape(cover['height'], cover['width'])
    rows, columns = np.where(classes == 80)
    unmatched = 0
    if len(rows):
        xs = west+(columns+0.5)/cover['width']*(east-west)
        ys = north-(rows+0.5)/cover['height']*(north-south)
        covered = shapely.covers(unary_union(footprints), shapely.points(xs, ys))
        unmatched = int((~covered).sum())
        if unmatched:
            issue('unclassified_permanent_water', cells=unmatched)
    # Stable diagnostics and arrays are part of the immutable derived revision.
    unique = {canonical(problem): problem for problem in problems}
    problems = [unique[key] for key in sorted(unique)]
    solution = {'solver_version': VERSION, 'base_revision': target['revision'], 'block_id': target_id,
                'context_revisions': revisions, 'ready': not problems, 'issues': problems,
                'river_network': network,
                'skipped_features': skipped, 'profiles': profiles,
                'grid': {'width': side, 'height': side, 'layout': 'north_to_south_row_major_nodes',
                         'signed_distance_m': np.round(distance, 4).ravel().tolist(),
                         'surface_m': np.round(surface, 4).ravel().tolist(),
                         'depth_m': np.round(depth, 4).ravel().tolist(),
                         'body_index': owner.ravel().tolist()},
                'policy': {'shore_ramp_m': 2.0, 'bathymetry': 'procedural_not_surveyed',
                           'wetlands': 'ecology_not_automatic_open_water',
                           'unmatched_worldcover_water_cells': unmatched}}
    return solution, new_profiles
