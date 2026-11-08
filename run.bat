@echo off
rem Cavern on Windows: double-click, or `run.bat local 2`. The real work is in run.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run.ps1" %*
