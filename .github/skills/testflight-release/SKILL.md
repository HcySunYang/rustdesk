---
name: testflight-release
description: "将 VibeRemote iOS / iPadOS（arm64）生产构建自动化执行单测门禁、Rust 交叉编译、无注册设备云签名（Cloud Signing）导出预检并上传到 Apple TestFlight，支持 Build 号/版本号递增与双鉴权回退。Use when: testflight, 发布 testflight, 上传 testflight, iOS 发版, 打包 iOS, 推新版本到手机, 更新 iOS app, release ios."
argument-hint: "可选指定模式或版本（如 '先预检 dry-run'、'本地云签名验证不上传'、'直接发布'、'发 1.5.47'）"
---

# VibeRemote · iOS / iPadOS TestFlight 发布手册

> ⚠️ **硬性门禁（P0 · 100% 强制遵守）**：
> 1. **未经用户明确指令，严禁执行 `--apply` 上传到 App Store Connect**（默认仅允许 `--dry-run` 或 `--dry-run --require-signing` 只读预检）；任何发布结束后**严禁自动执行 `git add / commit / push`**。
> 2. **公开 Fork 零敏感信息入库**：真实 Apple Team ID、专属 iOS Bundle ID、App Store Connect API Key（`.p8` / Key ID / Issuer ID）与私服凭据一律只保存在受 `.gitignore` 保护且权限为 `0600` 的本机文件（`flutter/ios/Flutter/LocalSigning.xcconfig`、`deploy/config.local.env`、`deploy/vibe-build.local.env`、`deploy/secrets/asc_api_key.p8`），**严禁写入或打印到仓库/对话日志**。
> 3. **与其他项目彻底隔离**：iOS Bundle ID 必须为 VibeRemote 专属标识（绝不与同机 `SunnyNest (CIT)` 或 `YangLao` 冲突）；严禁调用会修改全局 Flutter SDK 的上游 `flutter/build_ios.sh`，严禁重跑 `flutter_rust_bridge_codegen`。
> 4. **Build 号单调递增**：App Store Connect 拒收相同 `CFBundleShortVersionString + CFBundleVersion` 的重复上传；每次迭代发版必须传入 `--bump-build` 自动递增 `flutter/pubspec.yaml` 的 `+N`（`--dry-run` 下仅只读预览、不改文件）。

---

## 1. 工程、签名与合规基线

| 项目 | 约定 / 校验门禁 |
|------|----------------|
| Xcode Workspace / Scheme | `flutter/ios/Runner.xcworkspace` / `Runner`（`Release` · `generic/platform=iOS` · `arm64`） |
| Rust 核心静态库 | `target/aarch64-apple-ios/release/libviberemote_core.a`（`--features flutter,hwcodec --lib`，注入白名单 `deploy/vibe-build.local.env`） |
| 版本真相源 | `flutter/pubspec.yaml` 的 `version: X.Y.Z+N`（经 `flutter build ios --release --config-only` 自动映射为 `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER`） |
| 本机签名覆写（gitignored `0600`） | `flutter/ios/Flutter/LocalSigning.xcconfig`（覆盖 `DEVELOPMENT_TEAM`、`PRODUCT_BUNDLE_IDENTIFIER`、`CODE_SIGN_STYLE = Automatic`） |
| 合规与权限红线 | 严格 ATS（禁 `NSAllowsArbitraryLoads`）、`ITSAppUsesNonExemptEncryption = false`、1024×1024 图标无 Alpha 透明通道、`Runner.entitlements` 无 `aps-environment`/`wifi-info`/`get-task-allow`、导出 IPA 含 `Apple Distribution` + `beta-reports-active = true` |
| 后台模式 | `Info.plist` 仅含 `UIBackgroundModes = [audio]`（用于系统级画中画 PiP 保活） |

---

## 2. 首次发版一次性准备（Apple 官网 + 本机 `0600` 配置文件）

> 仅在首次将 VibeRemote iOS 推上 TestFlight 前做一次；之后每次迭代均可全自动一键直传。

1. **Apple Developer Portal 注册专属 App ID**（`https://developer.apple.com/account/resources/identifiers/list/bundleId`）：
   - 点击 `+` → 选 **App IDs** → **App**；
   - Description 填 `VibeRemote iOS`，Bundle ID 选 **Explicit**，填入个人专属反向域名（例如 `art.<your-domain>.viberemote.ios`，务必独立于 macOS 或既有其他 App）；
   - Capabilities 保持默认即可（无需勾选 Push Notifications / Wi-Fi Info），保存注册。
2. **App Store Connect 新建 App 记录**（`https://appstoreconnect.apple.com/apps`）：
   - 点击 `+` → **新建 App**：平台仅勾选 **iOS**（支持 iPhone + iPad），名称填 `VibeRemote`，主要语言选 `简体中文`，套装 ID（Bundle ID）选择第 1 步刚建的专属 ID，SKU 填 `viberemote-ios`；
   - 进入该 App 的 **TestFlight** 页签 → 在「内部测试」下新建一个内部测试群组（如 `Internal`），勾选**启用自动分发**并加入你的 Apple ID。
3. **确认 App Store Connect API Key 为 `管理（Admin）` 权限**（推荐，永不掉线）：
   - 位置：`App Store Connect → 用户和访问 → 集成 → App Store Connect API`；
   - ⚠️ **必须使用 `管理（Admin）` 角色密钥**（`App 管理` 无权使用 Xcode Cloud Signing 云签名证书）；若本机 `deploy/secrets/asc_api_key.p8` 已是 Admin Key（且已在 `deploy/config.local.env` 配置 `VR_ASC_KEY_ID` 与 `VR_ASC_ISSUER_ID`），可直接复用；无 API Key 时脚本会自动回退到本机已登录的 Xcode Apple Account。
4. **在本机创建受 `.gitignore` 保护的 `LocalSigning.xcconfig`（`0600`）**：
   ```bash
   cp flutter/ios/Flutter/LocalSigning.xcconfig.example flutter/ios/Flutter/LocalSigning.xcconfig
   chmod 600 flutter/ios/Flutter/LocalSigning.xcconfig
   # 编辑填入真实 10 位 DEVELOPMENT_TEAM 与第 1 步注册的 PRODUCT_BUNDLE_IDENTIFIER
   ```
5. **运行强签名预检确认全部绿灯**：
   ```bash
   ./deploy/release-ios-testflight.sh --dry-run --require-signing
   ```
   确认输出 `Preflight summary: 0 failure(s), 0 warning(s)`。

---

## 3. 一键发布标准流程

统一通过 [`deploy/release-ios-testflight.sh`](../../../deploy/release-ios-testflight.sh) 执行，内置 5 步自动门禁与临时目录自动清理：

1. **只读配置与安全预检**：校验 `.gitignore`、零硬编码、严格 ATS、`Runner.entitlements`、`1024×1024` 无透明通道图标、本机签名与双鉴权（优先 Admin ASC API Key，无配置时回退本机 Xcode Apple Account）；
2. **Flutter 双静态守卫 + iOS 单测门禁**：运行 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 与全部 `vibe_ios_*.dart`（`--skip-tests` 可按需跳过，不推荐）；
3. **Rust + Flutter + 无注册设备安全归档**：编译 `aarch64-apple-ios` Release `libviberemote_core.a`（自动注入 `deploy/vibe-build.local.env`）→ `flutter build ios --release --config-only` → `xcodebuild archive CODE_SIGNING_ALLOWED=NO`（即使团队无注册真机也能稳定归档，不卡 Development Profile）；
4. **本地 Cloud Signing 导出 + 全量包内硬断言**：执行 `xcodebuild -exportArchive`（`destination=export` + `method=app-store-connect` + `-allowProvisioningUpdates`）产出 `deploy/out/VibeRemote-<ver>-ios.ipa` + `.sha256`，严格验证 `codesign --verify --deep --strict`、`Authority=Apple Distribution:`、`TeamIdentifier`、`CFBundleIdentifier`、`CFBundleShortVersionString`/`CFBundleVersion`、`beta-reports-active=true`、`get-task-allow!=true`、严格 ATS 与 `ITSAppUsesNonExemptEncryption=false`；
5. **直传 App Store Connect / TestFlight（仅 `--apply` 且未传 `--no-upload`）**：调用 `xcodebuild -exportArchive`（`destination=upload` + `uploadSymbols=true`）直接从已验签的 `.xcarchive` 上传至 TestFlight（复用已有 `.ipa` 的 `--skip-build --ipa-path` 分支自动走 `xcrun altool`）。

### 常用命令

```bash
# 1. 快速只读预检（不改版本号、不编译、不上传）
./deploy/release-ios-testflight.sh --dry-run --require-signing

# 2. 本地全链编译 + Cloud Signing 导包验签（不上传，适合首次验证签名与权限）
./deploy/release-ios-testflight.sh --apply --no-upload

# 3. 常规迭代发布到 TestFlight（Build 号自动 +1，预检 + 验签通过后直传）
./deploy/release-ios-testflight.sh --bump-build --apply

# 4. 升级营销版本号并发布（如 1.5.46 -> 1.5.47，同时 Build 号 +1）
./deploy/release-ios-testflight.sh --version 1.5.47 --bump-build --apply
```

> **关于版本号改动**：带 `--bump-build` / `--version` 的 `--apply` 会更新 `flutter/pubspec.yaml` 中的 `version:` 行；发布完成后汇报新版本号，**严禁自动 `git commit`**，留给用户按需提交。

---

## 4. Agent 执行本 Skill 的标准动作

当用户说「发一版 iOS TestFlight / 推送 iOS 到 TestFlight / 预检 iOS 签名」时：

1. **只读核查现状**：查看 `git status --short`、`flutter/pubspec.yaml` 当前 `version:`，以及先跑 `./deploy/release-ios-testflight.sh --dry-run --require-signing`（带 `--bump-build` 可同时预览目标版本号）。
2. **按用户授权精确分流**：
   - 若用户说“先预检 / dry-run” → 停在 `--dry-run --require-signing` 并汇报每一项 `[OK]` / `[FAIL]`；
   - 若用户说“先本地云签名打包验证但不上传” → 执行 `./deploy/release-ios-testflight.sh --apply --no-upload`（不会上传到 Apple）；
   - 若用户**明确要求“发布 / 上传到 TestFlight”** → 先确认 `--dry-run --require-signing` 为 `0 failure(s)`，然后执行 `./deploy/release-ios-testflight.sh --bump-build --apply`（若指定新版本号则附加 `--version <X.Y.Z>`；首次发版若当前 Build 号尚未上传过，可按用户决定不递增或直接 `--bump-build`）。
3. **收尾留证与脱敏汇报**：
   - 严禁在输出中泄露真实 Team ID、Bundle ID、API Key ID/Issuer ID 或私服域名；
   - 明确汇报：① 单测与双静态守卫通过数、② 上传的版本号与 Build 号、③ 本地导出 `.ipa` 路径/体积/SHA-256 前 12 位与 `Apple Distribution` / `beta-reports-active=true` / 严格 ATS 校验结果、④ 是否改动了 `flutter/pubspec.yaml`（提示用户按需 commit）；
   - 将脱敏发版记录追加至 [`docs/viberemote/infra/deployment-log.md`](../../../docs/viberemote/infra/deployment-log.md)（若实际完成了上传）；
   - 提醒用户约 **5–10 分钟** 后构建会在 App Store Connect 处理完成：打开 iPhone / iPad 的 **TestFlight** App 即可一键安装或更新，并可对照 [`docs/viberemote/ios/spec.md`](../../../docs/viberemote/ios/spec.md) §5.3 `T1`–`T6` 打卡验收。

---

## 5. 常见故障速查

| 现象 | 原因与处理 |
|------|------------|
| `[FAIL] iOS LocalSigning.xcconfig not found` | 尚未按第 2 节创建本机 `0600` 的 `flutter/ios/Flutter/LocalSigning.xcconfig`；复制 `.example` 模板并填入真实 Team ID 与专属 iOS Bundle ID |
| `Cloud signing permission error: You haven't been given access to cloud-managed distribution certificates` | App Store Connect API Key 角色权限不足（例如建成了 `App 管理`）；必须在 App Store Connect 新建 **`管理（Admin）`** 角色的 API Key 替换 `deploy/secrets/asc_api_key.p8` 与 `VR_ASC_KEY_ID` |
| `No App Store Connect record found for bundle ID ...` | 尚未在 App Store Connect 网站以该 Bundle ID「新建 App」；按第 2 节第 1–2 步创建后重试即可 |
| `Redundant Binary Upload` / `CFBundleVersion already exists` | 该 Build 号已上传过；加 `--bump-build` 递增 `flutter/pubspec.yaml` 的 `+N` 后重跑 |
| `ITMS-90717: Invalid App Store Icon` | `Icon-App-1024x1024@1x.png` 含透明通道（Alpha）；脚本预检已前置拦截，重新导出不透明 RGB PNG 即可 |
| 外部测试审核询问 `UIBackgroundModes = audio` | 仅内部测试组免审；若后续开放外部测试组，在审备注说明「用于 iOS 系统级画中画（PiP）会话保活（`AVPictureInPictureController` + `AVAudioSession.Category.playback/.mixWithOthers`）」即可 |
