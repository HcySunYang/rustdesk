---
name: deploy
description: "将 VibeRemote（vr）的 hbbs/hbbr/vr-api/nginx WSS 部署到共享阿里云 ECS，执行零侵入前置预检、TLS 证书签发续期、双项目（YangLao + SunnyNest/CIT）探活守护、回滚与线上排障。Use when: deploy, 部署, 上线, 发布, 准备云端资源, 首次部署, redeploy, 回滚, rollback, 续证书, 排查阿里云或微软中国网络路由。"
argument-hint: "要执行什么（如 '宿主机余量核验'、'dry-run 预检'、'首次部署'、'常规发版'、'回滚'、'续证书'）"
---

# VibeRemote（`vr`）阿里云三项目零侵入部署手册

> ⚠️ **硬性门禁**：
> 1. **未经用户明确指令，严禁执行 `--apply`、云端写入命令或任何改变阿里云线上状态的操作**（默认只允许 `--dry-run` 与只读探查）。
> 2. **双项目零触碰红线（Zero-Touch YangLao & SunnyNest/CIT）**：绝不修改 `/opt/yanglao` 与 `/opt/cit`，绝不触碰端口 **`80`/`443`/`8443`**、Docker 子网 **`172.28.0.0/16` & `172.30.0.0/16`**、数据库 **`yanglao_prod` & `cit_prod`**、账号 **`albumstudio_app` & `cit_app`** 或 Redis DB **`5`**；严禁执行无过滤 `docker system/network/volume prune`。
> 3. **公开 Fork 零泄密**：所有真实 IP、云实例 ID、域名密钥、SSH 私钥与 `id_ed25519` 仅存于 `.gitignore` 忽略的本地 `deploy/config.local.env`、`deploy/.env.prod` 与 `deploy/keys/`，严禁打印或提交到仓库。
> 4. **留证台账**：每次线上变更后，仅将无密钥的版本 tag、时间戳与双项目零影响探活结果记录到 `docs/viberemote/infra/deployment-log.md`。

---

## 1. 隔离拓扑速查（完整见 [`docs/viberemote/infra/aliyun-resource-spec.md`](../../../docs/viberemote/infra/aliyun-resource-spec.md)）

| 项目 | 宿主机目录 | Compose / 镜像 | Docker 子网 | 宿主机端口 | 健康守护探针 |
|------|------------|----------------|-------------|------------|--------------|
| **`YangLao`（⛔ 禁碰）** | `/opt/yanglao` | `yanglao` / `yanglao/*` | `172.28.0.0/16` | `80`, `443` | `https://<BASE_DOMAIN>/health` |
| **`SunnyNest / CIT`（⛔ 禁碰）** | `/opt/cit` | `cit` / `cit/*` | `172.30.0.0/16` | `8443` | `https://cit.<BASE_DOMAIN>:8443/health` |
| **`VibeRemote (vr)`（✅ 本项目）** | **`/opt/vr`** | **`vr` / `vr/*`** | **`172.32.0.0/16`** | **`9443/tcp`**, `21115/tcp`, `21116/tcp+udp`, `21117/tcp` | `https://vr.<BASE_DOMAIN>:9443/health` |

---

## 2. Phase 0 首次上线前必做只读核验

在执行任何云端变更前，先做两项只读检查：
1. **ECS 宿主机资源余量核验**：确认当前可用内存（须留足 ≥ 1 GB 余量以容纳 `vr` 上限 576 MB 且不挤压 `YangLao`/`CIT`）、磁盘空间与阿里云公网带宽计费模式（确认是否为按量高带宽）。
2. **微软中国公司网 ↔ 阿里云路由实测**：
   - 测试公司网与家里宽带/5G 到 `vr.<BASE_DOMAIN>` 的 TCP/TLS `9443` 与 `21115–21117` 连通性、RTT 与丢包率；
   - 若公司网封禁 `9443` 或绕海外回杭州延迟 > 150ms，先与用户决策是否增配按流量香港/新加坡轻节点，**绝不擅自改动 `YangLao` 的 443 端口**。

---

## 3. 标准发布与运维流程（`deploy/prepare-cloud.sh` & `deploy/deploy.sh`）

### 阶段 A：一次性云端前置置备
```bash
# 1. 只读预检缺失项（零变更）
./deploy/prepare-cloud.sh --dry-run

# 2. 经用户明确授权后执行幂等置备（Alidns vr 子域 + SG 仅增量放行 vr 端口 + /opt/vr 目录 + DNS-01 证书 + 本机 0600 凭据）
./deploy/prepare-cloud.sh --apply
```

### 阶段 B：日常发布与更新
```bash
# 1. 发布前隔离断言与双项目基线预检（零变更）
./deploy/deploy.sh --dry-run

# 2. 经用户明确授权后执行交叉编译 linux/amd64、SHA-256 校验推送与滚动启动
./deploy/deploy.sh --apply
```

`deploy.sh --apply` 强制内置 5 道护栏：
1. **隔离硬断言**：检查目标目录为 `/opt/vr`、Compose 为 `vr`、无 `80:`/`443:`/`8443:`、`172.28.`、`172.30.`、`yanglao`、`cit` 字样、无无过滤 `docker prune`、且 `hbbs`/`hbbr` 启用 `-k _`。
2. **发布前双项目基线采样**：只读探活 `YangLao` 与 `SunnyNest(CIT)` `/health`（均 200），并记录两者容器 `Name|Image|StartedAt`。
3. **零源码上云**：本机 `docker buildx --platform linux/amd64` 打包 `vr/*` 镜像 + SHA-256 校验，通过独立密钥 `deploy/keys/vr_deploy_ed25519` + `deploy/known_hosts.local` 上传至 `/opt/vr`。
4. **受控启动**：`docker compose -p vr --env-file .env.prod up -d`，确认 `vr/nginx` `:9443` 正常代理 `/ws/id`、`/ws/relay`、`/api/` 与 `/health`（公网 `/ready` 返回 `404`）。
5. **发布后双项目零影响验收**：再次验证 `YangLao` 与 `SunnyNest(CIT)` `/health == 200` 且容器基线 100% 零变化。

---

## 4. 证书续期与回滚
- **证书续期**：`acme.sh --dns dns_ali`（无需 80 端口），`--reloadcmd` 仅推送证书到 `/opt/vr/certs/` 并只重载 `vr/nginx` 容器，绝不触碰 `yanglao/nginx` 与 `cit/nginx`。
- **一键回滚**：保留上一个已验证的 `vr/*` 镜像 tag，回滚仅作用于 `docker compose -p vr`，回滚前后同样执行双项目只读探活核验。
