from datetime import datetime, timedelta, timezone
from hashlib import sha256

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from google.cloud import firestore
from pydantic import BaseModel, Field

db = firestore.Client()
app = FastAPI(title="Authorized Media Library Control Plane")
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


app.mount("/", StaticFiles(directory="web", html=True), name="web")
