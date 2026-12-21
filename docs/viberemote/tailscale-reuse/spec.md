# VibeRemote · Tailscale 既有打洞复用与零服务端直连工程规格书（Production Spec · V1.0）

- **文档状态**：`V1.0 · 正式定稿（基于 research.md D1–D6 锁定跨层契约与安全边界）`
- **建议路线图阶段**：`Phase 1N`（Task `T0` Figma 先行敲定 → `T1`–`T5` 研发与防劣化验收）
- **前置依赖**：`Phase 1H`（`src/vibe_p2p/` `L0–L6` 与 Stage 2 `VRP2` Make-Before-Break 热切引擎）、`Phase 1I`（`VRI1`/`VRV1`/`VRF1` 低延迟数据面）
- **目标平台**：macOS 12.3+（Phase 1N 完整交付）；协议兼容未来 iOS / iPadOS（Phase 2）
- **关联文档**：[research.md](./research.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [../p2p-traversal-spec.md](../p2p-traversal-spec.md) · [../anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [../../../AGENTS.md](../../../AGENTS.md)

---

## 1. 产品与工程目标（First-Principles SLO）

当 VibeRemote 检测到本机与目标设备均运行在用户自建的 **Tailscale / Headscale** 虚拟组网中且已打通（或可唤醒打通）直连隧道时，**自动、安全、零感知地复用 Tailscale 既有打洞路径**，实现数据面与控制面双零我方服务器消耗：

| 指标维度 | 目标值（SLO） | 衡量口径 |
| :--- | :--- | :--- |
| **我方服务器流量消耗** | **数据面 = `0 B`，命中缓存时信令面 = `0 B`** | 不经阿里云 `hbbr`、`hbbs` 与 `vr/api` |
| **Tailscale 热洞建连首帧（TTFF）** | **P50 `< 200 ms`，P95 `< 500 ms`** | 目标对端 `CurAddr != ""` 且本地有公钥钉扎缓存 |
| **冷洞 `disco` 唤醒判别耗时** | **`<= 1,200 ms` 硬上限** | 超时立即回落原生 `L1–L5` 竞速，绝不卡死首帧 |
| **DERP 防误杀 / 防反噬率** | **100% 精准区分 `Direct` vs `PeerRelay` vs `DERP`** | `auto` 模式下绝不允许海外高延迟 DERP 抢赢原生直连 |
| **安全与暴露面** | **物理网卡 `en0` 零监听端口 + 强制 `Ed25519` 公钥钉扎 + 完整 NaCl E2EE** | 严禁 `0.0.0.0` 暴露；严禁无确认静默降级明文 |
| **全协议栈性能与防劣化** | **保留 `KCP (mtu=1160) + VRI1 + VRV1 + VRF1` 完整低延迟栈** | `run-anti-regression-bench.sh --l1 --compare <baseline>` 必须返回 **`exit 0`** |
| **对现有架构与阿里云零侵入** | **`0` `deploy/` 改动、`0` `libs/hbb_common` 改动、`0` 新增 FRB、`0` 新 crate** | 与 `YangLao` / `SunnyNest(CIT)` 及未装 Tailscale 用户路径 100% 隔离 |

---

## 2. 工程硬红线与明确非目标（Non-Goals）

### 2.1 六条不可突破红线（P0）
1. **零改动 `deploy/` 与阿里云三项目零侵入**：纯客户端专项，严禁触碰 `/opt/yanglao`、`/opt/cit`、`deploy/**` 或任何线上配置/容器。
2. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出**：
   - 严禁修改 `libs/hbb_common`；严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；
   - Rust ↔ Flutter 状态同步与配置读写全部复用既有 `main_get_common` / `main_set_common`、`update_quality_status`、`push_global_event` 与 `P2pDiagnosticSnapshot`。
3. **最小网络暴露面（仅绑定 Tailscale `utun` IP）**：
   - `VRTS` 监听 Socket **严禁绑定 `0.0.0.0` 或 `[::]`**；必须严格按检测到的本机 Tailscale `utun` IPv4（`100.64.0.0/10`）与 IPv6（`fd7a:115c:a1e0::/48`）逐一绑定；
   - 响应 `stop-service = Y` 与 `is_outgoing_only()`：关闭「允许本设备被控」后 `< 200 ms` 内关闭全部 `VRTS` 监听 Socket。
4. **零信任加密不降级（Fail-Closed）**：
   - 严禁因底层已走 WireGuard 而跳过或降级 RustDesk NaCl E2EE；
   - 自动复用路径必须持有本地已验证的 `peer_sign_pk`（来源于 `hbbs` 验签会话缓存或用户显式 TOFU 确认）；校验失败立刻阻断，绝不静默放行。
5. **公开 Fork 零敏感信息 & 严格日志脱敏**：
   - 源码、测试、文档、日志中严禁出现真实公网 IP、真实 Tailnet 域名、真实节点私钥或 `sameuserproof` 认证令牌；
   - 内存中的 `sameuserproof` 仅瞬时用于读取本地回环 `/localapi/v0/status` 与 `/localapi/v0/ping`，**绝不持久化、绝不打印至日志或诊断快照**；诊断快照中的 Tailscale IP 仅展示脱敏形式（如 `100.64.*.*`）或经用户显式勾选后本地查看。
6. **未安装 Tailscale 用户 0 开销、0 回归**：
   - 启动时若无 `utun*`（`100.64/10` / `fd7a:115c:a1e0::/48`）且无 `/Library/Tailscale/ipnport` / `tailscaled.socket`，探测器立即短路返回 `NotInstalled`（0 子进程、0 定时器空转、原有连接路径零分支开销）。

### 2.2 明确非目标（V1 Non-Goals）
- ❌ 不在 VibeRemote 内嵌 `tsnet` / 自建 WireGuard VPN 节点（不与用户已安装的 Tailscale 抢网卡、不申请系统 VPN Network Extension 权限）。
- ❌ 不修改用户 Tailscale 配置（不调用任何写接口，如 `tailscale up/set/down`；对 LocalAPI **严格只读** + 仅允许发探测性 `ping`）。
- ❌ 不支持 Windows / Linux / Android 适配（严守 Apple-only 定位）。
- ❌ 不在 V1 强制引入自定义 Tailscale OAuth/API Key 云端拉取（完全依靠本机 LocalAPI 与本地缓存，零额外账号配置）。

---

## 3. 总体架构与连接状态机

### 3.1 端到端拓扑图

```text
┌───────────────────────────────────────────┐          ┌───────────────────────────────────────────┐
│ 控制端 Mac（已运行 Tailscale）              │          │ 被控端 Mac（已运行 Tailscale）              │
│                                           │          │                                           │
│  src/vibe_p2p/tailscale/                  │          │  src/vibe_p2p/tailscale/                  │
│   ├── probe.rs   (LocalAPI/CLI 只读探测)   │          │   ├── probe.rs   (LocalAPI + 反向判洞)     │
│   ├── cache.rs   (PK 钉扎 + TS IP 缓存)    │          │   ├── listener.rs(仅 bind utun IP:21120)  │
│   └── direct.rs  (VRTS1 零服务端直连引擎)  │          │   └── direct.rs  (VRTS1 接管 -> KCP)       │
└─────────────────────┬─────────────────────┘          └─────────────────────▲─────────────────────┘
                      │                                                      │
                      │   ① 命中本地缓存 & Tailscale Direct (CurAddr != "")   │
                      │      直接向 <peer_ts_ip>:21120 发 VRTS1_HELLO         │
                      │      (0 请求我方 vr/api、0 请求 hbbs、0 流量 hbbr!)   │
                      ▼                                                      │
              ┌──────────────────────────────────────────────────────────────────┐
              │  用户既有 Tailscale utun* (WireGuard Direct UDP 洞 · MTU 1280)   │
              │  内承载：VibeRemote KCP (mtu=1160) + VRI1 + VRV1 + VRF1 + NaCl   │
              └──────────────────────────────────────────────────────────────────┘
                      │
                      │   ② 若 Tailscale 未热洞 / 仅 DERP / 物理同局域网：
                      │      按策略矩阵与既有 L0-TB / L0-LAN / L1–L5 / L6 协同
                      ▼
              [既有 src/vibe_p2p/ Stage 1 竞速 & Stage 2 VRP2 无感热切]
```

### 3.2 三档用户策略模式（`VibeTailscalePolicy`）

| 策略键值 | UI 文案（中 / 英） | 行为精确定义 | 适用人群 |
| :--- | :--- | :--- | :--- |
| **`auto`（默认）** | 智能复用（推荐） / Smart Reuse (Recommended) | 同物理局域网优先 `L0-TB`/`L0-LAN`；跨网时，若 Tailscale 已 `Direct`（或唤醒后 `Direct` / 低延迟 `<100ms` `PeerRelay`），**直接零服务端复用**；若 Tailscale 落入 `DERP`，不抢跑原生 `L1–L5`，仅在原生全部不可达时与我方 `hbbr` 比 RTT 择优（`DERP RTT <= hbbr RTT + 20ms` 优先走 Tailscale 省中继） | 绝大多数装了 Tailscale 的用户（画质与延迟最优，绝不被海外 DERP 反噬） |
| **`strict_tailscale`** | 严格走 Tailscale（不走我方服务器） / Strict Tailscale (No VibeRemote Server) | 只要本机与对端均在 Tailnet 在线，**完全跳过我方 `vr/api`、`hbbs` 与 `hbbr`**，优先 `Direct` → `PeerRelay` → `DERP` 均经 Tailscale 通道直连（若 Tailscale 不可达则明确报错提示，不静默回退我方服务器） | 重度 Tailscale / 自建国内 DERP 用户、极端隐私洁癖或我方服务器不可达环境 |
| **`direct_only`** | 仅 Direct 直连时复用 / Direct Hole Only | 严格仅在 `CurAddr != ""`（真 UDP 直连）时零服务端复用；处于 `DERP` 时完全忽略 Tailscale，交由 VibeRemote 原生穿透与中继处理 | 同时用免费海外 DERP 与高速自建中继的极客用户 |
| **`off`** | 关闭 Tailscale 复用 / Disabled | 完全跳过 Tailscale 探测与 `100.64.0.0/10` 候选收集（同时修正现网 `L0` 误扫 `100.64/10` 的行为） | 仅把 Tailscale 当办公内网出口、不希望远程桌面流量走 `utun` 的用户 |

### 3.3 全链路优先级与 Stage 1 / Stage 2 协同规则

1. **连接起手排序（`Client::_start` 薄钩子，在 `race_vibe_p2p_with_legacy` 之前与并发期间协同）**：
   - **Step A · 本地快速判定（`< 3 ms`）**：
     - 读取 `VibeTailscalePolicy`；若为 `off`，直接走既有路径（且 `L0` 过滤掉 Tailscale `utun` IP）；
     - 查 `TailscalePeerCache` 是否存在目标 `peer_id` 的 `(pinned_pk, tailscale_ips, direct_port)`，并结合本机 `TailscaleStatusCache`（TTL 20s）：
       - **分支 1（同物理子网检测）**：若本机存在活跃雷雳 `bridge0` 或历史同物理子网 LAN 命中记录，**不阻塞 `L0-TB`/`L0-LAN`**（物理局域网 `< 3 ms` 仍稳赢）；
       - **分支 2（热洞直达：`Online == true && !CurAddr.is_empty()`）**：跨网场景下，**立即优先发起 `VRTS1` 零服务端直连（`600 ms` 优先窗口）**：
         - **若 `<= 600 ms` 内握手+公钥验签成功 → 直接返回 `Stream`（标注 `"P2P/TS"`）！根本不启动 `vr/api` WSS 与 `hbbs` 协程——实现 100% 零我方服务器请求！**
         - 若 `600 ms` 超时或失败（如对端防火墙阻断或未启用监听）→ 非 `strict_tailscale` 模式下无缝启动既有 Stage 1 路径（零用户感知回退）。
       - **分支 3（冷洞唤醒：`Online == true && CurAddr.is_empty()`）**：
         - 在 `strict_tailscale` 下：发起有界 `disco` 唤醒（`<= 1.2s`）并直接通过 `VRTS1` 建连（`Direct` 标 `"P2P/TS"`，`PeerRelay` 标 `"P2P/TS-Relay"`，`DERP` 标 `"TS/DERP"`）；
         - 在 `auto` / `direct_only` 下：**并发启动** `disco` 唤醒探洞与既有 Stage 1（`L0-LAN`/`L1`/`L2`/`L3`），若 `1.2s` 内 `disco` 升级出 `Direct` 且 `VRTS1` 胜出，立即采纳 `"P2P/TS"` 并取消在途的中继请求；若仍为 `DERP`，立即放弃抢跑让原生直连胜出！
2. **Stage 2 后台无感热切（复用既有 `VRP2` 3-way `Prepare → ACK → Commit`）**：
   - **升级方向（`hbbr` → `P2P/TS`）**：当会话最初落入我方 `hbbr` 中继，后台每 15s 轻量复查 Tailscale 状态（或收到 `SCDynamicStore` 切网信号）；若检测到对端 `CurAddr` 由空升级为非空（Tailscale 后台打洞成功），立刻通过 `VRTS1` 建立候选加密 `KcpStream`，通过 `VRP2` 3 包 0 丢包质量门禁后执行 **Make-Before-Break 无感热切**（冻帧 `< 300 ms`，流量计费立即归零）！
   - **降级保护方向（`P2P/TS` 退化为海外 `DERP`）**：当运行在 `"P2P/TS"` 的会话被 `qos.rs` 检测到持续劣化且复查 Tailscale `CurAddr` 已清空（退化为 `DERP`）：
     - `auto` / `direct_only`：HUD 实时切换为 `Tailscale · DERP`（琥珀黄），并触发一轮后台评估（尝试原生 `L1–L5` 或仅提示用户）；
     - `strict_tailscale`：保持连接不切我方服务器，HUD 清晰提示 `Tailscale · DERP` 与区域码（如 `DERP · hkg`）。

---

## 4. 锁定跨层契约与核心协议设计（Just-In-Time Contract Freeze）

### 4.1 配置键与本地缓存（`libs/base/src/config/keys.rs`）

统一落 `LocalConfig`（不入 `OVERWRITE_*`，用户可自由修改，旧版自动忽略）：

```rust
// Tailscale 复用策略配置 JSON（policy / enabled / direct_port / prefer_ipv6 / allow_peer_relay）
pub const OPTION_VIBE_TAILSCALE_CONFIG_JSON: &str = "vibe-tailscale-config-json";
// 本地已验签设备 Tailscale 寻址与 Ed25519 公钥钉扎缓存 JSON（权限 0600，绝不打印日志）
pub const OPTION_VIBE_TAILSCALE_PEERS_JSON: &str = "vibe-tailscale-peers-json";
```

`VibeTailscaleConfig` 结构定义：
```rust
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct VibeTailscaleConfig {
    /// "auto" | "strict_tailscale" | "direct_only" | "off"
    pub policy: String,
    /// 被控端在 Tailscale utun IP 上监听的固定 UDP 端口（默认 21120，范围 1024..=65535）
    pub listen_port: u16,
    /// 是否允许将 Tailscale PeerRelay（自建中转，<100ms）视作近似 Direct 复用（默认 true）
    pub allow_peer_relay: bool,
    /// 是否在直连失败后允许通过 Tailscale IPv6 (fd7a:115c:a1e0::/48) 尝试（默认 true）
    pub prefer_ipv6_fallback: bool,
    /// 是否启用同 Tailnet 设备发现（工作台展示「同 Tailnet 可直连」徽标，默认 true）
    pub enable_tailnet_discovery: bool,
}
```

### 4.2 macOS Tailscale 三层只读探测器（`src/vibe_p2p/tailscale/probe.rs`）

1. **Tier 1A · Standalone System Extension（0 子进程，首选）**：
   - 读取 `/Library/Tailscale/ipnport` → 解析 `u16` 端口（校验 `1024..=65535`）；
   - 读取 `/Library/Tailscale/sameuserproof-<port>` → 去除换行获得认证密码（长度上限 `256 B`，仅驻内存不落日志）；
   - 使用已有 `tokio::net::TcpStream` 直连 `127.0.0.1:<port>`，发送标准 HTTP/1.1 请求（复用标准库/已有依赖，**0 新 crate**）：
     - `GET /localapi/v0/status HTTP/1.1`
     - `Host: local-tailscaled.sock`
     - `Authorization: Basic <base64(":<token>")>`
   - 单次请求硬超时 `400 ms`，响应体硬上限 `512 KiB`（防超大 Tailnet OOM）。
2. **Tier 1B · 开源 `tailscaled` Unix Domain Socket（0 子进程）**：
   - 依次探测 `/var/run/tailscaled.socket`、`/var/run/tailscale/tailscaled.sock`；
   - 通过 `tokio::net::UnixStream` 发送 `GET /localapi/v0/status`（`Host: local-tailscaled.sock`），超时 `400 ms`，上限 `512 KiB`。
3. **Tier 2 · Mac App Store 沙盒版 CLI 回退（有界异步）**：
   - 仅当 Tier 1A & 1B 均不可用、且本机存在活跃 `utun*`（`100.64.0.0/10` 或 `fd7a:115c:a1e0::/48`）时，在单飞后台线程调用：
     - 候选路径白名单（绝不盲目信任任意 `$PATH` 劫持）：
       1. `/Applications/Tailscale.app/Contents/MacOS/Tailscale`
       2. `/opt/homebrew/bin/tailscale`
       3. `/usr/local/bin/tailscale`
     - 执行 `["status", "--json"]`，`1,500 ms` 强制超时 + `kill` + `wait` 防僵尸进程；
     - 缓存结果 `TTL = 20s`（收到 `SCDynamicStore` 切网通知时失效重探）。
4. **Tier 3 · 纯网卡特征回退（兼顾未来 iOS 沙盒）**：
   - 若 Tier 1 & Tier 2 均不可用但存在活跃 `utun*` 持有 `100.64.0.0/10` 或 `fd7a:115c:a1e0::/48`，标记 `LocalTailscaleMode::InterfaceOnly`，仅对已缓存且通过主动 RTT 门禁的对端启用复用（并在收到被控端反向告知的 `path_kind` 后更新真实 Direct/DERP 状态）。

5. **冷洞主动 `disco` 唤醒**：
   - Tier 1 可用时：`POST /localapi/v0/ping?ip=<ip>&type=disco`（最多 2 次，总预算 `<= 1,200 ms`），解析 JSON 响应字段 `Endpoint`（非空 = Direct）、`DERPRegionCode`、`PeerRelay`、`LatencySeconds`；
   - Tier 2 可用时：直接随 `VRTS1_HELLO` UDP 发包触发 Tailscale 内核 `disco` 升级，间隔 `350 ms` / `800 ms` 复查一次状态（避免额外拉起 `tailscale ping` 子进程带来的延迟）。

### 4.3 `VRTS1` 零服务端 UDP 握手与会话移交协议（`src/vibe_p2p/tailscale/direct.rs`）

为彻底绕开我方 `vr/api` 和 `hbbs`、同时保留 `KCP + VRI1 + VRV1 + VRF1` 完整低延迟数据面与防 UDP 放大/防重放安全属性，定义极简 2-RTT 内完成的 `VRTS1` 前导握手：

1. **监听绑定规则（被控端 `listener.rs`）**：
   - 仅绑定本机 Tailscale `utun` IPv4（如 `100.64.0.20:21120`）及可选 Tailscale IPv6（`[fd7a:115c:a1e0::20]:21120`）；
   - 监听 Socket 仅负责接收入站 `VRTS1_HELLO` / `VRTS1_DISCOVER` 并做轻量速率限制（每源 IP `<= 10 req/s`，全局并发在途会话 `<= 16`），**每次合法会话动态分配独立临时 UDP Socket（`bind <local_ts_ip>:0`）承载专属 `KcpStream (VibeP2p, mtu = 1160)`**——互不干扰、天然隔离多连接与 `VRI1`/`VRV1`！
2. **握手报文格式（防放大、零反射、带双向路径自报）**：
   - **`VRTS1_HELLO`（控制端 → `<peer_ts_ip>:21120`，固定 128 B 填充防放大）**：
     - `magic: [u8; 4] = b"VRTS"` | `ver: u8 = 1` | `kind: u8 = 1 (HELLO)`
     - `client_nonce: [u8; 16]`
     - `target_device_id_hash: [u8; 16]`（`SHA-256("vrts-id\0" || target_peer_id)[..16]`，不在明文外层暴露完整设备 ID）
     - `client_caps: u32`（位掩码：`VRI1 | VRV1 | VRF1 | HOT_SWAP`）
     - `padding` 至 128 字节（确保应答长度严格小于请求，数学上杜绝放大攻击）
   - **`VRTS1_ACCEPT`（被控端由新分配的会话端口 `<peer_ts_ip>:<session_port>` 发回，<= 96 B）**：
     - `magic = b"VRTS"` | `ver = 1` | `kind = 2 (ACCEPT)`
     - `echo_client_nonce: [u8; 16]`
     - `server_nonce: [u8; 16]`
     - `session_port: u16`（与 UDP 源端口一致）
     - `host_observed_ts_path: u8`（**被控端通过本机 Tailscale LocalAPI 查出的控制端源 IP 链路态**：`0=unknown, 1=direct, 2=peer_relay, 3=derp`——同时反哺未来 iOS 端！）
     - `derp_region_code: [u8; 4]`（ASCII 区域码如 `b"hkg\0"`，非 DERP 全 0）
     - `server_caps: u32`
   - **`VRTS1_GO`（控制端 → `<peer_ts_ip>:<session_port>`，确认收到并锁定 4-tuple）**：
     - `magic = b"VRTS"` | `ver = 1` | `kind = 3 (GO)` | `echo_server_nonce: [u8; 16]`
3. **立即升级为标准加密 `KcpStream` + 既有鉴权**：
   - `VRTS1_GO` 送达瞬间，双方将该专属 4-tuple UDP Socket 封装为 **`KcpStream::new(..., KcpTuningProfile::VibeP2p)`（Tailscale 路径 `mtu = 1160 B`）**；
   - 被控端直接移交给 `crate::server::create_tcp_connection`（与现有 `vibe_p2p` `L0–L5` 完全同构，自动发送 `SignedId`）；
   - 控制端调用改造后的公钥校验路径：
     - 优先使用本地 `TailscalePeerCache` 钉扎的 `peer_sign_pk` 验签 `SignedId`（验证 `id == peer_id` 与 Ed25519 签名），完成 `PublicKey` 密钥交换、派生 `FastInputKeyMaterial`（解锁 `VRI1` + `VRV1`）、启用 NaCl split-key 加密，随后进入标准 `LoginRequest` 流程！
     - 若为**用户主动点击发现设备 / 手动输 IP 且本地尚无 `peer_sign_pk`**：先完成 `SignedId` 解析提取 `(device_id, candidate_pk)`，向 Flutter 推送 `tailscale_tofu_confirm` 事件弹出一次性安全确认窗（展示设备名、Tailscale IP、SHA-256 指纹短码 `XXXX-XXXX-XXXX-XXXX`），用户点击「信任并连接」后落盘钉扎并继续握手；拒绝则立即断连。
4. **零服务端本地发现探测（`VRTS1_DISCOVER`）**：
   - `kind = 4 (DISCOVER_REQ)` / `kind = 5 (DISCOVER_RSP)`：仅在用户打开工作台或点「扫描同 Tailnet 设备」时按需并发探测本机 Tailscale `Peer` 中 `Online == true` 的节点（上限 64 个，每节点最多 1 包，30s 冷却），应答仅返回最小非敏感元数据：`device_id_masked`（或完整匹配哈希）、`device_name`、`vibe_version`、`pk_fingerprint_8b`、`os = "macos"`、`accepting_incoming: bool`——**绝不泄露密码、Token 或账号邮箱**。

### 4.4 历史会话自动学习 `TailscalePeerCache`（零手动配置闭环）

为让用户“装了 Tailscale 之后完全不用手输任何 IP 就自动复用”：
- **通道 1（既有 `vibe_p2p` `NatProfilePayload` 增量字段）**：在 `src/vibe_p2p/signaling.rs` 的 `NatProfilePayload` 新增可选字段 `tailscale_ips: Vec<String>`、`tailscale_port: Option<u16>`（`#[serde(default, skip_serializing_if = "Vec::is_empty")]`，100% 向后兼容旧端）；
- **通道 2（会话内加密自学习）**：任意一次成功完成 NaCl 验签与 `LoginRequest` 的连接（包括经 `hbbs`/`hbbr` 或 `L0–L5` 建立的首次连接），双方在既有 E2EE 通道内安全缓存对端的 `(peer_id, verified_peer_sign_pk, tailscale_ips, tailscale_port)` 至 `OPTION_VIBE_TAILSCALE_PEERS_JSON`；
- **安全约束**：仅在 `stream.is_secured() == true` 且 `peer_sign_pk` 经 `rs_pk` 或用户 TOFU 验签通过后才允许写入/更新该 `peer_id` 的缓存条目；若发现已有缓存的 `peer_sign_pk` 发生变化（如对端重装系统重置了密钥），**绝不静默覆写**，必须经 `rs_pk` 权威验签或弹窗告警用户确认！

### 4.5 跨层零 FRB 通信契约（Rust ↔ Flutter）

沿用全项目铁律（0 新增 FRB 函数）：
1. **配置与控制（`main_get_common` / `main_set_common`）**：
   - `main_get_common("vibe_tailscale_status")` → 返回脱敏本机 Tailscale 运行快照 JSON：
     ```json
     {
       "installed": true,
       "running": true,
       "backend_state": "Running",
       "detection_tier": "localapi_standalone",
       "self_tailscale_ip_masked": "100.64.*.*",
       "tailnet_name_masked": "tailnet-***",
       "online_peers_count": 4,
       "direct_peers_count": 2,
       "listening_port": 21120,
       "policy": "auto"
     }
     ```
   - `main_set_common("vibe_tailscale_config", <json>)` → 持久化配置、热更新监听与策略；
   - `main_set_common("vibe_tailscale_scan", "")` → 触发一次同 Tailnet 设备扫描（受 10s 防抖保护）；
   - `main_set_common("vibe_tailscale_tofu_decision", {"trace_id": "...", "accept": true})` → 回传用户首次直连 TOFU 决定；
   - `main_set_common("vibe_tailscale_forget_peer", "<peer_id>")` → 清除指定设备的本地公钥钉扎与 Tailscale 缓存。
2. **实时事件与 HUD（既有信道增量扩展）**：
   - `push_global_event("vibe_tailscale_state", <json>)`：通知工作台刷新本机 Tailscale 探测状态与同 Tailnet 发现设备列表；
   - `update_quality_status`：新增传输类型标识：
     - `"P2P/TS"` → HUD 显示翡翠绿 **`P2P · Tailscale`**；
     - `"P2P/TS-Relay"` → HUD 显示青绿 **`Tailscale · PeerRelay`**；
     - `"TS/DERP"` → HUD 显示琥珀黄 **`Tailscale · DERP`**（悬停/诊断抽屉展示 DERP 区域码如 `hkg`）；
   - `P2pDiagnosticSnapshot`（`src/vibe_p2p/diag.rs`）：新增可选字段 `tailscale_detected: bool`、`tailscale_peer_path: Option<String>`（`"direct" | "peer_relay" | "derp" | "offline"`）、`tailscale_derp_region: Option<String>`、`tailscale_zero_server: bool`、`tailscale_policy: String`。

---

## 5. 防劣化跑分与验证门禁（强制）

本特性触及 `src/vibe_p2p/` 连接竞速、`src/kcp_stream.rs`（Tailscale `mtu = 1160` 参数化）与 `src/client.rs` 起手分发，属于性能敏感面，交付前必须满足：

1. **防劣化 `L1` 必过门禁**：
   ```bash
   ./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json
   ```
   必须返回 **`exit 0`（`ALL GATES PASS`）**，确认默认非 Tailscale 路径零回归、KCP/VRV1/VRI1 延迟与吞吐不劣于锁定基线。
2. **Rust 自动化单元测试覆盖**：
   - LocalAPI HTTP 响应解析（`Running`/`Stopped`、`Direct`/`PeerRelay`/`DERP`、超大响应体拦截、非法端口拦截）；
   - 策略仲裁矩阵（`auto` / `strict_tailscale` / `direct_only` / `off` × `TB/LAN/TS-Direct/TS-DERP/Native-L5` 全组合）；
   - `VRTS1` 握手全流程（合法 3-way 握手 → `KcpStream (mtu=1160)` 双向通信、反放大长度校验、限流、错误 `device_id_hash` 拒绝、公钥钉扎不匹配 fail-closed 拦截、`stop-service=Y` 立即停听）；
   - `TailscalePeerCache` 序列化、公钥变更拒绝静默覆写与脱敏输出校验。
3. **双 Mac 真机实测验收清单（不夸大自动化替代）**：
   - **场景 1（热洞零服务器秒连）**：双 Mac 开启 Tailscale 且互 ping 形成 Direct → 在本地 hosts 临时屏蔽我方 `vr.<BASE_DOMAIN>` 或模拟断连我方服务器 → 点击连接，验证 `< 500 ms` 建连成功、HUD 显示 `P2P · Tailscale`、我方 ECS 日志 `0` 请求且 `hbbr` `0 B` 流量；
   - **场景 2（海外 DERP 防反噬）**：人为令 Tailscale 仅走海外 DERP（例如模拟 `CurAddr == ""` 且 DERP RTT 180ms），在 `auto` 模式下确认 VibeRemote 原生 `L1–L5` 正常胜出，不被海外 DERP 抢跑；切换 `strict_tailscale` 后确认强制走 Tailscale 且 HUD 显示 `Tailscale · DERP`；
   - **场景 3（暴露面核验）**：被控端运行 `lsof -iUDP:21120 -nP`，确认仅绑定 `100.64.x.y:21120`（及可选 `fd7a:...`），`0.0.0.0` 与 `en0` 物理 IP 上 **0 监听**；
   - **场景 4（4:4:4 视频流长压）**：经 Tailscale Direct 连续 10 分钟 IDE 编码 + 滚动网页 + `Input Share` / `Desk Sync`，确认 0 分片丢包尖峰、60fps 平稳。

---

## 6. 风险评估与优雅回滚

| 风险项 | 影响 | 缓解与兜底机制 |
| :--- | :--- | :--- |
| Tailscale LocalAPI 升级变更内部路径 | Tier 1 探测失效 | 自动降级至 Tier 2 官方 CLI `status --json` → Tier 3 `utun` 网卡特征，永不崩溃 |
| Tailscale `sameuserproof` 凭据读失败或权限变动 | 无法调 LocalAPI | 捕获 `EACCES`/`ENOENT` 静默降级至 Tier 2/3，绝不弹系统权限请求框 |
| 用户公司网络封禁 UDP 导致 Tailscale 与原生均退化 | `auto` 策略正常回落中继 | 若用户选了 `strict_tailscale` 但 Tailscale 断网，错误提示提供一键「本次临时切回智能模式」按钮，防止锁死 |
| 历史缓存的 Tailscale IP 变化（极少见，设备重建后） | 首次 `VRTS1` 超时 | 仅占 `600 ms` 预算即回落既有路径，并在成功连接后自动刷新最新 Tailscale IP；`strict_tailscale` 下则按 `ts_node_id` 从本机 LocalAPI 实时查最新 IP 重试 |
| 与 `VibeRemote` 原生 `L0` 重复探测 | 浪费资源 | `T1` 将 Tailscale `utun` IP 从通用 `L0-LAN` 剥离并收归 `tailscale` 子模块统一裁决，彻底消除重复与 DERP 抢跑 |
