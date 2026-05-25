@echo off
chcp 65001 > nul
title Claude Translation - Interactive Mode
echo.
echo ================================================
echo   Interactive Add Translation Mode
echo   - Type English, press Enter
echo   - Type Chinese, press Enter
echo   - Leave English empty to finish
echo ================================================
echo.

cd /d "%~dp0"
node update-dict.js --interactive

echo.
pause
