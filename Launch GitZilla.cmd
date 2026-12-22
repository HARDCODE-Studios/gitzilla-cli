@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0connect-ui.ps1" -InitialRepoPath "%CD%"
