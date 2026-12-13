# VibeRemote · macOS 客户端极致化与超越 UU 远程执行大纲（Agent Outline · Phase 1J）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**设计（Task `C1` → `C7`），覆盖 `v1.5.24+92` 深度调研核验的全部纯客户端高收益突破点。  
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt [claim-client-task.prompt.md](../../.github/prompts/claim-client-task.prompt.md)（传入 `C1`–`C7`、组合如 `C2+C3`，或子切片如 `C1-core` / `C1-ui`，留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt [review-client-task.prompt.md](../../.github/prompts/review-client-task.prompt.md)。  
> **权威关联**：[client-excellence-spec.md](./client-excellence-spec.md)（架构与设计 SSOT）· [roadmap.md](./roadmap.md)（任务状态 SSOT）· [low-latency-spec.md](./low-latency-spec.md) · [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **先读实时源码再动手**：严禁照搬概念当现成 API；动手前必须逐一核查本 Task「动手前必读源码」的真实实现。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁触碰 `deploy/**` 或阿里云既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块（若遇封装在子模块内的单行缺陷如 WSS `disable_nagle`，须先主仓规避或显式上报审批）、严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或重跑 `flutter_rust_bridge_codegen`；
   - ⛔ 严禁提交真实公网 IP、域名后缀、设备 ID、密码、Token、私钥或未脱敏样本；
   - ⛔ 严禁在远控浮层引入每帧 `BackdropFilter`，严禁引入硬编码中文（必须双语走 `VibeL10n` 并过 `vibe_l10n_guard_test.dart`）；
   - ⛔ 严禁破坏 macOS 系统状态可恢复性（HiDPI / 隐私屏静音 / `rdev::grab` 本地逃逸 / `CGVirtualDisplay` 断连及异常退出 100% 自动恢复或销毁）。
3. **增量验证与 1+1 收敛**：每完成 1 项任务即产出可编译、可测的完整闭环，并在 `roadmap.md` 与本大纲同步更新状态；Architect 必审节点严格执行最多 `1 轮主审 + 1 轮整改复核`。

---

## 任务全景与拓扑依赖（`C1` → `C7`）

| 任务 ID | 任务名称 | 波次 / 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
|---|---|---|---|---|---|---|
| **`C1`** | 零风险高收益止血快赢包（P3 原彩、后台守护入口、HiDPI 状态修复、删 `sleep` 卡顿与默认文件粘贴等 10 项） | **Wave 1 · P0** | 无（基于 `S5`） | Senior Core + Client Engineer | 否（按需） | `[x]` (`DONE`) |
| **`C2`** | P2P 拥塞感知修复（`VRI1 × VideoQoS`）、KCP/FEC 流量整形与热切复位 | **Wave 2 · P0** | 无（基于 `S3`/`S4`） | Senior Core Engineer | **是（必审）** | `[x]` (`DONE`) |
| **`C3`** | 弱中继 / 限带宽客户端极限优化（中继感知降载、反压解耦与缓冲治理） | **Wave 2 · P0** | `C2` | Senior Core Engineer | **是（必审）** | `[x]` (`DONE`) |
| **`C4`** | 采集 / 编码热循环真正零拷贝与 `Balanced` 码率上限解锁 | **Wave 2 · P0** | `C1` | Senior Core Engineer | 否（按需） | `[x]` (`DONE`) |
| **`C5`** | Mac 原生操控手感超越包（连续触控板/捏合 + `CapsLock` + Retina 60Hz 光标 + 自动 HiDPI） | **Wave 3 · P0** | `C1` | Senior Core + Client Engineer | 否（涉 `rdev::grab` 可选审） | `[x]` (`DONE`) |
| **`C6`** | 原生桌面工作流升级（桌面直拖文件 + 菜单栏 `NSStatusItem` 快连 + 唤醒秒连 + 多屏窗位记忆） | **Wave 3 · P1** | `C1` | Senior Client + Core Engineer | 否（按需） | `[x]` (`DONE`) |
| **`C7`** | macOS `CGVirtualDisplay` 动态虚拟扩展屏（合盖/无头被控 + `+` 扩展屏 · 收编原 `1.11`） | **Wave 3 · P1** | `C1`, `C5` | Senior Core + Client Engineer | **是（必审）** | `[x]` (`DONE`) |

> **并行建议**：完成 `C1` 后，`C2 → C3`（传输与中继线）、`C4`（采集编码线）、`C5`（输入/光标/HiDPI 线）与 `C6`（桌面工作流线）文件边界基本正交，可按需分批推进；`C7` 在 `C5` 固化 HiDPI 与坐标契约后落地。

---

## Task `C1` · 零风险高收益止血快赢包（Wave 1 · `DONE`）

- **优先级**：P0（最快出效果）｜ **前置依赖**：无 ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`（支持子切片 `C1-core` / `C1-ui`）
- **参考规格**：[client-excellence-spec.md §3.1](./client-excellence-spec.md)
- **动手前必读源码**：
  - `src/platform/macos_sck.mm`（`SCStreamConfiguration` 色彩配置）、`src/platform/macos_vt_zerocopy.mm`（VUI 色彩标签）
  - `libs/scrap/src/common/vpxcodec.rs`（VP9 参数初始化）
  - `src/vibe_config.rs`（私有默认项）、`src/server/connection.rs`（`rx_clip.recv()`）、`src/client.rs`（`AudioBuffer::try_shrink`）
  - `flutter/lib/desktop/widgets/vibe_local_settings_panel.dart`、`flutter/lib/desktop/pages/desktop_home_page.dart`（原 `mainIsInstalledDaemon` 用法）
  - `flutter/lib/desktop/widgets/vibe_control_center.dart`（`_buildHiDpiRow`）、`flutter/lib/desktop/widgets/vibe_display_tab_bar.dart`（`+` 按钮与 `resolveDisplayPhysicalHiDpi`）
  - `flutter/lib/models/input_model.dart`（`waitLastFlingDone`）、`flutter/lib/utils/multi_window_manager.dart`、`flutter/lib/desktop/pages/remote_tab_page.dart`、`flutter/lib/desktop/pages/vibe_home_workbench.dart`
- **核心交付清单（10 项全闭环）**：
  1. **Display P3 原彩**：`macos_sck.mm` `420v` 分支设置 `config.colorSpaceName = kCGColorSpaceDisplayP3`（与 `macos_vt_zerocopy.mm` `P3_D65 + sRGB + ITU_R_709_2` VUI 成对），`32BGRA` 分支设置 `kCGColorSpaceSRGB` 对齐 VP9/`texture_rgba_renderer` 无标签 sRGB 管线；
  2. **暴露已有后台守护安装入口**：`vibe_local_settings_panel.dart` 接入 `mainIsInstalledDaemon(prompt: false/true)` 与卸载，展示清晰状态与锁屏/重启说明（双语）；
  3. **修复控制中心 `HiDPI` 矛盾 Bug**：`vibe_control_center.dart::_buildHiDpiRow` 传入 `resolveDisplayPhysicalHiDpi(...)`；
  4. **消除触控板 50 ms 主线程同步卡顿**：移除 `input_model.dart::waitLastFlingDone()` 内 `sleep(10ms)*5`；
  5. **默认启用文件复制粘贴**：`src/vibe_config.rs` 默认设置 `enable-file-copy-paste = "Y"`（不写 `OVERWRITE_*`）；
  6. **修复服务端 `rx_clip.recv()` 关闭空转**：`src/server/connection.rs` 增加 `clip_closed` 守卫防止单核 100% 忙等；
  7. **VP9 I444 屏幕内容优化**：`libs/scrap/src/common/vpxcodec.rs` 补齐 `VP9E_SET_TUNE_CONTENT=VP9E_CONTENT_SCREEN` + `VP9E_SET_AQ_MODE=3`；
  8. **修复音频播放抖动缓冲滞后**：`src/client.rs` `AudioBuffer::try_shrink` 下限 `600 ms → 100 ms`、周期 `12 s → 1.5–2 s`、去 `static mut tms`；
  9. **消除首连窗口白屏跳变**：macOS 取消 `multi_window_manager.dart::newSessionWindow` 过早 `show()` 与 `remote_tab_page.dart` 重复 `restoreWindowPosition()`，预置匹配主题的窗口背景色；
  10. **工作台唤醒刷新 & `+` 按钮能力门控**：`vibe_home_workbench.dart` `resumed` 触发 quiet refresh；`vibe_display_tab_bar.dart` `+` 按钮改为仅在 `support_virtual_display == true` 时显示。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 `AudioBuffer::try_shrink` 100 ms 收敛、`vibe_config` 默认 `enable-file-copy-paste`、`rx_clip` 守卫与 VP9 参数；`cargo test --offline --lib`、`cargo test --offline -p scrap --lib`、`cargo check --offline --bin service` 全绿；
  - [x] Flutter 单测/Widget 测覆盖控制中心 1× 逻辑采集物理 HiDPI 状态一致、`waitLastFlingDone` 零阻塞、`+` 按钮能力隐藏、后台守护设置行双语展示；`flutter analyze --no-pub` 0 新增 issues，`flutter test --no-pub`（含双防回退门禁）全绿；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：对比 Display P3 深色 IDE 色彩与本地一致、点击安装后台守护后退出 App/锁屏仍可连入、连续快速双指滑动零卡顿、开箱 `Cmd+C/V` 跨机传文件、首连无 `1280×720` 白闪。

---

## Task `C2` · P2P 拥塞感知修复（`VRI1 × VideoQoS`）、KCP/FEC 流量整形与热切复位（Wave 2 · `DONE`）

- **优先级**：P0（P2P 流畅度核心）｜ **前置依赖**：无（基于 `S3`/`S4`）｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[client-excellence-spec.md §3.2](./client-excellence-spec.md)
- **动手前必读源码**：
  - `src/kcp_stream.rs`（`KcpTuningProfile::VibeP2p`、`kcp_io` 发包循环、`ikcp_waitsnd`）
  - `src/vibe_p2p/{fec,fast_input,upgrade,qos}.rs`
  - `src/server/{connection,video_qos}.rs`（`TestDelay` 收发、Stage 2 热切重置、`INIT_FPS`、`UserDelay`）
  - `src/client/io_loop.rs`（`TestDelay` 回包逻辑）
- **核心交付清单**：
  1. **解除 `VRI1` 致盲 `VideoQoS` 悖论**：保留键鼠输入在 `VRI1` 零队头阻塞；`VideoQoS` 拥塞判据恢复消费 **KCP 带内排队延迟 / `ikcp_waitsnd()` 积压深度 + FEC 后残余丢包**，`VRI1` 探针不再覆写 `VideoQoS` 队列拥塞样本；
  2. **KCP / FEC 轻量令牌桶 Pacing**：`kcp_io` 输出按 `max(target_bitrate * 1.35, 4 Mbps)` 做 1–2 ms 节拍整形，消除关键帧 230 包 0.2 ms 微突发击穿路由队列与 FEC；
  3. **收端 FEC 组窗口扩容**：`FecDecoder::MAX_ACTIVE_GROUPS` 从 `32` 增至 `128`（保持严格有界内存上限防 DoS），对齐 KCP `rcvwnd = 1024`；
  4. **Stage 2 热切复位 `VideoQoS`**：`connection.rs` 热切成功提交后重置对应 `conn_id` 的 `UserDelay`（清空劣化中继残留低 `ratio`/`fps` 历史）；
  5. **加快冷启动爬坡**：`Balanced`/`Best` 初始 `INIT_FPS` 从 `15` 提升至 `30`。
- **验收标准（DoD）**：
  - [x] Rust 单测与仿真测试覆盖：① 人为限制 UDP 链路带宽并开启 `VRI1` 时，`VideoQoS` 能及时感知 KCP 队列积压并降码/降帧（不再误升码率）；② 200 KB 突发帧经 Pacing 分散发送且单次突发有界；③ `MAX_ACTIVE_GROUPS = 128` 仍保持严格防 DoS 上界；④ Stage 2 热切后 `UserDelay` 立即复位，不再锁死低 `ratio`；⑤ `VRI1` 加密、防重放与旧端兼容 100% 不回归；
  - [x] `cargo test --offline --lib`、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（0 P0 / 0 P1）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：跨国晚高峰 3–5% 丢包 P2P 与带宽受限链路下对比队列延迟（无 500ms+ 胀队）、关键帧滚屏不卡死、从低速中继热切 P2P 后 2s 内满帧满码。

---

## Task `C3` · 弱中继 / 限带宽客户端极限优化（Wave 2 · `DONE`）

- **优先级**：P0（弱服务器杠杆最高）｜ **前置依赖**：`C2`（共享 `connection.rs`/`video_qos.rs`）｜ **建议角色**：`VibeRemote Senior Core Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[client-excellence-spec.md §3.3](./client-excellence-spec.md)
- **动手前必读源码**：
  - `src/client.rs`（`allow_more`、`VIDEO_QUEUE_SIZE`、`LoginConfigHandler::get_option_message`）
  - `src/server/connection.rs`（`rx_video`、`notify_video_frame_fetched`、`Connection::start` `select!` 循环）
  - `src/server/video_qos.rs`、`src/server/video_service/static_refresh.rs`
  - `libs/scrap/src/quartz/mod.rs`（`RetinaCapturePolicy` 阈值）
  - `libs/hbb_common/src/websocket.rs`（仅只读核查 `disable_nagle`，严格遵循零改子模块红线）
- **核心交付清单**：
  1. **中继感知降载与全 Retina 动态 1×**：
     - 修正私有服中继下 `allow_more` 盲放高帧/高码逻辑：在默认中继/WSS 路径自动按 `30–45 fps` 与温和初始码率起步（健康备选中继与 P2P 不受限）；
     - 中继模式或持续码率 `< 2.5 Mbps` 超过 5 s 时，将 S2 自动 1× 逻辑采集放宽覆盖所有 `>= 2560` 物理宽 Retina 屏（含 16" MBP `3456×2234` 与 4K `3840×2160`），热切 P2P 后自动恢复；
     - 加快 `VideoQoS` 首 3 s 与拥塞期收敛速度（`< 2 s` 完成降码）。
  2. **`StaticRefresh` 裁剪与早停**：`MacVtEncoder` 静止补帧上限由 `50–90` 帧收紧至 `6–10` 帧，且单帧编码体积低于阈值时提前终止。
  3. **中继发送反压与入站键鼠解耦**：
     - 将 `notify_video_frame_fetched` 严格移至 `conn.stream.send(&value).await` 之后；
     - 为视频发送引入有界队列 / 过期非关键帧丢弃机制，并将中继 TCP Socket `SO_SNDBUF` 限制在 `64–128 KB`；
     - 在 `Connection::start` 确保读侧入站键鼠与控制/音频/光标消息不被慢视频发送长时间饿死；
     - 将客户端解码缓冲 `VIDEO_QUEUE_SIZE` 从 `120` 收缩至 `6–8` 帧（积压时快速跳帧追齐实时画面）。
  4. **WSS 低延迟与回退解耦核查**：评估主仓零侵入实现出站 WSS 回退与 `allow-websocket` 解耦；若需改动 `libs/hbb_common/src/websocket.rs:206`（`disable_nagle = true`），先向用户汇报决策，绝不私自修改子模块。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖中继初始参数收敛、4K/16" MBP 中继自动 1× 逻辑缩放与坐标不变量、`StaticRefresh` 6–10 帧早停、`notify_video_frame_fetched` 顺序与过期帧丢弃、有界 `VIDEO_QUEUE_SIZE` 不阻塞解码；
  - [x] `cargo test --offline --lib`、`cargo test --offline -p scrap --lib`、`cargo check --offline --bin service` 全绿；验证 `git submodule status` `libs/hbb_common` 未被私自修改；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（0 P0 / 0 P1）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：在 3 Mbps 阿里云杭州中继上实测 16" MBP / 4K / 5K 滚屏与打字延迟对比、静止停手后中继瞬时流量归零时间、热切 P2P 后分辨率与帧率自动恢复。

---

## Task `C4` · 采集 / 编码热循环真正零拷贝与 `Balanced` 码率上限解锁（Wave 2 · `DONE`）

- **优先级**：P0（本地管线极致化）｜ **前置依赖**：`C1` ｜ **建议角色**：`VibeRemote Senior Core Engineer`
- **参考规格**：[client-excellence-spec.md §3.4](./client-excellence-spec.md)
- **动手前必读源码**：
  - `libs/scrap/src/common/quartz.rs`、`libs/scrap/src/quartz/frame.rs`
  - `src/platform/macos_sck.mm`（`SCStreamFrameInfoDirtyRects`）、`src/platform/macos_vt_zerocopy.mm`（`EnableLowLatencyRateControl`、`MaxFrameDelayCount`、`ExpectedFrameRate`）
  - `libs/scrap/src/common/macos_vt.rs`（`calc_bitrate`、`DEFAULT_FPS`）
  - `src/server/video_service.rs`（`VideoFrameController::try_wait_next`）
- **核心交付清单**：
  1. **事件驱动采集唤醒**：`quartz::Capturer` 补齐 `Condvar`，SCK 回调到帧立即唤醒 `frame(timeout)`，消灭盲睡抖动；
  2. **消灭每帧 Tokio Runtime 建拆**：`VideoFrameController::try_wait_next` 去掉 `#[tokio::main(flavor = "current_thread")]`，改用持久化 `std::sync::mpsc` / `Condvar`；
  3. **S5 真正零拷贝判静**：`macos_sck.mm` 检视 `SCStreamFrameInfoDirtyRects` 过滤空脏区帧，移除 S5 `output_texture` 路径中 `Frame::new` 的 `IOSurfaceLock` 与每帧全像素 `nv12_frame_fingerprint`（仅在截屏或 CPU 回退时加锁，严格保活静止 0 码率停编）；
  4. **解锁 `Balanced` 码率滑块上限**：调整 `MacVtEncoder::calc_bitrate` 使其在无拥塞链路下可真正上探至用户滑块 `max_bitrate_kbps`（同时严守 `VideoQoS` 降码与 `C3` 中继限额）；
  5. **VideoToolbox 低延迟码控与实时帧率同步**：启用 `kVTVideoEncoderSpecification_EnableLowLatencyRateControl = @YES`（优雅回退）与 `MaxFrameDelayCount = @(1)`；将 `ExpectedFrameRate` 与 `VideoQoS::fps()` 动态同步。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 `Capturer` `Condvar` 毫秒级唤醒（无整帧盲睡）、`try_wait_next` 零嵌套 Runtime、S5 空脏区帧跳过与非空帧零 `IOSurfaceLock` 路径、`calc_bitrate` 响应 12/30/100 Mbps 滑块且仍服从拥塞比例降码、`MacVtEncoder` 真实硬件编码环回与动态更新 `ExpectedFrameRate`；
  - [x] `cargo test --offline -p scrap --lib`、`cargo test --offline --lib`、`cargo check --offline --bin service` 全绿；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：5K/4K 高负载滚屏对比被控端 CPU 占用降幅、静态桌面 0 码率保持、局域网将码率滑块从 6 Mbps 拖至 30 Mbps 时肉眼清晰度与实时 Mbps 真实提升。

---

## Task `C5` · Mac 原生操控手感超越包（Wave 3 · `DONE`）

- **优先级**：P0（全面反超 UU 远程的决定性手感）｜ **前置依赖**：`C1` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`（支持子切片 `C5-input` / `C5-cursor-hidpi`）
- **参考规格**：[client-excellence-spec.md §3.5](./client-excellence-spec.md)
- **动手前必读源码**：
  - `libs/enigo/src/macos/macos_impl.rs`（`mouse_scroll_impl`）、`src/server/input_service.rs`（`ScaleUpdate`、`run_cursor`、`run_pos`、`try_start_record_cursor_pos`）
  - `src/keyboard.rs`（`rdev::grab` `Key::CapsLock`、`kVK_RightOption`）、`src/platform/macos.rs`（`unsafe_get_cursor_data`）
  - `flutter/lib/models/input_model.dart`（`onPointerPanZoomUpdate`/`End`、`onPointerSignalImage`）、`flutter/lib/models/model.dart`（`CanvasModel.updateViewStyle`、`handlePeerInfo`）
  - `flutter/lib/desktop/pages/remote_page.dart`（`_getDesktopCursorScale`、`_ImagePaintState`）、`flutter/lib/desktop/widgets/{vibe_control_center,vibe_local_settings_panel}.dart`
- **核心交付清单**：
  1. **连续像素触控板滚动 + 原生惯性 + 捏合缩放**：
     - `enigo/macos_impl.rs` 单次双轴 `CGEventCreateScrollWheelEvent(Pixel, 2, dy, dx)` + `IsContinuous` + `ScrollPhase`/`MomentumPhase`；
     - 客户端补齐 macOS 亚像素累加、60/120 Hz 平滑惯性或相位透传、Magic Mouse 平滑滚轮；
     - `input_service.rs` 实现 macOS `ScaleUpdate` 双指捏合缩放。
  2. **Mac↔Mac `CapsLock` 中英输入法透传**：`src/keyboard.rs` 抓键模式下可配置（默认开启）拦截并转发 `CapsLock` 至远端 macOS（且不翻本地大写锁、不破坏 `⌃⌥Esc` 逃逸），同步修复 `kVK_RightOption`。
  3. **Retina 2× 锐利光标、60 Hz 同步与 S2 1× 缩放修复**：
     - `unsafe_get_cursor_data` 改 `CGBitmapContext` 导出 2× Retina RGBA（`< 0.1 ms`），客户端正确按逻辑点设置 `NSImage.size`；
     - 光标形状与位置轮询收敛为单层 16 ms（60 Hz）；
     - 修复 S2 1× 采集下「原尺寸 1:1」画布 1/4 面积与光标 0.5× 半大 Bug；
     - 隔离 `remote_page.dart` `CursorModel` 与 `vibe_control_center.dart` 折叠态悬浮球无谓重建。
  4. **连接时自动匹配本机 HiDPI**：新增开关（双语），连入获知分辨率列表后自动匹配一次，断连由既有 `CHANGED_RESOLUTIONS` 自动还原。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖单次双轴像素滚动参数、macOS `ScaleUpdate`、`CapsLock` 透传开关与 `GrabState::Wait` 安全释放、`CGBitmapContext` Retina 光标尺寸与热点换算；`cargo test --offline --lib` 全绿；
  - [x] Flutter 单测/Widget 测覆盖亚像素滚动累加、S2 1× 下 `Original 1:1` 与光标缩放公式、自动匹配 HiDPI 触发一次且不重复请求、`CursorModel` 重建隔离与双防回退门禁；`flutter analyze --no-pub` 与 `flutter test --no-pub` 全绿；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：在远程 VS Code/Cursor/Chrome/Figma 实测双指平滑滚动、惯性减速、双指捏合缩放、Magic Mouse 滚动、按 `CapsLock` 切远程中英文输入法（本地状态不受污染）、Retina 屏幕 I-beam 光标清晰度与连入自动匹配/同页签重连重匹配/断连自动还原 HiDPI。
  - **已知限制（滚动升级窗口）**：被控端升级 C5+ 后输出 2× Retina 光标；若控端短暂滞留预 C5 旧版（不识别 `cursor_pixel_scale`），过渡期内远程光标呈 2× 尺寸，双端经应用内更新同步升级至 C5+ 即恢复正常。

---

## Task `C6` · 原生 macOS 桌面工作流升级（Wave 3 · `DONE`）

- **优先级**：P1（高频工作流与唤醒无感化）｜ **前置依赖**：`C1` ｜ **建议角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Senior Core Engineer`（支持子切片 `C6-dnd-tray` / `C6-wake-reconnect`）
- **参考规格**：[client-excellence-spec.md §3.6](./client-excellence-spec.md)
- **动手前必读源码**：
  - `flutter/macos/Runner/{AppDelegate,MainFlutterWindow}.swift`（`DesktopDropPlugin`、`viberemote/host` `MethodChannel`）
  - `flutter/lib/desktop/pages/{remote_page,vibe_home_workbench}.dart`、`flutter/lib/desktop/widgets/vibe_file_transfer_view.dart`
  - `flutter/lib/common.dart`（`_saveSessionWindowPosition`、`restoreWindowPosition`）、`flutter/lib/models/model.dart`（重连退避与 `showMsgBox`）
  - `src/platform/macos.mm`（`SCDynamicStore` 切网监听）、`src/vibe_p2p/signaling.rs`（WSS 读/写超时与重连）、`src/rendezvous_mediator.rs`
- **核心交付清单**：
  1. **桌面直拖传文件**：远控画布接入 `DropTarget`（零 `BackdropFilter` 液态玻璃覆层），松手经独立传输会话上传至远端 `~/Desktop` 并展示进度胶囊/完成轻提示，补齐文件剪贴板粘贴失败 Toast；
  2. **原生菜单栏 `NSStatusItem` 快捷连接**：展示在线设备列表（1 键进桌面及文件/终端/端口转发子菜单）、允许被控开关、活跃连入数与主窗/更新/退出入口；
  3. **睡眠唤醒与切网秒重连**：原生订阅 `NSWorkspace.didWakeNotification` + `NWPathMonitor`，被控端补齐 `/api/vr/signal` 10s 写超时/60s 读超时并立即重连注册，控端静默发起重连（封顶退避 + 非阻断半透明重连胶囊取代全屏阻断错误弹窗）；
  4. **多屏独立窗几何记忆**：按 `(peerId, displayIndex)` 记忆独立窗位置并可选记忆上次屏幕。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 `/api/vr/signal` 读写超时断开重连与唤醒信号防抖触发；`cargo test --offline --lib` 与 `cargo check --offline --bin service` 全绿；
  - [x] Flutter 单测/Widget 测覆盖画布拖放状态机与隔离传输、非阻断重连胶囊与封顶退避、`(peerId, displayIndex)` 窗口几何读写与双防回退门禁；`flutter analyze --no-pub`、`flutter test --no-pub` 与 `./scripts/build-macos-dev.sh --release --test`（验证 Swift 零告警编签与 Release 全量单测）全绿；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：从本地 Finder 拖拽单文件/文件夹至远程桌面画布上传完成、关闭主窗后通过 macOS 菜单栏 1 键直连设备、合盖唤醒/切 Wi-Fi↔热点 `< 3 s` 无感恢复连接、双屏拖出独立窗下次重连回落原显示器。

---

## Task `C7` · macOS `CGVirtualDisplay` 动态虚拟扩展屏（Wave 3 · 收编原 `1.11` · `DONE`）

- **优先级**：P1（合盖/无头被控与虚拟多屏终局）｜ **前置依赖**：`C1`, `C5` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[client-excellence-spec.md §3.7](./client-excellence-spec.md)
- **动手前必读源码**：
  - `src/virtual_display_manager.rs`、`src/server/display_service.rs`、`src/server/connection.rs`（`connection_shutdown_hook`、`on_close`）
  - `src/platform/{macos.rs,macos.mm}`、`src/privacy_mode/macos.rs`
  - `libs/scrap/src/quartz/display.rs`、`flutter/lib/desktop/widgets/vibe_display_tab_bar.dart`
- **核心交付清单**：
  1. **运行时安全 `CGVirtualDisplay` 原生模块（`src/platform/macos_virtual_display.mm`）**：动态 `NSClassFromString` 封装创建/销毁支持 HiDPI 的虚拟屏（支持按控制端逻辑分辨率创建），系统不支持时优雅返回错误不崩溃；
  2. **合盖/无头自动兜底 + 手动最多 2–3 块扩展屏**：无物理显示器时远控连入自动创建虚拟屏供 SCK 采集；支持会话内动态增删虚拟屏并与物理主屏隐私黑屏、`display_service` 列表刷新兼容；
  3. **100% 生命周期自动清理**：正常关闭、异常断连、`SIGTERM` 与 `atexit` 静默兜底均销毁全部虚拟屏且零污染 `CHANGED_RESOLUTIONS`；
  4. **点亮顶栏 `+` 虚拟屏入口**：向控端透出 `support_virtual_display = true`，点亮 `VibeDisplayTabBar` `+` 按钮完成创建/删除交互（双语 + 零 `BackdropFilter`）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖虚拟屏管理器状态机（上限校验、重复创建、异常断连/`Drop`/静默退出清理、与物理屏 `CHANGED_RESOLUTIONS` 隔离）；`cargo test --offline --lib`、`cargo check --offline --bin service` 全绿；
  - [x] Flutter Widget 测覆盖 `+` 按钮在支持/不支持宿主机下的显隐与创建/删除虚拟屏流程及双防回退门禁；`./scripts/build-macos-dev.sh --release --test` Release 编签全绿；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（重点核验私有 API 运行时回退安全、CoreGraphics 内存安全与异常退出零幽灵屏，0 P0 / 0 P1）；
  - [ ] **双 Mac 真机实测清单（未验证边界）**：合盖 MacBook（无外接屏）远控自动建虚拟屏正常操作并断连自动销毁、点击顶栏 `+` 扩展虚拟屏拖入浏览器、与物理主屏隐私黑屏叠加及强杀进程后零残留虚拟屏。
