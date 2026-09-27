"""Regression for delayed Windows DPI resizing during development smoke input."""
import unittest
from tools.verify_development_upgrade_ui import scaled_pointer_args


class DevelopmentInputTests(unittest.TestCase):
    def test_delayed_resize_scales_pointer_without_changing_text_or_keys(self):
        args = ('--click', 732, 341, '--text', '121.225', '--key', 51, '--wheel', -2)
        result = scaled_pointer_args(args, (737, 491), {'width': 922, 'height': 614})
        self.assertEqual(result, ['--click', 585, 273, '--text', '121.225', '--key', 51, '--wheel', -2])
        self.assertEqual(args[1:3], (732, 341))

    def test_unchanged_window_preserves_input(self):
        args = ['--move', 500, 450, '--key', 51]
        self.assertEqual(scaled_pointer_args(args, (922, 614), {'width': 922, 'height': 614}), args)

    def test_minimized_window_rejects_input(self):
        with self.assertRaises(ValueError):
            scaled_pointer_args(['--click', 10, 10], (0, 0), {'width': 922, 'height': 614})
