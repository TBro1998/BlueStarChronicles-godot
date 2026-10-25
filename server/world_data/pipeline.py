"""One worker owns network acquisition; callers share per-block jobs."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import threading
import time
from .grid import Block
from .network import Deferred, QueryTooLarge, transient_network_error
from .osm import normalize, query_for
from .rasters import SURROUNDINGS_VERSION, TERRAIN_VERSION, surroundings, terrain, worldcover


class Pipeline:
    def __init__(self, store, overpass, user_agent, terrain_loader=terrain, cover_loader=worldcover, osm_loader=None,
                 surroundings_loader=surroundings):
        self.store, self.overpass, self.user_agent = store, overpass, user_agent
        self.terrain_loader, self.cover_loader = terrain_loader, cover_loader
        self.osm_loader = osm_loader
        self.surroundings_loader = surroundings_loader

    def surroundings(self, block):
        """Preview ring around a block, cached once every node has its land cover.

        An incomplete ring is still returned (the terrain is there, some colour is not) but is not
        kept, so the next preparation tries the missing land cover again.
        """
        cached = self.store.get_surroundings(block.id, SURROUNDINGS_VERSION)
        if cached is not None:
            return cached
        ring = self.surroundings_loader(block, self.user_agent)
        if ring.get('complete'):
            self.store.put_surroundings(block.id, SURROUNDINGS_VERSION, ring)
        return ring

    def solve_water(self, block, context_ids=None, mode='strict'):
        from .water import solve
        if mode not in ('strict', 'game-static'):
            raise ValueError('Unknown water generation mode')
        ids = sorted(set([block.id, *(context_ids or [])]))
        if len(ids) > 9:
            raise ValueError('Water context budget exceeded')
        base = self.store.get(block.id)
        if base is None:
            raise ValueError('Water target requires a locked snapshot')
        envelopes = [self.store.get(block_id) or self.store.get_water_context(base['revision'], block_id)
                     for block_id in ids]
        if any(envelope is None for envelope in envelopes):
            raise ValueError('Water context requires locked snapshots; no implicit acquisition')
        if mode == 'game-static':
            from .static_water import solve_static
            solution, anchors = solve_static(envelopes, block.id, self.store.game_water_anchors())
            return self.store.commit_static_water(solution, anchors)
        solution, profiles = solve(envelopes, block.id, self.store.water_profiles())
        return self.store.commit_water(solution, profiles)

    def acquire(self, block, progress=None):
        report = progress or (lambda phase, completed, total: None)
        existing = self.store.get(block.id)
        if existing:
            return existing
        block.validate_coverage()
        local_vectors = self.osm_loader.load(block) if self.osm_loader is not None else None
        stage = self.store.staged(block.id)
        if stage and stage.get('version') != 1:
            raise ValueError('Staged input version requires explicit migration')
        stage['version'] = 1
        if 'terrain' not in stage or stage.get('terrain_sampling_version') != TERRAIN_VERSION:
            report('terrain', 0, 1)
            stage['terrain'] = self.terrain_loader(block, self.user_agent)
            stage['terrain_sampling_version'] = TERRAIN_VERSION
            self.store.stage(block.id, stage)
        if 'landcover' not in stage:
            report('landcover', 0, 1)
            stage['landcover'] = self.cover_loader(block, self.user_agent)
            self.store.stage(block.id, stage)
        heights, cover = stage['terrain'], stage['landcover']
        if self.osm_loader is not None:
            report('osm', 0, 1)
            vectors = local_vectors
            report('osm', 1, 1)
        else:
            responses = stage.setdefault('responses', [])
            timestamp = stage.get('timestamp')
            boxes = block.query_boxes()
            pending = stage.setdefault('pending', [list(bounds) + [0] for bounds in boxes[len(responses):]])
            report('osm', len(responses), len(responses) + len(pending))
            while pending:
                bounds, depth = pending[0][:4], pending[0][4]
                try:
                    response, source = self.overpass.query(query_for(bounds, timestamp))
                except QueryTooLarge:
                    # Room for three extra queries per base box, whatever the grid step.
                    if depth >= 2 or len(responses) + len(pending) + 3 > 4 * len(boxes):
                        raise ValueError('OSM query subdivision budget exhausted; no complete snapshot')
                    south, west, north, east = bounds
                    mid_lat, mid_lon = (south + north) / 2, (west + east) / 2
                    pending[:1] = [[south, west, mid_lat, mid_lon, depth+1],
                                   [south, mid_lon, mid_lat, east, depth+1],
                                   [mid_lat, west, north, mid_lon, depth+1],
                                   [mid_lat, mid_lon, north, east, depth+1]]
                    self.store.stage(block.id, stage)
                    report('osm', len(responses), len(responses) + len(pending))
                    continue
                if timestamp is None:
                    timestamp = response.get('osm3s', {}).get('timestamp_osm_base')
                    if not timestamp:
                        raise ValueError('OSM snapshot timestamp missing')
                    stage['timestamp'] = timestamp
                responses.append((response, source))
                pending.pop(0)
                self.store.stage(block.id, stage)
                report('osm', len(responses), len(responses) + len(pending))
            report('normalizing', 0, 1)
            vectors = normalize(block, responses)
        issues = []
        if cover['has_water'] or vectors['has_water_features']:
            issues.append('water_solver_not_implemented')
        snapshot = {
            'schema_version': 1, 'generator_version': 'geographic-input-v2',
            'block_id': block.id, 'bbox': block.bbox, 'crs': 'EPSG:4326',
            'seed': int(hashlib.sha256(block.id.encode()).hexdigest()[:8], 16),
            'acquired_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
            'terrain': heights, 'landcover': cover, 'osm': vectors,
            'resources': vectors['resources'],
            'generation_issues': issues,
            # This is a data service, never an admission authority for a game server.
            'playable': False,
        }
        return self.store.commit(snapshot)


class Jobs:
    def __init__(self, pipeline):
        self.pipeline = pipeline
        self.worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix='world-data')
        self.lock, self.jobs = threading.Lock(), {}

    def submit(self, block):
        block.validate_coverage()
        # Corrupt snapshot errors propagate; never replace it with a new upstream version.
        if self.pipeline.store.get(block.id):
            return {'block_id': block.id, 'state': 'data_ready'}
        with self.lock:
            current = self.jobs.get(block.id)
            if current and current['state'] in ('queued', 'fetching'):
                return dict(current)
            if current and current.get('retry_at', 0) > time.time():
                return dict(current)
            if sum(j['state'] in ('queued', 'fetching') for j in self.jobs.values()) >= 32:
                raise Deferred('World data queue is full')
            self.jobs[block.id] = {'block_id': block.id, 'state': 'queued'}
            self.worker.submit(self._run, block)
            return dict(self.jobs[block.id])

    def _run(self, block):
        with self.lock:
            self.jobs[block.id]['state'] = 'fetching'
        def progress(phase, completed, total):
            with self.lock:
                self.jobs[block.id].update(phase=phase, completed=completed, total=total)
        try:
            self.pipeline.acquire(block, progress)
            result = {'block_id': block.id, 'state': 'data_ready'}
        except Exception as error:
            retryable = isinstance(error, Deferred) or transient_network_error(error)
            result = {'block_id': block.id, 'state': 'deferred' if retryable else 'failed',
                      'error': str(error), 'retry_at': max(time.time()+60, self.pipeline.store.not_before(),
                                                          getattr(error, 'retry_at', 0))}
            with self.lock:
                if 'phase' in self.jobs[block.id]:
                    result['phase'] = self.jobs[block.id]['phase']
        with self.lock:
            self.jobs[block.id] = result

    def status(self, block):
        if self.pipeline.store.get(block.id):
            return {'block_id': block.id, 'state': 'data_ready'}
        with self.lock:
            return dict(self.jobs.get(block.id, {'block_id': block.id, 'state': 'missing'}))

    def close(self):
        self.worker.shutdown(wait=True)
