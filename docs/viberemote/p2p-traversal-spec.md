# VibeRemote · 全场景 P2P 打洞优先与自适应传输架构规格书（Production Spec · V1.1）

> **文档状态**：`V1.2（Phase P1–P3 全部落地并实机验通 L5 跨国直连；2026-12-10 补录 P3 后对标 UU 远程实测瓶颈，衔接低延迟专项 low-latency-spec.md）`  
> **适用范围**：VibeRemote macOS（Phase P1–P3 已交付）及后续 iOS / iPadOS（共享 Rust 核心 `src/vibe_p2p/`）  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [low-latency-spec.md](./low-latency-spec.md) · [low-latency-outline.md](./low-latency-outline.md) · [user-system-spec.md](./user-system-spec.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [step01-audit-and-network.md](./infra/step01-audit-and-network.md)

---

## 1. 背景、问题实证与第一性原理目标

### 1.1 现网问题实证（微软中国 ↔ 北京家庭宽带）

在 `2026-12-09` 双 Mac 基线排查与 `2026-12-10` Phase P1（`v1.5.18`）真机实测中，跨企业网 / 跨国场景暴露出 **5 个核心现网实证**（全部经脱敏抓包与路由表复核）：

1. **TCP NAT 与 UDP NAT 强耦合误杀**：
   - RustDesk 基线 `test_nat_type_()`（[common.rs](../../src/common.rs)）仅测试 **TCP NAT**（`:21116/tcp` vs `:21115/tcp`），并在 `ph.nat_type == SYMMETRIC` 时于 [rendezvous_mediator.rs](../../src/rendezvous_mediator.rs) 直接一刀切关闭传统 UDP 打洞，412 ms 内直接退回 Relay。
2. **开源 `hbbs 1.1.16` 现代打洞信令缺失**：
   - 开源 `hbbs` 不响应 `TestNatRequest (UDP)`（`port=0`），不支持 `KeyExchange` 加密握手，也无法转发 WebRTC SDP 与 Trickle `IceCandidate`。（已在 Phase P1 通过 `vr/api` `/api/vr/signal` WSS 根治）
3. **企业 ZTNA / Fake-IP（`6.6.0.0/16 -> utun`）劫持域名型 STUN（`2026-12-10` `v1.5.18` 实测新发现 · 致命根因）**：
   - 微软中国公司网 Mac 上全部域名型 STUN（`stun.cloudflare.com`、`stun.miwifi.com`、`stun.qq.com`、`stun.nextcloud.com`、`stun.antisip.com`）均被系统 DNS 解析为 **`6.6.0.0/16` Fake-IP**，经路由表 `6.6/16 -> utun` 导进虚拟代理网卡导致 **UDP STUN 全部超时**（且可能诱导 `nat_probe` 读出代理虚构的假 `EIM` 状态），致使 WebRTC ICE 根本无法收集物理网卡 `en0` 的真实公网 `srflx` 候选；
   - 实测绕开 `6.6.x.x` Fake-IP、直接向**纯数字公网 STUN IP** 发包时，数据包按默认路由直出物理口 `en0`，**58 ms 即获真实公网响应**。
4. **微软中国公司网 `en0` 物理出口实为随机对称 NAT（`EDM_RAND`）+ 多出口 IP 池（`2026-12-10` 实测修正）**：
   - 绕开 `6.6.x.x` 后，同一本地 UDP Socket 并发探测 3 个不同公网 STUN IP，返回的外网映射呈现完全随机的外部端口（`6643` / `47997` / `41186`）且出口公网 IP 在同一企业出口池（`<CORP_EGRESS_IP_A>` / `<CORP_EGRESS_IP_B>`）间存在切换；
   - **架构结论**：微软中国公司网物理口 UDP 畅通（58–185 ms），但属于 **Hard Side（`EDM_RAND`）**而非早期经虚拟路由误判的 `Cone/EIM`。纯 `L3 WebRTC ICE` 在物理上无法打穿「公司 `EDM_RAND` ↔ 家宽 `Cone/EIM`（无 UPnP/公网 IPv6）」，**必须由 Phase P2 的 Fake-IP STUN 绕过 + `L5` 生日攻击 + Stage 2 后台无感热切**联合攻克。
5. **缺少后台无感升级与单侧对称攻坚**：
   - `v1.5.18` 实测中 `/api/vr/signal` 双向信令与 `offer -> answer`（267 ms）已完全跑通，但因 `WebRTC` 在 `connecting` 状态撑满 `1.8s` Stage 1 偏好窗口被中止，直接永久锁定 `Relay`（181 ms）。需要 Stage 2 后台非阻塞完成 `L3/L4/L5` 握手与质量门禁后再无感热切。

### 1.2 第一性原理产品目标（P2P-First Manifesto）

> **核心信条**：只要两端设备在 IP 网络层存在**数学上可达的直接路径**，VibeRemote 必须自动、静默、尽最大努力打通直连——**零手动配置、零中继流量费、跑满物理带宽上限**；同时通过「中继秒开 + 后台无感升级」保证 **100% 连通率与 `< 2.5s` 首帧体验**。

| 指标维度 | 目标值（SLO） | 衡量口径 |
|---|---|---|
| **P2P 综合打洞成功率** | **≥ 95%**（排除物理双端硬对称且无 IPv6/UPnP 场景） | LAN/VPN 99.9% · 双 Cone 98%+ · 单侧对称 90%+ |
| **首帧建连耗时（TTFF）** | **P50 < 1.2s，P95 < 2.5s** | 无论最终直连还是中继，用户不因打洞苦等 |
| **后台 P2P 升级中断感** | **无感热切（视频冻帧 < 300 ms，不掉窗口/Tab/剪贴板/HiDPI 状态）** | Stage 2 Make-Before-Break 切换 |
| **P2P 数据面持续吞吐** | **支持 30–80 Mbps 峰值（RTT 60–120 ms，丢包 ≤ 1%）** | 支撑 4:4:4 代码清晰与 Retina 60fps 滚屏 |
| **阿里云 ECS 增量资源** | **0 新容器、0 新宿主机端口、总内存仍 ≤ 576 MB** | 100% 遵守 [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) |
| **中继流量节省率** | **P2P 命中场景中继流量 = 0 B（节省 100%）** | 仅消耗数 KB TLS 1.3 信令 |

### 1.3 工程硬红线与明确非目标（Non-Goals）

- **工程硬红线**：
  1. **零侵入双生产项目**：绝不触碰阿里云宿主机上 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；仅在现有 `vr/api` 与 `vr/nginx:9443` 内增量演进。
  2. **零修改 `libs/hbb_common` 子模块**：充分复用其公开接口（`WebRTCStream`、`OPTION_ICE_SERVERS`、`Stream`），所有新增 Rust 代码收敛在独立模块 `src/vibe_p2p/`，调用点仅留薄钩子。
  3. **零新增 FRB 导出**：严禁运行 `flutter_rust_bridge_codegen`，Rust ↔ Flutter 状态与诊断同步全部复用既有 `update_quality_status`、`push_global_event`、`mainSetCommon`。
  4. **公开 Fork 零泄密**：严禁任何真实域名、公网 IP、Token、私钥入库；默认关闭敏感日志打印（对公网 IP 仅记录掩码/类型或仅在用户主动导出时提供脱敏报告）。
- **明确非目标（V1.0）**：
  - ❌ 不自建第三方虚拟组网（不做 Tailscale/WireGuard TUN 虚拟网卡，保持应用层免 root 权限体验）。
  - ❌ 不在开源 `hbbs` 上强行魔改二进制协议（保持 `hbbs`/`hbbr` 原版纯净作为保底与向后兼容底座）。
  - ❌ 不在双端硬对称且无 IPv6/UPnP/公网 IP 的物理不可能场景中做无效发包风暴（精准识别并立即走保底中继）。

---

## 2. 第一性原理：NAT 物理模型与 6×6 全场景穿透矩阵

### 2.1 RFC 5780 正交分类：TCP 与 UDP 彻底解耦

决定 UDP P2P 能否打洞的两个物理属性完全独立于 TCP：
1. **Mapping Behavior（地址/端口映射行为）**：同一本地 UDP Socket 向两个不同目标 `(STUN_1, STUN_2)` 发包时，外网映射端口是否不变：
   - **EIM（Endpoint-Independent Mapping · Cone NAT）**：端口不变（`P1 == P2`）。**这是最关键的「Easy Side」属性**。
   - **EDM（Endpoint-Dependent Mapping · Symmetric NAT）**：目标不同则外网端口改变（`P1 != P2`）。此时进一步探测连续端口分配规律：
     - **Sequential（顺序步长）**：`Δ = P2 - P1 ∈ {-4..-1, +1..+4}`（大量 Linux/家用路由/部分运营商 NAT 符合此规律）；
     - **Random（完全随机 · Hard NAT）**：端口随机散列，无法单点预测。
2. **Filtering Behavior（入站过滤行为）**：`EIF`（Full Cone）/ `ADF`（Restricted Cone）/ `APDF`（Port-Restricted Cone）。只要两端同步向对方公网 `(IP, Port)` 发包打穿各自出站状态表（Pinhole），三种过滤模式在双向同步打洞下均可穿透。

### 2.2 全场景 6×6 穿透决策矩阵

| 本地端 (A) \ 远端 (B) | **L0 · LAN / 虚拟组网** (`RFC1918` / `100.64/10`) | **L1 · 公网 IPv6** | **L2 · UPnP / NAT-PMP / PCP 映射** | **L3 · UDP Cone (EIM)** | **L4 · UDP Symmetric (顺序 Δ)** | **L5 · UDP Symmetric (随机 Hard)** |
|---|---|---|---|---|---|---|
| **L0 · LAN / 虚拟组网** | 🟢 **L0 直连** (`<2 ms`) | 🟢 L1 | 🟢 L2 | 🟢 L3 | 🟢 L4 | 🟢 L5 |
| **L1 · 公网 IPv6** | 🟢 L1 | 🟢 **L1 IPv6 UDP 直连** (`99%+`) | 🟢 L2 | 🟢 L3 | 🟢 L4 | 🟢 L5 |
| **L2 · UPnP/PCP/NAT-PMP** | 🟢 L2 | 🟢 L2 | 🟢 **L2 单向直达** (`99%+`) | 🟢 **L2 单向直达** | 🟢 **L2 单向直达** | 🟢 **L2 单向直达** *(可破单侧 Hard NAT!)* |
| **L3 · UDP Cone (EIM)** *(多数北京家宽)* | 🟢 L3 | 🟢 L3 | 🟢 L2 | 🟢 **L3 WebRTC ICE** (`98%+`) | 🟢 **L4 端口预测** (`~85%`) | 🟢 **L5 生日攻击** (`98.3%`) |
| **L4 · UDP Symmetric (顺序 Δ)** | 🟢 L4 | 🟢 L4 | 🟢 L2 | 🟢 L4 (`~85%`) | 🟡 双向小窗口预测 (`~40%`) → 兜底 L6 | 🔴 物理不可达 → **L6 Relay** |
| **L5 · UDP Symmetric (随机 Hard)** *(微软中国 `en0` 实测)* | 🟢 L5 | 🟢 L5 | 🟢 L2 *(家宽路由器开 UPnP 可破!)* | 🟢 **L5 (`98.3%`)** *(Phase P2 破局核心)* | 🔴 → **L6 Relay** | 🔴 物理不可达 → **L6 Relay** |

### 2.3 生日攻击（Birthday Paradox）精确数学模型（L5）

当一端为 **Easy Side（`E`，UDP Cone，外网映射 `(E_ip, E_port)` 固定且已知）**、另一端为 **Hard Side（`H`，UDP 随机 Symmetric）** 时：

- **常规打洞为何失败**：`H` 向 `(E_ip, E_port)` 发包后被 NAT 分配 1 个未知随机外网端口 `h_1`；`E` 盲猜 256 个端口命中的概率仅 `256 / 64511 ≈ 0.4%`。
- **生日攻击原理**：
  1. **Hard 侧（`H`）** 同时打开 **`N = 256`** 个本地 UDP Socket，全部向已知目标 `(E_ip, E_port)` 发送轻量鉴权探测包 → `H` 的 NAT 为这 256 个 Socket 分配 `N = 256` 个不同外网端口 `{h_1, ..., h_256}`。
  2. **Easy 侧（`E`）** 用其**单个** STUN 确认的 Socket `(E_ip, E_port)`，向 `H_ip` 上 **`M = 1024`** 个不重复伪随机非特权端口（`1024..65535`，分两轮每轮 512 个）发送探测包 → 为 `E` 侧防火墙打开 `M = 1024` 个入站针孔（Pinholes）。
  3. **碰撞概率**（按最大全非特权端口空间 `R = 64,511` 保守估算）：
     $$P(\text{至少命中 1 对}) = 1 - \left(1 - \frac{N}{R}\right)^M \approx 1 - e^{-\frac{N \cdot M}{R}}$$
     - 第 1 轮（`N = 256, M = 512`）：$1 - e^{-2.03} \approx \mathbf{86.9\%}$
     - 第 2 轮累计（`N = 256, M = 1024`）：$1 - e^{-4.06} \approx \mathbf{98.3\%}$
     - 若 `H` 侧 NAT 使用 Linux/BSD 常见临时端口段（`32768..60999`，`R = 28,232`），首轮即达 **`> 99.0%`**。
- **防误报与资源护栏（关键安全边界）**：
  - **发包速率上限**：`H` 侧 256 包平滑分布在 `400 ms` 内（`640 pps`，总流量仅 `~12 KB`）；`E` 侧每轮 512 包平滑分布在 `500 ms` 内（`~1024 pps`，总流量 `~24 KB`），远低于企业防火墙/IPS 扫描告警阈值。
  - **严格前置门禁**：仅当 `NAT_profile` 明确确认 **一端 EIM + 另一端 EDM** 且 `L0–L4` 均失败时触发；同一对端 `60s` 冷却期，严禁循环喷射。
  - **瞬时回收**：任一 Socket 收到合法 HMAC 校验通过的应答包后，**1 ms 内立即关闭其余 255 个 Socket**（并由 `Drop` 守卫保证异常/取消时 100% 释放 FD 与 NAT 表项）。

---

## 3. 端到端系统架构与六层渐进式打洞引擎（`L0 → L6`）

### 3.1 总体拓扑图（零侵入既有阿里云 `vr` 栈）

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│  阿里云既有 ECS · /opt/vr（Compose 项目 vr · 172.32.0.0/16 · 总内存 ≤ 576M）   │
│  [Zero-Touch: YangLao (80/443) & SunnyNest/CIT (8443) 100% 零修改零重启]      │
│                                                                              │
│  ┌────────────────────────────────────────────────────────────────────────┐  │
│  │ vr/nginx (:9443 TLS 1.3)                                               │  │
│  │  ├── /api/vr/signal  ──► vr/api:8000 (新增：鉴权 WSS P2P 加密信令路由)  │  │
│  │  ├── /api/*          ──► vr/api:8000 (既有：用户/设备/在线态/Ticket)    │  │
│  │  └── /ws/id, /ws/relay ► vr/hbbs:21118 / vr/hbbr:21119                 │  │
│  └────────────────────────────────────────────────────────────────────────┘  │
│  vr/hbbs (:21115-21116)  +  vr/hbbr (:21117)  [原版不变 · 注册与 L6 保底中继]  │
└──────────────────────────▲────────────────────────────▲──────────────────────┘
                           │ ① TLS 1.3 WSS 信令         │ ① TLS 1.3 WSS 信令
                           │   (SDP/ICE/NAT画像/同步)   │   (几 KB，0 视频流量)
                           ▼                            ▼
┌────────────────────────────────────┐      ┌────────────────────────────────────┐
│  控制端 Mac (如微软中国公司网)       │      │  被控端 Mac (如北京家庭宽带)         │
│  src/vibe_p2p/                     │      │  src/vibe_p2p/                     │
│   ├── nat_probe.rs (多STUN UDP画像) │      │   ├── nat_probe.rs (多STUN UDP画像) │
│   ├── upnp.rs      (PCP/NAT-PMP)   │      │   ├── upnp.rs      (家宽自动映射!)  │
│   ├── signaling.rs (WSS 信令客户端) │      │   ├── signaling.rs (长连监听/应答)  │
│   ├── punch.rs     (L0-L5 打洞引擎) │      │   ├── punch.rs     (L0-L5 打洞引擎) │
│   └── upgrade.rs   (后台热切管理)   │      │   └── upgrade.rs   (后台热切管理)   │
└─────────────────┬──────────────────┘      └──────────────────▲─────────────────┘
                  │                                            │
                  └═══════ ② P2P 直连数据面（0 中继费 · 满速） ═══┘
                    L0 LAN/VPN · L1 IPv6 · L2 UPnP · L3 WebRTC ICE · L4/L5 KCP-UDP
```

### 3.2 六层打洞引擎逐层规格

#### `L0` · 本地局域网与虚拟组网直连（LAN / Overlay Direct）
- **能力**：采集本机所有非回环 IPv4/IPv6 接口地址，按优先级分类打分：
  1. 同子网物理网卡（`en0`/`en1` Ethernet/Wi-Fi）→ 优先级最高；
  2. 虚拟组网接口（`utun*` 属 `100.64.0.0/10` CGNAT/Tailscale/Headscale 段或 `fd7a:115c:a1e0::/48`）→ 次高优先级（**即使用户装了 Tailscale/WireGuard，也能自动发现直连而无需手动输 IP！**）；
  3. 跳过明显的 Fake-IP/不可路由拦截网段（如 `6.6.0.0/16`、`198.18.0.0/15`、`169.254.0.0/16`），防止企业 ZTNA Fake-IP 污染候选列表。
- **数据面**：WebRTC ICE Host Candidate 或直接 UDP/TCP 探测（`< 5 ms` 胜出即刻采用）。

#### `L1` · 公网 IPv6 双栈 UDP 直连
- **能力**：独立探测两端全局单播 IPv6 地址（过滤 `fe80::`、`fc00::/7` 及临时已弃用地址），**彻底解除 IPv4 `SYMMETRIC` 对 IPv6 打洞的联动封锁**。
- **价值**：国内三大运营商家宽 IPv6 普及率极高，一旦双端具备公网 IPv6，直接绕过所有 IPv4 CGNAT/对称 NAT，通过 `KcpStream` + NaCl E2EE 建立低延迟直连。

#### `L2` · 家用路由器自动端口映射（`PCP → NAT-PMP → UPnP-IGD`）
- **能力**：后台异步探测默认网关，按现代到传统顺序尝试：
  1. **PCP（RFC 6887，UDP 5351）**
  2. **NAT-PMP（RFC 5351，UDP 5351，Apple/OpenWrt/主流路由器极快 `< 10 ms`）**
  3. **UPnP-IGD v1/v2（SSDP `239.255.255.250:1900`）**
- **策略**：
  - 仅为 VibeRemote 的持久化打洞 UDP Socket 申请 1 个随机高位外部端口（租约 `1800s`，每 `900s` 自动续租，进程退出通过 `Drop` 主动 `DeletePortMapping` 回收）；
  - 每次映射后必须通过 STUN 交叉核验外网 IP 是否与路由返回的外网 IP 一致——**若不一致则识别出路由器上游存在运营商 CGNAT，自动标记该映射无效（不浪费探测时间）**；
  - 若一致（路由器持有公网 IPv4），将 `(ext_ip, mapped_port)` 广播为高优先级 `L2` 候选，**可直接穿透对端任何类型的 Hard Symmetric NAT**！

#### `L3` · WebRTC Full Trickle ICE（核心通用 P2P 引擎）
- **能力**：100% 复用仓库中已编译且经上游验证的 [webrtc.rs](../../libs/hbb_common/src/webrtc.rs)（`WebRTCStream`），零修改 `libs/hbb_common` 子模块。
- **关键修复**：
  1. **脱离 OSS `hbbs`**：通过 `vr/api` 的加密 WSS `/api/vr/signal` 传输 `webrtc_sdp_offer`、`webrtc_sdp_answer` 和实时 Trickle `ice_candidate`，彻底消除 `secure_tcp_required` 30s 卡死与开源 `hbbs` 丢弃 ICE 的问题；
  2. **中外双区高可用 STUN 池**（通过 `src/vibe_config.rs` 注入 `OPTION_ICE_SERVERS`，覆盖上游默认列表）：
     ```text
     stun:stun.cloudflare.com:3478,
     stun:stun.miwifi.com:3478,
     stun:stun.qq.com:3478,
     stun:stun.nextcloud.com:443,
     stun:stun.antisip.com:3478
     ```
     - 同时保证中国大陆（小米/腾讯 STUN `< 40 ms`）、海外/微软公司网（Cloudflare/Nextcloud `< 60 ms`）及严苛防火墙（UDP 443 伪装端口）全覆盖。
  3. **真实 P2P 判定**：复用 `WebRTCStream::is_relayed()`，严格区分 Direct ICE Pair vs TURN，绝不把中继误判为 P2P。

#### `L4` · 顺序对称 NAT 端口预测打洞（`KcpStream` + NaCl E2EE）
- **触发条件**：`L0–L3` 未在限定窗口成功，且 `nat_probe` 显示一端为 `EIM (Cone)`、另一端为 `EDM (Sequential, Δ ∈ [-4..+4])`（或双端均为小步长 Sequential）。
- **协议**：
  1. Sequential 侧新绑 1 个 UDP Socket，向 STUN 发 1 次探测得到当前基准端口 `S_base`，预测对端目标分配端口 `S_pred = S_base + Δ`，并通过 `/api/vr/signal` 发送 `punch_sync` 同步时间戳；
  2. Cone 侧向 `H_ip` 上 `[S_pred - 16, S_pred + 16]` 共 33 个端口发鉴权 `VR_PUNCH_SYN`，Sequential 侧同步向 `(E_ip, E_port)` 发送 `VR_PUNCH_SYN`；
  3. 命中后完成 3 次握手（`SYN → ACK → CONFIRM`），立即将该 `Arc<UdpSocket>` 封装为 **`KcpStream` + RustDesk NaCl E2EE** 移交给会话层。

#### `L5` · 随机对称 NAT 生日攻击打洞（`KcpStream` + NaCl E2EE）
- **触发条件**：`L0–L4` 失败，且两端 NAT 画像明确为 **一端 `EIM (Cone)` + 另一端 `EDM (Random)`**。
- **执行流程**：严格按第 2.3 节数学模型与发包节拍执行（`H` 侧 `N=256` Socket × `E` 侧 `M=512+512` 伪随机端口喷射），支持通过 `/api/vr/signal` 下发 `punch_sync` 实现两端 `±50 ms` 级同步起跑，命中首对即刻销毁其余 255 个 Socket 并移交 **`KcpStream` + NaCl E2EE**。

#### `L6` · 弹性中继保底（`hbbr` TCP `21117` / WSS `9443` / 可选多中继）
- 保留既有 `hbbs` + `hbbr`（含 WSS `9443`）作为 100% 不可破坏的保底平面；
- 预留可选「备选高带宽中继配置」接口（用户未来如购置东京/香港高带宽节点，可无缝挂接为 L6 优先中继，不改打洞框架）。

---

## 4. 「秒开保底 + 后台无感升级 P2P」双阶段状态机（Make-Before-Break）

为了同时实现 **`< 2.5s` 秒开桌面** 与 **极致 P2P 成功率**，彻底抛弃「一次竞速定终身」的旧模式，采用两阶段状态机：

```text
用户点击连接
   │
   ▼
[Stage 1 · 快速竞速期 (0s → T_grace)]
   ├── 并发启动：L0(LAN/VPN) + L1(IPv6) + L2(UPnP) + L3(WebRTC Trickle ICE)
   ├── 同步准备：L6(Relay) 在后台建连并就绪，但受自适应偏好窗口 T_grace 暂缓提交：
   │     • 若双端 NAT 均提示 UDP 可达：T_grace = 1.8s（局域网/双Cone绝大多数 < 1s 胜出）
   │     • 若任一端已探明 UDP Blocked 或双端随机对称无 UPnP/IPv6：T_grace = 0.2s（秒切 Relay 零浪费）
   │
   ├──► 若 T_grace 内任一直连通道成功 ──► 直接以 P2P 进入桌面会话（完成！）
   │
   └──► 若 T_grace 到期直连仍在握手 ──► 立即提交 Relay 进入桌面（用户 < 2.5s 看到画面！）
                                            │
                                            ▼
                         [Stage 2 · 后台无感升级期 (2s → 20s, 非阻塞)]
                            ├── 1. 继续等待在途 L3 WebRTC ICE 至多 8s（跨国 ICE 常在 2.5–5s 完成）
                            ├── 2. 若 L3 超时且命中单侧对称画像：依次触发 L4 端口预测 → L5 生日攻击
                            ├── 3. 候选 P2P 连通后，进入【质量门禁检查】：
                            │       • 连续 3 个鉴权回声包 0% 丢包
                            │       • 实测 RTT 满足：p2p_rtt <= max(relay_rtt + 30ms, 150ms)
                            │       • 若不达标（例如跨境 UDP 严重丢包/限速）：放弃切换，保持 Relay
                            └── 4. 质量达标 ──► Make-Before-Break 热切数据流至 P2P！
                                    • 保持 Flutter 窗口、多屏 Tab、剪贴板、HiDPI、隐私屏状态不变
                                    • HUD 胶囊平滑从「Relay」变为「P2P · xxx」并弹出轻提示
```

### 4.1 Make-Before-Break 无感切换机制（最小侵入实现）

为避免大规模重构 RustDesk `Connection` / `Session` 状态机，采用**分阶段演进**：
- **Phase P1（快交付）**：重点打通 Stage 1（`L0–L3` + `vr/api` WSS 信令 + 中外 STUN 池 + 自适应 `T_grace = 2.5s`）；对于 `Cone↔Cone`、`LAN`、`IPv6`、`UPnP` 场景，Stage 1 直接一步到位命中 P2P，无需二次切换。
- **Phase P2（热切换）**：在 `src/client/io_loop.rs` 与 `src/server/connection.rs` 中，于传输层引入极薄的 `SwappableTransport` 句柄包装（仅包裹底层 `Stream`/`KcpStream` 的读写通道，不触碰上层 Video/Input/Clipboard/Display 状态机）：
  1. 后台 `P2pUpgrader` 在新 P2P 通道上独立完成完整 **NaCl / DTLS 双向鉴权 + 绑定同一 `session_id` + 3 包质量门禁**；
  2. 主控端在**新 P2P 通道**发送控制帧 `VR_SWITCH_STREAM(session_id, epoch)`，被控端原子切换该会话的 `tx/rx` 句柄至新通道并立即回发关键帧（Keyframe / IDR）+ `VR_SWITCH_ACK`；
  3. 切换完成后延迟 `500 ms` 优雅关闭旧 Relay 连接，全程**零重输密码、零窗口闪烁、零权限/HiDPI 抖动**；若 1s 内未收到 `ACK`，自动丢弃新通道，旧 Relay 零中断继续工作！

### 4.2 网络变化重探与反抖动退避

- **网络切换事件监听**：在 macOS 侧通过 `SCDynamicStore` / `NWPathMonitor` 感知接口变化（如从公司 Wi-Fi 切热点、插拔网线、开启/关闭 VPN），自动刷新本地 `nat_probe` 与 `upnp` 缓存；若当前处于 Relay 会话，延迟 `2s` 防抖后触发一次后台 P2P 升级探测。
- **稳态周期重探**：当会话停留于 Relay 且并非「物理不可达（双硬对称无 IPv6/UPnP）」时，按指数退避 **`60s → 180s → 600s`（封顶）** 后台温和重探；若已判定物理不可达，则停止无效重探直至发生网络变更或用户手动点击「重新尝试 P2P」。

---

## 5. 控制面信令协议规格（`vr/api` WSS `/api/vr/signal`）

### 5.1 为什么放在 `vr/api` 而不是改 `hbbs`？

| 评估维度 | 复用现有 `vr/api` + `vr/nginx:9443`（✅ 采纳） | 魔改/自编 `hbbs` 源码（❌ 拒绝） |
|---|---|---|
| **阿里云隔离与资源** | 0 新容器、0 新端口、增量内存 `< 10 MiB`（`vr/api` 现有 126 MiB 余量） | 需维护独立 Rust Server Fork 与交叉编译发布链 |
| **加密与鉴权** | 天然 **TLS 1.3 WSS + 既有 Bearer Token + 同账号/白名单鉴权** | 需自行重做整套用户/设备鉴权体系 |
| **穿透企业网** | 复用已验证畅通的 `9443/tcp` HTTPS/WSS，无新增防火墙风险 | 增加私有端口维护成本 |
| **回滚与兼容性** | 纯增量路由，关闭即 100% 退回既有 `hbbs`/`hbbr` | 改动面大、回归风险高 |

### 5.2 Nginx 与 FastAPI 接入规范

- **`deploy/nginx/nginx.conf`**：增量新增 `location = /api/vr/signal`（指向 `http://vr_api`），配置与 `/ws/id` 一致的 WebSocket 参数：`Upgrade` / `Connection`、`proxy_read_timeout 180s`、`proxy_send_timeout 180s`、`proxy_buffering off`、独立限流 zone `vr_signal_limit`（`5r/s burst=20`）及强制覆写 `X-Real-IP`。
- **`deploy/api/requirements.txt`**：确保安装 `websockets`（或 `uvicorn[standard]` 最小子集，确认容器镜像增量 `< 3 MB`、内存增量 `< 10 MiB`）。
- **连接模型**：
  - 每台已登录 VibeRemote 设备维护 **1 条轻量持久 WSS 连接**：`wss://vr.<BASE_DOMAIN>:9443/api/vr/signal`；
  - 鉴权方式：**严禁将 Token 放在 URL Query**（防 Nginx access log 泄露！），改为 HTTP Upgrade Header `Authorization: Bearer <access_token>` + `X-VR-Device-Id: <device_id>`；
  - 心跳：`45s` Ping/Pong，`90s` 无响应主动清理，断线客户端按 `1s → 2s → 5s → 15s → 30s`（加 ±20% jitter）自动重连；
  - 内存防爆：单实例最多允许 `64` 条并发信令连接（个人多设备绰绰有余），单用户最多 `16` 设备连接，单条消息硬上限 **`16 KB`**，禁止服务端持久化/缓存任何历史信令消息。

### 5.3 端到端信令消息契约（JSON over WSS）

所有消息均包含公共信封：
```json
{
  "v": 1,
  "type": "offer | answer | ice | nat_profile | punch_plan | punch_sync | reject | ping | pong",
  "trace_id": "uuid-v4",
  "from_device": "9位设备ID",
  "to_device": "9位设备ID",
  "ts_ms": 1765280000000,
  "payload": {}
}
```

核心消息类型定义：
1. **`nat_profile`（握手初始能力交换）**：
   ```json
   {
     "udp_nat": "eim | edm_seq | edm_rand | udp_blocked | unknown",
     "port_stride": 1,
     "ipv6_ready": true,
     "upnp_mapped": { "ip": "x.x.x.x", "port": 51234 },
     "lan_candidates": ["192.168.1.10:51234", "100.88.1.2:51234"],
     "capabilities": ["webrtc_ice_v1", "kcp_punch_v1", "birthday_v1", "hot_swap_v1"],
     "peer_pub_key_b64": "<Ed25519 32B pubkey>"
   }
   ```
2. **`offer` / `answer`（L3 WebRTC SDP 交换）**：
   - 携带 `WebRTCStream::local_endpoint()`（`webrtc://base64(sdp_json)`）、`session_key`、`ice_policy: "all"`、`connect_ticket`（复用现有 `/api/vr/connect-ticket` 授权凭据，或白名单身份证明）。
3. **`ice`（Trickle ICE 实时转发）**：
   - 携带 `session_key` 与单条 `candidate` JSON 字符串；单会话上限 64 条（超出丢弃最旧）。
4. **`punch_plan` & `punch_sync`（L4 端口预测 / L5 生日攻击协同）**：
   - `punch_plan`：由双方根据 `nat_profile` 确定性协商角色（`easy_side` vs `hard_side`，ID 较大方作为破平手协调者），交换 `easy_endpoint`、`hard_ip`、`strategy: "port_pred" | "birthday"`、`round_id`、`nonce_b64`、`start_after_ms`（补偿两端到服务器的单程 RTT 差值，实现 `±50 ms` 级精准同步起跑！）。
   - `punch_sync`：双端就绪确认信号，确保 `H` 侧 256 Socket 已绑定完成后 `E` 侧才开始喷射。

### 5.4 零信任安全与防滥用模型（P0 红线）

1. **服务端严格权限校验（防越权探测他人公网 IP）**：
   - `vr/api` 仅在满足以下任一条件时才转发 `from_device → to_device` 信令：
     - 两台设备绑定在**同一已登录账号**下；或
     - 消息携带经 `vr/api` 签发的有效一次性 `connect_ticket`。
   - **绝不允许**任意设备向陌生 `device_id` 发送 `offer` 或诱导其暴露本地局域网 IP / 公网 IP（防止 SSRF / 内网拓扑探测）。
2. **信令服务器不可信原则（防 MITM）**：
   - **WebRTC (`L3`)**：严格复用 `WebRTCStream` 的 DTLS 证书指纹与 RustDesk 签名 Ed25519 公钥绑定校验（`secure_connection`）；
   - **KCP-UDP (`L1/L2/L4/L5`)**：
     - 所有打洞探测包（`VR_PUNCH_SYN` / `ACK` / `CONFIRM`）均携带由共享一次性密钥派生的 **16 字节 HMAC-SHA256 截断标签 + 随机 Nonce**，伪造包静默丢弃；
     - 打洞成功移交 `KcpStream` 后，必须走完标准 RustDesk **NaCl `box_` 双向公钥密钥交换 + 设备永久密码 / 免密信任校验**，未通过身份验证绝不放行任何桌面帧或输入事件。
3. **防日志泄密**：服务端与客户端默认不记录 SDP 原文、Token、密码或完整用户公网 IP（仅记录脱敏类型如 `eim`/`edm_rand` 与耗时）。

---

## 6. 高吞吐视频流数据面调优（面向 4:4:4 / 30 Mbps Vibe Coding）

打通 P2P 只是前半场，**在 60–120 ms 跨境 RTT + 0.5–2% 偶发丢包下跑出顺滑 30 Mbps 4:4:4 视频流**才是产品真正拉开差距的后半场：

### 6.1 双数据面传输选型

| 适用层级 | 传输栈 | 核心优势 | 调优重点 |
|---|---|---|---|
| **L3（标准 ICE 打洞）** | **WebRTC DataChannel**（SCTP over DTLS over ICE/UDP） | 复用既有 [webrtc.rs](../../libs/hbb_common/src/webrtc.rs)，全自动 ICE 候选对优选与保活，零子模块改动 | 监控 `PendingQueue` 堆积延迟，联动 `VideoQoS` 码率自适应；确认 UDP 分片上限 ≤ 1200B |
| **L0 / L1 / L2 / L4 / L5**（直连 / IPv6 / UPnP / 预测 / 生日攻击） | **KCP over UDP + NaCl E2EE**（复用既有 `kcp-sys`） | **无 SCTP 队头保守降窗问题**，极低协议开销，在 1% 跨境丢包下吞吐可达 TCP/SCTP 的 2–3 倍 | 严格按 BDP 配置窗口 + 快速重传参数 + 1200B MTU |

### 6.2 KCP-UDP 面向视频流的关键参数公式

针对「30 Mbps 峰值 × 100 ms 跨境 RTT」的带宽延迟积（BDP）：
$$\text{BDP} = \frac{30 \times 10^6 \text{ bps} \times 0.10 \text{ s}}{8} = 375\text{ KB} \approx 320\text{ 个 1200B 分片}$$

据此锁定 `vibe_p2p` KCP 参数基线（经 `2026-12-10` 微软中国 ↔ 北京家宽 `224 ms` 跨境实测校准）：
- **MTU**：`1200 bytes`（严格低于 PPPoE 1492 / IPv6 1280 / WireGuard 1420 / IPSec 1380，彻底避免跨境路径 MTU 黑洞分片丢包）；
- **工作模式**：`ikcp_nodelay(kcp, 1, 10, 2, 1)`（开启 nodelay、10ms 内部刷新周期、2 次乱序触发快速重传、默认 **`nc=1`** 关闭 KCP 内置 Reno 拥塞窗口，仅在用户显式启用 `allow-kcp-cc` 时切回 `nc=0`；实测 `224 ms` 跨境链路下 `nc=0` 遇偶发随机丢包即把 `cwnd` 打回 `1` 并饿死至 `0.4 Mbps` + `3.7s` 队列堆积，因此交由上层 `VideoQoS` 实施应用层码率/帧率自适应）；
- **发送/接收窗口**：`sndwnd = 1024`，`rcvwnd = 1024`（容量 ≈ `1.2 MB`，足以覆盖 `224 ms` 高延迟跨境链路下 `40+ Mbps` 峰值 BDP）；
- **Socket 缓冲区**：向 macOS 申请 `SO_SNDBUF = 4 MB` / `SO_RCVBUF = 4 MB`（失败则优雅降级不报错）；
- **NAT 保活心跳**：每 `15s` 发送 1 个轻量应用层 Keepalive（防止激进家用/企业 NAT 30s 回收 UDP 会话表项）。

### 6.3 跨境 UDP QoS 限速反制（保护性降级）

部分中国运营商家宽在晚高峰会对持续大流量跨境 UDP 实施限速或丢包（UDP QoS Throttling）。因此引入**质量闭环保护**：
- 会话期间持续采样 5s 滑动窗口的 `rtt_p95`、`packet_loss_pct`、`effective_bitrate`；
- 若通过 P2P 传输时连续 `15s` 出现 **丢包率 > 8%** 或 **有效吞吐持续低于 1.5 Mbps 且帧延迟 > 200 ms**，系统自动在 HUD 提示「当前直连 UDP 线路波动较大，可一键切换中继」；若用户配置了高带宽备选中继，支持一键切换或自动降级，**绝不死磕一条劣化链路**。

---

## 7. 产品交互与可观测性（Flutter `VibeGlass` UI 契约）

严格遵循「**零新增 FRB 导出**」，通过既有 `update_quality_status`（扩展增量 JSON 字段）与 `mainSetCommon` / `push_global_event` 驱动 UI：

### 7.1 `VibeNetworkHud` 精细通道徽标升级

扩展 [vibe_network_hud.dart](../../flutter/lib/desktop/widgets/vibe_network_hud.dart) 与 [resolveTransportLabel](../../flutter/lib/common/vibe_quality.dart)：

| 通道模式 | HUD 徽标文案 | 视觉色 | 说明 |
|---|---|---|---|
| L0 局域网 / 虚拟组网 | `P2P · LAN` | 翡翠绿（`mint`） | 同网段或 Tailscale/VPN 虚拟直连 |
| L1 公网 IPv6 | `P2P · IPv6` | 翡翠绿（`mint`） | 双栈 IPv6 直连 |
| L2 路由器映射 | `P2P · UPnP` | 翡翠绿（`mint`） | PCP/NAT-PMP/UPnP 映射直连 |
| L3 WebRTC ICE | `P2P · WebRTC` | 翡翠绿（`mint`） | WebRTC ICE 直连 |
| L4/L5 端口预测/生日攻击 | `P2P · UDP` | 翡翠绿（`mint`） | 穿透单侧对称 NAT 的 KCP-UDP 直连 |
| Stage 2 正在后台升级 | `Relay · 升级中`（微脉动点） | 琥珀黄 + 品牌蓝微光 | 不打扰操作，提示正在后台尝试直连 |
| L6 常规中继 | `Relay` / `WSS` | 琥珀黄（`amber`） | 中继保底模式 |

### 7.2 「链路与打洞诊断」弹出卡片（点击 HUD 胶囊展开）

点击远控顶部 `VibeNetworkHud` 胶囊即可轻弹 `VibeGlass` 玻璃卡片，展示：
1. **当前通道拓扑**：`本机 [UDP Cone (EIM)] ══ P2P · WebRTC (74 ms) ══► 远端 [UDP Cone / UPnP]`；
2. **打洞尝试轨迹**（一目了然为何走直连或中继）：例如 `L0 LAN(跳过) → L1 IPv6(未就绪) → L3 WebRTC ICE(成功 · 640 ms)`，或失败原因如 `双端随机对称 NAT 且无公网 IPv6/UPnP · 已启用中继保底`；
3. **实时传输遥测**：实时码率、RTT、帧延迟、丢包率、会话累计流量、当前编码器；
4. **快捷操作**：
   - **「重新尝试 P2P 直连」按钮**（当前处于 Relay 时显示，手动触发一次即时 Stage 2 探测）；
   - **「强制中继模式」临时切换开关**（遇到运营商 UDP 限速时一键规避）；
   - **「复制脱敏诊断报告」按钮**（自动隐藏 IP 末段与敏感凭据，便于研发定位问题）。

---

## 8. 代码模块划分、最小侵入边界与隔离核验

### 8.1 Rust 核心模块规划（严格隔离于 `src/vibe_p2p/`）

| 文件路径 | 职责说明 | 侵入度 |
|---|---|---|
| `src/vibe_p2p/mod.rs` | 模块入口、状态机调度、`P2pConfig` 与诊断快照序列化 | 全新模块 |
| `src/vibe_p2p/nat_probe.rs` | RFC 5389/5780 多 STUN UDP NAT 独立探测（`EIM`/`EDM_SEQ`/`EDM_RAND` + 步长 Δ + 缓存 + 失效刷新） | 全新模块 |
| `src/vibe_p2p/upnp.rs` | 轻量 `PCP → NAT-PMP → UPnP-IGD` 异步映射 + STUN 公网一致性校验 + 租约续期与 `Drop` 释放 | 全新模块 |
| `src/vibe_p2p/signaling.rs` | `wss://vr.<BASE_DOMAIN>:9443/api/vr/signal` 长连客户端、重连退避、鉴权 Header、消息路由 | 全新模块 |
| `src/vibe_p2p/punch.rs` | `L0–L5` 打洞执行器（LAN/VPN 候选、IPv6、WebRTC Trickle ICE 桥接、L4 端口预测、L5 生日攻击 + HMAC + KCP 封装） | 全新模块 |
| `src/vibe_p2p/upgrade.rs` | Stage 2 后台 `P2pUpgrader`、质量门禁、Make-Before-Break 热切协调与网络变更监听 | 全新模块 |
| `src/vibe_config.rs` | 注入中外双区 `OPTION_ICE_SERVERS` 与 `VR_P2P_SIGNAL_ENABLED` 默认开关 | 薄改动（~20 行） |
| `src/client.rs` & `src/rendezvous_mediator.rs` | 接入 `vibe_p2p` Stage 1/2 竞速钩子（Feature Flag 关闭时 100% 运行原路径） | 薄钩子（~40 行） |
| `src/server/connection.rs` & `src/client/io_loop.rs` | Phase P2 接入 `SwappableTransport`（仅封装底层 Stream 读写，不动上层业务） | 局部封装（Phase P2） |

> **依赖克制**：`Cargo.toml` 已内置 `hbb_common(webrtc)`、`stunclient`、`kcp-sys`、`reqwest`、`tokio`、`sha2`、`uuid`；仅在 `upnp.rs` 中评估手写极简 RFC 5351/6887（~150 行纯 UDP 字节解析，零新 crate！）或极小无传染依赖，严控依赖膨胀。

### 8.2 服务端 `deploy/` 增量变更与隔离红线核验

| 文件 | 变更内容 | 红线核验 |
|---|---|---|
| `deploy/api/app/signal.py`（新增） | `/api/vr/signal` WebSocket 路由、连接表（上限 64）、鉴权、同账号/Ticket 权限守卫、16 KB 报文限额 | ✅ 仅改 `vr/api`，内存增量 `< 10 MiB`（`vr` 总上限仍 ≤ 576 MB） |
| `deploy/api/app/main.py` | 挂载 `signal` 路由 + `/ready` 暴露活跃信令数 | ✅ 零 RDS 变更、零 DB Schema 破坏 |
| `deploy/nginx/nginx.conf` | 增量新增 `location = /api/vr/signal`（9443 TLS 1.3 WSS + 180s 超时 + 独立限流） | ✅ 严守仅监听 `9443`，不碰 `80/443/8443` |
| `deploy/docker-compose.yml` | **零改动**（容器数、端口、网桥、内存限额全部不变） | ✅ 100% 通过 `isolation-guard.sh` |

### 8.3 向后兼容矩阵

| 控制端 \ 被控端 | VibeRemote 旧版（无 `vibe_p2p`） | VibeRemote 新版（含 `vibe_p2p`） |
|---|---|---|
| **VibeRemote 旧版** | 既有 `hbbs` + `hbbr`（无任何变化） | 既有 `hbbs` + `hbbr`（完全兼容） |
| **VibeRemote 新版** | 信令 `to_device` 离线 → `0 ms` 即刻无缝回退既有 `hbbs` + `hbbr` | 全量激活 `L0–L5` 打洞引擎 + Stage 2 无感升级 |

---

## 9. 分阶段研发路线图与量化验收门禁

遵循小步快跑、每阶段可独立实机验证的原则，拆分为 **3 个独立可交付里程碑**：

### Phase P1 · 核心 P2P 破冰（目标：微软中国 ↔ 北京家宽立刻跑通 P2P！）
- **范围**：
  1. 服务端落地 `vr/api` WSS `/api/vr/signal` + Nginx 路由 + 单测（鉴权、越权拦截、报文限额、断线清理）；
  2. 客户端落地 `nat_probe.rs`（UDP NAT 独立分类 + 步长探测）、`upnp.rs`（PCP/NAT-PMP + STUN 核验）、`signaling.rs`；
  3. 打通 **`L0 (LAN/VPN)` + `L1 (IPv6)` + `L2 (UPnP)` + `L3 (WebRTC Full Trickle ICE + 中外双区 STUN)`** 与 Stage 1 自适应竞速窗口；
  4. 新增 `VibeNetworkHud` 细分通道标签（`P2P · LAN` / `P2P · IPv6` / `P2P · UPnP` / `P2P · WebRTC` / `Relay`）。
- **验收标准**：
  - `deploy/api` pytest 全绿 + `isolation-guard.sh` & `--dry-run` 全绿 + `vr/api` 容器压测内存 `< 55 MiB / 160 MiB`；
  - `cargo test --lib` 全绿（含 NAT 分类、信令协议、STUN 解析、越权拒绝单测）；
  - **真机实测**：微软中国 Mac ↔ 北京家里 Mac（家宽为 Cone / 开启 UPnP / 有 IPv6 任一条件）**首次连接即直出 `P2P` 绿标，4:4:4 30 Mbps 滚屏流畅，阿里云杭州 ECS 中继流量 = `0 B`**。

### Phase P2 · Fake-IP STUN 绕过 + 硬核单侧对称 NAT 攻坚 + 后台无感升级 + KCP 高吞吐调优
- **范围**：
  1. **企业 ZTNA Fake-IP STUN 绕过（`2026-12-10` 微软中国实测前置必改）**：
     - `nat_probe.rs` 过滤解析落入 `6.6.0.0/16` / `198.18.0.0/15` 等 Fake-IP 段的 STUN 结果，优先使用内置纯数字公网 STUN IP（或 DoH 兜底解析）直走物理口 `en0`，同时在 `vibe_config.rs` 的 `OPTION_ICE_SERVERS` 中补充直连数字公网 STUN 节点，确保 `nat_probe` 与 WebRTC ICE 均不被企业 ZTNA `utun` 劫持；
     - 在 `LocalNatProfile` 中记录所有观测到的外网出口 IP 集合（`external_ipv4s`），以适配企业多出口 NAT 池（`<CORP_EGRESS_IP_A>` / `<CORP_EGRESS_IP_B>`）场景下的 `L5` 生日攻击喷射目标校验。
  2. 落地 `punch.rs` 中 **`L4` 端口预测** 与 **`L5` 生日攻击**（`N=256 × M=1024`，HMAC 校验，瞬时 FD 回收，`KcpStream` + NaCl E2EE 移交；当 Hard 侧检测到多出口 IP 时，验证对同一目标公网 IP 的 256 路出站是否绑定至同一或极少出口 IP，并按需把主要出口 IP 纳入 `punch_plan`）；
  3. 落地 `upgrade.rs`（Stage 2 后台升级 + 3 包质量门禁 + `SwappableTransport` Make-Before-Break 无感热切 + macOS 网络变更自动重探）；
  4. 落地第 6.2 节 KCP 1200B MTU / 512 窗口 / BDP 调优与 15s NAT Keepalive。
- **验收标准**：
  - `nat_probe` 单测验证 Fake-IP（`6.6.0.0/16`、`198.18.0.0/15`）DNS 劫持过滤与纯数字 STUN IP 直出回退；
  - 搭建本地双 NAT 仿真单测（Mock `EIM ↔ EDM_SEQ` 与 `EIM ↔ EDM_RAND`）：端口预测成功率 `≥ 90%`，生日攻击在 `R=64511` 仿真下成功率 `≥ 95%` 且结束后泄漏 Socket = `0`；
  - **真机实测**：微软中国公司网 Mac（实测 `EDM_RAND` + `6.6.0.0/16` Fake-IP）↔ 北京家宽 Mac（`EIM` Cone）或手机 5G 热点，实测由 Stage 1 先秒开 `Relay` 后经 Stage 2 触发 `L4/L5` 后台无感热切至 **`P2P · UDP`**，窗口不闪断、权限/HiDPI 不丢失，阿里云中继流量降为 `0 B`；
  - 吞吐实测：跨境 P2P 通道下 KCP/WebRTC 持续推流稳定突破 `20–30 Mbps`。

### Phase P3 · 诊断可观测性、防限速闭环与可选高带宽中继扩展
- **范围**：
  1. Flutter 侧落地点击 HUD 胶囊展开的「**链路与打洞诊断卡片**」（NAT 画像、打洞轨迹、手动重试 P2P、临时强制中继开关、一键脱敏复制诊断）；
  2. 落地跨境 UDP QoS 劣化检测提示与保护性切换逻辑；
  3. 预留可选高带宽备选中继节点配置入口（应对极少数「双端随机对称 + 无 IPv6/UPnP」或运营商强封 UDP 场景）。
- **验收标准**：
  - `flutter analyze` 0 errors/warnings + 新增 Widget/Unit 测试全绿；
  - 人工在双 Mac + 5G 热点场景下走查 Light/Dark 双主题诊断卡片、脱敏复制内容（确认 0 真实完整 IP/Token/密钥泄露）与手动切换响应。

### Phase P1–P3 后真机跨国实测结论与低延迟演进衔接（`2026-12-10` · V1.2 新增）
- **打洞能力验收通过**：在微软中国公司网 Mac（`EDM_RAND` + 多出口池）↔ 国内家庭宽带 5K Retina Mac（`EIM` Cone）晚高峰真机联调中，Stage 2 成功在 `2697 ms` 命中 **`L5` 生日攻击** 并完成 Make-Before-Break 无感热切至 `P2P/UDP`（RTT 由杭州中继 `876 ms` 降至 `160–165 ms`，中继流量归零）。
- **暴露出的下一阶段延迟与流畅度瓶颈**（与同机运行的 UU 远程对照实测）：
  1. **单流可靠有序 KCP 无 FEC**：晚高峰公网跨境直连存在 `3.1%–5.2%` 丢包，单流 KCP 触发频繁 1×RTT 重传与视频/输入队头阻塞；
  2. **公网 P2P vs 优质海外专线中继权衡**：本机直出东京 `56 ms`、连日本边界节点仅 `86–88 ms` 且 `0%` 丢包（本机 IPv6 绕微软新加坡去国内 `279 ms`，双端均未启用 IPv6）；在跨国公网丢包严重时，纯 P2P 未必优于优质海外中继，且当前 `8%` 丢包告警阈值对 `3–5%` 持续劣化存在盲区；
  3. **macOS 本地渲染与 5K 采集管线开销**：macOS 单屏默认 `use_texture_render = false` 导致 5K 画面每帧 59 MB CPU 软拷与 `decodeImageFromPixels` 排队丢帧，同时被控端 5K 全物理像素采集放大了 CPU 拷贝与单帧 UDP 分片数。
- **后续专项承接**：上述传输抗丢包、智能选路与 macOS 渲染/采集低延迟演进统一收口至独立规格与执行大纲 **[low-latency-spec.md](./low-latency-spec.md)** · **[low-latency-outline.md](./low-latency-outline.md)**（Roadmap **Phase 1I：`S1`–`S5`**），保持本 Spec 聚焦 P2P 穿透底座边界清晰。

