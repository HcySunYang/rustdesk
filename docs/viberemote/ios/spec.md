# VibeRemote · iOS / iPadOS App 完整规格说明书（V1.0）

> **文档定位**：VibeRemote 移动端（仅 **iOS / iPadOS 15.0+**，纯 Apple 生态）的**产品与技术单一真相源（Spec SSOT）**。核心战略是**「先把 macOS 端全部适用的核心能力完整移植到 iOS / iPadOS，再叠加移动端专属 Vibe Coding 体验（双触控 + 妙控键盘 + 语音/中文 Prompt 直发 + 应用内 Safari 测 H5 + 系统级 PiP）」**。
>
> **强前置门禁**：严格执行 **「Figma 先行（`IOS-0` 视觉签字）→ 工程落地（`IOS-1`–`IOS-9`）」**。
> **⚡ V2.0 远控交互与分辨率策略修正（`2026-12-28`）**：经首版 TestFlight 真机实测裁决，本文件 §2.2 中 **`B2`（自动修改 Mac HiDPI 分辨率）已正式废止**（改为 100% 遵循主机原生分辨率，永不自动修改电脑显示），**`B3`（常驻底部白色 Prompt 框 + 顶栏 + 悬浮球）已由 [remote-ux-v2-spec.md](./remote-ux-v2-spec.md) 升级替代**（暗房极简画布 + 左上角信号微标 + 底部固定 4 槽位栏 + 悬浮鼠标键 + 统一 `输入法|电脑键盘` 双模式键盘坞 + 分类「操作」Bottom Sheet），对应 `Phase 2B` 任务 `IOS-10`–`IOS-14`；其余全量底层能力（`A1`–`A13`、`B1`/`B4`/`B5`/`B6`/`B7` 与构建发布链）100% 沿用。
> **关联文档**：[remote-ux-v2-spec.md](./remote-ux-v2-spec.md) · [clipboard-sync-spec.md](./clipboard-sync-spec.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [roadmap.md](../roadmap.md) · [PRD.md](../PRD.md) · [p2p-traversal-spec.md](../p2p-traversal-spec.md) · [low-latency-spec.md](../low-latency-spec.md) · [tailscale-reuse/spec.md](../tailscale-reuse/spec.md) · [user-system-spec.md](../user-system-spec.md) · [vip-pass/spec.md](../vip-pass/spec.md) · [i18n-spec.md](../i18n-spec.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md)

---

## 1. 产品定位与目标形态

- **定位**：VibeRemote macOS 的官方原生移动伴侣，把 **iPhone（随身轻量遥控 & 盯构建）** 与 **iPad + Magic Keyboard（便携远程 Mac 工作站）** 纳入同一套阿里云 `vr` 私服、账号与 P2P 传输体系。
- **目标平台**：`iOS 15.0+`（iPhone 竖/横屏）与 `iPadOS 15.0+`（横/竖屏、Stage Manager / Split View、外接蓝牙键鼠与 Magic Keyboard）；**明确不做 Android**。
- **分发方式**：通过个人 Apple Developer 账号与本机受 `.gitignore` 保护的 App Store Connect API Key（`deploy/secrets/asc_api_key.p8`）走 `deploy/release-ios-testflight.sh` 云签名发布至 **TestFlight 内部测试组**（免 App Store 审核、无 7 天掉签）。
- **核心设计原则**：
  1. **Parity First（Mac 适用能力零缩水）**：macOS 端已经打磨成型的 P2P 打洞（`L0–L5` + `VRV1` + `VRI1` + `VRF1` + Tailscale Tier 3 + 备选中继）、多用户短信/通行码体系、`VibeGlass` 视觉与 Zero Legacy UI、双语 `VibeL10n`、VideoToolbox 硬件零拷贝解码 + Display P3 Metal 渲染、虚拟扩展屏遥控、隐私屏/静音/锁屏遥控、文件传输、终端与端口转发，**全部在 iOS/iPadOS 上等比补齐**。
  2. **Mobile-First Ergonomics（不硬搬桌面交互）**：针对触控屏、刘海/灵动岛安全区、5G/Wi-Fi 切换、软键盘遮挡与 iOS 后台挂起策略做原生适配，不做鼠标指针小按钮硬缩。
  3. **零回归与最小侵入**：0 改动 `libs/hbb_common` 子模块、0 新增 `src/flutter_ffi.rs` FRB 导出、0 触碰阿里云 `YangLao` / `SunnyNest (CIT)`；任何改动共享 Rust 核心模块时，必须保持 macOS `L1/L2` 防劣化跑分 **`exit 0`**。

---

## 2. macOS 全量能力 → iOS / iPadOS 适用矩阵（源码级核查）

> 基于仓库截至 `v1.5.46+114`（Phase 0 → Phase 1O 全部已完成能力）逐项盘点，杜绝遗漏或盲目硬搬桌面能力。

### 2.1 ✅ 全量移植（macOS 既有能力直接复用或响应式适配）

| 序号 | 能力域（对应 macOS 阶段） | 当前源码现状 | iOS / iPadOS 落地方式 | 对应任务 |
| :--- | :--- | :--- | :--- | :--- |
| **A1** | **私有服务器构建期注入 & 免密直连**（`1.2`） | `src/vibe_config.rs` 已挂载至 `src/flutter_ffi.rs` 覆盖三端 | 复用 `deploy/vibe-build.local.env` 注入 `VR_*` 环境变量至 `cargo build --target aarch64-apple-ios`；清理 iOS Xcode 上游硬编码 | `IOS-1` |
| **A2** | **多用户短信认证 + 邀请码 + 账号中心 + 站长通行码 Deep Link**（`M3`, `V1`） | `VibeAuthService` 位于 `lib/common/` 纯跨平台；`VibeAuthModal` / `VibeAccountCenterModal` 暂放 `lib/desktop/widgets/` | 抽取/复用认证与设备控制逻辑，按 Figma `P01`/`P06` 适配 iOS Sheet/全屏体验，接入 `SceneDelegate` + `viberemote://activate` URL Scheme | `IOS-3` |
| **A3** | **「星港工作台」设备流 & 4 快捷操作**（`1.4`, `M3`） | `VibeDevicesController` 暂位于 `lib/desktop/pages/`，消费 `GET /api/vr/devices` | 迁移/共享控制器至 `lib/common/`，iPhone 单列卡片流 / iPad 双列网格，提供进入桌面 / 文件 / 终端 / 端口转发 + 内联直连 + 下拉刷新 | `IOS-3` |
| **A4** | **`VibeGlass` 视觉体系 & Zero Legacy UI & 双语 `VibeL10n`**（`I1–I4`, `L1–L4`） | `vibe_glass/*` 与 `vibe_l10n/*` 全在 `lib/common/`；静态双守卫测试已就位 | 解除 `vibe_glass_dialogs.dart` / `common.dart` 中仅 `isMacOS` 的门控扩展至 `isMacOS \|\| isIOS`；将 `lib/mobile/vibe_*` 纳入 `vibe_l10n_guard_test` 与 `vibe_legacy_ui_guard_test` | `IOS-3`, `IOS-9` |
| **A5** | **全场景 P2P 打洞 + `VRV1` 帧级 UDP + `VRI1` 高优输入 + `VRF1` FEC + 备选中继 + 诊断抽屉**（`P1–P3`, `S3`, `S4`, `E4`, `C2`, `C3`） | `src/vibe_p2p/` 存在 72 处 `#[cfg(not(target_os = "ios"))]`（主要因 `server`/`RendezvousMediator` 仅桌面编译） | 按「纯控制端（Client-only）」边界解锁 `vibe_p2p` 全链路：保留服务端 `#[cfg(not(target_os = "ios"))]`，对 iOS 放开 `nat_probe`、`signaling(role=client)`、`punch(L0–L5)`、`upgrade(Stage 2)`、`video_channel(VRV1)`、`fast_input(VRI1)`、`fec(VRF1)`、`qos`、`diag` 与备选中继探测 | `IOS-2`, `IOS-5` |
| **A6** | **Tailscale 既有打洞复用（Tier 3 `utun` 沙盒模式）**（`Phase 1N`） | `src/vibe_p2p/tailscale/discover.rs` 已定义 `OS_CODE_IOS = 2`，`spec.md` 已设计 Tier 3 纯网卡特征 + 被控端回传 `host_observed_ts_path` | 在 iOS 解锁 `tailscale/{config,cache,probe(Tier 3 utun),direct,connect}`，支持 iPhone/iPad 开启官方 Tailscale App 时零中继直连 Mac | `IOS-2`, `IOS-5` |
| **A7** | **切网 / 唤醒秒重连 + 非阻断重连胶囊**（`C6`） | `VibeReconnectState` 已在 `lib/common/`；macOS 原生走 `NWPathMonitor` | iOS Swift 侧接入 `NWPathMonitor` + `UIApplication.willEnterForegroundNotification` 触发 Rust 退避复位与秒重连，渲染非阻断重连胶囊 | `IOS-2`, `IOS-5` |
| **A8** | **硬件零拷贝解码（VideoToolbox `420v`）+ 原生 `CAMetalLayer`（Display P3 / Bicubic / CAS）**（`S5`, `E2a`） | `macos_vt_zerocopy.mm` 解码器仅依赖 Apple 跨平台 `VideoToolbox`/`CoreVideo`/`CoreMedia`/`IOSurface`；`VibeMetalCanvasShaders.metal` 为标准 MSL | 抽出跨 Apple 平台 `apple_vt_decoder.mm`（或共用解码路径）+ iOS `VibeIosMetalCanvas.swift`（`UIView` + `CAMetalLayer` + 复用同一套 Metal Shader），提供 `vibe-ios-native-metal-canvas` 逃生开关可回退软解 RGBA | `IOS-4` |
| **A9** | **视频流画质预设 + `1–100 Mbps` 码率 + `30/60/120fps ProMotion` + Retina 采集缩放 + 迷你网络 HUD**（`1.5`, `S2`, `E3`） | `vibe_quality.dart` 已在 `lib/common/`；iPhone Pro / iPad Pro 支持 120Hz ProMotion | 在 iOS 控制中心完整暴露三档预设（移动端默认建议「均衡流畅」走 VideoToolbox 省电控温，允许切「代码清晰 4:4:4」或「极速省流」）、码率滑块、流量统计、Retina 1×/自动/原生与 `30/60/120fps` | `IOS-5` |
| **A10** | **多屏页签 + 远程触发 Mac 虚拟扩展屏（`CGVirtualDisplay`）+ 隐私屏/静音/锁屏遥控**（`1.6`, `1.9`, `C7`） | 协议（`ToggleVirtualDisplay`、`PrivacyModeState`、`LockScreen`）全由被控 Mac 执行，控端只发消息 | 远控顶栏提供紧凑多屏页签与 `+` 创建/移除 Mac 虚拟扩展屏；控制中心 Group 4 完整遥控被控 Mac 隐私黑屏、工位静音与一键锁屏 | `IOS-5` |
| **A11** | **悬浮星核控制中心**（`1.7`） | `vibe_control_center_state.dart` 含 `desktop_multi_window` 依赖，需解耦 | 抽象平台无关状态层，iOS 侧保留轻盈贴边星核悬浮球（可隐藏/唤回），点击展开 `VibeGlass` 自适应 Bottom Sheet（iPad 为右侧浮层）承载 5 大分组 | `IOS-5` |
| **A12** | **双向文件传输 & 辅助终端（`xterm` + OSC52）**（`1.10`, `M06`, `L3`） | `flutter/lib/mobile/pages/{file_manager_page,terminal_page}.dart` 为旧版上游 UI | 升级为 `VibeGlass` 移动端文件传输（对接 iOS Files / 相册上传、下载分享保存、断点续传队列）与移动终端（扩展快捷键条 + OSC52 通知条） | `IOS-7` |
| **A13** | **一键端口转发（`3000`/`5173`/`8080` + 自定义）**（`1.10`） | `src/lib.rs:58` 当前以 `#[cfg(not(any(target_os = "android", target_os = "ios")))]` 屏蔽 `port_forward`；`VibePortForwardController` 已在 `lib/common/` | 在 Rust 侧解锁 `target_os = "ios"` 编入 `port_forward`，移动端复接 `VibePortForwardController` 并默认通过应用内 `SFSafariViewController` 打开 `http://127.0.0.1:<port>` | `IOS-2`, `IOS-7` |

### 2.2 ✨ iOS / iPadOS 专属 Vibe Coding 增强能力

| 序号 | 能力名称 | 核心价值与技术实现 | 对应任务 |
| :--- | :--- | :--- | :--- |
| **B1** | **双触控模式 + 外接键鼠 / iPad Magic Keyboard 自动直通** | iPhone 默认高精度「相对光标触控板模式」（单指左键 / 双指右键 / 双指平滑滚轮 / 捏合局部缩放 / 轻点按住拖拽）；iPad 可一键切「屏幕直接触控」；接入蓝牙键鼠或妙控键盘时通过 `GCKeyboard` / `GCMouse` / `UIApplicationSupportsIndirectInputEvents` 自动切外设直通并避让冲突手势 | `IOS-6` |
| **B2** | **手机 / iPad 友好 HiDPI 分辨率自适应 & 断连自动还原** | iOS 连入 2K/4K/5K Mac 时，从被控 Mac 上报的实际模式列表中动态匹配最贴近当前屏幕宽高比的 HiDPI 逻辑分辨率（如 `1280×720 HiDPI` / `1440×900 HiDPI` / 横竖屏可选），并复用被控端既有 `CHANGED_RESOLUTIONS` 在断连后 100% 自动恢复 Mac 原分辨率 | `IOS-5` |
| **B3** | **语音 / 中文 Prompt 直发框 + 自定义开发组合键条 + 软键盘防遮挡** | 远控底部可折叠胶囊栏：① 原生 iOS 输入框支持系统键盘与语音听写整段中文/中英混排，点击「发送 / 发送↵」经直接文本通道或新补齐的 iOS 上行剪贴板送入远程 Cursor/VS Code/浏览器；② 预置 `Esc`/`Tab`/`Cmd+L`/`Cmd+K`/`Cmd+R`/`Cmd+Opt+I`/`Cmd+Tab`/`Cmd+C/V/Z/S`/方向键，并支持自定义 2–4 键命名组合；③ 软键盘弹出时远程光标区域自动平滑居中至可视区 | `IOS-6` |
| **B4** | **iOS 双向富剪贴板（补齐上行）** | 解除 `src/lib.rs:48` 对 iOS `clipboard` 的静态关闭，通过 Swift `UIPasteboard` 桥接补齐 iOS → Mac 文本与 PNG 图片（手机截图）上行同步，与既有 Mac → iOS 下行构成完整双向剪贴板 | `IOS-2`, `IOS-6` |
| **B5** | **应用内 `SFSafariViewController` 真机测 H5** | 端口转发后不跳外部 Safari（防 iOS 挂起后台回环隧道与 HMR WebSocket），在 App 进程内拉起原生 `SFSafariViewController` 保持全速热重载，顶部支持一键返回远控 | `IOS-7` |
| **B6** | **iOS 系统级画中画（PiP）悬浮盯 AI 构建** | 直接复用 `IOS-4` 解码产出的 `CVPixelBuffer` 经 `CMSampleBuffer` 旁路送入原生 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController`；开启必要后台保活会话，切后台期间显式暂停 Flutter 帧绘制防止 iOS 后台 GPU 闪退，点击悬浮窗一键恢复全屏远控 | `IOS-8` |
| **B7** | **TestFlight 版本检查提醒** | 消费既有 `GET /api/vr/devices` 捎带的 `latest_release`（不下载 `.dmg`），发现新版本时展示轻量横幅引导打开 TestFlight App 一键更新 | `IOS-3` |

### 2.3 ❌ 明确不适用（iOS 沙盒/形态决定的硬裁剪，严禁硬搬）

| 能力 | 不适用原因 | 处理方式 |
| :--- | :--- | :--- |
| **本机作为被控端**（`--server` / `LaunchDaemon` / 隐私黑屏 / 被控防休眠 / `--cm`） | iOS 系统禁止后台长驻录屏与全局注入输入 | 彻底隐藏被控端开关与 Server 页，仅保留纯控制端体验 |
| **跨 Mac 键鼠共享（Input Share / 软件 KVM · Phase 1L）** | 强依赖 macOS 全局 `CGEventTap` 与并排双桌物理布局 | 不引入 `vibe_kvm` UI 与本地事件钩子（保留 Rust 侧空/轻量兼容编译） |
| **跨 Mac 联动作息（Desk Sync · Phase 1M）** | 依赖 macOS 锁屏/Shortcuts/电源断言联动 | `src/lib.rs` 已限定 `#[cfg(target_os = "macos")]`，iOS 零编译 |
| **桌面多 OS 独立窗（`desktop_multi_window`）** | iOS 无多独立原生窗口插件模型；iPadOS 由系统多任务承接 | 不调用 `desktop_multi_window` / `window_manager` |
| **macOS 桌面专属能力**（菜单栏 `NSStatusItem`、Finder `desktop_drop`、`.dmg` 自更新器、`CapsLock` HID 映射、雷雳 `bridge0`、macOS 三项 TCC 权限向导） | 操作系统无对应能力或已被 iOS 原生形态替代 | iOS 改用本机权限检查（仅「本地网络」+ 按需「相册/相机」），不照搬 macOS 文案 |

---

## 3. 核心架构与锁定跨层契约（Just-In-Time Contract）

### 3.1 零新增 FRB 铁律与原生桥接通道

严格延续根目录 `AGENTS.md` 与 macOS 演进经验：**严禁运行 `flutter_rust_bridge_codegen`，严禁向 `src/flutter_ffi.rs` 新增 FRB 导出函数**。所有新增能力按既有 3 条成熟通道流转：

1. **Dart ↔ Rust**：复用既有 `main_get_common` / `main_set_common` / `session_get_common` / `session_set_common` 及 `push_global_event` / `push_session_event`（`update_quality_status` / `vibe_p2p` 诊断 / 端口转发 / 选项透传）。
2. **Dart ↔ iOS Swift 原生**：在 `flutter/ios/Runner/AppDelegate.swift`（及拆分文件）注册单一 `MethodChannel("viberemote/ios_host")` 与 `EventChannel("viberemote/ios_events")`（命名与 macOS `viberemote/host` 对称隔离）：
   - **Metal 画布控制**：`vibeIosCreateMetalCanvas` / `vibeIosUpdateMetalCanvasLayout` / `vibeIosSetMetalCanvasShaderOptions` / `vibeIosDestroyMetalCanvas`；
   - **系统级画中画 PiP**：`vibeIosIsPipSupported` / `vibeIosStartPip` / `vibeIosStopPip`（事件上报 `pipStateChanged: active | restored | stopped | failed`）；
   - **应用内浏览器测 H5**：`vibeIosOpenInAppSafari({ url })`（仅允许 `http://127.0.0.1:<port>` 或 `https://` 白名单）；
   - **剪贴板与网络/外设观测**：`vibeIosReadClipboard` / `vibeIosWriteClipboard`、`networkPathChanged`（`NWPathMonitor` 驱动）、`externalKeyboardMouseChanged`（蓝牙键鼠 / Magic Keyboard 检测）、`openAppSettings`。
3. **Rust ↔ iOS Swift 零拷贝帧投递（独立 C ABI）**：
   - 与 macOS `E2a` 完全对称，使用静态链接 C ABI 回调注册 `vibe_ios_register_zerocopy_texture_cb`（iOS 下静态库直接链接，通过 `Runner-Bridging-Header.h` 或 `@_cdecl("VibeIosZeroCopyTextureSetFrame")` 零 `dlsym` 风险调用），将 `CVPixelBufferRef`（`420v` NV12 或 `32BGRA`）按单调 `UInt64 handleId` 投递给 `VibeIosMetalCanvasView`，并在 PiP 激活时同步旁路给 `VibeIosPipController`（`AVSampleBufferDisplayLayer`）。

### 3.2 新增本地配置键（`libs/base/src/config/keys.rs` · `KEYS_LOCAL_SETTINGS`）

| 常量名 | 键名 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `OPTION_VIBE_IOS_NATIVE_METAL_CANVAS` | `vibe-ios-native-metal-canvas` | `"Y"` | iOS 零拷贝 VideoToolbox + `CAMetalLayer` 逃生开关，置 `"N"` 100% 回退上游软解 RGBA 路径 |
| `OPTION_VIBE_IOS_AUTO_HIDPI` | `vibe-ios-auto-hidpi` | `"Y"` | iOS 连入 Mac 时自动协商手机/iPad 友好 HiDPI 逻辑分辨率（断连由 Mac 原有机制自动还原） |
| `OPTION_VIBE_IOS_TOUCH_MODE` | `vibe-ios-touch-mode` | `"trackpad"` | 移动端触控模式偏好：`trackpad`（相对光标，iPhone 默认）\| `direct`（屏幕直触，iPad 可选） |
| `OPTION_VIBE_IOS_CUSTOM_COMBOS_JSON` | `vibe-ios-custom-combos-json` | `""` | 用户自定义 2–4 键开发组合键 JSON 列表（支持命名、排序、恢复默认） |

> 复用既有配置键（无需重造）：`vibe-quality-preset`、`max-bitrate-mbps`、`vibe-retina-capture-mode`、`vibe-metal-cas-strength`、`vibe-metal-scaling-filter`、`enable-vibe-p2p`、`vibe-video-udp`、`vibe-backup-relay-server`、`vibe-auto-relay-on-qos`、`vibe-tailscale-policy`、`vibe-promotion-120fps`。

### 3.3 Rust 核心 iOS 解锁边界（`IOS-2` 与 `IOS-4`）

1. **`src/vibe_p2p/`（Client-Only 精准解锁）**：
   - 将当前粗粒度 `#[cfg(not(target_os = "ios"))]` 精准拆分为两类：
     - **真正仅被控端（Server）逻辑**（`ServerPtr`、被控端 `start_host_signal_loop`、`HotSwapRegistry` 服务端注册、`RendezvousMediator` 回调）继续保留 `#[cfg(not(target_os = "ios"))]`；
     - **控制端（Client）全链路**（`nat_probe` STUN + Fake-IP 绕过、`signaling` `role=client`、`punch` `L0–L5`、`upgrade` Stage 2 客户端热切、`video_channel` `VRV1`、`fast_input` `VRI1`、`fec` `VRF1`、`qos`、`diag`、备选中继探测、`tailscale` Tier 3 `utun` 复用）全面开放至 `target_os = "ios"`；
   - iOS 侧网卡变化信号改由 Swift `NWPathMonitor` 经 `main_set_common("vibe-network-changed", ...)` 通知 `nat_probe` 刷新缓存与复位退避（无需 macOS `SCDynamicStore`）。
2. **端口转发（`src/port_forward.rs`）**：
   - 解除 `src/lib.rs` 及 `src/client.rs` / `src/ui_session_interface.rs` 对 `target_os = "ios"` 的 `port_forward` 禁用；本地监听严格仅绑定 `127.0.0.1`（防公网/局域网暴露），且端口转发会话保持与主远控会话完全隔离（复用 macOS `1.10` 的 `NativeVibePortForwardSessionAdapter` 生命周期模式）。
3. **iOS 双向剪贴板（`src/clipboard.rs` / `src/lib.rs`）**：
   - 为 `target_os = "ios"` 提供轻量上行发送钩子（复用既有 `session_set_common("vibe-ios-send-clipboard", ...)` 或剪贴板消息发送通路，不引入桌面后台轮询线程），实现显式点击「粘贴到远程」或前台切回同步文本/截图。
4. **Apple 跨平台 VideoToolbox 硬件解码（`IOS-4`）**：
   - 从 `src/platform/macos_vt_zerocopy.mm` 中解耦或抽取出零 AppKit/CGDisplay 依赖的解码器核心 `src/platform/apple_vt_decoder.mm`（同时供 `macos` 与 `ios` 编译链接 `VideoToolbox` / `CoreVideo` / `CoreMedia` / `IOSurface`），保持 macOS `MacVtDecoder*` ABI 与 `L2` 跑分指标 **0.000 dB / 0.00% 零漂移**；
   - iOS 端默认启用 `420v` NV12 输出直送 `VibeIosMetalCanvasView`（`CAMetalLayer` + `Display P3`），切回后台进入 PiP 时无缝复用同一 `CVPixelBuffer` 封装 `CMSampleBuffer` 喂给 `AVSampleBufferDisplayLayer`；遇到不支持的编码（如 VP9 I444）或关闭逃生开关时自动无缝回退软解 RGBA。

---

## 4. 构建链、签名与安全合规红线

### 4.1 交叉编译与打包工具链

- **Rust Targets**：`aarch64-apple-ios`（真机必装）；可选 `aarch64-apple-ios-sim`（Apple Silicon 模拟器调试）。
- **C/C++ 依赖（vcpkg）**：在 `~/vcpkg` 增装锁定提交的 `arm64-ios` triplet（`libvpx` / `opus` / `aom` / `libyuv` 等与 `arm64-osx` 对齐），在 `build.rs` 对 `target_os == "ios"` 显式链接 `VideoToolbox`、`CoreMedia`、`CoreVideo`、`IOSurface`、`Metal`、`QuartzCore`、`AVFoundation`、`AVKit`、`SafariServices`、`Network`、`GameController`。
- **工程脚本（零污染全局 Flutter SDK）**：
  - `scripts/build-ios-dev.sh`（对齐 `scripts/build-macos-dev.sh`：支持 `--check` / `--simulator` / `--device` / `--release` / `--skip-cargo` / `--test`，自动加载白名单 `deploy/vibe-build.local.env`）；
  - `deploy/release-ios-testflight.sh`（默认 `--dry-run` 预检，含 `--require-signing` 门禁；仅用户显式批准执行 `--apply` 时才调用 `flutter build ipa --export-options-plist=...` 并使用 `xcrun altool` / App Store Connect API Key `.p8` 上传 TestFlight）。

### 4.2 零敏感信息与 Apple 权限合规（P0）

1. **彻底清理上游硬编码**：移除 `flutter/ios/Runner.xcodeproj/project.pbxproj`、`Info.plist`、`exportOptions.plist` 中的 `HZF9JMC8YN`、`com.carriez.flutterHbb`、`RustDesk`、`rustdesk://`。
2. **受 `.gitignore` 保护的本地签名配置**：新建模板 `flutter/ios/Flutter/LocalSigning.xcconfig.example` 与 `flutter/ios/exportOptions.plist.example`，真实值仅放 gitignored 的 `flutter/ios/Flutter/LocalSigning.xcconfig`（`0600`）与 `deploy/secrets/asc_api_key.p8`（`0600`）。
3. **精简 `Runner.entitlements` 与 `Info.plist`**：
   - 删除无用的 `aps-environment` 与 `com.apple.developer.networking.wifi-info`；
   - **严格 ATS**：绝不配置 `NSAllowsArbitraryLoads = true`；
   - 补齐清晰的中英双语权限说明：`NSLocalNetworkUsageDescription`（局域网 P2P 与本地端口发现）、`NSBonjourServices`（若需要）、按需 `NSPhotoLibraryUsageDescription` / `NSPhotoLibraryAddUsageDescription`（文件传输与截图粘贴）、`UIBackgroundModes = [audio]`（仅用于 PiP 期间音频保活与审核合规，PiP 模块落地时由 Architect 复核）；
   - `CFBundleURLSchemes` 仅保留 `$(VR_URL_SCHEME)`（即 `viberemote`，支持 `viberemote://activate?code=...`）。

---

## 5. 防劣化与分层验收标准

1. **macOS 防劣化红线（强制）**：凡触及共享 Rust 核心（`IOS-2` 的 `vibe_p2p` / `port_forward` / `clipboard`、`IOS-4` 的 `apple_vt_decoder` / `macos_vt`），必须运行 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 并返回 **`exit 0`（`ALL GATES PASS`）**。
2. **iOS 编译与静态门禁**：
   - `cargo check --offline --target aarch64-apple-ios --features flutter,hwcodec --lib` 通过且零新增告警；
   - `flutter analyze --no-pub` 0 errors / 0 warnings；
   - `flutter test --no-pub` 全绿，且 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart` 全面覆盖 `flutter/lib/mobile/vibe_*`（100% 双语、0 旧版弹窗/亮蓝、远控浮层 0 每帧 `BackdropFilter`）；
   - `xcodebuild` / `scripts/build-ios-dev.sh` 与 `deploy/release-ios-testflight.sh --dry-run` 通过且秘密扫描 0 命中。
3. **真机实测验收清单（由用户在 iPhone + iPad + 公司/家里 Mac 打卡 · TestFlight 首版发布前/首版内部测试）**：
   - **T0 · 本地签名就绪与 TestFlight 上传前门禁**（首次执行一次）：
     - [ ] 复制模板创建受 `.gitignore` 保护的 `flutter/ios/Flutter/LocalSigning.xcconfig`（`chmod 600`），填入真实 10 位 `DEVELOPMENT_TEAM` 与在 App Store Connect 注册的专属 iOS `PRODUCT_BUNDLE_IDENTIFIER`；
     - [ ] 执行 `./deploy/release-ios-testflight.sh --dry-run --require-signing` 确认 **`0 failure(s), 0 warning(s)`**；
     - [ ] 经用户明确批准后执行 `./deploy/release-ios-testflight.sh --apply` 完成 Cloud Signing IPA 导出与 TestFlight 上传，并在 App Store Connect 确认内部测试组可安装。
   - **T1 · 安装、账号登录与通行码直通（`IOS-1` / `IOS-3`）**：
     - [ ] TestFlight 安装首开，Light/Dark 液态玻璃首页布局无裁切（iPhone 竖屏 + iPad 横屏分栏），本地网络权限引导可跳系统设置；
     - [ ] 手机号 `+86` 短信验证码支持 iOS `oneTimeCode` 自动填充登录；或在微信/飞书点击站长直通链接 `viberemote://activate?code=...`（冷/热启动各 1 次）弹出脱敏二次确认并激活账号；
     - [ ] 同账号设备流正常加载在线态与心跳，点击「进入桌面」免密秒连公司 Mac。
   - **T2 · 全场景 P2P 打洞、Tailscale 复用与切网秒重连（`IOS-2` / `IOS-5`）**：
     - [ ] 5G / Wi-Fi 触发 `vibe_p2p` P2P 直连（或开启官方 Tailscale App 走 Tier 3 `utun` 直连），链路诊断抽屉正常展示 NAT 拓扑、`L0–L5` 轨迹与渲染管线徽标；
     - [ ] 远控中手动切换 Wi-Fi ↔ 5G 及锁屏唤醒回前台，`NWPathMonitor` 触发非阻断重连胶囊并在数秒内自动恢复画面，不卡死在白/黑屏；
     - [ ] 诊断抽屉「复制脱敏报告」确认 0 公网 IP / 设备 ID / Token / 主域名泄露。
   - **T3 · 原生 Display P3 Metal 解码渲染、多屏/虚拟屏与 HiDPI 自适应（`IOS-4` / `IOS-5`）**：
     - [ ] 链路诊断显示 `Metal · NV12 · Display P3`，代码细字色彩与清晰度正常，非 `1:1` 缩放下拖动 CAS 滑块实时生效；
     - [ ] 控制中心关闭「原生 Metal 硬件直渲」逃生开关热切回退软件 RGBA 无黑屏/闪退，重新打开可恢复硬解；
     - [ ] 顶部多屏页签可切屏并远程触发 Mac `CGVirtualDisplay` 创建/移除虚拟扩展屏；
     - [ ] 开启「手机/iPad HiDPI 自适应」连入 2K/4K Mac 后分辨率自动贴合，正常/异常断连后公司 Mac 原分辨率 100% 自动还原；
     - [ ] 控制中心工位护盾可遥控被控 Mac 隐私黑屏、静音与一键锁屏，断连恢复不留黑屏。
   - **T4 · 双触控模式、外接妙控键盘与语音/中文 Prompt 直发（`IOS-6`）**：
     - [ ] iPhone 相对光标触控板（单指移动/左键/双击/轻点按住拖拽、双指右键/连续平滑滚轮/捏合缩放/双击复位）流畅跟手；切换屏幕直触后长按右键与直拖不卡死左键；
     - [ ] iPad 接入 Magic Keyboard / 蓝牙键鼠后顶栏/控制中心自动显示「外接键鼠直通中」，物理快捷键与滚轮零冲突；
     - [ ] 底部 Prompt 框支持 iOS 语音听写与中文 IME 整段输入，「发送 / 发送↵」及长文本上行剪贴板直发远程 Cursor / VS Code，软键盘弹出自动上移画布不遮挡光标，收起后归位；
     - [ ] 自定义 2–4 键开发组合键（保存、触发、恢复默认）重启 App 后持久化生效。
   - **T5 · 移动开发提效三件套（`IOS-7`）**：
     - [ ] 一键开启端口转发 `localhost:3000` / `5173`，点击预览在应用内 `SFSafariViewController` 打开远程 H5，改动远程代码确认 HMR 实时热重载不断线；
     - [ ] 双向文件传输可从 iOS Files / 相册上传至 Mac，并将 Mac 文件下载后经系统分享菜单保存，底部断点续传队列可取消/续传；
     - [ ] 移动辅助终端显示暗色 `VibeGlass` 界面、扩展快捷键条与顶部悬浮 OSC52 通知条，退出终端不误杀底层桌面会话。
   - **T6 · 系统级画中画（PiP）与后台防崩（`IOS-8`）**：
     - [ ] 点击顶栏 `[PiP]` 或切微信/飞书触发自动画中画，悬浮窗持续流畅播放远程 Mac 构建/终端进度；
     - [ ] 后台 PiP 持续运行 ≥ 10 分钟不黑屏、不出现 `0xdead10cc` GPU 强杀，与第三方音乐/通话混音及中断恢复正常；
     - [ ] 点击 PiP 还原按钮立即无缝回到全屏远控并恢复交互。
