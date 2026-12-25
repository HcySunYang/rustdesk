---
description: "通用独立只读深度审查 VibeRemote 任意研发任务或当前改动：基于第一性原理 × VibeRemote 7 大红线 × code-review 过滤门，对照 docs/viberemote/outline.md、docs/viberemote/roadmap.md 及任务关联 Spec 执行只读核查，不改代码、不凑数、支持 0 发现直接 APPROVE。Use when: 审查任务、代码审查、review-task、独立复审任意 Phase/Task（如 IOS-1 / IOS-2 / IOS-4 / IOS-8 等）。"
mode: agent
---

# 通用独立只读审查 VibeRemote 研发任务：${input:task:Task 编号或子切片，如 IOS-1 / IOS-2 / IOS-4 / IOS-8（留空按 git status / git diff 自动识别改动范围）}

请使用 [code-review](../skills/code-review/SKILL.md) 对 VibeRemote 任务 **${input:task}**（留空时按 `git status` / `git diff` 自动识别改动范围与关联 Task）的全部改动（含新增未跟踪文件）执行一次严格、**只读**的第一性原理深度审查（⛔ **绝不修改任何代码或文档，绝不执行 `git add / commit / push` 或任何 `--apply` 命令**）。

---

## 一、审查基准

1. **定位任务规格与大纲**：
   - 必读：[outline.md](../../docs/viberemote/outline.md)（对应 Task 的锁定契约、文件边界与 DoD）、任务关联 Spec、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)；
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)，按改动面加读 [Rust & macOS 规范](../instructions/rust-macos.instructions.md)、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)、[阿里云隔离规范](../../docs/viberemote/infra/aliyun-resource-spec.md) 与 [防劣化跑分基准](../../docs/viberemote/anti-regression-benchmark-spec.md)。
2. **源码归属核对**：仅审查本次 diff 与新增文件引入的问题，严禁把未触碰的既有历史代码列为本次阻断发现。
3. **只读实证校验**：可按改动面运行只读检查（`git status`/`git diff` 秘密扫描、`git submodule status`、定向 `cargo test`/`cargo check`、`flutter analyze`/`flutter test` 及适用时的防劣化跑分对比），绝不改动工作区。

---

## 二、重点审查维度（第一性原理 × VibeRemote 7 大红线）

1. **公开 Fork 零泄密 & 阿里云双项目零侵入（P0 · 最先查）**：
   - diff、测试、脚本、日志、配置模板中是否 0 真实 IP、云实例 ID、主域名凭据、密码、Token、私钥或 `.p8`？
   - 若涉及 `deploy/**` 或网络服务，是否 100% 零触碰 `YangLao` 与 `SunnyNest (CIT)` 且无全局 `docker prune`？
2. **底座最小侵入与契约一致性（P0/P1）**：
   - `libs/hbb_common` 是否 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？是否避免引入不必要的新依赖？
   - 改动是否严格收敛在 `outline.md` 锁定的文件边界与跨层契约内？未启用新特性或关闭逃生开关时，是否 100% 保留原有代码路径零回归？
3. **并发、内存、生命周期与安全边界（P0/P1）**：
   - Rust：0 生产 `unwrap()`/`expect()`、0 持锁跨 `.await`、0 异步阻塞、高频路径 0 无节流日志；
   - macOS & iOS Native（ObjC++ / Swift / Metal / PiP）：`CVPixelBuffer` / `IOSurface` / `MTLTexture` / `VT*Session` / `NSWindow` & `UIView` / `AVSampleBufferDisplayLayer` / `AVPictureInPictureController` / `NWPathMonitor` 观察者与线程安全是否无泄漏、无野指针、无主线程阻塞、后台切入 PiP 是否暂停 Flutter 渲染防 GPU 崩、窗口关闭与睡眠/前后台切换可干净恢复？
   - 安全与隐私：鉴权/加密是否 fail-closed？隐私屏/锁屏/HiDPI/热键是否有异常退出兜底恢复与本地逃逸？iOS `Info.plist` 是否严守 ATS（0 `NSAllowsArbitraryLoads`）、最小 entitlements、应用内 `SFSafariViewController` 是否仅放行 `127.0.0.1` / `https://` 白名单、端口转发是否严格绑定 `127.0.0.1`？
4. **性能与画质防劣化门禁（涉性能敏感面 P0）**：
   - 凡触及传输、队列、拥塞控制、采集、编解码、缩放、渲染或高频输入，是否按 `outline.md` 要求运行了对应层防劣化跑分并返回 **`exit 0`（`ALL GATES PASS`）**？是否未擅自覆盖锁定基线或放宽门禁？
5. **Flutter Apple 视觉与交互红线（涉 `flutter/**` 必查）**：
   - 是否 100% 双语走 `VibeL10n` 且过 `vibe_l10n_guard_test.dart`？
   - 是否严禁引入每帧 `BackdropFilter` 且过 `vibe_legacy_ui_guard_test.dart`？多窗/多 Tab/回退态是否存在穿透、黑屏或输入焦点丢失？

---

## 三、审查纪律与输出要求

- 严格执行 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**（不报假想敌、风格洁癖或需要复杂新状态的罕见边界）；
- **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁为完成任务而凑 P2 建议**；
- 严格遵循 `1 轮主审 + 1 轮整改复核` 收敛上限；
- 按固定 4 段输出：
  1. **审查总结**（结论 `APPROVE` / `REQUEST CHANGES`、任务范围与回归面评估）；
  2. **红线核验矩阵**（逐条给出 PASS / N/A / FAIL）；
  3. **证据边界表**（已执行的只读校验命令、防劣化结果 vs 未覆盖的真机/实网边界）；
  4. **发现明细**（按 P0 → P1 → P2 排序，逐项给精准文件路径、行号、触发链路、后果与最小修复建议；无发现则直接输出干净 `APPROVE`）。
