import json
import os
import re
import subprocess
import sys
import threading
import tkinter as tk
import urllib.request
import uuid
from pathlib import Path
from tkinter import filedialog, messagebox, ttk
from urllib.parse import urlparse

class BjornServer(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Bjorn Server")
        self.geometry("640x560")
        self.resizable(False, False)
        self.process = None
        self.config_path = Path.home() / "Library" / "Application Support" / "Bjorn Server" / "settings.json"
        saved = self.load_settings()
        self.root_path = tk.StringVar(value=saved.get("root_path", ""))
        self.library_name = tk.StringVar(value=saved.get("library_name", "Bjorn"))
        self.server_id = tk.StringVar(value=os.environ.get("BJORN_SERVER_ID", saved.get("server_id") or saved.get("tunnel_id") or f"server-{uuid.uuid4().hex[:12]}"))
        self.control_plane_url = tk.StringVar(value=os.environ.get("CONTROL_PLANE_URL", saved.get("control_plane_url", "")))
        self.tunnel_secret = tk.StringVar(value=os.environ.get("BJORN_TUNNEL_SECRET", self.load_secret(self.server_id.get()) or self.load_secret(saved.get("tunnel_id", ""))))
        self.youtube_url = tk.StringVar()
        self.status = tk.StringVar(value="Parado")
        self._build()
        self.protocol("WM_DELETE_WINDOW", self.close)

    def _build(self):
        style = ttk.Style(self); style.configure("Title.TLabel", font=("Helvetica Neue", 22, "bold")); style.configure("Status.TLabel", foreground="#526071")
        frame = ttk.Frame(self, padding=24); frame.pack(fill="both", expand=True)
        ttk.Label(frame, text="Bjorn Server", style="Title.TLabel").grid(row=0, column=0, sticky="w")
        ttk.Label(frame, text="Direto na rede local; Cloud Run é o fallback remoto.", style="Status.TLabel").grid(row=1, column=0, columnspan=3, sticky="w", pady=(2, 22))
        self._field(frame, "Pasta de mídia", self.root_path, 2, choose=True)
        self._field(frame, "Nome da biblioteca", self.library_name, 3)
        self._field(frame, "URL do Cloud Run", self.control_plane_url, 4)
        self._field(frame, "ID do servidor", self.server_id, 5)
        self._field(frame, "Chave do túnel", self.tunnel_secret, 6, secret=True)
        self._field(frame, "YouTube", self.youtube_url, 7)
        self.download_button = ttk.Button(frame, text="Baixar vídeo ou playlist", command=self.download)
        self.download_button.grid(row=8, column=1, sticky="w", pady=(6, 0))
        ttk.Label(frame, textvariable=self.status, style="Status.TLabel").grid(row=9, column=0, columnspan=3, sticky="w", pady=(22, 10))
        self.start_button = ttk.Button(frame, text="Iniciar servidor", command=self.start)
        self.start_button.grid(row=10, column=0, sticky="w")
        self.stop_button = ttk.Button(frame, text="Parar", command=self.stop, state="disabled")
        self.stop_button.grid(row=10, column=1, sticky="w", padx=(8, 0))
        ttk.Label(frame, text="O Bjorn Client usa Bonjour na LAN e o túnel fora dela.", style="Status.TLabel").grid(row=11, column=0, columnspan=3, sticky="w", pady=(18, 0))
        frame.columnconfigure(1, weight=1)

    def _field(self, frame, label, variable, row, choose=False, secret=False):
        ttk.Label(frame, text=label).grid(row=row, column=0, sticky="w", pady=6)
        ttk.Entry(frame, textvariable=variable, width=52, show="•" if secret else "").grid(row=row, column=1, sticky="ew", pady=6)
        if choose: ttk.Button(frame, text="Escolher", command=self.choose_folder).grid(row=row, column=2, padx=(8, 0))

    def load_settings(self):
        try: return json.loads(self.config_path.read_text())
        except Exception: return {}

    def load_secret(self, account):
        if not account: return ""
        result = subprocess.run(["security", "find-generic-password", "-s", "Bjorn Server Tunnel", "-a", account, "-w"], capture_output=True, text=True)
        return result.stdout.strip() if not result.returncode else ""

    def save_settings(self):
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        self.config_path.write_text(json.dumps({"root_path": self.root_path.get(), "library_name": self.library_name.get(), "server_id": self.server_id.get(), "control_plane_url": self.control_plane_url.get()}))
        os.chmod(self.config_path, 0o600)
        if self.tunnel_secret.get(): subprocess.run(["security", "add-generic-password", "-U", "-s", "Bjorn Server Tunnel", "-a", self.server_id.get(), "-w", self.tunnel_secret.get()], check=True)

    def choose_folder(self):
        folder = filedialog.askdirectory(title="Escolha a pasta da biblioteca")
        if folder: self.root_path.set(folder)

    def download(self):
        root, url = Path(self.root_path.get()).expanduser().resolve(), self.youtube_url.get().strip()
        if not root.is_dir() or urlparse(url).scheme != "https" or urlparse(url).hostname not in {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"}:
            messagebox.showerror("Bjorn Server", "Escolha uma pasta de mídia e informe uma URL HTTPS do YouTube.")
            return
        if not messagebox.askokcancel("Baixar do YouTube", "Baixar este vídeo ou playlist para sua pasta de mídia?"):
            return
        self.download_button.configure(state="disabled"); self.status.set("Baixando do YouTube…")
        threading.Thread(target=self._download, args=(self.runtime(), root, url), daemon=True).start()

    def _download(self, python, root, url):
        result = subprocess.run([str(python), "-m", "yt_dlp", "--no-progress", "--no-warnings", "--format", "best[ext=mp4]/best", "--paths", str(root), url], text=True, capture_output=True)
        detail = "Download concluído — atualize a biblioteca no iPhone." if not result.returncode else next((line for line in reversed(result.stderr.splitlines()) if line.strip()), "Não foi possível baixar o vídeo.")
        self.after(0, lambda: self.download_finished(detail, bool(result.returncode)))

    def download_finished(self, detail, failed):
        self.download_button.configure(state="normal"); self.status.set(detail)
        if failed: messagebox.showerror("Bjorn Server", detail)

    def start(self):
        try:
            root = Path(self.root_path.get()).expanduser().resolve()
            name = self.library_name.get().strip()
            if not root.is_dir() or not name: raise ValueError("Preencha uma pasta existente e o nome da biblioteca.")
            server_id = self.server_id.get().strip().lower()
            if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,127}", server_id): raise ValueError("O ID deve ter letras minúsculas, números, hífen ou sublinhado.")
            self.server_id.set(server_id)
            remote = [self.control_plane_url.get().strip(), self.tunnel_secret.get().strip()]
            if any(remote) and not all(remote): raise ValueError("Para o fallback remoto, preencha URL do Cloud Run e chave do túnel.")
            self.save_settings()
            python = self.runtime()
            environment = os.environ | {"MEDIA_ROOT": str(root), "LIBRARY_NAME": name, "BJORN_SERVER_ID": server_id, "PORT": "8081"}
            if all(remote): environment |= {"CONTROL_PLANE_URL": remote[0], "BJORN_TUNNEL_SECRET": remote[1]}
            self.process = subprocess.Popen([str(python), "-m", "uvicorn", "core:app_from_env", "--factory", "--host", "0.0.0.0", "--port", "8081", "--log-level", "warning"], cwd=Path(__file__).parent, env=environment)
            self.status.set("Iniciando Bonjour e túnel remoto…" if all(remote) else "Iniciando e anunciando na rede local…")
            self.start_button.configure(state="disabled"); self.stop_button.configure(state="normal")
            self.after(800, self.started)
        except Exception as error: messagebox.showerror("Bjorn Server", str(error))

    def runtime(self):
        folder = Path(__file__).parent
        python = folder / ".venv" / "bin" / "python"
        if not python.exists():
            subprocess.run([sys.executable, "-m", "venv", str(folder / ".venv")], check=True)
        if subprocess.run([str(python), "-c", "import yt_dlp, zeroconf, websockets"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
            subprocess.run([str(python), "-m", "pip", "install", "-r", "requirements.txt"], cwd=folder, check=True)
        return python

    def started(self):
        try:
            if not self.process or self.process.poll() is not None:
                self.status.set("Não foi possível iniciar o servidor")
                return
            urllib.request.urlopen("http://127.0.0.1:8081/api/health", timeout=1)
            self.status.set("Online — Bonjour local e túnel Cloud Run ativos" if self.control_plane_url.get().strip() else "Online — detectável automaticamente pelo Bjorn Client")
        except Exception: self.after(800, self.started)

    def stop(self):
        if self.process: self.process.terminate()
        self.process = None; self.status.set("Parado"); self.start_button.configure(state="normal"); self.stop_button.configure(state="disabled")

    def close(self):
        self.stop(); self.destroy()


if __name__ == "__main__": BjornServer().mainloop()
