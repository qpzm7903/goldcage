# AGENTS.md

## 仓库定位与公开仓红线

本仓是公开 GitHub fork。所有受跟踪文件必须保持通用：严禁提交 `.env`、`proxy/sing-box.json`、`instances/`、真实 IP、订阅地址、私有节点名或内部仓库地址。

## 核心网络与隔离不变量

- `net`（`sing-box`）是轻量 Sidecar TUN Kill-Switch 网关，保持无 `direct` 出站；`desktop` 通过 `network_mode: "service:net"` 共享网络，保持无 `NET_ADMIN`/`SYS_ADMIN` 权限、无运行期 `HTTP_PROXY` 环境变量。
- `proxy/sing-box.json.example` 与 `mac/` 脚本须同时兼容 **OrbStack** 与 **Docker Desktop**：保留 `route_exclude_address` 中的 `192.168.0.0/16` 与 `0.250.250.254/32`，`mac/` 脚本须兼容 macOS 自带 **Bash 3.2**。
- 宿主机专用入站（如 `127.0.0.1:7898`）必须保留 `proxy: GoldCage 专用` 以完整跳过宿主机 `rules:` 分流表（专属全局模式）；`GoldCage 专用` 保持 `type: select` 固定美西单出口（匹配 `TZ=America/Los_Angeles`），禁含 `DIRECT`/`REJECT`，禁引用跨 IP 自动切换的 `url-test`/`load-balance` 组。
- `compose.yaml` 中 `data` 卷保持 `external: true`，防止 `docker compose down -v` 误删 `/config`。

## 运维避坑

- 修改单文件 bind mount 的 `proxy/sing-box.json` 时，使用原地覆盖写（如 `cat tmp > proxy/sing-box.json`）再执行 `docker kill -s HUP goldcage-net-1`，或同步重建两个容器（`docker compose up -d --force-recreate net desktop`）；避免 `sed -i` / 原子替换更换 inode 导致挂载失效。
- 共享网络命名空间下，切勿单独重启 `net` 而不重建 `desktop`（会导致桌面容器断网）。

## 按需查阅文档

- 修改容器隔离、身份/DMI 伪造、Selkies 串流、`hostrun` 或权限边界前，先读 `docs/architecture.md`。
- 修改 OrbStack 适配、`proxy/sing-box.json*` 或宿主机 Clash/Mihomo 独立入站方案前，先读 `docs/orbstack-and-clash-verge.md`。
- 修改 `desktop/keysync/` 或中文输入链路前，先读 `docs/input-drop.md`。

## 验收命令

- 改 `mac/` 脚本：`bash -n <file>`
- 改 Compose / 代理配置：`docker compose config --quiet`、`git diff --check`
- 改运行期网络/隔离行为：`docker compose exec -u root desktop box-check`
- 提交前核查 `git diff`，确认无个人隐私与私有配置泄露。
