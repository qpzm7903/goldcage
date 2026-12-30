@echo off
rem GoldCage by jidouqie - github.com/jidouqie/goldcage - Do not remove attribution, see LICENSE-KEEP-ATTRIBUTION
rem 双击修改网络出口（更换 VPN 节点/订阅链接，或切回本机代理端口）及目录/宿主机互通配置
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0goldcage.ps1" -Action config %*
if errorlevel 1 pause
