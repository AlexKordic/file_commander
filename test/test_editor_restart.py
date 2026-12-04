"""Checkpoint-confirmed restart, failure refusal and legacy opt-in."""
import json
import os
from pathlib import Path
import signal
import time
import socket
import subprocess
import sys
import tempfile
import threading

from test_editor_recovery import Client, eventually


def environment(root):
    for name in ("home", "config", "data", "cache", "runtime"):
        (root / name).mkdir(mode=0o700)
    return dict(os.environ, HOME=str(root / "home"), XDG_CONFIG_HOME=str(root / "config"),
                XDG_DATA_HOME=str(root / "data"), XDG_CACHE_HOME=str(root / "cache"),
                XDG_RUNTIME_DIR=str(root / "runtime"), TERM="xterm-256color",
                FC_EDITOR_SWITCH_KEY="f10", FRESH_SESSION_IDLE_TIMEOUT_SECS="120")


def prepare(binary, root, env, name="restart-test", legacy=False):
    return subprocess.run([str(binary), "--cmd", "session", "prepare-restart", name]
                          + (["--allow-legacy-checkpoint"] if legacy else []),
                          cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=25)


def real_restart(binary):
    with tempfile.TemporaryDirectory(prefix="fc-restart-", dir="/tmp") as directory:
        root = Path(directory).resolve()
        env = environment(root)
        source = root / "source.txt"; source.write_text("ORIGINAL\n")
        pidfile = root / "runtime/fresh/restart-test.pid"
        client = None
        incomplete = []
        try:
            assert prepare(binary, root, env).returncode == 0
            assert not pidfile.exists(), "Preparing an absent editor spawned a backend"
            opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            pid = int(pidfile.read_text())
            client = Client(binary, root, env, "restart-test")
            client.wait_text(b"ORIGINAL")
            os.write(client.master, b"RESTART_DIRTY_")
            client.wait_text(b"RESTART_DIRTY_")
            # Reproduce tmp_cleaner deleting the marker while a dirty editor is still serving clients.
            control_path = root / "runtime/fresh/restart-test.ctrl.v2.sock"
            data_path = root / "runtime/fresh/restart-test.data.v2.sock"
            for endpoint, payload in [(control_path, b""), (control_path, b"FR"), (data_path, b"FRS2")]:
                stream = socket.socket(socket.AF_UNIX); stream.connect(str(endpoint)); stream.sendall(payload)
                incomplete.append(stream)
            # A paired but incomplete Hello must not block the live editor either.
            token = os.urandom(16)
            for endpoint in [control_path, data_path]:
                stream = socket.socket(socket.AF_UNIX); stream.connect(str(endpoint)); stream.sendall(b"FRS2\x01" + token)
                if endpoint == control_path: stream.sendall(b'{"type":"hello",')
                incomplete.append(stream)
            started = time.monotonic()
            for _ in range(8):
                pidfile.unlink(missing_ok=True)
                answer = subprocess.run([str(binary), "--cmd", "session", "ensure", "restart-test"],
                                        cwd=root, env=env, capture_output=True, timeout=4)
                assert answer.returncode == 0, answer.stderr
            assert time.monotonic() - started < 8, "Liveness checks stalled behind incomplete clients"
            os.write(client.master, b"AFTER_PROBES_")
            client.wait_text(b"AFTER_PROBES_")
            eventually(lambda: pidfile.exists())
            assert int(pidfile.read_text()) == pid, "Probe spawned a replacement backend"
            for stream in incomplete: stream.close()
            incomplete.clear()
            print("PASS missing PID and incomplete sockets preserve editing, probes and PID repair")

            blocked = prepare(binary, root, env)
            assert blocked.returncode == 1 and b"Detach other editor clients" in blocked.stderr, blocked
            assert int(pidfile.read_text()) == pid
            os.write(client.master, b"\x0e")
            client.pump(0.2)
            os.write(client.master, b"RESTART_UNTITLED_")
            client.wait_text(b"RESTART_UNTITLED_")
            client.detach(); client = None

            # A real filesystem failure must not become a best-effort shutdown.
            data = next(root.rglob("fc-daemons/restart-test"))
            workspaces = data / "workspaces"
            saved = data / "workspaces.saved"
            workspaces.rename(saved)
            workspaces.write_text("block workspace checkpoint")
            blocked = prepare(binary, root, env)
            assert blocked.returncode == 1 and b"remains running" in blocked.stderr, blocked
            assert int(pidfile.read_text()) == pid
            os.kill(pid, 0)
            workspaces.unlink(); saved.rename(workspaces)

            client = Client(binary, root, env, "restart-test")
            client.wait_text(b"RESTART_UNTITLED_")
            client.detach(); client = None
            pidfile.unlink(missing_ok=True)
            result = prepare(binary, root, env)
            assert result.returncode == 0, result.stderr
            assert not pidfile.exists(), "Restart reported success before backend shutdown"
            assert source.read_text() == "ORIGINAL\n", "Restart saved over the original file"
            client = Client(binary, root, env, "restart-test")
            client.wait_text(b"source.txt", b"RESTART_UNTITLED_")
            assert int(pidfile.read_text()) != pid
            opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            client.wait_text(b"RESTART_DIRTY_")
            assert source.read_text() == "ORIGINAL\n"
            client.detach(); client = None
            print("PASS restart restores dirty and untitled tabs; failed checkpoints and active clients retain the backend")
        finally:
            for stream in incomplete: stream.close()
            if client: client.stop()
            if pidfile.exists():
                try: os.kill(int(pidfile.read_text()), signal.SIGKILL)
                except ProcessLookupError: pass


def legacy_consent(binary):
    """Protocol-2 backend: no Quit before explicit legacy consent."""
    with tempfile.TemporaryDirectory(prefix="fc-restart-v2-", dir="/tmp") as directory:
        root = Path(directory).resolve(); env = environment(root)
        sockets = root / "runtime/fresh"; sockets.mkdir()
        paths = [sockets / ("legacy." + suffix) for suffix in ("data.sock", "ctrl.sock")]
        listeners = []
        for path in paths:
            listener = socket.socket(socket.AF_UNIX); listener.bind(str(path)); listener.listen(); listener.settimeout(10)
            listeners.append(listener)
        # Isolated helper PID makes liveness deterministic without touching a
        # user process. The mock owns its shutdown too.
        sleeper = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(40)"])
        pidfile = sockets / "legacy.pid"; pidfile.write_text(str(sleeper.pid))
        received, errors = [], []

        def server():
            try:
                # First (unconfirmed) probe, then confirmed v4 -> v2 negotiation.
                for _ in range(3):
                    with listeners[0].accept()[0] as data, listeners[1].accept()[0] as control:
                        control.settimeout(8)
                        reader = control.makefile("rb")
                        hello = json.loads(reader.readline())
                        if hello["protocol_version"] == 4:
                            reply = dict(type="version_mismatch", server_version="0.2.3", client_version="0.5.2",
                                         action="upgrade_server", message="Protocol version mismatch: server=2, client=4")
                        else:
                            assert hello["protocol_version"] == 2
                            reply = dict(type="hello", protocol_version=2, server_version="0.2.3", session_id="legacy")
                        control.sendall((json.dumps(reply) + "\n").encode())
                        line = reader.readline()
                        if line:
                            received.append(json.loads(line)["type"])
                            assert received == ["quit"]
                            sleeper.terminate(); sleeper.wait(timeout=3)
                            pidfile.unlink()
                            for path in paths: path.unlink()
                        reader.close()
            except Exception as error: errors.append(error)

        worker = threading.Thread(target=server, daemon=True); worker.start()
        try:
            result = prepare(binary, root, env, "legacy")
            assert result.returncode == 20, result.stderr
            assert sleeper.poll() is None and not received, "Legacy backend stopped without consent"
            result = prepare(binary, root, env, "legacy", legacy=True)
            assert result.returncode == 0, result.stderr
            worker.join(5)
            assert not worker.is_alive() and not errors and received == ["quit"], errors
            print("PASS legacy restart requires opt-in, negotiates old protocol and waits for shutdown")
        finally:
            if sleeper.poll() is None: sleeper.terminate(); sleeper.wait(timeout=3)
            for listener in listeners: listener.close()


def forced(binary, root, env, *flags, timeout=45):
    result = subprocess.run([str(binary), "--cmd", "session", "prepare-restart", "restart-test", "--force", *flags],
                            cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
    report = None
    for line in reversed(result.stdout.decode().splitlines()):
        if line.startswith("{"):
            report = json.loads(line); break
    return result, report


def session_files(root):
    """What the backend left in the runtime directory, apart from the startup lock."""
    runtime = root / "runtime/fresh"
    return sorted(p.name for p in runtime.iterdir() if p.name.startswith("restart-test") and not p.name.endswith(".start.lock")) if runtime.exists() else []


def forced_restart(binary):
    """--force restarts a backend that is shared, frozen or gone, and only ever signals that backend."""
    with tempfile.TemporaryDirectory(prefix="fc-force-", dir="/tmp") as directory:
        root = Path(directory).resolve()
        env = environment(root)
        source = root / "source.txt"; source.write_text("ORIGINAL\n")
        pidfile = root / "runtime/fresh/restart-test.pid"
        client = None
        stranger = None
        frozen = None
        try:
            def start(text):
                opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                        cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
                assert opened.returncode == 0, opened.stderr
                attached = Client(binary, root, env, "restart-test")
                attached.wait_text(b"ORIGINAL")
                os.write(attached.master, text)
                attached.wait_text(text)
                return int(pidfile.read_text()), attached

            # Shared: --unless-shared leaves it running (21); plain --force takes a
            # SIGTERM checkpoint, so the dirty text comes back.
            pid, client = start(b"FORCE_SHARED_")
            result, _ = forced(binary, root, env, "--unless-shared")
            assert result.returncode == 21, result
            os.kill(pid, 0)
            result, report = forced(binary, root, env)
            assert result.returncode == 0, result.stderr
            assert report == {"forced": True, "checkpoint": "signal"}, report
            eventually(lambda: subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode != 0)
            # The attached terminal is told the backend went away; read its output so it can exit.
            eventually(lambda: (client.pump(0.05), client.process.poll() is not None)[1])
            client = None
            assert session_files(root) == [], session_files(root)
            assert source.read_text() == "ORIGINAL\n", "A forced restart saved over the original file"
            client = Client(binary, root, env, "restart-test")
            opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            client.wait_text(b"FORCE_SHARED_")
            client.detach(); client = None
            print("PASS --force stops a shared backend with a signal checkpoint; --unless-shared leaves it running")

            # Frozen: no handshake (open-location exits 22), SIGTERM can't run, so
            # SIGKILL ends it and the last recovery save restores the text.
            pid = int(pidfile.read_text())
            client = Client(binary, root, env, "restart-test")
            opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            client.wait_text(b"FORCE_SHARED_")
            client.pump(0.5)
            os.write(client.master, b"frozen_dirty_")
            client.wait_text(b"frozen_dirty_")
            client.pump(3)  # one 2-second recovery save
            client.detach(); client = None
            os.kill(pid, signal.SIGSTOP); frozen = pid
            located = subprocess.run([str(binary), "--cmd", "session", "open-location", "restart-test", "-", str(root), "-"],
                                     cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=30)
            assert located.returncode == 22 and b"restart the editor backend" in located.stderr, located
            started = time.monotonic()
            result, report = forced(binary, root, env)
            assert result.returncode == 0, result.stderr
            assert report == {"forced": True, "checkpoint": "recovery"}, report
            assert time.monotonic() - started < 30
            frozen = None
            eventually(lambda: subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode != 0)
            assert session_files(root) == [], session_files(root)
            client = Client(binary, root, env, "restart-test")
            opened = subprocess.run([str(binary), "--cmd", "session", "open-file", "restart-test", str(source)],
                                    cwd=root, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=15)
            assert opened.returncode == 0, opened.stderr
            client.wait_text(b"frozen_dirty_")
            client.detach(); client = None
            print("PASS --force kills a frozen backend, removes its sockets and restores its recovery save")

            # A PID marker naming a reused PID: that process is never signalled.
            pid = int(pidfile.read_text())
            os.kill(pid, signal.SIGKILL)
            eventually(lambda: subprocess.run(["kill", "-0", str(pid)], capture_output=True).returncode != 0)
            stranger = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            pidfile.write_text(str(stranger.pid))
            result, report = forced(binary, root, env)
            assert result.returncode == 0, result.stderr
            assert stranger.poll() is None, "A process that only shared the PID was signalled"
            assert session_files(root) == [], session_files(root)
            print("PASS --force never signals a process that only holds the PID marker, and clears stale files")
        finally:
            if frozen:
                try: os.kill(frozen, signal.SIGKILL)
                except ProcessLookupError: pass
            if stranger and stranger.poll() is None: stranger.kill(); stranger.wait(timeout=3)
            if client: client.stop()
            if pidfile.exists():
                try:
                    pid = int(pidfile.read_text())
                    if stranger is None or pid != stranger.pid: os.kill(pid, signal.SIGKILL)
                except (ProcessLookupError, ValueError): pass


if __name__ == "__main__":
    binary = Path(sys.argv[1]).resolve()
    real_restart(binary)
    legacy_consent(binary)
    forced_restart(binary)
