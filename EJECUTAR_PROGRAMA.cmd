@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0GestorImpresoras.ps1"
if errorlevel 1 (
  echo.
  echo El programa no pudo iniciarse. Revise que GestorImpresoras.ps1 este en esta misma carpeta.
  pause
)
