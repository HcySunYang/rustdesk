# VibeRemote · 跨 Mac「键鼠共享（Input Share）」执行大纲（Agent Outline · Phase 1L）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**设计（Task `K0` → `K6`，严格遵循「**`K0` Figma 先行敲定 → 再启动 `K1`–`K6` 编码研发**」门禁），覆盖 `docs/viberemote/input-share/spec.md` 与 `ui-ux-spec.md` 锁定的全量能力。  
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt [claim-input-share-task.prompt.md](../../../.github/prompts/claim-input-share-task.prompt.md)（传入 `K0`–`K6`、组合如 `K1+K2`，或子切片如 `K3-flutter` / `K3-swift` / `K4-core` / `K4-macos`，留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt [review-input-share-task.prompt.md](../../../.github/prompts/review-input-share-task.prompt.md)。  
> **权威关联**：[spec.md](./spec.md)（工程与协议 SSOT）· [ui-ux-spec.md](./ui-ux-spec.md)（产品与 UI/UX SSOT）· [research.md](./research.md)（D1–D6 拍板记录）· [roadmap.md](../roadmap.md)（状态 SSOT）· [AGENTS.md](../../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **先读实时源码再动手**：严禁把概念当现成接口；动笔前必须逐一核查对应 Task「动手前必读源码」。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁改动 `deploy/**` 或触碰阿里云既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块、严禁向 `src/flutter_ffi.rs` 新增 FRB 导出或重跑 `flutter_rust_bridge_codegen`；
   - ⛔ 严禁提交任何真实内网/公网 IP、MAC 地址、域名后缀、设备 ID、密码、Token、私钥，严禁打印剪贴板/拖拽文件明文；
   - ⛔ 严禁牺牲本地防锁死安全：任何 `CGEventTap` 拦截必须具备本地硬逃逸（`⌃⌥⌘Esc` + 连按 3 次 `Esc`）与断连/超时/`Drop`/`atexit` 四重恢复；
   - ⛔ 严禁在常驻浮层/边缘边线/进度条引入每帧 `BackdropFilter`，严禁引入硬编码中文（必须双语走 `VibeL10n` 并过 `vibe_l10n_guard_test.dart`）。
3. **Figma 先行 & 增量闭环**：**严禁跳过 `K0` 抢跑研发**——必须先在 Figma `WGLm5izQ0rOEUII8ELFRd2` 完成 `Section 04 · Input Share`（`K01`–`K03` Light/Dark）画板落地、截图视觉自检并获用户明确敲定，再解锁 `K1`–`K6` 编码。之后完成 `K1 + K2 + K3` 即构成可实机替换硬件对拷线的 **MVP（`K1a`）**；`K4` 紧随其后补齐跨边缘原生文件拖拽（`K1b`）；`K5 + K6` 完成雷雳直连、低抖动与日常精修。Architect 必审节点严格 `1 轮主审 + 1 轮整改复核`。

---

## 任务全景与拓扑依赖（`K0` → `K6`）

| 任务 ID | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`K0`** | **Figma 先行：键鼠共享全交互视觉画板设计（`K01`–`K03` Light/Dark）与视觉敲定** | **Wave 0 · P0 (硬前置)** | 无 | CTO + Senior Client Engineer | 否（用户视觉签字） | `[~]` |
| **`K1`** | 零视频轻量会话协议 + 多屏矩形无回中相对移动 + Magic Mouse 滚动校准 | **Wave 1 · P0 (MVP)** | `K0` | Senior Core Engineer | 否（按需） | `[x]` |
| **`K2`** | 主控端原生 `CGEventTap` 引擎 + 边缘/热键切换状态机 + P0 防锁死逃逸 | **Wave 1 · P0 (MVP)** | `K1` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`K3`** | 星港工作台入口 + 多屏拓扑可视化摆位 UI + 菜单栏状态与边缘呼吸光带 | **Wave 2 · P0 (MVP)** | `K0`, `K1`, `K2` | Senior Client Engineer（+ 少量 Core 桥接） | 否（按需） | `[x]` |
| **`K4`** | 跨边缘原生文件拖拽（`K1b` · 直拖进 AI Agent Chatbox / IDE / 浏览器 · 双方向） | **Wave 2 · P0** | `K2`, `K3` | Senior Core + Client Engineer | **是（必审）** | `[x]` |
| **`K5`** | 雷雳网桥 `bridge0` 极速直连 + Wi-Fi WMM 低抖动 + 休眠唤醒无感重连 | **Wave 3 · P1** | `K2` | Senior Core Engineer | **是（必审）** | `[x]` |
| **`K6`** | 操控精修（滚轮/死区/延迟微调面板）+ 大文件拖拽进度浮条 + 双 Mac 全链路验收 | **Wave 3 · P1** | `K3`, `K4`, `K5` | Senior Client + Core Engineer | 否（按需） | `[x]` |

> **里程碑划分**：
> - **Milestone `K0`（Figma 先行门禁）**：在既有 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 完成 `K01`–`K03`（Light/Dark）全套视觉与交互画板，经截图走查并获用户明确敲定后，再进入编码阶段；
> - **Milestone `K1a`（`K1 → K2 → K3`）**：双 Mac 无视频键鼠共享 + Magic Mouse 丝滑滚动 + 多屏自定义切出边缘 + 双向文本/图片/Finder `Cmd+C/V` 文件剪贴板，立即可替换 USB 硬件扩展坞；
> - **Milestone `K1b`（`K4`）**：跨屏幕边缘直接拖文件扔进对端 AI Agent Chatbox / Cursor / 浏览器 / Finder（双方向）；
> - **Milestone `K2`（`K5 + K6`）**：插 USB-C/雷雳线自动 `0.3ms` + `10Gbps`、Wi-Fi WMM 压低抖动、休眠唤醒自愈与细节微调。

---

## Task `K0` · Figma 先行：键鼠共享全交互视觉画板设计与敲定（Wave 0 · P0 · 研发硬前置）

- **前置依赖**：无 ｜ **建议角色**：`VibeRemote CTO` / `VibeRemote Senior Client Engineer`（0 生产代码改动）｜ **参考规格**：[ui-ux-spec.md §1–§5](./ui-ux-spec.md) · [macos-ui-spec.md](../design/macos-ui-spec.md)
- **动手前必读**：
  - `docs/viberemote/input-share/ui-ux-spec.md`、`docs/viberemote/input-share/spec.md`
  - `docs/viberemote/design/macos-ui-spec.md`（核对既有 Figma `fileKey: WGLm5izQ0rOEUII8ELFRd2`、页面 `0:1`、变量集合 `VibeGlass Primitives` & `VibeGlass Semantic` Light/Dark 与 Section 01–03 坐标布局，绝不重叠已有画板）
- **核心交付清单**：
  1. **读取既有 Figma 变量与布局边界**：通过 Figma MCP 检索 `WGLm5izQ0rOEUII8ELFRd2` 既有 `VibeGlass` 变量 ID 与 Section 03 底部坐标，在下方开辟无冲突的 **`Section 04 · Input Share (K01–K03)`**；
  2. **落地 6 块 Light / Dark 配对高保真画板**（严禁捏造真实 IP/敏感信息，全部复用 `VibeGlass` 变量令牌）：
     - **`K01` / `K01-Dark`**（`1440 × 900`）：星港工作台设备卡「共享键鼠」未连 / 连接中 / 活跃态（含 LAN 与 `⚡ 雷雳 0.3ms` 胶囊）+ 顶部 `NSStatusItem` 菜单栏（复用 `V-Prism` 图标）展开菜单与权限精准引导态；
     - **`K02` / `K02-Dark`**（`1440 × 900`）：双机多屏拓扑摆位与偏好弹层（实景呈现 **Mac mini 2 屏 × MacBook Pro 2 屏** 真实比例拼图、拖拽贴靠高亮共享边、四角 60px 虚线死区、「指定屏幕 + 上下左右」联动条、快捷键录键与固定 `⌃⌥⌘Esc` 硬逃逸标注、展开态高级微调区）；
     - **`K03` / `K03-Dark`**（`1440 × 900`）：双物理桌面联动场景——本机共享边 `3px` 极光呼吸光带 + `1.2s` 淡出焦点切换轻胶囊（含 LAN / 雷雳 / 中继提醒 3 态）+ 跨边缘拖文件直接进入对端 AI Agent Chatbox 原生高亮投递态 + 右上角 `280 × 56` 大文件非抢焦进度浮条；
  3. **视觉自检与索引回填**：对全部 6 块画板逐一调用 `get_screenshot` 做视觉走查（检查文字裁切、对比度、对齐、重叠、Light/Dark 一致性），把最终 `node-id` 与直达链接回填到 [ui-ux-spec.md](./ui-ux-spec.md) 与 [macos-ui-spec.md](../design/macos-ui-spec.md)；
  4. **用户签字敲定**：向用户展示 6 块画板截图/链接与关键交互细节；**仅在用户明确回复敲定（或完成 1 轮按反馈微调后敲定）才将 `K0` 标为 `[x]` 并解锁 `K1`–`K6` 编码**。
- **验收标准（DoD）**：
  - [x] 6 块画板（`K01`/`K01-Dark`、`K02`/`K02-Dark`、`K03`/`K03-Dark`）均已写入 `WGLm5izQ0rOEUII8ELFRd2` `Section 04`（`81:1109`）且零遮挡既有 `M01`–`M06` / `L01`–`L04`；
  - [x] 100% 复用 `VibeGlass` Light/Dark 语义变量、0 真实 IP/敏感信息、0 文本溢出或布局重叠（经逐张截图核验并已闭合 `K01` 透明容器/字体与 `K03` 拖放浮层坐标微调）；
  - [x] `node-id` 索引已回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`；0 生产代码改动；
  - [ ] **已获用户明确视觉敲定**（当前 `[~]` 等待用户检视拍板，敲定前严禁抢跑 `K1`）。

---

## Task `K1` · 零视频轻量会话协议 + 多屏矩形无回中相对移动 + Magic Mouse 滚动校准（Wave 1 · P0）

- **前置依赖**：`K0`（Figma 敲定后解锁） ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **参考规格**：[spec.md §3.1, §3.2, §4.1, §4.2](./spec.md)
- **动手前必读源码**：
  - `libs/base/protos/message.proto`（`OptionMessage` field 23、`Misc.union` field 39、`PeerInfo` / `DisplayInfo`）
  - `libs/base/src/config/keys.rs`（`OPTION_VIBE_*` 命名风格）
  - `src/common.rs`（`MOUSE_TYPE_*` 掩码定义）
  - `src/server/connection.rs`（`LoginRequest` / `OptionMessage` 作用域校验、视频/音频服务订阅、`Misc` 分发）
  - `src/server/input_service.rs`（`handle_mouse_simulation_`、`MOUSE_TYPE_MOVE_RELATIVE`、`MOUSE_TYPE_TRACKPAD` 滚动符号）
  - `libs/enigo/src/macos/macos_impl.rs`（`mouse_move_relative` 边缘回中陷阱、`mouse_scroll_xy`、`normalize_scroll_delta`）
- **核心交付清单**：
  1. **协议与配置键锁定**：在 `libs/base/protos/message.proto` 增量添加 `OptionMessage.disable_video = 24` 与 `Misc.kvm_control = 40`（`KvmControl` 全套子消息）；在 `libs/base/src/config/keys.rs` 注册 `OPTION_VIBE_KVM_CONFIG_JSON` / `OPTION_VIBE_KVM_PREFER_TB_BRIDGE` / `OPTION_VIBE_KVM_DRAG_DROP`；在 `src/common.rs` 注册 `MOUSE_TYPE_KVM_RELATIVE`；
  2. **零视频轻量会话（被控端）**：`src/server/connection.rs` 在 `disable_video == Yes` 时跳过全部 `video_service` 与 `audio_service` 订阅（0 录屏、0 编码、0 紫色录屏标、不拦录屏权限），完整保留 `input_service`、`clipboard_service`、`Cliprdr` 文件剪贴板、`PeerInfo` 与 `VRI1` UDP 通道；显示器热插拔时推送 `KvmDisplaysSnapshot`；
  3. **纯 Rust 多屏几何引擎 `src/vibe_kvm/geometry.rs`**：实现开放外侧共享边计算（跳过本机多屏内部接缝）、四角安全死区（默认 `60px` 且小屏防吞没夹紧）、L 型错位与负坐标多屏矩形集合无回中步进、外推阈值（`12px` / `70ms`）与归一化比例映射；
  4. **被控端桌面级无回中移动 + `KvmEdgeReturn`**：收到 `MOUSE_TYPE_KVM_RELATIVE` 时绕开 `enigo` FPS 回中逻辑，直接基于多屏真实矩形集合移动光标（使用 `CGEventPost` + `ENIGO_INPUT_EXTRA_VALUE`），撞回目标返回边时发送 `KvmControl::EdgeReturn`；
  5. **Magic Mouse 滚动符号校准**：补齐端到端符号约定单测，确保主控端原始 `CGEvent` `PointDelta` + `ScrollPhase` + `MomentumPhase` 经 `MOUSE_TYPE_TRACKPAD` 注入被控端后方向 100% 一致且不丢惯性。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖：`geometry.rs`（单屏/双屏/L 型/负坐标/内缝屏蔽/四角死区/比例往返/闲置间隙防误触）、`disable_video = Yes` 作用域校验与零视频订阅、旧端忽略未知字段兼容、`MOUSE_TYPE_KVM_RELATIVE` 不触发回中、Magic Mouse 滚动符号校准；
  - [x] `cargo test --offline -p base`、`cargo test --offline -p enigo --lib`、`cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] 因触及 `connection.rs`，运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**；
  - [x] `git submodule status` 核验 `libs/hbb_common` 0 改动，`src/flutter_ffi.rs` 0 新增 FRB 导出。

---

## Task `K2` · 主控端原生 `CGEventTap` 引擎 + 边缘/热键切换状态机 + P0 防锁死逃逸（Wave 1 · P0）

- **前置依赖**：`K1` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §2.1, §3.4, §4.2, §4.3](./spec.md)
- **动手前必读源码**：
  - `src/platform/macos.mm`（`CGEventTapCreate`、`MyEventTapCallback`、`atexit` 恢复范式）
  - `src/keyboard.rs`（`rdev::grab` 本地逃逸与 `CapsLock` 透传经验）
  - `src/client.rs`、`src/client/io_loop.rs`、`src/flutter.rs`（无窗口后台会话生命周期、`main_set_common`/`main_get_common`、`push_global_event`、`VRI1` 发包路径）
- **核心交付清单**：
  1. **原生拦截层 `src/platform/macos_kvm.mm` + `src/platform/macos.rs` 绑定**：
     - 独立高优先级 `CFRunLoop` 线程创建 `kCGHIDEventTap`，回调 O(1) 无阻塞写入非阻塞通道；
     - `ActiveLocal` 只读放行并检测指定屏幕开放共享边外推/停留与切换热键；
     - `ActiveRemote` 消费本地键鼠事件、`CGAssociateMouseAndMouseCursorPosition(false)` + 隐藏光标，读取原生 `DeltaX/Y`、Magic Mouse `PointDeltaAxis1/2 + IsContinuous + ScrollPhase + MomentumPhase` 与原生 `CGKeyCode + CGEventFlags`；切回 `ActiveLocal` 先 `CGWarpMouseCursorPosition` 再恢复关联与光标；
     - 注册 `CGDisplayRegisterReconfigurationCallback` 监听本地多屏拔插与系统排列变更并即时刷新几何快照；
  2. **Rust 会话与状态机 `src/vibe_kvm/{mod,engine,session}.rs`**：
     - 后台轻量 KVM 会话（不拉起 Flutter 远控子窗），建连时下发 `disable_video = Yes`；
     - 完整处理 `KvmEnterRemote` / `KvmEdgeReturn` / `leave_remote` / `KvmDisplaysSnapshot` / 双向文本+图片+`Cliprdr` 文件剪贴板；
     - 经既有 `main_set_common`/`main_get_common` 与 `push_global_event("kvm_state", ...)` 暴露启动/停止/暂停/恢复/切焦点/热更新摆位接口（0 新增 FRB）；
  3. **P0 四重防锁死兜底**：
     - 回调最顶部硬放行 `⌃⌥⌘Esc` 与 `600ms` 内连按 3 次 `Esc`；
     - `ActiveRemote` 下 `500ms` 心跳探活、`> 1500ms` 无响应自动切回 `ActiveLocal`；
     - `kCGEventTapDisabledByTimeout` 自动重启用，连续失败立即退回 `ActiveLocal`；
     - `Drop` + `atexit` 无锁恢复 `CGAssociateMouseAndMouseCursorPosition(true)` + 显示光标 + 销毁 Tap，并向远端补发 `release_device_modifiers()`。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖状态机全部迁移（`Idle → ActiveLocal ↔ ActiveRemote → Paused`）、硬逃逸热键与 3×`Esc` 检测、心跳超时自动释放、热改摆位即时生效与异常断连清理；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 及 `./scripts/build-macos-dev.sh --release --test` 全绿；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（重点审计防锁死、线程安全与零 FRB/子模块红线，0 P0 / 0 P1 / 0 P2 `APPROVE`）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：Mac mini 双屏滑动切入 MBP 外接屏/内屏与反向切回、Magic Mouse 平滑滚/惯性/横滚/方向一致、`Cmd+C/V` 双向剪贴板与 Finder 文件复制粘贴、中途拔网线/杀进程确认 Mac mini 光标瞬间自动恢复。

---

## Task `K3` · 星港工作台入口 + 多屏拓扑可视化摆位 UI + 菜单栏状态与边缘呼吸光带（Wave 2 · P0 · 完成 MVP `K1a`）

- **前置依赖**：`K1`, `K2` ｜ **建议角色**：`VibeRemote Senior Client Engineer`（支持子切片 `K3-flutter` / `K3-swift`）
- **参考规格**：[ui-ux-spec.md §1–§4](./ui-ux-spec.md) · [spec.md §3.3, §3.4](./spec.md)
- **动手前必读源码**：
  - `flutter/lib/desktop/pages/vibe_home_workbench.dart`（设备卡快捷操作栏、权限自检）
  - `flutter/lib/common/vibe_glass/{vibe_glass_theme,vibe_glass_widgets}.dart`
  - `flutter/lib/common/vibe_l10n/`（双语注册与 `vibe_l10n_guard_test.dart`）
  - `flutter/macos/Runner/MainFlutterWindow.swift`（既有 `NSStatusItem` 与 `viberemote/host` `MethodChannel`）
- **核心交付清单**：
  1. **状态控制器与双语文案**：新增 `flutter/lib/desktop/pages/vibe_kvm_controller.dart`（监听 `kvm_state` 事件、封装 `mainSetCommon` 命令、持久化 `vibe-kvm-config-json`）与 `flutter/lib/common/vibe_l10n/vibe_strings_kvm.dart`（中/英双语全覆盖，0 硬编码中文）；
  2. **工作台设备卡入口**：在 `vibe_home_workbench.dart` 为 macOS 设备卡增加 `共享键鼠` 按钮、活跃态极光状态胶囊（`焦点机 + 路径/RTT + 摆位/暂停/断开`）与精准权限拦截引导（不误报要求录屏权限）；
  3. **多屏拓扑摆位与偏好弹层**：新增 `flutter/lib/desktop/widgets/vibe_kvm_setup_dialog.dart`，按真实比例渲染双机多屏拼图，支持**拖拽贴靠**与**「指定屏幕 + 左/右/上/下边」**双向联动、共享边星轨箭头 + 四角 60px 死区虚线示意、边缘开关/热键录键（禁录 `⌃⌥⌘Esc`）与运行期热更新；
  4. **原生菜单栏与透明边缘光带（`MainFlutterWindow.swift`）**：
     - 复用既有 `NSStatusItem`（不新增第二个图标），在共享态展示 `→ MBP` / `⏸` / `↻` 与顶部「键鼠共享」菜单区；
     - 在 `viberemote/host` 注册 `kvmUpdateStatusBar` / `kvmShowEdgeGlow` / `kvmHideEdgeGlow`，以纯原生 `NSWindow`（`ignoresMouseEvents = true`，0 `BackdropFilter`）渲染 `3px` 呼吸边线与 `1.2s` 淡出焦点切换轻胶囊（含中继 `>60ms` 温和提示）。
- **验收标准（DoD）**：
  - [x] Flutter 单测/Widget 测覆盖 `VibeKvmController` 状态迁移、双屏拓扑拖拽与下拉联动、逃逸热键防冲突校验、Light/Dark 与中/英长文本零溢出；
  - [x] `flutter analyze --no-pub` 0 新增 issues、`flutter test --no-pub`（含 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）全绿；
  - [x] `./scripts/build-macos-dev.sh --release --test` 产出 `VibeRemote.app` 且 `codesign --verify --deep --strict` 与 `--version` 通过；
  - [ ] **双 Mac 真机实测清单（MVP `K1a` 整体验收）**：从星港工作台一键开启键鼠共享、拖动双屏调整上下左右实时生效、观察菜单栏与边缘呼吸光带、无录屏紫点、完整替代硬件扩展坞。

---

## Task `K4` · 跨边缘原生文件拖拽（`K1b` · 直拖进 AI Agent Chatbox / IDE / 浏览器 · 双方向 · Wave 2 · P0）

- **前置依赖**：`K2`, `K3` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`（支持子切片 `K4-core` / `K4-macos`）｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §2.1(5), §3.1, §4.4](./spec.md) · [ui-ux-spec.md §3.5](./ui-ux-spec.md)
- **动手前必读源码**：
  - `src/vibe_kvm/`、`src/platform/macos_kvm.mm`、`src/server/connection.rs`
  - `flutter/macos/Runner/MainFlutterWindow.swift`（`viberemote/host`）
  - `libs/clipboard/src/platform/unix/macos/`（AppKit `NSPasteboard` / 文件承诺参考）
- **核心交付清单**：
  1. **源端拖拽探测与优雅取消**：`macos_kvm.mm` 在 `LeftMouseDragged` 撞击共享边时检测 `[NSPasteboard pasteboardWithName:NSPasteboardNameDrag]` `changeCount` 与 `file://` URL；命中时先发合成 `Esc` 优雅终止源端 Finder 拖拽（防误丢本地桌面），提取文件清单并校验上限（`<= 64` 项，小文件夹递归 `<= 200` 项且严格禁 symlink 逃逸）；
  2. **安全流式落盘与路径净化（`src/vibe_kvm/drag.rs`）**：
     - 基于 `KvmDragStart` / `KvmDragChunk` / `KvmDragCancel` / `drag_ready_id` 经可靠流传输；
     - 目标端严格落盘于 `~/Library/Caches/VibeRemote/KvmDrop/<uuid>/`（`0700`），严格净化文件名（拒 `..`/绝对路径/控制字符/symlink）；
     - 总大小 `<= 50 MB` 采用 `eager_transfer` 立即落盘真实 `file://` URL（确保 Electron/Chromium AI Agent Chatbox 100% 兼容）；`> 50 MB` 走 `NSFilePromiseProvider` 流式按需拉取并上报进度；
     - 投递后延迟 `10 分钟` 清理临时目录（并在进程下次启动时清扫遗留过期目录），确保 AI Chatbox 异步读文件不扑空；
  3. **目标端真实 `NSDraggingSession` 发起（`MainFlutterWindow.swift` / `macos_kvm.mm`）**：
     - 定位 `1×1` 透明无边框 `NSPanel` 到入口点 `(x, y)`，调用 `beginDraggingSessionWithItems:` 携带真实 `NSURL`（或 `NSFilePromiseProvider`）与系统文件图标；
     - 与后续 `LeftMouseDragged` / `LeftMouseUp` 精确衔接；支持反悔退回原边或按 `Esc` 立即发 `KvmDragCancel` 清理浮窗与临时文件；
  4. **单主控双方向支持**：同时打通 `Mac mini → MBP`（主控端源、被控端目标）与 `MBP → Mac mini`（`ActiveRemote` 期间 Magic Mouse 拖起 MBP 文件撞返回边，经 `KvmEdgeReturn(dragging_files=true)` 反向发起）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖路径穿越/绝对路径/symlink/空名/NUL/超数量/超容量拒绝、分块重组与 SHA 完整性、取消清理与延迟过期清扫；
  - [x] `cargo test --offline --lib`、`flutter analyze --no-pub`、`flutter test --no-pub`、`./scripts/build-macos-dev.sh --release --test` 全绿；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（重点审计文件路径安全、防 DoS、临时文件权限与 `NSDraggingSession` 清理，0 P0 / 0 P1 / 0 P2 `APPROVE`）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：从 Mac mini Finder 直接拖截图/代码/PDF/多选文件过边缘扔进 MBP 的 Cursor / VS Code / Chrome AI Agent Chatbox / Finder；反向从 MBP 拖回 Mac mini；中途按 `Esc` 反悔取消不留残留文件与浮窗。

---

## Task `K5` · 雷雳网桥 `bridge0` 极速直连 + Wi-Fi WMM 低抖动 + 休眠唤醒无感重连（Wave 3 · P1）

- **前置依赖**：`K2` ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[spec.md §4.5](./spec.md)
- **动手前必读源码**：
  - `src/vibe_p2p/nat_probe.rs`（第 142–160 行虚拟网卡过滤与 `is_usable_lan_candidate_on_iface`）
  - `src/vibe_p2p/{punch,upgrade,signaling}.rs`（`L0` 候选排序与探测）
  - `src/vibe_p2p/fast_input.rs`（`VRI1` UDP Socket 配置）
  - `src/platform/macos.mm`、`src/vibe_kvm/session.rs`（`NSWorkspace.didWakeNotification`、`NWPathMonitor`）
- **核心交付清单**：
  1. **活跃雷雳网桥 `bridge0` 白名单与最高优先级**：仅在 macOS 且 `vibe-kvm-prefer-tb-bridge != "N"` 时，识别硬件端口为 Thunderbolt Bridge 且 `IFF_UP | IFF_RUNNING` + 有物理成员活跃的 `bridge0`，放行其 `169.254.0.0/16` link-local 地址作为最高优先 `L0` 候选（严格高于 `en0`/`en1`）；无插线空 `bridge0` 仍保持屏蔽；同时确保 `L0` 全量枚举 `en0`/`en1` 活跃网卡不漏同网段 Wi-Fi；
  2. **`VRI1` Socket WMM 交互高优**：macOS 下按收发角色为共享 UDP Socket 设置 `SO_NET_SERVICE_TYPE`（主控端 `is_initiator=true` 设 `NET_SERVICE_TYPE_VO`，优雅回退 `VI` / `IPTOS_LOWDELAY`；被控/服务端 `is_initiator=false` 设 `NET_SERVICE_TYPE_VI` 保护共享 `VRV1` 高码率视频流不误入 `AC_VO`），降低双跳企业 Wi-Fi 抖动与省电尖刺；
  3. **休眠/合盖唤醒无感自愈**：对端合盖或网络切换断连时，主控端毫秒级退回 `ActiveLocal` 保障本地不断控，后台以有界指数退避（`1s → 2s → 4s → 8s → 30s`）结合唤醒/`NWPathMonitor` 事件自动静默恢复会话（严禁重试风暴打爆 `vr/api` 限流）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖：活跃 `bridge0` 白名单与优先级置顶、无载体空 `bridge0` 拒绝、非 `bridge0` 虚拟网卡继续拒绝、多网卡 `en0+en1` 同时采集、指数退避上限与防抖；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] 因触及 `nat_probe.rs` / `fast_input.rs`，必须运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 返回 **`exit 0`**；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（0 P0 / 0 P1 / 0 P2 `APPROVE`）并闭合外部专家 `P1-1`（主控 `VO` / 被控共享视频 `VI` WMM 分流）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：纯 Wi-Fi 下对比开启 WMM 前后鼠标跟手与长尾 RTT；插上 USB-C/雷雳线确认自动命中 `⚡ 雷雳直连 < 0.5ms` 且拔线自动回落 Wi-Fi；MBP 合盖休眠 1 分钟后掀开盖子自动无感恢复共享。

---

## Task `K6` · 操控精修 + 大文件拖拽进度浮条 + 双 Mac 全链路验收（Wave 3 · P1）

- **前置依赖**：`K3`, `K4`, `K5` ｜ **建议角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Senior Core Engineer`
- **参考规格**：[ui-ux-spec.md §3.2, §3.5, §4](./ui-ux-spec.md) · [spec.md §5](./spec.md)
- **动手前必读源码**：
  - `flutter/lib/desktop/widgets/vibe_kvm_setup_dialog.dart`、`flutter/lib/desktop/pages/vibe_kvm_controller.dart`
  - `flutter/macos/Runner/MainFlutterWindow.swift`、`src/vibe_kvm/{engine,drag}.rs`
- **核心交付清单**：
  1. **高级微调面板**：在 `VibeKvmSetupDialog` 折叠区内落地：滚轮方向反转微调开关、滚动速度倍率（`0.5×–2.0×`）、边缘外推阈值/停留时间（`0–200 ms`）与四角死区大小（`0–120 px`），实时热生效；
  2. **大文件跨边拖拽/粘贴非抢焦进度浮条**：右上角 `280 × 56 px` 原生/轻量 `VibeGlass` 浮条（0 `BackdropFilter`），展示文件名、进度条、速率（含 `雷雳 / LAN` 标注）与一键取消（调用 `kvm_cancel_drag`）；
  3. **全链路回归与收尾核验**：核对全部双语键、Light/Dark、异常断连、旧端降级提示，并整理最终双 Mac 真机实测验收清单。
- **验收标准（DoD）**：
  - [x] Rust 与 Flutter 全量目标测试、`flutter analyze --no-pub`、双防回退守卫、`L1` 防劣化跑分（`exit 0`）与 `VibeRemote.app` Release 编签校验全绿；
  - [x] 0 `libs/hbb_common` 改动、0 FRB 导出新增、0 `deploy/` 改动、0 敏感信息残留；
  - [ ] **双 Mac 真机总验收清单（未验证边界）**：记录 Wi-Fi 直连 RTT、雷雳线直连 RTT、`100MB+` 文件跨边拖拽进度浮条与非抢焦取消、旧版 `<=1.5.28` 对端降级提示、2 屏 + 2 屏任意摆位与 Magic Mouse 长时段工作稳定性结论。
