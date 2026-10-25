"""Copernicus GLO-30 from locally cached whole tiles; WorldCover through bounded HTTP-Range COG reads."""
from contextlib import ExitStack
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import threading
import time
from urllib.parse import urlsplit
import numpy as np
import rasterio
from rasterio.enums import Resampling
from rasterio.errors import RasterioIOError
from rasterio.transform import Affine
from rasterio.windows import Window
from .network import Deferred, download, request, retry_after, transient_network_error

# Land-cover cells per block edge, independent of the grid step.
LANDCOVER_SIDE = 600


class RangeFile(io.RawIOBase):
    """Seekable remote object; enforces 206, stable ETag and per-object byte budget."""
    def __init__(self, url, user_agent, transport=request, max_bytes=32_000_000, chunk_size=65536,
                 sleep=time.sleep, clock=time.time):
        super().__init__()
        self.url, self.user_agent, self.transport = url, user_agent, transport
        self.pos, self.size, self.used, self.calls = 0, None, 0, 0
        self.max_bytes, self.etag = max_bytes, None
        self.chunk_size = chunk_size
        self.cache, self.hashes = {}, {}
        self.sleep, self.clock = sleep, clock
        self.budget_used, self.failure = 0, None
        self._chunk(0)

    def __exit__(self, exc_type, exc_value, traceback):
        super().__exit__(exc_type, exc_value, traceback)
        # Rasterio/GDAL can wrap or swallow exceptions from its Python opener.
        # Never publish fallback pixels or lose the retryable failure category.
        if self.failure is not None:
            raise self.failure

    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.pos

    def seek(self, offset, whence=0):
        target = offset if whence == 0 else self.pos + offset if whence == 1 else self.size + offset
        if target < 0:
            raise ValueError('Negative seek')
        self.pos = target
        return target

    def _chunk(self, index):
        if self.failure is not None:
            raise self.failure
        try:
            return self._fetch_chunk(index)
        except Exception as error:
            self.failure = error
            raise

    def _fetch_chunk(self, index):
        if index in self.cache:
            return self.cache[index]
        start = index * self.chunk_size
        end = start + self.chunk_size - 1 if self.size is None else min(start + self.chunk_size - 1, self.size - 1)
        headers = {'User-Agent': self.user_agent, 'Range': f'bytes={start}-{end}'}
        if self.etag:
            headers['If-Match'] = self.etag
        reserved = end - start + 1
        for attempt in range(3):
            if self.calls >= 512 or self.budget_used + reserved > self.max_bytes:
                raise ValueError('COG range budget exceeded')
            # Failed/partial reads count too: retries cannot bypass either budget.
            self.calls += 1
            self.budget_used += reserved
            wait = float(attempt + 1)
            try:
                response = self.transport(self.url, headers=headers, limit=self.chunk_size, timeout=20)
            except Exception as error:
                if not transient_network_error(error):
                    raise
                detail = str(error)
            else:
                self.used += len(response.body)
                self.budget_used += len(response.body) - reserved
                if response.status not in (408, 429, 500, 502, 503, 504):
                    break
                detail = f'HTTP {response.status}'
                if response.status == 429 or 'retry-after' in response.headers:
                    wait = max(wait, retry_after(response.headers.get('retry-after'), self.clock()))
            if attempt == 2 or wait > 2:
                raise Deferred(f'Raster source temporarily unavailable ({urlsplit(self.url).hostname}): {detail}',
                               retry_at=self.clock() + max(60, wait))
            self.sleep(wait)
        match = re.fullmatch(r'bytes (\d+)-(\d+)/(\d+)', response.headers.get('content-range', ''))
        if response.status != 206 or not match:
            raise ValueError('COG endpoint must return a valid 206 Content-Range')
        first, last, size = map(int, match.groups())
        if first != start or last != min(end, size-1) or len(response.body) != last-first+1:
            raise ValueError('Invalid or truncated COG range')
        etag = response.headers.get('etag')
        if self.size is not None and (size != self.size or etag != self.etag):
            raise ValueError('COG object changed during read')
        self.size, self.etag = size, etag
        self.cache[index] = response.body
        self.hashes[str(index)] = hashlib.sha256(response.body).hexdigest()
        return response.body

    def read(self, size=-1):
        if size < 0:
            raise ValueError('Whole COG reads are forbidden')
        end = min(self.pos + size, self.size)
        result = bytearray()
        while self.pos < end:
            chunk = self._chunk(self.pos // self.chunk_size)
            offset = self.pos % self.chunk_size
            count = min(end-self.pos, len(chunk)-offset)
            if count <= 0:
                raise ValueError('Truncated COG chunk')
            result.extend(chunk[offset:offset+count])
            self.pos += count
        return bytes(result)


def sample_axes(block, side=257):
    west, south, east, north = block.bbox
    # Height nodes include boundaries so neighboring cells share exact sample positions.
    return np.meshgrid(np.linspace(west, east, side), np.linspace(north, south, side))


TERRAIN_VERSION = 'copernicus-glo30-bilinear-v1'
COPERNICUS_URL = 'https://copernicus-dem-30m.s3.eu-central-1.amazonaws.com'
# Reassign before the first request to relocate the whole-tile cache.
TILE_DIRECTORY = None
_tile_lock = threading.Lock()


def tile_directory():
    return Path(os.environ.get('BSC_WORLD_TILE_DIR') or TILE_DIRECTORY or '.cache/world-data/tiles')


def _file_sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for block in iter(lambda: handle.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def forget_tile(path):
    for stale in (path, path.with_name(path.name + '.json')):
        stale.unlink(missing_ok=True)


def fetch_tile(url, directory, user_agent, downloader=download, sleep=time.sleep, clock=time.time,
               max_bytes=128_000_000):
    """Whole GeoTIFF in the local cache; returns (path, provenance).

    A cached file is reused only while its size and SHA-256 match the record kept beside it.
    Downloads go to a temporary file and are renamed into place once complete, so a failed or
    truncated transfer can never be read as a tile.
    """
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / url.rsplit('/', 1)[1]
    record = path.with_name(path.name + '.json')
    with _tile_lock:
        if path.is_file() and record.is_file():
            try:
                saved = json.loads(record.read_text(encoding='utf-8'))
                if (saved['url'] == url and path.stat().st_size == saved['bytes']
                        and _file_sha256(path) == saved['sha256']):
                    return path, {'etag': saved['etag'], 'bytes': saved['bytes'], 'sha256': saved['sha256'],
                                  'cached': True, 'bytes_read': 0, 'requests': 0}
            except (OSError, ValueError, KeyError, TypeError):
                pass
        forget_tile(path)
        part = path.with_name(f'{path.name}.{os.getpid()}.part')
        requests = 0
        try:
            with open(part, 'wb') as file:
                for attempt in range(3):
                    file.seek(0)
                    file.truncate()
                    requests += 1
                    wait = float(attempt + 1)
                    try:
                        response = downloader(url, file, headers={'User-Agent': user_agent}, max_bytes=max_bytes)
                    except Exception as error:
                        if not transient_network_error(error):
                            raise
                        detail = str(error)
                    else:
                        if response.status == 200:
                            break
                        if response.status not in (408, 429, 500, 502, 503, 504):
                            raise ValueError(f'Copernicus tile request returned HTTP {response.status}')
                        detail = f'HTTP {response.status}'
                        if response.status == 429 or 'retry-after' in response.headers:
                            wait = max(wait, retry_after(response.headers.get('retry-after'), clock()))
                    if attempt == 2 or wait > 2:
                        raise Deferred(f'Raster source temporarily unavailable ({urlsplit(url).hostname}): {detail}',
                                       retry_at=clock() + max(60, wait))
                    sleep(wait)
            size = part.stat().st_size
            if size == 0:
                raise ValueError('Empty Copernicus tile download')
            saved = {'url': url, 'etag': response.headers.get('etag'), 'bytes': size,
                     'sha256': _file_sha256(part)}
            os.replace(part, path)
            record.write_text(json.dumps(saved), encoding='utf-8')
        finally:
            part.unlink(missing_ok=True)
    return path, {'etag': saved['etag'], 'bytes': size, 'sha256': saved['sha256'],
                  'cached': False, 'bytes_read': size, 'requests': requests}


def terrain(block, user_agent, side=257, downloader=download, directory=None):
    block.validate_coverage()
    directory = Path(directory) if directory is not None else tile_directory()
    if not isinstance(side, int) or not 2 <= side <= 1025:
        raise ValueError('Invalid terrain sample size')
    longitude, latitude = sample_axes(block, side)
    values, sources = _terrain_nodes(longitude, latitude, user_agent, downloader, directory)
    return {'width': side, 'height': side, 'layout': 'north_to_south_row_major_nodes',
            'sampling_version': TERRAIN_VERSION, 'vertical_datum': 'EGM2008',
            'values_m': np.round(values, 4).ravel().tolist(), 'sources': sources}


def _terrain_nodes(longitude, latitude, user_agent, downloader, directory):
    """Bilinear GLO-30 elevation at every (longitude, latitude) node; returns (values, sources)."""
    sources, datasets = [], {}

    def keys(xs, ys):
        # GLO-30 nodes include the west/north edges, not east/south.
        xs = (xs + 180) % 360 - 180
        return xs, np.floor(xs).astype(int), (np.ceil(np.round(ys, 10)) - 1).astype(int)

    with ExitStack() as stack:
        stack.enter_context(rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_PAM_ENABLED='NO'))

        def dataset(x, y):
            key = (int(x), int(y))
            if key not in datasets:
                if len(datasets) >= 9:
                    raise ValueError('Copernicus tile budget exceeded')
                tile = f'Copernicus_DSM_COG_10_{"N" if y >= 0 else "S"}{abs(y):02d}_00_{"E" if x >= 0 else "W"}{abs(x):03d}_00_DEM'
                url = f'{COPERNICUS_URL}/{tile}/{tile}.tif'
                path, origin = fetch_tile(url, directory, user_agent, downloader)
                try:
                    src = stack.enter_context(rasterio.open(str(path)))
                except RasterioIOError as error:
                    forget_tile(path)
                    raise ValueError(f'Unreadable Copernicus tile {tile}: {error}') from error
                t = src.transform
                if (str(src.crs) != 'EPSG:4326' or src.count != 1
                        or t.b != 0 or t.d != 0 or t.a <= 0
                        or not math.isclose(t.e, -1/3600, abs_tol=1e-12)
                        or not math.isclose(t.c + t.a/2, x, abs_tol=1e-9)
                        or not math.isclose(t.f + t.e/2, y+1, abs_tol=1e-9)
                        or src.height != 3600
                        or not math.isclose(src.width*t.a, 1, abs_tol=1e-9)):
                    raise ValueError('Unexpected Copernicus point grid')
                datasets[key] = src
                sources.append({'url': url, 'product': 'Copernicus DEM GLO-30',
                                'vertical_datum': 'EGM2008', 'tile': tile, **origin})
            return datasets[key]

        def nodes(xs, ys):
            xs, tx, ty = keys(xs, ys)
            result = np.empty(xs.shape, dtype=np.float64)
            for x, y in sorted(set(zip(tx.flat, ty.flat))):
                mask = (tx == x) & (ty == y)
                src = dataset(x, y)
                cols = (xs[mask]-src.transform.c)/src.transform.a
                rows = (ys[mask]-src.transform.f)/src.transform.e
                cols, rows = np.rint(cols-0.5).astype(int), np.rint(rows-0.5).astype(int)
                if (cols.min() < 0 or cols.max() >= src.width
                        or rows.min() < 0 or rows.max() >= src.height):
                    raise ValueError('Copernicus sample outside source grid')
                c0, r0 = cols.min(), rows.min()
                window = Window(int(c0), int(r0), int(cols.max()-c0+1), int(rows.max()-r0+1))
                values = src.read(1, window=window, masked=True)[rows-r0, cols-c0]
                if np.ma.getmaskarray(values).any() or not np.isfinite(values.data).all():
                    raise ValueError('Missing Copernicus elevation')
                result[mask] = values.data
            return result

        def row_values(xs, ys):
            xs, tx, ty = keys(xs, ys)
            west, east, fraction = np.empty_like(xs), np.empty_like(xs), np.empty_like(xs)
            for x, y in sorted(set(zip(tx.flat, ty.flat))):
                mask = (tx == x) & (ty == y)
                src = dataset(x, y)
                px = np.round((xs[mask]-x)/src.transform.a, 9)
                ix = np.floor(px)
                west[mask] = x + ix*src.transform.a
                east[mask] = x + (ix+1)*src.transform.a
                fraction[mask] = px-ix
            left = nodes(west, ys)
            needed = fraction > 0
            if needed.any():
                left[needed] += (nodes(east[needed], ys[needed])-left[needed])*fraction[needed]
            return left

        # Interpolate each bracketing row on its own longitude grid. Longitude
        # spacing changes at latitude bands, so a single affine cannot span them.
        py = np.round(latitude*3600, 9)
        north = np.ceil(py)/3600
        fraction = np.ceil(py)-py
        values = row_values(longitude, north)
        needed = fraction > 0
        if needed.any():
            south = row_values(longitude[needed], north[needed]-1/3600)
            values[needed] += (south-values[needed])*fraction[needed]
    return values, sources


def worldcover(block, user_agent):
    west, south, east, north = block.bbox
    # Fixed grid cells divide the 3-degree product grid, so one file per cell suffices.
    tile_lon = math.floor((west+east)/2/3)*3
    tile_lat = math.floor((south+north)/2/3)*3
    tile = f'{"N" if tile_lat >= 0 else "S"}{abs(tile_lat):02d}{"E" if tile_lon >= 0 else "W"}{abs(tile_lon):03d}'
    url = f'https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{tile}_Map.tif'
    remote = RangeFile(url, user_agent)

    def opener(path, mode='rb'):
        if path != url:
            raise FileNotFoundError(path)
        remote.seek(0)
        return remote

    with remote, rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_PAM_ENABLED='NO'):
        with rasterio.open(url, opener=opener) as src:
            if str(src.crs) != 'EPSG:4326':
                raise ValueError('Unexpected WorldCover CRS')
            # Exact pixel aligned window avoids accidental adjacent-product samples.
            c0, r0 = ~src.transform * (west, north)
            c1, r1 = ~src.transform * (east, south)
            window = Window(round(c0), round(r0), round(c1-c0), round(r1-r0))
            if window.width % LANDCOVER_SIDE or window.height % LANDCOVER_SIDE:
                raise ValueError(f'Unexpected WorldCover window {window.height, window.width}')
            # Categorical classes: majority of each native block, never interpolated.
            values = src.read(1, window=window, out_shape=(LANDCOVER_SIDE, LANDCOVER_SIDE),
                              resampling=Resampling.mode)
            affine = src.window_transform(window) * Affine.scale(window.width / LANDCOVER_SIDE,
                                                                 window.height / LANDCOVER_SIDE)
    if values.shape != (LANDCOVER_SIDE, LANDCOVER_SIDE):
        raise ValueError(f'Unexpected WorldCover window {values.shape}')
    valid = {10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100}
    if not set(np.unique(values)).issubset(valid):
        raise ValueError('WorldCover missing or unknown class; not treated as ocean')
    return {'width': LANDCOVER_SIDE, 'height': LANDCOVER_SIDE, 'layout': 'north_to_south_row_major_cells',
            'transform': list(affine)[:6], 'classes': values.ravel().tolist(),
            'has_water': bool(np.isin(values, [80, 90, 95]).any()),
            'source': {'url': url, 'product': '2021-v200', 'etag': remote.etag,
                       'range_sha256': remote.hashes, 'bytes_read': remote.used, 'requests': remote.calls}}


# Preview-only ring of terrain around a block. Never part of a locked snapshot: nothing stands on
# it, nothing is built on it, and its revision is not anybody's admission input.
SURROUNDINGS_VERSION = 'surroundings-v1'
SURROUNDINGS_MARGIN_M = 2000.0
LANDCOVER_CLASSES = {10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100}


def surroundings(block, user_agent, side=257, margin_m=SURROUNDINGS_MARGIN_M, downloader=download,
                 directory=None, cover_reader=None):
    """The block's own height-node grid extended outwards by `margin_m` on every side.

    Nodes keep the block's spacing, so node (kx, ky) of the ring is node (0, 0) of the block and
    the client can lay the two grids over each other without resampling. Metres are converted
    with the same local equirectangular approximation `WorldSamples.configure()` uses. Classes
    are WorldCover per node, `0` where the class could not be read; that only costs colour, so a
    land-cover failure leaves `complete` false instead of failing the ring.
    """
    block.validate_coverage()
    directory = Path(directory) if directory is not None else tile_directory()
    west, south, east, north = block.bbox
    step_x, step_y = (east - west) / (side - 1), (north - south) / (side - 1)
    middle = math.radians((south + north) / 2)
    kx = math.ceil(margin_m / (6378137.0 * math.cos(middle) * math.radians(step_x)))
    ky = math.ceil(margin_m / (6378137.0 * math.radians(step_y)))
    columns = west + step_x * np.arange(-kx, side + kx)
    rows = np.clip(north - step_y * np.arange(-ky, side + ky), -89.999, 89.999)
    longitude, latitude = np.meshgrid(columns, rows)
    values, sources = _terrain_nodes(longitude, latitude, user_agent, downloader, directory)
    classes, complete = (cover_reader or landcover_nodes)(longitude, latitude, user_agent, step_x)
    return {'version': SURROUNDINGS_VERSION, 'block_id': block.id, 'margin_m': margin_m,
            'margin_nodes': [kx, ky], 'width': int(columns.size), 'height': int(rows.size),
            'layout': 'north_to_south_row_major_nodes', 'vertical_datum': 'EGM2008',
            'values_m': np.round(values, 2).ravel().tolist(),
            'classes': np.asarray(classes, dtype=int).ravel().tolist(),
            'complete': bool(complete), 'sources': sources}


def landcover_nodes(longitude, latitude, user_agent, step_deg, opener_factory=RangeFile):
    """WorldCover class under every node, read once per 3-degree product at about node spacing.

    Returns `(classes, complete)`. A product that cannot be read (an all-ocean tile has none) leaves
    its nodes at `0` and `complete` false; the ring is decoration, so a missing colour must never
    cost the terrain.
    """
    lon = (np.asarray(longitude) + 180) % 360 - 180
    lat = np.asarray(latitude)
    classes = np.zeros(lon.shape, dtype=np.uint8)
    tiles_x, tiles_y = np.floor(lon / 3).astype(int) * 3, np.floor(lat / 3).astype(int) * 3
    complete = True
    for tx, ty in sorted(set(zip(tiles_x.flat, tiles_y.flat))):
        mask = (tiles_x == tx) & (tiles_y == ty)
        tile = f'{"N" if ty >= 0 else "S"}{abs(ty):02d}{"E" if tx >= 0 else "W"}{abs(tx):03d}'
        url = f'https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{tile}_Map.tif'
        try:
            remote = opener_factory(url, user_agent)

            def opener(path, mode='rb'):
                if path != url:
                    raise FileNotFoundError(path)
                remote.seek(0)
                return remote

            with remote, rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_PAM_ENABLED='NO'):
                with rasterio.open(url, opener=opener) as src:
                    if str(src.crs) != 'EPSG:4326':
                        raise ValueError('Unexpected WorldCover CRS')
                    xs, ys = lon[mask], lat[mask]
                    cols, rows = ~src.transform * (xs, ys)
                    c0 = max(0, int(math.floor(cols.min())))
                    r0 = max(0, int(math.floor(rows.min())))
                    c1 = min(src.width, int(math.floor(cols.max())) + 1)
                    r1 = min(src.height, int(math.floor(rows.max())) + 1)
                    if c1 <= c0 or r1 <= r0:
                        raise ValueError('Nodes outside the WorldCover product')
                    window = Window(c0, r0, c1 - c0, r1 - r0)
                    # Read at about the node spacing: categorical, so the majority class, never a blend.
                    factor = max(1, int(step_deg / src.transform.a))
                    shape = (math.ceil(window.height / factor), math.ceil(window.width / factor))
                    values = src.read(1, window=window, out_shape=shape, resampling=Resampling.mode)
                    local = src.window_transform(window) * Affine.scale(window.width / shape[1],
                                                                        window.height / shape[0])
            cells_x, cells_y = ~local * (xs, ys)
            picked = values[np.clip(np.floor(cells_y).astype(int), 0, shape[0] - 1),
                            np.clip(np.floor(cells_x).astype(int), 0, shape[1] - 1)]
            picked = np.where(np.isin(picked, list(LANDCOVER_CLASSES)), picked, 0)
            classes[mask] = picked
            complete = complete and bool((picked != 0).all())
        except Exception as error:
            print(f'surroundings: land cover {tile} unavailable: {error}')
            complete = False
    return classes, complete
