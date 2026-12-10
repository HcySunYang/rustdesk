# VibeRemote · 端到端低延迟与流畅度专项优化规格书（Production Spec · V1.0）

> **文档状态**：`V1.0（基于 2026-12-10 Phase P1–P3 完成后的跨国真机实测与 UU 远程现场对照诊断制定）`  
> **适用范围**：VibeRemote macOS（Phase 1I 优先落地）及后续 iOS / iPadOS（共享 Rust 核心传输与编解码优化）  
> **执行大纲**：[low-latency-outline.md](./low-latency-outline.md)（Agent 逐项领取实施指南：`S1` → `S5`）  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [step01-audit-and-network.md](./infra/step01-audit-and-network.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 1. 背景、实测证据与第一性原理目标

### 1.1 `2026-12-10` 跨国晚高峰真机实测对照（VibeRemote P2P `L5` vs UU 远程）

在 Phase P1–P3（全场景 P2P 打洞引擎 + Stage 2 后台无感热切 + 链路诊断与 QoS 监控）全部上线并验证通过后，我们在真实跨国办公场景（**微软中国企业网 Mac（随机对称 NAT `EDM_RAND` + 东京骨干出口）↔ 国内家庭宽带 5K Retina Mac（`5120×2880`，`scale=2.0`，UDP Cone `EIM`）**，北京时间晚高峰 `17:40`）进行了 VibeRemote 与 UU 远程的同机对照测试，得到以下 **4 项确凿的量化实证**（全部经本机网络观测与源码逐行核实，已脱敏）：

1. **P2P 打洞已成功破冰，但公网跨境物理链路存在晚高峰底噪**：
   - VibeRemote Stage 2 成功触发 `L5` 生日攻击并在 `2697 ms` 完成打洞 + Make-Before-Break 热切，将 RTT 从杭州中继的 `876 ms` 降至 **`P2P/UDP` `160–165 ms`**；
   - 但微软东京出口直连国内家宽公网对等点在晚高峰实测存在 **`3.1%–5.2%` UDP 丢包**（同时本机 IPv6 归属微软新加坡段，到国内延迟 `~279 ms`，不具备直连优势，双方软件均未走 IPv6）；
   - 同机运行的 UU 远程对有线口（`en0`）与 Wi-Fi 口（`en1`）分别显式绑定独立 Socket（绕过虚拟代理接口），直连其日本东京边界节点实测 **`86–88 ms`、`0.0%` 丢包**，在 `en0` UDP 上稳定跑出 **`~8.7 Mbps`** 下行流畅画面。
2. **单流可靠有序 KCP（无 FEC）将 `3–5%` 丢包放大为 `350–500 ms+` 操作粘滞感**：
   - VibeRemote `L5` 数据面运行在单条可靠有序字节流 `KcpStream`（`ikcp.stream = 1`，`nodelay=1, interval=10, resend=2, nc=1, mtu=1200, wnd=1024`），**视频帧、鼠标/键盘输入、音频与 `TestDelay` 心跳全部复用在同一有序流中，且无任何 FEC（前向纠错）**；
   - 在 `3.1%–5.2%` 丢包率下，5K 视频帧拆分为数十个 1200B 分片，几乎每隔 `20–50 ms` 即触发至少一次丢包；单包重传至少阻塞 **1×RTT（`~165 ms`）**，尾包或 ACK 丢失可达 `200–330 ms+`，期间后续全部已到达视频帧与鼠标/键盘事件发生**队头阻塞（HoL Blocking）**。
3. **macOS 默认关闭纹理渲染（`use_texture_render = false`），5K 画面每帧触发 59 MB CPU 软拷贝与掉帧**：
   - 运行日志证实单屏会话 `use texture render: false`：根因在于 `src/ui_interface.rs::use_texture_render()` 对 macOS 要求显式 `== "Y"`（与 Linux 默认开启 `!= "N"` 相反），且精简后的 macOS 设置页未暴露该开关；
   - 被控端为 5K Retina 屏（`5120×2880`，单帧 BGRA 达 **`58.98 MB`**）。在软渲染路径下，每帧经历 `VideoToolbox ram decoder → CPU NV12→BGRA（耗掉 frm 12ms）→ FFI 拷出 59 MB Uint8List → Dart await decodeImageFromPixels() 异步软解上传 GPU`，且上传未完成期间 `on_rgba_soft_render` 直接丢弃所有后续解码帧（额外引入 `15–40 ms+` 未计入 `frm` 的渲染延迟与掉帧）；
   - 而 `texture_rgba_renderer` 原生插件早已随 macOS 构建完整打包，多屏会话也已在强制使用。
4. **被控端 5K 物理像素全帧 CPU 拷贝推高编码耗时与单帧分片数**：
   - 已核实 `hwcodec` 对 `hevc_videotoolbox` 已正确启用 `max_b_frames = 0`、`realtime = 1`、`prio_speed = 1`（**不存在 B 帧重排延迟**）；
   - 真正瓶颈在于 `ENABLE_RETINA = true` 默认按 `5120×2880` 物理像素采集（像素量是 2K 逻辑分辨率的 **4 倍**、1080p 的 **7.1 倍**），每帧在 CPU 执行 `59 MB` `would_block_if_equal`（全帧 `memcmp+memcpy`）+ `59 MB` BGRA→NV12 转换，同时单帧 UDP 分片数成倍膨胀，将 `4%` 链路丢包下的“单帧受丢包影响概率”从 ~33% 推高至 **~80%**。

### 1.2 第一性原理优化目标（Latency & Fluidity SLO）

> **核心信条**：延迟与流畅度是由**物理网络底座、传输抗丢包协议、采集编码像素量、客户端上屏管线**四段串行叠加决定的。不靠“单一银弹”，按投入产出比逐层砍掉每一段可消除的非必要延迟——做到**本地管线趋近零卡顿、弱网丢包 0 RTT 抗抖、跨境路径择优不教条**。

| 优化阶段 | 核心瓶颈 | 目标指标（SLO） | 预期体感收益 |
|---|---|---|---|
| **`S1` · macOS 硬件纹理直渲** | 客户端 59 MB 软渲染阻塞与丢帧 | 单屏默认走 `TextureRgbaRenderer`；消除 `decodeImageFromPixels` 排队；端到端上屏延迟降低 **`15–40 ms+`**，高刷新滚屏不掉帧 | 立竿见影，零服务器成本 |
| **`S2` · 高分屏智能采集缩放与低拷贝** | 5K 物理像素 4× 冗余拷贝与分片膨胀 | 「均衡流畅/极速省流」下 >4K Retina 默认走 SCK 硬件 1x 逻辑缩放（`2560×1440`，像素与字节 **-75%**）；「代码清晰」保留原生 Retina 可选；鼠标/多屏坐标 **0 偏移** | 编码/解码耗时与丢包敏感度同步骤降 |
| **`S3` · KCP 自适应 FEC + 输入高优通道** | 单流 KCP 在 3–5% 丢包下持续 HoL 阻塞 | 3–5% 随机丢包下 **≥ 90% 丢包 0 RTT 当场 FEC 恢复**（洁净网 0% 冗余开销）；鼠标/键盘输入与 `TestDelay` **彻底脱离视频流队头阻塞** | 跨境 165ms + 丢包下跟手度质变 |
| **`S4` · 质量感知智能选路与多网卡卫生** | 劣质公网 P2P vs 优质海外中继失衡 | 基于「RTT + FEC 后残余丢包」综合打分与防抖滞回，绝不负优化切入高丢包 P2P；支持备选中继实时延迟对比与物理网卡优先探测 | 跨国晚高峰稳定对齐专线中继体验 |
| **`S5` · macOS 零拷贝硬件管线（门控进阶）** | RAM 往返拷贝与软件色彩转换 | `IOSurface → VTCompressionSession` & `VTDecompressionSession CVPixelBuffer → FlutterTexture Metal` 零拷贝，客户端解码+上屏 **`< 5 ms`** | 追平原生 Metal 串流上限 |

### 1.3 工程硬红线与明确非目标（Non-Goals）

- **六大不可突破红线**：
  1. **零改动 `libs/hbb_common` 子模块**：所有 FEC、输入快速通道、QoS 与选路均在主仓 `src/vibe_p2p/` 与 `src/kcp_stream.rs` 完成，不修改子模块。
  2. **零新增 FRB 导出**：严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层配置与遥测一律复用既有 `OptionMessage` / `LocalConfig` / `Config` / `update_quality_status` / `main_get_common` / `main_set_common`。
  3. **阿里云三项目零侵入硬隔离**：`S1`–`S3`、`S5` **0 `deploy/` 改动**；`S4` 亦**严禁触碰**既有杭州 ECS 上的 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`），不新增容器或宿主机端口。
  4. **公开 Fork 零敏感信息入库**：任何代码、测试、文档严禁出现真实公网 IP、真实主域后缀、设备 ID、Token、密码或私钥。
  5. **向后兼容与安全不变量**：
     - 所有新增网络协议能力（`kcp_fec_v1`、`input_fastpath_v1`）均经 `/api/vr/signal` `capabilities` 双向协商，对旧版客户端 **100% 自动降级无感互通**；
     - **严禁发送明文输入事件或明文控制包**：独立输入通道必须绑定已完成 `secure_connection` 双向公钥验签后的会话密钥并带防重放单调序列号；
     - 非 macOS 平台路径与 `feature off` 旧路径保持 100% 不回归。
  6. **Apple-only & KISS 反膨胀**：严禁引入 Windows/Linux/Android 冗余适配、游戏 144Hz/手柄/摇杆逻辑，或把未验证的复杂算法塞进首版。
- **明确非目标（Non-Goals）**：
  - ❌ 不替换 RustDesk 底层整个视频传输协议栈（不重写一套 WebRTC RTP/SRTP 媒体引擎）；
  - ❌ 不在开源 `hbbs`/`hbbr` 二进制上做侵入式魔改；
  - ❌ 不强行在被控端修改 macOS 系统物理显示分辨率来换取采集降采样（`S2` 是 ScreenCaptureKit 采集输出缩放，**绝不**改变物理显示器模式或污染 `CHANGED_RESOLUTIONS` 恢复表）；
  - ❌ `S5` 零拷贝硬件管线严格受实测数据门控——若完成 `S1–S4` 后本机端到端帧耗时已满足 `< 8 ms` 且体感已对齐 UU 远程，则暂缓或裁剪 `S5`，严禁为炫技过度工程。

---

## 2. 分层架构设计（`S1` → `S5`）

### 2.1 `S1` · macOS 硬件纹理渲染默认启用与渲染管线加固

1. **默认策略切换与逃生开关**：
   - 将 macOS 侧 `use_texture_render()` 默认语义对齐 Linux：当 `LocalConfig` 中 `keys::OPTION_TEXTURE_RENDER` 未显式设为 `"N"` 时返回 `true`（即默认启用 `TextureRgbaRenderer` 原生 `CVPixelBuffer` 纹理路径；若极少数旧 GPU 或驱动出现花屏，显式配置 `"N"` 可 100% 退回原有软渲染路径）；
   - 不依赖构建期环境变量硬写 `OVERWRITE_*`，保证开发构建与正式公证包行为一致且用户可覆写。
2. **单屏 / 多屏 / 独立窗 / HiDPI 切换生命周期加固**：
   - 核查 `src/flutter.rs::VideoRenderer`（`on_rgba` / `set_size` / `register_pixelbuffer_texture`）与 `flutter/lib/models/desktop_render_texture.dart` 在以下 5 个高频边界的竞态：
     1. 首次建连异步 `PeerInfo` 到达晚于首帧视频（`info.size == (0, 0)` 放行与同步）；
     2. 远端切屏、切 HiDPI 分辨率或 `S2` 切换采集缩放比时，`VideoRenderer.set_size` 与新尺寸视频帧到达的先后竞态（防止 `width/height mismatch` 永久丢帧导致黑屏）；
     3. 多屏标签拖出独立窗（`openMonitorSession`）与关窗销毁纹理指针的时序（防止野指针或纹理泄漏）；
     4. Stage 2 Make-Before-Break 热切触发 `refresh_video_display` 后的无闪烁衔接；
     5. 小窗置顶（PiP）缩小时的 `FilterQuality` 清晰度表现。
3. **诚实的端到端帧耗时观测**：
   - 当前 HUD 的 `frm` 仅度量 Rust 端解码 + 色彩转换耗时（`src/client.rs` `decode_time_us`），不包含纹理提交耗时；在纹理渲染启用后同步将 `on_rgba` 纹理写入耗时纳入统计（或确认其在 `video_callback` 同步路径内被真实覆盖），避免误报虚假低延迟。

### 2.2 `S2` · 5K/6K 高分屏智能采集缩放与被控端低拷贝优化

1. **核心数学与坐标不变量（P0 正确性基线）**：
   - macOS 输入注入（`enigo::mouse_move_to`）工作在 **逻辑点坐标空间**（如 5K Retina 屏为 `2560 × 1440`）；
   - Flutter 客户端基于 `DisplayInfo` 的 `(x, y, width, height, scale)` 将视频画面像素坐标换算回逻辑点坐标：
     $$\text{logical\_width} = \frac{\text{DisplayInfo.width}}{\text{DisplayInfo.scale}}, \quad \text{logical\_height} = \frac{\text{DisplayInfo.height}}{\text{DisplayInfo.scale}}$$
   - **不变量**：无论采集缩放因子取 `1.0`（逻辑 `2560×1440`）还是 `2.0`（原生 Retina `5120×2880`），必须**原子保持 `width / scale == logical_width` 与 `height / scale == logical_height`、且 `origin (x, y)` 保持逻辑坐标不变**，从而保证单屏/多屏鼠标点击、拖拽、选字、光标形状与 `VibeDisplayTabBar` 100% 像素级精准，且**绝不触碰** `CGConfigureDisplayMode` 或 `CHANGED_RESOLUTIONS`。
2. **ScreenCaptureKit 硬件缩放与档位联动**：
   - `src/platform/macos_sck.mm::MacSckCapturerCreate` 已原生设置 `config.width`、`config.height` 与 `config.scalesToFit = YES`，WindowServer/GPU 直接完成高质量硬件缩放；
   - 定义 macOS 采集清晰度档位策略（通过既有配置通道与控制端预设协同，默认零额外用户心智负担）：
     - **`auto`（默认）**：
       - 当被控端显示器物理宽度 `> 3840`（如 5K/6K Retina）且会话处于 **「均衡流畅 (Balanced)」或「极速省流 (Speed)」** 时，自动按 **1x 逻辑分辨率**（如 `2560×1440`）硬件缩放采集，像素量直降 **75%**；
       - 当会话处于 **「代码清晰 (Code Sharp 4:4:4)」** 时，默认保持逻辑上限策略或用户可控开关（允许局域网/低丢包场景一键切回原生 2x Retina 5K 极致锐利，弱网/跨国场景优先 1x 逻辑流畅）；
     - 控制中心「画面与码率」面板提供简洁的三态/两态清晰度选择（仅在远端为 macOS Retina `scale > 1` 时按需展示，遵循 KISS 不增加非 Retina 屏幕冗余项）。
3. **被控端 CPU 内存拷贝减负与 `VideoQoS` 校准**：
   - 核查 `libs/scrap/src/common/quartz.rs::Capturer::frame`：
     - 避免对每一帧活跃运动画面无条件做 `59 MB` 全量 `would_block_if_equal`（`memcmp` + `memcpy`）；利用 macOS `ScreenCaptureKit` 仅在画面变更时才回调 `SCFrameStatusComplete` 的事件驱动特性（仅当确实需要去重时采用轻量采样/哈希或仅在 `CGDisplayStream` 回退路径执行），同时**严格保留静态画面 0 码率停编**特性；
     - 检查 `frame.surface_to_bgra()` 在行步长对齐（`bytes_per_row == width * 4`）时避免无谓逐行拷贝；
   - 校准 `src/server/video_qos.rs` 与 `src/server/video_service.rs`：确保跨国 `150–180 ms` 稳态高基线 RTT 下，不会因为单次抖动被误判拥塞而将码率长期压死在 `0.5 Mbps`（保留真实丢包/队列积压时的降码保护，不制造 Bufferbloat）。

### 2.3 `S3` · KCP-UDP 自适应前向纠错（FEC）与独立输入高优通道

> **核心架构洞察**：`src/kcp_stream.rs::kcp_io` 直接持有 `L1/L2/L4/L5` 打洞成功后的原始 `Arc<UdpSocket>`，且已通过 4 字节魔数前缀复用 `b"VRKA"`（NAT 保活）与 `b"VRP1"`（打洞丢弃）。这意味着我们可以在 **0 修改 `libs/hbb_common`、0 修改 `kcp-sys`** 的前提下，在 `VibeP2p` UDP 数据面直接落地两层正交抗丢包与防队头阻塞机制！

#### 2.3.1 Wire Framing 复用规范（零冲突、100% 向后兼容）

在 `KcpTuningProfile::VibeP2p` 的原始 UDP 收发层（`kcp_io`）统一按 4 字节魔数分流：

| 4 字节前缀 | 含义 | 启用条件 | 向后兼容性 |
|---|---|---|---|
| `VRP1`（36 B） | 既有打洞尾部冗余包（静默丢弃） | 既有 `P2` | 已有 |
| `VRKA`（4 B） | 既有 15s NAT Keepalive | 既有 `P2` | 已有 |
| `VRF1`（变长） | **新增：FEC 封装帧（数据分片 / 冗余校验分片）** | 双端 `/api/vr/signal` 均声明 `kcp_fec_v1` | 旧对端不声明 → 纯明文 KCP 帧直出，0 影响 |
| `VRI1`（变长） | **新增：独立高优加密输入/探针通道** | 双端均声明 `input_fastpath_v1` 且已通过 NaCl 双向鉴权 | 旧对端不声明 → 原单流 KCP 发送，0 影响 |
| 其余 | 原生 `KcpPacket`（内层为 RustDesk NaCl E2EE 密文） | 默认 | 100% 兼容 |

#### 2.3.2 层 A：自适应前向纠错（`src/vibe_p2p/fec.rs` · `VRF1`）

- **加密边界**：FEC 封装**位于 KCP 之下、UDP 之上**——输入给 FEC 的已经是经 RustDesk NaCl E2EE 加密过的 KCP UDP 数据报，**绝不削弱端到端加密**。
- **编码算法**：系统码（Systematic Code，数据分片原样透传、不增加无丢包场景的解包延迟！）：
  - 优先采用纯 Rust 轻量 `GF(2^8)` Reed-Solomon（或 XOR 交织 + RS 小矩阵，支持单组内任意恢复 `1..=P` 个丢包，零外部重型依赖或纯手写 `< 250` 行经完备单测验证的 `GF(2^8)` Vandermonde/Cauchy 编解码）；
  - 分片固定头（12 字节紧凑二进制，big-endian）：
    `magic("VRF1": 4B) | group_id(u32: 4B) | data_shards(u8: 1B) | parity_shards(u8: 1B) | shard_idx(u8: 1B) | flags(u8: 1B)` + 2B 原始负载长度（仅嵌入校验区以支持变长 KCP 包恢复）。
- **自适应冗余档位（由下行实测丢包驱动，低开销防放大）**：

| 观测原始丢包率 | FEC 模式 `(K, P)` | 带宽冗余 | 单组可 0 RTT 恢复丢包数 | 说明 |
|---|---|---:|---:|---|
| `< 0.5%` | **Bypass（不发冗余）** | `0%` | — | 局域网 / 零丢包专线零额外开销 |
| `0.5% – 2.5%` | `(10, 1)` | `+10%` | 任意 1 包 | 轻度无线/跨境偶发丢包 |
| `2.5% – 6.0%` | `(10, 2)` | `+20%` | 任意 2 包（含连续 2 包突发） | **精准覆盖微软中国 ↔ 国内家宽晚高峰 3–5% 丢包！** |
| `> 6.0%` | `(8, 3)`（硬封顶） | `+37.5%` | 任意 3 包 | 严重抖动期上限；严禁无限加冗余引发拥塞雪崩 |

- **低延迟与安全硬护栏**：
  - **数据分片立即直出（Systematic Zero-Delay）**：收到数据分片 `shard_idx < K` 时**立即交付 KCP**，仅副本入组缓存供恢复缺失分片，正常无丢包时引入 **0 ms 额外排队延迟**；
  - **组尾超时封口**：发端每组凑满 `K` 包或距组首包超过 **`8 ms`** 即立刻补齐短组并发送校验包，杜绝低频小包苦等凑整；
  - **有界防 DoS 内存池**：收端仅保留最近 `N_GROUPS = 32` 个活跃组环形缓冲，严格校验 `1 <= K <= 16`、`1 <= P <= 4`、`payload <= 1450 B`，畸形包与过期组 O(1) 丢弃；
  - **丢包遥测双口径**：区分 **原始 UDP 丢包率（`raw_loss_pct`）** 与 **FEC 后残余丢包率（`effective_loss_pct`）**，并在诊断面板展示 FEC 恢复统计，驱动 `S4` 精准 QoS 判定。

#### 2.3.3 层 B：独立高优输入快速通道（`src/vibe_p2p/fast_input.rs` · `VRI1`）

- **目标**：彻底解除「5K 视频大帧排队/重传 → 卡死鼠标移动/点击/键盘快捷键/`TestDelay` RTT 探测」的队头阻塞。
- **传输设计（零信任安全优先）**：
  - 复用同一已打洞 `Arc<UdpSocket>`，对 `MouseEvent`、`KeyEvent` 与 `TestDelay`（仅此三类极小延迟敏感消息，`≤ 512 B`）走独立 `VRI1` 高优封装；
  - **端到端加密与防重放（P0 红线）**：
    - 仅在 `secure_connection` 完成且取得会话独立密钥（经 `HKDF`/BLAKE2/SHA-256 从现有会话密钥派生独立 `fast_input_key` 与方向域分离 tag，绝不复用主加密 nonce 序列）后激活；
    - 报文结构：`magic("VRI1": 4B) | session_tag(4B) | seq(u64: 8B) | kind(u8: 1B) | AEAD(ciphertext + 16B MAC)`（复用仓库既有 `sodiumoxide::crypto::secretbox` 零新依赖）；
    - 收端维护 64-bit 滑动防重放窗口，拒绝重放、篡改或会话未鉴权包。
  - **区分事件语义的零阻塞投递策略**：
    - **绝对鼠标移动（`move`）**：不可靠最新优先（Latest-Wins）——过期旧坐标直接丢弃，绝不为 165ms 前的鼠标轨迹停下来等重传；
    - **按键按下/抬起（`KeyEvent`）、鼠标点击/松开（`down`/`up`）、滚轮（`wheel`）**：**双发冗余（Immediate + 10ms 补发 1 份，按 `seq` 幂等去重）**，在 5% 丢包下将单次点击丢包概率从 `5%` 降至 **`0.25%`**，且若仍偶发丢包可由轻量 NACK 或降级回主可靠 KCP 流兜底，保证**按键绝不粘连（no stuck keys）**！
    - **优雅回退**：切回 Relay / WebRTC 或远端未声明 `input_fastpath_v1` 时，100% 走既有单流可靠路径；退出/热切时立即清除密钥并释放通道。

### 2.4 `S4` · 质量感知智能选路（P2P vs 优质备选中继动态择优）与多网卡卫生

1. **综合链路质量评分（告别“盲目崇拜 P2P”）**：
   - 在 `src/vibe_p2p/qos.rs` 引入统一链路等效成本模型：
     $$\text{Score} = \text{rtt\_p95\_ms} + 18 \times \text{effective\_loss\_pct}$$
     （示例：晚高峰公网 P2P 无 FEC `165ms + 18×4% = 237`；开启 `S3` FEC 后残余丢包降至 `0.2%` → `165 + 3.6 = 168.6`；而东京优质中继 `85ms + 0%` → `85`，优劣立判！）
   - **分级 QoS 门禁校准**（修复当前 `QOS_HIGH_LOSS_PCT = 8.0%` 对 `3–5%` 跨境丢包盲区的问题）：
     - 引入 **FEC 后残余丢包** 作为 QoS 判据主指标（兼容无 FEC 时退回原始 KCP 丢包）：
       - 残余丢包 `> 3.0%` 持续 `15s`（或原始丢包 `> 8.0%` 且 FEC 已满载）触发 `qos_degraded` 提示；
       - 必须具备 **`≥ 60s` 切换冷却 + 连续 `10s` 恢复滞回**，杜绝 P2P ↔ Relay 乒乓抖动。
2. **Stage 2 热切门禁双向对等化（严防负优化热切）**：
   - 当会话当前运行在已配置的**高带宽备选中继**（如东京/香港按量节点，实测 `RTT < 110 ms` 且 `0%` 丢包）时，Stage 2 后台热切至 P2P 的质量门禁须严格要求：
     `p2p_probe_loss == 0%` **且** `p2p_rtt_ms <= relay_rtt_ms + 25 ms`（不再允许用 `+80ms` 放宽去把 `85ms` 优质中继负优化切到 `165ms` 劣化 P2P！）；
   - 当会话运行在默认高延迟/低带宽杭州主中继时，仍保持宽容门禁优先逃离主中继。
3. **备选中继主动延迟探测与诊断面板并排对比**：
   - 复用 `P3` 已落地的 `vibe-backup-relay-server`（严格守住 SSRF 仅允许显式配置目标），支持在诊断卡片展开或后台按需对备选中继执行单次轻量 TCP/RTT 探测（≤ 1.5s 超时、30s 缓存、零视频流量）；
   - 在 `VibeP2pDiagnosticsCard` 直观并排展示：`当前 P2P (165ms · 残余丢包 0.2%)` vs `备选中继 (85ms · 0%)`，支持用户一键切选或交由 `vibe-auto-relay-on-qos` 自动择优；
   - 同步提供一份纯文档化的「可选独立东京/香港按量 `hbbr` 节点部署说明」（独立于既有杭州共享 ECS，100% 零触碰 `YangLao` / `SunnyNest(CIT)`）。
4. **物理多网卡卫生（`en0` / `en1` vs Fake-IP `utun`）**：
   - 在 `src/vibe_p2p/nat_probe.rs` 与 `punch.rs` 核查多网卡场景（如 Mac 同时插着有线 `en0` + 连着 Wi-Fi `en1` + 开着 `utun` 代理隧道）：确保所有 STUN / `L0` / `L5` 探测候选明确过滤虚拟代理网段（`10.10.10.10/32` 冲突项、`6.6.0.0/16`、`198.18.0.0/15`、`169.254.0.0/16`），并记录首选出站物理接口信息至诊断快照，避免受代理虚拟网卡干扰。

### 2.5 `S5` · macOS 端到端零拷贝硬件管线（门控进阶 · 仅在 `S1–S4` 实测仍有 `frm > 8ms` 时启动）

- **前置门禁（强制实测裁决）**：必须先完成 `S1–S4` 并在双 Mac 真机实测。若 `S1`（纹理直渲）+ `S2`（智能缩放）已使本地编解码+上屏总延迟压至 `< 8 ms` 且体感追平 UU 远程，则 `S5` 标记为「按需延后」，遵守 KISS 不强推。
- **技术架构（若触发启动）**：
  1. **控端零拷贝渲染**：独立 Objective-C++ 桥接（零新增 FRB，经既有 `TextureRegistry` / 独立 C ABI 注册）将 Apple `VTDecompressionSession` 解码产出的 `IOSurface`-backed `CVPixelBufferRef` 直接对接 Flutter macOS `FlutterTexture::copyPixelBuffer`，彻底消灭 `GPU → CPU RAM → NV12→BGRA → GPU` 双倍内存拷贝；
  2. **被控端零拷贝采集编码**：在 4:2:0 H.265/H.264 模式下，`MacSckCapturerCreate` 直接请求 `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange`（NV12 `IOSurface`），直接喂给 `VTCompressionSessionEncodeFrame`，零 CPU 像素遍历；
  3. **安全与回退不变量**：VP9 I444（4:4:4 代码清晰）与任意硬件会话异常无缝回退至 `S1` `TextureRgbaRenderer` / `HwRamEncoder`；所有 `CVPixelBufferRef` / `IOSurfaceRef` 必须具备严格配对的 `CFRetain`/`CFRelease` RAII 封装与并发帧锁，确保 0 内存泄漏、0 野指针崩溃。

---

## 3. 代码模块边界与回归面总览

| 阶段 | 核心新增/修改模块 | 共享文件薄钩子 | `deploy/` 改动 | `libs/hbb_common` / FRB |
|---|---|---|---|---|
| **`S1`** | `src/ui_interface.rs`、`src/flutter.rs`、`flutter/lib/models/desktop_render_texture.dart`、`flutter/lib/desktop/pages/remote_page.dart` | 极薄（macOS 默认纹理策略 + resize 竞态加固） | **0 改动** | **0 / 0** |
| **`S2`** | `libs/scrap/src/quartz/`、`libs/scrap/src/common/quartz.rs`、`src/server/video_service.rs`、`src/server/display_service.rs`、`src/server/video_qos.rs`、`flutter/lib/desktop/widgets/vibe_quality_panel.dart` | 复用既有 `OptionMessage` / 预设配置键 | **0 改动** | **0 / 0** |
| **`S3`** | **新增** `src/vibe_p2p/fec.rs`、`src/vibe_p2p/fast_input.rs`；扩展 `src/kcp_stream.rs`、`src/vibe_p2p/signaling.rs`、`src/vibe_p2p/punch.rs`、`src/vibe_p2p/diag.rs` | `src/client/io_loop.rs`、`src/server/connection.rs`（能力关闭时 100% 走原单流） | **0 改动** | **0 / 0** |
| **`S4`** | 扩展 `src/vibe_p2p/{qos,upgrade,nat_probe,diag}.rs`、`flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart`、`flutter/lib/common/vibe_p2p_diagnostics.dart` | 无新核心链路侵入 | **0 改动**（可选独立节点部署文档） | **0 / 0** |
| **`S5`** | **新增** `src/platform/macos_vt_zerocopy.mm`、`flutter/macos/Runner/` 纹理桥接（门控后独立设计评审） | `src/client.rs`、`libs/scrap/src/common/hwcodec.rs` 特性门控薄钩子 | **0 改动** | **0 / 0** |

---

## 4. 验收基准与实机 A/B 对比口径

每一阶段结项必须同时具备 **自动化单测/静态门禁** 与 **可复现的真机定量对比记录**（均脱敏）：
1. **客观量化指标**：
   - 客户端帧延迟（`frm` + Flutter 上屏帧间隔 P95）、服务端单帧采集编码耗时；
   - 跨国晚高峰 `3–5%` 丢包下：原始丢包率 vs FEC 后残余丢包率、有效码率（Mbps）、鼠标点击/滚屏跟手体感；
   - 5K Retina 屏幕下的 CPU 占用（`VibeRemote` 控端 + 被控端）与内存稳态占用（零泄漏）。
2. **严守不回归门禁**：
   - 隐私黑屏 + 工位静音 + 断开锁屏、HiDPI 分辨率切换与断连恢复、多屏页签与拖出独立窗、小窗置顶、Stage 2 无感热切、双防回退门禁（`vibe_l10n_guard_test.dart` + `vibe_legacy_ui_guard_test.dart`）全部保持 100% 通过。
