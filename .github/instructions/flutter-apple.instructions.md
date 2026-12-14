---
name: "Flutter Apple 客户端规范 (macOS & iOS)"
description: "VibeRemote Flutter macOS 桌面端与 iOS/iPadOS 移动端 UI、交互与 FFI 桥接规范。修改 flutter/** 时自动生效。"
applyTo: "flutter/**"
---

# Flutter Apple 客户端编码规范（macOS & iOS）

> 本规范建立在根目录 [`AGENTS.md`](../../AGENTS.md) 与 [`docs/viberemote/PRD.md`](../../docs/viberemote/PRD.md) 之上。

## 1. 目标平台与极简剪枝原则
- 本项目仅聚焦 **macOS 桌面端（`flutter/lib/desktop/`）** 与 **iOS / iPadOS 移动端（`flutter/lib/mobile/`）**。
- 新建或重构页面严格对齐 `docs/viberemote/PRD.md` 第 4 章原型与第 2 章 UU 远程取舍矩阵：
  - 保留并打磨：我的设备卡片、权限自检、多屏页签与拖出独立窗、悬浮球控制中心、小窗置顶 / iOS PiP、画质/自定义码率与流量统计、常驻网络 HUD、防窥+静音+锁屏、文件传输、一键端口转发、辅助终端、iOS 双触控模式 + 外接妙控键盘 + 语音/Prompt 直发框 + 开发组合键条。
  - 隐藏/移除：游戏摇杆/手柄入口、远程打印、查看摄像头、语音通话、白板、公共服务器提示、帮助/推广卡片、Windows/Linux/Android 专属设置项。

## 2. Flutter Rust Bridge 纪律
- **严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或日常重跑 `flutter_rust_bridge_codegen`**。
- 跨层通信一律优先复用既有选项/事件通道与平台 `MethodChannel`；底层确需对接独立 C ABI 时保持 `flutter/lib/web/bridge.dart` 编译兼容（不在共享 Dart 代码里散落 `if (isWeb)` 分支）。

## 3. 交互与状态健壮性
- **生命周期清理**：离开远控页、断连、切换窗口或进入/退出小窗 PiP 时，必须正确释放手势状态、定时器、快捷键捕获与输入焦点（macOS 复用并维护 `macos_full_screen_focus_recovery.dart`）。
- **iOS 触控与外设不冲突**：提供明确的“鼠标指针（相对）”与“屏幕触控（直接）”切换；检测到外接蓝牙键鼠 / iPad Magic Keyboard 时自动避让冲突的屏幕触控拦截。
- **iOS Prompt 直发框**：保持零污染——支持原生 iOS 键盘与系统语音听写输入整段文本，发送动作采用可预期的剪贴板注入 + 远程 `Cmd+V`（可选自动回车），失败时给出明确提示，不静默吞错。
- **零敏感信息硬编码**：服务器域名、公钥、Apple Team ID、生产凭据绝不硬编码进被 Git 跟踪的 Dart / Swift / Plist / xcconfig 文件，均通过构建期注入或本地 ignored 配置加载。

## 4. 测试、渲染防劣化与验证
- Dart 单元测试必须放在 `flutter/test/*_test.dart`（CI 只扫描该目录，避免 `@TestOn('browser')`）。
- **渲染与交互防劣化（遵循 `docs/viberemote/anti-regression-benchmark-spec.md`）**：
  - 远控视频画布之上的任何常驻浮层（顶栏、HUD、悬浮球、重连胶囊、投放层）严禁使用每帧重算的 `BackdropFilter`；高频状态（60Hz 光标、1Hz HUD）必须严格隔离在最小 `Consumer` 子树内，禁止触发视频画布重建。
  - 涉及远控画布渲染、缩放滤镜、`MainFlutterWindow.swift` 原生视频层或高频触控/光标路径的改动，交付前必须核验渲染回归单测（`vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 及对应单测），并按 `docs/viberemote/anti-regression-benchmark-spec.md` §5 使用离线页 `docs/viberemote/benchmarks/vibe-bench-60s.html` + `VibeBenchmarkRecorder` 导出脱敏 JSON，通过 `python3 scripts/check-anti-regression.py --baseline <l3_base.json> --current <l3_cur.json> --layers l3` 核验 `render_interval_ms` / `fps_1pct_low` / `max_freeze_ms` 零劣化（仅 `exit 0` 放行；当下无双 Mac 真机条件时必须明示为未验证边界，发版前补测）。
- 提交/汇报前运行针对性的 `flutter analyze` 与 `flutter test`，明确区分单元测试、本机 macOS 实测与 iOS 真机/TestFlight 待验证项。
