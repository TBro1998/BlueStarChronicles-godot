import unittest
from unittest.mock import Mock, patch
from tools.capacity_identity import isolated_identity


class CapacityIdentityTests(unittest.TestCase):
    @patch('tools.capacity_identity.port', return_value=19876)
    @patch('tools.capacity_identity.urllib.request.urlopen')
    @patch('tools.capacity_identity.subprocess.run')
    def test_identity_is_private_and_always_cleaned(self, run, urlopen, _port):
        run.return_value.returncode = 0
        docker = Mock(return_value='ok')
        with self.assertRaisesRegex(RuntimeError, 'case failure'):
            with isolated_identity(docker) as identity:
                self.assertEqual(identity['port'], 19876)
                self.assertTrue(identity['network'].startswith('bsc-capacity-identity-'))
                raise RuntimeError('case failure')
        calls = [call.args for call in docker.call_args_list]
        nakama = next(call for call in calls if call[0] == 'create' and 'heroiclabs/nakama:3.41.0' in call)
        self.assertIn('127.0.0.1:19876:7350', nakama)
        database = next(call for call in calls if call[0] == 'create' and 'postgres:18.6-alpine' in call)
        self.assertIn('--tmpfs', database)
        removed = [call.args[0] for call in run.call_args_list if call.args[0][:3] == ['docker', 'rm', '-f']]
        self.assertEqual(len(removed), 2)
        self.assertTrue(all(command[-1].startswith(identity['network']) for command in removed))
        self.assertEqual(run.call_args_list[-1].args[0], ['docker', 'network', 'rm', identity['network']])

    @patch('tools.capacity_identity.subprocess.run')
    def test_partial_startup_only_cleans_owned_resources(self, run):
        def docker(*args):
            if args[0] == 'create': raise RuntimeError('create failed')
            return 'ok'
        with self.assertRaisesRegex(RuntimeError, 'create failed'):
            with isolated_identity(docker): pass
        self.assertEqual(len(run.call_args_list), 1)
        self.assertEqual(run.call_args.args[0][:3], ['docker', 'network', 'rm'])


if __name__ == '__main__': unittest.main()
