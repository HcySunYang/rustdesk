---
description: "领取并交付 VibeRemote 端到端低延迟与流畅度专项优化任务（Phase 1I：S1 / S2 / S3 / S4 / S5）：从 low-latency-outline.md 逐项读取任务并对齐 low-latency-spec.md，严守零改 hbb_common / 零新增 FRB / 零触碰 YangLao 与 CIT / 公开 Fork 零泄密 / 坐标与端到端加密不变量、编排最小必要角色与 1+1 评审闭环、跑通分层测试并输出回归面与双 Mac 真机 A/B 实测清单。Use when: 领取低延迟任务、领取流畅度优化任务、开发 S1/S2/S3/S4/S5、claim-latency-task。"
mode: agent
---

# 领取并交付 VibeRemote 低延迟与流畅度优化任务：${input:phase:Task 编号或子切片，如 S1 / S2 / S3 / S3-fec / S3-input / S4 / S5（留空自动从 outline 领下一个未完成任务）}

你是 **VibeRemote CTO**。请按以下 5 步闭环，从 [low-latency-outline.md](../../docs/viberemote/low-latency-outline.md) 读取并完整交付 **「端到端低延迟与流畅度专项优化（Phase 1I）」** 任务：**${input:phase}**（支持单个 Task 如 `S1`–`S5`、多 Task 组合如 `S1+S2`，或子切片如 `S3-fec` / `S3-input`）。

---

## 1. 定向对齐真相源与前置门禁检查（先读再做，绝不越级抢跑）

1. **解析任务范围与前置门禁**：
   - 支持单任务（`S1` / `S2` / `S3` / `S4` / `S5`）、多任务组合（逗号 / 空格 / `+` 分隔）及子切片（如 `S3-fec` 仅交付自适应 `VRF1` FEC、`S3-input` 仅交付加密 `VRI1` 独立高优输入通道）；
   - 参数留空时，依次对照 [low-latency-outline.md](../../docs/viberemote/low-latency-outline.md) 任务全景表与 [roadmap.md](../../docs/viberemote/roadmap.md) `Phase 1I` 自动领取下一个 `[ ]` 未完成任务，并先向用户明确声明所领范围；
   - **严格前置依赖**：
     - 启动 **`S2`** 前，须确认 **`S1`**（macOS 默认纹理渲染与尺寸竞态加固）已完成并通过验收；
     - 启动 **`S3`** 前，须确认 **`P2` / `P3`**（`src/vibe_p2p/` 既有框架与 `KcpTuningProfile::VibeP2p`）已就位；
     - 启动 **`S4`** 前，须确认 **`S3`**（至少 `S3-fec` 双口径丢包指标）已落地；
     - 启动 **`S5`** 前，**强制核验实测门控**：必须确认用户已提供 `S1–S4` 实机数据且证实本地编解码/渲染仍是主瓶颈（`frm > 8 ms`）；若尚未满足，主动停下向用户汇报并建议暂缓，严禁在无实测数据支撑下强推零拷贝重写。
2. **只读本阶段必读文档与实时源码**：
   - 必读：[low-latency-outline.md](../../docs/viberemote/low-latency-outline.md)（对应 Task 节）、[low-latency-spec.md](../../docs/viberemote/low-latency-spec.md)（对应 §2.x 设计与不变量）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)、[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)；
   - 按改动面加读对应 SSOT（只读涉及的层，不多读）：
     - 涉 `src/**` / `libs/scrap/**` / `libs/base/**` → [rust-macos.instructions.md](../instructions/rust-macos.instructions.md)；
     - 涉 `flutter/**` → [flutter-apple.instructions.md](../instructions/flutter-apple.instructions.md) 与 [macos-ui-spec.md](../../docs/viberemote/design/macos-ui-spec.md)；
     - 涉 `S3` / `S4` 链路与诊断契约 → [p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)；涉任何中继部署文档 → [aliyun-resource-spec.md](../../docs/viberemote/infra/aliyun-resource-spec.md)。
   - **Just-In-Time 核对实时源码**（绝不凭记忆猜接口）：按 `low-latency-outline.md` 对应 Task 的「动手前必读源码」列表逐一核对当前实现后再落方案。

---

## 2. 严守低延迟专项七大红线与最小必要角色编排

### 2.1 七条不可突破红线（逐条落实）

1. **零改动 `libs/hbb_common` 子模块 & 零新增 FRB 导出（P0）**：
   - **绝不修改 `libs/hbb_common` 子模块**，**绝不 fork/魔改 `kcp-sys`**；所有 FEC、独立输入通道、QoS 与选路逻辑收敛在 `src/vibe_p2p/` 与 `src/kcp_stream.rs`；
   - **严禁**向 `src/flutter_ffi.rs` 新增 FRB 函数或运行 `flutter_rust_bridge_codegen`；跨层选项与遥测全部复用既有 `OptionMessage` / `LocalConfig` / `Config` / `update_quality_status` / `main_get_common` / `main_set_common`。
2. **阿里云三项目零侵入硬隔离 & 公开 Fork 零泄密（P0）**：
   - `S1`–`S5` **严禁触碰**既有杭州 ECS 上的 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`），不新增容器或宿主机端口；
   - 变更 diff、测试样本与文档中 **0 真实公网 IP、0 真实主域后缀、0 设备 ID、0 密码/Token/私钥**；诊断与日志一律预脱敏。
3. **端到端加密、防重放与零信任不变量（P0 · `S3`/`S4` 必守）**：
   - `VRF1` FEC 仅包裹经 RustDesk NaCl E2EE 加密后的 KCP UDP 报文，绝不降低加密强度，且收端强制有界组缓冲（≤ 32 组）与参数边界校验防 DoS/OOM；
   - `VRI1` 独立输入通道**严禁明文发包**：仅在 `secure_connection` 双向公钥验签完成后激活，派生独立 AEAD 密钥与方向域 tag，强制 64-bit 滑动防重放窗口；`KeyEvent`/点击双发必须按 `seq` 幂等去重且具备防粘键（no stuck keys）保障；
   - `S4` 备选中继主动探测严格遵守 `P3` SSRF 白名单（仅允许探测本机显式配置的 `vibe-backup-relay-server`）。
4. **macOS 坐标精确性、HiDPI 还原与渲染逃生不变量（P0 · `S1`/`S2`/`S5` 必守）**：
   - `S1` 必须保留 `use-texture-render = "N"` 显式软渲染回退路径，并保证切分辨率/切屏/独立窗/热切无黑屏与纹理指针泄漏；
   - `S2` 采集缩放**严禁调用 `CGConfigureDisplayMode` 修改系统物理显示模式**或污染 `CHANGED_RESOLUTIONS`，必须原子维持 `DisplayInfo.width / DisplayInfo.scale == logical_width` 与 `origin (x, y)` 逻辑坐标不变，确保鼠标点击/拖拽/选字 0 偏移；
   - `S5` 所有 `CVPixelBufferRef` / `IOSurfaceRef` 必须严格 RAII 配对 `CFRetain`/`CFRelease`，VP9 4:4:4 与硬件异常无缝回退 `S1` 路径。
5. **100% 向后兼容 & 防「负优化」滞回（P1）**：
   - `kcp_fec_v1`、`input_fastpath_v1` 均通过 `/api/vr/signal` `capabilities` 双向协商，未声明能力的旧版对端 100% 走原纯 KCP 单流互通；
   - `S4` 路径切换必须具备综合打分、`≥ 60s` 冷却与 `10s` 恢复滞回，严禁把健康低延迟备选中继负优化切入高丢包 P2P，严禁 P2P ↔ Relay 乒乓抖动。
6. **Rust / Tokio 纪律与最小侵入性**：
   - 严守 `AGENTS.md`：生产代码零 `unwrap()`/`expect()`（测试/锁中毒除外）、零持锁跨 `.await`、零异步内 `block_on`/`std::thread::sleep`、每包/每帧路径严禁无节流 `debug!` 以上日志（仅用 `log::trace!` 或 `throttled_log!`）；
   - 新逻辑收敛至模块自身，共享文件只留薄钩子，非 macOS 路径与 `feature off` 路径 0 回归。
7. **Apple-only、双语零硬编码中文 & 零每帧 `BackdropFilter`**：
   - 任何新增 Flutter 文案必须双语接入 `VibeL10n` 并通过 `vibe_l10n_guard_test.dart`；任何远控弹层/卡片严禁 `BackdropFilter` 并通过 `vibe_legacy_ui_guard_test.dart`。

### 2.2 按 Task 最小必要角色编排（先锁契约、再分互不重叠文件边界）

- **开工前由 CTO 锁死跨层契约**：冻结本 Task 涉及的配置键（若有）、`capabilities` 字段、`update_quality_status` / 诊断快照增量 JSON 键，再派发实现。
- **`S1`（macOS 默认纹理渲染）**：`Senior Client Engineer`（`desktop_render_texture.dart` / `remote_page.dart` / `model.dart` 与测试）+ `Senior Core Engineer`（`src/ui_interface.rs` / `src/flutter.rs` / `src/client.rs` 竞态加固与单测）；小改动可由单人闭环。
- **`S2`（5K 智能采集缩放与低拷贝）**：`Senior Core Engineer`（`libs/scrap/src/quartz/`、`libs/scrap/src/common/quartz.rs`、`src/server/{video_service,display_service,video_qos}.rs`）+ `Senior Client Engineer`（`vibe_quality.dart`、`vibe_quality_panel.dart` 双语轻量选项与测试）。
- **`S3`（自适应 FEC + 独立高优输入）**：`Senior Core Engineer` 主导 `src/vibe_p2p/{fec,fast_input,signaling,punch,upgrade,diag}.rs`、`src/kcp_stream.rs`、`src/client/io_loop.rs`、`src/server/connection.rs`；`Senior Client Engineer`（或 CTO 收口）做诊断卡残余丢包轻量展示。
- **`S4`（质量感知智能选路与多网卡卫生）**：`Senior Core Engineer`（`src/vibe_p2p/{qos,upgrade,nat_probe,diag}.rs`、`src/client.rs`）+ `Senior Client Engineer`（`vibe_p2p_diagnostics_card.dart` 并排对比与一键切换）。
- **`S5`（零拷贝硬件管线 · 门控后）**：`Senior Core Engineer` + `Senior Client Engineer` 并行推进原生 Objective-C++/Metal 与 Flutter Texture 桥接。

---

## 3. 编码与分层测试门禁

按本次实际改动面运行最小覆盖集合并全部通过（绝不删改无关既有测试绕过失败）：

1. **Rust 核心测试（涉 `src/**` / `libs/scrap/**` 必跑）**：
   - `cargo test --offline --lib`（覆盖对应 Task 的全部核心逻辑与高危负例：如 `S1` 默认/逃生回退与尺寸竞态、`S2` 5K→2K 坐标不变量与静止帧保活、`S3` 3–5% 丢包仿真 FEC ≥90% 恢复/畸形包防 DoS/`VRI1` 防重放与防篡改与视频阻塞下 `<20ms` 输入送达、`S4` 综合评分/防乒乓滞回/防负优化热切/SSRF 白名单/虚拟 TUN 过滤）；
   - 涉 `libs/scrap/**` 时加跑 `cargo test --offline -p scrap`；涉 `libs/base/**` 时加跑 `cargo test --offline -p base`；
   - `cargo check --offline --bin service`（验证后台服务目标编译零错误）。
2. **Flutter 客户端测试（涉 `flutter/**` 必跑）**：
   - `flutter analyze --no-pub`（新增文件 0 issues，修改文件 0 errors / 0 warnings）；
   - `flutter test --no-pub`（包含新增单测/Widget 测及 `vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 双防回退门禁）。
3. **macOS Release 集成验证（建议在 `S1`/`S2`/`S5` 结束时执行）**：
   - `./scripts/build-macos-dev.sh --release --test` 确认 `VibeRemote.app` 完整编签通过。
4. **公开 Fork 防泄密自查**：对 `git diff` 与未跟踪新文件核验 0 真实公网 IP、域名后缀、设备 ID、密码、Token 或私钥残留。

---

## 4. 回归面收敛与 1+1 评审闭环

1. **强制回归面最小化复查**（遵守 `AGENTS.md` Mandatory regression-surface check）：逐文件复核既有代码改动，回退非必需重构，确保「特性关闭 / 旧版对端 / 非 macOS」100% 走原路径。
2. **1 + 1 评审治理**（遵守 [CTO Review Governance](../agents/cto.agent.md#review-governance反内卷与-kiss-守门) 与 [code-review](../skills/code-review/SKILL.md)）：
   - **`S3`**（涉自定义 wire 协议、AEAD 加密通道与防 DoS）、**`S4`**（涉自动路由滞回与 SSRF 防护）、**`S5`**（涉 Objective-C++/Metal 底层内存管理）**必须**委派 **VibeRemote Architect** 做 1 轮只读主审（委派时声明「允许且鼓励输出 `0 发现 / APPROVE`，严禁凑数」）；
   - 最多 1 轮主审 + 1 轮整改复核，0 P0 且真实缺陷清零即果断结项。

---

## 5. 留痕与诚实交付

1. 同步更新 [roadmap.md](../../docs/viberemote/roadmap.md)（`Phase 1I` 对应 Task 状态与精简结果摘要）及 [low-latency-outline.md](../../docs/viberemote/low-latency-outline.md) 任务全景表状态；如经用户确认调整设计口径，同步回填 [low-latency-spec.md](../../docs/viberemote/low-latency-spec.md)（绝不把排错流水账写入 Spec）。
2. 向用户输出简洁交付摘要，严格区分 **三层证据边界**：
   - **自动化测试与静态门禁**：逐条列出实际执行的命令与通过结果；
   - **回归面声明**：明确列出修改了哪些既有文件与既有运行时路径，以及每处改动的必要性；
   - **未验证边界与双 Mac 真机 A/B 实测清单**：对照 `low-latency-outline.md` 如实列出尚待双 Mac 真机（含 5K Retina 屏与跨国晚高峰链路）验证的定量指标与交互场景。
3. ⛔ **全程禁止执行 `git add` / `git commit` / `git push`、任何阿里云 `--apply` 线上变更命令或 TestFlight 上传命令**。
