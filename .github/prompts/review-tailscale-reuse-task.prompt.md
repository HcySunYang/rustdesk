---
description: "独立只读深度审查 VibeRemote「Tailscale 既有打洞复用与零服务端直连（Tailscale Reuse）」专项交付（Phase 1N：T0 / T1 / T2 / T3 / T4 / T5）：按第一性原理 × VibeRemote 7 大红线 × code-review 过滤门核验 T0 Figma 视觉与规格一致性 / 零改 hbb_common / 零新增 FRB / 零新 crate / 零改 deploy 与阿里云三项目隔离 / 零敏感信息（sameuserproof 令牌与真实 Tailnet 零落盘零日志） / 三层只读探测与 Direct vs DERP 判别防海外 DERP 反噬 / VRTS1 仅 bind Tailscale utun IP 严禁 0.0.0.0 与防放大限流 / 强制 NaCl E2EE 与 Ed25519 公钥钉扎（TOFU & 公钥突变禁静默覆写） / KCP mtu=1160 与 Stage 2 VRP2 热切安全性 / L1 防劣化跑分 exit 0 / 双语与零 BackdropFilter，不修改代码、不凑数。Use when: 审查 Tailscale 复用任务、审查 Tailscale Reuse 任务、独立复审 T0/T1/T2/T3/T4/T5、review-tailscale-reuse-task。"
mode: agent
---

# 独立只读审查 VibeRemote Tailscale 既有打洞复用专项任务：${input:phase:Task 编号或子切片，如 T0 / T1 / T2 / T3 / T4 / T5（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「Tailscale 既有打洞复用与零服务端直连（Phase 1N）」** 研发任务 **${input:phase}**（兼容单任务 `T0`–`T5`、组合或子切片；留空时按 `git status` / `git diff` 自动识别改动范围）的全部改动（含新增未跟踪文件与 `T0` Figma 画板截图）执行一次严格、**只读**的第一性原理深度审查（⛔ **绝不修改任何代码、Figma 画板或文档，绝不执行 `git add / commit / push` 或任何 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格与大纲**：
   - 必读：[spec.md](../../docs/viberemote/tailscale-reuse/spec.md)、[ui-ux-spec.md](../../docs/viberemote/tailscale-reuse/ui-ux-spec.md)（涉 UI）、[outline.md](../../docs/viberemote/tailscale-reuse/outline.md)、[research.md](../../docs/viberemote/tailscale-reuse/research.md)、[p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)、[anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)（涉 `T1`/`T2`/`T3`/`T5`），并按改动面加读 [Rust & macOS 规范](../instructions/rust-macos.instructions.md) 与 [Flutter Apple 规范](../instructions/flutter-apple.instructions.md)。
2. **源码归属核对**：仅审查本次 diff 及新增文件引入的问题，严禁把未触碰的既有历史代码算作本次阻断发现。
3. **只读实证校验**：可执行只读校验命令核实（`git status` / `git diff` 秘密扫描、`git submodule status`、`Cargo.toml` 零新依赖核验、`cargo test --offline -p base`、`cargo test --offline --lib`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub` 及涉性能面时的 `--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 跑分复核），绝不改文件。

---

## 二、重点审查维度（第一性原理 × Tailscale 复用专项红线）

### 1. 工程硬边界、阿里云零侵入与防泄密（P0 · 最先查）
- `libs/hbb_common` 是否 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？`Cargo.toml` 是否 0 新增第三方 crate？
- `deploy/**` 是否 0 改动、0 触碰 `YangLao` 与 `SunnyNest (CIT)`？
- diff、测试、文档、错误消息、日志与诊断快照是否 **0 真实 IP、0 真实 Tailnet 域名、0 `sameuserproof` 凭据、0 私钥/密码/Token**？`sameuserproof` 是否绝未持久化或以 `Debug`/`Display` 意外泄漏？
- 未安装 Tailscale 或 `policy == off` 的用户路径是否 0 子进程、0 定时器空转、100% 零回归？

### 1.5 `T0` · Figma 先行画板与规格一致性（涉 `T0` 必查）
- 4 块画板（`T01`/`T01-Dark`、`T02`/`T02-Dark`）是否完整写入 `WGLm5izQ0rOEUII8ELFRd2` `Section 06` 且零遮挡既有 `Section 01`–`05`？
- 是否 100% 复用 `VibeGlass` Light/Dark 语义变量、逐张经 `get_screenshot` 无裁切/重叠、0 真实 IP/Tailnet 敏感信息？
- 是否完整覆盖 `ui-ux-spec.md` §3（HUD 3 态诚实区分 Direct/PeerRelay/DERP、星港设备卡 Tailnet 直连与网关离线直连态、本机设置卡运行态/未安装态/严格模式提示、诊断抽屉零服务端专节、TOFU 首次确认与指纹变更珊瑚红告警弹窗）并回填 `node-id`？

### 2. `T1` · macOS 三层只读探测器与 `L0` DERP 防反噬剥离（涉 `T1` 必查 · 极高危）
- **只读与输入边界（P0）**：LocalAPI 客户端是否仅发起只读 `GET /localapi/v0/status` 与 `POST /localapi/v0/ping`（绝无写接口或写 CLI）？`/Library/Tailscale/ipnport` 端口解析是否校验 `1024..=65535`？响应读取是否有 `<= 400 ms` 超时与 `<= 512 KiB` 硬上限防 OOM？
- **CLI 安全与防僵尸（P0/P1）**：Tier 2 CLI 是否严格限定白名单绝对路径（拒绝任意 `$PATH` 劫持）、仅在 Tier 1 失败且存在活跃 `utun` 时触发、运行在非阻塞后台线程并具备 `<= 1.5s` 硬超时 + `kill` + `wait` 防僵尸与并发单飞？
- **防 DERP 抢跑反噬（P0）**：是否已将 Tailscale `utun` IP 从盲目 `L0-LAN` 剥离？在默认 `auto` 模式下，当对端仅处于 `DERP` 时是否绝不抢赢原生 `L1–L5` 或物理同局域网 `L0-TB`/`L0-LAN`？冷洞 `disco` 唤醒是否有严格 `<= 1.2s` 预算且不卡死首帧？
- **防劣化门禁（P0）**：`--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 是否返回 **`exit 0`**？

### 3. `T2` · `VRTS1` 零服务端监听、公钥钉扎与加密移交（涉 `T2` 必查 · 极高危）
- **最小暴露面（P0）**：被控端 `listener.rs` 是否严格按已校验的本机 Tailscale `utun` IPv4/IPv6 绑定，**绝不绑定 `0.0.0.0` 或 `[::]`**？切换 `stop-service = Y` 或 `is_outgoing_only()` 时是否在 `< 200 ms` 内释放全部监听套接字？切网/关闭 Tailscale 时是否无 FD 泄漏？
- **防 UDP 放大与 DoS（P0）**：`VRTS1_HELLO` 是否校验 128B 最小长度使应答严格小于请求（数学杜绝放大）？是否实现每源 IP 限流与全局在途会话上限（`<= 16`）？每个合法会话是否独立分配临时 UDP 端口隔离多会话与 `VRI1`/`VRV1`？
- **零降级加密与公钥钉扎 Fail-Closed（P0）**：
  - 是否 100% 强制走 NaCl split-key 加密 + 标准 `LoginRequest` 密码/白名单/受信任设备鉴权，绝不走非安全明文 fallback？
  - 自动无感复用路径是否严格要求本地已有已验签的 `peer_sign_pk`？签名或 `peer_id` 不匹配是否立即断连？
  - 缓存写入是否仅允许 `is_secured() == true` 且经 `rs_pk` 或用户 TOFU 验签通过的会话？当已有 `peer_id` 的公钥发生变化时是否**绝对拒绝静默覆写**？
- **MTU 与数据面性能（P1）**：Tailscale `KcpStream` 是否使用 `KcpTuningProfile::VibeP2p` 且将 `mtu` 夹紧至 `<= 1160 B`（确保 `1280 B` `utun` MTU 下 `KCP + VRF1` 双栈零分片）？`VRTS1_ACCEPT` 是否正确回传被控端视角 `host_observed_ts_path`？
- **防劣化门禁（P0）**：`--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 是否返回 **`exit 0`**？

### 4. `T3` · 零服务端快路径整合与 Stage 2 `VRP2` 热切（涉 `T3` 必查）
- **真零服务端核验（P0）**：在热洞 `Direct` + 命中钉扎公钥缓存时，`Client::_start` 的 `600 ms` 优先窗胜出后是否**真正跳过 `vr/api` WSS 与 `hbbs` 启动**（0 我方服务器请求）？超时失败时非 `strict_tailscale` 模式是否无缝回退既有路径？
- **`strict_tailscale` 语义一致性（P0）**：开启 `strict_tailscale` 时，若对端 Tailscale 离线或不可达，是否明确报错且**绝不静默泄露流量到我方服务器**？
- **热切与退化安全（P1）**：Stage 2 `hbbr -> P2P/TS` 是否复用既有 3-way `VRP2`（`Prepare -> ACK -> Commit`）与 `stream.is_secured()` fail-closed 门禁，失败时旧 Relay 零中断？运行于 `P2P/TS` 途中退化为海外 `DERP` 时是否及时更新 HUD 状态且无乒乓抖动？
- **防劣化门禁（P0）**：`--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 是否返回 **`exit 0`**？

### 5. `T4` & `T5` · Flutter UI、双语、TOFU 交互与离线扫描安全（涉 `T4`/`T5` 必查）
- **诚实展示与视觉防回退（P0/P1）**：HUD 是否严格区分 `P2P · Tailscale`（翡翠绿）、`Tailscale · PeerRelay`（青绿）与 `Tailscale · DERP`（琥珀黄），绝不把 DERP 标为 P2P？全部新文件是否 100% `VibeL10n` 且 0 每帧 `BackdropFilter`（过 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）？
- **TOFU 与指纹变更弹窗（P0/P1）**：首次陌生直连确认窗是否清晰展示设备名、Tailscale 地址与 SHA-256 短指纹？指纹变更告警窗是否默认高亮「取消连接」？
- **受控离线扫描（P1 · `T5`）**：`VRTS1_DISCOVER` 是否有节点上限（`<= 64`）、`10s` 防抖、`30s` 冷却，且应答载荷 0 敏感凭据/邮箱/完整设备私钥暴露？

---

## 三、审查纪律与输出要求

- 严格执行 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**；
- **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁凑数**；
- 按固定 4 段输出：① 审查总结（结论、Task 与回归面）；② 红线核验矩阵；③ 证据边界表（已执行的只读命令、L1 防劣化结果 vs 待双 Mac 真机实测边界）；④ 发现明细（按 P0 → P1 → P2 排序，无发现则直出干净 `APPROVE`）。
