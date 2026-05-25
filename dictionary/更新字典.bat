@echo off
chcp 65001 > nul
title Claude Chinese Dictionary Updater
echo.
echo ================================================
echo   Claude Chinese Dictionary Auto-Updater
echo ================================================
echo.

where node >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Node.js not found. Install from https://nodejs.org/
    echo.
    pause
    exit /b 1
)

cd /d "%~dp0"
node update-dict.js

echo.
pause
