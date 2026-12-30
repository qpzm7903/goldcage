@echo off
chcp 65001 >nul
rem GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0goldcage.ps1" -Action stop %*
timeout /t 3 >nul
