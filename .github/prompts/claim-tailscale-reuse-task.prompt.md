---
description: "领取并交付 VibeRemote「Tailscale 既有打洞复用与零服务端直连（Tailscale Reuse）」专项任务（Phase 1N：T0 Figma 先行 / T1 / T2 / T3 / T4 / T5）：从 docs/viberemote/tailscale-reuse/outline.md 逐项读取任务并对齐 spec.md 与 ui-ux-spec.md，严守 T0 Figma 敲定前置门禁 / 零改 hbb_common / 零新增 FRB / 零新 Rust crate / 零触碰 deploy 与 YangLao、CIT / 公开 Fork 零泄密（sameuserproof 令牌与真实 Tailnet 零入日志） / 最小暴露面仅 bind Tailscale utun IP 严禁 0.0.0.0 / 强制 NaCl E2EE 与 Ed25519 公钥钉扎（TOFU & 公钥变更禁静默覆写） / 精准判别 Direct vs DERP 防海外 DERP 抢跑反噬 / KCP mtu=1160 零分片与 L1 防劣化跑分 exit 0 / 双语与零 BackdropFilter 红线，编排最小必要角色与 1+1 评审闭环并诚实汇报证据边界。Use when: 领取 Tailscale 复用任务、开发 Tailscale Reuse 任务、开发 T0/T1/T2/T3/T4/T5、claim-tailscale-reuse-task。"
mode: agent
---

# 领取并交付 VibeRemote Tailscale 既有打洞复用专项任务：${input:phase:Task 编号或子切片，如 T0 / T1 / T2 / T3 / T4 / T5（留空自动从 outline 领下一个未完成任务）}

你是 **VibeRemote CTO**。请按以下 5 步闭环，从 [outline.md](../../docs/viberemote/tailscale-reuse/outline.md) 读取并完整交付 **「Tailscale 既有打洞复用与零服务端直连（Phase 1N）」** 任务：**${input:phase}**（支持单任务 `T0`–`T5`、多任务组合如 `T1+T2`，或清晰的子切片）。

---

## 1. 定向对齐真相源与前置门禁检查（先读再做，绝不越级抢跑）

1. **解析任务范围与前置依赖**：
   - 参数留空时，对照 [outline.md](../../docs/viberemote/tailscale-reuse/outline.md) 任务全景表与 [roadmap.md](../../docs/viberemote/roadmap.md)（若已登记 `Phase 1N`）自动领取下一个 `[ ]` 未完成任务，并先向用户明确声明所领范围；
   - **严格拓扑依赖（🛑 硬前置门禁）**：
     - **`T0`（Figma 先行）** 为整个 Phase `1N` 研发硬前置——**启动 `T1`–`T5` 任何编码任务前，必须核实 `T0` 已在 Figma `WGLm5izQ0rOEUII8ELFRd2` 落地 `Section 06 · Tailscale Reuse`（`T01`–`T02` Light/Dark）、完成截图走查、且已在 `outline.md`（及 `roadmap.md`）标为 `[x]`（获用户明确敲定）**；若 `T0` 未 `[x]`，严禁抢跑编码，应先执行或等待确认 `T0`（除非用户本轮明确指示跳过 `T0`）；
     - **`T1`** 依赖 `T0`（macOS 三层只读 Tailscale 探测器 + Direct/PeerRelay/DERP 判别 + 现网 `L0` 剥离防海外 DERP 抢跑）；
     - **`T2`** 依赖 `T1`（`VRTS1` 零服务端 Tailscale 专属 UDP 监听、本地 `Ed25519` 公钥钉扎/TOFU 与 `KcpStream (mtu=1160)` 直连引擎）；
     - **`T3`** 依赖 `T2`（`Client::_start` 零服务端快路径整合、Stage 2 `VRP2` 双向热切与跨层零 FRB 接口）；
     - **`T4`** 依赖 `T0`, `T3`（严格按 `T0` 定稿 Figma 画板还原 HUD 3 态徽标、设备卡 Tailnet 标识、本机设置卡、诊断专节与 TOFU 安全弹窗）；
     - **`T5`** 依赖 `T3`, `T4`（同 Tailnet 受控离线扫描 `VRTS1_DISCOVER`、双 Mac 真机 4 场景全链路实测与 `L1` 防劣化门禁收口）；
     - 批内存在先后依赖时必须串行落地、逐段验绿后再衔接下一段。
2. **只读本阶段必读文档与实时源码**：
   - 必读：[outline.md](../../docs/viberemote/tailscale-reuse/outline.md)（对应 Task 节）、[spec.md](../../docs/viberemote/tailscale-reuse/spec.md)、[ui-ux-spec.md](../../docs/viberemote/tailscale-reuse/ui-ux-spec.md)（涉 UI 必读）、[research.md](../../docs/viberemote/tailscale-reuse/research.md)、[p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)、[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)；
   - 按改动面加读：涉 `src/**` / `libs/**` → [rust-macos.instructions.md](../instructions/rust-macos.instructions.md) 与 [anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)；涉 `flutter/**` → [flutter-apple.instructions.md](../instructions/flutter-apple.instructions.md) 与 [macos-ui-spec.md](../../docs/viberemote/design/macos-ui-spec.md)。
   - **Just-In-Time 核对实时源码**：逐一查看 `outline.md` 对应 Task「动手前必读源码」，严禁凭记忆假设接口、字段名、MTU 常量或配置键。

---

## 2. 严守 Tailscale 复用七大红线与最小必要角色编排

### 2.1 七条不可突破红线（P0）

1. **零改动 `libs/hbb_common`、零新增 FRB 导出 & 零新第三方 Rust Crate（P0）**：
   - 配置键仅落在工作区 crate `libs/base/src/config/keys.rs`（`OPTION_VIBE_TAILSCALE_CONFIG_JSON` / `OPTION_VIBE_TAILSCALE_PEERS_JSON`，落 `LocalConfig`）；
   - **严禁**修改 `libs/hbb_common` 子模块、**严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`、**严禁**新增第三方 Rust 依赖（LocalAPI HTTP/1.1 复用既有 `tokio::net::TcpStream`/`UnixStream`）；跨层通信全部复用 `main_get_common` / `main_set_common` / `push_global_event("vibe_tailscale_state", ...)` / `update_quality_status` / `P2pDiagnosticSnapshot`。
2. **零改动 `deploy/`、阿里云三项目零侵入 & 公开 Fork 零泄密（P0）**：
   - 纯客户端专项，**0 `deploy/` 改动**，绝不触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - diff、测试、脚本、日志与诊断快照 **0 真实公网/内网 IP、0 真实 Tailnet 域名、0 `sameuserproof` 认证令牌、0 完整 Ed25519 私钥/密码/Token**；`sameuserproof` 仅驻内存瞬时发起本地回环请求，绝不落盘、绝不打印。
3. **最小网络暴露面（仅绑定 Tailscale `utun` IP · `T2` 必守）**：
   - `VRTS` 监听 Socket **严禁绑定 `0.0.0.0` 或 `[::]`**，必须严格绑定已核验的本机 Tailscale `utun` IPv4（`100.64.0.0/10`）与可选 IPv6（`fd7a:115c:a1e0::/48`）；
   - 必须响应 `SERVICE_STATE_NOTIFY`（`stop-service = Y` 与 `is_outgoing_only()` `< 200 ms` 停听）及 `SCDynamicStore` 切网事件自动重绑/释放；具备每源 IP 限流（`<= 10 req/s`）、全局在途会话上限（`<= 16`）与 128B 防放大填充。
4. **零信任加密不降级 & Fail-Closed 公钥钉扎（P0 · `T2`/`T3` 必守）**：
   - **严禁**因底层已走 WireGuard 而跳过或降级 RustDesk NaCl E2EE，也绝不退化为旧版纯 TCP 明文 `21118`；必须保留 `KcpStream (VibeP2p, mtu = 1160)` + `VRI1` + `VRV1` + `VRF1` + 完整 `LoginRequest` 密码/白名单/受信任设备鉴权；
   - 自动复用路径强制校验本地已验签缓存的 `peer_sign_pk`（仅 `is_secured() == true` 且经 `rs_pk` 或用户 TOFU 确认后方可写入缓存）；**已有缓存公钥突变时严禁静默覆写**，必须阻断并告警用户；首次陌生手动直连必须走显式 TOFU 确认窗。
5. **严禁对 Tailscale 做任何写操作 & 精准判洞防 DERP 反噬（P0 · `T1`/`T3` 必守）**：
   - 对 Tailscale LocalAPI 与 CLI 严格只读（仅允许 `status` 与探测性 `ping`），**严禁**调用 `tailscale up/down/set` 等写命令，绝不申请 Root 或 Full Disk Access；
   - 严禁盲信 `100.64.0.0/10` 放行至通用 `L0-LAN`；默认 `auto` 策略下，同物理局域网严格遵循 `L0-TB > L0-LAN > L0-TS-Direct > L1–L5 > L0-TS-DERP (门禁) > L6 hbbr`，绝不允许海外高延迟 DERP 抢赢原生直连；未安装 Tailscale 时零子进程、零空转开销短路返回。
6. **性能与防劣化硬门禁（P0 · `T1`/`T2`/`T3`/`T5` 必守）**：
   - 凡触及 `src/vibe_p2p/`、`src/kcp_stream.rs` 或 `src/client.rs` 的任务，交付前**必须**运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 且返回 **`exit 0`（`ALL GATES PASS`）**（`exit 1` 硬阻断；`exit 2` 须平稳重跑绝不当 PASS；严禁 `--write-baseline`）；
   - Tailscale 路径下 `KCP` `mtu` 锁定 `<= 1160 B`（确保 `utun` `1280 B` MTU 下 IPv4/IPv6 双栈零分片）。
7. **Rust/Tokio 纪律 & Flutter 双语/零 `BackdropFilter`**：
   - 生产 Rust 0 `unwrap()`/`expect()`、0 持锁跨 `.await`、0 异步内 `std::thread::sleep`/`block_on`、CLI 回退仅白名单绝对路径并带 `<= 1.5s` 硬超时 + `kill` + `wait` 防僵尸；
   - Flutter 100% 双语走 `VibeL10n`（过 `vibe_l10n_guard_test.dart`）、所有卡片/弹窗/HUD/抽屉 **0 每帧 `BackdropFilter`**（过 `vibe_legacy_ui_guard_test.dart`）、HUD 诚实区分 `P2P · Tailscale`（翡翠绿）与 `Tailscale · DERP`（琥珀黄）。

### 2.2 最小必要角色编排

- **`T0`（Figma 先行）**：CTO 直接通过 Figma MCP（`use_figma` / `get_variable_defs` / `get_screenshot`）在 `WGLm5izQ0rOEUII8ELFRd2` 落地 `Section 06 · Tailscale Reuse`（`T01`–`T02` Light/Dark）并回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`（**0 生产代码改动**），先置 `[~]` 交付用户走查，获用户明确敲定后再置 `[x]`。
- **`T1`**：`Senior Core Engineer` 实现 → **VibeRemote Architect** 独立只读主审。
- **`T2`**：`Senior Core Engineer` 实现 → **VibeRemote Architect** 独立只读主审。
- **`T3`**：`Senior Core Engineer` 实现（按需由 Architect 复核关键热切/起手链路）。
- **`T4`**：`Senior Client Engineer` 实现（严格对照 `T0` 定稿与 `ui-ux-spec.md`）。
- **`T5`**：`Senior Core Engineer` + `Senior Client Engineer` 协同完成受控离线扫描、Release 编签与双 Mac 真机验证收口。

---

## 3. 编码与分层测试门禁

按改动面执行最小覆盖集并全部通过：
1. **Rust 改动（`T1`/`T2`/`T3`/`T5`）**：
   - `cargo test --offline -p base`（涉 `libs/base`）、`cargo test --offline --lib`（含 `vibe_p2p::tailscale`、`vibe_p2p` 全量与 `client::` 单测）；
   - `cargo check --offline --bin service` & `cargo check --offline --features flutter --lib`；
   - **必跑防劣化 `L1` 门禁**：`./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json`，附完整 Markdown Diff 表与 **`exit 0`** 结论。
2. **Flutter 改动（`T4`/`T5`）**：
   - `flutter analyze --no-pub`（新增文件 0 issues，修改文件 0 errors / 0 warnings）；
   - `flutter test --no-pub`（含新增 Tailscale 策略/HUD/TOFU Widget 测及 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart`）；
   - 端到端交付（`T5` 或涉打包验证时）运行 `./scripts/build-macos-dev.sh --release --test`，确认 `codesign --verify --deep --strict` 与 `--version` 通过。
3. **红线自查**：`git submodule status` 确认 `libs/hbb_common` 洁净；核验 0 `deploy/` 改动、0 新增 FRB、0 新 crate、0 敏感信息/真实 IP/`sameuserproof` 残留。

---

## 4. 回归面收敛与 1+1 评审闭环

1. 逐文件做最小侵入复核（`AGENTS.md` Mandatory regression-surface check），确认未安装 Tailscale 用户、`policy == off`、普通 LAN/TB 直连、原生 `L1–L5` 与 `Input Share`/`Desk Sync` 均零回归。
2. **`T1` / `T2` 必须委派 `VibeRemote Architect` 做 1 轮只读主审**（明确声明「允许且鼓励输出 `0 发现 / APPROVE`，严禁凑数」），严格执行 `1 轮主审 + 1 轮整改复核`，0 P0 且真实缺陷清零即结项。

---

## 5. 留痕与诚实交付

1. 同步更新 [outline.md](../../docs/viberemote/tailscale-reuse/outline.md) 任务全景表状态（及 [roadmap.md](../../docs/viberemote/roadmap.md) 若已立项登记 `Phase 1N`）。
2. 清晰汇报 **三层证据边界**：
   - **自动化测试、编译与防劣化跑分 Diff**：逐条给出真实命令、退出码与结果；
   - **回归面声明**：列出触碰的既有文件与既有路径及必要性；
   - **未验证边界与双 Mac 真机实测清单**：如实列出待双 Mac 真机实测验证项（热洞屏蔽我方域名后 `< 500 ms` 零服务端秒连 + ECS 0 请求核验、海外 DERP 防抢跑反噬、`lsof -iUDP:21120` 物理网口零监听核验、10 分钟 4:4:4 + `Input Share`/`Desk Sync` 联合压测，以及 Standalone / App Store / 开源 `tailscaled` 跨形态覆盖情况）。
3. ⛔ **全程禁止执行 `git add` / `git commit` / `git push`、任何阿里云 `--apply` 命令或 TestFlight 上传命令**。
