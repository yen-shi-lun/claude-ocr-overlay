@echo off
chcp 65001 > nul
title Claude Translation - Check Missing
echo.
echo ================================================
echo   Check for missing translations
echo ================================================
echo.

cd /d "%~dp0"
node update-dict.js --check

echo.
pause
