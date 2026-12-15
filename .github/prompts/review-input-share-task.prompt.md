---
description: "独立只读深度审查 VibeRemote 跨 Mac「键鼠共享（Input Share / 软件 KVM）」专项交付（Phase 1L：K0 / K1 / K2 / K3 / K4 / K5 / K6）：按第一性原理 × VibeRemote 7 大红线 × code-review 过滤门核验 K0 Figma 视觉与规格一致性 / 零改 hbb_common / 零新增 FRB / 零改 deploy 与阿里云三项目隔离 / 零视频会话与多屏矩形无回中移动 / Magic Mouse 滚动符号 / CGEventTap 防锁死硬逃逸与四重恢复 / 跨边缘文件拖拽路径安全与 NSDraggingSession 生命周期 / bridge0 雷雳网桥白名单与 WMM / 防劣化跑分门禁，不修改代码、不凑数。Use when: 审查键鼠共享任务、审查 KVM 任务、独立复审 K0/K1/K2/K3/K4/K5/K6、review-input-share-task。"
mode: agent
---

# 独立只读审查 VibeRemote 键鼠共享专项任务：${input:phase:Task 编号或子切片，如 K0 / K1 / K2 / K3 / K4 / K5 / K6（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「跨 Mac 键鼠共享（Input Share · Phase 1L）」** 研发任务 **${input:phase}**（兼容单任务 `K0`–`K6`、组合或子切片；留空时按 `git status` / `git diff` 自动识别改动范围）的全部改动（含新增未跟踪文件与 `K0` Figma 画板截图）执行一次严格、**只读**的第一性原理深度审查（⛔ **绝不修改任何代码、Figma 画板或文档，绝不执行 `git add / commit / push` 或任何 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格与大纲**：
   - 必读：[spec.md](../../docs/viberemote/input-share/spec.md)、[ui-ux-spec.md](../../docs/viberemote/input-share/ui-ux-spec.md)（涉 UI/Swift）、[outline.md](../../docs/viberemote/input-share/outline.md)、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)、[anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)（涉 `K1`/`K5`），并按改动面加读 [Rust & macOS 规范](../instructions/rust-macos.instructions.md) 与 [Flutter Apple 规范](../instructions/flutter-apple.instructions.md)。
2. **源码归属核对**：仅审查本次 diff 及新增文件引入的问题，严禁把未触碰的既有历史代码算作本次阻断发现。
3. **只读实证校验**：可执行只读校验命令核实（`git status` / `git diff` 秘密扫描、`git submodule status`、`cargo test --offline --lib`、`cargo test --offline -p base`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub` 及必要时的 `--l1 --compare` 跑分复核），绝不改文件。

---

## 二、重点审查维度（第一性原理 × 键鼠共享专项红线）

### 1. 工程硬边界、阿里云零侵入与防泄密（P0 · 最先查）
- `libs/hbb_common` 是否 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- `deploy/**` 是否 0 改动、0 触碰 `YangLao` 与 `SunnyNest (CIT)`？
- diff、测试与文档是否 0 真实内网/公网 IP、0 MAC、0 密码/Token/私钥？日志是否绝不输出剪贴板明文或拖拽文件内容？
- 普通视频远控（`disable_video != Yes`）、非 macOS 与旧版对端路径是否 100% 零回归？

### 1.5 `K0` · Figma 先行画板与规格一致性（涉 `K0` 必查）
- 6 块画板（`K01`/`K01-Dark`、`K02`/`K02-Dark`、`K03`/`K03-Dark`）是否完整写入 `WGLm5izQ0rOEUII8ELFRd2` `Section 04` 且零遮挡既有 `M01`–`M06`/`L01`–`L04`？
- 是否复用 `VibeGlass` Light/Dark 语义变量、逐张经 `get_screenshot` 无文字截断/元素重叠、0 真实内网/公网 IP 或敏感信息？
- 是否完整覆写并对齐 `ui-ux-spec.md` §3（工作台 3 态、复用 `V-Prism` `NSStatusItem`、2 屏×2 屏摆位与 60px 死区、固定 `⌃⌥⌘Esc` 逃逸、3px 呼吸光带、跨边拖入 AI Chatbox 与大文件进度条），且 `node-id` 索引已回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`？

### 2. `K1` · 零视频会话、多屏几何与 Magic Mouse 滚动（涉 `K1` 必查）
- **零视频/零音频彻底性（P1）**：`OptionMessage.disable_video = Yes` 下，`connection.rs` 是否彻底跳过 `video_service` / `VIDEO_QOS` / `audio_service` 订阅与录屏权限检查，同时正常保留 `input_service`、`clipboard_service`、`Cliprdr`、`PeerInfo` 与 `VRI1`？
- **FPS 回中彻底隔离（P0）**：`MOUSE_TYPE_KVM_RELATIVE` 是否完全绕开 `enigo::mouse_move_relative` 的 5%/50px 边缘回中逻辑？L 型错位多屏与负坐标原点下光标是否会卡死在凹角或被非法裁剪？
- **本机内缝与死区数学（P1）**：两块紧邻显示器的内部接缝是否 100% 不误切？四角死区在小屏上是否夹紧防吞没？Magic Mouse 像素滚动与 `ScrollPhase`/`MomentumPhase` 符号方向是否与原生一致？

### 3. `K2` · `CGEventTap` 本地防锁死与实时安全（涉 `K2` 必查 · 极高危）
- **本地硬逃逸不可绕过（P0）**：`⌃⌥⌘Esc` 与 3×`Esc` 是否在 `CGEventTap` 回调最顶部硬放行？即使 Rust 后台通道已满、对端卡死或 `ActiveRemote` 锁死状态，按下逃逸键能否在本地毫秒级恢复 `CGAssociateMouseAndMouseCursorPosition(true)` + 显示光标？
- **四重异常恢复（P0）**：对端断网/进程崩溃、心跳 `> 1500ms` 超时、`kCGEventTapDisabledByTimeout` 持续失败、`KvmEngine::drop` 与 `atexit` 钩子，是否均 100% 释放光标且无锁/无信号处理器死锁？切回本机或断连时是否向对端发送 `release_device_modifiers()` 防卡键？
- **回调实时性（P0/P1）**：`CGEventTap` 回调内是否存在阻塞锁、网络 I/O、内存高频分配或未节流日志导致 macOS 频繁禁用 EventTap？独立 `CFRunLoop` 线程退出时是否干净释放 `CFMachPort` / `CFRunLoopSource` 无泄漏？

### 4. `K3` · 工作台、多屏摆位、菜单栏与边缘光带（涉 `K3` 必查）
- **双语与性能门禁（P0/P1）**：是否 100% 走 `VibeL10n` 并通过 `vibe_l10n_guard_test.dart`？原生边缘呼吸边线、切换胶囊与 Flutter 弹层是否 0 `BackdropFilter` 且通过 `vibe_legacy_ui_guard_test.dart`？
- **原生 Swift 安全（P0/P1）**：是否严格复用 `C6` 既有 `NSStatusItem`（不产生双图标）？边缘光带 `NSWindow` 是否在主线程创建/销毁、`ignoresMouseEvents = true` 不拦截屏幕边缘点击、正确过滤 `--cm` 子进程？
- **逃逸键保护与权限文案（P1）**：快捷键录键器是否禁止覆盖 `⌃⌥⌘Esc`？权限引导是否绝不误报要求被控端开启录屏权限？

### 5. `K4` · 跨边缘原生文件拖拽安全与生命周期（涉 `K4` 必查 · 极高危）
- **路径穿越与防 DoS 安全（P0）**：接收端临时目录是否锁定在 `~/Library/Caches/VibeRemote/KvmDrop/<uuid>/`（`0700`）？对 `sanitized_name` 与递归子路径是否严格防御 `..`、绝对路径、NUL/控制字符、symlink 逃逸与重名覆盖？文件数量与总字节数是否有硬上限且内存流式落盘不 OOM？
- **源端零误损（P0）**：检测到拖拽撞边后取消源端本地拖拽（如合成 `Esc`），是否确保不会误将源端文件移动/删除/丢到桌面？
- **目标端 `NSDraggingSession` 与清理（P1）**：`1×1` 透明 `NSPanel` 在拖拽完成、按 `Esc` 取消、反悔拖回原边或中途断连时是否 100% 销毁不留幽灵浮窗拦截点击？投递成功后的临时文件是否采用延迟清理（避免 AI Agent Chatbox 异步读文件失败）并在下次启动清扫过期目录？

### 6. `K5` · 雷雳网桥 `bridge0`、WMM 与唤醒重连（涉 `K5` 必查）
- **`bridge0` 隔离与防误判（P0/P1）**：白名单是否严格限定 macOS 且验证为活跃物理承载的 Thunderbolt `bridge0`（空 `bridge0`、`vboxnet`/`vmnet`/`docker`/`utun` 等仍被严格拒绝）？非 macOS 逻辑是否 0 改动？
- **WMM 与防劣化门禁（P0）**：`SO_NET_SERVICE_TYPE` 失败时是否优雅回退不阻断建连？触及 `nat_probe.rs` / `fast_input.rs` / `connection.rs` 时是否已跑 `--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 且为 **`exit 0`**？
- **唤醒防风暴（P1）**：休眠/合盖重连是否立即退回 `ActiveLocal` 保底，并具备有界指数退避与去重防打爆 `vr/api` 限流？

### 7. `K6` · 精修与进度条（涉 `K6` 必查）
- 滚轮倍率、死区与延迟参数是否做合法边界夹紧（防 0/负值/过大值导致无法切回或滚动失控）？大文件进度浮条是否 0 `BackdropFilter`、非抢焦且点击取消能真实中止传输与清理半成品文件？

---

## 三、审查纪律与输出要求

- 严格执行 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**；
- **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁凑数**；
- 按固定 4 段输出：① 审查总结（结论、Task 与回归面）；② 红线核验矩阵；③ 证据边界表（已执行的只读命令 vs 待双 Mac 真机实测边界）；④ 发现明细（按 P0 → P1 → P2 排序，无发现则直出干净 `APPROVE`）。
