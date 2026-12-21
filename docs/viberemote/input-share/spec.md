# VibeRemote · 跨 Mac「键鼠共享（Input Share / 软件 KVM）」工程与协议规格书（Production Spec · V1.0）

- **文档状态**：`V1.0 · 正式定稿（基于 research.md D1–D6 全部拍板项锁定跨层契约）`
- **对应路线图阶段**：`Phase 1L`（Task `K0` Figma 先行敲定 → `K1`–`K6` 研发实施）
- **目标平台**：macOS 12.3+（Apple-only；严守 KISS / YAGNI，不做 Windows / Linux / Android 适配）
- **关联文档**：[research.md](./research.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [roadmap.md](../roadmap.md) · [p2p-traversal-spec.md](../p2p-traversal-spec.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [AGENTS.md](../../../AGENTS.md)

---

## 1. 产品与工程目标（First-Principles SLO）

将并排摆放的多台 Mac（主力实测基线：有线+Wi-Fi 双网卡 **Mac mini 双屏** + 企业 Wi-Fi **MacBook Pro 外接屏**）通过 VibeRemote 统一为「**同一套 Apple Magic Mouse + 键盘无缝操控、双向共享剪贴板、支持跨屏幕边缘原生拖拽文件进 AI Agent Chatbox**」的零硬件软件 KVM 体验：

| 维度 | 目标值（SLO） | 衡量口径 |
| :--- | :--- | :--- |
| **输入延迟（企业 Wi-Fi 同子网）** | 单向 `< 10 ms`（稳态 `VRI1` + WMM 高优） | 无明显指针发飘；显著优于冷探测 `P50 26.8 ms` |
| **输入延迟（雷雳/USB-C 线 `bridge0`）** | 单向 `< 0.5 ms`（零抖动） | 物理插线自动优先命中，无需任何手工配置 |
| **Magic Mouse 滚动还原度** | 100% 像素级连续滚动 + 原生惯性 + 水平滑 + 一致自然方向 | 无离散滚轮卡顿、无方向反转 |
| **被控端资源开销** | CPU `< 2%`、0 视频编码、0 紫点录屏图标、0 录屏权限依赖 | `OptionMessage.disable_video = Yes` 跳过视频/音频订阅 |
| **防锁死安全性（P0）** | 100% 本地硬逃逸 + 断连/超时/崩溃自动恢复光标与修饰键 | 任何异常绝不导致本地或远端键鼠锁死 |
| **跨边缘文件拖拽** | `< 50 MB` 附件直拖入 Cursor / VS Code / Chrome / Claude Chatbox 100% 成功 | 真实 `file://` URL + 原生 `NSDraggingSession`，支持双方向拖 |
| **既有视频远控回归** | **0 回归**（普通远控路径 100% 未变更） | `anti-regression-benchmark-spec.md` 锁定基线零影响 |

---

## 2. 工程硬红线与明确非目标（Non-Goals）

### 2.1 七条不可突破红线（P0）
1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出**：
   - 所有协议增量全部放在工作区 crate `libs/base/protos/message.proto`；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层通信全部复用既有 `Config` / `main_get_common` / `main_set_common` / `push_global_event` / `viberemote/host` `MethodChannel` 与必要时的独立 `#[no_mangle] pub extern "C"` 符号。
2. **零改动 `deploy/` 与阿里云三项目零侵入**：纯客户端专项，严禁触碰 `/opt/yanglao`、`/opt/cit`、`deploy/**` 与任何线上容器/端口。
3. **公开 Fork 零敏感信息**：代码、测试、日志、文档中 0 真实内网/公网 IP、0 真实 MAC、0 域名后缀、0 密码/Token/私钥；剪贴板明文与拖拽文件内容严禁打进日志。
4. **本地防锁死不可妥协（P0）**：
   - `CGEventTap` 回调最顶部必须硬编码并优先放行本地逃逸热键（默认 `⌃⌥⌘Esc`，辅助快速连按 3 次 `Esc`）；
   - 网络断连、心跳超时 `> 1500 ms`、EventTap 不可恢复、`SIGTERM`、`Drop` 与 `atexit` 均必须无条件恢复 `CGAssociateMouseAndMouseCursorPosition(true)` + 显示光标 + 停用 EventTap，并向被控端触发 `release_device_modifiers()`。
5. **跨边缘文件拖拽路径安全（P0）**：
   - 接收端临时落盘目录严格固定在 `~/Library/Caches/VibeRemote/KvmDrop/<uuid>/`（权限 `0700`）；
   - 必须严格净化对端传来的文件名（仅取 `Path::file_name()`，拒绝 `..`、绝对路径、符号链接逃逸、空名及非法控制字符），单次拖拽总字节数与文件数必须设硬上限（默认最多 `64` 个文件、流式落地受磁盘余量与大小门控防 DoS）。
6. **最小侵入与特性隔离**：
   - 新增 Rust 逻辑收敛在独立模块 `src/vibe_kvm/` 与 `src/platform/macos_kvm.mm`；共享核心文件（`connection.rs`、`io_loop.rs`、`input_service.rs`、`nat_probe.rs`）仅留薄钩子；
   - `disable_video != Yes` 时 100% 走既有视频远控路径，非 macOS 路径与旧版对端 100% 兼容不回归。
7. **Rust / Tokio 与 Flutter 纪律**：严守 `AGENTS.md`（生产代码 0 `unwrap()`/`expect()`、0 持锁跨 `.await`、0 异步内 `block_on`/`sleep`、高频事件仅 `trace!` 或 `throttled_log!`）；Flutter 100% `VibeL10n` 双语、0 远控/桌面浮层 `BackdropFilter`。

### 2.2 明确非目标（V1 Non-Goals）
- ❌ V1 不做自动对称双向抢焦点（`[D2]` 已拍板单向主控 + 双向剪贴板/文件 + 双向跨边拖放 + 支持从任一端发起切换主从）。
- ❌ V1 不做 1 拖 N 多机串联（优先把双 Mac 做到极致稳定，架构预留 peer 标识便于后续扩展）。
- ✅ 支持 macOS Magic Mouse 双指左右滑动切换全屏应用/桌面（Spaces）及触控板三/四指 DockSwipe 水平/垂直手势透传（`KvmControl.dock_swipe`）；暂不拦截通知中心边缘轻扫、捏合等其余私有手势。
- ❌ 不考虑 Windows / Linux / Android 端键鼠共享。

---

## 3. 锁定跨层契约（Just-In-Time Contract Freeze）

### 3.1 Protobuf 协议扩展（仅改 `libs/base/protos/message.proto`）

> 经实时源码核对：`OptionMessage` 当前最大字段号为 `23`（`preferred_virtual_height`），`Misc.union` 当前最大字段号为 `39`（`request_cursor_data`），以下字段号 100% 无冲突且对旧端向后兼容。

```protobuf
// 1) OptionMessage 新增（field 24）
message OptionMessage {
  // ... existing fields 1..23 ...
  BoolOption disable_video = 24;
}

// 2) KvmControl 统一控制子消息，挂入 Misc.union (field 40)
enum KvmEdge {
  KVM_EDGE_UNSPECIFIED = 0;
  KVM_EDGE_LEFT = 1;
  KVM_EDGE_RIGHT = 2;
  KVM_EDGE_TOP = 3;
  KVM_EDGE_BOTTOM = 4;
}

message KvmEdgeReturn {
  KvmEdge return_edge = 1;
  // 光标在返回共享边上的归一化位置 [0.0, 1.0]
  float axis_ratio = 2;
  // 是否正在携带文件拖拽返回主控端（K4 使用）
  bool dragging_files = 3;
}

message KvmEnterRemote {
  KvmEdge entry_edge = 1;
  // 光标进入对端共享边的归一化位置 [0.0, 1.0]
  float axis_ratio = 2;
  // 激活后对端监听哪条外边作为返回边（通常为 entry_edge 本身）
  KvmEdge return_edge = 3;
  // 返回边两端四角防误触死区（逻辑像素，默认 60）
  uint32 corner_deadzone_px = 4;
  // 返回边持续外推像素阈值（默认 12）
  uint32 edge_push_threshold_px = 5;
  // 是否由文件拖拽触发切入（K4 使用）
  bool dragging_files = 6;
}

message KvmDisplayRect {
  uint32 display_id = 1;
  sint32 x = 2;
  sint32 y = 3;
  uint32 width = 4;
  uint32 height = 5;
  bool is_primary = 6;
}

message KvmDisplaysSnapshot {
  repeated KvmDisplayRect displays = 1;
}

message KvmDragFileMeta {
  uint32 file_index = 1;
  string sanitized_name = 2;
  uint64 size_bytes = 3;
  bool is_dir = 4;
}

message KvmDragStart {
  string drag_id = 1;
  repeated KvmDragFileMeta files = 2;
  KvmEdge entry_edge = 3;
  float axis_ratio = 4;
  // true 表示 < 50MB 将立即推送实体文件块并落地为 file:// URL
  bool eager_transfer = 5;
}

message KvmDragChunk {
  string drag_id = 1;
  uint32 file_index = 2;
  uint64 offset = 3;
  bytes data = 4;
  bool eof = 5;
}

message KvmDragCancel {
  string drag_id = 1;
  string reason = 2;
}

message KvmDockSwipe {
  uint32 motion = 1;       // 1 = 水平切屏 (Spaces / 全屏应用), 2 = 垂直 (Mission Control / App Exposé)
  uint32 phase = 2;        // 1 = began, 2 = changed, 4 = ended, 8 = cancelled
  float progress = 3;      // 归一化累计进度 (+ = 向右切屏/向上, - = 向左切屏/向下)
  float velocity_x = 4;    // 归一化退出速度 X
  float velocity_y = 5;    // 归一化退出速度 Y
}

message KvmControl {
  oneof union {
    KvmEnterRemote enter_remote = 1;
    KvmEdgeReturn edge_return = 2;
    bool leave_remote = 3;
    KvmDisplaysSnapshot displays_snapshot = 4;
    KvmDragStart drag_start = 5;
    KvmDragChunk drag_chunk = 6;
    KvmDragCancel drag_cancel = 7;
    string drag_ready_id = 8;
    KvmDockSwipe dock_swipe = 9;
  }
}

message Misc {
  oneof union {
    // ... existing fields 4..39 ...
    KvmControl kvm_control = 40;
  }
}
```

### 3.2 `MouseEvent` 桌面级无回中相对移动约定（零改 `VRI1` 线格式）
- 在 `src/common.rs` 新增鼠标事件子类型常量（沿用 `MOUSE_TYPE_MASK` 位域，检查与现有 `MOUSE_TYPE_*` 无冲突）：
  - `MOUSE_TYPE_KVM_RELATIVE`（仅在 `disable_video == Yes` 的键鼠共享会话中发送与消费）；
  - 与 `MOUSE_TYPE_MOVE_RELATIVE`（FPS 游戏专用、近边缘 `5% / 50px` 回中）彻底隔离；
  - 经既有 `VRI1` 通道（`VRI1_KIND_MOUSE_MOVE`）直接以 UDP 0-HOL 发送，享受 AEAD 加密与最低延迟。

### 3.3 配置键锁定（`libs/base/src/config/keys.rs`）
所有键均存入本地 `Config`（不写 `OVERWRITE_*`），支持通过现有 `main_get_common` / `main_set_common` 读写（零新增 FRB）：

| 常量名 | 键名 | 默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `OPTION_VIBE_KVM_CONFIG_JSON` | `"vibe-kvm-config-json"` | `""` | 按 `peer_id` 持久化的 JSON：目标屏幕 ID、共享边（`left/right/top/bottom`）、对齐偏移、边缘开关、四角死区 `px`、外推阈值、切换热键、滚轮倍率/反转方向 |
| `OPTION_VIBE_KVM_PREFER_TB_BRIDGE` | `"vibe-kvm-prefer-tb-bridge"` | `"Y"` | 是否自动优先探测 macOS 活跃 `bridge0`（雷雳/USB-C 线直连） |
| `OPTION_VIBE_KVM_DRAG_DROP` | `"vibe-kvm-drag-drop"` | `"Y"` | 是否启用跨屏幕边缘原生文件拖拽（`K4`） |

### 3.4 Rust ↔ Flutter / Swift 跨层通道（零新增 FRB）
- **Flutter → Rust 控制**：复用 `main_set_common` / `main_get_common` 约定的命令键（例如 `kvm_start:<json>`、`kvm_stop`、`kvm_pause`、`kvm_resume`、`kvm_switch_focus`、`kvm_update_layout:<json>`、`kvm_get_local_displays`、`kvm_get_state`、`kvm_cancel_drag:<drag_id>`），或在既有全局事件通道回传；
- **Rust → Flutter 状态推送**：复用既有 `push_global_event("kvm_state", json)`（推送 `status`、`peer_id`、`peer_name`、`focus: "local"|"remote"`、`route: "thunderbolt"|"lan"|"p2p"|"relay"`、`rtt_ms`、`local_displays`、`remote_displays`、`drag_progress`、`error_code`）；
- **Flutter ↔ Swift（`viberemote/host` 既有 `MethodChannel`）**：
  - `kvmUpdateStatusBar`：更新既有 `NSStatusItem` 标题/图标与菜单项（焦点机、路径与延迟、暂停/切回/断开）；
  - `kvmShowEdgeGlow` / `kvmHideEdgeGlow`：在指定显示器外侧显示/淡出 `3px` 液态玻璃呼吸边线与 `1.2s` 切换轻胶囊（原生透明 `NSWindow`，`ignoresMouseEvents = true`，0 `BackdropFilter`）；
  - `kvmTriggerLocalDragSession` / `kvmCancelLocalDragSession`（`K4`）：在目标机边缘点通过 `1×1` 透明 `NSPanel` 调用 `beginDraggingSessionWithItems:` 发起真实 macOS 系统文件拖拽。

---

## 4. 核心模块架构详解

### 4.1 零视频轻量会话（`K1`）
- **控端发起**：键鼠共享客户端复用 `Session` / `io_loop.rs` 建连管线（享受既有受信任设备免密认证、密码/2FA、Stage 1/Stage 2 P2P 升级、`VRI1` UDP 极速输入通道、双向 `clipboard` + `Cliprdr` 文件剪贴板），仅在 `LoginRequest.option` 与运行期 `OptionMessage` 中设置 `disable_video = Yes`、`disable_audio = Yes`、`disable_clipboard = No`、`enable_file_transfer = Yes`；不打开 Flutter 远控视频子窗口，以后台轻量会话对象常驻运行。
- **被控端（`src/server/connection.rs`）**：
  - 收到 `disable_video == Yes` 时：
    1. **跳过全部 `video_service` 订阅与 `VIDEO_QOS` 注册**（零 ScreenCaptureKit 采集、零编码器创建、零紫色录屏图标）；
    2. **跳过 `audio_service` 订阅**；
    3. 正常发送 `PeerInfo`（含完整 `displays` 逻辑坐标，且后续显示器热插拔时经 `KvmDisplaysSnapshot` 增量推送）；
    4. 正常保持 `input_service`、`clipboard_service`、`Cliprdr` 与 `VRI1` UDP 通道运行；
    5. **权限降级友好**：`disable_video == Yes` 建连不检查也不拦截录屏权限，被控端仅需「辅助功能」权限即可完整受控。

### 4.2 多屏矩形集合几何引擎（`K1` + `K2`）
针对 `[D3]` 的真实拓扑（Mac mini 双屏 + MacBook Pro 内屏与外接屏，支持任意 L 型错位排列与负坐标原点）：
- **核心纯 Rust 模块 `src/vibe_kvm/geometry.rs`**（零 macOS 依赖，100% 跨平台单测覆盖）：
  1. **开放外侧共享边计算**：给定一台 Mac 的所有 `KvmDisplayRect` 和用户指定的 `(target_display_id, edge)`，计算该屏幕对应外边上**未被本机其他显示器紧邻遮挡**的有效开放区间 `[seg_start, seg_end]`（若两端有自由角，各扣减 `corner_deadzone_px`，默认 `60px`；若屏宽/高极小则按 `min(60, len / 6)` 夹紧防止死区吞没整条边）。
  2. **多屏无回中相对移动算法（被控端）**：
     - 输入当前真实光标 `(cx, cy)`、增量 `(dx, dy)` 与当前所有 `DisplayRect`；
     - 候选坐标 `(nx, ny) = (cx + dx, cy + dy)` 若落在任意显示器矩形内，直接移动；
     - 若落在矩形集合外（如 L 型凹角或外边界）：先按轴向分量贴合最近合法显示器的边界（允许沿 L 型边顺滑滑动而不卡死在凹角）；
     - **越界返回检测**：仅当当前处于目标返回边（`return_edge`）的有效开放区间内（避开四角死区）且**外推溢出累加量** `>= edge_push_threshold_px`（默认 `12px`）或持续抵边 `>= 70ms` 时，发射 `KvmEdgeReturn { return_edge, axis_ratio, dragging_files }`！
  3. **跨机边缘归一化映射**：主控端滑出比例 `ratio = (pos - seg_start) / (seg_end - seg_start) ∈ [0.0, 1.0]` 线性映射到对端入口共享边的对应开放区间，视觉过渡自然无跳变。

### 4.3 主控端 `CGEventTap` 拦截、Magic Mouse 像素滚动与 P0 防锁死（`K1` + `K2`）
- **原生捕获模块 `src/platform/macos_kvm.mm` + Rust 桥接 `src/vibe_kvm/engine.rs`**：
  - **独立专用 RunLoop 线程**：`CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, callback, ctx)` 挂载在专用高优先级 `CFRunLoop` 线程上（不阻塞主线程/Tokio），回调仅做 O(1) 状态判定与非阻塞 `try_send` 到 Rust 通道（绝不在回调内做 I/O、锁竞争或内存重分配，防止 macOS 触发 `kCGEventTapDisabledByTimeout`）。
  - **两态行为**：
    - `ActiveLocal`：所有事件原样返回 `event`（零干扰本机使用）；仅在 `MouseMoved` / `LeftMouseDragged` 撞击已配置的开放共享边且越过外推/停留阈值，或命中「切换热键」时，原子切入 `ActiveRemote`；
    - `ActiveRemote`：
      - **先验逃逸**：若命中本地硬逃逸热键（`⌃⌥⌘Esc` 或 `600ms` 内连按 3 次 `Esc`），**立刻就地切回 `ActiveLocal`**，恢复光标关联并发送 `leave_remote`；
      - 其余键鼠事件返回 `NULL` 消费，并通过通道发送：
        - 鼠标移动/拖拽：读取 `kCGMouseEventDeltaX` / `kCGMouseEventDeltaY`（原生保留苹果鼠标加速曲线），发送 `MOUSE_TYPE_KVM_RELATIVE` 走 `VRI1` UDP；
        - 按键点击：左右中键及侧键（`buttonNumber`）；
        - **Magic Mouse / 触控板滚动**：读取 `kCGScrollWheelEventIsContinuous`、`kCGScrollWheelEventPointDeltaAxis1/2`、`kCGScrollWheelEventScrollPhase`、`kCGScrollWheelEventMomentumPhase`，映射至 `MOUSE_TYPE_TRACKPAD`（连续）或 `MOUSE_TYPE_WHEEL`（离散），并经符号校准单测确保与 Mac mini 本机自然滚动方向 100% 一致；
        - **键盘直通**：直接读取 macOS 原生 `kCGKeyboardEventKeycode` (`CGKeyCode`) 与 `CGEventFlags`（`Cmd/Opt/Ctrl/Shift/CapsLock/Fn`），复用被控端原生 macOS 键码注入路径（包括 `C5` 已实现的 `CapsLock` 中英输入法切换与 `kVK_RightOption`）；
      - 切入 `ActiveRemote` 时调用 `CGAssociateMouseAndMouseCursorPosition(false)` + `CGDisplayHideCursor(kCGNullDirectDisplay)`（将本地光标泊车于共享边安全锚点）；切回 `ActiveLocal` 时先 `CGWarpMouseCursorPosition(mapped_point)`，再 `CGAssociateMouseAndMouseCursorPosition(true)` + `CGDisplayShowCursor`，零闪烁！
  - **超时/崩溃/断连四重恢复兜底（P0）**：
    1. `kCGEventTapDisabledByTimeout` / `ByUserInput`：尝试立即 `CGEventTapEnable(tap, true)`；若连续重启用失败则自动退回 `ActiveLocal` 并告警；
    2. 心跳看门狗：在 `ActiveRemote` 下每 `500 ms` 走 `VRI1` 检查对端存活，超过 `1500 ms` 无回包或连接关闭 → 自动强制切回 `ActiveLocal`；
    3. Rust `KvmEngine::drop()`：停止 RunLoop、销毁 `CFMachPort`、无条件调用 `CGAssociateMouseAndMouseCursorPosition(true)` + `CGDisplayShowCursor`；
    4. `atexit` 静态无锁兜底钩子（遵循既有 `connection_shutdown_hook` 规范，避免信号处理器死锁）。

### 4.4 跨边缘原生文件拖拽（`K4` · `K1b`）
核心目标：从 A 机 Finder/文件夹拖起文件，划过屏幕边缘，松手直接投递进 B 机的 **Cursor / VS Code / Chrome / Claude / Slack / Finder**，且单主控下支持 **`Mac mini → MBP` 与 `MBP → Mac mini` 双方向**。

```text
[源端 Finder 拖起文件]
   │ 1. LeftMouseDragged 撞击共享边 + NSPasteboardNameDrag.changeCount 变化且含 file:// URL
   ▼
[源端取消本地拖拽]
   │ 2. 向源端发送合成 Esc (仅取消 Finder 拖拽动画，不误丢文件到桌面)
   │ 3. 校验文件清单 (<=64项, 路径合法) → 发送 KvmDragStart(eager_transfer = total <= 50MB)
   ▼
[极速内网传输与目标端落地]
   │ 4. 若 eager_transfer=true：通过可靠流分块发送 KvmDragChunk (每块 64KB)
   │    目标端落盘至 ~/Library/Caches/VibeRemote/KvmDrop/<drag_id>/<sanitized_name> (0700)
   │    若 >50MB：目标端先用 NSFilePromiseProvider 发起拖拽，松手后流式拉取并弹轻量进度条
   ▼
[目标端唤醒真实 macOS NSDraggingSession]
   │ 5. 目标端定位 1×1 透明无边框 NSPanel 到入口坐标 (x, y)
   │    调用 beginDraggingSessionWithItems:[NSURL] (带真实文件图标缩略图)
   │ 6. 后续鼠标 LeftMouseDragged 继续拖动真实文件图标 → AI Agent Chatbox 亮起原生 Drop Highlight
   │ 7. 源端 LeftMouseUp → 目标端 LeftMouseUp → 系统原生投递 file:// URL 给目标 App！
   ▼
[延迟安全清理]
   │ 8. 投递完成后 10 分钟（且进程下次启动自动清扫过期目录）清理 KvmDrop/<drag_id>，
   │    确保 Electron/浏览器 AI Chatbox 有充足时间异步读取并上传附件！
```

- **反悔取消处理**：
  - 拖拽途中按 `Esc`、触发本地逃逸热键、网络断连、或用户拖着文件又原路退回源机边缘 → 立刻发送 `KvmDragCancel`，销毁目标端隐形 `NSPanel`、取消传输并立即清理未完成临时文件；
- **文件夹拖拽支持**：
  - 若拖拽项为小文件夹（递归总计 `<= 50 MB` 且 `<= 200` 个文件），可保留相对子目录结构安全落盘（每级路径分段校验禁止 `..` 与 symlink）；超大文件夹自动给出轻量提示或建议用 `Cmd+C/V` / 文件传输窗口。

### 4.5 雷雳网桥 `bridge0` 极速直连 + Wi-Fi WMM 低抖动 + 休眠唤醒自愈（`K5`）
1. **活跃雷雳网桥 `bridge0` 受控白名单（`src/vibe_p2p/nat_probe.rs`）**：
   - 现状核实：`nat_probe.rs:151` 将 `"bridge"` 一刀切列入虚拟网卡黑名单，且排除 `169.254.0.0/16` link-local；
   - 精准改动（仅 `#[cfg(target_os = "macos")]` 且 `OPTION_VIBE_KVM_PREFER_TB_BRIDGE != "N"`）：
     - 通过 macOS `SCNetworkInterface` / `ifconfig` 标志核实 `bridge0` 对应硬件端口为 **Thunderbolt Bridge**、接口 `IFF_UP | IFF_RUNNING` 且存在活跃物理成员链接（避免无插线空网桥污染候选）；
     - 放行其 `169.254.0.0/16`（或手工配好的 RFC1918）地址作为 `CandidateTier::ThunderboltDirect`（优先级 **严格高于** `en0`/`en1` 普通 LAN 候选）；
     - 同时确保 `L0` 候选枚举本机**全部活跃物理网卡**（`bridge0` > `en0` / `en1`），避免 Mac mini 默认路由在 `en0` 时漏掉 `en1` 同网段直连（`[D1]` 实测关键发现！）。
2. **Wi-Fi WMM 交互高优先级（`src/vibe_p2p/fast_input.rs`）**：
   - 仅在 macOS 上对 `VRI1` UDP Socket 设置 `SO_NET_SERVICE_TYPE = NET_SERVICE_TYPE_VO`（失败则优雅回退 `NET_SERVICE_TYPE_VI` / `IP_TOS = IPTOS_LOWDELAY`），显著降低双跳企业 Wi-Fi 的信道争抢与 DTIM 省电唤醒尖刺（实测目标压低 `P50` 与 `88ms` 长尾）。
3. **休眠/合盖唤醒无感自愈**：
   - 复用 `C6` 已落地的 `NSWorkspace.didWakeNotification` 与 `NWPathMonitor` 路径变更事件；
   - 若正在进行键鼠共享会话且对端因合盖/网络切换断开，主控端先立刻退回 `ActiveLocal` 保底本地可用，随后在后台按指数退避（`1s → 2s → 4s → 8s`，上限 `30s`）自动静默重连，对端唤醒后零人工干预自动恢复共享（菜单栏状态从「重连中…」无感切回绿灯）。

---

## 5. 测试、防劣化与安全验收门禁

1. **单元测试矩阵（离线可跑）**：
   - `geometry.rs`：单屏/双屏/L 型错位多屏/负坐标原点、本机双屏内缝零误切、四角 60px 死区、外推阈值、跨机归一化比例往返精度；
   - `protocol / connection`：`OptionMessage.disable_video = Yes` 零视频/零音频订阅、旧版对端忽略 `disable_video`/`kvm_control` 优雅兼容、`MOUSE_TYPE_KVM_RELATIVE` 与 FPS `MOUSE_TYPE_MOVE_RELATIVE` 严格隔离；
   - `scroll`：Magic Mouse `Pixel + Continuous + ScrollPhase + MomentumPhase` 符号方向往返校准测试；
   - `drag_security`：文件名 `../`、绝对路径、NUL/控制字符、symlink、超数量/超大小限制 100% 拒绝；
   - `nat_probe`：活跃 Thunderbolt `bridge0` 白名单与优先级排序、空 `bridge0` 仍被过滤、非 macOS 行为 0 变更；
   - Flutter：`VibeKvmLayoutController` 拖拽贴靠/边指定状态机、双语 `vibe_l10n_guard_test.dart`、无 `BackdropFilter` `vibe_legacy_ui_guard_test.dart`。
2. **性能与画质防劣化门禁（遵守 `anti-regression-benchmark-spec.md`）**：
   - `K1`–`K6` 仅在触及 `nat_probe.rs` / `fast_input.rs` / `connection.rs`（`K1`/`K5`）时，交付前须运行 `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 确认 **`exit 0`（`ALL GATES PASS`）**，证明对现有视频远控与 `VRI1` 零劣化；纯 `src/vibe_kvm/` 与纯 Flutter UI 任务可豁免但须声明回归面。
3. **Architect 1+1 必审节点**：
   - **`K2`**（`CGEventTap` 本地防锁死逃逸与四重恢复）、**`K4`**（跨边缘文件拖拽路径安全与 `NSDraggingSession` 生命周期）、**`K5`**（`bridge0` 候选放行与 `VRI1` Socket 选项）。
