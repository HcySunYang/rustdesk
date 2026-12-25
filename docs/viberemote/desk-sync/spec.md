# VibeRemote · 跨 Mac「联动作息（Desk Sync）」工程与协议规格书（Production Spec · V1.0）

- **文档状态**：`V1.1（2026-12-25 · 修订 §4.2/§4.4/§5：采用 powerd 原生 displaysleep UserIsActive 生命周期 + 远程输入节流续期 + 被动空闲自动锁屏守卫）`
- **对应路线图阶段**：`Phase 1M`（Task `D0` Figma 先行敲定 → `D1`–`D5` 研发实施）
- **前置依赖**：`Phase 1L`（Input Share `K1`–`K6` 已落地零视频轻量加密连接与 `KvmControl` 信道）
- **目标平台**：macOS 12.3+（Apple-only；严守 KISS / YAGNI，不做 Windows / Linux / Android 适配）
- **关联文档**：[research.md](./research.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [../input-share/spec.md](../input-share/spec.md) · [../roadmap.md](../roadmap.md) · [../anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [../../../AGENTS.md](../../../AGENTS.md)

---

## 1. 产品与工程目标（First-Principles SLO）

在已通过 VibeRemote「键鼠共享（Input Share）」建立加密长连接的多台桌面 Mac 之间，提供**毫秒级、零 Full Disk Access、跨 Apple ID / 企业 MDM 稳定可用**的作息联动闭环：

| 核心能力 | 触发方式 | 目标行为与 SLO |
| :--- | :--- | :--- |
| **一键锁全桌（Lock Desk）** | 任一端菜单栏 / 全局快捷键 `⌃⌥L` / 原生锁屏（`⌃⌘Q`、Touch ID、触发角） | 对端 `< 50 ms`（雷雳 `< 5 ms`、企业 Wi-Fi `< 20 ms`）完成「退隐私屏 → 系统静音 → 原生真锁屏」；插电态可选保活网络不深睡（允许熄屏省电），保证回来秒亮 |
| **同步午休（Lunch Break）** | 任一端菜单栏 / 快捷入口 | 双机原子执行「退隐私屏 → 系统静音 → 真锁屏 → 立即熄屏（`pmset displaysleepnow`）」；电池态绝不阻止系统休眠，插电态按宽限时长保护 |
| **解锁唤醒亮屏（Wake Ready）** | 任一端指纹 / Apple Watch / 密码解锁（`com.apple.screenIsUnlocked`） | 通知对端 `< 50 ms` 调用 `IOPMAssertionDeclareUserActivity` 唤醒亮屏就绪（不绕过系统锁屏认证；有线 Mac 若已深度休眠可选发 WoL Magic Packet 唤醒）；本机解锁时自动释放自身的 `OWNER_LOCK_SYNC` 静音 |
| **一键会议模式（Meeting Mode）** | 任一端全局快捷键 `⌃⌥M` / 菜单栏（支持 `30m / 60m / 直到手动关闭`） | 双机同时 **系统静音 + 开启 macOS 勿扰模式**；退出时双机同时 **关闭勿扰 + 恢复原音量/静音态**（原本已静音则保持静音，绝不误开声） |
| **同步勿扰（Focus Sync）** | 菜单栏「同步勿扰」开关或系统勿扰通知（尽力感知） | 双机显式幂等同步 `Focus On / Off`，跨不同 Apple ID / 无 iCloud 100% 生效 |
| **既有视频远控与键鼠共享回归** | — | **0 回归**：不触碰视频编解码/渲染、`VRI1`/`VRV1` 热路径与 `deploy/`，旧端自动忽略未知字段 |

---

## 2. 工程硬红线与明确非目标（Non-Goals）

### 2.1 七条不可突破红线（P0）
1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出**：
   - 协议增量全部放在工作区 crate `libs/base/protos/message.proto`（挂入 `KvmControl` field `10`）；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层指令与状态复用既有 `main_get_common` / `main_set_common` / `push_global_event("desk_sync_state", ...)` / `viberemote/host` `MethodChannel` 与 `src/ipc.rs`。
2. **零改动 `deploy/` 与阿里云三项目零侵入**：纯客户端专项，严禁触碰 `/opt/yanglao`、`/opt/cit`、`deploy/**` 与任何线上容器/端口。
3. **公开 Fork 零敏感信息 & 日志脱敏**：
   - 源码、测试、脚本、文档、日志中 0 真实内网/公网 IP、0 真实 MAC 地址、0 设备凭据/密码/Token；
   - 可选有线 WoL 所需的对端网卡 MAC 地址仅通过加密会话动态下发、仅落用户本机受限配置（`LocalConfig`），**严禁写入任何日志或诊断导出报告**。
4. **绝不绕过 macOS 系统安全与 TCC 红线**：
   - 严禁存储、缓存或自动注入用户 macOS 登录密码以跳过锁屏；
   - 严禁要求「完全磁盘访问权限 (Full Disk Access)」或禁用 SIP；
   - 严禁硬链接私有框架符号：`SACLockScreenImmediate` 必须采用运行时 `dlopen` + `dlsym` 解析（`nm -u` 0 私有符号）并具备回退路径。
5. **静音/隐私屏/电源断言 100% 可逆无泄漏（P0）**：
   - 多源静音必须走统一位掩码仲裁器 `AudioMuteArbiter`（统一接管 `PRIVACY_MODE` / `LOCK_SYNC` / `MEETING_MODE`），严禁覆盖 `was_muted == 1` 的用户原始静音态；
   - `Drop` 与 `atexit`（`connection_shutdown_hook`）必须无锁静默恢复扬声器静音快照并释放 `IOPMAssertion`（零 `NSLog`、零 `dispatch_sync`）；
   - 电源保活必须严格绑定电池门禁与超时自动释放（永不阻睡系统关机/合盖，永不耗干笔记本电池）。
6. **防回声环路与无阻塞热路径（P0）**：
   - 任何系统回调（`NSDistributedNotificationCenter` / `CGEventTap` / `IORegisterForSystemPower`）严禁执行同步子进程（如 `/usr/bin/shortcuts`、`pmset`）或持锁跨 `.await`；所有外部命令必须放入独立有界异步/专用 worker 线程并设 `<= 5s` 超时兜底。
7. **最小侵入与视觉/双语纪律**：
   - 新增 Rust 核心收敛在独立模块 `src/vibe_desk_sync/` 与原生桥接 `src/platform/macos_desk_sync.mm`；共享文件（`connection.rs`、`vibe_kvm/{session,host}.rs`、`privacy_mode/macos.rs`、`ipc.rs`）仅留薄钩子；
   - Flutter 100% `VibeL10n` 双语（必过 `vibe_l10n_guard_test.dart`）、所有浮层 0 `BackdropFilter`（必过 `vibe_legacy_ui_guard_test.dart`）。

### 2.2 明确非目标（V1 Non-Goals）
- ❌ V1 不自动输入系统密码解锁对端 Mac（只唤醒亮屏就绪，可自然配合 Apple Watch 解锁）。
- ❌ V1 不强行支持无 KVM/非连接态的“纯离线云端推送锁屏”（依赖已建立的加密长连接，免去云端新基础设施与权限暴露面；后续按需可扩展）。
- ❌ V1 不支持自定义多套复杂 Focus 名称同步（仅聚焦最高频的「勿扰模式 Do Not Disturb」幂等 On/Off）。
- ❌ 不支持 Windows / Linux / Android。

---

## 3. 锁定跨层契约（Just-In-Time Contract Freeze）

### 3.1 Protobuf 协议扩展（仅改 `libs/base/protos/message.proto`）

> 经实时源码核对：`KvmControl.union` 当前已用字段 `1..=9`（最大为 `KvmDockSwipe dock_swipe = 9`），字段 `10` 完全空闲，旧版（`<= 1.5.29`）自动忽略未知字段，100% 向后兼容。

```protobuf
enum DeskSyncAction {
  DESK_SYNC_ACTION_UNSPECIFIED = 0;
  // 锁屏联动：退隐私屏 -> 静音(可选) -> 真锁屏 (+ 可选保活不深睡)
  DESK_SYNC_LOCK_DESK = 1;
  // 同步午休：退隐私屏 -> 静音 -> 真锁屏 -> 立即熄屏
  DESK_SYNC_LUNCH_BREAK = 2;
  // 唤醒亮屏就绪：IOPMAssertionDeclareUserActivity 点亮屏幕
  DESK_SYNC_WAKE_READY = 3;
  // 会议模式开/关：系统静音 + 勿扰模式原子联动
  DESK_SYNC_MEETING_MODE = 4;
  // 纯勿扰同步开/关
  DESK_SYNC_FOCUS_DND = 5;
  // 能力与当前状态握手（建连时双向互换，不触发动作）
  DESK_SYNC_CAPABILITIES = 6;
  // 执行回执（用于「先发再锁」180ms 等待与 UI 状态确认）
  DESK_SYNC_ACK = 7;
}

message DeskSyncPayload {
  // 单调递增或随机唯一事件 ID，用于幂等去重与 ACK 关联
  uint64 event_id = 1;
  // 来源逻辑设备 ID（仅用于环路判定，绝不打印完整 ID 至明文日志）
  string origin_peer_id = 2;
  DeskSyncAction action = 3;
  // 适用于 MEETING_MODE / FOCUS_DND 的目标布尔态（true=开启, false=关闭）
  bool enabled = 4;
  // 适用于 LOCK_DESK / LUNCH_BREAK：是否联动系统静音
  bool mute_audio = 5;
  // 适用于 LOCK_DESK / LUNCH_BREAK：是否先关闭隐私屏
  bool turn_off_privacy = 6;
  // 适用于 LOCK_DESK / LUNCH_BREAK：是否立即熄屏
  bool sleep_display = 7;
  // 适用于 LOCK_DESK / LUNCH_BREAK：保活宽限秒数（0 表示不保活）
  uint32 keep_awake_grace_secs = 8;
  // 适用于 MEETING_MODE：自动退出倒计时秒数（0 表示手动关闭）
  uint32 auto_end_secs = 9;
  // 传播跳数（发送方填 0，接收方见 >=1 严禁再转发）
  uint32 hops = 10;
  // 适用于 CAPABILITIES：对端已就绪能力位掩码
  // bit 0: lock_screen, bit 1: wake_display, bit 2: audio_mute,
  // bit 3: shortcuts_dnd_ready, bit 4: ethernet_wol_available
  uint32 capability_flags = 11;
  // 适用于 CAPABILITIES：若对端启用了有线 WoL 兜底，仅携带有线网卡 MAC 字节(6B)，默认空
  bytes wol_mac_bytes = 12;
  // 适用于 ACK：关联原 event_id 及结果码（"ok" / "dnd_shortcut_missing" / "disabled" / "suppressed"）
  uint64 ack_event_id = 13;
  string result_code = 14;
  // 适用于 CAPABILITIES：当前会议/勿扰状态，建连后用于 UI 展示（不强制覆盖对端）
  bool current_meeting_active = 15;
  bool current_dnd_active = 16;
}

message KvmControl {
  oneof union {
    // ... existing fields 1..9 ...
    DeskSyncPayload desk_sync = 10;
  }
}
```

### 3.2 配置键锁定（`libs/base/src/config/keys.rs`）

统一落用户级 `LocalConfig`（参考 `K3 P1-1` 经验，避免被 `--service` 同步覆盖）：

| 常量名 | 键名 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `OPTION_VIBE_DESK_SYNC_CONFIG_JSON` | `"vibe-desk-sync-config-json"` | `""` | JSON 序列化配置（总开关、同步方向 `bidirectional\|send_only\|receive_only\|off`、锁屏联动开关/是否联动静音/是否关隐私屏、解锁唤醒亮屏开关、插电保活分钟数、午休插电保活分钟数、会议模式默认时长、全局热键 `lock_desk` / `meeting_mode`、有线 WoL 兜底开关） |
| `OPTION_VIBE_DESK_SYNC_WOL_CACHE_JSON` | `"vibe-desk-sync-wol-cache-json"` | `""` | 本地私有加密/受限缓存：按 `peer_id` 记录最近一次加密会话协商的有线网卡 MAC + 子网定向广播地址（仅用户开启 WoL 兜底时写入，**严禁进入任何日志与诊断报告**） |

### 3.3 Rust ↔ Flutter / Swift / `--server` 跨层通道（零新增 FRB）

1. **Flutter → Rust 控制（复用 `main_set_common` / `main_get_common`）**：
   - `main_get_common("desk_sync_get_state")` → 返回完整 `DeskSyncStateSnapshot` JSON；
   - `main_set_common("desk_sync_update_config", <json>)` → 持久化配置、刷新全局热键与运行期策略并同步至 `--server`；
   - `main_set_common("desk_sync_trigger", <json>)` → 主动触发动作：`{"action":"lock_desk"|"lunch_break"|"wake_ready"|"meeting_toggle"|"meeting_on"|"meeting_off"|"focus_on"|"focus_off","auto_end_secs":0}`；
   - `main_set_common("desk_sync_check_shortcuts", "")` → 异步刷新本机 `shortcuts list` 就绪状态并推送新快照；
   - `main_set_common("desk_sync_install_shortcut", "on"|"off")` → 唤起系统打开对应预签名 `.shortcut` 导入框。
2. **Rust → Flutter 状态推送（复用 `push_global_event`）**：
   - 事件名：`"desk_sync_state"`，载荷为 `DeskSyncStateSnapshot` JSON：
     - `enabled`、`direction`、`peer_connected`、`peer_name`、`peer_supports_desk_sync`、`peer_dnd_ready`
     - `local_shortcuts_on_ready`、`local_shortcuts_off_ready`、`local_screen_locked`
     - `meeting_active`、`meeting_remaining_secs`、`dnd_active`、`audio_muted_owners`（位掩码）
     - `keep_awake_active`、`keep_awake_remaining_secs`
     - `last_event_summary`（结构化 code + timestamp，供前端双语映射轻胶囊提示，绝不透传硬编码中文）
3. **GUI 进程 ↔ `--server` 进程 IPC（`src/ipc.rs`）**：
   - 在 `ipc::Data` 新增单一变体 `DeskSync(String)`：
     - GUI → `--server`：转发用户在被控端 GUI 菜单栏/热键触发的主动命令（经活跃 `HOST_SESSIONS` 发送给主控端）与配置变更通知；
     - `--server` → GUI：推送被控端收到的远端状态变化（如主控端触发会议模式后，副机菜单栏实时同步亮起「会议模式中」徽标）。
4. **Flutter ↔ Swift（既有 `viberemote/host` `MethodChannel`）**：
   - `deskSyncUpdateHotkeys`：注册/更新/注销 `Carbon` `RegisterEventHotKey` 全局热键（默认 `⌃⌥M` 会议模式、`⌃⌥L` 一键锁全桌；命中后经反向回调 `vibeDeskSyncHotkeyTriggered` 通知 Dart/Rust）；
   - `deskSyncUpdateStatusBar`：在既有 `NSStatusItem` 菜单插入「联动作息」快捷区与会议态图标轻标识（复用 `V-Prism`，**严禁新增第二个菜单栏图标**）；
   - `deskSyncShowToastCapsule`：复用 `K3` 已建成的零 `BackdropFilter` 原生透明 `NSWindow` 浮层，在屏幕顶部居中轻提示 `1.6s` 自动淡出（如 `🔒 已联动锁定两台 Mac` / `🔕 会议模式已开启（双机静音 + 勿扰）`）；
   - `deskSyncOpenBundledShortcut`：调用 `NSWorkspace.shared.open(...)` 打开 `Bundle.main` 内置的预签名 `.shortcut` 文件。

---

## 4. 核心模块架构详解

### 4.1 多源音频静音位掩码仲裁器（`src/vibe_desk_sync/audio_arbiter.rs`）

彻底解决隐私屏、锁屏联动、会议模式三方抢占扬声器的竞态问题：

```rust
pub const MUTE_OWNER_PRIVACY: u8   = 1 << 0;
pub const MUTE_OWNER_LOCK_SYNC: u8 = 1 << 1;
pub const MUTE_OWNER_MEETING: u8   = 1 << 2;
```

- **单一真相源**：`src/privacy_mode/macos.rs` 改为委托 `AudioMuteArbiter::acquire(MUTE_OWNER_PRIVACY)` / `release(MUTE_OWNER_PRIVACY)`（原 `MacCaptureAndMuteDefaultOutput` / `MacRestoreOutputMute` 与 `MacAudioMuteSnapshot` 原样保留复用，零行为劣化）；
- **状态机不变量**：
  1. `0 → non-zero`：调用 `MacCaptureAndMuteDefaultOutput` 捕获唯一基线快照并静音；若捕获前用户本来就已静音（`was_muted == 1`），记录 `was_muted = 1`，后续所有 `release` 均**永不取消静音**；
  2. `non-zero → non-zero`：仅更新位掩码 `owners |= bit`，不重拍快照（防止把已静音态误拍成原始态导致永不恢复！）；
  3. `non-zero → 0`：调用 `MacRestoreOutputMute(&snapshot, silent)` 并清空快照；
  4. **锁屏原子序保证**：Desk Sync 执行 `LOCK_DESK` / `LUNCH_BREAK` 时，严格按：
     - Step 1：`AudioMuteArbiter::acquire(MUTE_OWNER_LOCK_SYNC)`（先占坑位，即便此时 `MUTE_OWNER_PRIVACY` 仍在活跃，快照也安全保留且不丢静音！）；
     - Step 2：调用 `privacy_mode::macos::turn_off_before_lock_any()`（仅释放 `MUTE_OWNER_PRIVACY`，因 `MUTE_OWNER_LOCK_SYNC` 仍占坑，扬声器保持静音零闪响！）；
     - Step 3：置本地锁屏回声抑制窗 → 调用 `MacLockScreenImmediate()`；
     - **亮点**：借助位掩码仲裁器，隐私屏退屏与锁屏静音无缝衔接，连 `1 ms` 的声音泄漏都不会出现！
  5. **`atexit` / `Drop` 静默恢复**：挂入既有 `connection_shutdown_hook()`，无锁 `try_lock()` 调用 `MacRestoreOutputMute(&snapshot, /*silent=*/true)`，保证进程异常退出后扬声器绝不永久失声。

### 4.2 原生系统原语桥接（`src/platform/macos_desk_sync.mm` + `src/platform/macos.rs`）

全部采用官方公开框架或运行时安全解析，零阻塞主线程、零私有符号硬链接：

1. **真锁屏 `MacDeskSyncLockScreenImmediate()`**：
   - 运行时 `dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY)` + `dlsym("SACLockScreenImmediate")`（`std::call_once` 缓存函数指针）；
   - 成功则直接调用并返回 `true`；若未来 OS 移除该符号，自动释放修饰键后回退注入原生 `⌃⌘Q`（`kVK_ANSI_Q` + `Control | Command`）。
2. **唤醒亮屏与远程活跃续期 `MacDeskSyncWakeDisplay()` / `MacDeskSyncReportRemoteInputActivity()`**：
   - `MacDeskSyncWakeDisplay()`：调用公开 API `IOPMAssertionDeclareUserActivity(CFSTR("VibeRemote Desk Sync Wake"), kIOPMUserActiveLocal, &assertionId)`，复用单槽位 `g_wakeDisplayAssertionId`（若旧 ID 异常失效则清零重试一次）；**严禁调用后立即 `IOPMAssertionRelease`，也严禁手动覆写短固定超时（如 `5s`）**——必须完整保留 Apple `powerd`（`PMAssertions.c`）赋予的原生系统 `displaysleep` 超时（`gDisplaySleepTimer * 60` + `kIOPMAssertionTimeoutActionRelease` + `kAssertionTimeoutIsSystemTimer`），防止 Apple Silicon `powerd` 在 `UserIsActive` 短超时释放瞬间立即触发 `dimDisplay()` 导致外接屏 Mac mini 解锁数秒后二次黑屏锁屏；锁屏态由 `loginwindow` 自身短熄屏机制正常灭屏，进程退出时由 `MacDeskSyncReleaseAllKeepAwakeSilent()` 无锁静默释放；
   - `MacDeskSyncReportRemoteInputActivity()`：在 `connection.rs::handle_input` 收到远端鼠标/键盘事件时调用的零锁原子节流入口——主屏熄屏态节流 `1s`（快速唤屏），主屏亮屏态节流 `30s`（热路径仅一次原子时间戳比较，零互斥锁、零 Mach IPC），既兼容 `VirtualInput` 为避开隐私屏/KVM `kCGHIDEventTap` 回环而保持 `CGEventTapLocation::Session` 注入键盘的约束（纯键盘编码亦按系统 `displaysleep` 续期不灭屏），又在停止输入后严格按用户系统设置正常熄屏。
3. **立即熄屏 `MacDeskSyncSleepDisplay()`**（仅用于「同步午休」）：
   - 在后台非阻塞线程执行 `/usr/bin/pmset displaysleepnow`（带 `3s` 超时兜底，绝不阻塞 Tokio 或主线程）。
4. **锁屏 / 解锁、勿扰通知监听与空闲态只读探针 `MacDeskSyncStartObserver(cb)` / `MacDeskSyncHidIdleSeconds()` / `MacDeskSyncIsMainDisplayAsleep()`**：
   - 经 `NSDistributedNotificationCenter.defaultCenter` 订阅：
     - `com.apple.screenIsLocked` → `EVENT_SCREEN_LOCKED`
     - `com.apple.screenIsUnlocked` → `EVENT_SCREEN_UNLOCKED`
     - `_NSDoNotDisturbEnabledNotification` → `EVENT_DND_ENABLED`（尽力感知，不依赖 FDA）
     - `_NSDoNotDisturbDisabledNotification` → `EVENT_DND_DISABLED`
   - 提供 `MacDeskSyncIsScreenLocked()` 读取 `CGSessionCopyCurrentDictionary()` → `CGSSessionScreenIsLocked` 作为初始状态真相；
   - 提供零 TCC 权限公开 CoreGraphics 只读探针 `MacDeskSyncHidIdleSeconds()`（`CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType)`）与 `MacDeskSyncIsMainDisplayAsleep()`（`CGDisplayIsAsleep(CGMainDisplayID())`），供 §4.4 区分用户手动锁屏与系统空闲自动锁屏。
5. **电源状态查询与有界保活 `MacDeskSyncIsOnAcPower()` / `MacDeskSyncBatteryPercent()`**：
   - 调用公开 `IOKit/ps/IOPowerSources.h`（`IOPSCopyPowerSourcesInfo` + `IOPSGetProvidingPowerSourceType`）判断当前是否插电（`kIOPSACPowerValue`）及电池电量百分比；
   - 保活使用公开 `IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionLevelOn, ...)`（**仅防系统深睡，允许显示器自然熄屏省电**），由 Rust 定时看门狗按宽限期 & 电量 `>= 20%` 严格看守，到期/拔电低电量/解锁/退出时 100% `IOPMAssertionRelease`。

### 4.3 勿扰模式 Shortcuts 执行器与预签名一键导入（`src/vibe_desk_sync/focus.rs`）

1. **内置预签名快捷指令资源**：
   - 仓库提供可复现脚本 `scripts/build-desk-sync-shortcuts.sh`（macOS 本地使用 `plutil` 生成标准 plist 并调用苹果官方 `/usr/bin/shortcuts sign --mode anyone` 签名），产出两枚极简 `.shortcut` 随包打入 `VibeRemote.app/Contents/Resources/shortcuts/`：
     - `VibeRemote Focus On.shortcut`（唯一动作：`Set Focus → Do Not Disturb → On → Until Turned Off`）
     - `VibeRemote Focus Off.shortcut`（唯一动作：`Set Focus → Do Not Disturb → Off`）
   - 签名文件不含任何开发者私有密钥或个人信息（`--mode anyone` 仅使用 Apple 公共校验封装）。
2. **零权限检测与异步串行执行**：
   - 检测：后台运行 `/usr/bin/shortcuts list`（`3s` 超时），精确匹配行 `VibeRemote Focus On` 与 `VibeRemote Focus Off`；
   - 执行：单飞串行队列（避免并发连按 `⌃⌥M` 导致 `On` 与 `Off` 乱序竞态——采用 **Latest-Wins 目标态收敛**：队列中始终只执行最新期望态 `desired_dnd: Option<bool>`！），经 `spawn_blocking` 调用 `/usr/bin/shortcuts run "VibeRemote Focus On|Off"`（`5s` 超时保护）；
   - **降级契约**：若本机尚未安装快捷指令，会议模式仍 **100% 立即执行系统静音**，返回 `result_code = "dnd_shortcut_missing"`，并在 UI 轻胶囊温和提示「已静音 · 点此 3 秒启用系统勿扰」，绝不报错中断静音！

### 4.4 双向状态机、防回声环路与双进程协调（`src/vibe_desk_sync/coordinator.rs`）

1. **三重环路免疫（纯 Rust 可单测）**：
   - `seen_event_ids: VecDeque<u64>`（容量 `64`）：重复 `event_id` 立即丢弃；
   - `hops > 0` 门禁：收到远端下发事件执行本地动作后，**严禁再向任何 peer 广播转发**；
   - 分动作时间抑制窗（基于单调时钟 `Instant`）：
     - 执行远端 `LOCK_DESK` / `LUNCH_BREAK` 前：`suppress_lock_until = now + 4s`；
     - 执行远端 `WAKE_READY` 前：`suppress_unlock_until = now + 2s`；
     - 执行远端 `MEETING_MODE` / `FOCUS_DND` 前：`suppress_focus_until = now + 3s`；
     - 本地 OS 通知回调命中抑制窗时，仅刷新本机 UI 状态（如 `local_screen_locked = true`），绝不外发消息。
   - **被动空闲自动锁屏守卫（Idle Auto-Lock Guard）**：
     - macOS `com.apple.screenIsLocked` 不区分用户主动锁屏与系统空闲自动锁屏；若副机因空闲或硬件专属 `screenLock` 自动锁屏并沿双向链路广播 `DESK_SYNC_LOCK_DESK`，会导致正在使用中的主力机突然被同步锁屏。
     - 显式触发路径（`trigger_local`：菜单栏「一键锁全桌 / 同步午休」、全局快捷键 `⌃⌥L`）**永不受限**，始终同步对端；
     - 被动 OS 事件 `DeskSyncOsEvent::ScreenLocked` 附带只读 `ScreenLockContext { hid_idle_secs, display_asleep, kvm_remote_focus_active }`，命中以下任一条件即判定为系统空闲/非本机手动锁屏，**仅更新 `local_screen_locked = true`，严禁外发 `DESK_SYNC_LOCK_DESK` 且不新挂 `keep_awake`**：
       1. `display_asleep == true`（系统锁屏时主显示器已处于熄屏态）；
       2. `hid_idle_secs >= 45.0`（`IDLE_AUTO_LOCK_THRESHOLD_SECS = 45.0`，清晰区分用户主动锁屏 `< 1–10s` 与 macOS 最小 `60s` 空闲屏保/息屏自动锁屏）；
       3. `kvm_remote_focus_active == true`（本机当前作为 KVM 被控端处于活跃操控态，防止 macOS Sequoia/Tahoe 忽略合成 `CGEventPost` 的硬件锁屏计时器在键鼠共享操作中途连带锁死主控机；在 `ActiveRemote` 下需锁双机时由 `macos_kvm.mm` 专属拦截的 `⌃⌥L` 触发）。
2. **先发再锁时序（主动触发路径）**：
   - 用户主动点「一键锁全桌」或按 `⌃⌥L` 时：
     1. 立即发送 `DeskSyncPayload { event_id, action: LOCK_DESK, ... }`；
     2. 挂起等待 `DESK_SYNC_ACK(ack_event_id == event_id)`，**硬上限 `180 ms`**（局域网通常 `2–15 ms` 内收到立即放行，离线/弱网最多等 `180 ms` 绝不卡顿）；
     3. 执行本机「占静音坑 → 退隐私屏 → 锁屏」。
3. **双进程唯一发送权**：
   - **主控端（GUI 进程）**：由 `vibe_kvm::session` 持有出站 KVM 连接，直接发送 `DeskSyncPayload`；
   - **被控端（`--server` 进程）**：由 `vibe_kvm::host::HOST_SESSIONS` 持有入站 KVM 连接；当 `--server` 独立于 GUI 运行时，由 `--server` 监听 OS 锁屏/解锁通知并回传主控端，GUI 进程检测到存在活跃独立 `--server` 时不重复外发；GUI 菜单栏/热键操作经 `ipc::Data::DeskSync` 转发给 `--server`（若同进程内置 server 则直接走进程内回调），实现零重复、零漏发！
4. **会议模式防忘关定时器**：
   - 开启会议模式且 `auto_end_secs > 0`（如 `1800` / `3600`）时，仅由**发起端**维护倒计时并在到期时双向发送 `MEETING_MODE(enabled=false)`；**接收端**同时维护 `auto_end_secs + 15s` 的本地安全兜底定时器，防止中途断网导致副机永远卡在静音+勿扰态！
5. **可选有线 WoL 唤醒兜底（`src/vibe_desk_sync/wol.rs`）**：
   - 仅当用户显式开启「有线 Mac 深度休眠 WoL 唤醒」且对端在 `CAPABILITIES` 中上报了物理 Ethernet MAC 时启用；
   - 解锁主力机时，若 KVM 连接处于断开/重连态且对端存在同子网缓存 MAC，发送 3 次间隔 `100 ms` 的标准 102 字节 Magic Packet（`[0xFF; 6] + mac * 16`）至对应子网广播地址 `UDP :9`，并在重连恢复后补发 `WAKE_READY` 点亮屏幕。

### 4.5 与 `Input Share` 现有 `CGEventTap` 的协同

- 当主控端 `vibe_kvm` 处于 `ActiveRemote`（正在用主控键鼠控制副机）时：
  - 若用户在主控键盘按下 Desk Sync 全局热键（如 `⌃⌥M` 或 `⌃⌥L`），`macos_kvm.mm` 的 `CGEventTap` 回调与 `toggle_hotkey` 同样采用无锁匹配拦截，直接消费并投递 `MAC_KVM_EVENT_DESK_SYNC_HOTKEY`，避免误把按键送进副机 IDE；
  - 执行 `LOCK_DESK` / `LUNCH_BREAK` 时，若主控端正处于 `ActiveRemote`，**必须先切回 `ActiveLocal`**（恢复本地光标关联、停止 `CGEventTap` 吞键），绝不在隐藏光标/拦截态下锁屏导致死锁！

---

## 5. 测试、防劣化与安全验收门禁

1. **纯 Rust 单元测试矩阵（离线可跑）**：
   - `audio_arbiter`：三源（`PRIVACY` / `LOCK_SYNC` / `MEETING`）任意交叉 `acquire`/`release` 顺序、隐私屏退屏时不冲掉锁屏静音、原本已静音 `was_muted == 1` 全程不误开声、`Drop`/静默退出必恢复；
   - `coordinator`：三重防环路（重复 `event_id`、`hops >= 1`、分动作抑制窗超时前后）、被动空闲自动锁屏守卫（`display_asleep`、`hid_idle_secs >= 45s`、`kvm_remote_focus_active` 均拦截外发与保活，而手动锁屏与 `trigger_local` 正常放行）、`LOCK_DESK` 先发等 ACK 与 `180 ms` 超时放行、会议模式发起端倒计时 + 接收端 `+15s` 断网兜底自动退出、单向/双向/关闭方向门禁；
   - `native`：`wake_display()` 复用单槽位、`report_remote_input_activity()` 亮屏 30s 节流短路、`hid_idle_seconds()` / `is_main_display_asleep()` 边界安全、`release_all_keep_awake_silent()` 幂等清理；
   - `focus`：`shortcuts list` 解析（中英文混排、含空格、空输出）、Latest-Wins 队列并发合并（连点 5 次 `On/Off/On` 仅收敛至最终态）、缺失快捷指令降级 `dnd_shortcut_missing`；
   - `power_policy`：插电 vs 电池 vs 低电量（`< 20%`）保活门禁计算、宽限到期自动释放；
   - `wol`：102 字节 Magic Packet 格式构造、非法 MAC 拒绝、脱敏 Debug 输出（0 明文 MAC 泄露）；
   - `protocol`：`KvmControl.desk_sync (field 10)` 编解码与旧端向后兼容。
2. **Flutter 单元与防回退门禁**：
   - `VibeDeskSyncController` 状态迁移、热键冲突校验（禁止占用 `⌃⌥⌘Esc` 硬逃逸键）、3 秒快捷指令安装引导态切换、中英文长文本与 Light/Dark 无溢出；
   - 必过 `vibe_l10n_guard_test.dart`（0 硬编码中文）与 `vibe_legacy_ui_guard_test.dart`（0 `BackdropFilter`）。
3. **性能与画质防劣化门禁（遵守 `anti-regression-benchmark-spec.md`）**：
   - `D1`–`D5` 若仅改动 `vibe_desk_sync/`、`macos_desk_sync.mm`、`privacy_mode/macos.rs`、`vibe_kvm/` 及 Flutter UI，不触碰视频编解码/渲染/拥塞控制热路径；凡触及 `src/server/connection.rs` 时，须执行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 确认 **`exit 0`（`ALL GATES PASS`）**。
4. **Architect 1+1 必审节点**：
   - **`D1`**（`AudioMuteArbiter` 接管 `privacy_mode/macos.rs`、运行时 `SACLockScreenImmediate` 无私有符号硬链接、`atexit` 无锁恢复与电源门禁）；
   - **`D2`**（双向 `DeskSyncPayload` 权限门禁、`ActiveRemote` 锁屏前必先交还光标防锁死、防环路与双进程 IPC 安全）。
