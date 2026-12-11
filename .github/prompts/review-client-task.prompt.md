---
description: "独立只读深度审查 VibeRemote macOS 客户端极致化与超越 UU 远程专项交付（Phase 1J：C1 / C2 / C3 / C4 / C5 / C6 / C7）：按第一性原理 × VibeRemote 6 大红线 × code-review 过滤门核验零改 hbb_common / 零新增 FRB / 零改 deploy 与阿里云三项目隔离 / P3 色彩与 LaunchDaemon / VRI1×VideoQoS 与 FEC Pacing / 弱中继反压解耦 / 真零拷贝判静与码率解锁 / 连续触控板与 CapsLock 逃逸安全 / 桌面直拖与菜单栏唤醒 / CGVirtualDisplay 私有 API 容错与防残留，不修改代码、不凑数。Use when: 审查客户端极致化任务、审查超越 UU 任务、独立复审 C1/C2/C3/C4/C5/C6/C7、review-client-task。"
mode: agent
---

# 独立只读审查 VibeRemote 客户端极致化任务：${input:phase:Task 编号或子切片，如 C1 / C2 / C3 / C4 / C5 / C6 / C7（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「macOS 客户端极致化与超越 UU 远程专项（Phase 1J）」** 研发任务 **${input:phase}**（兼容单任务 `C1`–`C7`、组合或子切片；若留空，先按工作区 `git status` / `git diff` 自动识别当前改动对应的 Task 与文件范围）的全部代码改动（含新增未跟踪文件）做一次严格、**只读**的第一性原理深度审查（⛔ **不要修改任何代码或文档，不要执行 `git add / commit / push`，不要执行任何阿里云 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格、大纲与路线图**：
   - 必读：[client-excellence-spec.md](../../docs/viberemote/client-excellence-spec.md)（架构设计、源码根因、硬红线与 Non-Goals）、[client-excellence-outline.md](../../docs/viberemote/client-excellence-outline.md)（任务范围与 DoD）、[roadmap.md](../../docs/viberemote/roadmap.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)，并按实际改动面加读：[Rust & macOS 规范](../instructions/rust-macos.instructions.md)（涉 `src/**` / `libs/**`）、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)（涉 `flutter/**`）、[low-latency-spec.md](../../docs/viberemote/low-latency-spec.md) 与 [p2p-traversal-spec.md](../../docs/viberemote/p2p-traversal-spec.md)（涉 `C2`–`C4`）。
2. **源码真实性核对**：对照 `git diff`、新增文件与既有上下文逐行验证，严禁把未触碰的既有上游历史代码算作本次缺陷。
3. **只读实证校验（严守只读）**：
   - 可执行只读验证命令核实证据（如 `git status` / `git diff` 秘密扫描、`git submodule status` 核验 `libs/hbb_common` 洁净、`cargo test --offline --lib`、`cargo test --offline -p scrap --lib`、`cargo check --offline --bin service`、`flutter analyze --no-pub`、`flutter test --no-pub`）；
   - ⛔ 严禁修改任何文件、严禁执行 `--apply` 或任何改变线上/本机生产状态的命令。

---

## 二、重点审查维度（第一性原理 × VibeRemote 红线）

### 1. 工程硬边界、阿里云零侵入与公开 Fork 防泄密（P0 · 最先查）
- **零子模块改动 & 零 FRB 破坏**：`libs/hbb_common` 是否保持洁净 0 改动（未经用户显式批准绝不可触碰）？是否 0 魔改 `kcp-sys`？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- **零 `deploy/` 改动 & 阿里云三项目隔离**：纯客户端任务是否 0 改动 `deploy/**`，0 触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`）？
- **公开 Fork 零泄密**：diff、测试夹具与文档中是否 0 真实公网 IP、真实主域后缀、设备 ID、密码、Token、私钥？
- **最小侵入性与非 macOS 保护**：非 macOS 路径、Web 桥接编译兼容与 `feature off` / 旧版对端路径是否 100% 无回归？

### 2. `C1` · 止血快赢包正确性（涉 `C1` 必查）
- **Display P3 色彩一致性**：`macos_sck.mm` `colorSpaceName` 与 `macos_vt_zerocopy.mm` VUI（`ColorPrimaries`/`TransferFunction`/`YCbCrMatrix`）三元组是否严格配套（不出现单边改色域导致更严重偏色），旧端或非广色域屏是否安全兼容？
- **`LaunchDaemon` 安装入口**：是否正确复用既有 `mainIsInstalledDaemon` 且不引入错误权限提示或阻塞 UI 线程？文案是否诚实区分锁屏/重启与 FileVault 重启解锁前 OS 物理边界？
- **精准点修防误伤**：`waitLastFlingDone` 去掉 `sleep` 后是否存在旧 `_flingTimer` 回调竞态叠加新滑动？`connection.rs` `rx_clip` 守卫是否在关闭后彻底停止匹配 `None`？`AudioBuffer::try_shrink` 下限降至 `100 ms` 后是否无音频欠载爆音且已移除 `static mut tms` 数据竞争？`multi_window_manager.dart` 取消过早 `show()` 后，异常启动路径是否仍保证窗口不会永久隐藏？`enable-file-copy-paste = "Y"` 是否严格写在 `DEFAULT_SETTINGS`（而非 `OVERWRITE_*`）允许用户关闭？

### 3. `C2` · `VRI1 × VideoQoS` 拥塞闭环与 KCP/FEC Pacing（涉 `C2` 必查）
- **拥塞信号真实性（P0）**：在 `VibeP2p`（`nc=1`）下，`VideoQoS` 是否真正重新感知到 KCP 队列积压（带内探针或 `ikcp_waitsnd()` + 残余丢包），且不再被带外 `VRI1` 裸路径 RTT 误导而向拥塞队列继续拉高码率？同时 `MouseEvent`/`KeyEvent` 是否仍然 100% 走 `VRI1` 不回退队头阻塞？
- **加密与防 DoS（P0）**：`VRI1` AEAD 密钥隔离、方向域 tag、64-bit 防重放窗口与 `rseq` 防粘键是否毫发无损？`FecDecoder` 扩容至 `128` 组后，恶意/畸形 `group_id` 洪泛下的内存峰值是否仍严格有界（~1.5 MB 内）且无越界 panic？
- **Pacing 与热切复位（P1）**：令牌桶 Pacing 是否引入不必要的非突发场景额外延迟（小包/控制包应立即直发，仅平滑大突发），是否绝不在 async 循环里使用 `std::thread::sleep`？Stage 2 热切复位 `UserDelay` 是否不会误清其他并发 `conn_id` 状态？

### 4. `C3` · 弱中继限带宽优化与反压并发安全（涉 `C3` 必查）
- **死锁与饿死审计（P0）**：将 `notify_video_frame_fetched` 移至 `conn.stream.send().await` 之后、改为有界视频队列或读写解耦后，是否存在发送端↔采集端循环等待死锁、丢弃关键帧（IDR）导致解码器永久花屏、或丢帧后漏发关键帧请求？
- **中继不伤 P2P / 备选中继（P1）**：中继降载策略（fps / 初始码率 / `>= 2560` 自动 1× 逻辑采集 / `SO_SNDBUF` 封顶）是否严格仅作用于受限中继路径，绝不误伤 LAN/P2P 或健康低延迟备选中继？热切至 P2P 后 S2 1× 缩放能否自动恢复？
- **坐标不变量（P0）**：放宽 S2 自动 1× 至 16" MBP（`3456×2234`）与 4K（`3840×2160`）后，`width / scale == logical_width`、`height / scale == logical_height` 与多屏 `origin` 是否 100% 守恒？
- **`StaticRefresh` 与解码队列**：`StaticRefresh` 缩至 6–10 帧后，最终静态画面文字是否清晰不糊？客户端 `VIDEO_QUEUE_SIZE` 缩至 6–8 帧后，跳帧是否只丢过期非关键帧或正确衔接 IDR，避免花屏撕裂？

### 5. `C4` · 采集热循环真正零拷贝与码率解锁（涉 `C4` 必查）
- **静态 0 码率与线程安全（P0/P1）**：`quartz::Capturer` 新增 `Condvar` 在停止/析构/切屏时是否必调 `notify_all()` 防永久阻塞挂死线程？移除 S5 `IOSurfaceLock` + 全帧 CPU 哈希并改用 `SCStreamFrameInfoDirtyRects` 后，纯静态桌面是否仍 100% 保持 `WouldBlock` 0 码率停编，且截屏/CPU 回退分支是否仍安全 `IOSurfaceLock`/`Unlock` 配对无 UAF？
- **码控安全（P1）**：解锁 `Balanced` 3.0 Mbps 暗上限后，是否依然 100% 服从 `VideoQoS` 拥塞降码与 `C3` 中继上限（不会在弱网把链路打爆）？`EnableLowLatencyRateControl` 在旧款 macOS / Intel 硬件失败时是否干净回退不黑屏？动态刷新 `ExpectedFrameRate` 是否节流避免每帧频繁调用 `VTSessionSetProperty`？

### 6. `C5` · Mac 触控板、捏合、`CapsLock`、Retina 光标与自动 HiDPI（涉 `C5` 必查）
- **键盘安全与防锁死（P0）**：`src/keyboard.rs` 拦截转发 `CapsLock` 时，能否确保 `⌃⌥Esc` 随时逃逸、失焦/切窗/`GrabState::Wait` 不遗留修饰键或本地大写锁错乱、开关关闭时 100% 恢复原行为？
- **坐标/比例与滚动正确性（P1）**：单次双轴 `CGEventCreateScrollWheelEvent` 的像素符号方向、自然滚动语义与高频并发 `CGEventPost` 主线程安全性是否正确？`ScaleUpdate` 捏合缩放是否有界防过度放大/缩小？Retina `CGBitmapContext` 导出光标是否无 `CGContext`/`CGImage` 内存泄漏，热点坐标与 S2 1× `Original 1:1` / 光标尺寸换算是否在 1× 与 2× 屏下均精确无误？
- **自动匹配 HiDPI（P1）**：是否仅在每会话建连完成分辨率列表到达后触发一次（避免切屏/重试期间无限循环改分辨率），且断连仍由 `CHANGED_RESOLUTIONS` 100% 还原原物理模式？

### 7. `C6` · 桌面直拖文件、菜单栏快连与唤醒重连（涉 `C6` 必查）
- **会话隔离与防崩溃（P1）**：远控画布 `DropTarget` 拖放上传是否严格走独立隔离传输通道（传输失败/取消/权限拒绝对主桌面会话与 `FfiModel` 零干扰），且投放浮层零 `BackdropFilter`？
- **Swift 原生线程与生命周期安全（P0/P1）**：`NSStatusItem` 菜单刷新、`NSWorkspace.didWakeNotification` 与 `NWPathMonitor` 回调是否全部收敛在主线程、正确过滤 `--cm` 子进程防重复注册、窗口/应用退出时彻底移除观察者与取消 `NWPathMonitor`？
- **唤醒防风暴（P1）**：`/api/vr/signal` 读写超时与唤醒触发重连是否具备防抖与退避上限，避免弱网抖动时连接风暴打爆 `vr/api` 限流？

### 8. `C7` · macOS `CGVirtualDisplay` 动态虚拟屏（涉 `C7` 必查）
- **私有 API 运行时容错（P0）**：是否 100% 通过 `NSClassFromString` / `respondsToSelector:` 运行时探测，严禁硬链接私有符号导致新/旧 macOS 启动崩溃？
- **零幽灵屏与异常退出清理（P0）**：正常删除、会话断连、重复创建超上限、服务 `SIGTERM`、`Drop` 及 `atexit` 静默兜底是否 100% 释放销毁所有 `CGVirtualDisplay`，且绝不污染物理屏 `CHANGED_RESOLUTIONS` 或干扰物理主屏隐私黑屏恢复？
- **合盖/无头自动兜底边界（P1）**：无物理屏自动建虚拟屏时，若用户随后掀开盖子/插入外接显示器，显示列表刷新与鼠标坐标不变量是否平滑衔接无崩溃？

### 9. Flutter 规范与测试真实性（涉 `flutter/**` 必查）
- 双语走 `VibeL10n`（`vibe_l10n_guard_test.dart` 通过）、远控浮层 0 `BackdropFilter`（`vibe_legacy_ui_guard_test.dart` 通过）、英文视口无溢出；
- 新增测试是否真实覆盖上述高危负例（而非仅测常量或复述实现）。

---

## 三、审查纪律与输出要求

- 严格遵守 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**：
  - 每条发现必须有真实可触发事故路径与明确分级（P0 / P1 / P2）；
  - 严禁审查未触碰的历史遗留代码，严禁要求违背 [client-excellence-spec.md §2.2](../../docs/viberemote/client-excellence-spec.md#22-明确非目标non-goals) Non-Goals；
  - **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁为完成任务而凑 P2 建议**。
- **固定输出结构**（与 `code-review Step 3` 对齐）：
  1. **审查总结**：总体结论（`APPROVE` / `REQUEST_CHANGES`）、审查 Task 与文件/回归面范围、命中的红线域；
  2. **红线核验矩阵**：零改 `hbb_common` & 零新增 FRB / 零改 `deploy` 与阿里云三项目隔离 / 公开 Fork 防泄密 / macOS 系统状态可恢复性 / 加密与坐标不变量 / 向后兼容与非 macOS 零回归；
  3. **证据边界表**：实际执行的只读校验命令及结果 vs 未验证边界（如双 Mac 5K/4K/16" MBP 真机、3 Mbps 阿里云中继对比、跨国 3–5% 丢包 P2P、合盖 MacBook 虚拟屏与唤醒实测）；
  4. **发现明细**（有发现时按 P0 → P1 → P2 排序，每条含：文件与行号、根因、真实环境复现步骤、复现概率·难度·成本、实际影响、**从第一性原理出发最正确、最强的根治修复方案**；无发现时直接输出干净的 `APPROVE（0 P0 / 0 P1 / 0 P2）`）。
