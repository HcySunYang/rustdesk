# VibeRemote · 独立海外按量备选中继（`hbbr`）部署参考指南

> **定位**：当跨境 P2P 晚高峰出现 UDP 限速或高残余丢包（如中国家庭宽带 ↔ 经海外出口的企业网 Mac），而主杭州节点受固定带宽上限约束时，可在 **完全独立于杭州共享 ECS** 的轻量海外节点（东京 / 香港按流量计费）上单独部署一个无状态 `hbbr` 中继。
>
> **⛔ 双项目零侵入说明**：本方案部署在全新独立海外节点上，**100% 不触碰现有杭州 ECS、`deploy/` 编排目录、`YangLao` 与 `SunnyNest (CIT)` 的任何文件、容器、端口或网络**。

---

## 1. 节点选型与架构要点

- **推荐区域**：东京（`ap-northeast-1`）或香港（`cn-hongkong`），优先按流量计费（Pay-As-You-Go / Traffic Billing），峰值带宽 ≥ `50–200 Mbps`，日常空闲几乎零带宽费用。
- **最小规格**：`1 vCPU / 512 MB – 1 GB RAM`（`hbbr` 纯中继无状态转发，运行时内存通常 `< 50 MB`）。
- **零私密密钥分发**：新节点 **仅需复用主 `hbbs` 的公钥**（`-k <EXISTING_HBBS_PUBKEY>`），**严禁将主节点的 `id_ed25519` 私钥复制到海外备选中继**；客户端与被控端仍通过原有 `hbbs` 握手并校验公钥，杜绝陌生公网流量蹭用按量带宽。
- **最小端口暴露**：安全组 / 防火墙 **仅放行 `21117/tcp`**（`hbbr` 原生中继端口），不暴露 `21115`/`21116`/`21118`/`21119`/`80`/`443`/`9443`。

---

## 2. 独立部署步骤（Docker Compose）

在全新的海外节点（示例测试地址 `203.0.113.20` 或域名 `<BACKUP_RELAY_HOST>`）上创建独立目录，例如 `/opt/vr-backup-relay`：

```bash
sudo mkdir -p /opt/vr-backup-relay
cd /opt/vr-backup-relay
```

### 2.1 环境变量文件（仅存本机，权限 `0600`，绝不入库）

```bash
cat <<'EOF' | sudo tee /opt/vr-backup-relay/.env > /dev/null
# 固定已验证的 rustdesk-server 版本 Tag（禁止使用 :latest）
VR_HBBR_IMAGE=rustdesk/rustdesk-server:1.1.14
# 填入与主 hbbs 一致的 id_ed25519.pub 公钥字符串（仅公钥，切勿放私钥！）
VR_HBBS_PUBLIC_KEY=<EXISTING_HBBS_PUBKEY>
EOF
sudo chmod 600 /opt/vr-backup-relay/.env
```

### 2.2 极简 `docker-compose.yml`

```yaml
name: vr-backup-relay

services:
  hbbr:
    image: ${VR_HBBR_IMAGE}
    container_name: vr_backup_hbbr
    restart: unless-stopped
    command: ["hbbr", "-k", "${VR_HBBS_PUBLIC_KEY:?VR_HBBS_PUBLIC_KEY is required}"]
    ports:
      - "21117:21117/tcp"
    mem_limit: 256m
    cpus: "0.5"
    read_only: true
    security_opt:
      - no-new-privileges:true
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
```

### 2.3 启动与基础验证

```bash
docker compose --env-file /opt/vr-backup-relay/.env up -d
docker compose --env-file /opt/vr-backup-relay/.env ps
docker logs --tail 20 vr_backup_hbbr
```

在本地 Mac 上验证 TCP 端口可达（示例使用 RFC 5737 占位 IP，请替换为 `<BACKUP_RELAY_HOST>`）：

```bash
nc -vz -w 3 203.0.113.20 21117
```

---

## 3. VibeRemote 客户端双向配置（必读 · SSRF 白名单）

出于安全设计，被控端在收到中继切换请求时，会通过 **SSRF 严格白名单** 校验目标地址是否与本机显式配置的备选中继完全一致（规范化小写 + 显式端口 `:21117`）。

因此必须在 **控制端 Mac 与被控端 Mac 两侧** 填写相同的备选中继地址：

1. 打开 VibeRemote → **本机设置** → 展开「网关详情」；
2. 在 **高带宽备选中继（`vibe-backup-relay-server`）** 填入：
   - 域名形式：`<BACKUP_RELAY_HOST>:21117`（省略端口时自动规范为 `:21117`）
   - 或 IPv4 形式：`203.0.113.20:21117`
   - 或 IPv6 形式：`[2001:db8::20]:21117`
3. 如希望跨境 P2P 连续劣化 15s 后自动切换至备选中继，可按需开启 **「QoS 劣化自动切换中继（`vibe-auto-relay-on-qos`）」**（内置 `≥ 60s` 防乒乓冷却）。

> **注意**：若仅在控制端配置而未在被控端配置，被控端将拒绝该未知中继地址，会话会安全自动回退至主中继，不会断连。

---

## 4. 在诊断面板中验证智能选路闭环

1. 连接远控会话后，点击顶部状态栏 **网络 HUD** 展开「链路与打洞诊断卡片」；
2. 点击 **按需测速 / 探测备选中继**（走零字节 TCP 握手，30s 缓存防滥用、仅允许探测本机配置白名单目标），观察卡片并排对比：
   - **当前 P2P 综合评分**：`RTT(ms) + 18 × 有效残余丢包(%)`
   - **备选中继延迟与评分**：`备选中继 RTT(ms)`
3. **Stage 2 双向质量门禁保护**：
   - 当会话已处于健康高速备选中继（`RTT < 110ms`）时，后台 P2P 热切仅在 `P2P 0% 丢包` 且 `P2P RTT ≤ 备选中继 RTT + 25ms` 时才允许切入，严防将流畅的东京/香港中继负优化切入更慢的跨境 P2P（拒绝轨迹记录为 `gate_backup_relay_better`）。
   - 若备选中继本身劣化（`RTT ≥ 110ms`）或处于主中继，则维持标准逃逸门禁 `max(relay_rtt + 80ms, 150ms)`。

---

## 5. 成本与运维提示

- 按流量计费节点可在云厂商控制台配置 **流量 / 账单阈值告警**（例如每月 `<BUDGET_ALERT>` 元），防止异常长会话超支；
- 升级镜像时仅修改 `/opt/vr-backup-relay/.env` 中的 `VR_HBBR_IMAGE` 版本号并执行 `docker compose --env-file /opt/vr-backup-relay/.env up -d`；
- 停止或释放该海外节点前，清空客户端两侧的 `vibe-backup-relay-server` 即可无缝回归默认主中继。
