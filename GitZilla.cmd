@echo off
if "%~1"=="" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0connect-ui.ps1" -InitialRepoPath "%CD%"
    exit /b 0
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0gitzilla.ps1" %*
exit /b %ERRORLEVEL%
