#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 双击更新 Claude 桌面版和 Chrome（不用重启容器；更新后在桌面里重新打开 Claude 即可）
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-instance.sh
. mac/lib-instance.sh
instance_pick "${1:-}"
instance_use "$PICKED" || fail "没有这个实例：$PICKED"
dc exec -u root desktop /usr/local/bin/box-update
show_notice
echo "按回车关闭"; read -r
