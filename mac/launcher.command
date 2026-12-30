#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 双击启动 GoldCage 可视化启动器（多环境隔离管理面板），并在本机 /Applications 安装原生 GoldCage.app
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-instance.sh
. mac/lib-instance.sh

start_or_reuse_launcher() {
  local state_file="$PWD/.launcher-state" pid="" port="" _
  if [ -f "$state_file" ]; then
    IFS=: read -r pid port <"$state_file"
    if [ -n "$pid" ] && [ -n "$port" ] && kill -0 "$pid" 2>/dev/null \
       && curl -fsSL -m 1 "http://127.0.0.1:${port}/api/ping" >/dev/null 2>&1; then
      LAUNCHER_URL="http://127.0.0.1:${port}"
      return 0
    fi
    rm -f "$state_file"
  fi

  nohup /usr/bin/perl "$PWD/launcher/server.pl" >/tmp/goldcage-launcher.log 2>&1 &
  for _ in $(seq 1 30); do
    if [ -f "$state_file" ]; then
      IFS=: read -r pid port <"$state_file"
      if [ -n "$port" ] && curl -fsSL -m 1 "http://127.0.0.1:${port}/api/ping" >/dev/null 2>&1; then
        LAUNCHER_URL="http://127.0.0.1:${port}"
        return 0
      fi
    fi
    sleep 0.15
  done
  fail "启动器本地服务未能就绪，请查看 /tmp/goldcage-launcher.log"
}

open_or_reload_launcher_window() {
  local url="$1"
  if [ -d "/Applications/Google Chrome.app" ]; then
    # 若屏幕上已有打开的启动器窗口，直接刷新并前置该窗口（避免停留在旧缓存页面）；否则新开独立 App 窗口
    if ! focus_chrome_window "$url" reload; then
      open -na "Google Chrome" --args "--app=${url}" "--window-size=1160,800"
    fi
  elif [ -d "/Applications/Microsoft Edge.app" ]; then
    open -na "Microsoft Edge" --args "--app=${url}" "--window-size=1160,800"
  elif [ -d "/Applications/Chromium.app" ]; then
    open -na "Chromium" --args "--app=${url}" "--window-size=1160,800"
  else
    open "${url}"
  fi
}

start_or_reuse_launcher
install_goldcage_app

# 双击 .command 打开时改由应用来开窗口，程序坞里才会有 GoldCage 图标；应用自己调用时（GC_FROM_APP=1）直接开窗口
if [ "${NO_BROWSER:-0}" != "1" ] && { [ "${GC_FROM_APP:-0}" = 1 ] || ! open "$GOLDCAGE_APP_PATH" 2>/dev/null; }; then
  open_or_reload_launcher_window "${LAUNCHER_URL}"
fi

echo "✓ GoldCage 启动器已就绪：${LAUNCHER_URL}"
echo "✓ 本机应用已安装：${GOLDCAGE_APP_PATH:-/Applications/GoldCage.app}（右键程序坞里的图标 → 选项 → 在程序坞中保留，以后一点就开）"
