# VibeRemote · Tailscale 既有打洞复用与零服务端直连执行大纲（Agent Outline · Phase 1N）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**设计（Task `T0` → `T5`，严格遵循「**`T0` Figma 先行敲定 → `T1`–`T5` 分波次编码与防劣化验收**」门禁），覆盖 [spec.md](./spec.md) 与 [ui-ux-spec.md](./ui-ux-spec.md) 锁定的全量能力。  
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt [claim-tailscale-reuse-task.prompt.md](../../../.github/prompts/claim-tailscale-reuse-task.prompt.md)（传入 `T0`–`T5` 或组合如 `T1+T2`，留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt [review-tailscale-reuse-task.prompt.md](../../../.github/prompts/review-tailscale-reuse-task.prompt.md)。  
> **前置基线**：`Phase 1H`（`src/vibe_p2p/` `L0–L6` + `VRP2` Make-Before-Break 热切）与 `Phase 1I`（`VRI1`/`VRV1`/`VRF1` 低延迟栈）已全部交付并通过 `baseline-v1.5.28+96.json` 基线门禁。  
> **权威关联**：[research.md](./research.md)（技术实证与 D1–D6 决策）· [spec.md](./spec.md)（工程与协议 SSOT）· [ui-ux-spec.md](./ui-ux-spec.md)（产品与 UI/UX SSOT）· [../anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [../../../AGENTS.md](../../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **先读实时源码再动手**：动笔前必须逐一核查对应 Task「动手前必读源码」。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁改动 `deploy/**` 或触碰阿里云既有生产项目 `YangLao` 与 `SunnyNest (CIT)`；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块、严禁向 `src/flutter_ffi.rs` 新增 FRB 导出或重跑 `flutter_rust_bridge_codegen`、严禁引入新的第三方 Rust crate；
   - ⛔ 严禁将 `VRTS` 监听端口绑定到 `0.0.0.0` / `[::]`（必须严格绑定 Tailscale `utun` IP），严禁关闭或降级 NaCl E2EE；
   - ⛔ 严禁在源码、测试、文档或日志中暴露真实 IP、真实 Tailnet 名称、`sameuserproof` 凭据或完整私钥；
   - ⛔ 凡触及 `src/vibe_p2p/`、`src/kcp_stream.rs` 或 `src/client.rs` 的任务，交付前**必须**运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 并返回 **`exit 0`（`ALL GATES PASS`）**；
   - ⛔ 严禁在 Flutter 引入每帧 `BackdropFilter` 或硬编码中文（必须 100% `VibeL10n` 并通过双防回退测试）。
3. **Architect 必审与 1+1 收敛**：`T1`、`T2`（涉及本地凭据读取、UDP 监听安全面、零服务端公钥钉扎与连接主链路）必须经过 **VibeRemote Architect** 独立只读审查，严格 `1 轮主审 + 1 轮整改复核`，允许并鼓励输出 `0 发现 / APPROVE`。

---

## 任务全景与拓扑依赖（`T0` → `T5`）

| 任务 ID | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`T0`** | **Figma 先行：Tailscale 复用全交互视觉画板设计（`T01`–`T02` Light/Dark）与视觉敲定** | **Wave 0 · P0（硬前置）** | 无 | CTO + Senior Client Engineer | 否（用户视觉签字） | `[x]` |
| **`T1`** | macOS 三层只读 Tailscale 探测器（LocalAPI / CLI / `utun`）+ Direct/DERP 精准判别 + 现网 `L0` 剥离防 DERP 抢跑 | **Wave 1 · P0（核心）** | `T0` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`T2`** | `VRTS1` 零服务端 Tailscale 专属 UDP 监听、公钥钉扎（Pinned Ed25519 / TOFU）与 `KcpStream (mtu=1160)` 直连引擎 | **Wave 1 · P0（核心）** | `T1` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`T3`** | `Client::_start` 零服务端快路径整合、Stage 2 `VRP2` 双向热切（`hbbr ↔ Tailscale Direct`）与跨层零 FRB 状态接口 | **Wave 2 · P0** | `T2` | Senior Core Engineer | 否（按需） | `[x]` |
| **`T4`** | Flutter 全量 UI 落地：HUD 3 态徽标、星港设备卡 Tailnet 标识、本机设置卡、诊断专节、TOFU 安全弹窗与 `VibeL10n` 双语 | **Wave 2 · P0** | `T0`, `T3` | Senior Client Engineer | 否（按需） | `[x]` |
| **`T5`** | 离线扫描同 Tailnet 设备、双 Mac 全链路实测（含零服务端/DERP 防反噬/暴露面/4:4:4 压测）与 `L1` 防劣化门禁收口 | **Wave 3 · P1** | `T3`, `T4` | Senior Core + Client Engineer | 否（按需） | `[x]` |

---

## Task `T0` · Figma 先行：Tailscale 复用视觉画板设计与敲定（Wave 0 · P0 · 硬前置）

- **前置依赖**：无 ｜ **建议角色**：`VibeRemote CTO` / `VibeRemote Senior Client Engineer`（0 生产代码改动）｜ **参考规格**：[ui-ux-spec.md §1–§4](./ui-ux-spec.md) · [macos-ui-spec.md](../design/macos-ui-spec.md)
- **核心交付清单**：
  1. 在 `WGLm5izQ0rOEUII8ELFRd2` `Section 05` 下方 `120px` 新建 **`Section 06 · Tailscale Reuse (T01–T02)`**；
  2. 100% 复用 `VibeGlass Semantic` Light/Dark 变量落地 4 块 `1440×900` 高保真画板：`T01/T01-Dark`（工作台设备卡 Tailnet 直连态 & 网关离线直连态 + 本机设置卡全状态）与 `T02/T02-Dark`（HUD 3 态 + 诊断抽屉零服务端专节 + TOFU 确认与指纹变更告警弹窗）；
  3. 逐张 `get_screenshot` 视觉自检（0 裁切、0 重叠、0 真实 IP/Tailnet 敏感信息），回填 `node-id` 至 `ui-ux-spec.md` 并获用户视觉签字。

---

## Task `T1` · macOS 三层只读 Tailscale 探测器与 `L0` DERP 防反噬剥离（Wave 1 · P0）

- **前置依赖**：`T0` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §4.1, §4.2](./spec.md)
- **动手前必读源码**：
  - `src/vibe_p2p/nat_probe.rs`（`is_usable_lan_or_vpn_ipv4`、`collect_lan_ipv4s`、`discover_public_ipv6`）
  - `src/vibe_p2p/punch.rs`（`split_l0_tb_and_lan_candidates`、`race_l0_to_l3_inner`）
  - `src/vibe_p2p/upgrade.rs`（`has_plausible_lan_or_overlay_path`、`notify_network_changed`）
  - `libs/base/src/config/keys.rs`
- **核心交付清单**：
  1. 在 `libs/base/src/config/keys.rs` 注册 `OPTION_VIBE_TAILSCALE_CONFIG_JSON` 与 `OPTION_VIBE_TAILSCALE_PEERS_JSON`；
  2. 新增独立子模块 `src/vibe_p2p/tailscale/{mod,config,probe}.rs`：
     - 实现 Tier 1A（`/Library/Tailscale/ipnport` + `sameuserproof-<port>` 纯 `TcpStream` HTTP/1.1，400ms 超时、512 KiB 上限、0 日志打印凭据）→ Tier 1B（`/var/run/tailscaled.socket` Unix Socket）→ Tier 2（绝对路径白名单 CLI `status --json`，1.5s 超时 `kill+wait`）→ Tier 3（`utun*` `100.64.0.0/10` + `fd7a:115c:a1e0::/48`）；
     - 实现 `TailscaleStatusCache`（TTL 20s + `SCDynamicStore` 切网信号驱动失效，未安装时零开销短路）；
     - 实现按对端 IP 判别 `TailscalePeerPath::{Direct, PeerRelay, Derp, Offline, Unknown}` 及有界 `<= 1.2s` `disco` 唤醒探测；
  3. **根治现网 Gap 1（DERP 抢跑）**：在 `nat_probe.rs` 与 `punch.rs` 中将 Tailscale `utun` IP 从盲目 `L0-LAN` 剥离交由 `tailscale` 模块按策略裁决（`policy == off` 或处于 `DERP` 且为 `auto`/`direct_only` 时，绝不混入 `L0-LAN` 抢跑 `L1–L5`）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 LocalAPI 响应解析、超大响应/非法端口拒绝、三层降级链、策略矩阵与 `L0` 防 DERP 抢跑；
  - [x] `cargo test --offline -p base`、`cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（0 P0 / 0 P1）。

---

## Task `T2` · `VRTS1` 零服务端直连监听、公钥钉扎与 `KcpStream (mtu=1160)` 引擎（Wave 1 · P0）

- **前置依赖**：`T1` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §4.3, §4.4](./spec.md)
- **动手前必读源码**：
  - `src/kcp_stream.rs`（`KcpTuningProfile::VibeP2p`、`mtu` 配置）
  - `src/client.rs`（`secure_connection_with_fast_input`、`SignedId` / `PublicKey` 验签）
  - `src/rendezvous_mediator.rs`（`stop-service` 监听生命周期与 `create_tcp_connection` 移交）
- **核心交付清单**：
  1. `src/vibe_p2p/tailscale/cache.rs`：实现 `TailscalePeerCache`（仅验签成功会话可写、公钥变更禁止静默覆写、支持忘记单设备与全脱敏输出）；
  2. `src/vibe_p2p/tailscale/listener.rs`：被控端仅绑定本机 Tailscale `utun` IPv4/IPv6（默认端口 `21120/udp`，严禁 `0.0.0.0`/`[::]`），监听 `SCDynamicStore` 与 `SERVICE_STATE_NOTIFY`（`stop-service=Y` `< 200ms` 停听），内置每源 IP 限流与 `<= 16` 并发在途上限，并为每次合法 `VRTS1_HELLO` 动态分配专属会话 UDP 端口 + 在 `VRTS1_ACCEPT` 回传被控端视角 `host_observed_ts_path`；
  3. `src/vibe_p2p/tailscale/direct.rs`：控制端与被控端 `VRTS1` 3-way 握手（128B 防放大填充）→ 移交 `KcpStream (VibeP2p, mtu = 1160)`（解锁 `VRI1` + `VRV1` + `VRF1`）→ 复用标准 `SignedId`/`PublicKey` 校验（控制端以本地钉扎 `peer_sign_pk` fail-closed 验签，首次陌生手动直连触发 TOFU 确认挂起通道）；
  4. `src/vibe_p2p/signaling.rs`：`NatProfilePayload` 增量兼容 `tailscale_ips` / `tailscale_port` 实现首次连接自动学习闭环。
- **验收标准（DoD）**：
  - [x] Rust 集成测试跑通回环 `VRTS1` 完整握手 → NaCl 加密 `KcpStream` 双向传输、错误 `device_id_hash` 拒绝、公钥不匹配 fail-closed 阻断、公钥变更告警、`stop-service=Y` 立即停听及 0 套接字泄漏；
  - [x] `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（0 P0 / 0 P1）。

---

## Task `T3` · `Client::_start` 零服务端快路径整合、Stage 2 热切与零 FRB 跨层接口（Wave 2 · P0）

- **前置依赖**：`T2` ｜ **建议角色**：`VibeRemote Senior Core Engineer`
- **参考规格**：[spec.md §3.2, §3.3, §4.5](./spec.md)
- **动手前必读源码**：
  - `src/client.rs`（`Client::_start`、`race_vibe_p2p_with_legacy`、`is_ip_str` 分支）
  - `src/vibe_p2p/upgrade.rs`（Stage 2 `VRP2` 热切循环与质量门禁）
  - `src/vibe_p2p/diag.rs`、`src/flutter_ffi.rs`（`main_get_common` / `main_set_common`）
- **核心交付清单**：
  1. 在 `Client::_start` 挂载极薄前置钩子：命中热洞 `Direct` 且有钉扎公钥时走 `600ms` 零服务端直连优先窗（成功即直接返回 `"P2P/TS"`，**0 `vr/api` 请求、0 `hbbs` 请求、0 `hbbr` 流量**）；`strict_tailscale` 模式下彻底跳过我方服务器；手输 `100.64.x.y` 或 `*.ts.net` 自动升级走 `VRTS1` 加密通道；
  2. 在 `src/vibe_p2p/upgrade.rs` 接入 Stage 2 后台检测：会话在中继态且对端 Tailscale 升级出 `Direct` 时，经 `VRP2` 3-way 无感热切至 `"P2P/TS"`；运行于 `"P2P/TS"` 时每 15s 轻量复查退化态，退入海外 `DERP` 时及时更新 HUD 并按策略决策；
  3. 扩展 `P2pDiagnosticSnapshot`、`update_quality_status`（`"P2P/TS"` / `"P2P/TS-Relay"` / `"TS/DERP"`）与 `main_get/set_common` 零 FRB 薄钩子。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖热洞 0 服务器直连优先、600ms 超时无缝回退、`strict_tailscale` 不静默回退、Stage 2 `hbbr -> P2P/TS` 闭环热切及 `Input Share` 复用验证；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**。

---

## Task `T4` · Flutter 客户端全量 UI、诊断专节与 TOFU 安全交互（Wave 2 · P0）

- **前置依赖**：`T0`, `T3` ｜ **建议角色**：`VibeRemote Senior Client Engineer`
- **参考规格**：[ui-ux-spec.md §1–§3](./ui-ux-spec.md) · [spec.md §4.5](./spec.md)
- **动手前必读源码**：
  - `flutter/lib/common/vibe_quality.dart`、`flutter/lib/desktop/widgets/vibe_network_hud.dart`
  - `flutter/lib/desktop/pages/vibe_home_workbench.dart`、`flutter/lib/desktop/pages/vibe_devices_controller.dart`
  - `flutter/lib/desktop/widgets/vibe_local_settings_panel.dart`
  - `flutter/lib/common/vibe_l10n/`、`flutter/test/vibe_l10n_guard_test.dart`、`flutter/test/vibe_legacy_ui_guard_test.dart`
- **核心交付清单**：
  1. 双语词条补齐至 `vibe_l10n`（中/英 100% 覆盖，过 `vibe_l10n_guard_test.dart`）；
  2. `VibeNetworkHud` 支持 `P2P · Tailscale`（翡翠绿）/ `Tailscale · PeerRelay`（青绿）/ `Tailscale · DERP`（琥珀黄）及无感热切 Toast；
  3. 星港工作台设备卡增加 `Tailnet 直连` / `Tailnet 离线直连` 徽标（我方网关离线时仍可点击直连）；
  4. 本机设置新增「Tailscale 既有隧道复用」设置卡（四档策略切换 + 折叠高级选项 + 信任设备缓存管理 + 未安装折叠态）；
  5. 诊断抽屉增加 Tailscale 与「零服务端直连」专节；新增 `VibeGlass` 首次直连 TOFU 确认弹窗与公钥指纹变更珊瑚红告警弹窗（零 `BackdropFilter`，登记入 `vibe_legacy_ui_guard_test.dart`）。
- **验收标准（DoD）**：
  - [x] `flutter analyze --no-pub` 0 issues；
  - [x] `flutter test --no-pub` 全绿（含新增 Tailscale 策略/HUD/TOFU Widget 测及 `vibe_l10n_guard_test`、`vibe_legacy_ui_guard_test`）。

---

## Task `T5` · 同 Tailnet 离线扫描发现与双 Mac 真机全链路验收（Wave 3 · P1）

- **前置依赖**：`T3`, `T4` ｜ **建议角色**：`VibeRemote Senior Core + Client Engineer`
- **参考规格**：[spec.md §4.3(4), §5](./spec.md)
- **核心交付清单**：
  1. 完成 `VRTS1_DISCOVER` 同 Tailnet 在线节点受控扫描（上限 64 节点、10s 防抖、30s 冷却、零敏感字段暴露）并在星港工作台呈现「同 Tailnet 发现的 Mac」分组；
  2. 按 `spec.md §5` 执行双 Mac 真机 4 大场景验收（热洞 0 服务器秒连、海外 DERP 防反噬、`lsof -iUDP:21120` 物理网口零监听核验、10 分钟 4:4:4 视频流 + `Input Share` + `Desk Sync` 联合压测）；
  3. 重编 Release `VibeRemote.app`，执行 `codesign --verify --deep --strict`、全量 Rust/Flutter 测试与最终 `L1` 防劣化跑分确认 **`exit 0`**。
- **验收留证（`2026-12-20`）**：
  - [x] Rust 核心新增 `src/vibe_p2p/tailscale/discover.rs` 并接入 `listener.rs` / `connect.rs` / `mod.rs`，实现防放大 `VRTS1_DISCOVER_REQ (256 B)` / `VRTS1_DISCOVER_RSP (<= 171 B)`、上限 64 节点优先排序、10s 全局防抖、30s 单节点冷却、仅绑定 Tailscale `utun` 网卡、工作台首屏自动探测、TOFU 设备名透出与零敏感字段脱敏；
  - [x] Flutter 补齐 `VibeTailscaleDiscoveredPeer` 完整字段解析（含非默认端口与 IPv6 格式）及 `VibeHomeWorkbenchView` 已登记账号设备自动去重；
  - [x] Release `VibeRemote.app`（`79.0 MB`）重编并通过 `codesign --verify --deep --strict` 与 `--version=1.5.37`；全量 Release Rust `--lib`（`771 passed, 0 failed` 含 `vibe_p2p::tailscale` `52/52`）+ `clipboard`（`23/23`）+ `-p base`（`25/25`）+ `cargo check --bin service` & `--features flutter --lib` + Flutter `analyze`（0 issues）+ 全量 Flutter 测试（`+589 ~2` 含双防回退门禁）全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`（`ALL GATES PASS`，`PASS=12 / FAIL=0`）**；本机非 Tailscale 环境 `lsof -iUDP:21120 -nP` 0 监听。*未验证边界：本机未安装 Tailscale，双 Mac 真机 4 大场景实测清单（热洞屏蔽我方域名秒连、海外 DERP 防抢跑、Tailscale 运行态 `lsof -iUDP:21120` 核验、10 分钟 4:4:4 + `Input Share` + `Desk Sync` 联合压测）待在双 Mac 真机打卡完成*。
