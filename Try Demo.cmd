@echo off
start "" conhost.exe --headless powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0ClaudeProgress.ps1" -Demo
