"""Compare served downloads and full HTTP ranges with files on disk (no writes)."""
import concurrent.futures
import hashlib
import json
import os
import sys
import urllib.request
from pathlib import Path
from urllib.parse import urlencode


def main():
    if len(sys.argv) != 4:
        raise SystemExit("Usage: python3 check-downloads.py BASE_URL MEDIA_ROOT FOLDER")
    base, root, folder = sys.argv[1].rstrip("/"), Path(sys.argv[2]).resolve(), sys.argv[3].strip("/")
    token = os.environ.get("BJORN_TUNNEL_TOKEN", "")
    query = "?" + urlencode({"token": token}) if token else ""
    with urllib.request.urlopen(base + "/api/library" + query, timeout=30) as response:
        items = json.load(response)["media"]
    items = [item for item in items if item["sort_key"].startswith(folder + "/")]
    assert items, "No files found in the requested folder"

    def check(item):
        path = (root / item["sort_key"]).resolve()
        assert path.is_relative_to(root), "Catalog path outside media root"
        with path.open("rb") as source:
            expected = hashlib.file_digest(source, "sha256").digest()
        size = path.stat().st_size
        assert size == item["size"] > 0, f"Incorrect catalog size: {item['sort_key']}"
        for ranged in (False, True):
            headers = {"Range": f"bytes=0-{size - 1}"} if ranged else {}
            request = urllib.request.Request(base + "/api/media/" + item["id"] + query, headers=headers)
            digest, received = hashlib.sha256(), 0
            with urllib.request.urlopen(request, timeout=60) as response:
                assert response.status == (206 if ranged else 200)
                if ranged:
                    assert response.headers["Content-Range"] == f"bytes 0-{size - 1}/{size}", "Truncated HTTP range"
                while chunk := response.read(65536):
                    digest.update(chunk)
                    received += len(chunk)
            assert received == size and digest.digest() == expected, f"Corrupt download: {item['sort_key']}"
        print(f"PASS {item['sort_key']}: {size} bytes, complete download and HTTP range match SHA-256", flush=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(check, items))
    print(f"PASS {len(items)} files; up to 4 simultaneous transfers")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Never expose credential-bearing URLs in a traceback.
        raise SystemExit(f"FAIL {type(error).__name__}: {error if isinstance(error, AssertionError) else 'transfer could not be verified'}") from None
