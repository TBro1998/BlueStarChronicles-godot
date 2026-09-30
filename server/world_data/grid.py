"""Stable grid identifiers. No network or administrative boundaries."""
from dataclasses import dataclass
from decimal import Decimal, ROUND_FLOOR
import math

STEP = Decimal('0.1')
COLUMNS = 3600
ROWS = 1800
# WorldCover 2021 v200 covers roughly 60S-82.75N. A block is playable only when
# its whole extent fits, so the north limit is rounded down to a block edge.
SOUTH_LIMIT = Decimal('-60')
NORTH_LIMIT = Decimal('82.7')


@dataclass(frozen=True)
class Block:
    column: int
    row: int

    def __post_init__(self):
        if not 0 <= self.column < COLUMNS or not 0 <= self.row < ROWS:
            raise ValueError('Invalid grid index')

    @classmethod
    def at(cls, longitude, latitude):
        lon, lat = Decimal(str(longitude)), Decimal(str(latitude))
        if not lon.is_finite() or not lat.is_finite() or not -90 <= lat < 90:
            raise ValueError('Coordinates must be finite, latitude in [-90, 90)')
        lon = ((lon + 180) % 360 + 360) % 360 - 180
        return cls(int(((lon + 180) / STEP).to_integral_value(rounding=ROUND_FLOOR)),
                   int(((lat + 90) / STEP).to_integral_value(rounding=ROUND_FLOOR)))

    @property
    def id(self):
        return f'grid-v1/{self.column}/{self.row}'

    @property
    def bbox(self):
        west, south = STEP * self.column - 180, STEP * self.row - 90
        return [float(west), float(south), float(west + STEP), float(south + STEP)]

    def validate_coverage(self):
        _, south, _, north = self.bbox
        if south < SOUTH_LIMIT or north > NORTH_LIMIT:
            raise ValueError('Block outside supported WorldCover coverage')

    def query_boxes(self):
        # <= approximately 1 km, including at the equator. Fixed subdivision order.
        west, south, east, north = self.bbox
        count = math.ceil(float(STEP) * 111_320 / 1000)
        return [(south + (north-south)*y/count, west + (east-west)*x/count,
                 south + (north-south)*(y+1)/count, west + (east-west)*(x+1)/count)
                for y in range(count) for x in range(count)]
