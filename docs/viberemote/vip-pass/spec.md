# VibeRemote · 站长专属免登录通行码与一键直通链接规格书（VIP Access Pass · V1.0）

> **文档状态**：`评审就绪（Production-Ready Spec · V1.0）`  
> **适用版本**：VibeRemote macOS（复用既有 `VibeGlass` `U01` / `U04` 视觉体系）& `vr/api` v2.1+  
> **关联基线**：[user-system-spec.md](../user-system-spec.md) · [roadmap.md](../roadmap.md) · [aliyun-resource-spec.md](../infra/aliyun-resource-spec.md) · [macos-ui-spec.md](../design/macos-ui-spec.md) · [AGENTS.md](../../../AGENTS.md)

---

## 1. 背景、目标与非目标

### 1.1 业务背景
当前 VibeRemote 多用户体系（[user-system-spec.md](../user-system-spec.md)）仅提供**中国大陆 `+86` 手机号 + 内测邀请码 + 阿里云短信验证码**单一登录方式。在向特殊对象（如公司老板、海外无 `+86` 手机号同事、定向 VIP 试用者）交付使用时存在两类实际摩擦：
1. **体验摩擦过重**：需要经历「找站长要邀请码 → 输手机号 → 收短信 → 新手引导」四步，对海外号码甚至完全不可用；
2. **未登录态能力不全**：未登录虽可做基础 ID+密码直连，但缺少云端「我的设备」、同账号 45 秒一次性票据免密秒连，且无法接入 `/api/vr/signal` WSS 信令跑 `vibe_p2p` `L0–L5` 增强打洞与 `VRP2` 热切（公网下容易一直卡在 `3 Mbps` `hbbr` 中继）。

### 1.2 核心产品目标
1. **站长客户端内自助发码（可无限复用、仅站长可见）**：站长在自己已登录的 VibeRemote macOS 客户端内（与「我的邀请码 · 仅你可见」同级）一键为某位指定对象创建**独立专属账号 + 一键直通链接**（`viberemote://activate?code=XXXX-XXXX-XXXX-XXXX`）与可直接转发的引导文案；普通用户界面完全不可见，后端接口强校验 `role == 'admin'`。
2. **受邀者 1 步免手机号即用（满血体验）**：对方安装**完全相同的公版签名公证 DMG** 后，点击直通链接（或在登录弹窗底部粘贴链接/通行码）经一次安全确认弹窗即可直接登录并绑定本机 Mac，跳过手机号、短信验证码、邀请码与新手引导，立享完整云端设备列表、同账号多机免密秒连与 `vibe_p2p` 增强 P2P 打洞；后续正常享受公版自动更新。
3. **严格多租户隔离与完整可控回收（P0 安全红线）**：
   - 每位受邀对象拥有独立 `user_id`（`role = 'user'`，**绝不共享站长账号**，双方设备列表与免密票据 100% 物理隔离）；
   - 受邀对象的多台设备（如家里 Mac + 办公室 Mac）激活同一条通行码后，**每台设备独立签发各自的 `UserSession`（独立 `access_token` 与 `device_id`）**，并归属同一个专属 `user_id` 实现彼此免密秒连；
   - 站长可随时在客户端内「**为同一用户补发新链接**」（换新 Mac 无缝并入原账号）、「**停用链接**」（仅停发新机，已登录设备不受影响）或「**收回全部权限**」（作废链接 + 吊销该账号全部会话 + 踢断 `/api/vr/signal` WSS）。
4. **最小侵入与零回归**：**0 改动 Rust 核心（`src/**`、`libs/**`）**、**0 新增 FRB**、**0 改动 `deploy/docker-compose.yml` 与 `deploy/nginx/nginx.conf`**（`/api/vr/auth/pass-login` 自动命中既有 `location /api/vr/auth/` 限流与 `no-store` 策略），**100% 零触碰 `YangLao` 与 `SunnyNest (CIT)`**。

### 1.3 明确非目标（Non-Goals · V1.0 范围控制）
- ❌ 不新增公开网页中转落地页（先聚焦零外部依赖的 `viberemote://` 直通链接 + 粘贴通行码双保险；未来如需 `https://` 引导页可增量扩展）。
- ❌ 不允许普通用户自建或转发免登录通行码；绝不允许创建 `role == 'admin'` 的通行码账号。
- ❌ 不开放无鉴权匿名使用 `vr/api` 设备列表或 `/api/vr/signal` P2P 信令。
- ❌ 不为免手机号账号另造“短信注销”流程；无手机号账号由站长侧「收回权限」统一管理，用户本人仍可在账号中心自由修改昵称、管理设备、退出登录。

---

## 2. 安全与密码学设计（P0 红线）

| 安全维度 | 锁定设计 | 防御目标 |
| :--- | :--- | :--- |
| **高熵通行码格式** | 16 位无歧义大写字母数字（复用 `app/security.py::INVITE_ALPHABET` 32 字符集，`32^16 = 2^80` 80-bit 熵），展示格式 `XXXX-XXXX-XXXX-XXXX`；输入解析自动去空格、连字符并转大写，且支持直接从整段 `viberemote://activate?code=...` 或分享文案中自动提取 | 数学杜绝在线暴力猜测，同时免去人工输入出错与链接不可点击时的挫败感 |
| **零明文落库** | 数据库 `access_passes` 表**仅存 `pass_hash = HMAC-SHA256(token_secret, normalized_code)`**（64 hex）与脱敏摘要 `code_hint`（如 `A7K9-••••-Q5W6`）；明文码仅在创建 / 补发 API 的单次 HTTP 响应中返回一次，绝不落库、绝不写任何日志 | 即使数据库备份泄露也无法伪造登录 |
| **原子防超发（防 TOCTOU）** | 兑换接口在单事务内执行条件更新：`UPDATE access_passes SET used_count = used_count + 1 WHERE id = :id AND revoked_at IS NULL AND used_count < max_uses AND (expires_at IS NULL OR expires_at > :now)`，严格断言影响行数 `== 1` 后才签发 `UserSession` | 并发重放绝不突破 `max_uses` 限额 |
| **双层防爆破限流** | 传输层：自动命中 `deploy/nginx/nginx.conf` `location /api/vr/auth/`（`vr_auth_limit` `2r/s burst=10` + `Cache-Control: no-store`）；应用层：按来源 IP 内存滑动窗口统计失败次数（15 分钟内失败 `>= 10` 次返回 `429 RATE_LIMITED` + `retry_after`），匹配采用常量时间比对；不存在、已吊销、账号已禁用统一返回 `400 INVALID_PASS` | 防止跨 IP 慢速枚举与状态探测 |
| **强制有效期与配额上限** | 链接必须设置有效期：`1..365` 天（默认 `14` 天）；单条通行码 `max_uses` 范围 `1..50`（默认 `5`）；对应专属账号 `max_devices` 范围 `1..32`（默认 `max(10, max_uses)`），`role` 写死 `"user"` | 限制链接转发暴露窗口与设备滥用 |
| **Deep Link 二次确认（防 CSRF / 恶意网页劫持）** | 客户端收到 `viberemote://activate?code=...` 时**严禁静默兑换或覆盖当前会话**；必须弹窗要求用户显式点击「立即激活」；若当前已登录某账号，弹窗显著标红提示「当前已登录 <用户名>，继续激活将退出当前账号并切换为新的专属账号」 | 防止恶意网页诱导切换账号或站长本人误点自己生成的链接 |
| **日志与本地存储零泄露** | `pendingPassCode` 仅暂存内存直至消费或关闭弹窗，**绝不写入磁盘配置或打 `debugPrint`/`log` 明文**；`handleUriLink` 命中 `activate` 路径时对 URI 脱敏（严禁打印 `?code=...` 明文） | 杜绝本机日志或崩溃报告泄露通行码 |

---

## 3. 数据模型与 Alembic 迁移契约

### 3.1 复用既有 `users` 表（0 表结构变更）
[models.py](../../../deploy/api/app/models.py) 中 `User.phone_e164_enc` 与 `User.phone_hmac` 已原生支持 `nullable=True`：
- 创建专属免登录用户时：
  - `id`: `uuid4()`
  - `username`: `f"vip_{uuid4().hex[:12]}"`（唯一）
  - `display_name`: 站长输入的对方称呼（2–24 字符，过滤控制字符与纯空白，允许 1 字称呼如 `1..24` 字符以便中文单姓/简称，严格拒绝空串）
  - `phone_e164_enc = None`、`phone_hmac = None`、`phone_masked = ""`
  - `role = "user"`（硬编码，绝不允许 `"admin"`）
  - `status = "active"`
  - `max_devices`: `1..32`（默认 `max(10, max_uses)`）
  - `allow_passwordless = True`
  - `onboarding_done = True`（激活后直达主工作台，免走新手引导）

### 3.2 新增表 `access_passes`（Alembic `0002_vip_access_passes.py`）
新建增量迁移 `deploy/api/alembic/versions/0002_vip_access_passes.py`（`down_revision = "0001_initial_user_system"`），严格兼容 PostgreSQL 18 与 SQLite：

| 字段 | 类型 | 约束 / 说明 |
| :--- | :--- | :--- |
| `id` | `String(36)` | PK（UUID） |
| `pass_hash` | `String(64)` | `UNIQUE NOT NULL`（HMAC-SHA256 hex） |
| `code_hint` | `String(32)` | `NOT NULL`（如 `A7K9-••••-Q5W6`） |
| `user_id` | `String(36)` | `FK users.id ON DELETE CASCADE NOT NULL`（建索引 `idx_access_passes_user_id`） |
| `max_uses` | `Integer` | `NOT NULL`，`1..50` |
| `used_count` | `Integer` | `NOT NULL DEFAULT 0` |
| `note` | `String(128)` | `NOT NULL DEFAULT ''` |
| `created_by` | `String(64)` | `NOT NULL`（管理员 `user_id` 或 `"cli"`） |
| `created_at` | `BigInteger` | `NOT NULL` |
| `expires_at` | `BigInteger` | `NOT NULL`（强制有界过期时间） |
| `revoked_at` | `BigInteger` | `NULL`（非空即已作废） |

> 同步检查 `deploy/api/docker-entrypoint.sh`：容器启动自动执行 `alembic upgrade head`，现有生产/开发环境 `vr/api` 升级时幂等建表，**零停机改造风险、零触碰 `YangLao` / `SunnyNest (CIT)` 数据库**。

---

## 4. 后端 REST API 与 CLI 契约（`deploy/api/`）

### 4.1 站长管理端点（全部强制 `require_admin_async`，非管理员 `403`）

#### 1) `GET /api/vr/admin/passes` — 查询专属通行码列表
- **响应 `200`**：
  ```json
  {
    "passes": [
      {
        "id": "uuid",
        "user_id": "uuid",
        "display_name": "老板",
        "code_hint": "A7K9-••••-Q5W6",
        "max_uses": 5,
        "used_count": 2,
        "remaining_uses": 3,
        "max_devices": 10,
        "bound_devices_count": 2,
        "active_sessions_count": 2,
        "user_status": "active",
        "note": "家里 MBP + 公司 Mac mini",
        "created_at": 1797740000,
        "expires_at": 1798949600,
        "revoked": false,
        "expired": false,
        "is_active": true
      }
    ],
    "server_time": 1797741234
  }
  ```
- 排序：按 `created_at DESC`，最多返回最近 `200` 条。

#### 2) `POST /api/vr/admin/passes` — 新建专属账号并签发直通通行码
- **请求体**：
  ```json
  {
    "display_name": "老板",
    "max_uses": 5,
    "max_devices": 10,
    "expires_in_days": 14,
    "note": "家里 MBP + 公司 Mac mini"
  }
  ```
  - 校验：`display_name` 去除首尾空白后 `1..24` 字符且无控制字符；`max_uses` `1..50`（默认 `5`）；`max_devices` 可选 `1..32`（默认 `max(10, max_uses)`，不得小于 `1`）；`expires_in_days` `1..365`（默认 `14`）；`note` `<= 128` 字符且无控制字符。
- **响应 `200`**（仅此一次返回明文 `formatted_code` 与 `activate_url`）：
  ```json
  {
    "pass": { "...同列表单项..." },
    "code": "A7K9M2P4X8N3Q5W6",
    "formatted_code": "A7K9-M2P4-X8N3-Q5W6",
    "activate_url": "viberemote://activate?code=A7K9-M2P4-X8N3-Q5W6"
  }
  ```

#### 3) `POST /api/vr/admin/passes/{pass_id}/reissue` — 为同一专属账号补发新通行码
- 适用场景：老板换新电脑或原链接已过期/用尽，需把新电脑接入**同一专属账号**共享设备列表与免密直连。
- 校验：原 `pass_id` 对应 `user_id` 必须存在、非 `admin`、且未注销（若 `user.status == "disabled"` 且显式带 `reactivate_user: true` 可重新激活，否则返回 `409 ACCOUNT_DISABLED`）。
- 请求体（均可选）：`max_uses`（默认 `3`）、`expires_in_days`（默认 `14`）、`note`（默认沿用原备注）、`revoke_previous`（默认 `true`，自动作废该用户此前未过期的旧通行码，不影响已激活设备的 `UserSession`）。
- 响应 `200`：结构与 `POST /api/vr/admin/passes` 完全一致（一次性返回新 `formatted_code` 与 `activate_url`）。

#### 4) `DELETE /api/vr/admin/passes/{pass_id}` — 停用通行码（可选一键收回权限）
- Query 参数：`revoke_sessions=false|true`（默认 `false`）
  - `revoke_sessions=false`（停用链接）：仅设置 `access_passes.revoked_at = now`，已激活的 Mac 仍可正常使用；
  - `revoke_sessions=true`（收回全部权限）：单事务内作废该用户名下全部活跃通行码 + 吊销该用户全部 `UserSession` + 将 `users.status = 'disabled'`，并立即触发 `signal_hub.kick_user(user_id)` 踢断在线 `/api/vr/signal` WSS 连接！
- 响应 `200`：`{"ok": true, "id": "<pass_id>", "revoked_sessions": <int>}`。

### 4.2 公共激活端点（免登录可调，受双层限流保护）

#### `POST /api/vr/auth/pass-login` — 凭通行码一键免手机号登录
- **请求体**（字段风格与 `POST /api/vr/auth/sms/login` 保持一致）：
  ```json
  {
    "code": "A7K9-M2P4-X8N3-Q5W6",
    "id": "123456789",
    "uuid": "device-uuid",
    "deviceInfo": {
      "name": "Boss-MacBook-Pro",
      "os": "macOS",
      "version": "1.5.36"
    }
  }
  ```
- **行为**：
  1. 校验 IP 失败限流窗口（超限直接 `429 RATE_LIMITED` + `retry_after`）；
  2. 规范化通行码（去空格/连字符、转大写、校验 `^[A-Z0-9]{16}$`），计算 `pass_hash = HMAC-SHA256(token_secret, normalized)`；
  3. 单事务原子查验 + 扣减 `used_count` + 为本机签发独立随机 `access_token`（有效期遵循 `cfg.token_ttl_seconds`）+ 若 `id` 合法则自动绑定本机至 `user_devices`（遇配额上限时与短信登录一致：登录成功但返回 `device_bound: false, quota_exceeded: true`）；
  4. **响应 `200`**：**与 `/api/vr/auth/sms/login` 完全同构**（含 `access_token`、`token_type: "Bearer"`、`expires_in`、`is_new_user: false`、`device_bound`、`quota_exceeded`、`user`），确保客户端 `VibeAuthService` 与 Rust `LocalConfig("access_token")` 无缝复用零分叉！
- **错误码**：
  - `400 INVALID_PASS`：格式无效 / 通行码不存在 / 已吊销 / 账号已禁用（统一口径防枚举）
  - `400 PASS_EXPIRED`：通行码已过有效期
  - `400 PASS_EXHAUSTED`：通行码激活次数已用完
  - `429 RATE_LIMITED`：尝试过于频繁（附 `retry_after`）

### 4.3 服务端 CLI 工具（运维兜底）
新增 `deploy/api/app/manage_passes.py`（结构对齐 [manage_invites.py](../../../deploy/api/app/manage_invites.py)，复用 `_validate_database_url` 防误操作生产/共宿数据库）：
- `python -m app.manage_passes create --display-name "Boss" --max-uses 5 --expires-in-days 14 --note "..."`
- `python -m app.manage_passes list`
- `python -m app.manage_passes reissue <pass_id> [--max-uses 3] [--expires-in-days 14]`
- `python -m app.manage_passes revoke <pass_id> [--revoke-sessions]`

---

## 5. 客户端协议与 UI/UX 规格（Flutter macOS）

### 5.1 URL Scheme Deep Link 协议（复用现有 `VR_URL_SCHEME = viberemote`）
- **链接格式**：`viberemote://activate?code=XXXX-XXXX-XXXX-XXXX`（`urlLinkToCmdArgs` / `handleUriLink` 同时兼容大小写与去连字符，并严格对 `code` 长度与字符集做白名单过滤）。
- **冷热启动接力**：
  - 新增轻型内存协调器 `VibePassLinkCoordinator`（位于 `flutter/lib/common/vibe_auth_service.dart` 或独立小文件，仅内存持有 `pendingCode`，**不落盘、不打印明文**）；
  - [common.dart](../../../flutter/lib/common.dart) 的 `handleUriLink` 在解析到 `uri.authority == 'activate'` 时：**不打印含 `code` 的原始 URI 日志**，提取规范化后的通行码交给 `VibePassLinkCoordinator.submit(code)` 并调用 `windowOnTop(null)`；
  - [vibe_home_workbench.dart](../../../flutter/lib/desktop/pages/vibe_home_workbench.dart) 在 `initState` / 监听回调中消费待处理通行码，弹出 `VibeGlassDialogShell` 确认弹窗（**0 每帧 `BackdropFilter`**）：
    - 未登录态：「使用专属直通链接激活 VibeRemote」+ 说明“无需手机号或验证码，将为你绑定本机并同步设备” + 按钮「取消」「立即激活」；
    - 已登录态：增加醒目琥珀/珊瑚警示条「当前已登录 <当前昵称>，继续激活将切换为新的专属账号」+ 按钮「保持当前账号」「切换并激活」；
  - 点击确认后调用 `VibeAuthService.loginWithPass(code)` → 持久化 `access_token` → 刷新 `VibeDevicesController` → Toast 提示「激活成功，欢迎使用 <昵称>」。

### 5.2 登录弹窗兜底入口（克制不扰民）
- 在 [vibe_auth_modal.dart](../../../flutter/lib/desktop/widgets/vibe_auth_modal.dart) 底部「暂不登录」旁，增加一个极低视觉权重的文字入口：**「使用专属通行码」**（英文：`Use Access Pass`）；
- 点击后原地切至单输入框视图（不破坏普通手机号登录主路径）：
  - 输入框支持粘贴 **16 位通行码** 或 **整条 `viberemote://activate?code=...` 链接** 或 **整段分享文案**（前端纯函数 `extractPassCodeFromInput(raw)` 自动提取合法 16 位码并格式化为 `XXXX-XXXX-XXXX-XXXX`）；
  - 需勾选《用户协议》和《隐私政策》（与主登录一致），点击「立即激活」直接完成登录并关闭弹窗（跳过新用户 Onboarding）。

### 5.3 站长专属管理 UI（仅 `user.hasAdminRole == true` 可见）
1. **侧边栏快捷入口（[vibe_home_workbench.dart](../../../flutter/lib/desktop/pages/vibe_home_workbench.dart)）**：
   - 在现有仅站长可见的 `_buildAdminInviteQuickCard` 中，不增加多余大卡片撑高侧栏，而是在底部操作区并排新增一个琥珀金轻量按钮 **「免登录直通链接」**，点击直接打开账号中心并自动展开创建直通链接表单。
2. **账号中心完整管理面板（[vibe_account_center_modal.dart](../../../flutter/lib/desktop/widgets/vibe_account_center_modal.dart)）**：
   - 紧邻现有「我的邀请码 · 仅你可见」区块，新增同风格 `VibeGlass` 琥珀金区块 **「免登录直通链接 · 仅你可见」**；
   - **创建表单**（折叠/展开）：
     - 对方称呼输入框（必填，placeholder 如“例如：老板 / Alex”）
     - 可激活设备数胶囊：`2 台` / `5 台`（默认）/ `10 台`
     - 链接有效期胶囊：`7 天` / `14 天`（默认）/ `30 天` / `90 天`
     - 备注输入框（选填）
     - 主按钮：「生成直通链接」
   - **刚生成的一次性明文分享卡**（生成或补发成功后内联高亮展示）：
     - 展示脱敏外的新鲜完整直通链接与 16 位通行码；
     - 三个一键操作：**「复制发送文案」**（推荐，含链接 + 备用通行码 + 1 句自然人话指引）、**「复制链接」**、**「复制通行码」**；
     - 提示语：「为保障账号安全，关闭后将不再显示完整链接；后续可随时为对方补发新链接」。
   - **管理列表**：
     - 每行显示：`display_name` + `code_hint`（等宽字体）+ `已激活 X/Y` + `已绑设备 N 台` + 状态胶囊（生效中 / 已用尽 / 已过期 / 已停用）；
     - 快捷按钮：「**补发**」（一键调用 `/reissue` 并弹出一次性分享卡）、「**停用**」（仅作废链接）、「**收回权限**」（弹 `VibeGlass` 二次确认窗后调用 `DELETE ...?revoke_sessions=true`）。

### 5.4 无手机号专属账号的客户端适配
当 `user.maskedPhone.isEmpty` 时（专属通行账号）：
- 侧边栏身份卡与账号中心头部副标题显示双语自然文案「**专属通行账号** / `Direct Access`」，**绝不显示空 `+86 `**；
- 账号中心自动隐藏「换绑手机号」瓷砖与「短信注销账号」区块（避免无手机号却弹出无法发短信的表单）；
- 完整保留：修改昵称、同账号免密直连开关、设备列表与单机踢下线、退出其他设备、退出登录。

### 5.5 文案与性能硬约束
- **100% 双语（`VibeL10n`）**：所有新增文案统一写入 [vibe_strings_workbench.dart](../../../flutter/lib/common/vibe_l10n/vibe_strings_workbench.dart)（中/英双语齐备，零硬编码中文），通过 `vibe_l10n_guard_test.dart`；
- **零工程师黑话**：严禁在用户界面出现 `HMAC`、`Token`、`Session`、`UUID`、`Deep Link`、`URL Scheme`、`Bearer`、`Alembic` 等技术术语；
- **零每帧 `BackdropFilter`**：新增弹窗/卡片严格复用 `VibeGlassDialogShell` / `VibeGlassCard`，通过 `vibe_legacy_ui_guard_test.dart`。
