import asyncio
import json
import mimetypes
import os
import urllib.request
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse


@dataclass(frozen=True)
class Settings:
    root: Path
    owner_id: str
    control_plane_url: str
    node_url: str

    @classmethod
    def from_env(cls):
        return cls(Path(os.environ["MEDIA_ROOT"]).expanduser().resolve(), os.environ["OWNER_ID"], os.environ["CONTROL_PLANE_URL"].rstrip("/"), os.environ["NODE_URL"].rstrip("/"))


def create_app(settings: Settings) -> FastAPI:
    if not settings.root.is_dir(): raise ValueError("MEDIA_ROOT must be an existing directory")
    app = FastAPI(title="Bjorn Server")

    def catalog():
        media, folders = [], {}
        for path in settings.root.rglob("*"):
            if not path.is_file() or any(part.startswith(".") for part in path.relative_to(settings.root).parts): continue
            relative, folder = path.relative_to(settings.root), path.relative_to(settings.root).parent
            folder_id = None if folder == Path(".") else sha256(str(folder).encode()).hexdigest()
            if folder_id: folders[folder_id] = {"id": folder_id, "name": str(folder)}
            content_type = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
            media.append({"id": sha256(str(relative).encode()).hexdigest(), "title": path.stem, "content_type": content_type, "folder_id": folder_id, "folder": str(folder), "sort_key": str(relative), "path": path, "hidden": path.stem == "__thumb__" and content_type.startswith("image/")})
        thumbnails = {item["folder"]: item["id"] for item in media if item["hidden"]}
        for item in media:
            if item["content_type"].startswith(("audio/", "video/")): item["thumbnail_id"] = thumbnails.get(item["folder"])
        return media, sorted(folders.values(), key=lambda item: item["name"].lower())

    async def register():
        payload = json.dumps({"owner_id": settings.owner_id, "endpoint": settings.node_url}).encode()
        request = urllib.request.Request(f"{settings.control_plane_url}/api/nodes", data=payload, headers={"Content-Type": "application/json"}, method="PUT")
        await asyncio.to_thread(urllib.request.urlopen, request, timeout=10)

    async def heartbeat():
        while True:
            try: await register()
            except Exception: pass
            await asyncio.sleep(60)

    @app.on_event("startup")
    async def start_heartbeat():
        app.state.heartbeat = asyncio.create_task(heartbeat())

    @app.on_event("shutdown")
    async def stop_heartbeat():
        app.state.heartbeat.cancel()

    @app.get("/api/health")
    def health(): return {"ok": True, "name": "Bjorn Server"}

    @app.get("/api/library")
    def library():
        media, folders = catalog()
        return {"media": [{key: value for key, value in item.items() if key not in {"path", "folder", "hidden"}} for item in media if not item["hidden"]], "folders": folders}

    @app.get("/api/media/{media_id}")
    def media(media_id: str):
        items, _ = catalog()
        match = next((item for item in items if item["id"] == media_id), None)
        if not match: raise HTTPException(404, "media not found")
        return FileResponse(match["path"], media_type=match["content_type"])

    return app


def app_from_env(): return create_app(Settings.from_env())
