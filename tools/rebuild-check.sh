#!/bin/bash
# 对运行中的实例验证预检没有修改状态。无需停机。
set -eo pipefail
cd "$(dirname "$0")/.."
. mac/lib-instance.sh
instance_use "${1:-default}"
state() {
  shasum -a 256 "$ENV_FILE" "$(instance_singbox_path)"
  docker inspect -f '{{.Id}} {{.Image}} {{.State.StartedAt}}' "$(dc ps -q desktop)" "$(dc ps -q net)"
  docker volume ls --format '{{.Name}}' | LC_ALL=C sort
  if [ -d "$HOME/goldcage-backups/$PROJECT" ]; then
    find "$HOME/goldcage-backups/$PROJECT" -print | LC_ALL=C sort
  fi
  docker image ls --no-trunc --format '{{.Repository}}:{{.Tag}} {{.ID}}' | LC_ALL=C sort
}
before="$(state)"
/bin/bash mac/rebuild.command --check "$INSTANCE"
[ "$before" = "$(state)" ] || fail "检查期间实例、配置、卷、备份目录或镜像标签有变化"
echo "预检未改变实例、配置、卷、备份目录或镜像标签"
