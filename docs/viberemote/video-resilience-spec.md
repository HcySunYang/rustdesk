# VibeRemote · 视频管线抗卡死与零帧自愈规格说明书

> **文档定位**：根治 `P2P/UDP (VRV1)` 远控链路在「RTT 正常、丢包率 0%、编码器持续出帧」状态下出现**永久 `0 fps` 黑洞且只能手动重连恢复**的 P0 故障，并同步闭环同链路中的热切换队列污染、`VRV1` 静默失步/慢链大关键帧活锁、以及 macOS ScreenCaptureKit / VideoToolbox 静默停流盲区，确立 **「队列永不自踢关键帧 + 关键帧恢复有界闭环 + 热切零旧帧污染 + VRV1/macOS 全链路失活自愈」** 的架构契约与硬不变量。
>
> **关联文档**：[low-latency-spec.md](./low-latency-spec.md) · [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) · [input-resilience-spec.md](./input-resilience-spec.md) · [privacy-mode-resilience-spec.md](./privacy-mode-resilience-spec.md) · [docs/outline.json](../outline.json)

---

## 1. 问题定义与硬不变量

### 1.1 现场三源证据与根因链
结合控制端实时诊断报告、被控端运行日志与 macOS 统一日志的交叉复盘，确认本次永久 `0 fps` 的根因并非单点偶发，而是横跨**客户端解码队列**、**`VRV1` 传输状态机**、**热切换队列生命周期**与 **macOS 采集/编码保活** 的系统性契约缺口：

1. **P0 直接根因 · `VRV1` 单次突发冲刷大于客户端队容 + `discard_queue = true` 永久黑洞**：
   - `VRV1` 接收端（`RxEngine`）在 NACK 补齐缺失分片后，`finalize_if_complete()` + `drain_contiguous_ready()` 会将恢复帧（含关键帧 `K`）与最多 `MAX_DISPLAY_READY_FRAMES (8)` 个暂存 P 帧合计最多 **9 帧**在 0ms 内同步 flush 至客户端 `io_loop`。
   - 客户端 `io_loop` 将 `VRV1` 解码队容硬设为 `6`（严格小于 `9`），且在 P 帧溢出时采用**从队头盲目 `pop()` 驱逐**策略：当解码线程尚未取走刚入队的关键帧 `K`（每帧 H.265 解码耗时约 3–5ms）时，同一次突发的第 7 帧就会**直接把刚到的关键帧 `K` 从队头踢掉**，并无条件置位 `discard_queue = true`。
   - 紧接着溢出刷新请求受 `500ms` 冷却节流（`FORCE_PUSH_REFRESH_MIN_INTERVAL`）且关键帧到达时不重置；在公网 `RTT < 500ms`（如 `162ms`）的连续突发下，冷却抑制直接吞掉本次 `RefreshVideoDisplay`。
   - 同样，客户端在发出 `RefreshVideo` / `RefreshVideoDisplay` 时无条件置位 `discard_queue = true`，若对应的关键帧在跨通道竞争、UDP 丢包或突发驱逐中缺失，`discard_queue` 同样永久卡在 `true`。
   - 一旦 `discard_queue == true` 且在途无新关键帧：解码线程 `dequeue_video_media_data` 以亚微秒级速度静默丢弃后续所有正常到达的 P 帧 → 队列永不再满、不再触发溢出刷新 → `VideoHandler` 永不被调用（`frm 0ms` / `0 fps`）→ `VRV1` 见连续无丢包 P 帧流不发 `PLI`（`raw_loss=0.0%` / `effective_loss=0.0%`）→ 只能干等被控端 `DEFAULT_GOP = 3000` 帧的自然关键帧（低变化桌面下长达数分钟乃至静止画面无限久）。

2. **P1 放大器与同链路结构性隐患**：
   - **热切换旧帧污染**：服务端 Stage 2 热切提交时仅修改队列上限/过期时间，未清空残余中继时代 P 帧与旧状态，旧 P 帧立刻灌入新建 `VRV1` 通道并在首个 IDR 前触发密集 PLI 风暴。
   - **`VRV1` 静默失步与慢链大帧活锁**：
     - `RxEngine::maintenance_tick()` 在 `awaiting_keyframe == true` 且远端画面静止无新分片到达时，不周期重发 `PLI`；若单次 `PLI` UDP 包丢失即永久停帧。
     - `RxEngine` 固定 `hard_cap = 1200ms`，而 `TxEngine` 最低码率 `GCC_MIN_BITRATE_KBPS = 1000`（`125 KB/s`）；任何 `> 150 KB` 的 Retina 关键帧在 0% 丢包下发送耗时即超过 `1.2s`，会被在途硬杀并陷入无限 PLI 活锁。
     - `inbound_tx.try_send()` 满队静默丢帧时已推进 `last_delivered_seq` 却不置 `awaiting_keyframe` / 发 `PLI`；服务端 `event_tx` 将高频 `GccBitrateUpdate` 与关键 `Pli` 混用同一有界 `mpsc`，存在 `Pli` 被挤丢风险。
   - **macOS 采集与硬件编码静默停流盲区**：
     - `SCStream` 的 `stream:didStopWithError:`、`SCFrameStatusStopped` 与持续分辨率失配未回传 Rust，`Capturer::frame()` 永久返回 `WouldBlock`，且 `OPTION_REFRESH` 走就地重复旧 `IOSurface` 而不触发 `SWITCH` 重建。
     - `MacVtEncoder` 忽略 `kVTEncodeInfo_FrameDropped` 且 0-packet 输出在 `video_service` 中被静默吞掉；即使 `EncodeInput::Repeat` 产出 0 包，仍打印 `in-place keyframe refresh completed`。

### 1.2 硬不变量（Hard Invariants）
1. **永不自踢关键帧与队容不变量（P0）**：客户端 `VRV1` 解码队列容量必须严格大于单次 `VRV1` 连续冲刷上限（`VRV1_CLIENT_QUEUE_CAP >= 1 + MAX_DISPLAY_READY_FRAMES`）；P 帧溢出时**严禁**从队头驱逐尚未消费的合法帧（尤其是关键帧 `K`），必须采用「保留队内既有连续 GOP 前缀、丢弃入队尾部 P 帧并进入关键帧恢复态」的语义。
2. **关键帧等待态绝对有界自愈（P0）**：任何路径（溢出、`RefreshVideo*`、`VRV1` `awaiting_keyframe`、`inbound_tx` 满）只要令客户端或 `VRV1` 接收端进入等待关键帧状态，在连接存活期间**严禁**存在无定时器/无重试的死状态；必须在带退避的有界节流（`500ms -> 1s -> 2s`）下持续自愈触发关键帧请求，直至真正收到关键帧解除等待态。
3. **热切换通道零旧帧污染（P0）**：服务端 Stage 2 热切换提交时必须清空旧中继残留视频帧（保留 `SwitchDisplay` 等控制消息）并置位等待首个新通道关键帧，确保新 `VRV1` 通道严格从 IDR 起步。
4. **`VRV1` 慢链大关键帧零自杀与 `PLI` 零挤丢（P1）**：只要分片仍在活跃到达，大关键帧硬上限须随帧字节数与最低码率动态放宽至有界上限（`[1200ms, 4000ms]`），同时保持分片停滞快速超时不变；服务端 `VideoChannelEvent` 中 `GccBitrateUpdate` 采用最新值覆盖（`watch`），与 `Pli` 彻底隔离，保证 `Pli` 永不被高频码控更新挤丢。
5. **macOS 采集/编码停流可观测与自动重建（P1）**：`SCStream` / `CGDisplayStream` 停流或持续分辨率失配必须立即以非 `WouldBlock` 错误中断 `Capturer::frame()` 触发 `video_service` 重建；`OPTION_REFRESH` 零包输出或连续多帧实时编码零包输出必须触发编码器 `SWITCH` 重建并打低频 `WARN` 留证。
6. **零性能劣化与工程红线（P0）**：健康无丢包热路径零新增 `INFO`/`DEBUG`/`WARN` 日志、零额外拷贝、零锁跨 `.await`、生产代码零 `unwrap()`/`expect()`（除互斥锁防中毒）；零改动 `libs/hbb_common`、零新增 FRB 导出；必须通过 `L1` 与 `L2` 防劣化跑分门禁且严格返回 **`exit 0`（`ALL GATES PASS`）**。

---

## 2. 分层架构与接口契约

### 2.1 Contract A · 控制端解码队列与关键帧恢复闭环（`src/client/io_loop.rs` · `src/client.rs`）

1. **队容对齐与尾部丢弃保前缀语义**：
   - 将 `VRV1_CLIENT_QUEUE_CAP` 提升至 `16`（严格大于 `1 + MAX_DISPLAY_READY_FRAMES = 9`），留足单次 `VRV1` 突发 + 解码管线缓冲余量，同时将尾延迟控制在合理边界内。
   - 重构 `VideoThread` 恢复状态机（`KeyframeRecoveryState`）：
     - 维护 `awaiting_keyframe_since: Option<Instant>`、`last_recovery_refresh_at: Option<Instant>`、`recovery_attempts: u32`。
     - **关键帧入队**：清空旧队、压入关键帧 `K`、同步清空 `awaiting_keyframe_since = None`、`last_recovery_refresh_at = None`、`recovery_attempts = 0`，唤醒解码线程（`dequeue_video_media_data` 消费 `K` 时将 `discard_queue` 置为 `false`）。
     - **P 帧入队**：
       - 若 `awaiting_keyframe_since.is_some()` 或 `*thread.discard_queue == true`：直接在入口丢弃该 P 帧（不入队、不空转唤醒解码线程），并驱动 `poll_recovery_refresh(now)`；到期即触发恢复刷新。
       - 若队满（`video_queue.len() >= cap` 或 `ArrayQueue::push` 满）：**严禁 `pop()` 队头**，直接丢弃当前新到的尾部 P 帧（完整保留队内尚未解码的关键帧与合法连续前缀），记录 `record_dropped_frame(1)`，进入 `awaiting_keyframe_since = Some(now)`，并立即检查 `poll_recovery_refresh(now)`。
2. **双路看门狗（P 帧驱动 + `status_timer` 1s 静止画面兜底）**：
   - 退避策略：`poll_recovery_refresh(now)` 按 `500ms -> 1000ms -> 2000ms`（上限 `2000ms`）持续允许重试，绝不因早期一次请求被吞而永久失声。
   - 在 `io_loop.rs` 处理 `Misc::RefreshVideo` / `Misc::RefreshVideoDisplay` 发包分支：置位 `*v.discard_queue = true` 时同步 `enter_awaiting_keyframe(now, /*just_requested=*/true)`（不重置已有的 `awaiting_keyframe_since` 与 `recovery_attempts`，仅刷新 `last_recovery_refresh_at = Some(now)`）。
   - 在 `io_loop.rs` 的 `status_timer`（每 `1s`）中巡检所有 `video_threads`：凡 `self.is_connected` 且（`thread.is_awaiting_keyframe()` 或 `*thread.discard_queue` 为 `true`），若 `poll_recovery_refresh(now)` 到期，自动调用 `self.handler.refresh_video(display as _)`，并在 `VRV1` 激活时同步通过 `kcp.request_video_keyframe(display as u16)` 发带外 `VRV1_KIND_PLI`，配合 `throttled_log!(5s, warn, ...)` 留证。
   - 在 Stage 2 客户端热切提交（`UpgradeEvent::Swapped`）时复位各 `VideoThread` 的 `last_recovery_refresh_at = None` 与 `recovery_attempts = 0`，避免切前节流拖慢切后首关键帧恢复。

### 2.2 Contract B · `VRV1` 传输自愈与服务端热切换清理（`src/vibe_p2p/video_channel.rs` · `src/kcp_stream.rs` · `src/server/connection.rs`）

1. **服务端热切换队列原子复位（`src/server/connection.rs`）**：
   - 在 `VideoOutboundQueue` 新增 `reset_on_hot_swap(&mut self, is_relay: bool, now: Instant) -> Vec<DroppedVideoFrame>`：
     - 更新 `max_video_frames` / `max_frame_age`；
     - 清除队内所有旧传输时代的 `Message::VideoFrame`（保留 `Misc::SwitchDisplay` 等控制消息），返回被丢弃帧列表供调用方通知 `VIDEO_QOS` / `VideoFrameController` 解除阻塞；
     - 清空旧 `awaiting_keyframe` 与 `last_refresh_requested`，并开启 `require_keyframe_after_swap` 门控（每个 `display` 在收到热切后的首个关键帧前丢弃残留旧 P 帧，并将 `last_refresh_requested` 预置为 `now` 避免与 `connection.rs` 紧随其后的 `refresh_video_display(None)` 重复刷新；超 500ms 仍未出 IDR 时自动重触发刷新）。
2. **`VRV1` `RxEngine` 周期 `PLI` 重试与码率感知 `hard_cap`（`src/vibe_p2p/video_channel.rs`）**：
   - `DisplayGopState` 新增 `idle_pli_retries: u32`（收到关键帧或解除 `awaiting_keyframe` 时清零）。
   - `RxEngine::maintenance_tick(now)` 新增空转 `awaiting_keyframe` 巡检：对所有 `st.awaiting_keyframe == true` 且当前 `self.frames` 中无该 `display_id` 在途关键帧组装条目的显示器，按 `max(pli_throttle(), 500ms)` 退避至 `2000ms` 周期重发 `VRV1_KIND_PLI`。
   - `RxEngine::maintenance_tick(now)` 的在途帧硬上限改为按帧字节数与 `GCC_MIN_BITRATE_KBPS`（`1000 kbps = 125 B/ms`）动态计算：`expected_tx_ms = (frame_bytes * 8 / GCC_MIN_BITRATE_KBPS) + 2 * srtt_ms`，`frame_hard_cap = (expected_tx_ms * 2).clamp(1200ms, 4000ms)`；仅影响活跃收片中的超大关键帧，`idle_age >= timeout` 断流快速过期规则保持不变。
3. **`inbound_tx` 满队自愈、控制端主动 `PLI` 与 `Pli` 独立保底通道**：
   - 将 `dispatch_rx_actions` 与 `run_rx_maint_task` 的 `inbound_tx.try_send` 收口为统一辅助方法：一旦发生 `TrySendError::Full(dropped)`，立即对 `dropped.display_id` 标记 `awaiting_keyframe = true`、清理其 `ready_frames` 并将即时 `VRV1_KIND_PLI` 追加进回包列表（带 5s 节流 `WARN`）。
   - 暴露 `VideoChannel::request_keyframe(&self, display_id: u16)` 与 `KcpStream::request_video_keyframe(&self, display_id: u16)`，供控制端 `status_timer` 看门狗触发带外 `VRV1_KIND_PLI`（使用 `try_send` 非阻塞发送，绝不阻塞 `io_loop`）。
   - 将服务端 `VideoChannelEvent` 投递拆分为**独立 `pli_tx/pli_rx`（`mpsc`, cap 32）+ 最新值覆盖 `gcc_tx/gcc_rx`（`tokio::sync::watch`）**，封装为 `VideoChannelEventRx::recv(&mut self)`（`biased;` 优先消费 `Pli`），从结构上杜绝 `GccBitrateUpdate` 挤丢 `Pli`。
   - 为 `run_tx_pacer_task` 与 `run_rx_maint_task` 的 `udp.send` 错误补充 `throttled_log!(5s, warn, ...)` 留证。

### 2.3 Contract C · macOS 采集（SCK）与硬件编码（VideoToolbox）停流自愈（`src/platform/macos_sck.mm` · `libs/scrap/src/quartz/` · `libs/scrap/src/common/quartz.rs` · `src/platform/macos_vt_zerocopy.mm` · `libs/scrap/src/common/macos_vt.rs` · `src/server/video_service.rs`）

1. **`SCStream` / `CGDisplayStream` 停流状态向上传播**：
   - `src/platform/macos_sck.mm` 在 `VibeSckStreamDelegate` 中追踪 `_stream_stopped`（在 `stream:didStopWithError:` 与 `SCFrameStatusStopped` 置 `true`）及 `_consecutive_dim_mismatch`（连续 `>= 5` 帧尺寸与 `_expectedWidth/_expectedHeight` 不符时置 `_stream_stopped = true`，匹配即清零）；导出 `extern "C" bool MacSckCapturerIsStopped(void *handle)`。
   - `libs/scrap/src/quartz/capturer.rs` 暴露 `pub fn is_stopped(&self) -> bool`（统一覆盖 `ScreenCaptureKit` 与 `DisplayStream`）。
   - `libs/scrap/src/common/quartz.rs` 在 `Capturer::frame()` 中检查 `inner.is_stopped()`（等待前及 `take_wait` 返回 `None` 后），为 `true` 时输出 `log::warn!` 并返回 `Err(io::Error::new(io::ErrorKind::BrokenPipe, "macOS capture stream stopped"))`，由 `video_service` 退出内循环并经 `GenericService` 自动重建采集器与编码器。
2. **`MacVtEncoder` 零包输出感知与 `video_service` 熔断重建**：
   - `src/platform/macos_vt_zerocopy.mm` 在 `vt_encode_output_callback` 中检测 `info_flags & kVTEncodeInfo_FrameDropped`，当回调 `status == noErr` 但因 `FrameDropped` 或空样本未产出有效数据时显式计数/标记，避免静默无声。
   - `src/server/video_service.rs`：
     - `OPTION_REFRESH` 分支在调用 `handle_one_frame(..., EncodeInput::Repeat, ...)` 后，若 `result.send_conn_ids.is_empty()`（未产出关键帧包），严禁继续宣称 `in-place keyframe refresh completed`，必须打 `log::warn!` 并 `bail!("SWITCH")` 重建采集器/编码器；
     - 实时帧编码路径维护 `consecutive_empty_encodes: u32`（有有效包即清零），连续达到 `MAX_CONSECUTIVE_EMPTY_ENCODES = 15` 帧实时输入产出 0 包时打 `log::warn!` 并 `bail!("SWITCH")`；
     - 修正 `send_counter` 计数边界：仅当 `!result.send_conn_ids.is_empty()` 时递增 `send_counter`。

---

## 3. 验收基线

| 维度 | 客观验收标准 |
|---|---|
| **P0 控制端队列与 `discard_queue` 闭环** | Rust 单测覆盖：① `VRV1` 连续 9 帧突发（`K + 8 P`）入队 0 丢帧、0 驱逐关键帧；② 超过 `VRV1_CLIENT_QUEUE_CAP (16)` 时尾部丢弃保留队头关键帧 `K` 与合法前缀；③ `RTT < 500ms` 连续溢出与 `RefreshVideoDisplay` 置位 `discard_queue` 后，即使关键帧丢失，P 帧驱动与 `status_timer` 看门狗按退避自动重发刷新直至关键帧到达复位状态。 |
| **P1 热切清理与 `VRV1` 自愈** | Rust 单测覆盖：① `VideoOutboundQueue::reset_on_hot_swap` 清空旧中继 `VideoFrame`、保留 `SwitchDisplay`、拦截热切前残留 P 帧直至首个新 IDR；② `RxEngine::maintenance_tick` 在 `awaiting_keyframe == true` 且完全空闲时周期重发 `PLI`；③ 慢链大关键帧（如 250 KB）活跃收片超过 `1200ms` 不被误杀、断流仍快速超时；④ `inbound_tx` 满队回退 `awaiting_keyframe + PLI`；⑤ 连续 100 次 `GccBitrateUpdate` 永不挤丢 `Pli`。 |
| **P1 macOS 采集/编码停流自愈** | 编译与单测覆盖：`MacSckCapturerIsStopped` / `quartz::Capturer::is_stopped` 接口就位；`video_service` 连续空编码阈值与刷新零包触发 `SWITCH` 判定逻辑有单测覆盖。 |
| **全局编译、单测与防劣化门禁** | `cargo test --offline -p base && cargo test --offline --lib`、`cargo check --offline --bin service` 全绿；`./scripts/run-anti-regression-bench.sh --all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 严格返回 **`exit 0`（`ALL GATES PASS`）**；`git diff libs/hbb_common src/flutter_ffi.rs` 为空。 |

---

## 4. 明确非目标（Explicit Non-Goals）

- 不修改 `VRV1` / `VRI1` 线上报文魔数、包头或加密格式，保持与既有客户端/被控端 100% 线上互通；
- 不修改 `UdpQosMonitor` 的 `avg_fps >= 3` 切中继阈值（静止桌面本就是合法 0fps，不能因静止画面把健康 P2P 误切至中继）；
- 不修改 `libs/hbb_common` 子模块，不新增任何 FRB 导出，不运行 `flutter_rust_bridge_codegen`；
- 不改动 Flutter UI / 文案，不改动 Windows / Linux / Android 平台采集或编码实现；
- 不调整或放宽 `docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 基线阈值。

---

## 5. 决策台账（Decision Ledger）

| 编号 | 锁定决策 | 核心依据 |
|---|---|---|
| **D1** | `VRV1_CLIENT_QUEUE_CAP` 由 `6` 调整为 `16`（`>= 1 + MAX_DISPLAY_READY_FRAMES (8)`），且溢出时采用「丢弃入队尾部 P 帧 + 保留队内连续 GOP 前缀」替代盲目队头 `pop()` | 彻底消除单次 `VRV1` NACK 突发自踢刚到达关键帧的缺陷，同时避免把健康已入队的 `K + P1..Pn` 全部浪费。 |
| **D2** | 在 `VideoThread` 上以 `KeyframeRecoveryState` 统一驱动 P 帧入口丢弃与 `status_timer`（1s）带退避（`500ms -> 1s -> 2s`）双路自愈看门狗，并在 `VRV1` 激活时双发 KCP `RefreshVideoDisplay` + 带外 `VRV1_KIND_PLI` | 无论处于持续低码率 P 帧流还是完全静止画面，任何 `discard_queue == true` 都将在 1–2s 内确定性自愈，彻底消灭永久 0fps 黑洞。 |
| **D3** | 服务端 `VideoOutboundQueue::reset_on_hot_swap` 清空旧中继视频帧、保留控制消息，并对首个新通道关键帧前置门控 | 从根源消灭热切后旧中继 P 帧灌入新建 `VRV1` 通道引发的 PLI 风暴。 |
| **D4** | `VideoChannelEvent` 将高频标量 `GccBitrateUpdate` 迁至 `tokio::sync::watch`、为 `Pli` 保留独立高优通道；`RxEngine` 动态放宽活跃大关键帧 `hard_cap` 至 `[1200ms, 4000ms]` 并补齐空闲 `awaiting_keyframe` 周期 `PLI` 重试 | 既符合最新值覆盖语义消除队列拥堵，又在零正常路径延迟代价下彻底解决慢链大关键帧活锁与静帧失步。 |
| **D5** | 不修改 `UdpQosMonitor` 在 `0 fps` 下的切中继策略 | 静止桌面 0fps 是正常工况，切中继既不能修客户端队列死锁又会劣化健康 P2P 体验；0fps 异常由 Contract A/B/C 的关键帧自愈与停流重建直接闭环。 |
| **D6** | 通过 `MacSckCapturerIsStopped` C ABI 与 `video_service` 连续空包熔断直接触发既有 `SWITCH` 重建机制，不引入平行重建线程 | 复用 `GenericService` 既有生命周期与安全状态机（含隐私模式联动），保持 KISS 零额外复杂度。 |
