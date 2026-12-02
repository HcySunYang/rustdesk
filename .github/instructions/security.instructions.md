---
name: "安全与隔离规范 (Security)"
description: "VibeRemote 全仓库安全、公开 Fork 防泄密，以及阿里云共享宿主机 YangLao + SunnyNest(CIT) 双项目零侵入隔离红线。全仓库生效。"
applyTo: "**"
---

# 安全与隔离规范（全仓库单一真相源）

## 1. 阿里云共享宿主机双项目零侵入硬隔离（P0 · 最高优先级红线）

本项目复用用户既有阿里云宿主机，**该宿主机已稳定运行 `YangLao` 与 `SunnyNest (CIT)` 两个生产项目**，任何操作必须确保对其 **100% 零修改、零重启、零风险**：

- **禁止触碰路径与容器**：任何脚本、Compose、Dockerfile、Nginx 配置或运维命令严禁引用：
  - `YangLao`：`/opt/yanglao`、`yanglao/*`、`yanglao_prod`、`albumstudio_app`、Redis DB `5`、Docker 子网 `172.28.0.0/16`、宿主机端口 **`80`/`443`**；
  - `SunnyNest (CIT)`：`/opt/cit`、`cit/*`、`cit_prod`、`cit_app`、Docker 子网 `172.30.0.0/16`、宿主机端口 **`8443`**。
- **锁定本项目专属边界**：仅限 `/opt/vr`、Compose 项目 `vr`、镜像 `vr/*`、独立网桥 `vr_web`（`172.32.0.0/16`）、宿主机端口 **`9443/tcp`** 与 **`21115–21117`**、子域 `vr.<BASE_DOMAIN>`。
- **禁止全局破坏性清理**：ECS 上严禁执行无项目过滤的 `docker system prune`、`docker network prune` 或 `docker volume prune`；清理仅限显式带 `vr/` 前缀的旧镜像或 `/opt/vr` 下的临时文件。
- **强制资源限额与双探针守护**：`vr` 整套容器总内存硬上限 ≤ `576 MB` 且必配 `json-file` 日志轮转；每次部署前后必须对 `YangLao` 与 `SunnyNest(CIT)` 执行只读 `/health` 与容器基线核验。

## 2. 公开 Fork 零敏感信息入库（P0 红线）

本仓库为 RustDesk 开源 Fork，**严禁在任何被 Git 跟踪的文件（源码、文档、测试、脚本、plist、xcconfig）中出现**：
- 真实公网 IP 地址、阿里云 ECS / RDS / 安全组实例 ID、主域名真实凭据；
- 数据库密码、管理员口令、API Token、SSH 私钥、TLS 私钥、RustDesk `id_ed25519` 私钥；
- Apple Developer Team ID（生产私钥/API `.p8` 文件、App Store Connect Key ID / Issuer ID）。

所有真实值一律仅保存在受 `.gitignore` 保护且权限为 `0600` 的本机文件（`deploy/config.local.env`、`deploy/.env.prod`、`deploy/keys/*`、`deploy/secrets/*`），仓库内只提交 `.example` 占位模板。

## 3. 远控访问控制与隐私安全

- **中继强制验签**：`hbbs` / `hbbr` 必须启用 `-k _` 强制公钥校验，禁止公网陌生客户端蹭用阿里云带宽。
- **个人专属接入**：`vr/api` 禁止开放公开注册；口令/Token 比较必须使用常量时间比较（如 `secrets.compare_digest`）；客户端默认开启个人白名单与 `trusted_devices`。
- **工位防窥与锁屏**：macOS 隐私屏（`src/privacy_mode/macos.rs`）开启时联动被控端静音；断连锁屏必须遵循 `turn_off_before_lock` 先复位隐私屏再锁屏，且进程异常退出通过 `Drop` 兜底恢复 Gamma 表。
- **全链路加密**：iOS / macOS 生产包仅允许连接可信 CA（Let's Encrypt DNS-01）签发的 HTTPS / WSS（TLS 1.2+），禁止配置 `NSAllowsArbitraryLoads = true` 放宽 Apple ATS。
- **日志脱敏**：严禁将访问口令、Token、私钥、完整设备凭据或剪贴板明文内容写入日志文件或控制台输出。
