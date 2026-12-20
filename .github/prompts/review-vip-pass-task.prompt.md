---
description: "独立只读深度审查 VibeRemote「站长专属免登录通行码与一键直通链接（VIP Access Pass）」交付（Phase 1O · V1）：按第一性原理 × VibeRemote 7 大红线 × code-review 过滤门核验 0 改动 Rust/FRB/hbb_common / 0 改动 Compose 与 Nginx / 阿里云 YangLao 与 SunnyNest(CIT) 双项目零侵入 / 公开 Fork 零泄密 / 80-bit 高熵零明文落库零日志 / 并发原子防超发与防爆破限流 / 管理员硬边界与禁止创建 admin / 收回权限同步踢断 WSS / Deep Link 二次确认防劫持 / 无手机号账号兼容 / 100% VibeL10n 双语与零 BackdropFilter，不修改代码、不凑数。Use when: 审查 VIP 通行码任务、审查免登录链接任务、审查 vip-pass、独立复审 V1、review-vip-pass-task。"
mode: agent
---

# 独立只读审查 VibeRemote 站长专属免登录通行码任务：${input:phase:任务编号或子切片，如 V1 / V1-backend / V1-client（留空按 git status / git diff 自动识别）}

请使用 [code-review](../skills/code-review/SKILL.md) 对本次 **VibeRemote「站长专属免登录通行码与一键直通链接（Phase 1O）」** 研发任务 **${input:phase}**（留空时按 `git status` / `git diff` 自动识别改动范围）的全部改动（含新增未跟踪文件）执行一次严格、**只读**的第一性原理深度审查（⛔ **绝不修改任何代码或文档，绝不执行 `git add / commit / push` 或任何 `--apply` 命令**）。

---

## 一、审查基准

1. **核心规格与大纲**：
   - 必读：[spec.md](../../docs/viberemote/vip-pass/spec.md)、[outline.md](../../docs/viberemote/vip-pass/outline.md)、[user-system-spec.md](../../docs/viberemote/user-system-spec.md)、[aliyun-resource-spec.md](../../docs/viberemote/infra/aliyun-resource-spec.md)、[AGENTS.md](../../AGENTS.md)。
   - 工程 SSOT：[安全与隔离规范](../instructions/security.instructions.md)、[Flutter Apple 规范](../instructions/flutter-apple.instructions.md)、[完成标准 DoD](../instructions/definition-of-done.instructions.md)。
2. **源码归属核对**：仅审查本次 diff 及新增文件引入的问题，严禁把未触碰的既有历史代码算作本次阻断发现。
3. **只读实证校验**：可执行只读校验命令核实（`git status` / `git diff` 秘密扫描、`git submodule status`、`./deploy/lib/isolation-guard.sh`、`pytest deploy/api/tests/`、`flutter analyze --no-pub`、`flutter test --no-pub`），绝不改文件。

---

## 二、重点审查维度（第一性原理 × 免登录鉴权安全红线）

### 1. 工程硬边界、阿里云零侵入与防泄密（P0 · 最先查）
- `src/**`、`libs/**`、`libs/hbb_common` 是否 0 改动？`src/flutter_ffi.rs` 是否 0 新增 FRB 导出？
- `deploy/docker-compose.yml` 与 `deploy/nginx/nginx.conf` 是否 0 改动？是否 100% 未触碰 `YangLao`（`/opt/yanglao`、`80/443`、`172.28.0.0/16`、`yanglao_prod`）与 `SunnyNest (CIT)`（`/opt/cit`、`8443`、`172.30.0.0/16`、`cit_prod`）？
- Alembic `0002` 迁移是否只增表 `access_passes`、未破坏现有 `users` 等表数据、且同时兼容 PostgreSQL 18 与 SQLite？
- diff、测试、日志、异常消息与 CLI 输出是否 **0 真实 IP、0 真实云资源 ID、0 私钥/密码/Token、0 明文通行码写入数据库或日志**？

### 2. 通行码密码学、并发防超发与防爆破（P0 · 极高危）
- **熵值与零明文落库（P0）**：通行码是否严格使用密码学安全随机源（`secrets`）生成 16 位无歧义字符（`>= 80 bit` 熵）？数据库是否只存 `HMAC-SHA256` 哈希与脱敏 `code_hint`？明文码是否仅在创建/补发响应返回一次？
- **并发防 TOCTOU（P0）**：`redeem_access_pass` 是否在单数据库事务内使用条件 `UPDATE ... WHERE used_count < max_uses AND revoked_at IS NULL AND expires_at > :now` 并检查 `rowcount == 1`（而非先 SELECT 再 UPDATE 的竞态写法）？
- **防枚举与限流（P0/P1）**：`POST /api/vr/auth/pass-login` 是否具备有界内存的来源 IP 失败滑窗限流（防止内存无限增长 DoS）？不存在、已吊销、账号已禁用是否统一返回 `400 INVALID_PASS` 避免泄露内部状态？
- **强制过期与独立会话（P0）**：是否强制 `expires_at`（拒绝永不过期或越界值）？同一通行码多次激活是否每次都为当前设备签发独立随机 `access_token`（杜绝多机共享同一 Token）？

### 3. 权限隔离与一键收回闭环（P0 · 极高危）
- **管理员强校验（P0）**：`GET/POST/DELETE /api/vr/admin/passes*` 与 `reissue` 是否全部经过 `require_admin_async`？普通用户调用是否均返回 `403`？
- **禁止提权与多租户隔离（P0）**：通行码创建的 `User` 是否硬编码 `role == "user"`？`reissue` 是否严格拒绝为 `role == "admin"` 账号签发通行码？新账号与站长账号在 `/api/vr/devices`、`/api/vr/connect-ticket`、`/api/vr/signal` 下是否 100% 物理隔离？
- **收回权限彻底性（P0/P1）**：`DELETE ...?revoke_sessions=true` 是否原子作废该用户全部通行码 + 吊销全部 `UserSession` + 禁用用户 + 调用 `signal_hub.kick_user(user_id)` 踢断在途 P2P 信令连接？

### 4. 客户端 Deep Link 安全、无手机号兼容与视觉红线（P0/P1）
- **防恶意 Deep Link 劫持与零日志泄漏（P0）**：
  - `handleUriLink` 命中 `viberemote://activate?...` 时是否严格脱敏日志（**绝不 `debugPrint` 含明文 `code` 的 URI**）？
  - 是否 **100% 经弹窗二次确认**后才调用 `pass-login`（绝不静默兑换或静默覆盖现有登录态）？已登录态是否给出清晰切换账号警告？
  - 冷启动暂存 `pendingCode` 是否仅存内存并在确认/取消后立即清空？
- **普通用户隐藏 & 无手机号兼容（P1）**：
  - 非管理员用户是否在侧边栏与账号中心 100% 看不到任何直通链接/邀请码管理入口？
  - 无手机号账号（`maskedPhone.isEmpty`）在侧边栏身份卡、账号中心头部是否避免显示空 `+86 `，并正确隐藏「换绑手机号」与「短信注销账号」入口，同时完整保留改昵称、免密开关、设备管理与登出？
- **双语、零黑话与零 `BackdropFilter`（P1）**：
  - 全部新增文案是否走 `VibeL10n`（中/英齐全、无工程师黑话）且过 `vibe_l10n_guard_test.dart`？
  - 是否 0 新增每帧 `BackdropFilter` 且过 `vibe_legacy_ui_guard_test.dart`？

---

## 三、审查纪律与输出要求

- 严格执行 [code-review Step 2](../skills/code-review/SKILL.md) 的 **4 道现实可达性过滤门** 与 **Auto-Drop 黑名单**；
- **允许且鼓励在无真实缺陷时直接输出 `APPROVE（0 P0 / 0 P1 / 0 P2）`，严禁凑数**；
- 按固定 4 段输出：① 审查总结（结论、范围与回归面）；② 红线核验矩阵；③ 证据边界表（已执行的只读命令与测试结果 vs 待上线/双 Mac 真机实测边界）；④ 发现明细（按 P0 → P1 → P2 排序，无发现则直出干净 `APPROVE`）。
