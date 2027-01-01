# VibeRemote · macOS 端 UI/UX 与 Figma 视觉设计规范（V1.0）

> **目标 Figma 文件**：[VibeRemote (Figma)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=0-1)（`fileKey: WGLm5izQ0rOEUII8ELFRd2`）
> **品牌 Logo 与门户规范**：[portal-ui-spec.md](./portal-ui-spec.md)（`V-Prism` 正式图标规范与门户官网设计）
> **全站旧 UI 清扫规格（`Phase 1G`）**：[legacy-ui-cleanup-spec.md](./legacy-ui-cleanup-spec.md)（全产品残余弹窗、连接态、Toast、右键菜单、终端通知条与轻聊天浮窗的 Figma 先行设计规范 `L01`–`L04`）
> **功能真相源**：[PRD.md](../PRD.md)（Phase 1A / 1B / 1.5 macOS 全部功能）
> **状态**：`V1.3（历史归档；⚡ 2027-01-01 已由 [pure-liquid-glass-v2-spec.md](./pure-liquid-glass-v2-spec.md) 正式接管——双端全面升级为零紫色 Pure Apple Liquid Glass V2.1，对应 Figma 页面 138:1473 与 155:1473）`

---

## 1. 视觉定位：「星港漫游舱 · Liquid Glass Cozy Sci-Fi」

为了彻底跳脱 **UU 远程**（偏电竞黑红/硬核工具感）与 **传统 RustDesk**（工程表单堆砌感），VibeRemote macOS 端采用 **「轻松卡通微科幻 + macOS Liquid Glass 液态磨玻璃」** 的独特视觉语言：

1. **macOS Liquid Glass（液态磨玻璃底座）**：
   - 窗口侧栏、多屏页签栏、悬浮球展开的「控制中心」与置顶巡航小窗均采用**半透明磨玻璃材质**（`backdrop-filter: blur(28px) saturate(180%)` + `1px` 顶部/四周流光白折射描边 + 柔和弥散阴影），自然透出背后桌面壁纸或远程画面色彩，轻盈不压抑。
2. **轻松卡通微科幻点缀（Cozy Sci-Fi，克制不幼稚）**：
   - 以 **「像素萌系小宇航员 / 圆润 Q 版轨道飞船 + 柔和极光渐变」** 作为品牌氛围元素：每台 Mac 设备卡配一枚圆润可爱的轻量矢量图标（如戴宇航头盔的银色 MacBook、悬浮霓虹光环的 Mac Studio），在线状态用温柔脉冲的极光绿环表达。
   - **视觉轻松、文案直白**：绝不用晦涩中二词替代按钮名——功能标签保持开发者一眼秒懂（如「进入桌面」「代码清晰 4:4:4」「隐私黑屏」「端口转发」），仅在微插画、动效和徽章色彩中注入轻松愉悦的星际 Vibe 感。
3. **双色系氛围（默认柔和浅色极光玻璃，同步配套深空玻璃暗色）**：
   - **浅色极光玻璃（Cloud Nebula Light · 主推展板）**：清透冰雾白底 + 极淡薰衣草蓝/薄荷青弥散光晕，白天在家或办公室打开轻松治愈。
   - **深空液态玻璃（Deep Orbit Dark · 夜间写代码配套）**：午夜靛蓝底 + 磨玻璃浮层 + 柔和薄荷青/电光紫微光，贴合暗色 IDE（Cursor / VS Code）无缝衔接。

---

## 2. 设计令牌（Design Tokens · `VibeGlass`）

### 2.1 色彩系统（Light / Dark 配对）

| 令牌名 | Light（极光磨玻璃） | Dark（深空磨玻璃） | 用途 |
|--------|--------------------|--------------------|------|
| `bg/window` | `#F3F6FC`（带极淡 `#DDF4FF` / `#EDE7FF` 径向光晕） | `#0E1320`（带极淡 `#192B4D` / `#261C45` 径向光晕） | 主窗口背景画布 |
| `glass/surface` | `rgba(255, 255, 255, 0.72)` | `rgba(28, 36, 56, 0.68)` | 侧边栏、设备主卡、控制中心面板（`blur 28px`） |
| `glass/elevated` | `rgba(255, 255, 255, 0.86)` | `rgba(38, 49, 74, 0.80)` | 弹出层、置顶小窗头部、活动胶囊（`blur 36px`） |
| `glass/border` | `rgba(255, 255, 255, 0.75)`（外叠 `rgba(15,23,42,0.08)`） | `rgba(255, 255, 255, 0.16)` | 液态玻璃双层高光折射描边 |
| `brand/orbit` | `#6366F1 → #38BDF8`（星轨蓝紫渐变） | `#818CF8 → #2DD4BF` | 主 CTA「进入桌面」、悬浮球光环、选中页签指示 |
| `accent/mint` | `#10B981` / 柔底 `#E6FBF3` | `#34D399` / 柔底 `rgba(52,211,153,0.16)` | 在线绿灯、P2P/WSS 良好延迟、权限已就绪 |
| `accent/coral` | `#FB7185` / 柔底 `#FFF1F2` | `#FDA4AF` / 柔底 `rgba(251,113,133,0.16)` | 隐私防窥开启态、高丢包/延迟标红、权限缺失提醒 |
| `accent/amber` | `#F59E0B` / 柔底 `#FFFBEB` | `#FBBF24` / 柔底 `rgba(251,191,36,0.16)` | 4:4:4 真彩徽章、中继提示、防睡眠保活 |
| `text/primary` | `#0F172A` | `#F1F5F9` | 主标题、设备名、关键数值 |
| `text/secondary` | `#475569` | `#94A3B8` | 次级信息、系统版本、分辨率、路由说明 |
| `text/muted` | `#94A3B8` | `#64748B` | 辅助文案、快捷键提示键帽 |

### 2.2 材质、圆角与字阶（macOS 桌面规范）
- **标准主窗口画板尺寸**：`1120 × 720 px`（主工作台）；**远控全尺寸窗口画板**：`1440 × 900 px`（贴近 MacBook Pro 逻辑视口）。
- **圆角阶**：窗口外圆角 `20 px`；液态玻璃主卡片 `22 px`；控制中心浮层 `24 px`；次级控件/输入槽 `12–14 px`；多屏页签/状态胶囊 `999 px`（全圆角）。
- **字体排印**：中文 `PingFang SC`，西文与按钮 `SF Pro Display / Rounded`，延迟/码率/端口/快捷键等数字强制 `SF Mono` 等宽对齐。
- **物理触感细节**：卡片悬停轻微上浮 + 折射高光增强；所有快捷键以柔和半透明键帽（`⌥ G`、`⌃ ⌥ G`、`⌥ ⌘ B`）呈现。

---

## 3. Figma 画板全量规划（2 Sections · 6 核心画板 + 组件库）

### Section 01 · `VibeGlass` 设计系统与轻量卡通组件库
- **画板 `D01` · Design Tokens & Mascot Kit（`1440 × 900`）**：
  - Light / Dark 液态磨玻璃色板与 3 级模糊折射标本（`Sidebar Glass` / `Card Glass` / `HUD Pill Glass`）；
  - 轻量 Q 版卡通科幻矢量组件库：
    - 品牌吉祥物徽章 **VibeBot**（圆润宇航小猫/飞船头盔，3 种表情：待命微笑、跃迁连线、护盾防窥）；
    - 设备插画图标（公司 MacBook Pro、家里 Mac Studio、iPhone / iPad）；
    - 核心复用组件：设备卡片、磨玻璃胶囊按钮、权限绿/红灯徽章、多屏页签（含拖出图标）、网络 HUD 胶囊、悬浮星核球。

### Section 02 · macOS 核心业务全流程画板（6 Screens）

| 画板 ID | 画板名称 | 尺寸 | 覆盖 PRD 能力与核心布局 |
|---------|----------|------|------------------------|
| **`M01`** | **星港工作台（我的设备首页 · Light）** | `1120 × 720` | 对应 PRD `F1.1` + `F1.2`：左侧磨玻璃导航栏（我的设备 / 本机设置 + 左下角「本机权限自检」3 项绿灯胶囊）；右上角「允许本设备被控」拨片 + 网关健康徽章；主区 2 张大号液态玻璃设备卡（**公司 MacBook Pro**、**家里 Mac Studio**），带卡通科幻设备徽章、在线脉冲环、主按钮「▶ 进入桌面」与 3 个轻胶囊「文件 / 终端 / 端口转发」（*注：稿中 `3456×2234` / `WSS 38ms` 为示意排布，工程落地时未建连前以设备簿与 `vr/api` 真实元数据为准，实时分辨率与延迟在建连后于远控顶栏与网络 HUD 展示*）。 |
| **`M01-Dark`** | **星港工作台（深空玻璃暗色版）** | `1120 × 720` | 展示夜间写代码时的 Deep Orbit Dark 液态玻璃质感，验证双模式一致性。 |
| **`M02`** | **远控主视口 · 多屏页签 + 网络 HUD + 悬浮球** | `1440 × 900` | 对应 PRD `F1.4` + `F1.5`：真实模拟远程公司 Mac 画面（左半 IDE 代码编辑器 + 右半浏览器页面实时预览与 DevTools）；顶部极薄液态玻璃栏呈现浏览器式多屏页签（`屏幕 1 · 主`、`屏幕 2 · 外接` 悬停显露 `↗ 拖出独立窗`、`+` 扩展虚拟屏）；右上角半透明常驻网络 HUD（`WSS · 60fps · 18Mbps · 38ms · frm 6ms · loss 0%`）；右侧贴边半透明呼吸感 **星核悬浮球**（不遮挡远程 macOS 菜单栏）。 |
| **`M03`** | **星核悬浮球展开 · 液态玻璃「控制中心」** | `1440 × 900` | 对应 PRD `F1.3` + `F1.5` + `F1.6` + `F1.7`：悬浮球展开为右侧悬浮液态玻璃面板，5 大清爽分区：<br>1. **窗口**：全屏 / 适应 / 巡航小窗（`⌥G`）<br>2. **画面与码率**：3 档胶囊（默认「代码清晰 4:4:4」/ 均衡流畅 / 极速省流）+ HiDPI 匹配本机开关 + `1–100 Mbps` 发光滑块 + 本次流量 `128 MB` 与预估每小时流量条<br>3. **外设与快捷键**：`系统快捷键透传` 开关（含 `Ctrl+方向键` 支持标）+ 逃逸热键提示 + 自定义热键入口<br>4. **工位安全护盾**：`隐私黑屏` + `被控端静音` 联动开关 + `断开自动锁屏`（开启时亮起柔和珊瑚红护盾徽章）<br>5. **开发快捷工具**：一键端口转发 / 双向文件传输 / 辅助终端 / 网络 HUD 开关。 |
| **`M04`** | **置顶巡航小窗模式（Always-on-Top PiP）** | `1440 × 900` | 对应 PRD `F1.5`：展示本地 Mac 桌面正在看飞书/文档，右下角悬浮一个圆润液态玻璃置顶小窗（`460 × 288 px`），实时盯着远程公司 Mac 上 AI Agent 正在跑构建与生成代码；小窗顶部细条带状态点、切屏箭头、一键放大还原（`⌥G`）与隐私护盾标。 |
| **`M05`** | **开发提效弹层集合（端口转发 / 热键 / 本机设置）** | `1440 × 900` | 对应 PRD `F1.5` + `F1.6` + `F1.7`：三枚并排展示的液态磨玻璃弹层卡：<br>① **一键端口转发卡**：预设 `3000 (Next.js)` / `5173 (Vite)` / `8080` 拨片开关 + 一键「在本地浏览器打开」；<br>② **自定义功能热键卡**：录入切屏、显隐悬浮球、小窗、文件传输快捷键，直观展示键帽；<br>③ **本机被控与隐私防窥设置卡**：允许被控、防睡眠保活（含合盖欺骗器温馨提示）、阿里云主/备中继路由测速切换、权限一键前往系统设置。 |
| **`M06`** | **双向文件传输（极光磨玻璃 · Light · 传输进行态）** | `1440 × 880` | 替代旧版 RustDesk 3 栏挤压布局（右侧大块空灰框），重构为 **上下分区 + 对称 50/50 双栏液态玻璃**：<br>① **顶栏会话页签**：`V-Prism` + 友好设备名多标签（替代裸 ID/IP）+ 实时链路胶囊（`LAN P2P · 2ms` / `WSS-HK · 38ms`）+ 一键「进入桌面」；<br>② **对称双栏文件浏览器**：左本机（`[本机]` + 发光 `发送 N 项 →`）与右远端（`← 接收` + 翠绿 `[远端]`），合并原两行工具栏为单行 Finder 导航与面包屑胶囊（内置快速搜索触发器）、复选框与语义彩色文件图标；<br>③ **底部全宽传输队列卡**：支持 `传输中（进度条+速率+剩余时间）`、`已发送`、`已暂停（断点续传）` 状态、`[本机]/[远端]` 路径徽章与批量操作（全部恢复 / 清除已完成 / 全部取消 / 折叠）。 |
| **`M06-Dark`** | **双向文件传输（深空磨玻璃 · Dark · 空队列与搜索态）** | `1440 × 880` | 深空磨玻璃暗色模式配套，并补充 3 个核心交互态：<br>① **内联快速筛选搜索态**（左栏 `🔍 vibe · 3 个匹配`）；<br>② **远端拉取选中态**（右栏发光 `← 接收 2 项` 渐变 CTA）；<br>③ **紧凑空队列/拖拽就绪托盘**（无任务时自动收窄为 `120px` 虚线液态玻璃拖入条，释放双栏纵向浏览空间至 11+ 行）。 |

### Section 03 · `VibeGlass` 全站弹层、连接态、菜单与反馈系统（`L01`–`L04` · `Phase 1G`）

> 对应规格：[legacy-ui-cleanup-spec.md](./legacy-ui-cleanup-spec.md)（严格遵循「**每个任务 Figma 先行 → 视觉确认 → Flutter 实现**」流程，统一写入本 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 并复用 `VibeGlass` Light/Dark 双模式变量集合）。

| 画板 ID | 画板名称 | 尺寸 | 覆盖清扫范围 | 对应任务 |
|---------|----------|------|--------------|----------|
| **`L01` / `L01-Dark`** | **全局弹层、连接过渡态与 Toast 套件** | `1440 × 960` × 2 | 连接中 Loading（远控/文件/终端/重连）、已连接等待首帧过渡卡、4 态语义 `msgBox`（含倒计时重连）、`VibeGlassDialog` 按钮与外壳、4 态轻量 Toast 与 `MyTheme` macOS 基础控件色板 | `L1` |
| **`L02` / `L02-Dark`** | **鉴权、固定密码与确认弹窗套件** | `1440 × 1040` × 2 | 连接密码/错密码/2FA/管理员账密、固定密码与强度规则、等待接受与中继提示、多标签关闭/重启远端/账号中心二次确认、快捷键录键与重置默认弹窗 | `L2` |
| **`L03` / `L03-Dark`** | **文件操作弹层、液态玻璃上下文菜单与终端通知条** | `1440 × 960` × 2 | 新建文件夹/重命名/不可逆删除/冲突覆盖 4 弹窗、4 处统一 `VibeGlass` 右键与「更多」菜单（远控 Tab、终端 Tab、文件更多、文件行右键）、终端 OSC52 剪贴板授权浮层通知条 | `L3` |
| **`L04` / `L04-Dark`** | **远控轻聊天浮窗与 Zero Legacy UI 验收总览** | `1440 × 900` × 2 | 远控收到对端聊天消息的轻量化 `VibeGlass` 浮窗（及收口方案定案）+ 全产品 7 窗口无旧 UI 视觉走查对照 | `L4` |

---

## 4. Figma 节点索引（已写入 `WGLm5izQ0rOEUII8ELFRd2`）

> 所有变量集合（`VibeGlass Primitives` + `VibeGlass Semantic` Light/Dark 双模式）、5 枚 Cozy Sci-Fi 矢量插画组件、21 枚 SVG 矢量图标组件与 7 个核心画板均已通过 Figma MCP 写入页面 `macOS · VibeGlass UI/UX`（`0:1`），并完成全画板视觉走查。

| 模块 / 画板 | 尺寸 | Figma `node-id` | 直达链接 |
|-------------|------|-----------------|----------|
| **Section 01 · Design System & Mascot Kit** | `3000 × 1120` | `4:196` | [打开 Section 01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=4-196) |
| **`D01` · Design Tokens & Mascot Kit** | `1440 × 980` | `4:391` | [打开 D01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=4-391) |
| **`FT-Kit` · File Transfer Icons & Row Components** | `1400 × 320` | `21:666` | [打开 File Transfer Kit](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=21-666) |
| **Section 02 · macOS Core Screens (M01–M06)** | `3120 × 3980` | `5:190` | [打开 Section 02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=5-190) |
| **`M01` · 星港工作台（我的设备首页 · Light）** | `1120 × 720` | `5:192` | [打开 M01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=5-192) |
| **`M01-Dark` · 星港工作台（深空玻璃暗色版）** | `1120 × 720` | `5:475` | [打开 M01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=5-475) |
| **`M02` · 远控主视口（多屏页签 + 网络 HUD + 悬浮球）** | `1440 × 900` | `6:459` | [打开 M02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=6-459) |
| **`M03` · 星核悬浮球展开（液态玻璃控制中心）** | `1440 × 900` | `6:717` | [打开 M03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=6-717) |
| **`M04` · 置顶巡航小窗模式（Always-on-Top PiP）** | `1440 × 900` | `7:565` | [打开 M04](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=7-565) |
| **`M05` · 开发提效弹层集合（端口转发 / 热键 / 本机设置）** | `1440 × 900` | `7:710` | [打开 M05](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=7-710) |
| **`M06` · 双向文件传输（极光磨玻璃 · Light · 传输进行态）** | `1440 × 880` | `22:690` | [打开 M06](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=22-690) |
| **`M06-Dark` · 双向文件传输（深空磨玻璃 · Dark · 空队列与搜索态）** | `1440 × 880` | `23:897` | [打开 M06-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=23-897) |
| **Section 03 · 全站弹层、连接态、菜单与反馈系统（`L01`–`L04`）** | `3120 × 4320` | `54:1085` | [打开 Section 03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1085) |
| **`L01` · 全局弹层、连接过渡态与 Toast 套件（Light）** | `1440 × 960` | `54:1087` | [打开 L01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1087) |
| **`L01-Dark` · 全局弹层、连接过渡态与 Toast 套件（Dark）** | `1440 × 960` | `54:1407` | [打开 L01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=54-1407) |
| **`L02` · 鉴权、固定密码与确认弹窗套件（Light）** | `1440 × 1040` | `62:1085` | [打开 L02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=62-1085) |
| **`L02-Dark` · 鉴权、固定密码与确认弹窗套件（Dark）** | `1440 × 1040` | `62:1525` | [打开 L02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=62-1525) |
| **`L03` · 文件操作弹层、液态玻璃上下文菜单与终端通知条（Light）** | `1440 × 960` | `66:1093` | [打开 L03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=66-1093) |
| **`L03-Dark` · 文件操作弹层、液态玻璃上下文菜单与终端通知条（Dark）** | `1440 × 960` | `66:1528` | [打开 L03-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=66-1528) |
| **`L04` · 远控轻聊天浮窗与 Zero Legacy UI 验收总览（Light）** | `1440 × 900` | `72:1103` | [打开 L04](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=72-1103) |
| **`L04-Dark` · 远控轻聊天浮窗与 Zero Legacy UI 验收总览（Dark）** | `1440 × 900` | `72:1468` | [打开 L04-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=72-1468) |
| **Section 04 · Input Share 跨 Mac 键鼠共享（`K01`–`K03` · `Phase 1L`）** | `3120 × 3020` | `81:1109` | [打开 Section 04](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=81-1109) |
| **`K01` · 星港工作台入口、菜单栏常驻与权限引导（Light）** | `1440 × 900` | `82:1253` | [打开 K01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=82-1253) |
| **`K01-Dark` · 星港工作台入口、菜单栏常驻与权限引导（Dark）** | `1440 × 900` | `82:1507` | [打开 K01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=82-1507) |
| **`K02` · 双机多屏拓扑摆位与偏好弹层（Light）** | `1440 × 900` | `83:1253` | [打开 K02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=83-1253) |
| **`K02-Dark` · 双机多屏拓扑摆位与偏好弹层（Dark）** | `1440 × 900` | `83:1438` | [打开 K02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=83-1438) |
| **`K03` · 桌面边缘呼吸光带、焦点胶囊与跨边文件拖拽（Light）** | `1440 × 900` | `84:1253` | [打开 K03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=84-1253) |
| **`K03-Dark` · 桌面边缘呼吸光带、焦点胶囊与跨边文件拖拽（Dark）** | `1440 × 900` | `84:1356` | [打开 K03-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=84-1356) |
| **Section 05 · Desk Sync 跨 Mac 联动作息（`D01`–`D02` · `Phase 1M`）** | `3120 × 2060` | `90:1253` | [打开 Section 05](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=90-1253) |
| **`D01` · 菜单栏联动作息快捷区 & 桌面轻胶囊（Light）** | `1440 × 900` | `92:1393` | [打开 D01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=92-1393) |
| **`D01-Dark` · 菜单栏联动作息快捷区 & 桌面轻胶囊（Dark）** | `1440 × 900` | `92:1626` | [打开 D01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=92-1626) |
| **`D02` · 联动作息偏好设置卡 & 3 秒系统勿扰引导（Light）** | `1440 × 900` | `93:1341` | [打开 D02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=93-1341) |
| **`D02-Dark` · 联动作息偏好设置卡 & 3 秒系统勿扰引导（Dark）** | `1440 × 900` | `93:1529` | [打开 D02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=93-1529) |
| **Section 06 · Tailscale Reuse 既有打洞复用与零服务端直连（`T01`–`T02` · `Phase 1N`）** | `3120 × 2060` | `101:1393` | [打开 Section 06](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1393) |
| **`T01` · 星港工作台 Tailnet 设备卡 & 本机设置卡（Light）** | `1440 × 900` | `101:1394` | [打开 T01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1394) |
| **`T01-Dark` · 星港工作台 Tailnet 设备卡 & 本机设置卡（Dark）** | `1440 × 900` | `101:1600` | [打开 T01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1600) |
| **`T02` · 远控 HUD 三态、诊断零服务端专节 & TOFU 安全弹窗（Light）** | `1440 × 900` | `102:1449` | [打开 T02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=102-1449) |
| **`T02-Dark` · 远控 HUD 三态、诊断零服务端专节 & TOFU 安全弹窗（Dark）** | `1440 × 900` | `102:1625` | [打开 T02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=102-1625) |
| **Page · `iOS & iPadOS · VibeGlass UI/UX`（`P01`–`P07` Light/Dark · 详表见 [ios/ui-ux-spec.md](../ios/ui-ux-spec.md)）** | `Section I-01` / `I-02` | `107:1473`（`107:1494` / `107:1495`） | [打开 iOS & iPadOS 页面](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=107-1473) |

---

## 5. V1.1 品牌 Logo 升级记录（2026-12-05）

客户端应用图标与品牌徽章已从初版卡通头盔升级为定稿品牌标识 **`V-Prism 折射之翼`**（完整规格与三套提案见 [portal-ui-spec.md](./portal-ui-spec.md)）：
- **macOS Dock / Finder / DMG 图标**：`flutter/macos/Runner/AppIcon.icns`、`res/mac-icon.png`、`res/icon.png`；
- **macOS 菜单栏状态图标**：`res/mac-tray-dark-x2.png`（Template 单色双翼）、`res/mac-tray-light-x2.png`；
- **客户端标题栏 / 首页 / 设置页品牌徽章**：`flutter/lib/common/vibe_glass/vibe_glass_widgets.dart`（`_VibeBotPainter` 纯矢量绘制 `V-Prism`，兼容既有 `VibeBotBadge` / `VibeBotMood` 接口）；
- **通用 SVG 与 iOS 图标同步**：`flutter/assets/icon.svg`、`res/logo.svg` 及 `flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png`（15 档无 alpha 通道 24-bit RGB）。
