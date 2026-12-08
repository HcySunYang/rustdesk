# VibeRemote（`vr`）阿里云隔离部署留证台账

> **脱敏红线**：本台账仅记录版本 Tag、UTC 时间戳、服务状态、脱敏探活结果与共存项目零影响基线。**严禁写入任何真实公网 IP、阿里云 ECS/RDS/安全组实例 ID、真实主域名、SSH/TLS/RustDesk 私钥、密码或 API Token**（主域统一记为 `<BASE_DOMAIN>`）。

---

## 部署与运维变更流水

| 时间（UTC） | 操作类型 | 镜像标签（Tag） | 验收摘要（脱敏） |
|---|---|---|---|
| `2026-12-03T14:20:10Z` | `prepare-cloud` | — | 幂等完成 `vr.<BASE_DOMAIN>` DNS A 记录、安全组 5 条 `vr` 专属入方向规则（`9443/tcp`、`21115/tcp`、`21116/tcp+udp`、`21117/tcp`）、独立 SSH 密钥、`/opt/vr` 初始化、远端 `hbbs` Ed25519 密钥对与 `acme.sh --dns dns_ali` Let's Encrypt ECC 证书（不占 80 端口）；`YangLao` & `SunnyNest(CIT)` `/health=200` 且宿主机非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-03T14:22:44Z` | `deploy` | `vr-20261203T142126Z` | 首次隔离上线 `vr/{hbbs,hbbr,api,nginx}` 四容器全部 `healthy`（实占总内存 `56.95 MiB / 576 MiB` 上限，宿主机剩余可用内存 `890 MiB`、Swap `0 MiB`）；内网 `/ready=200`、公网 `/health=200`、公网 `/ready=404`；微软中国公司网实测 `TLSv1.3` HTTPS 鉴权/LegacyAb/登出、WSS `/ws/id` & `/ws/relay` `101 Switching Protocols`、TCP `21115–21117` 与 UDP `21116` `RegisterPeer` 双向 Protobuf 全通；`YangLao` & `SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-06T04:08:05Z` | `prepare-portal-cloud` | — | 幂等完成门户独立私有 OSS 桶（`cn-hangzhou` Standard/Private，直连 `HTTP 403`）、最小权限 RAM `vr-portal-publisher`（4 项单桶 OSS + 2 项 CDN 刷新，本地 `0600` profile 且保留原 `current`）、阿里云 CDN 接入 `viberemote.<BASE_DOMAIN>`（私有 OSS 回源、`Range`、`/`→`/index.html` 重写、Brotli/Gzip、TLS 1.2/1.3、HTTP/2、Referer 白名单、`acme.sh --dns dns_ali` ECC 证书零 argv 暴露上传、强制 HTTPS 301）与 Alidns `viberemote` CNAME；`YangLao` / `SunnyNest(CIT)` / `vr` `/health=200` 且既有 ECS 全量 8 容器零变化 |
| `2026-12-06T04:08:45Z` | `portal-publish` | `v1.5.3` (`6887e42fb006…`) | 首次原子上线门户静态站与已公证 `VibeRemote-1.5.3-arm64.dmg`（`35 MB`）：`releases/*` & 5 枚哈希 `assets/*`（`max-age=31536000, immutable`）→ 图标（`86400`）→ `releases/latest.json` & `index.html`（`max-age=60, must-revalidate`）→ 精确刷新 3 URL 至 `Complete`（`TaskId=33965160795`）；端到端实测 HTTP→HTTPS `301`、HTTPS `/` `HTTP 200` / `HTTP/2` / `TLSv1.3` / 命中缓存 `0.65s`、Range `206`、完整 `.dmg` 经 CDN 下载 `3.08 MB/s` 且 `shasum -a 256 -c` + `spctl`（`Notarized Developer ID`）+ `stapler validate` 全通过、Headless Chrome 实测 0 console error / 0 404 / 0 外链、私有 OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` 且 ECS 全容器零变化 |
| `2026-12-06T05:06:30Z` | `portal-cdn-harden` | — | 补齐门户 CDN 防盗刷三道护栏：控制台开启「用量封顶」，CLI 开启全站单请求限速 `limit_rate=5m`（5 MB/s）+ 规则引擎条件 `vr-releases-dmg`（`/releases/*.dmg`）绑定严格 Referer 白名单（`allow_empty=off`）；实测 6 场景全绿（首页无 Referer `200`、官网 Referer 下载 `.dmg` `206`、空/第三方 Referer 下载 `.dmg` `403`、`.sha256` `200`），`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-06T08:20:03Z` | `portal-publish` | `v1.5.4` (`53afc15b72be…`) | 发布开源 `hbbs` 连接修复版 `VibeRemote-1.5.4-arm64.dmg`（`35 MB`，修复登录后 `Failed to secure tcp: deadline has elapsed`、移除 OSS `hbbs` 下 WebRTC 30s 卡死、默认访问模式改为 `both`+`use-both-passwords` 避免新装锁死）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33966498771`），`latest.json=1.5.4`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-06T10:32:32Z` | `portal-publish` | `v1.5.5` (`b7e2cb528f88…`) | 发布 macOS `ScreenCaptureKit`（`SCStream`）视频采集修复版 `VibeRemote-1.5.5-arm64.dmg`（`35 MB`，根治 macOS 27.2.1 废弃 `CGDisplayStream` 导致纯黑屏问题，同步支持单平面 `IOSurface` 读取）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33967189737`），`latest.json=1.5.5`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-06T12:20:49Z` | `portal-publish` | `v1.5.6` (`88cecda77998…`) | 发布桌面画布裁剪与默认视图修复版 `VibeRemote-1.5.6-arm64.dmg`（`35 MB`，`ClipRect` 裁剪画布根治 1:1 移动遮挡顶部多屏标签栏；默认桌面 `view_style=adaptive` 与 `scroll_style=scrollbar` 避免反向追鼠标偏移）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33967711618`），`latest.json=1.5.6`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T02:44:49Z` | `deploy` | `vr-20261207T024325Z` | 滚动更新 `vr` 服务栈（`vr/api` 新增同账号 45s 单次消费连接票据 `POST /api/vr/connect-ticket` & `POST /api/vr/verify-ticket` 及 `/api/currentUser` `device_id` 回填，严格 `device_id` fail-closed 绑定）；4 容器全 `healthy`、内网 `/ready=200`、公网 `/health=200`、公网 `/ready=404`、未鉴权票据接口 `401`、`YangLao`/`SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-07T02:53:01Z` | `portal-publish` | `v1.5.7` (`1fa1282f9b26…`) | 发布同账号免密直连版 `VibeRemote-1.5.7-arm64.dmg`（`35 MB`，同账号受信任设备在 E2EE 通道下通过 `vr/api` 一次性票据免密、免 Accept 秒进桌面，尊重 `ApproveMode::Click` 且未升级/未登录对端优雅回退）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33971968535`），`latest.json=1.5.7`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T03:57:03Z` | `portal-publish` | `v1.5.8` (`d30e59e714f8…`) | 发布流畅度与悬浮球修复版 `VibeRemote-1.5.8-arm64.dmg`（`35 MB`，Apple 默认预设改为「均衡流畅」自动协商 `hevc_videotoolbox` H.265 硬编硬解 60fps / 12 Mbps，修复 macOS `codec_thread_num` 误压成单线程问题，修复连上后内层覆盖层 `Stack` 坍缩导致悬浮球消失/无法点击及鼠标微抖动吞点击问题）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33972369500`），`latest.json=1.5.8`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T06:06:01Z` | `portal-publish` | `v1.5.9` (`2fbac4aaa941…`) | 发布 macOS 液态玻璃双向文件传输重设计版 `VibeRemote-1.5.9-arm64.dmg`（`35 MB`，落地 Figma `M06`/`M06-Dark` 上下分区 50/50 对称双栏浏览器、单行 Finder 面包屑/内联搜索工具栏、语义文件徽章、底部动态传输队列与友好设备名玻璃页签，同步包含已授权被控弹窗静默与本机设备去重）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33973089903`），`latest.json=1.5.9`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T06:45:13Z` | `portal-publish` | `v1.5.10` (`9c221b2a9ea9…`) | 发布纯液态玻璃设置页重构版 `VibeRemote-1.5.10-arm64.dmg`（`35 MB`，彻底移除「高级设置（原版）」与旧版 RustDesk 设置入口，内置 `VibeGlass` 固定密码 / 外观主题 / 界面语言 / 版本信息卡片）并同步上线新版门户官网（新增「文件快传」「辅助终端」交互体验舞台与 Figma 导出的 2 张 WebP 截图，共 5 张 WebP 全数 `< 150 KB`）；Apple Developer ID 公证与装订通过，CDN 精确刷新 `Complete`（`TaskId=33973347267`），`latest.json=1.5.10`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T15:40:00Z` | `deploy` | `vr-20261207T153423Z` | 上线多用户系统与阿里云 PNVS 短信认证后端 `vr/api` v2（SQLAlchemy 2.0 + Alembic 迁移 `vr_prod` PostgreSQL 18 共 8 表，默认 `VR_REGISTRATION_MODE=invite`，下线 `/api/login` 密码登录，L0–L4 防刷 + 滑块 + 硬件 `device_uuid` 归属校验 + 本地 OTP 单次核销）并完成 v1 SQLite `/data/vr.db` 无损备份迁移（`bound_user_devices=2`）；4 容器全 `healthy`（实占 `~82.8 MiB / 576 MiB`，`vr-api-1` `74.44 MiB / 160 MiB`）；公网 `/health=200`、`/ready=404`、`/api/vr/auth/config=200`、`/api/login=403`、`/api/vr/me=401`、`/api/vr/connect-ticket=401`、`/api/vr/admin/invites=401`；`YangLao`/`SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-07T15:41:56Z` | `portal-publish` | `v1.5.11` (`e06c6af3c54c…`) | 发布多用户短信登录与账号中心版 `VibeRemote-1.5.11-arm64.dmg`（`35 MB`，落地 Figma `U01`–`U04` 液态玻璃登录/邀请码/6 格 OTP/滑块验证/新用户引导/账号中心/站长邀请码管理，全面替换 macOS 原生 `loginDialog()`）并同步上线官网《用户协议》（`/legal/terms.html`）与《隐私政策》（`/legal/privacy.html`）；Apple Developer ID 公证与装订通过，CDN 精确刷新 5 URL `Complete`（`TaskId=33976412309`），`/` & `/legal/terms.html` & `/legal/privacy.html` & `/releases/latest.json` (`1.5.11`) 均 `200`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-07T15:51:16Z` | `deploy` | `vr-20261207T154955Z` | 修复线上 PNVS 短信热修：① 将最小权限 RAM 策略 `vr-sms-sender-policy` 升至 `v2`（修正阿里云实际 RAM Action 前缀为 `dypns:SendSmsVerifyCode` & `dypns:CheckSmsVerifyCode`，原 `dypnsapi:` 触发 `403 Forbidden.NoPermission`）；② `deploy/api/app/sms.py` 补齐 `ClientException`（`isv.ValidateFail` 等业务错码转为 `400 INVALID_OTP` 而非 `503`）；实测容器内直连 `dypnsapi.aliyuncs.com` 返回 `isv.ValidateFail` 无异常；4 容器全 `healthy`，`/health=200`、`/ready=404`、`YangLao`/`SunnyNest(CIT)` `/health=200` 且非 `vr` 容器 `4 -> 4` 零变化 |
| `2026-12-08T02:09:46Z` | `portal-publish` | `v1.5.12` (`ff61a1b9697a…`) | 发布品牌深度清理与子窗 VibeGlass 统一版 `VibeRemote-1.5.12-arm64.dmg`（`34 MB`，核心动态库重命名为 `libviberemote_core.dylib`、macOS 通道与菜单/配置目录/服务标签统一迁移至 `viberemote/host` & `com.viberemote.VibeRemote` 且平滑兼容清理旧版 `com.carriez.VibeRemote_*`、全面清理 RustDesk 旧外链/`scam.png`/旧版版权与更新回退、落地来控管理 `--cm` / 远控 / 终端 / 端口转发 / 快捷键页 VibeGlass 顶栏与窗口壳层）；Apple Developer ID 公证与装订通过，CDN 精确刷新 5 URL `Complete`（`TaskId=33979534131`），`/` `200`、`latest.json=1.5.12`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-08T03:15:21Z` | `portal-publish` | `v1.5.13` (`0e9a9ca37226…`) | 发布 App & Portal「联系我们」微信二维码版 `VibeRemote-1.5.13-arm64.dmg`（`34 MB`，macOS 客户端新增 `VibeContactModal` 液态玻璃弹窗并打通侧边栏常驻入口、登录/邀请码门禁直达与本机设置页入口，支持二维码一键保存与错误语义色区分；官网同步上线顶栏/Hero/页脚全站弹窗、底部双栏扫码卡片与移动端保存引导，并扩展 `publish-portal.sh` 校验/上传 `contact-wechat-qr.jpg` `image/jpeg` 与 6 URL CDN 精确刷新）；Apple Developer ID 公证与装订通过，CDN 精确刷新 6 URL `Complete`（`TaskId=33979950305`），`/` `200`、`/contact-wechat-qr.jpg` `200` (`image/jpeg`, `94746 B`)、`latest.json=1.5.13`、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200` |
| `2026-12-08T07:22:00Z` | `portal-publish` | `v1.5.14` (`592e15685a38…`) | 发布 macOS 应用内检查更新与一键自动更新首版 `VibeRemote-1.5.14-arm64.dmg`（`35 MB` / `buildNumber=82`，已固化 `VR_PORTAL_URL`，落地 `src/vibe_updater.rs` 安全检查/流式下载/`codesign -R '=anchor...'` Apple Developer ID 信任锚 + `spctl` 公证校验、双路径免密/提权事务替换与优雅 `SIGTERM` 恢复、`VibeUpdateDialog` & 三大触点及原生菜单栏入口；官网 `releases/latest.json` 升级 V1.1 写入 `buildNumber=82` 与 4 条中文更新亮点）；Apple Developer ID 公证与装订通过，CDN 精确刷新 6 URL `Complete`（`TaskId=33981414888`），`/` `200`、`latest.json=1.5.14+82`（4 条 notes）、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200`（零触碰 ECS） |
| `2026-12-08T07:57:49Z` | `portal-publish` | `v1.5.14` (`592e15685a38…`) | 仅官网静态站更新（复用已公证 `VibeRemote-1.5.14-arm64.dmg` / `buildNumber=82` 及原 4 条更新亮点）：将首屏 3D 卡片与「核心体验」全部替换为 4 张脱敏压缩后的真实 macOS 截图 WebP（`hero-devices` 33 KB、`exp-privacy` 51 KB、`exp-terminal` 59 KB 含 Zsh/CLI 字符画、`exp-file-transfer` 62 KB，彻底清零旧 AI 绘制图），并将「核心体验」升级为桌面端视口居中吸顶（`1920px` 四段均分）滚动切换；CDN 精确刷新 6 URL `Complete`（`TaskId=33981653501`），`/` & 4 枚新 WebP 资产均 `200`（0 旧图引用）、`latest.json=1.5.14+82`（4 条 notes）、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200`（零触碰 ECS） |
| `2026-12-08T12:59:08Z` | `portal-publish` | `v1.5.15` (`079e462563f2…`) | 发布 macOS 全量中英双语国际化（i18n）版 `VibeRemote-1.5.15-arm64.dmg`（`34 MB` / `buildNumber=83`，落地编译期强校验 `VibeL10n` 双语框架与全仓零硬编码中文防回退门禁，修复 `defaultOptionLang` 失配、`GetMaterialApp.locale` 缺失、控制器/更新器缓存文案动态本地化与 macOS 顶部菜单栏全项双语冷启动+运行期幂等同步，并消除重复 `Get.updateLocale()` 触发的多余重装；同步修复 `release-macos-dmg.sh` `codesign -dvv` 管道 SIGPIPE 问题）；Apple Developer ID 公证与装订通过，CDN 精确刷新 6 URL `Complete`（`TaskId=33983429296`），`/` `200`、`latest.json=1.5.15+83`（3 条 notes）、`.dmg` 带 Referer `206` / 无 Referer `403`、OSS 直连 `403`、`YangLao`/`SunnyNest(CIT)`/`vr` `/health=200`（零触碰 ECS） |

---

## 首次上线基线快照（`vr-20261203T142126Z`，2026-12-03）

### 1. `vr` 四容器运行与内存实测

| 容器 | 镜像标签 | 状态 | 实占内存 / 硬上限 |
|---|---|---|---|
| `vr-api-1` | `vr/api:vr-20261203T142126Z` | `healthy` | `39.36 MiB / 128 MiB`（`30.75%`） |
| `vr-hbbs-1` | `vr/hbbs:vr-20261203T142126Z` | `healthy` | `11.09 MiB / 128 MiB`（`8.67%`） |
| `vr-hbbr-1` | `vr/hbbr:vr-20261203T142126Z` | `healthy` | `3.51 MiB / 256 MiB`（`1.37%`） |
| `vr-nginx-1` | `vr/nginx:vr-20261203T142126Z` | `healthy` | `2.99 MiB / 64 MiB`（`4.68%`） |
| **合计** | — | **4/4 healthy** | **`56.95 MiB / 576 MiB`**（宿主机可用物理内存 `890 MiB`，`/opt/vr/data/api/vr.db` 属主 `deploy:deploy` 权限 `0600`） |

### 2. 微软中国公司网端到端实测结果

| 探测项 | 目标（脱敏） | 实测结果 |
|---|---|---|
| 公网健康探针 | `GET https://vr.<BASE_DOMAIN>:9443/health` | `HTTP 200` (`{"status":"ok"}`) |
| 公网就绪封禁 | `GET https://vr.<BASE_DOMAIN>:9443/ready` | `HTTP 404` |
| OIDC 探测 / 注册禁闭 | `/api/login-options` & `/api/register` | `200 []` & `403` |
| 个人账号鉴权闭环 | `login` → `currentUser` → `ab/personal` → `GET /api/ab` → `logout` → `currentUser` | `200` → `200` → `404` → `200` → `200` → `401` |
| WSS 信令与中继升级 | `wss://vr.<BASE_DOMAIN>:9443/ws/id` & `/ws/relay` | `TLSv1.3` · `HTTP/1.1 101 Switching Protocols` |
| 原生 TCP 端口 | `vr.<BASE_DOMAIN>:21115 / 21116 / 21117` | 全部连通（`143.5–152.2 ms`） |
| 原生 UDP 信令 | `vr.<BASE_DOMAIN>:21116/udp` (`RegisterPeer`) | 收到合法 `RegisterPeerResponse`（`145.8 ms`） |

### 3. 共存生产项目零影响核验

| 项目 | 探活结果（上线前 → 上线后） | 容器基线（`Name\|Image\|StartedAt`） |
|---|---|---|
| **`YangLao`** | `https://<BASE_DOMAIN>/health`：`200` → `200` | `yanglao-nginx-1`、`yanglao-backend-1` 100% 零变化 |
| **`SunnyNest (CIT)`** | `https://cit.<BASE_DOMAIN>:8443/health`：`200` → `200` | `cit-nginx-1`、`cit-backend-1` 100% 零变化 |
