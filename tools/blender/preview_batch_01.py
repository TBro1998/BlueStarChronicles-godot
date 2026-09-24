"""Render an existing batch asset at an animation frame, in background only."""
import argparse
import sys
from pathlib import Path
import bpy
p=argparse.ArgumentParser()
p.add_argument('--asset',required=True)
p.add_argument('--clip',required=True)
p.add_argument('--frame',type=int,default=12)
a=p.parse_args(sys.argv[sys.argv.index('--')+1:])
if not bpy.app.background: raise RuntimeError('Background Blender required')
root=Path(__file__).resolve().parents[2]
bpy.ops.wm.open_mainfile(filepath=str(root/'art/blender/batch_01'/f'{a.asset}.blend'))
rig=bpy.data.objects['Rig']
rig.animation_data.action=bpy.data.actions[a.clip]
bpy.context.scene.frame_set(a.frame)
bpy.context.scene.render.filepath=str(root/'art/previews/batch_01'/f'{a.asset}_{a.clip}.png')
bpy.ops.render.render(write_still=True)
