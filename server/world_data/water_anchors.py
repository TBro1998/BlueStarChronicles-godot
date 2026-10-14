"""Read the immutable anchor records carried by a published static-water result."""
import math


def published_anchors(solution):
    profiles = solution['profiles']
    if 'anchor_values' not in solution:
        if any(p.get('kind') in ('static_transition','flowing') for p in profiles):
            raise ValueError('Transition water requires explicit pointwise anchors')
        return {key:{'surface_m':p['surface_m'],'policy':solution['solver_version']}
                for p in profiles for key in p.get('anchor_keys',[])}
    if solution.get('anchor_policy') != 'pointwise-static-water-v1':
        raise ValueError('Unknown published water anchor policy')
    anchors = solution['anchor_values']
    required = {key for p in profiles for key in p.get('anchor_keys',[])}
    if not isinstance(anchors,dict) or set(anchors) != required:
        raise ValueError('Published pointwise anchor keys mismatch')
    for key,value in anchors.items():
        if (not isinstance(key,str) or not isinstance(value,dict) or
                set(value) != {'surface_m','policy'} or value['policy'] != solution['solver_version'] or
                isinstance(value['surface_m'],bool) or not isinstance(value['surface_m'],(int,float)) or
                not math.isfinite(value['surface_m'])):
            raise ValueError('Invalid published pointwise water anchor')
    for profile in profiles:
        # Varying surfaces carry pointwise node levels; their OSM keys are references.
        if profile.get('kind') in ('static_transition','flowing'):
            if ('surface_m' in profile or
                    not set(profile.get('reference_anchor_keys',[])) <= set(profile.get('anchor_keys',[]))):
                raise ValueError('Invalid transition water profile')
        elif any(anchors[key]['surface_m'] != profile['surface_m'] for key in profile.get('anchor_keys',[])):
            raise ValueError('Standing-water anchor level mismatch')
    return {key:dict(value) for key,value in anchors.items()}
