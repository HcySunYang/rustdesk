# VibeRemote · 跨 Mac「联动作息（Desk Sync）」执行大纲（Agent Outline · Phase 1M）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**设计（Task `D0` → `D5`，严格遵循「**`D0` Figma 先行敲定 → 再启动 `D1`–`D5` 编码研发**」门禁），覆盖 [spec.md](./spec.md) 与 [ui-ux-spec.md](./ui-ux-spec.md) 锁定的全量能力。  
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt [claim-desk-sync-task.prompt.md](../../../.github/prompts/claim-desk-sync-task.prompt.md)（传入 `D0`–`D5`、组合如 `D1+D2`，或子切片如 `D4-flutter` / `D4-swift`，留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt [review-desk-sync-task.prompt.md](../../../.github/prompts/review-desk-sync-task.prompt.md)。  
> **前置基线**：`Phase 1L`（Input Share `K1`–`K6`）已落地零视频轻量加密长连接与 `KvmControl` 信道。  
> **权威关联**：[spec.md](./spec.md)（工程与协议 SSOT）· [ui-ux-spec.md](./ui-ux-spec.md)（产品与 UI/UX SSOT）· [research.md](./research.md)（技术实证与 D1–D5 决策）· [roadmap.md](../roadmap.md)（状态 SSOT）· [AGENTS.md](../../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **先读实时源码再动手**：动笔前必须逐一核查对应 Task「动手前必读源码」。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁改动 `deploy/**` 或触碰阿里云既有生产项目 `YangLao` 与 `SunnyNest (CIT)`；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块、严禁向 `src/flutter_ffi.rs` 新增 FRB 导出或重跑 `flutter_rust_bridge_codegen`；
   - ⛔ 严禁提交任何真实内网/公网 IP、真实 MAC 地址、密码、Token、私钥，严禁在日志/诊断报告打印 WoL MAC 或完整凭据；
   - ⛔ 严禁硬链接私有框架符号（`SACLockScreenImmediate` 必须走 `dlopen`+`dlsym` 运行时解析，`nm -u` 零私有符号）、严禁要求 Full Disk Access、严禁存储/回放用户系统登录密码；
   - ⛔ 严禁破坏多源静音与隐私屏可逆性（`was_muted == 1` 永不误开声、`Drop`+`atexit` 必无锁静默恢复、电池态/低电量必释放 `IOPMAssertion`）；
   - ⛔ 严禁在浮层引入每帧 `BackdropFilter`，严禁引入硬编码中文（必须走 `VibeL10n` 并过 `vibe_l10n_guard_test.dart`）。
3. **Figma 先行 & 增量闭环**：先完成 `D0` Figma 画板敲定，再解锁编码；完成 `D1 + D2` 即实现底层「锁一台锁全桌 + 隐私屏联动 + 无损静音 + 解锁亮屏」核心闭环；`D3` 补齐 3 秒预签名勿扰快捷指令；`D4` 完成菜单栏/工作台 UI 与全局热键；`D5` 补齐同步午休熄屏、插电保活门禁、可选有线 WoL 与双 Mac 全链路验收。Architect 必审节点严格 `1 轮主审 + 1 轮整改复核`。

---

## 任务全景与拓扑依赖（`D0` → `D5`）

| 任务 ID | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`D0`** | **Figma 先行：联动作息全交互视觉画板设计（`D01`–`D02` Light/Dark）与视觉敲定** | **Wave 0 · P0 (硬前置)** | 无 | CTO + Senior Client Engineer | 否（用户视觉签字） | `[x]` |
| **`D1`** | macOS 原生作息原语（`dlopen` 真锁屏 / IOKit 亮屏 / 锁屏监听 / 电源查询）+ 多源音频静音位掩码仲裁器 | **Wave 1 · P0 (核心)** | `D0` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`D2`** | `KvmControl.desk_sync` 双向协议、三重防环路协调器、双进程 IPC 与 `ActiveRemote` 安全联动 | **Wave 1 · P0 (核心)** | `D1` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`D3`** | 苹果官方 `Shortcuts` 勿扰执行器 + 预签名 `.shortcut` 一键导入脚手架 + 会议模式防忘关定时器 | **Wave 2 · P0** | `D2` | Senior Core + Client Engineer | 否（按需） | `[x]` |
| **`D4`** | 菜单栏「联动作息」快捷区、工作台设置卡、`Carbon` 零权限全局热键、3 秒勿扰引导与顶部轻胶囊 | **Wave 2 · P0** | `D0`, `D2`, `D3` | Senior Client Engineer（+ 少量 Swift） | 否（按需） | `[x]` |
| **`D5`** | 同步午休立即熄屏 + 插电护电保活门禁 + 可选有线 WoL 兜底 + 双 Mac 全链路验收 | **Wave 3 · P1** | `D1`, `D2`, `D4` | Senior Core + Client Engineer | 否（按需） | `[x]` |

---

## Task `D0` · Figma 先行：联动作息视觉画板设计与敲定（Wave 0 · P0 · 研发硬前置）

- **前置依赖**：无 ｜ **建议角色**：`VibeRemote CTO` / `VibeRemote Senior Client Engineer`（0 生产代码改动）｜ **参考规格**：[ui-ux-spec.md §1–§5](./ui-ux-spec.md) · [macos-ui-spec.md](../design/macos-ui-spec.md)
- **核心交付清单**：
  1. 在 `WGLm5izQ0rOEUII8ELFRd2` `Section 04` 下方 `120px` 新建 **`Section 05 · Desk Sync (D01–D02)`**；
  2. 100% 复用 `VibeGlass Semantic` Light/Dark 变量落地 4 块 `1440 × 900` 高保真画板：
     - **`D01` / `D01-Dark`**：`NSStatusItem` 菜单栏「联动作息」快捷区（平时态 & 会议倒计时态）+ 5 态顶部轻胶囊标本；
     - **`D02` / `D02-Dark`**：星港工作台「联动作息」设置卡（同步方向 / 锁屏与唤醒 / 电源保活 / 全局热键 / 勿扰就绪双态）+ 「3 秒一键启用系统勿扰」引导弹层；
  3. 逐张 `get_screenshot` 视觉自检（0 裁切、0 重叠、对比度达标、0 真实 IP/敏感信息），回填 `node-id` 至 [ui-ux-spec.md](./ui-ux-spec.md) 与 [macos-ui-spec.md](../design/macos-ui-spec.md) 并获用户视觉签字。
- **验收标准（DoD）**：
  - [x] 4 块画板（`D01`/`D01-Dark`、`D02`/`D02-Dark`）均已写入 `WGLm5izQ0rOEUII8ELFRd2` `Section 05`（`90:1253`，`y=13007`）且零碰撞既有画板、逐张截图自检并修复透明容器/纵向高度/键帽字形全部通过；
  - [x] `node-id` 索引已回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`；0 生产代码改动；
  - [x] 已获用户明确视觉敲定（`2026-12-17` 已签字置 `[x]`，正式解锁 `D1`–`D5` 研发）。

---

## Task `D1` · macOS 原生作息原语 + 多源音频静音位掩码仲裁器（Wave 1 · P0）

- **前置依赖**：`D0` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §4.1, §4.2](./spec.md)
- **动手前必读源码**：
  - `src/platform/macos.mm`（`MacCaptureAndMuteDefaultOutput` / `MacRestoreOutputMute` / `StartWorkspaceWakeMonitor`）
  - `src/privacy_mode/macos.rs`（`MacPrivacyController` / `ACTIVE_AUDIO_MUTE_SNAPSHOT` / `turn_off_before_lock_any`）
  - `src/server/input_service.rs`（`lock_screen()`）
  - `src/platform/macos_virtual_display.mm`（参考零私有符号硬链接的运行时解析与 `nm -u` 校验范式）
- **核心交付清单**：
  1. **多源静音仲裁器 `src/vibe_desk_sync/audio_arbiter.rs`**：
     - 落地 `MUTE_OWNER_PRIVACY` / `MUTE_OWNER_LOCK_SYNC` / `MUTE_OWNER_MEETING` 位掩码仲裁器，唯一持有一份 `MacAudioMuteSnapshot`；
     - `src/privacy_mode/macos.rs` 接入 `AudioMuteArbiter`（完全保留原有隐私屏行为与 11 项既有单测，零回归），确保「占 `LOCK_SYNC` 坑 → 退隐私屏 → 锁屏」全程零闪响、`was_muted == 1` 永不误开声、`atexit` 无锁静默恢复；
  2. **原生桥接 `src/platform/macos_desk_sync.mm` + `build.rs` + `src/platform/macos.rs`**：
     - `MacDeskSyncLockScreenImmediate()`：`dlopen` + `dlsym("SACLockScreenImmediate")` 首选 + 释放修饰键后 `⌃⌘Q` 兜底（验证 `nm -u` 0 私有符号）；
     - `MacDeskSyncWakeDisplay()`：`IOPMAssertionDeclareUserActivity(kIOPMUserActiveLocal)` 零子进程亮屏；
     - `MacDeskSyncStartObserver(cb)`：`NSDistributedNotificationCenter` 监听 `screenIsLocked` / `screenIsUnlocked` / `_NSDoNotDisturb*` + `CGSessionCopyCurrentDictionary()` 初态读取；
     - `MacDeskSyncIsOnAcPower()` / `MacDeskSyncBatteryPercent()` + 有界 `IOPMAssertionTypePreventUserIdleSystemSleep` 创建/释放原语。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖三源静音交叉获取/释放、`was_muted==1` 保护、隐私屏+锁屏无缝衔接、静态 `atexit` 恢复与 `privacy_mode::macos` 全量既有单测通过（`vibe_desk_sync` `12/12`、`privacy_mode::macos` `11/11`、`--lib` `620/620`）；
  - [x] Release 产物 `nm -u` / `otool -L` 确认零私有符号硬链接（`SACLockScreenImmediate` 与 `PrivateFrameworks`/`login.framework` 均 `0` 匹配）；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿，并闭合 Architect `P1-1`（显式 `DeliverImmediately` 挂起策略）通过 **VibeRemote Architect** 1+1 评审（0 P0 / 0 P1 / 0 P2 `APPROVE`）。

---

## Task `D2` · 双向加密协议、三重防环路协调器、双进程 IPC 与 `ActiveRemote` 安全联动（Wave 1 · P0）

- **前置依赖**：`D1` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §3.1–§3.3, §4.4, §4.5](./spec.md)
- **动手前必读源码**：
  - `libs/base/protos/message.proto`（`KvmControl` field 1..9）、`libs/base/src/config/keys.rs`
  - `src/server/connection.rs`（`misc::Union::KvmControl` 分发）、`src/vibe_kvm/{session,host,engine}.rs`、`src/platform/macos_kvm.mm`
  - `src/ipc.rs`、`src/flutter_ffi.rs`（`main_get_common`/`main_set_common`）
- **核心交付清单**：
  1. **协议与配置键**：`message.proto` 新增 `DeskSyncAction` / `DeskSyncPayload` 挂入 `KvmControl.desk_sync = 10`；`keys.rs` 注册 `OPTION_VIBE_DESK_SYNC_CONFIG_JSON` 与 `OPTION_VIBE_DESK_SYNC_WOL_CACHE_JSON`（统一落 `LocalConfig`）；
  2. **核心协调器 `src/vibe_desk_sync/coordinator.rs`**：
     - 三重防环路（`seen_event_ids` 64 槽 LRU + `hops >= 1` 禁转发 + 分动作单调时钟抑制窗）；
     - 主动「一键锁全桌」先发等 ACK（上限 `180 ms`）再锁本机；
     - 建连自动双向互换 `DESK_SYNC_CAPABILITIES`（上报能力位掩码与当前会议/勿扰态，不强制覆盖对端）；
     - 本机解锁（`com.apple.screenIsUnlocked`）时自动释放自身 `MUTE_OWNER_LOCK_SYNC` 并向对端发送 `DESK_SYNC_WAKE_READY`；
  3. **安全联动与双进程闭环**：
     - 主控端执行锁屏前若处于 `ActiveRemote`，必须先切回 `ActiveLocal` 恢复光标与停止吞键，防锁死；
     - `macos_kvm.mm` 在 `ActiveRemote` 态支持无锁识别并拦截 Desk Sync 全局热键；
     - `src/ipc.rs` 新增 `Data::DeskSync(String)` 贯通被控端 GUI ↔ `--server` 进程（单发送权防重复广播）；
     - `src/flutter_ffi.rs` 在 `main_get_common`/`main_set_common` 挂载 `desk_sync_*` 薄钩子并经 `push_global_event("desk_sync_state", ...)` 推送快照（0 新增 FRB）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖三重防环路、先发等 ACK 与 180ms 超时、同步方向门禁、旧端忽略 field 10 兼容、`ActiveRemote` 锁屏前强制切回本地、双进程单权威交接与 `session_gen` 代际门禁（`base` `25/25`、`vibe_desk_sync` `26/26`、`--lib` `635/635`）；
  - [x] `cargo test --offline -p base`、`cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] 因触及 `connection.rs`，运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**（`ALL GATES PASS`，PASS=`12`/FAIL=`0`）；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（第 1 轮闭合 `P1-1` 双进程单权威/跨进程静音交接与 `P2-1` `session_gen` 校验，终审 `APPROVE` 0 P0 / 0 P1 / 0 P2）。

---

## Task `D3` · 苹果官方 `Shortcuts` 勿扰执行器 + 预签名导入脚手架 + 会议模式防忘关（Wave 2 · P0）

- **前置依赖**：`D2` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **参考规格**：[spec.md §4.3, §4.4(4)](./spec.md)
- **核心交付清单**：
  1. **预签名 `.shortcut` 构建脚本与包内集成**：新增 `scripts/build-desk-sync-shortcuts.sh`，使用 `plutil` + `/usr/bin/shortcuts sign --mode anyone` 生成 `VibeRemote Focus On.shortcut` 与 `VibeRemote Focus Off.shortcut`（含零私钥核验），由构建脚本打入 `VibeRemote.app/Contents/Resources/shortcuts/`；
  2. **Rust 勿扰执行器 `src/vibe_desk_sync/focus.rs`**：
     - 异步 `/usr/bin/shortcuts list` 检测就绪状态；
     - Latest-Wins 单飞串行队列执行 `/usr/bin/shortcuts run`（`5s` 超时兜底，连点防乱序）；
     - 缺失时自动降级返回 `dnd_shortcut_missing` 而不影响 CoreAudio 静音；
  3. **会议模式原子编排与防忘关定时**：
     - 发起端 `auto_end_secs` 倒计时到期双向退出会议模式 + 接收端 `auto_end_secs + 15s` 断网本地安全兜底退出。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 `shortcuts list` 解析、Latest-Wins 合并、超时与缺失降级（含跨 locale/`U+2019` 删除快捷指令回查恢复）、异步在途抑制与完成重锚、双进程断连归权原子退勿扰、发起端/接收端断网防忘关定时器（`vibe_desk_sync` `38/38`、`--lib` `647/647`、`clipboard` `23/23`）；
  - [x] 本机实测生成的预签名 `.shortcut` 通过 `plutil -lint` + `/usr/bin/shortcuts sign --mode anyone` 与 `0644`/`AEA1`/Apple 公共 CA/零私钥/零邮箱核验并打入 Release `VibeRemote.app/Contents/Resources/shortcuts/`（GUI 一键导入确认与实机勿扰切换留作未验证边界待真机打卡）；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib`、Flutter 564 项单测与 Release `VibeRemote.app` 构建/`codesign --verify --deep --strict`/`--version` 全绿，且已闭合独立审查全部 `P1-1`/`P1-2`/`P1-3`/`P2-1`。

---

## Task `D4` · 菜单栏快捷区、工作台设置卡、`Carbon` 零权限热键、3 秒引导与轻胶囊（Wave 2 · P0）

- **前置依赖**：`D0`, `D2`, `D3` ｜ **建议角色**：`VibeRemote Senior Client Engineer`
- **参考规格**：[ui-ux-spec.md §3.1–§4](./ui-ux-spec.md) · [spec.md §3.3](./spec.md)
- **动手前必读源码**：
  - `flutter/macos/Runner/MainFlutterWindow.swift`（`NSStatusItem`、`viberemote/host`、原生透明 `NSWindow` 胶囊）
  - `flutter/lib/desktop/widgets/vibe_local_settings_panel.dart`、`flutter/lib/desktop/pages/vibe_kvm_controller.dart`
  - `flutter/lib/common/vibe_l10n/`（双语注册与 `vibe_l10n_guard_test.dart`）
- **核心交付清单**：
  1. **状态与双语**：新增 `flutter/lib/desktop/pages/vibe_desk_sync_controller.dart` 与 `flutter/lib/common/vibe_l10n/vibe_strings_desk_sync.dart`（中/英双语全覆盖）；
  2. **原生菜单栏、全局热键与轻胶囊（`MainFlutterWindow.swift`）**：
     - 在既有 `NSStatusItem` 插入「联动作息」快捷区与会议中倒计时标题（严禁新建第二个图标）；
     - 接入 `Carbon` `RegisterEventHotKey` 实现零 TCC 权限全局热键（默认 `⌃⌥M` / `⌃⌥L`）并回调 Dart/Rust；
     - 接入 `deskSyncShowToastCapsule` 顶部 `34px` 零 `BackdropFilter` 轻胶囊与 `deskSyncOpenBundledShortcut`；
  3. **工作台设置卡与 3 秒引导弹层**：
     - 在 `vibe_local_settings_panel.dart` 落地「联动作息」配置卡（并在 `vibe_kvm_setup_dialog.dart` 放直达入口）；
     - 新增 `flutter/lib/desktop/widgets/vibe_desk_sync_shortcut_dialog.dart`（窗口回焦自动重检就绪状态）。
- **验收标准（DoD）**：
  - [x] Flutter 单测/Widget 测覆盖控制器状态迁移、录键双层暂停/恢复 Carbon + KVM HID EventTap 热键、停用态菜单栏收敛、热键防冲突校验、真实 Rust 事件码与旧端降级胶囊、快捷指令未就绪/已就绪切换、Light/Dark 与英文长文本无溢出（`vibe_desk_sync_test.dart` `11/11`、`vibe_desk_sync` Rust `40/40`、`vibe_l10n_guard_test.dart` & `vibe_legacy_ui_guard_test.dart` 全绿）；
  - [x] `flutter analyze --no-pub` 0 新增 issues、`flutter test --no-pub`（`575 passed, 2 skipped, 0 failed`）、`cargo test --offline --lib vibe_desk_sync`（`40/40`）与 Release `VibeRemote.app`（`MainFlutterWindow.swift` `Carbon.HIToolbox` 编译、`codesign --verify --deep --strict`、`--version=1.5.36`）全绿，并已闭合两轮专家审查全部 `P1`/`P2`。

---

## Task `D5` · 同步午休熄屏 + 电源护电保活 + 可选有线 WoL 与双 Mac 全链路验收（Wave 3 · P1）

- **前置依赖**：`D1`, `D2`, `D4` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **参考规格**：[spec.md §4.2, §4.4(5)](./spec.md)
- **核心交付清单**：
  1. **同步午休立即熄屏与电源保活看门狗（`src/vibe_desk_sync/power.rs`）**：
     - `LUNCH_BREAK` 锁屏后 `300 ms` 异步执行 `/usr/bin/pmset displaysleepnow`；
     - 落地插电判定 + 电量 `>= 20%` + 宽限期定时器管理 `IOPMAssertionTypePreventUserIdleSystemSleep`，解锁/拔电低电量/超时/退出 100% 释放；
  2. **可选有线 WoL 兜底（`src/vibe_desk_sync/wol.rs`）**：
     - 默认关闭；开启时仅交换有线 Ethernet 网卡 6B MAC 至本机 `LocalConfig`（0 日志打印），解锁重连态发送 3 次 102B Magic Packet（UDP :9）；
  3. **全链路回归与双 Mac 真机实测验收清单**：
     - 输出完整真机打卡清单（锁一台锁全桌 / 隐私屏退屏静音零闪响 / 指纹解锁秒亮旁机 / `⌃⌥M` 双机静音+勿扰与定时退出 / 原本静音不误开声 / 同步午休立即熄屏 / 拔电护电不阻睡）。
- **验收标准（DoD）**：
  - [x] `cargo test --offline --lib`（Release `712/712` 含 `vibe_desk_sync` `57/57`、`privacy_mode::macos` `11/11`、`-p clipboard` `23/23`）、`cargo check --offline --bin service` & `--features flutter --lib`、`flutter analyze --no-pub`（0 新增 issues）、`flutter test --no-pub`（`575 passed, 2 skipped, 0 failed` 含双防回退门禁）、`./scripts/build-macos-dev.sh --release --test`（`VibeRemote.app` `78.4 MB`、`codesign --verify --deep --strict`、`--version=1.5.36`、`nm -u`/`otool -L` 0 私有符号）全绿；
  - [x] `git submodule status` 洁净、`libs/hbb_common` 0 改动、`src/flutter_ffi.rs` 0 新增 FRB、`src/server/connection.rs` 0 改动、`deploy/` 0 改动、0 敏感信息泄露；
  - [ ] **双 Mac 真机实测清单（未验证边界 · 待真机打卡）**：在 Mac mini + MacBook Pro 上逐项打卡验证全部 3 大日常场景（见交付报告打卡表）。
