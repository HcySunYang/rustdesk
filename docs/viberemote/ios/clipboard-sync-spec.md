# VibeRemote · iOS / iPadOS 无感双向剪贴板同步与一键粘贴规格说明书（V1.0）

> **文档定位**：补齐 VibeRemote iOS / iPadOS 端与 UU 远程移动端在**跨 App 复制 → 切回自动同步到远程 Mac**场景下的体验差距，并打通 **iOS ↔ macOS 真双向图文（Text / URL / PNG 截图）剪贴板同步、防回环保护、智能 `粘贴 (⌘V)` 预同步与 iOS 16+ 粘贴权限友好引导**的单一真相源（Spec SSOT）。
>
> **关联文档**：[spec.md](./spec.md) · [remote-ux-v2-spec.md](./remote-ux-v2-spec.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [docs/outline.json](../../outline.json)

---

## 1. 问题定义与第一性原理诊断

### 1.1 用户痛点与真实差距（对比 UU 远程移动端）

高频真实场景：用户在 iPhone / iPad 的其他 App（如 OpenCode、微信、Safari、备忘录、1Password）中选中一段命令或代码点击 **Copy**，随后切换回正在远控 Mac 的 VibeRemote，期望立刻就能在远程 Mac 中直接粘贴（`⌘V` / 右键粘贴）。

在 UU 远程移动端上，切回远控前台的瞬间，App 会检测 `UIPasteboard.general` 变化并主动读取（首次弹出 iOS 16+ 系统权限框「"UU 远程"想从"OpenCode"粘贴」→ 用户点「允许粘贴」，或在 iOS 设置中将「从其他 App 粘贴」设为「允许」后永久免弹窗），随即把手机剪贴板同步到远程电脑。

经全栈源码核查（截至 `v1.5.54+128`），VibeRemote 当前存在 **6 处明确的系统性缺口与缺陷**：

1. **切回前台自动同步为 Android 遗留死代码（P0 根因）**：
   - `vibe_ios_remote_page.dart` 在 `AppLifecycleState.resumed` 中调用 `gFFI.invokeMethod('try_sync_clipboard')`，但该 MethodChannel 仅在 `MainActivity.kt`（Android）中实现，iOS 侧完全无响应。切回前台、首次连上会话、以及 iPad Split View 旁窗复制均不会触发 iOS → Mac 同步。
2. **iOS 16+ 权限拒绝双弹窗 Bug 与误报（P0 缺陷）**：
   - 原 `vibeIosReadClipboard` 无 `changeCount` 追踪，也未区分「剪贴板为空」与「用户点击不允许粘贴」。当用户点「不允许粘贴」后，`vibeIosReadClipboard` 返回 `nil`，Dart 侧紧接着回退调用 `Clipboard.getData`，**导致系统权限弹窗连续弹两次**，随后还错误提示「本机剪贴板为空」。
3. **手动入口过深且文案与行为失配（P1 体验断层）**：
   - 唯一手动发送入口藏在 `操作 → 外设 → 立即粘贴到远程` 三级菜单内；且点击后仅写入远端 Mac 剪贴板，**并未发送 `⌘V`**，用户仍需关闭抽屉、唤出键盘再按粘贴。快捷条默认第 2 枚 `粘贴 (⌘V)` 也不检查本机是否存在未同步的新剪贴板。
4. **Mac → iOS 下行链路不对称（仅文本、无图片、无防回环标记）**：
   - `src/clipboard.rs::is_support_multi_clipboard` 对 `Platform::Ios` 硬返回 `false`，导致 macOS 服务端向 iOS 推送剪贴板时剥离全部 PNG 截图；
   - `src/client/io_loop.rs` 的 `target_os = "ios"` 分支未检查 `ClipboardFormat`，忽略 PNG 且直接把单条 `Clipboard` 按 UTF-8 解析；
   - `model.dart` 收到 `clipboard` 事件后直接调用 `Clipboard.setData`，既无 `localOnly` 标记（可能触发 Handoff 通用剪贴板回弹），也不记录 `changeCount`（一旦开启前台自动同步将引发 iOS ↔ Mac 回环或误弹权限框）。
5. **URL 与图文混合剪贴板覆盖不全**：
   - 未兜底 `pasteboard.hasURLs`（如部分 App「拷贝链接」场景）；图像读取直接无条件走 `UIImage.pngData()` 重新编码，未优先复用现成 `UTType.png` 原始字节。
6. **缺少 iOS 16+「从其他 App 粘贴 → 允许」引导**：
   - 苹果仅在 App 至少触发过一次跨 App 粘贴读取后，才会在「iOS 设置 → App」中展示「从其他 App 粘贴」开关；若缺乏清晰的一键跳转引导，用户每次切回都会反复看到系统确认框。

### 1.2 硬不变量（Hard Invariants）

1. **零无意义系统弹窗（P0）**：在 `AppLifecycleState.resumed`、首次建连或前台变更事件中，**必须先执行零弹窗元数据探测**（仅读 `changeCount`、`hasStrings`、`hasImages`、`hasURLs`，严禁接触 `.string`/`.image`/`.url`）。当且仅当「`changeCount` 相对上次已同步/远端写入/用户拒绝记录确实发生变化，且至少包含一种可同步内容」时，才允许读取真实内容。
2. **权限拒绝单次止损、严禁二次弹窗（P0）**：一旦检测到 `hasAnyContent == true` 但真实读取返回 `nil`（用户点击「不允许粘贴」或系统设为「拒绝」），原生桥接必须明确返回 `status: "denied"`；Dart 侧**严禁**回退调用 `Clipboard.getData`，并记录 `lastDeniedChangeCount` 停止对该版本剪贴板的自动重试（直至用户复制新内容或主动点击手动粘贴/同步按钮）。
3. **双向零回环与本地新复制优先（P0）**：
   - 所有 Mac → iOS 写入必须经原生 `vibeIosWriteClipboard` 使用 `UIPasteboard.setItems(..., options: [.localOnly: true])` 落盘，并同步记录 `lastRemoteWriteChangeCount` 与内容 `SHA-256` 摘要，防止回传 Mac 或触发 Handoff 通用剪贴板覆盖；
   - App 位于后台或画中画（PiP）期间收到的 Mac → iOS 剪贴板暂存于内存待写入队列；切回前台时，**若 iPhone 本机 `changeCount` 在后台期间已递增（用户在其他 App 复制了新内容），本机新内容无条件优先上行同步，严禁用旧的远端剪贴板覆盖用户刚复制的内容**。
4. **隐私安全与零明文日志（P0）**：Swift、Dart、Rust 三层任何日志路径（`NSLog` / `os_log` / `debugPrint` / `log::*`）**严禁**输出剪贴板文本明文、URL、Base64 或原始字节；仅允许记录状态枚举、格式类型与字节长度；严格延续现有载荷上限（UTF-8 文本 `<= 4 MiB`，PNG `<= 12 MiB` / Base64 `<= 16 MiB`）。
5. **跨层最小侵入与防劣化门禁（P0）**：
   - **0 新增 FRB 导出**（严禁改动 `src/flutter_ffi.rs` 导出签名、严禁运行 `flutter_rust_bridge_codegen`），继续复用既有 `session_set_common("vibe-ios-send-clipboard", ...)` 与 `push_event("clipboard", ...)`；
   - **0 改动 `libs/hbb_common` 子模块**；
   - 客户端新配置键（`vibe-ios-auto-clipboard-sync`）统一收口在 `libs/base/src/config/keys.rs`；
   - 凡触及共享 Rust 核心（`src/clipboard.rs`、`src/client/io_loop.rs`），交付前必须运行 macOS `L1` 防劣化跑分门禁并返回 **`exit 0`（`ALL GATES PASS`）**；
   - 严守 `VibeL10n` 100% 中英双语、暗房零 `BackdropFilter` 与最终用户视角文案红线。

---

## 2. 分层架构与跨层接口契约

### 2.1 三层职责划分

```
┌────────────────────────────────────────────────────────────────────────────┐
│ Layer 1 · iOS Native Bridge (Swift)                                        │
│ flutter/ios/Runner/VibeIosClipboardBridge.swift (+ AppDelegate.swift)      │
│ - MethodChannel("viberemote/ios_host"):                                    │
│     vibeIosPeekClipboard  (0-prompt metadata + changeCount + isRemoteWrite)│
│     vibeIosReadClipboard  (text / PNG / URL, size caps, denied detection)  │
│     vibeIosWriteClipboard (localOnly write text/PNG + changeCount/SHA-256) │
│ - EventChannel("viberemote/ios_events"):                                   │
│     { type: "clipboardChanged", changeCount, hasStrings, hasImages, ... }  │
│     (driven by UIPasteboard.changedNotification when app is .active only)  │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │
┌────────────────────────────────────▼───────────────────────────────────────┐
│ Layer 2 · Flutter iOS Clipboard Coordinator & UX (Dart)                    │
│ flutter/lib/mobile/widgets/vibe_ios_clipboard_coordinator.dart             │
│ flutter/lib/mobile/pages/vibe_ios_remote_page.dart                         │
│ flutter/lib/mobile/widgets/vibe_ios_action_sheet.dart                      │
│ flutter/lib/models/model.dart                                              │
│ - 统一状态机：resumed 自动同步 / 首连同步 / Split View 变更同步 / 后台防覆盖 │
│ - 去重防抖（changeCount + SHA-256）与拒绝止损（lastDeniedChangeCount）      │
│ - 智能 `粘贴 (⌘V)` 预同步（有新内容先上行 + 80ms 落盘缓冲再发 ⌘V；无则 0ms） │
│ - 外设子页：切回自动同步开关 + 粘贴并发送 ⌘V / 仅同步 + 系统设置引导卡      │
└────────────────────────────────────┬───────────────────────────────────────┘
                                     │
┌────────────────────────────────────▼───────────────────────────────────────┐
│ Layer 3 · Rust Core & macOS Server Compatibility (Rust)                    │
│ src/clipboard.rs · src/client/io_loop.rs · src/flutter.rs                  │
│ src/ui_session_interface.rs · libs/base/src/config/keys.rs                 │
│ - Uplink (iOS → Mac): 沿用 `vibe-ios-send-clipboard` → `Message::Clipboard` │
│   （macOS `v1.5.54` 及以上服务端已原生支持 Text + ImagePng + local-only）   │
│ - Downlink (Mac → iOS):                                                    │
│   · `is_support_multi_clipboard`: 对 `Ios >= 1.5.55` 放开 `MultiClipboards`│
│   · `io_loop.rs` iOS 分支按 `ClipboardFormat` 分发 Text + ImagePng 事件     │
└────────────────────────────────────────────────────────────────────────────┘
```

### 2.2 Contract A · Swift 原生桥接协议（`VibeIosClipboardBridge.swift`）

注册在既有 `MethodChannel("viberemote/ios_host")` 与 `EventChannel("viberemote/ios_events")`（零新增 Channel）：

1. **`vibeIosPeekClipboard`（零弹窗元数据探测）**
   - 仅访问 `UIPasteboard.general.changeCount`、`hasStrings`、`hasImages`、`hasURLs` 与 `UIApplication.shared.applicationState == .active`。
   - 返回字典：
     ```json
     {
       "changeCount": 42,
       "hasStrings": true,
       "hasImages": false,
       "hasURLs": false,
       "hasContent": true,
       "isActive": true,
       "isRemoteWrite": false
     }
     ```
   - 其中 `isRemoteWrite = (changeCount == lastRemoteWriteChangeCount)`，确保 Mac 下行写入永不触发回读或系统弹窗。

2. **`vibeIosReadClipboard`（受控读取与拒绝精确判别）**
   - 必须在主线程检查 `UIApplication.shared.applicationState == .active`（非激活态直接返回 `{"status": "inactive", "changeCount": cc}`，防止 `willEnterForeground` 窗口未就绪时被 iOS 静默吞掉）。
   - 读取优先级（兼顾文本、Safari 长按复制图片、分享复制链接）：
     1. 若 `hasStrings`：读 `pasteboard.string`；非空则校验 `utf8.count <= 4 MiB`，返回 `text` + `SHA-256` 摘要；
     2. 若 `hasImages`：优先读取原始 `UTType.png`（`pasteboard.data(forPasteboardType: UTType.png.identifier)`）避免无谓重编码，缺省再后台线程调用 `image.pngData()`；校验 PNG 魔数与 `<= 12 MiB`，返回 `png`（Base64）+ `SHA-256` 摘要；
     3. 若 `hasURLs`：读 `pasteboard.url?.absoluteString`，按 `text` 校验 `<= 4 MiB` 返回；
     4. **权限拒绝判别**：若探测阶段 `hasStrings || hasImages || hasURLs` 为 `true`，但上述读取均返回 `nil` 且未命中超限，则明确返回 `{"status": "denied", "changeCount": cc}`；
     5. 若均无内容，返回 `{"status": "empty", "changeCount": cc}`。
   - 统一返回结构：
     ```json
     {
       "status": "ok" | "empty" | "denied" | "too_large" | "inactive",
       "format": "text" | "png",
       "text": "...",
       "base64": "...",
       "digest": "<64-char sha256 hex>",
       "byteLength": 1234,
       "changeCount": 42
     }
     ```

3. **`vibeIosWriteClipboard`（Mac → iOS 下行安全落盘）**
   - 入参：`{ "format": "text", "text": "..." }` 或 `{ "format": "png", "base64": "..." }`。
   - 仅在 `applicationState == .active` 时写入（非激活态返回 `{"ok": false, "reason": "inactive"}`，由 Dart 协同层暂存并等待前台恢复裁决）。
   - 写入使用 `UIPasteboard.general.setItems([[utType: payload]], options: [.localOnly: true])`（`UTType.utf8PlainText` / `UTType.png`），写入后立即记录 `lastRemoteWriteChangeCount = pasteboard.changeCount` 与 `lastRemoteWriteDigest = sha256(bytes)`。
   - 返回：`{ "ok": true, "changeCount": 43, "digest": "<sha256>" }`。

4. **`clipboardChanged` 原生事件（覆盖 iPad Split View / Slide Over 与通用剪贴板）**
   - `VibeIosClipboardBridge` 监听 `UIPasteboard.changedNotification`；仅在 `applicationState == .active` 且 `changeCount != lastRemoteWriteChangeCount` 时，经 `viberemote/ios_events` 发送轻量元数据事件（**绝不在通知回调中读取剪贴板正文**）。

### 2.3 Contract B · Rust 核心与版本兼容契约

1. **配置键收口（`libs/base/src/config/keys.rs`）**：
   - 新增 `pub const OPTION_VIBE_IOS_AUTO_CLIPBOARD_SYNC: &str = "vibe-ios-auto-clipboard-sync";`（并加入 `LOCAL_OPTION_KEYS` 白名单），默认开启（缺省值 `""` 或 `"Y"` 视为开启，`"N"` 视为关闭）。
2. **macOS 服务端版本门控（`src/clipboard.rs`）**：
   - `is_support_multi_clipboard(peer_version, peer_platform)`：对 `Platform::Ios`，当 `get_version_number(peer_version) >= get_version_number("1.5.55")` 时返回 `true`，`< 1.5.55` 保持 `false`（100% 兼容老版 TestFlight）。
   - 注意：iOS → Mac 上行仍使用标准 `Message::Clipboard`（Text / ImagePng），**无需等待 macOS 端升级即可立即生效**；macOS 端升级至 `>= 1.5.55` 后额外解锁 Mac → iOS PNG 截图下行。
3. **iOS 客户端下行解析（`src/client/io_loop.rs` & `src/flutter.rs`）**：
   - 在 `src/client/io_loop.rs` 的 `target_os = "ios"` 分支抽离可单测的纯辅助函数，统一处理 `Message::Clipboard` 与 `Message::MultiClipboards`：
     - `ClipboardFormat::Text`：按 `cb.compress` 解压、校验 UTF-8 与 `<= 4 MiB`，沿用 `push_event("clipboard", &[("format", "text"), ("content", &text)], &[])`（向后兼容旧 `evt['content']`）；
     - `ClipboardFormat::ImagePng`：按 `cb.compress` 解压、校验 8 字节 PNG 魔数与 `<= 12 MiB`、Base64 编码后经 `push_event("clipboard", &[("format", "png"), ("base64", &b64)], &[])` 投递；
     - `MultiClipboards` 优先提取 `Text`（非空）或 `ImagePng`（纯图复制场景）；若两者并存且 `Text` 非空则保留文本（避免浏览器富文本附带小图标覆盖正文），纯图场景无 `Text` 时提取 `ImagePng`。

### 2.4 Contract C · Flutter 协同状态机与交互流程

1. **`VibeIosClipboardCoordinator`（纯 Dart 可单测核心）**
   - 维护：`lastSyncedChangeCount`、`lastSyncedDigest`、`lastDeniedChangeCount`、`lastRemoteWriteChangeCount`、`backgroundedChangeCount`、`pendingDownlinkPayload`、`syncInFlight`（防并发重入锁）。
   - **触发源与策略矩阵**：

| 触发场景 | 门控条件 | 是否先 Peek | 命中后行为 | Toast 反馈 |
| :--- | :--- | :--- | :--- | :--- |
| **切回前台（`resumed`）** | 会话已就绪 & 双向剪贴板开 & 自动同步开 & 非 ViewOnly & 有剪贴板/键盘权限 | 是（0 弹窗） | ① 若 `changeCount != backgroundedChangeCount`：丢弃过期 `pendingDownlink`，执行上行同步；② 否则若有 `pendingDownlink`：执行下行写入；③ 均无变化则静默跳过 | 上行成功显示轻量短 Toast（`已同步剪贴板到 Mac`）；拒绝/无变化不打扰 |
| **首次连上会话（`firstImage` + 选项加载完）** | 同上（单会话首次） | 是（0 弹窗） | 若本机已有未同步内容则上行同步一次并记录 `changeCount` | 同上 |
| **前台剪贴板变更（iPad Split View 等）** | 同上 & 当前前台活跃 | 是（0 弹窗） | 防抖 `180ms` 后若 `changeCount` 变化且非远端写入则上行同步 | 同上 |
| **快捷条 `粘贴 (⌘V)` 点击** | 双向剪贴板开 & 有权限 | 是（0 弹窗） | ① 若 `changeCount` 未同步且有内容（含先前自动同步时点过不允许）：立即同步上行，成功后再等 `80ms` 发 `⌘V`；② 若已同步或无新内容：**0ms 延迟直接发 `⌘V`**；③ 若被拒绝：不阻塞远端既有剪贴板？仍发 `⌘V` 并轻提示可在系统设置允许粘贴 | 仅当本次确实触发了上行或权限被拒时提示 |
| **操作面板 → 外设 →「粘贴到远程 Mac」** | 有权限 | 直接 Read | 关闭操作面板 → 读取并上行同步 → 等 `80ms` → 发送 `⌘V` | 成功提示「已粘贴到远程 Mac」；超限/空/被拒各自精准文案（被拒附「前往系统设置」快捷动作） |
| **Mac → iOS 下行事件** | 双向剪贴板开 & 非 ViewOnly & 有权限 | — | 前台活跃：直接调用 `vibeIosWriteClipboard`；后台/PiP：写入 `pendingDownlink` 延迟到 `resumed` 裁决 | 静默落盘（零打扰） |

2. **操作面板「外设」子页 UI 布局（零 `BackdropFilter` · 100% `VibeL10n` · 端用户视角文案）**
   - 保持在既有 `操作 → 外设` 的剪贴板卡片内收敛，不污染暗房主视口：
     1. **`双向剪贴板`** 总开关（既有）；
     2. **`切回自动同步`** 子开关（总开关开启时可交互，默认开启；副文案：「切回应用时自动同步手机复制的文本或截图」）；
     3. **主操作按钮：`粘贴手机剪贴板到 Mac`**（同步并立即在远程光标处执行粘贴，点击后自动收起面板）；
     4. **辅助操作：`仅同步到 Mac 剪贴板`**（轻量次级按钮，适合不想立即触发 `⌘V` 的场景）；
     5. **iOS 系统免弹窗提示条**（紧凑暗房提示卡，含按钮 **`前往系统设置`** 调用既有 `openAppSettings`）：
        - 中文：「提示：在系统设置中将「从其他 App 粘贴」设为「允许」，切回时即可免弹窗自动同步。」
        - 英文：“Tip: Set 'Paste from Other Apps' to 'Allow' in iOS Settings for seamless automatic sync without prompts.”

---

## 3. 验收基线（Acceptance Baseline）

1. **核心场景（对标截图 · UU 同款体验）**：
   - 远控连接 Mac 期间切至 OpenCode / Safari / 微信复制文本，切回 VibeRemote：
     - iOS 处于「询问」态时弹出原生权限框，点「允许粘贴」立即同步到 Mac，在 Mac 按 `⌘V` 或点快捷条 `粘贴` 立刻贴出完整内容；
     - 在系统设置将「从其他 App 粘贴」改为「允许」后，切回全程零弹窗秒同步；
     - 切出其他 App 但未复制任何新内容再切回时，**0 弹窗、0 多余提示**。
2. **拒绝止损与零双弹窗**：
   - 在 iOS 系统粘贴确认框点击「不允许粘贴」时，**绝不连续弹出第二次权限框**，绝不误报「本机剪贴板为空」，切回桌面再切回也不对同一份剪贴板反复弹窗；再次复制新内容或手动点「粘贴手机剪贴板到 Mac」可正常重新发起。
3. **图文真双向与零回环**：
   - iPhone 截图（复制图片）→ 切回 VibeRemote → 同步至 Mac 可直接 `⌘V` 粘贴出原图 PNG；
   - Mac 复制文本或截图（`⌘⇧⌃4`）→ iPhone 收到后在其他 App 直接粘贴可用（Mac `>= 1.5.55` 支持 PNG 下行）；
   - Mac → iOS 写入后在 VibeRemote 切后台再切回，**绝不**将同一内容回弹给 Mac 或触发粘贴权限框；
   - 后台期间 iPhone 复制了新文本且远端期间也变过剪贴板，切回时 **iPhone 新文本胜出**并同步到 Mac。
4. **智能 `粘贴 (⌘V)` 与面板操作**：
   - 快捷条点击 `粘贴 (⌘V)`：剪贴板已同步时 `0ms` 即时发送 `⌘V`；存在未同步本机新内容（如 iPad Split View 复制）时自动先上行再贴入；
   - `操作 → 外设 → 粘贴手机剪贴板到 Mac` 点击后自动收起面板并将手机剪贴板直接贴入 Mac 当前焦点输入框。
5. **工程与质量门禁**：
   - `cargo test --offline -p base && cargo test --offline --lib` 全绿；
   - macOS `L1` 防劣化跑分对比基线返回 **`exit 0`（`ALL GATES PASS`）**；
   - `(cd flutter && flutter analyze --no-pub && flutter test --no-pub)` 全绿（含 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 及新增单测/组件测）；
   - `./scripts/build-ios-dev.sh --check` 通过。

---

## 4. 明确不做（Explicit Non-Goals / Anti-Bloat Guardrails）

1. **本期不引入原生 `UIPasteControl`（`UiKitView`）**：`UIPasteControl` 无法实现切回前台自动同步，且在暗房 `CAMetalLayer` 视频上层嵌入 `UiKitView` 会带来平台视图合成与视觉定制限制；采用与 UU 远程一致的 `changeCount` 门控 `UIPasteboard.general` + 系统设置「允许」引导方案（详见决策 `D3`）。
2. **不做云端剪贴板历史 / 剪贴板管理器 UI**：仅同步当前实时系统剪贴板，不落盘持久化剪贴板历史记录，杜绝敏感信息残留。
3. **不做大文件 / 视频剪贴板同步（File Clipboard / `Cliprdr`）**：iOS 沙盒与桌面文件剪贴板协议不兼容，文件传输继续走既有「工具 → 文件传输」模块。
4. **不做图片自动有损压缩或转码降分辨率**：超过 `12 MiB` 的超大原图明确提示「图片过大，请通过文件传输发送」，保证截图原画质与确定性内存边界。
5. **不做 Android / Windows / Linux 剪贴板适配**：严守 Apple-only（macOS + iOS/iPadOS）范围。

---

## 5. 分阶段交付路线（与 `docs/outline.json` 对齐）

- **Task `IC-1`（Native Swift + Rust Core）**：新增独立 `VibeIosClipboardBridge.swift`（零弹窗 Peek / 精准拒绝判别 Read / `localOnly` 防回环 Write / `changedNotification` 元数据事件），补齐 Rust Core 配置键与 Mac → iOS 图文下行通路（`Ios >= 1.5.55` 版本门控），补齐 Rust 单测并过 `L1` 防劣化门禁。
- **Task `IC-2`（Flutter Coordinator + UX + Tests）**：落地 `VibeIosClipboardCoordinator` 统一状态机（切回自动同步 / 首连同步 / Split View 同步 / 后台防覆盖 / 零双弹窗），升级快捷条智能 `粘贴 (⌘V)` 与「操作 → 外设」剪贴板控制及系统设置引导，补齐中英双语、Flutter 单测/组件测、双静态守卫与 `./scripts/build-ios-dev.sh --check`。

---

## 6. 决策台账（Decision Ledger）

| 编号 | 决策项 | 选定方案 | 放弃的备选与理由 |
| :--- | :--- | :--- | :--- |
| **D1** | 切回前台同步触发机制 | **`changeCount` 零弹窗元数据预检 + 自动读取上行（默认开启，可单独关闭）** | ① 每次切回无条件读取：未复制新内容也会反复弹出系统权限框，极度扰民；② 仅手动点击同步：与 UU 远程切回即同步的肌肉记忆差距过大。 |
| **D2** | 「立即粘贴到远程」与快捷条 `粘贴 (⌘V)` 语义 | **外设主按钮「粘贴手机剪贴板到 Mac」= 收起面板 + 上行 + `80ms` + 发 `⌘V`（辅以「仅同步」）；快捷条 `粘贴 (⌘V)` 增加零弹窗 Peek 预同步（已同步 `0ms` 直发）** | 仅同步不发 `⌘V` 会让用户误以为「粘贴失败」；在暗房底栏新增常驻第 5 个剪贴板按钮会破坏 `IOS-19` 锁定的 4 槽位极简暗房布局。 |
| **D3** | iOS 16+ 权限弹窗治理 | **复用原生 `UIPasteboard.general` + 拒绝状态精确止损 + 一键跳转 iOS 设置引导「从其他 App 粘贴 → 允许」**；本期**不引入** `UiKitView` `UIPasteControl` | `UIPasteControl` 必须每次手动点系统样式按钮，无法切回自动同步，且在 `CAMetalLayer` 上叠加 `UiKitView` 增加合成与样式维护成本。 |
| **D4** | Mac → iOS 图片下行协议兼容 | **仅对 `Platform::Ios && peer_version >= 1.5.55` 开放 `MultiClipboards` 下行（支持 Text + PNG），老版本 iOS 保持原文本回退**；上行仍走既有 `Message::Clipboard` | 无需改动 `hbb_common` 协议定义，无需新增 FRB 导出，且老版 macOS（`v1.5.54`）无需升级即可立即享有 iOS → Mac 文本与 PNG 上行能力。 |
| **D5** | 后台期间双向冲突裁决 | **切回前台时若本机 `changeCount` 已递增，本机新复制无条件胜出并丢弃后台暂存的远端下行** | 避免用户在其他 App 复制完代码切回准备粘贴时，被后台到达的旧 Mac 剪贴板覆盖。 |
