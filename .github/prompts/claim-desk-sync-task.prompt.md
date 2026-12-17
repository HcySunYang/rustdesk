---
description: "领取并交付 VibeRemote 跨 Mac「联动作息（Desk Sync：一键锁全桌 / 同步午休 / 同步勿扰）」专项任务（Phase 1M：D0 Figma 先行 / D1 / D2 / D3 / D4 / D5）：从 docs/viberemote/desk-sync/outline.md 逐项读取任务并对齐 spec.md 与 ui-ux-spec.md，严守 D0 Figma 敲定前置门禁 / 零改 hbb_common / 零新增 FRB / 零触碰 deploy 与 YangLao、CIT / 公开 Fork 零泄密（含 WoL MAC 零入日志） / 运行时 dlopen SACLockScreenImmediate 零私有符号硬链接 / 零 Full Disk Access 与不绕过 OS 密码 / 多源音频静音位掩码仲裁与 atexit 无锁恢复 / 三重防回声环路 / ActiveRemote 锁屏前强制切回本地 / 双语与零 BackdropFilter 红线，编排最小必要角色与 1+1 评审闭环、跑通分层测试与防劣化门禁并诚实汇报证据边界。Use when: 领取联动作息任务、开发 Desk Sync 任务、开发 D0/D1/D2/D3/D4/D5、claim-desk-sync-task。"
mode: agent
---

# 领取并交付 VibeRemote 联动作息专项任务：${input:phase:Task 编号或子切片，如 D0 / D1 / D2 / D3 / D4 / D4-flutter / D4-swift / D5（留空自动从 outline 领下一个未完成任务）}

你是 **VibeRemote CTO**。请按以下 5 步闭环，从 [outline.md](../../docs/viberemote/desk-sync/outline.md) 读取并完整交付 **「跨 Mac 联动作息（Desk Sync · Phase 1M）」** 任务：**${input:phase}**（支持单任务 `D0`–`D5`、多任务组合如 `D1+D2`，或子切片如 `D4-flutter` / `D4-swift`）。

---

## 1. 定向对齐真相源与前置门禁检查（先读再做，绝不越级抢跑）

1. **解析任务范围与前置依赖**：
   - 参数留空时，依次对照 [outline.md](../../docs/viberemote/desk-sync/outline.md) 任务全景表与 [roadmap.md](../../docs/viberemote/roadmap.md) `Phase 1M` 自动领取下一个 `[ ]` 未完成任务，并先向用户明确声明所领范围；
   - **严格拓扑依赖（🛑 硬前置门禁）**：
     - **`D0`（Figma 先行）** 为整个 Phase `1M` 研发硬前置——**启动 `D1`–`D5` 任何编码任务前，必须核实 `D0` 已在 Figma `WGLm5izQ0rOEUII8ELFRd2` 落地 `Section 05 · Desk Sync`（`D01`–`D02` Light/Dark）、完成截图走查、且已在 `roadmap.md`/`outline.md` 标为 `[x]`（获用户明确敲定）**；若 `D0` 未 `[x]`，严禁抢跑编码，应先执行或等待确认 `D0`（除非用户本轮明确指示跳过 `D0`）；
     - **`D1`** 依赖 `D0`（多源音频静音位掩码仲裁器 + macOS 原生作息原语）；
     - **`D2`** 依赖 `D1`（`KvmControl.desk_sync = 10` 双向协议、三重防环路协调器、双进程 IPC 与 `ActiveRemote` 安全联动）；
     - **`D3`** 依赖 `D2`（苹果官方 `Shortcuts` 勿扰执行器 + 预签名 `.shortcut` 一键导入脚手架 + 会议模式防忘关定时器）；
     - **`D4`** 依赖 `D0`, `D2`, `D3`（严格按 `D0` 定稿 Figma 画板还原菜单栏快捷区、工作台设置卡、`Carbon` 零权限全局热键、3 秒勿扰引导与顶部轻胶囊）；
     - **`D5`** 依赖 `D1`, `D2`, `D4`（同步午休立即熄屏 + 插电护电保活门禁 + 可选有线 WoL 兜底与双 Mac 全链路验收）；
     - 批内存在先后依赖时必须串行落地、逐段验绿后再衔接下一段。
2. **只读本阶段必读文档与实时源码**：
   - 必读：[outline.md](../../docs/viberemote/desk-sync/outline.md)（对应 Task 节）、[spec.md](../../docs/viberemote/desk-sync/spec.md)、[ui-ux-spec.md](../../docs/viberemote/desk-sync/ui-ux-spec.md)（涉 UI/Swift 必读）、[research.md](../../docs/viberemote/desk-sync/research.md)、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)、[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)；
   - 按改动面加读：涉 `src/**` / `libs/**` → [rust-macos.instructions.md](../instructions/rust-macos.instructions.md)；涉 `flutter/**` → [flutter-apple.instructions.md](../instructions/flutter-apple.instructions.md) 与 [macos-ui-spec.md](../../docs/viberemote/design/macos-ui-spec.md)；涉 `D2` 触碰 `connection.rs` → [anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)。
   - **Just-In-Time 核对实时源码**：逐一查看 `outline.md` 对应 Task「动手前必读源码」，严禁凭记忆假设接口、枚举值或字段号。

---

## 2. 严守联动作息七大红线与最小必要角色编排

### 2.1 七条不可突破红线（P0）

1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出（P0）**：
   - 协议扩展仅落在工作区 crate `libs/base/protos/message.proto`（`KvmControl.desk_sync = 10`）；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 导出或运行 `flutter_rust_bridge_codegen`；跨层通信全部复用 `LocalConfig` / `main_get_common` / `main_set_common` / `push_global_event("desk_sync_state", ...)` / 既有 `viberemote/host` `MethodChannel` 与 `src/ipc.rs::Data::DeskSync`。
2. **零改动 `deploy/`、阿里云三项目零侵入 & 公开 Fork 零泄密（P0）**：
   - 纯客户端专项，**0 `deploy/` 改动**，绝不触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - diff、测试、脚本与文档 **0 真实内网/公网 IP、0 真实 MAC、0 域名后缀、0 密码/Token/私钥**；`D5` 可选有线 WoL 缓存的 MAC 仅存用户本机 `LocalConfig`，**严禁写入任何日志、错误消息或诊断导出报告**。
3. **系统安全与零私有符号硬链接红线（P0 · `D1`/`D3` 必守）**：
   - **严禁**存储、缓存或回放用户 macOS 登录密码以绕过锁屏（解锁联动仅唤醒亮屏就绪，可自然配合 Apple Watch 解锁）；
   - **严禁**要求「完全磁盘访问权限 (Full Disk Access)」或修改 `~/Library/DoNotDisturb/DB/`；系统勿扰必须走 Apple 官方 `/usr/bin/shortcuts run` + 预签名幂等 `On/Off` 双指令，未装时自动降级纯静音零阻断；
   - `SACLockScreenImmediate` 必须走运行时 `dlopen` + `dlsym` 解析（Release 产物 `nm -u` 必须验证 0 私有符号硬链接），并具备释放修饰键后 `⌃⌘Q` 兜底。
4. **多源音频静音、隐私屏与电源保活 100% 可逆（P0 · `D1`/`D5` 必守）**：
   - 必须通过 `AudioMuteArbiter` 位掩码（`MUTE_OWNER_PRIVACY | MUTE_OWNER_LOCK_SYNC | MUTE_OWNER_MEETING`）统一接管扬声器快照：仅 `0 → 非 0` 捕获快照、仅 `非 0 → 0` 恢复、`was_muted == 1` 永不误开声；
   - 锁屏时序严格遵循「先占 `MUTE_OWNER_LOCK_SYNC` 坑 → 再 `turn_off_before_lock_any()` 退隐私屏（零闪响）→ 再锁屏」；`MUTE_OWNER_LOCK_SYNC` 仅在本机自身解锁时释放；
   - `Drop` 与 `atexit`（`connection_shutdown_hook`）必须无锁静默恢复扬声器静音并释放 `IOPMAssertion`（零 `NSLog`、零 `dispatch_sync`）；
   - 电源保活仅允许 `IOPMAssertionTypePreventUserIdleSystemSleep`（允许熄屏省电），且严格受插电/电量 `>= 20%`/宽限到期看门狗约束，永不阻睡系统关机/合盖或耗干笔记本电池。
5. **三重防回声环路 & `ActiveRemote` 防锁死（P0 · `D2` 必守）**：
   - 必须完整实现 `seen_event_ids`（64 槽 LRU）+ `hops >= 1` 禁转发 + 分动作单调时钟抑制窗（锁屏/解锁/勿扰）；
   - 主控端执行锁屏/午休前若处于 Input Share `ActiveRemote` 态，**必须先切回 `ActiveLocal`** 恢复本地光标关联与停用吞键，绝不在隐藏光标/吞键态下锁屏；
   - 主动锁全桌必须「先发 + 最多 `180 ms` 等 `DESK_SYNC_ACK` → 再锁本机」，离线/弱网绝不卡死本机锁屏；
   - 被控端 GUI ↔ `--server` 严格单发送权，绝不重复广播。
6. **最小侵入、零影响既有视频远控与防劣化门禁（P0）**：
   - 新增 Rust 核心收敛于 `src/vibe_desk_sync/` 与 `src/platform/macos_desk_sync.mm`；普通视频远控、`Input Share` 鼠标热路径、非 macOS 路径与旧版对端（`<= 1.5.29`）100% 零回归；
   - `D2`（触及 `src/server/connection.rs`）交付前**必须**运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 且返回 **`exit 0`**（`exit 1` 硬阻断；`exit 2` 须平稳重跑绝不当 PASS；严禁 `--write-baseline`）。
7. **Rust/Tokio 非阻塞纪律 & Flutter 双语/零 `BackdropFilter`**：
   - 生产 Rust 0 `unwrap()`/`expect()`、0 持锁跨 `.await`、0 异步内 `sleep`/`block_on`；任何 OS 回调（`NSDistributedNotificationCenter` / `CGEventTap` / 电源通知）严禁直接执行 `/usr/bin/shortcuts`、`pmset` 或阻塞 I/O，必须走独立有界 worker + 超时兜底（`<= 5s`）；
   - Flutter 100% 双语走 `VibeL10n`（`vibe_strings_desk_sync.dart`，过 `vibe_l10n_guard_test.dart`）、所有浮层/胶囊/弹层 **0 `BackdropFilter`**（过 `vibe_legacy_ui_guard_test.dart`）、复用既有 `NSStatusItem` 不新增第二个菜单栏图标、热键录键器严禁覆盖 `⌃⌥⌘Esc` 与 `⌃⌘Q`。

### 2.2 最小必要角色编排

- **`D0`（Figma 先行）**：CTO 直接通过 Figma MCP（`use_figma` / `get_variable_defs` / `get_screenshot`）在 `WGLm5izQ0rOEUII8ELFRd2` 落地 `Section 05 · Desk Sync`（`D01`–`D02` Light/Dark）并回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`（**0 生产代码改动**），先置 `[~]` 交付用户走查，获用户明确敲定后再置 `[x]`。
- **`D1`**：`Senior Core Engineer` 实现 → **VibeRemote Architect** 独立只读主审。
- **`D2`**：`Senior Core Engineer` 实现 → **VibeRemote Architect** 独立只读主审。
- **`D3`**：`Senior Core Engineer` + `Senior Client Engineer` 协同（Shortcuts 预签名构建脚本、包内打包与 Latest-Wins 执行器/防忘关定时器）。
- **`D4`**：`Senior Client Engineer`（`D4-flutter` + `D4-swift`，必要时 CTO 补极薄 Rust 胶水）。
- **`D5`**：`Senior Core Engineer` + `Senior Client Engineer` 协同收敛。

---

## 3. 编码与分层测试门禁

按改动面执行最小覆盖集并全部通过：
1. **Rust 改动**：
   - `cargo test --offline -p base`（涉 `libs/base`）、`cargo test --offline --lib`（含 `vibe_desk_sync` 与 `privacy_mode::macos` 全量既有单测）；
   - `cargo check --offline --bin service` & `cargo check --offline --features flutter --lib`；
   - `D1` / 涉 `macos_desk_sync.mm` 时核验 Release 产物 `nm -u` 确认 `SACLockScreenImmediate` 不在未定义符号表（0 私有符号硬链接）；
   - `D2`（触及 `connection.rs`）必须运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 并附 Markdown Diff 与 `exit 0` 结论。
2. **Shortcuts 脚本 / Flutter / Swift / ObjC++ 改动**：
   - 涉 `scripts/build-desk-sync-shortcuts.sh` 时运行 `bash -n` 与 `shellcheck`，并实测产出的 `.shortcut` 可被 macOS 正常识别；
   - `flutter analyze --no-pub`（新增文件 0 issues，修改文件 0 errors / 0 warnings）；
   - `flutter test --no-pub`（含新增单测/Widget 测及 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart`）；
   - 涉 `macos_desk_sync.mm` / `MainFlutterWindow.swift` / 包内 `.shortcut` 时运行 `./scripts/build-macos-dev.sh --release --test`（纯 Flutter/Swift 可用 `--release --skip-cargo --test`），确认 `codesign --verify --deep --strict` 与 `--version` 通过。
3. **红线自查**：`git submodule status` 核验 `libs/hbb_common` 洁净；核验 0 `deploy/` 改动、0 新增 FRB、0 敏感信息残留。

---

## 4. 回归面收敛与 1+1 评审闭环

1. 逐文件做最小侵入复核（`AGENTS.md` Mandatory regression-surface check），确认普通远控、`Input Share`、`privacy_mode::macos`、非 macOS 与旧端路径零回归。
2. **`D1` / `D2` 必须委派 `VibeRemote Architect` 做 1 轮只读主审**（明确声明「允许且鼓励输出 `0 发现 / APPROVE`，严禁凑数」），最多 `1 轮主审 + 1 轮整改复核`，0 P0 且真实缺陷清零即结项。

---

## 5. 留痕与诚实交付

1. 同步更新 [roadmap.md](../../docs/viberemote/roadmap.md)（`Phase 1M` 对应 Task 状态与简明交付摘要）及 [outline.md](../../docs/viberemote/desk-sync/outline.md) 任务全景表状态。
2. 清晰汇报 **三层证据边界**：
   - **自动化测试、编译、符号校验与防劣化跑分 Diff（若适用）**：逐条给出真实命令与结果；
   - **回归面声明**：列出触碰的既有文件与既有路径及必要性；
   - **未验证边界与双 Mac 真机实测清单**：如实列出待真机（Mac mini + MacBook Pro）实测验证项（含锁一台锁全桌、退隐私屏+静音零闪响、指纹解锁唤醒亮屏、3 秒导入勿扰快捷指令、`⌃⌥M` 双机静音+勿扰、同步午休熄屏与拔电护电表现）。
3. ⛔ **全程禁止执行 `git add` / `git commit` / `git push`、任何阿里云 `--apply` 命令或 TestFlight 上传命令**。
