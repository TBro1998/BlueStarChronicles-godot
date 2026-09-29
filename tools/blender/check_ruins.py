"""Validate self-contained ruin GLBs against the ruin manifest; optional Pillow sheet."""
import argparse
import json
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NAMES = ['ruin_chunks', 'ruin_slab', 'ruin_wall', 'ruin_beams', 'ruin_overgrowth', 'ruin_scrap']
# Scatter pieces draw hundreds of times per rubble chunk out to 250m: keep each piece tiny.
TRIANGLE_BUDGET = 400


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--contact-sheet', action='store_true')
    args = parser.parse_args()
    manifest = json.loads((ROOT / 'assets/art/ruins/manifest.json').read_text('utf-8'))
    assert sorted(manifest['assets']) == sorted(NAMES), sorted(manifest['assets'])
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
        assert len(gltf['meshes']) == 1 == len(entry['parts']), name
        primitive = gltf['meshes'][0]['primitives']
        assert len(primitive) == 1 and 'COLOR_0' in primitive[0]['attributes'], name
        triangles = gltf['accessors'][primitive[0]['indices']]['count'] // 3
        assert triangles == entry['parts']['ruin']['triangles'] <= TRIANGLE_BUDGET, name
        assert len(data) == entry['glb_bytes'], name
        # Ground origin: nothing below the terrain datum, footprint centred on the OSM point.
        low, high = entry['bounds_blender']['min'], entry['bounds_blender']['max']
        assert low[2] >= 0 and abs(low[0] + high[0]) < 2 and abs(low[1] + high[1]) < 2, name
        total_triangles += triangles
        total_bytes += len(data)
        print(f'{name}: {triangles} triangles, {len(data)} bytes')
    print(f'RUIN_GLB_OK {len(manifest["assets"])} assets; {total_triangles} triangles; {total_bytes} bytes')
    if args.contact_sheet:
        from PIL import Image, ImageDraw
        folder = ROOT / 'art/previews/ruins'
        sheet = Image.new('RGB', (960, 1440), '#202d33')
        draw = ImageDraw.Draw(sheet)
        for i, name in enumerate(NAMES):
            image = Image.open(folder / (name + '.png')).convert('RGBA')
            image.thumbnail((460, 430))
            x, y = (i % 2) * 480, (i // 2) * 480
            sheet.paste(image, (x + (480-image.width)//2, y+6), image)
            draw.text((x+24, y+444), name, fill='white', font_size=24)
        sheet.save(folder / 'contact_sheet.png')


if __name__ == '__main__':
    main()
