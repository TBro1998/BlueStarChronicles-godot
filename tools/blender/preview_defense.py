"""Render both inspection faces of a saved defence asset, in background only.

blender --background --factory-startup --python tools/blender/preview_defense.py -- --asset bunker
Reuses the build script's studio preview so the saved .blend stays render-ready and
the checked-in PNGs are reproducible without hand-placing lights or a camera.
"""
import argparse
import sys
from pathlib import Path

import bpy

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_defense  # noqa: E402  (same directory, background-only usage)

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--asset', required=True, choices=build_defense.ASSETS)
parser.add_argument('--resolution', type=int, default=480)
args = parser.parse_args(sys.argv[sys.argv.index('--')+1:] if '--' in sys.argv else [])
if not bpy.app.background:
    raise RuntimeError('Background Blender required')
bpy.ops.wm.open_mainfile(filepath=str(ROOT/'art/blender/defense'/(args.asset+'.blend')))
mesh = bpy.data.objects[args.asset+'_mesh']
previews = ROOT/'art/previews/defense'
for face in ['back', 'front']:
    suffix = '' if face == 'back' else '_front'
    build_defense.render_preview(args.asset, mesh, previews/(args.asset+suffix+'.png'),
                                 args.resolution, face)
    print('BSC_PREVIEW', args.asset, face, flush=True)
