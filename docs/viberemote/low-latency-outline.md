# VibeRemote · 端到端低延迟与流畅度优化执行大纲（Agent Outline · Phase 1I）

> **文档定位**：本大纲专为 AI Agent **逐项领取、按序实施与独立验收**设计（Task `S1` → `S5`）。
> **使用方式**：
> - 领取并实施某一任务：调用 Prompt `.github/prompts/claim-latency-task.prompt.md`（传入 `S1` / `S2` / `S3` / `S4` / `S5` 或留空自动领取下一个 `[ ]` 任务）；
> - 独立只读深度审查：调用 Prompt `.github/prompts/review-latency-task.prompt.md`。
> **权威关联**：[low-latency-spec.md](./low-latency-spec.md)（架构与协议 SSOT）· [roadmap.md](./roadmap.md)（任务状态 SSOT）· [p2p-traversal-spec.md](./p2p-traversal-spec.md) · [AGENTS.md](../../AGENTS.md)

---

## 0. 全局执行纪律（每次领取任务前必读）

1. **先读真实源码再动手**：严禁照搬概念当现成 API；动手前必须先核查对应模块的当前实现。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 或 TestFlight 上传；
   - ⛔ 严禁改动 `libs/hbb_common` 子模块、严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或重跑 `flutter_rust_bridge_codegen`；
   - ⛔ 严禁触碰阿里云宿主机既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）；
   - ⛔ 严禁提交真实公网 IP、域名后缀、设备 ID、密码、Token、密钥或未脱敏日志样本；
   - ⛔ 严禁在远控浮层引入每帧 `BackdropFilter`，严禁引入硬编码中文（必须双语走 `VibeL10n` 并过 `vibe_l10n_guard_test.dart`）。
3. **增量验证与 1+1 收敛**：每完成 1 项任务即产出可编译、可测、可双机 A/B 验证的闭环，并在 `roadmap.md` 更新状态；需要 Architect 审查的节点严格执行最多 `1 轮主审 + 1 轮整改复核`。

---

## 任务全景与拓扑依赖（`S1` → `S5`）

| 任务 ID | 任务名称 | 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
|---|---|---|---|---|---|---|
| **`S1`** | macOS 硬件纹理直渲默认启用与渲染管线加固 | **P0** | 无（基于 `P3`） | Senior Client Engineer + Core Engineer | 否（按需） | `[x]` |
| **`S2`** | 5K/6K 高分屏智能采集缩放与被控端低拷贝优化 | **P0** | `S1` | Senior Core Engineer + Client Engineer | 否（按需） | `[x]` |
| **`S3`** | KCP-UDP 自适应 FEC 抗丢包与独立高优输入通道 | **P1** | `P2`, `P3` | Senior Core Engineer（Client 轻量联动） | **是（必审）** | `[x]` |
| **`S4`** | 质量感知智能选路（P2P vs 备选中继）与多网卡卫生 | **P1** | `S3` | Senior Core Engineer + Client Engineer | **是（必审）** | `[x]` |
| **`S5`** | macOS 零拷贝硬件管线（VideoToolbox ↔ Metal 直渲） | **P2（门控）** | `S1`, `S2` + 实测门控 | Senior Core Engineer + Client Engineer | **是（必审）** | `[x]` |

---

## Task `S1` · macOS 硬件纹理直渲默认启用与渲染管线加固

- **优先级**：P0（最高投入产出比）｜ **前置依赖**：无 ｜ **建议角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Senior Core Engineer`
- **参考规格**：[low-latency-spec.md §1.1 & §2.1](./low-latency-spec.md)
- **动手前必读源码**：
  - `src/ui_interface.rs`（`use_texture_render()`）
  - `src/flutter.rs`（`VideoRenderer::on_rgba`、`set_size`、`register_pixelbuffer_texture`、`on_rgba_soft_render`、`on_rgba_flutter_texture_render`）
  - `src/client.rs`（`start_video_thread` 及 `decode_time_us` 统计口径）
  - `flutter/lib/models/model.dart`（`ImageModel::updateUserTextureRender`、`EventToUI_Texture`）
  - `flutter/lib/models/desktop_render_texture.dart`（`_PixelbufferTexture` 生命周期）
  - `flutter/lib/desktop/pages/remote_page.dart`（`_BuildPaintTextureRender` 与窗口缩放/PiP）
- **核心目标与交付清单**：
  1. **macOS 默认启用纹理渲染**：修改 macOS 侧 `use_texture_render()` 默认行为为 `!= "N"`（与 Linux 对齐），消除单屏 5K 画面每帧 59 MB FFI 拷贝 + `decodeImageFromPixels` 软解码阻塞与丢帧；显式设置 `use-texture-render = "N"` 时 100% 保留原有软渲染回退路径。
  2. **生命周期与竞态加固**：
     - 核查并修复单屏会话冷启动、远端切换 HiDPI 分辨率、单屏/多屏切屏、拖出独立窗（`openMonitorSession`）及 Stage 2 热切刷新关键帧时，纹理注册指针、尺寸更新（`set_size`）与 `on_rgba` 之间的竞态，防止出现 `width/height mismatch` 黑屏或关窗释放顺序异常；
     - 核查小窗置顶（PiP）与不同视口缩放比下纹理绘制的清晰度与抗锯齿设置。
  3. **真实帧耗时可观测**：核实 `decode_time_us` / `frm` 覆盖了从解码到纹理写入回调的真实耗时，避免虚报；不新增 FRB 导出。
  4. **回归与非 macOS 零影响**：确保 Windows/Linux/iOS/Web 逻辑 0 变更；确保 `vibe_legacy_ui_guard_test.dart` 与 `vibe_l10n_guard_test.dart` 全绿。
- **验收标准（DoD）**：
  - [x] Rust 单元测试覆盖 `use_texture_render()` macOS 默认开启与 `"N"` 显式关闭回退，以及 `VideoRenderer` 尺寸变更竞态单测，`cargo test --offline --lib` 与 `cargo check --offline --bin service` 全绿；
  - [x] `flutter analyze --no-pub` 0 新增 issues，`flutter test --no-pub` 全绿；
  - [x] `./scripts/build-macos-dev.sh --release --test` 产出 `VibeRemote.app`（`75.6 MB`，`codesign --verify --deep --strict` 通过；启动连接实机确认 `use texture render: true` 留作下方真机检查项）；
  - [ ] **双 Mac 真机实测清单（记录为未验证边界供用户实测）**：连接 5K Retina 被控端时对比开关前后 CPU 占用、滚动代码/网页帧率与 `frm` 延迟、启动日志确认 `use texture render: true`、切分辨率/多屏拖出独立窗/小窗置顶/退出无黑屏崩溃。

---

## Task `S2` · 5K/6K 高分屏智能采集缩放与被控端低拷贝优化

- **优先级**：P0 ｜ **前置依赖**：`S1` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer`
- **参考规格**：[low-latency-spec.md §2.2](./low-latency-spec.md)
- **动手前必读源码**：
  - `src/platform/macos_sck.mm`（`MacSckCapturerCreate` 与 `SCStreamConfiguration` 硬件缩放）
  - `libs/scrap/src/quartz/{mod,display,capturer,frame}.rs` 与 `libs/scrap/src/common/quartz.rs`（`ENABLE_RETINA`、`would_block_if_equal`、`surface_to_bgra`）
  - `src/server/display_service.rs`（`DisplayInfo` 的 `width/height/scale/original_resolution` 计算）
  - `src/server/video_service.rs` 与 `src/server/video_qos.rs`
  - `flutter/lib/common/vibe_quality.dart`、`flutter/lib/desktop/widgets/vibe_quality_panel.dart`、`flutter/lib/models/input_model.dart`
- **核心目标与交付清单**：
  1. **坐标不变量守卫下的 macOS 智能采集缩放**：
     - 保持 `DisplayInfo.width / DisplayInfo.scale == logical_width`、`DisplayInfo.height / DisplayInfo.scale == logical_height` 且多屏 `origin (x, y)` 不变，**绝不调用 `CGConfigureDisplayMode` 或污染 `CHANGED_RESOLUTIONS`**；
     - 在被控端物理宽度 `> 3840`（5K/6K Retina）且客户端处于「均衡流畅 / 极速省流」档位（或显式选择 1x 逻辑模式）时，利用 ScreenCaptureKit 硬件 `scalesToFit` 直接输出 1x 逻辑分辨率（如 `2560×1440`，像素与单帧体积直降 **75%**）；「代码清晰」保留原生 Retina 与 1x 逻辑可选，兼顾局域网极致清晰与跨国流畅；
     - 跨层通信复用既有 `OptionMessage` 或预设选项键（0 新增 FRB、0 改动 `libs/hbb_common`），旧版对端自动忽略、100% 兼容。
  2. **被控端帧去重与拷贝减负**：
     - 优化 `libs/scrap/src/common/quartz.rs` 避免对活跃视频帧每帧执行 59 MB 全量 `memcmp + memcpy`（利用 SCK 事件驱动帧通知或轻量变更检测，同时**严格保留静止画面 0 码率停编**）；
     - 校验 `IOSurface` 步长对齐路径避免多余行拷贝。
  3. **`VideoQoS` 跨国高基线 RTT 校准**：
     - 核查 `src/server/video_qos.rs` 在跨国稳态 `150–180 ms` 基线 RTT 下的码率升降逻辑，避免无真实队列膨胀时的误降码锁死，同时保留拥塞保护。
  4. **Flutter 控制中心轻量选项（双语 + 零 `BackdropFilter`）**：
     - 仅在远端为 macOS Retina 时于画质面板提供简洁清晰度缩放选项（`自动 / 标准 1x / 原生 Retina`，双语走 `VibeL10n`）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖 Retina 5K→2K 缩放决策、`DisplayInfo` 逻辑坐标不变量（单屏与双屏 `origin`）、物理 HiDPI 标志同步、静止帧去重保活与 `VideoQoS` 稳态高基线 RTT 不误降码；`cargo test --offline -p base`（22 passed）、`cargo test --offline -p scrap --lib`（13 passed）、`cargo test --offline --lib`（396 passed）、`cargo check --offline --bin service` 全绿；
  - [x] `flutter analyze --no-pub`（修改/新增 Vibe 文件 0 issues）与 `flutter test --no-pub`（`+447 ~2`，含 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 与 `P2-1` 回归测试）全绿，且 `./scripts/build-macos-dev.sh --release --test` 产出 `VibeRemote.app`（`75.6 MB`，Release Rust `429 passed` + `clipboard` `22 passed`）；
  - [ ] **双 Mac 真机实测清单（记录为未验证边界供用户实测）**：5K 被控端在 1x 逻辑模式下点击菜单栏/代码字符/双屏边界坐标 0 偏移，单帧体积与丢包卡顿频率显著下降，切回原生 Retina 与断连均正常无残影。

---

## Task `S3` · KCP-UDP 自适应 FEC 抗丢包与独立高优输入通道

- **优先级**：P1（传输层治本）｜ **前置依赖**：`P2`, `P3` ｜ **建议角色**：`VibeRemote Senior Core Engineer`（+ Client 轻量遥测展示）｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[low-latency-spec.md §2.3](./low-latency-spec.md)
- **建议子切片**（如单次交付偏大，可按 `S3-fec`、`S3-input` 两步顺序交付）：
  - `S3-fec`：自适应 `VRF1` FEC 编解码器 + `kcp_io` 透明接入 + 能力协商 + 双口径丢包遥测；
  - `S3-input`：加密 `VRI1` 独立高优输入/探针通道 + 防重放 + 双发防丢键 + 无缝回退。
- **动手前必读源码**：
  - `src/kcp_stream.rs`（`kcp_io`、`KcpSeqTracker`、`KcpTuningProfile::VibeP2p`）
  - `src/vibe_p2p/{signaling,punch,upgrade,diag}.rs`（`capabilities` 协商、热切 `SwappableTransport`）
  - `src/client/io_loop.rs`、`src/server/connection.rs`（`MouseEvent`、`KeyEvent`、`TestDelay` 收发与 `secure_connection` 会话密钥）
- **核心目标与交付清单**：
  1. **自适应轻量 FEC（`src/vibe_p2p/fec.rs` · `VRF1`）**：
     - 实现系统码 `GF(2^8)` Reed-Solomon 编解码器（`1 <= K <= 16`，`1 <= P <= 4`），数据分片收到即直交 KCP（0 ms 额外延迟），丢包时在收端 0 RTT 恢复；
     - 根据实测原始丢包率自适应切换档位（`<0.5%` Bypass `0%` 开销 → `0.5–2.5%` `(10,1)` → `2.5–6%` `(10,2)` → `>6%` `(8,3)` 硬封顶），发端 `≤ 8 ms` 组尾超时封口，收端 32 组有界环形缓冲防 DoS 内存放大；
     - 经 `/api/vr/signal` `capabilities` 协商 `kcp_fec_v1`（旧版对端 100% 自动降级纯 KCP）；
     - 扩展 `diag.rs` 与 `VibeP2pDiagnosticsCard` 区分展示原始丢包与 FEC 恢复后的残余丢包（0 新增 FRB，双语）。
  2. **独立高优加密输入与探针通道（`src/vibe_p2p/fast_input.rs` · `VRI1`）**：
     - 复用同一已打洞 `Arc<UdpSocket>`，仅在 `secure_connection` 鉴权通过且双端声明 `input_fastpath_v1` 后启用，派生独立 `secretbox` 加密密钥与方向域 tag，配 64-bit 滑动防重放窗口（**绝不明文发包、绝不绕过验签**）；
     - 将 `MouseEvent`（移动 Latest-Wins 丢旧留新；点击/滚轮双发去重防丢键）、`KeyEvent`（双发去重 + 防粘键兜底）与 `TestDelay` 分流至 `VRI1`，彻底脱离视频 KCP 流队头阻塞；
     - 切回 Relay / WebRTC 或热切重协商时原子清理密钥与状态，零残留。
- **验收标准（DoD）**：
  - [x] Rust 仿真测试（内置丢包模拟器：`3%` / `5%` 随机丢包 + 2 包突发丢包）：验证 FEC 0 RTT 恢复率 ≥ 90%、Bypass 0 冗余、畸形/越界/重放包安全丢弃无 panic/OOM；验证 `VRI1` 在视频流人为施加 100% 阻塞时鼠标/键盘/`TestDelay` 依然 `< 20 ms` 本机送达、因果保序防 `Down/Up` 倒置粘键、防重放拒绝重复包、防篡改拒绝损坏 MAC、未鉴权前拒收；
  - [x] 验证与不声明 `kcp_fec_v1`/`input_fastpath_v1` 的旧版对端 100% 互通及非桌面会话（端口转发/文件传输/终端）`VRI1` 隔离不回归；
  - [x] `cargo test --offline --lib`（`411 passed`）、`cargo check --offline --bin service`、`cargo check --offline --features flutter --lib`、`flutter analyze --no-pub`（0 issues）、`flutter test --no-pub`（全量 `+455 ~2` 含双防回退门禁）全绿；
  - [x] 通过 **VibeRemote Architect** 1+1 独立评审（闭合全部 `P1-1`/`P1-2`/`P1-3`/`P2-1`，`+1` 复核 **`APPROVE`（0 P0 / 0 P1 / 0 P2）**）；
  - [ ] **双 Mac 真机实测清单（记录为未验证边界供用户实测）**：跨国晚高峰 `3–5%` 丢包下对比 `VRF1` 自适应档位切换、诊断卡片双口径丢包（原始 vs 残余与 0-RTT 恢复数）、高负载滚屏期间键鼠跟手度与快速轻点/快捷键零粘键、Stage 2 热切及端口转发/文件传输/终端无回归。

---

## Task `S4` · 质量感知智能选路（P2P vs 备选中继）与多网卡卫生

- **优先级**：P1（跨国网络治本）｜ **前置依赖**：`S3` ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[low-latency-spec.md §2.4](./low-latency-spec.md)
- **动手前必读源码**：
  - `src/vibe_p2p/{qos,upgrade,nat_probe,diag}.rs`
  - `src/rendezvous_mediator.rs`、`src/client.rs`（`P3` 备选中继连接与 SSRF 白名单）
  - `flutter/lib/desktop/widgets/{vibe_p2p_diagnostics_card,vibe_network_hud,vibe_local_settings_panel}.dart`
- **核心目标与交付清单**：
  1. **综合路径打分与分级 QoS 门禁**：
     - `UdpQosMonitor` 接入 `S3` 提供的**FEC 后残余丢包率**，计算等效成本 `Score = rtt_p95 + 18 * effective_loss_pct`；
     - 修复 `8%` 单一阈值对 `3–5%` 跨境持续丢包的盲区：当残余丢包持续 `> 3.0%`（15s 窗口）或原始丢包 `> 8.0%` 且 FEC 满载时触发劣化信号，并配 `≥ 60s` 切换冷却 + `10s` 恢复滞回防乒乓抖动。
  2. **Stage 2 双向对等质量门禁**：
     - 当前已连在健康的高带宽备选中继（如 `< 110ms / 0% loss`）时，Stage 2 热切 P2P 必须满足 `p2p_rtt <= relay_rtt + 25ms` 且 0 丢包，严禁把优质中继负优化切回高延迟丢包 P2P。
  3. **备选中继轻量延迟探测与面板对比**：
     - 仅针对本机显式配置的 `vibe-backup-relay-server`（严格遵守 `P3` SSRF 白名单）执行按需轻量 TCP 建连延迟探测（≤ 1.5s 超时、30s 缓存、零流量）；
     - 在诊断卡片并排展示「当前通道 vs 备选中继」延迟/丢包对比，支持一键切换；
     - 补充一份纯文档化的独立海外按量 `hbbr` 节点部署参考（0 触碰现有杭州 ECS 及 `YangLao`/`CIT`）。
  4. **多物理网卡探测卫生**：
     - 在 `nat_probe.rs` / `punch.rs` 显式排除代理虚拟网卡段（含 `6.6.0.0/16`、`198.18.0.0/15`、`169.254.0.0/16` 及常见点对点 TUN 伪地址），并在脱敏诊断快照展示当前生效物理出口概览（不泄露完整 IP）。
- **验收标准（DoD）**：
  - [x] Rust 单测覆盖综合路径评分、残余丢包 `>3%` 与 FEC 满载 `>8%` 劣化、`60s` 单调墙钟唯一真相源冷却与首次劣化不自锁自动切选、健康备选中继拒绝负优化热切、备选中继探测 SSRF 白名单拦截与非 Tokio FRB 线程回退/超时不阻塞、虚拟 TUN 地址过滤与 Tailscale `100.64/10` 保留；`cargo test --offline --lib vibe_p2p`（`86 passed`）、`cargo test --offline --lib`（`423 passed`）、`cargo check --offline --bin service` & `--features flutter --lib` 全绿；
  - [x] `flutter analyze --no-pub`（修改/新增 Vibe 文件 0 issues）、`flutter test --no-pub`（`vibe_p2p_diagnostics_test` + 双防回退门禁 `39/39`、全量 `+462 ~2`）全绿；
  - [x] 核验 `deploy/` 与 `libs/hbb_common` 0 改动（0 触碰 `YangLao`/`CIT`），新增纯文档化独立海外 `hbbr` 部署参考 [backup-relay-guide.md](./infra/backup-relay-guide.md)，通过 **VibeRemote Architect** 1+1 独立评审（闭合 `P1-1`/`P1-2`/`P2-1`，`+1` 复核 **`APPROVE`**）及外部专家审查（闭合 `P1-1` 单调墙钟唯一真相源冷却、`P2-1` 默认中继 + `tempForceRelay` 保持切换按钮可见）；
  - [ ] **双 Mac 真机实测清单（记录为未验证边界供用户实测）**：跨国晚高峰 + 真实独立海外 `hbbr` 节点下验证诊断面板按需测速对比、健康备选中继拒绝高延迟 P2P 热切、默认中继一键重连切入备选中继、持续 `3–5%` 丢包触发自动切选与 `en0`/`en1`/代理 `utun`/Tailscale `utun` 物理出口识别。

---

## Task `S5` · macOS 零拷贝硬件管线（VideoToolbox ↔ Metal 直渲 · 门控进阶）

- **优先级**：P2（**强门控：仅在完成 `S1–S4` 并经双 Mac 真机 profiling 证实 `frm` 仍 `> 8 ms` 时启动**）｜ **前置依赖**：`S1`, `S2` + 实测门控 ｜ **建议角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Senior Client Engineer` ｜ **🛑 必须经过 `VibeRemote Architect` 独立评审**
- **参考规格**：[low-latency-spec.md §2.5](./low-latency-spec.md)
- **前置门禁检查**：
  - 启动本任务前，必须先确认用户已提供 `S1–S4` 实机基准数据，且确认客户端解码/上屏或被控端采集/编码 CPU 往返拷贝仍是体验主瓶颈；否则提示用户暂缓本任务以遵循 KISS/YAGNI。
- **核心目标与交付清单（触发后执行）**：
  1. **控端解码零拷贝**：Apple `VTDecompressionSession` 解码直接输出 `IOSurface`-backed `CVPixelBufferRef`，通过原生 macOS `FlutterTexture` 零拷贝直交 Metal/Impeller 合成器（0 新增 FRB，复用纹理注册机制或独立最小 C ABI）。
  2. **被控端采集编码零拷贝**：4:2:0 模式下 `ScreenCaptureKit` 直接输出 NV12 `IOSurface` 送入 `VTCompressionSessionEncodeFrame`，跳过 CPU BGRA→NV12 转换。
  3. **无缝回退与零泄漏**：VP9 I444（4:4:4）或硬件异常自动回退 `S1` 路径；所有 CoreFoundation/CoreVideo 对象配齐 RAII `CFRetain`/`CFRelease` 守卫并通过长稳内存测试。
- **验收标准（DoD）**：
  - [x] 分层单元测试、真实 Apple VideoToolbox 硬件环回/分辨率热切/休眠自愈/120 帧压力/畸形包/首帧降级回归测试与 Release 编签全绿：`cargo test --offline -p base`（`22 passed`）、`cargo test --offline -p scrap --lib`（`16 passed`）、`cargo check --offline --bin service`、`flutter analyze --no-pub`（0 issues）、`./scripts/build-macos-dev.sh --release --test`（`VibeRemote.app` `75.9 MB`，`codesign --verify --deep --strict` 与导出符号核验通过，Release Rust `472 passed` + `clipboard` `22 passed` + Flutter 全量 `+467 ~2`）；
  - [x] 通过 **VibeRemote Architect** 1+1 内存安全与 FFI 生命周期评审（闭合 `P1-1`/`P1-2`/`P2-1`，`+1` 复核 **`APPROVE`（0 P0 / 0 P1 / 0 P2）**）及外部专家审查（闭合 `P1-1` 休眠唤醒 `awaiting_keyframe` 与 `HwRamDecoder` 降级解耦、`P2-1` `420v` BT.709 色彩矩阵对齐）；
  - [ ] **双 Mac 真机实测清单（记录为未验证边界供用户实测）**：连续 30 分钟高负载滚屏测试内存零持续增长（无 `CVPixelBuffer` / `IOSurface` 泄漏）、分辨率切换/切屏/多屏独立窗/PiP/退出会话零崩溃、端到端解码+上屏 `frm < 5 ms`、VP9 4:4:4 ↔ H.265 实时切换及双端休眠唤醒自动恢复。
