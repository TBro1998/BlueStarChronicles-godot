"""Authority outage has two independent bounded fail-closed deadlines."""
import json
import unittest
from tools.verify_network_lifecycle import authority_shutdown_reason


class AuthorityShutdownTests(unittest.TestCase):
    def log(self, reason):
        return 'NETWORK_TRACE ' + json.dumps({'event': 'failure', 'reason': reason}) + '\nERROR: BLOCK_FAIL ' + reason + '\n'

    def test_lease_expiry_and_earlier_durability_expiry_are_valid(self):
        for reason in ['Admission lease lost: confirmation deadline exceeded',
                       'Checkpoint durability deadline exceeded']:
            with self.subTest(reason=reason):
                self.assertEqual(authority_shutdown_reason(1, self.log(reason), 14.2), reason)

    def test_unrelated_error_or_missing_failure_evidence_is_not_accepted(self):
        reason = 'Checkpoint durability deadline exceeded'
        for text in ['', 'NETWORK_TRACE {\n', self.log('Baseline barrier timed out; fail closed'),
                     self.log(reason) + 'SCRIPT ERROR: Invalid access\n',
                     self.log(reason) + 'ERROR: Another failure\n',
                     'ERROR: BLOCK_FAIL ' + reason + '\n',
                     self.log(reason).replace('"reason": "Checkpoint', '"reason": "Wrong checkpoint'),
                     self.log(reason) + 'ERROR: BLOCK_FAIL ' + reason + '\n']:
            with self.subTest(text=text):
                with self.assertRaises(RuntimeError):
                    authority_shutdown_reason(1, text, 14)

    def test_exit_status_and_twenty_second_bound_remain_enforced(self):
        text = self.log('Checkpoint durability deadline exceeded')
        for code, seconds in [(0, 14), (None, 14), (1, 20.1), (1, -1)]:
            with self.subTest(code=code, seconds=seconds):
                with self.assertRaises(RuntimeError):
                    authority_shutdown_reason(code, text, seconds)


if __name__ == '__main__':
    unittest.main()
