# VibeRemote · 全端 Pure Liquid Glass V2.1 视觉与交互全面改版规格说明书（macOS + iOS / iPadOS）

> **状态**：`已封板定稿（2027-01-01 · 双端 Figma 设计已全部完成视觉验收，进入工程落地阶段）`
> **Figma 真相源文件**：[VibeRemote (Figma)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote)（`fileKey: WGLm5izQ0rOEUII8ELFRd2`）
> - **macOS V2.1 封板页面**：[`macOS · V2.1 Pure Liquid Glass`](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=138-1473)（`pageId: 138:1473` · 快照 `2439423119819064018`）
> - **iOS & iPadOS V2.1 封板页面**：[`iOS & iPadOS · V2.1 Pure Liquid Glass`](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=155-1473)（`pageId: 155:1473` · 快照 `2439432366333392298`）
> **替代声明**：本规格正式替代 V1.x 紫色/星轨蓝紫视觉体系（[macos-ui-spec.md](./macos-ui-spec.md) 与 [ios/ui-ux-spec.md](../ios/ui-ux-spec.md) 中的旧色板与布局），并承接 [ios/remote-ux-v2-spec.md](../ios/remote-ux-v2-spec.md) 既有的主机原生分辨率、直连输入法与零 `BackdropFilter` 性能铁律。
> **任务排期 SSOT**：[`docs/outline.json`](../../outline.json)（Feature: `pure-liquid-glass-v2-redesign`，任务 `PG-1`–`PG-4`）

---

## 1. 问题定义、视觉基因与硬不变量（Hard Invariants）

### 1.1 为什么要做本次全面改版
V1.x 的「星港极光紫蓝」风格在双端逐渐暴露出三类问题：
1. **视觉疲劳与非原生感**：大面积蓝紫渐变按钮（`#6366F1 → #38BDF8`）、旧亮蓝控件（`#4F7CFF` / `#0071FF`）、多层卡片嵌套与长滚动设置页，在日常 macOS/iOS 环境下显得厚重且缺乏 Apple Pro 级克制质感。
2. **设备辨识效率低**：多台 Mac 仅靠文本和统一抽象图标区分，缺少真实设备壁纸封面提供的瞬时空间辨识度；点击「进入桌面」至首帧视频到达前存在黑屏过渡感。
3. **远控内交互冗余与遮挡**：macOS 端右侧大悬浮球与长展开面板遮挡远程桌面与滚动条；移动端部分内部二级页、键盘及接管弹窗残留旧蓝紫高亮色。

### 1.2 核心视觉基因：「Pure Apple Liquid Glass · 黑曜水晶 × 钛银磨砂」
借鉴 Apple macOS Tahoe / Sequoia 与 iOS 26 液态磨玻璃的通透留白美学，同时在布局骨架、色彩与交互节奏上建立 **VibeRemote 专属差异化辨识度**（绝非 UU 远程模板复刻）：
- **零紫色、零廉价系统亮蓝**：全端主色回归无彩色系——浅色模式采用**熏黑曜石玻璃主钮（`#2C2F36 → #15171C`）+ 微倒角钛银磨砂次钮**；深色与远控暗房模式采用**霜白水晶玻璃主钮（`#FFFFFF → #E5E7EB`）+ 深空黑曜面板**。
- **语义色极度克制**：仅在真实实时状态上使用低干扰语义色：
  - 极光翡翠绿（Light `#059669` / Dark `#34D399`）：设备在线、P2P/Tailnet 直连、权限就绪、守护服务已安装、防窥保护中；
  - 暖琥珀（Light `#B45309` / Dark `#FBBF24`）：设备正在被另一端控制、备用中继提醒、网络波动重连；
  - 珊瑚红（Light `#E11D48` / Dark `#FB7185`）：隐私防窥开启指示（开关/顶栏护盾）、断开/退出/删除/重启等危险动作、错误提示。

### 1.3 色彩与材质令牌契约（Light / Dark / Always-Dark Cinema）

| 令牌语义 | Light（钛银珍珠磨玻璃） | Dark（深空黑曜磨玻璃） | Always-Dark Cinema（iOS 远控暗房） | 用途 |
|---|---|---|---|---|
| `canvasBg` | `#F6F7FB`（iOS `#F4F5F8`） | `#0F1117`（iOS `#0E1015`） | `#000000`（纯黑 OLED） | 窗口 / 页面主底色 |
| `surfaceCard` | `#FFFFFF` | `#161922`（iOS `#171921`） | `#1A1D24`（不透明度 `0.97`） | 内容卡片、设备卡、弹窗主底 |
| `surfaceInset` | `#F8F9FC` / `#ECEEF3` | `#1B1F2B` | `#232630` / `#262934` | 设置分组内嵌槽、键帽、输入框底 |
| `glassSidebar` | `rgba(255,255,255,0.78)` | `rgba(22,25,35,0.90)` | N/A | macOS 悬浮分离侧栏（内嵌 `10px`，`R14`） |
| `glassDock` | `#FFFFFF → #F3F4F8`（`0.84→0.78`） | `#23262E → #16181E`（`0.78→0.84`） | `#0C0E12`（顶线 `rgba(255,255,255,0.10)`） | 浮动磨玻璃指令坞 / 底部固定栏 |
| `primaryCtaBg` | `#2C2F36 → #15171C`（顶边白光 `0.26`） | `#FFFFFF → #E5E7EB`（`0.95→0.90`） | `#FFFFFF → #E5E7EB`（`0.95→0.90`） | 主操作按钮、激活分段、锁定键 |
| `primaryCtaFg` | `#FFFFFF` | `#111318` | `#111318` | 主操作按钮文字与图标 |
| `secondaryBtnBg` | `#FFFFFF → #EFF1F5`（边框 `rgba(0,0,0,0.10)`） | `rgba(255,255,255,0.10)`（边框 `0.16`） | `rgba(255,255,255,0.08)`（边框 `0.12`） | 次级微倒角磨砂玻璃按钮 |
| `switchOnTrack` | `#2B2E35 → #16181D`（白圆钮） | `#E5E7EB`（`#141519` 暗圆钮） | `#E5E7EB`（`#111318` 暗圆钮；防窥用 `#FB7185`） | 原生风格开关开启态 |
| `keycapBg` | `#FFFFFF → #F3F4F6` + `1.5px` 底部厚影 | `#232630` + `1px rgba(255,255,255,0.08)` | `#232630` / `#262934` | macOS 设置页实体白键帽 / iOS 虚拟键盘 |
| `textPrimary` | `#111318`（`#1D1D1F`） | `#F3F4F6` | `#FFFFFF` / `#F3F4F6` | 标题、设备名、主操作 |
| `textSecondary` | `#525866` | `#9CA3AF` | `#9CA3AF` | 副标题、次级元数据 |
| `textMuted` | `#7E8492` | `#6B7280` | `#6B7280` | 辅助说明、占位符 |
| `borderHairline` | `rgba(15,23,42,0.07)` | `rgba(255,255,255,0.09)` | `rgba(255,255,255,0.10)` | 分割线与卡片外框 |

### 1.4 不可妥协的工程硬不变量
1. **零紫色 / 零旧亮蓝回退门禁（P0）**：
   - `VibeGlassTheme` 与全部 macOS/iOS 界面彻底移除 `#6366F1`、`#4F46E5`、`#818CF8`、`#4F7CFF`、`#0071FF` 等旧紫/亮蓝色值；并在 `flutter/test/vibe_legacy_ui_guard_test.dart` 中固化静态色值守卫。
2. **远控 60fps 视频画布零每帧 `BackdropFilter`（P0）**：
   - macOS 远控窗口与 iOS 远控页的视频画布之上，严禁使用每帧重算的高开销 Flutter `BackdropFilter`（继续以分层高透底色 + 顶部微高光边 + 柔投影，或 macOS 原生 `NSMenu` 实现），保持 Metal 零拷贝渲染零掉帧。
3. **iOS 主机原生分辨率不可侵犯（P0）**：
   - 继承 `remote-ux-v2-spec.md`，iOS 远控建连/重连/旋屏/切屏永不自动调用 `sessionChangeResolution`，始终以 `Adaptive` 原样呈现 Mac 屏幕并支持双指捏合无损缩放；远控页强制锁定 Always-Dark Cinema 暗房外观。
4. **设备封面图零隐私泄露（P0）**：
   - 自动采集严格读取 macOS 系统壁纸文件（`NSWorkspace.shared.desktopImageURL(for: NSScreen.main)`），**严禁自动截屏用户桌面窗口内容**；服务端封面读写严格校验 `user_devices` 多租户归属关系。
5. **零新增 FRB & 零改动 `libs/hbb_common`（P0）**：
   - 严禁向 `src/flutter_ffi.rs` 新增 FRB 导出或运行 `flutter_rust_bridge_codegen`；macOS 壁纸读取走既有 `viberemote/host` `MethodChannel`（Swift 原生实现），封面上传/下载走 `vr/api` HTTPS REST 接口。
6. **文案与双语纪律（P0）**：
   - 所有新增/调整文案 100% 走强类型 `VibeL10n` 中英双语（过 `vibe_l10n_guard_test.dart`），严格遵循 `ui-copy-discipline`：零底层架构术语泄露、零 PRD 自我解释；双端统一使用 **`远程帮助`**（替代「快速连接」），移除冗余「调整顺序 / 自定义顺序」按钮，改用长按直接拖拽排序。

---

## 2. 定稿 Figma 画板全量索引（视觉唯一真相源）

> 开发任一任务前，必须先对照下表对应 Figma 节点核对布局比例、留白、字阶与交互态。

### 2.1 macOS 页面：`macOS · V2.1 Pure Liquid Glass`（`pageId: 138:1473`）

| Section | 画板 ID 与内容 | Figma `node-id` | 归属任务 |
|---|---|---|---|
| **01 · Design DNA** | **`S00`** · 零紫色黑曜水晶 × 钛银磨玻璃视觉基因与令牌 | `139:1473` | `PG-2` |
| **02 · Workspace** | **`S01`（Light）** · 悬浮分离侧栏 + `16:10` 真实封面舞台 + 悬浮磨玻璃指令坞 + 极简单行设备信息条（无多余双卡） | `139:1514` | `PG-3` |
| **02 · Workspace** | **`S01-Dark`** · 深空黑曜磨玻璃主页（霜白水晶主按钮） | `139:1737` | `PG-3` |
| **02 · Workspace** | **`S02`** · 远程帮助（非对称双栏：左本机身份与固定密码 + 右 `2×2` 多模式直连 + 最近记录） | `140:1473` | `PG-3` |
| **02 · Workspace** | **`S02b`** · 全部设备总览（4 台 Mac 真实封面缩略图卡片 + 离线减淡层 + 占用断开条 + Tailnet 同网发现） | `140:1765` | `PG-3` |
| **03 · Overlays** | **`S03a`** · 快捷工具磨玻璃弹层（无「自定义顺序」冗余按钮）& **`S03b`** · 顶栏液态玻璃折射菜单（含「更换设备封面」） | `140:2110`（`140:2111` / `140:2422`） | `PG-3` |
| **04 · Settings** | **`S04a`–`S04d`** · macOS Sequoia 左轨分栏独立设置浮窗（常规 / 安全与防窥 / 快捷键实体白键帽 / 网络与直连） | `141:1473` | `PG-3` |
| **05 · Dev Spec** | **`DEV-01`** · 设备封面图工程交付规范卡 | `146:1596` | `PG-1` |
| **06 · In-Session** | **`S06a`** · 一机一窗单行 `42px` 原生附着式多屏 Tab 顶栏 + **`S06b`** · 右上角「控制中心」级联磨玻璃菜单（`画质` 含手动分辨率下拉 + `开发工具` 含查看/复制连接诊断）+ **`S06-TabStrip`** Light/Dark 1:1 规范（含固定槽位 `↗` 零抖动、附着式「全部」Tab、右侧极简 3 格信号+延迟+计时器）+ **`S06c`** 置顶巡航小窗 PiP / 端口转发 / 实时诊断 | `148:1473` | `PG-3` / `RT-1`–`RT-2` |
| **07 · Tools** | **`S07a`** · 双向文件传输窗口 + **`S07b`** · 跨 Mac 键鼠共享拓扑摆位 / 终端 OSC52 授权浮条 / 远控轻聊天浮窗 | `149:1473` | `PG-3` |
| **08 · Global** | **`S08a` / `S08b`** · 封面模糊连接过渡卡 / 等待首帧卡 / 接管确认 / 语义 `msgBox` 4 态 / 4 态磨玻璃 Toast（Light & Dark） | `150:1473` | `PG-2` |
| **09 · Modals** | **`S09`** · 连接密码 / 固定密码强度条 / 短信登录 / 账号中心 / 应用更新 / Tailscale 首次信任指纹 / 多窗关闭确认 / 联系反馈 | `151:1473` | `PG-2` |
| **10 · Menus** | **`S10`** · 文件操作 4 弹窗 / 全站 4 处磨玻璃右键菜单 / macOS 顶部状态栏托盘菜单 | `152:1473` | `PG-2` / `PG-3` |

### 2.2 iOS & iPadOS 页面：`iOS & iPadOS · V2.1 Pure Liquid Glass`（`pageId: 155:1473`）

| Section | 画板 ID 与内容 | Figma `node-id` | 归属任务 |
|---|---|---|---|
| **I-01 · Home** | **`I01` / `I01-Dark`** · 我的设备（主力 Mac 全宽封面大卡一键进入 + 双列封面网格 + 精简离线条 + 3 槽悬浮磨玻璃底栏）· **`I02`** · 通顶沉浸封面详情 + `2×2` Bento 工具 · **`I03`** · 更多工具（无排序按钮，右侧 `≡` 长按直接拖拽排序） | `155:1474` | `PG-4` |
| **I-02 · Tabs** | **`I04`** · 远程帮助（分段模式直连 + 右上角口令码 + 真实小封面最近记录）· **`I05a`** · 我的（Bento 双卡状态概览 + 偏好）· **`I05b`** · 账号中心 Sheet（设备配额 / 免输密码 / 管理员邀请码）· **`I02-Dark`** · 深色通顶详情 | `156:1473` | `PG-4` |
| **I-03 · Remote** | **`I06a`** · 竖屏暗房主视口（悬浮鼠标左右键与右侧滚轮）· **`I06b`** · 操作抽屉 · **`I06c-1 / I06c-2`** · 输入法直连光标与电脑键盘 · **`I06d`** · 横屏 iPhone（`852×393`）与 iPadOS（外接键鼠直通态） | `157:1473` | `PG-4` |
| **I-04 · Tools** | **`I07a`** · 移动端文件传输 · **`I07b`** · 端口转发 + Safari 预览 · **`I07c`** · 纯黑辅助终端（8 键开发控制条）· **`I08a`** · 真实封面模糊连接过渡态 | `158:1473` | `PG-4` |
| **I-05 · Modals** | **`I08b`** · 手机号登录 Sheet / 接管确认 / 深色链路诊断 Sheet / 连接密码 / 4 态移动端磨玻璃 Toast | `158:1639` | `PG-2` / `PG-4` |
| **I-06 · Subpages** | **`I09a`** · 完整内置电脑全键盘（快捷组合条 + 组合键锁定 + 双符号 QWERTY + 霜白 `Enter`）· **`I09b` / `I09c`** · 操作 Sheet 顶部态（含 `指针大小 小/标准/大`）与底部 6 分组列表 · **`I09d`** · 实景 `接管设备` 弹窗 · **`I09-Subpages`** · 全部 6 大二级子页（`画质`/`屏幕`/`外设`/`安全`/`工具`/`更多`）+ `自定义快捷键编辑器` | `163:1473` | `PG-4` |

---

## 3. 设备封面图全栈契约（Device Cover Image · `PG-1`）

### 3.1 三级采集与降级链
1. **L1 · macOS 自动壁纸采集（默认 · 零隐私泄露）**：
   - 被控端 macOS（`flutter/macos/Runner/VibeMacCoverProvider.swift` 注册至既有 `viberemote/host` `MethodChannel`）调用 `NSWorkspace.shared.desktopImageURL(for: NSScreen.main)` 获取当前主屏壁纸文件 URL；
   - 支持常见静态壁纸与 HEIC/Dynamic Wallpaper（通过 `CGImageSource` 读取首帧静态图）；在后台队列等比中心裁剪为 `16:9`（最大 `960 × 540 px`）并编码为 JPEG（质量 `0.78`，硬上限 `≤ 120 KB`，目标 `40–80 KB`）；
   - 按 `source_path + mtime + file_size` 计算本地指纹，再对编码后字节计算 `SHA-256`（`cover_hash`）；仅当 `cover_hash` 与上次成功上报不一致时才调用 `PUT /api/vr/devices/{device_id}/cover?source=auto`，避免心跳重复上传。
   - **安全边界**：壁纸不可读或受沙盒限制（如 macOS 系统受保护动态壁纸目录无读权限）时静默降级至 L3 默认封面，绝不弹系统权限弹窗、绝不退化为截屏用户桌面。
2. **L2 · 用户自定义封面（高优先级）**：
   - macOS（设备菜单 / 顶栏菜单「更换设备封面」）与 iOS（`I02` `⋮` 菜单 / `I03`「更换设备封面」）均支持用户从本地文件/相册挑选图片，前端统一中心裁剪缩放到 `≤ 960×540` JPEG（`≤ 120 KB`）后上传 `PUT /api/vr/devices/{device_id}/cover?source=custom`；
   - 服务端规则：`source=auto` 上报**不得覆盖**已存在的 `source=custom` 记录；用户可调用 `DELETE /api/vr/devices/{device_id}/cover` 清除自定义封面并恢复自动壁纸或默认封面。
3. **L3 · 默认 Pure Liquid Glass 兜底封面**：
   - 未登录、Tailnet 首次发现未绑定设备、或尚未同步过封面时，客户端使用内置纯矢量/静态渐变默认封面（Light 钛银珍珠磨玻璃 / Dark 深空黑曜磨玻璃），保证零白屏与零破碎图。

### 3.2 服务端数据模型与 REST 接口契约（`deploy/api`）
- **Alembic 迁移 `0004_device_covers.py`**（兼容 PostgreSQL 18 生产库 + SQLite 单测库）：
  - 新增独立表 `device_covers`（避免膨胀 `devices` 热点心跳行）：
    - `device_id`: `String(64)` PK（关联 `devices.id`）
    - `cover_hash`: `String(64)` NOT NULL（SHA-256 hex）
    - `cover_source`: `String(16)` NOT NULL（`'auto'` | `'custom'`）
    - `content_type`: `String(32)` NOT NULL（`'image/jpeg'` | `'image/webp'` | `'image/png'`）
    - `size_bytes`: `Integer` NOT NULL（硬上限 `<= 131072`，即 `128 KiB`）
    - `image_bytes`: `LargeBinary` NOT NULL
    - `updated_at`: `BigInteger` NOT NULL
- **API 契约（全部强制 Bearer Token 鉴权 + `user_devices` 多租户归属校验，非本人绑定设备一律 `403`/`404`）**：
  1. **`GET /api/vr/devices`**：每台设备对象新增 3 个可选轻量元数据字段（绝不内联 Base64 二进制）：
     - `cover_hash: str`（无封面为空串 `""`）
     - `cover_source: str`（`""` | `"auto"` | `"custom"`）
     - `cover_updated_at: int`（Unix 秒，无封面为 `0`）
  2. **`PUT /api/vr/devices/{device_id}/cover`**：
     - Query: `source=auto|custom`（默认 `auto`）；Body: 原始图片二进制（`Content-Type: image/jpeg|image/webp|image/png`），服务端严格校验魔数（Magic Bytes）与体积 `1 <= len <= 131072`，拒绝非法格式（`400`）与超限载荷（`413`）；
     - 若库内已有 `cover_source == "custom"` 且本次为 `source == "auto"`，返回 `200 {"status": "skipped_custom_preserved", "cover_hash": existing}`；
     - 否则原子 upsert，返回 `200 {"status": "ok", "cover_hash": ..., "cover_source": ..., "updated_at": ...}`。
  3. **`GET /api/vr/devices/{device_id}/cover`**：
     - 校验用户已绑定该 `device_id`；若无记录返回 `404`；
     - 支持 `ETag: "<cover_hash>"` 与请求头 `If-None-Match` 命中返回 `304 Not Modified`，正常返回二进制图片与 `Cache-Control: private, max-age=86400`。
  4. **`DELETE /api/vr/devices/{device_id}/cover`**：
     - 校验归属后删除封面记录，返回 `200 {"status": "deleted"}`。

### 3.3 客户端共享缓存与 3 处复用契约（`VibeDeviceCoverStore`）
- 新增共享模块 `flutter/lib/common/vibe_device_cover_store.dart`（macOS + iOS 共用）：
  - 内存 LRU + 磁盘缓存目录 `<appSupportDir>/vibe_covers/<device_id>_<hash8>.jpg`；
  - 收到 `/api/vr/devices` 新 `cover_hash` 与本地一致时直接命中磁盘（零网络请求、冷启动秒出图）；`cover_hash` 变化时静默拉取并清理旧文件；`cover_hash == ""` 时立即回退 L3 默认封面。
- **3 处必须复用**：
  1. macOS `S01`/`S01-Dark` 主舞台与 `S02b` 全部设备卡片顶部缩略图；
  2. iOS `I01`/`I01-Dark` 主控大卡与双列封面网格、`I02`/`I02-Dark` 通顶封面舞台、`I04` 最近协助记录缩略图；
  3. 双端点击「进入桌面」至首帧视频到达前的连接过渡态模糊背景（`S08a`/`S08b` & `I08a`），离线设备保留末次封面并叠加 `45%` 磨砂减淡层。

---

## 4. 分端交互与架构重构契约

### 4.1 共享 Pure Liquid Glass V2.1 底座（`PG-2`）
- **`VibeGlassTheme`**（`flutter/lib/common/vibe_glass/vibe_glass_theme.dart`）：
  - 全面替换为 §1.3 零紫色令牌；保留向下兼容属性别名或完成全仓库引用迁移，确保旧紫蓝（`#6366F1`/`#4F46E5`/`#818CF8`/`#4F7CFF`）彻底消失。
- **核心共享组件升级**（`vibe_glass_widgets.dart`, `vibe_glass_dialogs.dart`, `vibe_glass_form_dialogs.dart`, `vibe_takeover_dialogs.dart`, `vibe_glass_menu.dart`, `vibe_glass_chat_overlay.dart`, `common.dart::MyTheme`）：
  - 主按钮升级为熏黑曜石玻璃（Light）/ 霜白水晶玻璃（Dark）；次级按钮升级为微倒角磨砂胶囊；
  - 统一升级连接中 Loading（支持注入设备封面模糊背景）、等待首帧、重连卡片、4 态 `msgBox`、4 态黑曜胶囊 Toast、接管确认弹窗、密码强度条弹窗、文件 4 弹窗、上下文菜单、轻聊天浮窗及 `MyTheme` macOS 基础控件色板；
  - `VibeL10n` 全量更新文案（`快速连接` → `远程帮助`，新增「更换设备封面」「恢复默认封面」「长按拖拽排序」等中英双语键）。

### 4.2 macOS 全端重构（`PG-3`）
1. **主窗口重构（`vibe_home_workbench.dart`）**：
   - 采用 `1020 × 680`（可缩放）窗口比例，移除顶部旧品牌标题栏；左侧为 **`234px` 内嵌 `10px` 悬浮分离磨玻璃侧栏**（顶部红黄绿灯 + 微型黑曜 `V-Prism` 标；`我的 MAC` 直列设备与 `全部设备`；`协同与连接` 下挂 `远程帮助`、`键鼠共享`、`联动作息`；底部单行个人头像 + `权限 3/3 就绪`）。
   - 右侧**设备专属主页（`S01` / `S01-Dark`）**：极简顶栏（设备名 + 芯片标 + `● 在线 · Tailnet 直连` + 右侧 `允许被控` 胶囊与 3 图标玻璃组）+ **`16:10` 真实设备封面主舞台** + 悬浮于封面底部的 **Liquid Glass 指令坞**（`▶ 进入桌面 ⌘1` ｜ `键鼠共享` · `文件` · `终端` · `端口` · `⋯`）+ 下方**单行静默设备信息条**（无多余双卡）。
   - **`远程帮助` 视图（`S02`）**：非对称双栏（左本机 ID 与固定密码卡 + 右 `2×2` 模式直连卡 + 底部最近直连胶囊）。
   - **`全部设备` 视图（`S02b`）**：2 列真实设备封面缩略图卡片 + 占用提示与断开全部 + Tailnet 同网发现条。
   - **浮层菜单（`S03a` / `S03b`）**：快捷工具磨玻璃 Sheet（移除「自定义顺序」按钮，常用工具直接长按拖拽排序）、顶栏与设备上下文液态玻璃菜单（含「更换设备封面」）。
2. **独立左轨分栏「设置」浮窗（`S04a`–`S04d`）**：
   - 将原长滚动 `VibeLocalSettingsPanel` 重构为 **macOS Sequoia 风格左轨分栏设置视图**（左 `194px` 磨玻璃导航轨：`常规` / `安全与防窥` / `快捷键` / `跨 Mac 联动` / `网络与直连`，右 `505px` 柔和分组卡片，配黑曜玻璃开关与实体磨玻璃苹果白键帽；保留 `⌘,` 与托盘「偏好设置…」直达）。
3. **远控会话体验重构（`S06a`–`S06d` · `RT-1`/`RT-2` 升级定稿）**：
   - **一机一窗单行 `42px` 原生附着式多屏 Tab 顶栏**（`vibe_display_tab_bar.dart`）：每台远程 Mac 独立窗口（支持多台设备并行控制，移除历史外层 `28px` Tab 栏）；红黄绿交通灯垂直居中于 `42px` 顶栏 + 友好短设备名（支持右键设备菜单）与可点击护盾态（防窥开启亮珊瑚红）+ 附着圆角屏幕 Tab（所有屏幕 Tab 固定预留 `↗` 拖出槽位，悬停 0px 零抖动）+ 同家族附着式「全部」Tab + `|` 与无框 `+` 扩展虚拟屏 + 右侧极简 3 格动态信号柱 / 等宽延迟 / 计时器（点击展开诊断卡）+ 右上角 `28px` **`控制中心`** 磨玻璃胶囊。
   - **右上角级联「控制中心」菜单**：替代原侧边悬浮球与长展开面板（保留 `⌃⌥G` 热键呼出），支持向左展开二级菜单（`显示屏` / `画质 4:4:4 & 60/30fps & HiDPI & 手动分辨率下拉 & 安全备用中继` / `窗口与小窗 ⌥G` / `声音` / `工位安全护盾` / `键盘与剪贴板` / `开发工具（含查看连接诊断与一键复制诊断摘要）` / `进入全屏幕` / 珊瑚红 `退出远控`），确保远控视频画布零每帧 `BackdropFilter`。
   - **独立工具窗同步去紫精修（`S07a`–`S07b`, `S10`）**：双向文件传输窗口（黑曜主按钮与单色黑曜进度条）、键鼠共享拓扑摆位弹窗、终端 OSC52 浮层通知条、置顶巡航小窗 PiP、端口转发浮层、诊断卡片与状态栏托盘菜单。

### 4.3 iOS & iPadOS 全端重构（`PG-4`）
1. **移动端主壳与 3 槽悬浮液态玻璃底栏**：
   - 底部统一为 **iOS 26 风格悬浮圆角磨玻璃三槽 Tab 栏**：`我的设备` ｜ `远程帮助` ｜ `我的`（零紫蓝，选中态为柔透胶囊 + 炭黑/纯白高对比图标）。
2. **`我的设备` 差异化布局与 `I01` 100% 还原契约（`I01` / `I01-Dark`）**：
   - **顶栏标题行**：`我的设备`（`26sp` 粗体）与同行内联柔绿胶囊 **`N 在线`**（Light 浅翠底 `#059669` 字 / Dark 深翠透底 `#34D399` 字）基线对齐，告别两行冗余计数副标题。
   - **顶部「上次使用」全宽封面大卡（Hero Card）**：
     - 封面全出血承载，**严禁在封面框外下方再额外拼接占用条**破坏卡片比例；
     - 左上角状态胶囊：空闲态为暗玻璃 **`● 在线`**（翡翠点）；被控态自动切换为暖琥珀玻璃 **`● 被控中`**（`#F59E0B` 点 + `rgba(146,64,14,0.78)` 半透琥珀底 + 纯白字）；
     - 右上角仅展示硬件芯片标胶囊（如 `M4 Pro` / `10/10 cores`），移除冗余圆形 `>` 图标；
     - 封面底部内嵌悬浮液态玻璃底条（`radius 18`）：左列主标题（设备名）+ 副标题（空闲态：`上次使用 · 点击卡片看全部工具`，首次未连过时回退 `主力设备 · 点击卡片看全部工具`；被控态：同行内联琥珀色 `<控制端>控制中` + 珊瑚红 **`断开`** 文本操作）；右侧为全圆角药丸 **`▶ 进入`**（`radius 999`）一键直连远程桌面。
   - **2 列真实封面 Bento 网格（`其他在线 Mac`）——严格等高硬不变量**：
     - 每行 2 列卡片以 `IntrinsicHeight` + `CrossAxisAlignment.stretch` 锁定像素级严格等高，**严禁因被控态/断开按钮撑开单侧高度导致左右参差不齐**；
     - 移除窄卡片底部笨重的黑色大按钮与外挂多行 `VibeDeviceControlledStrip`，统一收敛为「`16:10` 真实封面（左上角 `● 在线` 或琥珀 `● 被控中` 胶囊）+ 固定 3 行内容体」：
       - 第 1 行：设备名（单行省略）；
       - 第 2 行：芯片 / 活跃时间（单行省略）；
       - 第 3 行（**固定高度单行底槽**）：空闲态左 **`点按进入`**（柔灰）+ 右 **`›`**；被控态原地替换为左 **琥珀色 `<控制端>控制中`**（单行省略）+ 右 **珊瑚红 `断开`**（加载态原位转轻菊花，零高度变化）；
     - 交互约定：点击卡片进入 `I02` 通顶设备详情（含 `▶ 进入远程桌面`、`2×2` 工具格、封面更换与完整可展开被控会话列表），点击珊瑚红 `断开` 直接弹出断开确认弹窗。
   - **「上次使用 / 上次连接」跨端主设备排序契约（iOS + macOS 单一真相源）**：
     - 在 `VibeDevicesController` 维护持久化本地键 `vibe-device-last-used-ms`（JSON 映射 `{ "<device_id>": <epoch_ms> }`，上限 64 条，复用 `bind.{get,set}LocalFlutterOption`，零新增 FRB，登出与切号时清空）；
     - 任意连接入口（远程桌面 / 文件传输 / 终端 / 端口转发 / macOS KVM）触发时即时调用 `markDeviceUsed(deviceId)` 落盘并重排；老用户升级后尚未显式连接前，自动回退读取 Rust `recentPeersModel` 的最近连接顺序；
     - `VibeDevicesMerger.merge()` 确定性排序优先级：`isSelf` 置后 → `inAddressBook || isFavorite` → **`online` 优先** → **`lastUsedAtMs` 降序** → **`recentPeerRank` 升序** → `displayTitle` 字典序 → `id`；从而确保 iOS 顶部大卡与 macOS 侧栏首位 / 默认选中 / `⌘1` 永远聚焦用户最近使用的在线 Mac。
   - **底部离线精简单行条**：圆角 `18` 玻璃行 + `52×36`（`radius 9`）45% 磨砂减淡小封面 + 设备名 + `离线 · 上次在线 X` + 右侧 `›`。
3. **`设备专属详情` 与 `更多工具`（`I02` / `I02-Dark` / `I03`）**：
   - **通顶沉浸式真实封面舞台**（延伸至灵动岛与状态栏背后 + 悬浮圆玻璃 `<` 与 `⋮`）+ 圆角上浮卡片（熏黑/霜白全宽 `▶ 进入远程桌面` + **`2×2` 磨玻璃 Bento 工具格**）。
   - `更多工具` 移除顶部「调整顺序」按钮，常用工具右侧配双线拖拽把手 **`≡`**，支持长按直接拖拽重排并持久化。
4. **`远程帮助`、`我的` 与 `账号中心`（`I04` / `I05a` / `I05b`）**：
   - `远程帮助`：右上角「口令码」胶囊 + 分段模式选择（`远程桌面 / 文件 / 终端 / 端口`）+ 9 位 ID 输入槽 + 带真实小封面的最近协助记录；
   - `我的`：个人资料卡 + **2 列 Bento 状态概览卡**（`已登录设备 4/32 台` ｜ `系统权限 已就绪`）+ 主题/语言/反馈/关于；
   - `账号中心 Sheet`：全面去紫，保留设备配额、黑曜开关「连接自己的电脑免输密码」、退出其他设备与管理员邀请码管理。
5. **纯暗房远控会话全套重设（`I06a`–`I06d` & `I09a`–`I09d` & `I09-Subpages`）**：
   - 保留 `remote-ux-v2-spec.md` 全部核心引擎与红线，将**所有旧 `#4F7CFF` 亮蓝与紫色高亮**全面替换为纯黑曜 + 霜白水晶磨玻璃：
     - 竖屏主视口（信号微标、悬浮鼠标左右中键与竖向滚轮、底部 4 槽位 `[ ‹ | › ] 切桌面 | 展开所有窗口 | 键盘 | 操作`）；
     - 「操作」Bottom Sheet 顶部态与底部态（翡翠防窥条、横向快捷瓷砖、触控/鼠标分段、显示鼠标按键、灵敏度滑块、**指针大小 `小/标准/大`**、6 行分组列表）及**全部 6 大二级子页**（`画质` / `屏幕` / `外设` / `安全` / `工具` / `更多`）；
     - 统一双模式键盘坞（`输入法` 零文本框直连光标 + `电脑键盘` 含快捷组合条、`组合键` 锁定、双符号全键、霜白 `Enter`、自定义快捷键编辑器）；
     - 横屏 iPhone / iPadOS（外接键鼠直通微标）、移动端文件传输 / 端口转发 / 纯黑终端 / 封面模糊连接过渡态 / 实景接管弹窗 / 短信登录 / 链路诊断 / 4 态 Toast。

---

## 5. 验收基线（Acceptance Baseline）

1. **后端与封面图门禁（`PG-1`）**：
   - `pytest deploy/api/tests/` 全绿（含 `device_covers` Alembic 迁移、多租户越权 `403/404`、魔数/超限 `400/413`、`auto` 不覆盖 `custom`、`ETag/304` 与 `DELETE` 单测）；
   - macOS Swift 编译校验通过，壁纸读取失败静默回退且零截屏行为；Flutter 磁盘缓存与降级单测全绿。
2. **静态守卫与全量单测（`PG-2`–`PG-4`）**：
   - `(cd flutter && flutter analyze --no-pub && flutter test --no-pub)` 全绿；
   - `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`（新增零紫蓝硬编码色值回归检查）全绿；
   - 零每帧 `BackdropFilter` 覆盖远控视频画布。
3. **双端实包编译预检（`PG-3` & `PG-4`）**：
   - macOS：`./scripts/build-macos-dev.sh --release --test` 通过；
   - iOS：`./scripts/build-ios-dev.sh --check` 通过；
   - 若任一任务触及 Rust 核心/渲染敏感面，须按 `AGENTS.md` 执行防劣化跑分并取得 `exit 0`（本轮纯 Flutter UI + Swift 壁纸通道 + `vr/api` 封面接口原则上零 Rust 改动）。

---

## 6. 明确不做项（Explicit Non-Goals）

- **不做**任何 Windows / Linux / Android 适配或旧上游 RustDesk UI 维护；
- **不做**自动截屏用户桌面窗口作为封面（杜绝代码/聊天等隐私泄露）；
- **不做**144Hz 游戏串流、游戏按键映射或云端多图封面相册；
- **不做**任何新增 FRB 导出（不改动 `src/flutter_ffi.rs`）或改动 `libs/hbb_common`；
- **不做**自动修改远程 Mac 物理分辨率（iOS 端严守 Host-Faithful Display）；
- **不保留**多余的「调整顺序 / 自定义顺序」独立按钮或远程设备主页下方的本机设置重复双卡；
- **不在本轮任务中执行**线上 ECS `--apply` 部署、macOS DMG 公证或 TestFlight 上传（待实机验收通过后按 `release` / `testflight-release` 流程独立执行）。

---

## 7. 决策账本（Decision Ledger）

| ID | 锁定决策 | 原因与约束 |
|---|---|---|
| **D1** | 全端采用**零紫色、零通用亮蓝**的 Pure Apple Liquid Glass（Light 熏黑曜石主钮 + 钛银磨砂次钮；Dark 霜白水晶主钮 + 深空黑曜底） | 用户明确拒绝紫色系与 UU 蓝，追求纯粹苹果磨玻璃高级感 |
| **D2** | macOS 与 iOS 布局做**结构级差异化**（macOS 悬浮分离侧栏 + 封面内悬浮玻璃指令坞 + Sequoia 左轨设置；iOS 主控大卡 + 双列封面网格 + 通顶详情 + `2×2` Bento + Bento 我的页） | 保留清爽高级磨玻璃气质的同时彻底跳脱 UU 远程同质化模板 |
| **D3** | macOS 设备专属主页（`S01`）仅保留 `16:10` 真实封面舞台 + 悬浮指令坞 + 单行设备信息条，移除下方多余的「键鼠共享 / 工位防窥」双卡 | 避免与侧栏/指令坞重复，避免将本机设置错放在远程设备页下 |
| **D4** | macOS 远控会话升级为**原生附着式多屏 Tab 顶栏 + 右上角「控制中心」级联磨玻璃菜单** | 消除侧边大悬浮球遮挡，更贴合 macOS 原生体验且严守零 `BackdropFilter` |
| **D5** | 双端文案统一将「快速连接」改为 **`远程帮助`** | 贴合用户直觉且与竞品措辞形成区分 |
| **D6** | 双端「更多工具 / 快捷工具」移除「调整顺序 / 自定义顺序」独立按钮，改用长按直接拖拽排序（配 `≡` 把手） | 减少多余模式切换，遵循 Apple 直接操作直觉 |
| **D7** | 设备封面图采用 **L1 macOS 原生壁纸读取 → L2 自定义上传 → L3 默认磨玻璃** 三级降级链，服务端独立 `device_covers` 表 + 强多租户鉴权 + `ETag` 缓存 | 兼顾零隐私泄露、多端一致辨识度、连接模糊过渡与极低流量开销 |
| **D8** | 远控连接后 iOS 内部全部页面（电脑全键盘、操作 Sheet 顶部/底部态、`指针大小`、6 大二级子页、快捷键编辑器、实景接管弹窗）100% 纳入本轮去紫蓝统一改造 | 确保全产品视觉无缝闭环，避免进入远控后出现割裂的旧蓝紫界面 |
| **D9** | iOS `I01` 2 列 Bento 卡片强制**固定 3 行等高几何 + `IntrinsicHeight` 行锁**，移除窄卡大黑按钮与多行占用条，被控态改用封面左上角琥珀 `● 被控中` 胶囊 + 底行原位 `<控制端>控制中 ｜ 珊瑚红断开`；Hero 大卡被控态同步内嵌悬浮玻璃底条零外挂 | 100% 还原 Figma `I01` 视觉精度，根除被控态撑开单侧卡片导致左右参差不齐的问题 |
| **D10** | 跨端设备主序（iOS 顶部 Hero 大卡 & macOS 侧栏首位/默认选中）统一升级为 **在线优先 →「上次使用 / 上次连接」时间降序**（`vibe-device-last-used-ms` 本地持久化 + `recentPeers` 升级平滑回退），替代原纯字典序 | 避免名称靠前但极少使用的设备长期霸占大面积主控位，贴合日常高频连接直觉 |
