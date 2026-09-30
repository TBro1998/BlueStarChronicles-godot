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
        fixture = {'schema_version':1,'block_id':'grid-v1/1800/900','bbox':[0,0,0.1,0.1],
                   'terrain':{'width':2,'height':2,'layout':'north_to_south_row_major_nodes','values_m':[10,20,30,40]},
                   'landcover':{'width':2,'height':2,'layout':'north_to_south_row_major_cells','classes':[10,30,50,60]},
                   'generation_issues':[], 'resources':{'steel_total':100}}
        store.commit(fixture)
        store.commit({**fixture, 'block_id':'grid-v1/1801/900','bbox':[0.1,0,0.2,0.1],
                      'generation_issues':['water_solver_not_implemented']})
        lake_fixture = {**fixture, 'block_id':'grid-v1/1802/900','bbox':[0.2,0,0.3,0.1],
                        'terrain':{**fixture['terrain'], 'values_m':[10,10,10,10]},
                        'generation_issues':['water_solver_not_implemented'],
                        'osm':{'features':[{'id':'way/1', 'properties':{'natural':'water','water':'lake'},
                                           'geometry':{'type':'Polygon','coordinates':[
                                               [[0.22,0.02],[0.28,0.02],[0.28,0.08],[0.22,0.08],[0.22,0.02]]
                                           ]}}]}}
        store.commit(lake_fixture)
        water = Pipeline(store, None, 'fixture').solve_water(Block.at(0.202,0.002))
        assert water['solution']['ready'], water['solution']['issues']
        river_cases = []
        for column, west, east, river_west, river_east in [
                (1803, .3, .4, .32, .4), (1804, .4, .5, .4, .48)]:
            store.commit({**lake_fixture, 'block_id': f'grid-v1/{column}/900',
                          'bbox': [west,0,east,.1], 'osm': {'features': [
                              {'id':'way/river-area', 'properties':{'natural':'water','water':'river'},
                               'geometry':{'type':'Polygon','coordinates':[[
                                   [river_west,.04],[river_east,.04],[river_east,.06],
                                   [river_west,.06],[river_west,.04]]]}},
                              {'id':'way/river-axis', 'properties':{'waterway':'river'},
                               'geometry':{'type':'LineString','coordinates':[
                                   [river_west,.05],[river_east,.05]]}}
                          ]}})
        water_pipeline = Pipeline(store, None, 'fixture')
        first = water_pipeline.solve_water(Block.at(.302,.002), ['grid-v1/1804/900'])
        # Restore the neighboring side using only its own snapshot and shared profiles.
        second = water_pipeline.solve_water(Block.at(.402,.002))
        for longitude, river in [('.302', first), ('.402', second)]:
            assert river['solution']['ready'], river['solution']['issues']
            river_cases.append((longitude, ['--water-revision', river['revision']]))
        store.commit({**lake_fixture, 'block_id':'grid-v1/1805/900', 'bbox':[.5,0,.6,.1],
                      'osm':{'features':[
                          {'id':'way/tree-area','properties':{'natural':'water','water':'river'},
                           'geometry':{'type':'Polygon','coordinates':[[
                               [.518,.018],[.582,.018],[.582,.082],[.518,.082],[.518,.018]]]}},
                          {'id':'way/tree-main','properties':{'waterway':'river'},
                           'geometry':{'type':'LineString','coordinates':[[.52,.05],[.58,.05]]}},
                          {'id':'way/tree-branch','properties':{'waterway':'river'},
                           'geometry':{'type':'LineString','coordinates':[[.55,.02],[.55,.05]]}}
                      ]}})
        tree = water_pipeline.solve_water(Block.at(.502,.002))
        assert tree['solution']['ready'], tree['solution']['issues']
        assert tree['solution']['profiles'][0]['kind'] == 'flowing_network'
        river_cases.append(('.502', ['--water-revision', tree['revision']]))
        pipeline = Mock(store=store)
        jobs = Jobs(pipeline)
        token = secrets.token_urlsafe(32)
        server = ThreadingHTTPServer(('127.0.0.1',0),handler_for(jobs,token))
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            for longitude, water_args in [('0.002', []), ('0.102', []),
                                          ('0.202', ['--water-revision', water['revision']]), *river_cases]:
                result = subprocess.run([args.godot,'--headless','--path',str(ROOT),'--script',
                    'res://tools/verify_world_data_live.gd','--','--longitude',longitude,'--latitude','0.002', *water_args],
                    env={**os.environ,'BSC_WORLD_TOKEN':token,'BSC_WORLD_URL':f'http://127.0.0.1:{server.server_port}'},
                    timeout=30)
                if result.returncode != 0:
                    break
            pipeline.acquire.assert_not_called()
        finally:
            server.shutdown(); server.server_close(); thread.join(); jobs.close()
    raise SystemExit(result.returncode)


if __name__ == '__main__': main()
