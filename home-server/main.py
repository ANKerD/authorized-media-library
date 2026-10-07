import asyncio
import json
import mimetypes
import os
import urllib.request
from hashlib import sha256
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse

ROOT = Path(os.environ["MEDIA_ROOT"]).expanduser().resolve()
OWNER_ID = os.environ["OWNER_ID"]
CONTROL_PLANE_URL = os.environ["CONTROL_PLANE_URL"].rstrip("/")
NODE_URL = os.environ["NODE_URL"].rstrip("/")
app = FastAPI(title="Authorized Media Library Home Server")


def catalog():
    media, folders = [], {}
    for path in ROOT.rglob("*"):
        if not path.is_file() or any(part.startswith(".") for part in path.relative_to(ROOT).parts):
            continue
        relative = path.relative_to(ROOT)
        folder = relative.parent
        folder_id = None if folder == Path(".") else sha256(str(folder).encode()).hexdigest()
        if folder_id: folders[folder_id] = {"id": folder_id, "name": str(folder)}
        media.append({"id": sha256(str(relative).encode()).hexdigest(), "title": path.stem, "content_type": mimetypes.guess_type(path.name)[0] or "application/octet-stream", "folder_id": folder_id, "path": path})
    return media, sorted(folders.values(), key=lambda item: item["name"].lower())


async def register():
    payload = json.dumps({"owner_id": OWNER_ID, "endpoint": NODE_URL}).encode()
    request = urllib.request.Request(f"{CONTROL_PLANE_URL}/api/nodes", data=payload, headers={"Content-Type": "application/json"}, method="PUT")
    await asyncio.to_thread(urllib.request.urlopen, request, timeout=10)


async def heartbeat():
    while True:
        try: await register()
        except Exception: pass
        await asyncio.sleep(60)


@app.on_event("startup")
async def start_heartbeat():
    app.state.heartbeat = asyncio.create_task(heartbeat())


@app.get("/api/health")
def health():
    return {"ok": True}


@app.get("/api/library")
def library():
    media, folders = catalog()
    return {"media": [{key: value for key, value in item.items() if key != "path"} for item in media], "folders": folders}


@app.get("/api/media/{media_id}")
def media(media_id: str):
    items, _ = catalog()
    match = next((item for item in items if item["id"] == media_id), None)
    if not match: raise HTTPException(404, "media not found")
    return FileResponse(match["path"], media_type=match["content_type"])
