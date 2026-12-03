# VibeRemote（`vr`）阿里云隔离部署留证台账

> **脱敏红线**：本台账仅记录版本 Tag、UTC 时间戳、服务状态、脱敏探活结果与共存项目零影响基线。**严禁写入任何真实公网 IP、阿里云 ECS/RDS/安全组实例 ID、真实主域名、SSH/TLS/RustDesk 私钥、密码或 API Token**（主域统一记为 `<BASE_DOMAIN>`）。

---

## 部署与运维变更流水

| 时间（UTC） | 操作类型 | 镜像标签（Tag） | 验收摘要（脱敏） |
|---|---|---|---|
| `2026-12-03T14:20:10Z` | `prepare-cloud` | — | 幂等完成 `vr.<BASE_DOMAIN>` DNS A 记录、安全组 5 条 `vr` 专属入方向规则（`9443/tcp`、`21115/tcp`、`21116/tcp+udp`、`21117/tcp`）、独立 SSH 密钥、`/opt/vr` 初始化、远端 `hbbs` Ed25519 密钥对与 `acme.sh --dns dns_ali` Let's Encrypt ECC 证书（不占 80 端口）；`YangLao` & `SunnyNest(CIT)` `/health=200` 且宿主机非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-03T14:22:44Z` | `deploy` | `vr-20261203T142126Z` | 首次隔离上线 `vr/{hbbs,hbbr,api,nginx}` 四容器全部 `healthy`（实占总内存 `56.95 MiB / 576 MiB` 上限，宿主机剩余可用内存 `890 MiB`、Swap `0 MiB`）；内网 `/ready=200`、公网 `/health=200`、公网 `/ready=404`；微软中国公司网实测 `TLSv1.3` HTTPS 鉴权/LegacyAb/登出、WSS `/ws/id` & `/ws/relay` `101 Switching Protocols`、TCP `21115–21117` 与 UDP `21116` `RegisterPeer` 双向 Protobuf 全通；`YangLao` & `SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化 |

---

## 首次上线基线快照（`vr-20261203T142126Z`，2026-12-03）

### 1. `vr` 四容器运行与内存实测

| 容器 | 镜像标签 | 状态 | 实占内存 / 硬上限 |
|---|---|---|---|
| `vr-api-1` | `vr/api:vr-20261203T142126Z` | `healthy` | `39.36 MiB / 128 MiB`（`30.75%`） |
| `vr-hbbs-1` | `vr/hbbs:vr-20261203T142126Z` | `healthy` | `11.09 MiB / 128 MiB`（`8.67%`） |
| `vr-hbbr-1` | `vr/hbbr:vr-20261203T142126Z` | `healthy` | `3.51 MiB / 256 MiB`（`1.37%`） |
| `vr-nginx-1` | `vr/nginx:vr-20261203T142126Z` | `healthy` | `2.99 MiB / 64 MiB`（`4.68%`） |
| **合计** | — | **4/4 healthy** | **`56.95 MiB / 576 MiB`**（宿主机可用物理内存 `890 MiB`，`/opt/vr/data/api/vr.db` 属主 `deploy:deploy` 权限 `0600`） |

### 2. 微软中国公司网端到端实测结果

| 探测项 | 目标（脱敏） | 实测结果 |
|---|---|---|
| 公网健康探针 | `GET https://vr.<BASE_DOMAIN>:9443/health` | `HTTP 200` (`{"status":"ok"}`) |
| 公网就绪封禁 | `GET https://vr.<BASE_DOMAIN>:9443/ready` | `HTTP 404` |
| OIDC 探测 / 注册禁闭 | `/api/login-options` & `/api/register` | `200 []` & `403` |
| 个人账号鉴权闭环 | `login` → `currentUser` → `ab/personal` → `GET /api/ab` → `logout` → `currentUser` | `200` → `200` → `404` → `200` → `200` → `401` |
| WSS 信令与中继升级 | `wss://vr.<BASE_DOMAIN>:9443/ws/id` & `/ws/relay` | `TLSv1.3` · `HTTP/1.1 101 Switching Protocols` |
| 原生 TCP 端口 | `vr.<BASE_DOMAIN>:21115 / 21116 / 21117` | 全部连通（`143.5–152.2 ms`） |
| 原生 UDP 信令 | `vr.<BASE_DOMAIN>:21116/udp` (`RegisterPeer`) | 收到合法 `RegisterPeerResponse`（`145.8 ms`） |

### 3. 共存生产项目零影响核验

| 项目 | 探活结果（上线前 → 上线后） | 容器基线（`Name\|Image\|StartedAt`） |
|---|---|---|
| **`YangLao`** | `https://<BASE_DOMAIN>/health`：`200` → `200` | `yanglao-nginx-1`、`yanglao-backend-1` 100% 零变化 |
| **`SunnyNest (CIT)`** | `https://cit.<BASE_DOMAIN>:8443/health`：`200` → `200` | `cit-nginx-1`、`cit-backend-1` 100% 零变化 |
