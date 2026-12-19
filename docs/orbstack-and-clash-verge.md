# OrbStack 适配与 Clash Verge / Mihomo 独立出口方案

本文档记录 GoldCage 在 **OrbStack** 上的兼容适配方式，以及如何配合 **Clash Verge / Mihomo** 为容器开辟独立出口入站——在不把宿主机切为全局模式的前提下，做到**宿主机继续规则分流（国内直连不降速）+ GoldCage 容器 100% 强制走指定节点（不泄露国内出口 IP）**。

---

## 1. 适用场景与整体拓扑

```text
宿主机（macOS / OrbStack 或 Docker Desktop）
├─ 浏览器访问 http://127.0.0.1:3000 ──────────────────────────┐
│                                                             ▼
├─ 宿主机日常流量 ──► Clash Verge / Mihomo（Rule 规则模式）   ┌───────────────────────────────┐
│                      ├─ 国内网站 ──► 直连（保持高速）       │ Docker（2 个容器共用网络）    │
│                      └─ 海外站点 ──► 按规则分流             │                               │
│                                                             │  desktop (XFCE/Claude/Chrome) │
└─ 专用混合入站 127.0.0.1:7898 (goldcage-global) ◄────────────┼── net (sing-box TUN)          │
       │                                                      │   tun0 接管 100% 流量+DoH DNS │
       ▼ (指定 proxy: 跳过 rules 分流表)                      │   断代理即硬断网 (Kill-Switch) │
  [GoldCage 专用] 策略组 ──► <你的目标出口节点>                └───────────────────────────────┘
```

相比直接把整台宿主机代理软件切成「全局模式」：
- **宿主机**继续跑 `rule` 模式，访问国内网站、本地与局域网服务不受任何影响；
- **GoldCage 容器**经 `127.0.0.1:7898` 进入，Mihomo 会跳过 `rules:` 分流表直接交给 `GoldCage 专用` 策略组（等价于容器专属的全局模式）；
- 在 Clash Verge 的「代理（Proxies）」页面可以直接看到并切换 **`GoldCage 专用`** 节点，与宿主机日常 `Proxy` 分组彻底解耦；
- `goldcage-net-1` 侧依然保持 `sing-box` TUN 无 `direct` 出站，宿主机代理一停容器立即断网。

---

## 2. OrbStack 与 Docker Desktop 双兼容说明

本仓库默认同时兼容 **OrbStack** 与 **Docker Desktop**（macOS / Windows）：

1. **透明代理直连例外网段（[proxy/sing-box.json.example](../proxy/sing-box.json.example)）**：
   `inbounds[0].route_exclude_address` 保留了以下排除网段，防止 `strict_route: true` 吞掉容器端口回包或宿主机通信：
   - `127.0.0.0/8`：本地回环
   - `172.16.0.0/12`：Docker 默认桥接网段
   - `192.168.0.0/16`：同时覆盖 Docker Desktop 的 `192.168.65.0/24`、OrbStack 动态分配的容器网段以及常见局域网代理
   - `0.250.250.254/32`：OrbStack 中 `host.docker.internal`（`host-gateway`）对应的宿主机网关地址，确保容器连宿主机代理以及 `hostrun` SSH 到宿主机绕开 `tun0`，其余所有公网流量仍受 Kill-Switch 约束
2. **启动脚本自动识别运行环境（[mac/lib-instance.sh](../mac/lib-instance.sh)）**：
   `ensure_docker()` 在 Docker 守护进程未运行时，会根据当前 `docker context` 与 `/Applications` 下已安装的应用自动拉起 `OrbStack` 或 `Docker`（兼容 macOS 自带 Bash 3.2）。
3. **内核、DMI 与 `hostrun` 兼容性**：
   - OrbStack 容器支持 `--cap-add NET_ADMIN` 与 `/dev/net/tun`；
   - 与 Docker Desktop for Mac 相同，OrbStack 虚拟机无 `/sys/devices/virtual/dmi/id`，不触发 `compose.dmi.yaml` 覆盖；
   - OrbStack 使用 VirtioFS 挂载宿主机目录时，`/proc/self/mountinfo` 直接暴露宿主机路径，内置的 `box-hostrun-setup` 可原生推算目录映射。

---

## 3. Clash Verge / Mihomo 独立出口配置示例

如果你使用 **Clash Verge（Mihomo 内核）** 或自行组装 Mihomo 配置文件，可以在配置中加入独立的 `GoldCage 专用` 策略组和 `listeners` 入站：

```yaml
proxy-groups:
  - name: GoldCage 专用
    type: select
    proxies:
      - <你的美国节点-1>
      - <你的美国节点-2>

listeners:
  - name: goldcage-global
    type: mixed
    port: 7898
    listen: 127.0.0.1
    proxy: GoldCage 专用
```

> **原理**：在 Mihomo 中，当 `listeners` 项显式指定了 `proxy:` 字段时，从该监听端口进入的全部连接会**跳过全局 `rules:` 分流表**，直接走目标策略组/节点；而主配置中的 `mode: rule` 与默认 `mixed-port: 7897` 仍对宿主机生效。

### GoldCage 侧配置

1. 编辑 `.env`（构建阶段使用）：
   ```env
   PROXY_URL=http://host.docker.internal:7898
   ```
2. 编辑 `proxy/sing-box.json`（运行阶段使用）：
   ```json
   "outbounds": [
     {
       "type": "socks",
       "tag": "upstream-proxy",
       "server": "host.docker.internal",
       "server_port": 7898,
       "version": "5"
     }
   ]
   ```
3. **一机多开**：需要多套独立出口时，可在 `listeners` 中再增加 `7899` 等端口并绑定到不同的节点或策略组，再分别为各实例的 `instances/<name>/.env` 与 `instances/<name>/sing-box.json` 填入对应端口。

---

## 4. 验证步骤

1. **在宿主机核对两路端口分流互不干扰**：
   ```bash
   # 宿主机日常端口（应保持国内规则直连）
   curl -s --socks5-hostname 127.0.0.1:7897 https://myip.ipip.net

   # GoldCage 专用端口（应直接返回选定的海外节点出口）
   curl -s --socks5-hostname 127.0.0.1:7898 https://myip.ipip.net
   ```
2. **在容器内运行隐私与出口自检**：
   ```bash
   docker compose exec -u root desktop box-check
   ```
   确认第 7 部分「国外出口」与「国内测速出口」均显示为你指定的海外出口 IP，且 DNS、权限与随机身份均正常。

---

## 5. 注意事项与常见坑

1. **macOS 下热加载 `proxy/sing-box.json` 不要用会更换 inode 的编辑器或 `sed -i`**：
   `compose.yaml` 对 `proxy/sing-box.json` 使用的是单文件 bind mount。在 macOS（OrbStack / Docker Desktop）下，`sed -i` 等原子替换命令会新建 inode 并删除原 inode，导致容器内 `/etc/sing-box/config.json` 变成悬空挂载，执行 `docker kill -s HUP goldcage-net-1` 会报 `no such file or directory`。
   - **正确做法**：修改 `proxy/sing-box.json` 时用原地覆盖写（如 `cat tmp.json > proxy/sing-box.json`）后再发 `HUP`；或者直接重建网关和桌面容器：
     ```bash
     docker compose up -d --force-recreate net desktop
     ```
2. **`listen: 127.0.0.1` 的适用范围**：
   在 macOS 的 OrbStack 与 Docker Desktop 中，容器访问 `host.docker.internal` 会由宿主机代理到回环地址，因此 `listen: 127.0.0.1` 既可用又不会把代理端口暴露到局域网；如果你在**原生 Linux Docker** 环境下运行，需改为宿主机网桥可达地址或放行对应防火墙规则。
3. **关于 `hostrun` 的网络边界**：
   如果启用了 `hostrun`（SSH 到宿主机执行重活），通过 `hostrun` 下发到宿主机的命令运行在**宿主机网络**下，走的是宿主机自身的代理规则，不经过容器的 `7898` 端口。
