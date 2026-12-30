@echo off
chcp 65001 >nul
rem GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
rem 双击启动 GoldCage 可视化多环境启动器，并在桌面与开始菜单安装独立窗口应用「GoldCage」
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\launcher\server.ps1" %*
if errorlevel 1 pause
