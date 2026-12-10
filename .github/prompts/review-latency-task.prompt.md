---
description: "独立只读深度审查 VibeRemote 端到端低延迟与流畅度专项优化交付（Phase 1I：S1 / S2 / S3 / S4 / S5）：按第一性原理 × VibeRemote 6 大红线 × code-review 过滤门核验零改 hbb_common / 零新增 FRB / 零触碰 YangLao 与 CIT / macOS 纹理生命周期 / 5K 缩放坐标不变量 / KCP FEC 防 DoS 与 VRI1 加密防重放 / 智能选路防乒乓与 SSRF / Metal 零拷贝内存安全，不修改代码、不凑数。Use when: 审查低延迟任务、审查流畅度优化、独立复审 S1/S2/S3/S4/S5、review-latency-task。"
mode: agent
---

# 独立只读审查 VibeRemote 低延迟与流畅度优化任务：${input:phase:Task 编号或子切片，如 S1 / S2 / S3 / S4 / S5（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「端到端低延迟与流畅度专项优化（Phase 1I）」** 研发任务 **${input:phase}**（兼容单任务 `S1`–`S5`、组合或子切片；若留空，先按工作区 `git status` / `git diff` 自动识别当前改动对应的 Task 与文件范围）的全部代码改动（含新增未跟踪文件）做一次严格、**只读**的第一性原理深度审查（⛔ **不要修改任何代码或文档，不要执行 `git add / commit / push`，不要执行任何阿里云 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格、大纲与路线图**：
   - 必读：[low-latency-spec.md](../../docs/viberemote/low-latency-spec.md)（架构、协议、安全与坐标不变量）、[low-latency-outline.md](../../docs/viberemote/low-latency-outline.md)（任务范围与验收标准）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)，并按实际改动面加读：[Rust & macOS 规范](../instructions/rust-macos.instructions.md)（涉 `src/**` / `libs/scrap/**`）、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)（涉 `flutter/**`）、[p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)（涉 `src/vibe_p2p/`）及 [阿里云隔离 Spec](../../docs/viberemote/infra/aliyun-resource-spec.md)（涉任何部署说明/脚本）。
2. **源码真实性核对**：对照 `git diff`、新增文件与既有上下文逐行验证，严禁把未触碰的既有上游历史代码算作本次缺陷。
3. **只读实证校验（严守只读）**：
   - 可执行只读验证命令核实证据（如 `git status` / `git diff` 秘密扫描、`git submodule status` 核验 `libs/hbb_common` 0 改动、`cargo test --offline --lib`、`cargo test --offline -p scrap`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub`）；
   - ⛔ 严禁修改任何文件、严禁执行 `--apply` 或任何改变线上/本机生产状态的命令。

---

## 二、重点审查维度（第一性原理 × VibeRemote 红线）

### 1. 工程硬边界、阿里云三项目零侵入与公开 Fork 防泄密（P0 · 最先查）
- **零子模块改动 & 零 FRB 破坏**：`libs/hbb_common` 是否保持 0 改动？是否 0 魔改 `kcp-sys`？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- **阿里云三项目零侵入**：`S1`–`S5` 是否 0 触碰既有杭州 ECS 上的 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）？是否 0 新增容器/端口？
- **公开 Fork 零泄密**：diff、测试夹具与文档中是否 0 真实公网 IP、真实主域后缀、设备 ID、密码、Token、私钥或未脱敏原始诊断日志？
- **最小侵入性与非 macOS 保护**：非 macOS 路径与 `feature off` / 旧版对端路径是否 100% 保持原行为无回归？

### 2. `S1` · macOS 硬件纹理直渲与生命周期安全（涉 `S1` 必查）
- **逃生开关与默认策略**：macOS 默认开启纹理渲染时，`use-texture-render = "N"` 是否仍能 100% 完整回退至 `on_rgba_soft_render`（且不会双写软渲染 + 纹理渲染浪费 CPU）？
- **尺寸/切屏/关窗竞态**：首次建连 `PeerInfo` 晚于首帧、远端切 HiDPI 分辨率、单屏↔多屏切换、拖出独立窗（`openMonitorSession`）、Stage 2 热切刷新关键帧以及关窗销毁纹理指针时，是否存在 `width/height mismatch` 永久黑屏、野指针解引用（UAF）或纹理泄漏？
- **帧耗时口径诚实性**：`frm` 统计是否准确反映真实解码+回调开销，且未在高频帧路径引入无节流日志或锁争用？

### 3. `S2` · 5K/6K 智能采集缩放、坐标不变量与低拷贝正确性（涉 `S2` 必查）
- **坐标不变量（P0）**：切换 1x 逻辑缩放与 2x 原生 Retina 时，`DisplayInfo.width / DisplayInfo.scale == logical_width`、`DisplayInfo.height / DisplayInfo.scale == logical_height` 与多屏 `origin (x, y)` 是否严格守恒？绝对鼠标点击、拖拽、选字、光标缩放与双屏跨屏移动是否存在偏移？
- **物理显示器零污染（P0）**：采集缩放是否严格限定在 ScreenCaptureKit 采集输出层，**绝不**调用 `CGConfigureDisplayMode` 修改被控端系统分辨率，也**绝不**污染 `CHANGED_RESOLUTIONS` 断连恢复状态？
- **静态画面停编与 `VideoQoS` 安全性**：优化 `quartz.rs` 帧去重拷贝后，纯静态桌面是否仍能 0 码率停编（避免空闲时烧流量与耗电）？校准 `VideoQoS` 后，真实严重拥塞场景是否仍能及时降码避免 Bufferbloat？

### 4. `S3` · KCP-UDP 自适应 FEC 与 `VRI1` 独立输入通道安全与并发正确性（涉 `S3` 必查）
- **端到端加密与零信任（P0）**：
  - `VRF1` FEC 是否严格位于 NaCl 加密之后（只包裹已加密 KCP 数据报）？
  - `VRI1` 独立输入通道是否**绝不发送明文**？是否仅在 `secure_connection` 双向公钥验签后才派生独立 AEAD 密钥并激活？是否使用与主加密流隔离的密钥/方向域 tag 及唯一单调 `seq`（无 nonce 复用风险）？热切/重连/退出时是否原子清零密钥与状态？
  - 收端 64-bit 滑动防重放窗口能否准确拒绝重放包、乱序超窗包与伪造/损坏 MAC 包？
- **FEC 正确性与防 DoS / 零额外延迟（P1）**：
  - 数据分片到达是否立即直交 KCP（无丢包时引入 0 ms 排队延迟）？丢包 1..=P 个时 GF(2^8) 恢复字节与原始变长包长度是否 100% 精确一致？
  - 畸形 `VRF1` 头部（如 `K=0`、`K>16`、`P>4`、`shard_idx >= K+P`、截断长度、乱序超大 `group_id`）是否全部 fail-closed 丢弃，绝无越界 panic 或 OOM（收端组缓存严格有界 ≤ 32 组）？
  - 洁净网络（丢包 `< 0.5%`）下是否真正进入 Bypass（0% 冗余带宽）？发端组尾超时（`≤ 8 ms`）是否避免小包积压？
- **防粘键与向后兼容（P1）**：
  - `KeyEvent` / 鼠标按下抬起双发是否按 `seq` 幂等去重（绝不把一次单击或一次按键重复注入成两次）？极端丢包下有无防粘键兜底？
  - 远端未声明 `kcp_fec_v1` / `input_fastpath_v1` 时，是否 100% 自动回落原纯 KCP 单流、不发任何 `VRF1`/`VRI1` 字节？
  - **Tokio 并发红线**：热路径是否零 `unwrap()`/`expect()`、零持锁跨 `.await`、零异步内 `std::thread::sleep`、零每包 `debug!`/`info!` 日志？

### 5. `S4` · 质量感知智能选路、防乒乓滞回与多网卡卫生（涉 `S4` 必查）
- **防负优化与防乒乓（P1）**：
  - 综合路径评分是否优先消费 FEC 后残余丢包（避免 FEC 已吸收 4% 原始丢包仍误判劣化切中继）？
  - 切换冷却（`≥ 60s`）与恢复滞回（`10s`）是否在所有边界下生效，避免 P2P ↔ 备选中继来回振荡？
  - 运行在健康低延迟备选中继时，Stage 2 热切门禁是否严守对等门槛，绝不负优化切入更慢/丢包的 P2P？
- **SSRF 与阻塞防护（P0/P1）**：
  - 备选中继按需延迟探测是否严格限制于本机显式配置的 `vibe-backup-relay-server`（不可被远端报文诱导探测任意内网/公网 IP）？探测是否严格有界超时（≤ 1.5s）+ 缓存（30s），不阻塞 UI 或主 IO 循环？
  - 多网卡过滤是否准确排除虚拟代理 TUN 段且不误杀合法物理 LAN / Tailscale `100.64/10` 候选？

### 6. `S5` · macOS 零拷贝硬件管线内存与回退安全（涉 `S5` 必查）
- **门控前提**：确认确实经 `S1–S4` 实测触发，未违背 KISS 盲目启动。
- **CoreFoundation / CoreVideo / Metal 内存安全（P0）**：所有 `CVPixelBufferRef`、`IOSurfaceRef`、`VTCompressionSessionRef`、`VTDecompressionSessionRef` 的 `CFRetain`/`CFRelease` 是否 100% 成对且异常路径无泄漏？`FlutterTexture::copyPixelBuffer` 跨线程读取是否存在竞态或悬垂指针？
- **无缝回退**：VP9 I444（4:4:4）、分辨率变化或硬件会话失效时，能否零崩溃回退 `S1` 路径？

### 7. Flutter UI 规范与测试真实性（涉 `flutter/**` 必查）
- 双语走 `VibeL10n`（`vibe_l10n_guard_test.dart` 通过）、远控弹层 0 `BackdropFilter`（`vibe_legacy_ui_guard_test.dart` 通过）、英文视口无溢出；
- 新增测试是否真实覆盖上述高危负例（而非测试常量或复述实现）。

---

## 三、审查纪律与输出要求

- 严格遵守 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**：
  - 每条发现必须有真实可触发事故路径与明确分级（P0 / P1 / P2）；
  - 严禁审查未触碰的历史遗留代码，严禁要求违背 [low-latency-spec.md §1.3](../../docs/viberemote/low-latency-spec.md#13-工程硬红线与明确非目标non-goals) Non-Goals；
  - **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁为完成任务而凑 P2 建议**。
- **固定输出结构**（与 `code-review Step 3` 对齐）：
  1. **审查总结**：总体结论（`APPROVE` / `REQUEST_CHANGES`）、审查 Task 与文件/回归面范围、命中的红线域；
  2. **红线核验矩阵**：零改 `hbb_common` & 零新增 FRB / 阿里云三项目隔离 / 公开 Fork 防泄密 / 加密防重放与 SSRF / 坐标与渲染生命周期不变量 / 向后兼容与非 macOS 零回归；
  3. **证据边界表**：实际执行的只读校验命令及结果 vs 未验证边界（如双 Mac 5K Retina 真机、跨国晚高峰 3–5% 丢包实网、30 分钟长稳内存压测）；
  4. **发现明细**（有发现时按 P0 → P1 → P2 排序，每条含：文件与行号、根因、真实环境复现步骤、复现概率·难度·成本、实际影响、**从第一性原理出发最正确、最强的根治修复方案**；无发现时直接输出干净的 `APPROVE（0 P0 / 0 P1 / 0 P2）`）。
