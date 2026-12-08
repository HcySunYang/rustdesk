# VibeRemote 门户网站与 macOS 安装包上线方案（Aliyun OSS + CDN）

> **决策状态**：`已选定推荐方案（独立私有 OSS + 阿里云 CDN）· 待执行 Roadmap 1.10c`
> **关联规范**：[portal-ui-spec.md](../design/portal-ui-spec.md)（门户视觉与纯 CSS 动效规范）· [aliyun-resource-spec.md](./aliyun-resource-spec.md)（三项目零侵入隔离合同）· [roadmap.md](../roadmap.md)（`1.10c`）
> **公开 Fork 安全红线**：本文档不含任何真实域名、公网 IP、OSS 桶名后缀、账号 ID 或 AccessKey；所有真实值仅存于被 `.gitignore` 忽略的 `deploy/config.local.env`（权限 `0600`）。

---

## 1. 架构选型决策

### 1.1 最终选定方案：**独立私有 OSS Bucket + 阿里云 CDN（按流量计费 + 用量封顶）**

```text
用户浏览器 (Mac / iPhone)
        │  HTTPS 443 (TLS 1.2/1.3 · 标准无端口号域名)
        ▼
  viberemote.<BASE_DOMAIN>  (DNS CNAME)
        │
        ▼
┌──────────────────────────────────────────────────────────┐
│  阿里云 CDN 边缘节点                                      │
│  · 强制 HTTPS 301 · Brotli/Gzip · Range 分片回源          │
│  · 防盗刷三道护栏：用量封顶 / Referer 防盗链 / 单 IP 限频   │
└─────────────────────────┬────────────────────────────────┘
                          │  私有 Bucket 回源（RAM 最小权限只读角色 · 内网回源）
                          ▼
┌──────────────────────────────────────────────────────────┐
│  独立私有 OSS Bucket（vr-portal-<suffix> · cn-hangzhou）  │
│  · 权限：Private（严禁公网直连，不碰 YangLao 既有 OSS 桶）  │
│  · 存放：index.html / assets/* / releases/*.dmg & .sha256 │
└──────────────────────────────────────────────────────────┘

[完全零触碰] 既有杭州 ECS（YangLao 80/443 · CIT 8443 · vr 9443 & 21115–21117）
```

### 1.2 为什么不挂载到既有杭州 ECS（`vr/nginx:9443`）？
依据 [step01-audit-and-network.md](./step01-audit-and-network.md) 宿主机只读审计事实：
1. **3 Mbps 固定带宽硬瓶颈**：现有 ECS 出网峰值仅 `3 Mbps`（约 `375 KB/s`），单人下载 `34 MB` `.dmg` 需约 **95 秒**且 100% 占满出口带宽，会直接挤占同机 **`YangLao`**、**`SunnyNest (CIT)`** 与 `vr` 远控链路，违背零侵入红线。
2. **端口体验与可达性受限**：宿主机 `80/443` 归属 `YangLao` 严禁触碰，挂 ECS 只能暴露 `:9443` 非标端口 URL；而通过独立子域 CNAME 接入阿里云 CDN，可天然使用标准 **`HTTPS 443`**（且 `<BASE_DOMAIN>` 已完成 ICP 备案，子域可直接继承备案接入中国大陆 CDN 节点）。
3. **故障与安全域解耦**：对外官网/下载域（`viberemote.<BASE_DOMAIN>`）与私有远控网关域（`vr.<BASE_DOMAIN>`）彻底分离，即便门户遭遇异常流量触发用量封顶下线，远控服务与既有生产项目均 **100% 不受影响**。

---

## 2. 阿里云资源隔离与配置清单

| 资源项 | 规划配置（脱敏） | 隔离与合规要求 |
|--------|------------------|----------------|
| **对外门户子域** | `viberemote.<BASE_DOMAIN>`（或 `get.<BASE_DOMAIN>`） | 新增 DNS `CNAME` 指向阿里云 CDN，不修改 `vr.<BASE_DOMAIN>` / `cit.<BASE_DOMAIN>` / `<BASE_DOMAIN>` 既有记录 |
| **OSS Bucket** | 新建 `vr-portal-<suffix>`（华东杭州 `oss-cn-hangzhou`，标准存储） | **严禁复用 `YangLao` 既有 OSS 桶**；读写权限锁定为 **私有（Private）**，关闭公共读与公共写 |
| **CDN 源站与回源** | 源站类型选 `OSS 域名` + 开启「阿里云 OSS 私有 Bucket 回源」 | 同地域内网回源，开启 **Range 回源**（提升 `34 MB` `.dmg` 缓存命中与断点续传体验）及默认首页重写（`/` → `/index.html`） |
| **HTTPS / TLS** | 阿里云免费 DV 证书（或 `acme.sh --dns dns_ali` 推送 ECC 证书） | 开启强制 HTTP→HTTPS `301`、`TLS 1.2/1.3`、`HTTP/2`、`Brotli/Gzip` |
| **RAM 最小权限账号** | 新建专用子账号（如 `vr-portal-publisher`） | 仅授予单一 Bucket（`vr-portal-<suffix>`）读写权限与单一 CDN 域名精确刷新权限，严禁使用主账号 AK |

### 最小权限 RAM 策略模板（脱敏）
```json
{
  "Version": "1",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "oss:PutObject",
        "oss:GetObject",
        "oss:DeleteObject",
        "oss:ListObjects"
      ],
      "Resource": [
        "acs:oss:*:*:vr-portal-<suffix>",
        "acs:oss:*:*:vr-portal-<suffix>/*"
      ]
    },
    {
      "Effect": "Allow",
      "Action": [
        "cdn:RefreshObjectCaches",
        "cdn:DescribeRefreshTasks"
      ],
      "Resource": "*"
    }
  ]
}
```

---

## 3. 防盗刷与成本封顶三道护栏（上线必配 · P0）

面向公网提供 `34 MB` 安装包下载时，必须在 CDN 正式放量前配齐以下 3 道防账单失控护栏：

1. **用量封顶（硬止损）**：
   - 在阿里云 CDN「流量限制 → 用量封顶」中启用 **流量封顶**：
     - 建议初期阈值：**单小时 `5 GB`**（约 150 次 `.dmg` 完整下载）或 **单日 `20 GB`**（约 600 次完整下载）；
     - 触发动作：**自动下线加速域名** + 短信/邮件告警（解封时间可设为 1 天或手动核查后恢复），将极端被刷风险硬封顶在数元以内。
2. **Referer 防盗链 + 单 IP 限频**：
   - 对 `/releases/*` 启用 Referer 白名单（允许 `viberemote.<BASE_DOMAIN>`，按实际分享需求决定是否允许空 Referer）并配置单 IP QPS 限流，防止外部下载站盗链。
3. **计费与资源包优化**：
   - 计费模式选 **按流量计费**（适合波峰明显的中小官网）；
   - 按需购买 100 GB 中国大陆 CDN 下行流量包（约十几元/年，可支撑 ~3,000 次 `34 MB` 下载），并保持首页极简资产数量（单页 HTML + 合并 CSS + 压缩 WebP 截图 + 1 年强缓存），将独立计费的「静态 HTTPS 请求数」压至接近零。

---

## 4. 对象存储目录、缓存与原子发版规范

### 4.1 Bucket 目录与缓存头（Cache-Control）

```text
oss://vr-portal-<suffix>/
├── index.html                             # Cache-Control: public, max-age=60, must-revalidate
├── assets/                                # 带 content-hash（style.<hash>.css / hero-*.webp / logo.svg）
│   └── ...                                # Cache-Control: public, max-age=31536000, immutable
└── releases/
    ├── latest.json                        # Cache-Control: public, max-age=60, must-revalidate
    ├── VibeRemote-1.5.3-arm64.dmg         # Cache-Control: public, max-age=31536000, immutable
    └── VibeRemote-1.5.3-arm64.dmg.sha256  # Cache-Control: public, max-age=31536000, immutable
```

> **版本不可变铁律**：严禁使用覆盖写文件名（如 `VibeRemote-latest.dmg`）。每个正式版固定以 `VibeRemote-<version>-arm64.dmg` 落盘，彻底杜绝 CDN 缓存撕裂（下到旧包却校验新 `.sha256`）并让旧版本永久可秒级回滚。

### 4.2 原子发版顺序与脚本契约（`deploy/publish-portal.sh`）
后续 `1.10c` 落地发布脚本须满足以下契约：
- **默认 `--dry-run`**：不带 `--apply` 仅校验本地构建产物（`index.html`、WebP 大小、`.dmg` 与 `.sha256` 匹配、本地 `spctl` 公证状态）并打印将执行的上传/刷新计划，不改动任何云端状态；
- **`--apply` 原子顺序**：
  1. 校验 `.dmg` 与 `.sha256` 一致性及 `Notarized Developer ID` 签名；
  2. 先上传不可变的 `releases/VibeRemote-<ver>-arm64.dmg(.sha256)` 与 `assets/*`（线上旧页面完全不受影响）；
  3. 再上传 `index.html` 与 `releases/latest.json`；
  4. 调用阿里云 CDN 仅精确刷新 `https://viberemote.<BASE_DOMAIN>/`、`.../index.html` 与 `.../releases/latest.json`；
  5. 将脱敏发布记录追加至 [deployment-log.md](./deployment-log.md)。
- **回滚**：修改 `index.html` / `latest.json` 指向已存在的上一版本号 `.dmg` 并刷新上述 3 个短缓存 URL，10 秒内回滚完成。
- **应用内自动更新复用约定（`v1.2+`）**：`releases/latest.json` 同时作为 macOS 客户端应用内检查更新的单一真相源，向后兼容扩展 `buildNumber` 与可选 `releaseNotes` 字段；客户端下载 `/releases/*.dmg` 时显式携带官网 `Referer` 以兼容既有 CDN 严格防盗链策略，无需放宽云端规则（完整规格见 [auto-update-spec.md](../auto-update-spec.md)）。

---

## 5. 研发技术栈与目录结构（`portal/`）

> **选型原则（KISS + 极致首屏性能 + 极低 CDN 请求费）**：本门户是 4 屏高质感静态官网，**不引入 React / Next.js / Tailwind 等重型运行时框架**，直接采用 **Vite + TypeScript + 原生现代 CSS**，构建产物为纯静态文件（首屏 JS `< 10 KB` gzipped、LCP `< 1.0s`），天然产出带 content-hash 的不可变资产完美契合 OSS + CDN 长缓存策略。

### 5.1 具体技术栈锁定

| 层级 | 技术选型 | 选型理由 |
|------|----------|----------|
| **构建工具** | **Vite 6** + **TypeScript 5**（strict 模式） | 极速本地 HMR 开发、`tsc --noEmit` 类型守门、一键产出带 content-hash 的纯静态 `portal/dist/` |
| **样式系统** | **原生现代 CSS**（CSS Custom Properties + `@media (prefers-color-scheme: dark)` + `:has()` + `position: sticky`） | 1:1 映射 Figma `VibePortal Tokens`（Light / Dark 双模式零闪烁切换）；零第三方样式库体积；支持 `@media (prefers-reduced-motion: reduce)` 降级 |
| **字体排印** | Apple 原生系统字体栈：`"SF Pro Display", "PingFang SC", -apple-system, BlinkMacSystemFont, sans-serif` + `"SF Mono", ui-monospace, monospace` | **零海外 Google Fonts 外链依赖**，国内访问秒开且 100% 契合 macOS 原生质感 |
| **动效与交互** | ① Hero 3 卡扇形 Hover：**纯 CSS** `perspective(1400px)` + `:has(.hero-card:hover)` + 玻璃扫光 `::after`<br>② 核心体验滚屏切换：**CSS `position: sticky`** + 轻量 `IntersectionObserver`（~30 行 TS，**禁引 GSAP/Lenis 等重型滚动劫持库**）<br>③ 移动端适配：UA 检测展示「复制下载链接到 Mac」剪贴板交互 | 60fps 硬件合成、零滚动卡顿、零第三方依赖 |
| **视觉素材** | 品牌 Logo 复用 `res/logo.svg` 内联 SVG + `favicon.svg` / `apple-touch-icon.png`；UI 图标采用内联 Lucide SVG；Hero 3 张真机截图使用 **WebP**（`2x` Retina，单张 `< 150 KB`，显式 `width`/`height` 防 CLS，中心前景加 `fetchpriority="high"`） | 极简请求数，大幅降低 CDN 静态 HTTPS 请求计费 |
| **版本元数据** | 静态构建期内置默认版本（无 JS 亦可点击下载），运行时可选拉取 `/releases/latest.json` 动态刷新版本号与体积 | 渐进增强，下载主链路永不因 JS 异常失效 |
| **发布工具链** | Bash（`deploy/publish-portal.sh`）+ 阿里云官方 `ossutil` + `aliyun` CLI（CDN 精确刷新），配置只读 `deploy/config.local.env`（`0600`） | 复用仓库现有 `deploy/` 安全隔离与 `--dry-run` / `--apply` 纪律 |

### 5.2 仓库目录规划

```text
portal/                                    # 独立静态门户源码目录（与 flutter/、src/ 完全解耦）
├── package.json                           # scripts: dev / build / preview / typecheck / check
├── tsconfig.json
├── vite.config.ts                         # base: '/', outDir: 'dist', 静态资产 hash 命名
├── index.html                             # 4 屏极简语义化 HTML + Open Graph + 内联 V-Prism Favicon
├── public/
│   └── favicon.svg                        # V-Prism 矢量图标
└── src/
    ├── main.ts                            # 轻量交互：Hero 胶囊切卡 / IntersectionObserver 滚屏态 / latest.json / 移动端复制链接
    ├── styles/
    │   ├── tokens.css                     # Light / Dark 双模式 CSS 变量（对齐 Figma VibePortal Tokens）
    │   ├── layout.css                     # 4 屏排版与 390px 移动端响应式
    │   └── motion.css                     # 纯 CSS :has() 3D 扇形 Hover + 玻璃扫光 + position: sticky + reduced-motion
    └── assets/
        └── shots/                         # 3 张脱敏真机 WebP 实拍图（未连接设备页 / 已连接桌面 / 置顶小窗）
```

---

## 6. Agent 端到端研发到部署执行步骤（Outline · `Step P1`–`Step P7`）

> **给执行 Agent 的统一指令**：按 `P1 → P7` 顺序推进；严格遵守 [portal-ui-spec.md](../design/portal-ui-spec.md)（零代码画面、零 GitHub/RustDesk 外链、零「向下滚动」类废话提示、明确「只做办公，不做游戏」）与 `.github/instructions/security.instructions.md`（零敏感信息入库、零触碰 `YangLao` / `SunnyNest(CIT)` / 现有 ECS）。凡涉及云端写操作（`--apply`）须经用户明确批准。

### Step P1 · 产出新版 `.dmg` 与采集 3 张脱敏真机素材
- **负责角色**：`VibeRemote Senior Client Engineer`（+ 人工真机截屏闸门）
- **核心任务**：
  1. 确认 `V-Prism` 新 Logo 已编入正式包：经用户批准运行 `./deploy/release-macos-dmg.sh --apply`，产出带新图标的公证安装包 `deploy/out/VibeRemote-<ver>-arm64.dmg` 与 `.sha256`，复验 `spctl` 为 `Notarized Developer ID`；
  2. 在真机 Mac 启动新版 `VibeRemote.app`，采集 3 张高质量无隐私信息截图并压缩为 WebP 放入 `portal/src/assets/shots/`（单张 `< 150 KB`）：
     - `hero-devices.webp`：未连接态「我的设备」首页（脱敏设备 ID）；
     - `hero-connected.webp`：已连接态远控窗口（多屏顶栏 + 经典 Mac 桌面 + 悬浮控制中心，**禁止出现代码/IDE**）；
     - `hero-pip.webp`：置顶巡航小窗模式。
- **验收标准**：3 张 WebP 清晰无私密信息；`.dmg` 与 `.sha256` 校验通过。

### Step P2 · 初始化 `portal/` 静态工程与设计令牌层
- **负责角色**：`VibeRemote Senior Client Engineer`
- **核心任务**：
  1. 脚手架初始化 `portal/`（Vite 6 + TypeScript 5 + 原生 CSS），配置 `npm run dev` / `typecheck` / `build` / `check`；
  2. 将 Figma `VibePortal Tokens`（Light / Dark）1:1 写入 `src/styles/tokens.css`，从 `res/logo.svg` 生成 `public/favicon.svg` 与 `apple-touch-icon.png`；
  3. 确保 `portal/dist/` 与 `portal/node_modules/` 加入 `.gitignore`。
- **验收标准**：`npm run typecheck && npm run build` 0 错误通过。

### Step P3 · 4 屏极简页面与纯 CSS 动效研发
- **负责角色**：`VibeRemote Senior Client Engineer`
- **核心任务**：
  1. 对照 Figma `Section 02`（`1440×2824`）与 `Section 03`（Dark + `390px` Mobile）实现完整 4 屏页面：
     - **Nav**：极简吸顶导航（`V-Prism` Logo + `体验 / 专注办公 / 安全` + `下载 macOS 版`）；
     - **Hero**：`远控 Mac，像坐在它面前` + `专注办公 · 纯净无广` + 主下载 CTA + 3 卡 3D 扇形层叠舞台（纯 CSS `:has()` Hover 浮升回正 + 玻璃扫光 + 底部 3 胶囊点击切卡）；
     - **核心体验**：左侧 `字字清晰 / 多屏自在 / 工位安心` + 右侧 `position: sticky` 视口 + `IntersectionObserver` 自然切换（**零滚动提示文字**）；
     - **产品边界**：`只做办公，不做游戏` 双卡等高对比；
     - **安全与下载 + 页脚**：4 枚极简安全徽章 + 深色下载收口卡 + 单行极简页脚；
  2. 实现下载链路渐进增强（HTML 默认指向最新正式 `.dmg` 相对路径 + 运行时读取 `/releases/latest.json`）与移动端「复制链接到 Mac 下载」交互；
  3. 配置 `prefers-reduced-motion` 无障碍降级与键盘 `focus-visible` 焦点环。
- **验收标准**：页面正文扫描 **0 处** `GitHub`、`RustDesk`、代码片段或「向下滚动/sticky」类文案。

### Step P4 · 本地视觉走查、性能与内容红线验收
- **负责角色**：`VibeRemote Senior Client Engineer` + `VibeRemote Architect`（轻量复核）
- **核心任务**：
  1. 启动 `npm run preview`，在桌面 `1440×900`（Light & Dark）与移动 `390×844` 下截图目视验收排版、对比度（正文 ≥ 4.5:1）、3 卡 Hover 动效与滚动切换流畅度；
  2. 核查 `portal/dist/` 产物体积（首屏总传输 `< 500 KB`、JS `< 15 KB` gzipped、0 外部未授权字体/脚本请求、0 console error）；
  3. 确认仓库 diff 零敏感信息、未改动 `src/` / `flutter/` / 既有 ECS 配置。
- **验收标准**：视觉与性能门禁全绿，无阻塞缺陷。

### Step P5 · 阿里云独立私有 OSS + CDN 置备与防盗刷加固（一次性）
- **负责角色**：`VibeRemote Senior Core Engineer`（+ 人工控制台/授权闸门）
- **核心任务**：
  1. 在华东杭州（`oss-cn-hangzhou`）新建独立私有 OSS 桶 `vr-portal-<suffix>`（权限严格 `Private`，绝不碰 `YangLao` 既有桶）；
  2. 新建最小权限 RAM 子账号 `vr-portal-publisher`（套用第 2 节 JSON 策略），将真实 `VR_PORTAL_*` 参数写入本机 gitignored `deploy/config.local.env`（`0600`）；
  3. 在阿里云 CDN 接入加速域名 `viberemote.<BASE_DOMAIN>`：
     - 源站绑定该私有 OSS 桶 + 开启「OSS 私有 Bucket 回源」+ 开启 **Range 回源** + 默认首页重写 `/` → `/index.html`；
     - 绑定 HTTPS 证书 + 强制 HTTP→HTTPS `301` + `TLS 1.2/1.3` + `HTTP/2` + `Brotli/Gzip`；
     - **必配防盗刷三护栏**：用量封顶（单小时 `5 GB` / 单日 `20 GB` 自动下线 + 告警）、`/releases/*` Referer 防盗链与单 IP QPS 限频；
  4. DNS 新增 `viberemote` `CNAME` 指向阿里云 CDN（不触碰 `vr`/`cit`/根域既有记录）。
- **验收标准**：`dig viberemote.<BASE_DOMAIN>` 解析至 CDN；直接访问 OSS 原生域名返回 `403`；`YangLao` / `CIT` / `vr` 既有服务 0 变更。

### Step P6 · 自动化原子发布脚本落地与 `--dry-run` 预检
- **负责角色**：`VibeRemote Senior Core Engineer` + `VibeRemote Architect`（必审）
- **核心任务**：
  1. 在 `deploy/config.local.env.example` 追加脱敏占位项（`VR_PORTAL_DOMAIN`、`VR_PORTAL_OSS_BUCKET`、`VR_PORTAL_OSS_ENDPOINT`、`VR_PORTAL_CDN_DOMAIN`、`VR_PORTAL_DMG_PATH`、`VR_PORTAL_RAM_PROFILE`）；
  2. 编写 `deploy/publish-portal.sh`：
     - 默认 `--dry-run`，仅显式 `--apply` 执行远端上传与刷新；支持 `--rollback <version>`；
     - 内置硬断言：禁止脚本引用 `yanglao`/`cit`/ECS `80/443/8443`；
     - 本地先校验 `portal/dist/index.html`、`.dmg` 与 `.sha256` 一致性及 `spctl` 公证通过；
     - 严格按原子顺序上传：先 `releases/` 与 `assets/`（`max-age=31536000, immutable`）→ 后 `index.html` 与 `releases/latest.json`（`max-age=60`）→ 精确刷新 3 个短缓存 URL；
  3. 通过 `bash -n`、`shellcheck`、`./deploy/publish-portal.sh --dry-run` 与 Architect 评审（0 P0/P1）。
- **验收标准**：`--dry-run` 全绿，零敏感信息入库，Architect 终审 `APPROVE`。

### Step P7 · 正式发布 `--apply`、多网络端到端验收与台账留证
- **负责角色**：`VibeRemote CTO` + `VibeRemote Senior Core Engineer`（+ 人工批准 `--apply` 闸门）
- **核心任务**：
  1. 经用户明确批准执行 `./deploy/publish-portal.sh --apply` 完成首次上线；
  2. 跨网络端到端实测（家庭宽带 / 手机 5G / 公司网络）：
     - `https://viberemote.<BASE_DOMAIN>/` 正常打开（HTTP 200、TLS 1.3、首屏 `< 1.5s`）、3 卡 Hover 与滚屏正常；
     - 点击下载 `VibeRemote-<ver>-arm64.dmg` 流畅满速，本地执行 `shasum -a 256 -c` 与 `spctl -a -vv` 通过；
     - 双项目与远控探针回归：`YangLao`、`SunnyNest (CIT)`、`vr` 的 `/health` 均为 `200` 且 ECS 非 `vr` 与 `vr` 容器零变化；
  3. 将脱敏发布记录（版本号、时间、URL 状态、三探针基线）追加至 [deployment-log.md](./deployment-log.md)，并在 [roadmap.md](../roadmap.md) 将 `1.10c` 更新为 `[x]`。
- **验收标准**：全部上线验收项勾满，对外分发正式可用。

---

## 7. 上线前验收总清单（Launch Checklist）

- [x] **新版 `.dmg` 就绪**：包含新 `V-Prism` Logo 的正式签名公证包已构建，`spctl -a -vv` 返回 `Notarized Developer ID`；
- [x] **真机素材替换**：Hero 3 张层叠图已替换为 `VibeRemote.app` 真机实拍图并转为 WebP（单张 `< 150 KB`，首屏总加载 `~218 KB < 500 KB`）；
- [x] **隔离与安全核验**：
  - [x] 新建 OSS Bucket 权限确认为 `Private`，直接访问 OSS 原生域名返回 `403`；
  - [x] CDN 用量封顶（小时 `5 GB` / 日 `20 GB` 阈值 + 告警通知）已于阿里云 CDN 控制台生效；并已通过 `aliyun cdn` CLI 启用单请求限速 `limit_rate=5m`（5 MB/s）与仅作用于 `/releases/*.dmg` 的条件引擎 Referer 严格白名单（`allow_empty=off`，实测首页无 Referer `200`、官网 Referer 下载 `.dmg` `206`、空/第三方 Referer 盗链 `.dmg` `403`）；
  - [x] 强制 HTTPS 301 与 TLS 1.3 正常；
  - [x] `YangLao`（`https://<BASE_DOMAIN>/health`）、`SunnyNest (CIT)`（`https://cit.<BASE_DOMAIN>:8443/health`）与 `vr`（`https://vr.<BASE_DOMAIN>:9443/health`）均返回 `200` 且 ECS 全部 8 容器零变化；
- [x] **当前网络端到端实测**（*家庭宽带与手机 5G 待顺手点检*）：热缓存首页 `0.65s`、`35 MB` `.dmg` 经 CDN 下载 `3.08 MB/s` 且本地 `shasum -a 256 -c`、`spctl -a -vv` 与 `xcrun stapler validate` 全通过；
- [x] **公开 Fork 防泄密核验**：`git diff` 中 0 真实域名、0 桶名、0 AK/SK、0 公网 IP。
