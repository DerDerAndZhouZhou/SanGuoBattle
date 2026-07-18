@echo off
setlocal
cd /d "%~dp0"
where node >nul 2>nul
if errorlevel 1 (
  echo [Frame Tuner] Node.js 18 or newer was not found in PATH.
  echo Install Node.js, reopen this window, and run this file again.
  pause
  exit /b 1
)
node tools\animation_tuner\server.js
if errorlevel 1 (
  echo.
  echo [Frame Tuner] The server stopped with an error.
  pause
)
endlocal

