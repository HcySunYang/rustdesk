# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed
- **iOS 生产化 UI 收口（IOS-15）**：
  - 彻底移除首页与本机设置页的 TestFlight 更新提示、`itms-beta://` 跳转、死代码 `isVibeTestFlightUpdateAvailable` 以及 iOS 启动期上游 `checkUpdate()` 调用；「关于」区块精简为产品名称与当前版本号。
  - 移除 iPhone 首页顶栏、iPad 左侧栏与本机设置页的私服网关域名及「私有网关与传输」卡片；正常在线时不展示冗余状态，仅在连接中/离线时展示无域名的简洁状态提示。
  - 移除首页常驻本地网络权限黄色提示横幅，并将本机设置页对应大卡片收敛为紧凑的「系统权限 → 前往设置」入口。
  - 移除远控操作抽屉画质页中的原生 Metal / VideoToolbox / RGBA 故障逃生 / Bicubic / Bilinear / CAS 研发卡片，并替换为面向用户的 iOS 画质预设与 120 fps 提示文案。
  - 将远控诊断抽屉收口为生产态「连接状态」面板（保留连接方式、延迟、帧率、速率、丢包、流量、临时使用中继、重新直连与完整脱敏故障报告复制，隐藏界面上的 NAT / L0–L5 / Metal / FEC 工程遥测）。
  - 清洗全量 iOS PRD 自夸/防御性/架构解释文案及残留占位文案，并规范化 iOS 设备卡片 `macos / MacOS` 重复系统前缀展示。

### Fixed
- **iOS 存量升级原生 Metal 恢复**：在 iOS 启动入口（`runMobileApp`）新增幂等归一化 `normalizeLegacyVibeIosMetalOptions()`，自动恢复旧测试版关闭过原生 Metal 开关或自定义过缩放/CAS 参数的用户至默认零拷贝 Metal 管线。
- **iOS 链路直连/中继判定一致性**：新增单一判定源 `resolveIsDirectRoute()`，统一 `VibeIosDiagnosticsSheet` 与 `VibeIosActionSheet` 的直连/中继判定，修复 Tailscale DERP / PeerRelay 在 `direct = true` 下被误判为绿色直连的问题。

### Added
- 新增 iOS 生产界面防回流静态守卫与回归单测，覆盖 TestFlight / `itms-beta://` / 私服域名 / 研发术语零泄露、`TS/DERP` 路由判定及遗留 Metal 配置启动复位（782 项 Flutter 测试全绿）。
