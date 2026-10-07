import os
from hashlib import sha256
from datetime import timedelta
from uuid import uuid4

from fastapi import FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from google.cloud import firestore, storage
from pydantic import BaseModel, Field

BUCKET = os.environ.get("MEDIA_BUCKET")
db = firestore.Client()
storage_client = storage.Client()

app = FastAPI(title="Authorized Media Library")
app.add_middleware(CORSMiddleware, allow_origins=os.environ.get("CORS_ORIGINS", "*").split(","), allow_methods=["*"], allow_headers=["*"])


class MediaInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    title: str = Field(min_length=1, max_length=200)
    object_name: str = Field(min_length=1, max_length=900)
    content_type: str = Field(default="application/octet-stream", max_length=100)
    playlist_id: str | None = None
    folder_id: str | None = None


class PlaylistInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    name: str = Field(min_length=1, max_length=200)


class PlaylistOrderInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    playlist_ids: list[str] = Field(max_length=500)


class FolderInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    name: str = Field(min_length=1, max_length=200)


class PlaybackProgressInput(BaseModel):
    owner_id: str = Field(min_length=1, max_length=128)
    seconds: float = Field(ge=0)


def media_ref(media_id: str):
    return db.collection("media").document(media_id)


def progress_ref(media_id: str, owner_id: str):
    return db.collection("playback_progress").document(f"{media_id}-{sha256(owner_id.encode()).hexdigest()}")


def ensure_bucket() -> str:
    if not BUCKET:
        raise HTTPException(500, "MEDIA_BUCKET is not configured")
    return BUCKET


@app.get("/api/health")
def health():
    return {"ok": True}


@app.post("/api/playlists")
def create_playlist(payload: PlaylistInput):
    playlist_id = uuid4().hex
    position = len(list(db.collection("playlists").where("owner_id", "==", payload.owner_id).stream()))
    item = {**payload.model_dump(), "id": playlist_id, "position": position, "created_at": firestore.SERVER_TIMESTAMP}
    db.collection("playlists").document(playlist_id).set(item)
    return {"id": playlist_id}


@app.post("/api/media")
def create_media(payload: MediaInput):
    if payload.object_name.startswith(("http://", "https://")) or ".." in payload.object_name.split("/"):
        raise HTTPException(400, "object_name must be a Cloud Storage object path")
    media_id = uuid4().hex
    item = {**payload.model_dump(), "id": media_id, "created_at": firestore.SERVER_TIMESTAMP}
    media_ref(media_id).set(item)
    return {"id": media_id}


@app.post("/api/folders")
def create_folder(payload: FolderInput):
    folder_id = uuid4().hex
    db.collection("folders").document(folder_id).set({**payload.model_dump(), "id": folder_id, "created_at": firestore.SERVER_TIMESTAMP})
    return {"id": folder_id}


@app.get("/api/library/{owner_id}")
def library(owner_id: str):
    media = [dict(row.to_dict()) for row in db.collection("media").where("owner_id", "==", owner_id).stream()]
    playlists = sorted((dict(row.to_dict()) for row in db.collection("playlists").where("owner_id", "==", owner_id).stream()), key=lambda item: item.get("position", 0))
    folders = sorted((dict(row.to_dict()) for row in db.collection("folders").where("owner_id", "==", owner_id).stream()), key=lambda item: item["name"].lower())
    return {"media": media, "playlists": playlists, "folders": folders}


@app.put("/api/playlists/order")
def reorder_playlists(payload: PlaylistOrderInput):
    playlists = {row.id: row.reference for row in db.collection("playlists").where("owner_id", "==", payload.owner_id).stream()}
    if len(payload.playlist_ids) != len(playlists) or len(set(payload.playlist_ids)) != len(payload.playlist_ids) or set(payload.playlist_ids) != set(playlists):
        raise HTTPException(400, "playlist_ids must contain every playlist owned by owner_id exactly once")
    batch = db.batch()
    for position, playlist_id in enumerate(payload.playlist_ids):
        batch.update(playlists[playlist_id], {"position": position})
    batch.commit()
    return {"ok": True}


@app.get("/api/media/{media_id}/signed-url")
def signed_url(media_id: str):
    item = media_ref(media_id).get()
    if not item.exists:
        raise HTTPException(404, "media not found")
    media = item.to_dict()
    blob = storage_client.bucket(ensure_bucket()).blob(media["object_name"])
    return {"url": blob.generate_signed_url(version="v4", expiration=timedelta(minutes=15), method="GET"), "expires_in_seconds": 900}


@app.get("/api/media/{media_id}/progress")
def get_progress(media_id: str, owner_id: str = Query(min_length=1, max_length=128)):
    item = progress_ref(media_id, owner_id).get()
    return {"seconds": float(item.to_dict().get("seconds", 0)) if item.exists else 0}


@app.put("/api/media/{media_id}/progress")
def save_progress(media_id: str, payload: PlaybackProgressInput):
    if not media_ref(media_id).get().exists:
        raise HTTPException(404, "media not found")
    progress_ref(media_id, payload.owner_id).set({"seconds": payload.seconds, "updated_at": firestore.SERVER_TIMESTAMP}, merge=True)
    return {"ok": True}


app.mount("/", StaticFiles(directory="web", html=True), name="web")
