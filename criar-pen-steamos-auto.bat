@echo off
title Pen SteamOS automatica para SSD SATA
echo Pen SteamOS automatica para o PC de destino
echo A imagem original nao e alterada. A pen F: vai ser apagada.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0criar-pen-steamos-auto.ps1"
echo.
echo Terminou. Le a mensagem acima antes de fechar.
pause
