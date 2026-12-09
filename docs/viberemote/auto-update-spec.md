# VibeRemote · macOS 应用内检查更新与一键自动更新产品及技术规格书（Production Spec · V1.1）

> **文档状态**：`V1.1 已定稿（新增标题栏常驻更新入口、vr/api 准实时捎带推送与 macOS 原生通知触达）`  
> **适用版本**：VibeRemote macOS v1.2+（起始升级目标自 `v1.5.14+` 起；后续 iOS / iPadOS Phase 2 复用同源元数据引导至 TestFlight）  
> **Figma 视觉设计（已完成 Light & Dark 视觉走查）**：[VibeRemote · Auto Update（页面 `45:1085`）](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=45-1085)  
> **关联基线**：[PRD.md](./PRD.md) · [roadmap.md](./roadmap.md) · [portal-launch-spec.md](./infra/portal-launch-spec.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [macos-ui-spec.md](./design/macos-ui-spec.md)

---

## 1. 背景、核心痛点与方案选型决策

### 1.1 业务痛点
当前每次 VibeRemote macOS 发版后，用户必须在多台 Mac（家里 Mac + 公司 Mac）上重复手动操作：打开官网 → 下载 `.dmg` → 双击挂载 → 拖拽覆盖 `/Applications/VibeRemote.app` → 重新打开应用。特别是当用户在家通过远控操作公司 Mac 时，手动替换操作繁琐且容易中断连接。

### 1.2 核心目标
1. **静默感知 + 一键更新**：启动后与周期性后台静默检查新版本，支持用户随时在应用内一键下载、自动校验、原子安装并自动重启至新版。
2. **双场景无缝体验**：
   - **常见拖拽安装场景**：无 `LaunchDaemon` 且对 `/Applications/VibeRemote.app` 有写权限时，**零系统密码弹窗**完成原子替换与自动重启；
   - **开机自启服务场景（已装 `LaunchDaemon` / `LaunchAgent`）**：走提权事务替换，完整停启后台服务、重写 plist、校验双 IPC Socket 存活并自动重开新版 GUI，失败自动完整回滚。
3. **不丢 macOS 系统权限**：复用固定生产 `Bundle ID` 与 Apple Developer ID 签名公证包，覆盖升级后「屏幕录制 / 辅助功能 / 输入监控」三项 TCC 权限保持不掉。
4. **安全可靠且零侵入云端**：复用既有官网私有 OSS + CDN 的 `/releases/latest.json` 与不可变 `.dmg`，**零改动阿里云 ECS `vr` 栈、零消耗 ECS 带宽与内存、100% 零触碰 `YangLao` 与 `SunnyNest (CIT)`**；严禁向公开 Fork 提交任何真实域名/密钥，严禁新增 FRB 导出函数或重跑 `flutter_rust_bridge_codegen`。

### 1.3 方案选型决策（为什么选择方案 B）

| 维度 | 方案 A：集成 Sparkle 2 | 方案 B：复用 CDN `latest.json` + 增强现有 Rust macOS 事务引擎（✅ 已采纳） | 方案 C：仅提示 + 跳转浏览器下载 |
|---|---|---|---|
| **一键自动更新体验** | 良好 | **优秀**（应用内下载进度、免密快装/提权事务装、自动拉起新版） | 差（仍需手动开 DMG 覆盖） |
| **兼容 `LaunchDaemon`/`LaunchAgent`** | ❌ 冲突严重（不懂 `service --write-plists` 与双 IPC Socket 校验） | ✅ 原生复用并增强 [update.scpt](../../src/platform/privileges_scripts/update.scpt) 事务链路 | 一般 |
| **兼容现有 CDN Referer 护栏** | ⚠️ 默认请求无 Referer 触发 `403`，需改 CDN 或深度侵入委托 | ✅ 零改云端配置，下载请求自带官网 `Referer`（不破坏防外部盗链） | ✅ 无影响 |
| **Apple 公证与构建复杂度** | ❌ 高（需重构 4 个嵌套 XPC/Helper 的 inside-out 签名） | ✅ 零外部二进制依赖，[release-macos-dmg.sh](../../deploy/release-macos-dmg.sh) 仅白名单放行 `VR_PORTAL_URL`，不改动签名公证流程 | ✅ 0 改动 |
| **视觉与远控会话保护** | ❌ AppKit 风格割裂且无视活跃远控会话 | ✅ 100% 统一 `VibeGlass` 风格 + 活跃远控断连提醒 + 隐私屏/HiDPI 优雅复位 | ✅ 无风险 |

> **兜底原则**：方案 C（跳转官网手动下载）保留为任意异常失败时的自动降级按钮，确保极端环境下更新永不死路。

### 1.4 明确非目标（Non-Goals · V1.0）
- ❌ 暂不做 BSDiff / Delta 二进制增量补丁（当前 `.dmg` 仅 `~35 MB`，CDN 下行 `3–5 MB/s` 约 7–12 秒下完，增量包收益远低于复杂度与出错面）。
- ❌ 暂不做无人值守的强制静默重启（严禁在用户写代码或远控会话中途未经同意强杀重启）。
- ❌ 暂不改动 `libs/hbb_common` 子模块，不向 `src/flutter_ffi.rs` 新增 FRB 函数，不改动阿里云 ECS `vr/api` 或 CDN 规则。

---

## 2. 端到端系统架构

```text
┌────────────────────────────────────────────────────────────────────────────┐
│  阿里云官网静态分发（零触碰 ECS / YangLao / SunnyNest(CIT)）                │
│  https://viberemote.<BASE_DOMAIN>                                          │
│    ├── /releases/latest.json          (max-age=60, 无 Referer 限制)         │
│    └── /releases/VibeRemote-X.Y.Z-arm64.dmg (immutable, 严格官网 Referer)   │
└───────────────────────────┬───────────────────────────────▲────────────────┘
                            │ ① GET latest.json (HTTPS)     │ ② GET .dmg (HTTPS + 官网 Referer)
                            ▼                               │    流式限额落盘 + SHA-256 校验
┌───────────────────────────────────────────────────────────┴────────────────┐
│  VibeRemote macOS 客户端                                                    │
│  ┌───────────────────────────────────┐   mainSetCommon / push_global_event │
│  │ Flutter UI (`VibeGlass` 液态玻璃)  │ ◄─────────────────────────────────► │
│  │ - VibeUpdateController (状态机)    │   (严格 0 新增 FRB 导出函数)         │
│  │ - 侧栏微光红点 & 轻量更新条         │                                     │
│  │ - 本机设置版本行「检查更新」        │  ┌────────────────────────────────┐ │
│  │ - 原生菜单栏「检查更新…」           │  │ Rust Core (`src/vibe_updater`) │ │
│  │ - VibeUpdateDialog (日志/进度/重启) │  │ - VR_PORTAL_URL 编译期注入      │ │
│  └───────────────────────────────────┘  │ - SemVer + buildNumber 防降级   │ │
│                                         │ - codesign + TeamID 同源硬核验  │ │
│                                         │ - 活跃会话检测 & 优雅释放状态    │ │
│                                         └───────────────┬────────────────┘ │
│                                                         ▼                  │
│                                         ┌────────────────────────────────┐ │
│                                         │ 双路径事务安装器 (`macos.rs`)    │ │
│                                         │ 路径 1: 免密用户态原子替换+重启  │ │
│                                         │ 路径 2: 提权 LaunchDaemon 事务   │ │
│                                         │         替换+服务探活+重启       │ │
│                                         └────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 3. 配置注入与公开 Fork 防泄密契约

严格遵循 [security.instructions.md](../../.github/instructions/security.instructions.md)：

1. **新增编译期环境变量 `VR_PORTAL_URL`**
   - 模板文件：[deploy/vibe-build.env.example](../../deploy/vibe-build.env.example) 新增占位项：
     ```bash
     # 可选：官网静态站基址（仅用于应用内检查更新与下载安装包；必须为 https://，末尾 / 自动裁剪）
     VR_PORTAL_URL="https://viberemote.example.com"
     ```
   - 本地真实值仅存于 `.gitignore` 忽略且权限 `0600` 的 `deploy/vibe-build.local.env`，绝不进入任何被 Git 跟踪的文件或日志。
   - [scripts/build-macos-dev.sh](../../scripts/build-macos-dev.sh) 安全白名单数组同步放行 `VR_PORTAL_URL`（构建摘要仅输出「已配置/未配置」，脱敏不打印真实域名）。
   - [build.rs](../../build.rs) 增加 `cargo:rerun-if-env-changed=VR_PORTAL_URL`。
2. **校验与安全降级（`src/vibe_config.rs`）**
   - 仅接受合法 `https://` URL，禁止明文 `http://`、禁止内嵌用户名/密码、禁止 query/fragment，自动裁剪尾部 `/`。
   - 若未设置 `VR_PORTAL_URL`（如开源社区构建或无私服构建）：`vibe_config::portal_base_url()` 返回 `None`，应用内更新模块保持静默禁用，不发出任何外网请求。

---

## 4. 云端元数据协议（`releases/latest.json` V1.1）

复用 [publish-portal.sh](../../deploy/publish-portal.sh) 既有的原子发布与 `--rollback` 流程，**100% 向后兼容官网前端** `portal/src/main.ts`，增量扩展 2 个可选字段（`buildNumber`、`releaseNotes`）：

```json
{
  "version": "1.5.14",
  "buildNumber": 82,
  "filename": "VibeRemote-1.5.14-arm64.dmg",
  "url": "/releases/VibeRemote-1.5.14-arm64.dmg",
  "sizeBytes": 36700160,
  "sizeLabel": "35 MB",
  "sha256": "0123456789abcdef...",
  "minMacOS": "macOS 12.3+",
  "publishedAt": "2026-12-08T12:00:00Z",
  "releaseNotes": [
    "新增应用内检查更新与一键自动升级重启",
    "优化多屏切换与高分屏画面清晰度"
  ]
}
```

### 4.1 字段约束
| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `version` | `string` | 是 | SemVer 版本号（`MAJOR.MINOR.PATCH`，严禁 `latest` 或非法字符） |
| `buildNumber` | `integer` | 否（新发布必写） | 对应 `flutter/pubspec.yaml` 中 `+N` 的单调递增构建号（用于同版本号补丁包兜底比较） |
| `filename` | `string` | 是 | 纯文件名（禁止 `/`、`\`、`..`），严格匹配 `VibeRemote-<version>-arm64.dmg` |
| `url` | `string` | 是 | 相对路径 `/releases/<filename>`（客户端拼接 `VR_PORTAL_URL`，严禁跳外站） |
| `sizeBytes` | `integer` | 是 | 安装包精确字节数（客户端下载流硬上限，且必须落在 `1 MiB ..= 512 MiB` 合理区间） |
| `sizeLabel` | `string` | 是 | 面向展示的体积文案（如 `"35 MB"`） |
| `sha256` | `string` | 是 | 64 位小写十六进制 SHA-256 摘要 |
| `minMacOS` | `string` | 是 | 最低系统版本要求（如 `"macOS 12.3+"`，客户端解析版本号做前置兼容判断） |
| `publishedAt` | `string` | 是 | UTC ISO-8601 发布时间 |
| `releaseNotes` | `string[]` | 否 | 面向用户的中文精简更新亮点（最多展示 8 条，单条 ≤ 120 字符；为空时 UI 展示默认文案「包含稳定性改进与体验优化」） |

### 4.2 发布脚本与回滚兼容（`deploy/publish-portal.sh`）
- 新增可选 CLI 参数：
  - `--notes-file <path>`：从本地临时文本文件按行读取 `releaseNotes`（忽略空行与 `#` 注释行）；
  - `--note <text>`：可重复传入单条更新亮点。
- 自动从 `flutter/pubspec.yaml` 解析 `buildNumber` 写入 `latest.json`。
- `--rollback <version>` 回滚时保持兼容：若历史包无独立 notes，则自动写入默认回滚说明或空数组，不影响客户端解析。
- 同步更新 [.github/skills/release/SKILL.md](../../.github/skills/release/SKILL.md) 流水线 C：发版时自动汇总本次用户可见亮点通过 `--notes-file` 注入 `latest.json`。

---

## 5. 安全校验模型（多层纵深防御）

客户端在「检查 → 下载 → 校验 → 替换」全链路实施 5 道硬防线，任一失败即中止并清理临时文件：

1. **强 HTTPS 与严格同源（SSRF / 重定向劫持防护）**
   - `latest.json` 与 `.dmg` 均强制 `https://`（TLS 1.2+），拒绝无效证书。
   - `.dmg` 下载 URL 必须由 `VR_PORTAL_URL` + 校验后的 `/releases/<plain_filename>` 拼接而成；禁止 HTTP 30x 跳转到非 `VR_PORTAL_URL` 相同 host（防止开放重定向劫持下载源）。
   - 为满足既有 CDN `/releases/*.dmg` 条件严格 Referer 白名单（`allow_empty=off`），下载 `.dmg` 请求头显式携带 `Referer: <VR_PORTAL_URL>/` 与明确 `User-Agent: VibeRemote/<version> (macOS; arm64)`。
2. **防降级与系统版本前置门禁**
   - 比较规则：先按 SemVer `(major, minor, patch)` 比较；仅当远程版本严格大于本地版本（或 SemVer 相等且远程 `buildNumber > 本地 buildNumber`）才判定有更新，彻底杜绝降级攻击。
   - 若远程 `minMacOS` 高于当前 macOS 系统版本（如 `sw_vers` 低于要求），仅提示「新版本需要 macOS X.Y 以上，当前系统不兼容」，禁用一键安装按钮。
3. **有界流式下载 + 私有目录 + SHA-256 校验**
   - 响应体严格限制最多读取 `sizeBytes + 1` 字节（超出立即中止），避免恶意超长流打爆磁盘。
   - 缓存与临时文件存于当前用户私有目录 `~/Library/Caches/<bundle_id>/updates/`（目录权限 `0700`，创建临时文件校验 `O_NOFOLLOW` 防符号链接攻击），下载完成后核对精确字节数与 SHA-256。
   - 若命中已下载且字节数与 SHA-256 均匹配目标版本的缓存 `.dmg`，直接复用免重复下载（支持「下载完先挂起，稍后点击安装」）。
4. **Apple 原生代码签名与 `TeamIdentifier` 同源硬校验（最高级别防篡改）**
   - 挂载只读 DMG（兼容 macOS 27 `diskutil image attach` 与旧版 `hdiutil attach -readonly -nobrowse`）并通过 `ditto` 复制候选 `VibeRemote.app` 至私有 staging 目录后，**在接触 `/Applications/VibeRemote.app` 之前**必须全部通过以下核验：
     1. 符号链接安全树检查（复用 [src/platform/macos.rs](../../src/platform/macos.rs) `validate_update_tree`，禁止 `.framework` 外任意逃逸软链）；
     2. `codesign --verify --deep --strict <candidate.app>` 返回 `0`；
     3. 候选包 `CFBundleIdentifier` 与当前运行 App 的 `CFBundleIdentifier` 严格相等；
     4. 候选包 `TeamIdentifier`（经 `codesign -dv --verbose=4` 或 Security Framework `SecCodeCopySigningInformation` 解析）与当前运行 App 的 `TeamIdentifier` 严格相等且非 `not set`。
   - **安全意义**：即使未来官网 CDN 或 OSS 凭据意外泄露，攻击者篡改了 `latest.json` 与 `.dmg`，只要没有我们的 Apple Developer ID 证书私钥，恶意包仍 100% 无法通过 `codesign --verify --deep --strict` + `TeamIdentifier` 同源校验。
   - **本地开发包行为**：若当前运行的是本机 ad-hoc 调试包（`TeamIdentifier == not set`），允许检查更新与预览弹窗，但点击安装时直接提示「开发调试构建不支持自动覆盖安装，请使用正式签名版」，防止本地调试覆盖 `/Applications` 正式包。
5. **安装位置安全检查**
   - 仅当当前运行的 `.app` 位于 `/Applications/<AppName>.app`（或用户主目录 `~/Applications/<AppName>.app`）时才允许原地替换。
   - 若位于 `/Volumes/...`（直接从挂载 DMG 运行）或 `/private/var/folders/.../AppTranslocation/...`（Gatekeeper 随机隔离路径），拒绝原地替换，给出明确引导文案「请先将 VibeRemote 拖入「应用程序」文件夹后再使用自动更新」并提供「打开官网下载」入口。

---

## 6. 双路径事务安装与自动重启引擎（`src/platform/macos.rs`）

### 6.1 安装前优雅收尾（VibeRemote 专属安全护栏）
在真正开始替换前，更新器通过 `crate::updater::has_no_active_conns()` 检查活跃主控/被控连接：
- **静默检查阶段**：绝不自动触发下载或重启，仅推送「有新版本」状态。
- **用户点击「立即安装并重启」时**：
  - 若存在活跃远控连接，UI 先弹出二次确认：「当前有连接正在进行，安装更新将短暂断开，并在数秒后自动重启恢复」。
  - 确认后，先优雅断开所有活跃会话（确保正常触发 [src/privacy_mode/macos.rs](../../src/privacy_mode/macos.rs) 恢复隐私屏 Gamma 与扬声器静音、以及 [src/server/display_service.rs](../../src/server/display_service.rs) 恢复原始 HiDPI 分辨率），再进入替换事务。

### 6.2 路径判定与双路径执行流

#### 路径 1 · 智能免密快速更新（覆盖大多数个人拖拽安装场景）
- **触发条件**：`!is_installed_daemon(false)` **且** 当前用户对目标 `.app` 及其父目录（`/Applications` 或 `~/Applications`）具备读写与重命名权限（通过 `access(W_OK)` + 属主校验确认）。
- **执行流程（全程约 2–3 秒，零系统密码弹窗）**：
  1. 在 Rust 进程内完成：验证已下载 DMG SHA-256 → 只读挂载 → `ditto` 解压候选 `.app` 到同挂载卷的私有 staging 目录 → 执行 `validate_update_tree` + `codesign --verify --deep --strict` + `Bundle ID` & `TeamIdentifier` 同源校验 → 清除 `com.apple.quarantine` → 卸载 DMG。
  2. 生成一次性脱离进程组的轻量 Helper 脚本（`setsid` / 独立 `sh` 子进程，权限 `0700`），参数全部严格引号转义并通过命令行位置参数传入（**绝不字符串拼接 shell 命令防注入**）。
  3. 主进程优雅退出（`quit_gui()`）。
  4. Helper 执行原子事务：
     - 轮询等待旧进程 PID（及同包其他辅助进程）退出（最多 10 秒，超时发送 `SIGTERM` 再等 3 秒）；
     - `mv <target.app> <target.app>.old.<pid>`（备份旧包）；
     - `mv <staged.app> <target.app>`（原子切入新包；若此步失败，立即 `mv <target.app>.old.<pid> <target.app>` 回滚）；
     - 删除 `<target.app>.old.<pid>` 与临时 staging 目录及已安装 DMG；
     - 执行 `/usr/bin/open -n <target.app>` 自动拉起新版 VibeRemote！

#### 路径 2 · 提权完整事务更新（已安装 `LaunchDaemon` / `LaunchAgent`，或目标 `.app` 属主为 `root`）
- **触发条件**：`is_installed_daemon(false)` 为真，或当前用户对 `/Applications/VibeRemote.app` 无写权限。
- **执行流程**：复用并增强 [src/platform/macos.rs](../../src/platform/macos.rs) 既有的 [update.scpt](../../src/platform/privileges_scripts/update.scpt) 与 `PRIVILEGED_UPDATE_BODY`：
  1. **前置增强校验**：在 `validate_verified_app` 阶段补充 `codesign --verify --deep --strict` 与 `TeamIdentifier` 比对（传入预期 `expected_team_id`），任何不匹配立即在事务开始前安全退出；
  2. **事务替换与服务探活**：完整保留既有的卸载 Agent/Daemon → 备份 plist → `.new`/`.old` 原子换包 → `service --write-plists` → 重启 Daemon & Agent → 等待双 IPC Socket 存活 → 失败全量回滚；
  3. **补齐自动重启 GUI**：事务 `commit_update` 成功后，增加脱离执行的 `/bin/launchctl asuser "$uid" /usr/bin/open -n "$app_bundle"`（或非服务提权路径的 `sudo -u "$user_name" /usr/bin/open -n "$app_bundle"`），确保替换完成后自动拉起新版窗口并重新上线。
- **远控自升级闭环**：当用户在家里远控公司 Mac 并点击公司 Mac 的「立即安装并重启」时，新版公司端在 3–8 秒内自动拉起并重新注册到 `hbbs` / `vr/api`，家里 Mac 等待数秒重连即可完成远程升级。

---

## 7. 跨层通信契约（严格 0 新增 FRB 导出）

严格遵守 `AGENTS.md` 与项目总则：**严禁运行 `flutter_rust_bridge_codegen` 或向 `src/flutter_ffi.rs` 新增公开 FRB 函数**。全部更新交互通过既有的 `bind.mainSetCommon(key, value)` / `bind.mainGetCommon(key)` 与 `push_global_event(APP_TYPE_MAIN, json)` 通道完成：

### 7.1 Flutter → Rust 指令（`mainSetCommon`）
| `key` | `value`（JSON 或空串） | 语义 |
|---|---|---|
| `vibe-update-check` | `{"manual": true\|false}` | 触发异步检查 `latest.json`（内置 10 秒单飞去重，并发调用复用在途请求） |
| `vibe-update-download` | `""` | 开始下载最近一次检查到的新版本 `.dmg`（若已有同 SHA-256 缓存则直接进入 `readyToInstall`） |
| `vibe-update-cancel` | `""` | 取消正在进行的 `.dmg` 下载并清理残缺临时文件 |
| `vibe-update-install` | `{"forceDisconnect": true\|false}` | 执行校验、退出/提权事务替换与自动重启（当存在活跃连接且 `forceDisconnect == false` 时返回 `ACTIVE_CONNECTIONS` 状态供 UI 二次确认） |
| `vibe-update-skip` | `{"version": "1.5.14"}` | 记录跳过该版本到本地配置（手动检查时仍可看到并更新该版本，仅静默提示条不再打扰） |

### 7.2 Flutter 同步/异步读取（`mainGetCommon`）
- `bind.mainGetCommon(key: 'vibe-update-state')`：返回当前最新状态快照 JSON（用于窗口重建或打开设置页时立即回显当前状态，不丢进度）。
- `bind.mainGetCommon(key: 'vibe-portal-url')`：返回脱敏后的官网下载页基址（仅用于失败兜底时「前往官网下载」按钮 `launchUrl`）。

### 7.3 Rust → Flutter 状态事件（`push_global_event`）
事件名固定为 `"name": "vibe-update-state"`，JSON 契约如下：

```json
{
  "name": "vibe-update-state",
  "phase": "idle | checking | up_to_date | available | downloading | verifying | ready_to_install | installing | error",
  "manual": true,
  "currentVersion": "1.5.13",
  "currentBuild": 81,
  "latestVersion": "1.5.14",
  "latestBuild": 82,
  "sizeBytes": 36700160,
  "sizeLabel": "35 MB",
  "publishedAt": "2026-12-08T12:00:00Z",
  "minMacOS": "macOS 12.3+",
  "releaseNotes": ["..."],
  "downloadedBytes": 18400000,
  "speedBytesPerSec": 4120000,
  "activeConnectionCount": 0,
  "skippedVersion": "",
  "errorCode": "",
  "errorMessage": ""
}
```

> **事件节流**：`downloading` 阶段按 `>= 200ms` 或 `>= 1%` 进度增量节流推送，避免高频 IPC 抢占主线程帧率；日志严格遵循 `AGENTS.md` 节流规范且零明文敏感信息。

### 7.4 错误码与「零工程师黑话」友好文案映射
面向用户严格遵循「自然人话」红线，不向界面暴露 `codesign`、`TeamIdentifier`、`osascript`、`SHA-256`、`AppTranslocation`、`HTTP 403` 等底层术语（详细原因仅记入本地调试日志）：

| `errorCode` | 触发场景 | 客户端展示文案 |
|---|---|---|
| `NETWORK_ERROR` | 断网、超时、DNS/TLS 异常 | 「暂时无法连接更新服务，请检查网络后重试」 |
| `UNSUPPORTED_MACOS` | 当前 macOS 低于 `minMacOS` | 「新版本需要 macOS X.Y 及以上系统，当前系统暂不支持自动升级」 |
| `INVALID_INSTALL_LOCATION` | 从只读 DMG 卷或随机隔离目录运行 | 「请先将 VibeRemote 拖入「应用程序」文件夹后再使用自动更新」 |
| `DEBUG_BUILD_UNSUPPORTED` | 本地开发 ad-hoc 签名包 | 「当前为开发调试版本，暂不支持应用内覆盖更新」 |
| `INTEGRITY_CHECK_FAILED` | 文件大小、SHA-256 或 Apple 签名/团队身份校验未通过 | 「安装包安全校验未通过，为保护设备安全已取消更新，请重试或前往官网下载」 |
| `PERMISSION_DENIED` | 用户取消了系统密码授权弹窗 | 「已取消系统授权，你可以重新点击安装或前往官网下载」 |
| `INSTALL_FAILED` | 替换或服务拉起失败（已自动回滚旧版） | 「更新安装未能完成，已自动恢复原版本，请重试或前往官网下载」 |

---

## 8. 产品交互与 `VibeGlass` UI 规格

### 8.0 Figma 视觉定稿索引（页面 `Auto Update · 应用内更新`）
所有界面已沉淀至项目主 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 的独立页面 **`Auto Update · 应用内更新`（`45:1085`）**，全量绑定 `VibeGlass Semantic` Light/Dark 语义变量并完成高清截图视觉走查：

| 画板 ID | 画板名称 | 尺寸 | Figma `node-id` | 核心覆盖内容 |
|---|---|---|---|---|
| **页面总览** | `Auto Update · 应用内更新` | — | `45:1085` | [打开完整页面](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=45-1085) — 含局部 `V-Prism` / 线性图标组件托盘、Canvas Header 与 `AU01`/`AU02` 全套设计 |
| **`AU01`** | 应用内更新弹窗核心四态（Light） | `1920 × 522` | `45:1127` | [打开 AU01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=45-1127) — 居中单栏液态玻璃弹窗 `VibeUpdateDialog`（宽 `428px`）核心四态：`01 发现新版本`、`02 下载与校验`、`03 就绪待重启（含活跃远控提示）`、`04 异常兜底` |
| **`AU02`** | 工作台三大更新触点 & 深空模式校验 | `1920 × 622` | `46:1111` | [打开 AU02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=46-1111) — 触点 01 星港工作台侧栏微光红点与顶部轻量更新条、触点 02 本机设置版本行三态、触点 03 macOS 原生菜单栏「检查更新…」，以及右侧 [Deep Orbit Dark 深空模式校验 (`46:1232`)](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=46-1232) |
| **`AU03`** | V1.1 标题栏常驻更新入口五态 & macOS 推送通知 | `1920 × 695` | `52:1147` | [打开 AU03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=52-1147) — `52px` 顶栏实景（紧邻主题切换/设置按钮）、标题栏更新入口五态矩阵（`idle`/`checking`/`available ↑ v1.5.15`/`downloading 52%`/`readyToInstall 重启更新`）、Deep Orbit Dark 校验及 macOS 原生 `UNUserNotificationCenter` Light/Dark 通知卡片 |

### 8.1 自动检查节奏、准实时推送与入口（V1.1 升级）
1. **双通道感知机制（准实时捎带推送 + ETag 条件轮询兜底）**：
   - **主通道 · 准实时捎带推送（已登录态，≤ 12~60 秒送达，0 新连接 / 0 新 QPS）**：
     - `vr/api` 增加可选配置 `VR_PORTAL_URL`（未配置时静默禁用）与 `VR_RELEASE_POLL_INTERVAL_SECONDS`（默认 `60`，范围 `30..=3600`），后台单协程维护 `< 1 KB` 内存版本缓存，每 60 秒以 `If-None-Match` (`ETag`) 单次同步官网 `releases/latest.json`（零 DB 改动、零 Nginx 改动、100% 遵守阿里云双项目隔离红线，且 `--rollback` 自动同步）；同时提供管理员鉴权端点 `POST /api/vr/admin/release-refresh` 支持发版后即时刷新缓存。
     - 复用客户端主进程每 **12 秒**拉取一次的 `GET /api/vr/devices`（窗口关闭隐藏至托盘时仍存活，且无视 `LaunchDaemon` 进程隔离），在响应体中向后兼容地捎带可选字段：
       ```json
       "latest_release": { "version": "1.5.15", "build_number": 83 }
       ```
     - 客户端 `VibeDevicesController` 解析 `latest_release` 并通知 `VibeUpdateController.onServerReleaseHint(...)`；一旦判定远程 `(version, build_number)` 严格大于当前运行版本且尚未为该版本拉取过，立即触发 `checkForUpdates(manual: false)` 拉取完整官网 `latest.json` 并完整走完原有 5 道安全防线（`vr/api` 仅作为触发信号 hint，绝不绕过 HTTPS 同源 / `SHA-256` / `codesign` / `TeamIdentifier` 校验）。
   - **兜底通道 · 轻量条件轮询（未登录态 / 无 `vr/api` 时自动生效）**：
     - 应用启动后延迟 **5 秒**静默检查一次；
     - 运行期间周期从 `6 小时` 缩短至 **30 分钟**（`kVibeUpdateCheckInterval = Duration(minutes: 30)`）；
     - 应用从后台/休眠切回前台时，距上次检查 **≥ 10 分钟**（`kVibeUpdateResumeDebounce = Duration(minutes: 10)`）即静默复查一次；
     - Rust 侧 [src/vibe_updater.rs](../../src/vibe_updater.rs) 为 `GET /releases/latest.json` 增加 `If-None-Match` (`ETag`) 缓存协商，命中 `304 Not Modified` 直接复用已校验的内存元数据（零冗余流量与解析），静默失败完全不弹窗打扰。
2. **分级无打扰触达（前台胶囊 + 后台 macOS 原生通知）**：
   - **防打扰铁律**：每版（`version+build`）仅主动推送一次，持久化记录于本地 `vibe-last-notified-version`；尊重「跳过此版本」；活跃远控连接中绝不强弹模态遮罩框。
   - **窗口在前台时**：标题栏右上角更新按钮实时切换为品牌微光胶囊 `↑ vX.Y.Z` + 首页展示可关闭 `VibeUpdateBanner`。
   - **窗口在后台 / 最小化 / 隐藏至菜单栏时**：通过既有 `viberemote/host` `MethodChannel` 调用 `vibeShowUpdateNotification`，由原生 `UNUserNotificationCenter` 推送一条系统通知（标题 `VibeRemote vX.Y.Z 已发布` + 正文为首条 `releaseNotes`），点击通知直接唤醒主窗并打开 `VibeUpdateDialog`（触发 `vibeOpenUpdateDialog`）；无签名调试包或系统拒绝通知权限时静默降级为纯 UI 胶囊。
3. **四大统一入口（共享唯一状态源）**：
   - **工作台右上角常驻更新入口（V1.1 新增主触点）**：位于顶栏 `52px` 标题栏右侧，紧邻「Light/Dark 主题切换」与「设置齿轮」按钮左侧，任意页面 1-click 直达，并随更新阶段自适应五态：
     - `idle` / `upToDate` / `error`：`30×30` 标准图标按钮（Tooltip 展示「检查更新 · 当前 vX.Y.Z」）；
     - `checking`：`30×30` 按钮内嵌品牌色微型加载圈；
     - `available`（未跳过）：舒展为品牌微光胶囊 `↑ vX.Y.Z`；
     - `downloading` / `verifying`：紧凑进度胶囊（如 `52%` / 校验中）；
     - `readyToInstall`：薄荷绿微光胶囊「重启更新」；
   - **首页轻量更新条 & 侧栏微光红点**：发现未跳过新版时在「我的设备」页顶部展示单行可关闭更新条，左侧栏「本机设置」旁亮起品牌微光圆点；
   - **本机设置版本行**：[vibe_local_settings_panel.dart](../../flutter/lib/desktop/widgets/vibe_local_settings_panel.dart) 底部版本卡片行保留 5 态展示与手动检查入口；
   - **macOS 原生顶部菜单栏**：`VibeRemote → 检查更新…` 通过既有 `MethodChannel` 唤醒主窗并触发手动检查。

### 8.2 更新弹窗（`VibeUpdateDialog`）全状态设计
复用 `VibeGlass` Light/Dark 双主题令牌（与 `VibeAuthModal` / `VibeContactModal` 保持一致的圆角、边框与对比度，零每帧 `BackdropFilter` 性能开销）：

1. **发现新版态（`available`）**：
   - 头部：`V-Prism` 品牌图标 + 「发现新版本」+ `v1.5.13 → v1.5.14` 胶囊徽章 + `35 MB · 2026-12-08`；
   - 内容区：滚动式更新亮点列表（`releaseNotes`）；
   - 底部操作：次按钮「跳过此版本」/「稍后再说」，主按钮「立即下载并更新」。
2. **下载与校验态（`downloading` / `verifying`）**：
   - 线性进度条 + 实时文案 `正在下载 18.4 / 35.0 MB · 4.1 MB/s`；
   - 支持「后台下载」（关闭弹窗但继续下载，设置行保留进度）与「取消下载」；
   - 下载完成后平滑切至 `正在验证安装包安全性…`。
3. **就绪待安装态（`ready_to_install`）**：
   - 展示「新版本已准备就绪，重启后立即生效」；
   - 若存在活跃远控连接，展示柔和琥珀提示条：「当前有 N 个远程连接进行中，安装将短暂断开并在数秒后自动重启恢复」；
   - 主按钮「立即安装并重启」（若此前点的是「立即下载并更新」且当前无活跃连接，验证通过后可直接顺滑衔接安装重启，无需二次点击）。
4. **失败降级态（`error`）**：
   - 展示友好中文原因文案 + 次按钮「前往官网手动下载」（调用 `url_launcher` 打开官网）+ 主按钮「重试」。

---

## 9. iOS / iPadOS 远期扩展位（Phase 2）

Apple 审核与系统沙盒机制禁止 iOS 应用内自替换二进制。未来重启 Phase 2 时：
- 在 `releases/latest.json` 中向后兼容增加可选对象 `"ios": { "version": "...", "buildNumber": ..., "testflightUrl": "https://testflight.apple.com/join/..." }`；
- iOS 端仅拉取 `latest.json` 比对版本，发现新版本后弹窗展示更新亮点，点击主按钮直接跳转系统 TestFlight App 完成更新。

---

## 10. 实施拆解、测试验收与评审门禁

对应 [roadmap.md](./roadmap.md) **Phase 1E（任务 `U1`–`U3`）**：

| 任务 ID | 范围与核心交付 | 负责角色 | 验证门禁 |
|---|---|---|---|
| **`U1`** | `VR_PORTAL_URL` 构建期注入（[vibe_config.rs](../../src/vibe_config.rs)、[build.rs](../../build.rs)、[vibe-build.env.example](../../deploy/vibe-build.env.example)、[build-macos-dev.sh](../../scripts/build-macos-dev.sh)）+ [publish-portal.sh](../../deploy/publish-portal.sh) 扩展 `latest.json`（`buildNumber`/`releaseNotes`）+ 更新 [release SKILL](../../.github/skills/release/SKILL.md) | Senior Core Engineer | `cargo test --lib`（含 `VR_PORTAL_URL` 合法/非法/未配置单测）、`bash -n`、`shellcheck`、`publish-portal.sh --dry-run`、公开仓库 0 泄密检查 |
| **`U2`** | 新增 `src/vibe_updater.rs`（拉取 `latest.json`、SemVer/`buildNumber` 防降级、同源限制 + 官网 Referer 流式下载、进度节流与取消、`SHA-256` + `codesign --verify --deep --strict` + `TeamIdentifier` 硬核验）+ [src/platform/macos.rs](../../src/platform/macos.rs) & [update.scpt](../../src/platform/privileges_scripts/update.scpt) 双路径事务安装与自动重启 + [src/flutter_ffi.rs](../../src/flutter_ffi.rs) `main_set_common`/`main_get_common` 接入（0 新增 FRB） | Senior Core Engineer | `cargo test --lib`（版本比较、同源/重定向校验、下载限额/SHA-256 失败清理、路径拦截、TeamID 解析单测）、`cargo check --bin service`、**Architect** 安全与隔离独立评审 `APPROVE` |
| **`U3`** | 新增 `VibeUpdateController`、`VibeUpdateDialog`、工作台侧栏红点/提示条、[vibe_local_settings_panel.dart](../../flutter/lib/desktop/widgets/vibe_local_settings_panel.dart) 版本行「检查更新」、macOS 原生菜单栏「检查更新…」接入（经既有 `MethodChannel`）+ 跳过版本持久化 + 活跃会话二次确认 | Senior Client Engineer | `flutter analyze --no-pub`（0 新增 issues）、`flutter test --no-pub`（覆盖全状态机、错误文案无黑话、跳过版本、降级官网按钮）、双真机 Mac 实测 `v1.5.x → v1.5.(x+1)` 免密更新 & LaunchDaemon 更新 + 重启后 3 项 TCC 权限不掉 |
| **`U4`** | **V1.1 标题栏常驻更新入口、准实时捎带推送与 macOS 原生通知**：① Figma 新增 `AU03`（标题栏五态 + macOS 通知 Light/Dark）；② `deploy/api/` 新增 `ReleaseCache`（60s ETag 同步官网 `latest.json`）+ `GET /api/vr/devices` 捎带 `latest_release` + `POST /api/vr/admin/release-refresh`；③ `src/vibe_updater.rs` 增加 `If-None-Match` (`ETag/304`) 协商；④ `MainFlutterWindow.swift` / `AppDelegate.swift` 接入 `UNUserNotificationCenter` 后台通知与点击直达弹窗；⑤ `VibeHomeWorkbench` 标题栏新增五态更新按钮/胶囊、`VibeDevicesController` 消费 `latest_release`、`VibeUpdateController` 缩周期（`30min` / 唤醒 `10min`）与每版单次通知去重 | CTO + Core + Client | `pytest`（`deploy/api/tests/test_api.py`）、`cargo test --locked --lib vibe_updater`、`flutter analyze --no-pub`、`flutter test --no-pub`（含 `vibe_l10n_guard_test.dart` 零中文残留门禁）、macOS Release Swift 编译实包核验、公开 Fork 0 泄密与双项目零侵入核验 |

---

## 11. 风险与已知边界

1. **首次生效版本**：应用内自动更新能力本身随首个包含 `U1`–`U3` 的正式版（如 `v1.5.14`）发布生效；老版本（`≤ v1.5.13`）需最后一次从官网手动覆盖升级至此版本，此后全部升级均可应用内一键完成。
2. **远程更新中断窗口**：在远控公司 Mac 时触发公司 Mac 自身更新，会有约 3–8 秒断连重启窗口；若公司 Mac 处于锁屏且未安装开机自启 `LaunchDaemon`/`LaunchAgent`，仅靠用户态 `open -n` 在已登录会话下仍可正常拉起，但在退出登录界面（LoginWindow）下仍需已安装系统服务才能自启上线。
3. **V2 可选演进（按需）**：后续如有需要，可在 `latest.json` 旁增加 `latest.json.sig`（复用现有 `sodiumoxide` Ed25519 验签）保护纯文本更新日志；并可在设备列表卡片上展示远端设备版本号，提示「远端电脑可升级」。
