# VibeRemote · 相对 UU 远程效果差距根因诊断与架构破局方案（Spec · V1.0）

> **文档状态**：`V1.1（基于 2026-12-13 v1.5.28+96 / commit 025302011 全栈源码核查与防劣化跑分门禁定版）`  
> **适用范围**：VibeRemote macOS 控制端、被控端与按需独立海外备选中继演进（Phase 1K：`E0a` 防劣化基线强制先行 → `E0b` 可选 / `E1`–`E4` 按实测数据逐项立项）  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [**anti-regression-benchmark-spec.md（防劣化 SSOT）**](./anti-regression-benchmark-spec.md) · [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [low-latency-spec.md](./low-latency-spec.md) · [client-excellence-spec.md](./client-excellence-spec.md) · [backup-relay-guide.md](./infra/backup-relay-guide.md) · [step01-audit-and-network.md](./infra/step01-audit-and-network.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md)

---

## 1. 背景与核心诊断结论

截至 `v1.5.28+96`，VibeRemote 已完整交付 `P1–P3`（全场景 NAT 打洞与热切）、`S1–S5`（低延迟与 VideoToolbox/Metal 零拷贝管线）及 `C1–C7`（客户端极致化、原生触控板/`CapsLock`/Retina 光标/虚拟扩展屏）。在 **RustDesk 既有架构底座** 下，局部工程优化红利已释放约 85%–90%。

但真机实测与最新止血提交 `025302011`（`fix(viberemote): fix macOS subwindow launch and P2P full-screen stutter`）共同暴露了一个根本现象：**继续在当前底座上调参，已陷入「清晰度 ↔ 流畅度 ↔ 低延迟」三者互斥的“按下葫芦浮起瓢”死结**：

- 开启 VideoToolbox `EnableLowLatencyRateControl` + 抬高 `Balanced` 码率 → 全屏滚屏瞬间大帧脉冲打爆 KCP，触发卡顿与重传风暴；
- 在 KCP 之下增加用户态 `PacketPacer` → 延后了 KCP 报文发送，诱发 KCP 内部 RTO 误判丢包，反而引发自重传风暴，被迫禁用；
- 为止住全屏卡顿而被迫回退：`EnableLowLatencyRateControl` 被移除、`Balanced` 码率曲线回调至 `~5.3 Mbps`（1440p + 12 Mbps 滑块）、客户端解码缓冲 `VIDEO_QUEUE_SIZE` 从 `8` 退回 `32` → 卡顿缓解，但换来滚屏发糊与尾延迟上升。

**第一性原理结论**：当前与 UU 远程 macOS 的体感差距，**已不再是“漏修几个参数或小 Bug”的问题，而是撞上了 5 个结构性天花板**（传输协议底座、中继带宽与路由、编码色度与缩放、本地串行/合成管线、以及缺少分段耗时观测）。

---

## 2. 五大根因与源码级证据链

### 根因 ①（最核心 · 传输层死结）：KCP 可靠有序字节流 vs 实时视频帧传输

- **源码实证**：
  - `src/kcp_stream.rs`（`KcpTuningProfile::VibeP2p`）：P2P 底层运行在 **KCP 可靠有序字节流**（`mtu=1200`, `sndwnd=rcvwnd=1024`, `nodelay=1`, `interval=10ms`, `resend=2`, `nc=1`）之上，叠加 `hbb_common` Protobuf 分帧。
  - `src/vibe_p2p/fec.rs`：`FEC_TAIL_FLUSH_MS = 8ms`，保护 KCP 字节流分片，但 FEC 未救回的包仍由 KCP 强制重传。
  - `src/server/video_qos.rs`：拥塞控制仍基于 **1 秒周期的 `TestDelay` RTT 采样 + 2–3 次坏样本确认 + 1–3 秒冷却**（即使 `VibeP2p` 已补充发端 `user_kcp_congestion` 积压信号，仍挂在同一个 1 秒 `test_delay_timer` 上且需 2 秒确认与 2–3 秒冷却，响应仍是秒级而非包级）。
  - 提交 `025302011`：被迫移除 KCP 下游用户态 `PacketPacer`、回退 `VIDEO_QUEUE_SIZE = 32`（`src/client.rs:115`），直接证明在 KCP 外部无法优雅做平滑整形。
- **物理机制**：
  - KCP 必须按字节序把前一个视频帧的所有分片 100% 补齐后，才能向应用层交付下一个已到达的视频帧。跨网链路（RTT 60–150 ms）只要偶发 1 个丢包超出 FEC 恢复上限，**整条视频流被队头阻塞（HOL Blocking）1–2 个 RTT（100–300 ms）**，重传到达后再瞬间吐出一串积压帧——这就是用户感知到的**“平均延迟不差，但滚屏/敲代码时不时微卡顿/一顿一顿”**。
  - 对比 UU 远程 / WebRTC / Moonlight：**传输层感知视频帧边界**，支持选择性 NACK、帧级 FEC、到达时间梯度拥塞控制（GCC，50–100 ms 级微调）以及丢帧/参考帧跳过（RPS），绝不为了旧帧卡死新帧。

### 根因 ②（最高 ROI · 基础设施硬顶）：单点 `3 Mbps` / `146 ms` TCP 中继 + 中继态强制 `1×` 降采

- **实证与源码**：
  - [step01-audit-and-network.md](./infra/step01-audit-and-network.md)：既有杭州共享 ECS 为 **固定带宽 `3 Mbps`**（与 `YangLao` / `SunnyNest (CIT)` 共享），微软公司网经东京出口绕回杭州实测 RTT = **`146–148 ms`**，且仅跑单点 **TCP `hbbr`**。
  - `src/server/video_qos.rs`（`macos_retina_capture_state`）与 `libs/scrap/src/quartz/mod.rs`（`RETINA_AUTO_1X_CONSTRAINED_PHYSICAL_WIDTH_THRESHOLD = 2560`）：只要会话落入中继（`has_relay_user() == true`）或持续码率 `< 2.5 Mbps`，`Auto` 策略会将所有 `>= 2560px` 物理宽的 Mac（13"/14"/16" MBP、4K、5K）**强制降采至 `1×` 逻辑分辨率**（像素量 `-75%`），同时 [client.rs](../../src/client.rs) 对主中继施加 `30 fps / 4 Mbps` 保护封顶。
- **体感后果**：
  - 一旦未走通 P2P 或处于中继阶段，端到端敲字往返延迟至少 `146 ms (RTT) + 15 ms (采编) + 25 ms (解码与 Flutter VSync) ≈ 185–220 ms`，同时画面被降成非 Retina `1×` 分辨率，**既慢又糊**。
  - 对比 UU 远程：商业 BGP 多节点边缘集群（30–50 ms 就近接入、数十 Mbps 充裕带宽、UDP 中继协议），即使走中继也接近直连观感。

### 根因 ③（画质硬顶 · 写代码发糊元凶）：`4:2:0 8-bit Video Range` + 保守码率曲线 + 非整数缩放二次模糊

- **源码实证**：
  - `src/platform/macos_vt_zerocopy.mm`：VideoToolbox 硬件编码输入写死为 **`kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`（YUV 4:2:0 8-bit Limited Range 16–235）**，`ProfileLevel` 为 `HEVC_Main_AutoLevel` / `H264_High_AutoLevel`；且 `025302011` 后 `DataRateLimits` 将突发上限限制在 `(avg_bps * 3) / 16`（约 `1.5× avg_bps`），`low_latency_rc` 字段已不再启用。
  - `libs/scrap/src/common/macos_vt.rs`（`calc_bitrate`）：`Balanced` 默认 `ratio = 0.67`，1440p + 12 Mbps 滑块实际目标码率仅 **~5.3 Mbps**；滚屏/切窗瞬态突发被 `1.5×` 窗口硬压，呈现**“一滚就糊、停手才慢慢变清”**。
  - `flutter/lib/common/vibe_quality.dart`：`Code Clarity (4:4:4)` 走 `libvpx` VP9 I444 纯 CPU 软编软解 + BGRA 拷贝，在高分 Retina 屏下延迟高、帧率低，难以作为默认主力。
  - `src/vibe_config.rs`（默认 `view-style = "adaptive"`）+ `flutter/lib/models/desktop_render_texture.dart`（`resolveVibeTextureFilterQuality`）：由于顶栏占 `38px` + 窗口栏与设备宽高比差异，`physicalScale` 几乎永不等于精确 `1.000`（常见 `0.88–0.96` 或 `1.8×`），触发 `FilterQuality.medium`（Mipmap）或 `FilterQuality.low`（双线性插值），把代码细字体再糊一遍。
- **物理机制**：
  - 4:2:0 的色度（Cb/Cr）宽高各减半（仅 1/4 分辨率），对深色 IDE 背景上的红/蓝/绿语法高亮细字天然产生色边和发虚；Video Range（16–235）额外损失约 14% 暗部灰阶层次。
  - 对比 UU 远程：提供**真彩 4:4:4** 与高码率 10-bit/锐化选项，默认给足突发码率余量，静态与动态文字边缘明显更锐利。

### 根因 ④（本地延迟与帧率硬顶）：被控端串行停等 + 客户端 `FlutterTexture` 合成 + `60 fps` 天花板

- **源码实证**：
  - **被控端串行停等**：`src/server/video_service.rs` 主循环按顺序执行 `c.frame(spf)` → `MacVtEncoder` 同步调用 `VTCompressionSessionCompleteFrames(session, cm_pts)`（`src/platform/macos_vt_zerocopy.mm:712`）硬刷空编码流水线 → 投递消息 → `while` 循环阻塞等待 `frame_controller.try_wait_next` 直到 `connection.rs` 写完流 → `std::thread::sleep(spf - elapsed)`。采集、编码、发送**零流水线重叠**，任意一帧耗时略超 `16.6 ms` 即造成明显帧间隔抖动。
  - **客户端多 1–2 帧合成与色彩链路限制**：`src/platform/macos_vt_zerocopy.mm:240` 请求硬件解码输出 **`32BGRA`**（额外占用 2.67× 显存带宽而非直出 NV12/P010），经 `MainFlutterWindow.swift::VibeZeroCopyTexture`（`FlutterTexture`）交由 Flutter Engine 等下一个 VSync 由 Raster 线程合成上屏。相比原生 `CAMetalLayer` / `AVSampleBufferDisplayLayer` 直出，**多出 1–2 帧（16–33 ms）显示管线延迟**，且无法插入 Metal 锐化（CAS）或精准 Display P3 色彩管理 Shader（Flutter Engine 对无显式色彩空间转换的 `FlutterTexture` 容易产生微妙色偏/发灰）。
  - **帧率天花板**：`flutter/lib/common/vibe_quality.dart`（`kVibeDefaultFps = 60`）、`src/platform/macos_sck.mm:277`（默认 `1/60`）、`src/server/video_qos.rs:51,54`（`FPS = 30`, `INIT_FPS = 30`）。在 120Hz ProMotion MacBook Pro 上，对比 UU 远程 `120 fps`（8.3 ms 帧间隔）跟手度与滚屏顺滑度存在代差。
  - **解码缓冲仍偏大**：`src/client.rs:115` `VIDEO_QUEUE_SIZE = 32`，在突发追帧时仍可能缓存过多旧帧。

### 根因 ⑤（工程盲区 · 可观测性缺口）：缺少 Glass-to-Glass 分段延迟拆解

- **现状**：HUD 与诊断卡片目前仅有端到端 `RTT`、`FPS`、`Mbps` 与客户端本地 `frm`（解码+回调耗时），无法在真机上直接区分延迟究竟耗在：
  `① 采集等待` / `② 编码耗时` / `③ 发送队列积压` / `④ 网络传输抖动` / `⑤ 解码耗时` / `⑥ Flutter 合成与 VSync 等待`。
- **后果**：每次肉眼觉得“不如 UU 远程”，无法 10 秒内定量定位最大拖累项，容易在非瓶颈环节反复内耗。

---

## 3. 与 UU 远程 macOS 的真实代差全景矩阵

| 维度 | VibeRemote（`v1.5.28+96` 现状） | UU 远程 macOS | 差距归因 | 建议动作 |
|---|---|---|---|---|
| **Mac 快捷键 / 隐私防窥 / 开发工具 / 纯净 UI** | `Cmd+Tab/Space/~` + `Ctrl+方向键` + `CapsLock` + 隐私屏联动静音 + 端口转发/终端 + 无广告 `VibeGlass` | 不支持 `Ctrl+方向键`、无端口转发/终端 | 🏆 **VibeRemote 领先** | 保持优势，不返工 |
| **NAT 打洞能力（`L0–L5`）与无人值守（`C6`+`C7`）** | Fake-IP 绕过 + 生日攻击 + 3-Way 热切 + `LaunchDaemon` + `CGVirtualDisplay` | 商业打洞 + 后台守护 + 虚拟屏 | 🟢 **已持平** | 保持优势，不重写 |
| **中继带宽与跨境路由** | 杭州共享 ECS `3 Mbps` / `146 ms` / TCP | 多区 BGP 边缘 POP / 高带宽 / UDP | 🔴 **物理硬伤（差距最大）** | **`E0b` 有条件时配独立海外按量备选中继（不阻塞 `E0a`/`E1–E4`）** |
| **写代码文字清晰度 & 色彩** | 硬件 4:2:0 8-bit Video Range + `~5.3 Mbps` + 非 1:1 缩放模糊 | 真彩 4:4:4 + 充裕突发码率 + 锐化 | 🔴 **显著差距** | **`E1`（`420f` + 10-bit/4:2:2 + 静态补清 + 点对点缩放）** |
| **本地渲染延迟 & 色彩/锐化可控性** | `32BGRA` → `FlutterTexture` 合成（+1~2 帧） | 原生 `CAMetalLayer` / `AVSampleBufferDisplayLayer` | 🟠 **中大差距** | **`E2` 原生 Metal 画布直出 + P3 + CAS 锐化** |
| **高刷跟手度 & 编码帧抖动** | `video_service` 串行停等 + `CompleteFrames` 同步阻塞 + `60 fps` | 异步流水线 + `120 fps` ProMotion | 🟠 **中大差距** | **`E3` 异步流水线 + 120Hz ProMotion 档** |
| **弱网/跨网防卡顿与突发承载** | KCP 有序字节流（HOL 阻塞）+ 秒级 `VideoQoS` | 帧级 UDP/RTP + NACK + 帧级 FEC + GCC | 🔴 **架构级根本死结** | **`E4` 帧级 UDP/RTP 视频传输层替代 KCP 承载视频** |

---

## 4. 正确破局方案与分阶段演进路线（Phase 1K：`E0a` 硬前置 → `E0b` 可选 / `E1`–`E4`）

按 **“先防劣化、再按数据选高 ROI 阶段”** 编排；**`E0a` 为全部后续改动的强制前置门禁**，`E0b`（独立海外备选中继）与 `E1`–`E4` 完全解耦、独立可验证与可回滚：

### `E0a` · 零额外硬件 3 层防劣化跑分底座 + Glass-to-Glass 6 段延迟观测（**强制先行 · 最高优先级**）

> **核心原则**：在只有单台开发 Mac + 家里/公司两台真机 Mac 与既有杭州 ECS 的条件下，**动手改任何传输、编码或渲染代码前，先立尺并锁定 `v1.5.28+96` 基准分数，彻底杜绝优化引发隐性劣化**。完整规范与 4 条防劣化硬门禁见 [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md)。

1. **`L1` 单机传输层弱网仿真跑分（Rust）**：
   - 扩展 `src/kcp_stream.rs` 既有 `proxied_pair` 回环代理，固化 `P0–P3`（LAN / 健康跨网 / `025302011` 滚屏突发 / 高丢包弱网）4 个确定性 Profile 与真实视频帧尺寸分布，输出 `P50/P95/P99/Max` 传输延迟、`>50ms/>150ms` 卡顿率、`Max Freeze`、`Wire/Video` 带宽膨胀比与 `VRI1` 快输入 `P99`。
2. **`L2` 单机 IDE 代码画质 × 编解码速度跑分（Rust + VideoToolbox）**：
   - 扩展 `src/platform/macos_vt_tests.rs`，基于 `2560×1600` 暗色 IDE 静态细字 / 匀速滚屏 / 全屏切窗 3 组合成 `IOSurface` 序列，输出全局 `Y-PSNR/SSIM` + **代码文字区 RGB 边缘 SSIM 与 Cb/Cr PSNR**、单帧 `P95/Max` 突发比、以及编解码 `P50/P95/P99` 耗时。
3. **`L3` 双 Mac 标准化 60 秒真机打卡与 6 段延迟遥测（Flutter + Rust · 0 新服务器）**：
   - 补齐 `capture_wait_ms`、`encode_ms`、`tx_queue_ms`、`net_rtt_ms`、`decode_ms`、`render_interval_ms` 6 段 P50/P95 遥测与客户端 60 秒内存滑动统计（结束一键导出脱敏 Markdown/JSON 跑分卡），配套固定节奏本地 HTML 测试页，为 `v1.5.28+96` 锁定首份基线。

### `E0b` · 独立海外高带宽按量备选中继（按需可选 · 有独立新节点条件时启用）

- 严格按 [backup-relay-guide.md](./infra/backup-relay-guide.md) 在全新独立的东京（`ap-northeast-1`，微软公司网实测 `57 ms`）或香港（`cn-hongkong`）轻量实例部署无状态 `hbbr`（按流量计费、峰值 `50–200 Mbps`、仅放行 `21117/tcp`、仅复用主 `hbbs` 公钥 `-k <PUBKEY>`）。
- 双端配置 `vibe-backup-relay-server` 即可自动激活 `P3` + `S4` 备选中继智能选路与健康备选中继防负优化门禁，**解除中继态强制 `1×` 降采与 3 Mbps 带宽锁**。
- **不阻塞 `E0a` 及 `E1–E4`**；**⛔ 红线重申**：绝不触碰现有杭州共享 ECS 及同机 `YangLao` / `SunnyNest (CIT)` 任何资源。

---

### `E1` · 编码画质与文字锐度跃迁（高 ROI · 纯客户端精准改造 · 专治“写代码发糊”）

> **核心目标**：在不引入 CPU 软编高延迟的前提下，让 IDE 代码文字锐度与暗部色彩直逼甚至追平 UU 远程真彩模式。

1. **全面切换 Full Range（`420f`）**：
   - 将 `macos_sck.mm`、`libs/scrap/src/quartz/` 与 `macos_vt_zerocopy.mm` 的硬件 4:2:0 链路从 `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`（`420v`）升级为 **`kCVPixelFormatType_420YpCbCr8BiPlanarFullRange`（`420f`）**（VUI 显式匹配 Full Range 标志，并保留旧对端兼容回退），零性能开销找回 14% 暗部灰阶动态范围。
2. **按芯片硬件能力自动分级启用 HEVC 10-bit / 4:2:2 10-bit**：
   - 启动时通过 `VTCompressionSessionCreate` 探测本机硬件能力：
     - 全部 Apple Silicon（M1–M4）：支持 **HEVC `Main10`（10-bit 4:2:0）**，显著减轻深色主题 IDE 与渐变 UI 色带；
     - 配备专业媒体引擎的 Apple Silicon（M2+/M3/M4 Pro/Max/Ultra）：支持硬件 **HEVC `Main42210`（10-bit 4:2:2）**，**色度水平分辨率翻倍（4:2:0 → 4:2:2）**——对垂直笔画密集的英文字母、代码符号与细体中文清晰度提升极为显著，且全程硬件零拷贝（2–4 ms）。
   - 双端通过现有能力协商选择最高共同支持的硬件档位，老旧机型自动回退 8-bit 4:2:0。
3. **混合清晰度：静态无损/高质补清（Static Hi-Res Refresh）**：
   - 针对普通 M1/M2/M3/M4 标准版（无硬件 4:2:2/4:4:4）或 `Code Clarity` 档位：动态滚屏/拖动时保持 VideoToolbox 硬编低延迟流畅；当画面静止 `150–250 ms`（`SCStreamFrameInfoDirtyRects` 归零）后，可选触发 **1 帧高质/无损静态补清帧**（高 QP 静态帧或局部 4:4:4 静止覆盖层），实现“动时丝滑、静时如本地屏幕般锐利”的折中终局。
4. **点对点物理像素对齐模式**：
   - 新增「精准 1:1 窗口自适应」选项（根据远端逻辑尺寸 + `38px` 顶栏高度精确吸附客户端窗口尺寸使 `physicalScale == 1.000`），配合 `FilterQuality.none` 彻底消除 `0.94×` 非整数缩放模糊。

---

### `E2` · 客户端原生 `CAMetalLayer` 直出画布（高 ROI · 架构升级 · 砍掉 16–33 ms + 原生 P3 + CAS 锐化）

> **核心目标**：绕开 `FlutterTexture` 合成排队与色彩黑箱，拿到与 UU 远程 / Moonlight 同级别的原生 macOS 显示管线。

1. **双层原生视图架构（macOS 远控窗口专属）**：
   - 在 `MainFlutterWindow.swift`（及多窗子窗）中，将原生 Metal 渲染视图（`MTKView` / `CAMetalLayer` 或 `AVSampleBufferDisplayLayer`）挂载于透明 `FlutterView` 下层；Flutter 仅负责顶栏、悬浮球、诊断卡片、弹窗等 UI 浮层（背景在视频画布区挖透为 `Colors.transparent`），零重写 Flutter 业务 UI。
2. **NV12 / P010 `IOSurface` 零转换直入 Metal Shader**：
   - `MacVtDecoder` 取消 `kCVPixelFormatType_32BGRA` 强转，直接输出硬件原生 `420f` / `P010` `IOSurface`，通过 `CVMetalTextureCacheCreateTextureFromImage` 零拷贝绑定至 Metal Fragment Shader：
     - 显存带宽立降 **62%**（1.5 B/px vs 4 B/px）；
     - 帧就绪即提交 `CAMetalLayer` 显示（跳过 Flutter Raster 线程 + 下一帧 Engine VSync 排队），**稳定砍掉 16–33 ms 端到端延迟**；
     - 在 Shader 内精确执行 **Full/Video Range + BT.709/P3 矩阵 + `CAMetalLayer.colorspace = Display P3` 原彩输出**，彻底根治 Flutter 纹理色偏/发灰；
     - 内置可选 **AMD FidelityFX CAS（Contrast Adaptive Sharpening）** 与高质量 **Lanczos/Bicubic 缩放采样**，即使在非 1:1 缩放下也能保持代码字体边缘锐利无振铃。

---

### `E3` · 被控端真异步流水线 + `120 fps` ProMotion（中高 ROI · 追平高刷跟手度）

1. **解除 `video_service` 串行停等与 `CompleteFrames` 同步阻塞**：
   - 将 `MacVtEncoder` 从每帧同步 `VTCompressionSessionCompleteFrames` 改为真正的异步编码回调输出，编码与下一帧采集并行流水线化；
   - 将 `video_service` 与 `connection.rs` 发送完全解耦：以有界单槽/双槽最新帧通道替代 `frame_controller.try_wait_next` 阻塞等待，并收敛客户端解码队列（在配合异步/帧级丢弃后恢复 `VIDEO_QUEUE_SIZE` 至 `6–8` 帧有界低延迟），消除高负载帧抖动。
2. **放开 `120 fps` ProMotion 档位**：
   - 在 `vibe_quality.dart`、`macos_sck.mm`（`minimumFrameInterval = 1/120`）与 `video_qos.rs` 增加 `120 fps` 档位（默认在 LAN / 健康低延迟 P2P 下可选开启，跨网高延迟或受限中继自动降回 `60/30 fps`），配合 `E2` 原生 Metal 直出，在 120Hz MacBook Pro 上实现与 UU 远程平齐的丝滑滚动与指针跟手度。

---

### `E4` · 帧级 UDP/RTP 视频传输层（终局破局 · 根本解开 KCP 死结）

> **核心目标**：彻底解决 `025302011` 暴露的架构根本矛盾——让视频流不再受 KCP 有序字节流绑架，真正释放 `15–50 Mbps` 高码率与低延迟码控。

1. **控制面与视频面彻底分道**：
   - **保留不动**：既有信令、NaCl E2EE 身份认证、文件传输/剪贴板/终端/端口转发（继续走可靠 KCP/TCP）以及 `VRI1` 独立低延迟输入通道；
   - **视频帧独立通道（首选 `VRV1`，基于本仓代码实证锁定）**：
     - **方案 A（首选 · 自研轻量 `VRV1` 帧级视频通道）**：复用已打通的直连 `Arc<UdpSocket>`（与 `VRI1`/`VRF1` 同套 4 字节 Magic 多路复用）、`FastInputKeyMaterial` 域分离 `secretbox` AEAD 加密、既有 `src/vibe_p2p/fec.rs` `GF(2^8)` Cauchy RS FEC（改为帧级前瞻保护）与既有 `PacketPacer` 令牌桶（脱离 KCP 后零 RTO 冲突），补齐帧分片重组、短窗选择性 NACK、超时果断丢旧帧转原地 IDR（`PLI`）及 50–100 ms 到达时间梯度拥塞控制（轻量 GCC）。**0 新增打洞、0 新增端口、0 改 `libs/hbb_common`、0 新增 FRB**，且原生无缝支持 HEVC 10-bit/4:2:2。
     - **方案 B（备选 · WebRTC Video Track）**：仓库现有 `webrtc-rs v0.13` 仅接入了 `RTCDataChannel`（SCTP），缺失成熟 HEVC（RFC 7798）RTP 打包器与生产级 GCC/FlexFEC interceptor，且需维护第二套 ICE/DTLS 握手与改动 `libs/hbb_common`；仅在未来愿引入 C++ `libwebrtc` 时再评估。
2. **释放编码器全部潜力**：
   - 一旦视频传输具备原生 Pacing 与包级 GCC，即可安全重新启用高动态码率曲线、`Balanced` 15–30 Mbps 突发余量及低延迟码控（必要时配合片内刷新 Intra-Refresh 消除巨型关键帧脉冲），**彻底打破「清晰度 ↔ 卡顿」互斥死结**。
3. **可选延伸（服务器阶段）**：
   - 若未来跨国直连仍受运营商 UDP QoS 限速影响，可在独立海外节点部署轻量 UDP 中继（或 TURN/自研 UDP 转发）配合 `E4` 视频通道，实现与 UU 远程同级别的跨境中继体验。

---

## 5. 反模式清单（明确“不要再做什么”）

基于 `S1–S5`、`C1–C7` 与 `025302011` 的实战教训，以下方向已证伪或 ROI 极低，**严禁继续消耗研发精力**：

1. ❌ **不要再在 KCP 之下堆用户态 `PacketPacer` 或盲调 KCP 窗口/RTO 参数**：KCP 字节流语义与视频帧突发传输存在本质冲突，外部节流只会诱发 KCP 自重传风暴（已被 `025302011` 实证）。
2. ❌ **不要指望纯 CPU 软编 `VP9 I444` 替代硬件管线作为高分屏默认主力**：在 4K/5K Retina 60–120fps 场景下 CPU 软编软解功耗与延迟无法与硬件媒体引擎抗衡；正确解法是 `E1`（`420f` + 10-bit/4:2:2 + 静态补清）+ `E2`（Metal CAS 锐化）。
3. ❌ **不要试图给杭州既有共享 ECS 强行加码跑大流量中继**：该宿主机承载 `YangLao` 与 `SunnyNest (CIT)` 生产流量且为 `3 Mbps` 固定带宽，扩容中继必须走全新独立海外按量节点（`E0b`）。
4. ❌ **不要在拿到 `E0a` 防劣化基线与 6 段耗时数据前，凭感觉重写已领先/已持平的子系统或盲调参数**：`L0–L5` 打洞引擎、Mac 快捷键透传、`C5` 触控板/光标、`C6`/`C7` 桌面工作流与虚拟屏已经成型，当前瓶颈 100% 集中在传输、编码与渲染三条主链。

---

## 6. 工程红线与分阶段验收门禁

任何 `Phase 1K`（`E0a`/`E0b`/`E1`–`E4`）子任务立项与实施必须继续严守 VibeRemote 既有红线与防劣化门禁：

1. **零敏感信息入库**：所有文档、源码、单测、脚本中严禁出现真实公网 IP、云实例 ID、主域名、密钥与凭据；
2. **阿里云双项目零侵入**：`E0b` 备选中继仅部署于独立新节点，严禁触碰杭州宿主机 `/opt/yanglao`、`/opt/cit`、`80/443/8443`、`172.28/172.30` 或执行无过滤 `docker prune`；
3. **底座最小侵入**：默认零改动 `libs/hbb_common` 子模块、零向 `src/flutter_ffi.rs` 新增 FRB 导出（禁跑 `flutter_rust_bridge_codegen`），跨层继续复用既有 `OptionMessage` / `update_quality_status` / `MethodChannel` / 独立 `extern "C"` 符号；
4. **逃生开关与向后兼容**：`E1`（`420f` / 10-bit / 4:2:2）、`E2`（原生 `CAMetalLayer`）、`E3`（异步流水线 / 120Hz）、`E4`（帧级视频通道）均必须保留独立配置开关与老版本对端无缝回退路径；
5. **防劣化跑分硬门禁（重中之重 · 数据一票否决）**：必须先完成 `E0a` 锁定 `v1.5.28+96` 基准分数；此后任何命中传输、编解码、采集、缩放、渲染或高频输入的改动，交付前必须运行 [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) 规定的对应层级跑分（`L1`/`L2`/`L3`）并附基线前后 Diff，触发任一防劣化硬门禁（流畅度 / 防重传风暴 / 代码画质 / 输入隔离）即一票否决，严禁无量化凭体感合入或私自放宽基线。
