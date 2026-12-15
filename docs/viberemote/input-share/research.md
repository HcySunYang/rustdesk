# VibeRemote · 跨 Mac「键鼠共享（Input Share / 软件 KVM）」调研报告

- **文档状态**：`V1.0 · 调研收口完成（D1–D6 全部拍板，可进入正式 spec.md 与排期）`
- **目标场景**：近距离双 Mac（主力示例：有线 Mac mini + Wi-Fi MacBook Pro，微软中国企业网环境），使用同一套 **Apple Magic Mouse + 键盘** 无缝跨机操作，并共享文本、图片与 Finder 文件剪贴板。
- **目标平台**：macOS 优先（Apple-only；后续按需评估 iPadOS 扩展）。
- **关联文档**：[PRD.md](../PRD.md) · [roadmap.md](../roadmap.md) · [p2p-traversal-spec.md](../p2p-traversal-spec.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md)

---

## 1. 需求背景与问题本质

### 1.1 核心痛点
手边并排摆放两台 Mac（当前主力场景：桌面 **Mac mini** 接 Apple Magic Mouse + 键盘走有线网，旁边的 **MacBook Pro** 走公司 Wi-Fi），核心诉求是：
1. **像一台机器一样无缝共享键鼠**：鼠标划过屏幕边缘直接进入另一台 Mac，键盘焦点自动跟随，快捷键原生生效；
2. **无缝共享剪贴板与文件**：文本、截图、`Finder` 内 `Cmd+C` 复制文件 → 另一台 `Cmd+V` 粘贴；
3. **Magic Mouse 手感不妥协**：必须保留像素级平滑滚动、惯性回弹、水平滑动与正确的自然滚动方向；
4. **一键开关、零折腾**：两台设备都已装 VibeRemote，点击「共享键鼠」即可生效，无需额外硬件与复杂配网。

### 1.2 为什么 USB 硬件对拷线（如 ULT-unite USB 2.0 扩展坞）体验极差？
硬件对拷线/键鼠共享扩展坞的核心原理，是在目标机模拟一个**标准通用 USB HID 鼠标（离散滚轮刻度）**：
- **Magic Mouse 是多点触控表面，不是机械滚轮**：macOS 下 Magic Mouse 上报的是连续像素位移（`kCGScrollWheelEventIsContinuous = 1` + `PointDeltaAxis1/2`）与触摸/惯性阶段（`ScrollPhase` + `MomentumPhase`）。硬件对拷线将其压缩为离散的 Line Tick，直接丢失平滑度、惯性回弹与水平触控滑动，造成**明显卡顿**。
- **滚动方向反转**：macOS 的「自然滚动」在物理 HID 鼠标链路被二次翻转，而硬件端转换规则与主控端自然滚动状态不匹配，导致**滚动方向相反**。
- **附加代价**：多一根线占桌面，且 USB 2.0 传大文件慢。

### 1.3 竞品与现有方案横向对比

| 方案 | Magic Mouse 像素滚动与惯性 | 跨 Apple ID / 企业 MDM | 公司网（有线 + Wi-Fi）连通 | 跨机 `Cmd+C/V` 传文件 | 集成与维护成本 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Apple 通用控制 (Universal Control)** | 原生最佳 | ❌ 强绑定同一 Apple ID，且受企业 MDM / AWDL 限制 | 依赖蓝牙 + Wi-Fi Direct，企业环境常不稳定 | 仅拖拽，跨账号不可用 | 免费但不可控 |
| **USB 键鼠共享对拷线** | ❌ 离散滚轮，卡顿且反向 | ✅ | ✅ | 慢（USB 2.0）且依赖驱动 | 占桌面接线 |
| **开源软件 KVM（Deskflow / Input Leap）** | ⚠️ 触控/惯性支持弱 | ✅ | ⚠️ 有线/Wi-Fi 跨 VLAN 或 AP 隔离时难连 | ❌ 无 macOS 原生文件剪贴板 | 需另装并维护双套权限 |
| **VibeRemote「键鼠共享」模式** | ✅ 原生 Pixel + Phase 注入 | ✅ 走 VibeRemote 账号与受信任白名单 | ✅ 内网直连优先 + P2P 打洞 + 雷雳直连 + 中继兜底 | ✅ **底座已支持 Finder 文件复制粘贴** | 复用既有签名、权限与设备簿 |

---

## 2. VibeRemote 底座可复用资产盘点（源码实证）

经逐模块核对源码，VibeRemote **已具备约 80% 的关键能力**：

| 能力域 | 现有实现位置 | 现状与复用度 |
| :--- | :--- | :--- |
| **极速加密输入通道 (`VRI1`)** | [fast_input.rs](../../../src/vibe_p2p/fast_input.rs) | 已实现 UDP 加密输入通道：AEAD 端到端加密、64 位防重放窗口、50ms 乱序重排、10ms 可靠事件重传，**直接复用** |
| **Magic Mouse 接收端像素滚动注入** | [macos_impl.rs](../../../libs/enigo/src/macos/macos_impl.rs) · [input_service.rs](../../../src/server/input_service.rs) | 已实现 `CGEventCreateScrollWheelEvent(ScrollUnit::Pixel)` + `IS_CONTINUOUS=1` + `POINT_DELTA_AXIS_1/2` + `SCROLL_PHASE` + `MOMENTUM_PHASE`，仅需校准主控端采集符号约定 |
| **文本 / 图片剪贴板同步** | [clipboard.rs](../../../src/clipboard.rs) · [clipboard_service.rs](../../../src/server/clipboard_service.rs) | 双向文本、富文本、截图剪贴板已稳定运行，**直接复用** |
| **macOS 原生文件剪贴板** | [pasteboard_context.rs](../../../libs/clipboard/src/platform/unix/macos/pasteboard_context.rs) · [clipboard_file.rs](../../../src/clipboard_file.rs) | 基于 `Cliprdr` 的懒加载流式文件剪贴板（`Cmd+C` 仅传列表，`Cmd+V` 按需拉取）；[build-macos-dev.sh](../../../scripts/build-macos-dev.sh) 已默认编入 `--unix-file-copy-paste`，[vibe_config.rs](../../../src/vibe_config.rs) 已默认开启 `OPTION_ENABLE_FILE_COPY_PASTE = "Y"` |
| **macOS 全局输入拦截经验** | [macos.mm](../../../src/platform/macos.mm) | 隐私屏已使用 `CGEventTapCreate(kCGHIDEventTap, ...)`；首页已完成「辅助功能 + 输入监控」权限引导与 Developer ID 签名公证 |
| **远端屏幕布局元数据** | [message.proto](../../../libs/base/protos/message.proto) (`PeerInfo` / `DisplayInfo`) | 建连即上报被控端全部显示器的 `(x, y, width, height, scale)`，可用于多屏边缘对齐映射 |
| **免确认安全建连与打洞** | [vibe_p2p/](../../../src/vibe_p2p/) · [trusted_devices/](../../../src/trusted_devices/) | 支持受信任设备免弹窗直连、`vr/api` WSS 信令交换内网 IP 与 `L0–L6` 自适应直连/打洞/中继 |

---

## 3. 核心架构设计草案

### 3.1 总体数据流（Zero-Video 轻量会话）

```text
┌─────────────────────────────────────────────┐            ┌─────────────────────────────────────────────┐
│        主控端 Mac (如 Mac mini · 有线)        │            │       被控端 Mac (如 MacBook Pro · Wi-Fi)    │
│                                             │            │                                             │
│  Magic Mouse + 键盘                          │            │  [无视频采集 · 无编码 · 无紫点录屏标]         │
│       │                                     │            │                                             │
│       ▼                                     │            │  ┌───────────────────────────────────────┐  │
│  macos_kvm.mm (CGEventTap)                  │            │  │ input_service + 桌面无回中相对移动     │  │
│   ├─ Local 态: 只读监控边缘撞击 / 切屏热键    │  VRI1 UDP  │  │  ├─ CGEventPost(Pixel 滚动 + Phase)  │  │
│   └─ Remote 态: 拦截消费本地事件             │ ◄════════► │  │  ├─ 原生 CGKeyCode / Flags 注入      │  │
│       · 解耦并隐藏本地光标                   │  (<2-5ms)  │  │  └─ 撞回共享边缘 → 回告 EdgeReturn   │  │
│       · 抓取 DeltaX/Y + Pixel 滚动 + Phase   │            │  └───────────────────────────────────────┘  │
│       · 本地硬逃逸热键 (永远本地拦截)        │   TCP/P2P  │  ┌───────────────────────────────────────┐  │
│                                             │ ◄════════► │  │ clipboard_service + Cliprdr 文件剪贴板  │  │
│  src/vibe_kvm/ (状态机 + 断连/Drop 兜底)     │            │  │  (文本 / 图片 / Finder Cmd+C → Cmd+V)  │  │
└─────────────────────────────────────────────┘            └─────────────────────────────────────────────┘
```

### 3.2 五大关键技术点详解

#### 技术点 1：无视频流会话模式（Zero-Video Session）
- **现状问题**：常规 `Remote`（`ConnType::DEFAULT_CONN`）登录会自动在被控端启动 `video_service`（ScreenCaptureKit 录屏 + 编码推流）与 `audio_service`，既耗电占 CPU，也会触发 macOS 系统顶部紫色录屏图标。
- **最小侵入方案**：
  - 在 [message.proto](../../../libs/base/protos/message.proto) 的 `OptionMessage` 新增字段 `BoolOption disable_video = 24`（仅改动工作区成员 `libs/base`，**零改动 `libs/hbb_common`、零新增 FRB 导出**）。
  - 在 [connection.rs](../../../src/server/connection.rs) 的视频订阅路径检查 `disable_video`：为 `true` 时**不订阅 `video_service` 与 `audio_service`**，仅保留输入、剪贴板、文件剪贴板、`PeerInfo` 与 `VRI1` UDP 通道。
  - 被控端在纯键鼠共享模式下甚至**不需要录屏权限**（仅需辅助功能权限），CPU 占用可控制在 `< 2%`。

#### 技术点 2：主控端 `CGEventTap` 边缘切换状态机与 P0 防锁死逃逸
- 新增独立模块 `src/vibe_kvm/` 与 `src/platform/macos_kvm.mm`：
  - **状态流转**：`Idle` → `ActiveLocal`（控制本机） ↔ `ActiveRemote`（控制远端 Mac）。
  - **进入 Remote 态**：
    - 边缘触发：光标触达预设共享边（左/右/上/下）并满足防误触门禁（如持续外推 `60–80 ms` 或溢出位移 `≥ 12 px`，避免误触屏幕四角热角、右上角按钮或右侧滚动条）；
    - 热键触发：支持自定义快捷键秒切（如 `Ctrl+Opt+←/→`）。
  - **Remote 态行为**：
    - `CGEventTap` 返回 `NULL` 消费本地物理键鼠事件；
    - 调用 `CGAssociateMouseAndMouseCursorPosition(false)` 解耦本地光标，并隐藏光标（或停靠边缘锚点）；
    - 读取原生 `kCGMouseEventDeltaX/Y`（保留苹果原生指针加速度），读取原生 `kCGKeyboardEventKeycode` + `CGEventFlags`（Mac ↔ Mac 同构键值直通，避免键位映射偏差）。
  - **P0 防锁死安全红线（不可妥协）**：
    1. **本地硬逃逸热键**（如 `Ctrl+Opt+Cmd+Esc` 或快速连按 3 次 `Esc`）：在 `CGEventTap` 回调最顶部判断，永远本地生效、强制释放拦截并恢复光标；
    2. **断连/超时/崩溃兜底**：连接断开、心跳超时（如 `1.5s`）、`kCGEventTapDisabledByTimeout` 无法恢复或进程退出时，由 `Drop` + `atexit` 强制调用 `CGAssociateMouseAndMouseCursorPosition(true)` + 显示光标 + 关闭 EventTap，并触发远端 `release_device_modifiers()` 防止修饰键卡键。

#### 技术点 3：解决现有 `enigo` 相对鼠标的“边缘回中”陷阱（关键代码实证）
- **发现的隐藏大坑**：现有 [macos_impl.rs](../../../libs/enigo/src/macos/macos_impl.rs) 中的 `mouse_move_relative` 是面向 3D/FPS 游戏设计的——当光标距边缘小于 `5%`（至少 `50px`）时，会**强制把光标重置回屏幕正中央**。如果直接复用，鼠标将完全无法点击 MacBook Pro 的菜单栏和 Dock。
- **正确方案（桌面级多屏无回中相对移动 + 边界回告）**：
  - 在 macOS 注入层新增**桌面级相对移动**：基于被控端所有显示器的**真实矩形集合（Rect List，兼容 L 型错位排列与负坐标原点）**直接累加 `dx/dy` 更新真实光标位置，绝不回中、也不会卡入 L 型空白死角；
  - 同样，主控端只对**最外侧的“开放共享边”**触发切屏（自动跳过本机多屏之间的内部接缝），并监听 `CGDisplayRegisterReconfigurationCallback` 自动适配显示器热插拔；
  - 当被控端真实光标撞回与主控端衔接的外侧共享边缘（例如 MBP 在右侧时，光标撞到 MBP 最左边界且持续 `dx < 0` 超过防误触阈值）时，被控端发送一个极轻量的 `KvmEdgeReturn { y_ratio }` 事件给主控端；
  - 主控端切回 `ActiveLocal`，并将本机光标精准放置到对应共享边的垂直/水平比例位置。
  - **额外好处**：即使你中间直接用手摸了 MacBook Pro 自带触控板改变了光标位置，再移回边缘切换时也完全自然，不会出现虚拟坐标脱节造成的瞬移。

#### 技术点 4：彻底根治 Magic Mouse 滚动（卡顿、反向、无惯性）
- 主控端 `macos_kvm.mm` 从 `kCGEventScrollWheel` 原样采集：
  - `is_continuous`（`kCGScrollWheelEventIsContinuous`）
  - `point_delta_y / point_delta_x`（`kCGScrollWheelEventPointDeltaAxis1/2`）
  - `scroll_phase`（`kCGScrollWheelEventScrollPhase`）
  - `momentum_phase`（`kCGScrollWheelEventMomentumPhase`）
- 透传至被控端已有 `MOUSE_TYPE_TRACKPAD` 路径（[input_service.rs](../../../src/server/input_service.rs) → [macos_impl.rs](../../../libs/enigo/src/macos/macos_impl.rs)）。
- **方向校准**：主控端 `CGEventTap` 采集到的 `PointDelta` 已经反映了主控端的「自然滚动」偏好，被控端通过 `CGEventPost` 注入像素增量时 macOS 不会二次反转；只需将 `input_service.rs` 与 `macos_impl.rs` 的现有符号翻转统一校准，即可保证双机滚动方向 100% 一致（UI 同时保留「反转滚动方向」微调项作为兜底）。
- **已知 macOS 边界（透明说明）**：Magic Mouse 的单指竖直/水平平滑滚动、惯性回弹、左右中键点击均可 100% 原生透传；但系统级多指私有手势（如双指轻拍触发 Mission Control、浏览器前进/后退私有手势）属于 macOS 私有 `NSEvent/IOHID` 手势通道，第一阶段建议通过键盘快捷键（`Ctrl+↑`、`Cmd+[` / `Cmd+]`）替代，后续按需评估扩展。

#### 技术点 5：微软中国企业网（有线 + Wi-Fi）低延迟连通策略
键鼠共享对带宽几乎无要求（每秒仅几 KB），但**对延迟极其敏感**（`< 10ms` 接近原生，`< 25ms` 可用，`> 60ms` 明显发飘）：
1. **优先级 1 · 雷雳/USB-C 线直连（Thunderbolt Bridge，`bridge0`）**：`< 0.3 ms` 延迟 + `10–20 Gbps` 跨机文件复制速率，完全不经过公司交换机策略（可选物理外挂，插上线自动命中）。
2. **优先级 2 · 企业内网三层直连（`L0 Host Candidate`）**：即使有线 Mac mini 和 Wi-Fi MacBook Pro 不在同一个广播子网（mDNS/LAN 广播收不到），VibeRemote 通过 `vr/api` `/api/vr/signal` 交换双方真实内网 IP 后，只要公司内网三层路由互通，即可直接走内网 UDP 直连（通常 `1–5 ms`、0 云中继流量）。
3. **优先级 3 · 既有 P2P 打洞 / 阿里云中继兜底**：若企业策略彻底隔离有线 ↔ Wi-Fi 内网通信，仍可保底连通，但需在菜单栏延迟胶囊显著标注当前 RTT（如提醒走中继延迟偏高，建议检查同 Wi-Fi 或插雷雳线）。

---

## 4. 产品交互草案（对齐现有「星港工作台」）

1. **首页入口**：在 [vibe_home_workbench.dart](../../../flutter/lib/desktop/pages/vibe_home_workbench.dart) 的设备卡片快捷操作栏，于 `进入桌面 / 文件 / 终端 / 端口` 旁新增 **`共享键鼠`** 主操作按钮。
2. **极简屏幕相对位置配置**：仿 macOS「显示器排列」的可拖拽双屏示意图，设置 MacBook Pro 位于 Mac mini 的 **左 / 右 / 上 / 下** 及大致垂直对齐，首次配置后本地持久化记住。
3. **菜单栏常驻控制**：开启键鼠共享后无需保持主窗口在前台；顶部 macOS 菜单栏显示轻量状态（当前焦点机 + 实时路径与延迟，如 `⌨️ MBP · LAN 1.8ms`），支持一键暂停/恢复/断开。
4. **焦点切换视觉提示**：
   - 切到远端 Mac 时，在主控端屏幕对应共享边缘呈现极细液态玻璃呼吸边线（或 `1.2s` 淡出小胶囊 `→ 已切换至 MacBook Pro`），避免误以为卡死或打字打错窗口。
5. **剪贴板与文件互拷体验**：
   - 文字与截图：直接 `Cmd+C` → 滑过去 `Cmd+V`，全自动无感；
   - 文件/文件夹：复用原生 `Cliprdr` 文件剪贴板，Finder `Cmd+C` → 滑过去 Finder `Cmd+V`；大文件传输时在菜单栏提供轻量进度提示与取消入口。

---

## 5. 分阶段演进路线建议

| 阶段 | 范围 | 核心交付 |
| :--- | :--- | :--- |
| **Phase K1a · 基础闭环** | 单主控核心可用（优先替换硬件对拷线） | `OptionMessage.disable_video` 无视频会话 + `src/vibe_kvm/` & `macos_kvm.mm` (`CGEventTap` 边缘/热键切换、可指定屏幕与边缘、四角死区防误触 + P0 本地逃逸与断连兜底) + 多屏矩形集合无回中相对移动与边缘回告 + Magic Mouse 像素滚动与方向校准 + 文本/图片/Finder 文件 `Cmd+C/V` 剪贴板 + 首页按钮与摆位 UI |
| **Phase K1b · 跨边缘拖拽** | 原生文件跨边拖入 AI Chatbox / IDE / 浏览器 | 基于 `NSPasteboardNameDrag` + 源端 `Esc` 优雅取消 + 目标端透明 `NSPanel` `beginDraggingSessionWithItems:` 发起真实 macOS 系统拖拽；`< 50MB` 附件局域网极速预落地真实 `file://` URL（确保 Electron/Chromium AI Agent Chatbox 100% 兼容，延迟清理缓存），大文件走流式承诺 + 进度提示；单主控下同时支持 `Mac mini → MBP` 与 `MBP → Mac mini` 双向拖拽 |
| **Phase K2 · 体验精修** | 稳定性与手感极致打磨 | 多显示器精确高度对齐、合盖/休眠唤醒自动无感重连、`bridge0`（雷雳网桥）直连优先探测、滚动速度/方向与边缘防误触延迟微调、大文件传输进度浮窗 |
| **Phase K3 · 进阶扩展（按需）** | 多机与双向协同 | 双向随时接管（MBP 触控板亦可反控 Mac mini）、1 拖 N 多台 Mac / iPad 共享 |

### 对既有功能的零回归承诺
- **零侵入既有视频远控路径**：所有新逻辑封装在 `src/vibe_kvm/`、`src/platform/macos_kvm.mm` 与 `disable_video == true` 分支内；普通远控桌面会话 100% 走原有代码，不影响现有视频画质、编码与 [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md) 锁定基线。
- **安全与权限边界**：全程复用现有受信任设备加密握手与 `VRI1` AEAD 加密，绝不裸奔传输按键与剪贴板明文。

---

## 6. 待讨论与拍板清单（请逐项确认）

后续我们围绕以下 **6 个具体问题** 讨论定稿，确认后即可沉淀为正式 `spec.md` 并排入 [roadmap.md](../roadmap.md)：

- **`[D1]` 双机内网互通实测（已实测完成 ✅）**：
  - **结论**：🟢 **双机内网完全直通（无企业 Wi-Fi 客户端隔离）**！当前 Mac mini 的 Wi-Fi 接口（`en1`）与 MacBook Pro 处于同一企业 Wi-Fi `/19` 子网，ARP 直接解析对端并完成 `10/10` 次 TCP 直连握手。
  - **延迟画像（冷探测 TCP 握手，双跳 Wi-Fi）**：`min = 12.7 ms`、`P50 = 26.8 ms`、`max = 88.5 ms`（单向约 `6–13 ms`，偶发 Wi-Fi 省电 DTIM 尖刺；持续 `VRI1` UDP 鼠标流 + macOS `SO_NET_SERVICE_TYPE` WMM 高优先级队列可显著压低抖动）。
  - **提前识别的 3 个真实工程细节**：
    1. **macOS 防火墙隐身模式（Stealth Mode）**：会静默丢弃 ICMP `ping` 及未放行端口探测包（因此不能用 ping 判定离线）；需依赖 Developer ID 正式签名的 `VibeRemote.app` 自动通过系统防火墙放行，并提醒开启 macOS 15+「本地网络」权限；
    2. **MBP 开启了 `Private Wi-Fi address: Rotating`**：DHCP 内网 IP 会随 MAC 轮换变化，**绝不能依赖手写静态 IP**，必须由 VibeRemote `/api/vr/signal` 自动交换实时内网候选地址；
    3. **极速可选增强**：无线直连已完全可用；若后续希望消除双跳 Wi-Fi 偶发 `80ms` 尖刺并获得 `10Gbps` 传文件体验，架构上优先支持自动探测 `bridge0`（雷雳/USB-C 线直连，`< 0.3 ms`）。
- **`[D2]` 主从模式选择（已拍板 ✅）**：**V1 采用单向主控**（谁发起「共享键鼠」谁是主控端，主力场景为 Mac mini 的 Magic Mouse + 键盘控制 MacBook Pro；文本/图片/Finder 文件剪贴板天然双向，需要反控时可从 MBP 端发起切换主从；真·自动双向互控留待后续按需演进）。
- **`[D3]` 桌面物理摆位与显示器数量（已拍板 ✅）**：
  - **真实环境**：Mac mini 接 2 块显示器，MacBook Pro 接 1 块外接显示器（即双机均为多屏拓扑），且两台设备摆放位置不固定。
  - **产品与技术方案**：每台 Mac 自身的多屏数量、分辨率与排列关系 **100% 自动探测并响应热插拔**（本地 `CGDisplayBounds` + `CGDisplayRegisterReconfigurationCallback`，远端 `PeerInfo.displays`）；UI 提供**上下左右快捷切换 + 仿 macOS「显示器排列」的整体拖拽贴靠**，随时可调。内部仅对开放外侧共享边触发切屏（不干扰本机双屏内缝），被控端基于多屏真实矩形集合做无回中相对移动（兼容 L 型多屏与负坐标）。
- **`[D4]` 切换触发偏好（已拍板 ✅）**：
  - **双模式支持**：同时支持 **「屏幕边缘滑动自动切 + 快捷键随时切」**，并支持一键临时关闭边缘自动切（仅保留快捷键模式）。
  - **允许自定义切出边缘**：用户可自由指定从 **Mac mini 哪块屏幕的哪条外边（左 / 右 / 上 / 下）** 切出（与双屏摆位图联动：拖动贴靠即生效，也支持直接下拉/单选指定，默认对边进入与返回）。
  - **默认防误触与逃逸**：共享边两端默认保留 `~60px` 四角死区（避开触发角、菜单栏右上角、窗口按钮与 Dock 角落）+ 轻度外推阈值（`60–80ms` / `12px`），并始终保留本地硬逃逸热键（如 `Ctrl+Opt+Cmd+Esc`）。
- **`[D5]` 跨机文件传输交互（已拍板 ✅）**：
  - **强需求确认**：在保留 Finder `Cmd+C / Cmd+V` 文件剪贴板的同时，**必须支持鼠标拖着文件跨过屏幕边缘直接松手投递**（核心场景：从 A 机文件夹拖图片/日志/代码/文档，直接扔进 B 机的 AI Agent Chatbox / Cursor / 浏览器 / Finder）。
  - **架构方案**：源端监控 `NSPasteboardNameDrag` + `LeftMouseDragged` 撞边 → `Esc` 优雅取消源端拖拽防误落桌面 → 目标端通过 `1×1` 透明辅助 `NSPanel` 调用 `beginDraggingSessionWithItems:` 发起真实 macOS 系统拖拽（`< 50 MB` 文件经内网极速预落地为真实 `file://` URL 以保证 Electron/Chromium 聊天框 100% 兼容并延迟清理，大文件走流式承诺/进度条）；单主控下同时支持 `Mac mini ↔ MBP` 双向跨边拖放。
  - **交付节奏**：拆分为 `K1a`（基础键鼠 + `Cmd+C/V` 先可用）与紧随其后的 `K1b`（跨边缘原生拖拽专项）。
- **`[D6]` 网络选路与雷雳线备选（已拍板 ✅）**：
  - **自动多路径择优（零配置）**：平时默认走已实测直通的企业 Wi-Fi 内网直连（`en1` 同 `/19` 子网，配合 WMM 交互高优先级压低抖动），同时将 **USB-C / 雷雳线直连（Thunderbolt Bridge `bridge0`，`< 0.3 ms` + `10 Gbps`）** 列为最高优先级自动候选通道——插线即无感提速（尤其利好 `K1b` 大文件跨边拖拽），拔线/不插线自动无缝走无线内网直连，既有 P2P 打洞 / 中继作为最终保底。
