"""Validate a Shanghai inspection report without promoting it to gameplay acceptance."""
import argparse
import json
from pathlib import Path

from PIL import Image, ImageDraw

from tools.export_shanghai_preview import BASE, WATER


def expected_ids(route='shanghai-inspection-v1'):
    if route == 'shanghai-focus-v2':
        return [f'water-{index:02d}-{view}' for index in (8, 14, 15, 22, 25)
                for view in ('near', 'far')]
    return [f'water-{index:02d}-{view}' for index in range(1, 37)
            for view in ('near', 'far')] + [f'corner-{i:02d}' for i in range(1, 5)] + ['shore-return']


def visible_mesh(point, maximum_lod):
    return point.get('ready') is True and any(
        isinstance(state.get('lod'), int) and 0 <= state['lod'] <= maximum_lod
        and all(state.get(key) is True for key in ('loaded', 'meshed', 'visual_active', 'visible'))
        for state in point.get('lod_states', []))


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
        views.append({
            'id': row['id'], 'samples': len(timeline),
            'first_observed_full_neighborhood_seconds': min(full) if full else None,
            'final_neighborhood_ready_count': final['ready_count'],
            'neighborhood_sample_count': final['sample_count'],
            'peak_tasks': {key: max(sample['streaming']['engine']['tasks'].get(key, 0)
                                    for sample in timeline)
                           for key in ('generation', 'meshing', 'main_thread', 'streaming')},
            'peak_blocked_lods': {key: max(sample['streaming'][key].get('blocked_lods', 0)
                                          for sample in timeline) for key in ('solid', 'water')},
            'max_diagnostic_usec': max(sample['diagnostic_usec'] for sample in timeline),
        })
    return {'diagnostic_only': True, 'views_with_samples': len(views), 'views': views}


def inspect_report(path: Path) -> dict:
    report = json.loads(path.read_text(encoding='utf-8'))
    errors = []
    version = report.get('schema_version')
    route = report.get('route_version')
    if (version, route) not in ((1, 'shanghai-inspection-v1'), (2, 'shanghai-inspection-v2'),
                               (2, 'shanghai-focus-v2')):
        errors.append('Unsupported inspection schema or route')
    if version == 2 and (report.get('timeout_seconds') != 30 or report.get('stable_seconds') != 0.75
                         or report.get('target_radius_m') != 16):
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
        if version == 2:
            coverage = row.get('target_coverage', {})
            ground = coverage.get('ground_points', [])
            maximum_lod = 3 if label.endswith('-far') else 1
            if (coverage.get('ready') is not True or coverage.get('ground_ready') is not True
                    or coverage.get('maximum_lod') != maximum_lod
                    or len(ground) != 9 or not all(visible_mesh(point, maximum_lod) for point in ground)):
                errors.append(f'{label}: target ground coverage not ready')
            water = coverage.get('water', {})
            require_water = label.startswith('water-')
            if water.get('required') is not require_water or (require_water and not visible_mesh(water, maximum_lod)):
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
            'full_route': route in ('shanghai-inspection-v1', 'shanghai-inspection-v2'),
            'target_checks_available': version == 2,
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
