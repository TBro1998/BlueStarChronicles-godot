"""Explicit inland-water derivation from locked online snapshots; never refetch or migrate them."""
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
from server.world_data.__main__ import InstanceLock, handler_for
from server.world_data.grid import Block
from server.world_data.pipeline import Pipeline, Jobs
from server.world_data.store import Store


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--data-dir', default=str(ROOT / '.cache/world-online-validation'))
    parser.add_argument('--longitude', type=float, required=True)
    parser.add_argument('--latitude', type=float, required=True)
    parser.add_argument('--context', action='append', default=[], help='Already locked neighboring BlockId; repeat up to 8 times')
    parser.add_argument('--godot', default='godot')
    args = parser.parse_args()
    directory = Path(args.data_dir)
    if not (directory / 'world.sqlite3').exists():
        parser.error('Existing world.sqlite3 with locked inputs is required')
    lock = InstanceLock(directory / 'service.lock')
    store = Store(directory / 'world.sqlite3')
    block = Block.at(args.longitude, args.latitude)
    block.validate_coverage()
    def no_network(*args, **kwargs):
        raise AssertionError('Water derivation must not acquire upstream data')
    pipeline = Pipeline(store, None, 'water-validation', no_network, no_network)
    before = store.get(block.id)
    jobs = Jobs(pipeline)
    token = secrets.token_urlsafe(32)
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler_for(jobs, token))
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    started = time.monotonic()
    report = {'block_id': block.id, 'acceptance': 'failed'}
    try:
        result = pipeline.solve_water(block, args.context)
        solution = result['solution']
        process = subprocess.run([
            args.godot, '--headless', '--path', str(ROOT), '--script',
            'res://tools/verify_world_data_live.gd', '--', '--longitude', str(args.longitude),
            '--latitude', str(args.latitude), '--water-revision', result['revision']],
            env={**os.environ, 'BSC_WORLD_TOKEN': token,
                 'BSC_WORLD_URL': f'http://127.0.0.1:{server.server_port}'}, timeout=120)
        if process.returncode:
            raise RuntimeError(f'Godot water verification failed: {process.returncode}')
        restored = Store(directory / 'world.sqlite3')
        if restored.get(block.id) != before or restored.get_water(result['revision']) != result:
            raise AssertionError('Water derivation changed base snapshot/balance or failed to restore')
        report.update(acceptance='water_inputs_ready' if solution['ready'] else 'water_inputs_blocked',
                      base_revision=before['revision'], water_revision=result['revision'],
                      solved_bodies=len(solution['profiles']), issues=solution['issues'],
                      river_surface_pairs={key: value['axis_ids'] for key, value in
                                           solution.get('river_network', {}).get('pairs', {}).items()},
                      river_boundary_nodes=[node for node in solution.get('river_network', {}).get('nodes', [])
                                            if node['boundary']],
                      river_junctions=[node for node in solution.get('river_network', {}).get('nodes', [])
                                       if node['degree'] > 2],
                      skipped_features=solution['skipped_features'],
                      ready=solution['ready'], playable=False, restart_verified=True,
                      base_snapshot_unchanged=True, steel_remaining=before['steel_remaining'],
                      godot_exit_code=process.returncode)
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        server.shutdown()
        server.server_close()
        thread.join()
        jobs.close()
        lock.close()
        report['seconds'] = round(time.monotonic()-started, 2)
        (directory / 'water-report.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        print(json.dumps(report, indent=2), flush=True)
    if not report['ready']:
        raise SystemExit(2)  # Expected diagnostic refusal is not a successful world-generation acceptance.


if __name__ == '__main__':
    main()
