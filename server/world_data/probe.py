"""Opt-in network probe, never run by the offline test suite.

python -m server.world_data.probe --longitude 121.4737 --latitude 31.2304
Probes raster sampling plus ONE small OSM request, not a complete world creation.
"""
import argparse
import json
from pathlib import Path
import time
from .grid import Block
from .network import Overpass
from .osm import normalize, query_for
from .rasters import terrain, worldcover
from .store import Store


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--longitude', type=float, required=True)
    parser.add_argument('--latitude', type=float, required=True)
    args = parser.parse_args()
    block = Block.at(args.longitude, args.latitude)
    block.validate_coverage()
    ua = 'BlueStarChronicles/0.1 (development validation)'
    report = {'block_id': block.id, 'bbox': block.bbox}
    for name, operation in [('terrain', lambda: terrain(block, ua)),
                            ('landcover', lambda: worldcover(block, ua))]:
        started = time.monotonic()
        try:
            data = operation()
            if name == 'terrain':
                report[name] = {'samples': len(data['values_m']), 'min_m': min(data['values_m']),
                                'max_m': max(data['values_m']), 'tiles': len(data['sources']),
                                'sampling_version': data['sampling_version'],
                                'vertical_datum': data['vertical_datum'],
                                'bytes_read': sum(s['bytes_read'] for s in data['sources']),
                                'requests': sum(s['requests'] for s in data['sources'])}
            else:
                report[name] = {'samples': len(data['classes']), 'classes': sorted(set(data['classes'])),
                                'bytes_read': data['source']['bytes_read'], 'requests': data['source']['requests']}
            report[name]['seconds'] = round(time.monotonic()-started, 2)
        except Exception as error:
            report[name] = {'error': str(error)}
        print(json.dumps({name: report[name]}, ensure_ascii=False), flush=True)
    store = Store('.cache/world-data/probe.sqlite3')
    overpass = Overpass(store, ua)
    # Single ~110 m window, includes all configured tags and validates actual full geometries.
    west, south = args.longitude, args.latitude
    try:
        result, source = overpass.query(query_for((south, west, south+0.001, west+0.001)))
        normalized = normalize(block, [(result, source)])
        report['osm'] = {'elements': len(result['elements']), 'features': len(normalized['features']),
                         'timestamp': source['timestamp']}
    except Exception as error:
        report['osm'] = {'error': str(error)}
    print(json.dumps({'osm': report['osm']}, ensure_ascii=False), flush=True)
    output = Path('.cache/world-data/probe-report.json')
    output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    raise SystemExit(1 if any('error' in report[k] for k in ('terrain','landcover','osm')) else 0)


if __name__ == '__main__':
    main()
