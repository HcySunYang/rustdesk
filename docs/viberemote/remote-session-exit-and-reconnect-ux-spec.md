# VibeRemote · 远控退出单次确认与统一液态玻璃重连卡片规格说明书

> **文档定位**：根治远程控制会话的两项高频体验割裂问题——① iOS 退出远控时被迫连续确认两次（「退出远程控制」暗房弹窗后又弹出旧版「关闭 / 是否确认关闭连接？」）；② 断线/切网重连阶段顶部紧凑胶囊（`VibeIosReconnectCapsule` / `VibeReconnectCapsule`）在窄屏与软键盘场景下排版破碎且与首次连接卡片（`VibeGlassLoadingCard`）视觉割裂——从第一性原理确立 **「单一退出确认权威 + 首连/重连同源连接卡片」** 的跨平台（iOS / iPadOS + macOS）架构契约。
>
> **关联文档**：[outline.json](../outline.json) · [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) · [client-excellence-spec.md](./client-excellence-spec.md) · [session-takeover-spec.md](./session-takeover-spec.md) · [design/legacy-ui-cleanup-spec.md](./design/legacy-ui-cleanup-spec.md)

---

## 1. 第一性原理诊断与硬不变量

### 1.1 根因定位

1. **退出连接二次弹窗的架构根因（职责耦合）**：
   - `flutter/lib/common/widgets/dialog.dart::clientClose(sessionId, ffi)` 将「询问用户确认关闭（`msgBox('info', 'Close', ...)`）」与「已确认后的收尾动作（可选连接结束审计备注 `allowAskForNoteAtEndOfConnection` + `closeConnection()`）」耦合在同一个函数内；
   - `VibeIosRemotePage._handleExitRemote()` 先弹出暗房确认弹窗 `VibeGlassConfirmDialog`（「退出远程控制」/「退出远控」），用户确认后又调用了 `clientClose(sessionId, gFFI)`，导致无审计服务器时必然连续弹出第二道旧版 `msgBox`（「关闭 / 是否确认关闭连接？」）；
   - 同时，`VibeIosRemotePage` 的另外两个退出入口——`PopScope` 侧滑返回与重连态关闭按钮——绕过了暗房退出编排器直接调用 `clientClose`，导致侧滑返回露出非暗房旧弹窗、以及「已在断线重连态点击取消」却反被追问「是否确认关闭连接？」的逻辑矛盾（而首次连接 `showLoading` 与 macOS 重连取消均直接断开返回）。
2. **重连界面与首次连接视觉割裂的根因（双套渲染原语 + 窄屏顶部挤压）**：
   - 首次连接通过 `VibeGlassLoadingCard`（`flutter/lib/common/vibe_glass/vibe_glass_dialogs.dart`）渲染居中的液态玻璃卡片：`_VibeGlassSurfaceBox` + `VibeOrbitSpinner(48, showBrandCenter: true)` 星轨旋转环与 `VibeBotBadge` + 居中标题/副标题 + `VibeGlassDialogButton(pill: true)` 胶囊按钮；
   - 重连阶段（`vibeReconnectState.active == true`）原生 `CAMetalLayer` 本身已隐藏（`isDisconnectOverlayActive = true`），画布呈深黑/静默态；但旧版 `VibeIosReconnectCapsule` 仍硬塞在 `Positioned(top: 8, left: 52, right: 52)` 窄条内，仅剩 `289pt` 宽度，被迫退化为两行方块（左小圆点 + 截断文字 + 右 `×` + 左下角孤立「切中继」按钮），在软键盘展开与大面积黑屏衬托下显得简陋、割裂且缺乏品牌辨识度；
   - `VibeIosReconnectCapsule` 与 macOS `VibeReconnectCapsule` 还各自重复实现了 `_headline()` 状态映射、脉动圆点与自定义按钮，与 `VibeGlassLoadingCard` 完全脱钩。

### 1.2 硬不变量（Hard Invariants）

1. **退出单次确认铁律（P0）**：
   - 任意退出路径至多向用户展示 **1 次** 退出确认弹窗，严禁在用户已确认「退出远控」后再次弹出任何确认框；
   - 当会话尚未建立或正处于重连恢复态（`!pi.isSet || waitForFirstImage || vibeReconnectState.active`）时，点击取消/关闭/返回必须 **0 弹窗直接断开并返回**，与首次连接「取消」行为 100% 一致；
   - 退出确认流程必须具备防重入守卫（`_exitConfirmInFlight`），防止快速双击或弹窗期间触发 `PopScope` 叠出双层弹窗；
   - 完整保留可选企业审计备注能力（`allowAskForNoteAtEndOfConnection`），并在真正 `closeConnection()` 前清理 `dialogManager.dismissAll()`。
2. **首连与重连单一视觉真相源（P0）**：
   - 首次连接（`VibeGlassLoadingCard`）与断线重连（`VibeGlassReconnectCard`）必须共享同一套底层液态玻璃卡片框架（`_VibeGlassSurfaceBox`、`VibeOrbitSpinner(showBrandCenter: true)`、标题/副标题排版、`VibeGlassDialogButton(pill: true)`），确保在 iOS 暗房模式与 macOS Light/Dark 模式下视觉语言 100% 统一；
   - 重连卡片渲染全程 **0 个每帧 `BackdropFilter`**（严守 `vibe_legacy_ui_guard_test.dart` 守卫）；
   - 重连卡片挂载时 **严禁强抢键盘焦点**（不调用 `FocusScope.requestFocus()`），避免 iOS 软键盘在切网静默重连瞬间反复闪退；
   - iOS 端重连卡片居中于**可见未遮挡视口**（自动扣除底部 4 槽位栏、已展开的软键盘坞或竖屏操作 Sheet 高度），且绝不阻挡左上角信号诊断微标（`VibeIosSignalBadge`），在横屏/键盘展开/macOS 小窗（PiP）等矮视口下自动进入紧凑排版，零溢出、零截断；
   - 移动端所有交互按钮触控热区满足 `>= 44 × 44 pt`。
3. **零底座侵入与双语铁律（P0）**：
   - 本规格 100% 收敛于 Flutter 客户端层：**0 Rust 改动、0 FRB 导出改动、0 `libs/hbb_common` 改动、0 `deploy/` 改动**；
   - 所有可见文案 100% 走强类型 `VibeL10n` 中英双语，通过 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`。

---

## 2. 分层架构与接口契约

### 2.1 退出确认解耦契约（`dialog.dart` + `vibe_ios_remote_page.dart`）

1. **共享收尾原语（`flutter/lib/common/widgets/dialog.dart`）**：
   - 抽出 `Future<void> executeConfirmedClientClose(FFI ffi)`：负责在**用户已确认或无需二次确认**的前提下，执行可选审计备注（`allowAskForNoteAtEndOfConnection` → `showConnEndAuditDialogCloseCanceled`）、清理 `ffi.dialogManager.dismissAll()` 并调用 `closeConnection()`；
   - 既有 `clientClose(SessionID sessionId, FFI ffi)` 保持对外兼容（未走自定义确认框的上游/辅助页仍弹出 `msgBox` 或直接委托 `executeConfirmedClientClose`）。
2. **iOS 远控统一退出决策函数（纯函数，可独立单测）**：
   - `bool shouldConfirmVibeIosRemoteExit({required bool isPeerInfoSet, required bool isWaitingForFirstImage, required bool isReconnecting})`：
     - 仅当 `isPeerInfoSet && !isWaitingForFirstImage && !isReconnecting` 时返回 `true`（活跃远控中需弹 1 次暗房确认框）；
     - 其余态（首连中、等待首帧、重连恢复中）返回 `false`（0 弹窗直接断开返回）。
3. **iOS 远控三入口收敛至 `_handleExitRemote({bool skipConfirm = false})`**：
   - 「操作」面板 `退出远控` 瓷砖 → `_handleExitRemote()`（活跃态弹 1 次 `VibeGlassConfirmDialog` → `executeConfirmedClientClose(gFFI)`；重连态直接退出）；
   - `PopScope` 侧滑/系统返回 → `_handleExitRemote()`（与「退出远控」完全统一的暗房体验，彻底告别旧版 `关闭 / 是否确认关闭连接？`）；
   - 重连卡片「取消」按钮 → `_handleExitRemote(skipConfirm: true)`（0 弹窗直接退出，与首次连接「取消」及 macOS 重连取消 100% 一致）。

### 2.2 首连 / 重连同源卡片契约（`vibe_glass_dialogs.dart` + iOS / macOS 复用）

1. **共享状态文案解析（`resolveVibeReconnectHeadline(VibeStrings l10n, VibeReconnectState state)`）**：
   - 单一纯函数，消除 iOS 与 macOS 两份重复的 `_headline()` 分支；严格保持既有中英双语映射（`pendingRelaySwitch` / `forceRelay` / `wake` / `network` / `connecting` / `countdown`）。
2. **共享液态玻璃连接卡片骨架（`flutter/lib/common/vibe_glass/vibe_glass_dialogs.dart`）**：
   - 内部提取共享骨架 `_VibeGlassConnectionCard`（同一 `_VibeGlassSurfaceBox`、同一 `VibeOrbitSpinner(showBrandCenter: true)`、同一居中标题/副标题排版、同一 `VibeGlassDialogButton(pill: true)` 胶囊按钮行，并内置 `LayoutBuilder` 矮视口自适应紧凑档 `availableHeight < 240`）；
   - `VibeGlassLoadingCard`（首次连接）：保留原有公开 API、焦点与 `Esc` 行为不变，底层复用 `_VibeGlassConnectionCard`；
   - `VibeGlassReconnectCard`（断线/切网重连）：基于同一 `_VibeGlassConnectionCard` 渲染，不抢键盘焦点，支持：
     - 标题：`resolveVibeReconnectHeadline(l10n, state)`（居中最多 2 行，绝不因窄条被腰斩省略）；
     - 副标题：`state.reasonText.trim()`（非空时居中展示，最多 2 行）；
     - 居中胶囊按钮组（按状态精确呈现，iOS 端每枚外包 `>= 44×44 pt` 热区）：
       - 倒计时态（`!state.isConnecting`）：`立即重试`（`primary` pill）+ 条件 `切中继`（`secondary` pill，仅 `!forceRelay && !pendingRelaySwitch`）+ `取消`（`secondary` pill）；
       - 拨号连接态（`state.isConnecting`）：条件 `切中继`（`secondary` pill，仅 `!forceRelay && !pendingRelaySwitch`）+ `取消`（`secondary` pill）；当仅剩 `取消` 时，布局与首次连接 `VibeGlassLoadingCard` **1:1 完全一致**。
3. **跨平台接入（薄封装零重复）**：
   - `VibeIosReconnectCapsule`（`flutter/lib/mobile/widgets/vibe_ios_reconnect_capsule.dart`）：薄委托至 `VibeGlassReconnectCard`（保留既有公开类与 Widget Key 契约）；在 `VibeIosRemotePage` 中置于柔和暗幕（`Color.fromRGBO(0, 0, 0, 0.45)`）之上、`top: 0` 至 `bottom: math.max(reservedBottomHeight, bottomPanelOcclusionFallback)` 的可见视口正中央，且位于 `VibeIosSignalBadge` 下层以保证信号微标可随时点开诊断；重连激活期间同步隐藏悬浮鼠标按钮（`shouldShowVibeIosFloatingMouseOverlay(..., isReconnecting: isReconnecting)`）；
   - `VibeReconnectCapsule`（`flutter/lib/desktop/widgets/vibe_reconnect_capsule.dart`）：薄委托至 `VibeGlassReconnectCard`（保留既有公开类与 Widget Key 契约）；在 macOS `desktop/pages/remote_page.dart` 中置于 `Positioned.fill` 居中渲染，配与 `OverlayDialogManager` 一致的柔和暗/亮遮罩（Dark `Colors.black45` / Light `Colors.black12`），在标准窗与 PiP 小窗下均零溢出。

---

## 3. 验收基线（Acceptance Baseline）

1. **退出流程自动化验证**：
   - 单测覆盖 `shouldConfirmVibeIosRemoteExit` 全部状态矩阵（活跃连接需确认；未就绪/等首帧/重连中免确认）；
   - 源码与交互校验：`VibeIosRemotePage` 任何退出路径不再调用会弹旧 `msgBox` 的 `clientClose`，统一走 `_handleExitRemote` → `executeConfirmedClientClose`；重入守卫阻止双确认框叠加。
2. **重连卡片视觉与布局自动化验证**：
   - 组件测覆盖 `VibeGlassReconnectCard`、`VibeIosReconnectCapsule`（`393×852` 竖屏、软键盘展开剩余 `340pt` 高度、`852×393` 横屏）与 `VibeReconnectCapsule`（标准窗 + `380×240` PiP 小窗）的中英双语四态（倒计时、网络恢复、唤醒恢复、切中继排队）、按钮可见性与回调、`VibeOrbitSpinner` + `VibeBotBadge` 存在性、`0 BackdropFilter`、零焦点抢占及零 RenderFlex 溢出；
   - 组件测覆盖重连态下 `shouldShowVibeIosFloatingMouseOverlay` 自动隐藏悬浮鼠标按钮。
3. **全量静态门禁与构建预检**：
   - `(cd flutter && flutter analyze --no-pub && flutter test --no-pub)` 全量通过（含 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）；
   - `./scripts/build-ios-dev.sh --check` 通过。

---

## 4. 显式非目标（Explicit Non-Goals）

- 不修改 Rust 底层重连退避算法（`1s → 2s → 4s → 5s`）、`isVibeTransientDisconnectError` 分类黑名单或 `vibe-remote-occupied` / `vibe-taken-over` 接管弹窗；
- 不修改首次连接 `VibeGlassWaitingFrameCard`（阶段二「通道已就绪 → 等待首帧」）或全局 `OverlayDialogManager` 机制；
- 不改动 `file_manager_page.dart`、`terminal_page.dart` 等辅助页既有退出逻辑（除非显式复用 `executeConfirmedClientClose`）；
- 不新增任何 FRB 导出、不修改 `libs/hbb_common`、不改动服务端 `deploy/` 或 Android/Windows/Linux 路径。

---

## 5. 决策台账（Decision Ledger）

| ID | 决策 | 理由 |
| :--- | :--- | :--- |
| **D1** | 在 `dialog.dart` 拆出 `executeConfirmedClientClose(FFI)` 承接已确认收尾（含可选审计备注 + `dismissAll` + `closeConnection`），iOS 远控三退出入口统一收敛至 `_handleExitRemote` | 根治 `VibeGlassConfirmDialog` 确认后再调 `clientClose` 触发旧 `msgBox` 双确认的职责耦合，同时统一 `PopScope` 与重连取消行为 |
| **D2** | 在活跃连接态保留 1 次暗房退出确认；首连中、等待首帧与断线重连态退出 0 弹窗直接断开返回 | 防止误触断开正常会话，同时让重连态「取消」与首次连接「取消」心智完全一致 |
| **D3** | 在 `vibe_glass_dialogs.dart` 抽出首连/重连同源连接卡片骨架 `_VibeGlassConnectionCard` 并新增 `VibeGlassReconnectCard`，iOS 与 macOS 重连胶囊薄委托至该组件并居中展示 | 彻底消除顶部窄条挤压割裂与双端重复实现，使重连与首次连接在表面材质、星轨动画、排版与胶囊按钮上 100% 同源 |
| **D4** | iOS 重连卡片居中于「扣除底部栏/键盘坞/竖屏操作面板后的可见视口」，放在信号微标下层且不抢键盘焦点 | 即使软键盘展开（如输入法打字中途切网）也能稳居上半屏视觉中心不遮挡、不抖键盘，且随时可点左上角信号微标查诊断 |
| **D5** | 重连激活期间隐藏 iOS 悬浮鼠标按键并支持矮视口（横屏/键盘/PiP）紧凑档 | 避免断连黑屏下悬浮鼠标浮钮干扰居中卡片，同时保证所有视口尺寸零溢出 |
