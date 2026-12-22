# VibeRemote · 统一专项执行大纲（Single Outline SSOT）

> **文档定位**：本文件是 VibeRemote 全项目**唯一一份任务执行大纲（Outline）**，与 [roadmap.md](./roadmap.md)（任务状态 SSOT）配套使用。**无论后续新增任何需求或 Phase，一律直接追加到本文档**，不再拆分多个 `*-outline.md`。
>
> **统一触发方式（永远只用同一对 Prompt）**：
> - 领取并实施任务：调用 [claim-task.prompt.md](../../.github/prompts/claim-task.prompt.md)（传入任意任务编号如 `E2a-1`、`E2a-1+E2a-2`、`E3`，留空自动领取下一个 `[ ]` 待办任务）；
> - 独立只读深度审查：调用 [review-task.prompt.md](../../.github/prompts/review-task.prompt.md)（传入任务编号，或留空自动审查当前工作区 diff）。
>
> **权威关联**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) · [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [../../AGENTS.md](../../AGENTS.md)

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
| **`E2a-1`** | Phase 1K · `E2` | `MacVtDecoder` 双像素格式（`420v` NV12 / `32BGRA`）+ 本地配置键 + 硬件实证单测 | Wave 1 · P0 | `E0a` | Senior Core Engineer | `--l2` | **是** | `[x] DONE` |
| **`E2a-2`** | Phase 1K · `E2` | macOS 子窗原生 `CAMetalLayer` 双层宿主视图 + Metal NV12→Display P3 / Bicubic / 轻度 CAS 管线 | Wave 1 · P0（可与 `E2a-1` 并行） | `E0a` | Senior Client Engineer（macOS Native） | — | **是** | `[x] DONE` |
| **`E2a-3`** | Phase 1K · `E2` | Flutter 远控窗口透明挖洞、视口几何同步、多 Tab / 滚动 / 缩放与无缝回退接入 | Wave 2 · P0 | `E2a-1`, `E2a-2` | Senior Client Engineer | — | 否（按需） | `[x] DONE` |
| **`E2a-4`** | Phase 1K · `E2` | 悬浮球控制中心逃生开关 & CAS 滑块、诊断渲染管线显示与 `L2`/`L3` 防劣化收口 | Wave 3 · P0 | `E2a-3` | Senior Core + Client Engineer | `--l2` + `L3` | 否（按需） | `[x] DONE` |
| **`E3`** | Phase 1K | 被控端采集/发送解耦 + 受控 `120 fps` ProMotion 档位（仅限 `<= 2560×1600` HEVC 直连） | 后续 · P1 | `E0a`, `E2a-4` | Senior Core + Client Engineer | `--all` + `L3` | **是** | `[x] DONE` |
| **`E2b-0`** | Phase 1K · `E2` | 【独立前置 PoC · 不阻塞 `E2a`/`E3`】静止真 `4:4:4` 采集/编码/闪烁实证探针（Go/No-Go） | 可选 · P2 | `E2a-4` | Senior Core Engineer | — | 否 | `[x] DONE (NO-GO)` |
| **`E0b`** | Phase 1K | 【按需可选 · 不阻塞 `E1–E3`】独立海外高带宽按量备选中继（东京/香港无状态 `hbbr`） | 可选 · P2 | `C7` | Senior Core Engineer | — | **是** | `[ ] READY (可选)` |
| **`K0`** | Phase 1L | 跨 Mac 键鼠共享 Figma 画板视觉签字收尾（`K1`–`K6` 已全部交付） | 收尾确认 | 无 | CTO + 用户签字 | — | 否 | `[~] IN_PROGRESS` |

---

## 2. 当前主力专项 · `Phase 1K · E2`（macOS 原生 `CAMetalLayer` 直出画布 + `E2b-0` PoC）

> **关联规格**：[uu-gap-diagnosis-and-roadmap.md §4 (`E2`)](./uu-gap-diagnosis-and-roadmap.md)（V2.2）· [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md)

### 2.1 锁定跨层契约（Just-In-Time Contract · 实施前已冻结）

1. **本地配置键（`libs/base/src/config/keys.rs`，仅客户端本地生效、零改协议）**：
   - `OPTION_VIBE_NATIVE_METAL_CANVAS = "vibe-native-metal-canvas"`（默认 `"Y"`；置 `"N"` 时 100% 回退既有 `FlutterTexture (32BGRA)`，原生 `CAMetalLayer` 保持隐藏零开销）；
   - `OPTION_VIBE_METAL_CAS_STRENGTH = "vibe-metal-cas-strength"`（默认 `"0"`，范围 `0..=50` 映射 `0.00..=0.50`，`1:1` 物理像素或 `0` 时完全旁路）；
   - `OPTION_VIBE_METAL_SCALING_FILTER = "vibe-metal-scaling-filter"`（默认 `"bicubic"`，可选 `"bicubic"` | `"bilinear"`；`1:1` 物理像素始终点采样直出）。
2. **解码器双格式与零拷贝 C ABI（复用既有 `handleId` 通道，零新增 FRB）**：
   - `MacVtDecoder` 支持 `kMacVtPixelFormatBgra32 = 0`（**默认**，保障 `FlutterTexture` 回退、`macos_vt_tests.rs` 与 `bench_l2_codec.rs` 锁定基线零回归）与 `kMacVtPixelFormatNv12_420v = 1`（原生 Metal 激活时启用，消除 `~1.7 ms` 硬件 `32BGRA` 转换）；
   - 新增独立 C ABI `MacVtDecoderCreateWithFormat(codec_id, pixel_format)` 与 `MacVtDecoderSetOutputFormat(handle, pixel_format) -> bool`（切换时 `invalidate_session()` 并置 `awaiting_keyframe = true`，触发既有原地 IDR 恢复）；保留 `MacVtDecoderCreate(codec_id)` 等价 `Bgra32`；
   - Rust 侧继续经 `on_texture` → `vibe_macos_zerocopy_texture_set_frame(handle_id, texture)` 调用 Swift `@_cdecl("VibeMacZeroCopyTextureSetFrame")`，由 Swift 按 `handleId` 路由至原生 Metal Canvas 或原有 `FlutterTexture`；
   - Metal Fragment Shader 同时兼容 `420v`/`420f`（双平面 `r8Unorm` Y + `rg8Unorm` UV）与 `32BGRA`（单平面 `bgra8Unorm`），按 `CVPixelBufferGetPixelFormatType(buf)` 动态分发，确保格式切换瞬态 1–2 帧不黑屏。
3. **`MethodChannel('viberemote/host')` 契约（macOS 远控子窗专属）**：
   - `vibeCreateMetalCanvas({}) -> { "outputPtr": int64 } | null`（在当前 `NSWindow` 下层按需挂载 `VibeMetalCanvasHostView` 并注册 `willCloseNotification` 自动销毁）；
   - `vibeUpdateMetalCanvasLayout({ outputPtr, visible, x, y, width, height, viewportWidth, viewportHeight, contentOffsetX, contentOffsetY, contentWidth, contentHeight, physicalScale }) -> bool`（原生层处理 AppKit 左下角 `Y` 轴翻转与 `contentsScale`）；
   - `vibeSetMetalCanvasShaderOptions({ outputPtr, filter, casStrength }) -> bool`；
   - `vibeDestroyMetalCanvas({ outputPtr }) -> bool`（窗口内无活跃画布时恢复 `FlutterViewController` 实色背景）。
4. **强制自动回退边界（KISS 范围护栏）**：
   - 原生 `CAMetalLayer` **仅在全部 5 条满足时激活**：① macOS 桌面远控窗口；② `vibe-native-metal-canvas != "N"`；③ 单屏模式（`curDisplay != kAllDisplayValue`）；④ 硬件零拷贝态（`RenderType::Texture`）；⑤ 当前 `RemotePage` 为所在窗口激活 Tab 且不处于 loading / 等待首帧 / 断线遮罩态。
   - 任一条件不满足（多屏合并 `kAllDisplayValue`、切 `VP9 I444` / `AV1` / 软解 `PixelBuffer`、切 Tab、等待首帧、关闭逃生开关），**立即隐藏原生 `CAMetalLayer`、恢复实色背景并切回 `FlutterTexture` / `PixelBuffer`**。

---

### Task `E2a-1` · `MacVtDecoder` 双像素格式（`420v` / `32BGRA`）与配置键底座（Wave 1 · P0）

- **前置依赖**：`E0a` ｜ **负责角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`libs/base/src/config/keys.rs`、`src/platform/macos_vt_zerocopy.mm`、`libs/scrap/src/common/macos_vt.rs`、`libs/scrap/src/common/codec.rs`、`src/client.rs`、`src/flutter.rs`、`src/platform/macos_vt_tests.rs`
- **动手前必读源码**：
  - `src/platform/macos_vt_zerocopy.mm`（`MacVtDecoderState::create_session`、`MacVtDecoderCreate`、`MacVtDecoderDecode`）
  - `libs/scrap/src/common/macos_vt.rs`（`MacVtDecoder`、`macos_vt_zerocopy_enabled`）
  - `src/client.rs`（`VideoHandler::new` / `handle_frame` 与 `last_need_keyframe_refresh`）
  - `src/flutter.rs`（`on_texture` 与 `s5_zerocopy_tests`）
  - `src/platform/bench_l2_codec.rs`（确认默认 `32BGRA` 断言零破坏）
- **核心交付清单**：
  1. 注册 `OPTION_VIBE_NATIVE_METAL_CANVAS` / `OPTION_VIBE_METAL_CAS_STRENGTH` / `OPTION_VIBE_METAL_SCALING_FILTER` 三个本地配置键；
  2. 在 `macos_vt_zerocopy.mm` 新增 `MacVtDecoderCreateWithFormat` 与 `MacVtDecoderSetOutputFormat`，支持 `32BGRA`（默认）与 `420v`（`MetalCompatibility + IOSurfaceProperties`、保留 `P3_D65 / sRGB / ITU_R_709_2` 附件），运行期切换安全 `invalidate_session` 触发 `NeedKeyframe` 原地 IDR 恢复；
  3. 在 `macos_vt.rs` / `codec.rs` 暴露 `MacVtDecodePixelFormat::{Bgra32, Nv12_420v}`，按配置与绑定态选择输出格式（逃生开关 `"N"` 时 100% 走旧 `Bgra32`）；
  4. 在 `macos_vt_tests.rs` 补齐 H.265/H.264 `Nv12_420v` 零拷贝闭环（断言 `420v`、IOSurface、色彩附件保留）、`Nv12_420v ↔ Bgra32` 热切恢复且零泄漏单测，并打印本机 `420v` vs `32BGRA` 解码耗时实测对比。
- **验收标准（DoD）**：
  - [x] `cargo test --offline -p base`、`cargo test --offline -p scrap --features hwcodec --lib`、`cargo test --offline --lib platform::macos::vt_zerocopy_tests`、`cargo test --offline --features flutter --lib s5_zerocopy_tests` 全绿；
  - [x] `cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] `./scripts/run-anti-regression-bench.sh --l2 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 返回 **`exit 0`（`ALL GATES PASS`，`PASS=45 / FAIL=0 / INCONCLUSIVE=0`）** 并附 Markdown Diff（经用户批准于 macOS 27.3 干净 `HEAD` 另存新 OS 基线，保留旧 `27.2.1` 基线归档）；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（`APPROVE`，0 P0 / 0 P1 / 0 P2）。

---

### Task `E2a-2` · macOS 子窗原生 `CAMetalLayer` 双层宿主视图与 Metal Shader 管线（Wave 1 · P0）

- **前置依赖**：`E0a`（可与 `E2a-1` 并行）｜ **负责角色**：`VibeRemote Senior Client Engineer`（macOS Native / Metal）｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **文件边界**：`flutter/macos/Runner/VibeMetalCanvas.swift`（新）、`flutter/macos/Runner/VibeMetalCanvasShaders.metal`（新）、`flutter/macos/Runner/MainFlutterWindow.swift`（薄钩子）、`flutter/macos/Runner.xcodeproj/project.pbxproj`
- **动手前必读源码**：
  - `flutter/macos/Runner/MainFlutterWindow.swift`（`VibeZeroCopyTexture`、`VibeZeroCopyTextureManager`、`FlutterMultiWindowPlugin.setOnWindowCreatedCallback`、`vibeCreateZeroCopyTexture`）
  - `~/.pub-cache/git/rustdesk_desktop_multi_window-.../macos/Classes/FlutterWindow.swift`（只读核查 `window.contentViewController` 与 `window.isOpaque`）
- **核心交付清单**：
  1. 新建 `VibeMetalCanvasHostView: NSView`（`CAMetalLayer`），仅在远控子窗收到 `vibeCreateMetalCanvas` 时按需以 underlay 方式插入 `flutterView` 下层并切 `flutterViewController.backgroundColor = .clear`（画布隐藏/销毁后恢复实色，零污染非远控窗口），妥善处理 `backingPropertiesChanged`、`liveResize` 与 `NSWindow.willCloseNotification` 清理；
  2. 显式配置 `metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)`、`pixelFormat = .bgra8Unorm`、`framebufferOnly = true`、`displaySyncEnabled = true`；通过 `CVMetalTextureCache` 零拷贝绑定 `420v`/`420f` 双平面与 `32BGRA` 单平面，使用独立串行渲染队列 + 最新帧覆盖槽（绝不阻塞解码/主线程、绝不跨锁持有 `MTLCommandBuffer`）；
  3. 落地 `VibeMetalCanvasShaders.metal`：`physicalScale ∈ [0.999, 1.001]` 点采样直出（旁路 CAS）；非 `1:1` 支持 Catmull-Rom Bicubic（默认）/ Bilinear + 低强度可调 FidelityFX CAS（`0.0..0.5` 默认 `0.0`），并按 `vibeUpdateMetalCanvasLayout` 精确裁切视口与滚动偏移；
  4. 在 `VibeZeroCopyTextureManager` 按 `handleId` 路由帧并记录最近一次 `present` 耗时（微秒）供 `E2a-4` 遥测。
- **验收标准（DoD）**：
  - [x] `./scripts/build-macos-dev.sh --release --skip-cargo` 编译通过且 `VibeRemote.app` `codesign --verify --deep --strict` 通过；
  - [x] `VibeMetalCanvasShaders.metal` 零警告，静态核验 `420v`/`420f`/`32BGRA` 三分支、`Display P3` 配置、无主线程阻塞与 `willClose` 零泄漏；
  - [x] 通过 **VibeRemote Architect** 1+1 评审（`APPROVE`，0 P0 / 0 P1 / 0 P2）。

---

### Task `E2a-3` · Flutter 远控窗口透明挖洞、视口几何同步与无缝回退接入（Wave 2 · P0）

- **前置依赖**：`E2a-1`, `E2a-2` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **文件边界**：`flutter/lib/models/desktop_render_texture.dart`、`flutter/lib/desktop/pages/remote_page.dart`、`flutter/lib/desktop/pages/remote_tab_page.dart`、`flutter/lib/desktop/widgets/tabbar_widget.dart`、`flutter/lib/desktop/widgets/vibe_control_center.dart`、`flutter/test/vibe_metal_canvas_test.dart`（新）
- **动手前必读源码**：
  - `flutter/lib/models/desktop_render_texture.dart`（`_MacZeroCopyGpuTextureBackend`、`TextureModel`）
  - `flutter/lib/desktop/pages/remote_page.dart`（`_BuildPaintTextureRender`、`bodyWidget`、`Scaffold`、滚动与全屏顶栏）
  - `flutter/lib/desktop/pages/remote_tab_page.dart`、`flutter/lib/desktop/widgets/tabbar_widget.dart`
- **核心交付清单**：
  1. 在 `desktop_render_texture.dart` 新增 `_MacNativeMetalCanvasBackend` 与纯函数 `shouldUseVibeNativeMetalCanvas(...)`（集中实现 §2.1 全部 5 条激活与回退规则）；
  2. 仅当原生 Metal 激活且就绪时，将 `ConnectionTabPage` `Scaffold`、`tabbar_widget` 容器、`RemotePage` `Scaffold` 与 `kColorCanvas` 设为 `Colors.transparent`，视频槽位用透明占位保留完整 `MouseRegion`/`Listener`/光标与键盘焦点树；任一条件不满足立即切回实色背景与 `FlutterTexture`；
  3. 同步 `LayoutBuilder`、`scrollHorizontal`/`scrollVertical`、`c.x`/`c.y` 与全屏 `0px` / 窗口 `38px` 顶栏偏移至 `vibeUpdateMetalCanvasLayout`（去重节流）；核查展开态控制中心在透明底层下的可读对比度（零每帧 `BackdropFilter`）。
- **验收标准（DoD）**：
  - [x] 新增 `flutter/test/vibe_metal_canvas_test.dart` 覆盖 `shouldUseVibeNativeMetalCanvas` 全状态矩阵与视口几何坐标计算；
  - [x] `flutter analyze --no-pub` 0 errors / 0 warnings，全量 `flutter test --no-pub`（含双防回退守卫）全绿；
  - [x] `./scripts/build-macos-dev.sh --release` 编译通过且本机 GUI 烟测存活零崩溃。

---

### Task `E2a-4` · 悬浮球控制中心开关/锐化调优、诊断透明化与防劣化门禁收口（Wave 3 · P0）

- **前置依赖**：`E2a-3` ｜ **负责角色**：`VibeRemote Senior Core Engineer + Client Engineer`
- **文件边界**：`flutter/lib/desktop/widgets/vibe_control_center.dart`、`flutter/lib/common/vibe_l10n/vibe_strings_remote.dart`、`flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart`、`src/vibe_p2p/telemetry.rs`、`docs/viberemote/roadmap.md`、`docs/viberemote/outline.md`
- **动手前必读源码**：
  - `flutter/lib/desktop/widgets/vibe_control_center.dart`、`flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart`
  - `docs/viberemote/anti-regression-benchmark-spec.md` §5
- **核心交付清单**：
  1. 在悬浮球控制中心新增 100% 双语零 `BackdropFilter` 的「原生 Metal 渲染（Display P3）」逃生开关（绑定 `vibe-native-metal-canvas`）与非 `1:1` 缩放「轻度锐化（CAS）」滑块（`0%–50%` 默认 `0%`）+ 采样器切换（`1:1` 物理像素时明确提示免锐化）；
  2. 在诊断抽屉展示当前实际渲染管线（`Metal · NV12 · Display P3` / `FlutterTexture · 32BGRA` / `PixelBuffer`）与解码耗时；
  3. 跑通 `L2` 对比基线 `exit 0` 与双 Mac `L3` 60s 打卡验收，同步更新 `outline.md` 与 `roadmap.md`。
- **验收标准（DoD）**：
  - [x] `cargo test --offline --lib`（`731/731`）、`cargo check --offline --bin service` & `--features flutter --lib`、`flutter analyze --no-pub`（8 个 Vibe 文件 0 issues）、全量 `flutter test --no-pub`（`+628 ~2` 含双防回退门禁与 `P2-1` 多 Tab/多窗同步回归测）全绿，且 `./scripts/build-macos-dev.sh --release` 编译签名与 5s GUI 存活烟测通过；
  - [x] `./scripts/run-anti-regression-bench.sh --l2 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 返回 **`exit 0`（`ALL GATES PASS`，`PASS=45 / FAIL=0 / INCONCLUSIVE=0`，45/45 指标比特级零漂移）** 并附 Markdown Diff；
  - [x] 清晰区分自动化验证与双 Mac `L3` 真机实测证据边界（`L3` 60s 真机打卡、Display P3 主观观感与非 `1:1` 实时 CAS 调参手感待双 Mac 联调补录）。

---

### Task `E2b-0` · 【独立前置 PoC · 可选】静止真 `4:4:4` 采集/编码/闪烁实证探针（Go/No-Go）

- **前置依赖**：`E2a-4` ｜ **负责角色**：`VibeRemote Senior Core Engineer` ｜ **不阻塞 `E2a`/`E3`**
- **核心交付清单（仅新增 `#[ignore]` 单机实证单测，0 生产协议/UI 侵入）**：
  1. 在 Apple Silicon（macOS 14+）实测 `SCScreenshotManager.captureImage` 抓取 `2560×1600`（Display P3 / `32BGRA`）耗时 `p50/p95` 与对后台 60fps `420v` `SCStream` 帧间隔的干扰；
  2. 对比 **Lossless WebP / PNG / Zstd-BGRA（含脏块裁切）** 在 `2560×1600` 暗色 IDE 上的单帧编码耗时、体积与客户端解码上传耗时；
  3. 在 `E2a` 原生 Metal 画布上验证动静帧（`4:2:0 HEVC Display P3` ↔ `4:4:4 BGRA Display P3`）200ms 切换是否出现肉眼亮度/偏色跳闪。
- **Go / No-Go 硬门槛（4 项全达标才另立 `E2b-1`，否则正式放弃 · `2026-12-22` Apple Silicon macOS `27.3` Release 实测裁决：`NO-GO`）**：
  - [ ] **FAIL** · 抓帧 `p95 <= 15 ms` 且不导致后台 60fps `SCStream` 掉帧（实测 `captureImage` `p95 = 69.15 ms` 且后台 60fps `SCStream` 掉帧 `>25ms: 10 / >33.3ms: 1`；`captureSampleBuffer` `p95 = 68.01 ms` / `>25ms: 1`，均慢于 `15 ms` 4.5×）；
  - [ ] **PASS（合成）/ FAIL（实采）** · 压缩耗时 `<= 25 ms` 且全屏体积 `<= 250 KB`（局部脏块 `<= 120 KB`）（合成暗色 IDE `Zstd-BGRA-Raw-L6` 全屏 `8.22 ms / 123.8 KB`、`1280×800` `2.27 ms / 43.1 KB` 达标；但实采桌面抗锯齿/渐变画面下 0 编码器全屏 `<= 250 KB`：`WebP-p4` `621.6 ms / 682.0 KB`、`Zstd-L6` `22.3 ms / 1020.6 KB`、`PNG-ImageIO` `84.2 ms / 1197.9 KB`）；
  - [x] **PASS** · 客户端解码上传 Metal `<= 5 ms`（`IOSurface` 零拷贝 + 真实 `vibeMetalCanvasFragmentBGRA` 渲染 Pass `0.754 ms`，叠加 `Zstd-BGRA-Raw-L6` 解码总耗时合成 `2.06 ms` / 实采 `3.62 ms`）；
  - [ ] **FAIL** · 动静帧色彩对齐后无肉眼跳闪（合成平场达标，但实采 `SCStream 420v` 与 `captureSampleBuffer` 存在 `-0.66/255` 亮度 / `1.54/255` 蓝通道系统偏移，叠加 `12Mbps HEVC` 后自动平场 `mean |ΔLuma| = 1.149 (> 1.0)`、`p99 ΔE76 = 6.30`；且 `captureImage` 在 16:9→16:10 映射存在 80px 垂直偏移）；
  - **正式结论**：探针已落地于 `src/platform/macos_e2b0_probe.mm` + `src/platform/e2b0_static444_probe.rs`（隔离在非默认 Cargo 特性 `e2b0-probe` 下，默认生产构建与 `libviberemote_core.a` 零编译/零符号侵入；复现命令：`cargo test --offline --release --features e2b0-probe --lib platform::macos::e2b0_static444_probe::e2b0_static_444_go_nogo_probe -- --ignored --nocapture --test-threads=1`），4 项门槛仅 1 项全通过，**裁定 `NO-GO`，不另立 `E2b-1`，继续专注 `E2a` 原生 Metal `4:2:0 HEVC Display P3` 链路**。

---

## 3. 后续待办任务卡片（待开工前细化契约）

### Task `E3` · 被控端采集/发送解耦 + 受控 `120 fps` ProMotion 档位（P1 · `[x] DONE`）

- **前置依赖**：`E0a`, `E2a-4` ｜ **负责角色**：`Senior Core + Client Engineer` ｜ **Architect 必审** ｜ **参考规格**：[uu-gap-diagnosis-and-roadmap.md §4 (`E3`)](./uu-gap-diagnosis-and-roadmap.md)
- **核心交付与验收标准（DoD · 全数通过）**：
  - [x] ① **采集/发送解耦（Pillar 1）**：`vibe-decouple-capture-send` 逃生开关 + `VRV1 && !video_ack_required` 0ms 跳过 `try_wait_next` 与 `DISPLAY_CONN_IDS` 锁（含 `set_send` 无嵌套锁双重校验消除 TOCTOU 及 `connection.rs` 对称跳过 `notify_video_frame_fetched` 防无界 mpsc 泄漏）；
  - [x] ② **严格限深（`in-flight = 1`）异步 VideoToolbox 编码（Pillar 2）**：`<= 60 fps` 维持既有同步 `CompleteFrames` 零漂移；仅 `fps > 60 && HEVC && <= 2560×1600` 切入 `in-flight <= 1` 异步编码（`AsyncEncodeMailbox` 零 UAF、锁外 `flush_pending()`、C ABI 强制丢帧补 IDR；M4 Pro Release 实测 `136.5 fps / p50=5.41ms`）；
  - [x] ③ **双门控 `120 fps` ProMotion + SCK 热切 + Flutter UI（Pillar 3）**：`MacSckCapturerSetMaxFps` 热切 `1/120`、`VideoQoS` 迟滞网络门控（含 `< 0.5 ms` 有线 LAN `Some(0)` 准入）+ 硬件门控 + `vibe-promotion-120fps` 逃生开关 + Metal 逃生开关运行期即时同步 + `VibeQualityPanel` `30/60/120 fps` 分段控件（100% `VibeL10n` 双语、零 `BackdropFilter`、零新增 FRB）；
  - [x] ④ **防劣化基准与 1+1 Architect 终审签收**：通过 **VibeRemote Architect** 1+1 终审（`0 P0 / 0 P1 / 0 P2`），Rust（`base 25` / `scrap 22` / `video_qos 42` / `video_service 24` / `vt_zerocopy_tests 19` / `client 51` / `service` & `flutter` check）与 Flutter（`analyze` 0 issues / 全量 `test` `633 passed`）全绿，正式执行 `./scripts/run-anti-regression-bench.sh --all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 返回 **`exit 0`（`ALL GATES PASS`，`PASS=57 / FAIL=0 / INCONCLUSIVE=0`，L2 45/45 指标 Mode B 同档比特级零漂移）**；双 Mac 真机 120 Hz ProMotion 与 `L3` 60s 打卡留作双机联调补录边界。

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
| **Phase 1K · `E0a`/`E4`/`E1`** | `B1`–`B4`（3 层防劣化跑分基线）、`E4`（`VRV1` 帧级 UDP）、`E1`（码率收尾 + 全屏真 1:1） | `[x]` | [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) | [roadmap.md](./roadmap.md) Phase 1K |
| **Phase 1L** | `K1`–`K6`（跨 Mac 键鼠共享 Input Share / 软件 KVM，`K0` 待视觉签字） | `[~]` | [input-share/spec.md](./input-share/spec.md) · [input-share/ui-ux-spec.md](./input-share/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1L |
| **Phase 1M** | `D0`–`D5`（跨 Mac 联动作息 Desk Sync） | `[x]` | [desk-sync/spec.md](./desk-sync/spec.md) · [desk-sync/ui-ux-spec.md](./desk-sync/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1M |
| **Phase 1N** | `T0`–`T5`（Tailscale 既有打洞复用与零服务端直连） | `[x]` | [tailscale-reuse/spec.md](./tailscale-reuse/spec.md) · [tailscale-reuse/ui-ux-spec.md](./tailscale-reuse/ui-ux-spec.md) | [roadmap.md](./roadmap.md) Phase 1N |
| **Phase 1O** | `V1`（站长专属免登录通行码与一键直通链接） | `[x]` | [vip-pass/spec.md](./vip-pass/spec.md) | [roadmap.md](./roadmap.md) Phase 1O |
