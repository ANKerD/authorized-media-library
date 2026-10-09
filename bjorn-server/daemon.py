import json
import os
import re
import subprocess
import sys
import threading
from pathlib import Path
from urllib.parse import urlparse

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel


SERVER_DIR = Path(__file__).parent
PYTHON = str(SERVER_DIR / ".venv" / "bin" / "python") if (SERVER_DIR / ".venv" / "bin" / "python").exists() else sys.executable
CONFIG_PATH = Path.home() / "Library" / "Application Support" / "Bjorn Server" / "settings.json"
YOUTUBE_HOSTS = {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"}


class ConfigInput(BaseModel):
    root_path: str
    library_name: str
    server_id: str
    control_plane_url: str = ""
    tunnel_secret: str = ""


class BjornDaemon:
    def __init__(self):
        self.lock = threading.RLock()
        self.process: subprocess.Popen | None = None
        self.download_status = ""

    def settings(self):
        try:
            return json.loads(CONFIG_PATH.read_text())
        except Exception:
            return {}

    def secret(self, server_id: str) -> str:
        result = subprocess.run(["security", "find-generic-password", "-s", "Bjorn Server Tunnel", "-a", server_id, "-w"], capture_output=True, text=True)
        return result.stdout.strip() if not result.returncode else ""

    def save(self, value: ConfigInput, enabled: bool):
        root = Path(value.root_path).expanduser().resolve()
        server_id = value.server_id.strip().lower()
        if not root.is_dir() or not value.library_name.strip():
            raise ValueError("Preencha uma pasta existente e o nome da biblioteca.")
        if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,127}", server_id):
            raise ValueError("O ID deve ter letras minúsculas, números, hífen ou sublinhado.")
        remote = [value.control_plane_url.strip(), value.tunnel_secret.strip() or self.secret(server_id)]
        if any(remote) and not all(remote):
            raise ValueError("Para o fallback remoto, preencha URL do Cloud Run e chave do túnel.")
        CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
        CONFIG_PATH.write_text(json.dumps({"root_path": str(root), "library_name": value.library_name.strip(), "server_id": server_id, "control_plane_url": remote[0], "enabled": enabled}))
        os.chmod(CONFIG_PATH, 0o600)
        if value.tunnel_secret.strip():
            subprocess.run(["security", "add-generic-password", "-U", "-s", "Bjorn Server Tunnel", "-a", server_id, "-w", value.tunnel_secret.strip()], check=True)

    def stop(self):
        with self.lock:
            if self.process and self.process.poll() is None:
                self.process.terminate()
                try: self.process.wait(timeout=5)
                except subprocess.TimeoutExpired: self.process.kill()
            self.process = None

    def start(self):
        with self.lock:
            settings = self.settings()
            if not settings.get("enabled", bool(settings.get("root_path"))):
                return
            root = Path(settings.get("root_path", "")).expanduser()
            if not root.is_dir():
                self.download_status = "Escolha uma pasta de mídia válida na UI do Bjorn Server."
                return
            self.stop()
            server_id = settings.get("server_id", "")
            environment = os.environ | {"MEDIA_ROOT": str(root.resolve()), "LIBRARY_NAME": settings.get("library_name", "Bjorn"), "BJORN_SERVER_ID": server_id, "PORT": "8081"}
            if control_url := settings.get("control_plane_url", ""):
                environment |= {"CONTROL_PLANE_URL": control_url, "BJORN_TUNNEL_SECRET": self.secret(server_id)}
            self.process = subprocess.Popen([PYTHON, "-m", "uvicorn", "core:app_from_env", "--factory", "--host", "0.0.0.0", "--port", "8081", "--log-level", "warning"], cwd=SERVER_DIR, env=environment)

    def configure(self, value: ConfigInput):
        with self.lock:
            self.save(value, enabled=True)
            self.start()

    def disable(self):
        with self.lock:
            settings = self.settings(); settings["enabled"] = False
            CONFIG_PATH.write_text(json.dumps(settings)); os.chmod(CONFIG_PATH, 0o600)
            self.stop()

    def status(self):
        settings = self.settings()
        return {"running": bool(self.process and self.process.poll() is None), "pid": self.process.pid if self.process and self.process.poll() is None else None, "download_status": self.download_status, "config": {key: settings.get(key, "") for key in ("root_path", "library_name", "server_id", "control_plane_url")}}

    def download(self, url: str):
        settings = self.settings()
        root = Path(settings.get("root_path", "")).expanduser()
        parsed = urlparse(url)
        if not root.is_dir() or parsed.scheme != "https" or parsed.hostname not in YOUTUBE_HOSTS:
            raise ValueError("Escolha uma pasta de mídia e informe uma URL HTTPS do YouTube.")
        self.download_status = "Baixando do YouTube…"
        threading.Thread(target=self._download, args=(root, url), daemon=True).start()

    def _download(self, root: Path, url: str):
        result = subprocess.run([PYTHON, "-m", "yt_dlp", "--no-progress", "--no-warnings", "--format", "best[ext=mp4]/best", "--paths", str(root), url], text=True, capture_output=True)
        self.download_status = "Download concluído." if not result.returncode else next((line for line in reversed(result.stderr.splitlines()) if line.strip()), "Não foi possível baixar o vídeo.")


daemon = BjornDaemon()
app = FastAPI(title="Bjorn Server Daemon")


@app.on_event("startup")
def startup():
    daemon.start()


@app.on_event("shutdown")
def shutdown():
    daemon.stop()


@app.get("/api/admin/status")
def status():
    return daemon.status()


@app.put("/api/admin/config")
def configure(value: ConfigInput):
    try:
        daemon.configure(value)
        return daemon.status()
    except ValueError as error:
        raise HTTPException(422, str(error))


@app.post("/api/admin/stop")
def stop():
    daemon.disable()
    return daemon.status()


@app.post("/api/admin/download")
def download(payload: dict[str, str]):
    try:
        daemon.download(payload.get("url", ""))
        return daemon.status()
    except ValueError as error:
        raise HTTPException(422, str(error))


@app.post("/api/admin/restart")
def restart():
    def replace_process():
        daemon.stop()
        os.execv(PYTHON, [PYTHON, str(SERVER_DIR / "daemon.py")])
    threading.Timer(0.2, replace_process).start()
    return {"ok": True}


if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="127.0.0.1", port=8082, log_level="warning")
