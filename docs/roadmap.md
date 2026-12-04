# VibeRemote 任务主计划（Roadmap · SSOT）

> **唯一真相源**：任务顺序、前置依赖、负责角色、状态与完成摘要仅在本文件维护。
> **状态图例**：`[ ]` 待开始 · `[~]` 进行中 · `[x]` 已完成 · `[!]` 阻塞
> **参考规格**：[PRD.md](./PRD.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [macos-ui-spec.md](./design/macos-ui-spec.md) · [**AI Agent 20 步执行手册 (execution-plan.md)**](./execution-plan.md)

---

## Phase 0 · 云端隔离基础设施与微软中国网络实测

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `0.1` | 阿里云宿主机余量只读核验与网络路由实测 | Senior Core Engineer | 无 | `[x]` | 已完成杭州 ECS 只读核验、微软中国公司网路由/端口/NAT 实测及 Architect 复核（留证见 `docs/infra/step01-audit-and-network.md`）：**协议层分支 A**（全端口 + `21116/udp` + Cone NAT 畅通）、**基础设施层触发分支 C**（既有 ECS 仅剩 `458 MiB` 内存 + `3 Mbps` 固定带宽 + `146 ms` 绕东京延迟；阿里云东京 `57 ms`/香港 `102 ms`）。用户决策跳过前置家庭网全检，优先推进产品研发，买节点前按需补测东京/香港延迟 |
| `0.2` | `deploy/` 零侵入编排脚本与安全模板 | Senior Core Engineer | `0.1` | `[x]` | 已落地 `deploy/` 全套 12 文件（`docker-compose.yml`、`hbbs`/`hbbr`/`nginx` Dockerfile 与 TLS `9443` WSS 配置、`.example` 安全模板、`lib/isolation-guard.sh`、`prepare-cloud.sh`、`deploy.sh`、`rollback.sh`、`deploy-cert-to-ecs.sh`）；通过 `bash -n`、`shellcheck`、`docker compose config`、真实容器 `nginx -t` / `hbbs` / `hbbr` 健康检查实测与 4 脚本 `--dry-run`，并完成专家审查与 **Architect** 终审 `APPROVE`（0 P0 / 0 P1 / 0 P2） |
| `0.3` | 个人设备簿极简 API 服务（`vr/api`） | Senior Core Engineer | `0.2` | `[x]` | 已落地 `deploy/api/`（Python 3.12 + FastAPI + Uvicorn 单 worker + SQLite WAL，零 RDS 依赖），强制 `VR_ALLOW_REGISTER=false` fail-closed、常量时间防时序侧信道口令校验、`asyncio.Semaphore(1)` + `asyncio.to_thread` 异步卸载 KDF（防 `cpus: 0.2` 事件循环阻塞、防并发 `scrypt` OOM 及限流 TOCTOU）、Token HMAC 哈希落库、受信任代理 CIDR 限流、兼容真实客户端 `LegacyAb`（`/api/ab/personal` 鉴权后 `404`、`/api/ab` 二次 JSON 编码）、`/api/sysinfo` 纯文本 `SYSINFO_UPDATED`、`/api/heartbeat` 补传引导及 `/api/vr/devices` TTL 在线态，并同步将 `deploy/api/Dockerfile` 纳入 `deploy/lib/isolation-guard.sh` `:latest` 断言；`19/19` 单测、双架构镜像构建（`linux/amd64` 52MB）、真实容器 `0750` 降权与 `cpus: 0.2` 12 并发脉冲实测（`/ready` `2.32–57.93 ms`、内存 `34.14 MiB / 128 MiB`）及三脚本 `--dry-run` 全绿，已闭合专家审查 `P1-1`/`P2-1` 并通过 **Architect** 整改复核 `APPROVE`（0 P0 / 0 P1） |
| `0.4` | 首次隔离上线与双项目零影响验收 | CTO + Senior Core Engineer | `0.2`, `0.3` | `[x]` | 经用户明确授权执行 `prepare-cloud.sh --apply` 与 `deploy.sh --apply`（tag `vr-20261203T142126Z`），已完成 `vr.<BASE_DOMAIN>` DNS、5 条安全组增量规则、Let's Encrypt DNS-01 ECC 证书（不占 80 端口）与 `vr/{hbbs,hbbr,api,nginx}` 四容器上线（4/4 healthy，实占总内存 `56.95 MiB / 576 MiB`，宿主机剩余可用 `890 MiB`）；微软中国公司网端到端验通 HTTPS 鉴权/LegacyAb、WSS `/ws/id` & `/ws/relay` (`TLSv1.3 101`)、TCP `21115–21117` 及 UDP `21116` `RegisterPeer` 双向通信；`YangLao` & `SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化（脱敏留证见 `docs/infra/deployment-log.md`） |

---

## Phase 1A · Mac 端基础编译、私有固化与签名跑通

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `1.1` | macOS 本地编译链跑通（Apple Silicon 基线） | Senior Core Engineer + Client Engineer | 无 | `[x]` | 已完成 `libs/hbb_common` 子模块（`4aa4ed26`）、6 个 gitignored Flutter 3.44.9 基线桥接文件、用户态工具链（Rust `1.81.0`、原生 arm64 NASM `2.16.03`、锁定提交 `9e593bb...` 的 `vcpkg` `arm64-osx` 12 ports、Flutter `3.44.9` arm64 关闭 SwiftPM + `#133533` 本地 SDK workaround、CocoaPods `1.17.0`、`pkg-config`）初始化；将 `Cargo.toml`、`build.py`、`Podfile`（含 `post_install` 抬升旧 Pod 目标适配 Xcode 27）与 `project.pbxproj` 统一升至 macOS `12.3`，并将上游 Flutter 3.44 源码与 `pubspec.yaml`/`pubspec.lock` 补丁固化入 Fork；落地 `scripts/build-macos-dev.sh`（支持 `--check`/`--release`/`--debug`/`--skip-cargo`/`--skip-flutter`/`--test`/`--run`，自动适配 `safe.bareRepository=explicit`、`--debug` 通过同文件系统临时备份与 `EXIT/INT/TERM` trap 无损还原 `target/release/` 防缓存毒化且同时覆盖 `--debug --skip-cargo`、本地 ad-hoc 禁用 Hardened Runtime 并由内而外重签 `service` 与 `.app` 且显式保留 `Release`/`DebugProfile.entitlements`）；全链 `--release --test`、`--debug`、`--debug --skip-cargo` 一键通过（Rust `--lib` `276/276`、`clipboard` `22/22`、`flutter analyze lib` `0 errors`、`flutter test` `+193 ~2`、`Release`/`Debug` `RustDesk.app` 均通过 `codesign --verify --deep --strict` + entitlements 核验 + `--version=1.5.3` + 实机 GUI 启动 5s 存活零崩溃），已闭合专家审查 `P1-1`/`P2-1` 并通过 **Architect** 1+1 整改复核 `APPROVE`（0 P0 / 0 P1 / 0 P2） |
| `1.2` | 私有服务器构建期注入与免确认安全直连 | Senior Core Engineer | `0.4`, `1.1` | `[x]` | 已落地独立模块 `src/vibe_config.rs`（12 个 `VR_*` 构建期环境变量注入 + `build.rs` `rerun-if-env-changed` 追踪 + 未注入 100% no-op 安全回退）、`src/common.rs` (`load_custom_client` 1 行薄钩子 + `is_custom_client()` 联动 `has_build_defaults()` 防止未设 `VR_APP_NAME` 时 GUI 哨兵无法覆盖默认值) 与 `src/flutter_ffi.rs` 挂载，覆盖桌面、`service` 与 iOS 三入口；严格区分 `DEFAULT_SETTINGS`（私服/公钥/`websocket-port=9443`/默认关闭 `allow-websocket` 兼容开源 `hbbs` 分支 A UDP 注册 + 防误打 `443` 强校验/`id-whitelist`/`approve-mode=password`/`verification-method=use-permanent-password`/`enable-trusted-devices=Y`）与 `DEFAULT_LOCAL_SETTINGS`（`relay-fallback-delay=1s`/`disable-group-panel=Y`/`enable-udp-punch=Y`/`enable-webrtc=Y`），绝不写 `OVERWRITE_*` 确保用户本地配置优先；新增 `deploy/vibe-build.env.example`、`deploy/vibe-build.local.env` 忽略项及 `scripts/build-macos-dev.sh` 安全白名单加载与脱敏摘要；通过 `bash -n`、`shellcheck`、`--check`、`cargo test --lib`（`283/283`，含 7 项 `vibe_config` 单测与隔离集成测试）、`cargo check --bin service` 及 **Architect** 1+1 整改复核 `APPROVE`（0 P0 / 0 P1 / 0 P2，已闭合内部 `P1-1` 及外部专家审查 `P1-1`/`P2-1`）。*未验证边界：待用户本机填写受 `.gitignore` 保护的 `deploy/vibe-build.local.env` 后在两台真机 Mac 上完成端到端联调验收* |
| `1.3` | macOS Apple Developer ID 签名与公证脚本 | Senior Client Engineer | `1.1` | `[x]` | 已彻底清理 `flutter/macos/Runner.xcodeproj/project.pbxproj` Project 级与 Target 级硬编码的上游 `HZF9JMC8YN`、`com.carriez.rustdesk` 与 `CODE_SIGN_IDENTITY`，同步改名产物与 Scheme 为 `VibeRemote.app`、对齐 `MainMenu.xib` `customModule="VibeRemote"`、清理 `Info.plist` URL Scheme 为 `$(PRODUCT_BUNDLE_IDENTIFIER)` / `$(VR_URL_SCHEME)` 并保持严格 ATS；通过 `AppInfo.xcconfig` + gitignored `LocalSigning.xcconfig`（新增 `LocalSigning.xcconfig.example` 模板）注入专属 Bundle ID/Team ID，并打通 `scripts/build-macos-dev.sh` 动态解析 `PRODUCT_NAME`、对齐 `VR_APP_NAME` 及显式 ad-hoc 覆盖；落地 `deploy/release-macos-dmg.sh`（默认 `--dry-run` 预检，`--require-signing` 强门禁，`--apply` 执行由内而外逐层 Developer ID 签名 + 原生 `hdiutil` UDZO `.dmg` + `notarytool` 公证 + `stapler` 装订 + `spctl` 只读挂载校验）；通过 `bash -n`、`shellcheck`、`git check-ignore -v`、`xcodebuild -showBuildSettings`、`scripts/build-macos-dev.sh --release --test`（Rust `283/283` + `clipboard` `22/22` + Flutter `193/193` + `VibeRemote.app` 实包 `codesign` 与 `--version=1.5.3`）、`release-macos-dmg.sh --dry-run`（0 failure）及 `--dry-run --require-signing`（fail-closed）全绿，并闭合 **Architect** 1+1 终审 `APPROVE`（0 P0 / 0 P1 / 0 P2，已修复 `P1-1` `--entitlements - --xml` 与 `P2-1` `hdiutil detach` 重试兜底）。*未验证边界：待用户本机配置 `LocalSigning.xcconfig`、Developer ID Application 证书与公证凭据后执行一次 `deploy/release-macos-dmg.sh --apply` 完成真机公证 `.dmg`、`spctl` 与覆盖升级三项 TCC 权限留存实测* |

---

## Phase 1B · Mac 端核心体验（对标 UU 远程 + Vibe Coding 深度定制）

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `1.4` | 极简“我的设备”首页与权限自检向导 | Senior Client Engineer | `1.2` | `[x]` | 已落地 `VibeGlass` Light/Dark 双色主题令牌与液态玻璃基础组件（`flutter/lib/common/vibe_glass/{vibe_glass_theme,vibe_glass_widgets}.dart`，注册至 `MyTheme` 且保留既有扩展）、`VibeDevicesController`（`flutter/lib/desktop/pages/vibe_devices_controller.dart`：消费 `GET /api/vr/devices` 与地址簿/收藏/最近连接去重合并，零捏造延迟/分辨率；WSS 开启且 `vr/api` 活跃时跳过 `hbbs` 在线查询并屏蔽超时离线覆写；并发刷新合并防 `ASYNC_HTTP_STATUS` 代理冲突、登出竞态防复活、`HTTP 401` 清理陈旧在线态、`access_token` 落盘门禁防登录抢跑 `401`）及对齐 Figma `M01`/`M01-Dark` 的 macOS「星港工作台」（`flutter/lib/desktop/pages/vibe_home_workbench.dart`：52px 可拖拽标题栏、私有网关状态胶囊、右上角「允许本设备被控」开关、以 `MyTheme.getThemeModePreference()` 为单一真相源的主题切换、左栏导航+身份白名单卡+左下角三项 macOS 权限实时自检、设备卡片流 4 快捷操作 + `⌘ 1..9` 秒连与内联快速直连、内嵌「本机设置」）；零新增 FRB/Rust 改动，完整保留 `DesktopHomePage` 多窗口 IPC/`stop-service`/`uniLinks`/`WindowListener` 与 `DesktopTab` 窗口关闭隐藏逻辑，并保留非 macOS 与 `isIncomingOnly` 路径；通过严格 `flutter analyze`（0 issues）、`flutter test`（`207/207` 含 14 项 Step 08 单测/Widget 测）、`VibeRemote.app` Release 编译与 5s 实机 GUI 启动存活烟测（`--version=1.5.3`、`IOHIDCheckAccess: 1`、`permanent_password_warn: 0`），并闭合 **Architect** 终审及外部专家审查 `P1-1`/`P2-1`（0 P0 / 0 P1 / 0 P2）。*未验证边界：本机交互式肉眼视觉走查（Light/Dark 液态玻璃折射、`x-apple.systempreferences` 跳转）以及连接真实 `vr/api` 后登录、点击 4 个快捷入口拉起子窗口的端到端双机实测* |
| `1.5` | 视频流「代码清晰（4:4:4）」预设 + 自定义码率与流量统计 | Senior Core Engineer + Client Engineer | `1.2` | `[x]` | 已完成 Rust Core 与 Flutter 客户端双端落地（零新增 FRB、零改动 `libs/hbb_common`）：新增 `vibe-quality-preset` / `max-bitrate-mbps` 配置键与 `OptionMessage.max_bitrate_kbps` (`optional uint32 = 20`) 协议扩展（完整纳入 `Remote`/`ViewCamera`/`Terminal`/`FileTransfer`/`PortForward`/decoding-only 作用域校验）；默认 Apple 预设为「代码清晰 4:4:4」（VP9 + I444 + `Best` + `60fps` 动态降帧 + 静态高清补帧 + `30 Mbps` 上限，I444 创建失败自动回退 4:2:0 且 `i444_fallback` 防死循环），「均衡流畅 / 极速省流」走 VideoToolbox 4:2:0；`VideoQoS` + `VpxEncoder`/`HwRamEncoder`/`AomEncoder` 支持 1 帧周期内实时生效 `1–100 Mbps` 硬封顶；1Hz `update_quality_status` 增量扩展 `speed_bps`/`rx_bytes_total`/`tx_bytes_total`/`frame_delay_ms`/`packet_loss_pct`（TCP/WSS 显式展示 `"-"` 不捏造 `0%`，增量合并防 `TestDelay` 抹空 `frm` 闪烁）；Flutter 侧落地 `vibe_quality.dart`、`VibeNetworkHud`（轻量无每帧模糊液态玻璃胶囊）与可被 Step 11 复用的 `VibeQualityPanel`（三档预设 + `1–100 Mbps` 滑块 + 实时/满载预估流量 + HUD 开关，已接入 macOS 远控显示菜单并同步串行化多步 FFI 写队列、收口 macOS 默认会话旧版 `Image Quality`/`Codec`/`i444` 冲突入口）；通过 `cargo test -p scrap --features hwcodec`（`5/5`）、`scripts/build-macos-dev.sh --release --test`（Rust `288/288` + `clipboard` `22/22` + `VibeRemote.app` Release 实包）、严格 `flutter analyze`（新增文件 0 issues / 修改文件 0 errors 0 warnings）、`flutter test --no-pub`（`+221 ~2`，含 14 项 Step 09 单测/Widget 测）以及 **Architect** 1+1 终审与外部专家审查 `APPROVE`（0 P0 / 0 P1 / 0 P2，已闭合 `P1-1` 及 `P2-1`/`P2-2`）。*未验证边界：待两台真机 Mac 联调实测 VP9 4:4:4 文字锐利度、静止停编降码率、拖动 `1–100 Mbps` 滑块实时编码响应及真实 WSS/P2P/Relay 网络下的 HUD 表现* |
| `1.6` | 多屏顶部页签、独立窗口拖出分离与 HiDPI 自动适配 | Senior Core Engineer + Client Engineer | `1.4` | `[ ]` | 顶部多屏页签 + 快捷键切屏 + 页签拖出独立窗口（多屏对多屏）；连接时支持一键匹配 HiDPI 逻辑分辨率，断开自动还原原分辨率 |
| `1.7` | 悬浮球「控制中心」与置顶小窗模式（PiP） | Senior Client Engineer | `1.5`, `1.6` | `[ ]` | 替换零散顶栏为可拖贴边悬浮球（`Ctrl+Opt+G` 显隐）与 5 组控制中心；实现 `Opt+G` 置顶悬浮小窗模式（盯远程 AI 进度），双击/热键秒回大窗 |
| `1.8` | Mac ↔ Mac 快捷键透传、自定义热键与双向富剪贴板 | Senior Core Engineer + Client Engineer | `1.7` | `[ ]` | 系统快捷键透传独立开关（覆盖 `Cmd+Tab`、`Cmd+Space`、`Cmd+~` 并攻克 `Ctrl+方向键`）+ 自定义远控功能热键 + 全屏焦点恢复 + 文本/截图/文件双向剪贴板 |
| `1.9` | 工位安全防窥（隐私屏 + 自动静音 + 断开锁屏）与防睡眠保活 | Senior Core Engineer | `1.2` | `[ ]` | 隐私屏开启时联动被控端静音，严格按 `turn_off_before_lock` 时序断开自动锁屏；内置防系统休眠断言；过 **Architect** 阶段终审 |
| `1.10` | 控制中心集成一键端口转发 & 辅助终端 & 双向文件传输 | Senior Client Engineer | `1.3`, `1.7`, `1.8`, `1.9` | `[ ]` | 将常用端口（`3000`/`5173`/`8080`）一键转发到本地浏览器、一键弹辅助终端与文件传输窗口收口到极简入口，完成 Mac MVP 签名公证 `.dmg` 验收 |

---

## Phase 1.5 · macOS 手动虚拟屏（可选进阶）

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `1.11` | macOS `CGVirtualDisplay` 动态创建虚拟扩展屏 | Senior Core Engineer + Client Engineer | `1.6`, `1.9` | `[ ]` | 远控顶部 `+` 按钮按需创建/销毁 macOS 虚拟屏，支持把浏览器拖到独立虚拟屏且与物理主屏隐私黑屏兼容；无硬件欺骗器时亦可合盖/扩展工作空间 |

---

## Phase 2A · iOS / iPadOS 端编译与 TestFlight 首版

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `2.1` | iOS 交叉编译链与 `release-ios-testflight.sh` 自动化流水线 | Senior Client Engineer + Core Engineer | `1.2` | `[ ]` | 跑通 Rust iOS `arm64` 静态库与 `flutter build ipa`，落地 `--dry-run` Cloud Signing 预检脚本并完成首次 TestFlight 内部包发布 |
| `2.2` | iOS 极简设备卡片首页与会话无缝接力 | Senior Client Engineer | `2.1`, `1.4` | `[ ]` | 复用阿里云设备列表，iPhone/iPad 一键免密连入公司 Mac 桌面 |

---

## Phase 2B · iOS 端 Vibe Coding 交互深度打磨

| 任务 ID | 任务名称 | 负责角色 | 前置依赖 | 状态 | 核心交付与验收标准 |
|---------|----------|----------|----------|------|--------------------|
| `2.3` | 双触控模式（鼠标指针 / 屏幕触控）+ 外接键鼠直通 | Senior Client Engineer | `2.2` | `[ ]` | 打磨 iPhone 默认高精度相对光标触控板手势（单点/双指右键/双指滚轮/捏合缩放/拖拽），支持 iPad 切触控或直连 Magic Keyboard |
| `2.4` | 手机友好 HiDPI 分辨率自适应与软键盘防遮挡 | Senior Core Engineer + Client Engineer | `2.3`, `1.6` | `[ ]` | iOS 连入时自动向 Mac 请求手机友好 HiDPI 分辨率，断开自动还原；软键盘弹出时远程光标区域自动平移居中不遮挡 |
| `2.5` | 语音 / 中文 Prompt 直发框与自定义开发组合键条 | Senior Client Engineer | `2.3` | `[ ]` | 落地可折叠底部胶囊栏：原生 iOS 键盘/语音听写整段输入 → 一键粘贴/发送至远程 AI 对话框；预置并支持自定义 2–4 键开发组合键 |
| `2.6a` | 一键端口转发应用内 Safari 真机测 H5 + 迷你网络角标（Step 18） | Senior Core Engineer + Client Engineer | `1.5`, `2.3`, `2.4` | `[ ]` | 解锁 Rust iOS 端口转发并做独立轻量隧道隔离（不误杀主远控页），通过应用内 `SFSafariViewController` 前台真机测 H5 防后台挂起；顶部迷你角标展示路由/RTT/流量 |
| `2.6b` | iOS 系统级画中画（PiP）悬浮盯构建进度（Step 19 · 独立攻坚） | Senior Client Engineer + Core Engineer | `2.6a` | `[ ]` | 经 **Architect** 架构评审后接入 iOS 帧旁路至原生 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController`，配合后台音频保活与后台暂停 Flutter 绘制防崩 |
