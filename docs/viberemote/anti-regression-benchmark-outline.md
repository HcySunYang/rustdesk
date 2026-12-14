# VibeRemote · 性能与画质防劣化跑分基准执行大纲（Agent Outline · Phase 1K · `E0a`）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**「防劣化跑分基准专项（`Phase 1K · E0a`）」设计（Task `B1` → `B4`），实现零额外硬件（单台 Mac + 家里/公司两台真机 Mac + 既有杭州 ECS）下的 3 层防劣化体系，并锁定 `v1.5.28+96` 首份基线。  
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt [claim-benchmark-task.prompt.md](../../.github/prompts/claim-benchmark-task.prompt.md)（传入 `B1`–`B4`、组合如 `B1+B2`，或子切片如 `B3-core` / `B3-ui`，留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt [review-benchmark-task.prompt.md](../../.github/prompts/review-benchmark-task.prompt.md)。  
> **权威关联**：[anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md)（防劣化 SSOT）· [roadmap.md](./roadmap.md)（任务状态 SSOT）· [uu-gap-diagnosis-and-roadmap.md](./uu-gap-diagnosis-and-roadmap.md) · [AGENTS.md](../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **纯立尺，绝不夹带算法改动（P0 · 本专项首要铁律）**：
   - `B1`–`B4` 的唯一目标是**忠实度量当前 `v1.5.28+96` 真实行为并锁定基线**；**严禁在建设跑分过程中顺手修改 KCP 参数、FEC 阈值、`VideoQoS` 逻辑、VideoToolbox 码控参数或队列上限**，确保基线真实反映现状。
2. **先读实时源码再动手**：严禁凭猜测编造内部 API 或结构体字段；动手前必须逐一核查本 Task「动手前必读源码」的真实实现。
3. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁触碰 `deploy/**` 或阿里云既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块、严禁魔改 `kcp-sys`、严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或重跑 `flutter_rust_bridge_codegen`；
   - ⛔ 严禁在基线 JSON、跑分卡、测试页或单测夹具中写入真实公网 IP、域名后缀、设备 ID、本机用户名/绝对路径、主机名、密码、Token 或私钥；
   - ⛔ 严禁影响生产热路径性能（`L3` 采样必须纯内存 O(1) 无锁/极低开销，绝不引入每帧堆分配、每帧日志或 `BackdropFilter`）；
   - ⛔ Flutter 新增文案必须 100% 双语走 `VibeL10n`（过 `vibe_l10n_guard_test.dart`），远控浮层零 `BackdropFilter`（过 `vibe_legacy_ui_guard_test.dart`）。
4. **增量验证与 1+1 收敛**：每完成 1 项任务即产出可编译、可复现、可独立验收的闭环，并在本大纲与 `roadmap.md` 同步更新状态；Architect 必审节点严格执行最多 `1 轮主审 + 1 轮整改复核`。

---

## 任务全景与拓扑依赖（`B1` → `B4`）

| 任务 ID | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
|---|---|---|---|---|---|---|
| **`B1`** | `L1` 单机「传输层弱网仿真跑分」底座（`P0–P3` 确定性 UDP 回环仿真器 + 真实视频突发流 + `VRI1` 隔离 + 结构化 JSON） | **Wave 1 · P0** | 无 | Senior Core Engineer | **是（必审）** | `[x]` |
| **`B2`** | `L2` 单机「IDE 代码画质 × VideoToolbox 编解码速度跑分」底座（`2560×1600` 静态/滚屏/切窗 + ROI 文字边缘 SSIM / `Cb/Cr PSNR` + 突发比 + JSON） | **Wave 1 · P0** | 无 | Senior Core Engineer | 否（按需） | `[x]` |
| **`B3`** | `L3` 双 Mac 标准化「60 秒真机打卡」+ Glass-to-Glass 6 段延迟遥测 + 固定节奏本地 HTML 标准测试页 | **Wave 2 · P0** | 无 | Senior Core + Client Engineer | **是（必审）** | `[x]` |
| **`B4`** | 4 条防劣化硬门禁自动对比校验器 + 一键跑分脚本 + `v1.5.28+96` 首份锁定基线落盘 | **Wave 3 · P0** | `B1`, `B2`（`B3` 实机基线可随后补录） | Senior Core Engineer | **是（必审）** | `[x]` |

> **并行建议**：`B1`（传输仿真）、`B2`（编解码画质）与 `B3`（6 段遥测 + 60 秒统计卡 + HTML 测试页）文件边界正交，可任意独立或并行领取；`B4` 依赖 `B1`/`B2` 输出的固定 JSON Schema 收口门禁工具并生成首份 `v1.5.28+96` 锁定基线。

---

## Task `B1` · `L1` 单机「传输层弱网仿真跑分」底座（Wave 1）

- **优先级**：P0（防 `025302011` 类传输卡顿与重传风暴头号尺子）｜ **前置依赖**：无 ｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[anti-regression-benchmark-spec.md §1 (`L1`) & §2.2](./anti-regression-benchmark-spec.md)
- **动手前必读源码**：
  - `src/kcp_stream.rs`（`KcpTuningProfile::VibeP2p`、`KcpVibeOptions`、`proxied_pair` 现有回环代理与 `test_vri1_fast_input_bypasses_100pct_blocked_kcp_under_20ms`）
  - `src/vibe_p2p/fec.rs`（`VRF1` 分片/反馈头）
  - `src/vibe_p2p/fast_input.rs`（`FastInputKeyMaterial`、`VRI1` 报文识别与发送）
- **核心交付清单**：
  1. **确定性用户态网络仿真代理（测试专用模块，零改动生产逻辑）**：
     - 在 `#[cfg(test)]` 模块（独立文件如 `src/vibe_p2p/bench_l1_transport.rs` 或挂载在 `src/kcp_stream.rs` 测试子模块）中实现固定 PRNG 种子的 `127.0.0.1` UDP 双向仿真器，精确模拟：
       - `base_rtt_ms` + 有界均匀/正态抖动（`jitter_ms`，单向保序或受控乱序）；
       - 带宽限速（`bandwidth_mbps`）+ 有限字节浅路由队列（`queue_bytes`，满队尾丢 tail-drop，真实复现微突发打爆浅队列）；
       - 随机丢包与 **Gilbert-Elliott 突发连丢（2–4 连续包）**；
       - 精确双向 `wire_bytes` 字节计数（用于计算 `Wire / Video` 带宽膨胀比）。
  2. **4 个标准 Profile 与标准视频帧负载发生器**：
     - 严格固化 Spec §1 的 4 个 Profile：`P0_LAN`、`P1_CrossNetGood`、`P2_ScrollBurst`、`P3_PoorCrossNet`；
     - 确定性生成 60 fps 混合视频帧流（含发送时间戳与帧 ID）：静态 5 KB 小 P 帧 + 连续 3 秒滚屏 60–120 KB 大 P 帧 + 切窗 220 KB IDR，同时并发经 `VRI1` 以 60 Hz 注入模拟键鼠/探针。
  3. **结构化指标统计与 JSON 导出**：
     - 每个 Profile 输出稳定 Schema JSON：`frame_latency_ms { p50, p95, p99, max }`、`hitch_gt50ms_pct`、`hitch_gt150ms_pct`、`max_freeze_ms`、`goodput_mbps`、`wire_to_video_ratio`、`vri1_p99_ms`、`frames_sent`、`frames_received`；
     - 常规 `cargo test` 下保持快速确定性冒烟自检（验证仿真器自身行为与 0 panic）；完整多 Profile 跑分通过显式 `#[ignore]` 入口 + 环境变量（如 `VR_BENCH_OUT=/path/to/l1.json`）触发，既不拖慢日常 CI 单测，又可由 `B4` 脚本稳定调用。
- **验收标准（DoD）**：
  - [x] 0 修改生产传输参数与业务逻辑（`git diff` 仅限测试/基准模块，仅 `src/vibe_p2p/mod.rs` 增 2 行 `#[cfg(test)] mod bench_l1_transport;`）；
  - [x] 单元测试覆盖：仿真器浅队列 tail-drop 准确生效、Gilbert-Elliott 突发连丢确定性可复现（同种子多次运行结果一致）、`VRI1` 互质周期（`17_000 µs`）全相位均匀扫描、`Wire/Video` 与部分交付右删失/尾部冻结单调性、多轮中位数聚合与零样本 `Option<f64>` fail-closed、`P0_LAN` 端到端脱敏 JSON（`8/8` 快捷单测通过）；
  - [x] 实跑完整 `L1` 跑分（`--release -- --ignored --nocapture`，默认 `VR_BENCH_TRIALS=3` 中位数 + `trial_dispersion`，独立 `SimProxy` 线程 + KCP 3 轮 `VRW1` RTT 预热 + `end_at` 精确时间窗对齐）：`P0_LAN` 稳定低延迟收敛（`360/360`, `P99 ~18.6–18.9ms`, `Freeze ~39.5–40.9ms`, `Ratio ~1.11–1.12×`, `VRI1 P99 ~16.1–16.4ms`，单轮偶发 220 KB IDR 串行化擦边 KCP `30ms rx_minrto` 触发虚假重传与 `10:1` FEC）；`P1–P3` 在当前 `v1.5.28+96` 无 pacing `nc=1` KCP 灌入 `48–64 KB` 浅队列下忠实暴露真实混沌重传风暴（每轮约 `2 万` 队列尾丢）：`P1` 跨轮中位数 `P99` 可在 `~5.8–8.7s`（单轮 `~3.4–12.4s`）、`Max Freeze` 在 `~1.2–2.6s` 间大幅漂移，`P2`/`P3` 局部交付与 `Ratio` 可交错，而 `Ratio`（`~4.8–8.9×`）与 `VRI1 P99`（`~114–223ms`）相对稳定但已超出 Spec §2.2 绝对目标红线（`1.35×` 与 `base_rtt + 20ms`），上述基线历史债务与混沌离散度均已由 `trial_dispersion` 完整透出；
  - [x] `cargo test --offline --lib`（`498/498`）、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] 通过 **VibeRemote Architect** 独立评审并闭合外部专家审查全部发现（Round 1 `P1-1`/`P1-2`/`P2-1` 与 Round 2 文档口径 `P2-1`，0 P0 / 0 P1 / 0 P2）。

---

## Task `B2` · `L2` 单机「IDE 代码画质 × VideoToolbox 编解码速度跑分」底座（Wave 1）

- **优先级**：P0（专防改色度/码控/缩放导致发糊或码率脉冲失控）｜ **前置依赖**：无 ｜ **建议角色**：`VibeRemote Senior Core Engineer`
- **参考规格**：[anti-regression-benchmark-spec.md §1 (`L2`) & §2.2](./anti-regression-benchmark-spec.md)
- **动手前必读源码**：
  - `src/platform/macos_vt_tests.rs`（`create_nv12_iosurface`、`MacVtEncoder`、`MacVtDecoder` 现有硬件编解码环回测试）
  - `libs/scrap/src/common/macos_vt.rs`（`MacVtEncoderConfig`、`calc_bitrate`、编码输入/输出接口）
  - `src/platform/macos_vt_zerocopy.mm`（当前 `420v` / `32BGRA` 像素格式与 VUI 行为）
- **核心交付清单**：
  1. **确定性 `2560×1600` Retina IDE 合成帧序列生成器（纯代码，零外部大图片入库）**：
     - 复用/扩展 `macos_vt_tests.rs` 的 `IOSurface` 构造器，内置小型固定位图字模（8×16 或 10×20 ASCII 代码字符 + 1px 网格线），确定性渲染 3 组场景并同时保留原图 RGB/YUV 参考帧与**代码文字 ROI 掩码**：
       - `S0_StaticDarkIde`：`#1E1E1E` 深色背景 + 1px 细笔画红/蓝/绿/橙/青语法高亮代码 + 1px 细边框（30 帧）；
       - `S1_ScrollIde`：上述 IDE 画面连续 120 帧 @ 60 fps 每帧纵向滚动 `24px`；
       - `S2_SceneCut`：暗色 IDE ↔ 亮色网页 DevTools 瞬间切换（30 帧，测 IDR 峰值与恢复清晰帧数）。
  2. **客观画质与码率脉冲指标计算（纯 Rust，零新增重型 crate 依赖）**：
     - 全局 `y_psnr_db`、`y_ssim`；
     - **文字 ROI 专项指标**：`roi_rgb_edge_ssim`（在文字边缘 ROI 上计算）与 `roi_cb_psnr_db` / `roi_cr_psnr_db`（专门量化 4:2:0 彩色语法高亮细字发虚与暗部灰阶损失）；
     - **码率脉冲指标**：`frame_kb_p95`、`frame_kb_max`、`burst_100ms_ratio`（任意 100ms 滑动窗口实际产出字节 / 目标码率 100ms 预算）；
     - **实时性指标**：`encode_ms { p50, p95, p99 }`、`decode_ms { p50, p95, p99 }`。
  3. **结构化 JSON 导出与快速/完整双模式**：
     - 常规 `cargo test` 跑低分辨率/少帧数快速自检（验证 PSNR/SSIM/ROI 算法正确性：原图对比自身 `SSIM >= 0.999`、人为加模糊后 `roi_rgb_edge_ssim` 与 `cb/cr PSNR` 显著下降）；
     - 完整 `2560×1600` 3 场景 VideoToolbox 实跑通过 `#[ignore]` 入口 + `VR_BENCH_OUT=/path/to/l2.json` 触发（同时支持覆盖默认 `Balanced` 12 Mbps 滑块等标准档位）。
- **验收标准（DoD）**：
  - [x] 0 修改生产编码/解码参数与行为，0 新增外部大资源或重型依赖（仅新增 `#[cfg(test)]` 独立模块 `src/platform/bench_l2_codec.rs` 并在 `src/platform/macos.rs` 追加 3 行测试挂载，0 改动 `libs/hbb_common`/`libs/scrap`/`src/flutter_ffi.rs`/`deploy/`）；
  - [x] 指标算法与条带拼装自测严格通过（`5/5` 快捷单测：恒等帧 `Y/Cb/Cr PSNR == 99.99 dB` & `SSIM >= 0.9999`、`3×3` 盒式模糊帧 `roi_rgb_edge_ssim` 显著下降且降幅大于全局 `y_ssim`、`4:2:0` BT.709 Video Range 色度降采使 1px 语法高亮细字 `roi_cb/cr_psnr_db < 42 dB` 同时纯色块 `> 42 dB` 校验矩阵无偏移、半开 `[t, t+100)` 6 帧突发比与切窗恢复帧数单测、实机 `320×200` VT 硬件往返与 JSON 脱敏断言、`ScrollIdeStrip` 4 种分辨率/对齐步长/奇偶色度接缝 NV12 比特级一致性断言、`aggregate_scenario_trials` 奇偶轮次中位数/极差与 fail-closed 单测）；
  - [x] **Phase 1（严格 `60.0 fps` 纯编码）/ Phase 2（离线无争抢解码与质检）解耦 + `VR_BENCH_TRIALS`（默认 `3` 轮中位数 + `trial_dispersion`）实跑验证**（闭合专家审查 `P1-1`，RAII `OwnedIoSurface`/`IoSurfaceLockGuard`/`CvPixelBufferReadGuard` 零泄漏）：
    - 全部 9 组 `Profile × Scenario` 实测 `achieved_encode_fps` 严格收敛于 **`59.66–60.06 fps`**（彻底根治同步质检阻塞导致的 `32–37 fps` 节拍击穿与编解码媒体引擎争抢）；
    - **`H264_Balanced_12Mbps`** 在全部单轮（`6/6`）与多轮实跑中均 **100% 比特级确定性**（`S0/S1/S2` `Y-PSNR 32.09/38.30/30.87 dB`、`ROI-SSIM 0.8688/0.9021/0.8545`、`Burst 3.08/1.33/3.31×`、`Rec 1`，跨轮 `Δ=0.000`）；
    - **`H265` 色度天花板跨模态稳定**：`roi_cb_psnr_db` / `roi_cr_psnr_db` 在 `H265_Balanced`（`~27.1–28.8 / 25.2–26.4 dB`）与 `H265_Best_30Mbps`（`~28.2–29.3 / 26.1–26.8 dB`）间跨模态漂移 `<= 0.31 dB`（稳守 `0.5 dB` 内），忠实暴露 `4:2:0` 1px 彩字色度天花板；
    - **Apple Silicon `AppleAVE` HEVC `RealTime` 原生双复杂度档位实证**：即使在严格 `60.00 fps` 且编解码完全解耦条件下，Apple Silicon 硬件 HEVC（未改 `kVTCompressionPropertyKey_RealTime = true`）在连续热态 6×单轮 + 3 轮 Run 1 下均稳定落入 **Mode A**（`encode_ms.p50 ~5.33–5.43 ms`：`H265_Balanced` `Y-PSNR 27.21/31.05/26.39 dB`、`ROI-SSIM 0.7946/0.8676/0.7585`、`Burst 2.60/1.43/2.72×`、`Rec 9`；`H265_Best` `Y-PSNR 40.25/43.31/38.64 dB`、`ROI-SSIM 0.9187/0.9264/0.9075`、`Burst 1.38/0.89/2.64×`、`Rec 5`），但在不同功耗/热态/XPC 调度下仍会原生切换至 **Mode B**（`encode_ms.p50 ~9.14–9.22 ms`，`Y-PSNR` 高出 `+3.5–7.3 dB`、`ROI-SSIM` 高出 `+0.0016–0.075`）；现已通过默认 `VR_BENCH_TRIALS=3` 中位数聚合、`trial_dispersion`（含 `encode_ms_p50` 档位指纹与各门禁指标 `[min..max]`）及 `[DISPERSION WARN]` 完整透出，供 `B4` 门禁对比器做档位感知校验；
  - [x] `cargo test --offline --lib`（`503/503`）、`cargo test --offline -p scrap --lib`（`21/21`）、`cargo check --offline --bin service` & `--features flutter --lib` 全绿。

---

## Task `B3` · `L3` 双 Mac 标准化「60 秒真机打卡」+ 6 段延迟遥测 + 本地 HTML 测试页（Wave 2）

- **优先级**：P0（双 Mac 实机定性+定量唯一抓手，0 新服务器）｜ **前置依赖**：无 ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`（支持子切片 `B3-core` / `B3-ui` 并行）｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[anti-regression-benchmark-spec.md §1 (`L3`) & §2.2](./anti-regression-benchmark-spec.md)
- **动手前必读源码**：
  - **Core（`B3-core`）**：
    - `src/server/video_service.rs`（采集耗时 `c.frame`、编码耗时 `encoder.encode_to_message`）
    - `src/server/connection.rs`（`VideoOutboundQueue` 进队时间戳到 `stream.send` 完成的 `tx_queue_ms`、`TestDelay` / `vri1_path_rtt`）
    - `src/client/io_loop.rs`（解码耗时 `frame_delay_ms`、`update_quality_status` 1Hz 上报）
    - `src/flutter.rs`（`update_quality_status` 序列化至 Flutter 事件的字段边界）
  - **Client（`B3-ui`）**：
    - `flutter/lib/models/model.dart`（`QualityMonitorModel::updateQualityStatus`）
    - `flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart`（现有链路诊断卡片与脱敏报告复制交互）
    - `flutter/lib/desktop/widgets/vibe_network_hud.dart`
    - `flutter/lib/common/vibe_l10n/vibe_strings_remote.dart`
- **开工前 CTO 锁定跨层契约**：
  - **0 新增 FRB 导出、0 改动 `libs/hbb_common`、0 破坏旧端协议**：客户端侧 `decode_ms`、`net_rtt_ms`、`render_interval_ms`（及客户端计算的 `FPS Avg / 1% Low`、`>50ms / >150ms` 卡顿次数、`Max Freeze`、丢帧/IDR 计数）直接本地统计并经既有 `update_quality_status` JSON 增量透出；服务端 `capture_wait_ms`、`encode_ms`、`tx_queue_ms` 通过既有向后兼容消息字段（如 `TestDelay` 或既有 `Misc` / `Option` / `QualityStatus` 兼容扩展，老对端自动忽略、缺失时 UI 诚实展示 `"-"`，绝不捏造 `0`）回传客户端。
- **核心交付清单**：
  1. **Rust 6 段耗时轻量采样（`B3-core`）**：
     - 服务端与客户端采用极轻量固定容量环形缓冲（如 128 槽位栈数组/预分配数组，每帧 0 堆分配、0 日志刷屏）计算最近 1 秒 `P50 / P95`：`capture_wait_ms`、`encode_ms`、`tx_queue_ms`、`net_rtt_ms`、`decode_ms`、`render_interval_ms`；
     - 经既有 `update_quality_status` 增量字段送达 Flutter `QualityMonitorModel`（保持既有 `TestDelay` 与帧事件增量合并逻辑，不抹空 `frm`）。
  2. **Flutter 60 秒真机跑分统计卡与脱敏导出（`B3-ui`）**：
     - 落地独立状态机 `VibeBenchmarkRecorder`（纯内存 60 秒聚合：6 段 `P50/P95`、渲染 `Avg / 1% Low FPS`、`>50ms` / `>150ms` 卡顿数、`Max Freeze (ms)`、路径类型 `P2P/Relay/WSS`、有效丢包率、FEC 恢复数、实际码率）；
     - 在既有 [vibe_p2p_diagnostics_card.dart](../../flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart) 内嵌极简「60 秒防劣化跑分」按钮（开始 / 倒计时 / 取消 / 一键复制脱敏 Markdown & JSON 跑分卡），**严禁新增 `BackdropFilter`**、**100% 双语走 `VibeL10n`**、**导出内容经显式脱敏测试断言 0 IP / 0 设备 ID / 0 域名 / 0 主机名**；
     - 在远控画布纹理回调或渲染帧回调挂载 O(1) 渲染间隔采样（仅在录制开启或轻量环形窗口下采样，严禁触发 `notifyListeners()` 导致视频子树重建）。
  3. **固定节奏本地 HTML 标准测试页（`B3-ui`）**：
     - 落地单文件零外链、离线浏览器直接打开即跑的 `docs/viberemote/benchmarks/vibe-bench-60s.html`（严格对齐 Spec §1 4 段 60 秒自动节奏：`0–15s` 暗色 IDE 细字静态 → `15–35s` `requestAnimationFrame` `1200 px/s` 恒速滚屏 + 60fps 移动条 + 毫秒表 → `35–50s` 周期性高亮/输入提示 → `50–60s` 3 次全屏明暗突变，支持一键开始/重置，零外网请求、零敏感信息）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 6 段环形 P50/P95 计算（含空样本/极值边界）、静态空闲唤醒仅记真实延迟增量 `excess_us = dt - pts_dt`（防 15s 静态等待污染 `max_freeze_ms`）、`TestDelay` 可选字段 `5..10` 向后兼容与回显清零、`update_quality_status` 增量合并不抹空旧字段、老对端缺失服务端字段优雅展示 `None`；`cargo test --offline --lib`（`509/509`）、`cargo test --offline --features flutter --lib client::io_loop::tests`（`9/9`）、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] Flutter 单测/Widget 测覆盖 `VibeBenchmarkRecorder` 60 秒聚合（`1% Low FPS`、卡顿计数、`Max Freeze`、实时 1Hz 丢包优先于冻结快照）、退出页面/断连自动取消清理定时器、导出报告严格白名单+正则脱敏断言（0 IP/Peer ID/域名/路径/Token）、以及 `vibe_l10n_guard_test.dart` & `vibe_legacy_ui_guard_test.dart` 双门禁全绿；
  - [x] `flutter analyze --no-pub` 新增/修改 Vibe 文件 0 issues（`remote_page.dart`/`model.dart` 0 errors / 0 warnings）；全量 `flutter test --no-pub`（`542 passed, 2 skipped, 0 failed`）全绿；`docs/viberemote/benchmarks/vibe-bench-60s.html` 离线零外链核验通过；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审与外部专家审查闭环（闭合 Architect `P1-1` 关诊断卡片后快照冻结/丢包优先级，以及外部专家 `P1-1` 静态唤醒大帧超 100ms 仅记 `excess_us` 增量防 `Max Freeze` 500× 跳变，0 P0 / 0 P1 / 0 P2）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：家里 Mac ↔ 微软中国公司 Mac 打开 `vibe-bench-60s.html` 实跑 1 次完整 60 秒打卡，验证 P2P 与杭州中继两种链路下的 6 段延迟真实占比与复制卡格式。

---

## Task `B4` · 4 条防劣化硬门禁对比器 + 一键跑分脚本 + `v1.5.28+96` 首份基线锁定（Wave 3）

- **优先级**：P0（把跑分变成自动红绿灯，彻底终结“凭肉眼看数”）｜ **前置依赖**：`B1`, `B2`（`B3` 可在双机实跑后以同样 Schema 补录 `l3` 段）｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[anti-regression-benchmark-spec.md §2.2 & §2.3](./anti-regression-benchmark-spec.md)
- **动手前必读源码**：
  - `B1` 与 `B2` 产出的 JSON Schema 定义
  - `scripts/build-macos-dev.sh`（对齐仓库脚本风格、环境变量加载与 `--dry-run`/安全约定）
- **核心交付清单**：
  1. **防劣化门禁自动对比校验器（`scripts/check-anti-regression.py` 或独立 Rust bin/test，推荐零第三方依赖 Python 3 标准库实现便于随手运行）**：
     - 输入：`--baseline docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 与 `--current <out.json>`（支持单独校验 `l1`、`l2`、`l3` 或组合校验）；
     - 严格实现 Spec §2.2 全部 4 条硬门禁：
       1. 流畅度门禁：`L1 (P1/P2)` 与 `L3` 的 `p99`、`max_freeze_ms` 增幅 `> 10%` 或 `1% Low FPS` 降幅 `> 10%` → **FAIL**；
       2. 防重传风暴门禁：`L1` 任意 Profile `wire_to_video_ratio > 1.35` 或较基线增幅 `> 15%` → **FAIL**；
       3. 代码文字画质门禁：`L2` `roi_rgb_edge_ssim` 降幅 `> 0.005`、或 `y_psnr_db`/`roi_cb_psnr_db`/`roi_cr_psnr_db` 降幅 `> 0.5 dB`、或 `burst_100ms_ratio` 增幅 `> 20%`（未过 `L1 P2` 验证时）→ **FAIL**；
       4. 快输入隔离门禁：`L1` `vri1_p99_ms > base_rtt_ms + 20` 或较基线增幅 `> 15%` → **FAIL**；
     - 输出清晰的 Markdown Diff 表（基线值 / 当前值 / 变化% / `PASS` 或 `FAIL` 原因），任一门禁失败返回非零退出码；
     - **防静默放宽校验**：若 `current` 缺失基线中存在的必测 Profile 或场景，直接判 **FAIL**（防删减场景绕过门禁）；
     - **基线历史债务、混沌离散度与硬件档位语义拆清（`B4` 立项时须经用户确认口径，严禁静默放宽 Spec §2.2 阈值）**：
       - **相对防劣化门禁（`L1` 混沌区）**：对基线自身 `trial_dispersion` 宽度显著超过 `10%` 的历史混沌 Profile（如 `v1.5.28+96` `L1 P1–P3` 浅队列风暴区），显式标注 `CHAOTIC_BASELINE_NOISE` 并结合基线离散区间做可信防劣化判定，待 `E4` 消除重传风暴后自然收紧至严格 `<= 10%`；
       - **`L2` Apple Silicon HEVC `RealTime` 双复杂度档位识别**：对 `H264_Balanced_12Mbps` 与全 Profile `roi_cb_psnr_db` / `roi_cr_psnr_db` 严格执行 `0.5 dB` / `0.005 SSIM` / `20% Burst` 硬门禁；对 `H265` 的 `Y-PSNR` / `ROI-SSIM` / `Burst`，结合 `encode_ms.p50` 与 `trial_dispersion.encode_ms_p50` 显式识别 Mode A（`~5.3 ms`）vs Mode B（`~9.1 ms`）跨档位偏移并输出 `HEVC_REALTIME_TIER_SHIFT` 告警提示重跑或同档对比，严禁把跨档位红利误判为 PASS 或将档位跳变误作门禁失效；
       - **目标绝对红线（Gate 2 `1.35×` / Gate 4 `base_rtt + 20ms`）**：当锁定基线本身已违背绝对红线（历史架构债务，如 `v1.5.28+96` `P1–P3` `Ratio ~4.8–8.9×`、`VRI1 P99 > base_rtt + 20ms`）时，对比器显式输出 `DEBT_BASELINE_EXCEEDS_TARGET` 债务标记并**强制禁止相对基线继续恶化**，避免把既有历史缺陷误判为工具故障或诱导放宽绝对红线。
  2. **一键本地跑分脚本（`scripts/run-anti-regression-bench.sh`）**：
     - 支持 `--l1`、`--l2`、`--all`、`--compare <baseline.json>`、`--write-baseline <out.json>`（默认仅运行与对比，**不自动覆盖已锁定基线**）；
     - 严格记录脱敏环境元信息（`git_commit_short`、`app_version`、`chip_model` 如 `Apple Silicon`、`macos_version`，**0 主机名 / 0 用户名 / 0 IP / 0 绝对路径**）。
  3. **锁定 `v1.5.28+96` 首份基线文件**：
     - 在本机实跑 `./scripts/run-anti-regression-bench.sh --all --write-baseline docs/viberemote/benchmarks/baseline-v1.5.28+96.json`（含完整 `L1` + `L2` 数据，`L3` 预留 `null` / 待双机补录字段），并通过自对比 `--compare` 验证 `ALL GATES PASS (0% delta)`。
- **验收标准（DoD）**：
  - [x] 对比器单测全覆盖（`scripts/check-anti-regression.py` + `scripts/test_check_anti_regression.py`，纯 Python 3 标准库）：`16/16` 单测全绿，覆盖 4 条门禁正例与边界负例（含 IEEE-754 `EPS=1e-9` 边界）、`CHAOTIC_BASELINE_NOISE`、`DEBT_BASELINE_EXCEEDS_TARGET`、`BURST_WAIVED_BY_L1_P2`（严格要求 `L1 P2_ScrollBurst` 无债务且无混沌噪声干净通过方可豁免）、`HEVC_REALTIME_TIER_SHIFT` exit `2`（同时 `H264` 与全 Profile `Cb/Cr PSNR` 保持硬门禁 exit `1` 优先）、缺层/缺 Profile/缺场景/篡改参数防绕过、除零/`NaN`/`Infinity`/`bool` 安全与脱敏扫描；
  - [x] 一键跑分脚本 `scripts/run-anti-regression-bench.sh` 通过 `bash -n`、`shellcheck`（0 错误 0 警告）及 `--all --dry-run` 预检，默认拒绝覆盖已锁定基线（需显式 `--force-overwrite-baseline`），写盘前强制执行 `--audit-sanitization`；
  - [x] `docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 于本机 `Apple M4 Pro`（`macOS 27.2.1`、`arm64`、Release、`trials=3`）实跑生成、合法 Schema v1 JSON、脱敏审计 0 泄密（6 组 `H265` 场景全部干净锁定 `Mode A` `5.369–5.399 ms`），自对比 `--compare` 返回 `0 / ALL GATES PASS`（`PASS=57 | FAIL=0 | INCONCLUSIVE=0 | DEBT=6 | CHAOTIC_NOISE=3`），`--strict` 精准检出 6 项 `L1 P1–P3` 历史债务（exit `1`）；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审与终审 **`APPROVE（0 P0 / 0 P1 / 0 P2）`**（已闭合主审 `P1-1` 收紧 `BURST_WAIVED_BY_L1_P2` 须 `P2_ScrollBurst` 无 `DEBT`/`CHAOTIC_BASELINE_NOISE` 干净通过），并在 `roadmap.md` 将 `E0a` 标记 `[x]`（标明 `L3` 双 Mac 实机基线待补录边界）。
