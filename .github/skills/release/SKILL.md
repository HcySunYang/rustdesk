---
name: release
description: "VibeRemote 统一发布与部署手册：自动识别变更范围并编排阿里云 ECS 服务端（vr 栈）、macOS 签名公证 DMG、官网下载站（私有 OSS + CDN）与 iOS TestFlight 发布、回滚及证书运维。Use when: 发吧, 发版, 发布, 上线, 部署, deploy, release, ship, 打包 mac, dmg 签名公证, 更新官网, testflight, 回滚, rollback, 续证书."
argument-hint: "留空自动判定，或指定目标（如 '发吧'、'仅发服务端'、'仅更新官网'、'dry-run 预检'、'回滚'、'续证书'）"
---

# VibeRemote 统一发布与部署手册（ECS 服务端 · macOS DMG · 官网 OSS/CDN · iOS TestFlight）

> ⚠️ **全局硬性门禁（所有发布场景 100% 强制遵守）**
> 1. **禁止擅自线上写入与提交**：默认只读 `--dry-run`；**仅在用户明确批准后**才可执行 `--apply`（云端部署、Apple 公证/TestFlight 上传、OSS/CDN 发布）。任何发布结束后**严禁自动执行 `git add / commit / push`**。
> 2. **阿里云双项目零触碰红线（Zero-Touch `YangLao` & `SunnyNest/CIT`）**：严禁修改或引用 `/opt/yanglao`、`/opt/cit`、端口 `80`/`443`/`8443`、Docker 子网 `172.28.0.0/16` & `172.30.0.0/16`、数据库 `yanglao_prod` & `cit_prod`、账号 `albumstudio_app` & `cit_app` 或 Redis DB `5`；严禁无过滤 `docker system/network/volume prune`。本项目专属边界仅限 `/opt/vr`、Compose `vr`、`172.32.0.0/16`、端口 `9443/tcp` + `21115–21117`、独立私有 OSS 桶与 `viberemote.<BASE_DOMAIN>`。
> 3. **公开 Fork 零泄密**：真实 IP、云实例 ID、主域凭据、SSH 私钥、`id_ed25519`、Apple Team ID / `.p8` 证书与 `LocalSigning.xcconfig` 仅存于 `.gitignore` 忽略的本地 `0600` 文件，绝不打印或写入仓库。
> 4. **底座纪律**：严禁日常重跑 `flutter_rust_bridge_codegen` 或向 `src/flutter_ffi.rs` 新增 FRB 函数；保持独立 Bundle ID，绝不与 `SunnyNest (CIT)` 冲突。
> 5. **脱敏台账留证**：每次线上变更完成后，必须将脱敏记录追加至 [`docs/viberemote/infra/deployment-log.md`](../../../docs/viberemote/infra/deployment-log.md)。

---

## Step 0 · 自动识别发布范围与确认门禁（必做第一步）

在执行任何构建或发布命令前，先运行只读检查：
1. 查看 `git status --short`、`git log -n 5 --oneline` 以及 [`docs/viberemote/infra/deployment-log.md`](../../../docs/viberemote/infra/deployment-log.md) 最新已上线记录（最新 `vX.Y.Z` 版本号与 `vr-*` 服务端镜像 Tag）。
2. 按改动文件路径自动判定本次应触发的发布流水线（支持单发或组合联发）：

| 变更路径命中 | 自动判定的发布范围 | 执行流水线 |
|---|---|---|
| `deploy/api/**`、`deploy/nginx/**`、`deploy/hbbs/**`、`deploy/hbbr/**`、`deploy/docker-compose.yml` | **阿里云 ECS `vr` 服务端** | 流水线 A |
| `src/**`、`libs/**`、`flutter/**`（桌面端） | **macOS 新版 DMG + 官网下载站同步**（自动递增版本号） | 流水线 B + 流水线 C |
| 仅 `portal/**`（无客户端代码改动） | **仅官网静态站**（复用最新已公证 `.dmg`，不重打安装包） | 流水线 C（跳过 B） |
| 用户明确要求 iOS / TestFlight（Phase 2） | **iOS / iPadOS TestFlight** | 流水线 D |
| 用户明确要求首次云端置备 / 回滚 / 续证书 | 对应运维操作 | 第 5 节运维速查 |

3. **何时直接执行 vs 何时先向用户提问确认**：
   - **直接执行**：用户在当前对话中刚刚评审/验收完本次具体改动，目标范围无歧义，并明确发出发布指令（如「发吧」「发布」「上线」）。
   - **必须先提问确认（列出 3–5 行清单，等用户回复后再跑 `--apply`）**：
     - 存在多项未发布的改动，无法确定是否全部一起发（例如：既有客户端提交又有服务端提交，或只想先发本地 DMG 不更新官网）；
     - 无法确定版本号递增策略（默认 patch `+1`；涉及大功能里程碑时确认是否升 minor）；
     - 工作区有未测试/未过审的高风险改动（如 `deploy/api` 安全鉴权或隔离脚本变更尚未跑测试/评审，或本次改动命中 [`anti-regression-benchmark-spec.md`](../../../docs/viberemote/anti-regression-benchmark-spec.md) §2.1 性能敏感面却尚未通过 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare <最新 baseline-v*.json>` 返回 `exit 0`）；
     - 涉及敏感运维动作（ECS 带宽/规格变更、回滚、首次云端置备）。

---

## 流水线 A · 阿里云 ECS `vr` 服务端部署

> 隔离拓扑详参 [`docs/viberemote/infra/aliyun-resource-spec.md`](../../../docs/viberemote/infra/aliyun-resource-spec.md)。

1. **前置测试**：涉及 `deploy/api/**` 时确保 `pytest` 全绿（Python 3.12 环境）。
2. **只读预检（必跑）**：
   ```bash
   ./deploy/deploy.sh --dry-run
   ```
3. **正式部署（经用户批准 `--apply`）**：
   ```bash
   ./deploy/deploy.sh --apply
   ```
   脚本内置 5 道护栏：静态隔离硬断言 → 发布前 `YangLao` & `SunnyNest(CIT)` `/health=200` 及非 `vr` 容器基线采样 → 本机 `docker buildx --platform linux/amd64` 密封打包 + SHA-256 上传 `/opt/vr` → `docker compose -p vr --env-file .env.prod up -d --wait` → 内网 `/ready=200`、公网 `/health=200`、公网 `/ready=404` 及双项目基线 `4 -> 4` 零变化复验。
4. **新增接口冒烟**：若本次新增了 API 路由（如 `/api/vr/*`），发布后立即对公网 `https://vr.<BASE_DOMAIN>:9443` 做一次只读鉴权状态码验证（例如未带 Token 返回 `401` 而非 `404`）。

---

## 流水线 B · macOS 客户端版本号同步与签名公证 DMG

> 若本次同时需要运行流水线 A 与 B，可在 `deploy.sh --dry-run` 通过后**并行执行** `deploy.sh --apply` 与 `release-macos-dmg.sh --apply` 以缩短等待时间。

1. **同步递增版本号（`vX.Y.Z` → `vX.Y.(Z+1)`，build `+1`）**：
   - `Cargo.toml`：`version = "<new_ver>"`
   - `flutter/pubspec.yaml`：`version: <new_ver>+<new_build>`
   - `portal/package.json`：`"version": "<new_ver>"`
   - `portal/index.html`：同步更新全部 5 处 fallback `.dmg` 下载链接与版本/文件名文案
   - 执行 `cargo metadata --format-version 1 > /dev/null` 同步 `Cargo.lock`
2. **构建、Developer ID 签名、Apple 公证与装订**：
   ```bash
   export PATH="/Users/chunyanghuo/development/flutter/bin:$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
   export VCPKG_ROOT="${VCPKG_ROOT:-$HOME/vcpkg}"
   ./deploy/release-macos-dmg.sh --apply
   ```
   - 自动校验：Hardened Runtime、Release entitlements、严格 ATS、Developer ID inside-out 签名、`codesign --verify --deep --strict`、`notarytool --wait` 公证、`xcrun stapler staple & validate`、`spctl`（`Notarized Developer ID`），并生成 `deploy/out/VibeRemote-<new_ver>-arm64.dmg` 与 `.sha256`。
   - 固定生产 Bundle ID 与 Developer ID 签名确保覆盖安装后 macOS 保留「屏幕录制」「辅助功能」「输入监控」三项授权不掉。

---

## 流水线 C · 官网静态站重建与原子发布（私有 OSS + CDN）

1. **构建并校验门户产物**（绝不可跳过，否则 `portal/dist/index.html` 内置 fallback 链接会与新 `.dmg` 版本不一致而被发布脚本拦截）：
   ```bash
   (cd portal && npm run check)
   ```
2. **汇总本次更新亮点并原子上传私有 OSS、精确刷新 CDN**：
   - 将本次面向用户的精简中文亮点写入临时文件（每行 1 条，忽略空行与 `#` 注释行，最多 8 条、单条 ≤ 120 字），通过 `--notes-file`（或可重复 `--note`）注入 `releases/latest.json`（脚本会校验 `flutter/pubspec.yaml` 版本号与 `.dmg` 一致并解析 `+buildNumber`；若仅更新官网文案且复用旧版 `.dmg`，请显式传入 `--build-number <N>`）：
   ```bash
   ./deploy/publish-portal.sh --apply \
     --dmg deploy/out/VibeRemote-<ver>-arm64.dmg \
     --notes-file /tmp/viberemote-release-notes.txt
   # 或直接传入单条/多条亮点：
   # ./deploy/publish-portal.sh --apply --dmg deploy/out/VibeRemote-<ver>-arm64.dmg \
   #   --note "新增应用内检查更新与一键自动升级重启" \
   #   --note "优化多屏切换与高分屏画面清晰度"
   ```
   脚本自动完成：ECS + Portal 双隔离断言 → `portal/dist` 资产体积与禁词检查 → `.dmg` SHA-256 / `spctl` / `stapler` 复检 → 发布前 `YangLao` / `SunnyNest(CIT)` / `vr` `/health=200` 探活 → 不可变资源（`.dmg` / `.sha256` / 哈希 `assets/*`）→ 短缓存入口（`releases/latest.json` 含 `buildNumber`/`releaseNotes` → `index.html`）→ CDN 精确刷新短缓存 URL 至 `Complete` → 私有 OSS 直连 `403` 复验 → 发布后三业务 `/health=200` 探活。
3. **公网端到端冒烟（4 项必检）**：
   - `GET https://viberemote.<BASE_DOMAIN>/` → `HTTP 200`
   - `GET https://viberemote.<BASE_DOMAIN>/releases/latest.json` → `version`、`buildNumber`、`filename` 与 `releaseNotes` 匹配本次版本
   - `GET .../releases/VibeRemote-<ver>-arm64.dmg`（带官网 `Referer` + `Range: bytes=0-1023`）→ `HTTP 206`
   - `GET .../releases/VibeRemote-<ver>-arm64.dmg`（无 `Referer`）→ `HTTP 403`（确认防盗链护栏有效）

---

## 流水线 D · iOS / iPadOS TestFlight 发布（Phase 2）

> 完整操作手册、首次 Apple 官网配置指引与故障速查见专属 Skill：[**`testflight-release`**](../testflight-release/SKILL.md)。

通过 [`deploy/release-ios-testflight.sh`](../../../deploy/release-ios-testflight.sh) 执行（绝不调用会改动全局 Flutter SDK 的上游 `flutter/build_ios.sh`）：
1. 运行 `./deploy/release-ios-testflight.sh --dry-run --require-signing` 完成配置、严格 ATS、1024px 图标、本机 `LocalSigning.xcconfig` 与双鉴权（优先 Admin ASC API Key，无配置时回退 Xcode Apple Account）只读预检；
2. 可选先跑 `./deploy/release-ios-testflight.sh --apply --no-upload` 验证无注册设备归档（`CODE_SIGNING_ALLOWED=NO`）+ 本地 Cloud Signing 导出 `.ipa` 与全量签验（`Apple Distribution`、`TeamIdentifier`、`beta-reports-active=true`、`get-task-allow!=true`、`ITSAppUsesNonExemptEncryption=false`）；
3. 经用户明确批准后执行 `./deploy/release-ios-testflight.sh --bump-build --apply`（升级营销版本时加 `--version <X.Y.Z>`）：自动运行双静态守卫 + iOS 单测 → 递增 `flutter/pubspec.yaml` Build 号 → 归档 + 本地验签 → `xcodebuild -exportArchive (destination=upload)` 直传 TestFlight，等待约 5–10 分钟后在 TestFlight 内部测试组安装/更新。

---

## 5. 云端前置置备、证书续期与一键回滚速查

- **一次性云端置备**（服务端 / 门户）：先 `--dry-run` 再经确认 `--apply`：
  - `./deploy/prepare-cloud.sh --dry-run` / `--apply`
  - `./deploy/prepare-portal-cloud.sh --dry-run` / `--apply`
- **ECS 服务端回滚**：`./deploy/rollback.sh --dry-run --to-tag <TAG>` → 确认后 `--apply`（仅作用于 `docker compose -p vr`，前后执行双项目探活）。
- **官网安装包原子回滚**：`./deploy/publish-portal.sh --rollback <old_ver>`（回滚至 OSS 已存在的不可变历史版本，如 `1.5.7`，严禁 `latest`）。
- **TLS 证书续期**：`acme.sh --dns dns_ali`（不占 80 端口），`--reloadcmd` 仅同步证书至 `/opt/vr/certs/` 并仅重载 `vr/nginx` 容器，绝不触碰 `yanglao/nginx` 与 `cit/nginx`。

---

## Step 6 · 留证收尾与汇报模板

每次发布成功后，按顺序完成收尾：
1. 向 [`docs/viberemote/infra/deployment-log.md`](../../../docs/viberemote/infra/deployment-log.md) 追加脱敏变更行（仅含 UTC 时间、操作类型、版本/镜像 Tag、SHA-256 前 12 位、CDN `TaskId` 与三业务 `/health=200` 结果，**零真实 IP/域名/密钥**）。
2. 检查 `git status --short` 确认无多余临时文件或未忽略凭据；**不自动执行 `git commit / push`**。
3. 向用户输出简明发布报告：
   - 本次发布的模块清单（ECS Tag / macOS `.dmg` 版本 + 大小 + SHA-256 / 官网 CDN 刷新 `TaskId`）
   - 公网冒烟与双项目（`YangLao` + `SunnyNest/CIT`）零影响核验结果
   - 双端升级说明（例如仅控制端需升级，或公司 + 家里 Mac 均需覆盖安装）
   - 提示「如需提交和推送的 `git` 命令，随时告诉我」
