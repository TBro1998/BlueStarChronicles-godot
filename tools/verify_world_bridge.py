"""Run Godot against a local HTTP fixture, no external geography requests.
Usage: python tools/verify_world_bridge.py --godot /path/to/godot
"""
import argparse
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import threading
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from server.world_data.__main__ import handler_for
from server.world_data.store import Store
from server.world_data.pipeline import Jobs, Pipeline
from server.world_data.grid import Block


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', default='godot')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        store = Store(Path(directory)/'fixture.db')
        fixture = {'schema_version':1,'block_id':'grid-v1/3600/1800','bbox':[0,0,0.05,0.05],
                   'terrain':{'width':2,'height':2,'layout':'north_to_south_row_major_nodes','values_m':[10,20,30,40]},
                   'landcover':{'width':2,'height':2,'layout':'north_to_south_row_major_cells','classes':[10,30,50,60]},
                   'generation_issues':[], 'resources':{'steel_total':100}}
        store.commit(fixture)
        store.commit({**fixture, 'block_id':'grid-v1/3601/1800','bbox':[0.05,0,0.1,0.05],
                      'generation_issues':['water_solver_not_implemented']})
        lake_fixture = {**fixture, 'block_id':'grid-v1/3602/1800','bbox':[0.1,0,0.15,0.05],
                        'terrain':{**fixture['terrain'], 'values_m':[10,10,10,10]},
                        'generation_issues':['water_solver_not_implemented'],
                        'osm':{'features':[{'id':'way/1', 'properties':{'natural':'water','water':'lake'},
                                           'geometry':{'type':'Polygon','coordinates':[
                                               [[0.11,0.01],[0.14,0.01],[0.14,0.04],[0.11,0.04],[0.11,0.01]]
                                           ]}}]}}
        store.commit(lake_fixture)
        water = Pipeline(store, None, 'fixture').solve_water(Block.at(0.101,0.001))
        assert water['solution']['ready'], water['solution']['issues']
        pipeline = Mock(store=store)
        jobs = Jobs(pipeline)
        token = secrets.token_urlsafe(32)
        server = ThreadingHTTPServer(('127.0.0.1',0),handler_for(jobs,token))
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            for longitude, water_args in [('0.001', []), ('0.051', []),
                                          ('0.101', ['--water-revision', water['revision']])]:
                result = subprocess.run([args.godot,'--headless','--path',str(ROOT),'--script',
                    'res://tools/verify_world_data_live.gd','--','--longitude',longitude,'--latitude','0.001', *water_args],
                    env={**os.environ,'BSC_WORLD_TOKEN':token,'BSC_WORLD_URL':f'http://127.0.0.1:{server.server_port}'},
                    timeout=30)
                if result.returncode != 0:
                    break
            pipeline.acquire.assert_not_called()
        finally:
            server.shutdown(); server.server_close(); thread.join(); jobs.close()
    raise SystemExit(result.returncode)


if __name__ == '__main__': main()
