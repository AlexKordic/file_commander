"""Persistent runtime and old-daemon upgrade contracts; only private sessions are touched."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import uuid

from test_editor_recovery import Client
from test_editor_restart import environment, prepare


def ensure(binary, root, env, session):
    result = subprocess.run([str(binary), '--cmd', 'session', 'ensure', session], cwd=root, env=env,
                            stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def persistent_runtime(binary, old_binary=None):
    with tempfile.TemporaryDirectory(prefix='fc-ipc-', dir='/tmp') as directory:
        root = Path(directory).resolve(); env = environment(root)
        env.pop('XDG_RUNTIME_DIR', None)
        session = 'fc-ipc-' + uuid.uuid4().hex[:12]
        run = root / 'home/.fresh/run'
        pidfile = run / (session + '.pid')
        pid = None
        try:
            pid = ensure(binary, root, env, session)['pid']
            assert pid and int(pidfile.read_text()) == pid
            assert run.stat().st_mode & 0o777 == 0o700
            for _ in range(8):
                pidfile.unlink()
                assert ensure(binary, root, env, session)['pid'] == pid
            if old_binary:
                previous = subprocess.run([str(old_binary), '--cmd', 'session', 'ensure', session], cwd=root, env=env,
                                          stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
                assert previous.returncode != 0 and b'matching Fresh executable' in previous.stderr, previous.stderr
                assert int(pidfile.read_text()) == pid
                old_marker = Path('/tmp') / ('fresh-' + str(os.getuid())) / (session + '.pid')
                assert not old_marker.exists(), 'Old client spawned a competing backend'
                print('PASS previous bundled client discovers the new backend and refuses a competing editor')
            assert prepare(binary, root, env, session).returncode == 0
            assert not pidfile.exists()
            print('PASS persistent private runtime: deleting PID never replaces the backend or stalls restart')
        finally:
            if pidfile.exists() and pid and int(pidfile.read_text()) == pid:
                try: os.kill(pid, signal.SIGKILL)
                except ProcessLookupError: pass


def upgrade_legacy(binary, old_binary):
    with tempfile.TemporaryDirectory(prefix='fc-ipc-upgrade-', dir='/tmp') as directory:
        root = Path(directory).resolve(); env = environment(root)
        env.pop('XDG_RUNTIME_DIR', None)
        session = 'fc-ipc-' + uuid.uuid4().hex[:12]
        old_pidfile = Path('/tmp') / ('fresh-' + str(os.getuid())) / (session + '.pid')
        new_pidfile = root / 'home/.fresh/run' / (session + '.pid')
        file = root / 'source.txt'; file.write_text('ORIGINAL\n')
        client = None; pids = set()
        try:
            opened = subprocess.run([str(old_binary), '--cmd', 'session', 'open-file', session, str(file)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            old_pid = int(old_pidfile.read_text()); pids.add(old_pid)
            client = Client(old_binary, root, env, session)
            client.wait_text(b'ORIGINAL')
            os.write(client.master, b'UPGRADE_UNSAVED_'); client.wait_text(b'UPGRADE_UNSAVED_')
            client.detach(); client = None
            old_pidfile.unlink()
            # New discovery must pair both streams on the old transport, even with no PID marker.
            for _ in range(8): ensure(binary, root, env, session)
            assert not new_pidfile.exists(), 'Upgrade started a duplicate backend'
            result = prepare(binary, root, env, session)
            assert result.returncode == 0, result.stderr
            assert not old_pidfile.exists()
            client = Client(binary, root, env, session)
            client.wait_text(b'source.txt', b'UPGRADE_UNSAVED_')
            new_pid = int(new_pidfile.read_text()); pids.add(new_pid)
            assert new_pid != old_pid
            assert file.read_text() == 'ORIGINAL\n'
            client.detach(); client = None
            assert prepare(binary, root, env, session).returncode == 0
            print('PASS real legacy daemon: missing-PID probes, checkpoint restart, runtime migration and unsaved edits')
        finally:
            if client: client.stop()
            for pidfile in (old_pidfile, new_pidfile):
                if pidfile.exists():
                    pid = int(pidfile.read_text())
                    if pid in pids:
                        try: os.kill(pid, signal.SIGKILL)
                        except ProcessLookupError: pass


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('--legacy-binary', type=Path)
    args = parser.parse_args()
    persistent_runtime(args.binary.resolve(), args.legacy_binary.resolve() if args.legacy_binary else None)
    if args.legacy_binary: upgrade_legacy(args.binary.resolve(), args.legacy_binary.resolve())
