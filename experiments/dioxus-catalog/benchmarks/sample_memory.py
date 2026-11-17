"""Read macOS footprints after the caller verifies the foreground catalog.

Usage: python3 sample_memory.py swift|poc MAIN_PID SERVER_LOG START_BYTE
The caller records START_BYTE before starting the application and checks the UI.
"""
import json
import re
import subprocess
import sys
import time

label, main_pid, log_path, start_byte = sys.argv[1:]
if label not in ("swift", "poc"):
    raise SystemExit("Use swift ou poc.")
time.sleep(5)
ps = subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True, check=True).stdout
pids = {"principal": int(main_pid)}
if label == "poc":
    for role in ("GPU", "Networking", "WebContent"):
        found = [int(line.split(None, 1)[0]) for line in ps.splitlines() if "/com.apple.WebKit." + role + ".xpc/" in line]
        if len(found) != 1:
            raise SystemExit(f"Esperado um processo {role}, encontrados {len(found)}")
        pids[role] = found[0]
values = {}
for role, pid in pids.items():
    output = subprocess.run(["footprint", "-p", str(pid)], capture_output=True, text=True, check=True).stdout
    line = next(line.strip() for line in output.splitlines() if line.strip().startswith("phys_footprint:"))
    match = re.fullmatch(r"phys_footprint:\s+([0-9.]+)\s+(KB|MB|GB)", line)
    if not match:
        raise SystemExit(f"Formato desconhecido: {line}")
    values[role] = {"pid": pid, "raw": line, "MB": float(match[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[match[2]]}
with open(log_path, "rb") as file:
    file.seek(int(start_byte))
    lines = file.read().decode().splitlines()
thumbs = [line for line in lines if "GET /api/media/" in line and "/thumbnail" in line]
errors = [line for line in thumbs if not re.search(r'" 200 ', line)]
print(json.dumps({"client": label, "timestamp": time.time(), "footprints": values, "total_MB": round(sum(v["MB"] for v in values.values()), 3), "thumbnail_responses": len(thumbs), "thumbnail_errors": len(errors)}))
