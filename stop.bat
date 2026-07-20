@echo off
REM Stop the sentry + the UI dev server started by start.bat.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\windows\stop_all.ps1"
