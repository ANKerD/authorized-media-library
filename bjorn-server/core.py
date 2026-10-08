import mimetypes
import os
import socket
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from zeroconf import ServiceInfo
from zeroconf.asyncio import AsyncZeroconf


@dataclass(frozen=True)
class Settings:
    root: Path
    library_name: str
    port: int

    @classmethod
    def from_env(cls):
        return cls(Path(os.environ["MEDIA_ROOT"]).expanduser().resolve(), os.environ.get("LIBRARY_NAME", "Bjorn"), int(os.environ.get("PORT", "8081")))


def create_app(settings: Settings) -> FastAPI:
    if not settings.root.is_dir(): raise ValueError("MEDIA_ROOT must be an existing directory")
    app = FastAPI(title="Bjorn Server")

    def addresses():
        return list({sockaddr[0] for *_, sockaddr in socket.getaddrinfo(socket.gethostname(), None) if not sockaddr[0].startswith(("127.", "::1"))}) or ["127.0.0.1"]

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

    @app.on_event("startup")
    async def advertise():
        service_type = "_bjorn._tcp.local."
        host = socket.gethostname().removesuffix(".local")
        service = ServiceInfo(service_type, f"{settings.library_name}.{service_type}", port=settings.port, properties={"name": settings.library_name}, server=f"{host}.local.", parsed_addresses=addresses())
        app.state.zeroconf, app.state.service = AsyncZeroconf(), service
        await app.state.zeroconf.async_register_service(service, allow_name_change=True)

    @app.on_event("shutdown")
    async def stop_advertising():
        await app.state.zeroconf.async_unregister_service(app.state.service)
        await app.state.zeroconf.async_close()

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
