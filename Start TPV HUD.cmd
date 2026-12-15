@echo off
rem TPV HUD: only the HUD over the game, without the widget windows. Nothing is installed.
rem If the widget already runs, it switches to HUD only.
start "" powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0start.ps1" -HudOnly
