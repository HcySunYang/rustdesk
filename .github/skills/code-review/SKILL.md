---
name: code-review
description: "VibeRemote（RustDesk Fork · Apple 生态）Rust/Tokio/macOS 原生、Flutter macOS/iOS 与阿里云三项目零侵入部署代码审查。Use when: 审查代码 / review code / PR review / review changes / 找 bug / 安全审查 / 防劣化跑分门禁 / YangLao 与 SunnyNest 零侵入隔离 / 公开 Fork 防泄密 / 隐私屏与锁屏 / HiDPI 恢复 / 全屏快捷键透传 / 视频 QoS / 上线前审查。第一性原理 + VibeRemote 7 大红线。"
---

# Code Review · VibeRemote（`vr`）

> 第一性原理 **×** 本项目不变量。既问「这行代码为何存在、是否最简单正确、何时失败」，
> 又核对「有没有踩 VibeRemote 的 7 大工程、隔离与防劣化红线」。

## 核心理念

- 不做机械 checklist；从每一行改动存在的理由出发，核验真实数据流、控制流与生命周期。
- 坚守**现实可达性（Real-World Reachability）**：精准抓出在真实 macOS/iOS 设备、真实微软中国网络与真实共享阿里云宿主机下会发生的真问题，绝不报假想敌或违背 KISS 的过度防御。
- **1 + 1 收敛上限**：单个任务至多 1 轮主审 + 1 轮整改核验；真问题清零即输出 `APPROVE`，允许且鼓励 `0 发现 / APPROVE`，严禁凑数。

## Step 0 · 定位范围与必读上下文

1. 明确改动范围（`git diff` / 目标文件），读对应 [PRD](../../../docs/viberemote/PRD.md)、[Roadmap](../../../docs/viberemote/roadmap.md)、[防劣化跑分基准](../../../docs/viberemote/anti-regression-benchmark-spec.md)、[安全规范](../../instructions/security.instructions.md) 与 [DoD](../../instructions/definition-of-done.instructions.md)。
2. 涉 `deploy/**` 或服务端时必读 [阿里云隔离 Spec](../../../docs/viberemote/infra/aliyun-resource-spec.md)；涉 `src/**` 时必读 [Rust & macOS 规范](../../instructions/rust-macos.instructions.md) 与根目录 [AGENTS.md](../../../AGENTS.md)；涉 `flutter/**` 时必读 [Flutter Apple 规范](../../instructions/flutter-apple.instructions.md)。

## Step 1 · VibeRemote 7 大红线（最先查）

### 1. 阿里云共享宿主机双项目零侵入硬隔离（第一 P0 红线）
- 任何脚本、Compose、Dockerfile、Nginx 配置或命令是否**零引用** `/opt/yanglao`、`/opt/cit`、`yanglao/*`、`cit/*`、`yanglao_prod`、`cit_prod`、`albumstudio_app`、`cit_app`、Redis DB `5`、Docker 子网 `172.28.0.0/16` & `172.30.0.0/16`、宿主机端口 **`80`/`443`/`8443`**？
- 是否严格锁定 `/opt/vr`、Compose 项目 `vr`、`vr_web`（`172.32.0.0/16`）、对外端口 `9443/tcp` + `21115–21117`、内存上限 ≤ `576 MB` 与日志轮转？
- 是否**禁止**无项目过滤的 `docker system/network/volume prune`？发布脚本是否内置发版前后 `YangLao` + `SunnyNest(CIT)` 双只读探活基线校验？

### 2. 公开 Fork 零敏感信息入库与访问控制（P0 红线）
- 变更 diff 中是否**零出现**真实公网 IP、阿里云 ECS/RDS/SG 实例 ID、密码、Token、SSH/TLS/RustDesk/Apple `.p8` 私钥？
- `hbbs`/`hbbr` 是否启用 `-k _` 强校验？`vr/api` 是否关闭公开注册、常量时间校验密钥、且日志零打印口令/Token/剪贴板明文？
- iOS/macOS 生产配置是否严守 Apple ATS（禁止 `NSAllowsArbitraryLoads = true`）？

### 3. Rust / Tokio 安全与最小侵入性（P0/P1）
- 生产 Rust 代码是否零 `unwrap()`/`expect()`（测试和防锁中毒除外）？有无在异步函数内持锁跨 `.await`、`block_on()` 或 `std::thread::sleep()`？
- 帧/包/输入高频路径日志是否全部使用 `log::trace!` 或 `throttled_log!`？
- 是否触碰未必要修改的上游共享代码（回归面是否最小化）？是否误跑或破坏 `flutter_rust_bridge` 约定？

### 4. macOS 原生安全状态机（隐私屏 / HiDPI / 快捷键透传）
- 开启隐私屏是否联动被控静音？断开锁屏是否严格遵循 `turn_off_before_lock`？进程异常崩溃或强退时 `Drop` / 清理逻辑能否恢复 Gamma 防本地黑屏锁死？
- HiDPI 分辨率切换在正常断连与异常掉线后是否自动还原公司显示器原分辨率？
- 全屏系统快捷键透传是否存在明确的本地逃逸热键，避免用户被困在远程全屏？

### 5. 网络穿透与视频流降级可靠性
- WSS Nginx 反代是否配置 `proxy_read_timeout >= 180s` 与 `proxy_buffering off` 防止 60s 静默断连？
- VideoToolbox / I444 编码或 P2P 打洞失败时，是否能干净回退到可用编码 / 中继（`9443` WSS），不出现永久黑屏或重连死循环？

### 6. Flutter 客户端生命周期与 iOS 交互健壮性
- 离开远控页、切屏、进出小窗/PiP 时，定时器、手势监听、焦点恢复（`macos_full_screen_focus_recovery.dart`）与端口转发会话是否清理干净？
- iOS 鼠标指针模式、屏幕触控模式与外接 Magic Keyboard 是否互不冲突？Prompt 直发输入框失败时是否明确提示而不静默吞错？

### 7. 性能、画质与流畅度防劣化红线（命中性能敏感面时 P1 阻断）
- 对照 [anti-regression-benchmark-spec.md](../../../docs/viberemote/anti-regression-benchmark-spec.md) §2 & §5，凡改动触及传输/KCP/FEC/队列/拥塞控制、采集/编解码/码控/色度/缩放、远控画布渲染或高频输入路径：
  - 是否执行了 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare <最新 docs/viberemote/benchmarks/baseline-v*.json>`（`L3` 对应 `python3 scripts/check-anti-regression.py --layers l3`）并附完整 Markdown Diff 与退出码？**缺基线对比数据直接标 P1**；
  - 退出码是否严格为 **`0`（`ALL GATES PASS`）**？**`exit 1`（破 4 条硬门禁）或把未同档重跑的 `exit 2`（`HEVC_REALTIME_TIER_SHIFT`）当成 PASS 放行，直接标 P1 `REQUEST_CHANGES`**；
  - `git diff` 是否存在**私自调松 `scripts/check-anti-regression.py` 阈值、删减压测 Profile、或未经用户批准运行 `--write-baseline` 覆盖 `baseline-v*.json`**？发现直接阻断；
  - 是否重演 `025302011` 类“局部抬码率/改码控或外部节流导致传输端突发重传风暴”的跨层隐性劣化？
- **反内卷豁免**：纯文案、静态页面排版、配置开关显隐等非性能面改动不适用本条，严禁借此凑数。

## Step 2 · 现实可达性与反内卷过滤门（出报告前必筛）

候选问题写入报告前必须通过 4 道过滤门，未通过直接丢弃不凑数：
1. **真实路径核实**：必须能在真实 macOS/iOS、真实 Rust 后端与真实网络下触发；仅靠人工造悖论 Mock 触发者剔除。
2. **明确后果分级**：
   - 🔴 **P0**：触碰 `YangLao`/`CIT` 线上隔离、泄露真实私钥/IP 到公开 Fork、越权接入、本地 Mac 黑屏锁死、主链路必现崩溃。
   - 🟡 **P1**：正常使用或弱网/企业网下稳定复现的功能缺陷、断连未还原分辨率、快捷键卡死、跨层 FFI 契约错配、**性能敏感面改动缺失跑分对比或触碰防劣化硬门禁 / 私自放宽基线**。
   - 🟠 **P2**：真实可感知的体验退化或明确可维护性隐患。
3. **Auto-Drop 黑名单（无越权/黑屏/崩溃时直接丢弃）**：
   - 未触碰的原有上游历史代码（只审本次 diff 引入的问题）；
   - 单纯审美偏好、命名洁癖或系统/编译器本身已 fail-loud 拦截的假设性问题；
   - 正常百毫秒网络飞行中的瞬态 UI 样式。
4. **反膨胀建议**：若发现改动过度防御或引入无关平台代码（Win/Linux/Android/游戏功能），反过来建议删繁就简（KISS）。

## Step 3 · 输出格式

若零真实缺陷，直接输出干净的 `APPROVE（0 P0 / 0 P1 / 0 P2）`。
若有发现，在末尾一个独立 4 反引号 `markdown` 代码块内输出标准报告：
- **审查总结**（总体结论 `APPROVE`/`REQUEST_CHANGES`、范围、命中的红线域、已执行命令与未验证边界表）
- **发现明细**（每条含：文件与行号、根因、真实环境复现步骤、复现概率/难度/成本、实际影响、最简修复方案）
