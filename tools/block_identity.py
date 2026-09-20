"""Offline routing helpers shared by Python operator tools and the Go protocol.
No Python admission or scheduler service is started by these helpers.
"""
import hashlib
from server.world_data.grid import Block


def block_key(block):
    prefix, x, y = block.split('/')
    parsed = Block(int(x), int(y))
    parsed.validate_coverage()
    if prefix != 'grid-v1' or parsed.id != block:
        raise ValueError('block_not_supported')
    return hashlib.sha256(block.encode()).hexdigest()[:24]
