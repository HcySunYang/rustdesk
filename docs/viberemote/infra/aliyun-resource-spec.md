# VibeRemote（`vr`）· 阿里云共享资源复用与三项目零侵入隔离规范（Infra Spec）

> **定位**：定义 **VibeRemote（短命名空间 `vr`）** 如何在复用用户既有阿里云资源（与 `SunnyNest / 家底簿` 同账号、同宿主机）的前提下，与同机已稳定运行的两个线上项目 **`YangLao`** 和 **`SunnyNest (CIT)`** 实现 **100% 物理与逻辑硬隔离**，确保任何开发、测试、发版与回滚对既有线上项目 **零修改、零重启、零影响**。
> **状态**：`规划完成，待 Phase 0 宿主机余量核验与 --dry-run 预检`

---

## 1. 隔离总原则（四条不可逾越的红线）

1. **Zero-Touch YangLao & SunnyNest（双项目零触碰红线 · P0）**：
   - 严禁修改、覆盖、重启或停用 `/opt/yanglao` 与 `/opt/cit` 下的任何文件或容器；
   - 严禁占用或改动宿主机端口 **`80/tcp`**、**`443/tcp`**（`YangLao`）与 **`8443/tcp`**（`SunnyNest/CIT`）；
   - 严禁连接或引用数据库 **`yanglao_prod`** / **`cit_prod`**、账号 **`albumstudio_app`** / **`cit_app`** 或 Redis DB **`5`**；
   - 严禁触碰 Docker 子网 **`172.28.0.0/16`** 与 **`172.30.0.0/16`**。
2. **全链路独立命名空间（`vr`）**：
   - 所有宿主机目录、Docker Compose 项目名、镜像/容器前缀、Docker 网桥、安全组端口、DNS 子域与 TLS 证书目录统一归属 **`vr`**。
3. **严格资源配额硬上限（防邻居噪音）**：
   - 本项目服务个人多台 Apple 设备（同时活跃连接通常仅 1 条会话），容器必须配置硬 `mem_limit`、`cpus` 与 `json-file` 日志轮转，**总内存上限 ≤ 576 MB**；且在 Phase 0 首次部署前，必须先只读核验 ECS 当前剩余内存与带宽计费模式，确认无挤占风险后再由用户批准执行。
4. **公开 Fork 零敏感信息入库**：
   - 本仓库为 RustDesk Fork，**严禁在任何文档、脚本或模板中写入真实公网 IP、ECS/RDS/安全组实例 ID、主域真实后缀、数据库密码、SSH 私钥、RustDesk 密钥对（`id_ed25519`）或 Apple Team/API 凭据**；所有真实参数一律保存在被 `.gitignore` 忽略的本地 `deploy/config.local.env` 与 `deploy/.env.prod`（权限 `0600`）。

---

## 2. 同宿主机三项目资源隔离总表

| 资源类别 | `YangLao` 已占用（⛔ 严禁触碰） | `SunnyNest / CIT` 已占用（⛔ 严禁触碰） | `VibeRemote (vr)` 专属分配（✅ 本项目） | 隔离方式 |
|----------|----------------------------------|------------------------------------------|-------------------------------------------|----------|
| **ECS 宿主机目录** | `/opt/yanglao` | `/opt/cit` | **`/opt/vr`** | 独立目录，复用 `deploy` 账号但使用本仓库独立 SSH 密钥 `deploy/keys/vr_deploy_ed25519` |
| **Compose 项目名与镜像** | `yanglao` / `yanglao/*` | `cit` / `cit/*` | **`vr`** / **`vr/hbbs`、`vr/hbbr`、`vr/api`、`vr/nginx`** | 独立 Compose 命名空间与镜像前缀 |
| **Docker 网桥子网** | `172.28.0.0/16` | `172.30.0.0/16` (`cit_web`) | **`172.32.0.0/16`** (`vr_web`) | 独立 bridge 子网，零路由冲突 |
| **宿主机监听端口** | **`80/tcp`、`443/tcp`** | **`8443/tcp`** | **`9443/tcp`**（TLS WSS + API 统一入口）<br>**`21115/tcp`、`21116/tcp+udp`、`21117/tcp`**（RustDesk 原生直连/打洞/中继端口） | 安全组仅增量新增 `vr` 专属入方向规则，对 `80/443/8443` 零触碰 |
| **子域名与 TLS 证书** | `<BASE_DOMAIN>`、`www.<BASE_DOMAIN>` | `cit.<BASE_DOMAIN>:8443` | **`vr.<BASE_DOMAIN>`**（A 记录指向同台 ECS）<br>WSS/API 基址：`https://vr.<BASE_DOMAIN>:9443` | `acme.sh --dns dns_ali` DNS-01 签发 Let's Encrypt ECC 证书，仅写入 `/opt/vr/certs/`，**绝不占 80 端口**，满足 Apple ATS |
| **持久化存储 / 数据库** | RDS `yanglao_prod` / `albumstudio_app` | RDS `cit_prod` / `cit_app` | **默认零 RDS 依赖**：使用 `/opt/vr/data/` 挂卷本地 SQLite（供 `hbbs` 与极简个人设备簿 API 使用）<br>*（如未来明确需要接 RDS，仅允许独立库 `vr_prod` + 最小权限账号 `vr_app`）* | 零 Serverless 冷启动、零 RDS 跨库风险、零额外连接占用 |
| **Redis / OSS** | Redis DB `5` + `YangLao` OSS 桶 | 不使用 Redis | **不使用 Redis，不使用既有 OSS 桶** | 零依赖、零冲突 |
| **Apple Bundle ID** | — | `art.<DOMAIN_REV>.cit` | **`art.<DOMAIN_REV>.viberemote`**（Dev：`...viberemote.dev`） | 与 `SunnyNest` 独立沙盒、独立 Keychain、独立 TestFlight App |

---

## 3. 微软中国企业网穿透与 `9443` vs `443` 决策说明

### 3.1 首版方案（✅ 默认 · 100% 零侵入）
- 因为宿主机 `443/tcp` 已被 `YangLao` 的 `yanglao/nginx` 直接占用，首版严格不触碰 `443`，提供双通道：
  1. **原生高速通道**：`21115/tcp`、`21116/tcp+udp`、`21117/tcp`，家里宽带/5G/未封端口环境优先 UDP/TCP/WebRTC P2P 打洞，打洞失败秒切 `hbbr`；
  2. **TLS WSS 穿透通道**：`vr/nginx` 监听 **`9443/tcp`（TLS 1.2/1.3）**，统一承载：
     - `wss://vr.<BASE_DOMAIN>:9443/ws/id` → 容器内 `vr/hbbs:21118`
     - `wss://vr.<BASE_DOMAIN>:9443/ws/relay` → 容器内 `vr/hbbr:21119`
     - `https://vr.<BASE_DOMAIN>:9443/api/*` → 容器内 `vr/api:8000`
     - `https://vr.<BASE_DOMAIN>:9443/health` → 轻量健康探针（公网 `/ready` 固定返回 `404`）
  - Nginx WebSocket 代理必须配置 `proxy_read_timeout 180s;`、`proxy_send_timeout 180s;` 与 `proxy_buffering off;`，防止长连接在 60s 空闲时被切断（参见 [rendezvous_mediator.rs](../../../src/rendezvous_mediator.rs) 注释要求）。
  - **⚠️ 开源 `hbbs` 协议与 `9443` 端口强约束（代码实证）**：
    1. 原版开源 OSS `hbbs` 仅在 `21116/udp` 接受被控端注册，且其 WebSocket 通道不处理在线状态查询（`OnlineRequest`）。因此 Phase 0 实测必须区分 `21116/udp` 与 `9443/tcp` 可达性：若 `21116/udp` 可达，被控端走原生注册、WSS 下的在线状态可由 `vr/api` 心跳兜底；若公司网封禁 `21116/udp`，切勿低估开源 `hbbs` 改造量（需持久 WS 推送路由与保活），应先评估是否改走独立隧道或 Pro 方案；
    2. 客户端启用 WSS 时必须显式配置 WebSocket 端口 `9443`，严防默认省略端口直打同机 `YangLao` 的 `443`；Nginx 反代 `21118/21119` 时应覆写 `X-Real-IP` 为真实来源地址。

### 3.2 备选演进方案（⏸ 仅在 Phase 0 实测受阻且用户明确批准后启用）
Phase 0 实测微软中国企业网时，如出现以下两种情况之一，按预案决策：
- **情况 A（企业网封禁非 443 出站，连 `9443` 也不通）**：
  - 选项 A1（推荐，零动原机）：新开一台极轻量的海外/香港按流量节点独占 `443/tcp` 跑 `vr` WSS；
  - 选项 A2（需用户书面批准）：另起独立架构变更，将 ECS 宿主机改为统一前置反代按 SNI/Host 分流 `YangLao` / `CIT` / `VR`。**未经用户明确批准，严禁触碰 `YangLao` 的 80/443！**
- **情况 B（微软中国出口绕海外回杭州 ECS 延迟 > 150ms 或丢包严重）**：
  - 保留杭州 ECS 作为“我的设备 API + 国内直连中继”，额外增配一台按流量计费的香港/新加坡轻量中继节点，客户端支持一键切换中继线路。

---

## 4. 容器配额与编排约束（`deploy/docker-compose.yml` 编写规范）

> 本节仅约束服务拓扑、配额上限与已验证的防坑红线，具体 `docker-compose.yml` 于 Step 02 落地并通过 `docker compose config` 校验。

| 服务 | 镜像命名与版本策略 | 端口暴露（仅宿主机） | 内存 / CPU 硬上限 | 关键安全与稳定性约束 |
|------|--------------------|----------------------|-------------------|----------------------|
| **`hbbs`** | `vr/hbbs:${VR_IMAGE_TAG}`（锁定 classic 基底镜像版本） | `21115/tcp`、`21116/tcp+udp`（`21118` 仅内网） | `128m` / `0.3` | 启用 `-k _` 验签；`-r "${VR_RELAY_HOST:?required}:21117"` 强制非空校验；挂卷 `./data/hbbs` |
| **`hbbr`** | `vr/hbbr:${VR_IMAGE_TAG}`（锁定 classic 基底镜像版本） | `21117/tcp`（`21119` 仅内网） | `256m` / `0.6` | **严禁以 `:ro` 只读挂载私钥目录配合 `-k _`**（首次启动会因尝试写密钥/改权限报错）；应由置备阶段预生成密钥并通过 `-k` 传入公钥 |
| **`api`** | `vr/api:${VR_IMAGE_TAG}` | 仅内网（由 `vr/nginx` 反代） | `128m` / `0.2` | 读取 `.env.prod`，本地 SQLite 挂卷 `./data/api`，零 RDS 依赖，关闭公开注册 |
| **`nginx`** | `vr/nginx:${VR_IMAGE_TAG}` | `9443/tcp` | `64m` / `0.2` | 仅只读挂载 `/opt/vr/certs`；反代 `/ws/id`、`/ws/relay`、`/api/*`、`/health`（`/ready` 返回 `404`），覆写 `X-Real-IP` |

- **全局编排要求**：
  - Compose 项目名固定为 `vr`，独立网桥 `vr_web`（`172.32.0.0/16`），四容器总内存上限 `576 MB`，全部启用 `json-file` 日志轮转（单文件 `10m`、最多 `3` 份）；
  - 启动与回滚命令统一传入 `--env-file .env.prod`（确保 YAML 变量插值生效），镜像全部使用可回滚版本 Tag，禁止写死 `:latest`。

---

## 5. 发布前硬断言与双项目守护探针

沿用并升级 `SunnyNest` 的发布护栏，所有部署脚本（`deploy/prepare-cloud.sh`、`deploy/deploy.sh`）必须默认 `--dry-run`，且 `--apply` 强制执行：

1. **隔离硬断言**：
   - 断言远端部署根严格为 `/opt/vr`，Compose 项目名严格为 `vr`；
   - 断言 `docker-compose.yml` 绝不包含 `80:`、`443:`、`8443:`、`172.28.`、`172.30.`、`yanglao` 或 `cit`；
   - 断言脚本绝不包含无过滤的 `docker system prune` / `docker network prune` / `docker volume prune`。
2. **发布前后双项目基线守护探针**：
   - 发版前、发版后分别只读探活：
     - `YangLao`：`https://<BASE_DOMAIN>/health` 返回 `200` 且 `yanglao` 容器 `Name|Image|StartedAt` 零变化；
     - `SunnyNest (CIT)`：`https://cit.<BASE_DOMAIN>:8443/health` 返回 `200` 且 `cit` 容器 `Name|Image|StartedAt` 零变化。
   - 任何一项基线偏离立即告警中止并记录到 `docs/viberemote/infra/deployment-log.md`（仅存无密钥操作留证）。
3. **本机凭据文件契约（均在 `.gitignore` 中忽略）**：
   - `deploy/config.local.env`（`0600`）：本机执行脚本使用的 ECS IP、域名、安全组 ID、Apple Team ID、ASC API Key ID 等（模板为 `deploy/config.local.env.example`）；
   - `deploy/.env.prod`（`0600`）：远端 `vr/api` 使用的管理员账号口令哈希、签名密钥等（模板为 `deploy/.env.prod.example`）；
   - `deploy/keys/vr_deploy_ed25519` & `deploy/known_hosts.local`：独立受限 SSH 密钥与带外核验主机指纹。
