"""Stable grid identifiers. No network or administrative boundaries."""
from dataclasses import dataclass
from decimal import Decimal, ROUND_FLOOR
import math

STEP = Decimal('0.05')


@dataclass(frozen=True)
class Block:
    column: int
    row: int

    def __post_init__(self):
        if not 0 <= self.column < 7200 or not 0 <= self.row < 3600:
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
        if south < -60 or north > 82.75:
            raise ValueError('Block outside supported WorldCover coverage')

    def query_boxes(self):
        # <= approximately 1 km, including at the equator. Fixed subdivision order.
        west, south, east, north = self.bbox
        count = math.ceil(float(STEP) * 111_320 / 1000)
        return [(south + (north-south)*y/count, west + (east-west)*x/count,
                 south + (north-south)*(y+1)/count, west + (east-west)*(x+1)/count)
                for y in range(count) for x in range(count)]
