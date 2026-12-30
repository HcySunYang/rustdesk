# VibeRemote · 全保真硬件级 Mac 键盘与组合键规格说明书

> **文档定位**：针对 iOS「电脑键盘」、快捷按钮条、底栏热键（Mission Control / Show Desktop）及 macOS 被控端键盘注入管线中暴露的组合键失效问题（如 `Ctrl + ←/→` 切屏失败、`Ctrl + ↑` 调度中心失败、`Option + 字符` 失效、`⌘ + Tab` 无法常驻切应用、`Enigo` 残留修饰键污染会话态等），确立 **「100% 拟真 Mac 物理键盘」** 的全链路技术契约与硬不变量。
>
> **关联文档**：[remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) · [PRD.md](./PRD.md) · [docs/outline.json](../outline.json)

---

## 1. 问题定义与硬不变量

### 1.1 根因概要
iOS「电脑键盘」、快捷条与底栏热键均经 `bind.sessionInputKey(...)` → `src/ui_session_interface.rs::_input_key` 发送 **`KeyboardMode::Legacy`** 单包事件，由 macOS 被控端 `legacy_keyboard_mode` → `Enigo` 注入，存在 7 项结构性缺陷：
1. `Enigo::post_event` 强制执行 `event.set_flags(self.flags)`，抹掉了 CoreGraphics 为方向键自动附带的 `SecondaryFn (0x800000) | NumericPad (0x200000)` 及为 `F1–F20 / Home / End / PgUp / PgDn / ForwardDelete` 附带的 `SecondaryFn`，导致 macOS `AppleSymbolicHotKeys`（#79/#81 切屏、#32 Mission Control、#33 App Exposé、#36 Show Desktop 等）全部静默失效；
2. `legacy_keyboard_mode` 在 macOS 上跳过 `press_modifiers`，从未发出真实修饰键 `FlagsChanged`（按下/抬起），既破坏 `⌘+Tab` App Switcher，又导致 `CombinedSessionState` 残留幽灵修饰键（如 `Ctrl+Cmd+Q` 后残留 `0x140000`），且 `en.flags` 未在 key-up 后清零、污染后续鼠标与序列事件；
3. `has_hotkey_modifiers` 在 macOS 上硬编码排除 `Alt`（`Option`），导致全部 `Option + 字母/数字/符号` 快捷键误走 `key_sequence`（keycode = `0`、无 key-up）；
4. `Enigo::add_flag` 静默丢弃 `Option` 与所有右侧修饰键（`RightShift`/`RightControl`/`RightAlt`/`RWin`）；
5. `VK_CAPITAL` 走 `Legacy` 绕过了 `map_keyboard_mode` 的 `handle_remote_capslock_tap()`（macOS 中英文切换与 CapsLock）；
6. `KeyEvent::Seq`（纯文本输入）切回 `LAST_KEY_LEGACY_MODE = true`，破坏长按修饰键期间鼠标对 `CombinedSessionState` 的继承；
7. iOS「电脑键盘」修饰键仅为本地布尔值，在「组合键模式」下无法真实按住远端修饰键（无法 `⌘+Tab` 连续切应用、无法 `⌘/⇧/⌥/⌃ + 点击/拖拽` 画布）。

### 1.2 硬不变量（Hard Invariants）
1. **零新增 FRB、零改 `libs/hbb_common`**：严禁向 `src/flutter_ffi.rs` 新增 FRB 导出，严禁运行 `flutter_rust_bridge_codegen`，默认零改动 `libs/hbb_common`。
2. **原生 `KeyboardMode::Map` 优先（macOS 对端单一真相源）**：当客户端 `Session::input_key` 面向 macOS 对端且对端支持 `KeyboardMode::Map` 时，全部具备 macOS 硬件虚拟键码（`kVK_*`）的按键与组合键必须发送真实 `KeyboardMode::Map` 物理键码事件（与 Mac↔Mac、外接物理键盘及键鼠共享同源），并天然兼容已部署的 macOS 被控端。
3. **macOS 被控端 `Enigo`/`Legacy` 零污染**：保留并合并键码固有 flags（`SecondaryFn` / `NumericPad` / `Help`）于 KeyDown、于 KeyUp 显式清除防粘连；`press` 组合键补全修饰键按放并清零 `en.flags`；`KeyEvent::Seq` 不篡改 `LAST_KEY_LEGACY_MODE`。
4. **中文输入法安全与零卡键铁律**：
   - 单发模式（未勾选「组合键模式」）不提前发送裸 `Shift`/`Ctrl`/`Opt`/`⌘` 按下，防止点错取消时触发远端搜狗/微信/系统拼音单按 `Shift` 切中英；Page 1 纯字符/符号输入继续走 `onSendString`（`Seq`）绕过远端中文 IME。
   - 「组合键模式」勾选时点亮的修饰键实时按住远端，但在取消「组合键模式」、切至「输入法」、关闭键盘坞、展开抽屉/弹层、App 进入后台（`inactive`/`paused`）、断连或页面销毁时必须 **100% 释放全部已按住远端修饰键**。
5. **Apple-only 与双静态守卫**：零新增非 Apple 平台代码；100% 通过 `cargo test --offline --lib`、`flutter analyze --no-pub`、`flutter test --no-pub`（含 `vibe_l10n_guard_test`、`vibe_legacy_ui_guard_test`）及性能敏感面防劣化基准检查（`exit 0`）。

---

## 2. 三层架构与接口契约

### Layer 1 · Rust 客户端 `Session::input_key` 原生 macOS `Map` 派发（`src/ui_session_interface.rs`）
- 新增纯函数级键名映射 `macos_virtual_keycode_for_input_key(name: &str) -> Option<u16>`，完整覆盖：
  - 修饰键：`VK_CONTROL` / `Control_L` (`0x3B`), `RControl` / `Control_R` (`0x3E`), `VK_SHIFT` / `Shift_L` (`0x38`), `RShift` / `Shift_R` (`0x3C`), `VK_MENU` / `Alt_L` (`0x3A`), `RAlt` / `Alt_R` (`0x3D`), `Meta` / `Meta_L` (`0x37`), `RWin` / `Meta_R` (`0x36`)；
  - 字母 `a`–`z` / `VK_A`–`VK_Z`、数字 `0`–`9` / `VK_0`–`VK_9`；
  - 编程符号 `VK_MINUS` (`-`), `VK_PLUS` (`=`), `VK_LBRACKET` (`[`), `VK_RBRACKET` (`]`), `VK_BACKSLASH` (`\`), `VK_SEMICOLON` (`;`), `VK_QUOTE` (`'`), `VK_COMMA` (`,`), `.`, `VK_SLASH` (`/`), `` ` ``；
  - 导航与控制键：`VK_LEFT` (`0x7B`), `VK_RIGHT` (`0x7C`), `VK_DOWN` (`0x7D`), `VK_UP` (`0x7E`), `VK_HOME` (`0x73`), `VK_END` (`0x77`), `VK_PRIOR` (`0x74`), `VK_NEXT` (`0x79`), `VK_ESCAPE` (`0x35`), `VK_TAB` (`0x30`), `VK_SPACE` (`0x31`), `VK_RETURN` / `VK_ENTER` (`0x24`), `VK_BACK` (`0x33`), `VK_DELETE` (`0x75`), `VK_CAPITAL` (`0x39`)；
  - 功能键：`VK_F1`–`VK_F12`。
- `build_macos_map_key_events(name, down, press, alt, ctrl, shift, command) -> Option<Vec<KeyEvent>>`：
  - `press == true`：按固定顺序（`Control`, `Option`, `Shift`, `Command`，排除与主键同码的修饰键）发出 `mod down` → `key down` → `key up` → `mod up`（逆序）；
  - `press == false`：发出单条 `KeyEvent { mode: Map, chr: keycode, down }`；
  - 无 `kVK_*` 映射的功能键（如 `LOCK_SCREEN`、`CTRL_ALT_DEL`）或非 ASCII 字符返回 `None`，透明回落原有 `_input_key`（`Legacy`）路径。
- 触发条件：对端平台为 macOS（`self.peer_platform().eq_ignore_ascii_case("mac os") || eq_ignore_ascii_case("macos")`）且支持 `KeyboardMode::Map`（经 `check_keyboard_mode_supported` 校验）。
- **会话级虚拟修饰键同步至 `MouseEvent.modifiers`**：`Session` 维护无锁 `AtomicU8` 位掩码 `held_virtual_modifiers`，`input_key(..., press: false)` 按下/抬起修饰键时同步置位/清位（在 `close` / `reconnect` / `io_loop` 退出时归零），并在 `Session::send_mouse` 中与 `keyboard::client::get_modifiers_state` 合并后再构建 `MouseEvent.modifiers`，确保 macOS 被控端 `handle_mouse_simulation_` → `fix_modifiers` 在 `MOUSE_TYPE_DOWN` 时保持按住态而不强行 `key_up`。

### Layer 2 · iOS「电脑键盘」修饰键真实硬件生命周期（`vibe_ios_virtual_mac_keyboard.dart` & `vibe_ios_remote_page.dart`）
- `VibeIosVirtualMacKeyboardController` 新增可选异步回调 `onModifierHoldChange(VibeIosVirtualModifier mod, bool down) -> FutureOr<void>` 与实时持有集合 `_liveHeldModifiers`：
  - **单发模式（`comboLock == false`）**：点击修饰键仅本地预锁，不向远端发 `down`；
    - 触发主键时把当前预锁修饰键传给 `onSendKey`（原子发 `Map` 组合键），随后自动释锁；
    - 在画布执行点击时若存在单发预锁修饰键，通过 `runWithOneShotModifiers` 严格串行 `await` 修饰键 `down` → `await` 点击 → `finally` 中 `await` 修饰键 `up` 并自动释锁（消除 FRB 线程池乱序竞态，支持单手 `⌘+Click`、`⇧+Click`、`⌥+Click`、`⌃+Click`）。
  - **组合键模式（`comboLock == true`）**：
    - 点亮任意修饰键立即发送 `onModifierHoldChange(mod, true)`（`sessionInputKey(name: modKeyName, down: true, press: false)`）；
    - 熄灭时立即发送 `onModifierHoldChange(mod, false)`；
    - 开启 `comboLock` 时把已预锁的修饰键立即同步为远端按住态；
    - 发送主键（含 `Page 2` 预设组合键 `⌘L`/`⌘K`/`⌘S`/`⌘Tab`/`⌘Space` 与长按连发键、以及快捷条）时，自动过滤掉已在 `_liveHeldModifiers` 中由远端真实按住的修饰键，确保**不会在主键抬起后误释放正在按住的修饰键**（从而让 `⌘+Tab` App Switcher 常驻、连续 `Ctrl+←/→` 切屏、连续 `Shift+←` 选字流畅工作）。
    - `clearModifiersAndWait()` 按逆序向远端补发全部 `_liveHeldModifiers` 的 `down: false` 并等待完成；在页面 `dispose()` 与文件传输交接中必须**先完成释放再调用 `bind.sessionClose`**，且订阅 `gFFI.ffiModel.vibeReconnectState` 在断连重连（`active == true`）及关闭键盘坞/切 Tab/抽屉/App `inactive`/`paused`/`hidden`/`detached` 全路径立即释放防粘键。

### Layer 3 · macOS 被控端 `Enigo` & `input_service.rs` 根因修复（`libs/enigo/src/macos/macos_impl.rs` + `src/server/input_service.rs` + `src/server/connection.rs`）
1. `Enigo::add_flag`：完整映射 `Shift | RightShift`、`Control | RightControl`、`Alt | Option | RightAlt`、`Meta | RWin | Command | Super | Windows`。
2. `Enigo::post` / `post_event`：移除 `kVK_F11` 硬编码特判；新增纯函数 `macos_intrinsic_key_flags(keycode: u16) -> CGEventFlags`（方向键 `SecondaryFn | NumericPad`、`F1–F20 / Home / End / PgUp / PgDn / ForwardDelete` `SecondaryFn`、`Help` `SecondaryFn | Help`），在 `KeyDown` 时将 `self.flags | intrinsic_flags` 合并写入，在 `KeyUp` 时将 `self.flags & !intrinsic_flags` 写入，防止 `SecondaryFn` / `NumericPad` 粘连。
3. `has_hotkey_modifiers`（macOS）：对 `Union::Chr(chr)` 为 ASCII 可打印键（`0x20..=0x7E`）时允许 `Alt` / `RAlt` 走真实键码快捷键，同时保留非 ASCII 预翻译字符（如欧洲键盘 `€`）的 `key_sequence` 兼容。
4. `legacy_keyboard_mode` & `connection.rs`（macOS）：
   - 当 `KeyEvent::Seq` 到达时直接注入 `key_sequence`，**不覆写 `LAST_KEY_LEGACY_MODE`** 且不污染 `en.flags`；
   - 当 `Legacy` `press == true` 事件携带修饰键到达 macOS 服务端时，围绕主键 `down`/`up` 补齐缺失修饰键的按放并在结束后 `en.reset_flag()`，彻底杜绝 `CombinedSessionState` 残留 `0x140000` 和污染后续鼠标事件。

---

## 3. 验收矩阵

| 场景 | 操作路径 | 预期行为 |
|---|---|---|
| macOS 切屏 | iOS 电脑键盘（单发或组合键模式）`Control + ◀ / ▶` | 立即向左/向右切换桌面空间；组合键模式下可连按多次切屏 |
| Mission Control / App Exposé | `Control + ▲ / ▼` 或底栏「展开所有窗口」 | 立即展开/收起调度中心与应用窗口 |
| 显示桌面 / 功能键 | `F11` / 底栏「显示桌面」(`⌘F3`) / `F1–F12` | 全部保留 `SecondaryFn` 正常触发且不粘连 `Fn` |
| App Switcher | Page 2 `⌘Tab`（单发）；组合键模式点亮 `⌘` + 连按 `Tab` / `◀` / `▶` | 单发直切上一应用；组合键模式 HUD 常驻可选任意应用，取消 `⌘` 立即切换 |
| `Option` 快捷键 | `Option + B/F/D/Z/Shift+F` / `Option + ◀/▶` | 终端按词移动、Cursor/VS Code 换行与格式化全部按真实键码生效 |
| 锁屏 & 零残留 | `Control + ⌘ + Q` 后再移动/点击鼠标或打字 | 正常锁屏，且 `CombinedSessionState` 与 `en.flags` 零残留修饰键 |
| 修饰键 + 画布点击 | 点亮 `⌘` / `⇧` / `⌥` / `⌃` 后点击远程画面 | 触发 `⌘+Click` 跳定义、`⇧+Click` 选区、`⌥+Click` 多光标、`⌃+Click` 右键菜单 |
| 英文编程符号 & 中文 IME | 远端 Mac 处于中文输入法时，Page 1 敲 `{}` `[]` `=>` `_` 及取消单发 `Shift` | 稳定输出 ASCII 符号，取消单发 `Shift` 不误切远端中文输入法 |
| CapsLock | Page 2 点 `Caps` | 命中 macOS `handle_remote_capslock_tap()` |
| 防粘键 | 组合键模式亮修饰键后关键盘 / 切输入法 / 退后台 / 断连 | 100% 自动向远端释放全部修饰键 |

---

## 4. 明确非目标（Explicit Non-Goals）
- 不修改 `libs/hbb_common` 协议定义，不新增 FRB 导出；
- 不改动 Windows / Linux / Android 键盘逻辑；
- 不改变 `VirtualInputState` 的 `CGEventTapLocation::Session` 策略（保持与隐私屏及 KVM `kCGHIDEventTap` 零回环隔离）；
- 不修改 iOS 系统输入法 Tab（`VibeIosDirectImeController`）的中文上屏算法。

---

## 5. 决策台账（Decision Ledger）

| ID | 决策 | 结论与理由 |
|---|---|---|
| `D1` | iOS `sessionInputKey` 面向 macOS 对端走 `KeyboardMode::Map` 还是修补 `Legacy`？ | **双管齐下：客户端面向 macOS 对端统一升级 `KeyboardMode::Map` + 服务端同步根治 `Enigo`/`Legacy`**。前者直接复用到已被 Mac↔Mac/KVM 验证的硬件级管线且天然兼容存量 macOS 服务端；后者彻底根除旧客户端与 `CombinedSessionState` 污染隐患。 |
| `D2` | iOS 单发模式 vs 组合键模式的修饰键按放时机 | **单发模式本地预锁（触发主键或画布点击时原子按放）；组合键模式实时远端按住/抬起**。兼顾 `⌘+Tab` 常驻切应用、`Modifier+Click` 与防止误触搜狗/微信/系统拼音单按 `Shift` 切中英。 |
| `D3` | `KeyEvent::Seq` 与 `Map` 共存时的 `LAST_KEY_LEGACY_MODE` 策略 | **`Seq` 不覆写 `LAST_KEY_LEGACY_MODE`**，避免纯文本上屏打断 `组合键模式` 下鼠标对 `CombinedSessionState` 的修饰键继承。 |
