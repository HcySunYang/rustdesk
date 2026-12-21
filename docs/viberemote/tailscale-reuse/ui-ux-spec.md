# VibeRemote · Tailscale 既有打洞复用与零服务端直连产品形态与 UI/UX 规格书（V1.0）

- **文档状态**：`V1.0 · 正式定稿（遵循 VibeGlass Light/Dark 设计系统与 VibeL10n 双语规范）`
- **视觉基线**：[macos-ui-spec.md](../design/macos-ui-spec.md)（`VibeGlass` 液态磨玻璃令牌 + Light/Dark 双模式）· [i18n-spec.md](../i18n-spec.md)（`VibeL10n` 零硬编码中文）
- **关联文档**：[spec.md](./spec.md) · [research.md](./research.md) · [outline.md](../outline.md) · [../p2p-traversal-spec.md](../p2p-traversal-spec.md)

---

## 1. 产品设计哲学（零配置无感复用、真实透明、绝不欺骗用户）

1. **默认“装了就自动生效，没装完全看不见打扰”**：
   - 未安装 Tailscale 的用户：首页设备卡与 HUD 零额外视觉噪声，仅在「本机设置 → 网络与穿透」折叠展示 1 行轻量说明（`未检测到 Tailscale`）；
   - 已安装并运行 Tailscale 的用户：**无需手输 IP、无需改任何配置**，只要曾连过该 Mac 或处于同一 Tailnet，点击连接即可自动检测并复用已打好的 Direct 洞。
2. **诚实区分「真直连 Direct」与「Tailscale DERP 中继」**：
   - 严禁把 Tailscale 海外 DERP 包装成绿色 `P2P · LAN` 误导用户；
   - 翡翠绿仅授予真正点对点直连（`P2P · Tailscale`）；走 DERP 时明确以琥珀黄展示 `Tailscale · DERP`，并在诊断抽屉写明 DERP 区域码（如 `hkg`）与实测延迟。
3. **主权与离线掌控感**：
   - 当会话完全脱离我方阿里云服务器建立（0 `vr/api`、0 `hbbs`、0 `hbbr`），在网络诊断抽屉给出清晰的 **`零服务端直连`** 绿色徽标，让关注隐私与可控性的开发者一目了然。
4. **高性能零负担**：
   - 所有新增徽标、设置卡、弹窗与诊断行严格遵守 **0 每帧 `BackdropFilter`**、全部词条走 `VibeL10n`（必过 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）。

---

## 2. 完整用户旅程（四大典型场景）

```text
场景 A · 开发者日常跨网（公司 Mac ↔ 家里 Mac，均已开 Tailscale 且已 Direct 打洞）
  用户打开 VibeRemote，点击设备卡「远程桌面」
    ├─► 本地探测器 < 2ms 读到 Tailscale Peer CurAddr 非空（Direct 热洞）
    ├─► 直接向 <peer_ts_ip>:21120 发起 VRTS1 加密握手（0 请求我方服务器）
    ├─► < 200ms 秒出 4:4:4 清晰画面
    └─► 顶部 HUD 显示：🟢 P2P · Tailscale · 60 fps · 14.2 Mbps · 18 ms

场景 B · 公司网 Tailscale 落入海外 DERP（180ms），但 VibeRemote 原生 L5 可打通直连（45ms）
  默认策略「智能复用（推荐）」下：
    ├─► 探测器发现 Tailscale CurAddr 为空，disco 唤醒后仍为 DERP(tok)
    ├─► 拒绝让 DERP 抢跑，由 VibeRemote 原生 L1–L5 胜出（45ms 真直连）
    └─► 诊断抽屉清晰记录：「Tailscale 处于 DERP(tok) · 已自动优先选用原生 P2P」

场景 C · 我方服务器停服维护 / 用户开启「严格走 Tailscale（不走我方服务器）」
  即使网关胶囊显示「私有网关离线」：
    ├─► 星港工作台仍可显示同 Tailnet 在线设备（标注「Tailnet 直连」）
    ├─► 点击设备卡照常直连（走本地钉扎公钥验签 + 既有永久密码/白名单）
    └─► 诊断抽屉展示：「零服务端直连 · 阿里云中继 0 B」

场景 D · 首次手动连接同 Tailnet 里的另一台新 Mac（尚无本地公钥缓存）
  用户输入 Tailscale IP / 点击「同 Tailnet 发现设备」：
    ├─► 弹出 VibeGlass 首次信任安全确认窗（设备名 + Tailscale IP + SHA-256 指纹短码）
    └─► 用户点击「信任并连接」→ 写入本地公钥钉扎缓存，以后永久无感秒连
```

---

## 3. 五大核心界面与交互规格

### 3.1 界面 ① · 远控顶部网络 HUD 徽标升级（`VibeNetworkHud`）

复用既有单行液态玻璃胶囊（[vibe_network_hud.dart](../../../flutter/lib/desktop/widgets/vibe_network_hud.dart)），零新增布局高度，精准映射 3 种 Tailscale 链路态：

| 底层传输标识 | HUD 中文徽标 | HUD 英文徽标 | 状态点颜色 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| `P2P/TS` | **`P2P · Tailscale`** | **`P2P · Tailscale`** | 翡翠绿（`glass.emerald`） | 已复用 Tailscale Direct UDP 洞（或热切升级完成），我方服务器 `0 B` |
| `P2P/TS-Relay` | **`Tailscale · 节点中继`** | **`Tailscale · PeerRelay`** | 青绿（`glass.cyan`） | 走用户同 Tailnet 内的 Peer Relay 节点中继，我方服务器 `0 B` |
| `TS/DERP` | **`Tailscale · DERP`** | **`Tailscale · DERP`** | 琥珀黄（`glass.amber`） | 走 Tailscale DERP 中继，我方服务器 `0 B`；不伪装为 P2P |

- 当会话从我方 `hbbr` 通过 Stage 2 `VRP2` 热切升级至 `P2P/TS` 时，复用既有轻提示胶囊淡出：`已无感切换至 Tailscale 直连 · 已脱离中继` / `Switched seamlessly to Tailscale Direct · Relay bypassed`。

---

### 3.2 界面 ② · 星港工作台设备卡「Tailnet 直连」轻徽标（`VibeHomeWorkbench`）

- 仅当本机 Tailscale 处于 `Running` 且某台设备匹配到在线 Tailnet 节点时，在设备卡状态行右侧追加极简轻量胶囊（高度 `20px`，无每帧模糊）：
  - 对端 `Direct`（已热洞）或可直连：`● Tailnet 直连`（翡翠绿浅底描边）；
  - 当我方私有网关离线但该设备可通过本地缓存 + Tailscale 直连时：设备卡**保持可点击在线态**（不再置灰不可连），徽标显示 `● Tailnet 离线直连`，支持一键连接；
- 在设备列表右上角（仅当本机 Tailscale `Running` 时出现）提供极简刷新图标按钮：**「扫描 Tailnet 设备」**，点击后将同 Tailnet 内运行了 VibeRemote、尚未在账号设备簿中的 Mac 以轻量分组 `同 Tailnet 发现的 Mac` 展示（点击首次连接触发界面 ⑤ TOFU 确认）。

---

### 3.3 界面 ③ · 本机设置「Tailscale 隧道复用」设置卡（`VibeLocalSettingsPanel`）

在星港工作台「本机设置」的「网络与穿透」区域新增一张 `VibeGlass` 设置卡（零 `BackdropFilter`）：

```text
┌──────────────────────────────────────────────────────────────────────┐
│  Tailscale 既有隧道复用                        ● 已运行 · Direct 2 台 │
│  检测到两端已通过 Tailscale 打通直连时，直接复用隧道并绕过我方服务器   │
├──────────────────────────────────────────────────────────────────────┤
│  复用策略                                                            │
│  ┌────────────────┬────────────────────┬──────────────┬───────────┐  │
│  │ 智能复用(推荐)  │ 仅 Direct 真直连   │ 严格走 Tailscale │   关闭   │  │
│  └────────────────┴────────────────────┴──────────────┴───────────┘  │
│  当前说明：同局域网优先雷雳/LAN；跨网优先复用 Tailscale Direct 洞，    │
│           遇到海外高延迟 DERP 时自动让位给原生穿透，避免画质劣化。     │
├──────────────────────────────────────────────────────────────────────┤
│  高级选项（折叠区，默认收起）                                         │
│   · Tailscale 专属监听端口（仅绑定 utun 网卡）         [ 21120 ]     │
│   · 将低延迟 Peer Relay 视为优先复用路径                   [ 开启 ]  │
│   · 允许 Tailscale IPv6 (fd7a::/48) 作为备选直连地址       [ 开启 ]  │
│   · 已信任的 Tailscale 设备缓存（2 台）                 [ 管理 / 清空 ]│
└──────────────────────────────────────────────────────────────────────┘
```

- **策略选中「严格走 Tailscale」时的明示副提示**：
  - 琥珀色轻提示行：`开启后将完全跳过我方信令与中继服务器；若目标 Mac 的 Tailscale 离线，连接会直接报错且不会自动回退至我方中继。`
- **本机未安装 / 未运行 Tailscale 时**：
  - 卡片自动收拢为简洁 2 行状态卡：`未检测到运行中的 Tailscale` + 灰字说明 `在双端 Mac 安装并登录 Tailscale 后，VibeRemote 将自动检测并复用其直连隧道，无需手动配置。`

---

### 3.4 界面 ④ · 远控网络诊断抽屉 Tailscale 专节（`VibeDiagnosticsDrawer`）

点击顶部 HUD 展开的诊断抽屉中，在「NAT 与打洞轨迹」上方（仅检测到 Tailscale 或策略启用时展示）增加紧凑信息块：

- **Tailscale 状态**：`已运行（Standalone LocalAPI）` / `已运行（App Store CLI）` / `仅网卡特征`
- **对端隧道形态**：`Direct UDP（已复用现有打洞）` / `Peer Relay` / `DERP（hkg）`
- **我方服务器消耗**：`0 请求 · 0 B 中继（完全零服务端直连）`（当 `tailscale_zero_server == true` 时翡翠绿高亮）
- **当前策略**：`智能复用` + 快捷跳转「修改策略」
- **安全与隐私**：一键复制脱敏诊断报告时，自动对所有 Tailscale IP、Tailnet 名称做掩码脱敏，绝不导出 `sameuserproof` 或完整公钥原文。

---

### 3.5 界面 ⑤ · 首次无服务器直连 TOFU 安全确认弹窗（`VibeGlassDialogShell`）

仅在 **无历史验签缓存** 且用户主动点击「同 Tailnet 发现设备」或手输 Tailscale IP 首次直连时弹出（日常已登录过同账号的设备完全免弹窗）：

- 标题：`首次通过 Tailscale 直连此设备`
- 展示信息卡：
  - 设备名称（如 `MacBook-Pro`）
  - Tailscale 地址（如 `100.64.0.20:21120`）
  - 设备身份指纹（`Ed25519` SHA-256 短码：`A3F9-7C12-88B0-4E51`，等宽字体）
- 风险说明：`此连接将直接通过 Tailscale 建立端到端加密通道，不经过 VibeRemote 服务器。请确认该设备属于你本人或受信任的 Tailnet 成员。`
- 按钮：`取消` / `信任此指纹并连接`（确认后写入本地钉扎缓存，下次免确认）。
- 若已缓存设备的 `Ed25519` 公钥发生突变（疑似中间人或对端重装）：弹出珊瑚红警告弹窗 **`设备安全指纹已变更`**，默认高亮「取消连接」，严禁静默覆盖。

---

## 4. Figma 设计资产清单（Wave 0 · Task `T0` 交付目标）

延续 `Phase 1L / 1M` 的 **「Figma 先行敲定 → 再编码」** 纪律，已在既有设计稿 `WGLm5izQ0rOEUII8ELFRd2` 页面 `macOS · VibeGlass UI/UX`（`0:1`）`Section 05` 下方 `120px` 落地 **`Section 06 · Tailscale Reuse (T01–T02)`**（100% 绑定 `VibeGlass Semantic` Light/Dark 双模式变量，已完成 4 张 `1440×900` 截图视觉自检并**已获用户视觉签字定稿**）：

| 模块 / 画板 ID | 尺寸 | Figma `node-id` | 直达链接 | 覆盖内容 |
| :--- | :--- | :--- | :--- | :--- |
| **Section 06 · Tailscale Reuse（`T01`–`T02` · `Phase 1N`）** | `3120 × 2060` | `101:1393` | [打开 Section 06](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1393) | `Section 05` 下方 `120px`（`y=15187`），收录 `T01`–`T02` Light/Dark 共 4 块画板 |
| **`T01`（Light）** | `1440 × 900` | `101:1394` | [打开 T01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1394) | 星港工作台「Tailnet 直连」设备卡 + 扫描/同 Tailnet 发现分组 + 网关离线可直连态 + 「本机设置 · Tailscale 既有隧道复用」完整卡片（运行态 / 未安装折叠态 / 严格模式副提示） |
| **`T01-Dark`（Dark）** | `1440 × 900` | `101:1600` | [打开 T01-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=101-1600) | `T01` 深空磨玻璃暗色模式对照（绑定 `VibeGlass Semantic` Dark `4:2`） |
| **`T02`（Light）** | `1440 × 900` | `102:1449` | [打开 T02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=102-1449) | 远控顶部 HUD 3 态标本（`P2P · Tailscale` / `Tailscale · 节点中继` / `Tailscale · DERP`）+ Stage 2 `VRP2` 无感热切 Toast + 诊断抽屉「零服务端直连」专节 + 首次直连 TOFU 确认弹窗 & 公钥指纹变更珊瑚红告警弹窗 |
| **`T02-Dark`（Dark）** | `1440 × 900` | `102:1625` | [打开 T02-Dark](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=102-1625) | `T02` 深空磨玻璃暗色模式对照（含高对比度珊瑚红安全阻断按钮） |
