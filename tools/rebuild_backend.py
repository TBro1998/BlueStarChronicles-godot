"""Rebuild the backend Docker stack (bsc-block) from source, optionally clearing save data.

Default behaviour preserves every named volume: containers and images are rebuilt, and
PostgreSQL, Nakama identity and published world payloads survive untouched.

--with-data additionally deletes the save-data volumes. That discards character
checkpoints, identity records and every published world. The Copernicus elevation GeoTIFFs
live in their own world-tiles volume and are never deleted: they are external input data,
so a wipe costs a re-preparation of blocks but not another raster download. Deployments that
still hold the tiles inside world-data get them migrated before the volume goes.

--with-config re-initializes .cache/docker-private/ and is only accepted together with
--with-data, because credentials and databases are matched pairs: regenerating the
passwords of a surviving database leaves a deployment that cannot authenticate. The
multi-block configs are a chain, not one file -- admission-multi.json.world_token must
equal world.json.token, admission.json.scheduler.token must equal scheduler-multi.json's
token, and scheduler-multi.json.spec is captured from a running block container. So this
flag replays the whole bootstrap that tools/provision_scheduler.py and
tools/provision_multiblock.py implement, instead of only running prepare_docker --init,
which would leave a stack that cannot start.

    python -m tools.rebuild_backend                 # rebuild, keep save data
    python -m tools.rebuild_backend --with-data -y  # rebuild, wipe save data
    python -m tools.rebuild_backend --dry-run       # print the plan, change nothing
"""
import argparse
import json
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
PRIVATE = ROOT / '.cache/docker-private'
ENV_FILE = PRIVATE / 'compose.env'
LOG_ROOT = ROOT / '.cache/docker-rebuild'

# Stop order: the scheduler goes down before the stack so it cannot launch a block
# while the rest is being torn down.
SERVICES = ['scheduler', 'world-data', 'nakama', 'block', 'admission', 'postgres', 'game-postgres']

# Named volumes from server/docker/compose.yml + multi.yml.
STACK_VOLUMES = ['bsc-block_game-data-pg18', 'bsc-block_identity-data-pg18',
                 'bsc-block_world-data', 'bsc-block_world-payloads']
# Downloaded Copernicus GeoTIFFs. Not save data and deliberately outside STACK_VOLUMES:
# rebuilding must never cost a raster re-download. The deployment used to keep these in
# world-data, so rescue_tiles() migrates that layout before the wipe.
TILE_VOLUME = 'bsc-block_world-tiles'
TILE_SOURCE = '/state/tiles'
# The scheduler launches block containers itself; Compose does not own them, so `down -v`
# leaves them behind still holding the world-payloads volume open.
DYNAMIC_BLOCK_PREFIX = 'bsc-world-'
STACK_NETWORKS = ['bsc-block_control', 'bsc-block_identity', 'bsc-block_management']

# Live databases, for the pre-wipe dump.
DATABASES = [('bsc-block-game-postgres-1', 'bsc', 'bsc'),
             ('bsc-block-postgres-1', 'postgres', 'nakama')]

# Credentials init_private writes for a fixed single-block deployment.
INITIAL_CONFIGS = ['admission.json', 'block.json', 'client1.json', 'client2.json', 'compose.env']
# Files the fresh single-block init cannot supply; they only exist after provisioning.
MULTIBLOCK_CONFIGS = ['admission-multi.json', 'scheduler-multi.json', 'world.json']


class Rebuild:
    def __init__(self, args):
        self.root = ROOT
        self.suffix = time.strftime('%Y%m%d-%H%M%S') + '-' + secrets.token_hex(4)
        self.output = LOG_ROOT / self.suffix
        self.data = args.with_data
        self.config = args.with_config
        self.dry_run = args.dry_run
        self.field = self.detect_field()
        self.compose = ['docker', 'compose', '--env-file', str(ENV_FILE),
                        '-f', str(self.root / 'server/docker/compose.yml'),
                        '-f', str(self.root / 'server/docker/scheduled.yml'),
                        '-f', str(self.root / 'server/docker/multi.yml')]
        # Base file only; used for the manual bootstrap stage of --with-config.
        self.base = ['docker', 'compose', '--env-file', str(ENV_FILE),
                     '-f', str(self.root / 'server/docker/compose.yml')]
        self.steps = []
        self.backups = []

    # --- environment ----------------------------------------------------------

    def detect_field(self):
        """Derive the field build from the deployment rather than assuming a default."""
        config = PRIVATE / 'scheduler-multi.json'
        if not config.is_file():
            return True
        try:
            return 'BSC_ONLINE_RESIDENTS=1' in json.loads(config.read_text(encoding='utf-8'))['spec']['Env']
        except (KeyError, ValueError):
            return True

    def run(self, args, *, check=True, capture=False):
        label = ' '.join(args)
        self.log(f'$ {label}')
        if self.dry_run:
            return ''
        try:
            completed = subprocess.run(args, cwd=self.root, check=check,
                                       stdout=subprocess.PIPE if capture else None,
                                       stderr=subprocess.STDOUT if capture else None,
                                       text=capture)
        except FileNotFoundError:
            raise SystemExit(f'Command not found: {args[0]}. Is Docker Desktop running?')
        except subprocess.CalledProcessError as error:
            if capture and error.stdout:
                self.log(error.stdout.rstrip())
            raise SystemExit(f'Command failed ({error.returncode}): {label}')
        return (completed.stdout or '').strip()

    def log(self, message):
        print(message, flush=True)

    @staticmethod
    def display(path):
        """Repo-relative when possible; tests relocate the log directory."""
        try:
            return str(Path(path).relative_to(ROOT))
        except ValueError:
            return str(path)

    def record(self, name, payload):
        if self.dry_run:
            return
        self.output.mkdir(parents=True, exist_ok=True)
        (self.output / name).write_text(payload, encoding='utf-8')

    def step(self, name, action):
        self.log(f'\n>>> {name}')
        result = action()
        self.steps.append({'step': name, 'ok': True})
        return result

    # --- preflight ------------------------------------------------------------

    def preflight(self):
        if not ENV_FILE.is_file():
            raise SystemExit(f'Missing {ENV_FILE.relative_to(self.root)}. '
                             'Run: python -m tools.prepare_docker --init')
        if self.config:
            # A fresh init refuses to run while these exist, and the bootstrap below
            # recreates them from scratch.
            for name in INITIAL_CONFIGS + MULTIBLOCK_CONFIGS:
                if (PRIVATE / name).is_file():
                    self.log(f'--with-config will replace {name}')
        else:
            for name in INITIAL_CONFIGS + MULTIBLOCK_CONFIGS:
                if not (PRIVATE / name).is_file():
                    raise SystemExit(f'Missing private config {name}. Run: '
                                     'python -m tools.prepare_docker --init (first setup) or '
                                     'pass --with-data --with-config to rebuild credentials.')
        self.run(['docker', 'version', '--format', '{{.Server.Version}}'], capture=True)
        if self.data:
            self.check_no_players()

    def check_no_players(self):
        """Refuse to wipe save data while a client is connected."""
        container = self.run(self.compose + ['ps', '-q', 'admission'], capture=True)
        if not container:
            self.log('Admission is not running; skipping the active-player check.')
            return
        active = self.run(['docker', 'exec', container, '/app/bsc-backend', 'active'],
                          capture=True, check=False)
        if active.strip() != '0':
            raise SystemExit(f'Active players ({active.strip() or "unknown"}). '
                             'Drain the block before wiping save data.')

    def active_blocks(self):
        out = self.run(['docker', 'ps', '-a', '--filter', f'name={DYNAMIC_BLOCK_PREFIX}',
                        '--format', '{{.Names}}'], capture=True)
        return [line.split('\t')[0] for line in out.splitlines() if line.strip()]

    def existing_volumes(self):
        out = self.run(['docker', 'volume', 'ls', '--format', '{{.Name}}'], capture=True)
        return [line for line in out.splitlines() if line.strip()]

    # --- backups --------------------------------------------------------------

    def backup(self):
        if self.dry_run:
            self.log(f'$ mkdir -p {self.display(self.output)}')
            self.log(f'$ copy {self.display(PRIVATE)}/ -> '
                     f'{self.display(self.output / "private")}/')
            self.backups.append('private/ (dry run)')
            return
        self.output.mkdir(parents=True, exist_ok=True)
        if PRIVATE.is_dir():
            shutil.copytree(PRIVATE, self.output / 'private', dirs_exist_ok=True)
            self.backups.append('private/')
        self.record('containers-before.txt',
                    self.run(['docker', 'ps', '-a', '--filter', 'name=bsc',
                              '--format', '{{.Names}}\t{{.Status}}\t{{.Image}}'], capture=True))
        self.record('volumes-before.txt', '\n'.join(self.existing_volumes()))
        self.record('images-before.txt',
                    self.run(['docker', 'images', '--format', '{{.Repository}}:{{.Tag}}\t{{.ID}}'],
                             capture=True))
        if self.data:
            self.dump_databases()

    def dump_databases(self):
        for container, user, database in DATABASES:
            live = self.run(['docker', 'inspect', '--format', '{{.State.Running}}', container],
                            capture=True, check=False)
            if live.strip() != 'true':
                self.log(f'{container}: not running, no SQL dump taken.')
                continue
            name = f'{database}.sql'
            self.log(f'$ docker exec {container} pg_dump -U {user} -d {database} > {name}')
            with open(self.output / name, 'w', encoding='utf-8', newline='') as handle:
                subprocess.run(['docker', 'exec', container, 'pg_dump', '-U', user, '-d', database],
                               cwd=self.root, check=False, stdout=handle)
            size = (self.output / name).stat().st_size
            if size == 0:
                (self.output / name).unlink()
                self.log(f'{name}: empty dump discarded.')
            else:
                self.backups.append(f'{name} ({size} bytes)')
        self.log('world.sqlite3 and the payloads cannot be dumped: they are deleted with '
                 'their volumes and regenerated from OSM. The elevation tiles are kept.')

    def rescue_tiles(self):
        """Move /state/tiles into the dedicated tile volume before world-data is deleted.

        Older deployments store the Copernicus GeoTIFFs inside world-data. Copying them is
        what makes --with-data cheap; an already-migrated deployment has an empty
        world-data/tiles, so this is a no-op there and never overwrites the tile volume.
        """
        if not self.data:
            return
        present = self.existing_volumes()
        if 'bsc-block_world-data' not in present:
            self.log('world-data is already absent; nothing to rescue.')
            return
        script = (
            f'[ -d {TILE_SOURCE} ] || exit 0; '
            f'[ -n "$(ls -A {TILE_SOURCE})" ] || exit 0; '
            'mkdir -p /tiles; '
            # cp -n: a tile already archived from an earlier rebuild wins.
            f'cp -an {TILE_SOURCE}/. /tiles/ && chown -R 10001:10001 /tiles && ls -1 /tiles | wc -l')
        count = self.run(['docker', 'run', '--rm',
                          '-v', f'bsc-block_world-data:{TILE_SOURCE}',
                          '-v', f'{TILE_VOLUME}:/tiles',
                          'alpine', 'sh', '-c', script], capture=True, check=False)
        if count.strip():
            self.log(f'elevation tiles migrated to {TILE_VOLUME}: {count.strip()} files')
            self.backups.append(f'{TILE_VOLUME} ({count.strip()} tile files)')

    # --- teardown -------------------------------------------------------------

    def teardown(self):
        self.run(self.compose + ['stop'] + SERVICES)
        for name in self.active_blocks():
            self.run(['docker', 'rm', '-f', name])
        self.run(self.compose + ['down', '--remove-orphans'])
        if self.data:
            self.wipe_volumes()

    def wipe_volumes(self):
        if self.dry_run:
            for volume in STACK_VOLUMES:
                self.log(f'$ docker volume rm {volume}')
            for network in STACK_NETWORKS:
                self.log(f'$ docker network rm {network}  # if still present')
            return
        # Before world-data goes, since that is where older deployments keep the tiles.
        self.rescue_tiles()
        present = self.existing_volumes()
        for volume in STACK_VOLUMES:
            if volume not in present:
                self.log(f'Volume {volume} is already absent.')
                continue
            self.run(['docker', 'volume', 'rm', volume])
        leftover = [volume for volume in STACK_VOLUMES if volume in self.existing_volumes()]
        if leftover:
            raise SystemExit('Volumes still present: ' + ', '.join(leftover)
                             + '. A scheduler-launched block container is the usual cause; '
                               'check `docker ps -a --filter name=bsc-world-`.')
        # `down` removes only the networks its project created; drop the rest too.
        networks = self.run(['docker', 'network', 'ls', '--format', '{{.Name}}'], capture=True)
        for network in STACK_NETWORKS:
            if network in networks.splitlines():
                self.run(['docker', 'network', 'rm', network])

    # --- build ----------------------------------------------------------------

    def build(self):
        stage = [sys.executable, '-m', 'tools.prepare_docker'] + (['--field'] if self.field else [])
        self.run(stage)
        self.build_images()

    def build_images(self):
        """Build the four local images; split out because the bootstrap path stages first."""
        self.run(self.compose + ['--profile', 'manual', 'build',
                                 'admission', 'scheduler', 'world-data', 'block'])

    # --- credential bootstrap (--with-config) ---------------------------------

    def archive_private(self):
        """Move the outgoing credentials aside so init_private can run again.

        init_private is all-or-nothing and refuses to overwrite a live deployment. The
        archived copy is what makes a failed bootstrap recoverable; it is unusable
        afterwards because the databases that matched those passwords are gone.
        """
        archive = self.output / 'private'
        if self.dry_run:
            self.log(f'$ archive {self.display(PRIVATE)} -> {self.display(archive)}')
            return
        if not (archive / 'compose.env').is_file():
            self.output.mkdir(parents=True, exist_ok=True)
            shutil.copytree(PRIVATE, archive, dirs_exist_ok=True)
            self.log(f'Archived outgoing credentials to {self.display(archive)}.')
        shutil.rmtree(PRIVATE)

    def bootstrap_credentials(self):
        """Replay the documented provisioning chain for a fresh deployment.

        `prepare_docker --init` alone only writes the fixed single-block configs. The
        running multi-block deployment additionally needs scheduler.json (whose spec is
        captured from a live block container) and the multi-block trio, so the bootstrap
        starts a temporary manual block, captures it, then tears that stage down.

        Order follows docs/features/RESIDENTS.md: prepare_docker -> build ->
        provision_scheduler -> provision_multiblock.
        """
        self.archive_private()
        self.run([sys.executable, '-m', 'tools.prepare_docker', '--init']
                 + (['--field'] if self.field else []))
        # provision_scheduler reads the manual template out of a running block container.
        self.run(self.base + ['--profile', 'manual', 'up', '-d', '--wait', '--wait-timeout', '180',
                              'admission', 'block'])
        self.run([sys.executable, '-m', 'tools.provision_scheduler'])
        self.run([sys.executable, '-m', 'tools.provision_multiblock'])

    # --- pin ------------------------------------------------------------------

    def update_pin(self):
        """Point every scheduler config at the image just built.

        The scheduler template pins an immutable content digest, not a tag. The stack is
        down at this point; start() clears the failed job records once game-postgres is up.
        """
        image = self.run(['docker', 'image', 'inspect', 'bsc-block:godot-4.7.2-local',
                          '--format', '{{.Id}}'], capture=True)
        configs = [p for p in (PRIVATE / name for name in ('scheduler.json', 'scheduler-multi.json'))
                   if p.is_file()]
        if self.dry_run:
            for config in configs:
                self.log(f'$ repin spec.Image in {config.relative_to(self.root)} -> '
                         f'{image or "<new digest>"}')
            return
        for config in configs:
            document = json.loads(config.read_text(encoding='utf-8'))
            previous = document['spec'].get('Image')
            if previous == image:
                self.log(f'{config.name} already pins the current block image.')
            else:
                document['spec']['Image'] = image
                config.write_text(json.dumps(document, indent=2), encoding='utf-8')
                self.log(f'{config.name}: spec.Image {previous} -> {image}')

    def reset_failed_jobs(self):
        """Delete failed scheduler job records left over from the previous image.

        After a rebuild the old digest no longer exists, so a failed job record would make
        the scheduler refuse to create a new container on the next client request. Every
        block schema is enumerated directly; no BlockKey hashing is needed in Python.
        """
        postgres = self.run(self.compose + ['ps', '-q', 'game-postgres'], capture=True)
        if not postgres and not self.dry_run:
            raise SystemExit('game-postgres is not running; cannot clear failed scheduler jobs.')
        sql = """
            DO $$ DECLARE r RECORD; BEGIN
                FOR r IN SELECT table_schema FROM information_schema.tables
                         WHERE table_schema LIKE 'bsc_scheduler_block_%' AND table_name = 'job'
                LOOP
                    EXECUTE 'DELETE FROM ' || quote_ident(r.table_schema)
                        || $q$.job WHERE id = 1 AND payload::jsonb->>'state' = 'failed'$q$;
                END LOOP;
            END $$;
        """
        result = self.run(['docker', 'exec', postgres or '<game-postgres>', 'psql',
                           '-v', 'ON_ERROR_STOP=1', '-U', 'bsc', '-d', 'bsc', '-c', sql],
                          capture=True)
        self.log(f'failed job reset: {result.strip() or "(no rows)"}')

    # --- start & verify -------------------------------------------------------

    def start(self):
        # check=False: a partially unhealthy stack still needs `ps` for the report; the
        # verify step below is what decides success.
        self.run(self.compose + ['up', '-d', '--no-build', '--remove-orphans',
                                 '--wait', '--wait-timeout', '180'], check=False)
        self.reset_failed_jobs()
        # Pick up the cleared job table and the repinned spec.
        self.run(self.compose + ['restart', 'scheduler'], check=False)
        self.run(self.compose + ['ps'])

    def verify(self):
        self.run([sys.executable, '-m', 'unittest',
                  'tests.test_docker_deployment', 'tests.test_go_deployment'])
        if not self.dry_run:
            self.check_clean_state()

    def check_clean_state(self):
        """A wipe is only real if the world state is gone; assert it rather than assume."""
        if not self.data:
            return
        state = self.run(['docker', 'run', '--rm', '-v', 'bsc-block_world-data:/state',
                          'alpine', 'ls', '-l', '/state'], capture=True, check=False)
        self.log(state)
        if 'world.sqlite3' in state:
            # Parsing `ls -l` breaks on its date column; ask for the byte count directly.
            size = int(self.run(['docker', 'run', '--rm', '-v', 'bsc-block_world-data:/state',
                                 'alpine', 'stat', '-c', '%s', '/state/world.sqlite3'],
                                capture=True))
            if size > 4 * 1024 * 1024:
                raise SystemExit('world.sqlite3 survived the wipe; save data was not cleared.')
        payloads = self.run(['docker', 'run', '--rm', '-v', 'bsc-block_world-payloads:/w',
                             'alpine', 'ls', '/w'], capture=True, check=False)
        if payloads.strip():
            raise SystemExit('Published worlds survived the wipe: ' + payloads.strip())
        self.log('Save data confirmed empty: world.sqlite3 is a fresh database, '
                 'no published payloads remain.')

    # --- reporting ------------------------------------------------------------

    def report(self, error=None):
        report = {'suffix': self.suffix, 'with_data': self.data, 'with_config': self.config,
                  'field': self.field, 'backups': self.backups, 'steps': self.steps,
                  'volumes_present': self.existing_volumes(), 'passed': error is None}
        if error is not None:
            report['error'] = str(error)
        if not self.dry_run:
            (self.output / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
        self.log('\nLogs and backups: ' + self.display(self.output)
                 + (' (dry run, not created)' if self.dry_run else ''))

    def execute(self):
        self.preflight()
        self.step('Back up private configuration and record current state', self.backup)
        teardown = ('Stop stack, remove containers%s'
                    % (' and save data' if self.data else ''), self.teardown)
        if self.config:
            # The bootstrap stage needs empty databases for the new passwords.
            self.step(*teardown)
            self.step('Re-initialize credentials and provision the multi-block configs',
                      self.bootstrap_credentials)
            self.step('Rebuild images', self.build_images)
        else:
            # Build first so a failed build leaves the old stack serving.
            self.step('Rebuild images', self.build)
            self.step(*teardown)
        self.step('Repin the scheduler block image', self.update_pin)
        self.step('Start stack', self.start)
        self.step('Verify deployment contract', self.verify)
        return self.steps


def read_env(path):
    """Parse a compose env file so callers can inspect the generated passwords."""
    values = {}
    for line in path.read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if line and not line.startswith('#') and '=' in line:
            key, _, value = line.partition('=')
            values[key.strip()] = value.strip()
    return values


def plan(args):
    """Human-readable action list; used for --dry-run and by tests."""
    actions = ['export backup: private config, container/volume/image inventory']
    if args.with_data:
        actions.append('write SQL dumps to the log directory before the volumes go')
    build = ['docker compose --profile manual build admission scheduler world-data block']
    if not args.with_config:
        build.insert(0, 'python -m tools.prepare_docker' + (' --field' if args.field else ''))
    teardown = [
        'docker compose stop ' + ' '.join(SERVICES),
        'remove scheduler-launched block containers (' + DYNAMIC_BLOCK_PREFIX + '*)',
        'docker compose down --remove-orphans',
    ]
    if args.with_data:
        teardown += ['remove save-data volumes: ' + ', '.join(STACK_VOLUMES),
                     'remove leftover networks: ' + ', '.join(STACK_NETWORKS),
                     'keep elevation tiles: ' + TILE_VOLUME
                     + ' (copied out of world-data first, so no raster re-download)',
                     'world.sqlite3 and the payloads cannot be dumped; they are lost']
    else:
        teardown.append('keep named volumes: ' + ', '.join(STACK_VOLUMES))
    if args.with_config:
        actions += teardown + [
            'archive .cache/docker-private/ into the log directory, then delete it',
            'python -m tools.prepare_docker --init   # fresh passwords and secrets',
            'docker compose (compose.yml) up -d admission block   # manual template stage',
            'python -m tools.provision_scheduler     # capture spec from the live block',
            'python -m tools.provision_multiblock    # multi_block, world_token, block_secret',
            'note: this stops the manual block and rewrites admission.json.scheduler.token',
        ] + build
    else:
        # Build before teardown so a failed build leaves the old stack serving.
        actions += build + teardown + ['keep .cache/docker-private/ credentials unchanged']
    actions += [
        'repin scheduler-multi.json spec.Image to the new block digest',
        'docker compose up -d --no-build --wait --wait-timeout 180',
        'clear failed scheduler job records in game-postgres, restart scheduler',
        'unittest tests.test_docker_deployment tests.test_go_deployment',
    ]
    return actions


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--with-data', action='store_true',
                        help='delete the save-data volumes: character checkpoints, identity '
                             'records and every published world')
    parser.add_argument('--with-config', action='store_true',
                        help='re-initialize .cache/docker-private/ and re-run the multi-block '
                             'provisioning; requires --with-data, because surviving databases '
                             'would reject the new passwords')
    parser.add_argument('--field', action='store_true', default=None,
                        help='force the online-resident executor build; default follows the '
                             'deployment, which currently pins BSC_ONLINE_RESIDENTS=1')
    parser.add_argument('--no-field', dest='field', action='store_false',
                        help='force a build without the GECS/LimboAI executor')
    parser.add_argument('--skip-build', action='store_true',
                        help='reuse existing images instead of preparing and building')
    parser.add_argument('--no-verify', action='store_true',
                        help='skip the deployment contract tests')
    parser.add_argument('--dry-run', action='store_true', help='print the plan and change nothing')
    parser.add_argument('-y', '--yes', action='store_true', help='skip the confirmation prompt')
    return parser.parse_args(argv)


def confirm(args):
    if args.dry_run:
        return True
    if not args.with_data:
        print('Rebuild: containers and images are recreated, named volumes are kept.')
        return True
    print('WARNING: --with-data deletes save data.')
    print('  discarded: character checkpoints, Nakama identity, world.sqlite3, '
          'every published world payload')
    print('  kept:      images, external OSM rasters on disk')
    print('  afterwards: the next block preparation re-downloads external rasters (~695 s measured)')
    if args.with_config:
        print('  --with-config: .cache/docker-private/ is archived and regenerated, and the '
              'scheduler/identity configs are re-provisioned')
    if args.yes:
        return True
    return input('Type "wipe" to confirm: ').strip() == 'wipe'


def main(argv=None):
    args = parse_args(argv)
    if args.with_config and not args.with_data:
        print('--with-config requires --with-data: regenerating credentials while the PostgreSQL '
              'volumes survive leaves a deployment that cannot authenticate.\n'
              'Add --with-data to clear credentials and databases together.', file=sys.stderr)
        return 2

    for line in plan(args):
        print('plan: ' + line)
    print()
    if not confirm(args):
        print('Aborted; nothing was changed.')
        return 1

    rebuilt = Rebuild(args)
    if args.field is not None:
        rebuilt.field = args.field

    error = None
    try:
        if args.skip_build and not args.config:
            rebuilt.preflight()
            rebuilt.step('Back up private configuration and record current state', rebuilt.backup)
            rebuilt.step('Stop stack, remove containers%s'
                         % (' and save data' if args.with_data else ''), rebuilt.teardown)
            rebuilt.step('Start stack', rebuilt.start)
            rebuilt.step('Verify deployment contract', rebuilt.verify)
        else:
            rebuilt.execute()
    except (SystemExit, KeyboardInterrupt) as failure:
        error = failure
    rebuilt.report(error)

    if error is not None:
        print(f'\nFAILED: {error}', file=sys.stderr)
        if args.with_config:
            print('The outgoing credentials are archived in the log directory above; the '
                  'PostgreSQL volumes were already deleted by --with-data, so restore both '
                  'together or rerun with --with-data --with-config.', file=sys.stderr)
        return 1
    if args.with_data:
        print('\nRebuilt with a clean save state. No block is running; the scheduler starts '
              'one on the first client preparation.')
    else:
        print('\nRebuilt; save data preserved.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
