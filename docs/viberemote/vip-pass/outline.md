# VibeRemote · 站长专属免登录通行码与一键直通链接执行大纲（Agent Outline · Phase 1O）

> **文档定位**：本大纲将 [spec.md](./spec.md) 收敛为**单个端到端任务 `V1`**，供 AI Agent 一次领取、分步落地并闭环验收（0 Rust 核心改动、0 FRB 新增、0 Nginx/Compose 改动）。  
> **使用方式**：
> - 领取并实施：`claim-vip-pass-task.prompt.md`（位于 `.github/prompts/`，支持直接执行 `V1` 或按需指定子切片 `V1-backend` / `V1-client`）；
> - 独立只读深度审查：`review-vip-pass-task.prompt.md`（位于 `.github/prompts/`）。  
> **权威关联**：[spec.md](./spec.md)（产品与技术 SSOT）· [../user-system-spec.md](../user-system-spec.md) · [../roadmap.md](../roadmap.md) · [../infra/aliyun-resource-spec.md](../infra/aliyun-resource-spec.md) · [../../../AGENTS.md](../../../AGENTS.md)

---

## 0. 全局执行纪律（动手前必读）

1. **先读实时源码再动手**：严格核查下方「动手前必读源码」，绝不凭记忆臆测字段或路由名。
2. **绝对红线（P0）**：
   - ⛔ 严禁自动 `git add / commit / push`、严禁执行阿里云 `--apply` 部署命令或 TestFlight 上传命令；
   - ⛔ 严禁触碰阿里云同机既有生产项目 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`、`yanglao_prod`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`、`cit_prod`）；
   - ⛔ 严禁改动 `deploy/docker-compose.yml`、`deploy/nginx/nginx.conf`、`libs/hbb_common`、`src/**` 或向 `src/flutter_ffi.rs` 新增任何 FRB 导出；
   - ⛔ 严禁将通行码明文落库、写入本地配置文件或打印至任何服务端/客户端日志；数据库仅存 `HMAC-SHA256` 哈希与脱敏 `code_hint`；
   - ⛔ 严禁允许通行码创建 `role == 'admin'` 账号、严禁非管理员访问任何 `/api/vr/admin/passes*` 端点、严禁 Deep Link 静默覆盖已登录态（必须经二次确认弹窗）；
   - ⛔ 严禁在 Flutter 引入每帧 `BackdropFilter`、硬编码中文或工程师黑话（必须 100% `VibeL10n` 并通过双防回退守卫测试）；
   - ⛔ 公开 Fork 零敏感信息入库：代码、测试、文档与日志 0 真实 IP、0 真实域名密码、0 私钥/Token。
3. **Architect 必审与 1+1 收敛**：`V1` 涉及免短信认证端点、管理员权限边界、数据库增量迁移与 Deep Link 鉴权入口，交付前**必须**经 **VibeRemote Architect** 独立只读审查，严格 `1 轮主审 + 1 轮整改复核`（允许并鼓励输出 `0 发现 / APPROVE`）。
4. **防劣化跑分豁免边界**：`V1` **0 改动 Rust 核心与音视频/传输/渲染/高频输入链路**，不触发 `L1`/`L2`/`L3` 防劣化跑分门禁（如意外触碰任何 `src/` 性能敏感文件则必须立即回退或补跑）。

---

## 任务全景（单任务端到端闭环）

| 任务 ID | 任务名称 | 优先级 | 前置依赖 | 负责角色 | Architect 必审 | 状态 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`V1`** | **站长专属免登录通行码与一键直通链接（`vr/api` 鉴权/迁移/CLI + Flutter 站长自助发码管理 & Deep Link/通行码兑换）** | **P1 · 单任务全栈闭环** | `M4`, `1.4` | Senior Core Engineer（`deploy/api`）+ Senior Client Engineer（`flutter`） | **是（必审）** | `[x]` |

---

## Task `V1` · 站长专属免登录通行码与一键直通链接（端到端闭环）

- **前置依赖**：`M4`（多用户 `vr/api` 与短信认证系统已上线）、`1.4`（星港工作台）
- **参考规格**：[spec.md §1–§5](./spec.md)
- **动手前必读源码**：
  - 后端：`deploy/api/app/{models,db,security,main,signal,manage_invites}.py`、`deploy/api/alembic/versions/0001_initial_user_system.py`、`deploy/api/tests/test_api.py`
  - 客户端：`flutter/lib/common/vibe_auth_service.dart`、`flutter/lib/common.dart`（`listenUniLinks` / `handleUriLink` / `urlLinkToCmdArgs`）、`flutter/lib/desktop/pages/vibe_home_workbench.dart`、`flutter/lib/desktop/widgets/{vibe_auth_modal,vibe_account_center_modal}.dart`、`flutter/lib/common/vibe_l10n/vibe_strings_workbench.dart`、`flutter/test/{vibe_auth_modal_test,vibe_account_center_test,vibe_l10n_guard_test,vibe_legacy_ui_guard_test}.dart`

### 内部实施分步（串行收口：先锁后端契约 → 再接客户端 UI → 最后全栈验证与 Architect 评审）

#### Step 1 · 服务端 `deploy/api/`（数据迁移 + 鉴权端点 + 站长管理 + CLI）
1. **数据模型与迁移**：
   - 在 `deploy/api/app/models.py` 新增 `AccessPass` ORM 模型；
   - 新增 Alembic 迁移 `deploy/api/alembic/versions/0002_vip_access_passes.py`（`down_revision = "0001_initial_user_system"`），兼容 PostgreSQL 18 与 SQLite。
2. **密码学与频控原语（`deploy/api/app/security.py`）**：
   - 新增 16 位高熵通行码生成 `generate_access_pass_code(16)`、规范化 `normalize_access_pass_code`、格式化 `format_access_pass_code`（`XXXX-XXXX-XXXX-XXXX`）、脱敏提示 `mask_access_pass_code`（`A7K9-••••-Q5W6`）与哈希 `hash_access_pass(code, token_secret)`（复用 HMAC-SHA256）；
   - 新增有界内存滑窗 IP 失败限流器（15 分钟 `>= 10` 次失败返回 `429` + `retry_after`，上限条目防内存增长）。
3. **数据库事务层（`deploy/api/app/db.py`）**：
   - `create_vip_user_and_pass(...)`：单事务建 `role="user", phone_hmac=None, onboarding_done=True` 独立账号 + 写入 `access_passes`（仅存 `pass_hash` 与 `code_hint`）；
   - `list_access_passes(...)`：联表聚合目标账号昵称、状态、已绑设备数与活跃会话数；
   - `reissue_access_pass(...)`：为同一非管理员未注销账号签发新通行码，默认原子作废该用户旧未过期码（不影响已激活设备）；
   - `revoke_access_pass(..., revoke_sessions=bool)`：仅作废链接，或原子作废全部链接 + 吊销该用户所有 `UserSession` + `users.status = 'disabled'`；
   - `redeem_access_pass(...)`：单事务条件 `UPDATE ... WHERE used_count < max_uses AND revoked_at IS NULL AND expires_at > :now` 原子防超发，签发本机独立 `UserSession` 并尝试绑定 `device_id`。
4. **FastAPI 路由与 CLI**：
   - 在 `deploy/api/app/main.py` 注册 `GET /api/vr/admin/passes`、`POST /api/vr/admin/passes`、`POST /api/vr/admin/passes/{pass_id}/reissue`、`DELETE /api/vr/admin/passes/{pass_id}`（全部 `require_admin_async` + 回收权限时调用 `signal_hub.kick_user(user_id)`）及 `POST /api/vr/auth/pass-login`（与 `/api/vr/auth/sms/login` 同构返回，0 泄露明文通行码至日志）；
   - 新增运维 CLI `deploy/api/app/manage_passes.py`（`create` / `list` / `reissue` / `revoke`）。
5. **后端测试（`deploy/api/tests/`）**：
   - 覆盖正常创建与兑换（多台不同 `device_id` 同账号独立 Token、设备列表互见、同账号 `connect-ticket` 畅通、与站长账号完全多租户隔离）、并发防超发、过期/用尽/吊销拒绝、非管理员 `403`、补发新码归入同一账号、`revoke_sessions=true` 踢断会话与 WSS、IP 失败限流 `429`、Alembic 迁移升降级测试，以及 0 明文码入库核验。

#### Step 2 · Flutter macOS 客户端（站长自助发码 + Deep Link / 通行码激活 + 无手机号适配）
1. **认证服务与通行码提取（`flutter/lib/common/vibe_auth_service.dart`）**：
   - 新增 `VibeAccessPassItem`、`VibeIssuedAccessPass`、`extractPassCodeFromInput(String raw)`（兼容纯码、`viberemote://activate?code=...` 与完整分享文案）、`formatAccessPassCode`、`VibePassLinkCoordinator`（纯内存冷热启动队列，绝不落盘、不打印明文）；
   - 扩展 `VibeAuthService`：`loginWithPass(...)`、`fetchAdminPasses()`、`createAdminPass(...)`、`reissueAdminPass(...)`、`revokeAdminPass(..., revokeSessions: bool)`，补齐 `INVALID_PASS` / `PASS_EXPIRED` / `PASS_EXHAUSTED` 双语错误映射。
2. **Deep Link 安全接力（`flutter/lib/common.dart` & `flutter/lib/desktop/pages/vibe_home_workbench.dart`）**：
   - 在 `handleUriLink` 识别 `uri.authority == 'activate'`，**脱敏日志绝不打印含 `code` 的明文 URI**，校验并转交 `VibePassLinkCoordinator` + `windowOnTop(null)`；
   - 在 `vibe_home_workbench.dart` 监听并弹出 `VibeGlassDialogShell` 二次确认弹窗（区分未登录激活 vs 已登录切换警示），确认后静默完成兑换与设备表刷新。
3. **登录弹窗兜底入口（`flutter/lib/desktop/widgets/vibe_auth_modal.dart`）**：
   - 底部低权重入口「使用专属通行码」→ 原地单输入框（自动从粘贴内容提取 16 位码）→ 勾选协议 → 一键激活跳过 Onboarding。
4. **站长专属管理面板（`flutter/lib/desktop/widgets/vibe_account_center_modal.dart` & `vibe_home_workbench.dart`）**：
   - 严格门控 `user.hasAdminRole`（普通用户完全不可见）；
   - 侧边栏站长卡片增设「免登录直通链接」快捷按钮直达账号中心展开创建表单；
   - 账号中心新增「免登录直通链接 · 仅你可见」区块：生成表单（称呼 / 激活台数 / 有效期 / 备注）、一次性明文分享卡（「复制发送文案」「复制链接」「复制通行码」）、列表（脱敏码、激活数、绑定设备数、状态徽标、「补发」「停用」「收回权限」二次确认）。
5. **无手机号专属账号兼容与 100% 双语**：
   - `user.maskedPhone.isEmpty` 时：身份卡与账号中心展示「专属通行账号 / Direct Access」、隐藏「换绑手机号」与「短信注销账号」；
   - 全部新增中英文案集中录入 `flutter/lib/common/vibe_l10n/vibe_strings_workbench.dart`（零工程师黑话、零硬编码中文）。
6. **客户端测试（`flutter/test/`）**：
   - 补充通行码提取/格式化单测、Deep Link 冷热启动确认弹窗（含已登录切换警告与取消不覆盖会话）、登录弹窗通行码登录、站长管理面板可见性（普通用户隐藏 / 站长创建-一次性复制-补发-停用-收回权限）及无手机号账号中心隐藏换绑/注销项测试，并确保 `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart` 全绿。

### 验收标准（DoD）
- [x] `pytest deploy/api/tests/` 全绿（`63 passed`，含新增 `test_vip_passes.py` 12 项并发/隔离/限流/迁移/CLI 测试），`vr_assert_static_isolation deploy` 通过，`deploy/docker-compose.yml` 与 `deploy/nginx/nginx.conf` 0 改动；
- [x] `git submodule status` 洁净，`src/**` 与 `libs/**` 0 改动，0 新增 FRB；
- [x] `flutter analyze --no-pub` 0 新增 issues，`flutter test --no-pub` 全绿（定向 `44/44`、全量 `+601 ~2`，含 `vibe_vip_pass_test.dart`、`vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart`）；
- [x] 通过 **VibeRemote Architect** 1+1 独立安全审查（闭合 `P1-1` 冷启动 `windowManager.hide()` 竞态后获 `APPROVE · 0 P0 / 0 P1 / 0 P2`）；
- [x] 同步更新本文件与 `docs/viberemote/roadmap.md` 状态，并清晰汇报未验证边界（线上部署 `alembic upgrade head`、双 Mac 真机微信/飞书发送链接点击冷/热启动拉起与同账号免密直连实测）。
