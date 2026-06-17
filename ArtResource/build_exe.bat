@echo off
REM ============================================================
REM  build_exe.bat - package a Python script into a one-file .exe
REM  (ASCII-only on purpose: cmd parses .bat in the system ANSI
REM   codepage, so non-ASCII text would corrupt parsing.)
REM
REM  Usage: double-click            -> builds convert_art.py
REM         build_exe.bat other.py  -> builds other.py
REM ============================================================
cd /d "%~dp0"

set "SRC=%~1"
if "%SRC%"=="" set "SRC=convert_art.py"
for %%F in ("%SRC%") do set "NAME=%%~nF"

if not exist "%SRC%" (
    echo [ERROR] source script not found: %SRC%
    goto :end
)

echo === Building %SRC%  -^>  %NAME%.exe ===
echo.

REM 1) ensure PyInstaller is available
python -m PyInstaller --version >nul 2>&1
if errorlevel 1 (
    echo PyInstaller not found, installing via pip...
    python -m pip install pyinstaller || goto :fail
)

REM 2) build: one-file console exe; exe -> this folder; build junk -> _build_tmp
python -m PyInstaller --onefile --console --name "%NAME%" --distpath . --workpath _build_tmp --specpath _build_tmp "%SRC%" || goto :fail

REM 3) remove build temp dir (keeps ArtResource clean)
rmdir /s /q _build_tmp 2>nul

echo.
echo === DONE -^> %~dp0%NAME%.exe ===
goto :end

:fail
echo.
echo *** BUILD FAILED - check the errors above ***

:end
echo.
pause
