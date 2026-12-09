@echo off
rem Double-click to open the CURRENT build of Rush Hour Rage in Roblox Studio.
rem It pulls the latest main from GitHub, rebuilds the test copy of your place
rem (build\Road_Rage_V2_Traffic.rbxlx) and opens it. Your original place is never changed.
rem First time: it looks for Road_Rage_V2.rbxlx in Downloads, Documents, Desktop and
rem RobloxProject. Elsewhere? Drag your place file onto this .bat once.
if "%~1"=="" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\open-latest.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\open-latest.ps1" -Place "%~1"
)
if errorlevel 1 pause
