import os
import subprocess
import sys
import threading
import tkinter as tk
import urllib.request
from pathlib import Path
from tkinter import filedialog, messagebox, ttk
from urllib.parse import urlparse

class BjornServer(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Bjorn Server")
        self.geometry("640x500")
        self.resizable(False, False)
        self.process = None
        self.root_path = tk.StringVar()
        self.owner_id = tk.StringVar(value="bjorn-library")
        self.control_plane = tk.StringVar(value="https://authorized-media-library-kxk5khqb4q-rj.a.run.app")
        self.node_url = tk.StringVar(value="http://")
        self.youtube_url = tk.StringVar()
        self.status = tk.StringVar(value="Parado")
        self._build()
        self.protocol("WM_DELETE_WINDOW", self.close)

    def _build(self):
        style = ttk.Style(self); style.configure("Title.TLabel", font=("Helvetica Neue", 22, "bold")); style.configure("Status.TLabel", foreground="#526071")
        frame = ttk.Frame(self, padding=24); frame.pack(fill="both", expand=True)
        ttk.Label(frame, text="Bjorn Server", style="Title.TLabel").grid(row=0, column=0, sticky="w")
        ttk.Label(frame, text="Sua biblioteca pessoal, servida direto deste Mac.", style="Status.TLabel").grid(row=1, column=0, columnspan=3, sticky="w", pady=(2, 22))
        self._field(frame, "Pasta de mídia", self.root_path, 2, choose=True)
        self._field(frame, "ID da biblioteca", self.owner_id, 3)
        self._field(frame, "Cloud Run", self.control_plane, 4)
        self._field(frame, "URL deste Mac", self.node_url, 5)
        self._field(frame, "YouTube", self.youtube_url, 6)
        self.download_button = ttk.Button(frame, text="Baixar vídeo ou playlist", command=self.download)
        self.download_button.grid(row=7, column=1, sticky="w", pady=(6, 0))
        ttk.Label(frame, textvariable=self.status, style="Status.TLabel").grid(row=8, column=0, columnspan=3, sticky="w", pady=(22, 10))
        self.start_button = ttk.Button(frame, text="Iniciar servidor", command=self.start)
        self.start_button.grid(row=9, column=0, sticky="w")
        self.stop_button = ttk.Button(frame, text="Parar", command=self.stop, state="disabled")
        self.stop_button.grid(row=9, column=1, sticky="w", padx=(8, 0))
        ttk.Label(frame, text="Use uma URL alcançável pelo iPhone na mesma LAN ou VPN.", style="Status.TLabel").grid(row=10, column=0, columnspan=3, sticky="w", pady=(18, 0))
        frame.columnconfigure(1, weight=1)

    def _field(self, frame, label, variable, row, choose=False):
        ttk.Label(frame, text=label).grid(row=row, column=0, sticky="w", pady=6)
        ttk.Entry(frame, textvariable=variable, width=52).grid(row=row, column=1, sticky="ew", pady=6)
        if choose: ttk.Button(frame, text="Escolher", command=self.choose_folder).grid(row=row, column=2, padx=(8, 0))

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
            owner, control, node = self.owner_id.get().strip(), self.control_plane.get().strip().rstrip("/"), self.node_url.get().strip().rstrip("/")
            if not root.is_dir() or not owner or not control.startswith("http") or not node.startswith("http"): raise ValueError("Preencha uma pasta existente, ID e URLs HTTP(S).")
            python = self.runtime()
            environment = os.environ | {"MEDIA_ROOT": str(root), "OWNER_ID": owner, "CONTROL_PLANE_URL": control, "NODE_URL": node}
            self.process = subprocess.Popen([str(python), "-m", "uvicorn", "core:app_from_env", "--factory", "--host", "0.0.0.0", "--port", "8081", "--log-level", "warning"], cwd=Path(__file__).parent, env=environment)
            self.status.set("Iniciando e anunciando o nó…")
            self.start_button.configure(state="disabled"); self.stop_button.configure(state="normal")
            self.after(800, self.started)
        except Exception as error: messagebox.showerror("Bjorn Server", str(error))

    def runtime(self):
        folder = Path(__file__).parent
        python = folder / ".venv" / "bin" / "python"
        if not python.exists():
            subprocess.run([sys.executable, "-m", "venv", str(folder / ".venv")], check=True)
        if subprocess.run([str(python), "-c", "import yt_dlp"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
            subprocess.run([str(python), "-m", "pip", "install", "-r", "requirements.txt"], cwd=folder, check=True)
        return python

    def started(self):
        try:
            if not self.process or self.process.poll() is not None:
                self.status.set("Não foi possível iniciar o servidor")
                return
            urllib.request.urlopen("http://127.0.0.1:8081/api/health", timeout=1)
            self.status.set("Online — biblioteca disponível para o Bjorn Client")
        except Exception: self.after(800, self.started)

    def stop(self):
        if self.process: self.process.terminate()
        self.process = None; self.status.set("Parado"); self.start_button.configure(state="normal"); self.stop_button.configure(state="disabled")

    def close(self):
        self.stop(); self.destroy()


if __name__ == "__main__": BjornServer().mainloop()
