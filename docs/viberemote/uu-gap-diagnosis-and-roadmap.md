# VibeRemote · 相对 UU 远程效果差距根因诊断与架构破局方案（Spec · V2.1）

> **文档状态**：`V2.2（基于 2026-12-21 v1.5.39+107 全栈源码、Flutter 3.44.9 二进制符号与 Apple M4 Pro 硬件实测验真 · 将 E2 拆分为可独立执行的 E2a 主线任务与 E2b-0 前置 PoC 门禁，详见 outline.md）`  
> **适用范围**：VibeRemote macOS 控制端、被控端与按需独立海外备选中继演进（Phase 1K：`E0a`、`E4 (VRV1)` 与瘦身版 `E1` 已交付；剩余仅保留经实测验证能带来真实优化的 `E2a` / `E3` 与可选 `E2b-0` / `E0b`）  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [**anti-regression-benchmark-spec.md（防劣化 SSOT）**](./anti-regression-benchmark-spec.md) · [**outline.md（E2 可执行任务大纲）**](./outline.md) · [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [low-latency-spec.md](./low-latency-spec.md) · [client-excellence-spec.md](./client-excellence-spec.md) · [backup-relay-guide.md](./infra/backup-relay-guide.md) · [step01-audit-and-network.md](./infra/step01-audit-and-network.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md)

---

## 1. 当前基线（`v1.5.29+97`）与已完成破局项

截至 `v1.5.29+97`，VibeRemote 已完成 `P1–P3`（NAT 打洞与热切）、`S1–S5`（低延迟与 VideoToolbox/Metal 零拷贝管线）、`C1–C7`（macOS 原生操控、工作流与虚拟扩展屏），以及原 Phase 1K 中**最基础的两项结构性工程**：

1. ✅ **`E0a`（防劣化跑分底座 + 6 段延迟观测）已交付**：`L1` 传输弱网仿真（`src/vibe_p2p/bench_l1_transport.rs`）、`L2` IDE 画质×编解码速度基准（`src/platform/bench_l2_codec.rs`）、`L3` Glass-to-Glass 6 段遥测与 60s 打卡器（`src/vibe_p2p/telemetry.rs` + `vibe-bench-60s.html`）、4 条硬门禁对比器及锁定基线 `docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 均已就绪。
2. ✅ **`E4`（`VRV1` 帧级 UDP 视频传输层）已交付（commit `ba4f78f93`）**：直连 P2P 视频流已脱离 KCP 有序字节流，切至独立 `VRV1` 通道（`src/vibe_p2p/video_channel.rs`：Depth-2 帧内交织 RS FEC、发端原生 `PacketPacer`、选择性 NACK + 整帧丢包 `PLI`、50–100 ms 轻量 GCC 及客户端 6 帧低延迟解码队列）。`L1` 对比基线 `exit 0` 全绿：浅队列尾丢 `61,680 → 0`、`Wire/Video` `5.08–8.62× → 1.05–1.31×`、`P1/P2 Max Freeze` 分别下降 **`89.1%` / `95.6%`**。

**第一性原理复盘结论**：`E4` 已经解开了传输层的 KCP 死结，但经过全栈源码核查与 Apple M4 Pro 实测发现，**当前与 UU 远程 macOS 的剩余体感差距真正集中在 4 个硬瓶颈上**（而非此前 V1.1 中包含的若干理论推测项——那些经实测无效或负优化的方案已在本版 §5 明确剔除）。

---

## 2. 剩余四大真实瓶颈与源码 / 实测证据链

### 瓶颈 ①（已于 `v1.5.32+100` 主体解除 + 瘦身版 `E1` 收尾）：`VRV1` 码率手刹与 `adjust_ratio` 误截断残留

- **源码实证与演进**：
  - `v1.5.32+100`（`commit 96d38d188`）已在 `src/server/video_qos.rs` 新增 `vrv1_max_ratio()`，将 `VRV1` 下的 `Quality::Balanced` 上限从 `0.67` 解锁至 `BR_BEST (1.5)`（`calc_bitrate` 在 `1.5` 下已完整触达用户滑块上限），同时将 `GCC_INITIAL_BITRATE_KBPS` 提至 `12 Mbps`、给干净链路 `1.20×` pacing 余量，并将 VideoToolbox `StaticRefresh` 提速至 `33 ms / 60 fps`；非 `VRV1`（KCP / Relay）严格保留 `0.67` / `4 Mbps` 保护曲线。
  - **2026-12-20 核查残留与边界校准**：
    1. `src/server/video_qos.rs::adjust_ratio` 仍误用 `target_ratio * MAX_BR_MULTIPLE`（`0.67`）作为 `clamp` 上限，导致 `VRV1 Balanced` 在高码率运行期间偶发收到控制通道 `reduction` 时被直接腰斩回 `0.67`（已在瘦身版 `E1` 修复）；
    2. `Balanced` 默认滑块上限为 `12 Mbps`（`VibeQualityPreset.balanced.defaultBitrateMbps = 12` / `APPLE_DEFAULT_MAX_BITRATE_KBPS = 12_000`），用户如需进一步上探至 `20–30 Mbps` 可手动拉高滑块（`L2` 基线 `5.4 → 30 Mbps` 的 `+13.0 dB` 跨度中，`5.4 → 12 Mbps` 大头红利已由 `v1.5.32+100` 兑现）；
    3. `src/platform/macos_vt_zerocopy.mm::apply_encoder_bitrate` 保留 `DataRateLimits = (avg_bps * 3) / 16`（`1.5×`）且不再放宽或重启 `EnableLowLatencyRateControl`：`baseline-v1.5.28+96.json` 实测 `30 Mbps` 下 `S2_SceneCut` 单帧峰值已达 `744 KB`（`burst_100ms_ratio = 2.639×`），继续放宽极易撞破 `L2 Gate 3` 并波及 KCP/Relay。

### 瓶颈 ②（基础设施物理硬顶 · 仅影响中继态）：单点 `3 Mbps` / `146 ms` TCP 中继 + 中继态强制 `1×` 降采

- **源码与实测证据**：
  - [step01-audit-and-network.md](./infra/step01-audit-and-network.md)：既有杭州共享 ECS 为固定 `3 Mbps`（与 `YangLao` / `SunnyNest (CIT)` 共享），微软公司网绕东京回杭州实测 RTT = `146–148 ms`，且仅跑单点 TCP `hbbr`。
  - `src/server/video_qos.rs`（`has_relay_user() || self.sustained_low_bitrate`，持续 `< 2.5 Mbps` > 5s）与 `libs/scrap/src/quartz/mod.rs`（`RETINA_AUTO_1X_CONSTRAINED_PHYSICAL_WIDTH_THRESHOLD = 2560`）：落入中继时，`Auto` 策略会将所有 `>= 2560px` 物理宽的 Mac 强制降至 `1×` 逻辑分辨率（像素量 `-75%`），且 `src/client.rs` 对主中继施加 `30 fps / 4 Mbps` 封顶。
- **体感后果**：一旦无法 P2P 直连而走杭州主中继，物理延迟与 `1×` 降采会同时叠加，纯客户端手段无法绕过物理带宽/路由上限。

### 瓶颈 ③（写代码发糊的双重真凶）：非整数缩放（`0.94×`）二次模糊 + `4:2:0` 水平色度减半天花板

- **源码实证**：
  - `flutter/lib/desktop/pages/remote_page.dart` + `flutter/lib/models/desktop_render_texture.dart`（`resolveVibeTextureFilterQuality`）：由于顶栏占 `38px` 及窗口/屏幕宽高比差异，默认 `adaptive` 模式下 `physicalScale` 常见 `0.88–0.96×`，触发 `FilterQuality.medium`（Mipmap）或 `FilterQuality.low`（双线性插值）。
  - `src/platform/macos_vt_zerocopy.mm`：硬件编码为 `4:2:0`（水平与垂直色度均 1/2 抽样）；而 `flutter/lib/common/vibe_quality.dart` 的 `Code Clarity (4:4:4)` 走 CPU 软编 `VP9 I444`，高分 Retina 屏下延迟与功耗难以作为日常默认主力。
- **M4 Pro 实测证据（`2560×1600` 暗色 IDE 1px 细字）**：
  - **非 1:1 缩放破坏力极大**：哪怕输入是 **100% 无损 RGB 原图**，经过 `0.94×` 双线性缩放后，1px 代码字的 `ROI RGB PSNR` 也会直接跌至 **`17.74 dB`**（连亮度笔画边缘一起糊掉）。
  - **4:2:0 水平色度天花板**：零压缩理论实测显示，1px 垂直红/蓝语法高亮笔画在 `4:2:0` 下 `ROI RGB` 上限被锁死在 **`15.65 dB`**；即便升级到 `4:2:2`（仅垂直色度翻倍、水平仍 1/2），1px 垂直笔画上限依然是 **`15.65 dB`**——**唯有 `4:4:4`（`55.91 dB`）能彻底根治彩色细字色边**。

### 瓶颈 ④（本地显示延迟、色彩与帧抖动）：`32BGRA` 解码强转 + `FlutterTexture` 合成与丢 P3 附件 + 被控端发送停等

- **源码与 M4 Pro 实测证据**：
  1. **解码强转 `32BGRA` 白耗 `63%` 解码时间**：`src/platform/macos_vt_zerocopy.mm:240` 请求 `MacVtDecoder` 输出 `kCVPixelFormatType_32BGRA`。M4 Pro 实测 `2560×1600` HEVC 解码：`32BGRA` 输出 `p50 = 2.64 ms / p95 = 3.55 ms`，直出原生 `420v`（NV12）仅 **`p50 = 0.97 ms / p95 = 1.88 ms`**（直省 **`~1.7 ms` / `-63%`** 解码耗时）。
  2. **`FlutterTexture` 多出 `~0.5–1 帧` 合成排队且丢失 Display P3 色彩**：M4 Pro 实测证实 `MacVtDecoder` 输出的 `CVPixelBuffer` 实际完整带有 `P3_D65 / IEC_sRGB / ITU_R_709_2` 附件，但经 `MainFlutterWindow.swift::VibeZeroCopyTexture`（`FlutterTexture`）进入 Flutter Engine 后，一方面需额外等待 Flutter UI/Raster 线程对齐下一个 VSync（实增约 **`0.5–1 帧`，即 `~8–17 ms @ 60Hz` / `~4–8 ms @ 120Hz`**，并非无条件 33 ms），另一方面 Flutter 纹理采样忽略 `CVBuffer` 的 Display P3 附件、按未标记 sRGB 合成，造成暗色界面微妙色偏/发灰，且无法在缩小视口插入高质量缩放 Shader。
  3. **被控端发送串行停等**：`src/server/video_service.rs:1109` 主循环在每帧编码送出后，仍 `while` 阻塞等待 `frame_controller.try_wait_next` 直到 `connection.rs` 消费完成，再 `std::thread::sleep(spf - elapsed)`。在 `VRV1` 已自带发端有界异步队列的前提下，采集与发送串行停等会放大单帧波动造成的帧间隔抖动。
  4. **高刷边界（实测校准）**：`src/server/video_qos.rs:53` 本身已支持 `MAX_FPS = 120`（`FPS=30`/`INIT_FPS=30` 仅为启动初值），当前 `60 fps` 限制位于 `flutter/lib/common/vibe_quality.dart` 与 `src/platform/macos_sck.mm:277`。M4 Pro 实测证实：**`2560×1600` HEVC 必须改限深异步才能稳跑 `120 fps`**（同步 `CompleteFrames` 丢预算 54/55 帧；异步 `119.7/120 fps, missed=0, lat p50=7.99 ms`），但 **`3840×2160`（4K）与 `5120×2880`（5K）即使在 M4 Pro 异步下也无法稳跑 120 fps**（4K 延迟飙至 `60–82 ms`，5K 仅跑 `60.5 fps` 且延迟暴涨至 `143 ms`）。

---

## 3. 与 UU 远程 macOS 的真实代差全景矩阵（`v1.5.29+97`）

| 维度 | VibeRemote（`v1.5.29+97` 现状） | UU 远程 macOS | 差距归因 | 建议动作 |
|---|---|---|---|---|
| **Mac 快捷键 / 隐私防窥 / 开发工具 / 纯净 UI** | `Cmd+Tab/Space/~` + `Ctrl+方向键` + `CapsLock` + 隐私屏联动静音 + 端口转发/终端 + 无广告 `VibeGlass` | 不支持 `Ctrl+方向键`、无端口转发/终端 | 🏆 **VibeRemote 领先** | 保持优势，不返工 |
| **NAT 打洞（`L0–L5`）、无人值守与虚拟屏（`C6`+`C7`）** | Fake-IP 绕过 + 生日攻击 + 3-Way 热切 + `LaunchDaemon` + `CGVirtualDisplay` | 商业打洞 + 后台守护 + 虚拟屏 | 🟢 **已持平** | 保持优势，不重写 |
| **P2P 帧级抗抖动与输入隔离（`E4` + `S3`）** | `VRV1` 帧级 UDP + Depth-2 RS FEC + 发端 Pacer + 50–100 ms GCC + `VRI1` 独立输入（`L1` 尾丢归零） | 帧级 UDP/RTP + NACK + FEC + GCC | 🟢 **架构已追平** | 双 Mac 实网 `L3` 打卡验证并微调 |
| **中继带宽与跨境路由** | 杭州共享 ECS `3 Mbps` / `146 ms` / TCP | 多区 BGP 边缘 POP / 高带宽 / UDP | 🔴 **物理硬伤（中继态最大差距）** | **`E0b` 有条件时配独立海外按量备选中继（不阻塞其余阶段）** |
| **写代码文字清晰度（动态码率 + 全屏 1:1 缩放 + 静态真彩）** | `v1.5.32+100` + 瘦身版 `E1` 已解锁 `VRV1 Balanced` 码率与全屏隐藏顶栏真 `1:1`；剩 4:2:0 彩字水平色边与窗口异分辨率缩放 | 充裕动态码率 + 1:1/锐化 + 真彩 4:4:4 | 🟠 **中度差距（主剩 4:2:0 彩字）** | **`E2`（原生 Metal + 轻度缩放锐化）+ `E2b`（静止真 4:4:4 覆盖层）** |
| **本地渲染延迟、Display P3 原彩与异分辨率缩放** | `32BGRA` 强转（`+1.7 ms`）+ `FlutterTexture` 合成（`+8–17 ms @ 60Hz`）且丢 P3 附件 | 原生 `CAMetalLayer` 直出 + 原彩 + 锐化 | 🟠 **中高差距** | **`E2` 原生 `CAMetalLayer` 直出（NV12 直入 + P3 + 轻度 Bicubic/CAS）** |
| **被控端发送帧抖动 & 高刷跟手度** | `video_service` 发送停等 + `60 fps` 上限 | 采集/发送解耦 + `120 fps`（适配分辨率） | 🟡 **中等差距（仅高刷屏直连可感知）** | **`E3` 采集/发送解耦 + 受控 `120 fps`（仅限 `<= 2560×1600` HEVC 直连）** |

---

## 4. 经实测保留的真优化演进路线（Phase 1K 剩余项 · 按 ROI 排序）

> **前置状态**：`E0a`（防劣化跑分与 6 段观测）与 `E4`（`VRV1` 帧级 UDP 视频通道）均已交付；以下仅保留经过源码与 M4 Pro 实测验证、具备明确可感知收益的项目，且全部保持独立可验证与一键回退。

### `E1`（瘦身实证版 · `[x]` 已交付）· `VRV1` 码率收尾 + 全屏隐藏/顶边悬停 `38px` 顶栏实现真 `1:1` 物理像素

> **核心目标（实证校准）**：`v1.5.32+100`（`96d38d188`）已主体解除 `VRV1 Balanced` `0.67` 手刹；本项聚焦两处经源码实证的高 ROI 真缺陷，并明确放弃高危的 `DataRateLimits` 放宽与覆盖面过窄的窗口强制吸附。

1. **修复 `VRV1 Balanced` 在 `adjust_ratio` 中的上限误截断 Bug（`src/server/video_qos.rs`）**：
   - 当 `active_vrv1_target_bitrate_kbps().is_some()` 时，`adjust_ratio` 的 `max` 上限改用 `self.vrv1_max_ratio()`（替代原先硬编码的 `target_ratio * MAX_BR_MULTIPLE = 0.67`），确保 `VRV1 Balanced` 在高码率运行期间收到控制通道偶发 `reduction` 时按比例温和步降，不再被一刀截断回 `0.67`；非 `VRV1`（KCP / Relay）路径 100% 保持原状。
   - **明确不做**：不放宽 `macos_vt_zerocopy.mm` 中 `DataRateLimits (1.5×)` 也不重启 `EnableLowLatencyRateControl`（`30 Mbps` 下 `S2_SceneCut` 单帧已达 `744 KB`，放宽极易击穿 `L2 Gate 3` 并波及 KCP/Relay）。
2. **macOS 全屏自动隐藏 / 顶边悬停浮出 `38px` `VibeDisplayTabBar`（零 `BackdropFilter` + 逃生开关）**：
   - 在 `vibe_display_utils.dart`、`state_model.dart`、`model.dart` 与 `remote_page.dart` 中将全屏状态接入 `shouldShowVibeDisplayTabBar` / `resolveVibeExtraTopInset` 单一真相源：全屏下默认将 `38px` 多屏顶栏移出 `Column`（`extraTopInset = 0.0`，鼠标坐标映射零漂移），改为顶边 `8px` 悬停浮出的零 `BackdropFilter` 覆层（离开 `320ms` 自动收起，`inputEscaped` / 诊断卡打开时自动保持可见）；
   - 配合既有「匹配本机 HiDPI 分辨率」，同屏或已匹配分辨率的 macOS 全屏会话（如 14" MBP `1512×982` 逻辑 / `3024×1964` 物理）直接从原先 `0.961× (FilterQuality.medium)` 跃升至精确 **`1.000× (FilterQuality.none)`**；
   - 悬浮球控制中心「窗口」分组提供持久化逃生开关 `vibe-fullscreen-auto-hide-top-bar`（默认开启，关闭立即恢复全屏占位 `38px` 顶栏）。
   - **明确边界**：同尺寸 Mac 在窗口模式下因系统菜单栏 + `28px` 窗口栏 + `38px` 顶栏物理装不下无滚动 `1:1`（仅外接大屏控小屏可用既有 `Original` 模式查看），异分辨率小屏控大屏缩放继续交由 `E2` 原生 Metal Shader 改善。

---

### `E2` · 客户端原生 `CAMetalLayer` 直出画布（`E2a` 主线）+ 独立前置 PoC（`E2b-0`）（详见可执行大纲 [outline.md](./outline.md)）

> **核心目标（2026-12-21 源码与 Flutter 3.44.9 二进制符号核查校准）**：实锤确认 `FlutterMacOS.framework` 的 `FlutterExternalTexture` 未链接 `CVBuffer` 色彩附件与 `kCGColorSpaceDisplayP3`，且 `MacVtDecoder` 强转 `32BGRA` 与 `FlutterTexture` VSync 排队真实存在。为避免复杂度失控，将 `E2` 拆分为 **高 ROI 主线 `E2a`（`E2a-1` → `E2a-4`）** 与 **独立前置 PoC `E2b-0`（不阻塞 `E2a` 与 `E3`）**。

1. **`E2a` · 双层原生视图架构与 NV12 → Display P3 Metal 渲染主线（拆分为 `E2a-1`–`E2a-4`）**：
   - **子窗兼容与范围护栏**：远控窗口由 `desktop_multi_window` 创建，需在子窗回调中按需将原生 `VibeMetalCanvasHostView`（`CAMetalLayer`）插入 `FlutterView` 下层并按状态挖透三层背景（`ConnectionTabPage`、`tabbar_widget`、`RemotePage`）；仅在「单屏 + `MacVtDecoder` 零拷贝 + 当前激活 Tab + 逃生开关开启」时启用，遇到 `kAllDisplayValue` 多屏合并、VP9/AV1 软解、等待首帧或关闭逃生开关时自动无缝回退 `FlutterTexture`（注意原生底层不被 Flutter `BackdropFilter` 模糊，展开态控制卡片保持零每帧模糊半透明底色）。
   - **双输出格式兼容 `L2` 基线**：`MacVtDecoder` 支持 `32BGRA`（默认，保障 `FlutterTexture` 回退与 `L2` 锁定基线零回归）与 `420v` NV12（原生 Metal 激活时启用，实省 `~1.7 ms` 解码耗时），复用既有 `handleId` 零拷贝 C ABI（零新增 FRB）。
   - **原生 Display P3 + 缩放与轻度锐化**：显式设置 `CAMetalLayer.colorspace = Display P3`，`CVMetalTextureCache` 零拷贝绑定 Y/UV 双平面（同时防御性兼容 `32BGRA` 过渡帧），跳过 Flutter Raster 排队平均实省约半帧（60Hz `~8 ms`、120Hz `~4 ms`）；`1:1` 物理像素点采样直出，非 `1:1` 缩小视口提供 Catmull-Rom Bicubic + 可调低强度 CAS（`0%–50%`，默认 `0%`）。
2. **`E2b-0` · 独立前置 PoC（静止真 `4:4:4` 静态覆盖层 · Go/No-Go 门禁，不与 `E2a` 捆绑）**：
   - 物理结论属实（唯有 `4:4:4` 能将 1px 红蓝垂直笔画色度从 `15.65 dB` 拉升至 `55+ dB`），但当前零拷贝 `SCStream` 固定采集 `420v`（流内无 `4:4:4` 像素），且涉及 `macOS 14.0+` `SCScreenshotManager` API 门槛（项目部署目标为 `12.3`）、Lossless WebP/PNG/Zstd 体积与 CPU 耗时、协议新增及动静切换色彩跳闪风险。
   - **先跑 `E2b-0` 单机实证探针**：仅当抓帧 `p95 <= 15 ms` 且不干扰 60fps `SCStream`、压缩 `<= 25 ms` 且体积 `<= 250 KB`（局部 `<= 120 KB`）、解码 `<= 5 ms`、动静切换无肉眼跳闪 4 项全达标时，再另立 `E2b-1` 协议与客户端覆盖层开发。

---

### `E3` · 被控端采集/发送解耦 + 受控 `120 fps` ProMotion（**中 ROI · 消除帧抖动与高刷跟手**）

> **核心目标**：先解决 60 fps 下真实存在的发送停等抖动，再在硬件与带宽物理允许的清晰边界内开放 `120 fps`。

1. **优先项：解耦 `video_service` 采集编码与 `connection.rs` 网络发送停等**：
   - 将 `src/server/video_service.rs:1109` 中阻塞等待 `frame_controller.try_wait_next` 的串行停等改为有界最新帧投递（`VRV1` 本身已有单屏新帧抢占与有界发端队列），消除网络发送抖动反噬采集节拍的问题。
   - **克制边界（实测依据）**：在 `60 fps` 下，保持同步 `CompleteFrames` 与异步编码的单帧耗时完全一致（M4 Pro 实测 `11.85 ms vs 11.84 ms`）；**仅在启用 `120 fps` 时切入严格限制 `in-flight = 1` 的异步编码回调**，严禁无背压异步投喂（实测无背压会导致 VideoToolbox 内部堆积 4–8 帧，延迟暴涨至 `42–72 ms`）。
2. **受控条件开放 `120 fps` ProMotion 档位（依赖 `E2` 原生 Metal 直出）**：
   - 在 `vibe_quality.dart` 与 `macos_sck.mm`（`minimumFrameInterval = 1/120`）增加 `120 fps` 选项，但**硬性限定生效条件**：
     - **硬件分辨率门控**：仅在捕获物理分辨率 `<= 2560×1600` 且编码器为 **HEVC** 时启用（M4 Pro 实测 `2560×1600` HEVC 异步可稳跑 `119.7/120 fps, lat p50=7.99 ms`；而 4K 延迟飙升至 `60–82 ms`、5K 仅能跑 `60.5 fps` 且延迟暴涨至 `143 ms`，超过分辨率上限必须自动封顶 `60 fps`）；
     - **网络门控**：仅在 LAN 或高带宽低延迟 `VRV1` 直连（如估测带宽 `>= 20 Mbps` 且 RTT `< 25 ms`）激活，跨网低带宽或中继自动降回 `60/30 fps`，避免 120 fps 把每帧码率砍半反而变糊。

---

### `E0b` · 独立海外高带宽按量备选中继（按需可选 · 不阻塞 `E1–E3`）

- 严格按 [backup-relay-guide.md](./infra/backup-relay-guide.md) 在全新独立的东京（`ap-northeast-1`，微软公司网实测 `57 ms`）或香港（`cn-hongkong`）轻量实例部署无状态 `hbbr`（按流量计费、峰值 `50–200 Mbps`、仅放行 `21117/tcp`、复用主 `hbbs` 公钥 `-k <PUBKEY>`）。
- 双端配置 `vibe-backup-relay-server` 即可激活既有 `P3` + `S4` 备选中继选路，**解除中继态 `3 Mbps` / `146 ms` 与强制 `1×` 降采硬锁**。
- **⛔ 红线重申**：绝不触碰现有杭州共享 ECS 及同机 `YangLao` / `SunnyNest (CIT)` 任何资源。

---

## 5. 已证伪 / 剔除项与反模式清单（明确“不要再做什么”）

以下方向已通过源码审计、线上故障复盘（`025302011`）或 **Apple M4 Pro 实测证伪**，**严禁继续立项或消耗研发精力**：

1. ❌ **剔除“启用 HEVC `Main10` / `Main42210` 治写代码发糊”**（原 V1.1 `E1.2`）：
   - **物理方向错误**：`4:2:0 → 4:2:2` 翻倍的是**垂直**色度分辨率而非水平，英文代码最密集的 1px 垂直笔画（`l`/`i`/`|`/`m`/`n`）理论色度上限依然是 `15.65 dB`（零改善）；
   - **低中码率实测负优化**：M4 Pro 实测 `2560×1600 @ 5.4 Mbps` 下，开启 `Main10` / `Main42210` 反而把 `Y-PSNR` 拉低 `0.7–1.0 dB`、`DarkGrad` 拉低 `7.1 dB`；
   - **采集链路无零拷贝 4:2:2**：`SCStream.h` 不支持输出 `x422`/`xf22`，喂 `xf44` 导致 M4 Pro 编码耗时翻倍至 `20.5 ms`（直接击穿 60 fps 预算与 `L2` 门禁）；且仅限 Pro/Max/Ultra 芯片。未来仅在 `25+ Mbps` 高码率链路稳定后才可作为极低优先级的实验选项重评。
2. ❌ **剔除“单独切换 `420v → 420f` Full Range 作为文字锐度优化”**（原 V1.1 `E1.1`）：
   - M4 Pro 实测 `420f` 对代码 `ROI RGB` 仅 `+0.14 dB`（25M 下 `0 dB`），对文字锐度肉眼几乎无感，反而令 IDR 关键帧体积增大 `+10–20%`。仅在实施 `E2` 原生 Metal Shader 时按需顺手统一色彩范围即可，不单独立项。
3. ❌ **剔除“在 4:2:0 HEVC 链路内强发大体积高码率静态关键帧”**（原 V1.1 `E1.3` 错误路线）：
   - 实测单帧体积高达 `~471 KB`（制造网络脉冲风险），且依然跨不过 `4:2:0` 水平色度天花板。静态补清必须走 `E2b`（真 `4:4:4` 静态覆盖层）。
4. ❌ **剔除“在 `60 fps` 下靠移除 `CompleteFrames` 降低单帧编码延迟”及“在 4K/5K 物理屏开放 `120 fps`”**（原 V1.1 `E3` 夸大部分）：
   - M4 Pro 实测 `60 fps` 下 Sync 与 Async 单帧延迟完全相同（`11.85 ms vs 11.84 ms`）；无背压异步提交反而会让 VideoToolbox 内部积压导致延迟飙至 `42–72 ms`；4K/5K 120fps 会击穿硬件编码实时极限（5K 仅 `60.5 fps`、延迟 `143 ms`）。
5. ❌ **不要再在 KCP 之下堆用户态 `PacketPacer` 或盲调 KCP 参数**：已被 `025302011` 实证诱发 RTO 自重传风暴；P2P 视频传输已由 `E4` (`VRV1`) 彻底取代 KCP。
6. ❌ **不要指望纯 CPU 软编 `VP9 I444` 作为高分 Retina 屏默认主力**：高分动态滚屏 CPU 功耗与延迟无法与硬件媒体引擎抗衡；正确组合是 `E1`（高动态硬件码率 + 1:1 对齐）+ `E2`（原生 Metal）+ `E2b`（静止 `4:4:4` 覆盖）。
7. ❌ **不要给杭州既有共享 ECS 强行加码跑大流量中继**：同机承载 `YangLao` 与 `SunnyNest (CIT)` 且为 `3 Mbps` 固定带宽，扩容中继必须走独立新节点（`E0b`）。

---

## 6. 工程红线与分阶段验收门禁

任何剩余 `Phase 1K`（`E1` / `E2` / `E3` / `E0b`）子任务立项与实施必须严守 VibeRemote 既有红线与防劣化门禁：

1. **零敏感信息入库**：所有文档、源码、单测、脚本中严禁出现真实公网 IP、云实例 ID、主域名、密钥与凭据；
2. **阿里云双项目零侵入**：`E0b` 备选中继仅部署于独立新节点，严禁触碰杭州宿主机 `/opt/yanglao`、`/opt/cit`、`80/443/8443`、`172.28/172.30` 或执行无过滤 `docker prune`；
3. **底座最小侵入**：默认零改动 `libs/hbb_common` 子模块、零向 `src/flutter_ffi.rs` 新增 FRB 导出（禁跑 `flutter_rust_bridge_codegen`），跨层继续复用既有 `OptionMessage` / `update_quality_status` / `MethodChannel` / 独立 `extern "C"` 符号；
4. **逃生开关与向后兼容**：`E1`（`VRV1` 码率曲线 / 1:1 对齐）、`E2`（原生 `CAMetalLayer` / CAS / `E2b` 静止 4:4:4）、`E3`（采集发送解耦 / 120Hz）均必须保留独立配置开关与老版本对端无缝回退路径；
5. **防劣化跑分硬门禁（数据一票否决）**：任何命中传输、编解码、采集、缩放、渲染或高频输入的改动，交付前必须按 [anti-regression-benchmark-spec.md](./anti-regression-benchmark-spec.md) §5 运行 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json`（及适用时的 `L3` 对比）并附 Markdown Diff——仅 `exit 0` 可放行，`exit 1` 硬阻断，`exit 2`（`HEVC_REALTIME_TIER_SHIFT`）须热态平稳后重跑同档对比、严禁当 PASS，未经用户明确批准严禁覆盖锁定基线或放宽阈值。
