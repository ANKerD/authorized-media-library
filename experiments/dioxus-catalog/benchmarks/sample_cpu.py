"""Sample process CPU for a manually verified playback interval on macOS."""
import json
import subprocess
import sys
import time

label, pid_list = sys.argv[1:]
pids = [int(value) for value in pid_list.split(",")]
rows = []
end = time.monotonic() + 8
while time.monotonic() < end:
    result = subprocess.run(["ps", "-o", "pid=,time=", "-p", pid_list], capture_output=True, text=True, check=True)
    values = {}
    for line in result.stdout.splitlines():
        pid, value = line.split()
        values[int(pid)] = sum(float(part) * 60 ** index for index, part in enumerate(reversed(value.split(":"))))
    if set(values) != set(pids):
        raise SystemExit(f"Processos ausentes: {set(pids) - set(values)}")
    rows.append((time.time(), time.monotonic(), values))
    time.sleep(.2)
first, last = rows[0], rows[-1]
interval = last[1] - first[1]
deltas = {str(pid): round(last[2][pid] - first[2][pid], 2) for pid in pids}
print(json.dumps({"client": label, "first_unix": first[0], "last_unix": last[0], "seconds": round(interval, 3), "cpu_seconds": deltas, "cpu_percent": round(100 * sum(deltas.values()) / interval, 3), "samples": len(rows)}))
