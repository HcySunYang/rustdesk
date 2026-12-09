# VibeRemote 分步研发执行计划（AI Agent 方向引导手册）

> **文档定位**：本手册用于为 AI Agent **引领方向、锁定架构边界与验收目标**（Step 01 → Step 20）。
> **编写原则**：只写经代码实证确认的**正确方向、关键边界、红线约束与行为级验收标准**，**不列伪代码、不写死行号或实现级函数签名**——每个 Step 开工前，由执行该步的 Agent 现场阅读对应真实源码，再落地具体实现。
> **关联真相源**：[roadmap.md](./roadmap.md)（任务状态 SSOT）· [PRD.md](./PRD.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [portal-launch-spec.md](./infra/portal-launch-spec.md) · [macos-ui-spec.md](./design/macos-ui-spec.md) · [legacy-ui-cleanup-spec.md](./design/legacy-ui-cleanup-spec.md) · [portal-ui-spec.md](./design/portal-ui-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 0. 全局执行纪律（AI Agent 每次开干必读）

1. **先读真码再动手**：严格按 Step 顺序一次推进 1 步；开始每一步前先阅读对应的真实源码与参考文档，不照搬文档中的概念词当现成 API。
2. **四大绝对红线（P0）**：
   - ⛔ **严禁自动 `git add / commit / push`、严禁擅自执行 `--apply` 阿里云变更或 TestFlight 上传**（须在人工闸门经用户明确批准）。
   - ⛔ **严禁触碰阿里云同机生产项目** `YangLao`（`/opt/yanglao`、`80`/`443`、`172.28.0.0/16`、`yanglao_prod`）与 `SunnyNest/CIT`（`/opt/cit`、`8443`、`172.30.0.0/16`、`cit_prod`），严禁无过滤 `docker system prune`。
   - ⛔ **严禁将真实敏感信息写入任何 Git 跟踪文件**（公网 IP、云实例 ID、密码、SSH/TLS/RustDesk 私钥、Apple Team ID / `.p8` / `LocalSigning.xcconfig`）。
   - ⛔ **日常开发严禁向 Flutter-Rust-Bridge 新增桥接函数或重跑 codegen**：仅在 Step 05 环境初始化阶段一次性拉取或生成 gitignored 基线桥接文件；后续跨层通信优先复用既有 JSON 事件、配置读写与平台 `MethodChannel`，必要时走独立 C ABI。
3. **审查防内卷**：需要 Architect 评审的节点最多 `1 轮主审 + 1 轮整改核验`，0 遗留 P0 即结项。
4. **给 AI Agent 下达下一步的标准口令**：
   > 「请阅读 `docs/viberemote/execution-plan.md` 中的 **Step XX** 及对应参考文档，先核查当前仓库真实代码再完成开发与验证，汇报变更清单、验证结果、回归面与未验证边界，并更新 `docs/viberemote/roadmap.md`。」

---

## 全景执行路线图（5 阶段 · 20 步）

| 阶段 | 包含步骤 | 对应 Roadmap | 核心里程碑产物 | 预计 AI 协同人日 |
|---|---|---|---|---:|
| **阶段一 · 云端隔离与网络破冰** | Step 01 – Step 04 | `0.1` – `0.4` | ✅ 已上线：阿里云 `vr` 私有中继 + WSS `9443` + 设备簿 API 上线，双项目零影响 | 2.8 – 3.5 |
| **阶段二 · macOS 编译与私有签名** | Step 05 – Step 07 | `1.1` – `1.3` | ✅ 已完成：Apple Silicon 原生构建、私有配置固化、Developer ID 签名公证 `.dmg` 首通 | 2.0 – 3.8 |
| **阶段三 · macOS 主力体验（UU 平替）** | Step 08 – Step 14 | `1.4` – `1.10` | ✅ 代码与首版公证 `.dmg` 已交付（进入双 Mac 真机实测验收） | 7.7 – 11.5 |
| **阶段四 · iOS / iPadOS 实用版** | Step 15 – Step 18 | `2.1` – `2.5`, `2.6a` | ⏸️ **暂缓**（`2026-12-05` 用户决策：当前仅关注 macOS 端，手机端延后） | 5.8 – 8.8 |
| **阶段五 · 高阶选配攻坚（不卡主线）** | Step 19 – Step 20 | `2.6b`, `1.11` | Step 19 iOS PiP 随阶段四暂缓；Step 20 macOS `CGVirtualDisplay` 按需推进 | 5.5 – 8.5 |

> **关键降维决策**：
> - 将 iOS 端拆分为 **Step 18（应用内 Safari 测 H5）** 与 **Step 19（系统级 PiP）**，不让原生 PiP 阻塞 TestFlight 实用版。
> - 将 macOS 软件虚拟屏排至 **Step 20**；前期公司 Mac 合盖直接用 ¥15 Type-C 4K HiDPI 欺骗器即可稳跑。

---

## 阶段一 · 云端隔离基础设施与微软中国网络破冰（Phase 0）

### Step 01 · 阿里云宿主机余量核验与公司/家庭网络路由实测
- **对应 Roadmap**：`0.1` ｜ **负责角色**：`VibeRemote Senior Core Engineer` ｜ **人工闸门**：用户在公司网 & 家庭网实测
- **前置依赖**：无
- **参考文档**：`docs/viberemote/infra/aliyun-resource-spec.md`、`docs/viberemote/PRD.md` 第 5 章
- **目标与已确认方向**：
  1. 只读盘点既有阿里云 ECS 剩余内存（确保可安全容纳 `vr` ≤ 576 MB 上限）、磁盘、运行中容器及带宽计费模式，绝不改动任何线上资源。
  2. 在**微软中国公司网**与**家里宽带/5G** 分别实测到阿里云的 RTT、丢包，以及 **`21116/udp`**、**`21115–21117/tcp`** 和 **`9443/tcp`** 的端口可达性。
  3. 根据实测结果锁定网络拓扑分支（**已确认开源 `hbbs` 边界**：原版开源 `hbbs` 仅在 `21116/udp` 接受被控端注册，且其 WS 通道不响应在线状态查询）：
     - **分支 A（`21116/udp` 可达且 RTT ≤ 120ms）**：被控端走原生注册；若控制端走 WSS `9443`，在线态由 Step 03 `vr/api` 心跳兜底（或补齐 WS 在线查询）。
     - **分支 B（公司网封禁 `21116/udp`，仅 `9443/tcp` 可达）**：不可按“小补丁”低估原版开源 `hbbs` 改造量（需完整持久 WS 推送表与保活续期），需先评估定制信令服务、官方 Pro 或独立隧道方案再进入 Step 02。
     - **分支 C（连 `9443` 亦受限或绕海外 RTT > 150ms）**：增配海外/香港按流量轻量中继节点独占 `443`，**绝不触碰原 ECS 的 `443`**。
- **验收标准（DoD）**：
  - [ ] 输出脱敏巡检与路由决策留证至 `docs/viberemote/infra/`（0 真实 IP / 实例 ID）；
  - [ ] 明确锁定分支 A / B / C，指导 Step 02 选型。

---

### Step 02 · `deploy/` 零侵入编排脚本、WSS 网关与安全模板
- **对应 Roadmap**：`0.2` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + **`VibeRemote Architect`（必审）**
- **前置依赖**：Step 01
- **参考文档**：`docs/viberemote/infra/aliyun-resource-spec.md`、`.github/skills/release/SKILL.md`、`.github/instructions/security.instructions.md`
- **目标与已确认方向**：
  1. 严格在 `vr` 隔离命名空间下编排 `deploy/docker-compose.yml`（`/opt/vr`、网桥 `172.32.0.0/16`、端口 `9443` + `21115–21117`、四容器总内存硬上限 ≤ 576 MB、日志轮转、`hbbs`/`hbbr` 强制公钥验签 `-k _`）。
  2. 配置 `deploy/nginx/` 监听 TLS `9443` 承载 `/ws/id`、`/ws/relay`、`/api/*` 与 `/health`（`/ready` 固定返回 `404`；WebSocket 代理配置长超时、关闭缓冲，并显式覆写 `X-Real-IP` 为真实来源 IP）。
  3. 仅提交 `.example` 占位模板；`prepare-cloud.sh`、`deploy.sh`、`rollback.sh` 默认 `--dry-run`，内置禁止触碰 `YangLao` / `CIT` 的静态硬断言及发布前后双项目只读基线探针。
- **验收标准（DoD）**：
  - [ ] 脚本语法检查、Compose 校验与本地 `--dry-run` 静态断言全绿；
  - [ ] **通过 `VibeRemote Architect` 零侵入与防泄密独立评审（0 P0）**。

---

### Step 03 · 个人设备簿极简 API 服务（`vr/api`）
- **对应 Roadmap**：`0.3` ｜ **负责角色**：`VibeRemote Senior Core Engineer`
- **前置依赖**：Step 02
- **参考模块**：`src/hbbs_http/`、`flutter/lib/models/ab_model.dart`、`flutter/lib/models/user_model.dart`
- **目标与已确认方向**：
  1. 在 `deploy/api/` 以轻量栈（如 Rust `axum` 或 Python `FastAPI` + SQLite 挂卷，零 RDS 依赖，内存远低于 128 MB 限额）实现单人专属设备簿 API，**彻底关闭公开注册**，口令校验采用常量时间比较。
  2. **采用上游已验证的 `LegacyAb` 极简协议路线**：覆盖客户端必需的登录/鉴权/登出、设备簿读写与别名同步、系统信息上报与心跳，让客户端自然回退到简洁旧版地址簿接口（避免实现整套多租户共享地址簿与群组接口）；如分支 A 控制端走 WSS，同步基于心跳透出设备在线状态。
  3. 编码前现场核查客户端对 `/api/ab/personal`、`/api/login-options`、`/api/ab`（二次 JSON 编码格式）与 `/api/sysinfo`（纯文本响应校验）的真实解析逻辑。
- **验收标准（DoD）**：
  - [ ] 覆盖鉴权、错误口令拒绝、注册关闭与核心协议端点的单元测试全部通过；
  - [ ] 容器镜像可构建且实测内存远低于限额，与真实客户端反序列化 100% 兼容。

---

### Step 04 · 首次阿里云隔离上线与双项目零影响验收
- **对应 Roadmap**：`0.4` ｜ **负责角色**：`VibeRemote CTO` + `VibeRemote Senior Core Engineer` ｜ **🛑 人工授权闸门**：必须经用户明确批准方可执行 `--apply`
- **前置依赖**：Step 02、Step 03
- **参考文档**：`.github/skills/release/SKILL.md`
- **目标与已确认方向**：
  1. 用户在本机填充被 `.gitignore` 忽略的 `deploy/config.local.env` 与 `deploy/.env.prod`（`0600` 权限）。
  2. 先跑 `--dry-run` 预检，经用户明确批准后再执行 `--apply` 完成 DNS、安全组增量放行、DNS-01 ECC 证书签发（不占 80 端口）与 `vr` 四容器启动。
  3. 验收 `vr` 公网 HTTPS/WSS 与原生端口可用，同时确认 `YangLao` 与 `SunnyNest(CIT)` 双项目基线探针零变化。
- **验收标准（DoD）**：
  - [ ] `vr` 四容器全部健康且总内存 ≤ 576 MB；
  - [ ] `YangLao` 与 `SunnyNest(CIT)` 部署前后容器状态与 `/health` 零变化；
  - [ ] 脱敏上线留证写入 `docs/viberemote/infra/` 台账。

---

## 阶段二 · Mac 端基础编译、私有固化与签名跑通（Phase 1A）

### Step 05 · macOS 本地编译链首通（Apple Silicon 基线）
- **对应 Roadmap**：`1.1` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **前置依赖**：无（可与 Phase 0 错峰并行）
- **参考文件**：`Cargo.toml`、`build.py`、`flutter/pubspec.yaml`、`.github/workflows/flutter-build.yml`、`.github/workflows/bridge.yml`、`.github/patches/`
- **目标与已确认方向**：
  1. 完成仓库与原生依赖初始化：拉取 `libs/hbb_common` 子模块、准备好锁定版本的 `vcpkg` 及仓库 overlay 依赖（macOS 与后续 iOS 编译强依赖），并一次性获取或生成 6 个被 `.gitignore` 忽略的基线 Flutter-Rust-Bridge 文件（此后严禁日常重跑 codegen）。
  2. 对齐上游 Apple Silicon 构建基线：统一升级仓库各处 macOS 部署目标至 `12.3`（ScreenCaptureKit 音频采集与现代 Flutter 必需）、锁定统一的 Flutter SDK 版本并关闭 SwiftPM（将上游 3.44 兼容性补丁固化到 Fork，避免重复跑依赖 GNU `sed` 的补丁脚本），预检 Rust ≥ 1.81 与 NASM 2.x。
  3. 对齐仓库既有 `build.py` 的 macOS 构建与打包链路（完整特性集含 `flutter`、`hwcodec`、`unix-file-copy-paste`、`screencapturekit`，同步编出 `service` 二进制与 arm64 动态库，避开 Apple Silicon 上已废弃的 Sciter 路径），封装为可复用的本机开发构建脚本 `scripts/build-macos-dev.sh`。
- **验收标准（DoD）**：
  - [x] Rust 库、静态检查与 Flutter macOS 应用均可一键编译通过（`scripts/build-macos-dev.sh --release --test` 全绿 + Architect 复核 `APPROVE`）；
  - [x] 本机启动 App 正常渲染、无动态库缺失或崩溃，基线桥接文件保持 gitignored。

---

### Step 06 · 私有服务器构建期注入与免确认安全直连
- **对应 Roadmap**：`1.2` ｜ **负责角色**：`VibeRemote Senior Core Engineer`
- **前置依赖**：Step 04、Step 05
- **参考模块**：`src/common.rs`、`libs/base/src/config/keys.rs`、`src/rendezvous_mediator.rs`、`src/server/connection/`
- **目标与已确认方向**：
  1. 在新模块 `src/vibe_config.rs` 集中读取构建期环境变量并挂载到 RustDesk 既有的启动默认配置初始化入口（同时覆盖桌面、iOS 与服务端；不动仅解析旧 `.exe` 文件名的 `custom_server.rs`），并同步初始化应用名 `APP_NAME`（确保 Step 07 改名 `VibeRemote.app` 后本地被控服务 IPC 鉴权一致），未注入时安全回退，严禁任何真实域名或公钥入库。
  2. **已确认的配置与协议边界**（编码前逐项对照 `keys.rs` 与 `hbb_common` 配置桶）：
     - 严格区分全局默认配置与本地默认配置（例如中继快速回退延迟、关闭群组面板、非官方域名显式开启 UDP/WebRTC 打洞均归属本地配置，中继延迟单位为**秒**）；
     - **WSS 与被控端注册防互斥**：Mac 端控制端与被控端共用同一全局 WSS 开关，开源 `hbbs` 拒收 WSS 被控端注册——分支 A（`21116/udp` 可达）下默认关闭全局 WSS 开关并预注 WebSocket 端口 `9443`；若需同机既作被控端走 UDP 注册又作控制端走 WSS 出站，需明确解耦两端开关；启用 WSS 时服务器地址仅填纯域名、API 地址以 `https://` 开头，**严防默认省略端口直打同机 `YangLao` 的 `443`**；
     - 个人免弹窗安全直连通过「密码认证模式 + 强固定密码 + 个人设备 ID 白名单」落地（如启用 2FA 再配合受信任设备免重复验证码）。
- **验收标准（DoD）**：
  - [x] 单元测试覆盖构建期注入、未注入回退、端口与回退时间解析及用户本地覆盖优先级（`cargo test --lib` `283/283` + Architect 1+1 终审 `APPROVE`）；
  - [ ] 双 Mac 验证免手输服务器/公钥注册至阿里云 `vr`，免弹窗安全直连，`git diff` 0 敏感信息（`2026-12-05` 已在本机配齐 `deploy/vibe-build.local.env` 并编译固化进 `VibeRemote.app` 的 `liblibrustdesk.dylib` 与 `service`，`git status` 0 敏感信息；待两台真机 Mac 装包实测）。

---

### Step 07 · macOS Apple Developer ID 签名、公证与 `.dmg` 流水线
- **对应 Roadmap**：`1.3` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：Step 05
- **参考文件**：`.github/skills/release/SKILL.md`、`.github/scripts/sign-macos-app.sh`、`flutter/macos/Runner.xcodeproj/`、`flutter/macos/Runner/`
- **目标与已确认方向**：
  1. 彻底清理 macOS Xcode 工程在 **Project 级与 Target 级** 硬编码的上游签名标识、Team ID 与 Bundle ID，统一改为通过 `.xcconfig` + gitignored `LocalSigning.xcconfig`（已加入 `.gitignore`）注入专属 Bundle ID 与应用品牌名（并同步清理残留 URL Scheme、与 Step 06 的 Rust `APP_NAME` 及打包脚本中的 `.app` 路径保持一致）。
  2. 复用上游由内而外逐层签名范式（先签内嵌动态库、Framework 与 `service`，再签主 `.app`，不使用已弃用的 `--deep` 签名），保持非沙盒 + Hardened Runtime + 严格 ATS。
  3. 落地 `deploy/release-macos-dmg.sh`（默认 `--dry-run` 预检证书/配置/无硬编码，`--apply` 才执行签名、打包 `.dmg`、公证与装订）。
- **验收标准（DoD）**：
  - [x] `git check-ignore -v` 确认本地签名配置文件被忽略，`--dry-run --require-signing` 预检全绿（`0 failure(s), 0 warning(s)` + **Architect** 1+1 终审 `APPROVE`）；
  - [x] 已完成一次 `--apply` 产出正式公证包 `deploy/out/VibeRemote-1.5.3-arm64.dmg`（`34 MB`）：`codesign --verify --deep --strict`、`xcrun notarytool submit --wait`（`Accepted`）、`xcrun stapler staple/validate` 与 `spctl`（`.dmg` 及只读挂载 `VibeRemote.app` 均 `accepted`）全通过（覆盖升级后 macOS 三项系统权限留存待后续发版二次覆装验证）。

---

## 阶段三 · Mac 端核心体验（对标 UU 远程 + Figma `M01`–`M05` · Phase 1B）

### Step 08 · VibeGlass 主题令牌层 + 极简「我的设备」首页（`M01` / `M01-Dark`）与权限自检
- **对应 Roadmap**：`1.4` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：Step 06
- **参考文件**：`docs/viberemote/design/macos-ui-spec.md`（Figma `D01` / `M01` / `M01-Dark`）、`docs/viberemote/PRD.md` 4.1 & F1.1、`flutter/lib/desktop/pages/desktop_home_page.dart`
- **目标与已确认方向**：
  1. 落地 `VibeGlass` Light / Dark 双色主题令牌与液态玻璃基础组件（卡片、胶囊、主 CTA、键帽），对齐 Figma `M01` / `M01-Dark` 双栏「星港工作台」（我的设备卡片流 + 4 个快捷入口、右上角被控总开关、左下角三项 macOS 权限实时绿/红灯自检），彻底裁剪游戏、营销与陌生人远程协助等旧入口。
  2. **已确认架构红线**：
     - 桌面主窗口根状态承载了全局多窗口 IPC 路由枢纽、服务状态注册与深度链接监听——重构视觉层时**必须完整保留或抽离该基础设施**，严禁破坏子窗口、终端、文件传输与多屏分离通信；
     - macOS 三项权限自检已有现成 FFI，无需新增桥接；
     - 未建连前设备卡片展示真实可用数据（别名/主机名、平台、在线态与 `vr/api` 元数据），不伪造未连接前的单设备延迟或实时分辨率；若启用 WSS，确保消费 `vr/api` 心跳在线态且不被开源 `hbbs` 超时查询覆写为离线。
- **验收标准（DoD）**：
  - [x] `flutter analyze` 与首页核心组件 Widget 测试通过（5 项新增文件严格 `flutter analyze` 0 issues、`flutter test --no-pub` `207` 全绿含 14 项 Step 08 单测/Widget 测，已闭合 **Architect** 终审与外部专家审查 `P1-1`/`P2-1`）；
  - [ ] 本机启动视觉对齐 Figma `M01`/`M01-Dark`，主/子窗口及快捷工具路由全部正常（已完成 `VibeRemote.app` Release 实包编译与 5s GUI 进程存活零崩溃/零刷屏烟测；待用户本机交互启动 `./scripts/build-macos-dev.sh --run` 肉眼走查 Light/Dark 质感并点击 4 个快捷入口实测真实子窗口路由）。

---

### Step 09 · 视频流「代码清晰 4:4:4」预设 + 自定义码率上限 + 流量统计 + 常驻网络 HUD
- **对应 Roadmap**：`1.5` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **前置依赖**：Step 06
- **参考模块**：`libs/scrap/src/common/`、`libs/base/protos/message.proto`、`src/server/video_qos.rs`、`src/server/video_service/`、`src/client/`、`flutter/lib/models/model.dart`
- **目标与已确认方向**：
  1. **三档画质预设方向（基于真实编解码约束）**：
     - **代码清晰 4:4:4（默认）**：走软件 VP9 + I444 真彩采样 + 静态高清补帧 + 60fps 动态降帧（VideoToolbox 硬编当前仅支持 4:2:0；静态停编可显著降低 CPU 与流量，I444 不可用时干净回退）；
     - **均衡流畅 / 极速省流**：走 VideoToolbox 硬编解（H.265/H.264 4:2:0），分别匹配 60fps 流畅浏览与 30fps 弱网省流。
  2. **跨端码率上限与流量遥测（零新增 FRB）**：
     - 通过现有客户端 → 被控端选项协议扩展绝对码率上限（`1–100 Mbps`），并保证控制端滑块调整实时下发至被控端 QoS 生效；
     - 复用既有 1Hz 质量状态推送与连接就绪事件，在客户端会话层累计总收发字节数，为控制中心与常驻液态玻璃网络 HUD 提供真实流量、延迟、帧率与路径类型（无底层丢包统计的 TCP/WSS 路径显式展示 `"-"`，严禁高频打日志）。
- **验收标准（DoD）**：
  - [x] 相关 Rust QoS 单测与 Flutter 流量计算/HUD 单测通过（`cargo test -p scrap --features hwcodec` `5/5`、`cargo check --bin service`、`scripts/build-macos-dev.sh --release --test` Rust `288/288` + `clipboard` `22/22` + `VibeRemote.app` Release 实包、严格 `flutter analyze` 0 errors/0 warnings、`flutter test --no-pub` `+221 ~2` 含 14 项 Step 09 测试，以及 **Architect** 1+1 终审与外部专家审查 `APPROVE` 闭合 `P1-1` / `P2-1` / `P2-2`）；
  - [ ] 双 Mac 联调验证：默认 `4:4:4` 代码文字锐利、静止自动降码率，拖动 `1–100 Mbps` 滑块即时生效（待用户两台真机 Mac 联调实测）。

---

### Step 10 · 多屏顶部页签、独立窗口分离与 HiDPI 自动匹配/还原
- **对应 Roadmap**：`1.6` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **前置依赖**：Step 08
- **参考模块**：Figma `M02`、`src/server/display_service.rs`、`src/platform/macos.mm`、`flutter/lib/utils/multi_window_manager.dart`、`flutter/lib/desktop/pages/remote_page.dart`
- **目标与已确认方向**：
  1. **HiDPI 匹配与安全还原**：复用上游既有的分辨率记录与断开自动还原机制，补齐原显示模式 HiDPI 标志的保存与还原，确保无论正常断开还是异常掉线，被控 Mac 分辨率与缩放状态 100% 还原。
  2. **顶部浏览器式多屏页签与单连接分离**：打造极薄液态玻璃多屏页签栏（零遮挡远程 macOS 菜单栏，支持快捷键切屏与 `+` 虚拟屏入口）；复用上游已验证的「单连接多窗口会话」机制，先稳妥打通点击 `↗ 拖出独立窗` 按钮将指定屏幕独立开窗（多屏对多屏零额外中继连接），再叠加页签拖拽脱离手势。
- **验收标准（DoD）**：
  - [x] Rust 与 Flutter 检查测试通过（`cargo test --locked --lib` `295/295` 含 7 项 Step 10 单测、`cargo check --locked --bin service`、严格 `flutter analyze --no-pub` 0 errors/0 warnings、`flutter test --no-pub` `+237 ~2` 含 16 项 Step 10 单测/Widget 测、`scripts/build-macos-dev.sh --release --test` 产出 `VibeRemote.app` Release 实包且 `--version=1.5.3` 通过，以及 **Architect** 1+1 终审 `APPROVE` 与外部专家审查 `P2-1`/`P2-2`/`P2-3` 闭环）；
  - [ ] 双屏真机验证：切屏顺滑无黑屏，独立窗复用单连接且无焦点串扰，断开后被控端分辨率与 HiDPI 100% 恢复（待两台真机 Mac 双屏联调实测）。

---

### Step 11 · 星核悬浮球「控制中心」（`M03`）与置顶巡航小窗模式（`M04`）
- **对应 Roadmap**：`1.7` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：Step 09、Step 10
- **参考文件**：Figma `M03` & `M04`、`docs/viberemote/PRD.md` 4.2 & F1.5、`flutter/macos/Runner/MainFlutterWindow.swift`、`flutter/lib/desktop/widgets/remote_toolbar.dart`、`flutter/lib/desktop/pages/remote_page.dart`
- **目标与已确认方向**：
  1. **星核悬浮球 + 5 组液态玻璃控制中心**：替代旧顶栏；支持自由拖拽贴边半透明隐藏与自定义显隐热键；面板覆盖窗口模式、画面与码率流量、外设与快捷键、工位安全护盾、开发快捷工具 5 大分组。仅在面板展开时启用背景模糊，收起态零 GPU 模糊开销，保证 60fps 流畅。
  2. **置顶巡航小窗模式（`Opt+G` · 原生窗口通道方向）**：
     - 远控页运行在多窗口子 Isolate，未注册 `window_manager`——须通过主/子窗口均已注册的原生 macOS 宿主通道直接控制当前 `NSWindow`（置顶层级、无边框比例缩放、原位置尺寸保存与还原）；
     - 进入小窗前若处于全屏须先退出全屏；暂停远程键盘抓取时须使用**可逆**状态门控（确保退回大窗后键盘抓取无缝恢复，不可误用一次性销毁逻辑）。
- **验收标准（DoD）**：
  - [x] `flutter analyze` 与 Widget/状态测试通过（`scripts/build-macos-dev.sh --release --test` / `--skip-cargo --test` 全绿：Rust `301/301` 含 6 项 macOS 热键单测、`clipboard` `22/22`、严格 `flutter analyze --no-pub` 新增代码 0 issues、`flutter test --no-pub` `+260 ~2` 含 23 项 Step 11 单元/Widget 测、`VibeRemote.app` Release 实包 `codesign --verify --deep --strict` 与 `--version=1.5.3` 通过，并闭合 **Architect** 1+1 终审与两轮外部专家审查全部 `P1`/`P2`）；
  - [ ] 本机实测：60fps 远控流畅拖动悬浮球与开关面板；从窗口态与全屏态反复进出 `Opt+G` 小窗均无异常、位置与键盘焦点完整恢复（待用户本机双 Mac 真机交互实测）。

---

### Step 12 · Mac↔Mac 系统快捷键透传（含 `Ctrl+方向键`）、自定义热键与双向富剪贴板
- **对应 Roadmap**：`1.8` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **前置依赖**：Step 11
- **参考模块**：`src/keyboard.rs`、`src/keyboard/shortcuts.rs`、`flutter/lib/desktop/pages/remote_page.dart`、`flutter/lib/desktop/pages/macos_full_screen_focus_recovery.dart`、`flutter/lib/desktop/pages/desktop_keyboard_shortcuts_page.dart`、`src/clipboard_file.rs`
- **目标与已确认方向**：
  1. **复用既有键盘抓取管线，禁建第二套控制端事件钩子**：控制端 macOS 键盘拦截已在 `src/keyboard.rs` 的全局抓键线程中运行。在此管线上增量接入「系统快捷键透传」独立开关，覆盖 `Cmd+Tab`、`Cmd+Space`、`Cmd+~` 与 `Ctrl+方向键`（补齐 UU 远程缺失）。
  2. **双向热键畅通与逃逸安全阀**：远控自身功能热键（显隐悬浮球、进出巡航小窗、切屏）与本地逃逸热键（默认 `Ctrl+Opt+Esc`）必须与底层抓键层协同注册，防止开启透传后自身热键被远程吞掉或“困在全屏”；失焦、进小窗、断连或退出时自动释放抓键与修饰键。
  3. 复用上游快捷键自定义能力（避开 Cursor / VS Code 冲突），强化全屏焦点恢复，并端到端验通文本、PNG 截图与文件双向剪贴板。
- **验收标准（DoD）**：
  - [x] Rust 与 Flutter 测试通过（`./scripts/build-macos-dev.sh --release --test` 全绿：Rust `--lib` `306/306`、`clipboard` `22/22`、`cargo check --locked --bin service` 通过、严格 `flutter analyze --no-pub` 0 新增 issues、`flutter test --no-pub` `+275 ~2` 含 15 项 Step 12 单元/Widget 测、`VibeRemote.app` Release 实包 `codesign --verify --deep --strict` 与 `--version=1.5.3` 通过，并闭合外部专家审查全部 `P1-1`/`P1-2`/`P2-1` 及 **VibeRemote Architect** 1+1 整改复核 `APPROVE` 0 P0 / 0 P1 / 0 P2）；
  - [ ] 双 Mac 实测：`Cmd+Tab` / `Cmd+Space` / `Ctrl+←→` 准确透传，开启透传下小窗/悬浮球/逃逸热键均能可靠触发，截图与文件双向粘贴顺畅（待两台真机 Mac 联调实测）。

---

### Step 13 · 工位安全护盾（隐私黑屏 + 自动静音 + 断开锁屏）、防休眠保活与 Architect 终审
- **对应 Roadmap**：`1.9` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + **`VibeRemote Architect`（必审）**
- **前置依赖**：Step 06
- **参考模块**：`src/privacy_mode/macos.rs`、`src/platform/macos.rs`、`src/platform/macos.mm`、`build.rs`、`src/server/connection.rs`
- **目标与已确认方向**：
  1. **隐私屏联动自动静音**：通过 CoreAudio 补齐被控端扬声器静音能力（在构建脚本补齐系统 framework 链接）；开启隐私屏时记录原静音状态并静音，关闭隐私屏、断连或进程异常退出时精准恢复原状态；确认控制端/被控端联动协议语义清晰（不与“仅停推远程音频流”混淆）。
  2. **锁屏时序与防休眠**：严守「先退出隐私屏并恢复 Gamma → 再执行系统锁屏」时序，保留异常退出自动复位 Gamma 兜底；复用既有 macOS `WakeLock` 能力支持 0 连接待机态按设置常驻防系统休眠（允许熄屏省电）。
  3. 完成 Mac 端核心原生安全能力由 Architect 执行 1 轮阶段终审。
- **验收标准（DoD）**：
  - [x] 单元测试覆盖静音状态保存/恢复与锁屏先后顺序（`./scripts/build-macos-dev.sh --release --test` 全绿：Rust release `--lib` `317/317` 含 10 项 `privacy_mode::macos` 与 1 项 `compute_wakelock_state` 单测、`base` `22/22`、`clipboard` `22/22`、`cargo check --locked --bin service` 通过、`flutter analyze --no-pub` 新增代码 0 issues、`flutter test --no-pub` `+277 ~2`、`VibeRemote.app` Release 实包 `codesign --verify --deep --strict` 与 `--version=1.5.3` 通过）；
  - [ ] 真机实测：连入黑屏+工位静音，断开先复屏再锁屏，强杀进程后屏幕正常恢复（待用户真机 Mac 验证 CoreAudio 内置/外接音频静音恢复、手动/断连锁屏时序与控制端状态同步、`pmset -g assertions` 0 连接待机保活与 `stop-service=Y` 释放）；
  - [x] **通过 `VibeRemote Architect` 阶段终审并闭合外部专家审查全部 `P1-1`/`P2-1`（1+1 整改复核 `APPROVE`，0 P0 / 0 P1 / 0 P2）**。

---

### Step 14 · 液态玻璃开发提效弹层集合（`M05`：端口转发 / 热键 / 本机设置）→ Mac MVP 封版
- **对应 Roadmap**：`1.10` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：Step 07、Step 11、Step 12、Step 13
- **参考文件**：Figma `M05`、`src/port_forward.rs`、`flutter/lib/desktop/pages/`（端口转发 / 终端 / 文件传输）
- **目标与已确认方向**：
  1. 落地 Figma `M05` 三枚液态玻璃弹层卡：① 一键端口转发（预设 `3000`/`5173`/`8080` + 自定义端口 + 本地浏览器打开）、② 自定义功能热键（键帽录入与冲突提示）、③ 本机被控与隐私防窥设置（含防睡眠保活、合盖提示、权限快捷入口；主/备节点切换按 Step 01 分支门控——单节点场景默认折叠，不做空壳 UI）。
  2. **会话生命周期隔离原则**：内嵌在远控页的端口转发隧道出错或关闭时，必须与主桌面会话彻底隔离（绝不能触发全局断连把正在写代码的远程桌面关掉）。
  3. 将辅助终端与双向文件传输统一收口至首页设备卡与控制中心，执行 Mac 主力版 ≥ 2 小时连续 Vibe Coding 端到端验收。
- **验收标准（DoD）**：
  - [x] `flutter analyze` 与全量 `flutter test` 通过（`./scripts/build-macos-dev.sh --release --test` 全绿：Rust release `--lib` `321/321`、`clipboard` `22/22`、`cargo check --locked --bin service` 通过、`flutter analyze --no-pub` 新增代码 0 issues、`flutter test --no-pub` `+291 ~2` 含 14 项 Step 14 单元/Widget 测、`VibeRemote.app` Release 实包校验通过，并闭合内部与外部审查经 `VibeRemote Architect` 复核 `APPROVE`）；
  - [x] `2026-12-05` 已执行 `deploy/release-macos-dmg.sh --apply` 产出首版 Developer ID 签名公证包 `deploy/out/VibeRemote-1.5.3-arm64.dmg`（`34 MB`，内置阿里云 `vr` 私有配置并通过 `notarytool`/`stapler`/`spctl`）；
  - [ ] 待完成两台真机 Mac ≥ 2 小时连续 Vibe Coding 端到端实测验收（**🎉 里程碑：VibeRemote macOS 主力可用版**）。

---

## 阶段四 · iOS / iPadOS 实用版编译与 Vibe Coding 交互打磨（Phase 2A + 2B 核心 · ⏸️ 当前暂缓）

> **⏸️ 阶段暂缓说明（`2026-12-05` 用户决策）**：当前聚焦 macOS 端双机实测与体验打磨，iOS / iPadOS 端（Step 15–19）先暂缓推进，待后续需要移动控制端时直接从 Step 15 恢复。

### Step 15 · iOS 交叉编译链、TestFlight 流水线与极简设备首页
- **对应 Roadmap**：`2.1` + `2.2` ｜ **负责角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Senior Core Engineer` ｜ **🛑 人工授权闸门**：TestFlight 上传需用户明确批准
- **前置依赖**：Step 06、Step 08
- **参考文件**：`.github/skills/release/SKILL.md`、`flutter/ios_arm64.sh`、`flutter/ios/Runner.xcodeproj/`、`flutter/ios/Runner/`
- **目标与已确认方向**：
  1. 清理 iOS Xcode 工程 Project/Target 两层硬编码的签名项与上游品牌名/URL Scheme，统一由 `.xcconfig` + gitignored `LocalSigning.xcconfig` 注入；清理多余 entitlements（推送/Wi-Fi 信息），严禁放宽 ATS。
  2. 跑通 Rust iOS `arm64` 静态库与 `flutter build ipa`（与 Step 05 统一 Flutter SDK 版本；裁剪老旧 iOS 插件时同步清理 Xcode 链接参数）。
  3. 编写独立发布脚本 `deploy/release-ios-testflight.sh`（不直接调用会改动全局 Flutter SDK 的旧 `flutter/build_ios.sh`），支持 `--dry-run` 预检与 `--apply` 上传 TestFlight 内部测试组；复用设备簿落地极简 iOS/iPadOS 设备首页。
- **验收标准（DoD）**：
  - [ ] `flutter build ipa --release` 构建成功且 `--dry-run` 预检通过；
  - [ ] iPhone / iPad 通过 TestFlight 安装，冷启动 ≤ 3s 看到在线设备并免密连入公司 Mac。

---

### Step 16 · iOS 双触控模式（相对光标 / 屏幕触控）+ 外接 Magic Keyboard 直通
- **对应 Roadmap**：`2.3` ｜ **负责角色**：`VibeRemote Senior Client Engineer`
- **前置依赖**：Step 15
- **参考模块**：`docs/viberemote/PRD.md` 4.3 & F2.3、`flutter/lib/mobile/pages/remote_page.dart`、`flutter/lib/mobile/widgets/floating_mouse.dart`
- **目标与已确认方向**：
  1. 打磨 iPhone 默认高精度相对光标模式（单点左键、双指右键、双指平滑滚动、双指捏合缩放、按住拖拽）并支持 iPad 一键切换直接触控模式，切模式时清理残留按键态。
  2. 兼容外接蓝牙键鼠与 iPad Magic Keyboard，外设接入时自动避让冲突的屏幕手势拦截、直通原生滚轮与组合键。
- **验收标准（DoD）**：
  - [ ] 手势状态机单元测试通过；
  - [ ] iPhone 与 iPad（连妙控键盘）真机操作 Cursor 与 Chrome DevTools 顺手无冲突。

---

### Step 17 · 手机友好 HiDPI 分辨率自适应与软键盘防遮挡
- **对应 Roadmap**：`2.4` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **前置依赖**：Step 10、Step 16
- **参考模块**：`docs/viberemote/PRD.md` F2.2、`src/platform/macos.mm`、`flutter/lib/mobile/pages/remote_page.dart`
- **目标与已确认方向**：
  1. **动态优选可用分辨率**：iOS 连入时从被控 Mac 上报的实际支持模式列表中自动挑选最贴近手机可视比例的 HiDPI 逻辑分辨率（不硬编码物理显示器未必存在的固定分辨率），断开时复用 Step 10 机制自动还原原分辨率。
  2. 软键盘弹起时自动平移视口，使远程光标所在输入区域位于键盘上方可视区，收起后平滑复位。
- **验收标准（DoD）**：
  - [ ] iPhone 连接与断开公司 Mac，分辨率自动适配且 100% 还原；
  - [ ] 呼出系统输入法时远程光标区域不被遮挡。

---

### Step 18 · 语音/中文 Prompt 直发框 + 自定义开发组合键条 + 一键端口转发应用内 Safari 测 H5
- **对应 Roadmap**：`2.5` + `2.6a` ｜ **负责角色**：**`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`（跨层协同）**
- **前置依赖**：Step 09、Step 16、Step 17
- **参考模块**：`docs/viberemote/PRD.md` 4.3 & F2.5 & F2.6、`src/port_forward.rs`、`src/ui_session_interface.rs`、`flutter/lib/mobile/pages/remote_page.dart`
- **目标与已确认方向**：
  1. **可折叠底部胶囊栏**：
     - **语音/中文 Prompt 直发框**（已确认 iOS 剪贴板边界）：RustDesk 在 iOS 端默认未编译上行剪贴板模块（仅支持 Mac → iOS 下行），因此「发送」主路径优先复用既有直接文本输入通道将中文/语音内容直发远程输入框（无需依赖本地剪贴板）；如需支持大段多行真剪贴板粘贴，则在 Core 侧显式补齐 iOS 上行剪贴板发送；失败显式提示不静默吞错；
     - 触控开发组合键条：独立组件与独立配置持久化（**不与仅面向外接物理键盘的既有快捷键配置页混用**），预置 `Esc`、`Tab`、`Cmd+L/K/R/Tab`、`DevTools` 并支持自定义 2–4 键组合。
  2. **iOS 一键端口转发真机测 H5（`2.6a` · 已确认架构边界）**：
     - Core 侧解锁 Rust `port_forward` 模块在 iOS 目标上的条件编译；
     - Client 侧采用**独立轻量的隧道控制器**（与主桌面远控生命周期与错误弹窗彻底解耦，避免隧道抖动触发全局关闭强杀正在使用的主远控页）；
     - 浏览器打开方式采用**应用内 `SFSafariViewController`**，既使用完整 Safari 引擎测响应式页面，又保持 App 前台活跃、防止本地回环隧道与 HMR 被 iOS 后台挂起；顶部迷你角标展示路由、延迟与本次流量。
- **验收标准（DoD）**：
  - [ ] iOS Rust 编译含端口转发通过，Dart 单测覆盖组合键持久化、Prompt 失败提示与端口 URL 组装；
  - [ ] iPhone TestFlight 真机闭环：语音发中文 Prompt 驱动远程 AI 改代码 → 点「预览 H5」在应用内 Safari 实机测网页且不断流；
  - [ ] **🎉 里程碑达成：VibeRemote iOS/iPadOS Vibe Coding 实用版上 TestFlight**。

---

## 阶段五 · 高阶选配能力（独立迭代，绝不阻塞主线）

### Step 19 · iOS 系统级画中画（PiP）悬浮盯构建进度
- **对应 Roadmap**：`2.6b` ｜ **负责角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Senior Core Engineer` + **`VibeRemote Architect`（方案评审）**
- **前置依赖**：Step 18
- **参考模块**：`docs/viberemote/PRD.md` F2.4 & 第 9 章、`src/flutter.rs`、`flutter/ios/Runner/`
- **目标与已确认方向**：
  1. **先评审再编码**：iOS 上游采用软件 RGBA 缓冲渲染（无现成 GPU 纹理直出），需经 Architect 评审确定 PiP 帧旁路设计——仅在 PiP 激活时通过原生旁路将解码帧送入 `AVSampleBufferDisplayLayer` + `AVPictureInPictureController`，避免后台渲染与帧缓冲互锁。
  2. 配合开启必要的后台音频会话保活模式，并在后台 PiP 期间暂停 Flutter 前台帧绘制以防 iOS 后台 GPU 崩溃，切回前台或中断时干净释放资源。
- **验收标准（DoD）**：
  - [ ] iPhone 真机开启 PiP 切至飞书/Safari 连续观察远程构建 ≥ 5 分钟不掉线、不黑屏、不崩溃；
  - [ ] 点击 PiP 恢复按钮快速切回全屏远控且触控正常。

---

### Step 20 · macOS `CGVirtualDisplay` 动态创建虚拟扩展屏（可选）
- **对应 Roadmap**：`1.11` ｜ **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer` + **`VibeRemote Architect`（必审）**
- **前置依赖**：Step 10、Step 13
- **参考模块**：`docs/viberemote/PRD.md` F1.4 & 第 9 章、`src/platform/macos.mm`、`src/privacy_mode/macos.rs`、`src/server/`
- **目标与已确认方向**：
  1. 在 macOS 原生层封装 `CGVirtualDisplay` 创建/销毁能力，确保断连或进程异常退出自动销毁，不残留幽灵显示器；同时在跨端虚拟屏指令链路上解除上游的 Windows-only 限制，并接入远控顶栏 `+` 按钮。
  2. **与隐私屏兼容边界**：本进程创建的虚拟屏无物理硬件 Gamma 表，须在隐私黑屏逻辑中排除自身虚拟屏，确保创建虚拟屏后物理主屏防窥黑屏依然正常生效。
- **验收标准（DoD）**：
  - [ ] 单屏/合盖 MacBook Pro 点击 `+` 可扩展新屏跨屏拖放浏览器，且与物理主屏隐私黑屏互不冲突；
  - [ ] 关闭虚拟屏或退出 App 后系统显示列表中 0 残留。

---

## 附：Step 与 Roadmap 任务映射速查表

| Step | Roadmap ID | 负责 Agent | Architect 评审 | 人工闸门 |
|---|---|---|---|---|
| Step 01 | `0.1` | Core Engineer | — | ✅ 公司网（含 UDP 21116 / TCP 9443）+ 家庭网实测 |
| Step 02 | `0.2` | Core Engineer | ✅ 必审（零侵入） | — |
| Step 03 | `0.3` | Core Engineer | — | — |
| Step 04 | `0.4` | CTO + Core | — | ✅ 批准 `--apply` 上线 |
| Step 05 | `1.1` | Core + Client | — | — |
| Step 06 | `1.2` | Core Engineer | — | — |
| Step 07 | `1.3` | Client Engineer | — | ✅ 本机证书公证测试 |
| Step 08 | `1.4` | Client Engineer | — | — |
| Step 09 | `1.5` | Core + Client | — | — |
| Step 10 | `1.6` | Core + Client | — | — |
| Step 11 | `1.7` | Client Engineer | — | — |
| Step 12 | `1.8` | Core + Client | — | — |
| Step 13 | `1.9` | Core Engineer | ✅ 必审（安全终审） | — |
| Step 14 | `1.10` | Client Engineer | — | ✅ Mac MVP 2h 实测 |
| Step 15 | `2.1`, `2.2` | Client + Core | — | ✅ 批准 TestFlight 上传 |
| Step 16 | `2.3` | Client Engineer | — | — |
| Step 17 | `2.4` | Core + Client | — | — |
| Step 18 | `2.5`, `2.6a` | Core + Client | — | ✅ iPhone 真机闭环验收 |
| Step 19 | `2.6b` | Client + Core | ✅ 必审（PiP 架构） | — |
| Step 20 | `1.11` | Core + Client | ✅ 必审（SPI/隐私屏） | — |

### 延伸模块 · Portal 门户网站研发与上线（Roadmap `1.10c` · `Step P1`–`Step P7`）

> 面向外部访客的 VibeRemote macOS 门户与 `.dmg` 下载分发（采用 **Vite + TypeScript + 原生现代 CSS** 静态站 + **阿里云独立私有 OSS + CDN**，零触碰既有 ECS），完整 7 步执行手册（`Step P1`–`Step P7`）、目录规划与验收门禁见 [portal-launch-spec.md](./infra/portal-launch-spec.md) 第 5–7 节与 [portal-ui-spec.md](./design/portal-ui-spec.md)。

| Step | Roadmap ID | 负责 Agent | Architect 评审 | 人工闸门 |
|---|---|---|---|---|
| Step P1 | `1.10c` | Client Engineer | — | ✅ 重打新版 `.dmg` & 采集 3 张脱敏真机图 |
| Step P2 | `1.10c` | Client Engineer | — | — |
| Step P3 | `1.10c` | Client Engineer | — | — |
| Step P4 | `1.10c` | Client + Architect | ✅ 轻量复核（视觉/红线） | — |
| Step P5 | `1.10c` | Core Engineer | — | ✅ 阿里云 OSS/CDN/用量封顶置备授权 |
| Step P6 | `1.10c` | Core Engineer | ✅ 必审（隔离/安全） | — |
| Step P7 | `1.10c` | CTO + Core | — | ✅ 批准 `publish-portal.sh --apply` 上线 |

### 延伸模块 · Phase 1G macOS 全产品旧 UI 彻底清扫（Zero Legacy UI · `L1`–`L4` · Figma 先行）

> 彻底消除 macOS 客户端 7 个窗口中全部剩余可触达的上游 RustDesk 旧样式（Loading、等待首帧、`msgBox`、Toast、`MyTheme` 亮蓝、鉴权/密码/确认弹窗、文件传输弹窗、4 处右键菜单、终端 `MaterialBanner`、远控聊天浮窗）。**每个任务严格执行「Stage A：Figma 先行出图（`WGLm5izQ0rOEUII8ELFRd2` Section 03）并经确认 → Stage B：Flutter 工程实现与双语/回归验证」**，完整规格与新会话领任务口令见 [legacy-ui-cleanup-spec.md](./design/legacy-ui-cleanup-spec.md)。

| 任务 ID | Figma 先行画板 | 负责 Agent | 前置依赖 | Architect 评审 | 人工闸门 |
|---|---|---|---|---|---|
| `L1` (`DONE`) | `L01` / `L01-Dark`（全局弹层、连接过渡态与 Toast） | Client Engineer | `I4`, `U4` | — | ✅ 已完成（Figma 定稿 + Stage B 验收通过） |
| `L2` | `L02` / `L02-Dark`（鉴权、固定密码与确认弹窗） | Client Engineer | `L1` | — | ✅ 确认 `L02` Figma 稿后再进 Stage B |
| `L3` | `L03` / `L03-Dark`（文件弹窗、上下文菜单与终端通知条） | Client Engineer | `L1` | — | ✅ 确认 `L03` Figma 稿后再进 Stage B |
| `L4` | `L04` / `L04-Dark`（远控轻聊天浮窗与总览 + 防回退门禁） | Client Engineer | `L2`, `L3` | ✅ 必审（Zero Legacy UI 终审） | ✅ 确认 `L04` Figma 稿后再进 Stage B |
