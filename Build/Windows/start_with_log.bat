@echo off
setlocal
cd /d "%~dp0"
start "" powershell.exe -NoExit -NoProfile -ExecutionPolicy Bypass -File "%~dp0_run.ps1"
endlocal
