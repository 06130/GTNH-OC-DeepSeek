#!/usr/bin/env bash
# Boot OpenOS in a terminal outside the game (Git Bash / WSL-side launcher).
# For full interactive keyboard support prefer run.bat in a Windows console.
cd "$(dirname "$0")" || exit 1
while true; do
  ".venv/Scripts/python.exe" emu/host.py "$@"
  code=$?
  [ "$code" -eq 42 ] || exit "$code"   # 42 = OpenOS reboot
done
