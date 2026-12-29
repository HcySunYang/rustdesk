# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed
- **macOS 核心面生产化 UI 收口（MAC-1）**：
  - 将 `macos / MacOS` 重复系统前缀清洗下沉至 `VibeDeviceItem.metadataLine` 单一真相源（macOS 首页卡片、原生托盘 tooltip 与 iOS 卡片三端共用），并在 `main.dart` 为 macOS 跳过上游 RustDesk `checkUpdate()`。
  - 首页星港工作台顶栏在线态降噪（正常在线不展示冗余「服务正常」胶囊，仅在被控关闭/连接中/连接异常时展示零域名状态提示），清洗权限卡底脚、硬编码底栏及旧 `translate('Copied')` 至 `VibeL10n`，并移除同 Tailnet 发现设备列表中的裸密钥指纹。
  - 本机设置页彻底移除「私有中继网关」卡片（含 ID/Relay/API 域名、`WSS` 徽章与「备选高带宽中继」配置区，保留底层配置键兼容），清除过时 `Phase 1.5` 提示、`LaunchDaemon / LaunchAgent`、`Caffeinate`、`Gamma`、更新弹窗与版本行未本地化 `macOS Apple Silicon` 标签及「内测 / Beta」字样。
  - 远控控制中心彻底移除原生 Metal 逃生开关 / `Bicubic` / `Bilinear` / `CAS` 区块与内部「Flutter 输入源 / Input source 1」修复横幅（开启快捷键透传时静默保证系统抓键），清洗画质预设 / 清晰度缩放 / 120 fps / `CGEventTap` / `38px` / `Phase 1.5` 死文案，并将硬编码英文隐私屏提示迁入 `VibeL10n`。
  - 将 `VibeP2pDiagnosticsCard` 收口为生产态「连接状态」浮窗（仅展示连接方式徽章、网络波动提示、6 项核心指标与快捷操作，100% 保留脱敏故障报告全部工程字段；L3 60 秒防劣化跑分默认隐藏，仅在开发模式 / `-DVIBE_DEV_BENCHMARK=true` / 按住 `Option` 键点击 HUD 时展开）。
- **iOS 生产化 UI 收口（IOS-15）**：
  - 彻底移除首页与本机设置页的 TestFlight 更新提示、`itms-beta://` 跳转、死代码 `isVibeTestFlightUpdateAvailable` 以及 iOS 启动期上游 `checkUpdate()` 调用；「关于」区块精简为产品名称与当前版本号。
  - 移除 iPhone 首页顶栏、iPad 左侧栏与本机设置页的私服网关域名及「私有网关与传输」卡片；正常在线时不展示冗余状态，仅在连接中/离线时展示无域名的简洁状态提示。
  - 移除首页常驻本地网络权限黄色提示横幅，并将本机设置页对应大卡片收敛为紧凑的「系统权限 → 前往设置」入口。
  - 移除远控操作抽屉画质页中的原生 Metal / VideoToolbox / RGBA 故障逃生 / Bicubic / Bilinear / CAS 研发卡片，并替换为面向用户的 iOS 画质预设与 120 fps 提示文案。
  - 将远控诊断抽屉收口为生产态「连接状态」面板（保留连接方式、延迟、帧率、速率、丢包、流量、临时使用中继、重新直连与完整脱敏故障报告复制，隐藏界面上的 NAT / L0–L5 / Metal / FEC 工程遥测）。
  - 清洗全量 iOS PRD 自夸/防御性/架构解释文案及残留占位文案，并规范化 iOS 设备卡片 `macos / MacOS` 重复系统前缀展示。

### Fixed
- **macOS 存量升级原生 Metal 恢复与全链路路由/QoS 一致性（MAC-1）**：
  - 新增幂等 `normalizeLegacyVibeMacOsMetalOptions()` 并在 macOS 主窗与远控子窗启动时执行，将旧测试版遗留的非默认 Metal 开关/缩放/CAS 配置复位为 `Y` / `bicubic` / `0`（默认态或全新安装零写入）。
  - 在 `QualityMonitorModel`、`VibeNetworkHud`、`VibeP2pDiagnosticsCard` 与 `remote_page.dart` 全链路统一接入 `resolveIsDirectRoute()`，彻底修复 `TS/DERP` 与 `P2P/TS-Relay` 在 `direct = true` 下误判为直连、误亮 HUD 珊瑚红 QoS 告警以及从降级直连热切至 Tailscale 中继时残留告警横幅的缺陷。
- **iOS 存量升级原生 Metal 恢复**：在 iOS 启动入口（`runMobileApp`）新增幂等归一化 `normalizeLegacyVibeIosMetalOptions()`，自动恢复旧测试版关闭过原生 Metal 开关或自定义过缩放/CAS 参数的用户至默认零拷贝 Metal 管线。
- **iOS 链路直连/中继判定一致性**：新增单一判定源 `resolveIsDirectRoute()`，统一 `VibeIosDiagnosticsSheet` 与 `VibeIosActionSheet` 的直连/中继判定，修复 Tailscale DERP / PeerRelay 在 `direct = true` 下被误判为绿色直连的问题。

### Added
- 新增 `docs/viberemote/design/macos-production-polish-spec.md` 规格书及 `MAC-1` 回归单测，覆盖 `normalizeLegacyVibeMacOsMetalOptions` 幂等复位、`VibeDeviceItem.metadataLine` 跨端清洗、`QualityMonitorModel` / `VibeNetworkHud` / `VibeP2pDiagnosticsCard` 的 `TS/DERP` & `P2P/TS-Relay` 判定与默认隐藏 L3 跑分及脱敏报告零明文 IPv4（785 项 Flutter 测试与双静态守卫全绿）。
- 新增 iOS 生产界面防回流静态守卫与回归单测，覆盖 TestFlight / `itms-beta://` / 私服域名 / 研发术语零泄露、`TS/DERP` 路由判定及遗留 Metal 配置启动复位（782 项 Flutter 测试全绿）。
