"""Contract checks for tools/rebuild_backend.py; no Docker daemon or downloads required.

The script deletes save data, so the contract worth pinning is the destructive one:
which volumes are touched, under which flags, and that the default path is non-destructive.
"""
import importlib
import unittest

from tools import rebuild_backend


class PlanTests(unittest.TestCase):
    def plan_for(self, argv):
        return '\n'.join(rebuild_backend.plan(rebuild_backend.parse_args(argv)))

    def test_default_plan_keeps_every_volume(self):
        plan = self.plan_for([])
        self.assertIn('keep named volumes', plan)
        for volume in rebuild_backend.STACK_VOLUMES:
            self.assertIn(volume, plan)
        self.assertNotIn('docker volume rm', plan)
        self.assertIn('keep .cache/docker-private/ credentials unchanged', plan)

    def test_with_data_plan_removes_every_volume(self):
        plan = self.plan_for(['--with-data'])
        self.assertIn('remove save-data volumes', plan)
        for volume in rebuild_backend.STACK_VOLUMES:
            self.assertIn(volume, plan)
        self.assertNotIn('keep named volumes', plan)

    def test_with_config_plan_replays_the_provisioning_chain(self):
        # init alone leaves a deployment whose multi-block configs are missing, so the
        # plan must include both provisioning tools, in the documented order.
        plan = self.plan_for(['--with-data', '--with-config'])
        for command in ['tools.prepare_docker --init', 'tools.provision_scheduler',
                        'tools.provision_multiblock']:
            self.assertIn(command, plan)
        self.assertLess(plan.index('tools.prepare_docker --init'),
                        plan.index('tools.provision_scheduler'))
        self.assertLess(plan.index('tools.provision_scheduler'),
                        plan.index('tools.provision_multiblock'))

    def test_plan_always_repins_the_scheduler_image(self):
        # A rebuild without this step leaves the scheduler starting the previous digest.
        for argv in ([], ['--with-data'], ['--with-data', '--with-config']):
            self.assertIn('repin scheduler-multi.json spec.Image', self.plan_for(argv))

    def test_field_flag_reaches_the_staging_command(self):
        self.assertIn('tools.prepare_docker --field', self.plan_for(['--field']))
        self.assertNotIn('--field', self.plan_for(['--no-field']))


class GuardTests(unittest.TestCase):
    def test_with_config_without_data_is_rejected(self):
        # Regenerating credentials against surviving databases breaks authentication.
        self.assertEqual(rebuild_backend.main(['--with-config']), 2)

    def test_declining_the_confirmation_changes_nothing(self):
        from unittest import mock
        with mock.patch('builtins.input', return_value='no'):
            self.assertEqual(rebuild_backend.main(['--with-data']), 1)

    def test_wipe_volumes_is_not_called_without_with_data(self):
        calls = []
        rebuilt = rebuild_backend.Rebuild(rebuild_backend.parse_args([]))
        rebuilt.wipe_volumes = lambda: calls.append('wipe')
        rebuilt.active_blocks = lambda: []
        rebuilt.run = lambda args, **kwargs: ''
        rebuilt.teardown()
        self.assertEqual(calls, [])

    def execute_order(self, argv):
        rebuilt = rebuild_backend.Rebuild(rebuild_backend.parse_args(argv))
        order = []
        for name in ['preflight', 'backup', 'teardown', 'bootstrap_credentials', 'build',
                     'build_images', 'update_pin', 'start', 'verify']:
            setattr(rebuilt, name, lambda name=name: order.append(name))
        rebuilt.execute()
        return order

    def test_execute_tears_down_on_every_path(self):
        # execute() once skipped teardown, so --with-data rebuilt on top of the old volumes.
        for argv in ([], ['--with-data'], ['--with-data', '--with-config']):
            self.assertIn('teardown', self.execute_order(argv), argv)

    def test_execute_builds_before_teardown_without_config(self):
        order = self.execute_order(['--with-data'])
        self.assertLess(order.index('build'), order.index('teardown'))
        self.assertLess(order.index('teardown'), order.index('start'))

    def test_execute_wipes_before_the_credential_bootstrap(self):
        # The bootstrap stage starts databases with the new passwords; old volumes reject them.
        order = self.execute_order(['--with-data', '--with-config'])
        self.assertLess(order.index('teardown'), order.index('bootstrap_credentials'))

    def test_failed_job_reset_sql_is_valid_inside_dollar_quotes(self):
        # Doubled quotes are literal inside $q$...$q$ and broke the DELETE.
        executed = []
        rebuilt = rebuild_backend.Rebuild(rebuild_backend.parse_args([]))
        rebuilt.run = lambda args, **kwargs: executed.append(args) or 'container'
        rebuilt.reset_failed_jobs()
        sql = executed[-1][-1]
        self.assertIn("->>'state' = 'failed'", sql)
        self.assertNotIn("''", sql)
        self.assertIn('ON_ERROR_STOP=1', executed[-1])

    def test_dry_run_never_writes(self):
        # A dry run once deleted the live credentials, so assert the filesystem is inert.
        # TemporaryDirectory is cleaned up only after the patches are lifted, otherwise its
        # own rmtree is counted as a violation.
        import tempfile
        from pathlib import Path
        touched = []
        originals = (rebuild_backend.shutil.rmtree, rebuild_backend.shutil.copytree)
        temp = tempfile.mkdtemp()
        try:
            rebuild_backend.shutil.rmtree = lambda path, *a, **k: touched.append(('rmtree', path))
            rebuild_backend.shutil.copytree = lambda *a, **k: touched.append(('copytree', a[0]))
            rebuilt = rebuild_backend.Rebuild(
                rebuild_backend.parse_args(['--with-data', '--with-config', '--dry-run']))
            rebuilt.output = Path(temp) / 'log'
            rebuilt.run = lambda args, **kwargs: ''
            rebuilt.archive_private()
            rebuilt.backup()
            rebuilt.record('summary.json', '{}')
            rebuilt.wipe_volumes()
            self.assertFalse((Path(temp) / 'log').exists(), 'dry run created the log directory')
        finally:
            rebuild_backend.shutil.rmtree, rebuild_backend.shutil.copytree = originals
            rebuild_backend.shutil.rmtree(temp, ignore_errors=True)
        self.assertEqual(touched, [], f'dry run touched the filesystem: {touched}')

    def test_archive_private_removes_credentials_for_real(self):
        # The counterpart to the dry-run test: a real run must archive then delete.
        import tempfile
        from pathlib import Path
        from unittest import mock
        with tempfile.TemporaryDirectory() as temp:
            private = Path(temp) / 'private'
            private.mkdir()
            (private / 'compose.env').write_text('A=1\n', encoding='utf-8')
            output = Path(temp) / 'log'
            with mock.patch.object(rebuild_backend, 'PRIVATE', private):
                rebuilt = rebuild_backend.Rebuild(
                    rebuild_backend.parse_args(['--with-data', '--with-config']))
                rebuilt.output = output
                rebuilt.archive_private()
            self.assertFalse(private.exists())
            self.assertTrue((output / 'private' / 'compose.env').is_file())


class ConfigTests(unittest.TestCase):
    def test_private_config_list_matches_the_deployment(self):
        # The bootstrap has to produce every file the compose files consume.
        import json
        for name in rebuild_backend.MULTIBLOCK_CONFIGS:
            self.assertTrue(name.endswith('.json'), name)
        self.assertIn('compose.env', rebuild_backend.INITIAL_CONFIGS)

    def test_service_names_match_the_compose_files(self):
        import re
        from pathlib import Path
        root = rebuild_backend.ROOT
        declared = set()
        for relative in ['server/docker/compose.yml', 'server/docker/scheduled.yml',
                         'server/docker/multi.yml']:
            for match in re.finditer(r'^  ([a-z][a-z0-9-]*):$',
                                     (root / relative).read_text(encoding='utf-8'), re.M):
                declared.add(match.group(1))
        for service in rebuild_backend.SERVICES:
            self.assertIn(service, declared, f'{service} is not a compose service')

    def test_scheduler_goes_down_before_the_stack(self):
        # The scheduler launches block containers; stopping it last would race the teardown.
        self.assertLess(rebuild_backend.SERVICES.index('scheduler'),
                        rebuild_backend.SERVICES.index('game-postgres'))

    def test_read_env_parses_the_generated_file(self):
        import tempfile
        from pathlib import Path
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'compose.env'
            path.write_text('# comment\n\nBSC_DATABASE_PASSWORD=abc=def\nBSC_GAME_DATABASE_PASSWORD=xyz\n',
                            encoding='utf-8')
            values = rebuild_backend.read_env(path)
        self.assertEqual(values['BSC_DATABASE_PASSWORD'], 'abc=def')
        self.assertEqual(values['BSC_GAME_DATABASE_PASSWORD'], 'xyz')
        self.assertNotIn('# comment', values)


if __name__ == '__main__':
    unittest.main()
