# VibeRemote · 品牌 Logo 与产品门户官网设计规范（V1.0–V3.0 归档）

> **⚠️ 最新活跃版本请见**：[**portal-v4-apple-minimal-spec.md**](./portal-v4-apple-minimal-spec.md)（V4.0 · Apple 极简风 + 全量人话能力 + 真实客户端高保真视觉 · Figma 页面 `71:209`）
> **目标 Figma 文件**：[VibeRemote-Portal (Figma)](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=0-1)（`fileKey: YTHCJF5Xkb5eRVrMRsLoBE`）
> **关联客户端视觉规范**：[macos-ui-spec.md](./macos-ui-spec.md)（`VibeGlass` 极光液态玻璃体系）
> **关联云端上线方案**：[portal-launch-spec.md](../infra/portal-launch-spec.md)（阿里云独立私有 OSS + CDN 零侵入上线规范）
> **状态**：`品牌 Logo 已定稿并全量替换入代码库 · Portal 门户 Figma 设计与阿里云上线方案已定稿`

---

## 1. 产品对外推广原则与门户定位

基于 April Dunford 定位框架、开发者/效率软件 GTM 实践与竞品官网（网易 UU 远程 `uuyc.163.com`、CleanShot X、Linear、Raycast）深度调研，确立 VibeRemote 对外门户的 **5 条核心原则**：

1. **受众面向所有 Mac 办公人群（去程序员化）**：
   - 门户视觉与产品截图**严禁出现代码片段、IDE 或开发术语**（如 `localhost`、构建日志、技术编码缩写堆砌），统一面向日常办公人群（文档、报表、多屏协同、文件快传、工位防窥），避免让普通 Mac 用户误以为“只有程序员才能用”。
2. **明确产品侧重点：「只做办公，不做游戏」**：
   - 诚实向访客亮明产品边界与取舍——受限于聚焦定位与服务器资源策略，**主动不做 144Hz 游戏串流与手柄映射**，把全部带宽与产品打磨留给清晰的办公画质、稳定的连接体验与 `34 MB` 轻量无广包体。
3. **极简克制，彻底尊重用户直觉**：
   - 遵循「大标题（6–10 字）+ 1 句白话 + 大视觉舞台」的高呼吸感节奏，整页控制在 `~2824 px`；
   - **禁止向用户输出冗余交互引导或开发术语**（如「向下滚动体验」「position: sticky」「当前视口激活」等），交互动效规范仅沉淀在研发交付画板，不污染面向用户的页面正文。
4. **品牌独立纯净（零 GitHub / 开源外链）**：
   - 门户导航、正文、下载区与页脚均不放 GitHub 链接或底层技术栈外链，保持独立、专注的 Apple 生态产品品牌认知。
5. **真实产品画面优先**：
   - 首屏 Hero 采用 **3 张真实产品状态截图层叠展示**（未连接「我的设备」首页 / 已连接经典炫彩棱镜 Mac 桌面与控制中心 / 置顶巡航小窗），后续上线静态官网时可直接替换为真机 `VibeRemote.app` 实拍截图。

---

## 2. 品牌 Logo 定稿：`V-Prism 折射之翼`

### 2.1 三套提案与选型结论
在 Figma `00 · Brand Logo & Identity Proposals` 展板中对比了 3 套 Apple 生态级矢量方案：
- **⭐ 方案 A · `V-Prism` 折射之翼（定稿并已全量落地代码库）**：macOS 连续曲率超椭圆蓝紫→天青平滑渐变底板（`#312E81 → #4F46E5 → #38BDF8`），中央由两片液态玻璃折翼（`68%` 与 `94%` 白度交叠）构成极简几何 **「V」**，象征双 Mac 无缝互联与清晰画质；右上角点缀极光薄荷绿圆点（`#34D399`）代表在线直连（客户端内处于隐私护盾态时切换为珊瑚红）。已完成 `96px Dock` / `64px App` / `36px Nav` / `20px Tab` 四档清晰度验证与浅/深色横版锁字组合。
- **方案 B · `Twin-Glass` 双屏（备选存档）**：双磨砂屏幕卡片叠合 + 发光节点桥接。
- **方案 C · `Orbit-V` 星轨（备选存档）**：深空午夜蓝底板 + 立体高光 `V` + 环绕星轨弧线。

### 2.2 代码库资产替换清单（2026-12-05 已完成并验通）

| 应用场景 | 代码路径 | 工程规格 |
|----------|----------|----------|
| **macOS Dock / Finder / DMG 图标** | `flutter/macos/Runner/AppIcon.icns`<br>`res/mac-icon.png` / `res/icon.png` | `1024×1024` RGBA（Apple macOS HIG 标准 824×824 居中超椭圆安全边距 + 柔和投影），经 `iconutil -c icns` 生成全套 10 档 Retina 尺寸（`16px`–`512px@2x`） |
| **macOS 顶部菜单栏托盘图标** | `res/mac-tray-dark-x2.png`（`60×60`）<br>`res/mac-tray-light-x2.png`（`48×48`） | 专绘单色 `V-Prism` 双折翼 + 右上圆点模板图标，适配 `src/tray.rs` `with_icon_as_template(true)` 自动跟随系统明/暗菜单栏 |
| **客户端 UI 品牌徽章** | `flutter/lib/common/vibe_glass/vibe_glass_widgets.dart` | `_VibeBotPainter` 升级为纯矢量 `CustomPaint` 还原 `V-Prism`（保留 `VibeBotBadge` 与 `VibeBotMood` 接口零破坏），零位图依赖 |
| **通用矢量 SVG** | `flutter/assets/icon.svg`<br>`res/logo.svg` | 纯净 `128×128` 矢量 SVG，零多余路径 |
| **iOS / iPadOS AppIcon（生态同步）** | `flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png`（15 档） | 全幅满铺渐变、严格 **24-bit RGB 无 alpha 通道**，满足 Apple App Store Connect / TestFlight 审核规范 |

---

## 3. 门户网站信息架构与交互动效规范

### 3.1 桌面端主站结构（`1440 × 2824 px` · 4 屏极简收口）
1. **极简吸顶导航（`72px`）**：`[V-Prism Logo] VibeRemote` | `体验` · `专注办公` · `安全` | `[下载 macOS 版]`（无 GitHub 链接）。
2. **第 1 屏 · Hero + 3 张真实产品层叠舞台（`951px`）**：
   - 大标题：`远控 Mac，像坐在它面前`；副标题：`专注办公 · 纯净无广`；
   - 主下载按钮：`下载 macOS 版 (.dmg) · 34 MB`（`v1.5.3 · Apple Silicon · macOS 12.3+ · Apple 官方公证`）；
   - **3 张真实产品层叠卡组**：左后（未连接「我的设备」首页）/ 中央前景（已连接经典炫彩棱镜 Mac 桌面 + 多屏页签 + 控制中心）/ 右后（置顶巡航小窗），下方配极简 3 胶囊切换条（`我的设备` · `远控桌面` · `置顶小窗`）。
3. **第 2 屏 · 核心体验（自然滚动驻留 · 5 大场景）**：
   - 左侧 5 组极简用户收益（每组 4 字标题 + 1 句白话）：**字字清晰** / **多屏自在** / **文件快传** / **辅助终端** / **工位安心**；
   - 右侧纯净实景对比与 Figma 导出高保真产品舞台（`exp-file-transfer.webp`、`exp-terminal.webp` 等，通过纯 CSS `position: sticky` 随滚屏自然切换，页面零提示废话）。
4. **第 3 屏 · 产品聚焦边界（`428px`）**：
   - 标题：`只做办公，不做游戏`；
   - 等高双卡明确取舍：**为 Mac 办公而生**（清晰文档 · 多屏协同 · 快捷键透传 · 隐私防窥 · 文件快传） vs **不做游戏串流**（放弃 144Hz 游戏与手柄，换来更稳的办公连接与 34 MB 轻量无广）。
5. **第 4 屏 · 安全徽章 + DMG 下载收口 + 单行页脚（`705px`）**：
   - 4 枚短标签安全图标：`Apple 官方公证` · `端到端加密` · `黑屏静音防窥` · `企业网稳定直连`；
   - 深色高对比下载卡：`立即下载 VibeRemote` + `[下载 macOS 版 (.dmg) 34 MB]` + `VibeRemote-1.5.3-arm64.dmg · macOS 12.3+ · Apple Silicon (M1–M4)`；
   - 单行页脚：`VibeRemote · 专注 Mac 高效远程办公` | `© 2026 VibeRemote`。

### 3.2 纯 CSS 动效交付规范（零重型 JS 依赖）
- **Hero 3 卡扇形层叠 Hover 动效**：
  - 默认态：`perspective(1400px)`，中央卡居中置顶，左右两侧卡 `rotateY(±8deg) scale(0.92)` 退景；
  - 悬停态：利用现代纯 CSS `:has(.card-1:hover)` / `:has(.card-3:hover)` + `cubic-bezier(0.22, 1, 0.36, 1)`，悬停卡片平滑回正并浮升至顶层（`rotateY(0deg) translateY(-14px) scale(1.04); z-index: 30`）配合 `::after` 玻璃扫光，其余两张自动轻度外移退景。
- **移动端适配（`390px`）**：针对手机打开分享链接的用户，除直接下载按钮外额外提供 **「复制链接到 Mac 下载」** 快捷动作。

---

## 4. Figma 节点直达索引（`YTHCJF5Xkb5eRVrMRsLoBE`）

> 页面：`VibeRemote Portal · macOS`（`0:1`）· 含 `VibePortal Tokens`（Light / Dark 双模式变量集合）、22 枚 SVG 图标组件与 6 个变量绑定主组件。

| 区域 / 画板 | 尺寸 | Figma `node-id` | 直达链接 |
|-------------|------|-----------------|----------|
| **Section 00 · Brand Logo & Identity Proposals** | `1560 × 924` | `25:140` | [打开 Section 00](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=25-140) |
| **`B01` · 品牌 Logo 三方案与缩放/锁字验证** | `1440 × 804` | `25:141` | [打开 B01](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=25-141) |
| **Section 01 · Portal Design System & Reusable Kit** | `1560 × 1034` | `4:25` | [打开 Section 01](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=4-25) |
| **Section 02 · 极简办公门户主站（Desktop Light）** | `1560 × 2944` | `21:92` | [打开 Section 02](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=21-92) |
| ├─ **Hero · 3 张真实产品层叠舞台** | `1440 × 951` | `21:117` | [直达 Hero](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=21-117) |
| ├─ **核心体验（自然滚动视口）** | `1440 × 666` | `21:251` | [直达核心体验](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=21-251) |
| ├─ **只做办公，不做游戏** | `1440 × 428` | `21:286` | [直达产品边界](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=21-286) |
| └─ **安全与 macOS DMG 下载收口** | `1440 × 625` | `21:301` | [直达下载区](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=21-301) |
| **Section 03 · 纯 CSS Hover 动效规范 · 深色版 & 移动端** | `1560 × 1209` | `22:54` | [打开 Section 03](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=22-54) |
| **Section 04 · Portal 高保真真机截屏素材（16:10 导出源 · Shot 1–5）** | `5960 × 820` | `34:123` | [打开 Section 04](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=34-123) |
| ├─ **Shot 4 · 双向文件传输（`exp-file-transfer.webp`）** | `1120 × 700` | `41:172` | [直达 Shot 4](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=41-172) |
| └─ **Shot 5 · 远程辅助终端（`exp-terminal.webp`）** | `1120 × 700` | `41:421` | [直达 Shot 5](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=41-421) |

### Portal v3 · Multi-Page Redesign（页面 `56:209` · Tailscale 指南扩展）

| 画板 | 尺寸 | Figma `node-id` | 直达链接 |
|------|------|-----------------|----------|
| **`05` · Tailscale 指南 Desktop Light（`/tailscale.html`）** | `1440 × 2273` | `67:209` | [打开 05 Light](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=67-209) |
| **`05D` · Tailscale 指南 Desktop Dark（`/tailscale.html`）** | `1440 × 2273` | `67:380` | [打开 05D Dark](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=67-380) |
| **`05M` · Tailscale 指南 Mobile 390px（`/tailscale.html`）** | `390 × 968` | `67:551` | [打开 05M Mobile](https://www.figma.com/design/YTHCJF5Xkb5eRVrMRsLoBE/VibeRemote-Portal?node-id=67-551) |
