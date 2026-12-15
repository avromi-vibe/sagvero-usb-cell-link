@echo off
start "USB Cell Link Adapter" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0..\adapter\Launch-Adapter.ps1"
