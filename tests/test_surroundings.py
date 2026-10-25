"""Preview-only terrain ring: grid alignment with the block, caching and failure isolation."""
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import numpy as np

from server.world_data.grid import Block
from server.world_data.pipeline import Pipeline
from server.world_data.rasters import SURROUNDINGS_VERSION, landcover_nodes, surroundings, terrain
from server.world_data.store import Store
from server.world_data.world_view import WorldEntries
from tests.test_copernicus import CopernicusTests, PointGrid


class RingGrid(PointGrid):
    """The Copernicus fixture plane without its block-sized window guard: a ring reads ~0.14 deg."""
    def read(self, band, window, masked):
        xs = self.x + np.arange(window.col_off, window.col_off+window.width)/self.width
        ys = self.y+1 - np.arange(window.row_off, window.row_off+window.height)/3600
        return np.ma.array(xs[None, :]*2 + ys[:, None]*3 - 100, mask=False)


def cover(longitude, latitude, user_agent, step_deg):
    return np.full(np.shape(longitude), 40), True


class SurroundingsTests(unittest.TestCase):
    def sample(self, block, **options):
        download = CopernicusTests.fake_download(None)
        with tempfile.TemporaryDirectory() as directory, patch(
                'server.world_data.rasters.rasterio.open',
                side_effect=lambda url, **kwargs: RingGrid(url)):
            ring = surroundings(block, 'test', side=17, downloader=download, directory=directory,
                                cover_reader=options.get('cover_reader', cover))
            own = terrain(block, 'test', side=17, downloader=download, directory=directory)
        return ring, own

    def test_ring_extends_the_block_grid_without_resampling_it(self):
        block = Block.at(121.47, 31.23)
        ring, own = self.sample(block)
        kx, ky = ring['margin_nodes']
        self.assertEqual((ring['width'], ring['height']), (17 + 2 * kx, 17 + 2 * ky))
        heights = np.array(ring['values_m']).reshape(ring['height'], ring['width'])
        inner = np.array(own['values_m']).reshape(17, 17)
        np.testing.assert_allclose(heights[ky:ky + 17, kx:kx + 17], inner, atol=0.006, rtol=0)
        # The fixture is a plane in degrees, so the ring keeps rising the same way past the edge.
        west, _, east, _ = block.bbox
        step = (east - west) / 16
        self.assertAlmostEqual(heights[ky, kx - 1], inner[0, 0] - 2 * step, delta=0.006)
        self.assertEqual(ring['version'], SURROUNDINGS_VERSION)
        self.assertTrue(ring['complete'])
        self.assertEqual(set(ring['classes']), {40})

    def test_margin_covers_two_kilometres_on_both_axes(self):
        ring, _ = self.sample(Block.at(121.47, 31.23))
        kx, ky = ring['margin_nodes']
        west, south, east, north = Block.at(121.47, 31.23).bbox
        metres_x = 6378137.0 * np.cos(np.radians((south + north) / 2)) * np.radians((east - west) / 16)
        metres_y = 6378137.0 * np.radians((north - south) / 16)
        self.assertGreaterEqual(kx * metres_x, 2000.0)
        self.assertLess((kx - 1) * metres_x, 2000.0)
        self.assertGreaterEqual(ky * metres_y, 2000.0)

    def test_unreadable_land_cover_costs_colour_not_terrain(self):
        broken = Mock(side_effect=ValueError('COG range budget exceeded'))
        longitude, latitude = np.meshgrid(np.linspace(121.4, 121.5, 5), np.linspace(31.3, 31.2, 5))
        classes, complete = landcover_nodes(longitude, latitude, 'test', 0.025, opener_factory=broken)
        self.assertFalse(complete)
        self.assertEqual(int(classes.max()), 0)
        ring, _ = self.sample(Block.at(121.47, 31.23), cover_reader=lambda *args: (np.zeros((1,)), False))
        self.assertFalse(ring['complete'])
        self.assertTrue(np.isfinite(ring['values_m']).all())


class SurroundingsCacheTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.store = Store(Path(self.directory.name) / 'world.sqlite3')
        self.block = Block(3014, 1212)

    def tearDown(self):
        self.directory.cleanup()

    def test_only_a_complete_ring_is_cached(self):
        loader = Mock(return_value={'complete': False, 'values_m': [1]})
        pipeline = Pipeline(self.store, None, 'test', surroundings_loader=loader)
        pipeline.surroundings(self.block)
        pipeline.surroundings(self.block)
        self.assertEqual(loader.call_count, 2, 'an incomplete ring is rebuilt next time')
        loader.return_value = {'complete': True, 'values_m': [2]}
        self.assertEqual(pipeline.surroundings(self.block)['values_m'], [2])
        self.assertEqual(pipeline.surroundings(self.block)['values_m'], [2])
        self.assertEqual(loader.call_count, 3)

    def test_corrupt_cache_row_is_dropped_and_rebuilt(self):
        self.store.put_surroundings(self.block.id, SURROUNDINGS_VERSION, {'complete': True})
        with self.store.connect() as db:
            db.execute("UPDATE surroundings SET payload=?", (b'{"complete":false}',))
        self.assertIsNone(self.store.get_surroundings(self.block.id, SURROUNDINGS_VERSION))
        with self.store.connect() as db:
            self.assertEqual(db.execute('SELECT COUNT(*) FROM surroundings').fetchone()[0], 0)

    def test_a_failed_ring_never_fails_the_world(self):
        pipeline = SimpleNamespace(surroundings=Mock(side_effect=RuntimeError('tile server down')))
        entries = WorldEntries(SimpleNamespace(pipeline=pipeline))
        self.assertIsNone(entries._surroundings(self.block))


if __name__ == '__main__':
    unittest.main()
