"""Deterministic river topology and conservative surface/axis pairing, without fetching."""
import numpy as np
import shapely
from shapely.geometry import LineString, mapping, shape
from pyproj import Transformer
from shapely.ops import unary_union, linemerge

FLOWING = {'river', 'stream', 'canal', 'ditch', 'drain'}


def tree_reaches(geometry):
    parts = list(geometry.geoms) if geometry.geom_type == 'MultiLineString' else [geometry]
    if len(parts) > 64 or any(p.geom_type != 'LineString' or not p.is_simple or p.is_closed for p in parts):
        return None
    neighbors = {}
    for part in parts:
        a, b = tuple(part.coords[0]), tuple(part.coords[-1])
        neighbors.setdefault(a, set()).add(b)
        neighbors.setdefault(b, set()).add(a)
    if not neighbors or len(parts) != len(neighbors)-1:
        return None
    seen, pending = set(), [next(iter(neighbors))]
    while pending:
        node = pending.pop()
        if node in seen:
            continue
        seen.add(node)
        pending.extend(neighbors[node]-seen)
    return parts if len(seen) == len(neighbors) else None


def profile_levels(profile, longitude, latitude):
    longitude, latitude = np.broadcast_arrays(longitude, latitude)
    if profile['kind'] == 'standing':
        return np.full(longitude.shape, profile['surface_m'])
    reaches = profile.get('reaches', [profile])
    best = np.full(longitude.shape, np.inf)
    result = np.zeros(longitude.shape)
    for reach in reaches:
        project = Transformer.from_crs('EPSG:4326', reach['crs'], always_xy=True).transform
        points = shapely.points(*project(longitude, latitude))
        axis = shape(reach['axis_m'])
        distance = shapely.distance(axis, points)
        station = shapely.line_locate_point(axis, points)
        levels = np.interp(station, reach['stations_m'], reach['levels_m'])
        selected = distance < best
        result = np.where(selected, levels, result)
        best = np.minimum(best, distance)
    return result


def river_network(grouped, boundary):
    axes = {}
    nodes = {}
    for body_id, entry in sorted(grouped.items()):
        if entry['tags'].get('waterway') not in FLOWING:
            continue
        geometry = unary_union(entry['shapes'])
        if geometry.geom_type == 'MultiLineString':
            geometry = linemerge(geometry)
        if geometry.geom_type not in ('LineString', 'MultiLineString') or not geometry.is_simple:
            continue
        components = list(geometry.geoms) if geometry.geom_type == 'MultiLineString' else [geometry]
        if any(component.is_closed for component in components):
            continue
        axes[body_id] = geometry
    # Node the complete linework so a tributary ending inside a main way is a
    # degree-three junction, not an unrelated endpoint. No proximity snapping.
    network_lines = unary_union(list(axes.values()))
    pieces = list(network_lines.geoms) if network_lines.geom_type == 'MultiLineString' else ([network_lines] if not network_lines.is_empty else [])
    degree = {}
    for piece in pieces:
        for coordinate in (piece.coords[0], piece.coords[-1]):
            key = tuple(coordinate)
            degree[key] = degree.get(key, 0) + 1
            nodes[key] = sorted(body_id for body_id, axis in axes.items()
                                if axis.distance(shapely.Point(key)) < 1e-10)
    junctions = [{'coordinate': list(key), 'axis_ids': sorted(ids),
                  'degree': degree[key], 'boundary': boundary.distance(shapely.Point(key)) < 1e-7}
                 for key, ids in sorted(nodes.items())]
    pairs, diagnostics = {}, []
    for body_id, entry in sorted(grouped.items()):
        if entry['tags'].get('water') != 'river':
            continue
        surface = unary_union(entry['shapes'])
        if surface.geom_type not in ('Polygon', 'MultiPolygon'):
            continue
        candidates = []
        for axis_id, axis in axes.items():
            intersection = axis.intersection(surface)
            if intersection.length > 1e-7:
                candidates.append((axis_id, axis))
        if not candidates:
            diagnostics.append({'body_id': body_id, 'code': 'river_surface_axis_missing'})
            continue
        merged = unary_union([axis for _, axis in candidates])
        if merged.geom_type == 'MultiLineString':
            merged = linemerge(merged)
        # Clipping may split a long river outside this surface. Only its topology
        # inside the candidate surface must be a unique unbranched chain.
        clipped = merged.intersection(surface)
        if clipped.geom_type == 'MultiLineString':
            clipped = linemerge(clipped)
        reaches = tree_reaches(clipped)
        if reaches is None:
            diagnostics.append({'body_id': body_id, 'code': 'river_surface_axis_ambiguous',
                                'axis_ids': [key for key, _ in candidates]})
            continue
        pairs[body_id] = {'axis_ids': [key for key, _ in candidates],
                          'topology': 'tree' if len(reaches) > 1 else 'chain',
                          'axis_tags': {key: grouped[key]['tags'] for key, _ in candidates},
                          'axis_geometries': {key: mapping(axis) for key, axis in candidates},
                          'axis': mapping(merged), 'surface_axis': mapping(clipped)}
    return {'version': 'river-network-v2', 'nodes': junctions, 'pairs': pairs,
            'issues': diagnostics}


def fit_river_surface(body_id, geometry, tags, pair, heights, revisions, fit_body):
    """Use real polygon banks, not a guessed-width buffer, to constrain the axis profile."""
    from shapely.geometry import shape
    from shapely.ops import transform
    axis = shape(pair['surface_axis'])
    if axis.geom_type == 'MultiLineString':
        return fit_river_tree(body_id, geometry, tags, pair, heights, revisions, fit_body)
    # Reuse bounded river fitting and rejection of tide, seasonality and bad inputs.
    profile = fit_body(body_id, axis, {**tags, 'waterway': 'river'}, heights, revisions)
    crs = profile['crs']
    from pyproj import Transformer
    forward = Transformer.from_crs('EPSG:4326', crs, always_xy=True).transform
    inverse = Transformer.from_crs(crs, 'EPSG:4326', always_xy=True).transform
    metric = transform(forward, geometry)
    metric_axis = shape(profile['axis_m'])
    polygons = list(metric.geoms) if metric.geom_type == 'MultiPolygon' else [metric]
    rings = [ring for polygon in polygons for ring in [polygon.exterior, *polygon.interiors]]
    count = sum(max(8, int(np.ceil(ring.length/20))) for ring in rings)
    if count > 2048:
        raise ValueError('water_shore_sample_budget')
    points = [ring.interpolate(i/n, normalized=True) for ring in rings
              for n in [max(8, int(np.ceil(ring.length/20)))] for i in range(n)]
    stations = np.array([metric_axis.project(point) for point in points])
    elevations = heights.at(*inverse([p.x for p in points], [p.y for p in points]))
    target = np.asarray(profile['stations_m'])
    spacing = max(60.0, metric_axis.length/max(1, len(target)-1)*2)
    raw = []
    for position in target:
        local = elevations[np.abs(stations-position) <= spacing]
        if len(local) < 2:
            raise ValueError('river_bank_samples_missing')
        if np.percentile(local, 90)-np.percentile(local, 10) > 8:
            raise ValueError('river_bank_elevation_inconsistent')
        raw.append(float(np.percentile(local, 25)))
    raw = np.asarray(raw)
    if raw[0] < raw[-1]:
        metric_axis = LineString(list(metric_axis.coords)[::-1])
        raw = raw[::-1]
    levels = np.minimum.accumulate(raw)
    if np.max(np.abs(levels-raw)) > 8 or np.max(np.abs(np.diff(levels))/np.diff(target)) > .2:
        raise ValueError('river_profile_inconsistent')
    profile.update(source_geometry=mapping(geometry), source_tags=tags,
                   footprint=mapping(geometry), axis_m=mapping(metric_axis),
                   levels_m=np.round(levels, 3).tolist(), pairing=pair,
                   level_method='polygon_banks_q25_monotone', width_method='osm_surface_polygon')
    profile.pop('width_m', None)
    return profile


def fit_river_tree(body_id, geometry, tags, pair, heights, revisions, fit_body):
    parts = tree_reaches(shape(pair['surface_axis']))
    if parts is None:
        raise ValueError('river_network_not_a_tree')
    candidates = []
    for index, part in enumerate(sorted(parts, key=lambda p: p.wkb_hex)):
        local_pair = {**pair, 'surface_axis': mapping(part), 'topology': 'chain'}
        candidate = fit_river_surface(f'{body_id}/reach/{index}', geometry, tags, local_pair,
                                      heights, revisions, fit_body)
        candidates.append(candidate)
    if sum(len(p['stations_m']) for p in candidates) > 2048:
        raise ValueError('river_network_sample_budget')
    nodes, endpoints = {}, []
    for candidate in candidates:
        axis = shape(candidate['axis_m'])
        inverse = Transformer.from_crs(candidate['crs'], 'EPSG:4326', always_xy=True).transform
        keys = []
        for coordinate, value in [(axis.coords[0], candidate['levels_m'][0]),
                                   (axis.coords[-1], candidate['levels_m'][-1])]:
            key = tuple(round(v, 7) for v in inverse(*coordinate))
            nodes.setdefault(key, []).append(value)
            keys.append(key)
        endpoints.append(keys)
    # A shared node takes the lowest incident candidate level. Propagate only
    # downhill; bound the correction before accepting this game-water profile.
    levels = {key: min(values) for key, values in nodes.items()}
    for _ in range(len(nodes)):
        changed = False
        for upstream, downstream in endpoints:
            if levels[downstream] > levels[upstream]:
                levels[downstream] = levels[upstream]
                changed = True
        if not changed:
            break
    reaches = []
    for candidate, (upstream, downstream) in zip(candidates, endpoints):
        original = np.asarray(candidate['levels_m'])
        updated = np.clip(original, levels[downstream], levels[upstream])
        updated[0], updated[-1] = levels[upstream], levels[downstream]
        if np.max(np.abs(updated-original)) > 8:
            raise ValueError('river_junction_correction_exceeds_model')
        if np.max(np.abs(np.diff(updated))/np.diff(candidate['stations_m'])) > .2:
            raise ValueError('river_junction_gradient_exceeds_model')
        reaches.append({key: candidate[key] for key in ('crs', 'axis_m', 'stations_m')})
        reaches[-1]['levels_m'] = np.round(updated, 3).tolist()
    result = {key: candidates[0][key] for key in ('solver_version', 'source_revisions', 'crs',
                                                'depth_m', 'depth_method', 'width_method')}
    result.update(id=body_id, kind='flowing_network', source_geometry=mapping(geometry),
                  source_tags=tags, footprint=mapping(geometry), pairing=pair, reaches=reaches,
                  level_method='tree_shared_nodes_downhill_v1',
                  junction_levels=[{'coordinate':list(key), 'surface_m':round(value, 3)}
                                   for key, value in sorted(levels.items()) if len(nodes[key]) > 1])
    return result
