#!/bin/bash
# 程序坞里的环境图标点击后运行：mac/open-desktop.sh <环境 ID>
# 窗口还开着就调到最前；没开就先核验出口再打开；需要用户处理时（桌面没启动、出口变了）改为打开启动器。
cd "$(dirname "$0")/.." || exit 1
id="$1"
NO_BROWSER=1 /bin/bash mac/launcher.command </dev/null >/tmp/goldcage-app.log 2>&1 \
  || { echo "启动器没有打开成功，详情见 /tmp/goldcage-app.log"; exit 1; }
port="$(cut -d: -f2 .launcher-state)"; token="$(cat .launcher-token)"
act() {
  curl -s -m 60 -H "X-GoldCage-Token: $token" -H 'Content-Type: application/json' \
    -d "{\"instance\":\"$id\",\"action\":\"$1\"}" "http://127.0.0.1:$port/api/action"
}
case "$(act focus-window)" in *'"launched":true'*) exit 0 ;; esac
r="$(act open)"
case "$r" in
  *'"blocked":true'*) ;;
  *'"opened":true'*) case "$(act open-window)" in *'"launched":true'*) exit 0 ;; esac ;;
esac
GC_FROM_APP=1 exec /bin/bash mac/launcher.command </dev/null >/tmp/goldcage-app.log 2>&1
