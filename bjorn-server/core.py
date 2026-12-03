import asyncio
import json
import ipaddress
import math
import mimetypes
import os
import re
import shutil
import socket
import signal
import subprocess
import sys
import threading
import time
import tempfile
import sqlite3
import unicodedata
from uuid import UUID, uuid4
from dataclasses import dataclass
from contextlib import contextmanager
from hashlib import sha256
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse, Response
from pydantic import BaseModel, Field, FiniteFloat
from async_upnp_client.aiohttp import AiohttpRequester
from async_upnp_client.client_factory import UpnpFactory
from async_upnp_client.exceptions import UpnpActionResponseError
from async_upnp_client.profiles.dlna import DmrDevice
from async_upnp_client.search import async_search
from zeroconf import ServiceInfo, ServiceStateChange
from zeroconf.asyncio import AsyncServiceBrowser, AsyncServiceInfo, AsyncZeroconf
from aiohttp import ClientSession, ClientTimeout


NETWORK_PAUSED = "Transferências pausadas: rede tarifada, economia de dados ou conexão indisponível."
THUMBNAIL_SLOTS = threading.BoundedSemaphore(2)
AIRPLAY_CACHE_LIMIT = 5 * 1024**3
AIRPLAY_CACHE_GRACE = 24 * 60 * 60


def airplay_cache_entries(root):
    cache = root / ".bjorn-airplay"
    if cache.is_symlink() or not cache.is_dir(): return [], []
    entries, trash = [], []
    for folder in cache.iterdir():
        if folder.is_symlink() or not folder.is_dir(): continue
        if re.fullmatch(r"\.evict-[a-f0-9]{32}", folder.name):
            trash.append(folder)
            continue
        if not re.fullmatch(r"[a-f0-9]{64}", folder.name): continue
        try:
            marker = folder / ".last-access"
            if marker.is_symlink(): continue
            if not marker.exists(): marker.touch(exist_ok=True)
            last_access = marker.stat().st_mtime
            size = 0
            for path, _, files in os.walk(folder, followlinks=False):
                for name in files:
                    file = Path(path) / name
                    if not file.is_symlink(): size += file.stat().st_size
            entries.append((last_access, folder, size))
        except OSError:
            continue
    return entries, trash


async def clean_airplay_cache(root, tasks):
    cache = root / ".bjorn-airplay"
    try:
        entries, trash = await asyncio.to_thread(airplay_cache_entries, root)
        for folder in trash:
            if not cache.is_symlink() and not folder.is_symlink():
                await asyncio.to_thread(shutil.rmtree, folder, ignore_errors=True)
        total = sum(size for _, _, size in entries)
        for _, folder, size in sorted(entries):
            if total <= AIRPLAY_CACHE_LIMIT: break
            if cache.is_symlink() or folder.is_symlink(): continue
            try:
                marker = folder / ".last-access"
                if marker.is_symlink() or time.time() - marker.stat().st_mtime < AIRPLAY_CACHE_GRACE: continue
                task = tasks.get(folder.name)
                if task is not None and not task.done(): continue
                discarded = cache / (".evict-" + uuid4().hex)
                folder.rename(discarded)
                tasks.pop(folder.name, None)
                total -= size
                await asyncio.to_thread(shutil.rmtree, discarded, ignore_errors=True)
            except OSError:
                continue
    except OSError as error:
        print(f"AirPlay cache cleanup: {error}", file=sys.stderr, flush=True)


def network_blocked():
    path = os.environ.get("BJORN_NETWORK_STATE")
    if not path: return sys.platform == "darwin"
    try:
        state = json.loads(Path(path).read_text())
        return state["blocked"] is not False or not 0 <= time.time() - state["updated"] < 5
    except (OSError, ValueError, KeyError, TypeError): return True


def require_network():
    if network_blocked(): raise ValueError(NETWORK_PAUSED)


def network_process(*args, allow_metered=lambda: False, cancelled=lambda: False, **kwargs):
    while network_blocked() and not allow_metered():
        if cancelled(): raise InterruptedError("Transferência interrompida")
        time.sleep(.2)
    if cancelled(): raise InterruptedError("Transferência interrompida")
    process = subprocess.Popen(*args, start_new_session=True, **kwargs)
    def monitor():
        paused = False
        while process.poll() is None:
            if cancelled():
                try:
                    os.killpg(process.pid, signal.SIGCONT)
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError: pass
                return
            blocked = network_blocked() and not allow_metered()
            if blocked != paused:
                try: os.killpg(process.pid, signal.SIGSTOP if blocked else signal.SIGCONT)
                except ProcessLookupError: return
                paused = blocked
            time.sleep(.2)
    threading.Thread(target=monitor, daemon=True).start()
    return process


def network_run(command, timeout=None, allow_metered=lambda: False):
    with network_process(command, allow_metered=allow_metered, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as process:
        try: stdout, stderr = process.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            raise
        return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)


def direct_peer(host):
    try:
        address = ipaddress.ip_address(host.split('%', 1)[0])
        if address.is_loopback: return True
        if sys.platform != 'darwin': return False
        result = subprocess.run(['/sbin/route', '-n', 'get', '-inet6' if address.version == 6 else '-inet', str(address)], capture_output=True, text=True, timeout=2, check=True).stdout
        interface = re.search(r'^\s*interface:\s*(\S+)', result, re.MULTILINE)
        flags = re.search(r'^\s*flags:\s*<([^>]*)>', result, re.MULTILINE)
        return bool(interface and flags and 'GATEWAY' not in flags.group(1).split(',') and (re.fullmatch(r'(?:en|bridge|ap|awdl|llw)\d+', interface.group(1)) or (interface.group(1) == 'lo0' and 'LOCAL' in flags.group(1).split(','))))
    except (ValueError, OSError, subprocess.SubprocessError): return False


class NetworkTransferGuard:
    def __init__(self, app): self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http": return await self.app(scope, receive, send)
        client = scope.get("client")
        peer = client[0] if client else ''
        # Only a directly attached peer may bypass the expensive-network block.
        direct = await asyncio.to_thread(direct_peer, peer) if network_blocked() else False
        if network_blocked() and not direct:
            return await Response(NETWORK_PAUSED, status_code=503, headers={"Retry-After": "30"})(scope, receive, send)
        scope = dict(scope, extensions={k: v for k, v in scope.get("extensions", {}).items() if k != "http.response.pathsend"})
        checked = time.monotonic()
        async def guarded_send(message):
            nonlocal direct, checked
            if network_blocked():
                if not direct or time.monotonic() - checked > 5:
                    direct = await asyncio.to_thread(direct_peer, peer)
                    checked = time.monotonic()
                if not direct: raise ConnectionAbortedError(NETWORK_PAUSED)
            await send(message)
        await self.app(scope, receive, guarded_send)


def track_priority(stream):
    tags = stream.get("tags", {})
    text = " ".join(str(tags.get(key, "")) for key in ("language", "title", "name"))
    text = "".join(c for c in unicodedata.normalize("NFKD", text.casefold()) if not unicodedata.combining(c))
    tokens = set(re.findall(r"[a-z]+", text))
    return 0 if tokens & {"pt", "por", "portugues", "portuguese", "portuguesa", "brazil", "brazilian", "brasileiro", "brasileira", "ptbr"} else 1 if tokens & {"en", "eng", "english", "ingles"} else 2


PROCESSING_EXTENSIONS = {".mkv", ".avi", ".webm", ".flv", ".wmv", ".mpg", ".mpeg", ".ts", ".m2ts", ".mp4", ".mov", ".m4v", ".flac", ".ogg", ".opus", ".wma", ".wav", ".aiff", ".m4a", ".mp3", ".aac"}
PROCESSING_VERSION = 4


def media_type(path: Path):
    return {".m4a": "audio/mp4", ".epub": "application/epub+zip", ".cbz": "application/vnd.comicbook+zip", ".cbr": "application/x-cbr"}.get(path.suffix.lower(), mimetypes.guess_type(path.name)[0] or "application/octet-stream")


def media_processing(root: Path, path: Path, state=None, *, version=None, details=False, problem=None):
    if path.suffix.lower() not in PROCESSING_EXTENSIONS: return {} if details else "ready"
    stat = path.stat()
    signature = [stat.st_size, stat.st_mtime_ns, stat.st_ino]
    record = root / ".bjorn-processing" / (sha256(str(path.relative_to(root)).encode()).hexdigest() + ".json")
    try:
        value = json.loads(record.read_text())
        if value.get("signature") != signature: value = {}
    except (OSError, ValueError, AttributeError): value = {}
    if state is not None:
        record.parent.mkdir(exist_ok=True)
        temporary = record.with_suffix(".tmp")
        temporary.write_text(json.dumps({"signature": signature, "state": state, "version": version if version is not None else value.get("version", 0), **({"problem": problem} if problem else {})}))
        temporary.replace(record)
        return state
    return value if details else value.get("state", "pending")


@dataclass(frozen=True)
class Settings:
    root: Path
    library_name: str
    port: int
    server_id: str = ""

    @classmethod
    def from_env(cls):
        return cls(Path(os.environ["MEDIA_ROOT"]).expanduser().resolve(), os.environ.get("LIBRARY_NAME", "Bjorn"), int(os.environ.get("PORT", "8081")), os.environ.get("BJORN_SERVER_ID", ""))


class OrderInput(BaseModel):
    folder_id: Optional[str] = None
    media_ids: list[str]


class FolderMediaKindInput(BaseModel):
    path: str
    media_kind: str


class PlaybackProgressInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    seconds: FiniteFloat = Field(ge=0)


class DeviceDownloadsInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    media_ids: list[str] = Field(max_length=10_000)


@contextmanager
def sync_database(root: Path):
    path = root / ".bjorn-sync.sqlite3"
    if path.is_symlink(): raise ValueError("Sync database cannot be a symbolic link")
    connection = sqlite3.connect(path, timeout=10)
    os.chmod(path, 0o600)
    connection.execute("PRAGMA journal_mode=WAL")
    connection.execute("CREATE TABLE IF NOT EXISTS playback_progress (id TEXT PRIMARY KEY, seconds REAL NOT NULL)")
    connection.execute("CREATE TABLE IF NOT EXISTS device_downloads (id TEXT PRIMARY KEY, media_ids TEXT NOT NULL)")
    connection.execute("CREATE TABLE IF NOT EXISTS media_identity (server TEXT NOT NULL, path TEXT NOT NULL, identity TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(server, path))")
    connection.execute("CREATE INDEX IF NOT EXISTS media_identity_lookup ON media_identity(server, identity)")
    connection.execute("CREATE TABLE IF NOT EXISTS playlist_jobs (id TEXT PRIMARY KEY, url TEXT NOT NULL, media_kind TEXT NOT NULL, max_height INTEGER, title TEXT NOT NULL DEFAULT '', folder TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'listing', error TEXT NOT NULL DEFAULT '', approved INTEGER NOT NULL DEFAULT 0)")
    if 'approved' not in {row[1] for row in connection.execute('PRAGMA table_info(playlist_jobs)')}:
        connection.execute('ALTER TABLE playlist_jobs ADD COLUMN approved INTEGER NOT NULL DEFAULT 0')
    connection.execute("CREATE TABLE IF NOT EXISTS playlist_items (job_id TEXT NOT NULL, idx INTEGER NOT NULL, title TEXT NOT NULL, url TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', progress REAL NOT NULL DEFAULT 0, approved INTEGER NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '', PRIMARY KEY(job_id, idx))")
    if 'output_path' not in {row[1] for row in connection.execute('PRAGMA table_info(playlist_items)')}:
        connection.execute("ALTER TABLE playlist_items ADD COLUMN output_path TEXT NOT NULL DEFAULT ''")
    if 'dismissed' not in {row[1] for row in connection.execute('PRAGMA table_info(playlist_items)')}:
        connection.execute("ALTER TABLE playlist_items ADD COLUMN dismissed INTEGER NOT NULL DEFAULT 0")
    connection.execute("CREATE TABLE IF NOT EXISTS shared_imports (id TEXT PRIMARY KEY, url TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'queued', attempts INTEGER NOT NULL DEFAULT 0, next_try REAL NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '')")
    columns = {row[1] for row in connection.execute('PRAGMA table_info(shared_imports)')}
    if 'dismissed' not in columns: connection.execute("ALTER TABLE shared_imports ADD COLUMN dismissed INTEGER NOT NULL DEFAULT 0")
    if 'output_paths' not in columns: connection.execute("ALTER TABLE shared_imports ADD COLUMN output_paths TEXT NOT NULL DEFAULT '[]'")
    if 'media_kind' not in columns: connection.execute("ALTER TABLE shared_imports ADD COLUMN media_kind TEXT NOT NULL DEFAULT 'video'")
    if 'max_height' not in columns: connection.execute('ALTER TABLE shared_imports ADD COLUMN max_height INTEGER')
    connection.execute("CREATE TABLE IF NOT EXISTS subtitle_jobs(path TEXT PRIMARY KEY,signature TEXT NOT NULL,state TEXT NOT NULL,error TEXT NOT NULL DEFAULT '',requested INTEGER NOT NULL DEFAULT 0)")
    if 'requested' not in {row[1] for row in connection.execute('PRAGMA table_info(subtitle_jobs)')}:
        connection.execute('ALTER TABLE subtitle_jobs ADD COLUMN requested INTEGER NOT NULL DEFAULT 0')
    subtitle_columns = {row[1] for row in connection.execute('PRAGMA table_info(subtitle_jobs)')}
    for column, default in (('task', 'search'), ('target', 'pt'), ('source', 'auto')):
        if column not in subtitle_columns:
            connection.execute(f"ALTER TABLE subtitle_jobs ADD COLUMN {column} TEXT NOT NULL DEFAULT '{default}'")
    try:
        with connection: yield connection
    finally: connection.close()


def sync_key(*parts):
    return sha256(":".join(parts).encode()).hexdigest()


def media_identity(root: Path, server: str, path: Path, db):
    relative = str(path.relative_to(root))
    stat = path.stat()
    identity = f"{stat.st_dev}:{stat.st_ino}:{getattr(stat, 'st_birthtime', 0)}"
    rows = db.execute("SELECT path, id FROM media_identity WHERE server=? AND identity=?", (server, identity)).fetchall()
    previous = next((row for row in rows if row[0] == relative or not (root / row[0]).exists()), None)
    if previous is None:
        previous = db.execute("SELECT path, id FROM media_identity WHERE server=? AND path=?", (server, relative)).fetchone()
    media_id = previous[1] if previous else sha256(f"{server}:{relative}".encode()).hexdigest()
    if previous and previous[0] != relative:
        db.execute("DELETE FROM media_identity WHERE server=? AND path=?", (server, previous[0]))
    db.execute("INSERT INTO media_identity VALUES (?, ?, ?, ?) ON CONFLICT(server, path) DO UPDATE SET identity=excluded.identity, id=excluded.id", (server, relative, identity, media_id))
    return media_id



def create_app(settings: Settings) -> FastAPI:
    if not settings.root.is_dir(): raise ValueError("MEDIA_ROOT must be an existing directory")
    app = FastAPI(title="Bjorn Server")
    app.add_middleware(NetworkTransferGuard)
    with sync_database(settings.root): pass
    node_id = settings.server_id or sha256(str(settings.root).encode()).hexdigest()
    airplay_tasks = {}
    tv_devices = {}
    bjorn_receivers = {}
    tv_clips = {}
    tv_active_clips = {}
    tv_paused = {}
    tv_clip_dir = tempfile.TemporaryDirectory(prefix="bjorn-tv-")

    def owner(owner_id):
        if owner_id != node_id: raise HTTPException(403, "owner does not match this server")

    @app.get('/bjorn-releases/{relative:path}')
    def release_file(relative: str):
        root = (Path.home() / 'Library/Application Support/Bjorn Releases/local').resolve()
        target = (root / relative).resolve()
        if not target.is_relative_to(root) or not target.is_file(): raise HTTPException(404, 'Arquivo não encontrado')
        return FileResponse(target, headers={'Cache-Control': 'no-cache'})

    class YouTubeImport(BaseModel):
        id: UUID = Field(default_factory=uuid4)
        url: str = Field(max_length=2048)
        media_kind: str = 'video'
        max_height: int | None = Field(default=None, ge=144, le=4320)

    @app.post('/api/import/preview')
    async def preview_import(payload: YouTubeImport):
        from urllib.request import Request, urlopen
        from urllib.error import HTTPError, URLError
        def preview():
            request = Request('http://127.0.0.1:8082/api/admin/imports/preview', data=payload.model_dump_json().encode(), headers={'Content-Type': 'application/json'})
            try:
                with urlopen(request, timeout=180) as response: return json.load(response)
            except HTTPError as error: raise HTTPException(error.code, json.loads(error.read()).get('detail', 'Falha na consulta.'))
            except URLError: raise HTTPException(503, 'Daemon indisponível.')
        return await asyncio.to_thread(preview)

    @app.post("/api/import", status_code=202)
    @app.post("/api/import/youtube", status_code=202)
    async def import_youtube(payload: YouTubeImport):
        from urllib.request import Request, urlopen
        from urllib.error import HTTPError, URLError
        def submit():
            request = Request("http://127.0.0.1:8082/api/admin/imports", data=payload.model_dump_json().encode(), headers={"Content-Type": "application/json"})
            try:
                with urlopen(request, timeout=10) as response: return json.load(response)
            except HTTPError as error:
                raise HTTPException(error.code, json.loads(error.read()).get("detail", "Falha ao importar."))
            except URLError:
                raise HTTPException(503, "Daemon indisponível.")
        return await asyncio.to_thread(submit)

    @app.get("/api/media/{media_id}/progress")
    def get_progress(media_id: str, owner_id: str = Query(min_length=1, max_length=128)):
        owner(owner_id)
        with sync_database(settings.root) as db:
            row = db.execute("SELECT seconds FROM playback_progress WHERE id=?", (sync_key(media_id, owner_id),)).fetchone()
        return {"seconds": row[0] if row else 0}

    @app.put("/api/media/{media_id}/progress")
    def save_progress(media_id: str, payload: PlaybackProgressInput):
        owner(payload.owner_id)
        key = sync_key(media_id, payload.owner_id)
        with sync_database(settings.root) as db:
            db.execute("INSERT INTO playback_progress VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET seconds=excluded.seconds", (key, payload.seconds))
            seconds = db.execute("SELECT seconds FROM playback_progress WHERE id=?", (key,)).fetchone()[0]
        return {"seconds": seconds}

    @app.get("/api/devices/{device_id}/downloads")
    def get_downloads(device_id: str, owner_id: str = Query(min_length=1, max_length=128)):
        owner(owner_id)
        with sync_database(settings.root) as db:
            row = db.execute("SELECT media_ids FROM device_downloads WHERE id=?", (sync_key(owner_id, device_id),)).fetchone()
        return {"media_ids": json.loads(row[0]) if row else [], "configured": row is not None}

    @app.put("/api/devices/{device_id}/downloads")
    def save_downloads(device_id: str, payload: DeviceDownloadsInput):
        owner(payload.owner_id)
        if any(not re.fullmatch(r"[a-f0-9]{64}", media_id) for media_id in payload.media_ids):
            raise HTTPException(422, "invalid media id")
        with sync_database(settings.root) as db:
            db.execute("INSERT INTO device_downloads VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET media_ids=excluded.media_ids", (sync_key(payload.owner_id, device_id), json.dumps(sorted(set(payload.media_ids)))))
        return {"ok": True}

    async def airplay_file(media_id: str, filename: str):
        if not re.fullmatch(r"(?:index|media|audio-\d+|subtitle-\d+)\.m3u8|subtitle-\d+\.vtt|segment-(?:a\d+-)?\d+\.ts", filename):
            raise HTTPException(404, "segment not found")
        items, _ = catalog()
        match = next((item for item in items if item["id"] == media_id and item["content_type"].startswith("video/")), None)
        if not match: raise HTTPException(404, "video not found")
        if match["processing_state"] != "ready": raise HTTPException(409, "Media is still being prepared for iPhone")
        source = match["path"]
        stat = source.stat()
        signature = sha256(f"tracks-v5:{media_id}:{stat.st_size}:{stat.st_mtime_ns}".encode()).hexdigest()
        cache = settings.root / ".bjorn-airplay"
        folder = cache / signature
        if cache.is_symlink() or folder.is_symlink(): raise HTTPException(500, "invalid AirPlay cache")
        folder.mkdir(parents=True, exist_ok=True)
        marker = folder / ".last-access"
        if marker.is_symlink(): raise HTTPException(500, "invalid AirPlay cache marker")
        if not marker.exists() or time.time() - marker.stat().st_mtime >= 60: marker.touch()
        playlist = folder / "index.m3u8"
        if not (folder / "complete").exists():
            if signature in airplay_tasks and airplay_tasks[signature].done():
                airplay_tasks.pop(signature)
            if signature not in airplay_tasks:
                playlist.unlink(missing_ok=True)
                async def generate():
                    ffmpeg = shutil.which("ffmpeg") or next((p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if Path(p).is_file()), None)
                    if not ffmpeg: raise RuntimeError("ffmpeg is not installed")
                    ffprobe = str(Path(ffmpeg).with_name("ffprobe"))
                    probe = await asyncio.create_subprocess_exec(ffprobe, "-v", "error", "-show_streams", "-show_format", "-of", "json", str(source), stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
                    data, _ = await probe.communicate()
                    if probe.returncode: raise RuntimeError("video probe failed")
                    info = json.loads(data)
                    streams = info["streams"]
                    codec = next(s["codec_name"] for s in streams if s["codec_type"] == "video")
                    audios = sorted((s for s in streams if s["codec_type"] == "audio"), key=lambda s: not s.get("disposition", {}).get("default"))
                    subtitles = sorted((s for s in streams if s["codec_type"] == "subtitle"), key=track_priority)
                    if any(s["codec_name"] not in {"mov_text", "subrip", "ass", "ssa", "webvtt", "text"} for s in subtitles):
                        raise RuntimeError("image subtitles require manual conversion; originals preserved")
                    duration = float(info["format"]["duration"])
                    if not math.isfinite(duration) or duration <= 0: raise RuntimeError("invalid video duration")
                    folder.mkdir(parents=True, exist_ok=True)
                    playlist.unlink(missing_ok=True)
                    # Extract text tracks without burning them into the video or losing selection.
                    extract = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", str(source)]
                    for i, stream in enumerate(subtitles):
                        extract += ["-map", f"0:{stream['index']}", "-c:s", "webvtt", str(folder / f"subtitle-{i}.vtt")]
                    if subtitles:
                        extraction = await asyncio.create_subprocess_exec(*extract, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
                        try:
                            _, error = await extraction.communicate()
                            if extraction.returncode: raise RuntimeError(error.decode(errors="replace")[-500:])
                        finally:
                            if extraction.returncode is None: extraction.terminate(); await extraction.wait()
                    command = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", str(source), "-map", "0:v:0", "-map", f"0:{audios[0]['index']}" if audios else "0:a:0?", "-c:v", "copy" if codec == "h264" else "libx264"]
                    if codec != "h264": command += ["-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p", "-threads", "2", "-force_key_frames", "expr:gte(t,n_forced*4)"]
                    hls = ["-muxdelay", "0", "-muxpreload", "0", "-hls_time", "4", "-hls_list_size", "0", "-hls_playlist_type", "event", "-hls_flags", "independent_segments+temp_file"]
                    command += ["-c:a", "aac", "-b:a", "192k", "-ac", "2", *hls, "-hls_segment_filename", str(folder / "segment-%05d.ts"), str(folder / "media.m3u8")]
                    for i, stream in enumerate(audios[1:], 1):
                        command += ["-map", f"0:{stream['index']}", "-c:a", "aac", "-b:a", "192k", "-ac", "2", *hls, "-hls_segment_filename", str(folder / f"segment-a{i}-%05d.ts"), str(folder / f"audio-{i}.m3u8")]
                    process = await asyncio.create_subprocess_exec(*command, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
                    communication = asyncio.create_task(process.communicate())
                    try:
                        manifests = [folder / "media.m3u8"] + [folder / f"audio-{i}.m3u8" for i in range(1, len(audios))]
                        while any(not p.exists() or "#EXTINF:" not in p.read_text() for p in manifests):
                            if communication.done():
                                _, error = communication.result()
                                raise RuntimeError(error.decode(errors="replace")[-500:] or "empty HLS output")
                            await asyncio.sleep(0.1)
                        if subtitles:
                            timing = await asyncio.create_subprocess_exec(ffprobe, "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=start_time", "-of", "json", str(folder / "segment-00000.ts"), stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
                            timing_data, _ = await timing.communicate()
                            timestamp = round(float(json.loads(timing_data)["streams"][0]["start_time"]) * 90000)
                        def quoted(value): return '"' + re.sub(r'["\\\x00-\x1f]', " ", str(value)) + '"'
                        master = ["#EXTM3U", "#EXT-X-VERSION:6"]
                        for kind, tracks in (("AUDIO", audios), ("SUBTITLES", subtitles)):
                            for i, stream in enumerate(tracks):
                                tags = stream.get("tags", {})
                                title = tags.get("title", tags.get("name", ""))
                                language = tags.get("language", "und")
                                language = {"jpn": "ja", "eng": "en", "por": "pt-BR" if title.lower() == "brazil" else "pt"}.get(language, language)
                                name = f"{language} — {title or kind.lower()} {i + 1}"
                                attributes = f'TYPE={kind},GROUP-ID="{kind.lower()}",NAME={quoted(name)},LANGUAGE={quoted(language)},AUTOSELECT=YES,DEFAULT={"YES" if i == 0 else "NO"}'
                                if kind == "AUDIO" and i: attributes += f',URI="audio-{i}.m3u8"'
                                if kind == "SUBTITLES":
                                    attributes += f',FORCED={"YES" if stream.get("disposition", {}).get("forced") else "NO"},URI="subtitle-{i}.m3u8"'
                                    vtt = folder / f"subtitle-{i}.vtt"
                                    vtt.write_text(vtt.read_text().replace("WEBVTT\n", f"WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:{timestamp}\n", 1))
                                    (folder / f"subtitle-{i}.m3u8").write_text(f"#EXTM3U\n#EXT-X-VERSION:6\n#EXT-X-TARGETDURATION:{math.ceil(duration)}\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:{duration:.6f},\nsubtitle-{i}.vtt\n#EXT-X-ENDLIST\n")
                                master.append("#EXT-X-MEDIA:" + attributes)
                        master.append('#EXT-X-STREAM-INF:BANDWIDTH=12000000' + (',AUDIO="audio"' if audios else '') + (',SUBTITLES="subtitles"' if subtitles else ''))
                        master.append("media.m3u8")
                        temporary = folder / "index.tmp"
                        temporary.write_text("\n".join(master) + "\n"); temporary.replace(playlist)
                        _, error = await communication
                        if process.returncode: raise RuntimeError(error.decode(errors="replace")[-500:])
                        (folder / "complete").touch()
                    finally:
                        if process.returncode is None:
                            process.terminate()
                        await communication
                airplay_tasks[signature] = asyncio.create_task(generate())
            task = airplay_tasks[signature]
            while not playlist.exists():
                if task.done():
                    try: task.result()
                    except Exception as error:
                        airplay_tasks.pop(signature, None)
                        raise HTTPException(503, "AirPlay preparation failed") from error
                    if playlist.exists(): break
                    raise HTTPException(503, "AirPlay playlist is empty")
                await asyncio.sleep(0.1)
            if task.done() and task.exception():
                airplay_tasks.pop(signature, None)
                raise HTTPException(503, "AirPlay preparation failed")
        target = folder / filename
        if not target.is_file(): raise HTTPException(404, "segment not found")
        return target

    def orders():
        try: return json.loads((settings.root / ".bjorn-order.json").read_text())
        except (OSError, json.JSONDecodeError): return {}

    def save_orders(value):
        target = settings.root / ".bjorn-order.json"
        temporary = target.with_suffix(".tmp")
        temporary.write_text(json.dumps(value)); temporary.replace(target)

    def folder_media_kinds():
        try: return json.loads((settings.root / ".bjorn-folder-media-kinds.json").read_text())
        except (OSError, json.JSONDecodeError): return {}

    def save_folder_media_kinds(value):
        target = settings.root / ".bjorn-folder-media-kinds.json"
        temporary = target.with_suffix(".tmp")
        temporary.write_text(json.dumps(value)); temporary.replace(target)

    def addresses():
        return list({sockaddr[0] for *_, sockaddr in socket.getaddrinfo(socket.gethostname(), None) if not sockaddr[0].startswith(("127.", "::1"))}) or ["127.0.0.1"]

    def airplay_base():
        # The TV cannot use the USB/link-local address resolved by the iPhone.
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as connection:
                connection.connect(("192.0.2.1", 9))
                return f"http://{connection.getsockname()[0]}:{settings.port}"
        except OSError: return None

    def catalog():
        media, folders = [], {}
        paths = list(settings.root.rglob("*"))
        identities = {}
        with sync_database(settings.root) as db:
            for path in paths:
                if path.is_file() and not any(part.startswith(".") for part in path.relative_to(settings.root).parts):
                    identities[path] = media_identity(settings.root, node_id, path, db)
        kinds = folder_media_kinds()
        def add_folder(folder: Path):
            if folder == Path("."): return
            folder_id = sha256(f"{node_id}:{folder}".encode()).hexdigest()
            parent = folder.parent
            folders[folder_id] = {"id": folder_id, "name": folder.name, "parent_id": None if parent == Path(".") else sha256(f"{node_id}:{parent}".encode()).hexdigest(), "media_kind": kinds.get(str(folder))}

        for path in paths:
            relative = path.relative_to(settings.root)
            if path.is_dir() and not any(part.startswith(".") for part in relative.parts): add_folder(relative)
        for path in paths:
            if not path.is_file() or any(part.startswith(".") for part in path.relative_to(settings.root).parts): continue
            relative, folder = path.relative_to(settings.root), path.relative_to(settings.root).parent
            folder_id = None if folder == Path(".") else sha256(f"{node_id}:{folder}".encode()).hexdigest()
            add_folder(folder)
            content_type = media_type(path)
            stat = path.stat()
            media.append({"id": identities[path], "server_id": node_id, "title": path.stem, "content_type": content_type, "folder_id": folder_id, "folder": str(folder), "sort_key": str(relative), "size": stat.st_size, "revision": f'{stat.st_ino}:{stat.st_size}:{stat.st_mtime_ns}', "path": path, "hidden": path.stem == "__thumb__" and content_type.startswith("image/")})
        from subtitles import visual_languages
        for item in media:
            processing = media_processing(settings.root, item["path"], details=True)
            item["processing_state"] = processing.get("state", "pending") if item['path'].suffix.lower() in PROCESSING_EXTENSIONS else "ready"
            if item["processing_state"] == "failed" and isinstance(processing.get("problem"), dict):
                item["processing_error"] = processing["problem"].get("message")
                item["processing_retryable"] = processing["problem"].get("retryable")
            if item['content_type'].startswith('video/'):
                item['visual_languages'] = visual_languages(item['path'])
        thumbnails = {item["folder"]: item["id"] for item in media if item["hidden"]}
        for item in media:
            if item["content_type"].startswith(("audio/", "video/")): item["thumbnail_id"] = thumbnails.get(item["folder"])
        positions = {folder: {media_id: index for index, media_id in enumerate(ids)} for folder, ids in orders().items()}
        media.sort(key=lambda item: (item["folder"].lower(), positions.get(item["folder"], {}).get(item["id"], len(positions.get(item["folder"], {}))), item["sort_key"].lower()))
        return media, sorted(folders.values(), key=lambda item: item["name"].lower())

    def update_order(payload: OrderInput):
        media, _ = catalog()
        folder = next((item["folder"] for item in media if item["folder_id"] == payload.folder_id), ".") if payload.folder_id else "."
        expected = {item["id"] for item in media if item["folder"] == folder and not item["hidden"]}
        if expected != set(payload.media_ids) or len(payload.media_ids) != len(expected): raise HTTPException(422, "invalid media order")
        value = orders(); value[folder] = payload.media_ids; save_orders(value)

    def update_folder_media_kind(payload: FolderMediaKindInput):
        if payload.media_kind not in {"video", "podcast", "music"}: raise HTTPException(422, "invalid media kind")
        folder = Path(payload.path)
        if folder.is_absolute() or any(part in {"", ".", ".."} or part.startswith(".") for part in folder.parts): raise HTTPException(422, "invalid folder")
        target = (settings.root / folder).resolve()
        if not target.is_relative_to(settings.root) or not target.is_dir(): raise HTTPException(404, "folder not found")
        value = folder_media_kinds(); value[str(folder)] = payload.media_kind; save_folder_media_kinds(value)

    @app.on_event("startup")
    async def advertise():
        async def maintain_airplay_cache():
            while True:
                await clean_airplay_cache(settings.root, airplay_tasks)
                await asyncio.sleep(60 * 60)
        app.state.airplay_cleanup = asyncio.create_task(maintain_airplay_cache())
        service_type = "_bjorn._tcp.local."
        host = socket.gethostname().removesuffix(".local")
        initial_addresses = set(addresses())
        service = ServiceInfo(service_type, f"{settings.library_name}.{service_type}", port=settings.port, properties={"name": settings.library_name, "node_id": node_id}, server=f"{host}.local.", parsed_addresses=list(initial_addresses))
        app.state.zeroconf, app.state.service = AsyncZeroconf(), service
        async def maintain_advertisement():
            await app.state.zeroconf.async_register_service(service, allow_name_change=True)
            current = initial_addresses
            while True:
                await asyncio.sleep(5)
                try:
                    updated = set(addresses())
                    if updated != current:
                        replacement = ServiceInfo(service_type, app.state.service.name, port=settings.port, properties={"name": settings.library_name, "node_id": node_id}, server=f"{host}.local.", parsed_addresses=list(updated))
                        await app.state.zeroconf.async_update_service(replacement)
                        app.state.service = replacement
                        current = updated
                except Exception as error:
                    print(f'Bonjour update: {error}', file=sys.stderr, flush=True)
        app.state.register_task = asyncio.create_task(maintain_advertisement())
        # Remote clients connect directly over Tailscale; never keep a cloud relay alive.

    @app.on_event("shutdown")
    async def stop_advertising():
        if cleanup := getattr(app.state, "airplay_cleanup", None):
            cleanup.cancel()
            await asyncio.gather(cleanup, return_exceptions=True)
        for task in airplay_tasks.values(): task.cancel()
        await asyncio.gather(*airplay_tasks.values(), return_exceptions=True)
        tv_clip_dir.cleanup()
        if register_task := getattr(app.state, "register_task", None):
            register_task.cancel()
            await asyncio.gather(register_task, return_exceptions=True)
        await app.state.zeroconf.async_unregister_service(app.state.service)
        await app.state.zeroconf.async_close()

    @app.get("/api/health")
    def health(): return {"ok": True, "name": "Bjorn Server"}

    @app.get("/api/library")
    def library():
        media, folders = catalog()
        return {"server_id": node_id, "library_name": settings.library_name, "airplay_base": airplay_base(), "media": [{key: value for key, value in item.items() if key not in {"path", "folder", "hidden"}} for item in media if not item["hidden"]], "folders": folders}

    @app.put("/api/library/order")
    def reorder_library(payload: OrderInput):
        update_order(payload)
        return {"ok": True}

    @app.put("/api/library/folder-media-kind")
    def set_folder_media_kind(payload: FolderMediaKindInput):
        update_folder_media_kind(payload)
        return {"ok": True}

    @app.get('/api/media/{media_id}/subtitle-patch')
    async def media_subtitle_patch(media_id: str, base: str = Query(pattern=r'^[a-f0-9]{64}$'), size: int = Query(gt=0)):
        from subtitles import subtitle_patch
        items, _ = catalog()
        match = next((item for item in items if item['id'] == media_id), None)
        if not match: raise HTTPException(404, 'Arquivo não encontrado.')
        if match['processing_state'] != 'ready': raise HTTPException(409, 'Arquivo ainda em processamento.')
        if match['path'].suffix.lower() not in {'.mp4', '.m4v', '.mov'}: raise HTTPException(422, 'Atualização incremental disponível para MP4/MOV.')
        try: patch = await asyncio.to_thread(subtitle_patch, match['path'], settings.root, media_id, base, size)
        except ValueError as error: raise HTTPException(409, str(error))
        return FileResponse(patch, media_type='application/json', headers={'Content-Encoding': 'gzip', 'Cache-Control': 'no-store'})

    class SubtitleRequest(BaseModel):
        target: str = Field(default='pt', min_length=2, max_length=80)
        source: str = Field(default='auto', pattern=r'^(auto|en|pt|fr|de|es|th|ja|zh|ko)$')
        mode: str = Field(default='both', pattern=r'^(dialogue|visual|both)$')

    def subtitle_media(media_id):
        items, _ = catalog()
        match = next((item for item in items if item['id'] == media_id), None)
        if not match: raise HTTPException(404, 'Vídeo não encontrado.')
        if not match['content_type'].startswith('video/'): raise HTTPException(422, 'Selecione um vídeo.')
        return match

    @app.post('/api/media/{media_id}/subtitles', status_code=202)
    async def request_media_subtitles(media_id: str, payload: SubtitleRequest):
        from urllib.request import Request, urlopen
        from urllib.error import HTTPError, URLError
        match = await asyncio.to_thread(subtitle_media, media_id)
        data = payload.model_dump() | {'path': str(match['path'].relative_to(settings.root))}
        def submit():
            request = Request('http://127.0.0.1:8082/api/admin/subtitles/generate', data=json.dumps(data).encode(), headers={'Content-Type': 'application/json'})
            try:
                with urlopen(request, timeout=15) as response: return json.load(response)
            except HTTPError as error: raise HTTPException(error.code, json.loads(error.read()).get('detail', 'Falha ao solicitar legendas.'))
            except URLError: raise HTTPException(503, 'Servidor de legendas indisponível.')
        return await asyncio.to_thread(submit)

    @app.get('/api/media/{media_id}/subtitles')
    def media_subtitle_status(media_id: str):
        match = subtitle_media(media_id)
        with sync_database(settings.root) as db:
            row = db.execute('SELECT state,error,task,target FROM subtitle_jobs WHERE path=?', (str(match['path'].relative_to(settings.root)),)).fetchone()
        return {'state': row[0] if row else 'idle', 'error': row[1] if row else '', 'task': row[2] if row else '', 'target': row[3] if row else ''}

    @app.get('/api/media/{media_id}/visual-subtitles/{language}')
    def visual_subtitles(media_id: str, language: str):
        from subtitles import visual_path
        match = subtitle_media(media_id)
        try: path = visual_path(match['path'], language)
        except ValueError as error: raise HTTPException(422, str(error))
        if not path.is_file(): raise HTTPException(404, 'Tradução visual ainda não disponível.')
        if json.loads(path.read_text()).get('source_revision') != match['revision']:
            raise HTTPException(409, 'O vídeo foi alterado; gere novamente a tradução da imagem.')
        return FileResponse(path, media_type='application/json', headers={'Cache-Control': 'no-cache'})

    @app.get('/api/media/{media_id}/thumbnail')
    def video_thumbnail(media_id: str):
        match = subtitle_media(media_id)
        cache = settings.root / '.bjorn-thumbnails'
        if cache.is_symlink(): raise HTTPException(503, 'Cache de miniaturas indisponível.')
        revision = sha256(match['revision'].encode()).hexdigest()[:16]
        target = cache / f"{media_id}-{revision}.jpg"
        with THUMBNAIL_SLOTS:
            if target.is_symlink(): raise HTTPException(503, 'Cache de miniaturas indisponível.')
            if not target.is_file():
                ffmpeg = shutil.which('ffmpeg')
                if not ffmpeg: raise HTTPException(503, 'FFmpeg indisponível para gerar miniatura.')
                cache.mkdir(exist_ok=True)
                seconds = 3.0
                try:
                    probe = subprocess.run([str(Path(ffmpeg).with_name('ffprobe')), '-v', 'error', '-show_entries', 'format=duration', '-of', 'default=nw=1:nk=1', str(match['path'])], capture_output=True, text=True, timeout=10, check=True)
                    duration = float(probe.stdout.strip())
                    if math.isfinite(duration) and duration > 0: seconds = min(duration * 0.2, 300)
                except (OSError, ValueError, subprocess.SubprocessError): pass
                for seconds in (str(seconds), '0'):
                    try:
                        result = subprocess.run([ffmpeg, '-v', 'error', '-ss', seconds, '-i', str(match['path']), '-frames:v', '1', '-vf', 'scale=480:-2', '-f', 'image2pipe', '-vcodec', 'mjpeg', 'pipe:1'], capture_output=True, timeout=30)
                    except (OSError, subprocess.TimeoutExpired) as error:
                        raise HTTPException(503, 'Não foi possível gerar a miniatura.') from error
                    if result.returncode == 0 and result.stdout: break
                else: raise HTTPException(422, 'Não foi possível gerar a miniatura deste vídeo.')
                stat = match['path'].stat()
                if match['revision'] != f'{stat.st_ino}:{stat.st_size}:{stat.st_mtime_ns}':
                    raise HTTPException(409, 'O vídeo mudou durante a geração da miniatura.')
                temporary = cache / f'.{uuid4().hex}.tmp'
                try:
                    temporary.write_bytes(result.stdout)
                    temporary.replace(target)
                finally:
                    temporary.unlink(missing_ok=True)
                for previous in cache.glob(f'{media_id}-*.jpg'):
                    if previous != target and not previous.is_symlink(): previous.unlink(missing_ok=True)
        return FileResponse(target, media_type='image/jpeg', headers={'Cache-Control': 'public, max-age=86400'})

    async def discover_bjorn_receivers():
        names = set()
        service_type = "_bjorncast._tcp.local."
        def changed(zeroconf, service_type, name, state_change):
            if state_change is not ServiceStateChange.Removed: names.add(name)
        browser = AsyncServiceBrowser(app.state.zeroconf.zeroconf, service_type, handlers=[changed])
        try:
            await asyncio.sleep(3)
            async def resolve(name):
                info = AsyncServiceInfo(service_type, name)
                if not await info.async_request(app.state.zeroconf.zeroconf, 1500): return None
                try:
                    identity = info.properties[b"id"].decode("ascii")
                    token = info.properties[b"token"].decode("ascii")
                    UUID(identity); UUID(token)
                except (KeyError, UnicodeDecodeError, ValueError): return None
                if not 1 <= info.port <= 65535: return None
                for host in info.parsed_addresses():
                    try:
                        address = ipaddress.ip_address(host)
                        if address.version != 4 or not address.is_private or address.is_loopback: continue
                        if sys.platform == "darwin" and not await asyncio.to_thread(direct_peer, host): continue
                        return ("bjorn:" + identity, {"name": name.removesuffix("." + service_type), "host": host, "port": info.port, "token": token})
                    except ValueError: continue
                return None
            return dict(item for item in await asyncio.gather(*(resolve(name) for name in names)) if item)
        finally:
            await browser.async_cancel()

    async def receiver_request(device, command=None):
        url = f"http://{device['host']}:{device['port']}/receiver"
        async with ClientSession(timeout=ClientTimeout(total=5)) as session:
            async with session.request("POST" if command is not None else "GET", url, json=command,
                                       headers={"X-Bjorn-Token": device["token"]}, allow_redirects=False) as response:
                if response.status != 200: raise ValueError("receiver rejected request")
                data = await response.content.read(8193)
                if len(data) > 8192: raise ValueError("receiver response too large")
                result = json.loads(data)
                if not isinstance(result, dict) or result.get("error"): raise ValueError("receiver reported an error")
                return result

    def receiver_media_base(device):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as connection:
            connection.connect((device["host"], device["port"]))
            return f"http://{connection.getsockname()[0]}:{settings.port}"

    @app.get("/api/tv")
    async def discover_tvs():
        locations = set()
        async def found(headers):
            if location := headers.get("location"): locations.add(location)
        _, receivers = await asyncio.gather(
            async_search(found, timeout=3, search_target="urn:schemas-upnp-org:device:MediaRenderer:1"),
            discover_bjorn_receivers())
        factory = UpnpFactory(AiohttpRequester(), non_strict=True)
        async def load(location):
            try:
                device = await factory.async_create_device(location)
                if device.service("urn:schemas-upnp-org:service:AVTransport:1"):
                    return device
            except Exception: return None
        if sys.platform == "darwin":
            # Samsung DMR can stop answering SSDP while its media service remains reachable.
            def neighbors():
                try:
                    output = subprocess.run(["/usr/sbin/arp", "-an"], capture_output=True, text=True, timeout=3, check=True).stdout
                    return [ip for ip in re.findall(r"\((\d+\.\d+\.\d+\.\d+)\) at (?!\(incomplete\))", output)
                            if ipaddress.ip_address(ip).is_private and direct_peer(ip)]
                except (OSError, subprocess.SubprocessError, ValueError): return []
            async def samsung(host):
                try:
                    _, writer = await asyncio.wait_for(asyncio.open_connection(host, 9197), timeout=0.5)
                    writer.close()
                    await writer.wait_closed()
                    return f"http://{host}:9197/dmr"
                except (OSError, asyncio.TimeoutError): return None
            hosts = await asyncio.to_thread(neighbors)
            locations.update(location for location in await asyncio.gather(*(samsung(host) for host in hosts)) if location)
        devices = await asyncio.gather(*(load(location) for location in locations))
        bjorn_receivers.clear()
        bjorn_receivers.update(receivers)
        tv_devices.clear()
        for device in devices:
            if device: tv_devices[device.udn] = DmrDevice(device, None)
        return ([{"id": key, "name": device.profile_device.name} for key, device in tv_devices.items()]
                + [{"id": key, "name": device["name"]} for key, device in bjorn_receivers.items()])

    class TVCommand(BaseModel):
        device_id: str
        action: str
        media_id: str | None = None
        position: float = Field(default=0, ge=0, allow_inf_nan=False)

    @app.get("/api/tv/status")
    async def tv_status(device_id: str):
        if device := bjorn_receivers.get(device_id):
            try: return await receiver_request(device)
            except Exception as error: raise HTTPException(502, "Não foi possível consultar a reprodução no receptor Bjorn.") from error
        device = tv_devices.get(device_id)
        if not device: raise HTTPException(404, "TV não encontrada. Busque novamente.")
        try:
            service = device.profile_device.service("urn:schemas-upnp-org:service:AVTransport:1")
            state = await service.action("GetTransportInfo").async_call(InstanceID=0)
            position = await service.action("GetPositionInfo").async_call(InstanceID=0)
            def seconds(value):
                match = re.fullmatch(r"(\d+):(\d+):(\d+(?:\.\d+)?)", value or "")
                return int(match[1]) * 3600 + int(match[2]) * 60 + float(match[3]) if match else None
            offset = tv_active_clips.get(device_id, (None, 0))[1]
            current, duration = seconds(position.get("RelTime")), seconds(position.get("TrackDuration"))
            paused = tv_paused.get(device_id)
            if paused and state["CurrentTransportState"] == "STOPPED":
                return {"state": "STOPPED", "position": paused["position"], "duration": paused["duration"], "resume_from_stop": True}
            if paused and state["CurrentTransportState"] == "PLAYING": tv_paused.pop(device_id, None)
            return {"state": state["CurrentTransportState"], "position": current + offset if current is not None else None, "duration": duration + offset if duration is not None and duration > 0 else None, "resume_from_stop": False}
        except Exception as error: raise HTTPException(502, "Não foi possível consultar a reprodução na TV.") from error

    @app.api_route("/api/tv/clip/{token}", methods=["GET", "HEAD"])
    def tv_clip(token: str):
        clip = tv_clips.get(token)
        if not clip or not clip.is_file(): raise HTTPException(404, "Vídeo temporário não encontrado.")
        return FileResponse(clip, media_type="video/mp4")

    @app.post("/api/tv")
    async def control_tv(command: TVCommand):
        if receiver := bjorn_receivers.get(command.device_id):
            if command.action not in {"start", "play", "pause", "stop", "seek"}: raise HTTPException(400, "Comando desconhecido.")
            payload = {"action": command.action, "position": command.position}
            if command.action == "start":
                items, _ = await asyncio.to_thread(catalog)
                item = next((item for item in items if item["id"] == command.media_id and not item["hidden"]), None)
                if not item: raise HTTPException(404, "Mídia não encontrada.")
                if item["processing_state"] != "ready": raise HTTPException(409, "A mídia ainda está em processamento.")
                if not item["content_type"].startswith(("audio/", "video/")): raise HTTPException(422, "Esta mídia não pode ser transmitida.")
                payload["url"] = f"{receiver_media_base(receiver)}/api/media/{item['id']}"
                payload["title"] = item["title"][:512]
            try:
                await receiver_request(receiver, payload)
                if command.action == "start":
                    for _ in range(20):
                        state = await receiver_request(receiver)
                        if state.get("state") == "PLAYING": break
                        await asyncio.sleep(1)
                    else: raise HTTPException(504, "O receptor recebeu o pedido, mas ainda não confirmou a reprodução.")
            except HTTPException: raise
            except Exception as error: raise HTTPException(502, "O receptor Bjorn não confirmou o comando.") from error
            return {"ok": True}
        device = tv_devices.get(command.device_id)
        if not device: raise HTTPException(404, "TV não encontrada. Busque novamente.")
        try:
            if command.action == "start":
                items, _ = await asyncio.to_thread(catalog)
                item = next((item for item in items if item["id"] == command.media_id and not item["hidden"]), None)
                base = airplay_base()
                if not item or not base: raise HTTPException(404, "Mídia ou endereço local não encontrado.")
                if item["processing_state"] != "ready": raise HTTPException(409, "A mídia ainda está em processamento.")
                url = f"{base}/api/media/{item['id']}"
                token = None
                if command.position >= 1 and item["content_type"].startswith("video/"):
                    ffmpeg = shutil.which("ffmpeg") or next((p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if Path(p).is_file()), None)
                    if not ffmpeg: raise HTTPException(503, "Não foi possível preparar a posição do vídeo para a TV.")
                    ffprobe = str(Path(ffmpeg).with_name("ffprobe"))
                    probe = await asyncio.create_subprocess_exec(ffprobe, "-v", "error", "-select_streams", "v:0", "-skip_frame", "nokey", "-read_intervals", f"{max(0, command.position - 30)}%+60", "-show_entries", "frame=best_effort_timestamp_time", "-of", "csv=p=0", str(item["path"]), stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
                    try:
                        data, _ = await asyncio.wait_for(probe.communicate(), timeout=30)
                    except BaseException:
                        if probe.returncode is None:
                            probe.kill()
                            await probe.wait()
                        raise
                    keyframes = []
                    for line in data.decode(errors="replace").splitlines():
                        try:
                            value = float(line.split(",")[0])
                            if math.isfinite(value) and value >= 0: keyframes.append(value)
                        except ValueError: continue
                    if probe.returncode or not keyframes:
                        raise HTTPException(503, "Não foi possível localizar a posição do vídeo para a TV.")
                    offset = min(keyframes, key=lambda value: abs(value - command.position))
                    token = uuid4().hex
                    clip = Path(tv_clip_dir.name) / f"{token}.mp4"
                    process = await asyncio.create_subprocess_exec(ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-ss", str(offset), "-i", str(item["path"]), "-map", "0", "-c", "copy", "-movflags", "+faststart", "-y", str(clip), stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.PIPE)
                    try:
                        _, error = await asyncio.wait_for(process.communicate(), timeout=180)
                        if process.returncode or not clip.is_file() or clip.stat().st_size == 0:
                            raise HTTPException(503, "Não foi possível preparar o vídeo a partir da posição atual.")
                    except BaseException:
                        if process.returncode is None:
                            process.kill()
                            await process.wait()
                        clip.unlink(missing_ok=True)
                        raise
                    tv_clips[token] = clip
                    url = f"{base}/api/tv/clip/{token}"
                try:
                    metadata = await device.construct_play_media_metadata(url, item["title"], override_mime_type=item["content_type"], override_dlna_features="*")
                    await device.async_set_transport_uri(url, item["title"], metadata)
                except BaseException:
                    if token: tv_clips.pop(token).unlink(missing_ok=True)
                    raise
                previous, _ = tv_active_clips.pop(command.device_id, (None, 0))
                if previous: tv_clips.pop(previous).unlink(missing_ok=True)
                if token: tv_active_clips[command.device_id] = (token, offset)
                try: await device.async_play()
                except Exception: pass  # Some TVs start when the URI is set and reject a second Play.
                service = device.profile_device.service("urn:schemas-upnp-org:service:AVTransport:1")
                for _ in range(20):
                    state = await service.action("GetTransportInfo").async_call(InstanceID=0)
                    if state.get("CurrentTransportState") == "PLAYING":
                        tv_paused.pop(command.device_id, None)
                        break
                    await asyncio.sleep(1)
                else: raise HTTPException(504, "A TV recebeu o pedido, mas ainda não confirmou a reprodução. Verifique se há uma solicitação na TV.")
                if command.position >= 1 and token is None:
                    from datetime import timedelta
                    await device.async_seek_rel_time(timedelta(seconds=command.position))
            elif command.action == "play":
                paused = tv_paused.get(command.device_id)
                if paused:
                    if paused["media_id"] != command.media_id: raise HTTPException(409, "A mídia selecionada mudou. Escolha a TV novamente.")
                    return await control_tv(TVCommand(device_id=command.device_id, action="start", media_id=paused["media_id"], position=paused["position"]))
                await device.async_play()
            elif command.action == "pause":
                try:
                    await device.async_pause()
                except UpnpActionResponseError as error:
                    if error.error_code != 701 or not command.media_id: raise
                    items, _ = await asyncio.to_thread(catalog)
                    if not any(item["id"] == command.media_id and not item["hidden"] and item["content_type"].startswith("video/") for item in items): raise
                    current = await tv_status(command.device_id)
                    if current["state"] != "PLAYING" or current["position"] is None: raise
                    await device.async_stop()
                    tv_paused[command.device_id] = {"media_id": command.media_id, "position": current["position"], "duration": current["duration"]}
            elif command.action == "stop":
                if command.device_id not in tv_paused: await device.async_stop()
                tv_paused.pop(command.device_id, None)
                previous, _ = tv_active_clips.pop(command.device_id, (None, 0))
                if previous: tv_clips.pop(previous).unlink(missing_ok=True)
            elif command.action == "seek":
                from datetime import timedelta
                await device.async_seek_rel_time(timedelta(seconds=command.position))
            else: raise HTTPException(400, "Comando desconhecido.")
        except HTTPException: raise
        except Exception as error: raise HTTPException(502, "A TV não confirmou o comando. Tente novamente ou use o controle da TV.") from error
        return {"ok": True}

    @app.api_route("/api/media/{media_id}", methods=["GET", "HEAD"])
    def media(media_id: str):
        with sync_database(settings.root) as db:
            rows = db.execute("SELECT path FROM media_identity WHERE server=? AND id=?", (node_id, media_id)).fetchall()
        root = settings.root.resolve()
        path = next((candidate for row in rows if not any(part.startswith('.') for part in Path(row[0]).parts)
                     for candidate in [settings.root / row[0]]
                     if candidate.resolve().is_relative_to(root) and candidate.is_file()), None)
        if path is None:
            items, _ = catalog()
            path = next((item["path"] for item in items if item["id"] == media_id), None)
        if path is None or not path.resolve().is_relative_to(root): raise HTTPException(404, "media not found")
        if media_processing(settings.root, path) != "ready": raise HTTPException(409, "Media is still being prepared for iPhone")
        content_type = media_type(path)
        return FileResponse(path, media_type=content_type)

    @app.get("/api/airplay/{media_id}/{filename}")
    async def airplay(media_id: str, filename: str):
        target = await airplay_file(media_id, filename)
        content_type = "application/vnd.apple.mpegurl" if filename.endswith(".m3u8") else "text/vtt" if filename.endswith(".vtt") else "video/mp2t"
        # Live manifests are replaced during generation; send one snapshot with its own length.
        if filename.endswith(".m3u8"):
            return Response(target.read_bytes(), media_type=content_type, headers={"Cache-Control": "no-store"})
        return FileResponse(target, media_type=content_type)

    return app


def app_from_env(): return create_app(Settings.from_env())
