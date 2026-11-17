#!/bin/zsh
set -euo pipefail

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
PYTHON="$SERVER_DIR/.venv/bin/python"
BUNDLED_PYTHON="$SERVER_DIR/python/bin/python3"
if [ -x "$BUNDLED_PYTHON" ]; then PYTHON="$BUNDLED_PYTHON"; fi
LABEL="com.andisodantas.bjorn-server"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs/Bjorn Server"
if [ -n "${BJORN_APP_EXECUTABLE:-}" ] && [ -x "$BJORN_APP_EXECUTABLE" ]; then
  PROGRAM_ARGUMENTS="<string>$BJORN_APP_EXECUTABLE</string><string>--daemon</string>"
else
  PROGRAM_ARGUMENTS="<string>$PYTHON</string><string>$SERVER_DIR/daemon.py</string>"
fi

mkdir -p "$HOME/Library/LaunchAgents" "$LOG_DIR"
if [ ! -x "$BUNDLED_PYTHON" ] && { [ ! -x "$PYTHON" ] || ! "$PYTHON" -c 'import sys; assert sys.version_info >= (3, 11)' >/dev/null 2>&1; }; then
  BOOTSTRAP_PYTHON="${BJORN_PYTHON:-/opt/homebrew/bin/python3.11}"
  if [ ! -x "$BOOTSTRAP_PYTHON" ]; then BOOTSTRAP_PYTHON="$(command -v python3)"; fi
  rm -rf "$SERVER_DIR/.venv"
  "$BOOTSTRAP_PYTHON" -m venv "$SERVER_DIR/.venv"
fi
if [ ! -x "$BUNDLED_PYTHON" ] && ! "$PYTHON" -c 'import fastapi, uvicorn, yt_dlp, yt_dlp_ejs, zeroconf, send2trash, faster_whisper, pysubs2, srt, async_upnp_client; from importlib.metadata import version; assert version("yt-dlp") == "2026.10.26"' >/dev/null 2>&1; then
  "$PYTHON" -m pip install -r "$SERVER_DIR/requirements.txt" -r "$SERVER_DIR/requirements-subtitles.txt"
fi
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>$PROGRAM_ARGUMENTS</array>
  <key>WorkingDirectory</key><string>$SERVER_DIR</string>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
  <key>LimitLoadToSessionType</key><array><string>Aqua</string></array>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG_DIR/daemon.log</string>
  <key>StandardErrorPath</key><string>$LOG_DIR/daemon-error.log</string>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
# RunAtLoad already starts the launcher; killing it here can orphan its Python child.
echo "Bjorn Server Daemon instalado e iniciado."
