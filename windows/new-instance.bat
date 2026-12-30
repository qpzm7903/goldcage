@echo off
chcp 65001 >nul
rem GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
rem 双击新建一套独立隔离的 GoldCage 实例（独立端口、独立数据卷、可分别导入不同 VPN 节点链接实现出口 IP 100% 隔离）
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0goldcage.ps1" -Action new-instance %*
if errorlevel 1 pause
