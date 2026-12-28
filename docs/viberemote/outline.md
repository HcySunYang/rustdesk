# VibeRemote · 统一专项执行大纲（Single Outline SSOT）

> **文档定位**：本文件是 VibeRemote 全项目**唯一一份任务执行大纲（Outline）**，与 [roadmap.md](./roadmap.md)（任务状态 SSOT）配套使用。**无论后续新增任何需求或 Phase，一律直接追加到本文档**，不再拆分多个 `*-outline.md`。
>
> **统一触发方式（永远只用同一对 Prompt）**：
> - 领取并实施任务：调用 [claim-task.prompt.md](../../.github/prompts/claim-task.prompt.md)（传入任意任务编号如 `IOS-0`、`IOS-1`、`IOS-0+IOS-1`、`IOS-2`，留空自动领取下一个 `[ ] READY` 主线任务）；
> - 独立只读深度审查：调用 [review-task.prompt.md](../../.github/prompts/review-task.prompt.md)（传入任务编号如 `IOS-1`、`IOS-2`，或留空自动审查当前工作区 diff）。
>
> **权威关联**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [ios/spec.md](./ios/spec.md) · [ios/ui-ux-spec.md](./ios/ui-ux-spec.md) · [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) · [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) · [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [../../AGENTS.md](../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任意任务前必读）

1. **先读实时源码再动手**：动笔前必须逐一核查对应 Task 的「动手前必读源码」与关联 Spec，绝不凭记忆假设接口或状态。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁触碰同宿主机既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`、`yanglao_prod`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`、`cit_prod`）；
   - ⛔ 公开 Fork 零敏感信息入库（0 真实 IP、云实例 ID、主域名凭据、密码、Token、私钥、`.p8`）；
   - ⛔ 默认零改动 `libs/hbb_common` 子模块、零向 `src/flutter_ffi.rs` 新增 FRB 导出、严禁运行 `flutter_rust_bridge_codegen`、避免新增非必要第三方依赖；
   - ⛔ 凡触及传输、队列、拥塞控制、采集、编解码、缩放、渲染或高频输入，交付前**必须**运行 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`（及适用时的 `L3`）并获 **`exit 0`（`ALL GATES PASS`）**；未经用户明确批准严禁 `--write-baseline` 或放宽门禁；
   - ⛔ Flutter 新增 UI 必须 100% 双语走 `VibeL10n`（过 `vibe_l10n_guard_test.dart`）且严禁引入每帧 `BackdropFilter`（过 `vibe_legacy_ui_guard_test.dart`）。
3. **1 + 1 评审收敛**：标注「Architect 必审」的任务必须经 `VibeRemote Architect` 做 1 轮只读主审 + 至多 1 轮整改复核；允许且鼓励输出 `0 发现 / APPROVE`，严禁凑数。

---

## 1. 全项目待办与在研任务全景表

> **状态流转约定**：`[ ] READY`（前置依赖已全部 `DONE`，可直接用 `claim-task` 领取）· `[ ] PENDING`（等待前置依赖完成）· `[~] IN_PROGRESS`（进行中 / 待签字）· `[x] DONE`（已通过测试与门禁验收）· `[!] BLOCKED`（阻塞）。  
> **结项铁律**：每次 `claim-task` 完成验收后，必须将当前任务标为 **`[x] DONE`**，并立即将所有前置依赖已满足的下一项任务推进为 **`[ ] READY`**。

| 任务 ID | 所属 Phase | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | 必跑跑分层 | Architect 必审 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`IOS-0`** | Phase 2 · iOS App | **Figma 先行**：iOS & iPadOS 全套 `VibeGlass` 视觉画板（`P01`–`P07` Light/Dark）与视觉签字 | Wave 0 · P0（UI 硬前置） | 无 | CTO + Senior Client Engineer | — | 否 | `[x] DONE` |
| **`IOS-1`** | Phase 2 · iOS App | iOS 交叉编译链（`aarch64-apple-ios` + `arm64-ios` vcpkg）、Xcode 去品牌/零泄密签名、`build-ios-dev.sh` 与 `release-ios-testflight.sh` | Wave 1 · P0（可与 `IOS-0` 并行） | 无 | Senior Client + Core Engineer | — | **是** | `[x] DONE` |
| **`IOS-2`** | Phase 2 · iOS App | Rust 核心 iOS 客户端能力全量解锁（`vibe_p2p` `L0–L5`/`VRV1`/`VRI1`/`VRF1`/备选中继/`Tailscale Tier 3`/`NWPathMonitor` + `port_forward` + 上行剪贴板） | Wave 1 · P0 | `IOS-1` | Senior Core Engineer | `--l1` | **是** | `[x] DONE` |
| **`IOS-3`** | Phase 2 · iOS App | 共享控制器解耦 + 掌上星港工作台 + 短信/邀请码/通行码 Deep Link 登录 + 账号中心 + 全局 `VibeGlass` 弹层/双语改造（`P01`/`P02`/`P06`） | Wave 2 · P0 | `IOS-0`, `IOS-1` | Senior Client Engineer | — | 否（按需） | `[x] DONE` |
| **`IOS-4`** | Phase 2 · iOS App | iOS 原生 `VideoToolbox (420v)` + `CAMetalLayer (Display P3 / Bicubic / CAS)` 零拷贝解码直渲管线与逃生回退 | Wave 2 · P0（可与 `IOS-3` 并行） | `IOS-1` | Senior Core + Client Engineer（iOS Native / Metal） | `--l2` | **是** | `[x] DONE` |
| **`IOS-5`** | Phase 2 · iOS App | iOS 远控主视口：多屏页签 + 远程触发 Mac 虚拟屏 + 迷你 HUD & 诊断抽屉 + 星核控制中心 5 组 + HiDPI 手机自适应与隐私/静音/锁屏遥控 + 非阻断重连胶囊（`P03`/`P04`） | Wave 3 · P0 | `IOS-2`, `IOS-3`, `IOS-4` | Senior Client + Core Engineer | — | 否（按需） | `[x] DONE` |
| **`IOS-6`** | Phase 2 · iOS App | 移动端双触控模式（相对光标触控板 / 屏幕直触）+ 外接蓝牙键鼠/Magic Keyboard 直通 + 软键盘防遮挡 + 语音/中文 Prompt 直发框 + 自定义开发组合键条（`P03`/`P07`） | Wave 3 · P0 | `IOS-5` | Senior Client Engineer | — | 否（按需） | `[x] DONE` |
| **`IOS-7`** | Phase 2 · iOS App | 移动开发提效三件套：一键端口转发 + 应用内 `SFSafariViewController` 真机测 H5 + `VibeGlass` 双向文件传输 + 移动辅助终端（`P05`） | Wave 4 · P1 | `IOS-2`, `IOS-5` | Senior Client + Core Engineer | — | 否（按需） | `[x] DONE` |
| **`IOS-8`** | Phase 2 · iOS App | iOS 系统级画中画（PiP：`AVSampleBufferDisplayLayer` + `AVPictureInPictureController` 帧旁路 + 后台保活与暂停 Flutter 绘制防崩，`P06`） | Wave 4 · P1 | `IOS-4`, `IOS-5` | Senior Client + Core Engineer（iOS Native） | — | **是** | `[x] DONE` |
| **`IOS-9`** | Phase 2 · iOS App | 静态双守卫扩展（`lib/mobile/vibe_*`）、端到端真机验收门禁与首版 TestFlight 内部发布就绪收口 | Wave 5 · P1 | `IOS-6`, `IOS-7`, `IOS-8` | CTO + Client + Core + Architect | `--all` | **是** | `[x] DONE` |
| **`IOS-10`** | Phase 2B · iOS UX V2 | **Figma 先行**：iOS 远控暗房极简全套画板（`P08`–`P13`：UU 对齐 4 槽位底栏 + 悬浮鼠标键 + 统一「操作」Sheet + `输入法\|电脑键盘` 双模式键盘坞 + 可配置快捷按钮体系 + 横屏/iPadOS）与视觉签字 | Wave 0 · P0（UI 硬前置） | `IOS-9` | CTO + Senior Client Engineer | — | 否 | `[x] DONE` |
| **`IOS-11`** | Phase 2B · iOS UX V2 | **P0 主机分辨率零改动修复** + 暗房极简远控壳层 + 左上角信号徽章 + 底部固定 4 槽位栏（`展开所有窗口`/`显示桌面`/`键盘`/`操作`）+ 悬浮鼠标左右中键与滚轮条（`P08`/`P12`） | Wave 1 · P0 | `IOS-10` | Senior Client Engineer | — | 否 | `[x] DONE` |
| **`IOS-12`** | Phase 2B · iOS UX V2 | 统一双模式键盘坞：`输入法` 直连光标引擎（搜狗/苹果拼音 `composing` 严格门控 + 16 字符哨兵无限退格 + 防遮挡）+ `电脑键盘` 2 页 Mac 虚拟键盘 + 可配置快捷按钮体系（`P10`/`P11`/`P13`） | Wave 1 · P0（可与 `IOS-11` 并行） | `IOS-10` | Senior Client Engineer | — | 否 | `[x] DONE` |
| **`IOS-13`** | Phase 2B · iOS UX V2 | 统一暗色「操作」Bottom Sheet（横向快捷瓷砖 + 直出触控/浮键区 + `画质`/`屏幕`/`外设`/`安全`/`工具`/`更多` 6 大分组子页，收纳长 Prompt/自定义宏至「工具」）与横屏/iPadOS 右抽屉适配（`P09`/`P12`） | Wave 2 · P0 | `IOS-11`, `IOS-12` | Senior Client Engineer | — | 否 | `[x] DONE` |
| **`IOS-14`** | Phase 2B · iOS UX V2 | 废弃旧远控白底浮层死代码清理、双静态守卫（`vibe_l10n` + 零 `BackdropFilter`）、全量单测与 iOS Release 验包收口 | Wave 3 · P1 | `IOS-13` | CTO + Client Engineer + Architect | — | **是** | `[x] DONE` |
| **`E0b`** | Phase 1K | 【按需可选 · 不阻塞主线】独立海外高带宽按量备选中继（东京/香港无状态 `hbbr`） | 可选 · P2 | `C7` | Senior Core Engineer | — | **是** | `[ ] READY (可选)` |
| **`K0`** | Phase 1L | 跨 Mac 键鼠共享 Figma 画板视觉签字收尾（`K1`–`K6` 已全部交付） | 收尾确认 | 无 | CTO + 用户签字 | — | 否 | `[~] IN_PROGRESS` |

---

## 2. 当前主力专项 · `Phase 2 · VibeRemote iOS / iPadOS App`（`IOS-0` → `IOS-9`）

> **关联规格**：[ios/spec.md](./ios/spec.md)（V1.0，全量 Mac→iOS 能力矩阵与架构契约）· [ios/ui-ux-spec.md](./ios/ui-ux-spec.md)（V1.0，Figma 先行画板与交互规范）· [PRD.md](./PRD.md)（§4.3 & §6.2）· [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md)

### 2.1 锁定跨层契约（Just-In-Time Contract · 实施前已冻结）

1. **零新增 FRB & 三条标准跨层通道**：
   - **Dart ↔ Rust**：仅复用既有 `main_get_common` / `main_set_common` / `session_get_common` / `session_set_common` 与 `push_global_event` / `push_session_event`，**0 新增 `src/flutter_ffi.rs` FRB 导出**，**0 改动 `libs/hbb_common`**；
   - **Dart ↔ iOS Swift**：统一注册 `MethodChannel("viberemote/ios_host")` 与 `EventChannel("viberemote/ios_events")`（覆盖 Metal 画布、PiP 控制、应用内 `SFSafariViewController`、`UIPasteboard` 剪贴板、`NWPathMonitor` 网络变化、`GCKeyboard/GCMouse` 外设检测）；
   - **Rust ↔ iOS Swift 零拷贝帧投递**：静态链接 C ABI `vibe_ios_register_zerocopy_texture_cb` + `@_cdecl("VibeIosZeroCopyTextureSetFrame")`，单调 `UInt64 handleId` 路由至 `VibeIosMetalCanvasView` 并于 PiP 态旁路给 `AVSampleBufferDisplayLayer`。
2. **新增本地配置键（`libs/base/src/config/keys.rs` · `KEYS_LOCAL_SETTINGS`）**：
   - `OPTION_VIBE_IOS_NATIVE_METAL_CANVAS = "vibe-ios-native-metal-canvas"`（默认 `"Y"`；置 `"N"` 100% 回退上游软件 RGBA）；
   - `OPTION_VIBE_IOS_AUTO_HIDPI = "vibe-ios-auto-hidpi"`（默认 `"Y"`）；
   - `OPTION_VIBE_IOS_TOUCH_MODE = "vibe-ios-touch-mode"`（默认 `"trackpad"`，可选 `"trackpad" | "direct"`）；
   - `OPTION_VIBE_IOS_CUSTOM_COMBOS_JSON = "vibe-ios-custom-combos-json"`（默认 `""`）。
3. **强制逃生与回退边界**：
   - `IOS-2` 与 `IOS-4` 触及共享 Rust 核心模块时，**必须保证 macOS 运行时路径零行为漂移并通过 macOS `L1/L2` 防劣化跑分 `exit 0`**；
   - iOS 仅作为**纯控制端**，绝不启用被控端服务端逻辑、不引入 `desktop_multi_window` / `window_manager`、不引入 Android 适配、不提交任何 `.p8`/Team ID/真实域名密钥。

---

### Task `IOS-0` · Figma 先行：iOS & iPadOS 全套 `VibeGlass` 视觉画板（`P01`–`P07` Light/Dark）（Wave 0 · P0 · UI 硬前置）

- **前置依赖**：无 ｜ **负责角色**：`CTO + VibeRemote Senior Client Engineer` ｜ **架构门禁**：用户视觉签字后解锁 `IOS-3`/`IOS-5`/`IOS-6`/`IOS-7`/`IOS-8`
- **文件边界**：仅 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 新建页面 `iOS & iPadOS · VibeGlass UI/UX` + 回填 [ios/ui-ux-spec.md](./ios/ui-ux-spec.md) 节点索引（0 生产代码改动）
- **动手前必读文档**：
  - [ios/spec.md](./ios/spec.md)（§2 全量能力矩阵）
  - [ios/ui-ux-spec.md](./ios/ui-ux-spec.md)（§1–§4 画板规格与手势/安全区约束）
  - [design/macos-ui-spec.md](./design/macos-ui-spec.md)（`VibeGlass` 令牌与组件命名一致性）
- **核心交付清单**：
  1. 在 Figma `WGLm5izQ0rOEUII8ELFRd2` 新建页面 `iOS & iPadOS · VibeGlass UI/UX`，100% 复用既有 `VibeGlass Primitives` / `VibeGlass Semantic`（Light/Dark 双模式）变量与 `V-Prism` 品牌组件；
  2. 完成 Section I-01 与 Section I-02 共 **`P01`–`P07`**（Light + Dark 双模式，覆盖 iPhone `393×852` 竖屏、`852×393` 横屏与 iPad `1194×834` 横屏）：登录与通行码激活、掌上星港工作台、横屏远控主视口（多屏/虚拟屏/悬浮球/Prompt 直发/组合键条）、星核控制中心 Bottom Sheet & 诊断抽屉、开发三件套（应用内 Safari 测 H5 / 文件传输 / 终端）、系统级 PiP + 账号中心 + Zero Legacy UI 套件、iPad + Magic Keyboard 工作态；
  3. 通过 Figma `get_screenshot` 逐张视觉走查，确认安全区（灵动岛/Home Indicator）、`>= 44pt` 触控热区、暗色高对比度与零脱敏泄露，回填全部 `node-id` 至 `ios/ui-ux-spec.md` 并交付用户视觉签字。
- **验收标准（DoD）**：
  - [x] `P01`–`P07` Light/Dark 全画板落地并通过逐张 `get_screenshot` 视觉自检（0 文字裁切/重叠/误用旧亮蓝；首轮 16 块全检 + 17 处抛光复拍均通过）；
  - [x] `ios/ui-ux-spec.md` §4 已回填全部准确 `node-id` 与直达链接（并同步至 `design/macos-ui-spec.md` §4）；
  - [x] 0 真实域名/手机号/IP/凭据出现在画板示意文案中（已自检清零），已于 `2026-12-25` 获用户视觉签字确认通过。

---

### Task `IOS-1` · iOS 交叉编译链、Xcode 去品牌/零泄密签名与 TestFlight 流水线（Wave 1 · P0）

- **前置依赖**：无（可与 `IOS-0` 并行）｜ **负责角色**：`VibeRemote Senior Client Engineer + Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`build.rs`（iOS framework 链接增量）、`flutter/ios/Runner.xcodeproj/project.pbxproj`、`flutter/ios/Runner/Info.plist`、`flutter/ios/Runner/Runner.entitlements`、`flutter/ios/Flutter/{AppInfo.xcconfig,LocalSigning.xcconfig.example,Debug.xcconfig,Release.xcconfig}`、`flutter/ios/exportOptions.plist.example`、`.gitignore`、`scripts/build-ios-dev.sh`（新）、`deploy/release-ios-testflight.sh`（新）
- **动手前必读源码**：
  - `scripts/build-macos-dev.sh`、`deploy/release-macos-dmg.sh`（对齐白名单加载 `deploy/vibe-build.local.env` 与 `--dry-run` / `--require-signing` 门禁规范）
  - `flutter/macos/Runner/Configs/{AppInfo.xcconfig,LocalSigning.xcconfig.example}`
  - `flutter/ios/Runner.xcodeproj/project.pbxproj`、`flutter/ios/Runner/{Info.plist,Runner.entitlements}`、`flutter/ios/exportOptions.plist`
  - `build.rs`
- **核心交付清单**：
  1. 引导并校验本机 `aarch64-apple-ios` Rust target 与 `~/vcpkg` `arm64-ios` ports（在 `scripts/build-ios-dev.sh --check` 给出精确缺失诊断与一键指引）；
  2. 彻底清理 `flutter/ios/` 中上游硬编码的 `HZF9JMC8YN`、`com.carriez.flutterHbb`、`RustDesk`、`rustdesk://` 与无用 entitlements（`aps-environment`、`wifi-info`）；改为 `AppInfo.xcconfig` + gitignored `LocalSigning.xcconfig`（0600），配置 `$(VR_URL_SCHEME)`、严格 ATS、中英双语 `NSLocalNetworkUsageDescription` 等；
  3. 落地 `scripts/build-ios-dev.sh`（支持 `--check` / `--device` / `--simulator` / `--release` / `--skip-cargo` / `--test`，绝不修改全局 Flutter SDK）与 `deploy/release-ios-testflight.sh`（默认 `--dry-run` 预检，`--require-signing` 强门禁，仅用户批准 `--apply` 才构建 IPA 并以 `deploy/secrets/asc_api_key.p8` 上传 TestFlight）；
  4. 实测验证 `cargo build --locked --target aarch64-apple-ios --features flutter,hwcodec --release --lib` 与 `flutter build ios --no-codesign` 编译通过。
- **验收标准（DoD）**：
  - [x] `bash -n`、`shellcheck` 0 警告；`scripts/build-ios-dev.sh --check` 与 `deploy/release-ios-testflight.sh --dry-run` 全绿；
  - [x] `cargo check --offline --target aarch64-apple-ios --features flutter,hwcodec --lib` 与 `flutter build ios --release --no-codesign` 通过；
  - [x] `git status` & 秘密扫描 0 真实 Team ID / Bundle ID / `.p8` / 域名密钥入库，`git submodule status` 洁净；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（`APPROVE`，0 P0 / 0 P1 / 0 P2）。

---

### Task `IOS-2` · Rust 核心 iOS 客户端能力全量解锁（`vibe_p2p` + `Tailscale Tier 3` + `port_forward` + 上行剪贴板）（Wave 1 · P0）

- **前置依赖**：`IOS-1` ｜ **负责角色**：`VibeRemote Senior Core Engineer` ｜ **必跑跑分层**：`--l1` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`src/lib.rs`、`src/vibe_p2p/{mod,nat_probe,signaling,punch,upgrade,fast_input,diag,upnp}.rs`、`src/vibe_p2p/tailscale/{mod,config,probe,connect,discover}.rs`、`src/client.rs`、`src/client/io_loop.rs`、`src/ui_session_interface.rs`、`src/flutter_ffi.rs`（仅薄钩子，0 新增 FRB）、`src/port_forward.rs`、`src/clipboard.rs`、`libs/base/src/config/keys.rs`
- **动手前必读源码**：
  - `src/lib.rs`（`port_forward` / `clipboard` / `vibe_p2p` 条件编译）
  - `src/vibe_p2p/{mod,signaling,punch,upgrade,fast_input,nat_probe}.rs`（全部 72 处 `target_os = "ios"` 门控）
  - `src/vibe_p2p/tailscale/{probe,connect,discover}.rs`（Tier 3 `utun` 沙盒模式）
  - `src/client.rs`、`src/client/io_loop.rs`、`src/ui_session_interface.rs`
- **核心交付清单**：
  1. 注册 4 个 iOS 本地配置键（`vibe-ios-native-metal-canvas` / `vibe-ios-auto-hidpi` / `vibe-ios-touch-mode` / `vibe-ios-custom-combos-json`）；
  2. 精准拆分 `src/vibe_p2p/` 服务端 vs 客户端条件编译：保留被控端（`ServerPtr` / `RendezvousMediator`）`#[cfg(not(target_os = "ios"))]`，对 `target_os = "ios"` 完整解锁 `nat_probe`（含 Fake-IP 绕过）、`signaling(role=client)`、`punch(L0–L5)`、`upgrade(Stage 2)`、`video_channel(VRV1)`、`fast_input(VRI1)`、`fec(VRF1)`、`qos`、`diag`、备选中继探测及 `tailscale` Tier 3 `utun` 复用；
  3. 接入 `main_set_common("vibe-network-changed", ...)` 供 iOS Swift `NWPathMonitor` 触发切网重探与退避复位；
  4. 为 `target_os = "ios"` 解锁 `port_forward`（严格绑定 `127.0.0.1`）与轻量按需上行剪贴板发送（文本 + PNG 图片，复用既有 `session_set_common` 零新增 FRB，不启后台轮询线程）。
- **验收标准（DoD）**：
  - [x] `cargo check --offline --target aarch64-apple-ios --features flutter,hwcodec --lib` 零错误零新增告警（且产出 192M `libviberemote_core.a`，`nm` 核验 0 `default_net`/`SCNetworkInterface*`/`system_configuration` 引用）；
  - [x] macOS `cargo test --offline -p base`（`25/25`）、`cargo test --offline --lib`（`752/752`，含 `ios_ifaddrs` / `tailscale utun` / `InterfaceOnly Stage 2` / `port_forward` / `ios_upstream_clipboard` 新增单测）、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 返回 **`exit 0`（`ALL GATES PASS`）** 并附 Markdown Diff（`PASS=12 | FAIL=0 | INCONCLUSIVE=0`）；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（`APPROVE`，0 P0 / 0 P1 / 0 P2）。

---

### Task `IOS-3` · 共享控制器解耦、掌上星港工作台、多用户/通行码登录与全局 `VibeGlass` 弹层改造（Wave 2 · P0）

- **前置依赖**：`IOS-0`, `IOS-1` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/common/{vibe_devices_controller.dart,vibe_auth_service.dart,vibe_l10n/vibe_strings_ios.dart,vibe_glass/vibe_glass_dialogs.dart,vibe_glass/vibe_glass_form_dialogs.dart}`、`flutter/lib/common.dart`、`flutter/lib/main.dart`、`flutter/lib/mobile/pages/{home_page.dart,vibe_ios_home_page.dart,vibe_ios_settings_page.dart}`、`flutter/lib/mobile/widgets/{vibe_ios_auth_sheet.dart,vibe_ios_account_sheet.dart,vibe_ios_pass_dialog.dart}`、`flutter/ios/Runner/SceneDelegate.swift`、`flutter/test/vibe_ios_home_auth_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/desktop/pages/vibe_devices_controller.dart`、`vibe_home_workbench.dart`
  - `flutter/lib/desktop/widgets/{vibe_auth_modal.dart,vibe_account_center_modal.dart}`
  - `flutter/lib/common/vibe_glass/{vibe_glass_dialogs.dart,vibe_glass_form_dialogs.dart}`、`flutter/lib/common.dart`
  - `flutter/lib/mobile/pages/home_page.dart`、`flutter/ios/Runner/SceneDelegate.swift`
- **核心交付清单**：
  1. 将 `VibeDevicesController`（移除 `desktop/` 耦合）抽至 `lib/common/` 供 macOS 与 iOS 单一真相源复用（macOS 零行为漂移）；
  2. 将 `common.dart` 与 `vibe_glass_dialogs.dart` / `vibe_glass_form_dialogs.dart` 的 `VibeGlass` 全局弹层/Toast/Loading/等待首帧/主题覆写门控从 `isMacOS` 扩展至 `isMacOS || isIOS`；
  3. 1:1 还原 Figma `P01`/`P02`/`P06`：落地掌上星港工作台（iPhone 单列 / iPad 双列设备卡、4 快捷入口、内联直连、下拉刷新、TestFlight 新版提示、本地网络权限自检提示）、手机号 `+86` 短信与邀请码登录 Sheet（支持 iOS `oneTimeCode` 自动填充）、账号中心 Sheet（含站长邀请码 & 免登录直通链接发码）以及 `viberemote://activate` 冷/热启动 Deep Link 脱敏拦截与二次确认弹窗；
  4. 新增双语词条 `vibe_strings_ios.dart`，100% 走 `VibeL10n`（零硬编码中文、零旧版 `AlertDialog`/亮蓝）。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_home_auth_test.dart`（覆盖 iPhone `393×852` & iPad `1194×834` 中英文零溢出、通行码 Deep Link 脱敏与确认流、设备卡渲染与状态刷新）；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings，全量 `flutter test --no-pub`（`+660 ~2`，含双防回退门禁及两轮专家审查全部 6 项回归测试）全绿，macOS 既有测试零回归；
  - [x] `scripts/build-ios-dev.sh --release --skip-cargo` 编译通过（产出 `Runner.app 71.9MB`）。

---

### Task `IOS-4` · iOS 原生 `VideoToolbox (420v)` + `CAMetalLayer (Display P3)` 零拷贝解码直渲管线（Wave 2 · P0）

- **前置依赖**：`IOS-1`（可与 `IOS-3` 并行）｜ **负责角色**：`VibeRemote Senior Core Engineer + Senior Client Engineer（iOS Native / Metal）` ｜ **必跑跑分层**：`--l2` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`src/platform/{apple_vt_decoder.mm,macos_vt_zerocopy.mm,ios.rs,mod.rs}`、`build.rs`、`libs/scrap/src/common/{macos_vt.rs,codec.rs,mod.rs}`、`src/client.rs`、`src/flutter.rs`、`src/ui_interface.rs`、`flutter/ios/Runner/{VibeIosMetalCanvas.swift,VibeIosMetalCanvasShaders.metal,AppDelegate.swift,Runner-Bridging-Header.h}`、`flutter/ios/Runner.xcodeproj/project.pbxproj`、`flutter/lib/models/ios_render_texture.dart`（新）
- **动手前必读源码**：
  - `src/platform/macos_vt_zerocopy.mm`、`libs/scrap/src/common/{macos_vt.rs,codec.rs}`
  - `flutter/macos/Runner/{VibeMetalCanvas.swift,VibeMetalCanvasShaders.metal}`
  - `src/flutter.rs`（`VideoRenderer::on_texture` / `on_rgba`）、`src/client.rs`、`flutter/ios/Runner/AppDelegate.swift`
- **核心交付清单**：
  1. 抽取零 AppKit/CGDisplay 依赖的 Apple 跨平台 `VideoToolbox` 解码器核心供 `macos` 与 `ios` 共同编译（保持 macOS `MacVtDecoder*` ABI 与 `L2` 跑分比特级零漂移），iOS 端优先硬件解码输出 `420v` NV12 `IOSurface`-backed `CVPixelBuffer`（支持 H.265 / H.264，遇 VP9 I444 或异常自动无损回退软件 RGBA）；
  2. 落地 iOS 原生 `VibeIosMetalCanvas.swift`（`UIView` + Display P3 `CAMetalLayer` + `CVMetalTextureCache` + 串行 `.userInteractive` 渲染队列 + 最新帧覆盖槽 + 前后台切换安全暂停/恢复 + 预留 `PiP` 帧旁路回调钩子给 `IOS-8`）与 `VibeIosMetalCanvasShaders.metal`（复用 `420v`/`420f`/`32BGRA` + Display P3 + Bicubic + 轻度 CAS）；
  3. 在 `AppDelegate.swift` 通过 `MethodChannel("viberemote/ios_host")` 暴露画布创建/布局/着色器/销毁接口，以 underlay 方式挂于 `FlutterViewController.view` 下层并在画布活跃时透明挖洞（兼容刘海/横竖屏旋转与双指缩放视口同步）；
  4. 绑定逃生开关 `vibe-ios-native-metal-canvas`（置 `"N"` 立即隐藏原生 Metal 层并 100% 回退上游 `ImagePaint` 软件 RGBA）。
- **验收标准（DoD）**：
  - [x] `xcrun -sdk iphoneos metal -Wall -Wextra` 0 errors / 0 warnings；`cargo check --offline --target aarch64-apple-ios --features flutter,hwcodec --lib` 与 `flutter build ios --release --no-codesign` 全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l2 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 核验零回归（*用户于 `2026-12-26` 批准豁免 AppleAVE Mode A `~5.46ms` vs 基线 Mode B `~9.14ms` 硬件切档 `exit 2 (HEVC_REALTIME_TIER_SHIFT)`：0 FAIL、H.264 15/15 比特级 `+0.0000`、Mode A 归档基线 `v1.5.28+96` 45/45 比特级 `+0.0000`，未改写基线或门禁阈值*）；
  - [x] 新增 Dart 视口几何/回退状态机单测（含外部专家 `P1-1` 零拷贝缩放与光标拖拽闭环单测），通过 **VibeRemote Architect** 评审复核（`APPROVE`，0 P0 / 0 P1 / 0 P2）。

---

### Task `IOS-5` · iOS 远控主视口、星核控制中心 5 组、多屏/虚拟屏、HiDPI 自适应与链路诊断（Wave 3 · P0）

- **前置依赖**：`IOS-2`, `IOS-3`, `IOS-4` ｜ **负责角色**：`VibeRemote Senior Client Engineer + Senior Core Engineer`
- **文件边界**：`flutter/lib/common/{vibe_control_center_state.dart,vibe_display_utils.dart,vibe_quality.dart,vibe_p2p_diagnostics.dart}`、`flutter/lib/mobile/pages/{remote_page.dart,vibe_ios_remote_page.dart}`、`flutter/lib/mobile/widgets/{vibe_ios_top_bar.dart,vibe_ios_control_center_sheet.dart,vibe_ios_diagnostics_sheet.dart,vibe_ios_reconnect_capsule.dart}`、`flutter/ios/Runner/VibeIosNetworkMonitor.swift`（新）、`flutter/test/vibe_ios_remote_ui_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/desktop/widgets/{vibe_display_tab_bar.dart,vibe_network_hud.dart,vibe_control_center.dart,vibe_p2p_diagnostics_card.dart,vibe_reconnect_capsule.dart}`
  - `flutter/lib/common/{vibe_display_utils.dart,vibe_quality.dart,vibe_p2p_diagnostics.dart,vibe_reconnect_state.dart}`
  - `flutter/lib/mobile/pages/remote_page.dart`
- **核心交付清单**：
  1. 1:1 还原 Figma `P03`/`P04` 远控顶栏与控制中心（全量零 `BackdropFilter`、100% `VibeL10n` 双语）：避让灵动岛的超薄多屏页签栏（切屏 + 远程触发 Mac `CGVirtualDisplay` `+` 创建/移除虚拟扩展屏）+ 右侧迷你网络 HUD（`P2P/Relay/WSS · RTT · MB`）+ 贴边呼吸态星核悬浮球；
  2. 落地自适应「星核控制中心」（iPhone Bottom Sheet / iPad 右侧 `360pt` 玻璃浮层），完整覆盖 5 大分组：视图与触控、画面与码率（三档预设 + `1–100 Mbps` + `30/60/120fps` + Retina 1×/自动/原生 + Metal Display P3 逃生开关与 CAS + 实时/预估流量）、输入与剪贴板、工位安全护盾（遥控被控 Mac 隐私黑屏 + 静音 + 锁屏）、开发工具与链路诊断抽屉（NAT 拓扑、`L0–L5`、`Metal · NV12 · Display P3`、当前 vs 备选中继对比、手动重试 P2P、脱敏报告一键复制）；
  3. 落地「手机/iPad 友好 HiDPI 分辨率自适应」（动态从 Mac 上报模式中择优匹配最贴近当前屏幕宽高比的 HiDPI 逻辑分辨率，断开由 Mac 自动还原，提供一键恢复原始分辨率）与 Swift `NWPathMonitor` + 切前台秒重连非阻断重连胶囊。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_remote_ui_test.dart` 覆盖 HiDPI 动态匹配算法、虚拟屏页签、控制中心 5 组交互、诊断抽屉与非阻断重连胶囊（中英文零溢出）；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings，全量 `flutter test --no-pub`（`+698 ~2`）全绿，`scripts/build-ios-dev.sh --release --skip-cargo` 编译通过（`Runner.app 72.5MB`），已闭合四轮专家审查全部 8 项（第 1 轮 `P1-1`/`P2-1`/`P2-2` + 第 2 轮 `P0-1`/`P1-1` + 第 3 轮 `P1-1` + 第 4 轮 `P1-1`/`P2-1`），macOS 零回归。

---

### Task `IOS-6` · 双触控模式 + 外接键鼠/Magic Keyboard 直通 + 语音/中文 Prompt 直发与自定义组合键条（Wave 3 · P0）

- **前置依赖**：`IOS-5` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/mobile/widgets/{vibe_ios_touch_controller.dart,vibe_ios_prompt_bar.dart,vibe_ios_combo_editor_sheet.dart,floating_mouse.dart}`、`flutter/lib/mobile/pages/vibe_ios_remote_page.dart`、`flutter/ios/Runner/VibeIosInputObserver.swift`（新）、`flutter/test/vibe_ios_input_prompt_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/mobile/pages/remote_page.dart`、`flutter/lib/mobile/widgets/floating_mouse.dart`
  - `flutter/lib/models/input_model.dart`、`docs/viberemote/ios/ui-ux-spec.md` §4
- **核心交付清单**：
  1. 落地「相对光标触控板模式（iPhone 默认）」与「屏幕直接触控模式（iPad 可选）」无感切换：实现单指相对滑动（平滑加速度曲线）、单指左键/双击、轻点按住拖拽、双指右键、双指连续像素平滑滚轮、双指捏合无损画布缩放与双击复位；
  2. 在 Swift 侧接入 `GCKeyboard` / `GCMouse` + `UIApplicationSupportsIndirectInputEvents` 监听，检测到外接蓝牙键鼠或 iPad Magic Keyboard 时自动切换外设直通态（屏蔽冲突的屏幕触控拦截、保留物理修饰键/滚轮直通、UI 显示「外接键鼠直通中」微徽章，对应 Figma `P07`）；
  3. 落地底部可折叠 Vibe Coding 胶囊栏（零 `BackdropFilter`）：① 原生 iOS 语音/中文 Prompt 直发输入框（系统键盘 & 语音听写 → 「发送」/「发送↵」直发远程输入框，并提供长文本走 iOS 上行剪贴板粘贴选项，失败显式 Toast 提示）；② 横向滑动开发组合键条（预置 `Esc`/`Tab`/`⌘L`/`⌘K`/`⌘R`/`⌘⌥I`/`⌘⇥`/`⌘C`/`⌘V`/`⌘Z`/`⌘S`/方向键 + 可视化自定义 2–4 键命名编辑器与持久化）；
  4. 落地软键盘弹出防遮挡算法：实时跟踪 `viewInsets.bottom` 与远程光标坐标，自动平滑上移画布使光标居中于可视区，收起键盘后平滑归位。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_input_prompt_test.dart` 覆盖手势状态机、外接键鼠模式切换、自定义组合键 JSON 序列化/校验、Prompt 发送/失败提示、软键盘居中偏移计算及专家审查回归用例（`P1-1`/`P1-2`/`P2-1`）；
  - [x] `flutter analyze --no-pub` 0 issues，全量 `flutter test --no-pub`（`+713 ~2`）全绿，`scripts/build-ios-dev.sh --release --skip-cargo` 编译通过（`Runner.app 72.5MB`），已闭合五轮专家审查全部 8 项（第 1 轮 `P1-1`/`P1-2`/`P2-1` + 第 2 轮 `P2-1` + 第 3 轮 `P2-1` + 第 4 轮 `P2-1` + 第 5 轮 `P2-1`/`P2-2`）。

---

### Task `IOS-7` · 移动开发提效三件套：一键端口转发应用内 Safari 测 H5 + 双向文件传输 + 移动辅助终端（Wave 4 · P1）

- **前置依赖**：`IOS-2`, `IOS-5` ｜ **负责角色**：`VibeRemote Senior Client Engineer + Senior Core Engineer`
- **文件边界**：`flutter/ios/Runner/VibeIosSafariPresenter.swift`（新）、`flutter/ios/Runner/AppDelegate.swift`、`flutter/lib/mobile/pages/{file_manager_page.dart,terminal_page.dart,vibe_ios_port_forward_sheet.dart}`、`flutter/lib/common/vibe_port_forward_controller.dart`、`flutter/test/vibe_ios_devtools_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/common/vibe_port_forward_controller.dart`、`flutter/lib/desktop/widgets/vibe_port_forward_popover.dart`
  - `flutter/lib/mobile/pages/{file_manager_page.dart,terminal_page.dart}`、`flutter/lib/desktop/widgets/vibe_file_transfer_view.dart`
- **核心交付清单**：
  1. **一键端口转发 + 应用内 `SFSafariViewController` 测 H5**：复用 `VibePortForwardController`（独立隔离 `SessionID` 绝不干扰主远控会话），支持 `3000 Next.js` / `5173 Vite` / `8080 Local API` 与自定义规则；Swift 侧严格校验仅放行 `http://127.0.0.1:<port>` 与 `https://` 白名单并拉起应用内 `SFSafariViewController`（保持 App 前台活跃、防止后台挂起隧道与 HMR）；
  2. **`VibeGlass` 移动端双向文件传输**：按 Figma `P05` 重构 `file_manager_page.dart`（iOS 分支），支持本机/远端分段切换、面包屑导航、对接 iOS Files 与相册上传、下载至本机并呼出系统分享/保存、底部可折叠断点续传队列；
  3. **移动辅助终端**：按 Figma `P05` 升级 `terminal_page.dart`（iOS 分支），接入暗色 `VibeGlass` 外观、顶部 OSC52 悬浮通知条与键盘上方开发扩展快捷键条（`Esc`/`Tab`/`Ctrl`/`⌘`/`|`/`~`/方向键）。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_devtools_test.dart` 覆盖端口转发白名单 URL 校验、iOS 文件/终端 UI 与双语零溢出（含专家审查 `P1-1`/`P1-2`/`P2-1` 回归测试）；
  - [x] `flutter analyze --no-pub` 0 issues，全量 `flutter test --no-pub`（`+724 ~2`）全绿，`scripts/build-ios-dev.sh --release --skip-cargo` 通过（`Runner.app 72.7MB`）。

---

### Task `IOS-8` · iOS 系统级画中画（PiP）悬浮盯 AI 构建进度（Wave 4 · P1 · 独立攻坚）

- **前置依赖**：`IOS-4`, `IOS-5` ｜ **负责角色**：`VibeRemote Senior Client Engineer + Senior Core Engineer（iOS Native）` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`flutter/ios/Runner/{VibeIosPipController.swift,VibeIosMetalCanvas.swift,AppDelegate.swift,Info.plist}`、`flutter/lib/mobile/pages/vibe_ios_remote_page.dart`、`flutter/test/vibe_ios_pip_state_test.dart`（新）
- **动手前必读源码**：
  - `flutter/ios/Runner/{VibeIosMetalCanvas.swift,AppDelegate.swift,Info.plist}`
  - `docs/viberemote/ios/spec.md` §3.1 & §4.2
- **核心交付清单**：
  1. 落地原生 `VibeIosPipController.swift`：基于 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController.ContentSource`，直接承接 `IOS-4` 硬件解码产出的 `CVPixelBuffer`（封装 `CMSampleBuffer` 零 CPU 拷贝旁路喂帧，软件回退态按需封装兼容），支持一键手动进入与系统「自动切入画中画」开关；
  2. 落地后台保活与防崩溃护栏：按 Apple PiP 规范配置 `AVAudioSession`（`.playback` + `.mixWithOthers` 且仅在远控会话需要 PiP 时按需激活，退出会话即恢复 `.ambient`）与 `UIBackgroundModes = [audio]`；切入后台 PiP 期间自动暂停 Flutter 前台帧绘制（严禁后台提交 Metal/Impeller 渲染命令防 iOS `0xdead10cc` / GPU 终止），切回前台点击 PiP 还原按钮立即无缝切回全屏远控并清理状态；
  3. Dart 侧接入 `vibeIosStartPip` / `vibeIosStopPip` 与 `pipStateChanged` 事件流，支持在顶栏 `[PiP]` 与控制中心一键触发，并在不支持设备（或权限受限）优雅降级提示。
- **验收标准（DoD）**：
  - [x] 静态核验 `AVSampleBufferDisplayLayer` 线程安全、后台 Metal/Impeller 提交拦截（含 `CursorModel.updateCursorData` 后台延迟门禁）、`deinit`/断连资源 100% 释放与音频会话恢复；
  - [x] 新增 `flutter/test/vibe_ios_pip_state_test.dart`，`flutter analyze --no-pub` 0 issues、全量 `flutter test --no-pub`（`+735 ~2`）全绿、`scripts/build-ios-dev.sh --release --skip-cargo`（`Runner.app 72.8MB`）与 `release-ios-testflight.sh --dry-run`（`0 failure(s)`）通过；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（`APPROVE`，0 P0 / 0 P1 / 0 P2；已闭环第 1 轮 `P1-1`/`P2-1`/`P2-2`）。

---

### Task `IOS-9` · 双静态守卫扩展、全链路真机验收门禁与 TestFlight 首版就绪收口（Wave 5 · P1）

- **前置依赖**：`IOS-6`, `IOS-7`, `IOS-8` ｜ **负责角色**：`CTO + Senior Client Engineer + Senior Core Engineer + Architect` ｜ **必跑跑分层**：`--all` ｜ **🛑 必须经过 `VibeRemote Architect` 独立终审**
- **文件边界**：`flutter/test/{vibe_l10n_guard_test.dart,vibe_legacy_ui_guard_test.dart}`、`docs/viberemote/{roadmap.md,outline.md,ios/spec.md}`
- **核心交付清单**：
  1. 将全部 `flutter/lib/mobile/vibe_*` 与远控浮层文件纳入 `vibe_l10n_guard_test.dart`（0 硬编码中文）与 `vibe_legacy_ui_guard_test.dart`（0 旧版 UI / 0 远控每帧 `BackdropFilter`）永久门禁；
  2. 执行全栈回归验证：iOS Rust 交叉编译 + `scripts/build-ios-dev.sh --release` + `deploy/release-ios-testflight.sh --dry-run --require-signing` + macOS Release 回归构建 + `./scripts/run-anti-regression-bench.sh --all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`（`exit 0`）；
  3. 经 **VibeRemote Architect** 终审通过并产出真机 TestFlight 打卡清单（未经用户明确批准绝不执行 `--apply` 上传 TestFlight）。
- **验收标准（DoD）**：
  - [x] 双静态守卫与全量 `flutter test --no-pub` 全绿（`+735 ~2`，双守卫 7/7、16 项 `flutter analyze` `0 issues`）、`cargo check --target aarch64-apple-ios` & iOS Release（`Runner.app 72.8MB`）& macOS Release（`VibeRemote.app 80.3MB` + `codesign` + Rust `753/753`）全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 核验零代码回归（`L2` 45/45 比特级 `+0.0000` `Mode B -> Mode B` PASS、`L1` `P1`/`P2`/`P3` 11/12 PASS；仅 `P0_LAN vri1_p99_ms = 10.256 ms` 在 `0` 传输代码改动下受宿主机负载 `3.55–9.88` 抖动超出相对 `+15%` 上限 `0.75 ms`，未改基线/阈值，于 `2026-12-28` 获用户显式批准结项）；
  - [x] 公开 Fork 秘密扫描 `0 hits`、`vr_assert_static_isolation deploy` `[OK]`、`deploy/release-ios-testflight.sh --dry-run` `0 failure(s)`（`--require-signing` 仅待首次 TestFlight 上传前由用户按 `ios/spec.md` §5.3 `T0` 自建本机 `0600` gitignored `flutter/ios/Flutter/LocalSigning.xcconfig`，获用户批准结项）；
  - [x] 通过 **VibeRemote Architect** 独立终审（代码与安全维度 **`APPROVE`，0 P0 / 0 P1 / 0 P2**）。

---

## 2B. 当前主力专项 · `Phase 2B · iOS / iPadOS 远控体验全面重构（Darkroom & UU-Aligned V2.0）`（`IOS-10` → `IOS-14`）

> **关联规格**：[ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md)（V2.0 单一真相源，含第一性原理诊断、主机分辨率零改动铁律、暗房令牌、双模式键盘算法与 Figma `P08`–`P12` 规划）· [ios/spec.md](./ios/spec.md) · [ios/ui-ux-spec.md](./ios/ui-ux-spec.md)

### 2B.1 锁定跨层契约（Just-In-Time Contract · 0 Rust / 0 FRB / 0 Deploy 改动）

1. **零底层侵入边界**：
   - **0 改动 `src/`、`libs/base/`、`libs/hbb_common/`、`deploy/`，0 新增 FRB 导出**；100% 复用既有 `sessionInputString`（macOS `enigo::key_sequence` → `CGEventKeyboardSetUnicodeString` 原生直输中文/Unicode 光标）、`sessionInputKey`（`KEY_MAP` 完整覆盖 `VK_*` 与 `Control`/`Shift`/`Option`/`⌘`）、`IOS-4` 原生 `CAMetalLayer` 零拷贝挖洞、`IOS-7` 开发三件套与 `IOS-8` 系统级 PiP；
   - **新增纯 Flutter 本地偏好键**（统一走 `bind.getLocalFlutterOption` / `bind.setLocalFlutterOption`）：
     - `vibe-ios-show-mouse-buttons`（默认 `"Y"`）
     - `vibe-ios-pointer-sensitivity`（默认 `"1.0"`，`0.5`–`2.0`）
     - `vibe-ios-keyboard-tab`（默认 `"ime"`，可选 `"ime" | "virtual"`）
     - `vibe-ios-natural-scroll`（默认 `"Y"`）
     - `vibe-ios-show-signal-badge`（默认 `"Y"`）
     - `vibe-ios-shortcut-strip-in-kb`（默认 `"Y"`，键盘坞内置 `38pt` 快捷按钮条）
     - `vibe-ios-shortcut-strip-pinned`（默认 `"N"`，主视口 `📌` 钉选 `40pt` 快捷按钮条）。
2. **P0 主机分辨率铁律**：
   - iOS 远控建连、重连、旋屏、切屏路径**严禁自动调用 `bind.sessionChangeResolution`**；彻底移除 `_tryAutoMatchMobileHiDpi()` 自动调用并忽略存量本机遗留的 `vibe-ios-auto-hidpi = "Y"`；仅在「操作 → 屏幕 → 高级」保留用户显式手动调整入口。
3. **纯暗房 + 性能 + 双语门禁**：
   - 远控会话全浮层强制锁定暗房深色（`#000000` 画布 / `#0A0B0E` 底栏 / `#1C1E24` 面板 / `#4F7CFF` 激活态），不随系统浅色变白；0 每帧 `BackdropFilter`、100% `VibeL10n` 双语、全热区 `>= 44×44pt`。

---

### Task `IOS-10` · Figma 先行：iOS 远控暗房极简全套画板（`P08`–`P12`）与视觉签字（Wave 0 · P0 · UI 硬前置）

- **前置依赖**：`IOS-9` ｜ **负责角色**：`CTO + VibeRemote Senior Client Engineer` ｜ **架构门禁**：用户视觉签字后解锁 `IOS-11`–`IOS-13`
- **文件边界**：仅 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 页面 `iOS & iPadOS · VibeGlass UI/UX`（`107:1473`）新增 `Section I-03 · iOS Remote UX V2 (Darkroom & UU-Aligned)` + 回填 [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) 与 [ios/ui-ux-spec.md](./ios/ui-ux-spec.md) 节点索引（0 生产代码改动）
- **动手前必读文档**：
  - [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md)（§2–§5 暗房令牌、组件尺寸与 `P08`–`P12` 规划）
  - [ios/ui-ux-spec.md](./ios/ui-ux-spec.md)（既有 `107:1473` 页面与 `Section I-01/I-02` 排布坐标）
- **核心交付清单**：
  1. 在 Figma `WGLm5izQ0rOEUII8ELFRd2` 页面 `107:1473` 的 `Section I-02` 下方新建 **`Section I-03 · iOS Remote UX V2 (Darkroom & UU-Aligned)`**；
  2. 100% 落地 5 组高保真暗房画板（严格对齐 UU 远程清爽布局 + VibeRemote Apple-only 调性，零 Windows 游戏死键）：
     - **`P08`**：iPhone `393×852` 暗房远控主视口双态对照（默认相对光标 + 悬浮鼠标左右中键 & 滚轮条 vs 隐藏浮键/直触态；纯黑画布、左上角 4 格信号徽章、底部 4 槽位固定栏）；
     - **`P09`**：统一「操作」Bottom Sheet 三联展板（上半段快捷瓷砖 + 触控/浮键区；下半段 6 大分组列表；`屏幕` 二级页含「遵循电脑原生分辨率」+ `画质` 概览；上半屏 Mac 画面可见、底栏 4 键置底常驻）；
     - **`P10`**：统一键盘坞 Tab 1 `输入法`（搜狗/系统输入法直连光标上屏无本地文本框 + 软键盘防遮挡标注 + 点击信号徽章展开链路诊断抽屉）；
     - **`P11`**：统一键盘坞 Tab 2 `电脑键盘` 双页对照（Page 1 编程双标符号+数字+QWERTY；Page 2 Mac `F1–F12`/IDE 键/倒 T 方向键 + `组合键模式` 蓝高亮态）；
     - **`P12`**：iPhone 横屏 `852×393` 紧凑底栏 + 右抽屉 & iPadOS `1194×834` + Magic Keyboard 暗房态；
  3. 逐张执行 Figma `get_screenshot` 视觉自检（0 裁切/重叠/白底刺眼/灵动岛遮挡/敏感信息），回填全部 `node-id` 至 Spec 并交付用户视觉签字。
- **验收标准（DoD）**：
  - [x] `P08`–`P13` 全部画板（共 16 个屏态）已落地 Figma `Section I-03`（`120:1981`）并完成截图走查、细节抛光与全节点几何越界/碰撞审计（`16/16` `0 issues`）；
  - [x] [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) §5 与 [ios/ui-ux-spec.md](./ios/ui-ux-spec.md) §4 已回填全部 `node-id` 与直达链接；
  - [x] 0 真实 IP/域名/手机号/凭据（已核验清零），已于 `2026-12-28` 获用户视觉签字通过，正式解锁 `IOS-11` 与 `IOS-12`。

---

### Task `IOS-11` · P0 主机分辨率零改动修复 + 暗房极简主视口壳层 + 4 槽位底栏 + 悬浮鼠标键/滚轮条（Wave 1 · P0）

- **前置依赖**：`IOS-10` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/common/vibe_display_utils.dart`、`flutter/lib/consts.dart`、`flutter/lib/common/vibe_l10n/vibe_strings_ios.dart`、`flutter/lib/mobile/pages/vibe_ios_remote_page.dart`、`flutter/lib/mobile/widgets/{vibe_ios_signal_badge.dart,vibe_ios_bottom_action_bar.dart,vibe_ios_floating_mouse_overlay.dart,vibe_ios_touch_controller.dart}`（前 3 个新）、`flutter/test/vibe_ios_remote_v2_shell_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/mobile/pages/vibe_ios_remote_page.dart`（`_tryAutoMatchMobileHiDpi`、Metal 挖洞同步、`VibeIosCanvasSafeAreaFrame`、手势与焦点的完整生命周期）
  - `flutter/lib/common/vibe_display_utils.dart`（`VibeIosAutoHiDpiPreference`、`VibeIosAutoHiDpiMatcher`）
  - `flutter/lib/mobile/widgets/vibe_ios_touch_controller.dart`（相对光标与平滑像素滚轮累加器）
- **核心交付清单**：
  1. **P0 彻底停止自动改 Mac 分辨率**：删除 `vibe_ios_remote_page.dart` 中 `_tryAutoMatchMobileHiDpi()` 的全部建连/监听触发；将 `VibeIosAutoHiDpiPreference` 设为废弃/默认 `false` 并对存量 `"Y"` 不再自动触发 `sessionChangeResolution`，新增断言单测确保建连/重连/旋屏 0 次调用 `sessionChangeResolution`；
  2. **暗房极简主视口壳层（`P08`/`P12`）**：画布底色与安全区边框强制 `#000000`（保留 `IOS-4` Metal 透明挖洞与 `IOS-8` 后台暂停绘制 100% 兼容）；移除远控顶栏（`VibeIosTopBar`）、紫色悬浮球（`VibeIosFloatingOrb`）与底部强制白 Prompt 框（`VibeIosPromptBar`）；
  3. **左上角极简 4 格信号徽章（`VibeIosSignalBadge`）**：安全区避让、按 P2P/Relay & RTT 着色（翡翠/琥珀/珊瑚红）、`44×44pt` 热区，点击展开 `VibeIosDiagnosticsSheet`（含暗房主题适配）；
  4. **底部固定 4 槽位暗栏（`VibeIosBottomActionBar`）**：`展开所有窗口`（`Ctrl+↑`）、`显示桌面`（`⌘+F3`）、`键盘`（预留回调给 `IOS-12`）、`操作`（预留回调给 `IOS-13`），支持竖屏 `54pt`、横屏 `42pt` 紧凑可折与 iPadOS 浮岛形态；
  5. **可开关悬浮鼠标按键与滚轮条（`VibeIosFloatingMouseOverlay`）**：相对光标态且开关开启时显示下方居中左右键（左键支持多指按住拖拽 + 必发 `mouseup` 防卡键）与右缘中键 + 连续像素滚轮滑条（支持自然/传统滚轮偏好），外接鼠标/键盘坞/操作面板打开时自动隐藏，指针灵敏度偏好接通 `VibeIosTouchGestureRegion`。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_remote_v2_shell_test.dart`：断言建连/首帧/PeerInfo 刷新 **0 次**触发 `sessionChangeResolution`、暗房主题不受浅色系统影响、4 槽位热键分发正确、悬浮左键按住/取消防卡键与多指不冲突、滚轮条与信号徽章状态正确；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings，全量 `flutter test --no-pub` 全绿（`+752 ~2`，含双静态守卫，0 `BackdropFilter`、100% `VibeL10n`，已闭环专家审查 `P1-1`/`P1-2`/`P2-1`）。

---

### Task `IOS-12` · 统一双模式键盘坞：`输入法` 直连光标引擎 + `电脑键盘` 2 页 Mac 虚拟键盘 + 可配置快捷按钮体系（Wave 1 · P0）

- **前置依赖**：`IOS-10`（可与 `IOS-11` 并行研发，并在 `vibe_ios_remote_page.dart` 汇合接线）｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/mobile/widgets/{vibe_ios_direct_ime_controller.dart,vibe_ios_virtual_mac_keyboard.dart,vibe_ios_keyboard_dock.dart,vibe_ios_quick_shortcut_strip.dart,vibe_ios_combo_editor_sheet.dart}`（前 4 个新，第 5 个升级）、`flutter/lib/mobile/pages/vibe_ios_remote_page.dart`、`flutter/lib/common/vibe_l10n/vibe_strings_ios.dart`、`flutter/test/vibe_ios_keyboard_v2_test.dart`（新）
- **动手前必读源码**：
  - [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md)（§3.2 严格 `composing` 门控算法、16 字符哨兵与 2 页 Mac 虚拟键盘键位映射；§3.4 可配置快捷按钮模型、连按与短语引擎）
  - `flutter/lib/mobile/widgets/vibe_ios_combo_editor_sheet.dart`（向后兼容升级 `vibe-ios-custom-combos-json`）
  - `flutter/lib/mobile/pages/vibe_ios_remote_page.dart`（`_onSoftKeyboardChanged`、`_applySoftKeyboardOcclusion`、焦点管理）
  - `src/client.rs`（`KEY_MAP` 只读核对）与 `src/server/input_service.rs`（`process_chr`/`process_seq` 只读核对）
- **核心交付清单**：
  1. **直连光标系统输入法引擎（`VibeIosDirectImeController`）**：纯可测状态机 + 零占地隐藏输入宿主，落地 16 字符哨兵缓冲区（低水位静默补位实现无限退格）、严格 `composing` 未上屏前缀门控（搜狗九宫格/全键/苹果拼音选词阶段 0 误发，上屏原子发 `sessionInputString`）、换行拆 `VK_RETURN`、空格发 `VK_SPACE`、连续退格精准发 `VK_BACK`；点击画布移动光标时不意外收起已打开的输入法；
  2. **2 页滑动暗黑 Mac 虚拟键盘（`VibeIosVirtualMacKeyboard`）**：顶部常驻 `[ ] 组合键模式` + `Control`/`Shift`/`Option`/`⌘`（单次轻锁自动释 vs 连续组合锁，关闭/切 Tab/退后台/断连 100% 强制清空防卡键）；Page 1 双标编程符号（Shift 动态切换并高亮上标）+ 数字 + QWERTY + `⌫`（长按连发）+ `Space` + `Enter`；Page 2 Mac 5×6 网格（`Esc`/`Tab`/`~`/`⌘L`/`⌘K`/`⌘S`/`F1–F12`/`⌘Tab`/`Home`/`PgUp`/`Del`/`End`/`PgDn`/`Caps`/`⌘Space`/倒 T 方向键长按连发）+ 底部 `• •` 页码指示点；横屏自动压缩高度不遮挡主画面；
  3. **可配置快捷按钮体系（`VibeIosQuickShortcutStrip` + 升级 `vibe_ios_combo_editor_sheet.dart` · `P13`）**：
     - 升级 `VibeIosQuickAction` 模型（100% 兼容旧 JSON）：支持 **`combo`（`0–3` 修饰键 + 主键 + `repeatCount: 1..10` 连按，如 `复制 ⌘C` / `粘贴 ⌘V` / `换行 ⇧↵` / `--- 3× -`）** 与 **`snippet`（`1–64` 字符文本/符号短语 + 后缀 `无|↵|⇧↵`，如 ```` ``` ```` + `⇧↵`）**，内置 8 枚开箱即用预设与常用模板库；
     - 落地 `38pt` 键盘坞内置快捷条（`Focus(canRequestFocus: false)` 确保在搜狗输入法打开时点击不收起键盘）+ 主视口 `📌` 钉选停靠态（`40pt` 位于 4 槽位底栏上方，浮键自动上移 `42pt` 零重叠）；
     - 落地暗房「快捷按钮管理（拖拽排序 + 模板库一键添加 + 恢复默认）」与「新建/编辑（实时预览 + 组合键/连按步进器 + 短语后缀 + 测试发送）」Sheet；
  4. **统一键盘坞容器（`VibeIosKeyboardDock`）**：44pt 暗色头栏（`输入法` | `电脑键盘` | `×`）+ 38pt 快捷按钮条，记忆上次 Tab（`vibe-ios-keyboard-tab`），与 `computeVibeIosSoftKeyboardCanvasShift` 防遮挡上移及关闭归位无缝联动。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_keyboard_v2_test.dart`（16 项）：完整模拟搜狗九宫格 `composing` 多步选词上屏（0 拼音泄漏）、连续 30 次退格不撞墙、中英混排与多行 `\n`/`\t`/`' '` 拆分、Page 1 Shift 双标符号、单次组合键自动释锁 vs 组合键模式多键连按、关闭清锁与长按连发、`PageView` 多键位横滑零误触（`P1-1`）、**快捷按钮 `combo` 连按（如 `3× -` / `⇧↵` / `⌘C`/`⌘V`）、`snippet`+后缀、旧 JSON 向后兼容、不抢搜狗焦点、钉选上移布局与 12 字名称窄屏零溢出（`P2-1`）**、393×852 / 852×393 / 1194×834 中英零溢出；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings，全量 `flutter test --no-pub` 全绿（`+768 ~2`，含双静态守卫，0 `BackdropFilter`、100% `VibeL10n`，已闭环专家审查 `P1-1`/`P2-1`）。

---

### Task `IOS-13` · 统一暗色「操作」Bottom Sheet、6 大分组二级页与横屏/iPadOS 适配（Wave 2 · P0）

- **前置依赖**：`IOS-11`, `IOS-12` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/mobile/widgets/vibe_ios_action_sheet.dart`（新，含 6 个内部子页构建器）、`flutter/lib/mobile/widgets/{vibe_ios_diagnostics_sheet.dart,vibe_ios_combo_editor_sheet.dart,vibe_ios_prompt_bar.dart}`（暗房样式与按需「工具」抽屉接入）、`flutter/lib/mobile/pages/vibe_ios_remote_page.dart`、`flutter/lib/common/vibe_l10n/vibe_strings_ios.dart`、`flutter/test/vibe_ios_action_sheet_v2_test.dart`（新）
- **动手前必读源码**：
  - [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md)（§3.3 统一「操作」Sheet 与 6 大分组完整映射）
  - `flutter/lib/mobile/widgets/vibe_ios_control_center_sheet.dart`（逐项核对既有 5 组能力，确保 0 能力遗漏）
  - `flutter/lib/mobile/pages/vibe_ios_remote_page.dart`（画质/Metal/CAS/PiP/虚拟屏/剪贴板/隐私屏/端口转发/文件/终端全部现有 handler）
- **核心交付清单**：
  1. 1:1 还原 Figma `P09` & `P12` 落地 `VibeIosActionSheet`（竖屏占高约 56%、底栏 4 键置底常驻、上半屏持续露出 Mac 画面；横屏与 iPad 为右侧 `360pt` 暗房抽屉）；
  2. 完整实现主面板 3 段结构：顶部条件状态提示条（隐私/外设）+ 横向方圆快捷瓷砖（`退出远控`/`旋转屏幕`/`声音`/`仅观看`/`小窗`/`虚拟屏`）+ 「操作」直出区（`屏幕触控|鼠标指针` 分段、`显示鼠标按键` 开关、`指针灵敏度` 滑块，0 游戏废项）+ 6 大分组圆角卡（带实时状态摘要与 `>`）；
  3. 完整实现 Sheet 内平滑切换的 6 大分组二级页（`< 返回` 头栏）：`画质`（全套预设/码率/FPS/Retina/Metal P3 & CAS/流量）、`屏幕`（主机原生分辨率只读声明 + 多屏 + Mac 虚拟屏 + 本地缩放 + 折叠手动分辨率）、`外设`（双向剪贴板 & 立即粘贴 + 外接键鼠状态 + 滚轮方向）、`安全`（隐私屏 + 断开锁屏 + 立即锁屏）、`工具`（端口转发 Safari / 文件传输 / 辅助终端 / 按需打开长 Prompt 语音抽屉与自定义快捷键宏）、`更多`（链路诊断 / 自动 PiP / 信号徽章开关 / 手势速查）；
  4. 暗房视觉统一 `VibeIosDiagnosticsSheet`、`VibeIosReconnectCapsule` 与虚拟屏管理卡，确保远控全链路零浅色割裂。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_ios_action_sheet_v2_test.dart`（15 项）：覆盖独立暗房主题隔离、主面板与全部 6 个二级页导航、零游戏按键映射、快捷瓷砖状态联动、「屏幕」默认只读主机原生分辨率与折叠高级项、`VibeIosLongPromptSheet` 按需直输/剪贴板发送及竖屏（`393×852` + `336pt` 键盘）/横屏（`852×393` + `210pt` 键盘）软键盘防遮挡抬升（`P1-1` 闭环），以及 `393×852` / `852×393` / `1194×834` 中英双语零溢出与 `>= 44×44pt` 热区；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings（0 issues），全量 `flutter test --no-pub` 全绿（`+784 ~2`，含双静态守卫，0 `BackdropFilter`、100% `VibeL10n`）。

---

### Task `IOS-14` · 死代码清理、双静态守卫回归、iOS Release 验包与 Architect 复审收口（Wave 3 · P1）

- **前置依赖**：`IOS-13` ｜ **负责角色**：`CTO + VibeRemote Senior Client Engineer + Architect` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`flutter/lib/mobile/widgets/{vibe_ios_top_bar.dart,vibe_ios_control_center_sheet.dart}`（按引用情况精简或清理死代码）、`flutter/test/{vibe_l10n_guard_test.dart,vibe_legacy_ui_guard_test.dart,vibe_ios_remote_ui_test.dart,vibe_ios_input_prompt_test.dart}`、`docs/viberemote/{outline.md,roadmap.md,ios/remote-ux-v2-spec.md}`
- **核心交付清单**：
  1. 清理不再被远控主视口引用的旧白底顶栏/旧悬浮球/旧 5 组长控制中心死代码与冗余词条（保留被「工具」抽屉复用的 `VibeIosComboEditorSheet` 与按需 Prompt 组件），保持 `flutter/lib/mobile/` 极简清晰；
  2. 将全部新增 `vibe_ios_*` 远控组件纳入 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`（含零每帧 `BackdropFilter` 与零 `VibeGlassCard` 默认模糊守卫）；
  3. 执行全量校验：`flutter analyze --no-pub`、`flutter test --no-pub`、`./scripts/build-ios-dev.sh --device --release --skip-cargo`（验证产出 `Runner.app` 完整无错）与 `./deploy/release-ios-testflight.sh --dry-run`（`0 failure(s)`），核验 `git submodule status` 洁净、`src/`/`deploy/` 0 意外改动与公开 Fork 0 敏感信息；
  4. 通过 **VibeRemote Architect** 1+1 独立复审，更新 `outline.md` & `roadmap.md` 状态并交付真机 TestFlight 回归打卡单（未经用户明确要求不执行 `--apply` 上传）。
- **验收标准（DoD）**：
  - [x] 全量 `flutter analyze --no-pub` 涉改及全部 64 项 VibeRemote 文件 0 errors / 0 warnings（0 issues），全量 `flutter test --no-pub`（`+775 ~2`，含双静态守卫）100% 通过；
  - [x] `./scripts/build-ios-dev.sh --device --release --skip-cargo`（产出 `Runner.app 73.1MB`，`0 failure(s), 0 warning(s)`）与 `./deploy/release-ios-testflight.sh --dry-run`（`0 failure(s), 0 warning(s)`）全绿，macOS 端单测零回归；
  - [x] 通过 **VibeRemote Architect** 独立复审（`APPROVE`，原 0 P0 / 0 P1 / 1 P2 已顺手清零 `P2-1` 不可达 `VibeIosVirtualDisplaySheet` → 最终 0 P0 / 0 P1 / 0 P2）。

---

## 3. 后续按需可选任务卡片

### Task `E0b` · 独立海外高带宽按量备选中继（按需可选 · P2）

- **前置依赖**：`C7` ｜ **负责角色**：`Senior Core Engineer` ｜ **Architect 必审** ｜ **参考规格**：[infra/backup-relay-guide.md](./infra/backup-relay-guide.md) · [infra/aliyun-resource-spec.md](./infra/aliyun-resource-spec.md)
- **核心交付**：仅在独立新节点（东京/香港按量 50–200 Mbps，**绝不触碰杭州既有共享 ECS 及 `YangLao`/`SunnyNest (CIT)`**）部署无状态 `hbbr`（复用主公钥 `-k <PUBKEY>`，仅放行 `21117/tcp`），双端配置 `vibe-backup-relay-server` 验通解除 3 Mbps / `1×` 降采硬锁。

---

## 4. 已完成历史专项归档索引（`Phase 1I` → `Phase 1O`）

> 以下历史专项已全部编码交付并通过验收，完整交付明细与测试留证归档于 [roadmap.md](./roadmap.md) 对应 Phase 表格及各专项 Spec，此处仅保留单行归档索引以保持本文档轻量可读。

| Phase | 任务范围 | 状态 | 专项规格（Spec） | 验收留证 |
| :--- | :--- | :--- | :--- | :--- |
| **Phase 1I** | `S1`–`S5`（端到端低延迟、`VRI1`/`VRF1`、VideoToolbox 零拷贝） | `[x]` | [low-latency-spec.md](./low-latency-spec.md) | [roadmap.md](./roadmap.md) Phase 1I |
| **Phase 1J** | `C1`–`C7`（macOS 原生操控、快捷键、隐私屏、虚拟扩展屏） | `[x]` | [client-excellence-spec.md](./client-excellence-spec.md) | [roadmap.md](./roadmap.md) Phase 1J |
| **Phase 1K** | `E0a`/`E4`/`E1`/`E2a-1`–`E2a-4`/`E3`（3 层防劣化基线、`VRV1`、原生 `CAMetalLayer` Display P3、`120fps ProMotion`）+ `E2b-0`（NO-GO 实证探针） | `[x]` | [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) | [roadmap.md](./roadmap.md) Phase 1K |
| **Phase 1L** | `K1`–`K6`（跨 Mac 键鼠共享 Input Share / 软件 KVM，`K0` 待视觉签字） | `[~]` | [input-share/spec.md](./input-share/spec.md) · [input-share/ui-ux-spec.md](./input-share/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1L |
| **Phase 1M** | `D0`–`D5`（跨 Mac 联动作息 Desk Sync） | `[x]` | [desk-sync/spec.md](./desk-sync/spec.md) · [desk-sync/ui-ux-spec.md](./desk-sync/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1M |
| **Phase 1N** | `T0`–`T5`（Tailscale 既有打洞复用与零服务端直连） | `[x]` | [tailscale-reuse/spec.md](./tailscale-reuse/spec.md) · [tailscale-reuse/ui-ux-spec.md](./tailscale-reuse/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1N |
| **Phase 1O** | `V1`（站长专属免登录通行码与一键直通链接） | `[x]` | [vip-pass/spec.md](./vip-pass/spec.md) | [roadmap.md](./roadmap.md) Phase 1O |
