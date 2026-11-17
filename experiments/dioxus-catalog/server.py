"""Run a separate Bjorn daemon for the Dioxus experiment."""
import json
import os
from pathlib import Path
import socket
import sys

root = Path(os.environ.get("BJORN_POC_DATA_DIR", Path.home() / "Library/Application Support/Bjorn Dioxus POC"))
media = root / "server-media"
settings = root / "server-settings.json"
root.mkdir(parents=True, exist_ok=True)
media.mkdir(exist_ok=True)
if not settings.exists():
    descriptor = os.open(settings, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(descriptor, "w") as file:
        json.dump({"root_path": str(media.resolve()), "library_name": "Bjorn POC", "server_id": "bjorn-poc", "enabled": True}, file)

for port in (18081, 18082):
    with socket.socket() as check:
        check.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            check.bind(("127.0.0.1", port))
        except OSError as error:
            sys.exit(f"A porta {port} já está em uso: {error}")

environment = os.environ.copy()
environment.update({
    "BJORN_CONFIG_PATH": str(settings),
    "BJORN_PYTHON": sys.executable,
    "BJORN_MEDIA_PORT": "18081",
    "BJORN_MEDIA_HOST": "127.0.0.1",
    "BJORN_ADMIN_PORT": "18082",
    "BJORN_DISABLE_DISCOVERY": "1",
})
environment.setdefault("BJORN_NETWORK_STATE", str(Path.home() / "Library/Application Support/Bjorn Server/runtime/network-state.json"))
daemon = Path(__file__).resolve().parents[2] / "bjorn-server/daemon.py"
os.execve(sys.executable, [sys.executable, str(daemon)], environment)
