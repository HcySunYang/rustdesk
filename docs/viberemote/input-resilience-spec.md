# VibeRemote · iOS 远控鼠标与输入管线可靠性及异常诊断规格说明书

> **文档定位**：根治 iOS 控制端操作 macOS 被控端时偶发出现的「光标视觉上可移至链接上方，但不触发悬停小手、点击完全无响应、如同鼠标不存在，切屏偶可恢复、重进桌面可恢复」故障，确立 **「VRI1 释放必达 + 黑洞自动熔断回退 KCP + macOS 按键/手势零卡死自愈 + iOS 触控生命周期零残留 + 异常边沿低频留证」** 的全链路技术契约与硬不变量。
>
> **关联文档**：[low-latency-spec.md](./low-latency-spec.md) · [keyboard-fidelity-spec.md](./keyboard-fidelity-spec.md) · [privacy-mode-resilience-spec.md](./privacy-mode-resilience-spec.md) · [ios/remote-ux-v2-spec.md](./ios/remote-ux-v2-spec.md) · [docs/outline.json](../outline.json)

---

## 1. 问题定义与硬不变量

### 1.1 故障机理与根因链
在 iOS 触控板模式下，本地画布光标由 `_commitClampedRemoteCursor` 乐观先行绘制（`cursorModel.moveLocal`），远端鼠标事件异步发送（`inputModel.moveMouse` / `inputModel.sendMouse`）。因此一旦远端 macOS **未收到**鼠标事件、或**未将其作为正常 `MouseMoved` / `LeftMouseDown` 分发**，用户就会看到光标移到了链接上却不变小手、点击毫无反应，体感如同鼠标不存在。

全链路审计与代码核查确认以下三类真实结构性缺陷：
1. **`VRI1` 裸 UDP 输入通道无 ACK 熔断回退，且释放/结束事件 35ms 后永久放弃**：
   - iOS 经公网/蜂窝接入时先走 TCP Relay，约 8–10 秒后热切至 P2P/UDP 并激活 `VRI1`（`fast_input=true`）。激活后，所有 `MouseEvent` / `KeyEvent` 只要本机 `udp.try_send` 成功即直接返回，绝不走可靠 KCP。
   - `VRI1` 对可靠输入的重传窗口极短（`Down` / `Trackpad Scroll` 仅 10ms 重试 1 次；`MouseUp` / `KeyUp` 仅 10ms + 35ms 重试 2 次），超窗后永久丢弃、无 KCP 兜底；且收到 `INPUT_ACK` 仅取消重传，没有任何“连续无 ACK 触发熔断降级回 KCP”机制。
   - 需明确网络边界：`VRI1` 与 `KCP` 共用同一底层 `UdpSocket`，若物理层上行 UDP 彻底全断，KCP 上行同样无法送达（需靠超时重连恢复）；但面对 **（a）公网/蜂窝 >35ms 突刺丢包或高抖动**（KCP 有完整 ARQ 重传而 `VRI1` 35ms 即永久放弃）以及 **（b）KCP 仍畅通但 `VRI1` 静默失灵/失同步的逻辑黑洞**（如热切竞态中客户端早于服务端 `arm_fast_input`、对端通道停用/校验丢弃/入队满导致 `VRI1` 包被静默吞掉），释放兜底与熔断降级回 KCP 可在不重连的前提下立即恢复输入控制。
2. **macOS 被控端按键卡死（`NSEvent.pressedMouseButtons != 0`）导致全链路退化为 `*MouseDragged` + 伴随手势悬空**：
   - `Enigo::mouse_move_to_impl` 在检测到 `NSEvent.pressedMouseButtons` 任意位（左/右/中键）非零时，会把所有移动事件转为 `LeftMouseDragged` / `RightMouseDragged` / `OtherMouseDragged`，不再发送 `MouseMoved`。在 macOS 上，`*MouseDragged` 不会触发网页链接的小手悬停态；一旦右键或中键 `Up` 丢包卡死，后续左键点击会被应用忽略且无法自我解除。
   - 服务端当前无 `conn_id -> pressed_buttons` 归属追踪；`reset_input_ondisconn()` 实际上仅在 `Connection::handle_input` 线程刚启动时被调用一次，且内部不释放鼠标按键；`Connection::on_close`（仅在 KVM 连接关闭时释放键盘修饰键）与 `handle_input` 线程退出路径均未释放远控遗留的鼠标按键。伴随滚动手势 `CGEventType(29)`（`IOHID_EVENT_TYPE_SCROLL`）在 `Trackpad ended` 丢失或断连时亦无服务端取消收尾（切 Space 有时会迫使 WindowServer 强制取消手势从而偶发恢复）。
3. **iOS 侧触控生命周期清理与光标复位缺口 + 异常现场可观测性缺失**：
   - `VibeIosRemotePage` 在 App 进入 `inactive` / `paused` / `hidden` / `detached`、触发重连（`vibeReconnectState.active`）或切屏时，未主动对 `VibeIosTouchGestureRegion` 内部多指状态机执行 `cancelAll()`（若系统漏发 `PointerCancelEvent`，脏指针会残留于 `_pointers` 并干扰后续单指操控）；
   - `shouldShowVibeIosFloatingMouseOverlay` 不依赖 `_appLifecycleState` 与 `vibeReconnectState.active`，切后台或重连期间 `visible` 保持 `true`、`VibeIosFloatingMouseOverlay` 不会触发 `_releaseAllHeldControls()`；即使 Page 层 `_releaseActiveTouchDrags` 释放了 `_isFloatingLeftButtonDown`，Overlay 内部仍残留 `_leftPointerId`，且右键（`_rightPointerId`）、中键（`_middlePointerId`）与滚轮槽（`_scrollPointerId`/`_scrollDragging`）均未随生命周期强制复位与补发释放；
   - `CursorModel.clear()` 存在 `_x = -10000` 重复赋值笔误（漏清 `_y` 与 `_displayOriginX/Y`，属于关闭会话复用单例时的次要残留缺口，虽非会话中途失灵主因，但应同步根治）；
   - 正常链路虽禁打高频日志，但当前在 `VRI1` 丢 ACK、幽灵按键、越界坐标、权限丢包等异常边沿也完全无低频 `WARN` 留证，导致线下复现难以一锤定音。

### 1.2 硬不变量（Hard Invariants）
1. **洁净网络零性能劣化（P0）**：在 `VRI1` 正常收到 `INPUT_ACK` 的洁净网络中，不得增加任何热路径 RTT、不得向 KCP 发送重复输入包；交付前必须通过 L1 传输防劣化基准检查且严格 **`exit 0`（`ALL GATES PASS`）**。
2. **释放必达且绝不误杀新操作（P0）**：任何 `MouseUp`、`KeyUp`、`Trackpad ended/momentum_end` 在 `VRI1` 最终重传后仍未获 ACK 时，必须通过主可靠 KCP 流补发；补发前必须校验同一按键/鼠标键未在更晚序号被重新按下，防止过时释放打断用户正在进行的新拖拽或长按。
3. **`VRI1` 持续无 ACK 自动熔断（P0）**：`VRI1` 连续多次可靠输入未获 ACK 时（覆盖 `VRI1` 逻辑黑洞、热切失同步或严重高抖动丢包），必须在当前 `KcpStream` 生命周期内自动熔断降级至可靠 KCP 通道；只要底层 KCP 仍通，用户无需退出重进桌面即可恢复鼠标与键盘控制（若物理层 UDP 完全中断，则继续由既有连接超时/重连机制接管）。
4. **macOS 本地物理键鼠零误伤（P0）**：服务端自动释放卡死鼠标键必须以远控持有记录（`conn_id -> button mask`）或隐私模式物理 HID 隔离态为依据，**严禁**在非隐私模式下粗暴抬起坐在 Mac 前的本地物理用户正在按住的鼠标键。
5. **高频零刷屏、异常有留证（P0）**：正常每帧/每包鼠标移动与点击路径严禁新增 `INFO`/`DEBUG`/`WARN` 日志；所有诊断日志仅在真实异常边沿触发，且强制使用一次性状态翻转日志或 `throttled_log!`（`>= 5s` 节流），严禁泄露用户屏幕内容、键盘明文或敏感凭据。
6. **底座与 Apple-only 约束（P0）**：零新增 FRB 导出（禁改 `src/flutter_ffi.rs` 导出面、禁跑 `flutter_rust_bridge_codegen`）、默认零改动 `libs/hbb_common`、严守纯 Apple 生态、Rust 生产代码禁 `unwrap()`/`expect()`、Flutter 100% 通过 `vibe_l10n_guard_test` 与 `vibe_legacy_ui_guard_test`。

---

## 2. 三层架构与接口契约

### 2.1 Contract A · `VRI1` 释放回退与黑洞熔断（`src/vibe_p2p/fast_input.rs` · `src/kcp_stream.rs` · `src/client/io_loop.rs`）

1. **释放/相位收尾分类扩展（`classify_fast_input`）**：
   - 将 `MOUSE_TYPE_TRACKPAD` 且滚动相位为 `MOUSE_SCROLL_PHASE_ENDED` 或 `MOUSE_SCROLL_PHASE_MOMENTUM_END` 的 `MouseEvent` 统一识别为 `is_release = true`（与 `MOUSE_TYPE_UP`、`KeyEvent { down: false, press: false }` 同等享受二次重传与 KCP 释放兜底）。
2. **释放事件超时回退可靠 KCP（无乱序风险）**：
   - 为每条进入 `PendingRetry` 的可靠输入记录 `is_release`、轻量释键标识 `ReleaseTarget`（鼠标按钮 bit / 键码标识 / 滚动相位收尾）及原始 `Message`（仅当 `is_release == true` 时保留 `Option<Message>`，受 `MAX_PENDING_RETRIES = 64` 严格有界）。
   - `FastInputChannel` 维护每个 `ReleaseTarget` 最近一次“按下/开始”的单调序号 `last_press_seq`：
     - 收到对应 `MouseDown` / `KeyDown` / `Trackpad began` 时记录其 `seq`；
     - 当 `is_release == true` 的 `PendingRetry` 完成最后一次 UDP 重传（`35ms`）后，再等待有界 ACK 宽限窗（以 `ACK_FALLBACK_GRACE = 80ms` 为低 RTT/冷启动下限，在 `KcpStream::connect_with_vibe_options` 建连时以 1-RTT 握手耗时预热并在后续结合实测 `INPUT_ACK` / `TestDelay` EWMA `srtt + 4 * rttvar + 20ms` 动态自适应并钳位于 `[80ms, 500ms]`，确保 LAN/低延迟黑洞极速兜底且健康 110–180ms 蜂窝/跨区公网冷启动首包即零误触发）；
     - 若期间收到 `RetryCmd::Ack(seq)`，立即移除该条目、零回退；
     - 若宽限到期仍未收到 ACK：检查该释放事件的 `seq > last_press_seq(target)`（确认期间用户未重新按下同一按键/开始新滚动），成立则将 `Message` 推入有界通道 `fallback_tx`（容量 `<= 64`），由 `KcpStream::take_fast_input_fallback_rx()` 交付 `io_loop.rs` 经主可靠 KCP `Stream` 立即补发，并输出节流 `WARN` 日志（`5s`）。
3. **`VRI1` 逻辑黑洞 / 高丢包熔断器**：
   - `FastInputChannel` 维护连续未 ACK 计数器 `consecutive_unacked_reliable: AtomicU32` 与熔断标志 `circuit_open: AtomicBool`：
     - 任何一次有效 `VRI1_KIND_INPUT_ACK` 到达立即将 `consecutive_unacked_reliable` 归零；
     - 任意 `VRI1_KIND_RELIABLE_INPUT`（含 `Down` / `Up` / `Scroll` / `Key`）走完其全部重传 + `ACK_FALLBACK_GRACE` 宽限仍未获 ACK，即递增 `consecutive_unacked_reliable`；
     - 一旦达到 `VRI1_BLACKHOLE_THRESHOLD = 3`：置 `circuit_open = true`，打一条一次性 `log::warn!` 记录熔断原因与计数。
   - 当 `circuit_open == true` 时，`FastInputChannel::try_send` 立即返回 `None`，`io_loop.rs` 透明回退至主可靠 KCP `Stream` 发送全部后续 `MouseEvent` / `KeyEvent` / `TestDelay`（直至本次连接结束或下一轮热切换建立新 `KcpStream`）。
   - `io_loop.rs` 在主 `tokio::select!` 中接入 `recv_fast_input_fallback(&mut fast_input_fallback_rx)`，收到兜底消息后在 `self.is_connected` 时经 `self.send_peer_msg(&mut peer, &msg, true).await` 发送；在热切换 `UpgradeEvent::Swapped` 时同步替换为新 `kcp` 的 `take_fast_input_fallback_rx()`。

### 2.2 Contract B · macOS 被控端按键/手势防卡死自愈与低频异常诊断（`libs/enigo/src/macos/macos_impl.rs` · `src/server/input_service.rs` · `src/server/connection.rs`）

1. **远控鼠标按键归属追踪与断连精准释放**：
   - 在 `src/server/input_service.rs` 维护按连接隔离的远控按下按键掩码表 `REMOTE_PRESSED_MOUSE_BUTTONS`（映射 `conn_id -> u8`，bit 0..4 对应 Left/Right/Middle/Back/Forward）：
     - `handle_mouse_simulation_` 成功执行 `MOUSE_TYPE_DOWN` 时置位对应按钮 bit，执行 `MOUSE_TYPE_UP` 时清位。
   - 暴露 macOS 清理函数 `release_remote_mouse_buttons_for_conn(conn_id: i32)`（投递至 `QUEUE` 主队列执行，与 `ENIGO` 串行）：
     - 取出该 `conn_id` 残留的非零按键掩码；对其中在系统当前 `Enigo::pressed_buttons_mask()` 中仍为按下态的按钮逐一补发 `en.mouse_up(btn)` 并输出一条 `log::warn!`；
     - 必须在 `Connection::on_close` **与** `handle_input` 线程退出两处同时调用（不依赖是否开启 KVM，覆盖全部远控断开、重连接管与异常断链场景；在 `handle_input` 消费完 `tx_input` 剩余消息退出时再次兜底，消除 `on_close` 与残留 `MouseDown` 的竞态）。
2. **幽灵 `pressedMouseButtons` 巡检与自愈**：
   - 在 `Enigo`（macOS）暴露只读查询 `pressed_buttons_mask() -> usize` 供 `input_service.rs` 使用。
   - 当 `handle_mouse_simulation_` 处理 `MOUSE_TYPE_MOVE` 时读取 `sys_pressed = en.pressed_buttons_mask()`：
     - 若 `sys_pressed != 0` 且当前所有活跃远控会话合计 `REMOTE_PRESSED_MOUSE_BUTTONS == 0`：
       - **隐私模式开启（本地物理 HID 已被 `MyEventTapCallback` 阻断）**：可 100% 确定该按键绝非本地物理用户按住，立即对 `sys_pressed` 中置位的标准鼠标键（Left/Right/Middle/Back/Forward）补发 `en.mouse_up(btn)` 解除 `*MouseDragged` 死锁，并输出节流 `WARN` 日志（`5s`）；
       - **非隐私模式**：不误抬本地物理鼠标，仅通过 `throttled_log!(5s, warn, ...)` 记录现场状态（`sys_pressed`、`conn_id`、`privacy_active=false`、`kvm_remote_focus`）。
3. **伴随滚动手势（`CGEventType::Gesture`）服务端防悬空收尾**：
   - 在 `src/server/input_service.rs` 维护 `MACOS_SCROLL_GESTURE_ACTIVE: Mutex<Option<i32>>`（记录开启了 `BEGAN` 相位的 `conn_id`）：
     - `MOUSE_TYPE_TRACKPAD` 发出 `CG_SCROLL_PHASE_BEGAN` 时置为 `Some(conn)`；发出 `CG_SCROLL_PHASE_ENDED` / `CG_SCROLL_PHASE_CANCELLED` 时清空；
     - 当对应连接断开（`release_remote_mouse_buttons_for_conn` / `reset_input`），或同连接在滚动手势未结束态下收到 `MOUSE_TYPE_DOWN` 点击事件时，自动向 `Enigo` 补发一次零位移 `CG_SCROLL_PHASE_CANCELLED` 收尾并打节流 `WARN` 日志，避免 AppKit/WindowServer 停留在悬空手势状态。
4. **低频异常现场诊断日志（全链路抓现场）**：
   - 正常路径保持 0 日志开销；在以下异常边沿使用 `throttled_log!(Duration::from_secs(5), warn, ...)` 记录结构化诊断信息（零明文/零敏感信息）：
     - `Connection::on_message` 收到绝对坐标 `MouseEvent`（`MOUSE_TYPE_MOVE`）且经 `Retina::on_mouse_event` 换算后坐标落在当前全部 `displays` 的**逻辑矩形**之外（**HiDPI 坐标单位不变量**：`DisplayInfo.x / y` 为逻辑起点，而 `DisplayInfo.width / height` 在 `scale > 1.0` 时为物理采集像素，换算后 `me.x / me.y` 已为逻辑点坐标；因此越界判断必须以 `[d.x, d.x + (d.width as f64 / d.scale.max(1.0)).round()) × [d.y, d.y + (d.height as f64 / d.scale.max(1.0)).round())` 为准，严禁直接对比未缩放的 `d.width / d.height`）；
     - `Connection::on_message` 因 `!self.peer_keyboard_enabled()` 丢弃非 `show_my_cursor` 的 `MouseEvent`；
     - 上述 `VRI1` 释放回退、黑洞熔断、幽灵按键自愈/告警、悬空滚动手势取消。

### 2.3 Contract C · iOS 端触控状态机生命周期清理与 `CursorModel.clear()` 修复（`flutter/lib/mobile/widgets/vibe_ios_touch_controller.dart` · `flutter/lib/mobile/pages/vibe_ios_remote_page.dart` · `flutter/lib/mobile/widgets/vibe_ios_floating_mouse_overlay.dart` · `flutter/lib/models/model.dart`）

1. **触控状态机主动复位**：
   - 为 `VibeIosTouchGestureRegion` 增加轻量复位信号（如 `resetRevision: int` 或极简 controller），变化时同步触发 `_machine.cancelAll()` 清空残留 `_pointers`、取消长按/双指定时器并释放进行中的拖拽/滚屏。
   - 在 `VibeIosRemotePage` 的 `didChangeAppLifecycleState(inactive / paused / hidden / detached)`、进入重连态（`vibeReconnectState.active == true`）以及显示切换时递增该复位信号。
2. **悬浮鼠标键生命周期全量释放（含内部指针清理与左键防重）**：
   - 为 `VibeIosFloatingMouseOverlay` 增加与上述生命周期/重连同步的外部复位信号，在 `VibeIosRemotePage` 进入后台（`inactive`/`paused`/`hidden`/`detached`）或重连态（`vibeReconnectState.active == true`）时主动触发 `_releaseAllHeldControls()`：
     - 清空 Overlay 内部全部持有状态（`_leftPointerId`、`_rightPointerId`、`_middlePointerId`、`_scrollPointerId`、`_scrollDragging`、`_scrollThumbOffset`），避免恢复前台后因未收到 `PointerCancelEvent` 导致按钮被 `if (_*PointerId != null) return;` 锁死；
     - 向远端补发对应的左/右/中键 `up` 与滚轮 `scrollCancel`；
     - **防重复释放不变量**：必须与 Page 层 `_releaseActiveTouchDrags` 协调去重（例如统一经由 Overlay 复位回调清除 `_isFloatingLeftButtonDown` 或在释放前判断持有态），**严禁**对已按住的悬浮左键同时通过 `_releaseActiveTouchDrags` 和 `_releaseAllHeldControls` 重复补发两次 `MouseUp`。
3. **`CursorModel.clear()` 笔误修复**：
   - 修正 `flutter/lib/models/model.dart` 中重复赋值 `_x = -10000; _x = -10000;` 的缺陷，统一复位 `_x = -10000`、`_y = -10000`、`_displayOriginX = 0`、`_displayOriginY = 0`（清除会话关闭复用 `gFFI` 单例时的坐标/原点残留）。

---

## 3. 验收基线

| 维度 | 客观验收标准 |
|---|---|
| **`VRI1` 释放必达** | 单测模拟 100% 丢弃 `VRI1` `MouseUp` / `KeyUp` / `Trackpad ended` 包：在宽限窗到期后自动从 `fallback_rx` 吐出对应可靠补发包；若期间用户已重新按下同一按键，则不误发过时 `Up`。 |
| **`VRI1` 黑洞熔断** | 单测模拟 3 次连续 `VRI1` 可靠输入无 ACK：触发 `circuit_open == true`，后续 `try_send` 立即返回 `None` 透明回退 KCP；洁净网络（ACK 正常返回）时 0 次误触发、0 次 KCP 冗余回退。 |
| **macOS 按键与手势防卡死** | 单测覆盖：远控按下左/右/中键后异常断连 → 自动按归属掩码释放对应按键；隐私模式开启下出现无远控持有的幽灵按键 → 自动解除；`Trackpad BEGAN` 未收 `ENDED` 即点击或断连 → 自动补发 `CANCELLED` 收尾。 |
| **异常低频留证** | 单测验证 Retina HiDPI 逻辑矩形（`width / scale`）越界坐标判断、权限丢弃与节流逻辑；正常高频鼠标移动路径零新增 `INFO`/`DEBUG`/`WARN` 日志。 |
| **iOS 状态机与光标复位** | Flutter 单测覆盖：后台生命周期/重连触发触控状态机清空 `_pointers` 与释放拖拽；悬浮左/右/中键与滚轮槽在后台/重连时清空内部 pointerId 并自动补发对应 `up` / `scrollCancel`（且悬浮左键绝不重复补发两次 `up`）；`CursorModel.clear()` 完整复位 `_x`/`_y`/`_displayOriginX`/`_displayOriginY`。 |
| **全局门禁** | `cargo test --offline -p base && cargo test --offline --lib`、`cargo check --offline --bin service`、`./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`（严格 `exit 0`）、`(cd flutter && flutter analyze --no-pub && flutter test --no-pub)`（含双静态守卫）全部通过。 |

---

## 4. 明确非目标（Explicit Non-Goals）

- 不修改 `VRI1` 线上报文魔数或破坏旧对端兼容性（完全兼容既有 4B `VRI1` 帧格式与握手能力位）；
- 不改变 `libs/hbb_common` 子模块，不新增 FRB 导出，不运行 `flutter_rust_bridge_codegen`；
- 不在 iOS 远控画布上新增冗余常驻提示 UI 或 `BackdropFilter`；
- 不改动 Windows / Linux / Android 平台输入实现；
- 不自动替非隐私模式下的本地物理用户强行抬起鼠标按键。

---

## 5. 决策台账（Decision Ledger）

| ID | 决策 | 结论与理由 |
|---|---|---|
| `D1` | `VRI1` 触发持续无 ACK（逻辑黑洞 / 高丢包）熔断后，是周期性半开试探恢复，还是当前 `KcpStream` 生命周期内持久降级回 KCP？ | **当前 `KcpStream` 生命周期内持久降级回 KCP（直至重连或下次热切换建立新 `KcpStream`）**。避免在 `VRI1` 失同步或高抖动网络下反复半开试探吞掉用户点击；底层 KCP 在物理链路存活时具备完整 ARQ 可靠送达（若物理 UDP 完全中断，则由既有超时重连接管）。 |
| `D2` | `VRI1` 超窗未 ACK 的 `MouseDown`/`KeyDown` 是否回退 KCP 重发？ | **不重发过时 `Down`，仅对释放/收尾类事件（`MouseUp`/`KeyUp`/`Trackpad ended/momentum_end`）执行带序号守卫的 KCP 兜底，并将全部未 ACK 可靠事件计入熔断器**。彻底消除 100ms+ 迟到误点击/幽灵双击风险，同时保证绝不卡键/卡鼠标。 |
| `D3` | macOS 检测到 `NSEvent.pressedMouseButtons != 0` 且远控无持有记录时，何时自动补发 `mouse_up`？ | **仅在隐私模式激活（物理 HID 已被 EventTap 屏蔽，排除物理用户按住可能）时自动补发 `mouse_up` 自愈；非隐私模式仅打 5s 节流诊断日志，绝不误伤本地物理操作**。 |
| `D4` | 诊断日志级别与节流策略 | 正常鼠标路径维持 0 日志；所有异常边沿采用一次性状态翻转日志或 `>= 5s` `throttled_log!`，兼顾抓现场能力与零性能回归。 |
