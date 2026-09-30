"""Offline Copernicus point-grid, window and HTTP Range regression tests."""
import re
import unittest
from unittest.mock import patch

import numpy as np
from rasterio.io import MemoryFile
from rasterio.transform import Affine

from server.world_data.grid import Block
from server.world_data.network import Response
from server.world_data.rasters import terrain, TERRAIN_VERSION


class PointGrid:
    def __init__(self, url, missing=False, invalid=False, nonfinite=False):
        match = re.search(r'_([NS])(\d+)_00_([EW])(\d+)_00_DEM', url)
        ns, y, ew, x = match.groups()
        self.x, self.y = int(x)*(1 if ew == 'E' else -1), int(y)*(1 if ns == 'N' else -1)
        self.width = 2400 if self.y >= 50 else 3600
        self.height, self.count, self.crs = 3600, 1, 'EPSG:4326'
        dx = 1/self.width
        self.transform = Affine(dx, 0, self.x-dx/2, 0, -1/3600, self.y+1+1/7200)
        if invalid:
            self.crs = 'EPSG:3857'
        self.missing, self.nonfinite = missing, nonfinite

    def __enter__(self): return self
    def __exit__(self, *args): pass

    def read(self, band, window, masked):
        assert window.width <= 365 and window.height <= 365, window
        xs = self.x + np.arange(window.col_off, window.col_off+window.width)/self.width
        ys = self.y+1 - np.arange(window.row_off, window.row_off+window.height)/3600
        # Continuous at the dateline, linear within all tested blocks.
        xs = np.where(xs < -170, xs+360, xs)
        values = xs[None, :]*2 + ys[:, None]*3 - 100
        if self.nonfinite:
            values[:] = np.nan
        return np.ma.array(values, mask=self.missing)


class CopernicusTests(unittest.TestCase):
    def fake_transport(self, url, **kwargs):
        return Response(206, {'content-range': 'bytes 0-3/4', 'etag': 'fixture'}, b'TIFF')

    def sample(self, lon, lat, **options):
        with patch('server.world_data.rasters.rasterio.open',
                   side_effect=lambda url, **kwargs: PointGrid(url, **options)):
            return terrain(Block.at(lon, lat), 'test', side=17, transport=self.fake_transport)

    def test_plane_interpolation_and_both_block_edges(self):
        for lon, lat in [(121.95, 31.95), (-0.05, -0.05), (0, 49.95), (179.95, 1.95)]:
            with self.subTest(lon=lon, lat=lat):
                block = Block.at(lon, lat)
                data = self.sample(lon, lat)
                west, south, east, north = block.bbox
                expected = (np.linspace(west, east, 17)[None, :]*2
                            + np.linspace(north, south, 17)[:, None]*3-100)
                actual = np.array(data['values_m']).reshape(17, 17)
                np.testing.assert_allclose(actual, expected, atol=0.000051, rtol=0)
                right = self.sample(east, lat)
                upper = self.sample(lon, north)
                np.testing.assert_array_equal(actual[:, -1], np.array(right['values_m']).reshape(17, 17)[:, 0])
                np.testing.assert_array_equal(actual[0], np.array(upper['values_m']).reshape(17, 17)[-1])
                self.assertEqual(data['sampling_version'], TERRAIN_VERSION)
                self.assertEqual(data['vertical_datum'], 'EGM2008')
                self.assertTrue(all(s['range_sha256'] and s['etag'] for s in data['sources']))

    def test_nodata_and_invalid_grid_are_rejected(self):
        for options in ({'missing': True}, {'invalid': True}, {'nonfinite': True}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.sample(121.47, 31.23, **options)

    def test_real_geotiff_through_range_reader(self):
        with MemoryFile() as memory:
            with memory.open(driver='GTiff', width=3600, height=3600, count=1,
                             dtype='float32', crs='EPSG:4326', nodata=-9999,
                             transform=Affine(1/3600, 0, 121-1/7200, 0, -1/3600, 32+1/7200),
                             tiled=True, blockxsize=256, blockysize=256, compress='deflate') as dst:
                dst.write(np.full((3600, 3600), -10.5, dtype=np.float32), 1)
            content = memory.read()
        calls = []

        def transport(url, **kwargs):
            calls.append(kwargs)
            start, end = map(int, kwargs['headers']['Range'][6:].split('-'))
            end = min(end, len(content)-1)
            return Response(206, {'content-range': f'bytes {start}-{end}/{len(content)}',
                                  'etag': 'fixture'}, content[start:end+1])

        result = terrain(Block.at(121.47, 31.23), 'test', side=9, transport=transport)
        self.assertEqual(result['values_m'], [-10.5]*81)
        self.assertTrue(calls)
        self.assertEqual(result['sources'][0]['bytes_read'], len(content))


if __name__ == '__main__':
    unittest.main()
