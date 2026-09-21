import unittest
from tools.summarize_resident_endurance import memory_bytes, memory_summary


class EnduranceReportTests(unittest.TestCase):
    def test_docker_memory_units(self):
        self.assertEqual(memory_bytes('277.5MiB / 31.34GiB'), int(277.5 * 1024 ** 2))
        self.assertEqual(memory_bytes('1GiB / 2GiB'), 1024 ** 3)
        self.assertEqual(memory_bytes('10KiB / 2GiB'), 10240)
        self.assertEqual(memory_bytes('0B / 2GiB'), 0)
        with self.assertRaises(ValueError): memory_bytes('unavailable')

    def test_summary_does_not_hide_peak_or_claim_leak_freedom(self):
        self.assertEqual(memory_summary([2, 10, 4]), {'first': 2, 'last': 4, 'min': 2, 'max': 10,
                                                        'first_10_median': 4, 'last_10_median': 4})
