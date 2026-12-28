# VibeRemote · iOS / iPadOS UI/UX 与 Figma 视觉设计规范（V1.0）

> **目标 Figma 文件**：[VibeRemote (Figma)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=0-1)（`fileKey: WGLm5izQ0rOEUII8ELFRd2`，新建独立页面 **`iOS & iPadOS · VibeGlass UI/UX`**，100% 复用文件内既有 `VibeGlass Primitives` 与 `VibeGlass Semantic` Light/Dark 双模式变量集合与 `V-Prism` 品牌组件）
> **功能规格真相源**：[spec.md](./spec.md) · [PRD.md](../PRD.md)（§4.3 & §6.2）
> **视觉基准参照**：[macos-ui-spec.md](../design/macos-ui-spec.md) · [legacy-ui-cleanup-spec.md](../design/legacy-ui-cleanup-spec.md)
> **状态**：`V1.2（IOS-0 全套 P01–P07 Light/Dark 16 块画板已于 2026-12-25 获用户视觉签字定稿，UI 视觉门禁已通过）`
> **⚡ V2.0 远控会话接管声明（`2026-12-28`）**：基于首版 TestFlight 真机实测，**远控会话主视口、键盘/输入法、操作面板与主机分辨率策略**已由 [remote-ux-v2-spec.md](./remote-ux-v2-spec.md)（V2.0 · 暗房极简 × UU 对齐布局 × 直连输入法/电脑键盘 × 永不自动改主机分辨率，对应 Figma 新增 `Section I-03` `P08`–`P12` 与 `Phase 2B` 任务 `IOS-10`–`IOS-14`）正式替代原 `P03`/`P04` 远控白底顶栏/悬浮球/底部大 Prompt 框方案；本文件 `P01`/`P02`/`P05`/`P06`/`P07a`（认证、掌上星港、开发三件套、PiP & 账号中心）继续有效。

---

## 1. 设计理念：「掌上星港 · Liquid Glass Mobile Vibe」

与 macOS 端共用同一套 **「星港漫游舱 · Liquid Glass Cozy Sci-Fi」** 视觉语言，但绝不是把 macOS 界面缩小塞进手机，而是按 Apple HIG 移动端人体工学重排：

1. **视觉 100% 同源，交互 100% 原生移动端**：
   - 复用 `VibeGlass` Light（极光磨玻璃）与 Dark（深空液态玻璃）令牌、`V-Prism` 品牌图标、星轨渐变 CTA（`#6366F1 → #38BDF8` / `#818CF8 → #2DD4BF`）、翡翠绿在线环、珊瑚红隐私护盾、琥珀黄中继/提示徽章与 `SF Pro` / `SF Mono` 排印；
   - 桌面弹窗改为 **iOS Bottom Sheet（带顶部 Grabber 拖手与弹性收起）**；iPad 横屏则升级为 **右侧浮动玻璃面板（`360pt` 宽）**，不遮挡左半代码编辑区。
2. **移动端人体工学硬规则**：
   - **最小触控热区**：所有按钮、页签、组合键帽、关闭图标的点击热区严格 `>= 44 × 44 pt`（视觉可紧凑，热区用 `Padding` 撑足）；
   - **安全区与防误触**：全量避让刘海 / 灵动岛（Dynamic Island）、底部 Home Indicator 与系统左右边缘返回手势区（悬浮球默认吸附左右安全边距内侧 `10pt`，不触发系统侧滑返回）；
   - **单手拇指热区优先**：高频操作（Prompt 直发框、开发组合键条、触控模式切换、控制中心入口）集中在屏幕下 1/3 与右下/左下拇指可达区；顶栏保持超薄（`36–40 pt`），远控态支持一键收起零遮挡。
3. **60/120fps 视频画布性能红线（P0）**：
   - **严禁在远控视频画布上方使用每帧实时 `BackdropFilter`**！所有远控态浮层（顶栏、悬浮球、Bottom Sheet 控制中心、Prompt 胶囊、重连胶囊、诊断抽屉、轻聊天浮窗）必须采用与 macOS 一致的**高拟真多层渐变 + 双层高光折射描边 + 半透明实底（`0.90–0.96` alpha）**模拟液态玻璃，并通过 `vibe_legacy_ui_guard_test.dart` 静态门禁强制守护；
   - 非视频静态页面（星港工作台、登录页、账号中心）可克制使用轻量模糊或统一高拟真液态玻璃，确保旧款 iPhone 也稳定满帧丝滑。
4. **双语零溢出（简体中文 / English）**：
   - 全量接入 `VibeL10n`（100% 过 `vibe_l10n_guard_test.dart`），在 `393pt` 窄屏（iPhone 15/16 Pro）与横屏胶囊条下英文文案零截断、零换行错位。

---

## 2. 适配视口与断点规范

| 设备形态 | 标准画板尺寸（pt） | 布局模式 | 核心特征 |
| :--- | :--- | :--- | :--- |
| **iPhone 竖屏**（主力列表/单手控） | `393 × 852` | 单列流 + 底部 Tab / Bottom Sheet | 星港工作台、登录/账号中心、竖屏应急查看 Mac、应用内 Safari 测 H5 |
| **iPhone 横屏**（主力远控态） | `852 × 393` | 全屏视频画布 + 超薄可折叠顶栏 + 底部紧凑胶囊 | 完整 IDE + 浏览器视野、双指触控板操作、语音 Prompt 与开发组合键条 |
| **iPadOS 横屏**（便携 Mac 工作站） | `1194 × 834` | 左导航/双列设备卡 + 桌面级远控顶栏 + 右侧浮动控制中心 | 接近 macOS `M01`/`M02`/`M03` 体验，外接 Magic Keyboard 时自动隐藏虚拟触控条 |

---

## 3. Figma 画板全量规划（`IOS-0` 硬前置交付清单）

> 所有画板统一新建在 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 的新页面 **`iOS & iPadOS · VibeGlass UI/UX`** 中，按 2 个 Section 排布，必须覆盖 **Light & Dark 双模式** 并经 `get_screenshot` 逐张自检与用户视觉签字。

### Section I-01 · 认证、工作台与 Zero Legacy UI 套件（竖屏为主）

| 画板 ID | 画板名称 | 尺寸（pt） | 覆盖能力与关键细节 | 对应任务 |
| :--- | :--- | :--- | :--- | :--- |
| **`P01` / `P01-Dark`** | **登录与专属通行码激活（Light / Dark）** | `393 × 852` × 2 | `V-Prism` 顶部微科幻星轨头图 + 手机号 `+86` `3-4-4` 短信登录 + 邀请码条件展开 + 6 格大号 OTP 输入（支持系统短信自动填充 `oneTimeCode`）+ `428` 滑块验证；底部「使用专属通行码」入口；右侧并排展示 `viberemote://activate` 链接拉起后的「二次确认激活 Sheet」（兼容已登录态切换警告） | `IOS-3` |
| **`P02` / `P02-Dark`** | **掌上星港工作台（我的设备首页 · Light / Dark）** | `393 × 852` × 2 | 顶部极简导航（`V-Prism` 标题 + 网关健康微胶囊 + 账号头像）；可折叠「快速直连」输入框；大号 `VibeGlass` 设备卡片（公司 MacBook Pro / 家里 Mac Studio：卡通科幻设备徽章、在线翡翠绿脉冲、主按钮「进入桌面」+ 3 枚轻胶囊「文件 / 终端 / 端口转发」）；底部原生感液态玻璃 Tab 栏（我的设备 / 设置），含 TestFlight 新版轻量提示条与本机「本地网络」权限异常引导条 | `IOS-3` |
| **`P06` / `P06-Dark`** | **系统级画中画（PiP）、账号中心与 Zero Legacy UI 弹层套件（Light / Dark）** | `1194 × 852` × 2 | 三列拼展板：<br>① **系统级 PiP 态（iPhone 393×852）**：前台在微信/飞书聊天，右上角悬浮圆角远程 Mac 画面 PiP 小窗（正运行 AI Agent 构建），带一键还原全屏按钮；<br>② **账号中心 Sheet（393×852）**：昵称、设备管理与踢出、免密开关、仅站长可见「我的邀请码 & 免登录直通链接」发码复制；<br>③ **Zero Legacy UI 套件**：连接 Loading / 等待首帧 / 密码与 2FA 弹窗 / 4 态 Toast / 非阻断重连胶囊 / 远控轻聊天浮窗（全部零 `BackdropFilter`） | `IOS-3`, `IOS-8` |

### Section I-02 · 远控交互、控制中心、开发工具与 iPadOS（横屏为主）

| 画板 ID | 画板名称 | 尺寸（pt） | 覆盖能力与关键细节 | 对应任务 |
| :--- | :--- | :--- | :--- | :--- |
| **`P03` / `P03-Dark`** | **iPhone 横屏远控主视口 · 触控板 + Prompt 直发 + 开发组合键条（Light / Dark）** | `852 × 393` × 2 | 模拟真实远程公司 Mac（IDE + 浏览器预览）并展示 2 态：<br>• **常态**：顶部超薄 `36pt` 避让灵动岛多屏页签栏（`◀`、`屏1 · 主`、`屏2`、`+` 虚拟屏、右侧迷你 HUD `P2P · 18ms · 42MB` + `[PiP]` + `[⚙]`）+ 右缘贴边呼吸态星核悬浮球 + 清晰可见的 Retina 2× 相对光标指针；<br>• **底部可折叠 Vibe Coding 胶囊栏**：左半「🎙 语音 / 输入中文 Prompt 直发…」输入框（带 `发送` / `发送↵` 钮）+ 右半横向可滑动可自定义开发组合键条（`Esc`、`Tab`、`⌘L`、`⌘K`、`⌘R`、`⌘⌥I`、`⌘⇥`、`+自定义`）；附软键盘弹出时远程光标区自动上移防遮挡标注 | `IOS-5`, `IOS-6` |
| **`P04` / `P04-Dark`** | **星核控制中心 Bottom Sheet & 链路诊断抽屉（Light / Dark）** | `852 × 393`（配竖屏 `393 × 852` Sheet 展开对照）× 2 | 完整承接 macOS `M03` 5 大分区（零 `BackdropFilter`）：<br>1. **视图与触控**：相对光标 / 直接触屏切换、HiDPI 手机适配（自动 / `1280×720` / `1440×900` / 恢复原分辨率）、进入画中画 PiP、全屏/横竖屏锁定；<br>2. **画面与码率**：三档画质预设（代码清晰 4:4:4 / 均衡流畅 / 极速省流）+ `1–100 Mbps` 滑块 + `30/60/120fps` + Retina 1×/自动/原生 + 原生 Metal Display P3 逃生开关 & CAS 滑块 + 本次/预估流量；<br>3. **输入与外设**：自定义组合键编辑器入口、外接蓝牙键鼠/妙控键盘直通状态、双向剪贴板（立即粘贴到远程）；<br>4. **工位安全护盾**：遥控被控 Mac 隐私黑屏 + 联动静音 + 一键锁屏 / 断开锁屏；<br>5. **开发工具 & 链路诊断**：端口转发 / 文件 / 终端 / 点击 HUD 展开「链路与打洞诊断卡片」（NAT 拓扑、`L0–L5` 轨迹、`Metal · NV12 · Display P3` 管线、当前 vs 备选中继对比、手动重试 P2P、一键复制脱敏报告） | `IOS-5` |
| **`P05` / `P05-Dark`** | **移动开发提效三件套：应用内 Safari 测 H5 + 文件传输 + 移动终端（Light / Dark）** | `1194 × 852` × 2 | 三张并排 iPhone（`393×852`）画面：<br>① **一键端口转发 & 应用内 `SFSafariViewController`**：顶部转发规则胶囊（`3000 Next.js` / `5173 Vite` / `8080` + 自定义）与一键打开应用内 Safari 预览 `http://127.0.0.1:5173` 真机响应式页面，顶部保留返回远控条；<br>② **`VibeGlass` 移动端双向文件传输**：分段切「远端 Mac / 本机文件」、面包屑路径、勾选上传（对接 iOS Files/相册）/下载、底部可折叠断点续传进度托盘；<br>③ **移动辅助终端**：暗色 `xterm` 视图 + 顶部 OSC52 剪贴板悬浮通知条 + 键盘上方开发扩展键条（`Esc`/`Tab`/`Ctrl`/`⌘`/`|`/`~`/方向键） | `IOS-7` |
| **`P07`** | **iPadOS + Magic Keyboard 便携远程 Mac 工作态（Light & Dark 对照）** | `1194 × 834` | 展示 iPad Pro 大屏双态：① 分栏星港工作台（左侧导航 + 右侧双列设备卡）；② 远控主视口（顶部完整多屏页签 + 虚拟屏 `+` + 网络 HUD，检测到 Magic Keyboard 自动收起触控手势条并亮起「外接键鼠直通中」微徽章，右侧浮动 `360pt` 液态玻璃控制中心） | `IOS-5`, `IOS-6` |

---

## 4. 关键交互细节契约（指导 Flutter 实现零歧义）

1. **相对光标触控板手势表（iPhone 默认）**：
   - 单指滑动：相对移动远程光标（带平滑加速度曲线，手指不遮挡目标控件）；
   - 单指轻点：鼠标左键单击；单指双击：左键双击；
   - 单指轻点后按住拖动（Tap-and-Drag）：左键拖拽（选代码 / 拖 DevTools 分割线）；
   - 双指轻点：鼠标右键（打开浏览器 Inspect / IDE 右键菜单）；
   - 双指上下/左右滑动：连续像素平滑滚轮（复用 `C5` 像素滚轮协议）；
   - 双指捏合：本地画布无损缩放（放大看清小字代码，双指双击一键复位适应屏幕）；
   - 三指轻扫（可选开关）：快速呼出/隐藏底部 Vibe Coding 胶囊栏。
2. **外接蓝牙键鼠 / iPad Magic Keyboard 切换规则**：
   - 一旦检测到硬件键盘或触控板/鼠标接入（`HardwareKeyboard` + iOS `GCMouse`/`GCKeyboard`），自动切为「外设直通模式」：隐藏虚拟组合键条（可手动点开），物理 `Cmd`/`Opt`/`Ctrl`/`Shift` 与滚轮直通被控 Mac，且屏幕轻触不再劫持焦点。
3. **软键盘防遮挡算法**：
   - 当用户点击底部 Prompt 直发框或调起原生软键盘输入时，读取 `MediaQuery.viewInsets.bottom` 与远程当前光标坐标，自动微调画布平移偏移使光标落在可视区垂直 `40%–55%` 黄金带；收起键盘后平滑复位。
4. **Figma 节点索引（已写入 `WGLm5izQ0rOEUII8ELFRd2` · 页面 `iOS & iPadOS · VibeGlass UI/UX`）**：
   - 全套变量（`VibeGlass Semantic` `VariableCollectionId:4:166`，`Light=4:1` / `Dark=4:2`）与既有 `Brand/V-Prism`、`Device/*`、`Vibe/StarOrb`、`Vibe/Toggle`、`Icon/*`、`FileBadge/*` 组件 100% 复用，已于 `2026-12-25` 完成首轮全量 16 块画板 `get_screenshot` 走查与 17 处精准抛光复拍验证（0 裁切/重叠/灵动岛遮挡/敏感信息泄露），同步索引至 [macos-ui-spec.md](../design/macos-ui-spec.md) §4。

| 模块 / 画板 | 尺寸（pt） | Figma `node-id` | 直达链接 |
| :--- | :--- | :--- | :--- |
| **Page · `iOS & iPadOS · VibeGlass UI/UX`** | — | `107:1473` | [打开 iOS & iPadOS 页面](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=107-1473) |
| **Canvas Header · iOS & iPadOS VibeGlass UI/UX (V1.0)** | `2800 × 124` | `107:1474` | [打开 Canvas Header](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=107-1474) |
| **Section I-01 · 认证、工作台与 Zero Legacy UI 套件** | `2800 × 1980` | `107:1494` | [打开 Section I-01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=107-1494) |
| **`P01` · 登录与专属通行码激活（Light · 含 `P01a` `108:1478` / `P01b` `108:1547`）** | `826 × 852` (`393×852` × 2) | `108:1477` | [打开 P01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=108-1477) |
| **`P01-Dark` · 登录与专属通行码激活（Dark · 含 `P01a` `108:1601` / `P01b` `108:1670`）** | `826 × 852` (`393×852` × 2) | `108:1600` | [打开 P01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=108-1600) |
| **`P02` · 掌上星港工作台（我的设备首页 · Light）** | `393 × 852` | `109:1497` | [打开 P02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=109-1497) |
| **`P02-Dark` · 掌上星港工作台（我的设备首页 · Dark）** | `393 × 852` | `109:1678` | [打开 P02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=109-1678) |
| **`P06` · 系统级画中画 PiP、账号中心与 Zero Legacy UI 套件（Light）** | `1194 × 852` | `110:1661` | [打开 P06](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=110-1661) |
| **`P06-Dark` · 系统级画中画 PiP、账号中心与 Zero Legacy UI 套件（Dark）** | `1194 × 852` | `110:1837` | [打开 P06-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=110-1837) |
| **Section I-02 · 远控交互、控制中心、开发工具与 iPadOS** | `2800 × 4760` | `107:1495` | [打开 Section I-02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=107-1495) |
| **`P03` · iPhone 横屏远控主视口：常态 + 软键盘防遮挡（Light · 含 `P03a` `111:1668` / `P03b` `111:1797`）** | `852 × 834` (`852×393` × 2) | `111:1667` | [打开 P03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=111-1667) |
| **`P03-Dark` · iPhone 横屏远控主视口：常态 + 软键盘防遮挡（Dark · 含 `P03a` `111:1966` / `P03b` `111:2095`）** | `852 × 834` (`852×393` × 2) | `111:1965` | [打开 P03-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=111-1965) |
| **`P04` · 星核控制中心 5 组 & 链路诊断抽屉（横/竖屏对照 · Light · 含 `113:1740`/`113:1797`/`113:1848`）** | `1285 × 852` | `113:1739` | [打开 P04](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=113-1739) |
| **`P04-Dark` · 星核控制中心 5 组 & 链路诊断抽屉（横/竖屏对照 · Dark · 含 `113:1929`/`113:1986`/`113:2037`）** | `1285 × 852` | `113:1928` | [打开 P04-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=113-1928) |
| **`P05` · 移动开发提效三件套：Safari 测 H5 + 文件传输 + 终端（Light）** | `1194 × 852` | `114:1755` | [打开 P05](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=114-1755) |
| **`P05-Dark` · 移动开发提效三件套：Safari 测 H5 + 文件传输 + 终端（Dark）** | `1194 × 852` | `114:1987` | [打开 P05-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=114-1987) |
| **`P07a` · iPadOS 分栏星港工作台（Light）** | `1194 × 834` | `115:1785` | [打开 P07a](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=115-1785) |
| **`P07a-Dark` · iPadOS 分栏星港工作台（Dark）** | `1194 × 834` | `115:1976` | [打开 P07a-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=115-1976) |
| **`P07b` · iPadOS + Magic Keyboard 便携远程 Mac 主视口（Light）** | `1194 × 834` | `115:2167` | [打开 P07b](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=115-2167) |
| **`P07b-Dark` · iPadOS + Magic Keyboard 便携远程 Mac 主视口（Dark）** | `1194 × 834` | `115:2292` | [打开 P07b-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=115-2292) |
| **Section I-03 · iOS Remote UX V2 · Darkroom & UU-Aligned（`P08`–`P13`）** | `2800 × 4040` | `120:1981` | [打开 Section I-03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-1981) |
| **`P08` · 暗房极简远控主视口（鼠标指针浮键态 vs 纯净直触态）** | `826 × 898` | `120:1998` | [打开 P08](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-1998) |
| **`P09` · 统一「操作」Bottom Sheet 三联对照（快捷瓷砖 · 6 分组 · 屏幕二级页）** | `1245 × 898` | `120:2194` | [打开 P09](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=120-2194) |
| **`P10` · 统一键盘坞 Tab 1「输入法」直连光标 + 信号诊断抽屉** | `826 × 898` | `122:1981` | [打开 P10](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-1981) |
| **`P11` · 统一键盘坞 Tab 2「电脑键盘」Page 1 & Page 2（Mac 全键盘）** | `826 × 898` | `122:2182` | [打开 P11](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-2182) |
| **`P12` · iPhone 横屏紧凑态 + 右抽屉 & iPadOS + Magic Keyboard 暗房态** | `2160 × 892` | `122:2496` | [打开 P12](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=122-2496) |
| **`P13` · 可配置快捷按钮体系 4 屏全景（键盘坞快捷条 · 主视口钉选 · 管理模板 · 连按/短语编辑）** | `2680 × 910` | `125:1981` | [打开 P13](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=125-1981) |
