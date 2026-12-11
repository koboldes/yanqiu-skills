@echo off
rem Manual double-click launcher for AI data relocation (ASCII only; universal across any data drive)
rem Resolves per-machine DataRoot automatically (or prompts on first run), shows rollback path, waits for app exit, then moves & restarts app.
title disk-guard - Move AI Data off C:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0move-ai.ps1" -Wait -Interactive -QuietSec 6
echo.
pause
