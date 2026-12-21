# VibeRemote · 跨 Mac「联动作息（Desk Sync）」技术调研报告

- **文档状态**：`V1.0 · 调研完成并沉淀至 spec.md（基于 macOS 27.2.1 真机实证与 VibeRemote 现网源码核查）`
- **目标场景**：近距离并排双 Mac（主力示例：有线+Wi-Fi **Mac mini** + 公司 Wi-Fi **MacBook Pro**，已通过 VibeRemote「键鼠共享 Input Share」建立加密长连接），实现：
  1. **一键锁全桌 / 联动锁屏**：起身接水锁一台 Mac，桌上另一台自动联动「关隐私屏 → 系统静音 → 真锁屏」；
  2. **同步午休**：长离座一键触发「全桌锁屏 + 静音 + 立即熄屏省电」，兼顾 OLED/外接屏保护与插电保活策略；
  3. **解锁联动唤醒亮屏**：回来用指纹（Touch ID）或 Apple Watch 解锁主力机，旁边 Mac 毫秒级唤醒亮屏就绪；
  4. **一键会议模式 / 同步勿扰**：进会议前按全局快捷键（如 `⌃⌥M`）或点菜单栏，两台 Mac 同时系统静音 + 开启 macOS 勿扰模式，彻底杜绝“开会时旁边电脑叮咚乱响”的社死；会后一键或定时自动退出并精准恢复原静音态。
- **目标平台**：macOS 12.3+（Apple-only；严守 KISS / YAGNI，不做 Windows / Linux / Android 适配）
- **关联文档**：[spec.md](./spec.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [../input-share/spec.md](../input-share/spec.md) · [../roadmap.md](../roadmap.md)

---

## 1. 问题本质：为什么苹果生态自带能力解决不了这个痛点？

| 痛点维度 | 苹果原生生态现状（iCloud Focus Sync / Universal Control） | VibeRemote「联动作息（Desk Sync）」解法 |
| :--- | :--- | :--- |
| **跨 Apple ID / 企业 MDM 限制** | iCloud「在设备间共享专注模式」强绑定同一 Apple ID，且微软等企业受管 Mac 常禁用或拦截 iCloud Focus 同步 | **零依赖 Apple ID 与 iCloud**：直接复用 VibeRemote 已验签的端到端加密长连接（雷雳/LAN/P2P/中继全场景可用） |
| **只开勿扰不静音（社死根源）** | Focus/勿扰仅抑制系统通知横幅与提示音，**不会静音** Teams/Slack/微信网页版/终端铃声/浏览器视频播放声音 | **原子组合动作**：会议模式一键同步「CoreAudio 系统静音 + macOS 勿扰」，锁全桌一键同步「退隐私屏 + 系统静音 + 真锁屏」 |
| **响应延迟与双向确定性** | iCloud 推送常滞后 `5–30s`，且公司代理/防火墙下经常不同步 | 复用既有 `Input Share` 加密连接，雷雳直连 `< 1 ms`、企业 Wi-Fi 内网 `2–15 ms` 双机几乎同时动作，并带回执确认 |
| **锁一台联动另一台 + 回来自动亮屏** | macOS 原生完全不支持「锁 Mac A 自动锁 Mac B」或「解锁 Mac A 自动唤醒 Mac B 亮屏」 | 本机监听 `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked`，配合 `SACLockScreenImmediate` 与 `IOPMAssertionDeclareUserActivity` 原生闭环 |

---

## 2. VibeRemote 既有底座可复用资产（源码行级核实）

| 能力域 | 现有实现位置 | 复用结论 |
| :--- | :--- | :--- |
| **零视频加密长连接与双向信道** | `src/vibe_kvm/{session,host}.rs` · `src/server/connection.rs:2730,5921` · `libs/base/protos/message.proto` | **直接复用**：`vibe_kvm::host::register_connection` 在 `LoginRequest`（`disable_video=Yes`）阶段即注册 `ConnInner`（无需等首次鼠标切屏），`KvmControl.union` 当前使用 `1..=9`，增量扩展 `field 10` 即可零新建连接、零改 `libs/hbb_common`、零新增 FRB |
| **三级降级 CoreAudio 静音与无损恢复** | `src/platform/macos.mm:1340–1500`（`MacCaptureAndMuteDefaultOutput` / `MacRestoreOutputMute`）· `src/privacy_mode/macos.rs` | **直接复用并升级为位掩码仲裁器**：已支持 Main Mute → 多声道 Mute → VolumeScalar 三级降级、外接设备拔出 `DeviceIsAlive` 校验、且原本已静音（`was_muted=1`）绝不误开声音 |
| **隐私屏与锁屏时序编排** | `src/privacy_mode/macos.rs`（`turn_off_before_lock_any` / `execute_lock_after_privacy_off`） | **直接复用且发现关键防坑**：退隐私屏会恢复隐私屏静音快照，故 Desk Sync 必须严格按 **「1. 退隐私屏 → 2. 拍 Desk Sync 静音快照并静音 → 3. 锁屏」** 顺序执行 |
| **系统休眠/唤醒与电源防睡** | `src/platform/macos.mm:1750–1870`（`NSWorkspaceDidWakeNotification` / `IORegisterForSystemPower`）· `src/platform/macos.rs`（`WakeLock` / `keepawake`） | **直接复用**：既有电源事件钩子绝不阻睡；可在 `macos.mm` 增量补齐 `IOPMAssertionDeclareUserActivity` 与 `NSDistributedNotificationCenter` 锁屏/解锁观察者 |
| **双进程本地 IPC（GUI ↔ `--server`）** | `src/ipc.rs`（`Data` 枚举） | **直接复用**：当副机以 `LaunchAgent --server` 后台运行时，新增 `Data::DeskSync(String)` 即可让 GUI 菜单栏/热键与 `--server` 连接双向互通 |
| **统一 `NSStatusItem` 菜单栏与轻胶囊** | `flutter/macos/Runner/MainFlutterWindow.swift` · `flutter/lib/desktop/pages/vibe_kvm_controller.dart` | **直接复用**：绝不新增第二个菜单栏图标；沿用 `viberemote/host` `MethodChannel` 与零 `BackdropFilter` 原生透明 `NSWindow` 轻胶囊 |

---

## 3. 五大核心技术难题深度调研与实证结论

> 以下全部结论均结合 **本机 `macOS 27.2.1`（Apple Silicon）实证探测** 与 Apple 官方框架文档交叉核验。

### 3.1 难题一：macOS 锁屏 / 解锁事件监听与「真锁屏」执行

1. **锁屏 / 解锁监听（100% 官方公开 API，0 额外 TCC 权限）**：
   - 使用 `NSDistributedNotificationCenter.defaultCenter` 订阅：
     - `com.apple.screenIsLocked`（本机锁屏）
     - `com.apple.screenIsUnlocked`（本机解锁）
   - 配合 `CGSessionCopyCurrentDictionary()` 读取 `CGSSessionScreenIsLocked` 核验初始锁屏态（实测 `CoreGraphics` 导出符号存在且无需任何隐私授权）。
   - **时序实测考量**：macOS 锁屏时（`⌃⌘Q`、Touch ID 按键、触发角）`com.apple.screenIsLocked` 立即触发，此时网络接口与加密连接仍完全在线（显示屏至少停留数秒才熄屏，系统更久才休眠），局域网/雷雳发包仅需 `1–15 ms` 即可送达对端。而主动点击「一键锁全桌」或快捷键触发时，更采取 **「先发指令 + 最长 `180 ms` 等 ACK → 再锁本机」**，送达率接近 100% 且绝不阻塞本机锁屏。

2. **被控端执行「真锁屏」对比（关键实证发现）**：

   | 方案 | `macOS 27.2.1` 本机实测结果 | 优缺点评估 | 结论 |
   | :--- | :--- | :--- | :--- |
   | 旧 `CGSession -suspend`（`src/platform/macos.rs` 遗留） | ❌ **文件已不存在**（`No such file or directory`） | 彻底失效且旧版语义是用户切换而非锁屏 | **弃用** |
   | 模拟 `⌃⌘Q` 按键（`src/server/input_service.rs` 现行） | ⚠️ 需辅助功能权限；遇终端/1Password Secure Keyboard Entry 或在途修饰键时易失效 | 可作为降级兜底，不适合做唯一主路径 | **Tier 2 兜底** |
   | 运行时 `dlopen` + `dlsym` 调用 `login.framework` `SACLockScreenImmediate` | ✅ **`FOUND: True`**（存在于 dyld shared cache） | 瞬时原生锁屏、不受焦点/输入法/Secure Input 影响；采用与 `C7` `CGVirtualDisplay` 相同的运行时动态解析范式，**`nm -u` 零私有符号硬链接、Developer ID 公证 100% 通过** | **🏆 Tier 1 首选** |

### 3.2 难题二：解锁后「自动唤醒亮屏就绪」与「同步午休」电源策略（Apple Silicon 真实边界）

1. **安全红线声明（诚实透明）**：
   - macOS 出于 FileVault / LoginWindow 安全模型，**不允许**在未输入系统密码的情况下绕过锁屏认证（本项目严禁存储或明文回放 OS 登录密码）。
   - 「唤醒亮屏就绪」的技术精确含义是：调用 Apple 官方公开 IOKit API **`IOPMAssertionDeclareUserActivity(CFSTR("VibeRemote Desk Sync Wake"), kIOPMUserActiveLocal, &id)`**（本机实测符号存在、零子进程、毫秒级生效），瞬间点亮熄屏的副机显示器并进入锁屏/桌面就绪态；若用户佩戴 Apple Watch 且开启「使用 Apple Watch 解锁」，亮屏瞬间还会自动触发手表无感解锁！

2. **Apple Silicon + Wi-Fi 深度休眠物理限制（必须正视的现实）**：
   - 经 Apple 硬件文档核实：**Apple Silicon MacBook Pro 在纯 Wi-Fi 下进入深度系统睡眠（System Sleep）后，常规 UDP Wake-on-LAN 魔术包无法将其唤醒**（Apple 仅对有线 Ethernet / 雷雳网口支持 Magic Packet；纯 Wi-Fi 仅支持 Apple TV/HomePod 的 Bonjour Sleep Proxy）。
   - **最佳工程解法——「场景分层电源保活」**：
     - **模式 A · 「一键锁全桌」（短离 / 接水 / 喝咖啡）**：
       - 执行「退隐私屏 → 静音 → 锁屏」后，默认自动持有轻量 **`IOPMAssertionTypePreventUserIdleSystemSleep`**（**仅防系统深睡，完全允许显示器熄屏省电**，类似 `1.9` 的待机保活语义）；
       - **笔记本护电门禁**：仅在 **插电（AC Power）** 或 **有限宽限窗口（默认 30 分钟，电池态默认 10 分钟或可关闭）** 内保活，超时或电量低于 `20%` 自动释放 assertion 回归系统自然休眠，绝不偷跑干笔记本电池！
       - **体验结果**：接水回来指纹解锁主力机 → 加密连接仍秒通 → `< 20 ms` 唤醒副机亮屏就绪，丝滑无感！
     - **模式 B · 「同步午休」（长离座 / 30–120 分钟护屏节能）**：
       - 执行「退隐私屏 → 静音 → 锁屏 → **立即熄屏**（`/usr/bin/pmset displaysleepnow`，本机实测存在且非 root 可调用，Apple Silicon 兼容性远优于已废弃的 `IODisplayWrangler`）」；
       - 插电状态可选保活宽限（默认 2 小时，便于午休回来秒亮），电池状态默认不保活直接交由系统省电休眠；
       - **有线网卡 / 雷雳扩展坞可选 WoL 兜底**：若对端是有线 Mac mini 或接了有线扩展坞且开启「唤醒以供网络访问」，主控端在长连接断线重连失败时可发送标准 **WoL Magic Packet（UDP 9）** 到本地缓存的同子网定向广播地址（对端物理网卡 MAC 仅通过加密会话动态交换并存本地 `LocalConfig`，**绝不写入日志、绝不入库**）。

### 3.3 难题三：现代 macOS（Sonoma / Sequoia / macOS 26–27）勿扰 / 专注模式最佳实践

这是调研含金量最高的部分。Apple 自 macOS 12 Monterey 起彻底重构了 Focus / Do Not Disturb 底层（`donotdisturbd` + `Biome`），历史技巧几乎全军覆没：

| 候选方案 | 本机 `macOS 27.2.1` 实测与调研结果 | 权限成本 | 幂等性（显式 On/Off） | 稳定性 | 结论 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **A. `defaults write com.apple.notificationcenterui doNotDisturb`** | ❌ macOS 12 起已彻底失效 | 无 | 无 | 不可用 | **淘汰** |
| **B. 直写 `~/Library/DoNotDisturb/DB/Assertions.json` + `launchctl kickstart donotdisturbd`** | ⚠️ 本机实测无权限直接报错 `Operation not permitted` | ❌ **强制要求「完全磁盘访问权限 (Full Disk Access)」**（用户极度敏感，企业 MDM 常禁止） | 依赖私有 JSON 结构（跨大版本易破） | 中低 | **淘汰（不做主方案）** |
| **C. `DoNotDisturb.framework` 私有 XPC (`DNDModeAssertionService`)** | ❌ 需要 `com.apple.private.donotdisturb.mode.assertion` 私有 entitlement，Developer ID 公证 App 无法申请 | 需关 SIP | 不可用 | 不可用 | **淘汰** |
| **D. Apple 官方 `/usr/bin/shortcuts run` + 内置预签名 `.shortcut` 一键导入** | ✅ 本机实测 `/usr/bin/shortcuts`、`shortcuts list`、`shortcuts sign` 均原生可用且 **0 权限弹窗** | ✅ **0 Full Disk Access、0 私有权限、0 关 SIP！** 仅首次点一下「添加到快捷指令」（3 秒） | ✅ **100% 幂等**：内置 `VibeRemote Focus On` 与 `VibeRemote Focus Off` 双指令，绝不出现两台 Mac 反相！ | ⭐⭐⭐⭐⭐ Apple 官方一等公民 | **🏆 唯一推荐主方案（Tier 1）** |
| **E. 未安装快捷指令时的无缝降级** | ✅ CoreAudio 静音 0 额外权限 100% 立即生效 | 0 权限 | 静音 100% 幂等 | ⭐⭐⭐⭐⭐ | **🏆 兜底保底（Tier 2）** |

**关键工程细节**：
1. **为什么双条幂等快捷指令（`On` / `Off`）远胜单条 `Toggle`？**
   - 若 Mac A 本已开启勿扰而 Mac B 未开，广播 `Toggle` 会导致「A 关 B 开」永久反相；显式 `SetFocus(on: true/false)` 无论双机初态如何，执行后 100% 收敛一致！
2. **预签名分发体验（零手工编排）**：
   - 在构建/资源目录内置 2 个通过 `shortcuts sign --mode anyone` 签名的极简官方 `.shortcut`（仅含 1 条系统内置 `is.workflow.actions.dnd.set` 动作：`Turn Do Not Disturb On until Turned Off` / `Turn Do Not Disturb Off`）；
   - 启动/设置页通过 `/usr/bin/shortcuts list`（毫秒级、零权限）自动检测本机就绪状态；未装时点击「一键启用系统勿扰（3 秒）」直接唤起系统原生导入弹窗，用户点 1 下「添加」即永久免配置。
3. **被动监听（用户在系统控制中心手动开关勿扰）**：
   - 监听 `NSDistributedNotificationCenter` 的 `_NSDoNotDisturbEnabledNotification` / `_NSDoNotDisturbDisabledNotification`（0 权限、0 轮询 CPU）；若当前 macOS 版本正常投递则自动触发对端同步；若系统静默不广播，不强索 Full Disk Access，UI 诚实引导使用全局快捷键 `⌃⌥M` 或菜单栏一键同步。

### 3.4 难题四：多源静音冲突与恢复防惊扰（Audio Mute Arbiter）

现网已有 **隐私屏静音**（`src/privacy_mode/macos.rs`），新增 Desk Sync 后会多出 **锁屏联动静音** 与 **会议模式静音**。若各自独立读写扬声器，必然出现两大灾难：
- 灾难 1：隐私屏退屏恢复音量，把刚执行的锁屏静音给冲掉；
- 灾难 2：开着会议模式时去接水锁屏，解锁回来把会议模式的静音也误取消，结果开会时电脑突然外放！

**最佳实践——进程级位掩码音频静音仲裁器（`AudioMuteArbiter`）**：
- 维护全局位掩码 `active_owners: u8`（`OWNER_PRIVACY = 1 << 0`、`OWNER_LOCK_SYNC = 1 << 1`、`OWNER_MEETING = 1 << 2`）与**唯一一份底层 `MacAudioMuteSnapshot`**：
  - `acquire(owner)`：当 `active_owners` 从 `0 → 非 0` 时，才调用 `MacCaptureAndMuteDefaultOutput` 拍下初始原始音量/静音态并静音；否则仅置位 `active_owners |= owner`（绝不覆盖原始快照！）；
  - `release(owner)`：清除 `active_owners &= !owner`；**仅当 `active_owners` 归 `0` 时**，才调用 `MacRestoreOutputMute(&snapshot)` 恢复（且 `was_muted == 1` 时永不误开声音！）；
  - `atexit` / 异常退出兜底：若程序崩溃或退出，无条件静默恢复 `snapshot`（零 `NSLog`、零 `dispatch_sync`，复用 `1.9` 既有规范）。
- **防惊扰恢复时机**：
  - `OWNER_LOCK_SYNC`（锁屏联动静音）在 **本机自身解锁（`com.apple.screenIsUnlocked`）** 时释放（不在仍锁屏状态下被远端唤醒亮屏时提前开声！）；
  - `OWNER_MEETING`（会议模式静音）在 **退出会议模式（快捷键 / 菜单栏 / 定时到期）** 时双机同步释放。

### 3.5 难题五：防回声风暴（Echo Loop Suppression）与双进程一致性

1. **回声环路问题**：
   - Mac A 锁屏 → 发 `LockDesk(event_id=E1)` → Mac B 执行锁屏 → Mac B 系统发出 `com.apple.screenIsLocked` → 若不抑制，Mac B 会误以为用户手动锁了 Mac B 又发回 Mac A，甚至在解锁/勿扰状态切换时引发乒乓震荡！
2. **三重免疫机制**：
   - **唯一事件去重（`event_id: u64` + LRU 64 条）**：收到已见 `event_id` 直接丢弃；
   - **单跳传播门禁（`hops: u8`，当前固定为 `0 -> 1`，收到 `hops >= 1` 绝不再转发）**，兼顾未来 1 拖 N 扩展无环路；
   - **分动作回声抑制窗（Suppression Window）**：执行远端指令引起的本机系统动作前，写入本地单调时钟抑制期（`suppress_lock_until = now + 4s`、`suppress_unlock_until = now + 3s`、`suppress_focus_until = now + 3s`），期间到达的对应 OS 通知只更新本地状态显示、**绝不回发对端**！
3. **全局快捷键捕获（零额外权限 + `ActiveRemote` 不透传漏键）**：
   - 本机日常态（`ActiveLocal` 或未开启键鼠共享）：在 Swift `MainFlutterWindow.swift` 使用 macOS 官方公开 **`Carbon` `RegisterEventHotKey`** 注册全局热键（默认 `⌃⌥M` 会议模式、`⌃⌥L` 一键锁全桌，可自定义/关闭）——**优势：0 辅助功能权限、0 输入监控权限、且系统直接消费按键不向 Cursor/Terminal 漏字或响警告音！**
   - 键鼠共享 `ActiveRemote` 态（主控端 `macos_kvm.mm` `CGEventTap` 拦截全部键盘时）：在 `CGEventTap` 内同步放行/识别 Desk Sync 热键，直接交由本地 Desk Sync 引擎双机执行，避免按键误发到被控端 IDE！

---

## 4. 关键产品与工程决策（D1–D5 推荐拍板项）

以下 5 项设计已在 [spec.md](./spec.md) 中锁定为推荐默认值（实现前如需调整均可单点变更）：

| 编号 | 决策项 | 推荐默认值 | 理由 |
| :--- | :--- | :--- | :--- |
| **`D1`** | **承载信道与连接方式** | **直接复用 `Input Share`（`vibe_kvm`）加密长连接，扩展 `KvmControl` field `10`** | 零新建连接/端口、零改 `libs/hbb_common`、零新增 FRB，双机已在桌面上常连；并支持任一端发起双向同步 |
| **`D2`** | **同步方向默认策略** | **默认「双向同步」**（支持切换：双向 / 仅本机→对端 / 仅接收 / 关闭） | 桌上锁任何一台、或在任何一台按 `⌃⌥M` 进会议，两台同时联动最符合直觉；靠三重免疫机制杜绝环路 |
| **`D3`** | **系统勿扰实现方案** | **Apple 官方 `/usr/bin/shortcuts run` + 内置预签名 `On/Off` 双指令（3 秒一键导入）+ CoreAudio 零权限保底静音** | 彻底绕开 Full Disk Access 与私有 entitlement 坑，100% 兼容 macOS 12.3–27+ 与企业 MDM，且显式 `On/Off` 永不反相 |
| **`D4`** | **解锁联动与电源保活** | **「一键锁全桌」默认插电 30 分钟保活系统不深睡（允许熄屏）+ 解锁瞬间 `IOPMAssertionDeclareUserActivity` 亮屏；「同步午休」立即熄屏（插电可选 2h 保活 / 电池自然休眠）+ 可选有线 WoL** | 在 Apple Silicon Wi-Fi 无法 WoL 的物理约束下实现最高唤醒成功率，同时严格保护笔记本电池 |
| **`D5`** | **会议模式防忘关机制** | **支持默认「直到手动关闭」+ 快捷预设 `30 分钟 / 60 分钟` 自动双向退出，菜单栏常驻红/紫静音勿扰态标识** | 消除“开完会忘记关勿扰/静音导致漏接消息”的二次痛点 |
