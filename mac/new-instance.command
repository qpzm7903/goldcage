#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 双击新建一套 GoldCage 并启动：独立的端口、数据卷（可以登录另一个账号）、主机名、硬件身份和上游代理。
# 也可以在终端里指定名字：mac/new-instance.command work
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib-instance.sh
. mac/lib-instance.sh

name="${1:-}"
if [ -z "$name" ]; then
  echo "【新建实例】"
  echo "  已有实例：$(instance_list | paste -sd ' ' -)"
  read -r -p "  给新实例起个名字（小写字母、数字、连字符，例如 work）：" name
fi
ensure_docker   # 先启动 Docker，才能查出和其他目录的环境有没有冲突
new_instance "$name"
start_instance "$name"
show_notice
echo "以后双击 start.command 时会出现实例列表，可以选择启动哪一套。"
[ -t 0 ] && { echo "按回车关闭"; read -r; }
