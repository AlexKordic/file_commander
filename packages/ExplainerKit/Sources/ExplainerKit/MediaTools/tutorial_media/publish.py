"""One command from lessons to a published page, in stages: preflight, presentation, record, validate, encode, site, check,
report. Each stage records its inputs and outputs under the recording's `publish/` folder, so a rerun skips what is up
to date and `--from STAGE` starts again there. It never uploads, commits or pushes: the page is reviewed first.

The host project describes itself in one JSON config (see tools/tutorial_publish.json in File Commander); nothing here
knows a host's paths.
"""
from __future__ import annotations

from dataclasses import asdict
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from .core import MediaError, compile_timeline, digest, load_catalog, media_fingerprint, read_json, write_json
from .render import page_assets
from .site import fill_site
from .speech import executable, run
from .supervise import record
from .vfr import Encoding, build_vfr

STAGES = ('preflight', 'presentation', 'record', 'validate', 'encode', 'site', 'check', 'report')
# Stages that run even before the one a rerun starts from: they only check, and later stages need what they make.
ALWAYS = ('preflight', 'validate')
# On battery, encoding more than this much video waits for mains power (or --allow-battery).
BATTERY_ENCODE_SECONDS = 120
MOVIE = 'tutorial-page.mp4'
MOVIE_REPORT = 'validation-page.json'


def load_config(path):
    """The host's config, with paths resolved against its repository (the `repository` field, relative to the file)."""
    path = Path(path).resolve()
    config = read_json(path)
    if config.get('schema') != 1:
        raise MediaError(f'{path}: unsupported publication config')
    base = (path.parent / config.get('repository', '.')).resolve()

    def resolve(value):
        return Path(os.path.expanduser(value)) if str(value).startswith('~') else (base / value).resolve()
    for key in ('app', 'capture', 'catalog', 'output'):
        config[key] = resolve(config[key])
    if config.get('profile'):
        config['profile'] = resolve(config['profile'])
    config['repository'] = base
    config['build'] = [str(resolve(config['build'][0]))] + config['build'][1:] if config.get('build') else None
    site = config['site']
    site['folder'] = resolve(site['folder'])
    if site.get('readme'):
        site['readme'] = resolve(site['readme'])
    checks = config.get('checks', {})
    for key in ('script', 'tools'):
        if checks.get(key):
            checks[key] = resolve(checks[key])
    config['checks'] = checks
    config['config_file'] = path
    return config


def fingerprint(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, default=str).encode()).hexdigest()


def on_battery():
    try:
        return "'Battery Power'" in subprocess.run(['/usr/bin/pmset', '-g', 'batt'], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return False


def newest_source(repository, folders):
    newest = 0.0
    for folder in folders:
        for path in (repository / folder).rglob('*'):
            # Only compiled code needs a rebuild: publish runs its Python from the repository and hands lessons to the app.
            if path.is_file() and path.suffix in ('.swift', '.cpp', '.hpp', '.h', '.mm', '.c'):
                newest = max(newest, path.stat().st_mtime)
    return newest


class Publication:
    def __init__(self, config, root=None, pilot=False, allow_battery=False, build=False, full_checks=False, log=print):
        self.config, self.pilot, self.allow_battery, self.build, self.full_checks, self.log = config, pilot, allow_battery, build, full_checks, log
        self.root = Path(root).resolve() if root else None
        self.started = time.monotonic()
        self.timings = {}

    # MARK: The run

    def run(self, start=None, stop=None):
        if start and start not in STAGES or stop and stop not in STAGES:
            raise MediaError(f'Stages are {", ".join(STAGES)}')
        self.start = start
        if self.root is None:
            if start and STAGES.index(start) > STAGES.index('record'):
                raise MediaError(f'--from {start} needs --root: the recording to start from')
            self.root = self.config['output'] / datetime.now().strftime('%Y%m%d-%H%M%S')
        self.root.mkdir(parents=True, exist_ok=True)
        (self.root / 'publish').mkdir(exist_ok=True)
        lock = self.root / 'publish' / 'lock'
        try:
            descriptor = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError:
            pid = int(lock.read_text() or 0) if lock.exists() else 0
            if pid and self.alive(pid):
                raise MediaError(f'Another publication (process {pid}) is working on {self.root}')
            lock.unlink(missing_ok=True)
            descriptor = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        os.write(descriptor, str(os.getpid()).encode())
        os.close(descriptor)
        try:
            forced = False
            for stage in STAGES:
                if start and stage == start:
                    forced = True
                if start and not forced and stage not in ALWAYS:
                    continue
                if stage == 'validate' and not (self.root / 'course.json').exists():
                    continue
                began = time.monotonic()
                getattr(self, stage)(forced)
                self.timings[stage] = round(time.monotonic() - began, 1)
                if stop and stage == stop:
                    break
        finally:
            lock.unlink(missing_ok=True)
        return self.root

    @staticmethod
    def alive(pid):
        try:
            os.kill(pid, 0)
            return True
        except OSError:
            return False

    def state(self, stage):
        path = self.root / 'publish' / f'{stage}.json'
        return read_json(path) if path.exists() else None

    def up_to_date(self, stage, inputs, forced):
        previous = self.state(stage)
        if forced or not previous or previous.get('status') != 'passed' or previous.get('inputs') != fingerprint(inputs):
            return False
        return all(Path(path).exists() and digest(Path(path)) == sha for path, sha in previous.get('outputs', {}).items())

    def passed(self, stage, inputs, outputs=None, **details):
        write_json(self.root / 'publish' / f'{stage}.json',
                   dict(schema=1, stage=stage, status='passed', inputs=fingerprint(inputs), outputs=outputs or {},
                        finished=datetime.now().isoformat(timespec='seconds'), **details))

    @property
    def full_course(self):
        return not self.pilot

    def lessons(self):
        if self.pilot:
            return list(self.config['pilot'])
        lessons, _ = load_catalog(self.config['catalog'])
        excluded = set(self.config.get('exclude', []))
        return [lesson['id'] for lesson in lessons if lesson['id'] not in excluded]

    # MARK: Stages

    def preflight(self, forced):
        ffmpeg = executable('ffmpeg')
        executable('ffprobe')
        if 'libx264' not in run([ffmpeg, '-hide_banner', '-encoders'], timeout=30).stdout:
            raise MediaError('FFmpeg was built without libx264')
        records = (self.start is None or STAGES.index(self.start) <= STAGES.index('record')) and (
            self.start is not None and STAGES.index(self.start) <= STAGES.index('record') or not self.recorded())
        if records and self.full_course and on_battery() and not self.allow_battery:
            raise MediaError('Recording the whole course runs on mains power; plug in, use --pilot, or pass --allow-battery')
        if self.build and self.config.get('build'):
            self.log('Building the app…')
            subprocess.run(self.config['build'], cwd=self.config['repository'], check=True)
        app = self.config['app']
        if not app.exists():
            raise MediaError(f'{app} is missing; build it, or pass --build')
        binary = next((app / 'Contents/MacOS').glob('*'), None)
        sources = newest_source(self.config['repository'], self.config.get('sources', []))
        if binary and sources > (app / 'Contents/Info.plist').stat().st_mtime:
            self.log(f'Note: sources are newer than {app.name}; pass --build to rebuild it first')
        self.log(f'Recording folder: {self.root}')

    def presentation(self, forced):
        """The user's look, gathered by the app itself through an allowlist, checked for private data, and kept with the
        recording so a resumed or repeated recording looks the same."""
        target = self.root / 'presentation.json'
        if target.exists() and not forced or self.recorded() and not forced:
            return
        if (self.root / 'course.json').exists():
            raise MediaError('This unfinished recording has no stored presentation, so resuming it could mix two looks; start a new one')
        mode = self.config.get('presentation', 'profile')
        if mode == 'default':
            write_json(target, dict(schema=2, source='default', appearance=self.config.get('appearance', 'system'), host_options={}))
        else:
            host = self.config['app'] / 'Contents/MacOS' / self.config.get('executable', self.config['app'].stem)
            if not host.is_file():
                raise MediaError(f'{host} is missing: build the app first (--build)')
            # Exported beside the target and kept only once it has passed the checks, so a refused export is never reused.
            exported = target.with_name('presentation.export.json')
            command = [str(host), '--export-presentation', str(exported)]
            if self.config.get('profile'):
                command += ['--profile', str(self.config['profile'])]
            try:
                run(command, timeout=60)
                document = check_private(read_json(exported))
                if document.get('schema') != 2 or not isinstance(document.get('host_options'), dict):
                    raise MediaError(f'{host.name} exported a presentation this tool does not know (schema {document.get("schema")})')
                exported.replace(target)
            finally:
                exported.unlink(missing_ok=True)
            options = document['host_options'].get('appPresentation', {})
            self.log(f'Presentation: theme “{options.get("theme", {}).get("name", "?")}”, {document.get("appearance")} appearance')
        self.passed('presentation', {}, {str(target): digest(target)})

    def recorded(self):
        course = self.root / 'course.json' if self.root else None
        return bool(course and course.exists() and read_json(course).get('status') == 'complete')

    def record(self, forced):
        course = self.root / 'course.json'
        if self.recorded() and not forced:
            # A finished recording is used as it is; recording it again is asked for with --from record.
            recorded = read_json(course).get('expected_lessons', [])
            if recorded != self.lessons():
                self.log(f'Note: this recording has {len(recorded)} lessons, the config lists {len(self.lessons())}; '
                         '--from record (or a new recording) brings them in line')
            return
        # An unfinished recording is resumed with its own lessons.
        lessons = read_json(course).get('expected_lessons', self.lessons()) if course.exists() else self.lessons()
        presentation = read_json(self.root / 'presentation.json')
        window = self.config['window']
        geometry = dict(x=window['x'], y=window['y'], pointsWidth=window['points'][0], pointsHeight=window['points'][1],
                        scale=window['scale'], captureScale=self.config.get('capture_scale', window['scale']))
        self.log(f'Recording {len(lessons)} lessons…')
        record(self.root, self.config['app'], self.config['capture'], self.config['catalog'], geometry, selected=lessons,
               silent=True, resume=course.exists(), render=False, appearance=presentation.get('appearance', 'system'),
               title=self.config['title'], host_options=presentation.get('host_options') or None)
        self.passed('record', dict(lessons=lessons, geometry=geometry, presentation=digest(self.root / 'presentation.json')))

    def validate(self, forced):
        timeline = compile_timeline(self.root)
        page_assets(self.root, timeline)
        self.timeline = timeline
        self.passed('validate', {}, lessons=len(timeline['lessons']), steps=len(timeline['steps']), frames=len(timeline['frames']),
                    duration_s=timeline['duration_ns'] / 1e9, size=[timeline['width'], timeline['height']])

    def encoding(self):
        settings = dict(self.config['encoding'])
        size = settings.pop('size', None)
        timeline = getattr(self, 'timeline', None) or compile_timeline(self.root)
        if size and list(size) != [timeline['width'], timeline['height']]:
            settings['width'], settings['height'] = size
        threads = min(64, os.cpu_count() or 4)
        if on_battery():
            threads = min(threads, 4)
        return Encoding(threads=threads, name=MOVIE, report=MOVIE_REPORT, **settings)

    def encode(self, forced):
        timeline = getattr(self, 'timeline', None) or compile_timeline(self.root)
        encoding = self.encoding()
        inputs = dict(media=media_fingerprint(timeline), encoding={k: v for k, v in asdict(encoding).items() if k != 'threads'})
        movie = self.root / 'render' / MOVIE
        if self.up_to_date('encode', inputs, forced):
            return
        if timeline['duration_ns'] / 1e9 > BATTERY_ENCODE_SECONDS and on_battery() and not self.allow_battery:
            raise MediaError(f'Encoding {timeline["duration_ns"] / 6e10:.0f} minutes of video runs on mains power; plug in or pass --allow-battery')
        result = build_vfr(self.root, encoding=encoding)
        self.passed('encode', inputs, {str(movie): digest(movie)}, bytes=result['video_bytes'],
                    size=[result['width'], result['height']])

    def site(self, forced):
        movie = self.root / 'render' / MOVIE
        site = self.config['site']
        inputs = dict(movie=digest(movie), site={k: str(v) for k, v in site.items()})
        if self.up_to_date('site', inputs, forced):
            return
        outputs, media = fill_site(self.root, movie, site['folder'], site.get('readme'), site.get('url'), site.get('where', ''))
        self.passed('site', inputs, outputs, media=media)

    def check(self, forced):
        checks = self.config['checks']
        site = self.config['site']['folder']
        inputs = dict(site={name: digest(site / name) for name in ('tutorial.mp4', 'timeline.js', 'captions.vtt', 'poster.jpg')},
                      full=self.full_checks, browsers=checks.get('browsers'))
        if self.up_to_date('check', inputs, forced):
            return
        script, tools = checks.get('script'), checks.get('tools')
        if not script:
            self.log('No page checks configured')
            return
        node = shutil.which('node')
        if not node:
            raise MediaError('The page checks need Node.js')
        if not (tools / 'node_modules/playwright').exists():
            self.log(f'Installing Playwright and its browsers in {tools}…')
            tools.mkdir(parents=True, exist_ok=True)
            environment = dict(os.environ, PLAYWRIGHT_BROWSERS_PATH=str(tools / 'browsers'))
            subprocess.run(['npm', 'install', '--prefix', str(tools), '--no-audit', '--no-fund', 'playwright'], check=True, env=environment)
            subprocess.run([str(tools / 'node_modules/.bin/playwright'), 'install', *checks.get('browsers', ['chromium'])],
                           check=True, env=environment)
        report = self.root / 'publish' / 'page-checks.json'
        environment = dict(os.environ, PLAYWRIGHT_BROWSERS_PATH=str(tools / 'browsers'), NODE_PATH=str(tools / 'node_modules'))
        command = [node, str(script), '--site', str(site), '--report', str(report), '--browsers', ','.join(checks.get('browsers', ['chromium']))]
        if self.full_checks:
            command.append('--full')
        self.log('Checking the page in ' + ', '.join(checks.get('browsers', ['chromium'])) + '…')
        result = subprocess.run(command, env=environment)
        if result.returncode != 0:
            raise MediaError(f'The page checks failed; see {report}')
        self.passed('check', inputs, {str(report): digest(report)}, results=read_json(report).get('summary'))

    def report(self, forced):
        stages = {stage: self.state(stage) for stage in STAGES}
        summary = dict(schema=1, root=str(self.root), finished=datetime.now().isoformat(timespec='seconds'),
                       wall_seconds=self.timings, pilot=self.pilot,
                       stages={k: {key: v[key] for key in v if key not in ('inputs', 'outputs')} for k, v in stages.items() if v})
        write_json(self.root / 'publish' / 'report.json', summary)
        validate = stages.get('validate') or {}
        encode = stages.get('encode') or {}
        self.log(f'Done: {validate.get("lessons", "?")} lessons, {validate.get("steps", "?")} steps, '
                 f'{validate.get("duration_s", 0):.0f} s of video, movie {encode.get("bytes", 0) / 1e6:.1f} MB.')
        self.log(f'Review the page before committing: python3 tools/tutorial_media.py serve {self.config["site"]["folder"]}')


PRIVATE_KEYS = ('path', 'home', 'bookmark', 'workspace', 'recent', 'host', 'binary', 'env')


def check_private(value):
    """The presentation must not carry the user's home folder, account or machine name, wherever they hide."""
    home = str(Path.home())
    names = {home, os.environ.get('USER', ''), os.uname().nodename.split('.')[0]}
    names = {name for name in names if len(name) >= 3}
    text = json.dumps(value, ensure_ascii=False)
    for name in names:
        if name in text:
            raise MediaError('The gathered presentation contains a private value (the home folder, account or machine name)')
    return value


def main(arguments):
    config = load_config(arguments.config)
    publication = Publication(config, arguments.root, arguments.pilot, arguments.allow_battery, arguments.build, arguments.full)
    try:
        publication.run(arguments.start, arguments.until)
    except subprocess.CalledProcessError as error:
        raise MediaError(f'{" ".join(map(str, error.cmd[:2]))} failed with exit {error.returncode}') from error
    return 0
