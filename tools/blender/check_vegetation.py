"""Validate self-contained GLBs against the vegetation manifest; optional Pillow sheet."""
import argparse
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--contact-sheet', action='store_true')
    args = parser.parse_args()
    manifest = json.loads((ROOT / 'assets/art/vegetation/manifest.json').read_text('utf-8'))
    total_triangles = total_bytes = 0
    for name, entry in manifest['assets'].items():
        path = ROOT / entry['glb'].removeprefix('res://')
        data = path.read_bytes()
        magic, version, size = struct.unpack_from('<4sII', data)
        assert (magic, version, size) == (b'glTF', 2, len(data)), name
        length, chunk = struct.unpack_from('<II', data, 12)
        assert chunk == 0x4E4F534A
        gltf = json.loads(data[20:20+length])
        assert all('uri' not in b for b in gltf['buffers']), name
        assert not gltf.get('images'), name
        assert (ROOT / entry['source']).is_file(), name
        assert len(gltf['meshes']) == len(entry['parts']), name
        triangles = 0
        for mesh in gltf['meshes']:
            assert len(mesh['primitives']) == 1, name
            primitive = mesh['primitives'][0]
            assert 'COLOR_0' in primitive['attributes'], name
            triangles += gltf['accessors'][primitive['indices']]['count'] // 3
        assert triangles == sum(p['triangles'] for p in entry['parts'].values()), name
        assert len(data) == entry['glb_bytes'], name
        total_triangles += triangles
        total_bytes += len(data)
        print(f'{name}: {triangles} triangles, {len(data)} bytes')
    print(f'VEGETATION_GLB_OK {len(manifest["assets"])} assets; {total_triangles} triangles; {total_bytes} bytes')
    if args.contact_sheet:
        from PIL import Image, ImageDraw
        folder = ROOT / 'art/previews/vegetation'
        sheet = Image.new('RGB', (1440, 960), '#202d33')
        draw = ImageDraw.Draw(sheet)
        for i, name in enumerate(['wheat', 'maize', 'oak', 'pine', 'dead_tree', 'stump']):
            image = Image.open(folder / (name + '.png')).convert('RGBA')
            image.thumbnail((460, 425))
            x, y = (i % 3) * 480, (i // 3) * 480
            sheet.paste(image, (x + (480-image.width)//2, y+8), image)
            draw.text((x+24, y+444), name, fill='white', font_size=24)
        sheet.save(folder / 'contact_sheet.png')


if __name__ == '__main__':
    main()
