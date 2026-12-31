#!/bin/bash
# GoldCage 金丝笼 · 作者 jidouqie（全网同名「吉豆茄」）· github.com/jidouqie/goldcage · 禁止去除署名，见 LICENSE-KEEP-ATTRIBUTION
# 用法见 docs/rebuild.md。只处理已运行、使用外部 /config 卷的实例。
cd "$(dirname "$0")/.." || exit 1
. mac/lib-instance.sh
. mac/rebuild-packages.sh
set -uo pipefail
fail() { echo "✗ $*" >&2; exit 1; }
umask 077
mode=build; name=""; saved=0; release=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --saved) saved=1 ;;
    --check|--use|--rollback)
      [ "$mode" = build ] || fail "只能选一个操作"
      mode="${1#--}"
      if [ "$mode" != check ]; then shift; release="${1:-}"; [ -n "$release" ] || fail "缺少版本参数"; fi ;;
    -*) fail "未知参数 $1" ;;
    *) [ -z "$name" ] || fail "只能指定一套实例"; name="$1" ;;
  esac
  shift
done
instance_pick "$name"
[[ "$PICKED" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || fail "实例名无效"
instance_use "$PICKED" || exit 1
docker_ready || fail "Docker 未就绪"
dc config --quiet || fail "Compose 配置无效"
root="$HOME/goldcage-backups/$PROJECT"
port="$(get_env DESKTOP_PORT)"; port="${port:-3000}"
vol="$(get_env DATA_VOLUME)"; vol="${vol:-claudebox-home}"
sb="$(instance_singbox_path)"
image_id() { docker image inspect --format '{{.Id}}' "$1"; }
container_image() { docker inspect --format '{{.Image}}' "$1"; }
desktop="$(dc ps -q desktop)" || exit 1
net="$(dc ps -q net)" || exit 1
for key in DESKTOP_IMAGE NET_IMAGE DATA_VOLUME DATA_DIR SINGBOX_CONFIG; do
  [ -z "${!key+x}" ] || fail "请先取消终端中的 $key 覆盖"
done
package_list() {
  dc exec -T desktop dpkg-query -W '-f=${db:Status-Status}\t${binary:Package}\t${Version}\n' |
  awk '$1=="installed" {print $2 "\t" $3}' | LC_ALL=C sort
}
active_tasks() {
  docker exec "$desktop" ps -eo comm |
    awk '/^(chrome|chromium|claude.*|orca.*|ssh|.*terminal.*|node|codex|vim|nvim|emacs)$/ {print}' | sort | uniq -c
}
user_files() {
  docker exec -u abc "$1" sh -ec '
    for f in /config/.local/bin/* /config/.config/autostart/*.desktop; do
      [ -e "$f" ] || continue
      if [ -x "$f" ]; then echo "x $f"; else echo "f $f"; fi
    done'
}
busy=""
if [ -n "$desktop" ]; then
  if ! busy="$(active_tasks)"; then
    [ "$mode" = rollback ] || fail "无法检查桌面任务"
    busy="当前桌面无法应答，无法确定是否存在活跃任务"
  fi
fi
echo "实例 ${INSTANCE}，项目 ${PROJECT}，端口 $port"
[ -z "$busy" ] || printf '发现可能在用的进程：\n%s\n' "$busy"
if [ "$mode" != rollback ]; then
  [ -n "$desktop" ] && [ -n "$net" ] || fail "请先启动原实例；旧 ClaudeBox 请先用 start.command 迁移"
  [ -z "$(get_env DATA_DIR)" ] && [ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/config"}}{{.Name}}{{end}}{{end}}' "$desktop")" = "$vol" ] || fail "仅支持与运行实例匹配的独立 /config 命名卷"
  [ "$(docker ps -aq --no-trunc --filter "volume=$vol")" = "$desktop" ] || fail "/config 卷被其他容器引用"
  [ -f "$sb" ] || fail "缺少代理配置"
  printf '当前镜像：%s,%s\n' "$(container_image "$desktop")" "$(container_image "$net")"
  if [ "$mode" = check ]; then
    echo "只读盘点完成。正式升级前还将比对候选软件包、挂载和出口。"
    exit 0
  fi
fi
confirm_stop() {
  [ "$saved" = 0 ] && [ -n "$1" ] || return 0
  [ -t 0 ] || fail "可能有未保存任务，保存后才能传 --saved"
  read -r -p "即将关闭本实例所有窗口，已保存请输入 saved：" answer || exit 1
  [ "$answer" = saved ] || exit 1
}
if [ "$mode" = rollback ] || [ ! -t 0 ]; then confirm_stop "$busy"; fi
mkdir -p "$root" && mkdir "$root/.lock" || fail "无法独占备份目录，请检查是否已有升级任务"
phase=idle
trap 'exit 130' INT TERM HUP
trap 'finish $?' EXIT

# 不覆盖新卷。回退后仍可从新卷取回切换期间的写入。
install_env() {
  local tmp
  tmp="$(mktemp "${ENV_FILE%.env}.env.rebuild.XXXXXX")" && cat "$1" > "$tmp" && mv "$tmp" "$ENV_FILE"
}
restore() {
  local old_d old_n
  read -r old_d old_n < "$dir/old.ids" || return 1
  [ "$(image_id "$snapshot")" = "$old_d" ] && [ "$(image_id "$gateway")" = "$old_n" ] || return 1
  docker volume inspect "$(cat "$dir/old.volume")" >/dev/null || return 1
  local holder
  holder="$(docker ps -q --no-trunc --filter "volume=$(cat "$dir/old.volume")")" || return 1
  [ -z "$holder" ] || [ "$holder" = "$(dc ps -q desktop)" ] || return 1
  cp "$dir/before.env" "$dir/rollback.env" || return 1
  ( ENV_FILE="$dir/rollback.env"; set_env DESKTOP_IMAGE "$snapshot" && set_env NET_IMAGE "$gateway" ) || return 1
  docker compose -p "$PROJECT" --env-file "$dir/rollback.env" -f "$dir/restore.json" config --quiet || return 1
  docker compose -p "$PROJECT" --env-file "$dir/rollback.env" -f "$dir/restore.json" up -d --no-build --pull never --force-recreate net desktop || return 1
  ready "$old_d" "$old_n" "$(cat "$dir/old.volume")" || return 1
  package_list | cmp -s - "$dir/packages.before" || return 1
  user_files "$(dc ps -q desktop)" | cmp -s - "$dir/user.before" || return 1
  install_env "$dir/rollback.env" || return 1
  touch "$dir/complete" || return 1
  echo "恢复点 $id 已启动，旧卷和镜像已核对。请核验业务后再使用。"
}
finish() {
  trap - EXIT
  trap '' INT TERM HUP
  case "$phase" in
    stopped) docker start "$desktop" >/dev/null || echo "原桌面启动失败，请人工检查" >&2 ;;
    switching) restore || echo "自动恢复未通过，请保留 $dir 并执行 --rollback $id" >&2 ;;
  esac
  rmdir "$root/.lock"
  exit "$1"
}
ready() {
  local d n i
  d="$(dc ps -q desktop)" && n="$(dc ps -q net)" || return 1
  [ "$(container_image "$d")" = "$1" ] && [ "$(container_image "$n")" = "$2" ] || return 1
  [ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/config"}}{{.Name}}{{end}}{{end}}' "$d")" = "$3" ] || return 1
  [ "$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$d")" = "container:$n" ] || return 1
  for ((i=0;i<90;i++)); do
    if curl -fsS --max-time 2 -o /dev/null "http://127.0.0.1:$port" 2>/dev/null &&
       docker exec "$d" test -d /config/.config &&
       docker exec "$n" ip link show tun0 >/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}
if [ "$mode" = rollback ]; then
  [[ "$release" =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]] || fail "恢复点编号无效"
  id="$release"
else
  id="$(date +%Y%m%d-%H%M%S)-$$"
fi
dir="$root/$id"
snapshot="$PROJECT-recovery:$id"
gateway="$PROJECT-net:$id"
next="desktop-${INSTANCE}-home-$id"
if [ "$mode" = rollback ]; then
  [ -f "$dir/prepared" ] || fail "恢复点尚未就绪"
  if [ -f "$dir/complete" ]; then
    [ "$vol" = "$next" ] && cmp -s "$ENV_FILE" "$dir/next.env" || fail "升级后配置或卷已变化，请先比对 $dir/next.env 与当前配置并备份差异"
  elif [ "$vol" != "$next" ] && [ "$vol" != "$(cat "$dir/old.volume")" ]; then
    fail "恢复点与当前卷不匹配"
  fi
  trap '' INT TERM HUP
  restore || fail "回滚未通过，请检查 $dir"
  exit 0
fi
mkdir "$dir" || exit 1
echo "私有报告和恢复点：$dir"
cp "$ENV_FILE" "$dir/before.env" || exit 1
docker inspect "$desktop" > "$dir/desktop.json" && docker inspect "$net" > "$dir/net.json" || exit 1
dc config --format json | perl mac/rebuild-snapshot.pl "$dir" "$PROJECT" "$snapshot" "$gateway" "$sb" > "$dir/restore.json" || fail "无法记录原运行配置"
docker compose -p "$PROJECT" --env-file "$ENV_FILE" -f "$dir/restore.json" config --quiet || exit 1
if [ "$mode" = build ]; then
  build_tag="$PROJECT-build:$id"
  ( DESKTOP_IMAGE="$build_tag" dc_build_with_outlet -q desktop ) || fail "构建失败，原容器未动"
  candidate="$(image_id "$build_tag")" || exit 1
  target_net="$(image_id ghcr.io/sagernet/sing-box:latest)" || exit 1
else
  [[ "$release" =~ ^sha256:[0-9a-f]{64},sha256:[0-9a-f]{64}$ ]] || fail "需要两个完整镜像 ID，以逗号分隔"
  candidate="${release%,*}"; target_net="${release#*,}"
fi
echo "候选版本 --use $candidate,$target_net"
[ "$(image_id "$candidate")" = "$candidate" ] && [ "$(image_id "$target_net")" = "$target_net" ] || fail "本地镜像不存在"
check_packages "$desktop" "$candidate" "$dir" || fail "软件包校验失败，原容器未动"
docker diff "$desktop" > "$dir/files.before" || exit 1
[ "$(docker run --rm --pull never --network none --entrypoint printenv "$candidate" GTK_IM_MODULE)" = keysync ] || fail "输入法缺失"
[ "$(df -k "$root" | awk 'NR==2 {print $4}')" -gt 10485760 ] || fail "备份盘剩余不足 10 GB"
[ "$(dc ps -q desktop)" = "$desktop" ] && [ "$(dc ps -q net)" = "$net" ] && cmp -s "$ENV_FILE" "$dir/before.env" || fail "实例或配置已变化"
# 在副本上运行原有地区检查，阻断时不操作正在使用的实例。
cp "$ENV_FILE" "$dir/next.env" || exit 1
( ENV_FILE="$dir/next.env"; block_and_stop_if_running() { fail "$1"; }; check_and_lock_region_ip || exit 1; printf '%s\n' "$PROBED_IP" > "$dir/exit" ) || fail "出口检查未通过"
[ -s "$dir/exit" ] && grep -q . "$dir/exit" || fail "未确认出口"
new_d="$PROJECT-desktop:$id"; new_n="$PROJECT-gateway:$id"
docker tag "$candidate" "$new_d" && docker tag "$target_net" "$new_n" || exit 1
( ENV_FILE="$dir/next.env"; set_env DATA_VOLUME "$next" && set_env DESKTOP_IMAGE "$new_d" && set_env NET_IMAGE "$new_n" ) || exit 1
old_net="$(container_image "$net")" && docker tag "$old_net" "$gateway" || exit 1
echo "$vol" > "$dir/old.volume" || exit 1
docker volume inspect "$next" >/dev/null 2>&1 && fail "目标卷已存在"
docker volume create "$next" >/dev/null || exit 1
base="$(docker inspect -f '{{index .Config.Labels "goldcage.original-image"}}' "$desktop")" || exit 1
[ -n "$base" ] || base="$(container_image "$desktop")" || exit 1
user_files "$desktop" > "$dir/user.before" || exit 1
[ "$(dc ps -q desktop)" = "$desktop" ] && [ "$(dc ps -q net)" = "$net" ] || fail "实例已经变化"
echo "非软件包管理器安装的系统文件不会自动迁移，请核对 $dir/files.before"
now="$(active_tasks)" || exit 1
confirm_stop "$busy$now"
phase=stopped
docker stop "$desktop" >/dev/null || exit 1
old_d="$(docker commit --change "LABEL goldcage.original-image=$base" "$desktop" "$snapshot")" || fail "容器快照失败"
printf '%s %s\n' "$old_d" "$old_net" > "$dir/old.ids" || exit 1
docker run --rm --network none --pull never --user 0 --entrypoint tar -v "$vol:/src:ro" "$old_d" czpf - -C /src . > "$dir/config.tar.gz" &&
tar tzf "$dir/config.tar.gz" >/dev/null &&
docker run --rm -i --network none --pull never --user 0 --entrypoint tar -v "$next:/dst" "$old_d" xzpf - -C /dst < "$dir/config.tar.gz" || fail "卷备份或还原失败"
cmp -s "$ENV_FILE" "$dir/before.env" && cmp -s "$dir/net-config.json" "$sb" || fail "备份期间配置已变更"
touch "$dir/prepared" || exit 1
phase=switching
install_env "$dir/next.env" || exit 1
dc up -d --no-build --pull never --force-recreate net desktop || exit 1
ready "$candidate" "$target_net" "$next" || fail "新桌面未通过检查"
[ "$(dc exec -T desktop printenv GTK_IM_MODULE)" = keysync ] || fail "新桌面输入法未生效"
dc exec -T net nft list table inet goldcage_killswitch >/dev/null || fail "网关规则未加载"
probe_proxy_geoip && [ "$PROBED_IP" = "$(cat "$dir/exit")" ] || fail "出口变化"
package_list > "$dir/packages.after" &&
  cmp -s "$dir/packages.after" "$dir/packages.candidate" || fail "安装状态与候选镜像不符"
user_files "$(dc ps -q desktop)" > "$dir/user.after" || exit 1
awk 'FILENAME==ARGV[1] {seen[$0]=1; next} !($0 in seen) {print; bad=1} END {exit bad}' \
  "$dir/user.after" "$dir/user.before" > "$dir/user.missing" || fail "用户工具或自启动项缺失"
touch "$dir/complete" || exit 1
phase=idle
# 密钥环可能需要桌面交互解锁，不能因此回滚健康的用户卷。
echo "基础验收通过。回滚：bash mac/rebuild.command --rollback $id $INSTANCE"
if ! dc exec -T -u abc desktop test -x /usr/local/bin/claude-desktop; then
  echo "旧镜像不支持桌面密钥环检查，请手动核验。"
elif ! dc exec -T -u abc desktop /usr/local/bin/claude-desktop --check-keyring; then
  echo "⚠ 桌面密钥环待核验，请在桌面检查后运行 box-check。"
fi
echo "请从桌面图标打开 Claude，单独核验账号登录与实际任务。"
show_notice
