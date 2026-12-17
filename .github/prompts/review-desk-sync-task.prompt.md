---
description: "独立只读深度审查 VibeRemote 跨 Mac「联动作息（Desk Sync：一键锁全桌 / 同步午休 / 同步勿扰）」专项交付（Phase 1M：D0 / D1 / D2 / D3 / D4 / D5）：按第一性原理 × VibeRemote 7 大红线 × code-review 过滤门核验 D0 Figma 视觉与规格一致性 / 零改 hbb_common / 零新增 FRB / 零改 deploy 与阿里云三项目隔离 / 零敏感信息（含 WoL MAC 零入日志） / 运行时 dlopen SACLockScreenImmediate 零私有符号硬链接 / 多源音频静音位掩码仲裁器与隐私屏退屏零闪响 / atexit 无锁恢复 / 三重防回声环路与 ActiveRemote 锁屏前切回本地 / 官方 Shortcuts 幂等勿扰与防忘关定时 / 电源护电门禁与防劣化跑分，不修改代码、不凑数。Use when: 审查联动作息任务、审查 Desk Sync 任务、独立复审 D0/D1/D2/D3/D4/D5、review-desk-sync-task。"
mode: agent
---

# 独立只读审查 VibeRemote 联动作息专项任务：${input:phase:Task 编号或子切片，如 D0 / D1 / D2 / D3 / D4 / D5（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「跨 Mac 联动作息（Desk Sync · Phase 1M）」** 研发任务 **${input:phase}**（兼容单任务 `D0`–`D5`、组合或子切片；留空时按 `git status` / `git diff` 自动识别改动范围）的全部改动（含新增未跟踪文件与 `D0` Figma 画板截图）执行一次严格、**只读**的第一性原理深度审查（⛔ **绝不修改任何代码、Figma 画板或文档，绝不执行 `git add / commit / push` 或任何 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格与大纲**：
   - 必读：[spec.md](../../docs/viberemote/desk-sync/spec.md)、[ui-ux-spec.md](../../docs/viberemote/desk-sync/ui-ux-spec.md)（涉 UI/Swift）、[outline.md](../../docs/viberemote/desk-sync/outline.md)、[research.md](../../docs/viberemote/desk-sync/research.md)、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)、[anti-regression-benchmark-spec.md](../../docs/viberemote/anti-regression-benchmark-spec.md)（涉 `D2`），并按改动面加读 [Rust & macOS 规范](../instructions/rust-macos.instructions.md) 与 [Flutter Apple 规范](../instructions/flutter-apple.instructions.md)。
2. **源码归属核对**：仅审查本次 diff 及新增文件引入的问题，严禁把未触碰的既有历史代码算作本次阻断发现。
3. **只读实证校验**：可执行只读校验命令核实（`git status` / `git diff` 秘密扫描、`git submodule status`、`nm -u` 私有符号扫描、`cargo test --offline --lib`、`cargo test --offline -p base`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub` 及 `D2` 时的 `--l1 --compare` 跑分复核），绝不改文件。

---

## 二、重点审查维度（第一性原理 × 联动作息专项红线）

### 1. 工程硬边界、阿里云零侵入与防泄密（P0 · 最先查）
- `libs/hbb_common` 是否 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- `deploy/**` 是否 0 改动、0 触碰 `YangLao` 与 `SunnyNest (CIT)`？
- diff、测试、脚本与文档是否 0 真实内网/公网 IP、0 真实 MAC、0 密码/Token/私钥？可选 WoL 的对端 MAC 是否绝未出现在任何日志、Toast 或诊断报告中？
- 是否绝未存储/缓存/注入用户系统登录密码，且绝未索要 Full Disk Access 或修改 `~/Library/DoNotDisturb/DB/`？
- 普通视频远控、`Input Share` 鼠标/拖拽热路径、非 macOS 与旧版对端（`<= 1.5.29`）是否 100% 零回归？

### 1.5 `D0` · Figma 先行画板与规格一致性（涉 `D0` 必查）
- 4 块画板（`D01`/`D01-Dark`、`D02`/`D02-Dark`）是否完整写入 `WGLm5izQ0rOEUII8ELFRd2` `Section 05` 且零遮挡既有 `Section 01`–`04`？
- 是否 100% 复用 `VibeGlass` Light/Dark 语义变量、逐张经 `get_screenshot` 无文字裁切/元素重叠、0 真实 IP/敏感信息？
- 是否完整覆写并对齐 `ui-ux-spec.md` §3（复用 `V-Prism` `NSStatusItem` 菜单栏快捷区与会议倒计时态、5 态顶部轻胶囊、设置卡全部开关/方向/热键、3 秒快捷指令引导弹层），且 `node-id` 索引已回填 `ui-ux-spec.md` 与 `macos-ui-spec.md`？

### 2. `D1` · 多源静音仲裁器与 macOS 原生作息原语（涉 `D1` 必查 · 极高危）
- **三源静音不变量（P0）**：`AudioMuteArbiter` 是否严格以位掩码（`PRIVACY | LOCK_SYNC | MEETING`）维护**唯一一份** `MacAudioMuteSnapshot`？是否杜绝二次静音覆写快照导致永不恢复？原本已静音（`was_muted == 1`）在任意交叉 `acquire`/`release` 后是否永不误开声？
- **隐私屏退屏与锁屏衔接（P0）**：锁屏流程是否严格保证「先占 `MUTE_OWNER_LOCK_SYNC` → 再退隐私屏 → 再锁屏」，彻底消除退屏恢复静音带来的瞬间外放闪响？原有 `privacy_mode::macos` 单测与锁屏/异常断连恢复是否 0 回归？
- **`atexit` 与叶锁安全（P0）**：`atexit` 静默恢复是否严格无 `NSLog`、无 `dispatch_sync`、无锁反转死锁（`try_lock`）？
- **零私有符号硬链接（P0）**：`SACLockScreenImmediate` 是否通过运行时 `dlopen` + `dlsym` 解析且 Release 二进制 `nm -u` 确认无私有未定义符号？解析失败时回退 `⌃⌘Q` 前是否先释放可能卡住的修饰键？
- **非阻塞回调（P1）**：`NSDistributedNotificationCenter` 回调是否仅做轻量转发、绝不阻塞 AppKit 主线程？

### 3. `D2` · 双向协议、三重防环路、双进程 IPC 与防锁死（涉 `D2` 必查 · 极高危）
- **三重防环路完备性（P0）**：`seen_event_ids` 去重、`hops >= 1` 禁转发、分动作单调时钟抑制窗（锁屏/解锁/勿扰）是否覆盖全部系统通知与远端指令组合？是否存在任一路径导致双机锁屏/解锁/勿扰乒乓风暴？
- **`ActiveRemote` 锁屏防锁死（P0）**：主控端处于 Input Share `ActiveRemote` 态时触发 `LOCK_DESK`/`LUNCH_BREAK`，是否确保先切回 `ActiveLocal`（恢复光标关联 + 停止 `CGEventTap` 吞键 + 释放远端修饰键）再执行本机锁屏？`macos_kvm.mm` 拦截 Desk Sync 热键时是否仍严格 O(1) 无锁、无分配？
- **先发再锁有界性（P1）**：主动锁全桌等待 `DESK_SYNC_ACK` 是否有严格 `180 ms` 硬上限，在断网/对端离线/对端旧版时不阻塞本机锁屏？
- **双进程一致与权限门禁（P0/P1）**：`connection.rs` 处理 `KvmControl::DeskSync` 是否校验已鉴权连接且遵守本机 `direction`（`send_only`/`off` 拒绝执行远端指令）？GUI ↔ `--server` 是否严格单发送权避免同一动作发两次？
- **防劣化门禁（P0）**：因触及 `connection.rs`，是否已运行 `--l1 --compare docs/viberemote/benchmarks/baseline-v1.5.28+96.json` 且返回 **`exit 0`**？

### 4. `D3` · Shortcuts 勿扰执行器与防忘关定时（涉 `D3` 必查）
- **并发乱序与超时防护（P0/P1）**：连续快速按 `⌃⌥M` 时，Latest-Wins 单飞串行队列是否避免多个 `/usr/bin/shortcuts run` 子进程并发竞态导致最终状态与 UI 反相？外部进程是否有 `<= 5s` 强超时与子进程回收（无僵尸进程）且绝不在 Tokio 异步线程同步阻塞？
- **显式幂等与降级（P1）**：是否严格采用显式 `On` / `Off` 双指令（非 `Toggle`）？本机未安装快捷指令时是否 100% 保证 CoreAudio 静音立即生效并返回结构化 `dnd_shortcut_missing`？
- **预签名构建 Hygiene（P1）**：`scripts/build-desk-sync-shortcuts.sh` 是否过 `bash -n`/`shellcheck` 且产出的 `.shortcut` 不含任何开发者私钥或敏感信息？
- **防忘关双端兜底（P1）**：发起端倒计时到期是否双端退出，且接收端在断网时是否仍按 `auto_end_secs + 15s` 本地安全兜底退出静音与勿扰？

### 5. `D4` · 菜单栏、设置卡、零权限热键与轻胶囊（涉 `D4` 必查）
- **菜单栏与双语/性能门禁（P0/P1）**：是否严格复用既有 `NSStatusItem`（不新增第二个顶栏图标，且跳过 `--cm` 子进程）？顶部 `34px` 轻胶囊与引导弹层是否 **0 `BackdropFilter`**、点击穿透 `ignoresMouseEvents = true`、在主线程操作 AppKit，并通过 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`？
- **全局热键安全与冲突（P1）**：`Carbon` `RegisterEventHotKey` 在更新/关闭/退出时是否完整 `UnregisterEventHotKey` 无泄漏？录键器是否禁止覆盖 `⌃⌥⌘Esc` 与 `⌃⌘Q`？单机无联机 Mac 时按 `⌃⌥M`/`⌃⌥L` 是否优雅对本机生效不报错？

### 6. `D5` · 同步午休熄屏、护电保活与可选 WoL（涉 `D5` 必查）
- **护电与不阻睡安全（P0）**：`IOPMAssertion` 是否仅用 `PreventUserIdleSystemSleep`（允许熄屏）？电池态/电量 `< 20%`/超时/解锁/`Drop`/`atexit` 是否 100% `IOPMAssertionRelease`？`pmset displaysleepnow` 是否异步有界执行且不卡主线程？
- **WoL 最小面与安全（P0/P1）**：默认是否关闭？仅采集有线 Ethernet 网卡 MAC？非法/全零/广播 MAC 是否被拒绝？102 字节 Magic Packet 构造与脱敏 `Debug` 是否有单测且 0 明文 MAC 落日志？

---

## 三、审查纪律与输出要求

- 严格执行 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**；
- **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁凑数**；
- 按固定 4 段输出：① 审查总结（结论、Task 与回归面）；② 红线核验矩阵；③ 证据边界表（已执行的只读命令 vs 待双 Mac 真机实测边界）；④ 发现明细（按 P0 → P1 → P2 排序，无发现则直出干净 `APPROVE`）。
