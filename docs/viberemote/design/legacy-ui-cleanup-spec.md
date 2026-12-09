# VibeRemote · macOS 全产品旧 UI 彻底清扫与 `VibeGlass` 视觉统一规格（Zero Legacy UI · V1.0）

> **文档定位**：本规格沉淀 `2026-12-09` 全产品代码级旧 UI 彻查结果，并将剩余全部可触达的上游 RustDesk 旧样式编排为 **4 个独立可领、严格「Figma 先行 → 研发落地」的任务（`L1`–`L4`）**，供新会话 AI Agent 逐项认领执行。
> **关联真相源**：[roadmap.md](../roadmap.md)（`Phase 1G` SSOT）· [macos-ui-spec.md](./macos-ui-spec.md)（`VibeGlass` 令牌与主画板）· [i18n-spec.md](../i18n-spec.md)（双语与零硬编码中文门禁）· [PRD.md](../PRD.md) · [AGENTS.md](../../../AGENTS.md)
> **目标 Figma 文件**：[VibeRemote (Figma)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=0-1)（`fileKey: WGLm5izQ0rOEUII8ELFRd2`，统一复用 `VibeGlass Primitives` / `VibeGlass Semantic` Light & Dark 双模式变量集合，新增 **Section 03 · `VibeGlass` 全站弹层、连接态、菜单与反馈系统**）
> **状态**：`DONE（L1–L4 全部完成并通过 VibeRemote Architect 1+1 终审 APPROVE · macOS 端正式达成 Zero Legacy UI）`

---

## 1. 目标与核心原则

### 1.1 产品目标
彻底消除 macOS 客户端中所有**用户可触达的**上游 RustDesk Material 2 旧 UI 样式（白底灰框 Loading、绿圈大勾消息框、亮蓝 `#0071FF` 默认按钮/进度条、巨号 18px 纯色 Toast、白底硬边右键菜单、原生 `AlertDialog` 与 `MaterialBanner`），使主窗口、远控、文件传输、终端、端口转发、被控连接管理（`--cm`）等全部 7 个窗口的**静态界面 + 动态过渡态 + 异常态 + 菜单/提示反馈** 100% 统一为 **`VibeGlass`（Liquid Glass Cozy Sci-Fi）Light / Dark 双模式视觉语言**。

### 1.2 四条不可妥协的执行铁律
1. **Figma 先行双阶段门禁（强约束）**：
   - 每个任务（`L1`–`L4`）必须先执行 **Stage A（Figma 设计）**：通过 Figma MCP 在 `WGLm5izQ0rOEUII8ELFRd2` 的 Section 03 下完成对应 Light + Dark 双模式画板（`L01`–`L04`），使用 `get_screenshot` 自查零截断/零重叠/高对比度，并将 `node-id` 回填至本文档第 5 节与 [macos-ui-spec.md](./macos-ui-spec.md) 第 4 节；
   - **暂停等待用户确认 Figma 视觉稿（或仅在用户本轮明确指示“设计完直接开发”时自动流转）**，再进入 **Stage B（Flutter 工程实现与验收）**。
2. **零新增 FRB / 最小侵入上游**：
   - 严禁向 `src/flutter_ffi.rs` 新增 FRB 导出或重跑 `flutter_rust_bridge_codegen`；
   - 对 `common.dart`、`common/widgets/dialog.dart`、`models/*.dart` 等共享文件修改时，以 `isMacOS`（或 `isMacOS && !isWeb`）做清晰分支隔离，不破坏上游非 macOS/Web 代码路径，不修改 Rust 核心业务逻辑。
3. **双语与零硬编码中文门禁（`i18n-spec.md`）**：
   - 所有新增/改造的 macOS 专属 UI 文案一律走 `VibeL10n`（`flutter/lib/common/vibe_l10n/`）提供简体中文与英文双语，**绝不写入硬编码中文字符串**，交付前必须通过 `flutter test test/vibe_l10n_guard_test.dart`。
   - 对上游已有 `translate(...)` 透传的错误与连接文案保持多语言兼容，不得丢失后端透传信息（如错误详情、可点击链接、倒计时秒数）。
4. **渲染性能红线**：
   - 在远控 60fps 视频画布上叠加的浮层/弹窗/Toast/菜单（如 `L01` 连接态与 Toast、`L03` 右键菜单、`L04` 轻聊天浮窗）**严禁使用每帧重算的高开销 `BackdropFilter`**（沿用 `M02`/`M03`/`M04`/`AU01` 的零 `BackdropFilter` 高拟真半透明液态玻璃规范，用高透底色 + 顶部高光渐变 + 双层折射描边 + 柔弥散阴影实现），避免视频流掉帧。

---

## 2. 全产品 macOS 可触达旧 UI 彻查清册（代码实证基线）

### 2.1 底层公共旧 UI 底座（5 类根因，波及全产品）

| 编号 | 公共组件 / 根因 | 核心源码位置 | 现状旧样式问题 | 归属任务 |
|---|---|---|---|---|
| **R1** | `OverlayDialogManager.showLoading` & `BotToast.showLoading` | `flutter/lib/common.dart` (`showLoading`)、`flutter/lib/models/model.dart` (`handleToast`) | 嵌套旧 `CustomAlertDialog` + Material 亮蓝 `CircularProgressIndicator` + 亮蓝 `ElevatedButton` 取消钮（即远控与文件传输连接中弹窗）；空文案 Toast 走 `BotToast.showLoading` 默认黑盒圆环 | **`L1`** |
| **R2** | `msgBox` / `msgboxContent` / `msgBoxCommon` / `showConnectedWaitingForImage` | `flutter/lib/common.dart` (`msgBox`, `msgboxContent`, `msgBoxCommon`)、`flutter/lib/models/model.dart` (`showConnectedWaitingForImage`) | 50px 旧式纯色大圆图标（`#32bea6` 绿勾 / `#E04F5F` 红叉 / `#2C8CFF` 蓝叹号）+ 21px 大标题 + 旧按钮与倒计时重连钮（即「成功 · 已连接，等待画面传输…」弹窗，以及全部断连/错误/隐私屏提示/截图结果/文件报错弹窗） | **`L1`** |
| **R3** | `CustomAlertDialog` + `dialogButton` + `MyTheme` Material 2 旧主题 | `flutter/lib/common.dart` (`CustomAlertDialog`, `dialogButton`, `MyTheme.lightTheme`/`darkTheme`) | macOS 下 `CustomAlertDialog` 仅改了浅白/深蓝背景与 18px 圆角，缺乏液态玻璃层次与标准标题区；`MyTheme` 仍使用 `MyTheme.accent = #0071FF`、`Colors.blue`、灰底 `OutlinedButton` 与旧输入框/复选框/菜单主题，导致所有默认控件渗出旧蓝 | **`L1`** |
| **R4** | 全局 Toast（`showToast` & `BotToast.showText`） | `flutter/lib/common.dart` (`showToast`)、`flutter/lib/models/{model,ab_model,user_model}.dart` | `showToast` 为巨号 `fontSize: 18` + `FontWeight.w300` 旧胶囊，被工作台/认证/联系/多屏页签/远控/相对鼠标/文件模型大量直接调用；`BotToast.showText` 为纯红/黑底矩形条 | **`L1`** |
| **R5** | 旧版弹出菜单系统（`mod_menu.PopupMenu` / `mod_menu.showMenu` / `showRightMenu`） | `flutter/lib/desktop/widgets/{material_mod_popup_menu,popup_menu,tabbar_widget,vibe_subwindow_titlebar}.dart` | 白底硬边 8px 圆角 + `#0071FF` 蓝色高亮 + 20px 紧凑旧行高，无 `VibeGlass` 暗色/磨玻璃规范 | **`L3`** |

### 2.2 逐窗口 / 逐页面可触达清单（全部 7 个 macOS 窗口）

| 所属窗口 / 场景 | 可触达旧 UI 项 | 真实触发路径 / 源码位置 | 归属任务 |
|---|---|---|---|
| **主窗口 · 星港工作台** | 「本机设置 → 设置/修改固定密码」弹窗 | `vibe_local_settings_panel.dart` → `desktop_home_page.dart::setPasswordDialog`（旧 `CustomAlertDialog` + 蓝钥匙 + `PasswordStrengthIndicator` 黄/蓝/绿老色条 + 旧 `Chip` 规则） | **`L2`** |
| **主窗口 · 星港工作台** | 「账号中心」二次确认弹窗（退出登录/踢设备/注销） | `vibe_account_center_modal.dart::_showConfirmDialog`（原生 Material `AlertDialog` + `TextButton`） | **`L2`** |
| **主窗口 · 星港工作台** | 复制 ID / 邀请码 / 登录失效 / 未配更新器 Toast | `vibe_home_workbench.dart` / `vibe_auth_modal.dart` / `vibe_contact_modal.dart` → `showToast` | **`L1`** |
| **全子窗共用 · 鉴权与会话生命周期** | 连接中 / 重连中 / 登录中 / 登出等待 Loading | `remote_page.dart`、`file_manager_page.dart`、`terminal_page.dart`、`model.dart::reconnect`、`dialog.dart::_connectDialog`/`enter2FaDialog`、`user_model.dart` | **`L1`** |
| **全子窗共用 · 鉴权与会话生命周期** | 输入连接密码 / 密码错误重试 / 2FA / 终端管理员账密 | `common/widgets/dialog.dart`（`enterPasswordDialog`、`_connectDialog`、`wrongPasswordDialog`、`enter2FaDialog`、`enterUserLoginDialog`、`enterUserLoginAndPasswordDialog`、`DialogTextField`、`PasswordWidget`） | **`L2`** |
| **全子窗共用 · 鉴权与会话生命周期** | 等待被控端接受 / 中继加速提示 / 重启远端确认 / 会话审计备注 | `dialog.dart::showWaitAcceptDialog`、`model.dart::showRelayHintDialog`（含 `Colors.green[700]` 绿按钮）、`dialog.dart::showRestartRemoteDevice`、`dialog.dart::showConnEndAuditDialogCloseCanceled` | **`L2`** |
| **全子窗共用 · 鉴权与会话生命周期** | 多标签关闭确认（`Disconnect all devices?`） | `tabbar_widget.dart::closeConfirmDialog`（远控、文件传输、终端、CM 四个窗口关闭多标签时均会触发） | **`L2`** |
| **远程桌面窗口** | 已连接等待首帧弹窗（`成功 · 已连接，等待画面传输…`） | `models/model.dart::showConnectedWaitingForImage` | **`L1`** |
| **远程桌面窗口** | 隐私屏非主屏提示 / 断连错误 / 截屏反馈 / 相对鼠标 Toast | `vibe_control_center.dart`（`msgBox`）、`model.dart`、`shortcut_model.dart`、`relative_mouse_model.dart`、`vibe_display_tab_bar.dart`、`remote_page.dart` | **`L1`** |
| **远程桌面窗口** | 标题栏 Tab 右键菜单 | `remote_tab_page.dart::_tabMenuBuilder`（`showVibeTabContextMenu` → 旧 `mod_menu.PopupMenu`） | **`L3`** |
| **远程桌面窗口** | 悬浮控制中心 → 快捷键编辑 →「更多快捷键」内的录键与重置弹窗 | `vibe_control_center.dart` → `desktop_keyboard_shortcuts_page.dart` → `common/widgets/keyboard_shortcuts/{page_body,recording_dialog}.dart`（原生 `AlertDialog` + 硬编码红/橙/绿字） | **`L2`** |
| **远程桌面窗口** | 对端主动发来聊天消息时的浮动聊天窗 | `models/chat_model.dart::showChatWindowOverlay` → `common/widgets/overlay.dart::DraggableChatWindow` + `common/widgets/chat_page.dart` | **`L4`** |
| **文件传输窗口** | 新建文件夹 / 重命名 / 不可逆删除确认 / 文件冲突覆盖确认 | `vibe_file_transfer_view.dart::_showCreateFolderDialog`、`models/file_model.dart`（`renameAction`、`showRemoveDialog`、`showFileConfirmDialog`） | **`L3`** |
| **文件传输窗口** | 工具栏「更多 `...`」菜单 & 文件行右键菜单 | `vibe_file_transfer_view.dart`（2 处 `mod_menu.showMenu`） | **`L3`** |
| **终端窗口** | OSC52 远端剪贴板写入请求横幅 | `terminal_tab_page.dart::_showTerminalClipboardNotice`（`BotToast.showCustomNotification` + 原生 Material 2 `MaterialBanner`） | **`L3`** |
| **终端窗口** | 标题栏 Tab 右键菜单（新建标签 / 断连保持会话开关） | `terminal_tab_page.dart::_tabMenuBuilder`（旧 `mod_menu.PopupMenu` + 旧 `SwitchType.scheckbox`） | **`L3`** |
| **端口转发窗口 & CM 窗口** | 连接鉴权/错误弹窗、多连接关闭确认、外框 border 细节 | 共用上述 `OverlayDialogManager` / `closeConfirmDialog`，以及 5 个子窗外层的旧 `MyTheme.color(context).border` | **`L1` / `L2` / `L4`** |
| **macOS 原生菜单栏（顺手补齐）** | 菜单栏 `设置… (⌘,)` 未绑定 action | `flutter/macos/Runner/Base.lproj/MainMenu.xib` + `MainFlutterWindow.swift`（当前点击无响应，应直达主窗「本机设置」） | **`L4`** |

### 2.3 明确排除范围（当前无需处理）
- **macOS 正常模式已不可触达的旧代码**：旧主界面（`DesktopHomePage` 旧分支 / `ConnectionPage` / `PeerCard` / `AddressBook` / `MyGroup`）、旧设置页（`DesktopSettingPage`，已被 `VibeHomeWorkbench.activeOpenSettingsHandler` 拦截）、旧顶部工具栏（`RemoteToolbar`）、旧自动更新弹窗（`update_progress.dart`）、`DesktopViewCameraScreen`、`InstallPage`、`kb_layout_type_chooser.dart`。保留其非 macOS 分支不删，避免扩大回归面。
- **macOS 图标资产**：`AppIcon.icns`、`res/mac-tray-dark-x2.png`、`res/mac-tray-light-x2.png` 已于 `1.10b` 替换为 `V-Prism` 品牌图标。
- **iOS / iPadOS 移动端（`flutter/lib/mobile/**`）**：按 `roadmap.md` 暂缓，待 Phase 2 重启时整体按移动端设计规范重构。

---

## 3. 任务拆解与「Figma 先行 → 研发实现」执行契约（`Phase 1G` · `L1`–`L4`）

> 每个任务都设计为**可在全新会话中被 AI Agent 独立领取并完整交付**。任务执行顺序为：`L1` → (`L2` 与 `L3` 可顺序或并行，共享文件无重叠) → `L4`。

---

### 任务 `L1` · 全局弹层底座、连接态、Toast 与 `MyTheme` macOS 视觉统一 · `DONE`

- **对应 Roadmap**：`L1` ｜ **状态**：`DONE`（Stage A Figma & Stage B 工程实现已全部完成） ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：`I4`, `U4`
- **核心目标**：用统一、高辨识度的 `VibeGlass` 视觉系统彻底替换截图 1/2/3 所在的全局弹窗/Loading/消息框/Toast/Theme 底座，一次消除全产品 70% 的旧 UI 露馅点。

#### Stage A · Figma 先行设计（必须先完成并视觉走查）
在 `WGLm5izQ0rOEUII8ELFRd2` 中新建 **Section 03 · `VibeGlass` 全站弹层、连接态、菜单与反馈系统**，并在其内创建两张画板：
1. **`L01` · 全局弹层、连接过渡态与 Toast 套件（Light · `1440 × 960`）**
2. **`L01-Dark` · 全局弹层、连接过渡态与 Toast 套件（Dark · `1440 × 960`）**

画板内必须包含并完整排布以下 **6 组核心标本**（贴近真实场景背景，如远控深色画布 + 文件传输亮色窗口）：
1. **连接中 Loading 卡片（替代截图 1 & 截图 3）**：
   - 紧凑居中玻璃卡（宽 `300–320px`、圆角 `20px`、高光双描边、柔阴影），顶部 `V-Prism` 微光徽章 + 精致轨道旋转环（品牌紫蓝渐变，取代粗暴 Material 蓝环）、清晰状态标题（如「正在连接…」/「正在验证…」）+ 可选目标设备副标题、柔和次级「取消」胶囊按钮（不再用扎眼蓝底白字主按钮作为「取消」！）。
2. **已连接 · 等待首帧过渡卡片（替代截图 2）**：
   - 统一为流畅的连接第二阶段视觉（如翠绿/星轨进度指示 + `已连接` + `正在等待远端画面传输…` + 轻质「取消」按钮），与「正在连接…」无缝过渡，彻底淘汰 50px 旧绿圆圈大勾 + 「成功」突兀大字。
3. **语义消息弹窗 `msgBox` 4 种状态标本**：
   - `Info`（星轨蓝紫软底徽章）、`Success`（薄荷绿软底徽章）、`Warning / Insecure Connection`（琥珀软底徽章）、`Error + 倒计时重连`（珊瑚红软底徽章 + `重新连接 (5s)` 星轨主按钮 + `取消/关闭` 柔底次按钮），包含可选择错误正文与可点击链接样式。
4. **通用弹层外壳 `VibeGlassDialog` 与按钮层级规范**：
   - 明确 `Primary`（星轨渐变 `VibeOrbitButton`）、`Secondary`（磨玻璃描边柔和按钮）、`Danger`（珊瑚红柔底/实底确认钮）、`Ghost` 四类按钮规范与标准 `padding / spacing / typography`。
5. **全局 Toast 轻量磨玻璃胶囊（4 态）**：
   - 替代旧 `18px` 巨型胶囊与 `BotToast` 丑红条：精致 `12.5–13px` 紧凑胶囊（默认中性 / 成功绿点 / 警告琥珀 / 错误珊瑚红），顶部或底部柔和居中悬浮，含小图标与短文案。
6. **轻态 `MyTheme` macOS 基础控件色板对照**：
   - 展示切换 `#0071FF` 为 `VibeGlass` 品牌紫蓝后的 `Checkbox`、`Radio`、`Switch`、`TextField` 聚焦态、`LinearProgressIndicator` / `CircularProgressIndicator` 样式。

#### Stage B · Flutter 工程实现与验收
- **建议新增模块**：`flutter/lib/common/vibe_glass/vibe_glass_dialogs.dart`（集中提供 `VibeGlassDialogShell`、`VibeGlassLoadingCard`、`VibeGlassMsgBox`、`VibeGlassDialogButton`、`VibeGlassToast` 等纯 Widget，保持 `common.dart` 改动薄且清晰）。
- **核心接入点**：
  - `flutter/lib/common.dart`：macOS 分支替换 `OverlayDialogManager.showLoading`、`CustomAlertDialog`、`msgBox` / `msgboxContent` / `msgBoxCommon`、`dialogButton`、`showToast`，并更新 macOS 下 `MyTheme.lightTheme` / `darkTheme` 的 `colorScheme`、`elevatedButtonTheme`、`outlinedButtonTheme`、`textButtonTheme`、`checkboxTheme`、`inputDecorationTheme`、`progressIndicatorTheme`、`popupMenuTheme`。
  - `flutter/lib/models/model.dart`：macOS 下升级 `showConnectedWaitingForImage` 与 `handleToast`（让后端 `toast` 事件与空文案 loading 走 `VibeGlass` 样式）。
  - `flutter/lib/models/ab_model.dart` & `flutter/lib/models/user_model.dart`：macOS 下 `BotToast.showText` 统一收敛到 `VibeGlass` 语义错误/提示 Toast。
- **验收标准（DoD）**：
  - [x] Figma `L01` / `L01-Dark` 已落盘、通过 `get_screenshot` 自检并回填 `node-id`（Section 03 `54:1085` · Light `54:1087` · Dark `54:1407`）；
  - [x] 截图 1（远控连接中）、截图 2（已连接等待首帧）、截图 3（文件传输连接中）、终端连接中、控制中心隐私屏提示、工作台所有 `showToast` 全部切换为 `VibeGlass` 样式；
  - [x] Light / Dark 双模式与中/英双语均无溢出、无硬编码中文、零每帧 `BackdropFilter`；
  - [x] `flutter analyze --no-pub` 0 新增 issues；新增 `flutter/test/vibe_glass_dialogs_test.dart` 并与全量 `flutter test --no-pub`（`+378 ~2`，含 `vibe_l10n_guard_test.dart`）全部通过。

---

### 任务 `L2` · 高频鉴权、密码、设置与确认弹窗全量精修 · `DONE`

- **对应 Roadmap**：`L2` ｜ **状态**：`DONE`（Stage A Figma & Stage B 工程实现已全部完成） ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：`L1`
- **核心目标**：在 `L1` 统一弹层底座之上，精修所有带输入框、密码强度、校验规则、复选框或高危确认交互的业务弹窗，彻底消灭旧表单与原生 `AlertDialog`。

#### Stage A · Figma 先行设计（必须先完成并视觉走查）
在 Section 03 下创建两张画板：
1. **`L02` · 鉴权、固定密码与确认弹窗套件（Light · `1440 × 1040`）**
2. **`L02-Dark` · 鉴权、固定密码与确认弹窗套件（Dark · `1440 × 1040`）**

画板内必须涵盖以下 **6 组表单/确认弹窗**：
1. **连接密码 / 2FA / 终端管理员账密弹窗**：密码显隐切换、`记住密码` 精致复选行、报错态、错误密码重试态、2FA 六位输入态。
2. **设置 / 修改固定密码弹窗**（首页「本机设置」入口）：双密码输入、平滑圆角 3 段强度条（替换黄/蓝/绿粗块）+ 柔底规则胶囊（数字 / 大写 / 小写 / ≥8 位，命中亮薄荷绿）。
3. **等待对方同意 & 中继加速提示弹窗**：清晰连接说明 + 统一视觉层级的「通过中继连接 / 重试 / 取消」按钮组（移除突兀旧绿按钮）。
4. **高危/多标签确认弹窗**：多标签窗口关闭确认（`断开所有设备？` + `关闭多个标签页前确认` 勾选）、重启远端设备确认、账号中心二次确认（退出登录 / 踢出设备 / 注销，危险态珊瑚红主钮）。
5. **快捷键录制弹窗 & 恢复默认确认弹窗**（悬浮控制中心 → 更多快捷键内部）：大号居中实时键帽预览区 + 有效/冲突/禁用语义徽章 + 冲突替换确认 + 恢复默认确认。
6. **会话结束审计备注弹窗**（若策略启用）：多行玻璃输入域 + 确定/取消。

#### Stage B · Flutter 工程实现与验收
- **核心改造点**：
  - `flutter/lib/common/widgets/dialog.dart`：macOS 精修 `_connectDialog`（覆盖 `enterPasswordDialog` / `enterUserLoginDialog` / `enterUserLoginAndPasswordDialog`）、`wrongPasswordDialog`、`enter2FaDialog`、`showWaitAcceptDialog`、`showRestartRemoteDevice`、`showConnEndAuditDialogCloseCanceled`、`DialogTextField`、`PasswordWidget`。
  - `flutter/lib/models/model.dart`：精修 `showRelayHintDialog`（去除硬编码 `Colors.green[700]`）。
  - `flutter/lib/desktop/pages/desktop_home_page.dart`（或抽离独立 `vibe_password_dialog.dart` 供 `vibe_local_settings_panel.dart` 调用）：macOS 精修 `setPasswordDialog` 与密码强度/规则指示器。
  - `flutter/lib/desktop/widgets/tabbar_widget.dart`：精修 `closeConfirmDialog`（统一覆盖远控/文件/终端/CM 四窗）。
  - `flutter/lib/desktop/widgets/vibe_account_center_modal.dart`：`_showConfirmDialog` 改用统一 `VibeGlass` 确认弹窗组件。
  - `flutter/lib/common/widgets/keyboard_shortcuts/{page_body,recording_dialog}.dart`：macOS 下「恢复默认」与「录制快捷键」弹窗全面 `VibeGlass` 化。
- **验收标准（DoD）**：
  - [x] Figma `L02` / `L02-Dark` 已落盘、通过 `get_screenshot` 自检并回填 `node-id`（Light `62:1085` · Dark `62:1525`）；
  - [x] 所有上述弹窗在 macOS Light/Dark + 中/英文下 100% 为 `VibeGlass` 风格，回车提交 / `Esc` 取消 / 表单校验 / 冲突检测行为与既有逻辑完全一致；
  - [x] `flutter analyze --no-pub` 0 新增 issues；新增 `flutter/test/vibe_glass_form_dialogs_test.dart` 并与全量 `flutter test --no-pub`（`+388 ~2`，含 `vibe_l10n_guard_test.dart` 及专家审查 `P1-1`/`P1-2` 回归测试）全部通过。

---

### 任务 `L3` · 文件传输与终端专属弹窗、全产品右键/弹出菜单与 OSC52 通知条重构 · `DONE`

- **对应 Roadmap**：`L3` ｜ **状态**：`DONE`（Stage A Figma & Stage B 工程实现已全部完成） ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：`L1`（可与 `L2` 并行，修改文件面无重叠）
- **核心目标**：收口文件传输高频文件操作弹窗、彻底替换全产品 4 处旧 `mod_menu.PopupMenu` 为原生感 `VibeGlass` 上下文菜单，并替换终端 OSC52 旧 `MaterialBanner`。

#### Stage A · Figma 先行设计（必须先完成并视觉走查）
在 Section 03 下创建两张画板：
1. **`L03` · 文件操作弹层、液态玻璃上下文菜单与终端通知条（Light · `1440 × 960`）**
2. **`L03-Dark` · 文件操作弹层、液态玻璃上下文菜单与终端通知条（Dark · `1440 × 960`）**

画板内必须涵盖以下 **3 大模块**：
1. **文件传输 4 枚高频弹窗**：
   - 新建文件夹弹窗（图标 + 输入框 + 错误校验态）；
   - 重命名弹窗（预填原名 + 校验态）；
   - 不可逆删除确认弹窗（珊瑚红危险警示 + 目标路径 + `对所有冲突应用此操作` 复选框 + 危险确认钮）；
   - 文件冲突覆盖确认弹窗（冲突文件名 + 相同文件提示块 + 全部应用复选框 + `跳过 / 覆盖 / 取消` 三按钮清晰层级）。
2. **全产品统一 `VibeGlass` 上下文 / 下拉菜单体系（4 处真机场景标本）**：
   - 远控窗口 Tab 右键菜单（移至新窗口、重启远端、锁屏、复制指纹、关闭）；
   - 终端窗口 Tab 右键菜单（新建标签、分隔线、`断开时保持终端会话` 勾选开关）；
   - 文件传输工具栏「更多 `...`」菜单（显示隐藏文件开关、按名称/时间/大小排序、刷新等）；
   - 文件传输列表行右键菜单（发送/接收、重命名、删除，危险项珊瑚红高亮）。
   - 统一规范：圆角 `14px`、高透磨玻璃底 + 折射描边 + 柔弥散阴影、舒适项高 `32–34px`、悬停圆角高光条（`radius 8px`）、左图标/右快捷键或勾选态、细分隔线。
3. **终端 OSC52 剪贴板授权浮层通知条**：
   - 替代旧 Material 2 `MaterialBanner`：悬浮于终端顶部居中的紧凑 `VibeGlass` 通知条（图标 + 简明说明 + `允许 / 拒绝` 胶囊按钮），不硬撑页面布局、不破坏深色终端沉浸感。

#### Stage B · Flutter 工程实现与验收
- **建议新增模块**：`flutter/lib/common/vibe_glass/vibe_glass_menu.dart`（统一 `showVibeGlassContextMenu` / `VibeGlassMenuItem` / `VibeGlassMenuToggleItem` / `VibeGlassMenuDivider`，供 4 处入口复用，避免手写 4 份样式）。
- **核心改造点**：
  - `flutter/lib/desktop/widgets/vibe_file_transfer_view.dart`：替换 `_showCreateFolderDialog`、工具栏「更多 `...`」菜单与文件行右键菜单。
  - `flutter/lib/models/file_model.dart`：macOS 下改造 `renameAction`、`showRemoveDialog`、`showFileConfirmDialog`。
  - `flutter/lib/desktop/pages/remote_tab_page.dart`：macOS 下 `_tabMenuBuilder` 切换为 `VibeGlass` 上下文菜单。
  - `flutter/lib/desktop/pages/terminal_tab_page.dart`：macOS 下 `_tabMenuBuilder` 切换为 `VibeGlass` 上下文菜单；`_showTerminalClipboardNotice` 替换原生 `MaterialBanner` 为 `VibeGlass` 顶部浮层通知条。
- **验收标准（DoD）**：
  - [x] Figma `L03` / `L03-Dark` 已落盘、通过 `get_screenshot` 自检并回填 `node-id`（Light `66:1093` · Dark `66:1528`）；
  - [x] 文件传输 4 弹窗、4 处右键/更多菜单、终端 OSC52 通知条在 Light/Dark + 中/英文下全部 100% 切换为 `VibeGlass` 且功能交互零回归（勾选态、排序、多选删除/覆盖「全部应用」、终端持久会话开关均正常）；
  - [x] `flutter analyze --no-pub` 0 新增 issues；新增 `flutter/test/vibe_glass_menu_and_file_dialogs_test.dart` 并与全量 `flutter test --no-pub`（`+398 ~2`，含 `vibe_l10n_guard_test.dart` 及专家审查 `P1`/`P2` 回归测试）全部通过。

---

### 任务 `L4` · 远控聊天浮窗收口、细节补齐与零旧 UI 回归门禁 · `DONE`

- **对应 Roadmap**：`L4` ｜ **状态**：`DONE`（Stage A Figma、Stage B 工程实现、Release 实包验收与 Architect 1+1 终审已全部完成） ｜ **负责角色**：`VibeRemote Senior Client Engineer` + **`VibeRemote Architect`（终审）**
- **前置依赖**：`L2`, `L3`
- **核心目标**：完成最后一处可触达残余（远控收到对端聊天消息的浮窗）与原生菜单/子窗边框细节收口，并建立自动化静态防回退测试 + Release 实包验收，宣告 macOS 端正式达成 **Zero Legacy UI**。

#### Stage A · Figma 先行设计（必须先完成并视觉走查）
在 Section 03 下创建两张画板：
1. **`L04` · 远控轻聊天浮窗与 Zero Legacy UI 验收总览（Light · `1440 × 900`）**
2. **`L04-Dark` · 远控轻聊天浮窗与 Zero Legacy UI 验收总览（Dark · `1440 × 900`）**

画板内必须包含：
1. **远控收到对端消息时的轻量化 `VibeGlass` 聊天浮窗**（替代旧灰框 `DraggableChatWindow` + `ChatPage`）：紧凑可拖拽玻璃卡片（宽 `320px`、圆角 `18px`、零每帧 `BackdropFilter`）、可折叠标题条（对端设备名 + 收起/关闭）、精致气泡消息流与圆角输入发送条；同时在设计评审时供用户拍板「保留轻量玻璃浮窗」或「按极简定位在 macOS 静默屏蔽」。
2. **全产品 7 窗口无旧 UI 视觉走查拼图（主窗 / 远控 / 文件 / 终端 / 端口转发 / CM / 菜单与通知）**：确保全套字号、圆角、主色、暗色模式与图标体系 100% 同源无割裂。

#### Stage B · Flutter / macOS 工程实现与总验收
- **核心改造点**：
  - `flutter/lib/common/widgets/overlay.dart` & `flutter/lib/common/widgets/chat_page.dart`：按 Stage A 评审定案，在 macOS 下升级 `DraggableChatWindow` + `ChatPage` 为 `VibeGlass` 轻浮窗（或若评审裁定收口，则优雅收口且零崩溃）。
  - `flutter/macos/Runner/Base.lproj/MainMenu.xib` + `MainFlutterWindow.swift` + `vibe_home_workbench.dart`：为 macOS 原生菜单栏 `设置… (⌘,)` 补齐 action 绑定，唤醒主窗并直达「本机设置」。
  - 统一复核 5 个子窗口（`remote_tab_page`、`file_manager_tab_page`、`port_forward_tab_page`、`terminal_tab_page`、`server_page`）外框 `MyTheme.color(context).border` 与主题背景色衔接，确保暗色/浅色模式无生硬灰边。
  - **落地静态防回退门禁** `flutter/test/vibe_legacy_ui_guard_test.dart`：扫描 `flutter/lib/desktop/**/vibe_*.dart` 与 `flutter/lib/common/vibe_glass/**/*.dart`，禁止新代码回引入裸 `AlertDialog`、`MaterialBanner`、旧 `mod_menu.showMenu`、`MyTheme.accent` / `Color(0xFF0071FF)` 硬编码亮蓝或 `CustomAlertDialog`（维护精确最小白名单，如有例外必须显式注释原因）。
- **验收标准（DoD）**：
  - [x] Figma `L04` / `L04-Dark` 已落盘、通过 `get_screenshot` 自检并回填 `node-id`（Section 03 扩展至 `3120 × 4320` · Light `72:1103` · Dark `72:1468`，按方案 A 落地轻量化 `VibeGlass` 聊天浮窗）；
  - [x] `flutter analyze --no-pub` 0 新增 issues；
  - [x] `flutter test --no-pub`（`+410 ~2`，含 `vibe_legacy_ui_guard_test.dart`、`vibe_glass_chat_overlay_test.dart` 与 `vibe_l10n_guard_test.dart`）全绿；
  - [x] 运行 `./scripts/build-macos-dev.sh --release --test` 与终修重编验证 Release `VibeRemote.app`（`74.7MB`、`codesign --verify --deep --strict` OK、Rust `--lib` `342/342` + `clipboard` `22/22` 与全量 Flutter 测试全绿）；
  - [x] 通过 **`VibeRemote Architect` 1+1 独立评审 `APPROVE`（0 P0 / 0 P1 / 0 P2，已闭合 `P1-1` 与 `P2-1`）**，并更新 `docs/viberemote/roadmap.md` 状态。

---

## 4. 任务依赖与并行拓扑

```text
  I4 & U4 (已完成)
         │
         ▼
    ┌─────────┐
    │   L1    │  Figma L01/L01-Dark → 全局底座 (Loading / msgBox / Toast / MyTheme)
    └────┬────┘
    ┌────┴────────────────┐
    ▼                     ▼
┌─────────┐         ┌─────────┐
│   L2    │         │   L3    │   (L2 与 L3 文件面互斥，可顺序或并行)
│ 鉴权/密码│         │ 文件弹窗 │
│ 与确认  │         │ 菜单/横幅│
└────┬────┘         └────┬────┘
    └────┬────────────────┘
         ▼
    ┌─────────┐
    │   L4    │  Figma L04/L04-Dark → 聊天浮窗收口 + ⌘, 菜单 + 零旧 UI 防回退门禁 + 终审
    └─────────┘
```

---

## 5. Figma 节点索引（Section 03 · 随 `L1`–`L4` Stage A 逐项回填）

> 目标文件：[VibeRemote (Figma)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=0-1)（`fileKey: WGLm5izQ0rOEUII8ELFRd2`）

| 任务 ID | 画板 ID | 画板名称 | 建议尺寸 | 状态 | Figma `node-id` |
|---|---|---|---|---|---|
| `L1` | **Section 03** | `VibeGlass` 全站弹层、连接态、菜单与反馈系统 | `3120 × 4320`（`L01`–`L04` 全部就位） | `[x]` 已创建 | [`54:1085`](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1085) |
| `L1` | **`L01` / `L01-Dark`** | 全局弹层、连接过渡态与 Toast 套件（Light & Dark） | `1440 × 960` × 2 | `[x]` 已定稿并落地 | [`54:1087` (Light)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1087) · [`54:1407` (Dark)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1407) |
| `L2` | **`L02` / `L02-Dark`** | 鉴权、固定密码与确认弹窗套件（Light & Dark） | `1440 × 1040` × 2 | `[x]` 已定稿并落地 | [`62:1085` (Light)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=62-1085) · [`62:1525` (Dark)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=62-1525) |
| `L3` | **`L03` / `L03-Dark`** | 文件操作弹层、液态玻璃上下文菜单与终端通知条（Light & Dark） | `1440 × 960` × 2 | `[x]` 已定稿并落地 | [`66:1093` (Light)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=66-1093) · [`66:1528` (Dark)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=66-1528) |
| `L4` | **`L04` / `L04-Dark`** | 远控轻聊天浮窗与 Zero Legacy UI 验收总览（Light & Dark） | `1440 × 900` × 2 | `[x]` 已定稿并落地 | [`72:1103` (Light)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=72-1103) · [`72:1468` (Dark)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=72-1468) |

---

## 6. 给新会话 AI Agent 的标准领取口令

每次新开会话认领一个任务时，直接复制以下口令（把 `LX` 替换为 `L1` / `L2` / `L3` / `L4`）：

> **仅做 Stage A（Figma 先行出图，确认后再编码）**：
> 「请阅读 `docs/viberemote/design/legacy-ui-cleanup-spec.md`、`docs/viberemote/design/macos-ui-spec.md` 和 `docs/viberemote/roadmap.md`，领取 **Phase 1G · 任务 `LX`**。严格遵循 **Figma 先行**：先在 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 复用既有 `VibeGlass` 变量体系完成本任务对应的 Light & Dark 画板并通过 `get_screenshot` 自检，回填节点链接并展示截图给我评审确认；**在我确认 Figma 稿前不要修改业务代码**。」

> **确认 Figma 稿后进入 Stage B（研发实现与验收）**：
> 「Figma 稿确认通过，请继续完成 **Phase 1G · 任务 `LX` 的 Stage B（Flutter 工程实现与验收）**：严格 1:1 对齐已定稿的 Figma 画板，遵守零新增 FRB、零每帧 `BackdropFilter` 与 `vibe_l10n_guard_test.dart` 双语零硬编码中文门禁，补齐单测/Widget 测并跑通 `flutter analyze` 与 `flutter test`，最后汇报变更清单、验证结果、回归面与未验证边界，并更新 `docs/viberemote/roadmap.md`。」
