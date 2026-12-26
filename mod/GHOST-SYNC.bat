@echo off
title Ghost Sync v1.6.56 - South Park Coop
cd /d %~dp0
echo ==================================================
echo   GHOST SYNC v1.6.56 (2 PCs via Radmin)
echo   Jogo ABERTO NO MENU PRINCIPAL nos dois PCs.
echo   ATENCAO: os DOIS PCs na v1.6.56 (ataque do fantasma).
echo ==================================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GhostSync.ps1"
echo.
pause
