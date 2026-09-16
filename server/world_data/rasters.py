"""On-demand Terrarium and bounded HTTP-Range COG sampling. No offline assets."""
import hashlib
import io
import math
import re
import numpy as np
from PIL import Image
import rasterio
from rasterio.windows import Window
from .network import request


class RangeFile(io.RawIOBase):
    """Seekable remote object; enforces 206, stable ETag and per-object byte budget."""
    def __init__(self, url, user_agent, transport=request, max_bytes=32_000_000):
        super().__init__()
        self.url, self.user_agent, self.transport = url, user_agent, transport
        self.pos, self.size, self.used, self.calls = 0, None, 0, 0
        self.max_bytes, self.etag = max_bytes, None
        self.cache, self.hashes = {}, {}
        self._chunk(0)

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
        if index in self.cache:
            return self.cache[index]
        start = index * 65536
        end = start + 65535 if self.size is None else min(start + 65535, self.size - 1)
        if self.calls >= 512 or self.used + end-start+1 > self.max_bytes:
            raise ValueError('WorldCover range budget exceeded')
        headers = {'User-Agent': self.user_agent, 'Range': f'bytes={start}-{end}'}
        if self.etag:
            headers['If-Match'] = self.etag
        response = self.transport(self.url, headers=headers, limit=65536, timeout=20)
        self.calls += 1
        self.used += len(response.body)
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
            chunk = self._chunk(self.pos // 65536)
            offset = self.pos % 65536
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


def terrain(block, user_agent, side=257, transport=request):
    longitude, latitude = sample_axes(block, side)
    n = 2**12
    px = (longitude + 180) / 360 * n * 256 - 0.5
    py = (1 - np.arcsinh(np.tan(np.radians(latitude))) / np.pi) / 2 * n * 256 - 0.5
    ix, iy = np.floor(px).astype(int), np.floor(py).astype(int)
    fx, fy = px-ix, py-iy
    cache, sources = {}, []

    def pixels(xs, ys):
        result = np.empty(xs.shape, dtype=np.float64)
        tile_x, tile_y = (xs // 256) % n, ys // 256
        for x, y in sorted(set(zip(tile_x.flat, tile_y.flat))):
            key = (int(x), int(y))
            if key not in cache:
                url = f'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/12/{x}/{y}.png'
                response = transport(url, headers={'User-Agent': user_agent}, limit=1_000_000, timeout=25)
                if response.status != 200:
                    raise ValueError(f'Terrarium HTTP {response.status}')
                image = Image.open(io.BytesIO(response.body))
                if image.size != (256, 256) or image.mode not in ('RGB', 'RGBA'):
                    raise ValueError('Invalid Terrarium PNG')
                rgb = np.asarray(image.convert('RGB'), dtype=np.float64)
                cache[key] = rgb[:, :, 0]*256 + rgb[:, :, 1] + rgb[:, :, 2]/256 - 32768
                sources.append({'url': url, 'sha256': hashlib.sha256(response.body).hexdigest(),
                                'etag': response.headers.get('etag')})
            mask = (tile_x == x) & (tile_y == y)
            sampled = cache[key][ys[mask] % 256, xs[mask] % 256]
            if not np.isfinite(sampled).all() or (sampled <= -32768).any():
                raise ValueError('Missing terrain elevation before interpolation')
            result[mask] = sampled
        return result

    values = (pixels(ix, iy)*(1-fx)*(1-fy) + pixels(ix+1, iy)*fx*(1-fy)
              + pixels(ix, iy+1)*(1-fx)*fy + pixels(ix+1, iy+1)*fx*fy)
    if not np.isfinite(values).all() or (values <= -32768).any():
        raise ValueError('Missing terrain elevation')
    return {'width': side, 'height': side, 'layout': 'north_to_south_row_major_nodes',
            'values_m': np.round(values, 4).ravel().tolist(), 'sources': sources}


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

    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_PAM_ENABLED='NO'):
        with rasterio.open(url, opener=opener) as src:
            if str(src.crs) != 'EPSG:4326':
                raise ValueError('Unexpected WorldCover CRS')
            # Exact pixel aligned window avoids accidental adjacent-product samples.
            c0, r0 = ~src.transform * (west, north)
            c1, r1 = ~src.transform * (east, south)
            window = Window(round(c0), round(r0), round(c1-c0), round(r1-r0))
            values = src.read(1, window=window)
            affine = src.window_transform(window)
    if values.shape != (600, 600):
        raise ValueError(f'Unexpected WorldCover window {values.shape}')
    valid = {10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100}
    if not set(np.unique(values)).issubset(valid):
        raise ValueError('WorldCover missing or unknown class; not treated as ocean')
    return {'width': 600, 'height': 600, 'layout': 'north_to_south_row_major_cells',
            'transform': list(affine)[:6], 'classes': values.ravel().tolist(),
            'has_water': bool(np.isin(values, [80, 90, 95]).any()),
            'source': {'url': url, 'product': '2021-v200', 'etag': remote.etag,
                       'range_sha256': remote.hashes, 'bytes_read': remote.used, 'requests': remote.calls}}
