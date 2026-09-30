"""Bounded game-water interpolation on a wet grid with immutable Dirichlet pins.

This is a static, zero-normal-flux shoreline approximation, not hydrodynamics.
Only explicit boundary pins constrain the surface; no source terrain is modified.
"""
from collections import deque
import math

import numpy as np
import shapely

VERSION = 'wet-grid-dirichlet-v1'
MAX_NODES = 120_000
MAX_ITERATIONS = 4096
MAX_SLOPE = .2


def solve_transition(wet, pins, spacing):
    """Return a node-height grid (nearest-wet extension outside) and diagnostics.

    pins maps (row, column) to locked metres. Disconnected unpinned wet regions,
    nonconvergence, excessive slopes and numerical failures refuse publication.
    The grid uses the same four-neighbor metric stencil on every run.
    """
    wet = np.asarray(wet, dtype=bool)
    if wet.ndim != 2 or min(wet.shape) < 2 or max(wet.shape) > 601:
        raise ValueError('Static transition grid dimensions invalid')
    count = int(wet.sum())
    if not 0 < count <= MAX_NODES:
        raise ValueError(f'Static transition wet-node budget exceeded: {count} > {MAX_NODES}')
    dx, dz = map(float, spacing)
    if any(not math.isfinite(v) or v <= 0 for v in (dx, dz)):
        raise ValueError('Static transition spacing invalid')
    if not pins or len(pins) > 2400:
        raise ValueError('Static transition boundary-pin budget invalid')
    rows, cols = wet.shape
    reached = np.zeros_like(wet)
    queue = deque()
    for (row, col), value in sorted(pins.items()):
        if (not 0 <= row < rows or not 0 <= col < cols or not wet[row,col] or
                isinstance(value, bool) or not isinstance(value, (int,float)) or not math.isfinite(value)):
            raise ValueError('Static transition boundary pin invalid')
        if abs(round(value, 4) - value) > 1e-9:
            raise ValueError('Static transition pin exceeds published grid precision')
        reached[row,col] = True
        queue.append((row,col))
    while queue:
        row, col = queue.popleft()
        for r,c in ((row-1,col),(row+1,col),(row,col-1),(row,col+1)):
            if 0 <= r < rows and 0 <= c < cols and wet[r,c] and not reached[r,c]:
                reached[r,c] = True
                queue.append((r,c))
    if np.any(wet & ~reached):
        raise ValueError('Static transition has a wet component without boundary pins')

    index = np.full(wet.shape, -1, dtype=np.int32)
    index[wet] = np.arange(count)
    horizontal = wet[:,:-1] & wet[:,1:]
    vertical = wet[:-1,:] & wet[1:,:]
    a = np.concatenate((index[:,:-1][horizontal], index[:-1,:][vertical]))
    b = np.concatenate((index[:,1:][horizontal], index[1:,:][vertical]))
    weights = np.concatenate((np.full(int(horizontal.sum()), 1/dx**2),
                              np.full(int(vertical.sum()), 1/dz**2)))
    fixed = np.zeros(count, dtype=bool)
    values = np.zeros(count)
    for (row,col), value in sorted(pins.items()):
        fixed[index[row,col]] = True
        values[index[row,col]] = value
    free = ~fixed
    free_count = int(free.sum())
    lower, upper = min(pins.values()), max(pins.values())
    iterations = 0
    if free_count:
        free_index = np.full(count, -1, dtype=np.int32)
        free_index[free] = np.arange(free_count)
        diagonal = (np.bincount(a, weights=weights, minlength=count) +
                    np.bincount(b, weights=weights, minlength=count))[free]
        if np.any(diagonal <= 0):
            raise ValueError('Static transition singular wet graph')
        ab = free[a] & fixed[b]
        ba = fixed[a] & free[b]
        rhs = (np.bincount(free_index[a[ab]], weights=weights[ab]*values[b[ab]], minlength=free_count) +
               np.bincount(free_index[b[ba]], weights=weights[ba]*values[a[ba]], minlength=free_count))
        both = free[a] & free[b]
        ia, ib, ww = free_index[a[both]], free_index[b[both]], weights[both]

        def multiply(x):
            return (diagonal*x - np.bincount(ia, weights=ww*x[ib], minlength=free_count) -
                    np.bincount(ib, weights=ww*x[ia], minlength=free_count))

        # Preconditioned conjugate gradient on the SPD Dirichlet Laplacian.
        # The mean is only an initial iterate, never the published solution.
        x = np.full(free_count, (lower+upper)/2)
        residual = rhs-multiply(x)
        tolerance = max(1e-11, float(np.linalg.norm(rhs))*1e-11)
        z = residual/diagonal
        direction = z.copy()
        rz = float(np.dot(residual,z))
        while float(np.linalg.norm(residual)) > tolerance:
            if iterations >= MAX_ITERATIONS:
                raise ValueError('Static transition iteration budget exceeded')
            product = multiply(direction)
            denominator = float(np.dot(direction,product))
            if not math.isfinite(denominator) or denominator <= 0:
                raise ValueError('Static transition numerical breakdown')
            alpha = rz/denominator
            x += alpha*direction
            residual -= alpha*product
            z = residual/diagonal
            next_rz = float(np.dot(residual,z))
            direction = z + (next_rz/rz)*direction
            rz = next_rz
            iterations += 1
        if np.max(np.abs(rhs-multiply(x))) > tolerance*10:
            raise ValueError('Static transition residual validation failed')
        if not np.all(np.isfinite(x)) or x.min() < lower-1e-4 or x.max() > upper+1e-4:
            raise ValueError('Static transition exceeds locked level range')
        values[free] = np.round(np.clip(x, lower, upper), 4)
    slope = float(np.max(np.abs(values[a]-values[b])*np.sqrt(weights))) if len(a) else 0.0
    if slope > MAX_SLOPE+1e-9:
        raise ValueError(f'Static transition slope budget exceeded: {slope:.6f} > {MAX_SLOPE}')
    result = np.empty(wet.shape)
    result[wet] = values
    # Dry-side values are only an extension for shoreline triangle clipping;
    # wet/dry occupancy and original terrain remain independently unchanged.
    wr, wc = np.where(wet)
    dr, dc = np.where(~wet)
    if len(dr):
        tree = shapely.STRtree(shapely.points(wc*dx,wr*dz))
        nearest = tree.nearest(shapely.points(dc*dx,dr*dz))
        result[dr,dc] = values[nearest]
    return result, {'version':VERSION,'wet_nodes':count,'boundary_pins':len(pins),
                    'iterations':iterations,'maximum_slope':round(slope,6),
                    'surface_range_m':[float(values.min()),float(values.max())]}
