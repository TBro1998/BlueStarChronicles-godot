"""Validate a Shanghai inspection report without promoting it to gameplay acceptance."""
import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw

from tools.export_shanghai_preview import BASE, WATER, ROOT


def expected_ids(route='shanghai-inspection-v3', probes=None):
    """The full route is sized by the exported manifest, as the Godot runner computes it.

    v3 routes are the voxel preview: the same probe set, with near/far views that fit inside
    the 1 m voxel streaming radius. The v2 ids are kept so an archived Terrain3D report still
    parses, but only v3 is produced now.
    """
    if route == 'shanghai-focus-v3':
        return [f'water-{index:02d}-{view}' for index in (8, 14, 15, 22, 25)
                for view in ('near', 'far')]
    if route == 'shanghai-focus-v2':
        return [f'water-{index:02d}-{view}' for index in (8, 14, 15, 22, 25)
                for view in ('near', 'far')]
    if probes is None:
        manifest = json.loads((ROOT / 'data/shanghai_preview/manifest.json').read_text(encoding='utf-8'))
        probes = len(manifest['water_probes'])
    return [f'water-{index:02d}-{view}' for index in range(1, probes + 1)
            for view in ('near', 'far')] + [f'corner-{i:02d}' for i in range(1, 5)] + ['shore-return']


def visible_mesh(point):
    """A point counts as visible only when its world exists and its column is known.

    The voxel policy splits this into `streamed` (inside the radius) and `column_known`
    (a block top was actually read). Both are required: the earlier heightfield policy's
    single `region_loaded` flag hid exactly the case this route is meant to catch.
    """
    return (point.get('ready') is True and point.get('streamed') is True
            and point.get('column_known') is True
            and point.get('render_frames_elapsed', 0) > 2)


def summarize_diagnostics(rows: list) -> dict:
    """Summarize sampled observations, not exact completion times or acceptance."""
    views = []
    for row in rows:
        timeline = row.get('diagnostic_timeline', [])
        if not timeline:
            continue
        full = [sample['seconds'] for sample in timeline
                if sample['neighborhood']['sample_count'] > 0
                and sample['neighborhood']['ready_count'] == sample['neighborhood']['sample_count']]
        final = timeline[-1]['neighborhood']
        # The heightfield backend counted Terrain3D regions; the voxel backend counts mesh
        # blocks. Report whichever the run recorded rather than assuming one, so an archived
        # heightfield report and a current voxel report both summarize.
        streaming = [sample.get('streaming', {}) for sample in timeline]
        views.append({
            'id': row['id'], 'samples': len(timeline),
            'first_observed_full_neighborhood_seconds': min(full) if full else None,
            'final_neighborhood_ready_count': final['ready_count'],
            'neighborhood_sample_count': final['sample_count'],
            'peak_regions': max((s.get('regions', 0) for s in streaming), default=0),
            'peak_mesh_blocks': max((s.get('mesh_blocks', 0) for s in streaming), default=0),
            'peak_data_blocks': max((s.get('data_blocks', 0) for s in streaming), default=0),
            'max_diagnostic_usec': max(sample['diagnostic_usec'] for sample in timeline),
        })
    return {'diagnostic_only': True, 'views_with_samples': len(views), 'views': views}


def inspect_report(path: Path) -> dict:
    report = json.loads(path.read_text(encoding='utf-8'))
    errors = []
    version = report.get('schema_version')
    route = report.get('route_version')
    if version not in (3, 4) or route not in ('shanghai-inspection-v2', 'shanghai-focus-v2',
                                              'shanghai-inspection-v3', 'shanghai-focus-v3'):
        errors.append('Unsupported inspection schema or route')
    # v3/v2 reports came from the Terrain3D heightfield; v4 reports from the 1 m voxel world.
    # Both identities are accepted so an archived run stays readable, but a v4 report has to
    # name a voxel generator and metre spacing, and a v3 report has to name the heightfield.
    #
    # Every voxel generator version is accepted on purpose: the version names *which* voxel
    # world produced the screenshots, and an earlier one is still an honest record of the run
    # that made it. What must not be accepted is a v4 report that names no voxel generator at
    # all, or one written at a different grid spacing. Adding a version here is deliberate;
    # silently accepting an unknown string is not.
    if version == 4:
        if (report.get('backend') != 'godot_voxel'
                or report.get('generator_version') not in ('voxel-osm-1m-v1', 'voxel-osm-1m-v2', 'voxel-osm-sdf-v1', 'voxel-osm-sdf-v2', 'voxel-osm-sdf-v3', 'voxel-osm-sdf-v4', 'voxel-osm-sdf-v5')
                or report.get('grid_spacing_m') != 1
                or len(report.get('terrain_revision', '')) != 64 + len('|voxel-1m|') + 64):
            errors.append('Voxel generation identity missing or unsupported')
    elif (report.get('backend') != 'Terrain3D' or report.get('plugin_version') != '1.0.2'
            or report.get('generator_version') != 'terrain-heightfield-v1'
            or report.get('grid_spacing_m') != 4
            or len(report.get('terrain_revision', '')) != 64):
        errors.append('Terrain3D generation identity missing or unsupported')
    # The deadline is part of the policy, and the policy changed with the backend: a voxel view
    # either streams in a few seconds or does not stream, so its deadline is 12 s rather than the
    # heightfield's 30 s. Accepting either for either backend would let a run claim a readiness
    # budget it never had, so the expected value is keyed on the schema version.
    expected_timeout = {3: 30.0, 4: 12.0}.get(version)
    if (expected_timeout is None or report.get('timeout_seconds') != expected_timeout
            or report.get('stable_seconds') != 0.75 or report.get('target_radius_m') != 16):
        errors.append('Unexpected readiness policy')
    if report.get('base_revision') != BASE or report.get('water_revision') != WATER:
        errors.append('Pinned revisions do not match')
    rows = report.get('results', [])
    if [row.get('id') for row in rows] != expected_ids(route):
        errors.append('Route is incomplete, duplicated, or out of order')
    if report.get('completed_count') != len(rows) or report.get('expected_count') != len(expected_ids(route)):
        errors.append('Invalid checkpoint counts')
    if report.get('running') is not False or report.get('failure'):
        errors.append('Run is still active, interrupted, or failed')
    if report.get('playable_admission') is not False:
        errors.append('Inspection must not grant gameplay admission')
    pending = []
    for row in rows:
        label = row.get('id', '<missing>')
        if row.get('timed_out') is not False:
            errors.append(f'{label}: readiness deadline exceeded')
        if row.get('local_mesh_ready') is not True or row.get('local_collision_ready') is not True:
            errors.append(f'{label}: local mesh/collision readiness failed')
        if version in (3, 4):
            coverage = row.get('target_coverage', {})
            ground = coverage.get('ground_points', [])
            policy = 'voxel-streaming-v1' if version == 4 else 'terrain3d-regions-v1'
            if (coverage.get('ready') is not True or coverage.get('ground_ready') is not True
                    or coverage.get('surface_probe_policy') != policy
                    or len(ground) != 9 or not all(visible_mesh(point) for point in ground)):
                errors.append(f'{label}: target ground coverage not ready')
            water = coverage.get('water', {})
            require_water = label.startswith('water-')
            if water.get('required') is not require_water or (require_water and not all(water.get(key) is True for key in ('ready', 'mesh_uploaded', 'footprint_contains_target'))):
                errors.append(f'{label}: target water mesh not visible')
            if row.get('stable_ready') is not True:
                errors.append(f'{label}: readiness did not stabilize')
        if row.get('frame_sample_count', 0) <= 0 or row.get('frame_ms_p95', -1) < 0:
            errors.append(f'{label}: missing frame samples')
        image = row.get('screenshot', '')
        if not image or Path(image).name != image or not image.endswith('.png'):
            errors.append(f'{label}: invalid screenshot path')
        elif not (path.parent / image).is_file() or (path.parent / image).stat().st_size == 0:
            errors.append(f'{label}: screenshot missing or empty')
        else:
            try:
                with Image.open(path.parent / image) as capture:
                    if capture.format != 'PNG' or list(capture.size) != row.get('viewport_size'):
                        errors.append(f'{label}: screenshot format or dimensions do not match')
                    capture.verify()
            except (OSError, ValueError) as exc:
                errors.append(f'{label}: corrupt screenshot: {exc}')
        if row.get('screenshot_error') != 'OK':
            errors.append(f'{label}: screenshot capture failed')
        if label == 'shore-return' and not all(row.get(key) is True for key in ('walk_requested', 'walk_entered', 'on_floor')):
            errors.append(f'{label}: physics landing failed')
        review = row.get('visual_review')
        if review == 'failed':
            errors.append(f'{label}: visual review failed: {row.get("notes", "")}')
        elif review != 'passed':
            pending.append(label)
        elif not row.get('notes', '').strip():
            errors.append(f'{label}: passed visual review requires evidence notes')
    return {'automated_checks_passed': not errors, 'errors': errors,
            'pending_visual_reviews': pending, 'completed_count': len(rows),
            # A focused route is a subset of the full one and never counts as full acceptance.
            # Both route families are named here so the v3 voxel route reports the same thing
            # the v2 heightfield route did.
            'full_route': route in ('shanghai-inspection-v2', 'shanghai-inspection-v3'),
            'target_checks_available': version in (3, 4),
            'streaming_diagnostics': summarize_diagnostics(rows),
            'playable_admission': False}


def contact_sheets(path: Path) -> list[Path]:
    """Build labeled thumbnails; originals remain the evidence for detailed review."""
    report = json.loads(path.read_text(encoding='utf-8'))
    rows = report['results']
    outputs = []
    for offset in range(0, len(rows), 12):
        sheet = Image.new('RGB', (960, 6 * 294), '#202020')
        draw = ImageDraw.Draw(sheet)
        for index, row in enumerate(rows[offset:offset + 12]):
            x, y = (index % 2) * 480, (index // 2) * 294
            draw.text((x + 8, y + 5), row['id'], fill='white')
            name = row.get('screenshot', '')
            if name and Path(name).name == name:
                with Image.open(path.parent / name) as image:
                    image.thumbnail((480, 270))
                    sheet.paste(image, (x, y + 24))
        output = path.parent / f'contact-{offset // 12 + 1:02d}.jpg'
        sheet.save(output, quality=90)
        outputs.append(output)
    return outputs


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('report', type=Path)
    parser.add_argument('--contact-sheets', action='store_true')
    args = parser.parse_args()
    try:
        result = inspect_report(args.report)
        if args.contact_sheets:
            result['contact_sheets'] = [str(path) for path in contact_sheets(args.report)]
    except (OSError, ValueError, TypeError, AttributeError, KeyError) as exc:
        print(json.dumps({'automated_checks_passed': False, 'errors': [str(exc)]}))
        return 1
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 1 if result['errors'] else 2 if result['pending_visual_reviews'] else 0


if __name__ == '__main__':
    raise SystemExit(main())
