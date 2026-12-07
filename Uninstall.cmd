@echo off
rem Leave the app folder (the Start menu shortcut starts here), so the uninstaller can delete it.
cd /d "%TEMP%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall.ps1"
pause
