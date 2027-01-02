# VibeRemote · 项目工作指令

## 项目定位

**VibeRemote**（基于 RustDesk Fork 深度定制）是一款面向 **macOS（主控/被控）、iOS / iPadOS（纯控制端）与 Android 9+（控制端 + 按需远程协助被控端）** 的完整图形视频流个人远程桌面，专为 Vibe Coding（IDE 编程 + 浏览器实时预览调试）与家人 Android 手机远程帮扶打造：
- 仅面向 **macOS**（主控/被控）、**iOS / iPadOS**（纯控制端）及 **Android 9+ (`arm64-v8a`)**（控制端 + 按需开启的远程协助被控端）；明确不做 Windows / Linux 适配、不做 iOS 被控端，不做 144Hz 游戏串流、手柄/摇杆、远程打印、摄像头、语音通话、白板与遗留 Sciter UI。
- 主打 4:4:4 代码清晰（VP9 I444 + 静态补帧）与原生零拷贝硬件管线（Apple VideoToolbox ↔ Metal、Android NDK `AMediaCodec` ↔ GLES 3.0 + I444 GPU 直出及 `VirtualDisplay → MediaCodec Surface` 被控硬编）、多屏独立窗 / 虚拟屏 / 置顶小窗与移动端 PiP、原生 Mac 快捷键透传、全场景 P2P 打洞（`L0–L5` + `VRV1`/`VRI1`/`VRF1` + Tailscale 复用）、跨 Mac 键鼠共享与联动作息，以及工位防窥黑屏 + 静音 + 断开锁屏。

## 真相源（SSOT）

- **任务排期与执行图（唯一任务 SSOT）**：[`docs/outline.json`](docs/outline.json)（`docs/viberemote/{outline,roadmap,execution-plan}.md` 仅为早期只读归档，不再维护）
- **产品需求总纲**：[`docs/viberemote/PRD.md`](docs/viberemote/PRD.md)
- **性能与画质防劣化基准（硬门禁）**：[`docs/viberemote/anti-regression-benchmark-spec.md`](docs/viberemote/anti-regression-benchmark-spec.md)（当前锁定基线 `docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`）
- **阿里云三项目零侵入隔离规范与运维留证**：[`docs/viberemote/infra/aliyun-resource-spec.md`](docs/viberemote/infra/aliyun-resource-spec.md) · [`docs/viberemote/infra/deployment-log.md`](docs/viberemote/infra/deployment-log.md)
- **专项技术与 UI 规格**：`docs/viberemote/` 下的 `p2p-traversal-spec.md`、`low-latency-spec.md`、`video-resilience-spec.md`、`client-excellence-spec.md`、`keyboard-fidelity-spec.md`、`input-resilience-spec.md`、`privacy-mode-resilience-spec.md`、`session-takeover-spec.md`、`user-system-spec.md`、`auto-update-spec.md`、`i18n-spec.md`、`ios/`、`android/`、`input-share/`、`desk-sync/`、`tailscale-reuse/`、`vip-pass/`、`design/`

## 技术栈与代码布局

- **`src/` & `libs/base/` & `libs/scrap/`**：Rust 核心 + 原生多媒体桥接（Apple ObjC++/Metal：`macos.mm`、`macos_vt_zerocopy.mm`、`macos_sck.mm`、`apple_vt_decoder.mm`；Android NDK `AMediaCodec` / JNI）。客户端配置键统一收口在 `libs/base/src/config/keys.rs`；Rust 单元测置于同文件 `#[cfg(test)]`。
- **`flutter/`**：Flutter 客户端（`lib/desktop/` 为 macOS，`lib/mobile/` 为 iOS/iPadOS 与 Android 共享移动端，`lib/common/` 与 `lib/models/` 为共享层）。Dart 测试统一放在 `flutter/test/*_test.dart`（CI 仅扫描该目录）。
- **`deploy/`**：阿里云 ECS `vr` 隔离栈（`docker-compose.yml`、`hbbs`/`hbbr`/`nginx`/`api` Python 3.12 + FastAPI + PG 18）及 macOS DMG / iOS TestFlight / Android APK / Portal 发布与回滚脚本。
- **`portal/`**：官网静态下载站（Vite + TypeScript + CSS，发布至私有 OSS + CDN）。
- **`scripts/`**：本地开发构建脚本（`build-macos-dev.sh`、`build-ios-dev.sh`、`build-android-dev.sh`）与防劣化跑分门禁（`run-anti-regression-bench.sh`、`check-anti-regression.py`）。

## 硬不变量（Hard Invariants）

1. **阿里云共享宿主机双项目零侵入隔离（P0）**
   - 本项目专属边界严格锁定：`/opt/vr`、Compose 项目 `vr`、镜像 `vr/*`、独立网桥 `vr_web`（`172.32.0.0/16`）、宿主机端口 `9443/tcp` 与 `21115–21117`、容器总内存上限 ≤ `576 MB`、子域 `vr.<BASE_DOMAIN>` 与 `viberemote.<BASE_DOMAIN>`。
   - **严禁触碰或引用**同机既有生产项目 **`YangLao`**（`/opt/yanglao`、`yanglao/*`、`yanglao_prod`、`albumstudio_app`、Redis DB `5`、`172.28.0.0/16`、端口 `80`/`443`）与 **`SunnyNest (CIT)`**（`/opt/cit`、`cit/*`、`cit_prod`、`cit_app`、`172.30.0.0/16`、端口 `8443`）；严禁执行无项目过滤的 `docker system/network/volume prune`。
2. **公开 Fork 零敏感信息入库与访问控制（P0）**
   - 本仓库为开源 Fork，**严禁将真实公网 IP、阿里云实例 ID、域名凭据、数据库/管理员口令、API Token、SSH/TLS/`id_ed25519` 私钥、Apple Team ID / `.p8` / `LocalSigning.xcconfig`、Android `.jks` / `.keystore` / `key.properties` 提交进 Git 或打印至日志/输出**；真实凭据仅存于 `.gitignore` 忽略且权限 `0600` 的本机文件（`deploy/config.local.env`、`deploy/.env.*`、`deploy/vibe-build.local.env`、`deploy/keys/`、`deploy/secrets/`、`flutter/android/key.properties`）。
   - `hbbs` / `hbbr` 强制 `-k _` 验签；`vr/api` 禁止开放公网无控注册、敏感校验须使用常量时间比较；iOS/macOS 生产包严格遵守 Apple ATS（禁 `NSAllowsArbitraryLoads = true`），Android 通过 `network_security_config.xml` 全局禁明文 HTTP（仅放行本机回环 `127.0.0.1`/`localhost` 供端口转发预览）。
3. **Rust / Tokio 与高频日志铁律**
   - 生产代码禁止 `unwrap()` / `expect()`（仅允许测试及互斥锁防中毒），统一使用 `Result` + `?` 或显式降级，绝不静默吞错。
   - 严禁创建嵌套 Tokio Runtime，严禁在异步代码中调用 `block_on()`、`std::thread::sleep()` 或持锁跨 `.await`；阻塞任务走 `spawn_blocking` 或专用线程。
   - 每帧、每包、每输入事件等高频路径严禁无节流 `debug!`/`info!`，必须用 `log::trace!` 或 `hbb_common::throttled_log!`；同 crate 导入合并为单条 `use`。
4. **零新增 FRB & 最小底座侵入**
   - **严禁向 `src/flutter_ffi.rs` 新增 FRB 导出，严禁日常运行 `flutter_rust_bridge_codegen`**；跨层通信优先复用既有 `main/session_{get,set}_common`、`push_*_event`、`MethodChannel` 或独立 `#[no_mangle] pub extern "C"` ABI。
   - **默认零改动 `libs/hbb_common` 子模块**；Rust 定制逻辑尽量以独立模块与薄钩子增量挂载，避免不必要地重塑上游共享路径。
5. **性能与画质防劣化铁律（命中性能敏感面时强制）**
   - 凡触及传输/KCP/FEC/队列/拥塞控制、采集/编解码/码控/缩放、视频画布渲染或高频输入，交付前必须运行：
     `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`（适用 `L3` 时运行 `python3 scripts/check-anti-regression.py --baseline <l3_base.json> --current <l3_cur.json> --layers l3`）并附 Markdown Diff 与退出码。
   - **三态退出码协议**：仅 **`exit 0`（`ALL GATES PASS`）** 可放行；`exit 1` 硬阻断；`exit 2`（`HEVC_REALTIME_TIER_SHIFT`）绝不当 PASS，须待稳态重跑同档对比。未经用户明确批准严禁 `--write-baseline` 或放宽阈值。
6. **macOS 原生安全状态机**
   - 隐私屏开启联动被控端静音；断开锁屏必须遵循 `turn_off_before_lock` 先退隐私屏恢复 Gamma 与音量再锁屏；异常退出/断连经 `Drop` 或静默钩子兜底恢复 Gamma 表与原 HiDPI 分辨率，防止锁死本地 Mac；隐私黑屏必须保留本机应急逃逸热键 **`⌃⌥⌘Esc`** 且 `MacSetPrivacyMode` 统一主队列加锁，支持同设备鉴权重连原子交接所有权。
   - 全屏系统快捷键透传必须保留明确本地逃逸热键（如 `⌃⌥Esc`）；防休眠 `IOPMAssertion` 须在停服或退出时释放。
7. **Flutter 双静态守卫与用户视角文案红线**
   - UI 100% 中英双语走强类型 `VibeL10n`（`flutter/lib/common/vibe_l10n/`，禁改 50+ 上游 `src/lang/*.rs`），必须通过 `vibe_l10n_guard_test.dart`。
   - 远控视频画布之上严禁每帧重算的 `BackdropFilter`，禁止回引旧 RustDesk UI 样式，必须通过 `vibe_legacy_ui_guard_test.dart`。
   - 所有用户可见文案必须严格站在最终用户心智，严禁泄露底层架构术语、PRD 自我解释文案或跨平台张冠李戴（如在 Android 展示 iOS/Safari/TestFlight 字样）。
8. **严守平台边界与 KISS**
   - 严禁引入 Windows / Linux 适配、游戏串流相关代码、语音通话（含 Android `FOREGROUND_SERVICE_MICROPHONE`）或非必要第三方依赖；iOS 仅作为纯控制端；Android 被控端（远程协助）必须保持**默认关闭、按需引导授权**（严禁未开启时申请录屏/无障碍权限，严禁引入开机自启强弹）；严禁调用会修改全局 Flutter SDK 或踩踏 `arm64-osx` vcpkg 依赖的上游 `flutter/build_ios.sh` / `flutter/build_android_deps.sh`。

## 常用验证命令

```bash
# Rust 核心单测与编译检查
cargo test --offline -p base && cargo test --offline --lib
cargo check --offline --bin service

# Flutter 静态分析、全量单测与双静态守卫
(cd flutter && flutter analyze --no-pub && flutter test --no-pub)

# macOS / iOS / Android 本地开发构建与预检
./scripts/build-macos-dev.sh --release --test
./scripts/build-ios-dev.sh --check
./scripts/build-android-dev.sh --check

# 防劣化跑分门禁（命中性能敏感面时必跑）
./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json

# 服务端 API 单测 / 官网前端校验
pytest deploy/api/tests/
(cd portal && npm run check)
```

## 项目专属 Skills 与交付纪律

- **发布与部署**：执行 ECS 服务端发布、macOS DMG 签名公证、官网 OSS/CDN 发布、iOS TestFlight 发版、回滚或续证书前，先加载项目专属 Skill **`release`** 或 **`testflight-release`**（位于 `.opencode/skills/`）。
- **云端与发版安全闸**：任何改变线上状态或外部平台的命令（`--apply`、TestFlight 上传、ECS 部署、OSS/CDN 发布）必须默认先跑 `--dry-run`，仅在用户明确授权后方可执行 `--apply`。
- **版本控制红线**：严禁执行 `git add` / `git commit` / `git push`（提交权始终归用户）；参考同机其他本地仓库时严格只读，绝不改动其文件。
