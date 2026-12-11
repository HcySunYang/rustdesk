---
description: "领取并交付 VibeRemote macOS 客户端极致化与超越 UU 远程专项任务（Phase 1J：C1 / C2 / C3 / C4 / C5 / C6 / C7）：从 client-excellence-outline.md 逐项读取任务并对齐 client-excellence-spec.md，严守零改 hbb_common / 零新增 FRB / 零触碰 deploy 与 YangLao、CIT / 公开 Fork 零泄密 / 坐标与系统状态可恢复及加密不变量、编排最小必要角色与 1+1 评审闭环、跑通分层测试并输出回归面与双 Mac 真机实测清单。Use when: 领取客户端极致化任务、超越 UU 任务、开发 C1/C2/C3/C4/C5/C6/C7、claim-client-task。"
mode: agent
---

# 领取并交付 VibeRemote 客户端极致化任务：${input:phase:Task 编号或子切片，如 C1 / C1-core / C1-ui / C2 / C3 / C4 / C5 / C5-input / C5-cursor-hidpi / C6 / C6-dnd-tray / C6-wake-reconnect / C7（留空自动从 outline 领下一个未完成任务）}

你是 **VibeRemote CTO**。请按以下 5 步闭环，从 [client-excellence-outline.md](../../docs/viberemote/client-excellence-outline.md) 读取并完整交付 **「macOS 客户端极致化与超越 UU 远程专项（Phase 1J）」** 任务：**${input:phase}**（支持单个 Task `C1`–`C7`、多 Task 组合如 `C2+C3`，或子切片如 `C1-core` / `C1-ui` / `C5-input` / `C5-cursor-hidpi` / `C6-dnd-tray` / `C6-wake-reconnect`）。

---

## 1. 定向对齐真相源与前置门禁检查（先读再做，绝不越级抢跑）

1. **解析任务范围与前置依赖**：
   - 支持单任务（`C1`–`C7`）、多任务组合（逗号 / 空格 / `+` 分隔）及子切片；
   - 参数留空时，依次对照 [client-excellence-outline.md](../../docs/viberemote/client-excellence-outline.md) 任务全景表与 [roadmap.md](../../docs/viberemote/roadmap.md) `Phase 1J` 自动领取下一个 `[ ]` 未完成任务，并先向用户明确声明所领范围；
   - **严格前置依赖**：
     - 启动 **`C3`**（弱中继极限优化）前，须确认 **`C2`**（`VRI1×VideoQoS` 拥塞修复 + KCP/FEC Pacing）已完成并通过验收（共享 `connection.rs`/`video_qos.rs`，防冲突返工）；
     - 启动 **`C4` / `C5` / `C6`** 前，须确认 **`C1`**（Wave 1 快赢止血包，含 P3 原彩、删除 `sleep(10ms)`、控制中心 HiDPI 修复与 `+` 按钮门控）已落地；
     - 启动 **`C7`**（`CGVirtualDisplay` 虚拟扩展屏）前，须确认 **`C1`** 与 **`C5`**（HiDPI/坐标契约）已就位；
     - 批内存在先后依赖时严格按拓扑顺序串行落地，每段自检后再衔接下一段。
2. **只读本阶段必读文档与实时源码**：
   - 必读：[client-excellence-outline.md](../../docs/viberemote/client-excellence-outline.md)（对应 Task 节）、[client-excellence-spec.md](../../docs/viberemote/client-excellence-spec.md)（对应 §2 红线与 §3.x 设计）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)、[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)；
   - 按改动面加读对应 SSOT（只读涉及的层，不多读）：
     - 涉 `src/**` / `libs/scrap/**` / `libs/enigo/**` / `libs/base/**` → [rust-macos.instructions.md](../instructions/rust-macos.instructions.md)；
     - 涉 `flutter/**` → [flutter-apple.instructions.md](../instructions/flutter-apple.instructions.md) 与 [macos-ui-spec.md](../../docs/viberemote/design/macos-ui-spec.md)；
     - 涉 `C2` / `C3` / `C4` 流媒体与传输 → [low-latency-spec.md](../../docs/viberemote/low-latency-spec.md) 与 [p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)。
   - **Just-In-Time 核对实时源码**（绝不凭记忆猜接口）：按 `client-excellence-outline.md` 对应 Task 的「动手前必读源码」逐一核对当前实现后再落方案。

---

## 2. 严守客户端极致化七大红线与最小必要角色编排

### 2.1 七条不可突破红线（逐条落实）

1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出（P0）**：
   - **绝不擅自修改 `libs/hbb_common` 子模块**、绝不魔改 `kcp-sys`（如 `C3` 涉及 `libs/hbb_common/src/websocket.rs:206` `disable_nagle = false`，优先在主仓寻找零侵入方案；确需 1 行子模块补丁时须停下先向用户汇报决策）；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层通信全部复用既有 `OptionMessage` / `LocalConfig` / `Config` / `update_quality_status` / `main_get_common` / `main_set_common` / `push_global_event` / `viberemote/host` `MethodChannel` 或独立 `#[no_mangle] pub extern "C"` 符号。
2. **零改动 `deploy/`、阿里云三项目零侵入 & 公开 Fork 零泄密（P0）**：
   - `C1`–`C7` 为纯客户端任务，**0 `deploy/` 改动**，严禁触碰阿里云宿主机 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - diff、测试夹具与文档中 **0 真实公网 IP、0 真实主域后缀、0 设备 ID、0 密码/Token/私钥**。
3. **macOS 系统状态绝对可恢复不变量（P0 · `C1`/`C5`/`C7` 必守）**：
   - `C1` 暴露 `LaunchDaemon`/`LaunchAgent` 安装入口时，确保文案如实区分「锁屏/重启可达」与「FileVault 重启解锁前 OS 物理限制」，且卸载路径干净；
   - `C5` `CapsLock` 透传绝不能破坏本地 `⌃⌥Esc` 逃逸与 `GrabState::Wait` 复位，绝不能把本地键盘锁死；自动 HiDPI 匹配必须依托 `CHANGED_RESOLUTIONS` 保障正常/异常断连 100% 还原原物理模式；
   - `C7` `CGVirtualDisplay` 必须使用运行时 `NSClassFromString` 容错（不支持的系统绝不崩溃），且正常关闭、异常断连、`SIGTERM` 与 `atexit` 静默兜底必须 100% 销毁虚拟屏，绝不遗留幽灵显示器、绝不污染物理屏 `CHANGED_RESOLUTIONS`。
4. **端到端加密、防 DoS 与坐标守恒不变量（P0 · `C2`/`C3`/`C4`/`C5`/`C7` 必守）**：
   - `C2` 修复 `VRI1 × VideoQoS` 时，严禁削弱 `VRI1` 的 `secretbox` AEAD 鉴权、方向域隔离、64-bit 防重放窗口与 `rseq` 防粘键保序；`FecDecoder` 扩容至 `128` 组仍须保持严格有界内存上限防 DoS；
   - `C3` 放宽 S2 自动 1× 逻辑采集至 `>= 2560` 及 `C5` 修复 `Original 1:1`/Retina 光标缩放时，必须原子守恒 `DisplayInfo.width / DisplayInfo.scale == logical_width`、`DisplayInfo.height / DisplayInfo.scale == logical_height` 与多屏逻辑 `origin (x, y)`，保证点击/拖拽/选字 0 偏移；
   - `C4` 移除 S5 `IOSurfaceLock` + 全帧 CPU 哈希时，必须用 `SCStreamFrameInfoDirtyRects` 严格保活静止画面 0 码率停编，且截屏与 CPU 回退路径保持安全加锁。
5. **100% 向后兼容 & 不返工已强模块（P1）**：
   - 严守 [client-excellence-spec.md §2.2](../../docs/viberemote/client-excellence-spec.md#22-明确非目标non-goals) Non-Goals：不重写 S5 客户端解码/Metal 渲染管线、不重写 `L0–L5` 打洞状态机、不引入游戏 144Hz/手柄或非 Apple 平台代码；
   - 所有协议/选项扩展对旧版对端 100% 优雅降级，非 macOS 路径与 `feature off` 路径 0 回归。
6. **Rust / Tokio 并发纪律与最小侵入性**：
   - 严守 `AGENTS.md`：生产代码零 `unwrap()`/`expect()`（测试/锁中毒除外）、零持锁跨 `.await`、零异步内 `block_on`/`std::thread::sleep`、每包/每帧/每输入路径严禁无节流 `debug!`/`info!`（仅用 `log::trace!` 或 `throttled_log!`）；
   - `C1`/`C3`/`C6` 涉 `tokio::select!` 通道分支必须妥善处理 `None` 关闭防 100% CPU 空转，涉网络 I/O 必须有界超时。
7. **双语零硬编码中文 & 远控浮层零 `BackdropFilter`**：
   - 任何新增 Flutter 文案 100% 双语接入 `VibeL10n` 并通过 `vibe_l10n_guard_test.dart`；任何远控弹层/投放层/重连胶囊/卡片严禁每帧 `BackdropFilter` 并通过 `vibe_legacy_ui_guard_test.dart`。

### 2.2 按 Task 最小必要角色编排（先锁契约、再分互不重叠文件边界）

- **开工前由 CTO 锁死跨层契约**：冻结本 Task 涉及的配置键、事件/能力标志（如 `support_virtual_display`、`vibe-auto-match-hidpi`、`vibe-caps-lock-passthrough`）、Swift `viberemote/host` 方法名，再派发实现。
- **`C1`（Wave 1 快赢包）**：`Senior Core Engineer`（`C1-core`：`macos_sck.mm`/`macos_vt_zerocopy.mm`/`vpxcodec.rs`/`vibe_config.rs`/`connection.rs`/`client.rs`）+ `Senior Client Engineer`（`C1-ui`：`vibe_local_settings_panel.dart`/`vibe_control_center.dart`/`input_model.dart`/`multi_window_manager.dart`/`remote_tab_page.dart`/`vibe_home_workbench.dart`/`vibe_display_tab_bar.dart`），互不重叠可并行。
- **`C2`（P2P 拥塞修复 + Pacing）**：`Senior Core Engineer` 独立闭环。
- **`C3`（弱中继客户端极限优化）**：`Senior Core Engineer` 独立闭环。
- **`C4`（真零拷贝采集 + 码率解锁）**：`Senior Core Engineer` 独立闭环。
- **`C5`（Mac 原生操控手感超越包）**：`Senior Core Engineer`（`C5-input` 后端：`enigo/macos_impl.rs`/`input_service.rs`/`keyboard.rs`/`macos.rs` 光标）+ `Senior Client Engineer`（`C5-cursor-hidpi` 前端：`input_model.dart`/`model.dart`/`remote_page.dart`/`vibe_control_center.dart`/`vibe_local_settings_panel.dart`）。
- **`C6`（原生桌面工作流升级）**：`Senior Client Engineer`（`C6-dnd-tray`：画布拖放 + Swift `NSStatusItem` + 窗口几何 + 非阻断重连胶囊）+ `Senior Core Engineer`（`C6-wake-reconnect`：`macos.mm` 唤醒监听 + `signaling.rs` 超时重连 + `rendezvous_mediator.rs`）。
- **`C7`（`CGVirtualDisplay` 虚拟扩展屏）**：`Senior Core Engineer`（`macos_virtual_display.mm`/`macos.rs`/`virtual_display_manager.rs`/`display_service.rs`）+ `Senior Client Engineer`（`vibe_display_tab_bar.dart` `+` 按钮正式交互与双语）。

---

## 3. 编码与分层测试门禁

按本次实际改动面运行最小覆盖集合并全部通过（绝不删改无关既有测试绕过失败）：

1. **Rust 核心测试（涉 `src/**` / `libs/**` 必跑）**：
   - `cargo test --offline --lib`（覆盖本 Task 全部新增逻辑与高危负例）；
   - 涉 `libs/scrap/**` 加跑 `cargo test --offline -p scrap --lib`；涉 `libs/base/**` 加跑 `cargo test --offline -p base`；涉 `libs/enigo/**` 加跑 `cargo check --offline -p enigo`；
   - `cargo check --offline --bin service` & `cargo check --offline --features flutter --lib`（确认后台服务与 Flutter 绑定双目标编译零新增告警）。
2. **Flutter 客户端测试（涉 `flutter/**` 必跑）**：
   - `flutter analyze --no-pub`（新增文件 0 issues，修改文件 0 errors / 0 warnings）；
   - `flutter test --no-pub`（包含新增单测/Widget 测及 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 双防回退门禁）。
3. **macOS Release 集成验证（涉 Swift / Objective-C++ 修改如 `C1`/`C4`/`C5`/`C6`/`C7` 必跑）**：
   - `./scripts/build-macos-dev.sh --release --test`（或纯 Flutter/Swift 改动跑 `--release --skip-cargo --test`），确认 `VibeRemote.app` 编签、`codesign --verify --deep --strict` 与 `--version` 通过。
4. **工程边界与防泄密自查**：
   - `git submodule status` 核验 `libs/hbb_common` 洁净；核验 `git status` 0 `deploy/` 意外改动；对 `git diff` 与未跟踪文件核验 0 敏感信息残留。

---

## 4. 回归面收敛与 1+1 评审闭环

1. **强制回归面最小化复查**（遵守 `AGENTS.md` Mandatory regression-surface check）：逐文件复核既有代码改动，回退非必需重构，确保「特性关闭 / 旧版对端 / 非 macOS」100% 走原路径。
2. **1 + 1 评审治理**（遵守 [CTO Review Governance](../agents/cto.agent.md#review-governance反内卷与-kiss-守门) 与 [code-review](../skills/code-review/SKILL.md)）：
   - **`C2`**（涉 `VRI1`×`VideoQoS` 拥塞闭环与 KCP/FEC 流量整形）、**`C3`**（涉中继核心发送循环与反压解耦）、**`C7`**（涉私有 `CGVirtualDisplay` API 运行时安全与生命周期销毁）**必须**委派 **VibeRemote Architect** 做 1 轮只读主审（委派时声明「允许且鼓励输出 `0 发现 / APPROVE`，严禁凑数」）；`C5` 如改动 `rdev::grab` 抓键路径建议按需请 Architect 复核本地逃逸安全；
   - 最多 1 轮主审 + 1 轮整改复核，0 P0 且真实缺陷清零即果断结项。

---

## 5. 留痕与诚实交付

1. 同步更新 [roadmap.md](../../docs/viberemote/roadmap.md)（`Phase 1J` 对应 Task 状态与精简结果摘要；完成 `C7` 时同步勾选原 `1.11`）及 [client-excellence-outline.md](../../docs/viberemote/client-excellence-outline.md) 任务全景表状态；如经用户确认调整设计口径，同步回填 [client-excellence-spec.md](../../docs/viberemote/client-excellence-spec.md)（绝不把排错流水账写入 Spec）。
2. 向用户输出简洁交付摘要，严格区分 **三层证据边界**：
   - **自动化测试与静态门禁**：逐条列出实际执行的命令与通过结果；
   - **回归面声明**：明确列出修改了哪些既有文件与既有运行时路径，以及每处改动的必要性；
   - **未验证边界与双 Mac 真机实测清单**：对照 `client-excellence-outline.md` 如实列出尚待双 Mac 真机实测验证的定量指标与交互场景。
3. ⛔ **全程禁止执行 `git add` / `git commit` / `git push`、任何阿里云 `--apply` 线上变更命令或 TestFlight 上传命令**。
