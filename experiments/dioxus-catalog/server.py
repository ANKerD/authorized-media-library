"""Run a separate Bjorn daemon for the Dioxus experiment."""
import json
import hashlib
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import uuid

root = Path(os.environ.get("BJORN_POC_DATA_DIR", Path.home() / "Library/Application Support/Bjorn Dioxus POC"))
media = root / "server-media"
settings = root / "server-settings.json"
root.mkdir(parents=True, exist_ok=True)
media.mkdir(exist_ok=True)
if not settings.exists():
    descriptor = os.open(settings, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w") as file:
        json.dump({"root_path": str(media.resolve()), "library_name": "Bjorn POC", "server_id": str(uuid.uuid4()), "enabled": True}, file)

lan_enabled = os.environ.get("BJORN_POC_LAN") == "1"
if lan_enabled:
    print("A API de mídia da POC estará acessível pela rede sem autenticação.", file=sys.stderr, flush=True)

for port in (18081, 18082):
    with socket.socket() as check:
        check.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            check.bind(("0.0.0.0" if lan_enabled and port == 18081 else "127.0.0.1", port))
        except OSError as error:
            sys.exit(f"A porta {port} já está em uso: {error}")

environment = os.environ.copy()
environment.update({
    "BJORN_CONFIG_PATH": str(settings),
    "BJORN_PYTHON": sys.executable,
    "BJORN_MEDIA_PORT": "18081",
    "BJORN_MEDIA_HOST": "0.0.0.0" if lan_enabled else "127.0.0.1",
    "BJORN_ADMIN_PORT": "18082",
    "BJORN_DISABLE_DISCOVERY": "0" if lan_enabled else "1",
    "BJORN_POC_DISCOVERY": "1",
})
if "BJORN_NETWORK_STATE" not in environment:
    environment["BJORN_NETWORK_STATE"] = str(root / "network-state.json")
    Path(environment["BJORN_NETWORK_STATE"]).unlink(missing_ok=True)
    swiftc = shutil.which("swiftc") if sys.platform == "darwin" else None
    source = Path(__file__).with_name("network-state.swift")
    try:
        digest = hashlib.sha256(source.read_bytes()).hexdigest()[:16]
        monitor = root / f"network-monitor-{digest}"
        if not monitor.is_file():
            if not swiftc: raise OSError("swiftc não encontrado")
            with tempfile.TemporaryDirectory(dir=root) as temporary:
                binary = Path(temporary) / "network-monitor"
                subprocess.run([swiftc, "-O", str(source), "-o", str(binary)], check=True, capture_output=True, timeout=120)
                os.replace(binary, monitor)
        subprocess.Popen([str(monitor), environment["BJORN_NETWORK_STATE"], str(os.getpid())])
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Monitor de rede da POC não iniciado ({error}); transferências aguardam confirmação.", file=sys.stderr, flush=True)
daemon = Path(__file__).resolve().parents[2] / "bjorn-server/daemon.py"
os.execve(sys.executable, [sys.executable, str(daemon)], environment)
