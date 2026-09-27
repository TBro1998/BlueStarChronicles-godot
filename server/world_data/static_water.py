"""Explicit opt-in static game water, not surveyed hydrology or tidal simulation."""
import hashlib
import math
import numpy as np
import shapely
from affine import Affine
from pyproj import Transformer
from rasterio.features import shapes, rasterize
from shapely.geometry import shape, mapping, box
from shapely.ops import transform, unary_union
from .store import canonical
from .water import Heights, projection

VERSION = 'game-static-water-v1'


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
    bodies, assumptions, issues = {}, [], []
    for envelope in sorted(envelopes, key=lambda e:e['snapshot']['block_id']):
        for feature in envelope['snapshot']['osm']['features']:
            tags = feature['properties']
            natural, waterway = tags.get('natural'), tags.get('waterway')
            if natural == 'coastline':
                issues.append({'code':'static_coastline_requires_explicit_ocean_region','body_id':feature['id']})
                continue
            if tags.get('tunnel') not in (None,'no') or tags.get('layer') == '-1':
                continue
            if natural != 'water' and waterway not in ('river','stream','canal','ditch','drain'):
                continue
            geometry = shapely.set_precision(shape(feature['geometry']),1e-7)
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
            bodies.setdefault(feature['id'],[]).append(geometry)
    if len(bodies) > 512:
        raise ValueError('Static water feature budget exceeded')
    cover = target['snapshot']['landcover']
    classes = np.asarray(cover['classes'],dtype=np.uint8).reshape(cover['height'],cover['width'])
    affine = Affine((east-west)/cover['width'],0,west,0,-(north-south)/cover['height'],north)
    cover_polygons = [shape(geometry) for geometry,value in shapes((classes==80).astype(np.uint8),
                      mask=classes==80,transform=affine) if value == 1]
    sources = {key:unary_union(parts) for key,parts in bodies.items()}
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
    member_ids = [sorted(key for key,body in sources.items() if body.intersects(component))
                  for component in components]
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
    distance = np.full(longitude.shape,1000000.0)
    surface = np.zeros(longitude.shape)
    depth = np.zeros(longitude.shape)
    owner_grid = np.zeros(longitude.shape,dtype=int)
    profiles, anchors = [], {}
    for indices in groups.values():
        footprint = unary_union([components[i] for i in indices])
        ids = sorted({key for i in indices for key in member_ids[i]})
        keys = ['osm/'+key for key in ids]
        # Boundary anchors use global node coordinates shared by adjacent blocks.
        boundary_nodes = []
        boundary_footprint = footprint.buffer(1e-10)
        for row,col in [(r,c) for r in (0,side) for c in range(side+1)] + [(r,c) for c in (0,side) for r in range(1,side)]:
            x,y = longitude[row,col],latitude[row,col]
            if boundary_footprint.covers(shapely.Point(x,y)):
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
        if len(fixed) > 1:
            issues.append({'code':'static_shared_level_conflict','anchor_keys':keys,
                           'levels_m':sorted(fixed)})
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
        for key in keys:
            anchors[key] = {'surface_m':level,'policy':VERSION}
        profile = {'id':group_id,'kind':'standing','solver_version':VERSION,'crs':crs,
                   'surface_m':level,'depth_m':2.0,'footprint':mapping(footprint),
                   'source_ids':ids,'anchor_keys':keys,'level_method':'shared_or_shore_dem_q25_game',
                   'shore_range_m':[float(np.min(raw)),float(np.max(raw))],
                   'depth_method':'procedural_2m_not_surveyed'}
        profiles.append(profile)
        w,s,e,n = footprint.bounds
        pad = max(east-west,north-south)/side*2
        region=(longitude>=w-pad)&(longitude<=e+pad)&(latitude>=s-pad)&(latitude<=n+pad)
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
        surface[region]=np.where(take,level,surface[region])
        depth[region]=np.where(take,2.0,depth[region])
        owner_grid[region]=np.where(take,len(profiles),owner_grid[region])
    assumptions.append({'rule':'worldcover_80_inland_game_mask','cells':int(np.sum(classes==80))})
    assumptions.append({'rule':'all_touched_600_grid_static_connected_water','wet_boundary_node_inset_m':2.0,'maximum_cell_diagonal_m':
                        float(np.hypot((east-west)*111320*math.cos(math.radians((south+north)/2))/side,(north-south)*111320/side))})
    return {'solver_version':VERSION,'base_revision':target['revision'],'block_id':target_id,
            'context_revisions':sorted(e['revision'] for e in envelopes),
            'ready':not issues,'issues':issues,'profiles':profiles,'assumptions':assumptions,
            'grid':{'width':side+1,'height':side+1,'layout':'north_to_south_row_major_nodes',
                    'signed_distance_m':np.round(distance,4).ravel().tolist(),
                    'surface_m':np.round(surface,4).ravel().tolist(),
                    'depth_m':np.round(depth,4).ravel().tolist(),'body_index':owner_grid.ravel().tolist()},
            'skipped_features':[], 'policy':{'mode':'explicit_game_static','shore_ramp_m':2.0,
                'bathymetry':'procedural_not_surveyed','hydrology':'static_not_physical',
                'original_terrain_preserved':True}}, anchors
