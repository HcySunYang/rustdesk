# VibeRemote · macOS 客户端极致化与超越 UU 远程规格书（Production Spec · V1.0）

> **文档状态**：`V1.0（基于 2026-12-11 v1.5.24+92 全栈源码深挖与 UU 远程 macOS 2026 竞品核查制定）`  
> **适用范围**：VibeRemote macOS 控制端与被控端（Phase 1J；纯客户端极致化，零服务器硬件扩容依赖；后续 iOS / iPadOS Phase 2 共享全部 Rust 传输与编码优化）  
> **执行大纲**：[client-excellence-outline.md](./client-excellence-outline.md)（Agent 逐项领取实施指南：`C1` → `C7`）  
> **配套 Prompts**：[claim-client-task.prompt.md](../../.github/prompts/claim-client-task.prompt.md) · [review-client-task.prompt.md](../../.github/prompts/review-client-task.prompt.md)  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [low-latency-spec.md](./low-latency-spec.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 1. 背景、代码基线纠偏与第一性原理目标

### 1.1 战略前提：先做到客户端极致，再谈服务器资源

截至 `v1.5.24+92`，VibeRemote 已完成 Phase 0–1I 全量基础建设（含 `VibeGlass` 视觉统一、双语国际化、应用内自动更新、P2P `L0–L5` 打洞与 3-Way 热切、`S1–S5` 低延迟与 VideoToolbox/Metal 零拷贝管线）。当前阶段，阿里云单节点中继带宽与海外节点数量尚无法与网易 UU 远程的大规模 BGP 商业集群比拟；因此本阶段聚焦**纯客户端可 100% 自主掌控的体验上限**——在**零服务器投入**的前提下：
1. 消除影响流畅度、清晰度、弱网抗压能力与无人值守稳定性的真实底层缺陷；
2. 针对 UU 远程在 macOS 端最被开发者诟病的痛点（触控板手感怪异、不支持 `Ctrl+方向键`、缺少自动 HiDPI 匹配、办公/开发工具弱），用原生级工程实现完成正面超越；
3. 让受限中继（3–5 Mbps 阿里云 ECS）与丢包跨境 P2P 在客户端侧发挥出接近物理极限的体验。

### 1.2 两项必须先纠偏的现状认知（已直查源码确认）

1. **默认画质档位已不再是软件 VP9 4:4:4**：[vibe_quality.dart](../../flutter/lib/common/vibe_quality.dart) 与 [client.rs](../../src/client.rs) 已将 macOS 默认预设切换为 **`Balanced`（S5 VideoToolbox H.265 4:2:0 → Metal 零拷贝纹理，60 fps）**，且 5K Retina 默认走 S2 1× 逻辑缩放。
2. **macOS 已具备原生系统音频采集（无需 BlackHole）**：[build-macos-dev.sh](../../scripts/build-macos-dev.sh) 与 [release-macos-dmg.sh](../../deploy/release-macos-dmg.sh) 均已启用 `--screencapturekit`，通过 [audio_service.rs](../../src/server/audio_service.rs) 直接走 `cpal::HostId::ScreenCaptureKit` + 48 kHz 立体声 Opus LowDelay。
3. **关于 Apple Silicon 硬件 HEVC 4:4:4 的核实结论**：已核查本机 macOS SDK `VTCompressionProperties.h`，Apple VideoToolbox **未提供硬件 HEVC `Main444` 档位**（仅提供 `Main` / `Main10` / `Main42210` / `Monochrome` / `Monochrome10`，且 `Main42210` 仅 M2+/M3/M4 Pro/Max 具备硬件引擎）。因此短期最务实的画质路线是：**解锁 `Balanced` H.265 码率上限 + Display P3 原彩**（解决 90% 场景），并为 `Code Clarity (4:4:4)` 补齐 VP9 `VP9E_SET_TUNE_CONTENT=SCREEN` + `AQ_MODE=3`。

### 1.3 现状全景矩阵：已强不返工 vs 纯客户端突破 vs 服务端暂缓

| 能力维度 | VibeRemote `v1.5.24+92` 源码现状 | UU 远程 macOS（2026 核查） | 归类与决策 |
|---|---|---|---|
| **S5 客户端解码与 Metal 上屏** | `MacVtDecoder` → `CVPixelBuffer` → `VibeZeroCopyTexture`，零 CPU 拷贝，2–4 ms | 2–5 ms 硬件渲染 | **🟢 已持平 · 不返工** |
| **P2P `L0–L5` 打洞与 3-Way 热切** | Fake-IP 绕过 + LAN/IPv6/UPnP/WebRTC/端口预测/`L5` 生日攻击 + 加密热切 | 商业打洞引擎 | **🟢 已达顶尖 · 不重写** |
| **Mac↔Mac 系统快捷键透传** | `Cmd+Tab/Space/~` + **`Ctrl+方向键`** + 7 键自定义热键 + `⌃⌥Esc` 逃逸 | 明确不支持 `Ctrl+方向键` | **🏆 已领先 · 补 `CapsLock` 后全面碾压** |
| **工位防窥 + 开发工具链 + 纯净 UI** | 隐私黑屏+静音+先退屏再锁屏+隔离端口转发+终端+零广告 `VibeGlass`+公证自更新 | 隐私屏+静音+锁屏，无端口转发/终端 | **🏆 已领先 · 保持护城河** |
| **macOS 原生系统音频** | `ScreenCaptureKit` 零虚拟驱动采集 + Opus LowDelay | 原生 SCK + CoreAudio AudioTap | **🟢 基本持平 · 仅修播放缓冲下限** |
| **P2P 拥塞控制与 FEC 抗突发** | 🔴 `VRI1` `TestDelay` 绕开 KCP 致盲 `VideoQoS`（`nc=1`）；无 Pacing 突发击穿 FEC；热切未复位 QoS | 有流量整形与稳态拥塞控制 | **🔴 P0 突破（`C2`）** |
| **弱中继 / 限带宽客户端表现** | 🔴 中继也放行 60fps；4K/16" MBP 不降 1×；`StaticRefresh` 空转 50–90 帧；`connection.rs` 反压失序阻塞入站键鼠；客户端 120 帧队列 | 商业节点带宽充足且中继流控成熟 | **🔴 P0 突破（`C3`）** |
| **采集热循环 + 码率上限 + 色彩** | 🔴 盲睡抖动 8–17 ms；每帧建拆 Tokio Runtime；S5 仍 CPU 扫 100% 像素；`Balanced` 暗锁 3.0 Mbps；Display P3 误标 BT.709 发灰 | 动态 8–15+ Mbps，无 3 Mbps 暗锁 | **🔴 P0 突破（`C1` + `C4`）** |
| **触控板滚动/手势 + `CapsLock` + 光标 + 自动 HiDPI** | 🔴 主线程 `sleep(10ms)*5` 必卡 50 ms；逐像素 `CGEventPost`；无捏合；`CapsLock` 被本地吞掉；1× 模糊光标 + S2 1× 缩放 3 处 Bug；手动点 HiDPI | 触控板常被 Mac 用户吐槽（催生 `uu-remote-mac-scroll-fix`）；自动匹配弱（催生 `uu-remote-display`） | **🔴 P0 反超阵地（`C1` + `C5`）** |
| **无人值守（后台守护 + 虚拟屏 + 唤醒 + 菜单栏）** | 🔴 已有 `LaunchDaemon` 入口被 UI 重构屏蔽；零 `CGVirtualDisplay`（合盖/无头黑屏）；零睡眠唤醒监听；无原生菜单栏快捷入口；桌面不支持直拖文件 | 后台守护 + 虚拟屏（最多 3 块）+ 拖放传文件 + 快捷菜单 | **🔴 P0/P1 补齐并反超（`C1` + `C6` + `C7`）** |
| **跨国 BGP 路由与边缘 UDP/QUIC 中继** | 杭州单 ECS TCP `hbbr` | 多区域 BGP 边缘 POP | **⚪ 服务端物理受限 · 明确暂缓至服务器阶段** |

---

## 2. 工程硬红线与明确非目标（Non-Goals）

### 2.1 六大不可突破红线

1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出（P0）**：
   - 默认不改动 `libs/hbb_common` 子模块、不魔改 `kcp-sys`；如遇到私有封装于 `libs/hbb_common` 的单行缺陷（如 `websocket.rs:206` `disable_nagle = false`），优先在主仓寻找零侵入方案，确需触碰子模块时须先向用户显式汇报并获准，禁止擅自修改；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层通信全部复用既有 `OptionMessage` / `LocalConfig` / `Config` / `update_quality_status` / `main_get_common` / `main_set_common` / `push_global_event` / `viberemote/host` `MethodChannel` 或独立 `#[no_mangle] pub extern "C"` 符号。
2. **阿里云三项目零侵入硬隔离 & 公开 Fork 零泄密（P0）**：
   - `C1`–`C7` **0 `deploy/` 改动、0 新容器、0 新端口**，严禁触碰杭州 ECS 上的 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - 代码、单测与文档中 **0 真实公网 IP、0 域名后缀、0 设备 ID、0 密码/Token/私钥**。
3. **macOS 系统状态绝对可恢复不变量（P0）**：
   - HiDPI 分辨率切换（`CHANGED_RESOLUTIONS`）、隐私屏与 CoreAudio 自动静音、`rdev::grab` 抓键（含 `CapsLock` 透传时的本地逃逸 `⌃⌥Esc`）、`CGVirtualDisplay` 动态虚拟屏均必须保证在**正常断连、异常掉线、`SIGTERM` 与 `atexit` 退出路径 100% 自动销毁/还原**，绝不留下永久黑屏、永久静音、永久吞键或残留僵尸虚拟屏。
4. **坐标守恒与端到端加密不变量（P0）**：
   - 所有 S2 1× 逻辑缩放、自动 HiDPI 匹配、虚拟屏与 Retina 2× 光标改造必须守住 `DisplayInfo.width / DisplayInfo.scale == logical_width`、`DisplayInfo.height / DisplayInfo.scale == logical_height` 及多屏逻辑 `origin (x, y)` 0 偏移；
   - `C2` 调整 `VRI1` / KCP / `VideoQoS` 期间，严禁削弱 `VRI1` 的 NaCl `secretbox` AEAD 鉴权、方向域隔离与 64-bit 防重放窗口，严禁把未鉴权报文放行至输入或控制路径。
5. **100% 向后兼容 & 非 macOS 路径零回归（P1）**：
   - 所有新增能力均向后兼容旧版对端（不支持时优雅降级）；Windows / Linux / Android / Web / `feature off` 旧路径保持原行为不回归。
6. **Rust / Tokio 纪律、双语门禁与零 `BackdropFilter`（P1）**：
   - 严守 `AGENTS.md`：生产代码零 `unwrap()`/`expect()`（测试/锁中毒除外）、零持锁跨 `.await`、零异步内 `block_on`/`std::thread::sleep`、高频包/帧/输入路径严禁无节流 `debug!`/`info!`（仅 `log::trace!` 或 `throttled_log!`）；
   - Flutter 新增 UI 文案 100% 双语走 `VibeL10n` 并通过 `vibe_l10n_guard_test.dart`，远控浮层零 `BackdropFilter` 并通过 `vibe_legacy_ui_guard_test.dart`。

### 2.2 明确非目标（Non-Goals）

- ❌ 不重写 S5 客户端 `MacVtDecoder` / `VibeZeroCopyTexture` Metal 渲染管线；
- ❌ 不重写 P1–P2 的 `L0–L5` NAT 打洞与 3-Way 热切状态机；
- ❌ 不强行追求苹果硬件未提供的 VideoToolbox HEVC `Main444` 或仅 M2+/M3/M4 Pro/Max 支持的 4:2:2 10-bit 重型协议重构；
- ❌ 不在本阶段扩建海外 ECS/BGP 中继或改造 `hbbr` 为 UDP/QUIC 中继（留待服务器阶段）；
- ❌ 不引入游戏 144Hz/手柄/摇杆或 Windows/Linux/Android 平台适配；
- ❌ 多物理网卡独立 `IP_BOUND_IF` 绑定（仅双网卡同时挂企业代理 + Wi-Fi/5G 热点场景收益显著）列为按需条件项，不塞入主线 `C1`–`C7`。

---

## 3. 分层技术规格设计（`C1` → `C7`）

### 3.1 `C1` · 零风险高收益止血快赢包（Wave 1 · 立竿见影）

集中收敛 10 项**零协议破坏、低风险、高体感收益**的已核验缺陷，一次性清零明显硬伤：

1. **Display P3 广色域原彩对齐（`src/platform/macos_sck.mm`、`src/platform/macos_vt_zerocopy.mm`）**：
   - `macos_sck.mm` 的 `SCStreamConfiguration` 显式设置 `config.colorSpaceName = kCGColorSpaceDisplayP3`（或对 sRGB 非广色域显示器按需回退），并在 `macos_vt_zerocopy.mm` 的 HEVC/H.264 VUI 中统一标注 `ColorPrimaries = kCVImageBufferColorPrimaries_P3_D65`、`TransferFunction = kCVImageBufferTransferFunction_sRGB`、`YCbCrMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2`，根治深色 IDE 背景发灰与语法高亮褪色。
2. **重新暴露已有 `LaunchDaemon` / `LaunchAgent` 后台服务安装入口（`flutter/lib/desktop/widgets/vibe_local_settings_panel.dart`）**：
   - 复用既有 `bind.mainIsInstalledDaemon(prompt: false/true)` 与 `src/platform/macos.rs` 已编译签名的 `LoginWindow + Aqua` 守护安装/卸载逻辑，在「本机设置」提供清晰开关与状态徽章（明确告知已覆盖「锁屏/重启后无人值守」与「FileVault 重启解锁前 OS 物理限制」），根治退出 App 或重启后失联。
3. **修复控制中心 `HiDPI` vs `1x` 自相矛盾状态 Bug（`flutter/lib/desktop/widgets/vibe_control_center.dart`）**：
   - `_buildHiDpiRow` 同步复用 `vibe_display_tab_bar.dart` 的 `resolveDisplayPhysicalHiDpi(...)` 透传 `isPhysicalHiDpi`，消除 S2 1× 逻辑采集下顶栏显示 `HiDPI` 而控制中心显示 `1x` 的冲突。
4. **移除触控板结束时的 50 ms 主线程同步冻结（`flutter/lib/models/input_model.dart`）**：
   - 删除 `waitLastFlingDone()` 中在单线程 Dart Isolate 执行的 `for (i < 5) sleep(Duration(milliseconds: 10))`，改为直接取消 `_flingTimer` 并复位 `_fling = false`。
5. **默认开启 Mac↔Mac Finder 文件复制粘贴（`src/vibe_config.rs`）**：
   - 在私有默认设置中启用 `enable-file-copy-paste = "Y"`（不写 `OVERWRITE_*`，用户可关闭），开箱即用 `Cmd+C`/`Cmd+V` 跨机传文件与原生 Finder `NSProgress`。
6. **补齐服务端 `rx_clip.recv()` 关闭防空转守卫（`src/server/connection.rs`）**：
   - 参照 `f69e056cc` 对客户端 `io_loop.rs` 的修复，给 `connection.rs` 的 `rx_clip.recv()` 增加 `clip_closed` 守卫（`if !clip_closed`），通道返回 `None` 时置位退出该分支，杜绝单核 100% CPU 空转。
7. **VP9 I444 屏幕内容编码调优（`libs/scrap/src/common/vpxcodec.rs`）**：
   - 在 VP9 编码初始化补齐 `VP9E_SET_TUNE_CONTENT = VP9E_CONTENT_SCREEN` 与 `VP9E_SET_AQ_MODE = 3`（cyclic refresh），降低 `Code Clarity (4:4:4)` 档位码率并提升静态/滚动代码文字锐度。
8. **客户端音频播放抖动缓冲下限修复（`src/client.rs`）**：
   - 将 `AudioBuffer::try_shrink` 的硬下限从 `600 ms`（`max < 6`）下调至 `~100 ms`，检查周期从 `12,000 ms` 缩短至 `1,500–2,000 ms`，并用实例字段替换非同步 `static mut tms`，消除网络微抖后音画永久滞后 200–550 ms。
9. **消除首连空白窗闪烁与双重窗口定位（`flutter/lib/utils/multi_window_manager.dart`、`flutter/lib/desktop/pages/remote_tab_page.dart`）**：
   - macOS 移除 `newSessionWindow` 中早于新 Isolate 就绪的 `Future.microtask(() => windowController.show())` 与 `remote_tab_page.dart` 重复 `restoreWindowPosition()`，在 Swift 侧按当前主题预置 `NSWindow.backgroundColor`，消除首连 `1280×720` 白闪跳变。
10. **工作台唤醒自动刷新在线态 + 能力门控隐藏 `+` 虚拟屏占位（`vibe_home_workbench.dart`、`vibe_display_tab_bar.dart`）**：
    - `didChangeAppLifecycleState(resumed)` 补调 `_devicesController.refresh(quiet: true)` 消除长达 12s 的假离线；
    - 顶栏 `+` 虚拟屏按钮仅在 `platformAdditions['support_virtual_display'] == true` 时展示（为 `C7` 铺好能力门控，避免用户点到未实现的“敬请期待”Toast）。

---

### 3.2 `C2` · P2P 拥塞感知修复（`VRI1 × VideoQoS`）、KCP/FEC 流量整形与热切复位（Wave 2 · Architect 必审）

1. **根治 `VRI1` 致盲 `VideoQoS` 的跨层架构矛盾（P0）**：
   - **现状悖论**：`KcpTuningProfile::VibeP2p` 为防 cross-border 随机丢包触发 Reno `cwnd` 塌缩而设 `nc = 1` + `1024` 窗口（依赖 `VideoQoS` 限速）；但 S3 把 `TestDelay` 移到带外 `VRI1` 裸 UDP，使 `VideoQoS` 完全看不到 KCP 队列积压，甚至在 1,000 ms 队列膨胀时继续拉高码率！
   - **第一性原理方案（职责正交分离）**：
     - **`VRI1` 专司输入与裸路径 RTT**：`MouseEvent` / `KeyEvent` 继续走 `VRI1` 享受零队头阻塞；`VRI1` 轻量探针仅用于 HUD 展示真实物理路径 RTT 与保活，**绝不再把裸路径 RTT 喂给 `VideoQoS` 充当队列拥塞探针**；
     - **`VideoQoS` 消费真实带内拥塞信号**：在 `VibeP2p` KCP 会话下，让 `VideoQoS` 同步感知 **KCP 带内 `TestDelay` 排队延迟** 与 **`ikcp_waitsnd()` 积压深度 / 队列驻留时间 + FEC 后残余丢包率**，一旦 `waitsnd` 超过安全阈值或带内排队延迟飙升，立即触发降码/降帧并限制上游继续塞帧。
2. **KCP / FEC 1–2 ms 轻量令牌桶 Pacing 与收端窗口对齐（`src/kcp_stream.rs`、`src/vibe_p2p/fec.rs`）**：
   - 在 `kcp_io` 发包路径增加轻量令牌桶 Pacing（按 `max(target_bitrate * 1.35, 4 Mbps)` 将 200 KB IDR 关键帧的 ~230 个 UDP 包平滑分散到 1–2 ms 节拍发送，并设定单次最大突发上限，彻底消除 0.2 ms 内 2.2 Gbps 瞬时脉冲打爆路由浅队列导致连片尾丢包击穿 FEC 的问题）；
   - 将 `FecDecoder` `MAX_ACTIVE_GROUPS` 从 `32`（~320 KB）扩大至 `128`（~1.2–1.5 MB 有界上限，严格防 DoS），与 KCP `rcvwnd = 1024` 匹配，避免在途 FEC 组在校验分片到达前被提前驱逐。
3. **Stage 2 热切复位 `VideoQoS` 与建连冷启动加速（`src/server/connection.rs`、`src/server/video_qos.rs`）**：
   - Stage 2 `COMMIT` 完成换流后，除清空 `last_test_delay`/`last_recv_time` 外，同步重置该 `conn_id` 在 `VIDEO_QOS` 中的 `UserDelay`（清空劣化中继残留的 `rtt_calculator`/低 `ratio`/低 `fps` 历史），让新 P2P 通道瞬间恢复满血；
   - 将 `Balanced` / `Best` 新建会话初始帧率 `INIT_FPS` 从 `15` 抬升至 `30`（中继受限场景由 `C3` 独立控速），缩短首连至 60 fps 的爬坡时间（5 s → ~1.5 s）。

---

### 3.3 `C3` · 弱中继 / 限带宽客户端极限优化（Wave 2 · Architect 必审）

> 专攻「服务器带宽暂受限（3–10 Mbps 阿里云单节点 TCP 中继 / WSS `9443`）」场景，让弱中继交互延迟下降一个量级、流量节省 30–50%。

1. **中继感知自适配策略（`src/client.rs`、`src/server/video_qos.rs`、`libs/scrap/src/quartz/mod.rs`）**：
   - 修正 `src/client.rs` 中私有服 `!using_public_server()` 导致中继也被当作直连放行高码/高帧的逻辑：当会话运行在非直连路径（`direct == Some(false)`，含默认主中继与 WSS）时，默认按 **中继高效档位** 启动（帧率上限 `30–45 fps`、初始码率温和起步避免开局打满 3 Mbps 链路；备选中继经 `S4` 测得健康低延迟时可按正常策略放开）；
   - 扩展 S2 `RetinaCapturePolicy`：在中继模式或持续码率 `< 2.5 Mbps` 超过 5 s 时，将自动 1× 逻辑采集门槛从严格 `> 3840` 放宽至 **`>= 2560` 物理宽（完整覆盖 16" MBP `3456×2234` 与 4K `3840×2160`）**，并在热切至 P2P 后自动恢复，像素与分片负载立降 75%；
   - 缩短 `VideoQoS` 首 3 s 与活跃拥塞期的探测收敛周期，使其在 `< 2 s` 内完成降码收敛（不再耗时 9–15 s）。
2. **`StaticRefresh` 精准瘦身（`src/server/video_service/static_refresh.rs`）**：
   - 将 `EncoderCfg::MacVt`（`latency_free() == true`）在画面静止后的补帧预算从 `50–90` 帧（1.7–3.0 s）裁剪至 **`6–10` 帧**，并增加「编码后单帧字节低于小阈值即提前终止」早停机制，砍掉 30–50% 的无效静止尾部中继流量。
3. **中继 / TCP 发送端反压修复与入站键鼠解耦（`src/server/connection.rs`、`src/client.rs`）**：
   - 将 `video_service::notify_video_frame_fetched` 严格移至 `conn.stream.send(&value).await` **完成之后**，并将 `rx_video` 改为有界通道（或队列积压时按帧丢弃过期非关键帧并在需要时请求 IDR），彻底消除上游无节制灌帧；
   - 在 `Connection::start` 中通过读写分离或 `biased;` 优先级调度（`conn.stream.next()` + `fast_input_rx` + 控制/音频/光标消息严格优先于 `rx_video`，且避免长阻塞 `send().await` 卡死读侧），保证**即使视频 TCP 发送拥堵，被控端仍即时响应入站键鼠事件**；
   - 对中继 TCP Socket 限制内核发送缓冲 `SO_SNDBUF` 至 **`64–128 KB`**（在 3 Mbps 下将内核缓冲上限从 1.3–5.3 s 压至 ~150–300 ms），并将客户端解码缓冲 `VIDEO_QUEUE_SIZE` 从 `120` 帧收敛至 **`6–8` 帧**（队列积压时快速跳帧追赶最新帧）。
4. **WSS `9443` 低延迟与回退解耦边界核查**：
   - `libs/hbb_common/src/websocket.rs:206` 硬编码 `disable_nagle = false`：遵循零改动子模块红线，优先核查能否在主仓对 WSS 连接施加 `TCP_NODELAY` 或评估是否仅在开启 WSS 路径时向用户申请最小 1 行子模块补丁；
   - 评估将控制端出站 WSS `:9443` 兜底回退与被控端全局 `allow-websocket` 解耦（防止企业网拦截 `21117/tcp` 时被迫破坏被控端 UDP 注册）。

---

### 3.4 `C4` · 采集 / 编码热循环真正零拷贝与 `Balanced` 码率上限解锁（Wave 2）

1. **消除被控端采集与调度三大热路径开销（`libs/scrap/src/common/quartz.rs`、`libs/scrap/src/quartz/frame.rs`、`src/platform/macos_sck.mm`、`src/server/video_service.rs`）**：
   - 在 `quartz::Capturer` 增加 `Condvar`，由 `sck_frame_trampoline` 到帧立即唤醒 `frame(timeout)`，彻底消除忽略 `_timeout_ms` 导致的 `8–17 ms`（降帧时 `50–100 ms`）盲睡抖动；
   - 将 `VideoFrameController::try_wait_next` 从 `#[tokio::main(flavor = "current_thread")]` 改为持久化 `std::sync::mpsc` / `Condvar` 阻塞等待，消灭每屏每秒 60 次 Tokio Runtime 创建与销毁；
   - 在 `macos_sck.mm` 的 S5 `output_texture`（NV12 硬件编码）路径读取 `SCStreamFrameInfoDirtyRects` 元数据（空脏区直接过滤，0 像素读取，保留 100% 静态 0 码率停编），彻底移除 `Frame::new` 回调内对每帧执行的 `IOSurfaceLock` + `nv12_frame_fingerprint` CPU 全帧扫描（仅在截屏或非 S5 CPU 回退路径按需加锁），释放 `330–1,330 MB/s` GPU↔CPU 内存带宽与 ~8–15% 被控端 CPU。
2. **解锁 `Balanced` 3.0 Mbps 暗上限 + VideoToolbox 低延迟码控校准（`libs/scrap/src/common/macos_vt.rs`、`src/platform/macos_vt_zerocopy.mm`）**：
   - 修复 `MacVtEncoder::calc_bitrate` 在 `2560×1440 Balanced` 下固定产出 `~3.0 Mbps` 导致 UI `1–100 Mbps` 滑块调高完全无效的问题：当链路洁净无拥塞且用户设定更高上限时，允许 `Balanced` 目标码率平滑上探至用户滑块上限（同时严格服从 `VideoQoS` 拥塞降码与中继封顶）；
   - 在 `macos_vt_zerocopy.mm` 启用 `kVTVideoEncoderSpecification_EnableLowLatencyRateControl = @YES`（旧硬件优雅回退）与 `kVTCompressionPropertyKey_MaxFrameDelayCount = @(1)`；
   - 将 `kVTCompressionPropertyKey_ExpectedFrameRate` 从硬编码 `30` 改为实时同步 `VideoQoS::fps()`（帧率变化显著时经 `VTSessionSetProperty` 动态刷新），消除 60 fps 下 2× 超发与低帧率下欠配问题。

---

### 3.5 `C5` · Mac 原生操控手感超越包（触控板 + `CapsLock` + Retina 光标 + 自动 HiDPI · Wave 3）

> 专攻 UU 远程在 macOS 上口碑最弱的交互环节，打造全面领先的 Mac↔Mac 原生手感。

1. **原生级连续触控板滚动、惯性相位与捏合缩放（`libs/enigo/src/macos/macos_impl.rs`、`src/server/input_service.rs`、`flutter/lib/models/input_model.dart`）**：
   - 将 `macos_impl.rs::mouse_scroll_impl` 的 `for _ in 0..length` 逐像素 `CGEventPost` 循环替换为**单次双轴** `CGEventCreateScrollWheelEvent(..., ScrollUnit::Pixel, 2, dy, dx)`，并填充 `kCGScrollWheelEventIsContinuous = 1`、`kCGScrollWheelEventPointDeltaAxis1/2` 与 `ScrollPhase` / `MomentumPhase`（Began/Changed/Ended），激发远程 Safari/Chrome/VS Code/Cursor 原生惯性减速与弹性边界；
   - 客户端为 macOS 对端补齐亚像素累积（`_trackpadScrollUnsent`），平滑惯性升级至 60/120 Hz `Ticker` 或直接透传原生手势相位；修复 Mac→Mac `PointerScrollEvent`（Magic Mouse / 平滑滚轮）被压扁成 `±1` 与缺失滚轮加速的问题；
   - 在 `src/server/input_service.rs` 为 macOS 被控端实现 `TouchEvent::ScaleUpdate`（优先合成原生 `CGEvent` 放大缩小手势，不可用时可回退缩放映射），让 Chrome/Figma/Preview 双指捏合缩放开箱即用。
2. **Mac↔Mac `CapsLock` 中英文输入法透传（`src/keyboard.rs` + 控制中心开关）**：
   - 在 `rdev::grab` 抓键激活且对端为 macOS 时，提供默认开启（可关）的 `CapsLock` 透传模式：拦截本地 `Key::CapsLock` 并转发至远端触发远程 macOS 中英文切换（同时返回 `None` 避免误翻本地大写锁，且保留 `⌃⌥Esc` 随时逃逸，绝不锁死本地键盘）；同步支持 `kVK_RightOption` 透传修复。
3. **Retina 2× 锐利光标、60 Hz 同步与 S2 1× 缩放视觉修复（`src/platform/macos.rs`、`src/server/input_service.rs`、`flutter/lib/models/model.dart`、`flutter/lib/desktop/pages/remote_page.dart`、`flutter/lib/desktop/widgets/vibe_control_center.dart`）**：
   - 重写 `unsafe_get_cursor_data`：用单次 `CGBitmapContext` / `CGContextDrawImage` 以 `2×` Retina 像素直接导出 RGBA（`< 0.1 ms` 替代 ~5,120 次 `msg_send!`），标准系统光标可优先映射本地矢量 `NSCursor`，并在 macOS 控端按逻辑点设置 `NSImage.size` 呈现真 Retina 锐利光标；
   - 将光标形状与位置轮询由双层 33 ms 收敛为单层 `16 ms`（60 Hz），延迟降半并消除位置抖动；
   - 修复 S2 1× 逻辑采集（`Display.scale == 1.0`）下点击「原尺寸 1:1」导致画布缩至 1/4 面积（`CanvasModel.updateViewStyle`）与光标缩至 0.5× 半大（`_getDesktopCursorScale`）的两处公式 Bug（统一按 `display.scale / devicePixelRatio` 换算）；
   - 将 `remote_page.dart` 中 `CursorModel` 监听收口至局部 `Selector`/`Consumer`（不重建视频 `Texture` 子树），并解除 `vibe_control_center.dart` 折叠态悬浮球对 `qualityMonitorModel` 的 1 Hz 空转订阅。
4. **连接时自动匹配本机 HiDPI（`flutter/lib/desktop/widgets/{vibe_control_center,vibe_local_settings_panel}.dart`、`flutter/lib/models/model.dart`）**：
   - 新增持久化开关「连接时自动匹配本机 HiDPI」（支持全局默认或按设备记忆），在 `handlePeerInfo` + 分辨率列表到达后自动执行一次 `pickBestFitResolution` → `sessionChangeResolution`（依托既有 `CHANGED_RESOLUTIONS` 断连 100% 自动还原原物理模式，绝不残留）。

---

### 3.6 `C6` · 原生 macOS 桌面工作流升级（直拖文件 + 菜单栏快连 + 唤醒秒连 · Wave 3）

1. **远控画布支持 Finder 直接拖放传文件（`flutter/lib/desktop/pages/remote_page.dart` + 轻量上传控制器）**：
   - 复用已在 `MainFlutterWindow.swift` 注册至全部远控子窗的 `DesktopDropPlugin`，用 `DropTarget` 包裹远控画布：拖入本地 Finder 文件/文件夹时展示零 `BackdropFilter` 液态玻璃投放提示层，松手后通过独立隔离的文件传输会话上传至远端 `~/Desktop`（支持可配置目标目录），并显示非阻断进度胶囊与完成轻提示（绝不干扰主桌面会话）；
   - 补齐 `unix-file-copy-paste` 粘贴上限/并发拒绝时的友好 Toast 反馈（双语）。
2. **原生 macOS 菜单栏常驻快捷连接（`flutter/macos/Runner/{AppDelegate,MainFlutterWindow}.swift` + `vibe_home_workbench.dart`）**：
   - 通过 `NSStatusItem` + 既有 `viberemote/host` `MethodChannel` 实现真正的原生菜单栏常驻图标：
     - 一眼看到在线设备列表并 1 键直连（支持「进入桌面 / 文件传输 / 终端 / 端口转发」子菜单）；
     - 一键切换「允许本设备被控」与查看当前活跃连入会话数；
     - 提供「打开工作台 / 检查更新 / 退出」标准原生入口，关闭主窗口不退出服务。
3. **睡眠唤醒与切网秒重连 + 非阻断重连胶囊（`src/platform/macos.mm`、`src/vibe_p2p/signaling.rs`、`flutter/macos/Runner/MainFlutterWindow.swift`、`flutter/lib/models/model.dart`）**：
   - 原生侧同时订阅 `NSWorkspace.didWakeNotification` 与 `NWPathMonitor`：
     - **被控端**：唤醒或切网立刻重连 `/api/vr/signal`（补齐 10 s 写超时与 60 s 读超时，根治 45–90 s 静默僵尸）并立即触发 `RendezvousMediator` 重新注册 `hbbs`；
     - **控制端**：唤醒/切网立即静默触发活跃远控会话重连与工作台设备在线态刷新；
   - 重连退避封顶（如 `1s → 2s → 4s → 5s` 上限，不再无限倍增）并将短暂断网时的全屏阻断错误弹窗替换为盖在冻结尾帧上的半透明非阻断重连胶囊（支持「立即重试 / 切中继」）。
4. **多屏独立窗几何与上次显示记忆（`flutter/lib/common.dart`、`flutter/lib/models/model.dart`）**：
   - 将远控窗口位置按 `(peerId, displayIndex)` 持久化，双屏用户再次拖出独立窗时精准回到上次所在本机显示器；可选记住每台设备上次查看的显示索引。

---

### 3.7 `C7` · macOS `CGVirtualDisplay` 动态虚拟扩展屏（Wave 3 · Architect 必审 · 收编原 `1.11`）

1. **核心能力与运行时安全封装（`src/platform/macos_virtual_display.mm`、`src/platform/macos.rs`、`src/virtual_display_manager.rs`）**：
   - 通过运行时 `NSClassFromString` 动态查找 CoreGraphics `CGVirtualDisplayDescriptor` / `CGVirtualDisplaySettings` / `CGVirtualDisplayMode` / `CGVirtualDisplay`（兼容 macOS 12–15+，若未来系统移除了私有符号则优雅降级报告不支持，**绝不崩溃**）；
   - 支持两种高频场景：
     - **合盖 MacBook / 无头 Mac mini 自动兜底**：当检测到本机无可用物理显示器（`CGGetOnlineDisplayList` 为空）且有远控连入时，自动创建 1 块匹配控制端逻辑分辨率的 HiDPI 虚拟屏，使 SCK 立即正常采集；
     - **手动动态扩展多屏**：响应远控顶部 `+` 按钮创建/销毁最多 2–3 块自定义 HiDPI 虚拟扩展屏（把浏览器/DevTools 拖去独立虚拟屏），且与既有物理主屏隐私黑屏、`display_service` 动态列表同步完全兼容。
2. **铁律级生命周期清理（P0）**：
   - 所有创建的 `CGVirtualDisplay` 对象登记在统一管理器中，正常关闭虚拟屏、远控会话断连、服务 `SIGTERM` 及 `atexit` 静默兜底均 100% 释放销毁，绝不在用户本机留下无法关闭的幽灵显示器，也绝不污染物理屏 `CHANGED_RESOLUTIONS`。
3. **Flutter 顶栏 `+` 按钮正式点亮（`flutter/lib/desktop/widgets/vibe_display_tab_bar.dart` + 双语与测试）**：
   - 依托 `C1` 铺好的 `support_virtual_display` 能力标识，点亮顶栏 `+` 按钮提供创建/删除虚拟屏菜单，支持一键按本机 HiDPI 规格创建并自动切至新虚拟屏页签。

---

## 4. 模块边界与回归面总览

| Task | 核心改动模块 | 共享文件薄钩子 | `deploy/` 改动 | `libs/hbb_common` / FRB |
|---|---|---|---|---|
| **`C1`** | `macos_sck.mm`、`macos_vt_zerocopy.mm`、`vpxcodec.rs`、`vibe_config.rs`、`client.rs`、`connection.rs`、`vibe_local_settings_panel.dart`、`vibe_control_center.dart`、`input_model.dart`、`multi_window_manager.dart`、`remote_tab_page.dart`、`vibe_home_workbench.dart`、`vibe_display_tab_bar.dart` | 均为点状精准修复，无架构重写 | **0 改动** | **0 / 0** |
| **`C2`** | `src/kcp_stream.rs`、`src/vibe_p2p/{fec,fast_input,upgrade,qos}.rs`、`src/server/{connection,video_qos}.rs` | 仅限 `VibeP2p` KCP 路径，旧路径 0 回归 | **0 改动** | **0 / 0** |
| **`C3`** | `src/client.rs`、`src/server/{connection,video_qos,video_service/static_refresh}.rs`、`libs/scrap/src/quartz/mod.rs` | 仅限中继/受限路径，P2P 满速路径 0 退化 | **0 改动** | **0 / 0**（WSS `disable_nagle` 另行门控评估） |
| **`C4`** | `libs/scrap/src/{common/quartz.rs, quartz/frame.rs, common/macos_vt.rs}`、`src/platform/{macos_sck.mm, macos_vt_zerocopy.mm}`、`src/server/video_service.rs` | 非 macOS 0 改动；S5 关闭回退保留 | **0 改动** | **0 / 0** |
| **`C5`** | `libs/enigo/src/macos/macos_impl.rs`、`src/server/input_service.rs`、`src/keyboard.rs`、`src/platform/macos.rs`、`flutter/lib/models/{input_model,model}.dart`、`flutter/lib/desktop/{pages/remote_page,widgets/vibe_control_center,widgets/vibe_local_settings_panel}.dart` | 严格 `#[cfg(target_os = "macos")]` / `isMacOS` 隔离 | **0 改动** | **0 / 0** |
| **`C6`** | `src/platform/macos.mm`、`src/vibe_p2p/signaling.rs`、`flutter/macos/Runner/{AppDelegate,MainFlutterWindow}.swift`、`flutter/lib/{common.dart,models/model.dart,desktop/pages/remote_page.dart,desktop/pages/vibe_home_workbench.dart}` | 复用 `viberemote/host` `MethodChannel` 与既有 `DesktopDropPlugin` | **0 改动** | **0 / 0** |
| **`C7`** | **新增** `src/platform/macos_virtual_display.mm`；扩展 `src/platform/macos.rs`、`src/virtual_display_manager.rs`、`src/server/display_service.rs`、`flutter/lib/desktop/widgets/vibe_display_tab_bar.dart` | 复用既有 `support_virtual_display` 与显示列表同步通道 | **0 改动** | **0 / 0** |

---

## 5. 验收基准（客观指标 + 不回归门禁）

1. **客观量化目标**：
   - **P2P 流畅度（`C2` + `C4`）**：在 3–5% 丢包跨国 P2P 下，无 500 ms+ 队列膨胀；关键帧突发不击穿 FEC；采集端消除 `8–17 ms` 盲睡抖动、省 `~1 GB/s` 内存带宽；`Balanced` 码率滑块调至 `15–30 Mbps` 时实测吞吐与锐度真实攀升；
   - **弱中继体验（`C3`）**：在 3–5 Mbps 单节点 ECS 中继下，滚屏与点击交互延迟较现状降低 **≥ 50%**（消除 1–3 s 积压卡死），同等编码质量下静止尾部流量降低 **30–50%**；
   - **色彩与视觉（`C1` + `C5`）**：Retina Mac↔Mac Display P3 颜色与本机肉眼一致；Retina 光标锐利且响应 60 Hz；S2 1× 下「原尺寸 1:1」/ 光标尺寸 / 控制中心 `HiDPI` 状态 0 矛盾；
   - **Mac 操控与无人值守（`C1` + `C5` + `C6` + `C7`）**：连续双指滚动 0 同步主线程卡顿、支持捏合缩放与 `CapsLock` 中英切换；安装后台守护后重启/锁屏可达；合盖 MacBook/无头 Mac mini 自动或手动创建虚拟屏可用且退出 100% 销毁；拖拽文件直传桌面 + 菜单栏 1 键连接 + 唤醒 `< 3 s` 恢复。
2. **不回归门禁（每 Task 必过）**：
   - Rust `cargo test --offline --lib` / `cargo check --offline --bin service` + Flutter `flutter analyze --no-pub` / `flutter test --no-pub`（含 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）全绿；
   - 既有隐私屏 + 静音 + 先退屏再锁屏、HiDPI 断连还原、多屏拖出独立窗、PiP 小窗置顶、Stage 2 热切与 7 键热键 100% 无回归。
