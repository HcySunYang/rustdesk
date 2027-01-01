# VibeRemote · iOS / iPadOS 远控体验全面重构规格说明书（V2.0 · Darkroom & UU-Aligned）

> **文档定位**：针对首版 TestFlight（`Phase 2 · IOS-1..IOS-9`）真机实测暴露的 4 项严重体验问题，从第一性原理出发重构 VibeRemote 移动端**远控会话主视口、键盘/输入法体系、操作面板组织与主机分辨率策略**的单一真相源（Spec SSOT）。
>
> **执行纪律**：严格遵循 **「Figma 先行（`IOS-10` 视觉签字）→ 规格落地 → 编码交付（`IOS-11`–`IOS-14`）」**。
> **关联文档**：[outline.md](../outline.md)（Phase 2B `IOS-10`–`IOS-14`）· [roadmap.md](../roadmap.md) · [spec.md](./spec.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [keyboard-fidelity-spec.md](../keyboard-fidelity-spec.md) · [PRD.md](../PRD.md) · [anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md)

---

## 1. 第一性原理诊断：首版 TestFlight 真机 4 大严重问题复盘

| # | 真机实测痛点 | 源码级根因定位 | 第一性原理结论（V2.0 铁律） |
| :--- | :--- | :--- | :--- |
| **#4 (P0)** | **连上 Mac 后，被控 Mac 的物理分辨率被自动改掉了**，窗口布局被搅乱，非常难受 | `vibe_display_utils.dart::VibeIosAutoHiDpiPreference.load()` 默认返回 `true`（`"Y"`）；`vibe_ios_remote_page.dart::_tryAutoMatchMobileHiDpi()` 在首帧与每次 `FfiModel` 更新时自动调用 `bind.sessionChangeResolution(...)`，向被控 Mac 发送 `Misc::ChangeResolution` 强制重设物理显示模式 | **主机原生分辨率神圣不可侵犯（Host-Faithful Display）**：手机是观察与遥控电脑的「窗口」，绝非替代电脑的主显示器。**永远遵循电脑端当前分辨率，电脑什么样子，手机就原样呈现什么样子**；移动端只做本地无损适应/双指缩放（复用既有原生 Metal Display P3 Bicubic/CAS 管线），**iOS 建连/重连/旋屏/切屏路径严禁自动调用 `sessionChangeResolution`** |
| **#1 (P0)** | **远控界面丑陋拥挤，且强塞本地「Prompt 输入框」，无法像真实键盘一样用搜狗等系统输入法直接对着 Mac 光标打字，也缺少内置电脑键盘** | ① 远控页随系统浅色模式渲染了大片刺眼白底圆角胶囊（`rgba(255,255,255,0.94)`）夹击暗色 IDE 画面；② 顶栏在 `393pt` 竖屏严重拥挤，导致「屏幕」页签被 `Relay · 330ms` 胶囊裁切重叠；③ 底部强驻 130pt 白色 `VibeIosPromptBar` 强迫先在本地框打字再点「发送」，而原生隐藏软键盘深藏在控制中心内；④ 既有 `_handleIosSoftKeyboardInput` 在 `composingLength == newStr.length` 时仍漏发未上屏拼音字母且连续退格容易撞空缓冲区 | ① **纯暗房画布原则（Always-Dark Cinema Chrome）**：无论 iOS 系统是浅色还是深色模式，进入远控会话后全部浮层强制采用纯黑/深石墨暗房外观，把 100% 视觉焦点还给 Mac 画面；② **零顶栏干扰 + 双模式统一键盘坞（`输入法` \| `电脑键盘` + `×`）**：点「键盘」直呼系统输入法（搜狗/苹果拼音/听写），文字经严格 `composing` 门控直接落在远程 Mac 光标处（零中间输入框），一键切「电脑键盘」提供 2 页滑动 Mac 全键盘与组合键锁定模式 |
| **#2 (P1)** | **主视口界面组织零散**（顶栏 + 右侧紫色大悬浮球 + 底部白色大胶囊三方抢地盘），不如 UU 远程清爽顺手 | `vibe_ios_remote_page.dart` 同时挂载了 `VibeIosTopBar`、`VibeIosFloatingOrb` 与 `VibeIosPromptBar`，遮挡代码区且操作入口分散 | **对齐 UU 远程极简主布局**：纯黑画布 + 仅左上角 1 枚极简网络信号格微标（点击看诊断 HUD）+ 底部固定 **4 槽位暗色操作栏**（`展开所有窗口` / `显示桌面` / `键盘` / `操作`）+ 相对光标模式下可开关的**半透明悬浮鼠标左右中键与竖向滚轮条**；移除顶栏、移除紫色悬浮球、移除常驻 Prompt 大胶囊 |
| **#3 (P1)** | **控制项平铺冗长，缺少清晰分组收纳** | `VibeIosControlCenterSheet` 将 5 大分组全部垂直摊开在单张长 Sheet 中，高频动作与低频高级参数混杂 | **统一暗色「操作」Bottom Sheet（上半屏保持 Mac 画面可见，底栏 4 键常驻不隐藏）**：顶部 1 行轻量隐私/外设状态条 → 横向高频方圆快捷瓷砖（`退出远控`/`旋转屏幕`/`声音`/`仅观看`/`小窗`/`虚拟屏`）→ 「操作」直出区（`屏幕触控\|鼠标指针` 分段 + `显示鼠标按键` 开关 + `指针灵敏度`）→ 6 大分组二级入口（`画质` / `屏幕` / `外设` / `安全` / `工具` / `更多`），砍掉全部游戏按键映射废项 |

> **架构红利核验**：经源码核查，被控端 macOS 的 `src/server/input_service.rs` 与 `libs/enigo/src/macos/macos_impl.rs::key_sequence` 已通过 `CGEventKeyboardSetUnicodeString` 原生支持任意中文/Unicode 字符直输远程光标，且 `src/client.rs::KEY_MAP` + `sessionInputKey` 已完整支持全部 `F1–F12`、方向键、`Esc`/`Tab`/`Del`/`Home`/`End`/`PgUp`/`PgDn`/`CapsLock` 与 `Control`/`Shift`/`Option`/`Command` 组合键。**因此本轮 V2.0 改造 100% 为 Flutter 客户端与视觉层重构：0 Rust 改动、0 FRB 改动、0 `libs/hbb_common` 改动、0 `deploy/` 改动，100% 完整保留 `IOS-1`–`IOS-8` 已交付的 Metal Display P3 零拷贝渲染、`vibe_p2p`/Tailscale、系统级 PiP、端口转发应用内 Safari、文件传输、终端与隐私屏底层能力。**

---

## 2. 核心原则与零妥协红线（V2.0 Invariants）

1. **主机原生分辨率铁律（P0）**：
   - 彻底移除 `vibe_ios_remote_page.dart` 中 `_tryAutoMatchMobileHiDpi()` 的全部自动调用；
   - `VibeIosAutoHiDpiPreference` 彻底废弃自动改分辨率语义（即使旧版 TestFlight 在本机持久层写过 `"vibe-ios-auto-hidpi" = "Y"`，升级 V2.0 后也**绝不**触发任何自动 `sessionChangeResolution`）；
   - 远控建连、断线重连、横竖屏旋转、多屏切换均严格保持被控 Mac 原生分辨率分毫不动，客户端默认以 `Adaptive` 适应屏幕模式在纯黑画布居中呈现，支持随时双指捏合无损缩放与双指双击复位。
2. **纯暗房远控视觉语言（Always-Dark Remote Chrome）**：
   - 掌上星港工作台（`P02`）、登录（`P01`）、设置与账号中心继续遵守 `VibeGlass` Light/Dark 双模式；
   - **只要进入远控会话页（`VibeIosRemotePage`），强制独立锁定暗房令牌**（不随系统 Light 变白）：
     - 画布底色：`#000000`（纯黑，兼顾 OLED 省电与原生 `CAMetalLayer` 挖洞零色差黑边）
     - 底部固定栏：`#0A0B0E`（顶边 `0.5pt` `#222630`）
     - 弹出面板（操作 Sheet / 键盘坞头 / 二级页）：`#1C1E24`（不透明度 `0.97`，严禁任何每帧 `BackdropFilter`）
     - 分组卡片 / 控件槽：`#282B33` / `#2C2F38`（分割线 `#353944`）
     - 虚拟键盘底板：`#0E1015`，键帽：`#262932`（按下 `#3A3F4D`，功能键 `#1D2028`）
     - 激活强调色：VibeRemote 星轨靛蓝 `#4F7CFF`（高亮/开启态，兼容色盲辨识与高对比度 `>= 4.5:1`）
     - 语义警示色：琥珀 `#F59E0B`（隐私未开 / 中继提醒）、翡翠 `#10B981`（P2P 优良 / 隐私已保护）、珊瑚红 `#EF4444`（弱网告警 / 退出远控危险操作提示）
     - 主文字 `#F3F5F9`、次文字 `#9CA3B2`、弱文字 `#6B7280`。
3. **性能、触控与双语硬门禁**：
   - 远控视频画布之上 **0 个每帧 `BackdropFilter`**（继续由 `vibe_legacy_ui_guard_test.dart` 守护）；
   - 所有可点击控件热区严格 `>= 44 × 44 pt`（视觉可精致紧凑，热区用透明 `Padding` 撑足）；
   - 100% 文本走 `VibeL10n` 双语（简体中文 / English，过 `vibe_l10n_guard_test.dart`），在 `393pt` 窄屏零截断、零重叠；
   - 100% 避让刘海 / 灵动岛（Dynamic Island）与底部 Home Indicator；
   - 100% 保留 `IOS-4` 原生 `CAMetalLayer` 透明挖洞与 `IOS-8` 后台 PiP 暂停绘制护栏。

---

## 3. 详细交互与界面规格

### 3.1 远控主视口布局（对应 Figma `P08` & `P12`）

#### A. 竖屏主力态（iPhone `393 × 852`）
- **画布区**：全屏 `#000000` 纯黑背景（原生 Metal 激活时安全区内透明挖洞），Mac 原生画面居中按比例完整展示（上下留纯黑信箱区，绝不拉伸变形、绝不改动 Mac 分辨率）。
- **左上角极简信号徽章（`VibeIosSignalBadge`）**：
  - 位于安全区左上角（`top: padding.top + 8, left: padding.left + 12`），视觉 `28 × 28 pt` 圆角 `7pt` 深灰微透胶囊（`#14161B` @ `0.82`，描边 `0.5pt` `#FFFFFF1A`），点击热区 `44 × 44 pt`；
  - 内部为 4 格竖条信号图标，实时映射链路健康度：
    - 4 格翡翠绿（`#10B981`）：P2P / Tailscale 直连且 `RTT <= 45ms`；
    - 3 格琥珀黄（`#F59E0B`）：Relay 中继 或 `45ms < RTT <= 130ms`；
    - 1–2 格珊瑚红（`#EF4444`）：`RTT > 130ms` 或重连中；
  - **交互**：轻点徽章展开紧凑的「链路状态 & P2P 诊断 Sheet」（复用既有 `VibeIosDiagnosticsSheet` 并补齐 `P2P/Relay · RTT · FPS · 码率 · 本次流量` 顶部概览）；可在「操作 → 更多」开关隐藏。
- **统一液态玻璃重连卡片（仅断线重连态出现）**：
  - 仅在 `vibeReconnectState.active == true` 时出现，与首次连接 `VibeGlassLoadingCard` 同源（星轨旋转环 + 居中液态玻璃卡 + 胶囊操作按钮，详见 [remote-session-exit-and-reconnect-ux-spec.md](../remote-session-exit-and-reconnect-ux-spec.md)），居中于可见画布视口（自动避让底栏与软键盘）且不阻挡左上角信号微标，正常态完全不可见。
- **底部固定 4 槽位操作栏（`VibeIosBottomActionBar`）**：
  - 贴底固定，内容区高 `54 pt` + `padding.bottom`（Home Indicator 安全区），背景 `#0A0B0E`，顶部 `0.5pt` 分割线 `#222630`；
  - 保持 4 槽位极简视觉节奏（选中态高亮 `#4F7CFF`，每枚独立可点热区严格 `>= 44 × 44 pt`）：
    1. **`[ ◀ | ▶ ] 切桌面`**（`Spaces` 双半键 · `IOS-19`）：左侧点击发送 `Control + ←`（`VK_LEFT`, `ctrl: true`），右侧点击发送 `Control + →`（`VK_RIGHT`, `ctrl: true`）；双半键各自拥有独立按压微高亮与轻触觉反馈，支持无延迟连续点击跨越多个 macOS 桌面空间；
    2. **`展开所有窗口`**（`Windows`）：图标 `grid_view_rounded`，点击向 Mac 发送 `Control + ↑`（`sessionInputKey(name: 'VK_UP', ctrl: true, press: true)`）；
    3. **`键盘`**（`Keyboard`）：图标 `keyboard_rounded`，点击打开/切换统一双模式键盘坞（`输入法` \| `电脑键盘`）；打开键盘坞时键盘坞接管底部区域（带 `×` 键收起回归底栏）；
    4. **`操作`**（`Actions`）：图标 `tune_rounded`，点击展开/收起统一「操作」Bottom Sheet；Sheet 展开期间，底栏**保持常驻置底**，`操作` 图标呈蓝色激活态，再次点击即可收起。（原「显示桌面 `⌘+F3`」收纳至「操作」快捷瓷砖行。）
- **相对光标模式悬浮鼠标按键与滚轮条（`VibeIosFloatingMouseOverlay`）**：
  - **显隐规则**：仅在 `effectiveMode == trackpad`（鼠标指针模式）**且** `showMouseButtons == true` **且** 键盘坞关闭 **且** 操作 Sheet 关闭 **且** 未处于 View-Only 时显示；
  - **下方居中左右键**（位于 4 槽位栏上方 `28 pt` 处，居中间距 `44 pt`）：
    - 左键圆钮（`52 × 52 pt`，`#1E222B` @ `0.78`，按下态 `#4F7CFF` @ `0.85`）：内置精致鼠标线框图标（左半按键高亮）；支持**轻点左键、双击、按住不放 + 另一手指滑动触控画布实现无压力跨屏拖拽/选代码**（`onPointerDown` 发 `mousedown(left)`，`onPointerUp`/`onPointerCancel` 保证必发 `mouseup(left)`，绝不卡键！）；
    - 右键圆钮（`52 × 52 pt`，右半按键高亮）：点击发 `mouseclick(right)`（按下发 down、抬起发 up）；
  - **右侧边缘中键 + 竖向滚轮条**（贴右安全区 `12 pt`，垂直位置在画面下缘至左右键之间）：
    - 中键圆钮（`44 × 44 pt`，滚轮位高亮）：点击发鼠标中键（快速关闭 IDE/浏览器标签页或后台打开链接）；
    - 竖向滚轮滑条（`34 × 116 pt` 圆角胶囊 `#1E222B` @ `0.78`，内置可拖拽白色圆角滑块 `▲ • ▼`）：按住滑块上下拖动连续发送 `trackpad` 像素级平滑滚动（复用既有 `VibeIosSmoothScrollAccumulator`），松手平滑回中，点击上下三角单步微滚。
  - **多指防冲突隔离**：所有悬浮鼠标按钮均独立使用 `Listener` 消费自身 pointer ID，并避免干扰画布上另一根手指的相对光标移动（实现「左手按住左键圆钮 + 右手在画布划动选中多行代码 / 拖动窗口」的丝滑操作）。

#### B. 横屏远控态（iPhone `852 × 393`）与 iPadOS（`1194 × 834`）（对应 Figma `P12`）
- **iPhone 横屏（`852 × 393`）**：
  - 视频画布铺满横向宽屏；左上角保留极简 4 格信号徽章（避让横向灵动岛安全区 `padding.left + 8`）；
  - 底部固定 4 槽位栏自动收紧为 **`42 pt` 紧凑单行横排**（图标 + 文字同行横排 `展开所有窗口` | `显示桌面` | `键盘` | `操作`）并附右侧 1 枚极简收起箭头，可一键折为右下角半透明小把手实现 100% 全屏无遮挡；
  - 悬浮鼠标左右键自动移至左下拇指区（`46×46pt`），滚轮条保持右侧，不压住中间代码区；
  - 展开「操作」Sheet 时自动切换为**右侧抽屉（宽 `360 pt`，满高）**，左半屏幕 Mac 画面持续可见。
- **iPadOS 横屏（`1194 × 834`）**：
  - 同样遵循暗房极简画布 + 左上角信号微标 + 底部居中精致浮岛式 4 槽位栏（宽 `420 pt`，圆角 `18pt`，距底 `10pt`）；
  - 检测到外接蓝牙键鼠 / iPad Magic Keyboard（`VibeIosInputObserver`）时：自动隐藏悬浮鼠标按键与滚轮条，在右上角亮起极简微徽章 `外接键鼠直通中`，物理键盘全键与触控板滚轮 100% 直通远程 Mac；
  - 点击「操作」从右侧滑出 `360 pt` 暗房面板，不遮挡左侧主力编码视口。

---

### 3.2 统一双模式键盘坞（`VibeIosKeyboardDock` · 对应 Figma `P10` & `P11`）

点击底栏 **`键盘`** 后，底部固定 4 槽位栏切换为**统一暗色键盘坞**：

#### 顶部共享切换栏（高 `44 pt`，背景 `#1A1D24`，底部 `0.5pt` 分割线 `#2B303C`）
- 左半 Tab：**`输入法`**（选中时文字 `#4F7CFF` + 底部 `2pt` `#4F7CFF` 指示条）
- 右半 Tab：**`电脑键盘`**（选中时文字 `#4F7CFF` + 底部 `2pt` `#4F7CFF` 指示条）
- 最右侧：**`×`** 圆形关闭按钮（`24×24pt` 视觉、`44×44pt` 热区，点击彻底收起系统键盘或电脑键盘、释放全部按住的修饰键、复位画布防遮挡偏移并恢复 4 槽位底栏）
- 记忆用户上次使用的 Tab（`vibe-ios-keyboard-tab`: `'ime'` | `'virtual'`，默认 `'ime'`）。

#### Tab 1：`输入法`（直连光标系统输入法引擎 · `VibeIosDirectImeController`）
- **体验目标**：点击「键盘」即直接呼出手机当前系统输入法（如搜狗九宫格/全键、苹果自带拼音/英文、系统语音听写），**界面上没有任何多余的本地文本框**，打字、选词、退格、换行、语音听写**实时直接作用于远程 Mac 的当前光标处**（包括 VS Code / Cursor / 终端 / 浏览器 / macOS 锁屏密码框）。
- **第一性原理工程算法（彻底根治上游 RustDesk 中文输入法抖动与退格截断 Bug）**：
  1. **零占地隐藏输入宿主**：在键盘坞切换栏内部挂载一个 `SizedBox(width: 1, height: 1)` 透明 `EditableText`/`TextField`（`autocorrect: false`, `enableSuggestions: true`, `keyboardType: TextInputType.multiline`, `textInputAction: TextInputAction.newline`），切至 `输入法` Tab 自动请求焦点唤起原生键盘，点击 Mac 画面画布移动光标时**不强制收起键盘**（让用户可随时点选另一个输入框继续打字，仅点击 `×` 或切回底栏/打开操作面板时收起！）。
  2. **16 字符哨兵缓冲区（无限退格不撞墙）**：
     - 初始文本为 16 个哨兵字符（如 `'1' * 16`），光标固定置于末尾；
     - 每次提交更新后，若 `composing` 已折叠且当前缓冲长度 `< 6` 或 `> 64`，则在静默锁（`_suppressNextChange = true`）下把控制器重置回 `'1' * 16` 且光标置末——确保用户即便对着 Mac 已有代码连续狂按 50 次退格键，每一次都能精准发送 `VK_BACK` 绝不失效！
  3. **严格 `composing` 未上屏门控（搜狗九宫格 / 苹果拼音零抖动核心）**：
     - 计算已确定文本边界：`committedEnd = (val.composing.isValid && !val.composing.isCollapsed) ? val.composing.start.clamp(0, val.text.length) : val.text.length`；
     - 仅截取 `currentCommitted = val.text.substring(0, committedEnd)`，与上一次 `lastCommitted` 求最长公共前缀 `common`；
     - **当用户正在搜狗九宫格敲拼音选候选词时，`currentCommitted` 不变 → 0 按键发往远程，彻底消除「先打出一串乱码拼音再狂删」的灾难！**
     - 当候选词上屏（或连续敲词导致前段自动提交）时：
       - 删除数 `delCount = lastCommitted.length - common` → 发送 `delCount` 次 `sessionInputKey(name: 'VK_BACK', press: true)`；
       - 新增串 `added = currentCommitted.substring(common)` → 按 `\n` 拆分：
         - 每个 `\n` 发送 `sessionInputKey(name: 'VK_RETURN', press: true)`；
         - 单个 `' '` 发送 `sessionInputKey(name: 'VK_SPACE', press: true)`；
         - 非空文本段（无论单字 ASCII、符号、还是整句中文/听写结果）直接调用 `bind.sessionInputString(sessionId, value: segment)` → macOS 被控端通过 `CGEventKeyboardSetUnicodeString` 零剪贴板污染、原子级注入当前光标！
         - *(特别兜底)*：若 `added` 为单个 ASCII 字母/数字且当前无非 ASCII 字符，可选走 `sessionInputKey(name: ch, press: true)` 或 `sessionInputString`（两者在 macOS `process_chr` 均走 `en.key_sequence`，完全一致；单字符控制符 `\t` 映射 `VK_TAB`）。
  4. **软键盘与底部面板磁吸紧贴联动**：
     - 统一遵循 **§3.5 底部面板磁吸紧贴与零黑缝防遮挡协议**：竖屏适应模式（远端画面可完整容纳于键盘坞上方时）自动将 Mac 画面底边与键盘坞顶边**零缝隙磁吸紧贴**（对标 UU 远程体验，绝不把画面顶到最上方留出黑洞）；横屏或放大态在无黑缝合法区间内保持光标垂直 `40%–55%` 黄金带；收起键盘后平滑归位。

#### Tab 2：`电脑键盘`（2 页滑动暗黑 Mac 虚拟键盘 · `VibeIosVirtualMacKeyboard`）
切换到 `电脑键盘` 时立即失焦隐藏系统软键盘，展示高度固定（竖屏约 `272 pt` + `padding.bottom`，横屏约 `186 pt`）的暗黑高质感虚拟 Mac 键盘：

1. **顶部常驻修饰键与组合键栏（高 `42 pt`，跨 Page 1 / Page 2 固定可见）**：
   - 左侧勾选开关：**`[ ] 组合键模式`**（`Combo Lock`）
     - **关闭（默认 · 单次轻锁模式）**：点一下 `⌘`（变蓝高亮），再点 `C` → 发送 `⌘C` 并自动释放 `⌘`！单手点 2 下即可完成 `⌘C`/`⌘V`/`⌘S`/`⌘Z`/`⌘L`/`⌘K`，极其顺手；
     - **开启（连续组合模式）**：可同时勾选多个修饰键（如 `⌘` + `Option` + `Shift`），连续按多个键不自动释放，直到取消勾选或再次点击对应修饰键；
     - **防卡键安全兜底**：收起键盘（`×`）、切换至 `输入法`、打开 `操作` Sheet、App 退后台或断连时，强制清零全部本地修饰键状态并保证不向 Mac 留下任何悬空 `down` 键。
   - 右侧 4 枚 macOS 原生修饰键：**`Control`** | **`Shift`** | **`Option`** | **`⌘`**（视觉清晰、支持同时点亮多个）。

2. **Page 1 · 主键区 + 编程全符号（5 行，支持左右滑动切页）**：
   - **Row 1（编程双标符号行 · 10 键）**：`- _` | `= +` | `[ {` | `] }` | `\ |` | `; :` | `' "` | `, <` | `. >` | `/ ?`
     *(当 `Shift` 未亮时发送主字符；当仅 `Shift` 亮起时自动发送上标符号 `{` `_` `+` `|` `:` `"` `<` `>` `?`，且上标文字动态高亮提示！当 `Control`/`Option`/`⌘` 亮起时发基础键位 + 完整修饰位)*
   - **Row 2（数字行 · 10 键）**：`1` `2` `3` `4` `5` `6` `7` `8` `9` `0`（同样支持 `Shift` 切换 `! @ # $ % ^ & * ( )`）
   - **Row 3（QWERTY · 10 键）**：`Q` `W` `E` `R` `T` `Y` `U` `I` `O` `P`
   - **Row 4（ASDF + 退格 · 10 键）**：`A` `S` `D` `F` `G` `H` `J` `K` `L` **`⌫`**（`⌫` 支持长按 `380ms` 后每 `65ms` 连续退格！）
   - **Row 5（ZXCV + 空格/回车）**：`Z` `X` `C` `V` `B` `N` `M` **`Space`**（1.5× 宽） **`Enter`**（1.5× 宽，蓝色微强调）

3. **Page 2 · 功能键、方向键与 macOS / Vibe Coding 专属键（5 行 × 6 列均匀网格）**：
   > 严格遵守 VibeRemote Apple-only 铁律，**砍掉 Windows 死键（`PrtScr`/`ScrLK`/`Pause`/`Ins`）**，替换为高频 macOS / IDE 实操键，同时 100% 保留 UU 同款 5×6 肌肉记忆节奏与完整 `F1–F12` + 倒 T 方向键！
   - **Row 1**：`Esc` | `Tab` | `` ~ ` `` | **`⌘L`** *(AI Chat)* | **`⌘K`** *(Inline AI)* | **`⌘S`** *(保存)*
   - **Row 2**：`F1` | `F2` | `F3` | **`⌘Tab`** *(切应用)* | `Home` | `PgUp`
   - **Row 3**：`F4` | `F5` | `F6` | `Del` *(前向删)* | `End` | `PgDn`
   - **Row 4**：`F7` | `F8` | `F9` | `Caps` | **`▲`** | **`⌘Space`** *(聚焦搜索)*
   - **Row 5**：`F10` | `F11` | `F12` | **`◀`** | **`▼`** | **`▶`**
   *(方向键 `▲ ◀ ▼ ▶` 与 `Del` 均支持长按连发；`Caps` 显示点亮指示点)*

4. **底部页码指示条（高 `20 pt` + `padding.bottom`）**：居中 2 枚圆角胶囊点（激活态白色 `18×4pt`，未激活 `#4B5263` `12×4pt`），支持左右滑页或点击切换。

---

### 3.3 统一「操作」Bottom Sheet（`VibeIosActionSheet` · 对应 Figma `P09`）

点击底栏 **`操作`** 展开暗色半屏面板（竖屏高度占屏幕约 `56%`，圆角 `top: 18pt`，背景 `#1C1E24`，**底栏 4 键固定在 Sheet 正下方不遮挡**，上半屏通过 **§3.5 底部面板磁吸紧贴协议**将 Mac 实时画面自动上浮紧贴于操作面板顶边上方且随二级子页高度动态跟手贴合，点上半屏空白/画布或再点「操作」收起；横屏与 iPad 为右侧 `360pt` 面板，不触发底部垂直避让）。

#### 主视图结构（单次轻滑即可触达全部常用功能，绝不堆叠杂乱按钮）
1. **顶部轻量状态条（条件展示 · 高 `32 pt`）**：
   - 隐私屏关闭时：琥珀盾牌 `隐私防窥未开启 · 点击前往保护工位`（点击直达 `安全` 子页）；
   - 隐私屏开启时：翡翠绿盾牌 `工位防窥黑屏保护中`；
   - 外接键鼠直通时附微标 `外接键鼠直通中`。
2. **高频方圆快捷瓷砖横滑行（高 `76 pt`，每卡 `74 × 72 pt`，圆角 `14pt`，间距 `10pt`）**：
   - **`退出远控`**（`#2C2F38`，图标白/微红，活跃连接态弹 1 次暗房确认后直接干净断开返回星港；重连态 0 弹窗直接退出，严禁二次弹窗，详见 [remote-session-exit-and-reconnect-ux-spec.md](../remote-session-exit-and-reconnect-ux-spec.md)）
   - **`旋转屏幕`**（一键在竖屏/横屏锁定间切换，小字提示当前 `竖/横/自动`）
   - **`声音`**（切换远程音频传输，开启态亮蓝色 `#4F7CFF`）
   - **`仅观看`**（切换 View-Only 防误触锁，开启态亮蓝色 `#4F7CFF`）
   - **`小窗`**（一键进入 iOS 系统级画中画 PiP，复用 `IOS-8`，运行中亮蓝色）
   - **`快捷栏`**（一键钉选/取消钉选主视口快捷按钮条）
   - **`显示桌面`**（一键向 Mac 发送 `⌘ + F3` 显示桌面并自动收起「操作」面板，`IOS-19` 从底栏迁移收纳至此）
   - **`虚拟屏`**（当被控 Mac 支持 `CGVirtualDisplay` 时展示，一键跳转虚拟屏管理）
3. **「操作」直出区（无需进二级页，开面板即调）**：
   - 小标题：`操作`（`12pt` `#9CA3B2`）
   - **触控模式分段控件**（高 `46 pt`，圆角 `10pt`，背景 `#282B33`，选中项 `#4F7CFF`）：
     - **`屏幕触控`**（直接触屏） | **`鼠标指针`**（相对光标，iPhone 默认）
   - **联动细项卡**（选中 `鼠标指针` 时显示，位于分段控件正下方同组圆角卡内）：
     - `显示鼠标按键`（开关，默认开启；控制悬浮左右中键与滚轮条）
     - `指针灵敏度`（紧凑滑块 `0.5× – 2.0×`，默认 `1.0×`）
   - *(明确裁剪：不引入 UU 的游戏「启用按键映射」，保持 Vibe Coding 纯粹！)*
4. **6 大分类二级列表（iOS Grouped Dark Card `#282B33`，圆角 `14pt`，每行 `52 pt`，右置当前状态摘要 + `>` 箭头）**：

| 分组 | 图标与色标 | 右侧状态摘要示例 | 二级子页内容（Sheet 内平滑推进，左上角 `< 返回`） |
| :--- | :--- | :--- | :--- |
| **`画质`** | `hd_outlined` 白 | `均衡流畅 · 60fps` | 三档预设（代码清晰 4:4:4 / 均衡流畅 / 极速省流）、自定义码率滑块（`1–100 Mbps` + 本次与每小时预估流量）、帧率（`30/60/120 fps`）、Retina 采集（`1×/自动/原生`）、原生 Metal Display P3 开关 + 缩放滤镜（`Bicubic/Bilinear`）+ 轻度 CAS 滑块（`0–50%`） |
| **`屏幕`** | `monitor_outlined` 白 | `屏 1 · 原生 2560×1440` | ① **主机分辨率只读卡片**：明确展示「遵循电脑原生分辨率 · 不修改电脑显示」与当前尺寸；② **多屏切换列表**（屏 1 主 / 屏 2 / …）；③ **Mac 虚拟扩展屏管理**（创建/移除 `CGVirtualDisplay`）；④ **本地视图缩放**：`适应屏幕` / `1:1 原始` / `重置缩放`；⑤ *折叠高级项（默认收起）*：手动临时切分辨率（仅用户主动点开手选才发协议，永不自动触发） |
| **`外设`** | `usb_outlined` 白 | `剪贴板已开` / `已连妙控键盘` | ① 双向剪贴板同步总开关 + 切回自动同步开关 + 「粘贴手机剪贴板到 Mac」（同步并发送 `⌘V`）/「仅同步到 Mac 剪贴板」+ iOS 16+ 系统设置免弹窗引导（详见 [clipboard-sync-spec.md](./clipboard-sync-spec.md)）；② 外接蓝牙键鼠 / iPad Magic Keyboard 实时连接状态与自动避让说明；③ 双指/滚轮条方向（自然滚动 / 传统滚动） |
| **`安全`** | `gpp_maybe_outlined` 琥珀（关）/ 翡翠（开） | `隐私屏关` / `保护中` | ① 隐私防窥黑屏（联动被控 Mac 静音）；② 断开后自动锁屏开关；③ 立即锁定电脑屏幕按钮 |
| **`工具`** | `deployed_code_outlined` 白 | `端口 / 文件 / 终端` | ① **端口转发 & 应用内 Safari 测 H5**（呼出 `VibeIosPortForwardSheet`）；② **双向文件传输**（跳转 `FileManagerPage`）；③ **辅助终端（SSH/PTY）**（推入 `TerminalPage`）；④ **快捷按钮管理（`⌘C`/`⌘V`/`⇧↵`/`---` 自定义）**与**语音长 Prompt 粘贴抽屉**（按需打开，不占日常主屏幕） |
| **`更多`** | `grid_view_outlined` 白 | `P2P 18ms` / `Relay` | ① **链路与打洞诊断**（呼出 `VibeIosDiagnosticsSheet`）；② **切后台自动画中画（PiP）**开关；③ **左上角网络信号徽章**显示开关；④ **触控与浮键手势速查** |

---

### 3.4 可配置快捷按钮体系（`VibeIosQuickShortcutStrip` & `VibeIosShortcutEditorSheet` · 对应 Figma `P13`）

> **痛点直击**：解决 UU 远程无法自定义一键组合键（每次复制粘贴要右键点 Copy/Paste、写 AI 对话换行 `⇧↵` 要切电脑键盘按 5 下、写 Markdown 敲 `---` / ```` ``` ```` 要反复连击）的最高频痛点，同时 100% 守住暗房主视口清爽无冗余。

#### A. 统一动作模型（`VibeIosQuickAction` · 向后 100% 兼容 `vibe-ios-custom-combos-json`）
| 字段 | 类型 | 规格与约束 |
| :--- | :--- | :--- |
| `id` | `String` | 唯一 ID（内置预设同样支持编辑、重排、隐藏/删除，并提供「恢复默认」） |
| `label` | `String` (`1–12` 字) | 按钮主文案（如 `复制`、`粘贴`、`换行`、`---`、```` ``` ````） |
| `subLabel` | `String?` | 极简键位副标（自动推导，如 `⌘C`、`⌘V`、`⇧↵`、`3× -`、`↵`），视觉上一目了然 |
| `kind` | `'combo' \| 'snippet'` | **模式 1 `combo`（组合键 / 单键连按）**：支持 `0–3` 枚修饰键（`⌃`/`⌥`/`⇧`/`⌘`，解除旧版必须 ≥2 键限制）+ 主键（含 `↵`/`⌫`/`⇥`/`Esc`/`Space`/`-`/`` ` ``/`A–Z`/`0–9`/`F1–F12`/方向键）+ **`repeatCount`（`1..10`，默认 `1`）**，连续按键间隔 `20ms` 保障 Mac IDE/Markdown 稳定接收。<br>**模式 2 `snippet`（文本 / 符号短语）**：任意 `1–64` 字符文本或符号串（如 `---`、```` ``` ````、`- [ ] `、`->`、`/claim-task `）+ **可选后缀键 `suffix`（`'none' \| 'enter' \| 'shift_enter'`）** |
| `enabled` | `bool` | 是否显示在快捷按钮条中（上限 24 个，支持拖拽重排） |

#### B. 开箱即用默认按钮（8 枚，直击高频刚需）与「常用模板库」
- **默认启用 8 枚**：
  1. `复制`（`⌘C`）｜ 2. `粘贴`（`⌘V`）｜ 3. `换行`（`⇧↵`）｜ 4. `---`（`3× -`，连按 3 次 `-`）｜ 5. ```` ``` ````（短语 ```` ``` ```` + 后缀 `⇧↵`）｜ 6. `撤销`（`⌘Z`）｜ 7. `全选`（`⌘A`）｜ 8. `保存`（`⌘S`）
- **模板库一键添加**：`⌘L AI对话`、`⌘K 行内AI`、`⌘⇥ 切应用`、`⌃C 终端中断`、`3× ⌫ 连删`、`- [ ] 待办`、`Esc`、`Tab`（点击即加入，零门槛）。

#### C. 双入口零摩擦触发（兼顾「不切输入法」与「主视口零干扰」）
1. **入口 1 · 键盘坞内置 `38 pt` 快捷按钮条（默认开启）**：
   - 紧贴键盘坞 `输入法 | 电脑键盘 | ×` 头栏正下方（背景 `#14171F`，底边 `0.5pt` `#262B36`），横向滑动展示快捷胶囊，右侧固定 **`✎`（管理/新建）** 与 **`📌`（钉选到主视口）** 两枚微按钮；
   - **不抢焦点护栏**：快捷按钮均包裹 `Focus(canRequestFocus: false)`，在**搜狗/苹果拼音输入法开启期间直接点击 `换行 ⇧↵` / `粘贴 ⌘V` / `---` 绝不收起系统键盘**，彻底告别反复切 Tab！
   - 键盘坞收起防遮挡高度同步纳入此 `44 pt` 交互行高度（实测渲染上缘优先，公式 `viewInsets.bottom + 44 + 44` 兜底，遵循 §3.5）。
2. **入口 2 · 主视口「钉选快捷条」（按需一键显隐，默认关闭）**：
   - 首次进入远控保持 100% UU 同款极净纯黑画布；
   - 需要用鼠标指针选区后直接 `复制 ⌘C` / `粘贴 ⌘V`（无需唤起键盘）时，点一下快捷条右侧 **`📌`**（或在「操作」快捷瓷砖点 **`快捷栏`**），即可在底部 4 槽位栏正上方停靠一条 **`40 pt` 暗房半透明快捷条**（此时悬浮左右鼠标圆钮自动平滑上移 `42 pt`，零重叠）；再点 `📌` 瞬间收起归零。

#### D. 2 秒配置 UI（「快捷按钮管理」+「新建/编辑」暗房 Sheet）
- **管理列表 Sheet**：顶部 `+ 新建` 与 `恢复默认`；中间支持拖拽排序（`ReorderableListView`）、每行直观展示胶囊样式与动作摘要（如 `Shift + Enter` / `连按 3 次 -` / `输入 "```" 后 ⇧↵`）、支持开关/编辑/左滑删除；底部为「常用模板一键添加」横向区。
- **新建 / 编辑 Sheet**：顶部实时渲染最终按钮预览胶囊；名称输入框（留空自动命名）；分段切 **`组合键 / 连按`**（修饰键多选 + 高频主键速选 + `1–10 次` 连按步进器）或 **`文本 / 符号短语`**（文本输入 + 后缀 `无 | 回车 ↵ | 换行 ⇧↵`）；底部提供 **`测试发送`** 与 **`保存按钮`**（`#4F7CFF`）。

---

### 3.5 底部面板磁吸紧贴与零黑缝防遮挡协议（Bottom-Panel Flush Docking · 对标 UU 远程）

> **设计目标**：在 iPhone / iPad 远控会话中，无论弹出系统输入法、电脑键盘、开关快捷按钮条，还是在竖屏展开「操作」Bottom Sheet，远端 Mac 画面始终与底部面板顶边**无缝紧贴**，彻底消除电脑屏幕与键盘/面板之间大片黑空的割裂感。

#### 1. 适用面板范围（方案 A · 统一覆盖）
- **统一键盘坞（`VibeIosKeyboardDock`）**：含 Tab 1 `输入法`（系统 IME + 搜狗/第三方键盘动态高度变化）、Tab 2 `电脑键盘`（`VibeIosVirtualMacKeyboard`）及可选内嵌快捷按钮条；
- **竖屏「操作」Bottom Sheet（`VibeIosActionSheet`）**：仅在竖屏底抽屉布局（`!useSideDrawerLayout`）生效，含主视图与 6 大子页切换导致的动态高度变化；横屏与 iPad 右侧抽屉（`useSideDrawerLayout == true`）不占用底部高度，垂直位移为 `0`。

#### 2. 两态统一几何模型（`computeVibeIosSoftKeyboardCanvasShift`）
设视口高为 $V$，顶部安全避让为 $T = \text{clamp}(\text{topBarHeight}, 0, 0.4V)$（暗房 V2 为 `0`），底部面板上缘在视口坐标系中的位置为 $B = \max(T + 40,\; V - O)$，上方可见区高 $H_{\text{vis}} = B - T$，远端画面渲染高度 $H_{\text{img}} = \text{displayHeight} \times \text{canvas.scale}$，面板开启前的基线垂直偏移为 $Y_{\text{base}}$：

1. **态 A · 整屏可容纳态（$H_{\text{img}} \le H_{\text{vis}}$，竖屏适应模式常态）**：
   - 磁吸紧贴位置：$Y_{\text{dock}} = B - H_{\text{img}}$（画面底边 $Y + H_{\text{img}} \equiv B$，与面板顶边 **0px 缝隙**；顶边 $Y \ge T$，整屏无裁切且自然避让左上角信号徽章）。
   - 目标垂直位置：
     - 传入基线 $Y_{\text{base}}$ 时：$Y_{\text{target}} = \max\!\big(T,\; \min(Y_{\text{base}},\; Y_{\text{dock}})\big)$（键盘初帧尚未接触画面或仅露出矮工具条时不向下跳动；一旦接触即像物理托盘一样无缝托起，且面板变矮时双向跟手贴回 $Y_{\text{dock}}$，绝不悬空留黑）。
     - 未传基线时：$Y_{\text{target}} = Y_{\text{dock}}$。
2. **态 B · 溢出态（$H_{\text{img}} > H_{\text{vis}}$，横屏 / 手动捏合放大 / 小屏极高面板）**：
   - 合法无黑缝区间：$[Y_{\min},\; Y_{\max}] = [B - H_{\text{img}},\; T]$（确保画面顶边 $\le T$ 且底边 $\ge B$，绝不在画面与键盘之间拉出黑空）。
   - 在 $[Y_{\min},\; Y_{\max}]$ 内执行光标垂直黄金带（`40%–55%`，目标 `47.5%`）居中平移；即使光标已处于黄金带内，也强制将 `currentCanvasY` 钳回 $[Y_{\min},\; Y_{\max}]$ 以防止面板高度缩小后留下黑缝。

#### 3. 实测上缘真值、零帧滞后与生命周期闭环
- **实测布局优先 + 公式兜底**：在 `postFrameCallback` 内优先通过面板容器 `GlobalKey` 的 `RenderBox.localToGlobal(Offset.zero).dy - viewportOrigin.dy` 实测精确 $B$（并配合 `SizeChangedLayoutNotifier` 监听面板/子页尺寸变化）；首帧尚未布局时回退 `computeVibeIosKeyboardDockOcclusionHeight(...)`。
- **消除动画丢帧与原生 Metal 1 帧滞后**：同步调度记录最新待应用遮挡值（不因已排程而丢弃同帧新值）；`canvas.panY(...)` 完成后在同一次 post-frame 回调内立即调用 `_syncIosMetalCanvasNow()`，使原生 `CAMetalLayer` 与 Flutter 面板同帧贴齐。
- **缩放 / 复位 / 旋屏状态闭环**：
  - 面板开启期间用户双指双击复位（`onResetZoom`）后，刷新基线并立即重新磁吸紧贴；
  - 面板开启期间若用户手动捏合缩放改变了 `canvas.scale`，关闭面板时不盲目恢复缩放前的旧 `_preKeyboardCanvasY`，而是收口至当前缩放合法视口范围；
  - 横竖屏切换完成 `updateViewStyle()` 后清空旧基线并按新方向重新同步。

---

### 3.6 触控手势物理手感与视口缩放协议（Touch Gesture Physics & Viewport Snap · `IOS-17`）

> **设计目标**：根治手机端远控实测暴露的 3 项核心手感缺陷——① 画布可被缩到比手机屏幕还窄且无回弹吸附；② 无法通过单指长按后滑动实现选字与拖动窗口；③ 双指滚动划距与远端滚距比例严重失调且易与缩放/拖画布冲突——以**纯 Flutter 零 Rust 侵入**方式交付接近苹果原生物理质感与 UU 远程零歧义肌肉记忆的移动端触控体验。

#### 锁定决策台账（`IOS-17` Decision Ledger）

| 编号 | 决策项 | 锁定方案 | 理由与约束 |
| :--- | :--- | :--- | :--- |
| **G1** | **双指手势意图解耦** | **UU 纯净零歧义模型**：双指直接捏/拖专职控制本地视口（缩放 + 放大后自由拖画布）；双指轻点 = 右键（双击 = 重置缩放）；**双指长按停顿 `~260ms` + 触觉震动**锁定进入远端全向滚动（上下 + 左右） | 彻底消除「滚页面 vs 拖画布 vs 捏缩放」三方几何冲突；长按震动锁定后即便两指间距自然张合也绝不误触发缩放；单手高频竖滚可随时使用右侧悬浮滚轮条免等待 |
| **G2** | **单指长按语义** | **双模式统一为左键按住拖拽**：无论「鼠标指针（`trackpad`）」还是「屏幕触控（`direct`）」模式，单指长按 `~380ms` + 触觉震动均触发按住鼠标左键进入拖拽态（选文字 / 拖窗口）；右键统一为双指轻点 | 消除双模式心智分裂，与 Mac 触控板右键肌肉记忆 100% 一致；`trackpad` 仍保留双击不放与悬浮左键拖拽，`direct` 仍保留直接滑动拖拽 |
| **G3** | **缩放下限与物理吸附** | 稳态缩放下限锁定为适应比例 $s_{\text{fit}} = \min(W_v/W_d,\; H_v/H_d)$；捏合中允许非线性阻尼过冲下探至 `0.72 × s_fit`，松手触发一次 `HapticFeedback.mediumImpact()` 并以 `~240ms` 弹性缓动吸附回 $s_{\text{fit}}$；放大态超界平移松手亦平滑回弹至合法四边边界 | 竖屏确保画面最小不窄于手机屏幕，横屏确保完整适配可视区；既提供苹果 `UIScrollView` 式物理拉扯感，又杜绝缩成邮票或把画面拖出视口丢失 |
| **G4** | **纯 Flutter 零跨层侵入** | 0 Rust 改动、0 FRB 导出、0 `libs/hbb_common` 改动；完整复用既有 macOS 被控端双轴像素级 `trackpad`（含 6 阶段 `scroll_phase` / `momentum_phase`）与 `"inverted"` 协议字段 | 无需重编 iOS Rust 静态库，不触及服务端及 Rust 编码/传输/输入热路径 |

#### 1. 视口缩放底线、阻尼过冲与松手震动吸附
- **适应比例与缩放区间**：
  - 设视口可用尺寸为 $(W_v, H_v)$，远程桌面逻辑尺寸为 $(W_d, H_d)$，适应比例 $s_{\text{fit}} = \min(W_v / W_d,\; H_v / H_d)$，放大上限 $s_{\max} = \max(1.5,\; \max(W_v / W_d,\; H_v / H_d))$。
  - **稳态合法缩放区间**：$[s_{\text{fit}},\; s_{\max}]$（`resolveVibeMobileScaleBounds` 暴露 `minScale = s_fit`、`minOvershootScale = 0.72 * s_fit`、`maxScale = s_max`，对非法/零尺寸保持既有安全兜底）。
- **捏合中阻尼过冲（`computeVibeIosRubberBandPinchScale`）**：
  - 当缩放比例位于 $[s_{\text{fit}},\; s_{\max}]$ 时执行 `1:1` 精准双指锚点缩放；
  - 当向内捏合使目标比例落入 $[s_{\text{overshoot}},\; s_{\text{fit}})$ 时，施加随接近下限而递减的渐进阻尼系数（绝不低于 $s_{\text{overshoot}} = 0.72 \times s_{\text{fit}}$）；反向张开时平滑无跳变恢复至 $s_{\text{fit}}$ 以上。
- **松手回弹、触觉反馈与四边边界夹紧（`onPinchEnd` + `computeVibeIosViewportSnapTarget`）**：
  - 双指视口手势在**任一手指抬起或双指全部抬起**时立即触发 `onPinchEnd()`（不再等待剩余单指抬起，且残余单指切入消费态防跳光标）：
    1. **缩小越界（`scale < s_fit - 1e-4`）**：立即触发一次 `HapticFeedback.mediumImpact()`（"碰"的一下），并启动约 `240ms` 阻尼缓动动画（`Curves.easeOutCubic`）将画布平滑弹性吸附至 `targetScale = s_fit` 及目标位置 `(targetX, targetY)`；
    2. **平移边界夹紧（任意稳态 `scale >= s_fit`）**：
       - 水平轴：若 $W_{\text{img}} \le W_v$ 则居中 $X_{\text{target}} = (W_v - W_{\text{img}}) / 2$；否则钳入 $[W_v - W_{\text{img}},\; 0]$；
       - 垂直轴：若底部面板处于展开态（§3.5 活跃），直接联动 `computeVibeIosSoftKeyboardCanvasShift` 对齐磁吸紧贴 / 无黑缝区间；否则若 $H_{\text{img}} \le H_v$ 则居中 $Y_{\text{target}} = (H_v - H_{\text{img}}) / 2$，否则钳入 $[H_v - H_{\text{img}},\; 0]$；
       - 若实际偏移超 `0.5pt` 则平滑动画归位（纯平移归位不重复震动）。
    3. **Metal 零帧滞后与可打断性**：回弹动画每帧更新 `CanvasModel.update(x, y, scale)` 并同帧调用 `_syncIosMetalCanvasNow()`；动画期间若用户再次触碰屏幕（`onPointerDown`）或发生旋屏 / 切屏 / `dispose`，立即中止动画把控制权无延迟归还手指。

#### 2. 双模式统一单指长按震动左键拖拽（选文字 / 拖窗口）
- **触发条件**：单指按下后在 `kLongPressDragMs = 380ms` 内保持累计位移 `<= kTapMaxMovementPt (10.0pt)` 且 `!isViewOnly`。
- **触发与拖动行为**：
  - 定时器命中时立即触发 `onLongPressDragHaptic`（绑定 `HapticFeedback.mediumImpact()`）：
    - **`trackpad`（鼠标指针模式）**：状态切入 `_TouchPhase.longPressDrag`（纳入 `isDragActive == true`），调用 `onLeftDragStart()` 发送 `mousedown(left)`；随后单指滑动持续通过 `onRelativeCursorMove` 驱动远端光标移动，低速段（`<= 120 pt/s`）保持 `0.85×–1.0×` 精准倍率便于按字框选；
    - **`direct`（屏幕触控模式）**：状态切入 `_TouchPhase.directDrag`（纳入 `isDragActive == true`），调用 `onDirectDragStart(active.local)` 经 `VibeIosDirectDragGuard` 串行发送 `move -> mousedown(left)`，随后单指滑动持续调用 `onDirectDragUpdate(localPosition)` 精准拖选或拖窗。
- **零卡键安全兜底**：
  - 长按震动后若原地直接松手，正常触发 `onLeftDragEnd` / `onDirectDragEnd` 发送 `mouseup(left)`（自然退化为一次干净左键点击）；
  - 手指抬起、`pointerCancel`、第二指落下、切换模式、切入 `viewOnly`、外接物理鼠键接管或 `dispose` 全路径 **100% 取消定时器并成对释放左键**，绝不向远端 Mac 留下悬空按下态；
  - 既有「双击不放（`tapAndDrag`）」、「按住悬浮左键 + 另一指划屏」与 `direct` 模式直接滑动拖拽全部兼容保留；右键统一由双指轻点（与悬浮右键按钮）触发，彻底移除旧 `direct` 长按弹右键的冲突分支。

#### 3. 双指长按震动锁定全向滚动 & 类 Mac 畅滚引擎
- **双指状态机（选项 A · 纯净解耦）**：
  - 2 指落屏进入 `_TouchPhase.twoFingerPending`（记录起始质心、起始间距与时间戳），在 `!isViewOnly` 时启动 `kTwoFingerLongPressScrollMs = 260ms` 定时器：
    1. **直接捏/拖 → 本地视口控制（`_TouchPhase.twoFingerViewport`）**：在 `260ms` 到期前，只要质心位移 `>= 10pt`、间距变化 `>= 14pt` 或间距比例变化 `>= 10%`，立即取消长按定时器与延迟右键定时器，切入 `_TouchPhase.twoFingerViewport`，持续派发 `onPinchZoom(scaleRatio, centroid, centroidDelta)` 实现流畅缩放 + 放大态自由拖画布，任一指离屏即触发 `onPinchEnd()`；
    2. **轻点 → 右键 / 双击 → 重置**：在 `280ms` 内基本静止并双指抬起，维持既有「双指轻点 = 右键」「双指双击 = 重置缩放」（放大态延迟防误弹右键护栏完整保留）；
    3. **长按停顿 `260ms` → 震动锁定远端滚动（`_TouchPhase.twoFingerScroll`）**：到期时两指仍在屏上且质心位移 `<= 12pt`、间距变化 `<= 14pt`，立即取消延迟右键定时器、触发 `HapticFeedback.mediumImpact()`、切入 `_TouchPhase.twoFingerScroll`、调用 `onTwoFingerScrollStart()` 并将基准质心重置为当前位置；此后双指任意上下、左右或斜向滑动均 100% 走 `onTwoFingerScrollUpdate(delta, timestampUs)`，**期间即使两指间距自然变化也绝不跳回缩放**；任一指抬起或取消时立即触发 `onTwoFingerScrollEnd()` 进入惯性滑行并将残余单指切入消费态。
- **全向畅滚增益、智能主轴防抖与抗尾帧掉速惯性**：
  - **视口感知补偿**：`viewportBoost = clamp(0.65 / sqrt(max(canvasScale, 0.08)), 1.25, 2.4)`，消除小屏缩小视口下 1:1 透传导致的视觉滚距缩水；
  - **类 Mac 速度加速曲线（`computeVibeIosScrollDelta`）**：
    - 慢速精调（`<= 100 pt/s`）：`1.25× → 1.8×`（逐行精读不飘）；
    - 中速浏览（`100 – 550 pt/s`）：平滑 Hermite 升至 `4.2×`（一划稳过半屏至一屏）；
    - 快速甩动（`> 550 pt/s`）：平滑渐进至上限 `6.0×`，单帧步长上限钳位 `±240px` 防异常时间戳毛刺；
  - **上下左右双轴 + 智能主轴防抖**：初始累积 `12pt` 判定方向，与水平或垂直轴夹角 `< 20°` 时温和锁定主轴防上下翻代码时左右乱晃；若正交位移持续超过 `24pt` 或初始即为斜滑，平滑解锁自由 2D 全向滚动；
  - **抗尾帧掉速惯性**：在近 `70ms` 时间窗口内缓存有效速度样本，过滤松手前最后一两帧因一指早离屏造成的骤降零速样本，抬手后以 `tau = 0.36s` 指数衰减发送 `momentum_begin` → `momentum_continue` → `momentum_end`，任意新触摸落屏立即中止惯性；
  - **方向元数据与滚轮条协同**：发送 `trackpad` JSON 显式携带 `"inverted": "${_naturalScroll ? 'true' : 'false'}"` 令被控 Mac AppKit 方向元数据 100% 准确；右侧悬浮滚轮条复用增益曲线保持顺滑一致；同步更新「操作 → 更多 → 触控与浮键手势速查」双语 `VibeL10n` 文案。

#### 4. 明确边界（Explicit Non-Goals）
- 不改动 Rust 核心、FRB 导出、`libs/hbb_common` 或服务端协议；
- 不新增用户可见的手势灵敏度/时长配置滑块或设置项噪音（出厂参数直接调至最佳默认值）；
- 不修改旧版上游 `remote_page.dart` / `view_camera_page.dart` 行为，不引入 Android / Windows / Linux 触控适配，不在远控视频画布之上添加 `BackdropFilter`。

---

### 3.7 移动端高精度大指针与放大态边缘推屏协议（HiDPI Enlarged Cursor & Zoomed Edge-Push Viewport · `IOS-18`）

> **设计目标**：从源码根因彻底根治 iPhone/iPad 远控实测暴露的两大核心指针交互缺陷——① 鼠标指针在手机端过小几乎看不见（且上游 `CursorPaint` 放大存在热点偏移与整数像素截断抖动）；② 双指放大后，相对鼠标移至屏幕中线即被锁死在屏幕中央、背后桌面反向滑移（「手指左移、屏幕右移」）的糟糕体验——以**纯 Flutter 零 Rust 侵入**方式交付清晰锐利、热点零漂移、对标 UU 远程的移动端大指针与边缘推屏体验。

#### 根因诊断（First-Principles Diagnosis）
1. **光标过小 + 热点偏移 + 步进抖动**：
   - 上游 `flutter/lib/mobile/pages/remote_page.dart::CursorPaint` 将整个光标位图外框硬编码下限为 `minSize = 12.0 pt`；而 macOS 标准箭头实际可见字形仅占 `32×32 pt` 逻辑外框的约一半（透明留白与阴影占其余面积），在 iPhone `393pt` 竖屏下箭头实际仅 **`~5 × 8 pt`**（不到 `1.5 mm`），暗色 IDE 下极难辨认；
   - 上游坐标公式 `((m.x - hotx) * (s / s2) + c.x / s2) * pixelScale` 展开后热点真实落点为 `m.x * s + c.x + hotx * (s2 - s)`，只要放大（`s2 > s`）即引入 **`+hotx * (s2 - s)` 热点偏移 Bug**（I-Beam / 手型 / 缩放光标点击明显偏离目视落点）；
   - 上游 `ImagePainter.paint` 使用 `Offset(x.toInt().toDouble(), y.toInt().toDouble())` 在源像素坐标系做整数截断且仅 `FilterQuality.medium`，低速移动时抖动发糊。
2. **中线锁死 + 反向滑屏 + 边界卡顿 + Metal 滞后**：
   - 上游 `CursorModel.updatePan` 将平移触发阈值硬编码在视口正中线 `cx = r.center.dx`、`cy = r.center.dy`；放大后光标一跨中线便被 `canvasModel.panX(-dx * scale)` 钉死在屏幕中心，背后桌面反向滑移，用户甚至无法把光标点向当前可视屏幕的右半/下半区域；
   - 接近桌面真实边界时直接 `dx = min(dx, maxCanvasCanMove)` 截断丢弃残余光标位移，产生边界顿挫；
   - `getVisibleRect()` 未扣除底部 4 槽位操作栏 / 钉选快捷条 / 键盘坞 / 操作 Sheet 遮挡，导致光标钻入底栏下方且 Mac Dock 难以推入可视区；
   - `updatePan` 触发 `panX/panY` 后未同帧同步原生 `CAMetalLayer`，导致 Metal 画面较 Flutter 光标滞后 1 帧；
   - 双指平移视口把光标甩至屏外后，单指滑动不会将光标召回可视区，用户只能盲划找鼠标。

#### 锁定决策台账（`IOS-18` Decision Ledger）

| 编号 | 决策项 | 锁定方案 | 理由与约束 |
| :--- | :--- | :--- | :--- |
| **C1** | **移动端指针放大策略** | **独立高精度 `VibeIosCursorPaint` + 默认放大 + 3 档轻量可调**：iPhone 默认 **`标准 28pt`** 外框（约旧版 `2.33×`），iPad 默认 `24pt`，外接物理鼠标/妙控板直通时自动收敛至桌面比例（`18pt`）；在「操作 → 鼠标指针」卡片内提供 **`指针大小`** 3 档分段（`小` \| `标准` \| `大`），持久 key `vibe-ios-cursor-size` | 开箱即达 UU 远程一眼可见的清晰度，同时兼顾 6.1" / 6.9" iPhone 与 iPad 不同视距偏好；零误差热点公式彻底根治放大点偏 |
| **C2** | **放大态边缘移屏模型** | **手指耦合边缘推屏（Edge-Push）+ 拖拽抵边自动滚屏（Drag Edge-Crawl）+ 屏外光标智能召回** | 视口内部 `80%+` 自由区背景 100% 静止、光标精准随指；推抵四边触发带时手指与画面 1:1 实时耦合（手停画停、无意外滑跑），触达真实桌面边缘无缝把光标送抵角部菜单栏/Dock；仅在长按拖拽选字/拖窗抵边时启用渐进自动滚屏，解决单指划到玻璃边无法松手痛点 |
| **C3** | **纯 Flutter 零跨层侵入** | 0 Rust 改动、0 FRB 导出、0 `libs/hbb_common` 改动、0 上游 `remote_page.dart` / `CursorModel.updatePan` 遗留路径破坏；完整复用 macOS 端既有的 `MacGetCurrentCursorRgba2x` 2× Retina 光标数据 | 无需重编 iOS Rust 静态库，不触及编码/传输/渲染热路径；独立 iOS 组件与纯函数算法 100% 可单测 |

#### 1. 高精度零漂移大指针渲染（`VibeIosCursorPaint` & `computeVibeIosCursorGeometry`）
- **3 档尺寸映射（`VibeIosCursorSizePreset`）**：
  - 持久化键 `vibe-ios-cursor-size`：`'small'` \| `'medium'`（默认）\| `'large'`（非法/空值安全回退 `'medium'`）。
  - 目标最小视觉外框 `minBoxPt`：
    - **iPhone（`shortestSide < 600`）**：`small = 20.0 pt`、`medium = 28.0 pt`、`large = 36.0 pt`；
    - **iPad（`shortestSide >= 600`）**：`small = 18.0 pt`、`medium = 24.0 pt`、`large = 32.0 pt`；
    - **外接实体键鼠直通（`effectiveMode == peripheralPassthrough`）**：锁定桌面自然下限 `18.0 pt`（外设断开瞬间恢复用户所选触屏档位）。
- **归一化渲染倍率与上限护栏**：
  - 设远端光标逻辑宽高 `W_log = image.width / pixelScale`、`H_log = image.height / pixelScale`（`pixelScale = peerPixelScale > 1.01 ? peerPixelScale : 1.0`），`maxDim = max(W_log, H_log)`；
  - 归一化基准 `normDim = clamp(maxDim, 16.0, 48.0)`（常规 `24–32pt` 箭头 / I-Beam / 手型 / 双向缩放光标统一放大到目标可见尺寸，同时避免超大自定义光标二次畸形膨胀）；
  - `targetMinScale = minBoxPt / normDim`，上限 `maxRenderScale = max(minBoxPt * 1.6, 52.0) / maxDim`，最终渲染倍率 `renderScale = clamp(max(canvasScale, targetMinScale), targetMinScale, maxRenderScale)`。
- **零误差热点锚定（Hard Invariant）**：
  - 热点在视口中的真实屏幕坐标：`anchorX = m.x * canvasScale + canvasX`，`anchorY = m.y * canvasScale + canvasY + adjustY`；
  - 绘制目标矩形：`dstRect = Rect.fromLTWH(anchorX - hotxLogical * renderScale, anchorY - hotyLogical * renderScale, W_log * renderScale, H_log * renderScale)`；
  - 采用 `canvas.drawImageRect(image, srcRect, dstRect, Paint()..filterQuality = FilterQuality.high..isAntiAlias = true)`，在任何缩放倍率与任意光标形状下热点误差恒为 **`0.00 pt`**，亚像素平滑零抖动。
- **UI 入口（「操作」Bottom Sheet 直出区）**：
  - 在 `VibeIosActionSheet` 主面板「操作」直出区 `_buildPointerControlsCard`（紧随 `显示鼠标按键` 与 `指针灵敏度`）新增 1 行紧凑 **`指针大小`** 3 档分段控件（`小` \| `标准` \| `大`），热区高度充分、双语走 `VibeL10n`、切换即刻生效且持久化保存；`VibeIosCursorPaint` 对 `trackpad` 与 `direct` 模式渲染统一生效。

#### 2. 放大态边缘推屏、拖拽自动滚边与屏外光标召回（`computeVibeIosEdgePushPan` & `VibeIosEdgeCrawlController`）
- **统一无遮挡有效视口边界（`V`）**：
  - `V.left = 0`，`V.right = viewportWidth`，`V.top = 0`，`V.bottom = max(40.0, viewportHeight - activeBottomInset)`；
  - `activeBottomInset`：底部面板（键盘坞或竖屏操作 Sheet）开启时取 §3.5 实测/兜底 `bottomOcclusionHeight`；否则在垂直溢出态取底部 4 槽位栏高度 + 钉选快捷条高度（若已钉选，横屏折叠时为 `0`）；
  - 同步联动 §3.6 `computeVibeIosViewportSnapTarget`：当放大导致垂直溢出（`targetH > V.height`）且未开启底部面板时，垂直回弹下限 `minCanvasY` 同步扩展至 `V.bottom - targetH`，保证双指拖画布与单指边缘推屏边界 100% 统一，放大后始终可将 Mac Dock 与终端底行完整推入底栏上方。
- **内部自由区 + 四边对称边缘推屏（`computeVibeIosEdgePushPan`）**：
  - 边缘触发内边距：`marginX = min(28.0, V.width * 0.12)`、`marginY = min(28.0, V.height * 0.12)`；
  - 光标位于内部自由区 `[V.left + marginX, V.right - marginX] × [V.top + marginY, V.bottom - marginY]` 时：**`panDelta == Offset.zero`**，背景画面 100% 静止；
  - X / Y 两轴独立求解（支持丝滑斜向推屏）；以向右（`deltaScreenX > 0`）为例（左/上/下 100% 对称）：
    - 屏外可揭示余量 `remainingRight = canvasLocked ? 0.0 : max(0.0, (canvasX + scaledWidth) - V.right)`；
    - 触发基准 `threshold = max(cursorScreenX, V.right - marginX)`（确保光标本就靠近边沿时 1:1 跟手、绝不回跳）；
    - 推屏量 `panMag = min(max(0.0, (cursorScreenX + deltaScreenX) - threshold), remainingRight)`，`panX = -panMag`；
    - 光标新屏幕坐标 `nextCursorScreenX = (cursorScreenX + deltaScreenX) - panMag`，并钳位于更新后画布的远端桌面真实物理边界 `[canvasX + panX, canvasX + panX + scaledWidth]`；
    - **零顿挫边界交接**：触达 Mac 真实边界瞬间，`remainingRight` 耗尽，当帧残余位移 `deltaScreenX - panMag` 100% 无损继续把光标平滑送达桌面最边角（菜单栏 `y = 0`、苹果图标 `(0, 0)`、Dock、窗口角落按钮 100% 可点）；手指反向移动瞬间立刻脱离边缘进入自由区，画面纹丝不动。
- **屏外光标智能召回（Off-Screen Cursor Recall）**：
  - 仅在 `!isDragActive`（非拖拽态）且当前光标屏幕坐标落在有效视口 `V` 之外时，收到单指相对移动即自动将光标起跳点钳回 `V` 内边缘安全区与当前画面矩形的交集内，随后叠加本次手指位移并同步远端 Mac 光标，彻底告别双指移走视口后盲找鼠标。
- **拖拽抵边持续自动滚屏（Drag Edge-Crawl · 仅 `isDragActive == true`）**：
  - 覆盖放大态下全部主动拖拽路径：`trackpad` 单指长按拖拽（`longPressDrag`）、双击不放拖拽（`tapAndDrag`）、悬浮左键按住 + 划屏拖拽，以及 `direct` 单指拖拽（`directDrag`）；
  - 仅当 `isDragActive == true`、`!canvasLocked`、光标落入任一边触发带（距可视边 `<= margin`）且该方向仍有屏外余量 `> 0.5pt` 时生效；
  - 施加 **`120ms` 滞留防抖**防止掠边误滚，激活后按侵入边缘深度 `depth ∈ [0, 1]` 以二次缓升速度 `140 + 280 * depth² pt/s` 平滑持续滚屏并同步推进远端光标坐标；
  - 手指移离边缘带、触达桌面真实边界、松手结束拖拽、多指打断、切后台、切 View-Only 或 `dispose` 时 **0ms 即刻停止**。
- **Metal 零帧差同帧同步**：
  - 每次边缘推屏或拖拽自动滚边产生非零 `panDelta` 时，同帧调用 `_syncIosMetalCanvasNow()`，使原生 `CAMetalLayer` 视频画面与 Flutter 大指针严格同帧贴齐、零抖动。

#### 3. 明确边界（Explicit Non-Goals）
- 不改动 Rust 核心、FRB 导出、`libs/hbb_common` 或服务端协议；
- 不开启「非拖拽普通悬停即自动边缘滚屏」（避免用户瞄准屏幕边缘按钮时画面意外滑跑）；
- 不绘制人工发光圆圈/准星去覆盖或破坏 macOS 原生多态光标字形（保持原生黑底白边 Arrow / I-Beam / Hand / Resize 高清原貌）；
- 不修改上游 `remote_page.dart`（Android / 遗留页）行为，不在远控视频画布之上添加 `BackdropFilter`。

---

### 3.8 一键切桌面空间协议（Quick macOS Space Switching · `IOS-19`）

> **设计目标**：消除移动端切换 macOS 桌面空间（Spaces / 全屏窗口）必须「开键盘 → 切电脑键盘 → 翻 Page 2 → 勾组合键 → 点 Ctrl → 点左右 → 关键盘」的 7 步长路径，以**零画面遮挡、1 步直达、支持连续切换**的双通道方案覆盖单手握持与横屏/iPad 沉浸全屏两类场景。

#### 锁定决策台账（`IOS-19` Decision Ledger）

| 编号 | 决策项 | 锁定方案 | 理由与约束 |
| :--- | :--- | :--- | :--- |
| **S1** | **单手通道 · 底栏 A2 双半键** | 保持 4 槽位紧凑节奏，Slot 1 升级为 **`[ ◀ \| ▶ ] 切桌面`** 双半键（左发 `Ctrl + ←`，右发 `Ctrl + →`），其余三槽为 `展开所有窗口` \| `键盘` \| `操作`；原低频 `显示桌面 (⌘F3)` 迁入「操作」快捷瓷砖行 | 单手大拇指 1 点即切、支持无延迟连点连切、0 额外垂直占位、竖屏/横屏/iPad 浮岛全形态下左/右半键独立热区均 `>= 44 × 44 pt` |
| **S2** | **双手/全屏通道 · 三指左右轻扫** | 在 `VibeIosTouchGestureStateMachine` 补齐三指（及四指）水平轻扫回调，按主轴（`|dx|` vs `|dy|`，1.2× 优势比 + 1.5× 阈值斜滑兜底）与三指上下扫（横屏底栏折叠）干净解耦；方向跟随 `naturalScroll`（默认自然滚动：左滑 → 右侧空间 `Ctrl+→`，右滑 → 左侧空间 `Ctrl+←`） | 与 MacBook 触控板肌肉记忆 100% 一致；横屏收起底栏进入 100% 全屏时仍可零步盲操切屏；远控画布无文本焦点，不冲突 iOS 系统三指撤销手势与 iPadOS 四指切 App |
| **S3** | **纯 Flutter 零跨层侵入** | 0 Rust 改动、0 FRB 导出、0 `libs/hbb_common` 改动、0 `BackdropFilter`；完整复用已验证的 macOS `Legacy press` 修饰键链路与 `viewOnly` / 键盘权限门控 | 无需重编 iOS Rust 静态库，不触及编码/传输热路径 |

---

## 4. 跨层契约与零回归配置键（Locked Contract）

- **0 新增 FRB、0 改动 `libs/hbb_common`、0 改动 `src/`、0 改动 `deploy/`**。
- **纯 Flutter 本地偏好键**（全部走 `bind.getLocalFlutterOption` / `bind.setLocalFlutterOption`，无需重编 `192MB` Rust iOS 静态库）：

| Flutter Option Key | 默认值 | 说明 |
| :--- | :--- | :--- |
| `vibe-ios-show-mouse-buttons` | `"Y"` | 相对光标模式下是否展示悬浮鼠标左右中键与滚轮条 |
| `vibe-ios-pointer-sensitivity` | `"1.0"` | 相对光标移动灵敏度倍数（`0.5`–`2.0`） |
| `vibe-ios-cursor-size` | `"medium"` | 移动端鼠标指针视觉尺寸档位：`"small"`（小）\| `"medium"`（标准，默认）\| `"large"`（大） |
| `vibe-ios-keyboard-tab` | `"ime"` | 键盘坞上次打开的 Tab：`"ime"`（系统输入法）\| `"virtual"`（电脑键盘） |
| `vibe-ios-natural-scroll` | `"Y"` | 滚轮条与双指滚动是否采用 macOS 自然滚动方向 |
| `vibe-ios-show-signal-badge` | `"Y"` | 是否在左上角显示极简 4 格网络信号微标 |
| `vibe-ios-shortcut-strip-in-kb` | `"Y"` | 键盘坞内是否展示 `38pt` 快捷按钮条 |
| `vibe-ios-shortcut-strip-pinned` | `"N"` | 是否将 `40pt` 快捷按钮条钉选停靠在主视口 4 槽位底栏上方 |

- **既有键处理**：
  - `vibe-ios-auto-hidpi`：**不再在建连/重连/切屏路径读取或自动触发 `sessionChangeResolution`**（硬性保证存量 TestFlight 用户升级后立即停止修改 Mac 分辨率）；
  - `vibe-ios-touch-mode`、`vibe-ios-native-metal-canvas`、`vibe-ios-custom-combos-json`、`vibe-quality-preset` 等全部既有键 100% 保持兼容。

---

## 5. Figma 先行画板规划（`IOS-10` · 硬前置视觉签字清单）

> **目标 Figma 文件**：`WGLm5izQ0rOEUII8ELFRd2` · 页面 **`iOS & iPadOS · VibeGlass UI/UX`**（`node-id: 107:1473`）
> **落位**：在既有 `Section I-02` 下方新增 **`Section I-03 · iOS Remote UX V2 (Darkroom & UU-Aligned)`**（保留 `Section I-01` 的 `P01`/`P02`/`P06` 工作台与认证画板不变，仅替换远控会话全套视觉标准）。

| 画板 ID | 画板名称 | 尺寸（pt） | 必须展示的核心细节 | 对应实施任务 |
| :--- | :--- | :--- | :--- | :--- |
| **`P08`** | **暗房极简远控主视口（竖屏 `鼠标指针` 常态 + 悬浮鼠标键 & 滚轮条）** | `393 × 852` × 2（并排对照：`默认显示浮键` vs `隐藏浮键/直触态`） | `#000000` 纯黑画布、Mac IDE 原生画面无裁切居中、左上角 4 格极简信号微标、底部固定 4 槽位暗栏（`展开所有窗口`/`显示桌面`/`键盘`/`操作`）、下方居中左右鼠标圆钮 + 右缘中键与竖向滚轮滑条；零白底顶栏、零紫色悬浮球、零 Prompt 框 | `IOS-11` |
| **`P09`** | **统一「操作」Bottom Sheet 主面板 + 6 大分组二级页对照** | `1240 × 852`（3 列 `393×852` 并排：① 主面板上半段含快捷瓷砖+操作区；② 主面板下半段 6 大分组列表；③ `屏幕` 二级页含「遵循电脑原生分辨率」+ `画质` 概览） | `#1C1E24` 暗色面板、上半屏保持 Mac 实时画面清晰可见、底部 4 槽位栏常驻置底且「操作」高亮、顶部隐私状态提示条、横向 5+1 快捷瓷砖、分段触控切换与浮键开关、6 大分类圆角组卡（零游戏按键映射） | `IOS-13` |
| **`P10`** | **统一键盘坞 Tab 1 · `输入法`（搜狗/系统输入法直连光标态）** | `826 × 852`（2 列 `393×852` 并排：① 竖屏搜狗输入法直输光标态；② 防遮挡画布上移标注 + 点击信号微标展开链路诊断轻抽屉） | 44pt 暗色 Tab 头（`输入法` 蓝底线选中 \| `电脑键盘` \| `×`）紧贴系统输入法上方、零本地文本框、Mac 编辑器内光标处直接实时上屏中文代码注释与防遮挡垂直黄金带标注 | `IOS-12` |
| **`P11`** | **统一键盘坞 Tab 2 · `电脑键盘`（Page 1 主键 + Page 2 Mac 功能/方向键）** | `826 × 852`（2 列 `393×852` 并排：① Page 1 编程符号+数字+QWERTY；② Page 2 `F1–F12`+Mac IDE 键+倒 T 方向键 + `组合键模式` 锁定高亮态） | 顶部 `[ ] 组合键模式` + `Control`/`Shift`/`Option`/`⌘`（展示 `⌘` 蓝高亮）、Page 1 双标编程符号（`-_` `=+` `[{` `]}` `\|` `;:` `'"` `,<` `.>` `/?`）与 `⌫`/`Space`/`Enter`、Page 2 5×6 整齐网格与底部 `• •` 页码指示点 | `IOS-12` |
| **`P12`** | **iPhone 横屏紧凑态 & iPadOS + Magic Keyboard 暗房远控态** | `852 × 393` + `1194 × 834` | iPhone 横屏 42pt 紧凑底栏（含收起把手）+ 右侧 360pt「操作」抽屉；iPadOS 横屏纯黑画布 + 悬浮圆角 4 键岛 + 右上角「外接键鼠直通中」微标（自动隐藏浮键）+ 右侧 360pt 操作面板 | `IOS-11`, `IOS-13` |
| **`P13`** | **可配置快捷按钮体系（4 屏全景：键盘坞内置快捷条 · 主视口钉选态 · 快捷按钮管理+模板库 · 新建/编辑含连按与短语）** | `1668 × 898` (`393×852` × 4) | ① 搜狗输入法上方内置 `38pt` 快捷条（`复制 ⌘C` / `粘贴 ⌘V` / `换行 ⇧↵` / `---` / ```` ``` ```` / `✎` / `📌`），点击不收起输入法；② 主视口 `📌` 钉选停靠态（浮键自动上移 42pt 零重叠）；③ 快捷按钮管理列表（拖拽排序 + 模板库一键添加）；④ 新建/编辑页（实时胶囊预览 + `组合键/连按 1–10×` 展示 `3× -` + `文本/符号短语` 后缀 `↵/⇧↵` + 测试发送） | `IOS-12`, `IOS-13` |

### Figma 节点索引（已写入 `WGLm5izQ0rOEUII8ELFRd2` · 页面 `107:1473` · `Section I-03`）

| 模块 / 画板 | 尺寸（pt） | Figma `node-id` | 直达链接 |
| :--- | :--- | :--- | :--- |
| **Section I-03 · iOS Remote UX V2 (Darkroom & UU-Aligned · `P08`–`P13`)** | `2800 × 4040` | `120:1981` | [打开 Section I-03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-1981) |
| **`P08` · 暗房极简远控主视口（`P08a` `120:2001` 鼠标指针浮键态 / `P08b` `120:2108` 纯净直触态）** | `826 × 898` (`393×852` × 2) | `120:1998` | [打开 P08](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-1998) |
| **`P09` · 统一「操作」Bottom Sheet 三联对照（`P09a` `120:2197` / `P09b` `120:2325` / `P09c` `120:2451`）** | `1245 × 898` (`393×852` × 3) | `120:2194` | [打开 P09](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-2194) |
| **`P10` · 统一键盘坞 Tab 1「输入法」直连光标 + 信号诊断抽屉（`P10a` `122:1984` / `P10b` `122:2103`）** | `826 × 898` (`393×852` × 2) | `122:1981` | [打开 P10](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-1981) |
| **`P11` · 统一键盘坞 Tab 2「电脑键盘」Page 1 & Page 2（`P11a` `122:2185` / `P11b` `122:2364`）** | `826 × 898` (`393×852` × 2) | `122:2182` | [打开 P11](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-2182) |
| **`P12` · iPhone 横屏紧凑态 + 右抽屉 & iPadOS + Magic Keyboard（`P12a` `122:2499` / `P12b` `122:2556` / `P12c` `122:2632`）** | `2160 × 892` | `122:2496` | [打开 P12](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-2496) |
| **`P13` · 可配置快捷按钮体系 4 屏全景（`P13a` `125:1984` / `P13b` `125:2111` / `P13c` `125:2215` / `P13d` `125:2326`）** | `2680 × 910` (`393×852` × 4 + 规范卡) | `125:1981` | [打开 P13](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=125-1981) |

### Figma 视觉自检硬门禁（`IOS-10` 交付必过）
1. 全部 5 组画板（`P08`–`P12` 共 12 个屏态）已完成 `get_screenshot` 走查、细节抛光（`P10a` 候选词间距/标点防重叠 + `P12` Mac 菜单栏排版）及全节点几何越界审计（`12/12` `0 issues`）：0 文字截断/重叠、0 浅色刺眼胶囊、0 灵动岛/Home Indicator 遮挡、0 Windows 游戏/死键残留、0 真实 IP/手机号/域名泄露；
2. 全部精准 `node-id` 与直达链接已回填至本节及 [ui-ux-spec.md](./ui-ux-spec.md)；
3. **已于 `2026-12-28` 获用户视觉签字定稿，正式解锁 `IOS-11`–`IOS-14` 编码实施。**

---

## 6. 验收与真机打卡清单（TestFlight 回归标准）

1. **P0 主机分辨率零变更**：iPhone 竖屏/横屏连入 Mac（14"/16" MBP 或 4K/5K 外接屏），肉眼与 macOS 系统设置同步核验——**Mac 物理分辨率、缩放比例与所有窗口位置 100% 原封不动**；断开重连与旋屏亦 0 变更。
2. **纯暗房清爽主视口**：即便 iPhone 处于浅色外观，进入远控仍为纯黑暗房界面，顶栏 0 堆叠、左上角仅 4 格信号徽章、底部固定 4 键清晰易点、悬浮鼠标左右键支持「左手按住左键 + 右手划屏选中文本/拖窗」、右侧滚轮条丝滑连续滚动。
3. **直连光标系统输入法（搜狗/苹果拼音/听写）**：点「键盘」→「输入法」，使用搜狗九宫格与苹果拼音在 Mac 的 VS Code / 终端 / 浏览器直接连续输入中英文、标点、换行与连续退格 20 次——**无拼音抖动、无乱码残留、无多余本地框、光标不遮挡**。
4. **内置 2 页 Mac 电脑键盘**：切至「电脑键盘」，Page 1 输入编程符号（`{}` `[]` `=>` `_`）、单次点 `⌘`+`C`/`V`/`Z` 自动释锁、勾选「组合键模式」连按多组快捷键、`×` 关闭后绝无卡键；左滑至 Page 2 验证 `Esc`/`Tab`/`⌘L`/`⌘K`/`F1–F12`/方向键长按连发。
5. **统一「操作」Sheet 全能力零回归**：验证 `退出远控` / `旋转屏幕` / `声音` / `仅观看` / `小窗 PiP` / `屏幕触控↔鼠标指针` / `显示鼠标按键` 及 6 大分组子页（画质 Metal Display P3 & CAS、多屏与虚拟屏、剪贴板粘贴、隐私黑屏与锁屏、端口转发应用内 Safari / 文件 / 终端 / 长 Prompt 工具、链路诊断）全部畅通。
6. **底部面板磁吸紧贴与零黑缝回归（`IOS-16`）**：竖屏下依次验证弹出「输入法」（搜狗/苹果拼音及其高度变化）、切换「电脑键盘」、开关内嵌快捷条、展开「操作」Bottom Sheet 并切换 6 大子页——Mac 画面底边始终零缝隙紧贴面板顶边（绝不顶到最上方留黑洞），收起后平滑复位；横屏与捏合放大态同样零黑缝，双指双击复位与缩放后关闭不跳位。
7. **触控手势物理手感与视口缩放回归（`IOS-17`）**：① 竖屏/横屏双指捏合缩小至小于屏幕宽/适配区时呈现明显阻尼感，松手瞬间触发「碰」震动并平滑弹回最小适配尺寸（绝不悬空缩成小块），放大后拖出边界松手平滑归位；② 鼠标指针与屏幕触控双模式下，单指长按震动后滑动即可精准框选文字与拖动窗口，松手/多指打断零卡左键；③ 双指直接捏/拖流畅缩放与平移画布绝不误滚，双指轻点触发右键，双指长按震动后上下左右畅快滚动且一划距离与惯性媲美 Mac 触控板。
8. **高精度大指针与放大态边缘推屏回归（`IOS-18`）**：① 手机连入 Mac 后指针开箱即清晰大号易见（Arrow / I-Beam / Hand / Resize 均锐利无锯齿且点击落点与热点 0px 偏移），可在「操作 → 鼠标指针」流畅切换 `小 / 标准 / 大` 3 档且持久化生效，iPad 外接物理键鼠直通自动回归自然桌面尺寸；② 双指放大屏幕后，在画面内部 80%+ 区域移动鼠标时背景屏幕 100% 静止、绝无中线锁死与反向滑屏；光标推抵四边边缘带且屏外仍有内容时，屏外画面随手指 1:1 丝滑滑入（手停即停），触达 Mac 真实边界后光标无缝抵达菜单栏与底栏上方 Dock；③ 长按拖拽选字/拖窗抵边后经 120ms 滞留平滑自动滚屏，松手即停；双指拖走视口后单指滑动立刻召回屏外光标，Metal 画面与光标零帧差对齐。
9. **一键切桌面空间回归（`IOS-19`）**：① 竖屏/横屏/iPad 浮岛底栏首槽均稳定呈现 `[ ◀ | ▶ ] 切桌面` 双半键，左右半键各自热区 `>= 44 × 44 pt` 且按下各自独立微高亮 + 轻触觉反馈，连续点击可无阻断连续跨越多个 macOS 桌面空间；② 在视频画布上三指向左/向右轻扫即可按自然方向（且跟随「自然滚动」开关）切换左右空间，横屏收起底栏后依然可用，三指上下轻扫横屏底栏展开/收起不受影响；③ 「操作」面板快捷瓷砖行可一键触发「显示桌面（`⌘F3`）」并自动收起面板；开启 View-Only 或无键盘权限时底栏切屏与三指左右滑均被统一拦截提示。
