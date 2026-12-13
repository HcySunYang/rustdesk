# VibeRemote · 性能与画质防劣化跑分基准规范（Anti-Regression Benchmark Spec · SSOT）

> **文档状态**：`V1.0（2026-12-13 制定 · 以 v1.5.28+96 / commit 025302011 为首份锁定基线锚点）`  
> **定位**：VibeRemote 全团队唯一防劣化真相源（SSOT）。在触碰任何传输、队列、拥塞控制、采集、编解码、缩放、渲染或高频输入路径前，必须先立尺、锁基线、跑对比、破线即拒。  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [**anti-regression-benchmark-outline.md（Agent 执行大纲 `B1`–`B4`）**](./anti-regression-benchmark-outline.md) · [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) · [definition-of-done.instructions.md](../../.github/instructions/definition-of-done.instructions.md) · [code-review/SKILL.md](../../.github/skills/code-review/SKILL.md)
> **Agent 快捷入口**：领取任务 [claim-benchmark-task.prompt.md](../../.github/prompts/claim-benchmark-task.prompt.md) · 独立审查 [review-benchmark-task.prompt.md](../../.github/prompts/review-benchmark-task.prompt.md)

---

## 0. 第一性原理与硬件约束（为什么这是重中之重）

`025302011` 止血复盘（`EnableLowLatencyRateControl` + 抬高码率 + post-KCP `PacketPacer` 引发跨网全屏滚屏卡顿与 KCP 自重传风暴）证明了一条铁律：**在远程桌面这类“清晰度 ↔ 流畅度 ↔ 延迟 ↔ 稳定性”强耦合系统中，没有确定性量化跑分与基线对比的“优化”，极易制造隐性劣化。**

同时，本规范严格立足真实个人研发条件，**零额外硬件与云资源依赖**：
- **本地开发/CI 条件**：单台 Apple Silicon Mac（本机运行确定性传输仿真 + 真实 VideoToolbox 硬编解画质跑分）；
- **真机联调条件**：仅家里 Mac ↔ 公司 Mac 两台真机 + 既有杭州阿里云共享 ECS（**不以采购海外备选中继为前提**）。

**核心原则**：
1. **先立尺，后动刀**：任何 Phase 1K（`E1`–`E4`）及后续性能/画质优化立项实施前，必须先完成 `E0a` 跑分底座并锁定 `v1.5.28+96` 基准分数；
2. **数据一票否决**：凡命中性能敏感面的改动，无基线前后 Diff 数据不得结项；触碰任一防劣化硬门禁直接判定 `P1 / REQUEST_CHANGES`；
3. **精准触发，反对内卷**：纯文案、静态布局、配置项显隐、非热路径 UI 改动明确豁免跑分要求，绝不机械形式主义。

---

## 1. 零额外硬件的 3 层跑分体系（`L1` / `L2` / `L3`）

### `L1` · 单机「传输层弱网仿真跑分」（Rust · 专防卡顿、重传风暴与输入阻塞）

- **底座复用**：扩展 `src/kcp_stream.rs` 既有本机 UDP 回环代理 `proxied_pair`（纯用户态 `127.0.0.1`，不改内核路由、零网络权限依赖、固定随机种子 100% 可复现）。
- **标准流量负载**：以真实视频帧尺寸分布持续注入（静态 5 KB 小 P 帧 + 连续 3 秒滚屏 60–120 KB 大 P 帧 + 全屏切窗 220 KB IDR @ 60 fps），并发叠加 `VRI1` 周期性模拟键鼠/探针流量。
- **4 个标准虚拟网络 Profile**：

| Profile ID | 对应真实场景 | 仿真参数 |
|---|---|---|
| `P0 · LAN` | 局域网直连基线 | `RTT 2ms`, `0% loss`, `100 Mbps`, 充足队列 |
| `P1 · CrossNet-Good` | 家 ↔ 公司健康 P2P | `RTT 70ms ± 10ms`, `0.5% 随机丢包`, `20 Mbps`, `64 KB` 浅路由队列 |
| `P2 · Scroll-Burst` | `025302011` 滚屏突发卡顿复现 | `RTT 110ms ± 20ms`, `2% Gilbert-Elliott 突发连丢(2–4 包)`, `12 Mbps`, `48 KB` 浅队列 |
| `P3 · Poor-CrossNet` | 弱网抗雪崩极限压测 | `RTT 150ms ± 30ms`, `5% 丢包`, `8 Mbps`, `48 KB` 浅队列 |

- **必测指标（输出结构化 JSON，支持自动对比锁定基线）**：
  1. **帧传输端到端延迟**：`P50 / P95 / P99 / Max (ms)`；
  2. **流畅度与卡顿**：帧到达间隔 `> 50ms`（掉 2 帧）占比、`> 150ms`（明显卡顿）占比、最长单次冻结时长 `Max Freeze (ms)`；
  3. **带宽膨胀比（防重传风暴核心指标）**：`Wire Bytes / Video Payload Bytes`；
  4. **快输入隔离度**：滚屏满载期间 `VRI1` 模拟输入 `P99` 往返延迟（ms）。

---

### `L2` · 单机「IDE 代码画质 × 编解码速度跑分」（Rust + VideoToolbox · 专防发糊或码率脉冲失控）

- **底座复用**：扩展 `src/platform/macos_vt_tests.rs`，在单台 Mac 上纯代码构造 `2560×1600`（Retina 代表分辨率）确定性 `IOSurface` 序列，端到端真实驱动 `MacVtEncoder` → `MacVtDecoder`。
- **3 组标准合成场景（覆盖 Vibe Coding 核心痛点）**：
  1. **静态暗色 IDE**：`#1E1E1E` 深色背景 + 1px 细笔画红/蓝/绿/橙语法高亮代码文字 + 1px 细边框网格；
  2. **连续匀速滚屏（120 帧 @ 60 fps）**：上述 IDE 画面每帧纵向滚动 `24px`；
  3. **全屏明暗切窗**：暗色 IDE ↔ 亮色网页 DevTools 瞬间切换（测 IDR 尖峰体积与恢复清晰帧数）。
- **必测指标**：
  1. **客观文字画质（拒绝仅看全局 PSNR）**：
     - 全局 `Y-PSNR (dB)` 与 `Y-SSIM`；
     - **彩色细字 ROI 区域**：`RGB 边缘 SSIM` 与 **`Cb/Cr PSNR (dB)`**（专门暴露 `4:2:0` 色度半采色边发虚与 `Video Range 16–235` 暗部灰阶压缩）；
  2. **码率脉冲可控性**：单帧 `P95 / Max (KB)`、滚屏 `100ms` 窗口瞬时峰值 / 目标码率倍数（`Burst Ratio`，防止编码端放飞大帧打爆传输层）；
  3. **实时性**：单帧编码 `P50 / P95 / P99 (ms)`、单帧解码 `P50 / P95 / P99 (ms)`。

---

### `L3` · 双 Mac（家 ↔ 公司）标准化「60 秒真机打卡」（Flutter + Rust · 零新增服务器）

- **底座**：客户端内置轻量 60 秒内存滑动统计采集器（结束一键复制**完全脱敏**的 Markdown/JSON 跑分卡，严禁包含公网 IP、设备 ID、密码、Token 或真实域名）+ 仓库内置固定节奏本地 HTML 测试页（消除人手滚动速度与屏幕内容差异）。
- **60 秒标准测试页自动节奏**：
  - `0–15s` **静态 IDE 文字**：固定暗色代码页，测静止码率与细字锐度；
  - `15–35s` **自动匀速滚屏**：`requestAnimationFrame` 恒速 `1200 px/s` 滚动高密度代码 + `60 fps` 运动条 + 毫秒计时器；
  - `35–50s` **周期性交互输入**：模拟敲字/指针移动，核对跟手度；
  - `50–60s` **全屏明暗切换 3 次**：触发 3 次大突发帧，观测卡顿尖峰与恢复清晰耗时。
- **跑分卡必含 6 段拆解与体感指标**：
  - **6 段延迟（P50 / P95 ms）**：`capture_wait_ms`、`encode_ms`、`tx_queue_ms`、`net_rtt_ms`、`decode_ms`、`render_interval_ms`；
  - **体感流畅度**：实际渲染 `FPS (Avg / 1% Low)`、卡顿次数（`> 50ms` / `> 150ms`）、`Max Freeze (ms)`、丢帧与 IDR 次数；
  - **链路快照**：`P2P / Relay / WSS` 路径类型、有效丢包率、FEC 恢复数与实际码率（Mbps）。

---

## 2. 触发范围与 4 条防劣化硬门禁（Regression Gate）

### 2.1 何时必须跑分（精确边界，防内卷）

| 改动涉及的代码面 | 必跑层级 | 豁免说明 |
|---|---|---|
| `src/kcp_stream.rs`、`src/vibe_p2p/**`、`src/server/video_qos.rs`、`src/server/connection.rs`（队列/发送/探测）、`src/client/io_loop.rs`（队列/收包） | **`L1`（必跑）** + 里程碑补 `L3` | 仅改日志/注释/错误文案可豁免 |
| `src/server/video_service.rs`、`src/server/static_refresh.rs`、`src/platform/macos_vt*`、`src/platform/macos_sck*`、`libs/scrap/**` | **`L2`（必跑）** + 若改单帧体积/码控同步跑 **`L1`** + 里程碑补 `L3` | 仅改测试辅助或无关平台代码可豁免 |
| `flutter/lib/models/desktop_render_texture.dart`、远控画布/缩放滤镜、`MainFlutterWindow.swift` 视频渲染、高频光标/触控板/悬浮球订阅 | **单测 + 渲染回归检查 + `L3` 实机打卡**（双机未即时可测时须明示为未验证边界，发布前必补） | 纯设置文案、首页静态排版、弹窗样式豁免 |

### 2.2 四条不可突破的防劣化硬门禁（任一破线即 `P1 / REQUEST_CHANGES`）

对比最近一次锁定基线（初始为 `v1.5.28+96`）：

1. **流畅度门禁（Anti-Stutter）**：
   - `L1`（`P1` / `P2` Profile）或 `L3` 真机打卡的 **`P99 帧延迟`**、**`Max Freeze`**、**`1% Low FPS`** 较锁定基线劣化 **`> 10%`** → **阻断**。
2. **防重传风暴门禁（Anti-Storm）**：
   - `L1` 任意 Profile 的 **`Wire Bytes / Video Payload Bytes`** 超过 **`1.35×`**，或较锁定基线增幅 **`> 15%`** → **阻断**（杜绝 `025302011` 前的自重传雪崩）。
3. **代码文字画质门禁（Anti-Blur）**：
   - `L2` 静态/滚屏 IDE 文字区的 **`RGB 边缘 SSIM`** 低于基线超过 **`0.005`**，或 **`Cb/Cr PSNR` / `Y-PSNR`** 低于基线超过 **`0.5 dB`**，或单帧突发 `Burst Ratio` 恶化超 **`20%`** 且未通过 `L1` `P2` 验证 → **阻断**。
4. **控制输入隔离门禁（Anti-Input-Lag）**：
   - `L1` 滚屏满载期间 `VRI1` 快输入 `P99` 超出 **`RTT + 20ms`**，或较锁定基线劣化 **`> 15%`** → **阻断**。

### 2.3 基线锁定与演进铁律

- **基线落盘位置**：`docs/viberemote/benchmarks/`（仅存放脱敏 JSON 指标与对比报告，**零真实 IP / ID / 主机名 / 凭据**），首份文件锁定 `v1.5.28+96`（标记芯片型号与 macOS 版本）。
- **只升不降原则**：只有当改动通过全部 4 条门禁且（如涉真机体验）确认无主观回退后，方可提交更新锁定基线。
- **禁止静默放宽**：**严禁任何 Agent 为了让劣化的改动“变绿”而私自调松门禁阈值、删减压测 Profile 或覆盖旧基线**；若某次优化存在明确的工程权衡（例如用 `+5ms` 延迟换取显著的 4:2:2 文字清晰度跃迁），必须**书面列明得失并经用户明确批准**后，才允许更新基线并备注权衡依据。

---

## 3. 全队角色防劣化职责分工

| 角色 | 在防劣化体系中的强制职责 |
|---|---|
| **VibeRemote CTO** | 任何性能/传输/编码/渲染任务启动前先确认锁定基线存在；委派时明确标注必跑的 `L1` / `L2` / `L3` 范围；结项前核查基线前后 Diff，缺数据或破线一律不予结项；严守“未经用户确认不放宽基线”。 |
| **VibeRemote Senior Core Engineer** | 建设并维护 `L1`（传输弱网仿真）与 `L2`（IDE 编解码画质）自动化跑分；凡改传输/队列/QoS/采集/编解码/码控，交付报告**必须附带对应 `L1`/`L2` 与锁定基线的数值 Diff 表**；破线即自行回退或重设计，严禁“靠感觉调参”。 |
| **VibeRemote Senior Client Engineer** | 建设并维护 `L3`（60 秒真机统计卡 + 脱敏导出 + 固定本地 HTML 标准测试页）；凡改远控画布、缩放滤镜、Metal 直出、高频光标/手势/浮层，必须保证零远控浮层 `BackdropFilter`、零高频视频子树无效重建，并在改动报告中给明渲染间隔 / `1% Low FPS` 验证结果或明确的 `L3` 待实测项。 |
| **VibeRemote Architect** | 独立评审红线守门人：凡改动命中 §2.1 性能敏感面，**无 `L1`/`L2` 基线 Diff 或触发任一硬门禁直接输出 `P1 / REQUEST_CHANGES`**；重点拦截“静默放宽门禁/删减场景”“用高风险码率脉冲换局部静态画质（`025302011` 反模式重演）”与虚假指标。 |

---

## 4. 与 Phase 1K 的衔接（`E0a` 硬前置，与海外中继彻底解耦）

为避免“没有海外中继就无法推进”的僵局，Phase 1K 将原 `E0` 明确拆分为两项独立任务：
- **`E0a`（必选 · 零新硬件 · `E1–E4` 强制前置）**：落地 `L1` 传输弱网仿真 + `L2` IDE 编解码画质跑分 + `L3` 客户端 60 秒 6 段延迟统计卡与本地 HTML 测试页，并基于 `v1.5.28+96` 跑出首份锁定基线。
- **`E0b`（按需可选 · 独立海外高带宽按量备选中继）**：仅在未来有条件采购独立东京/香港轻量节点时执行，**不阻塞 `E0a` 及 `E1–E4` 的研发与防劣化验证**。
