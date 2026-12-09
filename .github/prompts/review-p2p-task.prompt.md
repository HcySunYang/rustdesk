---
description: "独立只读深度审查 VibeRemote P2P 打洞优先研发交付（Phase P1 / P2 / P3）：按第一性原理 × VibeRemote 6 大红线 × code-review 过滤门核验阿里云零侵入隔离、零信任信令安全、TCP/UDP NAT 解耦、L0-L5 打洞算法与防 FD 泄漏、Make-Before-Break 热切并发安全、KCP 调优与 UI 诊断脱敏，不修改代码、不凑数。Use when: 审查 P2P 任务、独立复审 Phase P1/P2/P3、打洞代码审查、review-p2p-task。"
mode: agent
---

# 独立只读审查 VibeRemote P2P 打洞优先任务：${input:phase:Phase 编号或子切片，如 P1 / P2 / P3（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「全场景 P2P 打洞优先与自适应传输」** 研发任务 **${input:phase}**（兼容单 Phase 如 `P1` / `P2` / `P3`、组合如 `P1+P2` 或局部子切片；若留空，先按工作区 `git status` / `git diff` 自动识别当前改动对应的 Phase 与文件范围）的全部代码改动（含新增未跟踪文件）做一次严格、**只读**的第一性原理深度审查（⛔ **不要修改任何代码或文档，不要执行 `git add / commit / push`，不要执行任何阿里云 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格与路线图**：
   - 必读：[p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)（6×6 NAT 矩阵、L0–L6 引擎、Stage 1/2 状态机、`/api/vr/signal` 契约、KCP 调优与分阶段验收标准）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)，并按本次实际改动面加读：[阿里云隔离 Spec](../../docs/viberemote/infra/aliyun-resource-spec.md)（涉 `deploy/**`）、[Rust & macOS 规范](../instructions/rust-macos.instructions.md)（涉 `src/**`）、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)（涉 `flutter/**`）。
2. **源码真实性核对**：对照 `git diff`、新增文件与既有上下文（`libs/hbb_common/src/webrtc.rs`、`src/client.rs`、`src/rendezvous_mediator.rs`、`deploy/api/app/main.py`、`deploy/nginx/nginx.conf`）逐行验证，严禁把未触碰的既有上游历史代码算作本次缺陷。
3. **只读实证校验（严守只读）**：
   - 可执行只读验证命令核实证据（如 `git status` / `git diff` 秘密扫描、`git submodule status` 核验 `libs/hbb_common` 0 改动、`pytest deploy/api/tests`、`deploy/lib/isolation-guard.sh`、`deploy/deploy.sh --dry-run`、`cargo test --lib`、`cargo check --bin service`、`flutter analyze`、`flutter test`）；
   - ⛔ 严禁修改任何文件、严禁执行 `--apply` 或任何改变线上/本机生产状态的命令。

---

## 二、重点审查维度（第一性原理 × VibeRemote 红线）

### 1. 阿里云三项目零侵入隔离、公开 Fork 防泄密与工程边界（P0 · 最先查）
- **三项目硬隔离（涉 `deploy/**`）**：是否 **100% 零引用** `/opt/yanglao`、`/opt/cit`、`yanglao/*`、`cit/*`、`yanglao_prod`、`cit_prod`、`80`/`443`/`8443`、`172.28.0.0/16`、`172.30.0.0/16` 与无过滤 `docker prune`？是否做到 **0 新容器、0 新宿主机端口、`docker-compose.yml` 0 改动**、`vr` 总内存上限仍 ≤ `576 MB`？
- **Nginx `9443` WSS 健壮性**：`/api/vr/signal` 是否严格挂在 `9443 ssl` 下、配齐 `Upgrade`/`Connection`、`proxy_read_timeout >= 180s`、`proxy_send_timeout >= 180s`、`proxy_buffering off`、独立 `limit_req` 与强制覆写 `X-Real-IP`？
- **零子模块修改 & 零 FRB 破坏**：`libs/hbb_common` 是否保持洁净 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- **公开 Fork 零泄密**：diff 与测试样本中是否 0 真实公网 IP、真实域名后缀、ECS/RDS/SG ID、密码、Token、私钥？客户端/服务端日志是否 0 打印 SDP 原文、Token 或未脱敏完整公网 IP？

### 2. 零信任信令安全与端到端验签（P0）
- **Token 传输安全**：`/api/vr/signal` 是否严格从 `Authorization: Bearer` Header 取鉴权凭据，且拒绝 URL Query 传 Token（防 Nginx access log 泄露）？
- **越权与防拓扑探测**：转发 `from_device → to_device` 前，服务端是否严格校验「`from_device` 归属当前登录会话」且「目标设备同属该账号或携带有效一次性 `connect_ticket`」？能否挡住攻击者向任意 9 位 `device_id` 发 `offer`/`nat_profile` 诱导其暴露内网/公网 IP？
- **资源与 DoS 防护**：是否强制单消息 `≤ 16 KB`、总并发上限 `64`、单用户上限 `16`、心跳超时清理与零历史消息持久化？异常断连时连接表是否 100% 回收无内存泄漏？
- **端到端零信任绑定**：WebRTC 是否走完 DTLS 指纹绑定签名公钥（未绕过 `secure_connection`）？KCP-UDP（`L1/L2/L4/L5`）打洞探测包是否校验 16B HMAC + 防重放 Nonce，且移交会话后是否强制走完标准 RustDesk NaCl `box_` 双向公钥认证 + 永久密码/白名单/信任设备校验？

### 3. NAT 物理模型与 `L0–L5` 打洞算法正确性（P1）
- **TCP/UDP 彻底解耦**：确认 `nat_probe.rs` 用同一本地 UDP Socket 测多 STUN 判定 `EIM` vs `EDM` 及步长 `Δ`；确认企业网 TCP `SYMMETRIC` 绝不再误杀 `L1` IPv6、`L2` UPnP、`L3` WebRTC ICE 或 `L4/L5` UDP 打洞。
- **`L0–L3` 边界正确性**：
  - `L0` 是否跳过企业 ZTNA Fake-IP（`6.6.0.0/16`、`198.18.0.0/15`、`169.254.0.0/16`）并正确排序物理 LAN > 虚拟组网 `100.64/10`？
  - `L2` PCP/NAT-PMP/UPnP 是否有短超时（不拖慢首连）、是否用 STUN 交叉核验外网 IP 一致性（识别上游 CGNAT）、租约续期与 `Drop` 释放是否可靠？
  - `L3` 中外双区 STUN 池是否真正经 `OPTION_ICE_SERVERS` 注入生效？是否用 `WebRTCStream::is_relayed()` 严格区分直连与 TURN（绝不把 TURN 错标 `P2P`）？
- **`L4 / L5` 端口预测与生日攻击安全与数学严谨性（`P2` 必查）**：
  - 触发门禁是否严格限定为「单侧 Cone + 单侧 Symmetric 且 `L0–L4` 全失败」（双端硬对称绝不乱喷包）？
  - `L5` 是否严守发包节拍（防触发企业 IPS/DDoS 告警）、同对端 `60s` 冷却、随机端口去重且排除特权端口（`1024..65535`）？
  - **Socket/FD 泄漏审计**：首包命中、超时、对端取消、Future 被 `select!` drop 任意路径下，剩余 255 个 UDP Socket 是否都能在 `1 ms` 级别通过 `Drop` 守卫彻底释放？

### 4. Stage 1/2 状态机、Make-Before-Break 热切与 Rust/Tokio 并发安全（P1）
- **Tokio & Rust 底座规范**：生产路径是否零 `unwrap()`/`expect()`、零持锁跨 `.await`、零异步内 `block_on`/`std::thread::sleep`、高频收发与探测路径是否使用 `log::trace!` 或 `throttled_log!`？
- **Stage 1 竞速与向后兼容**：UDP Blocked 场景 `T_grace` 是否自动收缩避免白等？信令不可达或对端为旧版 VibeRemote 时是否 0ms 无缝回退原 `hbbs`/`hbbr` 路径？Feature Flag 关闭时是否 100% 走原代码无回归？
- **Stage 2 Make-Before-Break 热切（`P2` 必查）**：
  - 切换前是否强制通过「3 探针 0 丢包 + RTT 质量门禁」（防止切到高丢包劣质 P2P 负优化）？
  - `SwappableTransport` 切换瞬间是否存在读写撕裂、帧乱序/加密 nonce 错位、漏发 IDR 关键帧导致长期花屏？若切换握手超时或失败，旧 Relay 是否 100% 零中断存活？
  - 窗口、多屏 Tab、HiDPI 分辨率恢复记录（`CHANGED_RESOLUTIONS`）与隐私屏状态在热切前后是否保持一致？
  - macOS 网络变更监听与周期重探是否具备防抖、指数退避与会话关闭即取消（`CancellationToken`），避免后台空转耗电或 Task 泄漏？

### 5. 高吞吐数据面调优、UI 可观测性与测试真实性（P1/P2）
- **KCP / 视频流调优（`P2/P3`）**：MTU `1200B`、窗口 `512`、保留拥塞控制 `nc=0`（防 Bufferbloat）、`15s` NAT Keepalive 是否实际落地并生效？UDP QoS 劣化检测是否设置合理窗口与防抖避免误报？
- **Flutter UI 健壮性（`P1/P3`）**：`VibeNetworkHud` 细分徽标与诊断弹出卡片是否避免每帧 `BackdropFilter` 掉帧？点击「复制脱敏诊断报告」是否真的隐藏完整公网 IP 与所有凭据？切屏/退出会话时监听与定时器是否清理干净？
- **测试质量**：新增单测/仿真测是否真实覆盖上述高危负例（越权、Query Token 拒绝、伪造 HMAC、FD 零泄漏、热切回滚、老版本降级、脱敏复制），而非仅测试常量或自说自话的空壳断言？

---

## 三、审查纪律与输出要求

- 严格遵守 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**：
  - 每条发现必须有真实可触发事故路径与明确分级（P0 / P1 / P2）；
  - 严禁审查未触碰的历史遗留代码，严禁要求违背 [p2p-traversal-spec.md §1.3](../../docs/viberemote/p2p-traversal-spec.md#13-工程硬红线与明确非目标non-goals) Non-Goals（如要求自建 TUN 网卡或魔改开源 `hbbs`）；
  - **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁为完成任务而凑 P2 建议**。
- **固定输出结构**（与 `code-review Step 3` 对齐）：
  1. **审查总结**：总体结论（`APPROVE` / `REQUEST_CHANGES`）、审查 Phase 与文件/回归面范围、命中的红线域；
  2. **红线核验矩阵**：阿里云三项目隔离 / 公开 Fork 防泄密 / 零改 `hbb_common` & 零新增 FRB / 零信任信令与端到端验签 / NAT 解耦与防 FD 泄漏 / Stage 2 热切与向后兼容；
  3. **证据边界表**：实际执行的只读校验命令及结果 vs 未验证边界（如真实线上 ECS 双项目探活、微软中国 ↔ 北京家宽真机、5G 热点对称 NAT、30 Mbps 跨境实测）；
  4. **发现明细**（有发现时按 P0 → P1 → P2 排序，每条含：文件与行号、根因、真实环境复现步骤、复现概率·难度·成本、实际影响、**从第一性原理出发最正确、最强的根治修复方案**（拒绝打补丁式权宜之计）；无发现时直接输出干净的 `APPROVE（0 P0 / 0 P1 / 0 P2）`）。
