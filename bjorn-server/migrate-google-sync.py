"""Back up Firestore sync records and import them without changing existing IDs."""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
from urllib.parse import quote
from urllib.request import Request, urlopen

from core import sync_database


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--project", required=True)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--backup", type=Path, required=True)
    args = parser.parse_args()
    if not args.root.is_dir(): parser.error("root must exist")
    if args.backup.exists(): parser.error("backup already exists; use a new filename")
    token = subprocess.check_output(["gcloud", "auth", "print-access-token"], text=True).strip()
    backup = {}
    for collection in ("playback_progress", "device_downloads", "nodes"):
        documents, page = [], ""
        while True:
            url = f"https://firestore.googleapis.com/v1/projects/{quote(args.project, safe='')}/databases/(default)/documents/{collection}?pageSize=1000"
            if page: url += "&pageToken=" + quote(page, safe="")
            with urlopen(Request(url, headers={"Authorization": "Bearer " + token}), timeout=30) as response:
                result = json.load(response)
            documents.extend(result.get("documents", []))
            page = result.get("nextPageToken")
            if not page: break
        backup[collection] = documents
    args.backup.parent.mkdir(parents=True, exist_ok=True)
    with os.fdopen(os.open(args.backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as output:
        json.dump({"project": args.project, "collections": backup}, output)
    with sync_database(args.root) as db:
        for document in backup["playback_progress"]:
            value = document["fields"]["seconds"]
            seconds = float(value.get("doubleValue", value.get("integerValue", 0)))
            if not math.isfinite(seconds) or seconds < 0: raise ValueError("Invalid playback progress")
            db.execute("INSERT INTO playback_progress VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET seconds=MAX(seconds, excluded.seconds)", (document["name"].rsplit("/", 1)[-1], seconds))
        for document in backup["device_downloads"]:
            ids = [value["stringValue"] for value in document["fields"].get("media_ids", {}).get("arrayValue", {}).get("values", [])]
            db.execute("INSERT INTO device_downloads VALUES (?, ?) ON CONFLICT(id) DO NOTHING", (document["name"].rsplit("/", 1)[-1], json.dumps(ids)))
    print(json.dumps({collection: len(documents) for collection, documents in backup.items()}))


if __name__ == "__main__": main()
