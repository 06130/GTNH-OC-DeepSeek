@echo off
rem Boot OpenOS (OpenComputers) in this terminal, outside the game.
rem Usage examples:
rem   run.bat                          boot the default OpenOS image interactively
rem   run.bat --debug                  also write machine debug info to emu\emu.log
rem   run.bat --os-dir "path\to\fs"    boot another OpenOS filesystem tree
rem Keys: Ctrl+C = OpenOS interrupt, Ctrl+] = quit emulator immediately.
rem OpenOS `reboot` exits with code 42, which loops here.
setlocal
cd /d "%~dp0"

:boot
".venv\Scripts\python.exe" "emu\host.py" %*
if %errorlevel%==42 goto boot
endlocal
