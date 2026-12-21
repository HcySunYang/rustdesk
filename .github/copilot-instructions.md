# VibeRemote（RustDesk Fork）Copilot 项目总则

## 产品定义

**VibeRemote**——基于当前 RustDesk Fork（`v1.5.3`）深度定制的 **Apple 生态（macOS + iOS/iPadOS）个人远程桌面**，定位为“不玩游戏、主打完整图形视频流 Vibe Coding（IDE + 浏览器实时预览调试）”的 **UU 远程平替**。

- **目标平台**：仅 **macOS（Phase 1 优先）** 与 **iOS / iPadOS（Phase 2）**；完全不考虑 Windows / Linux / Android。
- **核心使用场景**：家里 Mac ↔ 公司 Mac（微软中国企业网，出口可能走海外）、iPhone/iPad → 公司 Mac。
- **阿里云底层隔离命名空间**：统一使用短前缀 **`vr`**（`/opt/vr`、Compose 项目 `vr`、网桥 `172.32.0.0/16`、WSS/API 端口 `9443`、子域 `vr.<BASE_DOMAIN>`）。
- **核心产品与工程铁律**：
  1. **完整视频流优先**：静态代码文字与网页 UI 必须锐利清晰（默认「代码清晰」VP9 I444 4:4:4 + 静态补帧，「均衡流畅 / 极速省流」走 VideoToolbox 硬编解），终端与端口转发作为辅助提效能力。
  2. **对齐 UU 远程好用体验并做克制裁剪**：采纳多屏页签与拖出独立窗、悬浮球控制中心、小窗置顶 / iOS 画中画 PiP、自定义码率与流量估算、常驻网络 HUD、防窥隐私屏 + 被控静音 + 断开锁屏；砍掉游戏串流、远程打印、摄像头、语音通话、白板、Sciter 旧 UI 与公共服务器营销元素。
  3. **阿里云共享宿主机双零侵入红线**：本项目复用用户既有阿里云资源（同机已稳定运行 **`YangLao`** 与 **`SunnyNest (CIT)`** 两个生产项目），必须严格遵守 [`docs/viberemote/infra/aliyun-resource-spec.md`](../docs/viberemote/infra/aliyun-resource-spec.md)，**严禁触碰 `YangLao` 与 `SunnyNest (CIT)` 任何文件、容器、端口（`80`/`443`/`8443`）、Docker 子网（`172.28.0.0/16`、`172.30.0.0/16`）或数据库（`yanglao_prod`、`cit_prod`）**。
  4. **公开 Fork 零敏感信息入库**：本仓库为开源项目 Fork，**严禁提交任何真实公网 IP、ECS/RDS/安全组实例 ID、域名密码、SSH 私钥、Apple Team ID / `.p8` 证书、RustDesk `id_ed25519` 私钥或 API Token**；所有真实配置仅存于被 `.gitignore` 忽略的本地 `deploy/config.local.env` 与 `deploy/.env.prod`。
  5. **RustDesk 底座工程纪律**：Rust / Tokio / Flutter-Rust-Bridge（**禁跑 `flutter_rust_bridge_codegen`**）/ 最小侵入原则以仓库根目录 [`AGENTS.md`](../AGENTS.md) 为基线；UI 层（`flutter/`）可深度精简重做，Rust 核心层（`src/`）尽量模块化增量定制。
  6. **性能与画质防劣化铁律（重中之重）**：严守 [`docs/viberemote/anti-regression-benchmark-spec.md`](../docs/viberemote/anti-regression-benchmark-spec.md)（含 §5 可执行命令与三态退出码协议）「先立尺、锁基线、后动刀、破线即拒」原则；任何触及传输、队列、拥塞控制、采集、编解码、缩放、渲染或高频输入的改动，交付前必须运行 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare <最新 baseline-*.json>`（当前锁定 `docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`）并附 Markdown Diff 表，仅 `exit 0` 可放行（`exit 1` 硬阻断、`exit 2` 为 `HEVC_REALTIME_TIER_SHIFT` 须同档重跑、严禁当 PASS），未经用户明确批准严禁 `--write-baseline` 或放宽门禁。

## 项目结构

| 目录 / 文件 | 内容 |
|-------------|------|
| `src/` & `libs/` | Rust 核心（采集、编码 QoS、穿透中继、macOS 原生 `macos.mm` / 隐私屏 / 端口转发） |
| `flutter/` | Flutter 客户端 UI（`lib/desktop/` 为 Mac 端，`lib/mobile/` 为 iOS/iPadOS 端） |
| `deploy/` | 阿里云 ECS 容器部署编排与脚本（严格限定 `/opt/vr`、`vr/*`、网桥 `172.32.0.0/16`、端口 `9443` + `21115–21117`） |
| `docs/viberemote/PRD.md` | 产品需求文档（含 UU 远程竞品调研与界面交互原型） |
| `docs/viberemote/roadmap.md` | 任务拆解、前置依赖与状态唯一真相源（SSOT） |
| `docs/viberemote/infra/` | 阿里云三项目并存零侵入隔离规范与部署留证台账 |
| `.github/agents/` | 定制研发团队（`VibeRemote CTO` / `Architect` / `Senior Core Engineer` / `Senior Client Engineer`） |
| `.github/instructions/` | 按路径自动生效的编码、安全与完成标准 SSOT |
| `.github/skills/` | 代码审查（`code-review`）与统一发布部署（`release`）手册 |

> **研发进度与下一任务**不在本文件维护，唯一真相源见 [`docs/viberemote/roadmap.md`](../docs/viberemote/roadmap.md)。

## ⛔ 严格规则

1. **禁止自动提交 / 推送 / 生产部署 / 签名上传**：除非用户明确要求，严禁执行 `git add`、`git commit`、`git push`、运行任何改变阿里云线上状态的 `--apply` 命令，或执行 TestFlight 上传。
2. **先读 Spec 再动手**：实现任何功能前，先读 [`docs/viberemote/PRD.md`](../docs/viberemote/PRD.md)、[`docs/viberemote/roadmap.md`](../docs/viberemote/roadmap.md) 与（涉及部署时）[`docs/viberemote/infra/aliyun-resource-spec.md`](../docs/viberemote/infra/aliyun-resource-spec.md)。
3. **需求裁决优先级**：「用户最新明确决策」> `docs/viberemote/PRD.md` & `docs/viberemote/infra/aliyun-resource-spec.md` > 上游 RustDesk 默认行为。
4. **绝对不碰同机既有生产项目**：任何脚本、Compose、Nginx 配置或运维指令严禁引用 `/opt/yanglao`、`/opt/cit`、`yanglao_prod`、`cit_prod`、`albumstudio_app`、`cit_app`、`172.28.0.0/16`、`172.30.0.0/16`、端口 `80`/`443`/`8443` 或执行无过滤 `docker system prune`。
5. **不修改同机其他本地仓库**：参考 `/Users/chunyanghuo/github/SunnyNest` 等仓库时严格只读，绝不改动其任何文件。

## Spec、规范与技能索引

| 类型 | 路径 | 说明 |
|------|------|------|
| 产品需求文档 | [`docs/viberemote/PRD.md`](../docs/viberemote/PRD.md) | 完整产品设计、UU 远程取舍矩阵与 Mac/iOS 界面原型 |
| 任务主计划 (SSOT) | [`docs/viberemote/roadmap.md`](../docs/viberemote/roadmap.md) | Phase 0 → Phase 2B 任务顺序、负责人与验收标准 |
| 防劣化跑分基准 (SSOT) | [`docs/viberemote/anti-regression-benchmark-spec.md`](../docs/viberemote/anti-regression-benchmark-spec.md) | 零额外硬件 3 层跑分标准（`L1`/`L2`/`L3`）、4 条防劣化硬门禁与基线锁定铁律 |
| 阿里云隔离 Spec | [`docs/viberemote/infra/aliyun-resource-spec.md`](../docs/viberemote/infra/aliyun-resource-spec.md) | `YangLao` + `SunnyNest(CIT)` + `VibeRemote(vr)` 三项目零侵入隔离合同 |
| 上游 RustDesk 规范 | [`AGENTS.md`](../AGENTS.md) | Rust / Tokio / 日志节流 / Flutter-Rust-Bridge 底座规则 |
| 安全与隔离 SSOT | [`.github/instructions/security.instructions.md`](./instructions/security.instructions.md) | 全仓库生效（公开 Fork 防泄密 + 双项目零侵入红线） |
| Rust & macOS SSOT | [`.github/instructions/rust-macos.instructions.md`](./instructions/rust-macos.instructions.md) | `src/**`、`libs/base/**`、`libs/scrap/**` 自动生效 |
| Flutter Apple SSOT | [`.github/instructions/flutter-apple.instructions.md`](./instructions/flutter-apple.instructions.md) | `flutter/**` 自动生效 |
| 完成标准 (DoD) | [`.github/instructions/definition-of-done.instructions.md`](./instructions/definition-of-done.instructions.md) | 全队收尾与评审统一门禁 |
| 代码审查 Skill | [`.github/skills/code-review/SKILL.md`](./skills/code-review/SKILL.md) | 第一性原理 × VibeRemote 7 大红线（含防劣化跑分门禁）× 1+1 反内卷过滤门 |
| 统一发布 Skill | [`.github/skills/release/SKILL.md`](./skills/release/SKILL.md) | 自动识别范围并编排 ECS 服务端、macOS DMG 公证、官网 OSS/CDN、iOS TestFlight 与回滚 |
