"""Inspection completion must not hide missing evidence or failed readiness."""
import json
from copy import deepcopy
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from PIL import Image

from tools.export_shanghai_preview import BASE, WATER
from tools.review_preview_inspection import contact_sheets, expected_ids, inspect_report, main, summarize_diagnostics


class PreviewInspectionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.path = self.root / 'report.json'
        self.report = {'schema_version': 1, 'route_version': 'shanghai-inspection-v1',
                       'base_revision': BASE, 'water_revision': WATER,
                       'expected_count': 77, 'completed_count': 77,
                       'running': False, 'failure': '', 'playable_admission': False,
                       'results': []}
        for label in expected_ids():
            Image.new('RGB', (8, 8), 'green').save(self.root / f'{label}.png')
            self.report['results'].append({
                'id': label, 'timed_out': False, 'local_mesh_ready': True,
                'local_collision_ready': True, 'frame_sample_count': 120,
                'frame_ms_p95': 17, 'screenshot': f'{label}.png', 'screenshot_error': 'OK',
                'walk_requested': label == 'shore-return', 'walk_entered': True,
                'on_floor': True, 'visual_review': 'pending', 'notes': '', 'viewport_size': [8, 8]})

    def check(self):
        self.path.write_text(json.dumps(self.report), encoding='utf-8')
        return inspect_report(self.path)

    def use_v2(self, focused=False):
        route = 'shanghai-focus-v2' if focused else 'shanghai-inspection-v2'
        self.report.update(schema_version=2, route_version=route, timeout_seconds=30,
                           stable_seconds=0.75, target_radius_m=16)
        ids = expected_ids(route)
        self.report['results'] = [row for row in self.report['results'] if row['id'] in ids]
        self.report.update(expected_count=len(ids), completed_count=len(ids))
        point = {'ready': True, 'lod_states': [{'lod': 1, 'loaded': True, 'meshed': True,
                                              'visual_active': True, 'visible': True}]}
        for row in self.report['results']:
            water = deepcopy(point)
            water['required'] = row['id'].startswith('water-')
            row.update(stable_ready=True, target_coverage={
                'ready': True, 'ground_ready': True, 'maximum_lod': 3 if row['id'].endswith('-far') else 1,
                'ground_points': [deepcopy(point) for _ in range(9)],
                'water': water})

    def test_legacy_report_has_no_fabricated_diagnostics(self):
        self.assertEqual(self.check()['streaming_diagnostics']['views_with_samples'], 0)

    def test_diagnostic_gaps_do_not_change_existing_acceptance(self):
        self.use_v2()
        samples = []
        for seconds, ready, tasks in [(0.1, 4, 20), (3.1, 81, 10), (5.2, 80, 0)]:
            samples.append({'seconds': seconds, 'diagnostic_usec': 1200,
                            'neighborhood': {'sample_count': 81, 'ready_count': ready},
                            'streaming': {'engine': {'tasks': {'meshing': tasks}},
                                          'solid': {'blocked_lods': 7}, 'water': {}}})
        self.report['results'][0]['diagnostic_timeline'] = samples
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        view = result['streaming_diagnostics']['views'][0]
        self.assertEqual(view['first_observed_full_neighborhood_seconds'], 3.1)
        self.assertEqual(view['final_neighborhood_ready_count'], 80)
        self.assertEqual(view['peak_tasks']['meshing'], 20)
        self.assertEqual(view['peak_blocked_lods']['solid'], 7)
        self.assertEqual(view['max_diagnostic_usec'], 1200)
        samples[1]['neighborhood']['ready_count'] = 80
        self.assertIsNone(summarize_diagnostics(self.report['results'])['views'][0]
                          ['first_observed_full_neighborhood_seconds'])

    def test_v2_focus_is_not_full_acceptance(self):
        self.use_v2(focused=True)
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertTrue(result['target_checks_available'])
        self.assertFalse(result['full_route'])
        self.assertEqual(result['completed_count'], 10)

    def test_v2_missing_target_cannot_hide_behind_local_readiness(self):
        self.use_v2()
        del self.report['results'][0]['target_coverage']
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_v2_hidden_and_empty_water_blocks_fail(self):
        self.use_v2()
        state = self.report['results'][0]['target_coverage']['water']['lod_states'][0]
        state['visual_active'] = False
        self.assertFalse(self.check()['automated_checks_passed'])
        state['visual_active'] = True
        state['meshed'] = False
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_v2_coarse_parent_does_not_satisfy_near_view(self):
        self.use_v2()
        self.report['results'][0]['target_coverage']['water']['lod_states'][0]['lod'] = 5
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_v2_ground_coverage_and_stability_are_required(self):
        self.use_v2()
        self.assertTrue(self.check()['automated_checks_passed'])
        self.report['results'][0]['target_coverage']['ground_points'].pop()
        self.assertFalse(self.check()['automated_checks_passed'])
        self.use_v2()
        self.report['results'][0]['stable_ready'] = False
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_v1_is_explicitly_legacy_without_target_checks(self):
        self.assertFalse(self.check()['target_checks_available'])

    def test_complete_automatic_run_still_requires_visual_review(self):
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertEqual(len(result['pending_visual_reviews']), 77)
        self.assertFalse(result['playable_admission'])

    def test_incomplete_and_duplicate_routes_fail(self):
        self.report['results'][-1] = self.report['results'][0]
        self.assertFalse(self.check()['automated_checks_passed'])
        self.report['results'].pop()
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_active_or_failed_run_fails(self):
        self.report['running'] = True
        self.assertFalse(self.check()['automated_checks_passed'])
        self.report['running'] = False
        self.report['failure'] = 'Interrupted'
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_wrong_revision_fails(self):
        self.report['water_revision'] = 'unlocked'
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_missing_capture_and_timeout_fail(self):
        (self.root / 'water-01-near.png').unlink()
        self.report['results'][1]['timed_out'] = True
        result = self.check()
        self.assertTrue(any('screenshot missing' in error for error in result['errors']))
        self.assertTrue(any('deadline exceeded' in error for error in result['errors']))

    def test_late_stability_is_not_reported_as_missing_local_mesh(self):
        self.use_v2()
        row = self.report['results'][0]
        row.update(timed_out=True, stable_ready=False)
        errors = self.check()['errors']
        self.assertTrue(any('deadline exceeded' in error for error in errors))
        self.assertTrue(any('did not stabilize' in error for error in errors))
        self.assertFalse(any('local mesh/collision' in error for error in errors))

    def test_failed_landing_fails(self):
        self.report['results'][-1]['on_floor'] = False
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_visual_pass_requires_notes_and_never_grants_admission(self):
        for row in self.report['results']:
            row['visual_review'] = 'passed'
        self.assertFalse(self.check()['automated_checks_passed'])
        for row in self.report['results']:
            row['notes'] = 'Reviewed shoreline and surface in captured view only.'
        result = self.check()
        self.assertTrue(result['automated_checks_passed'])
        self.assertEqual(result['pending_visual_reviews'], [])
        self.assertFalse(result['playable_admission'])

    def test_cli_distinguishes_pending_and_failure(self):
        self.check()
        with patch('sys.argv', ['review', str(self.path)]), redirect_stdout(StringIO()):
            self.assertEqual(main(), 2)
        self.report['running'] = True
        self.check()
        with patch('sys.argv', ['review', str(self.path)]), redirect_stdout(StringIO()):
            self.assertEqual(main(), 1)

    def test_incomplete_diagnostic_sample_returns_failure(self):
        self.report['results'][0]['diagnostic_timeline'] = [{'seconds': 0}]
        self.path.write_text(json.dumps(self.report), encoding='utf-8')
        with patch('sys.argv', ['review', str(self.path)]), redirect_stdout(StringIO()):
            self.assertEqual(main(), 1)

    def test_malformed_report_returns_failure(self):
        self.path.write_text('{', encoding='utf-8')
        with patch('sys.argv', ['review', str(self.path)]), redirect_stdout(StringIO()):
            self.assertEqual(main(), 1)

    def test_contact_sheets_keep_original_evidence(self):
        self.check()
        original = (self.root / 'water-01-near.png').read_bytes()
        sheets = contact_sheets(self.path)
        self.assertEqual(len(sheets), 7)
        with Image.open(sheets[0]) as sheet:
            self.assertEqual(sheet.size, (960, 1764))
        self.assertEqual((self.root / 'water-01-near.png').read_bytes(), original)

    def test_corrupt_capture_is_rejected(self):
        (self.root / 'water-01-near.png').write_bytes(b'not a PNG')
        self.assertFalse(self.check()['automated_checks_passed'])

    def test_capture_traversal_is_rejected(self):
        self.report['results'][0]['screenshot'] = '../evidence.png'
        self.assertFalse(self.check()['automated_checks_passed'])
