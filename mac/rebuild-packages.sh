#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION

# 比较运行层与原镜像，保护用户增装、改版的包及桌面应用。版本排序交给 Debian 自身。
check_packages() (
  set -o pipefail
  umask 077
  local old="$1" candidate="$2" dir="$3" base
  local query=(dpkg-query -W '-f=${db:Status-Status}\t${binary:Package}\t${Version}\n')
  local run=(docker run --rm --pull never --network none)
  base="$(docker inspect -f '{{index .Config.Labels "goldcage.original-image"}}' "$old")" || return 1
  [ -n "$base" ] || base="$(docker inspect -f '{{.Image}}' "$old")" || return 1
  installed() { awk '$1=="installed" {print $2 "\t" $3; n++} END {exit !n}' | LC_ALL=C sort; }
  docker exec "$old" "${query[@]}" | installed > "$dir/packages.before" || return 1
  "${run[@]}" --entrypoint dpkg-query "$base" "${query[@]:1}" | installed > "$dir/packages.base" || return 1
  "${run[@]}" --entrypoint dpkg-query "$candidate" "${query[@]:1}" | installed > "$dir/packages.candidate" || return 1
  diff -u "$dir/packages.before" "$dir/packages.candidate" > "$dir/packages.diff" || [ "$?" = 1 ] || return 1

  awk '
    FILENAME==ARGV[1] {base[$1]=$2; next}
    FILENAME==ARGV[2] {target[$1]=$2; next}
    base[$1]!=$2 || $1 ~ /^(claude-desktop|chromium|google-chrome)([-:]|$)/ {
      print $1, $2, target[$1]
    }' "$dir/packages.base" "$dir/packages.candidate" "$dir/packages.before" |
  "${run[@]}" -i --entrypoint sh "$candidate" -c '
    rc=0
    while read -r pkg old new; do
      if [ -z "$new" ] || ! dpkg --compare-versions "$new" ge "$old"; then
        echo "$pkg $old -> ${new:-缺失}"
        rc=1
      fi
    done
    exit "$rc"' > "$dir/packages.blocked" || {
      echo "系统包检查失败，请检查 packages.blocked 和 packages.diff" >&2
      return 1
    }
)
