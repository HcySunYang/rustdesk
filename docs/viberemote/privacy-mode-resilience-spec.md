# VibeRemote · 隐私模式生命周期与无阻塞体验规格说明书

> **文档定位**：根治 Apple 生态（iOS / iPadOS 控制 macOS 及 macOS 互控）在隐私防窥模式下的三类高频线上故障——① 每次连接/重连强制弹出阻塞式「隐私模式：进入隐私模式 [确认]」模态框；② 切后台、切网、App 更新或瞬断重连时频发「登录错误：其他用户使用隐私模式，退出」锁死重连；③ 任何异常断连后被控 Mac 长时间黑屏且本地键鼠完全失灵（12～42 秒不定）——确立 **「同设备无缝原子交接 + 服务端对称快速死链回收 + 本机永不锁死逃逸 + 零阻塞状态反馈」** 的全链路架构契约与硬不变量。
>
> **关联文档**：[PRD.md](./PRD.md)（F1.7）· [desk-sync/spec.md](./desk-sync/spec.md) · [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) · [docs/outline.json](../outline.json)

---

## 1. 问题定义与硬不变量

### 1.1 根因因果链
三类表面独立的用户痛点，实质源自同一套上游 RustDesk 隐私模式生命周期缺陷：

1. **阻塞式状态弹窗（每次连接必弹）**：
   - 控制端收到正常状态同步 `BackNotification::PrivacyModeState::PrvOnSucceeded` / `PrvOffSucceeded` 时，Rust 侧调用了 `msgbox("custom-nocancel", "Privacy mode", "Enter privacy mode" / "Exit privacy mode", "")`；
   - Flutter 侧将全部 `title == 'Privacy mode'` 事件（不分成功与失败）统一路由至 `showPrivacyFailedDialog`，执行无条件 3000ms 盲延迟（且未检查会话是否已关闭）后强行弹出需手动点击「确认」的阻塞模态框。
2. **僵尸连接自锁（切后台/切网/更新重连报「其他用户使用隐私模式，退出」）**：
   - iOS 切后台被系统挂起、网络切换、App 强杀或更新时无法向被控 Mac 送达 `CloseReason`，旧连接在 Mac 端以半开僵尸态继续持有全局隐私模式归属 ID；
   - 被控端在 `LoginRequest` **尚未完成身份鉴权、亦未核验调用方是否为同一设备** 前，仅凭布尔值 `privacy_mode::is_in_privacy_mode()` 即一刀切返回 `"Someone turns on privacy mode, exit"`；
   - 控制端 `isVibeTransientDisconnectError` 将该文案视为不可重试致命错误，中止无感重连并弹出「登录错误」，且在僵尸连接超时前的整个窗口期内，用户无论自动还是手动重连均持续失败。
3. **服务端死链探测严重滞后 + 无本地逃逸（断连后电脑长时间黑屏且键鼠失灵）**：
   - 控制端已具备 `KCP_PEER_SILENCE_LIMIT = 8s` 的快速对端静默检测，但被控端服务端未检查 `KcpStream::peer_silent_for()`；在 `VRV1` UDP 视频通道开启或画面静止（如锁屏/静态 IDE）时，既不触发 `SEND_TIMEOUT_VIDEO`（12s），也只发出一帧 `TestDelay` 后即等待 30s `SEC30` 超时，导致黑屏（Gamma 全 `0.0`）与 `CGEventTap` 全局吞键持续 12～42 秒不定；
   - macOS 原生 `MyEventTapCallback` 拦截了 100% 本地物理 HID 事件且未提供任何本地应急逃逸热键；
   - 同步排查发现潜在原生死锁隐患：`MacSetPrivacyMode(true)` 在后台线程持有 `g_privacyModeMutex` 期间对主队列执行 `dispatch_sync`，若与主队列上延迟触发的 `RunBlackoutMonitor`（先在主队列抢 `g_privacyModeMutex`）并发碰撞，将产生 AB-BA 死锁。

### 1.2 硬不变量（Hard Invariants）
1. **隐私安全边界不可降级（P0）**：未通过身份鉴权的连接，以及与当前活跃隐私模式持有者 `peer_id` 不同的第三方设备连接，在持有者存活期间**绝不可**绕过隐私保护或窃取/关闭他人隐私会话。
2. **同设备鉴权重连零中断、零闪屏（P0）**：同一控制端设备（通过密码、`SameAccountTicket`、2FA 或有效 `recent session` 鉴权且 `peer_id` 一致）重连时，必须通过原子所有权交接直接继承隐私屏与扬声器静音，全程**禁止**先退屏再重开造成的物理屏闪亮，**禁止**旧僵尸连接退出时误退隐私屏或误触发断开锁屏。
3. **被控 Mac 永不黑屏锁死（P0）**：
   - 异常断连时，服务端必须在有界短窗口内（KCP `≤ 8s`、TCP/Relay 未应答心跳 `≤ 12s`）自动收割僵尸连接并释放隐私屏；
   - 坐在 Mac 前的用户随时按下本地应急逃逸热键 **`⌃⌥⌘Esc`**，必须 `< 100ms` 恢复物理屏 Gamma、本地物理键鼠输入与扬声器音量，并通知远端控制端同步状态；
   - `MacSetPrivacyMode(true)` 与 `MacSetPrivacyMode(false)` 统一在主队列串行获取锁并操作 `CGEventTap`/Gamma，彻底消除与主队列回调的 AB-BA 死锁；
   - 严格保持既有安全状态机：隐私屏联动 `AudioMuteArbiter(MUTE_OWNER_PRIVACY)`、断开锁屏先退屏再锁屏（`turn_off_before_lock`）、异常退出经 `Drop` / `atexit` 静默兜底恢复 Gamma 与音量。
4. **零阻塞状态通知（P0）**：隐私模式正常开启/关闭（`PrvOnSucceeded` / `PrvOffSucceeded`）严禁弹出阻塞模态框；自动连接/重连进入隐私模式全程静默（仅更新状态图标/横幅），手动切换与真实失败/被动退出仅使用非阻塞 `VibeGlass` Toast（带会话存活守卫，零 3 秒盲延迟）。
5. **底层红线与静态守卫**：零新增 FRB 导出（禁改 `src/flutter_ffi.rs` 导出面、禁跑 `flutter_rust_bridge_codegen`）、默认零改动 `libs/hbb_common`、严守纯 Apple 生态、Rust 生产代码禁 `unwrap()`/`expect()` 与高频无节流日志、Flutter 通过 `vibe_l10n_guard_test` 与 `vibe_legacy_ui_guard_test`、远控画布浮层零每帧 `BackdropFilter`。
6. **防劣化门禁**：凡触及 `src/server/connection.rs` 收发循环热路径，交付前必须通过 `./scripts/run-anti-regression-bench.sh` 三态门禁且严格 **`exit 0`（`ALL GATES PASS`）**。

---

## 2. 架构与跨层契约

### 2.1 Contract A · 隐私模式所有权与同设备原子交接（`src/privacy_mode.rs` · `src/privacy_mode/macos.rs` · `src/server/connection.rs`）

1. **原子所有权转移原语**：
   - 在 `PrivacyMode` trait 与模块门面新增原子交接接口：`transfer_privacy_owner(from_conn_id: i32, to_conn_id: i32) -> ResultType<bool>`；
   - 语义：在持有 `PRIVACY_MODE` 锁的临界区内校验当前 `pre_conn_id() == from_conn_id`（且 `to_conn_id != INVALID_PRIVACY_MODE_CONN_ID`），成立则仅将归属 ID 原子更新为 `to_conn_id`（macOS 同步更新 `ACTIVE_CONN_ID`），**不调用** `MacSetPrivacyMode(false/true)`，**不释放/重拍** `AudioMuteArbiter` 静音快照；若原持有者已变化或已退出则返回 `Ok(false)` 交由调用方按常规路径处理。
2. **准入校验后移至鉴权之后**：
   - 从 `LoginRequest` 鉴权前的 `union` 分发处移除一刀切的 `check_privacy_mode_on()` 阻断；
   - **未鉴权 Click-approve 保护**：当服务端进入需要本地人工点击同意的路径（`ApproveMode::Click` 且不走锁屏密码兜底、或无密码且需弹窗等待本机同意）时，若 `privacy_mode::is_in_privacy_mode()` 为真，直接拒绝并返回 `"Someone turns on privacy mode, exit"`，避免在黑屏状态下弹出本机无人能点的授权窗；
   - **已鉴权远程桌面准入与接管**：在 `send_logon_response_and_keep_alive()` 完成身份鉴权（覆盖 `SameAccountTicket`、永久/临时密码、`is_recent_session`、2FA、`SwitchSidesResponse`）后，对**全部 `AuthConnType::Remote`**（无论 `disable_video` 为 `true` 或 `false`，与 `close_other_remote_connections_for_privacy` 严格一致）统一在 `PRIVACY_MODE -> AUTHED_CONNS` 单一全局锁序临界区（`admit_or_transfer_remote_owner`）内执行隐私模式归属判定与原子交接（且在 `update_options` 处理 `disable_video: true -> false` 时追加持有者校验作为纵深防御）：
     - 若当前未处于隐私模式 → 正常放行（若开启 `host_auto_privacy_on_incoming()` 且 `!self.disable_video` 则按现有逻辑自动开启隐私模式）；
     - 若当前处于隐私模式且持有者为 `owner_id`：
       - 在 `AUTHED_CONNS` 中查询 `owner_id` 对应的 `AuthedConn`：
         - **孤儿态兜底**（`owner_id` 已不在 `AUTHED_CONNS`）：说明原连接已消亡但状态尚未完全回收，在同一 `PRIVACY_MODE` 临界区内允许同条件接管或安全退屏清理（清理失败则 fail-closed 拒绝）；
         - **同设备视频远控重连**（`!self.disable_video`、非 `Click` 鉴权、`owner.session_key.peer_id == self.lr.my_id` 且 `!self.lr.my_id.is_empty()`）：
           1. 先注册新连接的 `AuthedConnID`（确保 `AUTHED_CONNS` 中已存在新连接，令旧连接的 `other_video_remote_count > 0` 与 `session_reconnected` 保护生效）；
           2. 在同一 `PRIVACY_MODE -> AUTHED_CONNS` 临界区内原子执行 `transfer_owner(owner_id, my_id)`（任何失败或竞态异常严格 fail-closed 拒绝并回滚）；
           3. 释放双锁后通过 `owner.sender` 向旧连接发送**静默逐出信号**（见下条）；
           4. 在完成 `LoginResponse` 下发并订阅服务后，向新连接发送 `BackNotification::PrivacyModeState::PrvOnSucceeded`（携带当前 `impl_key`），使控制端准确同步隐私屏已开启态；
         - **异设备接入 / `disable_video == true` / `Click` 鉴权**：拒绝本次登录，向新连接发送 `send_login_error("Someone turns on privacy mode, exit")` 并返回 `false`（不登记 `AuthedConnID`，不惊动当前合法持有者）。
3. **旧僵尸连接静默逐出契约**：
   - 严禁复用现有 `ipc::Data::Close`（该分支会向旧连接 `conn.send(PrvOnByOther).await`，在死 socket 上最长阻塞 12 秒，且半活时还会向客户端误推错误弹窗）；
   - 为 `rx_from_authed` 引入独立的静默逐出分支（例如轻量内部通道枚举或专用 `CloseSuperseded` 信号）：收到后**不写任何网络包**，直接执行 `conn.on_close("superseded by reconnect", false).await; break;`；
   - 旧连接退出循环后，因 `privacy_mode::get_privacy_mode_conn_id()` 已变更为 `new_conn_id != old_conn_id`，既不会关闭隐私屏，也不会触发自动锁屏或释放虚拟屏。

### 2.2 Contract B · 被控端对称快速死链探测与即时退屏（`src/server/connection.rs`）

1. **KCP / VibeP2p 对称静默门限**：
   - 在服务端定义与客户端对称的 `SERVER_KCP_PEER_SILENCE_LIMIT = Duration::from_secs(8)`；
   - 在 `test_delay_timer.tick()` 中，对已建立的 `active_kcp` 检查 `k.peer_silent_for().is_some_and(|silent| silent >= SERVER_KCP_PEER_SILENCE_LIMIT)`；满足则立即调用 `conn.on_close("Peer silent timeout", true).await; break;`。
   - **热切保护**：`vibe_p2p` Stage 2 热切提交时 `active_kcp` 已替换为新传输且重置保活时间戳，不会误伤热切窗口。
2. **TCP / Relay 未应答心跳快速超时**：
   - 客户端 `io_loop` 对每帧服务端 `TestDelay`（`!from_client`）均即时回显；
   - 在服务端定义 `SERVER_UNANSWERED_PROBE_TIMEOUT = Duration::from_secs(12)`（仅针对已认证且非 `port_forward` 的会话，端口转发继续沿用 `H1`）：当 `conn.last_test_delay` 已等待超过 `12s` **且** `last_recv_time.elapsed() >= 12s`（即 12 秒内既无 `TestDelay` 回包也无任何业务入站包）时，立即判死链断开，不再硬等 30 秒 `SEC30`；
   - 保留 `SEC30` 作为未发出探针前的兜底硬上限。
3. **`on_close()` 第一时间退屏顺序**：
   - 在 `Connection::on_close` 中，**在** `lock_screen()` 与 `virtual_display_manager::reset_all` 之前，只要 `privacy_mode::get_privacy_mode_conn_id() == Some(my_id)` 即刻调用 `turn_off_privacy(my_id, None)` 恢复物理屏 Gamma、本地输入与扬声器静音；
   - 保留循环退出后的 `if video_privacy_conn_id == id` 检查作为幂等兜底，确保无论以何种退出路径（正常断连、读/写错误、心跳超时、服务停止）离开，本机黑屏都在第一时间解除。

### 2.3 Contract C · macOS 原生防锁死与线程安全（`src/platform/macos.mm`）

1. **本地应急逃逸热键（`⌃⌥⌘Esc`）**：
   - 在 `MyEventTapCallback` 处理本地物理 `kCGEventKeyDown` 事件时（在 `return NULL` 丢弃之前），检测是否同时满足：
     - 硬件虚拟键码 `CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == kVK_Escape`（`0x35`）；
     - 修饰键掩码同时包含 `kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand`（三修饰键齐按，零日常误触，且与全屏透传逃逸键 `⌃⌥Esc` 零冲突）；
   - 命中后立即调用 `ScheduleAsyncPrivacyModeShutdown("local emergency escape hotkey (Ctrl+Opt+Cmd+Esc)")` 并吞掉本次 Esc 按键（避免意外关闭前台窗口）；
   - 异步关闭完成后经既有 `MacSetPrivacyAsyncShutdownCallback` → `macos.rs::on_async_privacy_shutdown` 释放 `MUTE_OWNER_PRIVACY`、清空 `ACTIVE_CONN_ID`，并通过 `notify_privacy_mode_off` 通知远端控制端刷新 UI 状态（区分 `OffByPeer` / 本地退出语义）。
2. **主队列统一加锁消除 AB-BA 死锁**：
   - 将 `MacSetPrivacyMode(true)` 与 `MacSetPrivacyMode(false)` 对齐：若当前非主线程，先在**不持有 `g_privacyModeMutex`** 的前提下通过 `dispatch_sync(dispatch_get_main_queue(), ...)` 切至主队列执行，再在主队列内加锁 `g_privacyModeMutex` 完成 `SetupEventTapOnMainThread()`、注册显示重配回调与 Gamma 黑屏；
   - 锁序全局单一化（`MainQueue -> g_privacyModeMutex`），彻底杜绝与 `RunBlackoutMonitor` / `DisplayReconfigurationCallback` 的互锁风险；
   - 保留 `MacRestorePrivacyModeSilent()` 的无 `NSLog`、无 `dispatch_sync`、`std::try_to_lock` 语义供 `atexit` 钩子使用，绝不引入退出阻塞。

### 2.4 Contract D · 控制端（iOS / macOS）无阻塞隐私状态反馈（`src/client/io_loop.rs` · `flutter/lib/models/model.dart` · `flutter/lib/common/vibe_l10n/`）

1. **Rust 客户端停止派发阻塞成功弹窗**：
   - 在 `src/client/io_loop.rs::handle_back_msg_privacy_mode` 中：
     - `PrvOnSucceeded`：设置 `self.privacy_mode_confirmed_on = true` 并调用 `self.update_privacy_mode(impl_key, true)`，**不再调用** `self.handler.msgbox("custom-nocancel", "Privacy mode", "Enter privacy mode", "")`；
     - `PrvOffSucceeded`：设置 `self.privacy_mode_confirmed_on = false` 并调用 `self.update_privacy_mode(impl_key, false)`，**不再调用** `self.handler.msgbox("custom-nocancel", "Privacy mode", "Exit privacy mode", "")`；
     - 保留真实错误/异常状态通知（`PrvNotSupported`、`PrvOnFailedDenied`、`PrvOnFailed`、`PrvOnFailedPlugin`、`PrvOffFailed`、`PrvOffByPeer`、`PrvOffUnknown`），以及 `PrvOnByOther`（真实异设备抢占）。
2. **Flutter 侧移除盲延迟模态框并区分自动 vs 手动反馈**：
   - 彻底移除 `flutter/lib/models/model.dart` 中的 `showPrivacyFailedDialog` 及其硬编码 `Future.delayed(Duration(milliseconds: 3000))`；
   - **手动切换 Toast 判定（零 FRB 改动）**：
     - 在会话级状态（`FfiModel`）记录一次短时效的手动操作意图（如 `_pendingManualPrivacyToggleTarget: bool?` 及 5 秒过期时间戳，所有手动触发入口——iOS Action Sheet、macOS Control Center、工具栏与快捷键——在调用 `sessionTogglePrivacyMode` 前标记意图；在断连/重连/销毁时清空）；
     - 收到 `update_privacy_mode` 事件后，更新 `PrivacyModeState`：
       - 若与未过期的手动操作意图匹配 → 消耗该意图并弹出 **2 秒自动消失的非阻塞 `VibeGlass` Toast**（如中文「已开启隐私模式」/「已关闭隐私模式」，英文对应 `VibeL10n` 文案，严禁泄露任何底层术语）；
       - 若无手动意图（如首次连接自动进入、断连无感重连后原子交接同步）→ **完全静默**，仅刷新盾牌状态徽章/开关状态，零弹窗、零 Toast 噪点。
   - **真实错误与本机退出反馈**：
     - 收到 `title == 'Privacy mode'` 的真实错误/被动退出消息时（如权限被拒、开启失败、本机通过 `⌃⌥⌘Esc` 退出）：先校验会话存活（`parent.target?.closed != true`），通过非阻塞 `VibeGlass` 错误/提示 Toast 即时告知用户（清除残留手动意图），不阻塞当前画面操作；若收到任何遗留 `Enter privacy mode` / `Exit privacy mode` 文本则静默忽略作为纵深防御。

---

## 3. 核心时序与状态机

| 场景 | 触发条件 | 预期端到端行为 |
|---|---|---|
| **首连自动开启隐私模式** | iOS / macOS 连接已开启自动防窥的 Mac | 被控端自动黑屏静音 → 下发 `PrvOnSucceeded` → 控制端静默点亮隐私盾牌图标，**无弹窗、无 Toast** |
| **手动开关隐私模式** | 用户在控制中心 / Action Sheet 点击隐私模式开关 | 发送切换指令 → 收到状态同步 → 开关状态切换 + 顶部弹出 2s 自动消失的非阻塞 `VibeGlass` Toast（已开启/已关闭） |
| **切后台 / 切网 / 更新后同设备重连** | 旧连接仍处于半开僵尸态（0～8s 内），同一设备重新发起连接 | 新连接通过密码/`SameAccountTicket` 鉴权 → 匹配同 `peer_id` → 原子交接 `ACTIVE_CONN_ID` → 静默逐出旧僵尸连接 → **被控 Mac 零闪屏不解锁、不误锁屏；控制端丝滑恢复画面，零「其他用户使用隐私模式」报错** |
| **异设备在隐私模式期间连入** | Mac 正被设备 A 隐私控制（存活中），设备 B 尝试连接 | 鉴权后判定 `peer_id != owner.peer_id` → 拒绝设备 B（返回「其他用户使用隐私模式，退出」），设备 A 会话与黑屏不受任何影响 |
| **异常断连且不再重连** | iPhone 切后台长时间不回 / 没电关机 / 断网 | KCP `≤ 8s`（TCP/Relay `≤ 12s`）服务端自动判死链 → `on_close` 第一时间退隐私屏恢复 Gamma/键鼠/音量 → 若启用断开锁屏再执行系统锁屏 |
| **本机应急恢复** | 隐私黑屏期间用户坐在 Mac 前按下 `⌃⌥⌘Esc` | `< 100ms` 恢复屏幕亮屏、本地物理键鼠与扬声器音量 → 通知远端控制端关闭盾牌态并弹出非阻塞提示 Toast |

---

## 4. 验收矩阵与测试基线

### 4.1 自动化测试（交付必过）
1. **Rust 核心单测（`cargo test --offline -p base && cargo test --offline --lib`）**：
   - `privacy_mode::macos`：原子所有权转移 `transfer_privacy_owner`（同 owner 成功、错误 owner 拒绝、不重复调用 `set_privacy_mode` 与静音快照）；
   - `server::connection`：同 `peer_id` 已鉴权重连原子接管隐私模式 + 静默逐出旧连接（旧连接退出不退屏、不误锁屏）；异 `peer_id` 被拒；未鉴权 Click-approve 在隐私模式下早退；KCP `peer_silent_for >= 8s` 与 TCP 未应答 `TestDelay >= 12s` 死链判定；
   - `client::io_loop`：`PrvOnSucceeded` / `PrvOffSucceeded` 不触发 `msgbox`，仅更新 `privacy_mode_confirmed_on` 与 `update_privacy_mode`；错误态仍触发错误反馈。
2. **Rust 编译与防劣化检查**：
   - `cargo check --offline --bin service`；
   - 若触及 `src/server/connection.rs` 热路径，执行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 严格确认 **`exit 0`（`ALL GATES PASS`）**。
3. **Flutter 静态分析与全量单测（`cd flutter && flutter analyze --no-pub && flutter test --no-pub`）**：
   - 新增隐私模式消息路由单测：自动开启无弹窗无 Toast、手动切换弹非阻塞 Toast、真实错误受会话存活守卫保护且无 3s 延迟；
   - `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart` 全绿；
   - `./scripts/build-macos-dev.sh --release --test` 与 `./scripts/build-ios-dev.sh --check` 通过。

### 4.2 真机端到端验收（iPhone ↔ Mac）
- [ ] iPhone 首次连接 Mac（自动防窥开启）：Mac 瞬间黑屏静音，iPhone 无任何模态弹窗；
- [ ] iPhone 切回桌面 3 秒 / 10 秒 / 30 秒后再切回 VibeRemote，或切换 Wi-Fi ↔ 5G：均能自动无缝恢复画面，零「其他用户使用隐私模式，退出」报错，且 3 秒切回期间 Mac 屏幕零闪亮；
- [ ] iPhone 强杀 App 后立即重新打开连接：零「其他用户使用隐私模式，退出」报错；
- [ ] iPhone 开启飞行模式模拟断网：Mac 在 ≤ 8 秒（直连 KCP）或 ≤ 12 秒（中继）内自动恢复亮屏与本地键鼠（或按设置先退屏再锁屏）；
- [ ] 隐私黑屏期间直接在 Mac 物理键盘按 `⌃⌥⌘Esc`：瞬间恢复亮屏与键鼠操作，iPhone 端盾牌态同步熄灭并弹出非阻塞提示；
- [ ] iPhone 操作面板手动关闭/重新开启隐私模式：弹出 2 秒自动消失的非阻塞 Toast，无阻塞确认框。

---

## 5. 显式非目标（Non-Goals / Out-of-Scope）

- **不做** Windows / Linux / Android 隐私模式实现或弹窗兼容改造；
- **不做** 不同控制端设备之间的隐式静默抢占隐私会话（注：经强身份鉴权且用户显式确认后的异设备「接管设备」能力已由 [`session-takeover-spec.md`](./session-takeover-spec.md) 统一定义）；
- **不做** iOS 切后台立即主动断连（保留短暂切后台查看验证码/消息后切回秒续的顺滑体验）；
- **不改** 上游 `src/lang/*.rs` 50+ 翻译文件（新增双语文案全部收口在 `flutter/lib/common/vibe_l10n/`）；
- **不改** `libs/hbb_common` 子模块，**不新增** FRB 导出。

---

## 6. 决策台账（Decision Ledger）

| 编号 | 锁定决策 | 依据与取舍 |
|---|---|---|
| **D1** | 隐私模式准入校验后移至身份鉴权之后，同设备（`peer_id` 一致）重连执行原子所有权交接并静默逐出旧僵尸连接 | 根治切后台/切网/强杀重连自锁；仅改 `ACTIVE_CONN_ID` 不开关 Gamma/静音，实现零闪屏、零漏音、零误锁屏 |
| **D2** | 仅允许同一控制端设备（`peer_id` 一致且鉴权通过）**静默**接管；异设备严禁隐式抢占（*后续演进*：已鉴权且用户显式确认后的异设备「接管设备」由 [`session-takeover-spec.md`](./session-takeover-spec.md) D2 统一承接） | 兼顾安全与不打断原则；异设备无显式确认时绝不打断当前控制者，离线时由 D3 快速死链回收兜底 |
| **D3** | 服务端补齐 KCP `8s`（`peer_silent_for`）与 TCP/Relay `12s`（未应答 `TestDelay`）快速死链回收，并在 `on_close` 入口立即退隐私屏 | 与客户端 `KCP_PEER_SILENCE_LIMIT = 8s` 对称，消除 12～42s 飘忽黑屏锁死窗口 |
| **D4** | macOS 本地应急退出隐私屏热键锁定为 **`⌃⌥⌘Esc`**（用户已确认） | 三修饰键 + Esc 零日常误触，不与全屏透传本地逃逸热键 `⌃⌥Esc` 冲突 |
| **D5** | `MacSetPrivacyMode(true)` 与 `false` 统一在主队列获取 `g_privacyModeMutex` | 单一化锁序 `MainQueue -> g_privacyModeMutex`，根除与 `RunBlackoutMonitor` 潜在 AB-BA 死锁 |
| **D6** | 自动连接/重连进入隐私模式完全静默，**手动开关切换与真实错误弹非阻塞 `VibeGlass` Toast**（用户已确认），彻底移除阻塞弹窗与 3s 盲延迟 | 消除每次连入必点「确认」的打断体验，同时保留用户主动操作时的清晰即时反馈 |
