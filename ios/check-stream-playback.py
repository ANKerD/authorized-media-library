"""Check M4A playback through the real server while expensive-network restrictions are active."""
import json
import math
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.request import ProxyHandler, build_opener
import wave

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "bjorn-server"))
from core import media_processing

with tempfile.TemporaryDirectory(prefix="bjorn-stream-check-") as directory:
    library = Path(directory) / "library"
    library.mkdir()
    wav, audio = Path(directory) / "tone.wav", library / "tone.m4a"
    with wave.open(str(wav), "wb") as output:
        output.setparams((1, 2, 44100, 0, "NONE", "not compressed"))
        output.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * n / 44100))) for n in range(44100 * 3)))
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", str(wav), str(audio)], check=True)
    media_processing(library, audio, "ready")
    state = Path(directory) / "network.json"
    stop = threading.Event()
    def heartbeat():
        while not stop.is_set():
            state.write_text(json.dumps({"blocked": True, "updated": time.time()}))
            stop.wait(0.5)
    heartbeat_thread = threading.Thread(target=heartbeat, daemon=True)
    heartbeat_thread.start()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    env = os.environ | {"MEDIA_ROOT": str(library), "BJORN_SERVER_ID": "smoke", "BJORN_NETWORK_STATE": str(state)}
    server = subprocess.Popen([sys.executable, "-m", "uvicorn", "core:app_from_env", "--factory", "--host", "0.0.0.0", "--port", str(port), "--log-level", "error"], cwd=root / "bjorn-server", env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    opener = build_opener(ProxyHandler({}))
    try:
        local = f"http://127.0.0.1:{port}"
        for _ in range(100):
            try:
                with opener.open(local + "/api/library", timeout=2) as response:
                    item, = json.load(response)["media"]
                break
            except HTTPError: raise
            except (OSError, URLError): time.sleep(0.1)
        else: raise RuntimeError("Server did not start")
        assert item["content_type"] == "audio/mp4"
        path = "/api/media/" + item["id"]
        with opener.open(local + path, timeout=5) as response:
            assert response.headers.get_content_type() == "audio/mp4"
        addresses = {address[4][0] for address in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET) if not address[4][0].startswith("127.")}
        assert addresses, "No non-loopback address available to check the network restriction"
        with opener.open(f"http://{next(iter(addresses))}:{port}" + path, timeout=5) as response:
            assert response.headers.get_content_type() == "audio/mp4"
        subprocess.run([sys.executable, str(root / "ios/check-audio-playback.py"), local + path], check=True)
        print("PASS M4A playback on loopback and direct LAN while expensive-network restrictions are active")
    finally:
        stop.set()
        server.terminate()
        server.wait(timeout=10)
