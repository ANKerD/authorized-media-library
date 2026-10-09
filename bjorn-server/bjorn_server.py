import json
import os
import re
import subprocess
import sys
import tkinter as tk
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from tkinter import filedialog, messagebox, ttk


DAEMON = "http://127.0.0.1:8082/api/admin"


class BjornServer(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Bjorn Server")
        self.geometry("680x610")
        self.resizable(False, False)
        saved = self.load_settings()
        self.root_path = tk.StringVar(value=saved.get("root_path", ""))
        self.library_name = tk.StringVar(value=saved.get("library_name", "Bjorn"))
        self.server_id = tk.StringVar(value=saved.get("server_id") or saved.get("tunnel_id") or f"server-{uuid.uuid4().hex[:12]}")
        self.control_plane_url = tk.StringVar(value=saved.get("control_plane_url", ""))
        self.tunnel_secret = tk.StringVar(value=self.load_secret(self.server_id.get()) or self.load_secret(saved.get("tunnel_id", "")))
        self.youtube_url = tk.StringVar()
        self.status = tk.StringVar(value="Procurando o daemon…")
        self._build()
        self.protocol("WM_DELETE_WINDOW", self.destroy)
        self.after(100, self.refresh)

    @property
    def config_path(self):
        return Path.home() / "Library" / "Application Support" / "Bjorn Server" / "settings.json"

    def _build(self):
        style = ttk.Style(self); style.configure("Title.TLabel", font=("Helvetica Neue", 22, "bold")); style.configure("Status.TLabel", foreground="#526071")
        frame = ttk.Frame(self, padding=24); frame.pack(fill="both", expand=True)
        ttk.Label(frame, text="Bjorn Server", style="Title.TLabel").grid(row=0, column=0, sticky="w")
        ttk.Label(frame, text="A UI administra o daemon local; ele inicia automaticamente no login.", style="Status.TLabel").grid(row=1, column=0, columnspan=3, sticky="w", pady=(2, 22))
        self._field(frame, "Pasta de mídia", self.root_path, 2, choose=True)
        self._field(frame, "Nome da biblioteca", self.library_name, 3)
        self._field(frame, "URL do Cloud Run", self.control_plane_url, 4)
        self._field(frame, "ID do servidor", self.server_id, 5)
        self._field(frame, "Chave do túnel", self.tunnel_secret, 6, secret=True)
        self._field(frame, "YouTube", self.youtube_url, 7)
        ttk.Button(frame, text="Baixar vídeo ou playlist", command=self.download).grid(row=8, column=1, sticky="w", pady=(6, 0))
        ttk.Label(frame, textvariable=self.status, style="Status.TLabel", wraplength=600).grid(row=9, column=0, columnspan=3, sticky="w", pady=(22, 10))
        ttk.Button(frame, text="Instalar daemon", command=self.install_daemon).grid(row=10, column=0, sticky="w")
        ttk.Button(frame, text="Salvar e iniciar", command=self.start).grid(row=10, column=1, sticky="w", padx=(8, 0))
        ttk.Button(frame, text="Parar biblioteca", command=self.stop).grid(row=10, column=2, sticky="w", padx=(8, 0))
        ttk.Button(frame, text="Reiniciar daemon", command=self.restart).grid(row=11, column=0, sticky="w", pady=(10, 0))
        ttk.Button(frame, text="Atualizar estado", command=self.refresh).grid(row=11, column=1, sticky="w", padx=(8, 0), pady=(10, 0))
        ttk.Label(frame, text="Reinicie o daemon após atualizar o código do Bjorn Server.", style="Status.TLabel").grid(row=12, column=0, columnspan=3, sticky="w", pady=(18, 0))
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

    def runtime(self):
        folder, python = Path(__file__).parent, Path(__file__).parent / ".venv" / "bin" / "python"
        if not python.exists(): subprocess.run([sys.executable, "-m", "venv", str(folder / ".venv")], check=True)
        if subprocess.run([str(python), "-c", "import fastapi, uvicorn, yt_dlp, zeroconf, websockets"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
            subprocess.run([str(python), "-m", "pip", "install", "-r", "requirements.txt"], cwd=folder, check=True)
        return python

    def request(self, path, method="GET", payload=None):
        data = json.dumps(payload).encode() if payload is not None else None
        request = urllib.request.Request(DAEMON + path, data=data, method=method, headers={"Content-Type": "application/json"} if data else {})
        try:
            with urllib.request.urlopen(request, timeout=4) as response: return json.load(response)
        except urllib.error.HTTPError as error:
            try: raise RuntimeError(json.load(error).get("detail", error.reason))
            except json.JSONDecodeError: raise RuntimeError(error.reason)

    def choose_folder(self):
        if folder := filedialog.askdirectory(title="Escolha a pasta da biblioteca"): self.root_path.set(folder)

    def install_daemon(self):
        try:
            self.status.set("Instalando o daemon…"); self.update_idletasks()
            self.runtime()
            subprocess.run([str(Path(__file__).parent / "install-daemon.sh")], check=True)
            self.refresh()
        except Exception as error: messagebox.showerror("Bjorn Server", str(error))

    def payload(self):
        server_id = self.server_id.get().strip().lower()
        if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,127}", server_id): raise ValueError("O ID deve ter letras minúsculas, números, hífen ou sublinhado.")
        self.server_id.set(server_id)
        return {"root_path": self.root_path.get(), "library_name": self.library_name.get(), "server_id": server_id, "control_plane_url": self.control_plane_url.get(), "tunnel_secret": self.tunnel_secret.get()}

    def start(self):
        try:
            self.request("/config", "PUT", self.payload())
            self.status.set("Iniciando Bonjour e túnel remoto…")
            self.after(700, self.refresh)
        except Exception as error: messagebox.showerror("Bjorn Server", str(error))

    def stop(self):
        try:
            self.request("/stop", "POST")
            self.refresh()
        except Exception as error: messagebox.showerror("Bjorn Server", "Instale o daemon antes de administrar a biblioteca.\n\n" + str(error))

    def restart(self):
        try:
            self.request("/restart", "POST")
            self.status.set("Reiniciando daemon para carregar o código atualizado…")
            self.after(1200, self.refresh)
        except Exception as error: messagebox.showerror("Bjorn Server", "Instale o daemon antes de reiniciá-lo.\n\n" + str(error))

    def download(self):
        if not messagebox.askokcancel("Baixar do YouTube", "Baixar este vídeo ou playlist para sua pasta de mídia?"): return
        try:
            self.request("/download", "POST", {"url": self.youtube_url.get().strip()})
            self.status.set("Baixando do YouTube…")
            self.after(1000, self.refresh)
        except Exception as error: messagebox.showerror("Bjorn Server", str(error))

    def refresh(self):
        try:
            state = self.request("/status")
            config = state["config"]
            if config["root_path"] and not self.root_path.get(): self.root_path.set(config["root_path"])
            self.status.set(state["download_status"] or ("Online — Bonjour local e túnel Cloud Run ativos" if state["running"] and config["control_plane_url"] else "Online — detectável automaticamente pelo Bjorn Client" if state["running"] else "Biblioteca parada"))
        except Exception:
            self.status.set("Daemon não instalado ou ainda iniciando — use “Instalar daemon”.")


if __name__ == "__main__": BjornServer().mainloop()
