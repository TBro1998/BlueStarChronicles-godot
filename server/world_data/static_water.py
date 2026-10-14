"""Explicit opt-in static game water, not surveyed hydrology or tidal simulation."""
import hashlib
import math
import numpy as np
import shapely
from affine import Affine
from pyproj import Transformer
from rasterio.features import shapes, rasterize
from shapely.geometry import shape, mapping, box, LineString
from shapely.ops import transform, unary_union, linemerge
from .store import canonical
from .water import Heights, projection
from .coastline import ocean_region, VERSION as COASTLINE_VERSION
from .static_transition import solve_transition

VERSION = 'game-static-water-v2'
OCEAN_SOURCE_ID = 'ocean/game-zero-m-v1'
FLOWING = ('river','stream','canal','ditch','drain')
# A dense 0.1-degree city block can contain >1,000 separately tagged stream
# segments. Bound both identity count and geometry work, not just a small count
# of OSM ids. These limits never permit dropping features or changing the grid.
MAX_STATIC_FEATURES = 4096
MAX_STATIC_INPUT_COORDINATES = 200_000
MAX_STATIC_SOURCE_COORDINATES = 400_000
MAX_STATIC_TRANSITIONS = 16
# OSM ways are direction-unreliable, so a river profile is only ever a game
# approximation fitted from bank DEM samples, bounded in samples and chains.
MAX_RIVER_STATIONS = 512
MAX_RIVER_CHAINS = 256
# A locked neighbour boundary level is matched exactly at its node and the
# difference fades out along the channel, instead of tilting the whole river.
PIN_DECAY_M = 400.0
MAX_PIN_CORRECTION_SLOPE = 0.05
MAX_PIN_CORRECTION_M = 50.0
# Published ground adjustment. Water nodes are carved DEPTH_M below the surface;
# dry nodes next to water sit on a berm just above it. Away from it, filled
# banks fall at FILL_SLOPE and cut banks rise at CUT_SLOPE until they meet the
# source terrain; valley walls up to CUT_SLOPE*BANK_RADIUS_M high are absorbed.
DEPTH_M = 2.0
WET_RAMP_M = 2.0
BERM_RISE_M = 0.1
FILL_SLOPE = 0.5
CUT_SLOPE = 1.0
BANK_RADIUS_M = 600.0
# Where a tributary chain ends above the channel it joins, its lower end is
# eased down to the junction level without exceeding this added gradient.
MAX_JOIN_GRADIENT = 0.2


def component_members(sources, components):
    """Same exact intersects semantics as all-pairs, with spatial candidate pruning."""
    ids = list(sources)
    if not ids:
        return [[] for _ in components]
    tree = shapely.STRtree(list(sources.values()))
    return [sorted(ids[int(i)] for i in tree.query(component, predicate='intersects'))
            for component in components]


def bank_profile(metric, width, heights, inverse):
    """Monotone longitudinal water levels along one metric river axis.

    OSM way direction is not a flow declaration, so the lower bank sample is
    smoothed and then forced downhill from whichever end is higher. A sink can
    only be flattened, never inverted. Returns None for unusable geometry; the
    caller then keeps the flat static level for that group.
    """
    if metric.geom_type != 'LineString' or metric.is_closed or metric.length < 2.0:
        return None
    count = max(3, min(MAX_RIVER_STATIONS, math.ceil(metric.length/30)+1))
    stations = np.linspace(0.0, metric.length, count)
    coords = np.array([(p.x, p.y) for p in (metric.interpolate(float(d)) for d in stations)])
    tangent = np.gradient(coords, axis=0)
    lengths = np.linalg.norm(tangent, axis=1)
    if (lengths < 1e-6).any():
        return None
    normal = np.column_stack((-tangent[:,1], tangent[:,0]))/lengths[:,None]
    banks = [heights.at(*inverse(*(coords + normal*(width/2+1.0)*sign).T)) for sign in (-1,1)]
    raw = np.minimum(*banks)
    smooth = np.array([np.median(raw[max(0,i-2):i+3]) for i in range(count)])
    if smooth[0] < smooth[-1]:
        metric = LineString(list(metric.coords)[::-1])
        smooth = smooth[::-1]
    levels = np.minimum.accumulate(smooth)
    gradient = float(np.max(np.abs(np.diff(levels))/np.diff(stations)))
    return {'axis':metric, 'stations':stations, 'levels':levels,
            'maximum_sink_fill_m':round(float(np.max(smooth-levels)),3),
            'maximum_gradient':round(gradient,6)}


def shifted(values, row, column, fill):
    """values moved by (row, column) nodes; vacated nodes take fill."""
    result = np.full(values.shape, fill)
    rows, cols = values.shape
    target = (slice(max(row,0), rows+min(row,0)), slice(max(column,0), cols+min(column,0)))
    source = (slice(max(-row,0), rows+min(-row,0)), slice(max(-column,0), cols+min(-column,0)))
    result[target] = values[source]
    return result


NEIGHBOURS = [(r,c) for r in (-1,0,1) for c in (-1,0,1) if (r,c) != (0,0)]


def dilate(values):
    """Eight-neighbour maximum with no cost: the one-node berm around water."""
    result = values.copy()
    for row, column in NEIGHBOURS:
        result = np.maximum(result, shifted(values, row, column, -np.inf))
    return result


def slope_envelope(seed, spacing, slope, radius_m, combine):
    """Chamfer cone: seed propagated by combine with slope per metre, within radius.

    The 8-neighbour metric overestimates distance by at most 8%, so the
    published slope is never steeper than requested. Nodes beyond the radius
    stay unbounded (+-inf), i.e. keep their source height.
    """
    dx, dz = spacing
    sign = 1.0 if combine is np.minimum else -1.0
    steps = [(r, c, slope*math.hypot(r*dz, c*dx)*sign) for r, c in NEIGHBOURS]
    result = seed.copy()
    for _ in range(math.ceil(radius_m/min(dx, dz))):
        previous = result
        for row, column, cost in steps:
            result = combine(result, shifted(previous, row, column, np.inf*sign) + cost)
        if np.array_equal(result, previous):
            break
    return result


def join_chains(fits):
    """Ease a chain whose downstream end sits above the chain it joins."""
    adjusted = []
    for index, (chain, fit) in enumerate(fits):
        end = shapely.Point(fit['axis'].coords[-1])
        joins = [np.interp(shapely.line_locate_point(other['axis'], end), other['stations'], other['levels'])
                 for k, (_, other) in enumerate(fits)
                 if k != index and shapely.distance(other['axis'], end) < 0.01]
        levels = fit['levels']
        if joins and levels[-1] > min(joins):
            drop = min(joins) - levels[-1]
            fade = max(PIN_DECAY_M, -drop/MAX_JOIN_GRADIENT)
            from_end = fit['stations'][-1] - fit['stations']
            levels = levels + drop*np.clip(1-from_end/fade, 0, 1)
            fit = {**fit, 'levels':levels, 'junction_drop_m':round(-float(drop),3)}
        adjusted.append((chain, fit))
    return adjusted


def river_chains(ids, river_lines, coverage, forward):
    """Merge the group's centrelines into deterministic unbranched chains.

    Each chain is clipped so its bank samples stay inside the elevation context.
    """
    pieces = []
    for key in ids:
        entry = river_lines[key]
        # Degrees per metre at the worst latitude of the context keeps samples inside.
        margin = (entry['width_m']/2+2.0)/(6378137*math.radians(1)*
                                           math.cos(math.radians(max(abs(coverage.bounds[1]),abs(coverage.bounds[3])))))
        line = unary_union(entry['parts']).intersection(coverage.buffer(-margin))
        parts = [g for g in shapely.get_parts(line) if g.geom_type == 'LineString' and g.length > 0]
        if parts:
            pieces.append((key, entry['width_m'], unary_union(parts)))
    if not pieces:
        return []
    noded = [g for g in shapely.get_parts(unary_union([line for _,_,line in pieces]))
             if g.geom_type == 'LineString']
    merged = linemerge(noded)
    chains = list(merged.geoms) if merged.geom_type == 'MultiLineString' else [merged]
    if len(chains) > MAX_RIVER_CHAINS:
        return None
    result = []
    for chain in sorted(chains, key=lambda c: c.wkb_hex):
        members = [(key,width) for key,width,line in pieces if line.intersection(chain).length > 0]
        if not members:
            continue
        result.append({'source_ids':sorted(key for key,_ in members),
                       'width_m':max(width for _,width in members),
                       'axis':transform(forward, chain)})
    return result


def shore_level(geometry, forward, heights):
    """Lower-quartile source DEM on a bounded shoreline sample of one footprint."""
    polygons = list(geometry.geoms) if geometry.geom_type == 'MultiPolygon' else [geometry]
    rings = [ring for poly in polygons if poly.geom_type == 'Polygon'
             for ring in [poly.exterior,*poly.interiors]]
    lengths = [transform(forward, ring).length for ring in rings]
    total = sum(lengths)
    points = []
    for ring, length in zip(rings, lengths):
        count = max(2,min(128,int(512*length/max(total,1))))
        points.extend(ring.interpolate(i/count,normalized=True) for i in range(count))
    if not points or len(points) > 4096:
        return None, None
    raw = heights.at([p.x for p in points],[p.y for p in points])
    return round(float(np.percentile(raw,25)),3), raw


def solve_static(envelopes, target_id, saved_anchors=None):
    if not 1 <= len(envelopes) <= 9:
        raise ValueError('Static water context budget exceeded')
    saved_anchors = saved_anchors or {}
    target = next(e for e in envelopes if e['snapshot']['block_id'] == target_id)
    west, south, east, north = target['snapshot']['bbox']
    for envelope in envelopes:
        w,s,e,n = envelope['snapshot']['bbox']
        if w < west-(east-west)-1e-9 or e > east+(east-west)+1e-9 or s < south-(north-south)-1e-9 or n > north+(north-south)+1e-9:
            raise ValueError('Static water contexts must be immediate neighbors')
    area = box(west,south,east,north)
    context = unary_union([box(*e['snapshot']['bbox']) for e in envelopes])
    heights = Heights(envelopes)
    crs, forward, inverse = projection(area)
    # Saved anchors are write-once, so a solver version change would otherwise
    # collide forever. Only anchors this solver version authored are reusable;
    # the rest are dropped here and re-derived, which is the re-publish path.
    stale = sorted(key for key,value in (saved_anchors or {}).items()
                   if value.get('policy') != VERSION)
    saved_anchors = {key:value for key,value in (saved_anchors or {}).items()
                     if value.get('policy') == VERSION}
    bodies, assumptions, issues = {}, [], []
    if stale:
        assumptions.append({'rule':'stale_anchor_policy_ignored','solver_version':VERSION,
                            'anchor_count':len(stale),'sample_keys':stale[:8]})
    input_coordinates = 0
    source_coordinates = 0
    river_sources = set()
    still_sources = set()
    # Unclipped centrelines over the whole context, so a profile continues past
    # the target edge and two neighbours fit the same way from shared samples.
    river_lines = {}
    for envelope in sorted(envelopes, key=lambda e:e['snapshot']['block_id']):
        for feature in envelope['snapshot']['osm']['features']:
            tags = feature['properties']
            natural, waterway = tags.get('natural'), tags.get('waterway')
            if natural == 'coastline':
                continue  # Directed coastlines are polygonized together below.
            if tags.get('tunnel') not in (None,'no') or tags.get('layer') == '-1':
                continue
            if natural != 'water' and waterway not in FLOWING:
                continue
            geometry = shape(feature['geometry'])
            input_coordinates += int(shapely.get_num_coordinates(geometry))
            if input_coordinates > MAX_STATIC_INPUT_COORDINATES:
                raise ValueError(f'Static water input coordinate budget exceeded: '
                                 f'{input_coordinates} > {MAX_STATIC_INPUT_COORDINATES}')
            geometry = shapely.set_precision(geometry,1e-7)
            if geometry.is_empty or not geometry.is_valid:
                issues.append({'code':'invalid_water_geometry','body_id':feature['id']})
                continue
            if geometry.geom_type not in ('Polygon','MultiPolygon'):
                try:
                    width = float(tags.get('width',12 if waterway == 'river' else 4))
                except (TypeError,ValueError):
                    width = 12 if waterway == 'river' else 4
                if not math.isfinite(width) or not 1 <= width <= 500:
                    width = 12 if waterway == 'river' else 4
                if waterway in FLOWING and geometry.geom_type in ('LineString','MultiLineString'):
                    entry = river_lines.setdefault(feature['id'],{'parts':[],'width_m':width})
                    entry['parts'].append(geometry)
                    entry['width_m'] = max(entry['width_m'],width)
                geometry = transform(inverse,transform(forward,geometry).buffer(width/2))
                assumptions.append({'body_id':feature['id'],'rule':'game_channel_width','width_m':width})
            if tags.get('intermittent') == 'yes':
                assumptions.append({'body_id':feature['id'],'rule':'static_wet_season'})
            if tags.get('tidal') == 'yes':
                assumptions.append({'body_id':feature['id'],'rule':'static_no_tide_simulation'})
            if 'fixme' in tags:
                assumptions.append({'body_id':feature['id'],'rule':'unverified_source_used_for_game_mask'})
            geometry = geometry.intersection(area)
            if geometry.is_empty:
                continue
            source_coordinates += int(shapely.get_num_coordinates(geometry))
            if source_coordinates > MAX_STATIC_SOURCE_COORDINATES:
                raise ValueError(f'Static water source coordinate budget exceeded: '
                                 f'{source_coordinates} > {MAX_STATIC_SOURCE_COORDINATES}')
            bodies.setdefault(feature['id'],[]).append(geometry)
            if waterway in FLOWING or tags.get('water') == 'river':
                river_sources.add(feature['id'])
            elif natural == 'water':
                still_sources.add(feature['id'])
            if len(bodies) > MAX_STATIC_FEATURES:
                raise ValueError(f'Static water feature budget exceeded: '
                                 f'{len(bodies)} > {MAX_STATIC_FEATURES}')
    cover = target['snapshot']['landcover']
    classes = np.asarray(cover['classes'],dtype=np.uint8).reshape(cover['height'],cover['width'])
    affine = Affine((east-west)/cover['width'],0,west,0,-(north-south)/cover['height'],north)
    cover_polygons = [shape(geometry) for geometry,value in shapes((classes==80).astype(np.uint8),
                      mask=classes==80,transform=affine) if value == 1]
    sources = {key:unary_union(parts) for key,parts in bodies.items()}
    try:
        ocean, coast_ids = ocean_region(envelopes, area)
    except ValueError as error:
        issues.append({'code':'static_coastline_invalid_topology','detail':str(error)})
        ocean, coast_ids = shapely.GeometryCollection(), []
    if coast_ids:
        assumptions.append({'rule':'directed_osm_coastline_region','version':COASTLINE_VERSION,
                            'source_ids':coast_ids,'land_side':'left','sea_side':'right'})
    if not ocean.is_empty:
        sources[OCEAN_SOURCE_ID] = ocean
        # A coarse coastal classification pixel must not flood an OSM island or
        # peninsula. Explicit inland OSM water still wins; disconnected inland
        # class-80 polygons keep the existing lake fallback.
        cover_polygons = [p.intersection(ocean) if p.intersection(ocean).area > 0 else p
                          for p in cover_polygons]
        assumptions.append({'rule':'coastal_worldcover_clipped_to_directed_sea'})
        assumptions.append({'rule':'ocean_connected_static_zero_m','surface_m':0.0,
                            'datum':'game_zero_not_surveyed_or_tidal',
                            'connected_inland_water':'same_static_level_no_river_gradient'})
    candidates = unary_union([*sources.values(),*cover_polygons])
    # Quantize the visible mask to the declared game grid. all_touched intentionally
    # keeps tiny ponds/channels instead of silently dropping them at coarse resolution.
    side = 600
    grid_affine = Affine((east-west)/side,0,west,0,-(north-south)/side,north)
    mask = (rasterize([(mapping(candidates),1)],out_shape=(side,side),transform=grid_affine,
                      all_touched=True,dtype='uint8') if not candidates.is_empty
            else np.zeros((side,side),dtype=np.uint8))
    components = [shape(geometry) for geometry,value in shapes(mask,mask=mask>0,transform=grid_affine)
                  if value == 1]
    if len(components) > 1024:
        raise ValueError('Static water component budget exceeded')
    # Connect components using shared OSM bodies. This also joins pieces that leave
    # and re-enter the target block; they cannot acquire independent water levels.
    member_ids = component_members(sources, components)
    parents = list(range(len(components)))
    def root(index):
        while parents[index] != index:
            parents[index] = parents[parents[index]]
            index = parents[index]
        return index
    owners = {}
    for index,ids in enumerate(member_ids):
        for body_id in ids:
            if body_id in owners:
                a,b = root(index),root(owners[body_id])
                parents[max(a,b)] = min(a,b)
            else:
                owners[body_id] = index
    groups = {}
    for index in range(len(components)):
        groups.setdefault(root(index),[]).append(index)
    longitude,latitude = np.meshgrid(np.linspace(west,east,side+1),np.linspace(north,south,side+1))
    # Node spacing fixes the berm width; the shore band is how far a bank ramp may
    # reach, and every footprint's distance field is evaluated out to that band.
    dx_m = 6378137*math.radians(east-west)*math.cos(math.radians((south+north)/2))/side
    dz_m = 6378137*math.radians(north-south)/side
    # Every node within one diagonal of water is a berm node for mesh clipping.
    berm_width_m = float(math.hypot(dx_m, dz_m))
    distance = np.full(longitude.shape,1000000.0)
    surface = np.zeros(longitude.shape)
    depth = np.zeros(longitude.shape)
    owner_grid = np.zeros(longitude.shape,dtype=int)
    profiles, anchors = [], {}
    # Test all shared-edge nodes in one vectorized GEOS call per group rather
    # than constructing 2,400 individual Points for every disconnected pond.
    boundary_indices = ([(r,c) for r in (0,side) for c in range(side+1)] +
                        [(r,c) for c in (0,side) for r in range(1,side)])
    boundary_x = np.array([longitude[r,c] for r,c in boundary_indices])
    boundary_y = np.array([latitude[r,c] for r,c in boundary_indices])
    boundary_points = shapely.points(boundary_x, boundary_y)
    boundary_lookup = {f'node/{round((x+180)*12000)}/{round((y+90)*12000)}':rc
                       for x,y,rc in zip(boundary_x,boundary_y,boundary_indices)}
    transition_attempts = 0
    for indices in groups.values():
        footprint = unary_union([components[i] for i in indices])
        ids = sorted({key for i in indices for key in member_ids[i]})
        is_ocean = OCEAN_SOURCE_ID in ids
        keys = [key if key == OCEAN_SOURCE_ID else 'osm/'+key for key in ids]
        # Boundary anchors use global node coordinates shared by adjacent blocks.
        boundary_nodes = []
        boundary_footprint = footprint.buffer(1e-10)
        covered = shapely.covers(boundary_footprint, boundary_points)
        for x,y in zip(boundary_x[covered], boundary_y[covered]):
            key = f'node/{round((x+180)*12000)}/{round((y+90)*12000)}'
            boundary_nodes.append(key)
        keys = sorted(set(keys+boundary_nodes))
        if not keys:
            keys = [f'local/{target["revision"]}/{hashlib.sha256(footprint.wkb).hexdigest()}']
        available = {**saved_anchors, **anchors}
        if any(available[key].get('policy') != VERSION for key in keys if key in available):
            issues.append({'code':'static_anchor_policy_conflict','anchor_keys':keys})
            continue
        fixed = {available[key]['surface_m'] for key in keys if key in available}
        if any(not isinstance(value,(int,float)) or not math.isfinite(value) for value in fixed):
            raise ValueError('Invalid saved static water level')
        if is_ocean:
            fixed.add(0.0)  # Explicit game datum, never estimated from land DEM.
        transition = None
        transition_info = None
        flow = None
        # A group with OSM river centrelines follows its banks downhill instead of
        # one flat level. Lakes, ponds and sea touching it keep their own level
        # surface; every other node takes its nearest centreline station.
        river_ids = [key for key in ids if key in river_lines]
        if river_ids:
            chains = river_chains(river_ids, river_lines, context, forward)
            fits = [] if chains is None else [
                (chain, bank_profile(chain['axis'], chain['width_m'], heights, inverse))
                for chain in chains]
            # Clipping leaves metre-long slivers and loops with no usable axis; their
            # nodes take the nearest fitted chain rather than flattening the network.
            dropped_chains = sum(fit is None for _,fit in fits)
            fits = [(chain, fit) for chain,fit in fits if fit is not None]
            if fits:
                flow = join_chains(fits)
        if flow is not None:
            pins = {boundary_lookup[key]:available[key]['surface_m']
                    for key in boundary_nodes if key in available}
        elif len(fixed) > 1:
            pins = {boundary_lookup[key]:available[key]['surface_m']
                    for key in boundary_nodes if key in available}
            # A conflicting lake/reservoir cannot be made sloping just to pass.
            # Historical OSM river levels remain immutable reference records;
            # exact wet boundary nodes carry the actual inherited water surface.
            locked_sources = [key for key in ids if 'osm/'+key in available]
            can_transition = (not is_ocean and bool(pins) and bool(set(ids) & river_sources)
                              and all(key in river_sources for key in locked_sources))
            if not can_transition:
                issues.append({'code':'static_ocean_level_conflict' if is_ocean else 'static_shared_level_conflict',
                               'anchor_keys':keys,'levels_m':sorted(fixed)})
                continue
            transition_attempts += 1
            if transition_attempts > MAX_STATIC_TRANSITIONS:
                issues.append({'code':'static_transition_group_budget'})
                continue
            shapely.prepare(boundary_footprint)
            wet = shapely.covers(boundary_footprint, shapely.points(longitude,latitude))
            spacing = (6378137*math.radians(east-west)*math.cos(math.radians((south+north)/2))/side,
                       6378137*math.radians(north-south)/side)
            try:
                transition, transition_info = solve_transition(wet, pins, spacing)
            except ValueError as error:
                issues.append({'code':'static_transition_failed','detail':str(error),'anchor_keys':keys})
                continue
        metric = transform(forward,footprint)
        # Sample original DEM at bounded shoreline positions. Robust quartile discards
        # high urban surface artifacts; this is explicitly a game water-level estimate.
        # Interpolate on the geographic footprint: straight projected edges can
        # inverse-project outside the block at nonzero latitudes. The static mask
        # is clipped to this block, so its DEM samples must stay inside it too.
        polygons = list(footprint.geoms) if footprint.geom_type == 'MultiPolygon' else [footprint]
        rings = [ring for poly in polygons for ring in [poly.exterior,*poly.interiors]]
        lengths = [transform(forward, ring).length for ring in rings]
        total = sum(lengths)
        points = []
        for ring, length in zip(rings, lengths):
            count = max(2,min(128,int(512*length/max(total,1))))
            points.extend(ring.interpolate(i/count,normalized=True) for i in range(count))
        if len(points)>4096:
            issues.append({'code':'static_shore_sampling_budget'})
            continue
        raw = heights.at([p.x for p in points],[p.y for p in points])
        level = next(iter(fixed)) if fixed else round(float(np.percentile(raw,25)),3)
        if not math.isfinite(level):
            raise ValueError('Nonfinite static water level')
        group_id = 'static/'+hashlib.sha256(canonical(keys)).hexdigest()[:24]
        w,s,e,n = footprint.bounds
        pad = max(east-west,north-south)/side*2
        region=(longitude>=w-pad)&(longitude<=e+pad)&(latitude>=s-pad)&(latitude<=n+pad)
        flow_field = None
        if flow is not None:
            # Level of each node is the profile at its nearest channel station, so
            # a cross-section is level and the surface only falls along the axis.
            nodes = shapely.points(*forward(longitude[region],latitude[region]))
            best = np.full(len(nodes), np.inf)
            flow_field = np.zeros(len(nodes))
            pin_correction = 0.0
            for _,fit in flow:
                gap = shapely.distance(fit['axis'], nodes)
                station = shapely.line_locate_point(fit['axis'], nodes)
                levels = np.interp(station, fit['stations'], fit['levels'])
                closer = gap < best
                flow_field = np.where(closer, levels, flow_field)
                best = np.minimum(best, gap)
            # Standing members win ties, so their whole surface stays level.
            channel = np.ones(len(nodes), dtype=bool)
            still_levels = {}
            for sid in ids:
                if sid == OCEAN_SOURCE_ID:
                    still_levels[sid] = 0.0  # Explicit game datum, never from land DEM.
                elif sid in still_sources:
                    saved_level = available.get('osm/'+sid)
                    still_levels[sid] = (saved_level['surface_m'] if saved_level else
                                         shore_level(sources[sid], forward, heights)[0])
            unsampled = sorted(sid for sid,value in still_levels.items() if value is None)
            if unsampled:
                issues.append({'code':'static_shore_sampling_budget','body_id':unsampled[0]})
                continue
            for sid,still in sorted(still_levels.items()):
                gap = shapely.distance(transform(forward, sources[sid]), nodes)
                closer = gap <= best
                flow_field = np.where(closer, still, flow_field)
                channel &= ~closer
                best = np.minimum(best, gap)
            # A locked neighbour edge is matched exactly at its node; the offset
            # fades along the channel so the whole river is not re-tilted.
            if pins:
                rows, cols = np.where(region)
                lookup = {(int(r),int(c)):i for i,(r,c) in enumerate(zip(rows,cols))}
                pinned = [(lookup[rc], value) for rc,value in sorted(pins.items()) if rc in lookup]
                if pinned:
                    anchor_points = shapely.points(*np.array([shapely.get_coordinates(nodes[i])[0]
                                                              for i,_ in pinned]).T)
                    deltas = np.array([value-flow_field[i] for i,value in pinned])
                    pin_correction = float(np.max(np.abs(deltas)))
                    if pin_correction > MAX_PIN_CORRECTION_M:
                        # Each block fits only its own context, so a steep river can
                        # legitimately differ by metres at the edge. Beyond this the
                        # lock is inconsistent with the DEM; never hide it with a dike.
                        issues.append({'code':'river_boundary_level_mismatch','anchor_keys':keys,
                                       'maximum_correction_m':round(pin_correction,3)})
                        continue
                    tree = shapely.STRtree(anchor_points)
                    nearest = tree.nearest(nodes)
                    reach = shapely.distance(anchor_points[nearest], nodes)
                    # Fade over a length that keeps the added gradient bounded.
                    fade = np.maximum(PIN_DECAY_M, np.abs(deltas)/MAX_PIN_CORRECTION_SLOPE)[nearest]
                    correction = deltas[nearest]*np.clip(1-reach/fade, 0, 1)
                    flow_field = flow_field + np.where(channel, correction, 0.0)
                    for i,value in pinned:
                        flow_field[i] = value
            flow_field = np.round(flow_field, 4)
            full = np.zeros(longitude.shape)
            full[region] = flow_field
            extremes = [*(v for _,fit in flow for v in (fit['levels'].min(),fit['levels'].max())),
                        *pins.values(), *still_levels.values()]
            range_m = [round(float(min(extremes)),4), round(float(max(extremes)),4)]
            keys = sorted(set(keys))
            for key in keys:
                if key in available:
                    anchors[key] = dict(available[key])
                elif key == OCEAN_SOURCE_ID or key[4:] in still_levels:
                    # Standing members keep a true scalar level, as in a level group.
                    anchors[key] = {'surface_m':still_levels[key if key == OCEAN_SOURCE_ID else key[4:]],
                                    'policy':VERSION}
                elif key in boundary_lookup:
                    anchors[key] = {'surface_m':float(full[boundary_lookup[key]]),'policy':VERSION}
                else:
                    # OSM way records are references for the next block's grouping;
                    # the actual inherited surface is carried by the boundary nodes.
                    anchors[key] = {'surface_m':range_m[0],'policy':VERSION}
        elif transition is None:
            for key in keys:
                anchors[key] = {'surface_m':level,'policy':VERSION}
        else:
            # Never assign one new global scalar to an OSM way whose local
            # surface now varies. Publish node-wise edge locks, retaining every
            # existing OSM reference record without changing its value/policy.
            keys = [key for key in keys if key in available or key in boundary_lookup]
            for key in keys:
                anchors[key] = (dict(available[key]) if key in available else
                                {'surface_m':float(transition[boundary_lookup[key]]),'policy':VERSION})
        profile = {'id':group_id,'kind':'standing','solver_version':VERSION,'crs':crs,
                   'surface_m':level,'depth_m':2.0,'footprint':mapping(footprint),
                   'source_ids':ids,'anchor_keys':keys,'level_method':'shared_or_shore_dem_q25_game',
                   'shore_range_m':[float(np.min(raw)),float(np.max(raw))],
                   'depth_method':'procedural_2m_not_surveyed'}
        if is_ocean:
            profile.update(water_kind='ocean_connected', coastline_version=COASTLINE_VERSION,
                           level_method='game_ocean_zero_m_not_tidal_datum')
        if flow is not None:
            profile.pop('surface_m')
            profile.update(kind='flowing', level_method='osm_axis_bank_monotone_game',
                           surface_range_m=range_m,
                           reference_anchor_keys=[key for key in keys if key.startswith('osm/')],
                           reaches=[{'source_ids':chain['source_ids'],'width_m':chain['width_m'],
                                     'axis_m':mapping(fit['axis']),
                                     'stations_m':np.round(fit['stations'],3).tolist(),
                                     'levels_m':np.round(fit['levels'],3).tolist(),
                                     'maximum_sink_fill_m':fit['maximum_sink_fill_m'],
                                     'maximum_gradient':fit['maximum_gradient'],
                                     'junction_drop_m':fit.get('junction_drop_m',0.0)}
                                    for chain,fit in flow],
                           boundary_pins=len(pins), still_levels=still_levels,
                           dropped_chains=dropped_chains,
                           maximum_pin_correction_m=round(pin_correction,3))
            assumptions.append({'rule':'river_longitudinal_profile','group_id':group_id,
                                'direction':'higher_bank_end_upstream_not_osm_way_order',
                                'hydrology':'static_profile_not_flow_simulation'})
        elif transition is not None:
            profile.pop('surface_m')
            profile.update(kind='static_transition',level_method='locked_boundary_dirichlet_game',
                           transition=transition_info, surface_range_m=transition_info['surface_range_m'],
                           reference_anchor_keys=[key for key in keys if key.startswith('osm/')])
            assumptions.append({'rule':'river_boundary_level_transition','group_id':group_id,
                                **transition_info,'hydrology':'static_interpolation_not_flow_simulation'})
        profiles.append(profile)
        x,y=forward(longitude[region],latitude[region])
        pts=shapely.points(x,y)
        inside=shapely.covers(boundary_footprint,shapely.points(longitude[region],latitude[region]))
        signed=shapely.distance(metric.boundary,pts)*np.where(inside,-1.,1.)
        # Occupied mask nodes remain wet even for a one-cell pond: otherwise all
        # four corners are zero and interpolation silently erases the component.
        # This explicit 2 m boundary-node inset is a game-grid approximation.
        signed=np.where(inside & (signed > -2.0),-2.0,signed)
        take=signed<distance[region]
        distance[region]=np.where(take,signed,distance[region])
        local = (flow_field if flow_field is not None else
                 transition[region] if transition is not None else level)
        surface[region]=np.where(take,local,surface[region])
        depth[region]=np.where(take,2.0,depth[region])
        owner_grid[region]=np.where(take,len(profiles),owner_grid[region])
    # Ground is published as an offset from source terrain, baked here so the
    # client never re-derives the carve or bank band from the water arrays.
    original_m = heights.at(longitude.ravel(), latitude.ravel()).reshape(longitude.shape)
    ground = original_m.copy()
    wet_inside = distance < 0.0
    # Wet nodes are carved toward the bed; a deeper source bed is kept.
    wet_depth_fraction = np.where(wet_inside, np.clip(-distance/WET_RAMP_M, 0.0, 1.0), 0.0)
    target_bed = surface - DEPTH_M*wet_depth_fraction
    ground = np.where(wet_inside, np.minimum(original_m, target_bed), ground)
    # Banks are bounded by two slope cones grown from every wet node, so the
    # adjusted ground is continuous everywhere: no wall at a band edge and no
    # jump where the nearest water changes. The lower cone first holds a one-
    # node berm just above the water, so a low bank never leaves it hanging,
    # then releases at FILL_SLOPE; the upper cone cuts high banks at CUT_SLOPE.
    berm = np.where(wet_inside, surface + BERM_RISE_M, -np.inf)
    lower = slope_envelope(dilate(berm), (dx_m, dz_m), FILL_SLOPE, BANK_RADIUS_M, np.maximum)
    # The cut cone also starts from the berm ring, so the water meets a flat
    # shelf and the wall begins one node back instead of at the waterline.
    upper = slope_envelope(-dilate(-np.where(wet_inside, surface + BERM_RISE_M, np.inf)), (dx_m, dz_m),
                           CUT_SLOPE, BANK_RADIUS_M, np.minimum)
    # Where two waters at very different levels sit close, holding water wins.
    bank = np.maximum(lower, np.minimum(original_m, upper))
    ground = np.where(wet_inside, ground, bank)
    # Exactly zero away from water, so dry land keeps the client's full-resolution
    # source height bit-for-bit.
    ground_offset = np.round(ground - original_m, 4)
    ground_offset = np.where(np.abs(ground_offset) < 1e-4, 0.0, ground_offset)
    assumptions.append({'rule':'worldcover_80_inland_game_mask','cells':int(np.sum(classes==80))})
    cell_diagonal_m = float(np.hypot(
        (east-west)*111320*math.cos(math.radians((south+north)/2))/side,
        (north-south)*111320/side))
    assumptions.append({'rule':'all_touched_600_grid_static_connected_water',
                        'wet_boundary_node_inset_m':2.0,
                        'maximum_cell_diagonal_m':cell_diagonal_m})
    assumptions.append({'rule':'ground_offset_baked_server_side',
                        'banks':'continuous_fill_and_cut_slope_cones_from_wet_nodes',
                        'bank_radius_m':BANK_RADIUS_M})
    solution = {'solver_version':VERSION,'base_revision':target['revision'],'block_id':target_id,
            'context_revisions':sorted(e['revision'] for e in envelopes),
            'ready':not issues,'issues':issues,'profiles':profiles,'assumptions':assumptions,
            'grid':{'width':side+1,'height':side+1,'layout':'north_to_south_row_major_nodes',
                    'signed_distance_m':np.round(distance,4).ravel().tolist(),
                    'surface_m':np.round(surface,4).ravel().tolist(),
                    'depth_m':np.round(depth,4).ravel().tolist(),
                    'ground_offset_m':ground_offset.ravel().tolist(),
                    'body_index':owner_grid.ravel().tolist()},
            'skipped_features':[], 'policy':{'mode':'explicit_game_static',
                'berm_width_m':round(berm_width_m,4),'berm_rise_m':BERM_RISE_M,'depth_m':DEPTH_M,
                'wet_ramp_m':WET_RAMP_M,'fill_slope':FILL_SLOPE,'cut_slope':CUT_SLOPE,
                'bank_radius_m':BANK_RADIUS_M,
                'bathymetry':'procedural_not_surveyed','hydrology':'static_not_physical',
                'original_terrain_preserved':False,'ground':'source_plus_published_offset'}}
    if any(profile['kind'] in ('static_transition','flowing') for profile in profiles):
        solution.update(anchor_policy='pointwise-static-water-v1', anchor_values=anchors)
    return solution, anchors
