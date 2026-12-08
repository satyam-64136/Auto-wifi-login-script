@echo off
title BOSE Wi-Fi Login
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BOSE-Login.ps1"
timeout /t 4 >nul
