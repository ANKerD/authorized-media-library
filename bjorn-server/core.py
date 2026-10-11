import asyncio
import json
import math
import mimetypes
import os
import re
import shutil
import socket
import uuid
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from pydantic import BaseModel
from websockets.asyncio.client import connect
from zeroconf import ServiceInfo
from zeroconf.asyncio import AsyncZeroconf


def subtitle_priority(stream):
    language = stream.get("tags", {}).get("language", "").lower().replace("_", "-").split("-")[0]
    return 0 if language in {"pt", "por"} else 1 if language in {"en", "eng"} else 2


@dataclass(frozen=True)
class Settings:
    root: Path
    library_name: str
    port: int
    control_plane_url: str = ""
    tunnel_secret: str = ""
    server_id: str = ""

    @classmethod
    def from_env(cls):
        return cls(Path(os.environ["MEDIA_ROOT"]).expanduser().resolve(), os.environ.get("LIBRARY_NAME", "Bjorn"), int(os.environ.get("PORT", "8081")), os.environ.get("CONTROL_PLANE_URL", "").rstrip("/"), os.environ.get("BJORN_TUNNEL_SECRET", ""), os.environ.get("BJORN_SERVER_ID", os.environ.get("BJORN_TUNNEL_ID", "")))


class OrderInput(BaseModel):
    folder_id: Optional[str] = None
    media_ids: list[str]


class FolderMediaKindInput(BaseModel):
    path: str
    media_kind: str


class CloudTunnel:
    def __init__(self, settings: Settings, handler, connected): self.settings, self.handler, self.connected = settings, handler, connected

    async def run(self):
        url = self.settings.control_plane_url.replace("https://", "wss://").replace("http://", "ws://") + f"/api/tunnel/connect?node_id={self.settings.server_id}"
        delay = 1
        while True:
            try:
                async with connect(url, additional_headers={"x-bjorn-tunnel-secret": self.settings.tunnel_secret}, max_size=None, ping_interval=20) as websocket:
                    self.connected(True)
                    delay = 1
                    transfers, windows = {}, {}
                    try:
                        async for raw in websocket:
                            if isinstance(raw, bytes): continue
                            request = json.loads(raw)
                            request_id = request.get("id")
                            if request.get("type") == "request":
                                window = asyncio.Semaphore(4) if request.get("window") else None
                                windows[request_id] = window
                                task = asyncio.create_task(self.forward(websocket, request, window))
                                transfers[request_id] = task
                                def finished(_, request_id=request_id):
                                    transfers.pop(request_id, None); windows.pop(request_id, None)
                                task.add_done_callback(finished)
                            elif request.get("type") == "ack" and windows.get(request_id): windows[request_id].release()
                            elif request.get("type") == "cancel" and request_id in transfers: transfers[request_id].cancel()
                    finally:
                        pending = list(transfers.values())
                        for task in pending: task.cancel()
                        await asyncio.gather(*pending, return_exceptions=True)
            except asyncio.CancelledError: raise
            except Exception: pass
            finally: self.connected(False)
            await asyncio.sleep(delay)
            delay = min(delay * 2, 30)

    async def forward(self, websocket, request, window=None):
        request_id = request["id"]
        try:
            status, content_type, length, body, headers = await self.handler(request)
            await websocket.send(json.dumps({"type": "response", "id": request_id, "status": status, "content_type": content_type, "headers": {**headers, **({"content-length": str(length)} if length else {})}}))
            async for chunk in body:
                if window: await window.acquire()
                await websocket.send(uuid.UUID(request_id).bytes + chunk)
        except HTTPException as error:
            await websocket.send(json.dumps({"type": "response", "id": request_id, "status": error.status_code, "content_type": "text/plain", "headers": {}}))
        except Exception:
            await websocket.send(json.dumps({"type": "response", "id": request_id, "status": 500, "content_type": "text/plain", "headers": {}}))
        finally:
            try: await websocket.send(json.dumps({"type": "end", "id": request_id}))
            except Exception: pass


def create_app(settings: Settings) -> FastAPI:
    if not settings.root.is_dir(): raise ValueError("MEDIA_ROOT must be an existing directory")
    app = FastAPI(title="Bjorn Server")
    node_id = settings.server_id or sha256(str(settings.root).encode()).hexdigest()
    airplay_tasks = {}

    async def airplay_file(media_id: str, filename: str):
        if not re.fullmatch(r"(?:index|media|audio-\d+|subtitle-\d+)\.m3u8|subtitle-\d+\.vtt|segment-(?:a\d+-)?\d+\.ts", filename):
            raise HTTPException(404, "segment not found")
        items, _ = catalog()
        match = next((item for item in items if item["id"] == media_id and item["content_type"].startswith("video/")), None)
        if not match: raise HTTPException(404, "video not found")
        source = match["path"]
        stat = source.stat()
        signature = sha256(f"tracks-v3:{media_id}:{stat.st_size}:{stat.st_mtime_ns}".encode()).hexdigest()
        folder = settings.root / ".bjorn-airplay" / signature
        playlist = folder / "index.m3u8"
        if not (folder / "complete").exists():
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
                    audios = [s for s in streams if s["codec_type"] == "audio"]
                    subtitles = sorted((s for s in streams if s["codec_type"] == "subtitle"), key=subtitle_priority)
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
                    command = [ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", str(source), "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy" if codec == "h264" else "libx264"]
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
        kinds = folder_media_kinds()
        def add_folder(folder: Path):
            if folder == Path("."): return
            folder_id = sha256(f"{node_id}:{folder}".encode()).hexdigest()
            parent = folder.parent
            folders[folder_id] = {"id": folder_id, "name": folder.name, "parent_id": None if parent == Path(".") else sha256(f"{node_id}:{parent}".encode()).hexdigest(), "media_kind": kinds.get(str(folder))}

        for path in settings.root.rglob("*"):
            relative = path.relative_to(settings.root)
            if path.is_dir() and not any(part.startswith(".") for part in relative.parts): add_folder(relative)
        for path in settings.root.rglob("*"):
            if not path.is_file() or any(part.startswith(".") for part in path.relative_to(settings.root).parts): continue
            relative, folder = path.relative_to(settings.root), path.relative_to(settings.root).parent
            folder_id = None if folder == Path(".") else sha256(f"{node_id}:{folder}".encode()).hexdigest()
            add_folder(folder)
            content_type = {".epub": "application/epub+zip", ".cbz": "application/vnd.comicbook+zip", ".cbr": "application/x-cbr"}.get(path.suffix.lower(), mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            media.append({"id": sha256(f"{node_id}:{relative}".encode()).hexdigest(), "server_id": node_id, "title": path.stem, "content_type": content_type, "folder_id": folder_id, "folder": str(folder), "sort_key": str(relative), "size": path.stat().st_size, "path": path, "hidden": path.stem == "__thumb__" and content_type.startswith("image/")})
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

    async def bytes_body(data: bytes):
        yield data

    async def file_body(path: Path, start=0, length=None):
        with path.open("rb") as file:
            file.seek(start)
            while length is None or length > 0:
                chunk = await asyncio.to_thread(file.read, min(64 * 1024, length) if length else 64 * 1024)
                if not chunk: break
                if length is not None: length -= len(chunk)
                yield chunk

    async def tunnel_request(request):
        path = request["path"]
        if path == "/api/library/order" and request.get("method") == "PUT":
            update_order(OrderInput(**request.get("body", {})))
            return 200, "application/json", 0, bytes_body(b""), {}
        if path == "/api/library/folder-media-kind" and request.get("method") == "PUT":
            update_folder_media_kind(FolderMediaKindInput(**request.get("body", {})))
            return 200, "application/json", 0, bytes_body(b""), {}
        if path == "/api/library":
            media, folders = catalog()
            data = json.dumps({"server_id": node_id, "media": [{key: value for key, value in item.items() if key not in {"path", "folder", "hidden"}} for item in media if not item["hidden"]], "folders": folders}).encode()
            return 200, "application/json", len(data), bytes_body(data), {}
        prefix = "/api/media/"
        if not path.startswith(prefix): raise HTTPException(404, "not found")
        media_id = path.removeprefix(prefix)
        items, _ = catalog()
        match = next((item for item in items if item["id"] == media_id), None)
        if not match: raise HTTPException(404, "media not found")
        size, start, end = match["path"].stat().st_size, 0, None
        if value := request.get("range"):
            try:
                unit, bounds = value.split("=", 1); first, _, last = bounds.partition("-")
                if unit != "bytes": raise ValueError
                if first:
                    start, end = int(first), min(int(last), size - 1) if last else size - 1
                else:
                    start, end = max(0, size - int(last)), size - 1
                if start < 0 or start > end or end >= size: raise ValueError
            except ValueError: raise HTTPException(416, "invalid range")
        length = (end - start + 1) if end is not None else size
        headers = {"accept-ranges": "bytes", "x-bjorn-total-length": str(size)}
        if end is not None: headers["content-range"] = f"bytes {start}-{end}/{size}"
        return (206 if end is not None else 200), match["content_type"], length if length <= 32 * 1024 * 1024 else 0, file_body(match["path"], start, length), headers

    @app.on_event("startup")
    async def advertise():
        service_type = "_bjorn._tcp.local."
        host = socket.gethostname().removesuffix(".local")
        service = ServiceInfo(service_type, f"{settings.library_name}.{service_type}", port=settings.port, properties={"name": settings.library_name, "node_id": node_id}, server=f"{host}.local.", parsed_addresses=addresses())
        app.state.zeroconf, app.state.service = AsyncZeroconf(), service
        app.state.tunnel_connected = False
        app.state.register_task = asyncio.create_task(app.state.zeroconf.async_register_service(service, allow_name_change=True))
        if settings.control_plane_url and settings.server_id and settings.tunnel_secret:
            app.state.tunnel_task = asyncio.create_task(CloudTunnel(settings, tunnel_request, lambda value: setattr(app.state, "tunnel_connected", value)).run())

    @app.on_event("shutdown")
    async def stop_advertising():
        for task in airplay_tasks.values(): task.cancel()
        await asyncio.gather(*airplay_tasks.values(), return_exceptions=True)
        if register_task := getattr(app.state, "register_task", None):
            register_task.cancel()
        if tunnel_task := getattr(app.state, "tunnel_task", None):
            tunnel_task.cancel()
            try: await tunnel_task
            except asyncio.CancelledError: pass
        await app.state.zeroconf.async_unregister_service(app.state.service)
        await app.state.zeroconf.async_close()

    @app.get("/api/health")
    def health(): return {"ok": True, "name": "Bjorn Server", "tunnel_connected": app.state.tunnel_connected}

    @app.get("/api/library")
    def library():
        media, folders = catalog()
        return {"server_id": node_id, "airplay_base": airplay_base(), "media": [{key: value for key, value in item.items() if key not in {"path", "folder", "hidden"}} for item in media if not item["hidden"]], "folders": folders}

    @app.put("/api/library/order")
    def reorder_library(payload: OrderInput):
        update_order(payload)
        return {"ok": True}

    @app.put("/api/library/folder-media-kind")
    def set_folder_media_kind(payload: FolderMediaKindInput):
        update_folder_media_kind(payload)
        return {"ok": True}

    @app.get("/api/media/{media_id}")
    def media(media_id: str):
        items, _ = catalog()
        match = next((item for item in items if item["id"] == media_id), None)
        if not match: raise HTTPException(404, "media not found")
        return FileResponse(match["path"], media_type=match["content_type"])

    @app.get("/api/airplay/{media_id}/{filename}")
    async def airplay(media_id: str, filename: str):
        target = await airplay_file(media_id, filename)
        content_type = "application/vnd.apple.mpegurl" if filename.endswith(".m3u8") else "text/vtt" if filename.endswith(".vtt") else "video/mp2t"
        return FileResponse(target, media_type=content_type, headers={"Cache-Control": "no-store"} if filename.endswith(".m3u8") else {})

    return app


def app_from_env(): return create_app(Settings.from_env())
