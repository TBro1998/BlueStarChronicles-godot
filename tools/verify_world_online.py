"""Opt-in real block acquisition through Godot and the internal HTTP API.

This can issue 36+ public Overpass requests. Successful inputs are persisted and reused.
Example: python tools/verify_world_online.py --godot /path/to/godot --longitude 121.4737 --latitude 31.2304
"""
import argparse
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from server.world_data.__main__ import handler_for, InstanceLock
from server.world_data.grid import Block
from server.world_data.network import Overpass
from server.world_data.pipeline import Jobs, Pipeline
from server.world_data.store import Store


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--godot', default='godot')
    parser.add_argument('--longitude', type=float, required=True)
    parser.add_argument('--latitude', type=float, required=True)
    parser.add_argument('--data-dir', default=str(ROOT / '.cache/world-online-validation'))
    parser.add_argument('--wait-seconds', type=int, default=3600,
                        help='Godot acquisition wait budget, 1..7200 seconds (default: 3600)')
    args = parser.parse_args()
    if not 1 <= args.wait_seconds <= 7200:
        parser.error('--wait-seconds must be between 1 and 7200')
    user_agent = os.environ.get('BSC_WORLD_USER_AGENT', 'BlueStarChronicles/0.1 (development validation)')
    directory = Path(args.data_dir)
    directory.mkdir(parents=True, exist_ok=True)
    instance = InstanceLock(directory / 'service.lock')
    store = Store(directory / 'world.sqlite3')
    block = Block.at(args.longitude, args.latitude)
    block.validate_coverage()
    jobs = Jobs(Pipeline(store, Overpass(store, user_agent), user_agent))
    token = secrets.token_urlsafe(32)
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler_for(jobs, token))
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    started = time.monotonic()
    report = {'block_id': block.id, 'godot_exit_code': None,
              'restart_verified': False, 'acceptance': 'failed'}
    try:
        report['snapshot_reused'] = store.get(block.id) is not None
        process = subprocess.run([
            args.godot, '--headless', '--path', str(ROOT), '--script',
            'res://tools/verify_world_data_live.gd', '--', '--longitude', str(args.longitude),
            '--latitude', str(args.latitude), '--wait-seconds', str(args.wait_seconds)],
            env={**os.environ, 'BSC_WORLD_TOKEN': token,
                 'BSC_WORLD_URL': f'http://127.0.0.1:{server.server_port}'},
            timeout=args.wait_seconds + 100)
        report['godot_exit_code'] = process.returncode
        result = store.get(block.id)
        report['state'] = jobs.status(block)
        if result:
            snapshot = result['snapshot']
            report.update(revision=result['revision'], steel_remaining=result['steel_remaining'],
                          snapshot_acquired_at=snapshot.get('acquired_at'),
                          terrain_samples=len(snapshot['terrain']['values_m']),
                          landcover_samples=len(snapshot['landcover']['classes']),
                          osm_features=len(snapshot['osm']['features']),
                          osm_queries=len(snapshot['osm']['sources']),
                          generation_issues=snapshot['generation_issues'],
                          playable=snapshot['playable'])
        if process.returncode == 0 and result is not None:
            # A new pipeline must restore the locked inputs without touching any upstream.
            def unexpected_network(*args, **kwargs):
                raise AssertionError('Locked snapshot attempted upstream access after restart')
            restored_store = Store(directory / 'world.sqlite3')
            restored = Pipeline(
                restored_store, Overpass(restored_store, user_agent, transport=unexpected_network),
                user_agent, unexpected_network, unexpected_network).acquire(block)
            if restored != result:
                raise AssertionError('Snapshot or resource balance changed on restart')
            report['restart_verified'] = True
            report['acceptance'] = ('data_ready_generation_blocked' if snapshot['generation_issues']
                                    else 'heightfield_sample_generated')
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        server.shutdown()
        server.server_close()
        thread.join()
        jobs.close()
        instance.close()
        report['seconds'] = round(time.monotonic()-started, 2)
        (directory / 'report.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print(json.dumps(report, indent=2), flush=True)
    if process.returncode != 0 or result is None:
        raise SystemExit(1)
    print('PASS: real snapshot restored without upstream requests or resource reset', flush=True)


if __name__ == '__main__':
    main()
