@echo off
setlocal
net session >nul 2>&1
if %errorlevel% neq 0 (
    set "SELF=%~f0"
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath $env:SELF -Verb RunAs"
    exit /b
)

chcp 65001 >nul
if not exist "%~dp0gost-bt-client.ps1" (
    echo [错误] 未找到 gost-bt-client.ps1，请确保它与本 BAT 位于同一目录。
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gost-bt-client.ps1"
if errorlevel 1 pause
exit /b
