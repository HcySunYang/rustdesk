---
name: apple-release
description: "构建、签名、公证 VibeRemote macOS 安装包（.dmg）以及构建、签名预检并上传 iOS/iPadOS 生产包到 Apple TestFlight。Use when: 打包 mac, dmg 签名公证, testflight, 发布 testflight, 上传 testflight, iOS 发版, 推新版本到手机, release macos, release ios."
argument-hint: "目标平台与模式（如 'macOS 签名预检 dry-run'、'iOS TestFlight dry-run'、'发布 iOS TestFlight'）"
---

# VibeRemote Apple 签名、公证与 TestFlight 发布手册

> ⚠️ **硬性门禁**：
> 1. **未经用户明确指令，严禁执行 `--apply` 上传到 App Store Connect / TestFlight 或对外公证提交**（默认仅允许 `--dry-run` 本地构建与签名预检），且严禁顺手执行 `git add / commit / push`。
> 2. **公开 Fork 零凭据入库**：Apple Team ID、App Store Connect API Key（`deploy/secrets/asc_api_key.p8`）、Key ID、Issuer ID、Developer ID 证书名及私有服务器域名/公钥一律从 `.gitignore` 忽略的 `deploy/config.local.env` 读取，**绝不硬编码进 Xcode 工程、Info.plist、Dart 或 Rust 源码**。
> 3. **独立 Bundle ID 隔离**：必须使用 VibeRemote 专属 Bundle ID（如 `art.<DOMAIN_REV>.viberemote` / Dev 版 `.dev`），绝不与 `SunnyNest (CIT)` 的 Bundle ID 冲突。
> 4. **严禁日常重跑 `flutter_rust_bridge_codegen`**：遵循项目约定，基于既有基线桥接文件构建，不向 `src/flutter_ffi.rs` 新增 FRB 导出函数。

---

## 1. macOS 端发布流程（Phase 1 优先）

### 关键门禁
- 启用完整 macOS Rust 特性集（含 `flutter`、`hwcodec`、`unix-file-copy-paste`、`screencapturekit`，部署目标 `12.3`）。
- 固定生产 Bundle ID 与 Developer ID Application 签名，确保覆盖安装新版本后 macOS 保留「屏幕录制」「辅助功能」「输入监控」三项授权，无需每次重新勾选。
- 生产 Info.plist 严格遵守 Apple ATS（无 `NSAllowsArbitraryLoads = true`），私有服务器配置通过构建期环境变量注入。

### 标准步骤
1. **构建前质量门禁**：运行 `cargo check` / 相关 `cargo test` 以及 `flutter analyze` / `flutter test`。
2. **只读本地预检（`--dry-run`）**：构建 Release `.app`，使用 `codesign --verify --deep --strict` 校验签名与 entitlements（`hardened runtime`），校验包内无硬编码测试配置。
3. **签名公证打包（经用户确认 `--apply`）**：使用 `notarytool` 提交公证并 `stapler staple` 产出可分发 `.dmg`。

---

## 2. iOS / iPadOS TestFlight 发布流程（Phase 2）

参考 `SunnyNest` 已验证的无注册设备云签名直传模式，通过 `deploy/release-ios-testflight.sh` 统一执行：

1. **单测与静态检查门禁**：运行 `flutter analyze` 与 `flutter test`（`flutter/test/*_test.dart`）。
2. **Rust iOS `arm64` 静态库 + Flutter IPA 归档**：
   - 在独立发布脚本 `deploy/release-ios-testflight.sh` 中封装 `arm64` 静态库与 IPA 构建（不直接调用会改动全局 Flutter SDK 的上游旧 `flutter/build_ios.sh`）；
   - Build 号（`CURRENT_PROJECT_VERSION`）单调递增（`--bump-build`），避免 App Store Connect 报 `Redundant Binary Upload`。
3. **本地 Cloud Signing 预检（`--dry-run` 必过）**：
   - 通过 `xcodebuild -exportArchive`（`destination=export` + `method=app-store-connect` + `-allowProvisioningUpdates`）导出并校验：
     - `codesign --verify --deep --strict` 通过；
     - `Authority` 为 `Apple Distribution` 且 `TeamIdentifier` 与 `deploy/config.local.env` 一致；
     - 包内已签名权限包含 `beta-reports-active = true`、`get-task-allow = false`；
     - `Info.plist` 无 ATS 放宽且 `ITSAppUsesNonExemptEncryption = false`（免出口合规弹窗）。
4. **直传 App Store Connect（仅用户明确要求 `--apply`）**：
   - 优先使用 `deploy/secrets/asc_api_key.p8`（需 App Store Connect **`管理 / Admin`** 角色以支持 Cloud Signing），无 API Key 时回退至本机 Xcode 登录态；
   - 上传成功后等待 `Upload succeeded`，提醒用户约 5–10 分钟后在 TestFlight 内部测试组直接点「更新」（免审核、每版有效 90 天）。

---

## 3. 常见故障速查
- **`Cloud signing permission error`**：App Store Connect API Key 角色权限不足，需使用 `管理 (Admin)` 角色 `.p8` 密钥。
- **`Redundant Binary Upload`**：忘记递增 Build 号，加 `--bump-build` 重跑。
- **macOS 升级后录屏权限失效**：检查两次构建的 Bundle ID 与签名证书（Developer ID）是否完全一致；Ad-hoc 签名会导致每次更新权限重置。
