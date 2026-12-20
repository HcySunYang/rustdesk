---
description: "领取并交付 VibeRemote「站长专属免登录通行码与一键直通链接（VIP Access Pass）」专项单任务（Phase 1O · V1）：读取 docs/viberemote/vip-pass/outline.md 与 spec.md，严守 0 改动 Rust/FRB/hbb_common / 0 改动 Compose 与 Nginx / 阿里云 YangLao 与 SunnyNest(CIT) 双项目零侵入 / 公开 Fork 零泄密 / 80-bit 高熵零明文落库零日志 / 原子防超发与双层限流 / 仅管理员可见与禁止创建 admin / Deep Link 二次确认防劫持 / 无手机号账号兼容 / 100% VibeL10n 双语与零 BackdropFilter 红线，完成前后端单任务闭环与 Architect 1+1 评审。Use when: 领取 VIP 通行码任务、开发免登录链接任务、开发 vip-pass、开发 V1、claim-vip-pass-task。"
mode: agent
---

# 领取并交付 VibeRemote 站长专属免登录通行码专项任务：${input:phase:任务编号或子切片，如 V1 / V1-backend / V1-client（留空默认 V1）}

你是 **VibeRemote CTO**。请按以下 5 步闭环，从 [outline.md](../../docs/viberemote/vip-pass/outline.md) 读取并完整交付 **「站长专属免登录通行码与一键直通链接（Phase 1O）」** 任务：**${input:phase}**（留空默认领取完整单任务 `V1`；也可按用户输入执行 `V1-backend` 或 `V1-client` 子切片）。

---

## 1. 定向对齐真相源与实时源码核对（先读再做）

1. **必读文档**：
   - [outline.md](../../docs/viberemote/vip-pass/outline.md)、[spec.md](../../docs/viberemote/vip-pass/spec.md)、[user-system-spec.md](../../docs/viberemote/user-system-spec.md)、[roadmap.md](../../docs/viberemote/roadmap.md)；
   - [aliyun-resource-spec.md](../../docs/viberemote/infra/aliyun-resource-spec.md)、[AGENTS.md](../../AGENTS.md)、[安全与隔离规范](../instructions/security.instructions.md)、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)。
2. **Just-In-Time 核对实时源码**：
   - 动手前必须逐一核查 `outline.md` 中列出的后端（`deploy/api/app/{models,db,security,main,signal,manage_invites}.py`、`alembic/versions/0001_initial_user_system.py`）与客户端（`vibe_auth_service.dart`、`common.dart`、`vibe_home_workbench.dart`、`vibe_auth_modal.dart`、`vibe_account_center_modal.dart`、`vibe_strings_workbench.dart`）实时代码，严禁凭记忆假设接口或字段。

---

## 2. 严守六大红线与最小必要角色编排

### 2.1 六条不可突破红线（P0）

1. **零触碰 Rust 核心与零基础设施漂移（P0）**：
   - **0 改动** `src/**`、`libs/**`、`libs/hbb_common`、**0 新增 FRB 导出**（禁跑 `flutter_rust_bridge_codegen`）；
   - **0 改动** `deploy/docker-compose.yml` 与 `deploy/nginx/nginx.conf`（`/api/vr/auth/pass-login` 自动复用既有 `location /api/vr/auth/` 限流）；
   - **100% 遵守阿里云双项目零侵入隔离**：严禁引用或触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`、`yanglao_prod`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`、`cit_prod`）；Alembic `0002` 迁移仅操作 `vr` 库并兼容 PostgreSQL 18 与 SQLite。
2. **高熵零明文落库与零日志泄露（P0）**：
   - 通行码必须为 16 位无歧义字符（`32^16 = 2^80` 熵），数据库 `access_passes` 表**仅存 `HMAC-SHA256` 哈希与脱敏 `code_hint`**，明文码仅在创建/补发响应中返回一次；
   - 服务端与客户端（含 `handleUriLink`、`VibePassLinkCoordinator`、CLI 错误提示、测试样例）**严禁落盘明文通行码或打印含 `code=` 的明文 URI 日志**；公开 Fork 零敏感信息入库。
3. **管理员硬边界与多租户物理隔离（P0）**：
   - 后端全部 `/api/vr/admin/passes*` 端点必须经 `require_admin_async` 强校验（非管理员 `403`）；
   - 客户端站长发码/管理入口严格门控 `user.hasAdminRole`，普通用户界面 100% 不可见；
   - 通行码创建的账号硬编码 `role = "user"`（严禁创建 `admin`）、拥有独立 `user_id`（绝不共享站长账号）；同一通行码激活的多台设备必须各自签发独立 `UserSession` 与 `access_token`。
4. **原子防超发、双层限流与彻底回收（P0）**：
   - `POST /api/vr/auth/pass-login` 必须在单事务内以条件 `UPDATE ... WHERE used_count < max_uses AND revoked_at IS NULL AND expires_at > :now` 原子防并发超发；
   - 实现来源 IP 失败滑窗限流（15 分钟 `>= 10` 次失败返回 `429` + `retry_after`），不存在/已吊销/账号禁用统一返回 `400 INVALID_PASS` 防枚举；
   - `DELETE /api/vr/admin/passes/{id}?revoke_sessions=true` 必须原子作废全部通行码 + 吊销该用户所有 `UserSession` + 禁用账号 + 调用 `signal_hub.kick_user(user_id)` 踢断在线 WSS。
5. **Deep Link 防劫持二次确认与无手机号账号兼容（P0/P1）**：
   - 收到 `viberemote://activate?code=...` 时**绝不静默兑换或静默覆盖现有登录态**；必须弹出 `VibeGlassDialogShell` 确认窗，且在已登录态显著警示将切换账号；冷启动未挂载前仅内存暂存待消费码；
   - 登录弹窗底部「使用专属通行码」支持从整段链接/分享文案中自动提取 16 位码；
   - 无手机号账号（`maskedPhone.isEmpty`）在侧边栏与账号中心优雅展示「专属通行账号 / Direct Access」并隐藏「换绑手机号」与「短信注销账号」。
6. **Flutter 双语、零黑话与零 `BackdropFilter`**：
   - 全部新增 UI 文案 100% 走 `VibeL10n`（中/英双语，零工程师黑话），通过 `vibe_l10n_guard_test.dart`；
   - 严禁新增每帧 `BackdropFilter`，通过 `vibe_legacy_ui_guard_test.dart`。

### 2.2 最小必要角色编排

- **Step 1（后端 `deploy/api/**`）**：委派 `VibeRemote Senior Core Engineer` 锁定并实现 ORM/Alembic `0002`/加密限流/API/CLI 与全量 `pytest` 测试；
- **Step 2（客户端 `flutter/**`）**：后端契约冻结并通过单测后，委派 `VibeRemote Senior Client Engineer` 实现 `VibeAuthService`、Deep Link 接力、登录弹窗兜底、站长管理面板、无手机号兼容、双语文案与 Widget/Unit 测试；
- **Step 3（独立安全终审）**：全栈验证通过后，委派 **VibeRemote Architect** 做 1 轮只读安全与隔离主审（声明「允许并鼓励输出 `0 发现 / APPROVE`，严禁凑数」），严格 `1+1` 收敛闭环。

---

## 3. 分层自动化验证门禁

1. **后端与隔离校验**：
   - 运行 `pytest deploy/api/tests/`（全绿，覆盖新增并发防超发、多租户隔离、管理员 403、IP 限流、补发/收回踢线、Alembic 迁移与零明文落库测试）；
   - 运行 `./deploy/lib/isolation-guard.sh`（确认双项目隔离红线 0 违例）。
2. **客户端与防回退门禁**：
   - `flutter analyze --no-pub`（新增文件 0 issues，修改文件 0 errors / 0 warnings）；
   - `flutter test --no-pub`（覆盖新增测试与 `vibe_auth_modal_test.dart`、`vibe_account_center_test.dart`、`vibe_home_workbench_test.dart`、`vibe_l10n_guard_test.dart`、`vibe_legacy_ui_guard_test.dart` 全绿）。
3. **边界核验**：
   - `git status` / `git diff --stat` 确认 `src/**`、`libs/**`、`deploy/docker-compose.yml`、`deploy/nginx/nginx.conf` 0 改动、`git submodule status` 洁净、0 敏感信息入库。
   - （防劣化跑分豁免确认：因 0 改动 Rust 性能敏感路径，无需重跑 `L1`/`L2`/`L3`。）

---

## 4. 留痕与诚实交付

1. 通过 Architect 终审后，同步更新 [outline.md](../../docs/viberemote/vip-pass/outline.md) 与 [roadmap.md](../../docs/viberemote/roadmap.md) 中 `V1` 状态与交付摘要。
2. 清晰汇报 **三层证据边界**：
   - **自动化测试与静态检查命令及结果**；
   - **回归面声明**（列出修改的既有文件及最小侵入原因）；
   - **未验证边界**（生产 ECS 执行 `deploy.sh --apply` 滚动升级跑 `alembic upgrade head`、双 Mac 真机端到端生成链接 → 微信/飞书发送 → 点击或粘贴激活 → 同账号免密秒连与 `vibe_p2p` 打洞实测 → 站长一键收回权限踢线实测）。
3. ⛔ **全程严禁执行 `git add` / `git commit` / `git push`、任何阿里云 `--apply` 部署命令或 TestFlight 上传命令**。
