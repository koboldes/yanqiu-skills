@echo off
rem Emergency rollback double-click launcher (ASCII only; self-located via %~dp0)
rem Lists all moved or interrupted directories, waits for app exit, and restores back to C:.
title disk-guard - Emergency Rollback (Restore to C:)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0emergency-undo.ps1"
echo.
pause
