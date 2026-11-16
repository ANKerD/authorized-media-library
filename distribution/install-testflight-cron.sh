#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export BJORN_RELEASE_ROOT="$ROOT"
/usr/bin/python3 - <<'PY'
import fcntl
import os
import pathlib
import plistlib
import subprocess

root = pathlib.Path(os.environ['BJORN_RELEASE_ROOT'])
state = pathlib.Path.home() / 'Library/Application Support/Bjorn Releases'
state.mkdir(parents=True, exist_ok=True)
lock = (state / 'testflight.lock').open('a')
fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
logs = pathlib.Path.home() / 'Library/Logs/Bjorn Releases'
logs.mkdir(parents=True, exist_ok=True)
agent = pathlib.Path.home() / 'Library/LaunchAgents/com.andisodantas.bjorn-testflight-renewal.plist'
agent.parent.mkdir(parents=True, exist_ok=True)
agent.write_bytes(plistlib.dumps({
    'Label': 'com.andisodantas.bjorn-testflight-renewal',
    'ProgramArguments': ['/usr/bin/python3', str(root / 'distribution/renew-registered-iphone.py')],
    'WorkingDirectory': str(root),
    'EnvironmentVariables': {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'DEVELOPER_DIR': '/Applications/Xcode.app/Contents/Developer'},
    'RunAtLoad': True,
    'StartCalendarInterval': {'Minute': 0},
    'ProcessType': 'Background',
    'StandardOutPath': str(logs / 'testflight.log'),
    'StandardErrorPath': str(logs / 'testflight.log'),
}))
domain = 'gui/' + str(os.getuid())
subprocess.run(['launchctl', 'bootout', domain, str(agent)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(['launchctl', 'bootstrap', domain, str(agent)], check=True)
print('Installed:', agent)
print('Verifica a renovação local do iPhone a cada hora; não envia ao TestFlight.')
PY
