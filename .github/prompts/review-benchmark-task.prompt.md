---
description: "独立只读深度审查 VibeRemote 性能与画质防劣化跑分基准专项交付（Phase 1K · E0a：B1 / B2 / B3 / B4）：按第一性原理 × VibeRemote 7 大红线 × code-review 过滤门核验纯立尺零算法漂移 / 零改 hbb_common 与 FRB / 零改 deploy 与阿里云三项目隔离 / 基线与导出卡零泄密 / L1 仿真真实性 / L2 ROI 画质算法灵敏度 / L3 热路径零额外开销与双语零 BackdropFilter / B4 四条硬门禁无漏洞且防静默放宽，不修改代码、不凑数。Use when: 审查防劣化任务、审查跑分基准任务、独立复审 E0a/B1/B2/B3/B4、review-benchmark-task。"
mode: agent
---

# 独立只读审查 VibeRemote 防劣化跑分基准任务：${input:phase:Task 编号或子切片，如 B1 / B2 / B3 / B4（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「性能与画质防劣化跑分基准专项（Phase 1K · `E0a`）」** 研发任务 **${input:phase}**（兼容单任务 `B1`–`B4`、组合或子切片；若留空，先按工作区 `git status` / `git diff` 自动识别当前改动对应的 Task 与文件范围）的全部代码、脚本与基线改动（含新增未跟踪文件）做一次严格、**只读**的第一性原理深度审查（⛔ **不要修改任何代码或文档，不要执行 `git add / commit / push`，不要执行任何阿里云 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格、大纲与路线图**：
   - 必读：[anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)（3 层跑分标准、4 条防劣化硬门禁与基线纪律 SSOT）、[anti-regression-benchmark-outline.md](../../docs/viberemote/anti-regression-benchmark-outline.md)（任务范围与 DoD）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)，并按实际改动面加读：[Rust & macOS 规范](../instructions/rust-macos.instructions.md)（涉 `src/**` / `libs/**` / `scripts/**`）、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)（涉 `flutter/**`）。
2. **源码真实性核对**：对照 `git diff`、新增文件与既有上下文逐行验证，严禁把未触碰的既有历史代码算作本次缺陷。
3. **只读实证校验（严守只读）**：
   - 可执行只读验证命令核实证据（如 `git status` / `git diff` 秘密与脱敏扫描、`git submodule status` 核验 `libs/hbb_common` 洁净、`cargo test --offline --lib`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub`、`bash -n`、`shellcheck` 及只读门禁校验器自测）；
   - ⛔ 严禁修改任何文件、严禁覆盖锁定基线、严禁执行 `--apply` 或任何改变线上/本机生产状态的命令。

---

## 二、重点审查维度（第一性原理 × VibeRemote 7 大红线）

### 1. 纯立尺不变量、工程硬边界与公开 Fork 零泄密（P0 · 最先查）
- **纯立尺零算法漂移（P0）**：检查 `git diff` 是否夹带修改了 KCP 参数、FEC 模式/阈值、`VideoQoS` 降码逻辑、VideoToolbox 码控参数或收发队列上限？`E0a` 必须忠实度量 `v1.5.28+96` 现状，绝不可边立尺边改算法。
- **零子模块改动 & 零 FRB 破坏（P0）**：`libs/hbb_common` 是否洁净 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- **零 `deploy/` 改动 & 阿里云三项目隔离（P0）**：是否 0 改动 `deploy/**`，0 触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）？
- **公开 Fork 零泄密与基线彻底脱敏（P0）**：源码、基线 JSON、`vibe-bench-60s.html`、`L3` 导出卡及测试夹具中，是否 0 真实公网 IP、0 主域名、0 设备 Peer ID、0 本机用户名/绝对路径、0 主机名、0 密码/Token/私钥？

### 2. `B1` · `L1` 传输层弱网仿真真实性与隔离性（涉 `B1` 必查）
- **仿真真实性（P1）**：`P0–P3` 参数是否与 [anti-regression-benchmark-spec.md §1](../../docs/viberemote/anti-regression-benchmark-spec.md) 精确对齐？浅路由队列（`64 KB` / `48 KB`）是否真实按发送速率与字节容量模拟排队与 tail-drop（而非只做简单随机丢包，导致抓不住微突发）？Gilbert-Elliott 突发连丢是否真正产生 2–4 连续丢包且固定种子可复现？
- **指标口径准确性（P1）**：`Wire / Video` 带宽膨胀比是否准确计入 KCP 头 + 重传 + FEC 校验包（避免漏算重传导致防风暴门禁失效）？`frame_latency_ms` 是否从应用层帧发端时间戳到收端完整重组交付计时？`VRI1` P99 是否在滚屏突发满载窗口内统计（而非空闲时段稀释）？
- **生产零污染（P0/P1）**：仿真代码是否严格限定在 `#[cfg(test)]` / 独立基准路径，零侵入 Release 生产二进制？常规 `cargo test` 是否无超长耗时或随机 flaky？

### 3. `B2` · `L2` IDE 画质与 VideoToolbox 速度基准严谨性（涉 `B2` 必查）
- **画质指标灵敏度（P1）**：是否真的计算了**代码文字 ROI 区的 `RGB 边缘 SSIM` 与 `Cb/Cr PSNR`**（而非只算全局背景 PSNR，被大片纯色 `#1E1E1E` 稀释掉文字模糊）？`S0`/`S1`/`S2` 3 场景是否为确定性 `2560×1600` Retina 帧且包含 1px 彩色语法高亮细字？自测是否验证了模糊/色度降采能显著拉低指标？
- **码率脉冲口径（P1）**：`burst_100ms_ratio` 是否按真实 100ms 滑动窗口计算并正确反映滚屏与切窗 IDR 脉冲？
- **原生内存安全（P0/P1）**：构造的 `IOSurface` / `CVPixelBuffer` 与 `CFDictionary` / `CFNumber` 在成功与错误路径是否 100% 配对释放（`Drop` / `CFRelease`），无指针越界或 UAF？

### 4. `B3` · `L3` 6 段遥测、60 秒打卡与本地 HTML 测试页（涉 `B3` 必查）
- **热路径零额外开销与并发安全（P0/P1）**：服务端（`video_service.rs`、`connection.rs`）与客户端（`io_loop.rs`）6 段采样是否 O(1) 零每帧堆分配、零无节流日志、零持锁跨 `.await`、零生产 `unwrap()`/`expect()`？
- **向后兼容与零捏造指标（P1）**：老版被控端未上报服务端 3 段耗时（`capture_wait`/`encode`/`tx_queue`）时，新控端是否诚实展示 `"-"` / `null` 而不伪造 `0 ms`？增量合并 `update_quality_status` 是否不破坏既有 `frm` / `fps` / `rtt` 显示？
- **Flutter 性能、生命周期与脱敏（P0/P1）**：渲染间隔采样是否绝对不触发每帧 `notifyListeners()` 导致视频画布重建？远控诊断卡新增 60 秒跑分入口是否 **0 `BackdropFilter`**、**100% 双语走 `VibeL10n`**？离开远控页或断连时倒计时定时器与内存采样是否彻底清理？一键复制的 Markdown/JSON 跑分卡是否经实证无任何 IP/Peer ID/域名泄露？
- **HTML 测试页离线与严谨性（P2）**：`vibe-bench-60s.html` 是否零外网请求、4 段 60 秒节奏与 Spec 一致且匀速滚屏基于 `requestAnimationFrame` 时间增量（不因 60Hz/120Hz 刷新率差异导致滚屏速度翻倍）？

### 5. `B4` · 4 条防劣化硬门禁对比器与锁定基线（涉 `B4` 必查）
- **门禁数学严谨性（P0/P1）**：4 条门禁阈值与方向（大值劣化 vs 小值劣化如 `1% Low FPS`/`SSIM`/`PSNR`）是否 100% 精确无符号反写？`<= 0` 或 `0` 基线值是否无除零崩溃？
- **防静默放宽与防绕过（P0）**：当 `current` 缺失基线中任一必测 Profile（`P0–P3`）或场景（`S0–S2`）或字段时，校验器是否强制判 **FAIL**（严禁静默跳过）？一键跑分脚本默认是否绝不自动覆盖已锁定基线？
- **首份锁定基线真实性（P1）**：`docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 是否来自真实本机实跑（非手工捏造数据）、字段齐全、脱敏彻底、且自对比返回 `0`（PASS）？

---

## 三、审查纪律与输出要求

- 严格遵守 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**：
  - 每条发现必须有真实可触发问题路径与明确分级（P0 / P1 / P2）；
  - 严禁审查未触碰的历史遗留代码，严禁借机提出超出 `E0a` 纯立尺范围的算法优化需求；
  - **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁为完成任务而凑 P2 建议**。
- **固定输出结构**（与 `code-review Step 3` 对齐）：
  1. **审查总结**：总体结论（`APPROVE` / `REQUEST_CHANGES`）、审查 Task 与文件/回归面范围、命中的红线域；
  2. **红线核验矩阵**：纯立尺零算法漂移 / 零改 `hbb_common` & 零新增 FRB / 零改 `deploy` 与阿里云三项目隔离 / 公开 Fork 与基线彻底脱敏 / 热路径零额外开销 / 4 条硬门禁严谨性与防静默放宽；
  3. **证据边界表**：实际执行的只读校验命令及结果 vs 未验证边界（如家里 ↔ 微软中国公司双 Mac 实跑 `vibe-bench-60s.html` 的 `L3` 真机基线）；
  4. **发现明细**（有发现时按 P0 → P1 → P2 排序，每条含：文件与行号、根因、真实环境复现步骤、复现概率·难度·成本、实际影响、**从第一性原理出发最正确、最强的根治修复方案**；无发现时直接输出干净的 `APPROVE（0 P0 / 0 P1 / 0 P2）`）。
