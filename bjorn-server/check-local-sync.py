"""HTTP smoke check: isolated servers, concurrent progress and persistence after restart."""
import concurrent.futures
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen


def main():
    with tempfile.TemporaryDirectory(prefix="bjorn-sync-") as directory:
        root = Path(directory)
        (root / "audio.mp3").write_bytes(b"test media")
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0)); port = sock.getsockname()[1]
        def request(path, body=None):
            data = json.dumps(body).encode() if body is not None else None
            with urlopen(Request(f"http://127.0.0.1:{port}" + path, data=data, method="PUT" if data else "GET", headers={"Content-Type": "application/json"}), timeout=10) as response:
                return json.load(response)
        environment = os.environ | {"MEDIA_ROOT": str(root), "BJORN_SERVER_ID": "smoke"}
        for iteration in range(2):
            process = subprocess.Popen([sys.executable, "-m", "uvicorn", "core:app_from_env", "--factory", "--host", "127.0.0.1", "--port", str(port), "--log-level", "error"], cwd=Path(__file__).parent, env=environment)
            try:
                for _ in range(100):
                    try: library = request("/api/library"); break
                    except OSError: time.sleep(.05)
                else: raise RuntimeError("Server did not start")
                assert len(library["media"]) == 1
                media_id = library["media"][0]["id"]
                progress = f"/api/media/{media_id}/progress"
                downloads = "/api/devices/device-a/downloads"
                if not iteration:
                    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
                        list(pool.map(lambda seconds: request(progress, {"owner_id": "smoke", "seconds": seconds}), [120, 240, 180, 200, 0, 60]))
                    assert request(downloads + "?owner_id=smoke") == {"configured": False, "media_ids": []}
                    request(downloads, {"owner_id": "smoke", "media_ids": [media_id]})
                    try: request(progress + "?owner_id=another-server")
                    except HTTPError as error: assert error.code == 403
                    else: raise AssertionError("Foreign owner accepted")
                assert request(progress + "?owner_id=smoke")["seconds"] == 240
                assert request(downloads + "?owner_id=smoke")["media_ids"] == [media_id]
                if iteration:
                    request(downloads, {"owner_id": "smoke", "media_ids": []})
                    assert request(downloads + "?owner_id=smoke") == {"configured": True, "media_ids": []}
            finally:
                process.terminate(); process.wait(timeout=10)
        print("PASS concurrent max progress, device intent, owner isolation, hidden database and restart persistence")


if __name__ == "__main__": main()
