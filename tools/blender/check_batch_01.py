"""Validate generated GLBs and assemble a contact sheet (optional Pillow).

python tools/blender/check_batch_01.py [--contact-sheet]
No Blender or third-party model libraries needed for structural checks.
"""
import argparse
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--contact-sheet', action='store_true')
    args = parser.parse_args()
    manifest = json.loads((ROOT / 'assets/art/batch_01/manifest.json').read_text('utf-8'))
    assert len(manifest['assets']) == 33
    triangles = size = clips = 0
    for name, entry in manifest['assets'].items():
        raw = (ROOT / entry['glb'].removeprefix('res://')).read_bytes()
        magic, version, length = struct.unpack_from('<4sII', raw)
        assert (magic, version, length) == (b'glTF', 2, len(raw)), name
        n, chunk_type = struct.unpack_from('<II', raw, 12)
        assert chunk_type == 0x4E4F534A
        gltf = json.loads(raw[20:20+n])
        assert len(raw) == entry['glb_bytes'], name
        assert len(gltf['meshes']) == 1, name
        assert {a['name'] for a in gltf.get('animations', [])} == {a['name'] for a in entry['animations']}, name
        assert bool(gltf.get('skins')) == bool(entry['bones']), name
        assert all(not buffer.get('uri') for buffer in gltf['buffers']), name + ' must be self-contained'
        for key in ('source', 'preview'):
            assert (ROOT / entry[key]).is_file(), entry[key]
        triangles += entry['triangles']; size += len(raw); clips += len(entry['animations'])
    report = {'assets': len(manifest['assets']), 'triangles': triangles,
              'glb_bytes': size, 'animation_clips': clips, 'structural_checks': 'passed'}
    (ROOT / 'art/previews/batch_01/structural_checks.json').write_text(json.dumps(report, indent=2)+'\n')
    if args.contact_sheet:
        from PIL import Image, ImageDraw
        canvas = Image.new('RGB', (7*240, 5*265), '#202d37')
        draw = ImageDraw.Draw(canvas)
        for i, (name, entry) in enumerate(manifest['assets'].items()):
            image = Image.open(ROOT / entry['preview']).convert('RGBA')
            image.thumbnail((235,235))
            x,y=(i%7)*240,(i//7)*265
            canvas.paste(image,(x,y),image)
            draw.text((x+10,y+242),name,fill='#dfebea')
        canvas.save(ROOT / 'art/previews/batch_01/contact_sheet.png')
    print(json.dumps(report))


if __name__ == '__main__': main()
