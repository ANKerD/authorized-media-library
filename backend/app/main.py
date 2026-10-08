import asyncio
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from urllib.parse import parse_qs, urlparse

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from google.cloud import firestore
from pydantic import BaseModel, Field
from yt_dlp import YoutubeDL

db = firestore.Client()
app = FastAPI(title="Bjorn Control Plane")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])


class NodeInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    endpoint: str = Field(min_length=8, max_length=500)


class PlaybackProgressInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    seconds: float = Field(ge=0)


def key(*parts: str) -> str:
    return sha256(":".join(parts).encode()).hexdigest()


@app.get("/api/health")
def health():
    return {"ok": True}


@app.put("/api/nodes")
def register_node(payload: NodeInput):
    if not payload.endpoint.startswith(("http://", "https://")):
        raise HTTPException(400, "endpoint must use http or https")
    db.collection("nodes").document(key(payload.owner_id)).set({"endpoint": payload.endpoint.rstrip("/"), "updated_at": firestore.SERVER_TIMESTAMP})
    return {"ok": True}


@app.get("/api/nodes/{owner_id}")
def get_node(owner_id: str):
    node = db.collection("nodes").document(key(owner_id)).get()
    if not node.exists:
        raise HTTPException(404, "node not registered")
    item = node.to_dict()
    updated_at = item.get("updated_at")
    online = bool(updated_at and datetime.now(timezone.utc) - updated_at < timedelta(minutes=2))
    return {"endpoint": item["endpoint"], "online": online}


@app.get("/api/media/{media_id}/progress")
def get_progress(media_id: str, owner_id: str = Query(min_length=1, max_length=128)):
    item = db.collection("playback_progress").document(key(media_id, owner_id)).get()
    return {"seconds": float(item.to_dict().get("seconds", 0)) if item.exists else 0}


@app.put("/api/media/{media_id}/progress")
def save_progress(media_id: str, payload: PlaybackProgressInput):
    db.collection("playback_progress").document(key(media_id, payload.owner_id)).set({"seconds": payload.seconds, "updated_at": firestore.SERVER_TIMESTAMP}, merge=True)
    return {"ok": True}


@app.get("/api/youtube/urls")
async def youtube_urls(url: str):
    parsed = urlparse(url)
    query, host = parse_qs(parsed.query), parsed.hostname
    video_id = (query.get("v") or [parsed.path.removeprefix("/shorts/").split("/")[0] if host != "youtu.be" else parsed.path.lstrip("/").split("/")[0]])[0]
    if parsed.scheme != "https" or host not in {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"}:
        raise HTTPException(422, "use an HTTPS YouTube video or playlist URL")
    if not query.get("list") and len(video_id) == 11 and all(character.isalnum() or character in "_-" for character in video_id):
        return {"title": None, "videos": [{"title": None, "url": f"https://www.youtube.com/watch?v={video_id}"}]}
    if not query.get("list"):
        raise HTTPException(422, "use an HTTPS YouTube video or playlist URL")
    try:
        info = await asyncio.to_thread(lambda: YoutubeDL({"extract_flat": True, "quiet": True, "no_warnings": True}).extract_info(url, download=False))
    except Exception as error:
        raise HTTPException(502, "could not read YouTube playlist") from error
    videos = [{"title": entry.get("title", "Untitled"), "url": f"https://www.youtube.com/watch?v={entry['id']}"} for entry in info.get("entries") or [] if entry and len(entry.get("id", "")) == 11]
    return {"title": info.get("title"), "videos": videos}


app.mount("/", StaticFiles(directory="web", html=True), name="web")
