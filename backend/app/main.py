import asyncio
import hmac
import json
import os
import uuid
from datetime import datetime, timedelta, timezone
from hashlib import sha256
from typing import AsyncIterator
from urllib.parse import parse_qs, urlparse

from fastapi import FastAPI, Header, HTTPException, Query, WebSocket, WebSocketDisconnect
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import StreamingResponse
from fastapi.staticfiles import StaticFiles
from google.cloud import firestore
from pydantic import BaseModel, Field
from yt_dlp import YoutubeDL

db = firestore.Client()
app = FastAPI(title="Bjorn Control Plane")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
TUNNEL_SECRET = os.environ.get("BJORN_TUNNEL_SECRET", "")


class Tunnel:
    def __init__(self, websocket: WebSocket):
        self.websocket = websocket
        self.responses: dict[str, asyncio.Queue[dict | bytes | None]] = {}

    async def receive(self):
        try:
            while True:
                message = await self.websocket.receive()
                if message["type"] == "websocket.disconnect": break
                if text := message.get("text"):
                    event = json.loads(text)
                    if queue := self.responses.get(event.get("id", "")):
                        await queue.put(None if event.get("type") == "end" else event)
                elif data := message.get("bytes"):
                    if queue := self.responses.get(str(uuid.UUID(bytes=data[:16]))): await queue.put(data[16:])
        finally:
            for queue in self.responses.values():
                while not queue.empty(): queue.get_nowait()
                queue.put_nowait(None)

    async def open(self, path: str, method: str = "GET", body: dict | None = None, range_header: str | None = None):
        request_id, queue = str(uuid.uuid4()), asyncio.Queue(maxsize=8)
        self.responses[request_id] = queue
        await self.websocket.send_text(json.dumps({"type": "request", "id": request_id, "path": path, "method": method, "body": body, "range": range_header, "tunnel": True, "window": 4}))
        try: event = await asyncio.wait_for(queue.get(), timeout=15)
        except BaseException:
            self.responses.pop(request_id, None)
            await self.websocket.send_text(json.dumps({"type": "cancel", "id": request_id}))
            raise
        if not isinstance(event, dict) or event.get("type") != "response":
            self.responses.pop(request_id, None)
            raise HTTPException(502, "Bjorn Server não respondeu")

        async def body() -> AsyncIterator[bytes]:
            try:
                while (chunk := await queue.get()) is not None:
                    if isinstance(chunk, bytes):
                        yield chunk
                        await self.websocket.send_text(json.dumps({"type": "ack", "id": request_id}))
            finally:
                self.responses.pop(request_id, None)
                try: await self.websocket.send_text(json.dumps({"type": "cancel", "id": request_id}))
                except Exception: pass

        return event, body()


tunnels: dict[str, Tunnel] = {}


def authorize(secret: str):
    if not TUNNEL_SECRET or not hmac.compare_digest(secret, TUNNEL_SECRET): raise HTTPException(401, "túnel não autorizado")


@app.get("/api/tunnels")
def list_tunnels(token: str = Query(min_length=1)):
    authorize(token)
    return {"node_ids": sorted(tunnels)}


class NodeInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    endpoint: str = Field(min_length=8, max_length=500)


class PlaybackProgressInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    seconds: float = Field(ge=0)


class DeviceDownloadsInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    media_ids: list[str] = Field(max_length=10_000)


class OrderInput(BaseModel):
    folder_id: str | None = None
    media_ids: list[str]


def key(*parts: str) -> str:
    return sha256(":".join(parts).encode()).hexdigest()


@firestore.transactional
def advance_progress(transaction, reference, seconds: float) -> float:
    current = reference.get(transaction=transaction)
    value = max(float(current.to_dict().get("seconds", 0)) if current.exists else 0, seconds)
    transaction.set(reference, {"seconds": value, "updated_at": firestore.SERVER_TIMESTAMP}, merge=True)
    return value


@app.get("/api/health")
def health():
    return {"ok": True}


@app.websocket("/api/tunnel/connect")
async def connect_tunnel(websocket: WebSocket, node_id: str = Query(min_length=1, max_length=128, pattern=r"^[a-z0-9][a-z0-9_-]*$")):
    if not TUNNEL_SECRET or not hmac.compare_digest(websocket.headers.get("x-bjorn-tunnel-secret", ""), TUNNEL_SECRET):
        await websocket.close(code=1008)
        return
    await websocket.accept()
    previous = tunnels.get(node_id)
    if previous: await previous.websocket.close(code=1012)
    tunnel = tunnels[node_id] = Tunnel(websocket)
    try:
        await tunnel.receive()
    except WebSocketDisconnect:
        pass
    finally:
        if tunnels.get(node_id) is tunnel: tunnels.pop(node_id, None)


@app.get("/api/tunnel/{node_id}/{path:path}")
async def proxy_tunnel(node_id: str, path: str, token: str = Query(min_length=1), range: str | None = Header(default=None)):
    authorize(token)
    tunnel = tunnels.get(node_id)
    if not tunnel: raise HTTPException(503, "Bjorn Server offline")
    event, body = await tunnel.open("/" + path if path.startswith("api/") else "/api/" + path, range_header=range)
    if event["status"] not in {200, 206}:
        tunnel.responses.pop(event["id"], None)
        raise HTTPException(event["status"], "mídia não encontrada")
    headers = {key: value for key, value in event.get("headers", {}).items() if key.lower() in {"content-length", "accept-ranges", "content-range", "x-bjorn-total-length"}}
    return StreamingResponse(body, status_code=event["status"], media_type=event.get("content_type", "application/octet-stream"), headers=headers)


@app.put("/api/tunnel/{node_id}/{path:path}")
async def proxy_tunnel_order(node_id: str, path: str, payload: OrderInput, token: str = Query(min_length=1)):
    authorize(token)
    tunnel = tunnels.get(node_id)
    if not tunnel: raise HTTPException(503, "Bjorn Server offline")
    event, body = await tunnel.open("/" + path if path.startswith("api/") else "/api/" + path, method="PUT", body=payload.model_dump())
    async for _ in body: pass
    if event["status"] != 200: raise HTTPException(event["status"], "não foi possível ordenar a biblioteca")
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
    seconds = advance_progress(db.transaction(), db.collection("playback_progress").document(key(media_id, payload.owner_id)), payload.seconds)
    return {"seconds": seconds}


@app.get("/api/devices/{device_id}/downloads")
def get_device_downloads(device_id: str, owner_id: str = Query(min_length=1, max_length=128)):
    item = db.collection("device_downloads").document(key(owner_id, device_id)).get()
    return {"media_ids": item.to_dict().get("media_ids", []) if item.exists else [], "configured": item.exists}


@app.put("/api/devices/{device_id}/downloads")
def save_device_downloads(device_id: str, payload: DeviceDownloadsInput):
    db.collection("device_downloads").document(key(payload.owner_id, device_id)).set({"media_ids": payload.media_ids, "updated_at": firestore.SERVER_TIMESTAMP})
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
