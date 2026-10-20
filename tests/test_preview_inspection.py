"""Voxel-world inspection must retain evidence and never grant admission."""
import json
import tempfile
import unittest
from copy import deepcopy
from pathlib import Path
from PIL import Image
from tools.export_shanghai_preview import BASE, WATER
from tools.review_preview_inspection import expected_ids, inspect_report, contact_sheets


class PreviewInspectionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / 'report.json'
        self.report = dict(schema_version=4, route_version='shanghai-inspection-v3',
                           backend='godot_voxel', plugin_version='godot_voxel',
                           generator_version='voxel-osm-1m-v1', grid_spacing_m=1,
                           terrain_revision=f"{BASE}|voxel-1m|{'a' * 64}",
                           base_revision=BASE, water_revision=WATER,
                           timeout_seconds=12, stable_seconds=0.75, target_radius_m=16,
                           expected_count=len(expected_ids()), completed_count=len(expected_ids()),
                           running=False, failure='', playable_admission=False, results=[])
        point = dict(ready=True, streamed=True, column_known=True, render_frames_elapsed=4)
        for label in expected_ids():
            Image.new('RGB', (8, 8), 'green').save(self.root / f'{label}.png')
            self.report['results'].append(dict(
                id=label, timed_out=False, local_mesh_ready=True, local_collision_ready=True,
                stable_ready=True, frame_sample_count=120, frame_ms_p95=17,
                screenshot=f'{label}.png', screenshot_error='OK', viewport_size=[8, 8],
                walk_requested=label == 'shore-return', walk_entered=True, on_floor=True,
                visual_review='pending', notes='', target_coverage=dict(
                    ready=True, ground_ready=True, surface_probe_policy='voxel-streaming-v1',
                    ground_points=[deepcopy(point) for _ in range(9)],
                    water=dict(required=label.startswith('water-'), ready=True,
                               mesh_uploaded=True, footprint_contains_target=True))))

    def check(self):
        self.path.write_text(json.dumps(self.report), encoding='utf-8')
        return inspect_report(self.path)

    def test_complete_run_requires_visual_review(self):
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertEqual(len(result['pending_visual_reviews']), len(expected_ids()))
        self.assertFalse(result['playable_admission'])

    def test_focused_route_is_not_full_acceptance(self):
        self.report['route_version'] = 'shanghai-focus-v3'
        ids = expected_ids('shanghai-focus-v3')
        self.report['results'] = [r for r in self.report['results'] if r['id'] in ids]
        self.report.update(expected_count=10, completed_count=10)
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertFalse(result['full_route'])

    def test_invalid_identity_and_incomplete_route_rejected(self):
        for key, value in [('schema_version', 2), ('backend', 'unknown'),
                           ('water_revision', ''), ('terrain_revision', ''), ('grid_spacing_m', 4),
                           ('running', True), ('playable_admission', True)]:
            with self.subTest(key=key):
                old = self.report[key]
                self.report[key] = value
                self.assertFalse(self.check()['automated_checks_passed'])
                self.report[key] = old
        self.report['results'][-1] = self.report['results'][0]
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_missing_region_and_water_mesh_rejected(self):
        coverage = self.report['results'][0]['target_coverage']
        for obj, key in [(coverage['ground_points'][0], 'streamed'),
                         (coverage['ground_points'][0], 'column_known'),
                         (coverage['water'], 'mesh_uploaded'),
                         (coverage['water'], 'footprint_contains_target')]:
            obj[key] = False
            self.assertFalse(self.check()['automated_checks_passed'])
            obj[key] = True
        coverage['ground_points'][0]['render_frames_elapsed'] = 0
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_readiness_timeout_and_landing_rejected(self):
        self.report['results'][0].update(timed_out=True, stable_ready=False)
        self.report['results'][-1]['on_floor'] = False
        result = self.check()
        self.assertTrue(any('deadline' in e for e in result['errors']))
        self.assertTrue(any('landing' in e for e in result['errors']))

    def test_capture_integrity_and_traversal(self):
        (self.root / 'water-01-near.png').write_bytes(b'not png')
        self.assertFalse(self.check()['automated_checks_passed'])
        self.report['results'][0]['screenshot'] = '../outside.png'
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_review_requires_notes(self):
        for row in self.report['results']:
            row['visual_review'] = 'passed'
        self.assertFalse(self.check()['automated_checks_passed'])
        for row in self.report['results']:
            row['notes'] = 'Checked shoreline and island in this view.'
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertEqual(result['pending_visual_reviews'], [])
        self.assertFalse(result['playable_admission'])

    def test_contact_sheets_keep_evidence(self):
        self.check()
        original = (self.root / 'water-01-near.png').read_bytes()
        self.assertEqual(len(contact_sheets(self.path)), -(-len(expected_ids()) // 12))
        self.assertEqual((self.root / 'water-01-near.png').read_bytes(), original)
