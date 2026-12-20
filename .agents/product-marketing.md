# Product Marketing Context — VibeRemote

**Document version:** v6
**Last updated:** 2026-12-20

## Product Overview

**One-liner:** 为 Apple 生态开发者打造的 macOS 远程桌面，用 4:4:4 真彩视频流和原生 Mac 手感，把远端 Mac 上的 IDE 与浏览器搬到你眼前。

**What it does:** VibeRemote 基于 RustDesk 核心深度定制，面向在多台 Mac 之间切换进行 Vibe Coding（Cursor / VS Code / Claude Code + 浏览器实时预览与 DevTools 调试）的个人开发者。它提供默认 4:4:4 代码清晰画质、VideoToolbox ↔ Metal 零拷贝硬件管线、多屏独立窗口与 `⌥G` 置顶小窗、全套 Mac 系统快捷键透传、一键端口转发、辅助终端与双向文件快传，并在底层内置全场景 P2P 打洞、弱网 FEC 抗丢包与工位黑屏静音防窥能力。

**Product category:** macOS 远程桌面 / 开发者远控工具（UU 远程的纯净 Apple 生态平替）

**Product type:** macOS 原生桌面客户端（Apple Silicon `arm64`，`macOS 12.3+`，Apple Developer ID 签名公证 `.dmg`，含应用内自动更新）+ 私有/受邀云端信令与设备簿服务

**Business model:** 当前为邀请码内测阶段（通过微信联系作者免费获取内测邀请码；手机号短信验证登录，同账号名下 Mac 设备免手工输 ID/密码直连）。*iOS / iPadOS 端（TestFlight）与 macOS 软件虚拟屏处于后续规划阶段，当前官网仅以已发布的 macOS 版为核心交付。*

---

## Target Audience

**Target segment:** 使用多台 Mac（例如家里 Mac + 公司 Mac / 工作室 Mac Studio）的个人软件工程师、前端/全栈开发者、AI Coding（Vibe Coding）高频使用者。

**Decision-makers:** 开发者本人（个人工具选型，极度看重画面清晰度、快捷键手感、软件干净度与公司工位安全）。

**Primary use case:** 下班回家、通勤前后或跨房间时，从手边的 Mac 远控主力工作 Mac，继续用 Cursor / VS Code / Claude Code 写代码，并直接在远程浏览器里检查页面渲染、拖动 DevTools、调试交互状态。

**Jobs to be done:**
- **完整图形桌面续接 Vibe Coding**：不仅能敲命令，还能像坐在本机前一样切 IDE、看浏览器 UI、拖 DevTools、贴截图给 AI。
- **不卡顿地盯住 AI 生成与构建进度**：AI 写代码或跑构建时，把远程画面缩成置顶小窗挂在屏幕角落，本机继续回消息或查文档，跑完一键切回。
- **在公司工位安全留守主力 Mac**：连上远控时自动黑屏并静音工位扬声器，断开先恢复显示再自动锁屏，下班远程干活不担心工位泄密或突然外放声音。

**Specific scenarios:**
- 家里双屏 Mac 远控公司双屏 Mac：把远程多屏页签拖成两个独立全屏窗口，左屏写代码、右屏开浏览器和 DevTools。
- 在企业复杂网络（对称 NAT / 代理出口）下连回公司 Mac：自动走多级 P2P 打洞与后台无感热切，打通直连省中继流量，受限时自动回退 TLS 1.3 WSS 保障连通。
- 临时只需改一行配置或看本地服务：直接从设备卡片一键开独立远程终端，或把远端 `localhost:3000 / 5173 / 8080` 转发到本机浏览器预览。

---

## Problems & Pain Points

**Core problem:** 现有远程工具要么只适合终端（SSH 看不到真实浏览器和 GUI），要么面向游戏串流或跨平台通用办公，在 Mac-to-Mac 写代码和看网页场景下处处别扭。

**Why alternatives fall short:**
- **纯 SSH / VS Code Remote**：无法操作远程桌面上的浏览器、真实图形界面、桌面端应用或顺手截 UI 图贴给 AI。
- **通用远程软件（ToDesk / 向日葵 / TeamViewer 等）**：默认 4:2:0 色度压缩让代码小字和红绿语法高亮发虚；客户端塞满广告、弹窗、会员诱导与跨平台杂项；企业网下容易卡死在低速中继。
- **UU 远程（Mac 端体验较好的参考竞品）**：偏重游戏串流卖点（144Hz / 手柄 / 游戏库），且 Mac 端存在已知的 `Ctrl+方向键` 等系统快捷键透传限制，缺少面向开发者的端口转发、独立辅助终端与代码向 4:4:4 预设。
- **原生开源 RustDesk**：界面信息密度偏杂，默认配置未针对 macOS 5K Retina、Apple Silicon 零拷贝直渲、Mac 系统快捷键与企业复杂 NAT 打洞做深度调校。

**What it costs them:**
- 看两小时发糊的代码小字眼睛发酸，红蓝 diff 高亮糊成一团。
- 全屏写代码按 `Cmd+Tab` 或 `Ctrl+方向键` 切桌面被本机截走，肌肉记忆频繁被打断。
- 在公司工位远程操作时担心屏幕亮着被人看见，或网页测试音频在空办公室突然外放。

**Emotional tension:** 明明两台都是手感一流的 Mac，一连上远控就变成模糊、粘滞、快捷键失灵、还带广告弹窗的二等体验。

---

## Competitive Landscape

**Direct:** 网易 UU 远程（Mac 端）— 界面和基础流畅度做得不错，但产品重心偏向游戏串流与商业增值，缺少开发者高频的 4:4:4 代码画质优先、端口转发、辅助终端与完整 Mac 快捷键透传。

**Direct:** ToDesk / 向日葵 — 跨平台全能型，广告与付费限速感知强，Mac 原生体验与代码清晰度一般，隐私与纯净度难让开发者放心装在工作 Mac 上。

**Secondary:** SSH / VS Code Remote-SSH — 写代码够轻，但无法查看远程浏览器渲染、DevTools、桌面应用弹窗或做真实图形交互。

**Indirect:** 原生 macOS 屏幕共享（VNC）— 仅适合局域网，跨网/企业网穿透能力弱，缺乏现代低延迟编码、P2P 打洞与工位黑屏静音闭环。

---

## Differentiation

**Key differentiators (100% shipped on macOS):**
1. **4:4:4 真彩代码清晰 + VideoToolbox ↔ Metal 零拷贝硬件管线**：默认 VP9 I444 + 静态高清补帧（静止自动降帧停编省 CPU 和流量），流畅档走 Apple VideoToolbox 硬编解与 Metal 纹理直渲，并支持 5K/6K Retina 智能采集缩放。
2. **Mac ↔ Mac 原生操控手感**：顶部多屏页签可拖出独立窗口、`⌥G` 置顶巡航小窗、`⌃⌥G` 自动贴边悬浮球控制中心、完整系统快捷键透传（含 `Cmd+Tab` / `Cmd+Space` / `Cmd+~` / `Ctrl+方向键`）+ `⌃⌥Esc` 本地逃逸安全阀 + 7 组自定义防冲突热键 + 双向截图/文件剪贴板。
3. **开发提效三件套内建于工作台**：设备卡片一键进入桌面、双向文件传输、多页签独立远程终端，以及一键端口转发（`3000` / `5173` / `8080` 与自定义端口直通本机 `127.0.0.1`）。
4. **全场景 P2P 打洞 + 弱网抗丢包传输**：内置 `L0–L5` 多级打洞（LAN / IPv6 / UPnP / WebRTC ICE / 端口预测 / 单侧对称 NAT 生日攻击）+ 代理 Fake-IP 绕过 + 后台无感热切，配合自适应 KCP-UDP FEC 前向纠错与独立加密高优输入通道（键鼠不受视频帧丢包队头阻塞），同时提供常驻网络 HUD 与链路诊断卡片。
5. **工位安全闭环 + 透明码率流量**：连入可自动黑屏并静音被控端扬声器，断开严格先恢复 Gamma 与音量再自动锁屏，进程异常退出自动兜底还原；`1–100 Mbps` 自定义码率上限 + 实时流量与满载预估透明显示。
6. **跨 Mac 键鼠共享（零视频软件 KVM）**：面向桌面上并排摆放的两台物理 Mac，零视频采集直连（不触发录屏权限与紫色录屏图标），支持双机多屏拓扑拖拽摆位与自定义切出边缘、3px 极光呼吸光带提示焦点、Magic Mouse 原生像素平滑滚动/惯性回弹及双指左右滑动切换全屏应用与桌面（Spaces，兼容 macOS 15–27 方向自动对齐与中途逃逸防卡死）、双方向跨边缘直接拖拽文件扔进对端 App/Chatbox、雷雳 / USB-C 网桥自动优先直连与 Wi-Fi WMM 低抖动优先，切入远端自动隐藏并锁定本机光标，内置 `⌃⌥⌘Esc` 与连按 3 次 `Esc` 四重防锁死兜底。
7. **跨 Mac 联动作息（Desk Sync）**：复用键鼠共享端到端加密长连接，提供三大桌面日常联动——① 离座锁屏联动：按原生 `⌃⌘Q`、Touch ID 或全局热键 `⌃⌥L`，毫秒级联动另一台 Mac 退隐私屏、系统静音并触发原生锁屏，解锁主力机即唤醒旁机亮屏就绪；② 同步午休：双机锁屏静音后 `300 ms` 自动立即熄屏（`pmset displaysleepnow`），插电且电量 `>= 20%` 时按宽限时长保活网络（允许熄屏省电），拔电或低电量自动释放绝不耗干电池；③ 一键会议模式（`⌃⌥M`）：双机同步系统静音并通过苹果官方预签名「快捷指令」显式开启/关闭勿扰模式（无需完全磁盘访问权限、跨不同 Apple ID 同样生效），支持 `30m / 60m` 防忘关倒计时（对端附带断网 `+15s` 本地安全兜底）。三源音频静音仲裁器确保原本已静音的 Mac 永不误开声，另可选配物理有线以太网局域网唤醒（WoL）兜底（默认关闭，MAC 仅存本机受限配置且绝不入日志）。
8. **Tailscale 既有打洞复用与零服务端直连（Phase 1N `T0`–`T5`）**：当两台 Mac 已在同一 Tailscale / Headscale Tailnet 中打通 `Direct` UDP 隧道时，VibeRemote 通过三层只读探测器（Standalone LocalAPI → 开源 `tailscaled` Unix Socket → 白名单 CLI / `utun` 网卡特征，绝不写配置、不申请 Root）自动识别 `Direct` / `PeerRelay` / `DERP`，在 `600 ms` 热洞优先窗内经 `VRTS1`（默认 `21120/udp` 严格仅绑 `utun` IP，物理网卡 `en0` 与 `0.0.0.0` 零监听）建立保留 `KCP (mtu=1160) + VRI1 + VRV1 + VRF1 + 完整 NaCl E2EE` 的零服务端加密直连（0 请求我方信令、0 B 中继流量）；内置本地 Ed25519 公钥钉扎、首次陌生直连 TOFU 指纹确认、公钥突变珊瑚红阻断、同 Tailnet 离线受控扫描（`VRTS1_DISCOVER`，上限 64 节点 / 10s 防抖 / 30s 冷却）、中继态 Stage 2 `VRP2` 无感热切至 `P2P/TS`，以及四档策略（`auto` 智能复用防海外 DERP 抢跑 / `direct_only` / `strict_tailscale` / `off`）与诚实三态网络 HUD（翡翠绿 `P2P · Tailscale` / 青绿 `Tailscale · 节点中继` / 琥珀黄 `Tailscale · DERP`）。

**Why developers choose VibeRemote:** 放弃 Windows / Linux / Android 妥协和游戏串流噱头，把 35 MB 的客户端体积和全部工程精力都花在「两台 Mac 之间清晰、跟手、安全地写代码与调页面」这一件事上。

---

## Objections & Anti-Personas

| Objection | Factual Response |
|---|---|
| 为什么只支持 Apple Silicon（M1–M4）？Intel Mac / Windows 能用吗？ | 当前正式包仅面向 Apple Silicon Mac（`macOS 12.3+`），以便聚焦 Apple 原生 ScreenCaptureKit、VideoToolbox 与 Metal 零拷贝管线；不支持 Windows / Linux / Android。 |
| 怎么才能下载并开始用？内测邀请码麻烦吗？ | 可以直接下载已通过 Apple 官方公证的 `.dmg` 安装包；当前处于内测阶段，新账号登录需要邀请码，扫码加作者微信备注「邀请码」即可获取。 |
| 有没有 iPhone / iPad 客户端？ | 目前优先把 macOS 端打磨扎实，iOS / iPadOS 端（含触控光标、语音发 Prompt 与画中画）处于后续规划中，尚未发布。 |
| 公司网络限制很严，连得上吗？走中继会不会很慢或费流量？ | 优先通过多级 P2P 打洞直连（命中 P2P 时零中继流量），支持中继秒开后在后台无感热切至 P2P；受限企业网自动回退 TLS 1.3 WSS 穿透，也可按需配置自有高带宽备选中继，并随时在 HUD 查看路由与实时流量。 |
| 在公司 Mac 开启黑屏防窥或改 HiDPI 分辨率，断网或强退会不会把屏幕搞坏？ | 不会。分辨率切换、隐私黑屏和工位静音都内置状态快照与异常退出兜底恢复机制；断开锁屏严格遵循「先退出黑屏、恢复显示与音量，再锁定屏幕」的顺序。 |
| 全屏开启快捷键透传后，会不会和 Cursor / VS Code 冲突，或者退不出全屏？ | 系统键透传有独立开关，远控自身的 7 组功能热键全部支持自定义（切屏热键支持清空以避让 IDE），并内置 `⌃⌥Esc` 本地逃逸快捷键，随时释放抓键并退出全屏。 |
| 「联动作息」同步勿扰需要同一个 Apple ID 或完全磁盘访问权限吗？ | 不需要。双机经加密长连接直接同步，跨不同 Apple ID 或企业网同样生效；系统勿扰通过内置的苹果官方预签名「快捷指令」一键添加实现，不索要完全磁盘访问权限，暂不导入快捷指令时双机静音照常生效。 |
| 解锁一台 Mac 时会自动输密码解锁旁机吗？电池供电会不会被保活耗干？ | 绝不存储或回放用户登录密码，解锁本机仅唤醒对端屏幕亮屏就绪（可配合 Apple Watch 自然解锁）；电源保活仅在插电且电量不低于 20% 时按宽限时长生效（允许自然熄屏），拔电或低电量立即自动释放。 |
| 复用 Tailscale 会不会改我的 Tailscale 设置、走海外慢 DERP 或在物理网口暴露端口？ | 都不会。VibeRemote 对 Tailscale 严格只读（绝不执行写命令，未安装时零开销短路）；默认「智能复用」策略精准判别 Direct 与 DERP，遇到海外高延迟 DERP 自动让位给原生打洞；被控端 `21120/udp` 严格仅绑定本机 `utun` IP，`0.0.0.0` 与 `en0` 零监听，且保留完整 NaCl 端到端加密与 Ed25519 公钥钉扎。 |
| 我方服务器维护或断网时，还能通过 Tailscale 直连我的 Mac 吗？支持 Headscale 吗？ | 可以。已钉扎过公钥的设备在网关离线时仍可直接在工作台一键零服务端直连；新 Mac 可点击「扫描 Tailnet 设备」或直接输入 `100.64.x.y` / `*.ts.net`，核对 64 位 SHA-256 指纹完成首次信任（TOFU）即可连入。自建 Headscale 使用官方 Tailscale 客户端 LocalAPI，零额外配置即可兼容。 |

**Anti-persona:**
- 需要 144Hz 高刷玩 3A 游戏、接手柄或虚拟摇杆的玩家；
- 需要跨 Windows / Linux / Android 混合设备远控或陌生人临时远程协助验证码服务的用户；
- 需要多租户企业 IT 批量资产审计后台的组织采购方。

---

## Switching Dynamics

**Push:** 通用远控看代码发虚、满屏广告弹窗、Mac 系统快捷键透传残缺、企业网经常卡死在限速中继、工位不敢放心远程亮屏。

**Pull:** 打开即见自己名下的 Mac 卡片点一下就进；代码和浏览器界面 4:4:4 锐利清晰；多屏拖出独立窗 + `⌥G` 小窗盯 AI 进度；端口转发/终端/文件快传顺手集成；35 MB 轻量公证安装包、纯净无广。

**Habit:** 已经习惯「SSH 写代码 + 切 UU/ToDesk 临时瞄一眼浏览器」的割裂流程，或担心换新工具配置复杂、权限反复重弹。

**Anxiety:** 担心新软件在公司 Mac 上不安全、升级后 macOS 权限反复重弹、黑屏或改分辨率出故障恢复不了、或者内测期网络不稳定。

---

## Customer Language

**How developers describe the problem:**
- "4:2:0 压缩看深色主题红绿代码字全糊了"
- "SSH 写代码没问题，但 Vibe Coding 必须开浏览器看真实样式和 DevTools"
- "全屏按 `Cmd+Tab` 和 `Ctrl+方向键` 老是切回本机桌面，特别出戏"
- "AI 在跑构建的时候想切回本地回微信，又想挂个小窗盯着它什么时候跑完"
- "公司电脑开远控最怕工位亮屏被人看，或者突然响声音社死"
- "跨公司网老是走中继，延迟高还限速"

**Words to use:** Vibe Coding、4:4:4 真彩、代码锐利、IDE 与浏览器预览、多屏独立窗、置顶小窗（`⌥G`）、悬浮控制中心（`⌃⌥G`）、快捷键透传、本地逃逸（`⌃⌥Esc`）、一键端口转发、辅助终端、双栏文件快传、黑屏静音防窥、断开自动锁屏、全场景 P2P 打洞、后台无感热切、FEC 抗丢包、独立输入通道、Apple 官方公证、原生 Apple Silicon。

**Words to avoid (and why):**
- "不是 X，而是 Y" / "不只是 X，更是 Y" / "告别 X，拥抱 Y" — 典型 AI 腔对比套话。
- "无 X、无 Y、无 Z" / "零 X、零 Y、零 Z" 排比 — 典型 AI 否定排比。
- "赋能 / 颠覆 / 革命性 / 一站式 / 全方位 / 极速丝滑 / 行业领先" — 空洞营销形容词，开发者天然反感。
- "已支持 iOS / 手机远控 / 虚拟屏已上线" — 事实不符，上述两项尚未发布。
- 虚构任何数字（如用户数、评分、未实测毫秒数、企业客户 logo）。

**Glossary:**
| Term | Meaning |
|---|---|
| 代码清晰 4:4:4 | 默认画质预设：VP9 I444 全色度采样 + 静态高清补帧，消除代码小字与彩色高亮色边发虚 |
| 置顶巡航小窗 (`⌥G`) | 将远控窗口缩小为可拖拽置顶的画中画小窗，边做本地事边盯远端 AI 生成或构建进度 |
| 星核悬浮球 (`⌃⌥G`) | 贴边半隐的可拖拽控制入口，展开后分组管理窗口、画质码率、快捷键、防窥安全与开发工具 |
| 本地逃逸 (`⌃⌥Esc`) | 全屏系统键透传状态下的本地紧急退出热键，立即退出全屏并归还本机键盘控制权 |
| 后台无感热切 | 先用中继秒开画面，后台完成 P2P 打洞与质量校验后再原子切换至直连，不中断当前窗口与状态 |

---

## Brand Values

**1. 清晰度优先于一切花哨效果**
写代码和看网页时，每一像素的小字、语法高亮和 1px 边框都必须清晰可读。
*Costs us:* 默认开启计算更重的 VP9 4:4:4 真彩模式并单独维护静态补帧与 5K 智能缩放策略，而不是偷懒统一压成糊字的 4:2:0。

**2. 为 Mac 开发者做减法，不向全平台和游戏妥协**
你装在主力 Mac 上的工具应该轻量、干净、遵守 macOS 直觉。
*Costs us:* 主动放弃 Windows / Linux / Android 市场，砍掉 144Hz 游戏串流、手柄映射、广告位和陌生人协助码，拒绝换取短期流量。

**3. 底层链路透明，不藏黑盒**
连的是 P2P 还是中继、RTT 多少、丢包多少、本次用了多少 MB 流量，你随时一眼可见并可手动干预。
*Costs us:* 花额外工程成本做常驻网络 HUD、P2P 拓扑诊断卡片、自定义码率滑块与脱敏报告，把网络真实状态直接交给你。

**4. 工位隐私与系统状态必须可恢复**
远程操控公司 Mac 时，黑屏、静音、改分辨率都不能留下烂摊子。
*Costs us:* 在底层实现 Gamma/CoreAudio/显示模式状态快照、严格先恢复再锁屏时序，以及异常退出的静默还原兜底。

**Where each one is enforced:**
1. `src/server/video_service/static_refresh.rs`, `flutter/lib/common/vibe_quality.dart`, `src/platform/macos_vt_zerocopy.mm`
2. `docs/viberemote/PRD.md` §2.1 & §3.2（明确砍掉非 Apple 平台与游戏模块）；`VibeRemote.app` ~35 MB `.dmg` 体积
3. `flutter/lib/desktop/widgets/vibe_network_hud.dart`, `flutter/lib/desktop/widgets/vibe_p2p_diagnostics_card.dart`
4. `src/privacy_mode/macos.rs`, `src/platform/macos.mm`, `src/server/display_service.rs`, `src/vibe_desk_sync/`

---

## Brand Voice

| Attribute | Means | Doesn't mean | Example line |
|---|---|---|---|
| 克制直接 | 说具体机制、按键、格式和结果，一句话讲清一件事 | 冷冰冰的说明书或堆砌缩写 | 「默认开启 VP9 4:4:4 真彩采样，深色主题里的红绿代码高亮和 1px 表格线依然清晰。」 |
| 开发者同行感 | 用 Apple 开发者真实的日常场景（Cursor、DevTools、`localhost:3000`、`Cmd+Tab`）对话 | 卖弄极客黑话或居高临下 | 「按 `⌥G` 把远程窗口缩成置顶小窗，AI 跑构建时照常在本地回消息。」 |
| 诚实透明 | 写清系统要求、内测邀请制、已上线与未上线边界 | 过度谦虚或自我贬低 | 「当前提供 Apple Silicon macOS 版（`macOS 12.3+`），iOS / iPadOS 端正在规划中。」 |
| 冷静可信 | 讲安全、隐私、网络穿透时给出具体做法，不喊口号 | 夸大"绝对安全""零延迟" | 「断开连接时先复位隐私黑屏与工位音量，再触发 macOS 锁屏。」 |

**Tone by context:**
- **Hero / 官网首页**：利落、有画面感，5 秒说清「是谁、干什么、为什么换用、怎么下载」。
- **技术与安全说明**：具体、可核查，点出协议与系统机制（Apple 公证、NaCl、TLS 1.3、CoreAudio 静音、Gamma 复位）。
- **内测与联系引导**：坦诚友好，直接说明邀请码用途与加微信备注方式，不制造虚假稀缺感。
- **FAQ**：短平快，第一句直接给答案，再补一句原因或操作路径。

**Terms we own:** VibeRemote、V-Prism、星核悬浮球、置顶巡航小窗、代码清晰 4:4:4、后台无感热切。

**Never use (and why):**
- "不是 X，而是 Y" / "告别 X，拥抱 Y" / "无 X、无 Y、无 Z" — AI 生成味太重，伤害开发者信任。
- "黑科技 / 极致丝滑 / 颠覆体验 / 赋能高效办公" — 无信息量营销废话。
- "财务报表.xlsx" 作为核心清晰度示例 — 偏离真实的 Vibe Coding / Mac 开发者定位。

---

## Proof Points

**Verifiable Product Facts (zero fabrication):**
- **客户端版本与形态**：`v1.5.33`，Apple Silicon（M1–M4）原生构建，`.dmg` 安装包约 `35 MB`，要求 `macOS 12.3+`。
- **签名与分发信任**：Apple Developer ID 签名并通过 Apple 官方公证（`Notarized Developer ID`），应用内自动更新执行 SHA-256 + `codesign` + `spctl` 校验，覆盖升级保留系统权限不重弹。
- **视频与渲染管线**：VP9 I444 4:4:4 真彩模式 + 静态高清补帧（静止降帧停编）；VideoToolbox ↔ Metal 零拷贝硬件直渲；5K/6K Retina 智能采集缩放；`1–100 Mbps` 自定义码率与实时流量统计。
- **操控与开发者工作流**：多屏页签 + 拖出独立窗 + HiDPI 自动匹配与还原；`⌥G` 置顶小窗；`⌃⌥G` 悬浮控制中心；`Cmd+Tab` / `Cmd+Space` / `Cmd+~` / `Ctrl+方向键` 系统快捷键透传 + `⌃⌥Esc` 本地逃逸 + 7 组自定义热键；一键端口转发（`3000`/`5173`/`8080` + 自定义）；多页签独立远程终端；双栏拖拽文件快传 + 双向图片/文件剪贴板。
- **跨 Mac 键鼠共享（软件 KVM）**：零视频轻量会话（无需录屏权限）；双机多屏拓扑拖拽摆位与自定义切出边 + 四角防误触死区；3px 极光呼吸光带与焦点切换轻胶囊；Magic Mouse 原生像素级平滑滚动、惯性回弹、一致自然方向与双指左右滑动切换全屏应用/桌面（Spaces，同步支持触控板三/四指 DockSwipe 水平/垂直手势，兼容 macOS 15–27 与逃逸自动取消防卡死）；双方向跨边缘原生文件拖拽（`<=50 MB` 直投 / `>50 MB` 延迟拉取进度浮条）与双向图文/Finder 文件剪贴板；雷雳 `bridge0` 优先直连 + Wi-Fi WMM 低抖动 + 休眠唤醒自愈；切入对端隐藏并锁定本机光标，四重本地防锁死逃逸（`⌃⌥⌘Esc` + 600ms 连按 3 次 `Esc` + 心跳超时 + `Drop`/`atexit`）。
- **跨 Mac 联动作息（Desk Sync）**：复用既有 `NSStatusItem` 菜单栏与 `Carbon` 零权限全局热键（默认 `⌃⌥L` 一键锁全桌、`⌃⌥M` 一键会议模式）及顶部 `34px` 零 `BackdropFilter` 轻胶囊；支持锁一台锁全桌（`dlopen` 运行时真锁屏，0 私有符号硬链接）+ 隐私屏退屏静音无缝衔接零闪响 + 同步午休 `300 ms` 异步立即熄屏（`pmset displaysleepnow`）+ 解锁秒亮旁机（`IOPMAssertionDeclareUserActivity`）；三源音频静音位掩码仲裁器（`PRIVACY | LOCK_SYNC | MEETING`，`was_muted==1` 永不误开声，`Drop`/`atexit` 无锁恢复）；苹果官方预签名 `.shortcut` 一键导入实现幂等勿扰同步（无需完全磁盘访问、跨 Apple ID 生效）+ 发起端定时退出与接收端 `+15s` 断网兜底；插电护电门禁（仅 AC 且电量 `>=20%` 允许 `PreventUserIdleSystemSleep` 宽限保活，拔电/低电量/解锁 100% 释放）；默认关闭的可选物理有线以太网 WoL（3×102B UDP :9 魔术包，同子网交集校验，MAC 仅存 `LocalConfig` 0 日志打印）。
- **网络与安全**：NaCl 端到端加密 + TLS 1.3 WSS；`L0–L5` 多级 P2P 打洞（含单侧对称 NAT 生日攻击与 Fake-IP 绕过）+ 后台无感热切；`VRV1` 帧级 UDP 视频传输 + 自适应 FEC 抗丢包 + 独立加密高优输入通道；工位黑屏防窥 + 自动静音 + 断开先复位再锁屏；简体中文 / English 双语与浅色/深色系统跟随。

**Explicitly NOT claimed (until verified / shipped):**
- 无虚构下载量、日活、评分或企业背书 Logo。
- 无未经公开基准测试的笼统延迟数字（不写 "10ms 极速"）。
- 不宣称 iOS / iPadOS 或 macOS 虚拟屏已上线。

---

## Goals

**Business goal:** 让访问官网的 Apple 开发者在 5 秒内看懂 VibeRemote 是专门解决 Mac 端 Vibe Coding 远控痛点的工具，并顺畅完成「下载 `.dmg` + 扫码获取内测邀请码」闭环。

**Conversion action:**
1. **主转化（Mac 访问）**：点击「下载 macOS 版 (.dmg)」直接下载安装包，并清楚知道如何获取内测邀请码。
2. **辅转化（手机访问 / 尚未拿码）**：手机端一键「复制链接到 Mac 下载」，或直接打开联系弹窗/扫码加作者微信获取内测邀请码。

---

## Learnings
*Decisions and tested lessons. Newest first. Keep it to about 20 active entries.*
| Date | Learning | Evidence | Applies to | Status |
|---|---|---|---|---|
| 2026-12-11 | 官网对外定位应面向所有 Mac 远程办公与专业创作人群（写文档、做表格、设计修图、写代码皆顺手），不窄化为「程序员专用」；首屏 C 位大图与核心体验舞台一律使用脱敏后的真实产品截图（`hero-control-center.webp` 展开液态玻璃控制中心 + `exp-remote-desktop.webp` + `exp-control-center-zoom.webp`），全面展示控制中心内的窗口/巡航小窗、三档画质、5K 缩放、码率流量账本、HiDPI、快捷键透传与双向剪贴板能力。 | 用户评审线上 v3 后明确反馈并提供 5 张实机截图 | Portal positioning, Hero, Experience Stage, `/features.html` | active |
| 2026-12-11 | 官网采用多页架构（`/` 首页 + `/features.html` 全部能力 + `/network.html` 网络与安全 + `/faq.html` 常见问题）；首页严控字数（每张卡片仅短标题 + 一句短语，靠真实界面与微型 UI 图示表达），首屏 3 卡以「高清远控桌面（多屏+4:4:4+悬浮球+HUD）」为居中主视角，完整呈现 VibeRemote 6 大维度产品力而非局限于旧版 3 张图。 | 用户评审 v2 设计稿明确反馈（文字偏密、受旧版 3 卡限制、可拆多页） | Portal IA, Homepage, Sub-pages | active |
| 2026-12-11 | 官网早期采用泛办公「财务预算.xlsx + 专注办公」口径，导致价值主张平庸、与实际开发者产品截图（远程终端跑 Vite `localhost:3000` 端口转发）割裂；需回归真实 Apple 开发者 / Vibe Coding 定位，同时保留现有 `motion.css` 3D 扇形卡片与滚动钉住舞台动效。 | 用户明确反馈（2026-12-11 门户改造需求）与现网 `portal/index.html` 逐段诊断 | Portal homepage, Hero, Experience Stage, Copy | retired |

## Changelog
*Newest first. One line per revision: what changed and why.*
- v6 (2026-12-20) — Added shipped Tailscale tunnel reuse & zero-server direct connection (Phase 1N T0–T5: 3-tier read-only prober, `VRTS1` utun-only listener & Ed25519 PK pinning/TOFU, 4-policy DERP anti-hijack, honest 3-state HUD, `VRTS1_DISCOVER` offline scan, Headscale compatibility) and expanded Portal IA to 5 pages adding `/tailscale.html` + `/tailscale-agent-guide.md`.
- v5 (2026-12-18) — Added shipped Mac-to-Mac Desk Sync (one-key lock all Macs `⌃⌥L`, synced lunch display sleep, Meeting Mode `⌃⌥M` dual mute + Apple-signed Shortcuts DND with auto-end timers, 3-owner audio mute arbiter, AC/battery keep-awake guard, optional wired Ethernet WoL) to differentiation, objections, enforcement, and proof points.
- v4 (2026-12-17) — Added shipped Mac-to-Mac Input Share (Software KVM: zero-video session, multi-display drag layout, cross-edge file drag-and-drop, Thunderbolt bridge direct link, 4-layer anti-lockout) and synced client proof points to v1.5.33.
- v3 (2026-12-11) — Broadened portal external messaging from developer-only to all Mac remote office & pro workflows; replaced Hero/Stage mockups with sanitized real screenshots showcasing the floating Control Center.
- v2 (2026-12-11) — Adopted 4-page portal architecture (`/`, `/features`, `/network`, `/faq`), visual-first low-copy homepage rule, and expanded Hero/showcase to cover full 6-dimension shipped capabilities.
- v1 (2026-12-11) — Initial product marketing context grounded in `PRD.md`, `roadmap.md` (through Phase 1I S5), and existing `portal/` audit.
