# VibeRemote · 蜂窝网络与 IPv6/NPTv6 全场景 P2P 穿透根治规格书（Production Spec · V1.0）

> **文档状态**：`V1.0（已基于 2026-12-31 真机蜂窝 ↔ 企业网 NPTv6 现场日志与实网抓包定稿）`  
> **适用范围**：VibeRemote macOS 与 iOS / iPadOS（共享 Rust 核心 `src/vibe_p2p/` + Flutter 诊断层）  
> **关联基线**：[p2p-traversal-spec.md](./p2p-traversal-spec.md) · [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 1. 问题陈述、现场实证与硬不变量

### 1.1 真实现网根因复盘（2026-12-31 iPhone 蜂窝 ↔ 公司网 Mac）

对比同设备 Wi-Fi 成功热切（L5 Birthday `epoch=1`）与切换蜂窝（`pdp_ip0`）后永久滞留 Relay 的实测现场，定位出**四重叠加结构性缺陷**：

1. **IPv4-only NAT 探测不兼容 iOS 蜂窝 IPv6-only + NAT64（RFC 7050）**：
   - 既有 `probe_udp_nat_single_socket()` 硬编码 `0.0.0.0:0` 并向纯数字 IPv4 STUN 发包；在 IPv6-only + NAT64 蜂窝网络上，裸 `AF_INET` socket 向 IPv4 字面量发包无法触发 Darwin NAT64 合成，立即报错返回 `UdpBlocked`；域名兜底也硬过滤 `.filter(|a| a.is_ipv4())`，丢弃了 DNS64 合成地址。
2. **弱网/切网瞬态 0 样本误判 + 300s 负缓存毒化**：
   - 蜂窝切换瞬态或高 RTT（实测 746ms）导致 2000ms 内 0 STUN 响应时，直接落入 `UdpBlocked`；且 `NatProfileCache::effective_ttl()` 仅对 `Unknown && external_ipv4.is_none() && ipv6_addrs.is_empty()` 启用 15s 负缓存，导致 `UdpBlocked`（尤其伴随 `ipv6_addrs` 非空时）被正缓存毒化整整 **300 秒**。
3. **可达性决策将“IPv4 探测失败”等同于“整机禁 UDP”，错误枪毙 IPv6 通道**：
   - `compute_stage1_grace_ms()`、`is_physically_unreachable()` 与 `should_try_stage2_l0_l3()` 在看到 `UdpBlocked` 时无视双端 `has_ipv6 == true`，直接将 Stage 1 偏好窗口压至 `200ms`，并在 Stage 2 永久锁死 `physically_unreachable = true (udp_blocked)`，跳过全部 L0–L5 尝试。
4. **L1 IPv6 缺少公网反射地址发现与双向同时打洞，无法穿透 NPTv6 与有状态 IPv6 防火墙**：
   - 实测企业网 Mac 接口 IPv6（`2404:f801:10:132:...`）出网经网关 **NPTv6 前缀转换** 为多出口公网前缀（`2404:f801:8050:1:...` / `2404:f801:8050:3:...`，且**端口 100% 保持不变**）；但 `discover_public_ipv6()` 仅枚举本地网卡地址，从未做 IPv6 STUN 反射探测，导致广播的 IPv6 地址从公网完全不可达。
   - L1 IPv6 仅为控制端→被控端单向拨打，被控端被动等待，在企业网及 RFC 6092 有状态 IPv6 防火墙下入站 `SYN` 被直接丢弃。
   - 经源码核验，上游 `webrtc-rs 0.13`（`ice/src/agent/agent_gather.rs`）对带方括号 IPv6 字面量 STUN URL 会剥去方括号后再拼接 `format!("{}:{}", host, port)`，导致 `tokio::net::lookup_host` 解析失败；且企业 Fake-IP DNS 剥离了全部域名型 STUN 的 AAAA 记录。因此 **不能指望向 `OPTION_ICE_SERVERS` 追加纯数字 IPv6 STUN 靠 L3 WebRTC 绕过，必须把 L1 升级为原生的双向 IPv6 + IPv6 STUN 一等公民打洞引擎**。

### 1.2 硬不变量（Hard Invariants）

1. **零改动底座与零新增 FRB**：严禁修改 `libs/hbb_common` 子模块，严禁向 `src/flutter_ffi.rs` 新增 FRB 导出，严禁修改 `deploy/api` 服务端（利用既有 `/api/vr/signal` 透传 16 KiB JSON payload）。
2. **100% 协议前后向兼容**：所有新增信令字段（`OfferPayload.ipv6_candidates`、`NatProfilePayload.ipv6_udp_reachable`）均采用 `#[serde(default)]`，新增能力位 `bidir_ipv6_v1`；新旧版本 Mac / iOS 任意交叉互连均能平滑降级，零反序列化失败。
3. **单 Socket 一致性**：L1 IPv6 的 STUN 反射探测、双向 `VRP1` 同时打洞、以及获胜后的 `KcpStream`（含 `VRI1` / `VRV1` / `VRF1`）必须全程复用**同一个已绑定 `[::]:P` UDP6 Socket**，严禁探测后另开新端口。
4. **安全鉴权零妥协**：双向 IPv6 接受跨前缀（NPTv6）源地址学习的前提是数据包必须通过 `VRP1` HMAC-SHA256 校验（绑定当前会话 256-bit `punch_secret` 与 `trace_id`），且建连后仍严格执行 Ed25519 身份绑定与 NaCl E2EE。
5. **零敏感信息泄露**：脱敏诊断报告与默认日志严禁输出完整公网 IPv4 / IPv6 地址，仅暴露脱敏状态标记与掩码摘要。
6. **防劣化红线**：不劣化既有 LAN/Wi-Fi L0–L5 建连耗时（TTFF）与吞吐/延迟门禁；Stage 1 L1 IPv6 STUN 探测与 WebRTC 初始化/WSS 建连并发执行，不增加关键路径串行阻塞。

---

## 2. 架构设计与协议契约

### 2.1 正交双栈 NAT 画像模型（`src/vibe_p2p/nat_probe.rs`）

将原本耦合为单一 IPv4 `udp_nat` 的画像拆分为**正交的 IPv4（含 NAT64）与 IPv6 UDP 画像**，在 `probe_and_store()` 中并发执行：

| 维度 | 新增/演进字段 | 探测机制与规则 |
|---|---|---|
| **IPv4 + NAT64 探测** | `udp_nat: UdpNatType`<br>`external_ipv4s: Vec<Ipv4Addr>`<br>`nat64_prefix: Option<[u8; 12]>` | 1. 优先用 `0.0.0.0:0` 探测纯数字 IPv4 STUN；<br>2. 若全部 `send_to` 立即命中路由不可达类错误（`ENETUNREACH` / `EHOSTUNREACH` / `EADDRNOTAVAIL`），在 Apple 平台自动执行 **RFC 7050 NAT64 `/96` 前缀发现**（通过 `lookup_host` 校验 `ipv4only.arpa` 或双 IPv4 字面量合成的 `SocketAddr::V6` 末 4 字节匹配），再用 `[::]:0` 向 NAT64 合成地址发送 IPv4 STUN，收集公网 IPv4 `XOR-MAPPED-ADDRESS`（`0x01`）并准确分类 NAT64 网关映射行为（`EIM` / `EdmSeq` / `EdmRand`）；<br>3. 仅当原生 IPv4 与 NAT64 均 0 样本时，区分「全部 `send_to` 报错且无路由」与「已发出但超时 0 回包」。 |
| **IPv6 UDP STUN 探测** | `ipv6_addrs: Vec<Ipv6Addr>`<br>`ipv6_reflexive_addrs: Vec<Ipv6Addr>`<br>`ipv6_udp_reachable: bool`<br>`ipv6_port_preserved: bool` | 1. 若本地存在全局单播 IPv6（GUA），并发启动单 Socket `[::]:0` 向**纯数字 IPv6 STUN 池**发包（0ms DNS，绕过企业 Fake-IP DNS）：<br>   - `[2606:4700:49::]:3478`（Cloudflare Anycast）<br>   - `[2001:4860:4864:5:8000::1]:19302`（Google Anycast）<br>   - `[2a01:4f8:1c1e:d769::1]:443`（Nextcloud UDP/443）<br>   - `[2001:41d0:8:8a6d::1]:3478`（Antisip）<br>2. 解析 `XOR-MAPPED-ADDRESS`（`family = 0x02`），过滤非全局单播地址，按出现频次+先到顺序去重截断（上限 4 个）存入 `ipv6_reflexive_addrs`；<br>3. 只要收到 ≥1 个有效公网 IPv6 反射响应，标记 `ipv6_udp_reachable = true`，并记录 `ipv6_port_preserved`（是否全部响应满足 `mapped.port() == local_port`）与是否发生 NPTv6 前缀改写（`reflexive` 不在 `ipv6_addrs` 中）。 |
| **防毒化负缓存 TTL** | `NatProfileCache::effective_ttl()` | - 只要 `udp_nat` 为 `Unknown` 或 `UdpBlocked`：**严禁命中 300s 长缓存**；<br>- 若双栈均不可达（`!ipv6_udp_reachable && ipv6_addrs.is_empty()`）：使用 `NAT_NEGATIVE_CACHE_TTL = 15s`；<br>- 若 IPv4 为 `UdpBlocked`/`Unknown` 但 IPv6 可用：使用短 TTL `30s`（兼顾蜂窝切网恢复与避免 STUN 过密）。 |

### 2.2 NAT64 透明目标合成（覆盖 L2 UPnP 与 L4/L5 IPv4 穿透）

当本机处于 **IPv6-only + NAT64 蜂窝网络**（`nat64_prefix: Some(prefix)`）而对端为**纯 IPv4 主机**（如无 IPv6 的家宽 Mac）时：
- 提供零分配合成函数 `synthesize_nat64_addr(prefix: [u8; 12], target: SocketAddrV4) -> SocketAddrV6`（将 4 字节 IPv4 写入 16 字节 IPv6 末尾并保留端口）。
- L2 UPnP 拨号、L4 端口预测、L5 生日攻击（含 `bind_socket_pool` 与 `probe_socket_external_addr`）在 `nat64_prefix.is_some()` 时自动绑定 `[::]:0` 并使用合成后的 `SocketAddrV6` 发包，使 IPv6-only 蜂窝端无需修改对端协议即可直连纯 IPv4 对端。

### 2.3 正交可达性与 Stage 1/2 状态机（`src/vibe_p2p/mod.rs` & `upgrade.rs`）

定义 `has_ipv6_udp_path`：两端均具备 IPv6 候选（`local_has_ipv6 && remote.ipv6_ready`）且**未确认任一端 IPv6 UDP 彻底不可达**（当旧版本对端未携带 `ipv6_udp_reachable` 时按保守兼容策略视为可能可达，依赖 `remote.ipv6_ready`）。

| 决策函数 | 新规则（取代旧版 IPv4 `UdpBlocked` 一票否决） |
|---|---|
| `compute_stage1_grace_ms` | 仅当 `!has_ipv6` 时，`UdpBlocked` 才将 Stage 1 偏好窗口降至 `200ms`；若 `has_ipv6 == true`，保持完整 `1800ms` 给双向 L1 IPv6 胜出机会。 |
| `is_physically_unreachable` | 1. `has_lan == true` → `false`；<br>2. `has_ipv6_udp_path == true` → `false`（**即使 IPv4 为 `UdpBlocked` 或双端 `EdmRand`，依然存在直连路径！**）；<br>3. 仅当 `!has_lan && !has_ipv6_udp_path` 时，才按原规则判定 `UdpBlocked`（`reason = "udp_blocked"`）或双端 `EdmRand && !has_upnp`（`reason = "dual_edm_rand_no_ipv6_upnp"`）。 |
| `should_try_stage2_l0_l3` | `has_lan || has_ipv6_udp_path` → `true`（即使 IPv4 `UdpBlocked` 也必须执行 Stage 2 L0–L3 竞速以触发双向 L1 IPv6！）。 |

### 2.4 L1 双向 IPv6 同时打洞协议（`src/vibe_p2p/punch.rs` & `signaling.rs`）

同一套机制同时服务于 **Stage 1（冷启竞速）** 与 **Stage 2（后台无感热切）**：

1. **信令扩展（全可选、前后向兼容）**：
   - 能力位新增 `CAP_BIDIR_IPV6_V1 = "bidir_ipv6_v1"`。
   - `OfferPayload` 新增：`#[serde(default, skip_serializing_if = "Vec::is_empty")] ipv6_candidates: Vec<String>`。
   - `AnswerPayload` 复用既有 `ipv6_candidates: Vec<String>`。
   - `NatProfilePayload` 新增：`#[serde(default)] pub ipv6_udp_reachable: bool`。

2. **单 Socket 反射候选采集（`probe_socket_external_ipv6_addrs`）**：
   - 控制端在发起 `offer` 前绑定 1 个 `[::]:0` Socket（`ctrl_l1_sock`），与 `WebRTCStream::new` + `SignalSession::connect` **并发**对纯数字 IPv6 STUN 池做快速探测（收到 ≥2 个不同服务器响应且已过 `250ms` 即早停，硬上限 `450ms`，确保双出口 NPTv6 如 `:1:` / `:3:` 均被捕获）。
   - 被控端在 `handle_offer` 收到 `offer` 后绑定 1 个 `[::]:0` Socket（`l1_socket`），与 `WebRTCStream::new` **并发**执行同样的快速 IPv6 STUN 探测。
   - 候选排序与去重（上限 6 个）：`[reflexive_v6]:port`（最高优先，按多出口频次排序）→ `[local_gua_v6]:port`（同网/无 NPTv6 兜底）。

3. **双向同时 `VRP1` 三步握手（复用既有 `SYN=1 / ACK=2 / CONFIRM=3` 状态机）**：
   - **新控制端 ↔ 新被控端（双端均支持 `bidir_ipv6_v1` 且携带 `ipv6_candidates`）**：
     - 被控端发出 `answer` 后，立刻在同一 `l1_socket` 上以 `150ms` 间隔向 `offer.ipv6_candidates` 周期发送 `VRP1 SYN(nonce_b)`（主动打穿己方 NPTv6 与有状态 IPv6 防火墙），同时监听入站包；
     - 控制端收到 `answer` 后，在同一 `ctrl_l1_sock` 上以 `150ms` 间隔向 `answer.ipv6_candidates` 周期发送 `VRP1 SYN(nonce_a)`，同时监听入站包；
     - **NPTv6 跨前缀源地址学习**：任意一方在收到**通过 HMAC-SHA256 校验**的 `VRP1 SYN` 或 `VRP1 ACK` 时，不再要求 `from.ip()` 严格等于预期候选 IP（仅要求合法 IPv6 且非零端口），直接锁定真实来包 `from` 完成 `ACK → CONFIRM` 三步收敛并 `socket.connect(from)`；
     - 若双方 `SYN` 交叉同时到达，复用既有 `complete_confirm_wait`（收到对方 `ACK(our_nonce)` 即发双份 `CONFIRM` 并进入 KCP），1.5 RTT 无死锁收敛；若早到首包已是 KCP 包，透传 `init_packet` 给 `KcpStream::accept_with_vibe_options`；尾包重传的 `VRP1` 由 `KcpStream` 既有逻辑静默丢弃。
   - **向后兼容矩阵**：
     - 新控制端 ↔ 旧被控端（`answer.nat_profile.capabilities` 无 `bidir_ipv6_v1`）：控制端照常在 `ctrl_l1_sock` 上向 `answer.ipv6_candidates` 发 `SYN`，收到 `ACK` 后直接 `connect` 进入 KCP（旧被控端 `accept_authenticated_udp_punch` 静默忽略非 `SYN` 的 `VRP1`）。
     - 旧控制端（`offer.ipv6_candidates` 为空）↔ 新被控端：被控端自动退化为既有被动监听 `accept_authenticated_udp_punch`，行为 100% 不变。

### 2.5 诊断与 UI 可观测性对齐（`diag.rs` + Flutter）

- `P2pDiagnosticSnapshot` 新增可选字段（默认值兼容旧快照）：
  - `local_nat64_active: bool`
  - `local_ipv6_udp_reachable: bool`
  - `local_ipv6_npt_detected: bool`
  - `remote_ipv6_udp_reachable: Option<bool>`
- 脱敏文本诊断报告中补充简明状态标记（例如 `NAT64=on`、`IPv6=stun_ok` / `IPv6=nptv6` / `IPv6=local_only`），便于后续任何真机现场 1 秒定界，且零完整 IP 泄露；
- 面向最终用户的状态卡文案严格遵守 `ui-copy-discipline` 与 `VibeL10n` 双静态守卫，不出现 `NPTv6` / `NAT64` / `STUN` 等底层协议术语（仅在「复制脱敏诊断报告」技术文本中呈现协议字段）。

---

## 3. 验收基线（Acceptance Baseline）

1. **自动化单测与环回集成测试**：
   - RFC 7050 `/96` NAT64 前缀提取与 IPv4→IPv6 合成、非 `/96` 失败安全回退单测全部通过；
   - IPv6 STUN 反射地址解析、多出口 NPTv6 检测与 `ipv6_port_preserved` 判定单测全部通过；
   - `NatProfileCache` 负缓存 TTL 单测：`UdpBlocked` 与 `Unknown` 均不命中 300s 长缓存；
   - Stage 1 偏好窗口与 Stage 2 可达性矩阵单测：`UdpBlocked + has_ipv6 == true` 不再判定 `physically_unreachable`，保持 1800ms 偏好窗口并触发 Stage 2 L0–L3；
   - 真实 `[::1]` IPv6 UDP 环回集成测试覆盖 4 种场景：(a) 双端 `SYN` 同时交叉收敛 + KCP 收发数据；(b) 单侧有状态防火墙拦截首包后双向穿通；(c) 模拟 NPTv6 跨源地址回包通过 HMAC 学习并建连；(d) 新↔旧单向兼容；
   - Flutter 诊断模型解析单测、`vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 全部通过。
2. **编译与门禁**：
   - `cargo test --offline -p base && cargo test --offline --lib` 全绿；
   - `cargo check --offline --bin service` 通过；
   - `(cd flutter && flutter analyze --no-pub && flutter test --no-pub)` 全绿；
   - `./scripts/build-ios-dev.sh --check` 通过；
   - `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 退出码 `0`（`ALL GATES PASS`）。
3. **真机目标效果（后续实机验证基准）**：
   - iPhone 蜂窝（`pdp_ip0`）连接公司网 Mac（`edm_rand` + NPTv6 IPv6）：不再被误锁 `Unreachable: 当前网络阻断出站 UDP`，并通过 **L1 双向 IPv6（`P2P/IPv6` + KCP）** 直接或后台热切打通直连。

---

## 4. 明确非目标（Explicit Non-Goals）

- ❌ **不修改 `libs/hbb_common` 或 fork `webrtc-rs`**（不尝试把纯数字 IPv6 STUN 塞进 `DEFAULT_VIBE_ICE_SERVERS` 绕过 `webrtc-rs 0.13` URL bug）。
- ❌ **不改动阿里云 ECS `vr` 服务端（`deploy/api` / `hbbs` / `hbbr` / `nginx`）**。
- ❌ **不新增任何 FRB 导出**，不运行 `flutter_rust_bridge_codegen`。
- ❌ **不引入自建公网 IPv6 STUN 服务器**（复用 Cloudflare / Google / Nextcloud / Antisip 多区域高可用公网 IPv6 STUN 节点）。
- ❌ **不在本阶段实现 IPv6 端口随机型 NAT66 生日攻击**（当前实测及主流 NPTv6 均为端口保持型；若未来遇到端口随机 NAT66 再单独评估）。

---

## 5. 分阶段交付路线

- **Phase 1（`C6.1`）**：Rust 核心根治——正交 IPv4/IPv6 + NAT64 NAT 画像、防毒化负缓存、Stage 1/2 可达性决策修正、L1 双向 IPv6 同时打洞（含 NPTv6 反射发现与前向兼容）及全套 Rust 单测/环回集成测试。
- **Phase 2（`C6.2`）**：Flutter 诊断字段与脱敏报告对齐、双静态守卫测试、iOS 预检与防劣化 L1 跑分门禁验收。

---

## 6. 决策台账（Decision Ledger）

| ID | 决策项 | 锁定结论 | 理由 |
|---|---|---|---|
| **D1** | IPv6 穿透主引擎选型 | 以 **L1 双向 IPv6（`VRP1` + IPv6 STUN + `KcpStream`）** 为核心，不向 `DEFAULT_VIBE_ICE_SERVERS` 塞入数字 IPv6 STUN | `webrtc-rs 0.13` 剥离 IPv6 STUN 方括号导致解析失败且禁改 `libs/hbb_common`；L1 KCP 同时支持 `VRI1`/`VRV1`/`VRF1` 且完全可控 |
| **D2** | NAT64 处理策略 | 在 `nat_probe.rs` 做 RFC 7050 `/96` 前缀一次提取，O(1) 合成服务于 STUN + L2 + L4/L5 | 兼容 iOS IPv6-only 蜂窝直连纯 IPv4 家宽 Mac，且 L5 1024 包喷射零 DNS 开销 |
| **D3** | `UdpBlocked` 语义与缓存策略 | `udp_nat` 保持 IPv4 语义但改走 15s/30s 短负缓存；有 `has_ipv6_udp_path` 时绝不判 `physically_unreachable` | 彻底消除蜂窝切网瞬态 5 分钟缓存毒化与 IPv4 失败误杀 IPv6 的问题 |
| **D4** | 跨版本兼容策略 | 新增 `bidir_ipv6_v1` 能力位与 `#[serde(default)]` 字段，零改动 `deploy/api` | 确保新旧 Mac / iOS 随时混连零破坏，零服务端上线依赖 |
