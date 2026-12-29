# VibeRemote · macOS 端生产化 UI 收口与内部信息清零规格书（V1.0）

> **对齐基准**：严格对标已验收落地的 iOS 生产化收口标准（`IOS-15` · commit `c70ca6ea3`），使 VibeRemote 的 **macOS 与 iOS / iPadOS 双端** 均达到「零内部架构术语、零私服域名/云厂商泄露、零研发逃生控件、零 PRD 自夸/自辩文案、零过时排期与上游残余」的正式消费级产品标准。  
> **关联真相源**：[PRD.md](../PRD.md) · [macos-ui-spec.md](./macos-ui-spec.md) · [legacy-ui-cleanup-spec.md](./legacy-ui-cleanup-spec.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) · [i18n-spec.md](../i18n-spec.md) · [docs/outline.json](../../../docs/outline.json)  
> **任务执行图**：`docs/outline.json` → Feature `macos-production-polish`（`MAC-1` → `MAC-2`）

---

## 1. 问题陈述与硬不变量（Hard Invariants）

macOS 桌面端在 Phase 1A–1N 高速迭代期间完成了功能与 `VibeGlass` 视觉统一，但生产可见界面上仍残留大量研发期产物与内部工程泄露：

1. **私服基础设施与云厂商信息直出**：本机设置页直接展示「私有中继网关」卡片、真实私服域名（`ID` / `Relay` / `API`）、`WSS` 协议标签及备选中继地址配置；Tailscale 诊断区直接打印「我方服务器消耗」「阿里云中继 0 B」。
2. **研发逃生开关与内部性能跑分裸露给普通用户**：远控控制中心直接暴露原生 Metal（Display P3）逃生开关、`FlutterTexture (32BGRA)` 回退提示、`Bicubic / Bilinear` 采样滤波与 `CAS` 锐化滑块，以及内部 `Flutter 输入源 / Input source 1` 修复条；远控诊断浮窗直接暴露 NAT 拓扑、`L0–L5` 打洞轨迹、渲染管线/解码耗时、FEC 冗余、以及「60 秒防劣化跑分（L3）」6 段延迟采集器。
3. **过时排期、PRD 自辩与底层实现术语泄露**：设置页与提示仍残留「待 Phase 1.5 通过顶栏 + 创建软件虚拟屏」「Phase 1.5 接入 CGVirtualDisplay」；KVM / Desk Sync / Tailscale / 设置页 / 控制中心充斥 `LaunchDaemon / LaunchAgent`、`Caffeinate`、`Gamma`、`VideoToolbox`、`CGEventTap`、`38px`、`bridge0`、`utun`、`LocalAPI`、`TOFU`、`Ed25519 SHA-256 钉扎`、`· Mux`、`E2EE`、`0 视频采集`、`3 秒一键启用`、`零隐私风险`、`绝不锁死` 等非最终用户心智文案。
4. **遗留逻辑缺陷与一致性债务**：
   - 设备卡片与菜单栏托盘 tooltip 直接渲染 Rust 上报的 `macos / MacOS 15.x` 重复系统前缀（未下沉至 `VibeDeviceItem.metadataLine` 单一真相源）；
   - `VibeP2pDiagnosticsCard` 尚未复用 `resolveIsDirectRoute()`，存在 `TS/DERP` / `PeerRelay` 在 `currentlyDirect == true` 下误判为直连并误弹 QoS 告警条的同类缺陷；
   - `runMainApp` 仍对 macOS 调用上游 RustDesk `checkUpdate()`；
   - `vibe_port_forward_popover.dart` 在远控画布上方挂载了含 `BackdropFilter` 的 `VibeGlassCard`，遗漏于零 `BackdropFilter` 守卫；
   - 存在硬编码英文弹窗（`Please switch to Display 1 first`）、15 处绕过 `VibeL10n` 的旧 `translate(...)`、以及 `Info.plist` 中遗留的 RustDesk 麦克风权限文案。

### 必须守住的 7 条硬不变量

1. **零私服与云厂商泄露**：macOS 生产界面任何位置不得渲染私服域名（`gatewayHost` / `ID` / `Relay` / `API`）、`私有中继网关` / `私有网关` 概念、`阿里云`、`我方服务器 / 我方信令 / 我方中继` 或 `WSS` 底层协议标签。
2. **零研发逃生控件 & 存量无损复位**：生产 UI 不展示 Metal 渲染引擎开关、`Bicubic / Bilinear`、`CAS` 滑块、输入源内部切换条与默认态 `L3` 防劣化跑分器；启动时必须对存量旧测试版用户遗留的非默认 Metal 开关/缩放/CAS 本地配置做幂等归一化，恢复默认原生 Metal 零拷贝管线。
3. **底层能力零破坏**：收口仅限于用户可见 UI 与文案层；底层原生 Metal 零拷贝渲染、P2P `L0–L5` 与 3-Way 热切、Tailscale 复用引擎、脱敏故障报告完整工程字段、以及开发态 `L3` 60 秒真机防劣化打卡能力均须完整保留。
4. **单一真相源**：
   - 链路直连/中继判定全端统一走 `resolveIsDirectRoute()`（`vibe_quality.dart`）；
   - 设备系统元数据清洗统一收口至 `VibeDeviceItem.metadataLine`（macOS 首页、macOS 原生托盘 tooltip、iOS 设备卡片三处共用）。
5. **100% 用户视角中英双语（`VibeL10n`）**：所有 macOS 生产可见文案必须严格遵守 `ui-copy-discipline` 四条反泄露法则，中英双语全部走 `VibeL10n`，清除硬编码英文与绕过 `VibeL10n` 的旧 `translate(...)`，并通过 `vibe_l10n_guard_test.dart`。
6. **远控零 `BackdropFilter` & 零新增 FRB**：所有叠加于远控视频画布之上的浮层/弹窗（含 `vibe_port_forward_popover.dart`）严禁使用 `BackdropFilter`；严禁改动 `src/flutter_ffi.rs` 或 `libs/hbb_common`。
7. **防回流静态守卫闭环**：所有清零红线必须固化为自动化静态守卫单测，阻断后续迭代再次引入内部术语、域名渲染、过时排期或原生 Runner 残留。

---

## 2. 全量收口清册与生产态行为契约

### 2.1 启动入口、设备元数据与星港工作台（`VibeHomeWorkbench`）

| 审计面 | 现状问题 | 生产态目标契约 |
|---|---|---|
| **启动更新检查** (`main.dart`) | `runMainApp` 无条件调用上游 `checkUpdate()`，可能拉取上游 RustDesk 更新源 | `isMacOS` 下跳过上游 `checkUpdate()`，仅使用自研 `VibeUpdateController` |
| **存量 Metal 选项复位** (`desktop_render_texture.dart`, `main.dart`) | 老测试版用户曾手动关闭 `vibe-native-metal-canvas` 或修改缩放/CAS 后，隐藏入口将导致永久锁死在慢路径 | 新增幂等函数 `normalizeLegacyVibeMacOsMetalOptions()`（对齐 `normalizeLegacyVibeIosMetalOptions`），在 macOS 主窗与远控子窗启动时将偏离默认值的 `vibe-native-metal-canvas` / `vibe-metal-scaling-filter` / `vibe-metal-cas-strength` 复位为 `Y` / `bicubic` / `0`（已为默认或全新安装时零写入） |
| **设备 OS 重复前缀** (`vibe_devices_controller.dart`, `vibe_tray_menu_state.dart`, `vibe_ios_home_page.dart`) | Rust 上报 `macos / MacOS 15.x`，macOS 卡片与托盘 tooltip 直接展示重复前缀 | 将清洗逻辑下沉为 `VibeDeviceItem.metadataLine`（规范化 `macos / MacOS 15.x` → `macOS 15.x`），macOS 卡片、原生托盘 tooltip 与 `formatVibeIosDeviceMetadataLine` 复用同一单一真相源 |
| **工作台顶栏状态与底栏** (`vibe_home_workbench.dart`) | 正常在线态顶栏展示「服务正常」冗余绿胶囊；权限卡底脚写着「签名公证后升级不掉权限」；底栏硬编码 `'VibeRemote for macOS'`；复制 ID 调上游 `translate('Copied')` | 正常允许被控且 `SvcStatus.ready` 时顶栏保持清爽无噪音（仅在「被控已关闭 / 连接中 / 连接异常」时呈现简洁状态胶囊，绝不展示域名）；权限卡底脚改为自然提示（如「所有系统权限已就绪」）；底栏与复制提示 100% 走 `VibeL10n` |
| **同 Tailnet 发现设备区** (`vibe_home_workbench.dart`) | 设备行直接平铺原始 `peer.pkFingerprint` 字符串 | 移除卡片列表中的裸指纹展示，仅保留设备名、链路状态标签（直连/中继）与可读地址；指纹核验保留在首次连接的独立安全确认弹窗中 |

### 2.2 本机设置页（`VibeLocalSettingsPanel`）

| 审计面 | 现状问题 | 生产态目标契约 |
|---|---|---|
| **私有中继网关与备选中继卡** | `_buildGatewayCard` 暴露「私有中继网关」、`snap.gatewayHost`、`WSS` 徽章、展开后的 `ID / Relay / API` 域名及「备选高带宽中继」输入框与自动切中继开关；页头副标题含「私有中继路由」 | **生产界面彻底移除 `_buildGatewayCard`** 及相关域名/`WSS`/备选中继配置渲染；页头副标题收敛为面向用户的「被控偏好、隐私防窥与外观设置」；底层配置键与 Rust 逻辑不删，不破坏兼容 |
| **过时排期提示 (`settingsClamshellTip`)** | 中文仍写「或待 Phase 1.5 通过顶栏 + 创建软件虚拟屏」（Phase 1.5 已正式上线） | 更新为当前真实可用引导（如「合盖使用时，可在远控顶栏点击 + 创建虚拟扩展屏，或搭配外接显示适配器」），严禁出现任何 `Phase X` 字样 |
| **底层实现术语清洗** | `后台常驻守护服务 (LaunchDaemon / LaunchAgent)`、`防系统休眠保活 (Caffeinate)`、`0 连接待机`、`先复位 Gamma 再自动锁屏` | 统一替换为最终用户自然语言：「后台常驻服务」（弹窗正文亦去 `LaunchDaemon / LaunchAgent`）、「空闲时防止系统休眠」、「最后一个远控会话断开后自动恢复显示并锁定屏幕」 |
| **关于与版本行 / 更新弹窗** | `settingsAboutSubtitle` 与 `vibe_update_dialog.dart:402` 硬编码 `'macOS Apple Silicon · 专注办公'` / `'macOS Apple Silicon'` | 精简为产品名 + 当前版本号 + 检查更新操作（对齐 iOS 简洁风格），消除未本地化硬编码平台标签 |
| **内测/邀请码文案克制化** | 登录与联系我们多处出现「内测」「Beta」「受邀内测中」「内测邀请码」 | 保留当前真实的邀请码注册与微信支持业务流程，但去除「内测 / Beta」字样，统一为正式产品语气（「邀请码」「当前仅对受邀用户开放注册」「联系支持 / 获取邀请码」） |

### 2.3 远控控制中心（`VibeControlCenter`）与画质面板（`VibeQualityPanel`）

| 审计面 | 现状问题 | 生产态目标契约 |
|---|---|---|
| **原生 Metal 研发逃生区块** (`_buildNativeMetalSection`) | 生产端渲染「原生 Metal 渲染（Display P3）」主开关、`FlutterTexture (32BGRA)` 回退提示、1:1 物理像素旁路提示、`Bicubic / Bilinear` 滤波、`CAS` 锐化滑块 | **从生产界面彻底移除 `_buildNativeMetalSection`**，底层始终默认走原生 Metal 零拷贝管线（`vibe-native-metal-canvas = Y`、`bicubic`、`CAS = 0`） |
| **画质预设与 120fps 文案** (`vibe_strings_remote.dart`, `vibe_quality_panel.dart`) | 预设副标题暴露 `VideoToolbox 硬编 H.265`、`VP9 真彩`、`VideoToolbox 低码率 4:2:0`；120fps 提示暴露 `≤2560×1600 HEVC 且 ≥20 Mbps、RTT <25 ms` 及 `需开启「原生 Metal 渲染（Display P3）」逃生开关`；顶栏预设标签含内部 codec 说明 | 对齐 `IOS-15` 用户视角文案：「均衡流畅（兼顾清晰与顺滑，适合日常使用）」「代码清晰 4:4:4（文字与代码边缘更锐利，适合精细阅读）」「极速省流（大幅节省流量，适合弱网环境）」；120fps 提示收敛为「高刷新率屏幕在网络良好时自动启用，网络波动时自动回落 60 fps」，切代码清晰时提示「当前画质模式暂不支持 120 fps，切至「均衡流畅」即可启用」，移除 Metal 关闭提示分支；清理清晰度缩放中的工程术语 |
| **内部输入源修复条 & 技术自注** | 控制中心展示「当前为 Flutter 输入源，切回系统抓键（Input source 1）」横幅；热键页写「（已通过 CGEventTap 打通）」；全屏隐藏顶栏写「释放 38px 高度」 | **移除 Flutter 输入源异常提示横幅**：当用户启用系统快捷键透传时，由控制器静默自动切换并保障系统级抓键生效；删除 `CGEventTap` 与 `38px` 等实现细节文案 |
| **虚拟屏过时提示 & 硬编码英文弹窗** | `displayVirtualComingSoonToast` 仍写「将在 Phase 1.5 接入 CGVirtualDisplay 后支持」；`vibe_control_center.dart:548` 硬编码英文 `'Please switch to Display 1 first'` | 删除过时 `Phase 1.5 / CGVirtualDisplay` 死文案（若兜底保留则改为「当前被控设备暂不支持创建虚拟扩展屏」）；将隐私屏非主屏提示迁入 `VibeL10n` 双语表 |

### 2.4 远控连接状态面板（`VibeP2pDiagnosticsCard`）与网络 HUD（`VibeNetworkHud`）

| 审计面 | 现状问题 | 生产态目标契约 |
|---|---|---|
| **面板定位与可见信息收口** | 标题为「链路与打洞诊断」；界面堆叠 NAT 拓扑（EIM / 对称步长 / `物理出口 en0`）、`L0–L5` 打洞轨迹、备选中继评分对比卡、`Metal · NV12 · Display P3` / 解码 P50/P95 条、`FEC Bypass` / 原始与残余丢包对比 / 0-RTT 恢复 / 独立输入通道、Tailscale「我方服务器消耗 / 阿里云中继 0 B」专节 | 对标 `IOS-15` 收口为简洁生产态 **「连接状态」** 浮窗：<br>1. 顶栏：标题「连接状态」+ 统一判定色的连接方式徽章（直连 / 中继 / Tailscale 直连等）+ 关闭按钮；<br>2. 仅当真直连且持续波动时展示简洁网络波动提示条与「切换中继」按钮；<br>3. 核心指标网格：实时速率、延迟、帧率/画面延迟、丢包率、累计流量（共 4–6 项普通用户易懂指标）；<br>4. 快捷操作：重新尝试直连、临时使用中继开关、**复制故障报告**；<br>5. 底层 `formatVibeSanitizedDiagnosticReport()` **100% 保留**全部脱敏技术细节（NAT / L0–L5 / Metal / FEC / Tailscale），供客服/开发者排查 |
| **L3 60 秒防劣化跑分入口** | 生产包默认在诊断卡内直接向所有用户渲染「60 秒防劣化跑分」及 6 段延迟（Cap/Enc/TxQ/RTT/Dec/Rnd） | **生产态默认完全隐藏**，不得向普通用户暴露任何「防劣化」「跑分」「6 段延迟」文案；保留 `VibeBenchmarkRecorder` 底座，仅在开发者模式（`kDebugMode` 或显式 `const bool.fromEnvironment('VIBE_DEV_BENCHMARK')` / 按住 `Option` 键点击网络 HUD 打开面板）时渲染跑分板块，确保 `anti-regression-benchmark-spec.md` 的 L3 双 Mac 真机打卡流程零退化 |
| **路由直连/中继判定一致性** | `vibe_p2p_diagnostics_card.dart:297` 与 `VibeNetworkHud` 仍直接用 `widget.currentlyDirect == true`，导致 `TS/DERP` / `PeerRelay` 被误判为直连并误触发直连 UDP QoS 告警 | 全面接入 `resolveIsDirectRoute(transportLabel: ..., currentlyDirect: ...)` 单一真相源，保证 HUD 状态点、诊断卡徽章与 QoS 告警条三者 100% 一致 |
| **HUD 文案微调** | tooltip 写「点击查看链路与打洞诊断」；控制中心开关副标题写 `顶栏实时展示 P2P/WSS、FPS、延迟与丢包` | 收敛为「点击查看连接状态」与「顶栏实时展示连接方式、帧率、延迟与丢包」 |

### 2.5 进阶桌面功能模块（KVM / Desk Sync / Tailscale / 端口转发 / 文件传输 / CM）

| 模块 | 现状问题 | 生产态目标契约 |
|---|---|---|
| **Tailscale 设置卡** (`vibe_tailscale_settings_card.dart`, `vibe_strings_tailscale.dart`) | 顶栏显示技术探测层级徽章（`Standalone LocalAPI` / `tailscaled Socket` / `App Store CLI` / `仅网卡特征`）；文案充斥「我方服务器」「阿里云中继」「utun 网卡」「TOFU 信任」「Ed25519 SHA-256 本地钉扎记录」；信任列表平铺裸指纹 | 保留 Tailscale 复用全部配置能力，但做彻底去工程化：<br>1. 移除顶栏探测层级技术徽章；<br>2. 将「我方服务器 / 信令与中继」改为「云端服务器 / 云端中继」，去 `utun`、`TOFU`、「钉扎」等术语，改用「仅通过 Tailscale 网络监听」「首次连接信任」「本地已记录的安全指纹」；<br>3. 未检测到 Tailscale 时以紧凑单行状态呈现，避免无 Tailscale 用户的设置页噪音；<br>4. 信任设备列表隐藏裸指纹长串，仅展示设备名、脱敏地址、信任来源与「移除/忘记」按钮 |
| **KVM 键鼠共享** (`vibe_strings_kvm.dart`, `vibe_kvm_setup_dialog.dart`) | 文案含 `0 视频采集`、`正在建立无视频轻量会话…`、`绝不弹紫色录屏标`、`(bridge0)`、`运行期即时热生效`、`绝不锁死`；设置窗键帽硬编码英文 `['Ctrl', 'Opt', 'Cmd', 'Esc']` | 清洗为简洁克制的用户表达（如「仅传输键鼠操作，无需屏幕录制权限」「优先使用 USB-C / 雷雳线直连」「修改立即生效，无需重新连接」）；状态条移除 `0 视频采集` 徽章；硬逃逸键帽统一使用 macOS 符号 `['⌃', '⌥', '⌘', '⎋']` |
| **Desk Sync 联动作息** (`vibe_strings_desk_sync.dart`) | 文案含「通过键鼠共享加密长连接」「0 额外权限」「3 秒一键启用」「我们采用苹果官方『快捷指令』方案——无需『完全磁盘访问权限』，零隐私风险」「尽力监听…不依赖完全磁盘访问权限」「0 权限 · 跨机或单机随时生效」「MAC 地址绝不写入日志」 | 去除所有 PRD 营销数字（`3 秒`、`0 权限`）与防御性实现自辩，保留清晰的功能引导（如「同步多台 Mac 的锁屏、亮屏、静音与勿扰状态」「启用系统勿扰」「通过系统「快捷指令」控制勿扰模式，配置后两台 Mac 将同步切换勿扰」「仅在有线连接时生效」） |
| **端口转发** (`vibe_port_forward_popover.dart`, `vibe_port_forward_controller.dart`, `vibe_strings_remote.dart`) | 1. 远控视频上方弹窗挂载了含 `BackdropFilter` 的 `VibeGlassCard`（违反零 `BackdropFilter` 红线）；<br>2. 硬编码后缀 `' · Mux'`；<br>3. 预设名/标签未本地化；<br>4. 文案含「独立隧道 · 主桌面隔离」等架构自语 | 1. 将弹窗外壳改为零 `BackdropFilter` 的高拟真 `VibeGlass` 容器，并将 `vibe_port_forward_popover.dart` 纳入 `vibe_legacy_ui_guard_test.dart` 的 `_zeroBackdropFilterFiles`；<br>2. 移除 `' · Mux'` 协议后缀；<br>3. 预设项与路由展示走 `VibeL10n`；<br>4. 文案收敛为「端口转发」「仅限本机访问（127.0.0.1），不影响远程桌面会话」 |
| **文件传输 & 轻聊天 & 拖放** (`vibe_file_transfer_view.dart`, `vibe_strings_remote.dart`) | 1. 15 处绕过 `VibeL10n` 的旧 `translate(...)`；<br>2. 路径徽章暴露 `E2EE` 缩写与「端到端加密通道已建立」「独立加密通道传输」；<br>3. 传输失败直接渲染原始 `job.err` 英文底层报错；<br>4. 轻聊天副标题「对端消息 · 可拖拽/折叠」属 UI 行为说教 | 1. 15 处 `translate(...)` 全部迁入 `VibeL10n`；<br>2. 通道徽章收敛为「直连」/「中继」；去除队列与拖放中的冗余加密/独立通道架构说明；<br>3. 对常见 `job.err` 做友好双语映射，兜底展示简洁失败提示；<br>4. 轻聊天副标题收敛为「会话消息」或设备名 |
| **连接管理 (`vibe_cm_view.dart`)** | `ClientType.camera` 保留无业务映射 | 保留兼容兜底（映射到通用「远程会话」），不引入无用摄像头文案 |

### 2.6 macOS 原生 Runner 与授权提示层

| 文件 | 现状问题 | 生产态目标契约 |
|---|---|---|
| `flutter/macos/Runner/Info.plist` | L49–50 残留上游 RustDesk 麦克风权限描述 `NSMicrophoneUsageDescription`（产品明确不做语音通话/麦克风） | 移除 `NSMicrophoneUsageDescription` 键 |
| `flutter/macos/Runner/Base.lproj/MainMenu.xib` | L42 初始菜单项为旧版 `"Preferences…"` | 更新为 macOS 现代标准 `"Settings…"`（与启动后动态文案一致） |
| `flutter/macos/Runner/MainFlutterWindow.swift` | 1. `VibeStatusBarController.init()` 在首帧推送前短暂展示硬编码英文回退文案；<br>2. 跨边拖拽取消按钮 tooltip/VoiceOver 硬编码英文 `"Cancel transfer"` | 1. 启动回退文案依据系统首选语言（`Locale.preferredLanguages`）匹配中/英默认词，消除启动瞬间英文闪现；<br>2. 拖拽进度面板取消提示与无障碍描述从 Flutter payload 消费本地化文本（并按系统语言兜底） |
| `src/platform/privileges_scripts/{install,uninstall}.scpt` | 管理员授权弹窗提示 `"wants to install daemon and agent"` / `"wants to unload daemon"`（工程术语直出） | 调整为产品化英文表达 `"wants to install its background service"` / `"wants to remove its background service"`（经既有 `correct_app_name()` 替换为 `VibeRemote`） |

---

## 3. 验收基线与静态守卫（Acceptance Baseline）

1. **全量静态分析与单测全绿**：
   - `(cd flutter && flutter analyze --no-pub)` 零 warning / 零 error；
   - `(cd flutter && flutter test --no-pub)` 全量通过；
   - 若触及 `src/`（如 `privileges_scripts`），同步通过 `cargo test --offline --lib`。
2. **双既有静态守卫全绿**：
   - `flutter/test/vibe_l10n_guard_test.dart` 通过（零硬编码中文、中英完整对齐）；
   - `flutter/test/vibe_legacy_ui_guard_test.dart` 通过，且 `vibe_port_forward_popover.dart` 已纳入零 `BackdropFilter` 守卫列表。
3. **新增 macOS 生产化防回流静态守卫（`vibe_macos_production_guard_test.dart`）**：
   - 扫描全部 macOS 生产 UI 文件（`vibe_home_workbench.dart`、`vibe_local_settings_panel.dart`、`vibe_control_center.dart`、`vibe_quality_panel.dart`、`vibe_p2p_diagnostics_card.dart`、`vibe_network_hud.dart`、`vibe_tailscale_settings_card.dart`、`vibe_desk_sync_settings_card.dart`、`vibe_kvm_setup_dialog.dart`、`vibe_port_forward_popover.dart`、`vibe_file_transfer_view.dart`、`vibe_update_dialog.dart`）、5 张 macOS `vibe_strings_*.dart` 表以及 `flutter/macos/Runner/Info.plist`；
   - 断言去注释代码与文案中 **零出现**：
     - 过时排期与底层 API：`Phase 1`、`CGVirtualDisplay`、`CGEventTap`、`Input source 1`、`LaunchDaemon`、`LaunchAgent`、`Caffeinate`、`bridge0`、`utun`、`LocalAPI`、`tailscaled`、`38px`、`Gamma`；
     - 渲染/编解码研发术语：`VideoToolbox`、`FlutterTexture`、`32BGRA`、`故障逃生`、`Bicubic`、`Bilinear`；
     - 私服与云厂商泄露：`私有中继网关`、`私有网关`、`阿里云`、`我方服务器`、`我方信令`、`我方中继`、`· Mux`；
     - 过时权限与 PRD 自辩：`NSMicrophoneUsageDescription`、`3 秒一键`、`3 秒启用`、`0 额外权限`、`0 权限`、`0 视频采集`、`绝不弹紫色`、`绝不锁死`、`零隐私风险`、`TOFU`；
     - 生产默认态不渲染 `_buildNativeMetalSection` 与 `_buildGatewayCard`，且 `VibeP2pDiagnosticsCard` 默认构造不渲染 `benchmarkSectionKey`。
4. **关键行为回归单测**：
   - `normalizeLegacyVibeMacOsMetalOptions()` 幂等性验证（旧禁用/自定义配置复位为 `Y`/`bicubic`/`0`，默认态与全新安装零写入，`main.dart` 启动钩子已挂载）；
   - `VibeDeviceItem.metadataLine` 清洗 `macos / MacOS 15.7.9` → `macOS 15.7.9` 单一真相源验证（覆盖 macOS 卡片、托盘 tooltip、iOS 卡片）；
   - `VibeP2pDiagnosticsCard` 在 `TS/DERP` + `currentlyDirect: true` 下渲染琥珀色中继徽章且不弹出直连 UDP QoS 告警条；默认不渲染 L3 跑分板块，开发者模式显式开启后可正常采集并复制脱敏跑分卡；
   - `VibeP2pDiagnosticsCard` 复制出的脱敏故障报告仍完整保留 NAT / Metal / FEC / Tailscale / L0–L5 工程信息且零明文 IPv4 泄露。

---

## 4. 明确非目标（Explicit Non-Goals）

- ❌ 不改动 iOS / iPadOS 页面行为（仅允许 `formatVibeIosDeviceMetadataLine` 复用下沉后的 `VibeDeviceItem.metadataLine` 单一真相源）；
- ❌ 不改动服务端 `deploy/api`、中继服务或网络传输协议，不改 Rust 核心编解码/渲染/P2P 逻辑（因此豁免 `L1`/`L2` 跑分门禁，见 `anti-regression-benchmark-spec.md` §2.1）；
- ❌ 不新增 FRB 导出，不运行 `flutter_rust_bridge_codegen`，不改动 `libs/hbb_common`；
- ❌ 不移除管理员专属的「邀请码 / VIP 直通链接」管理功能（严格仅对 `isAdmin` 可见，普通用户无感知）；
- ❌ 不删除底层 `VibeBenchmarkRecorder`、脱敏诊断报告完整字段或 `kOptionVibeNativeMetalCanvas` / `kOptionVibeBackupRelayServer` 配置键定义；
- ❌ 不重绘 `VibeGlass` 视觉体系或新增功能特性（严格聚焦生产化 UI 收口与内部信息清零）。

---

## 5. 分阶段交付路线（与 `docs/outline.json` 对齐）

- **`MAC-1` · macOS 核心面生产化收口（首页、设置页、控制中心、画质、连接状态与底层归一化）**
  - 完成 `VibeDeviceItem.metadataLine` 单一真相源、macOS 跳过上游 `checkUpdate()`、存量 Metal 选项幂等归一化、首页状态降噪、本机设置页去私有网关/备选中继/过时排期/系统术语、控制中心去 Metal 逃生与输入源横幅、画质与 120fps 文案对齐、以及 `VibeP2pDiagnosticsCard` 收敛为生产态「连接状态」面板（接入 `resolveIsDirectRoute` + L3 跑分收口至开发模式隐藏入口）。
- **`MAC-2` · macOS 进阶模块脱敏、零 `BackdropFilter` 补齐、原生 Runner 清零与静态守卫闭环**
  - 完成 KVM / Desk Sync / Tailscale / 端口转发 / 文件传输 / 轻聊天的生产文案清洗与 `translate()` 迁出、端口转发去 `· Mux` 与去 `BackdropFilter`、macOS 原生层（`Info.plist` / `MainMenu.xib` / `MainFlutterWindow.swift` / `privileges_scripts`）清零、以及 `vibe_macos_production_guard_test.dart` 全量防回流守卫与回归验收。

---

## 6. 决策台账（Decision Ledger）

| 编号 | 锁定决策 | 理由与权衡 |
|---|---|---|
| **D1** | **本机设置页彻底移除「私有中继网关」卡片与「备选高带宽中继」配置区** | 与 `IOS-15` 严格对齐，彻底杜绝私服域名（`ID / Relay / API`）、`WSS` 与自建节点概念暴露给普通用户；底层配置键与 Rust 核心能力保留，零协议破坏。 |
| **D2** | **远控控制中心彻底移除原生 Metal 逃生开关、缩放滤波与 CAS 滑块，并补齐启动幂等归一化** | 硬件 Metal 零拷贝管线已全量稳定，暴露引擎回退/采样参数会误导普通用户并破坏 120fps 资格；启动归一化（`normalizeLegacyVibeMacOsMetalOptions`）保障老测试版用户平滑升级不锁死在旧路径。 |
| **D3** | **远控诊断浮窗收口为生产态「连接状态」面板；脱敏故障报告保留全部工程字段** | 普通用户只关心直连/中继、延迟、帧率、速率、丢包、流量与切换中继/重试；底层 NAT / L0–L5 / Metal / FEC / Tailscale 细节全部保留在「复制故障报告」文本中，兼顾体验与可排查性。 |
| **D4** | **L3 60 秒防劣化跑分默认在生产界面完全隐藏，仅通过开发者模式 / Option 键触发可见** | 普通用户绝不应看到「防劣化跑分」与 6 段延迟，但 `anti-regression-benchmark-spec.md` 仍依赖 L3 双 Mac 真机打卡；隐藏开发入口实现零生产泄露与零工具链退化双赢。 |
| **D5** | **保留 Tailscale 复用功能，但彻底去工程化（去云厂商名、去探测层级徽章、去 `utun`/`TOFU`、列表隐藏裸指纹）** | Tailscale 是 macOS 开发者刚需特性，应保留配置能力但使用用户可理解的语言，绝不出现「阿里云中继 0 B」「我方服务器」「Standalone LocalAPI」等内部研发表达。 |
| **D6** | **保留邀请码与微信支持流程，统一去除「内测 / Beta」字样** | 与当前真实注册策略保持一致，同时让界面呈现正式发布产品的沉稳专业感。 |
| **D7** | **`VibeDeviceItem.metadataLine` 与 `resolveIsDirectRoute()` 作为 macOS + iOS 共享单一真相源** | 一举根治 macOS 首页/托盘 `macos / MacOS` 重复前缀与 `TS/DERP` 误判直连两类跨端漂移缺陷。 |
| **D8** | **端口转发弹窗纳入零 `BackdropFilter` 静态守卫** | 修复审计发现的 `vibe_port_forward_popover.dart` 在远控视频画布上方使用 `VibeGlassCard` 触发每帧模糊的性能红线遗漏。 |
