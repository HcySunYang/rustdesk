# VibeRemote · 多用户系统与阿里云短信认证产品及技术规格书（Production Spec · V1.3）

> **文档状态**：`评审就绪（Production-Ready Spec · V1.3 含强制邀请码内测机制与阿里云 dev/prod 真资源隔离）`  
> **适用版本**：VibeRemote macOS v1.1+ & `vr/api` v2.0（后续 iOS / iPadOS Phase 2 直接复用同一套 API 与账号体系）  
> **Figma 视觉设计（已完成 V3 邀请码与账号管理走查）**：[VibeRemote · User System & SMS Auth（页面 `29:1085`）](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=29-1085)  
> **关联基线**：[PRD.md](./PRD.md) · [aliyun-resource-spec.md](./infra/aliyun-resource-spec.md) · [macos-ui-spec.md](./design/macos-ui-spec.md) · [step01-audit-and-network.md](./infra/step01-audit-and-network.md)

---

## 1. 背景、目标与设计边界

### 1.1 业务背景
当前 VibeRemote（v1.0 MVP）采用**单人私有模式**：
- `vr/api` 硬编码 `VR_ALLOW_REGISTER=false` 与单一管理员账号 `VR_ADMIN_USERNAME`（`owner`），外部用户无法注册使用；
- `GET /api/vr/devices` 直接合并全局 `devices` 表，缺乏多租户数据隔离；
- macOS 端仍复用上游 RustDesk 原生 `loginDialog()`（`flutter/lib/common/widgets/login.dart`），采用老旧工程风格表单且仅支持“用户名 + 密码”，与 VibeRemote「液态磨玻璃 · 星港舱」体验严重割裂。

### 1.2 核心产品目标
1. **对外开放注册与手机号免密登录**：接入**阿里云号码认证服务 — 短信认证（PNVS）**，无需企业营业执照与漫长运营商签名报备，用户使用中国大陆 `+86` 手机号 + 6 位短信验证码一步完成登录或自动注册。
2. **严格多租户隔离（P0 安全红线）**：每个用户仅可见自己名下绑定设备与个人地址簿；同账号多台 Apple 设备之间自动启用 45s 一次性票据免密秒连（复用既有 `src/vibe_auth.rs`）；跨账号临时连接自动降级回密码 / 弹窗审批，杜绝越权。
3. **彻底替换登录体验与补齐账号中心**：按 Figma `U01`–`U04` 全量落地 `VibeGlass` 液态磨玻璃登录窗、6 位独立格验证码输入、新用户 1 步引导及账号安全中心（改昵称、设备踢下线、换绑手机、自助注销）。
4. **生产级防刷、成本可控与阿里云三项目零侵入**：构建 4 重短信防刷 + 全局日预算熔断 + 灰度放号开关（`invite` / `open` / `closed`），数据库部署严格隔离既有 `YangLao`、`SunnyNest (CIT)` 及同机第三项目。

### 1.3 明确非目标（Non-Goals · V1.0 范围控制）
- ❌ 暂不接入海外手机号短信、邮箱注册、微信/Apple 第三方 OAuth 登录（数据模型预留 `auth_identities` 扩展位）。
- ❌ 暂不做企业多级组织架构、RBAC 团队设备池、商业付费订阅与支付系统（预留 `role` 与 `max_devices` 配额字段）。
- ❌ 暂不新增任何 Flutter-Rust-Bridge（FRB）导出或改动 `libs/hbb_common` 子模块；认证与账号管理全部在 Flutter Dart 层与 `vr/api` 闭环，无缝复用 Rust 端现有 `access_token` 读取与 `connect-ticket` 协议。

---

## 2. Figma 视觉设计索引（`VibeGlass` 极简消费级设计 · V2）

所有设计稿已写入项目规范 Figma 文件 `WGLm5izQ0rOEUII8ELFRd2` 的独立页面 **`User System · SMS Auth & Account`（`29:1085`）**，完全复用 `VibeGlass` Light/Dark 色彩令牌、`V-Prism` 品牌图标与 `Noto Sans SC` / `SF Pro Rounded` / `JetBrains Mono` 字体体系，并已通过程序化零溢出/零术语校验与截图视觉走查：

| 画板 ID | 画板名称 | 尺寸 | Figma `node-id` | 核心覆盖内容 |
|---------|----------|------|-----------------|--------------|
| **`U01`** | 短信验证码登录（极光磨玻璃 · Light） | `1120 × 720` | `34:1214` | [打开 U01](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=34-1214) — 居中单栏极简液态玻璃登录卡（`436 × 524 px`）：`V-Prism` 图标、「登录 VibeRemote」、`+86` 手机号输入、验证码获取、协议勾选、「登录 / 注册」主按钮、底部轻量提示「受邀内测中 · 新用户注册需填写邀请码」与「暂不登录」入口 |
| **`U02`** | 受邀注册与登录核心四态 | `1840 × 680` | `37:1189` | [打开 U02](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=37-1189) — 四张大留白交互卡片：① `01 · 新用户填写邀请码`（仅未注册新用户触发，先验码再发短信）；② `02 · 输入短信验证码`（6 位独立数字方格 + `54s 后重新获取`）；③ `03 · 验证异常与安全验证`（友好错码提示 + 简洁滑块）；④ `04 · 新用户首次使用`（起昵称 + 给这台 Mac 起名） |
| **`U03`** | 短信验证码登录（深空磨玻璃 · Dark） | `1120 × 720` | `34:1280` | [打开 U03](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=34-1280) — Deep Orbit Dark 深空液态玻璃夜间模式，验证暗色磨玻璃折射与高对比输入槽 |
| **`U04`** | 侧边栏账号卡、账号设置 & 邀请码管理 | `1440 × 800` | `37:1290` | [打开 U04](https://www.figma.com/design/WGLm5izQ0rOEUII8ELFRd2/VibeRemote?node-id=37-1290) — 左侧边栏登录/未登录态极简身份卡 + **站长专属「我的邀请码（仅你可见）」一键发码/复制小卡** + 清爽减负版账号设置弹窗（普通用户不可见邀请码卡片） |

### 2.1 UI 文案与「零工程师黑话」红线（强制约束）
面向普通用户的客户端界面**严禁出现任何底层技术或后端架构词汇**：
- ❌ **禁止出现在 UI 中**：`NaCl`、`TLS 1.3`、`E2EE`、`管理员密码登录`、`45 秒一次性票据`、`多租户隔离`、`心跳`、`UID`、`Token`、`阿里云 vr 网关`、`短信轰炸护栏`、`同 IP ≥ 3 次`、`日预算熔断`、`会话有效`。
- ✅ **统一使用自然人话**：`服务正常`、`连接自己的电脑免输密码`、`当前设备`、`刚刚活跃`、`移除`、`退出其他设备`、`验证码不正确，请检查短信内容后重新输入`、`按住滑块向右拖动`。

---

## 3. 核心用户旅程与产品功能规格

### 3.1 前期强制邀请码注册 + 纯短信验证码登录（唯一登录方式）
1. **入口**：未登录用户打开 VibeRemote macOS 时，点击侧边栏「手机号登录」唤起居中极简液态玻璃弹窗 `VibeAuthModal`；仍可点「暂不登录」仅用本机 ID + 密码基础直连。
2. **输入手机号与勾选协议**：默认 `+86`，输入时自动 `3-4-4` 分组显示（`138 0013 8000`），仅接受合法中国大陆 11 位手机号（`^1[3-9]\d{9}$`），发送前必须勾选《用户协议》和《隐私政策》。
3. **强制邀请码门禁（默认 `VR_REGISTRATION_MODE=invite` · 先验码再发短信省短信费）**：
   - 用户输入手机号并点击「获取验证码」后：
     - **已注册老用户**（含 `VR_ADMIN_PHONES` 配置的站长手机号）：服务端直接调用阿里云发送短信验证码，老用户**无需任何邀请码**，0 摩擦直达 6 格验证码输入态（`U02 · 02`）；
     - **未注册新用户且未携带邀请码**：服务端**不调用阿里云发短信（零短信成本损耗）**，返回 `403 INVITE_REQUIRED`，客户端原地切换至 **「输入内测邀请码」卡片（`U02 · 01`）**；
     - 新用户输入 8 位邀请码（支持自动去除 `-` 与空格、不区分大小写，如 `VR26-K8M9`）后点击「验证邀请码并获取短信」→ 服务端校验邀请码有效且未用尽后才调用阿里云发短信 → 进入 6 格验证码输入态，并在最终登录提交时原子扣减 `invite_codes.used_count`。
   - **不发新版热关闭邀请码（旧版客户端 100% 自动兼容）**：客户端**严禁硬编码**邀请码提示文案或拦截门禁，而是每次打开登录弹窗时实时拉取 `GET /api/vr/auth/config`：
     - 当服务端配置 `VR_REGISTRATION_MODE=invite` 时，底部自动展示「受邀内测中 · 新用户注册需填写邀请码」，新用户触发 `403 INVITE_REQUIRED` 进入邀请码卡片；
     - 当未来决定全量放开注册时，**只需在服务端将 `.env.prod` 改为 `VR_REGISTRATION_MODE=open` 并重启 `vr/api`（1 秒生效，无需客户端发新版！）**——包括早已安装在用户电脑上的旧版安装包，打开登录窗底部自动切换为「未注册的手机号验证后将自动创建账号」，点击获取验证码直接放行发短信，彻底不再弹出邀请码卡片。
4. **验证码输入与登录（`U02 · 02`）**：
   - 发送成功后启动 `60s` 倒计时，支持 `⌘V` 粘贴 6 位数字自动填充并提交，支持退格键自动回退上一格。
5. **新用户 1 步欢迎引导（`U02 · 04`）**：
   - 首次注册成功返回 `is_new_user: true`，弹窗原地切至「欢迎使用 VibeRemote」：仅需填写或确认**你的昵称**与**这台 Mac 的名称**（默认读取 macOS 主机名），点击「开始使用」即自动将本台 Mac 绑定至名下并默认开启「连接自己的电脑免输密码」。

### 3.2 站长识别与邀请码管理（仅站长账号可见）
- 客户端与服务端**彻底取消「管理员密码登录」界面与 `POST /api/login` 密码认证**，所有用户（包括站长本人）统一使用**手机号 + 短信验证码**登录。
- **站长身份识别机制**：服务端读取 `.env.prod`（及 `.env.dev`）中的 **`VR_ADMIN_PHONES=<你的 11 位手机号>`**（支持逗号分隔多个手机号，仅存受限 `0600` 本地/远端环境文件，绝不入库）。当命中该手机号时：
  1. **首次登录免邀请码**，直接发送短信并自动创建/升级为 `role = 'admin'`、`max_devices = 32`；
  2. 登录与 `GET /api/vr/me` 返回 `user.role = "admin"`，客户端据此决定显示 `U04` 左下角「我的邀请码（仅你可见）」；普通用户返回 `role = "user"`，界面完全隐藏，且后端所有 `/api/vr/admin/*` 接口强校验 `role == 'admin'`（非管理员直接 `403`）。
- **发码方式（双入口）**：
  - **客户端内一键发码（`U04` 左下角「我的邀请码 · 仅你可见」）**：直接点击「+ 生成新邀请码」（可选可用次数 `1` / `5` / `10`、备注如“给老张”、有效期天数）、一键复制发给朋友、查看已用/剩余次数、以及一键作废未使用的邀请码；
  - **服务端 CLI 工具**：同步提供 `python -m app.manage_invites create --count 5 --max-uses 1 --note "朋友A"`，支持批量生成与运维排查。

### 3.3 多用户设备归属与连接权限规则（UU 远程对齐 + 零越权）

| 场景 | 判定依据 | 行为表现 |
|------|----------|----------|
| **「我的设备」列表展示** | `user_devices(user_id)` ∪ `address_books(user_id)` | 严格按当前登录 `user_id` 过滤，再按设备 ID 关联全局 `devices` 表的硬件信息与心跳在线态；**绝不返回其他用户的设备** |
| **同账号设备直连（A 的 Mac1 → A 的 Mac2）** | 两台设备均有同一 `user_id` 的有效未吊销会话，且 `users.allow_passwordless == true` | 点击「进入桌面 / 文件 / 终端 / 端口」自动向 `vr/api` 申请 45s 一次性 `connect-ticket`，被控端核销通过后**免密秒连** |
| **同账号关闭免密直连** | `users.allow_passwordless == false` | `POST /api/vr/connect-ticket` 返回 `403`，自动降级为 RustDesk 原生固定密码或人工弹窗确认 |
| **跨账号远程协助（A 的 Mac → B 的 Mac）** | `source` 与 `target` 不属同一 `user_id` | `POST /api/vr/connect-ticket` 强制返回 `404`（不暴露目标是否在线或属谁），客户端无缝降级为输入对方固定密码 / 人工点击同意 |
| **设备配额上限** | `COUNT(user_devices WHERE user_id = ?)` ≥ `users.max_devices`（默认普通用户 `5` 台，管理员 `32` 台） | 新设备登录成功但提示“已达设备绑定上限（5/5），请先在账号中心解绑旧设备”——仍可作为控制端查看已有设备，防止无限挂机 |
| **踢下线 / 解除绑定** | 在 `U04` 账号中心点击某台设备的「踢下线 / 解绑」 | 服务端原子设置该 `(user_id, device_id)` 下全部 `user_sessions.revoked_at = NOW()` 并删除 `user_devices` 记录；目标设备下次调用任意 API 即收 `401` 自动退出登录并失去免密资格 |

### 3.4 账号生命周期管理（合规闭环）
1. **修改昵称**：`PATCH /api/vr/me`（2–24 字符，过滤控制字符与纯空白，即时同步所有端显示）。
2. **安全换绑手机号**：双短信验证流程——① 向原绑定手机号发送 `scene=bind_old` 验证码并核验拿到 5 分钟一次性 `rebind_ticket`；② 向新手机号发送 `scene=bind_new` 验证码，携 `rebind_ticket` + 新验证码原子更新 `phone_e164`/`phone_hmac`/`phone_masked`（若新号已注册则返回 `409 Conflict`）。
3. **一键下线其他全部设备**：保留当前请求的 `token_hash`，吊销同一 `user_id` 下其余全部活跃会话。
4. **自助注销账号（符合《个人信息保护法》及 Apple 审核要求）**：
   - 用户输入当前绑定手机号的短信验证码（`scene=delete_account`）并二次确认；
   - 服务端在单个事务内：① 吊销该用户所有 `user_sessions`；② 删除 `user_devices`、`address_books`、`connect_tickets`；③ 将 `users.status = 'deleted'`、清空 `phone_e164` / `phone_hmac` / `display_name`（解除手机号唯一占用，允许后续重新注册全新账号），仅保留脱敏审计记录。

---

## 4. 阿里云号码认证服务（PNVS · 短信认证）对接规格

### 4.1 产品选型与接口契约
- **阿里云产品**：号码认证服务（PNVS）— **短信认证服务（API 版本）**，无需企业资质、个人实名即可开通、当天可用。
- **计费口径**：无免费额度（测试亦计费）；按量付费 `¥0.06 / 条`（月 ≤ 1,000 条，随月量阶梯递减至 `¥0.04`）；可选 12 个月套餐包（1,000 条 `¥54`）；**验证码核验接口 `CheckSmsVerifyCode` 免费**，运营商回执失败不计费。
- **官方 SDK**：Python `alibabacloud-dypnsapi20170525`（通过 `asyncio.to_thread` 卸载同步 HTTP 调用，并配独立超时 `timeout=5s`，严禁阻塞 FastAPI 事件循环）。

#### 4.1.1 发送验证码：`SendSmsVerifyCode`
| 参数 | 锁定值 / 来源 | 说明 |
|------|---------------|------|
| `PhoneNumber` | 11 位大陆手机号（去 `+86` 与空格） | 仅内存透传，不落明文日志 |
| `SignName` | 环境变量 `VR_ALIYUN_SMS_SIGN_NAME` | 控制台“赠送签名配置”中获取的预置公共签名（**不硬编码入仓库**） |
| `TemplateCode` | 环境变量按场景映射：<br>`VR_ALIYUN_SMS_TPL_LOGIN`（如 `100001`）<br>`VR_ALIYUN_SMS_TPL_BIND`（如 `100002`）<br>`VR_ALIYUN_SMS_TPL_VERIFY`（如 `100005`） | 赠送签名必须与赠送模板配套使用 |
| `TemplateParam` | `{"code":"##code##","min":"5"}` | 由阿里云动态生成验证码，确保后续可走免费 `CheckSmsVerifyCode` 托管核验 |
| `CodeLength` | `6` | 6 位验证码 |
| `CodeType` | `1` | 纯数字（方便手机短信自动填充与键盘盲打） |
| `ValidTime` | `300` | 5 分钟有效 |
| `Interval` | `60` | 阿里云侧 60 秒频控（与本地频控双重保险） |
| `DuplicatePolicy` | `1` | 重发覆盖旧码，防旧码重放 |
| `AutoRetry` | `1` | 运营商失败时允许阿里云自动切通道重试，提升到达率 |
| `OutId` | 服务端生成 UUID（`sms_<16hex>`） | 写入 `sms_audit_logs` 便于控制台回执排障 |

#### 4.1.2 核验验证码：`CheckSmsVerifyCode`
- 调用参数：`PhoneNumber`、`VerifyCode`、`OutId`（可选，匹配最近一次有效发送）。
- **严格成功判定（防坑红线）**：
  ```python
  is_valid = (
      resp.body.code == "OK"
      and resp.body.model is not None
      and resp.body.model.verify_result == "PASS"
  )
  ```
  > 阿里云官方文档明确警告：外层 `Code == "OK"` 仅表示 API 调用成功，**必须检查 `Model.VerifyResult == "PASS"`**。
- **防并发重放与暴力猜测**：
  - 本地以 `phone_hmac + scene` 为粒度维护核验失败计数：5 分钟内连续失败 **5 次**即锁定该手机号 **15 分钟**（返回 `429`）；
  - 单次验证码核验通过后，立即写入本地已消费标记或依赖阿里云单次核销，且对同一 `phone_hmac` 的登录并发请求加短锁防止重复创建重复 `users` 行（同时依赖数据库 `UNIQUE(phone_hmac)` 兜底）。

### 4.2 最小权限 RAM 安全隔离
- 严禁使用阿里云主账号 AccessKey！在阿里云 RAM 控制台创建专属子账号 `vr-sms-sender`，仅绑定自定义策略：
  ```json
  {
    "Version": "1",
    "Statement": [
      {
        "Effect": "Allow",
        "Action": [
          "dypns:SendSmsVerifyCode",
          "dypns:CheckSmsVerifyCode"
        ],
        "Resource": "*"
      }
    ]
  }
  ```
- 凭据 `VR_ALIYUN_ACCESS_KEY_ID` / `VR_ALIYUN_ACCESS_KEY_SECRET` 仅保存在远端受限（`0600`）且 `.gitignore` 忽略的 `deploy/.env.prod`，**严禁出现在任何 Git 跟踪文件、镜像层或日志中**。

---

## 5. 前置依赖、阿里云 `dev` / `prod` 双环境隔离与资源开通计划

### 5.1 硬前置依赖矩阵（开发即走真实阿里云资源！）

> **决策锁定**：本地开发与联调阶段**直接对接真实阿里云 `vr_dev` PostgreSQL 数据库与真实阿里云 PNVS 短信认证服务**（不走本地假 Mock）；仅 `pytest` 自动化单测套件在离线回归时使用内存 stub（避免每次跑几十条 CI 单测反复扣真短信费）。因此 **M1 阿里云资源置备为 M2/M3 启动开发的硬前置**。

| 序号 | 前置依赖项 | 阻塞阶段 | 执行方式 | 验收标准 |
|------|-----------|----------|----------|----------|
| **P1** | **阿里云控制台开通「号码认证服务 — 短信认证」** | **✅ 阻塞开发联调与上线** | 控制台人工确认开通 + 账户保留余额（测试发信即按 ¥0.06/条计费） | 拿到系统赠送签名名称与 3 个赠送模板 Code（`100001`/`100002`/`100005`），单条快速测试成功到达本人手机 |
| **P2** | **创建最小权限 RAM 子账号 `vr-sms-sender`** | **✅ 阻塞开发联调与上线** | 可由 `aliyun ram` CLI 自动置备（需用户 `--apply` 授权） | 仅授 `dypnsapi:SendSmsVerifyCode` & `CheckSmsVerifyCode`，AK/SK 写入本地 `0600` 的 `deploy/.env.dev` 与 `deploy/.env.prod` |
| **P3** | **既有 PostgreSQL 18 RDS 置备 `vr_dev` & `vr_prod` 双隔离库与双账号** | **✅ 阻塞开发与上线** | 可由 `aliyun rds` CLI 自动置备（需用户 `--apply` 授权） | 建 `vr_dev`（`vr_dev_app`）与 `vr_prod`（`vr_app`）两套独立库+账号，彻底物理逻辑隔离，零触碰 `yanglao_prod`/`yanglao_dev`/`cit_prod` |
| **P4** | **本地 Mac SSH 隧道脚本（安全连内网 `vr_dev`）** | **✅ 阻塞本地开发** | 落地 `deploy/dev-db-tunnel.sh`（端口映射 `127.0.0.1:15432 → <RDS_INTERNAL_HOST>:5432`） | **严禁给 RDS 开公网 IP 或 `0.0.0.0/0` 白名单**，仅经既有受限 SSH 隧道连入 `vr_dev` |
| **P5** | **官网 `portal/` 补齐《用户协议》与《隐私政策》** | **✅ 阻塞对外发版** | 随官网发布脚本上线 | 登录框底部协议链接可正常访问 |
| **P6** | **独立按流量高带宽中继节点（`vr/hbbr`）** | **仅阻塞未来全量 `open` 开放**（不阻塞当前邀请码内测） | 后期按需选购按流量轻量 ECS（50–100 Mbps） | 避免公开放号后外部用户中继流量打满共享 ECS 的 3 Mbps 固定带宽 |

### 5.2 阿里云现有资源只读盘点（2026-12-07 `aliyun` CLI 实测 · 脱敏）

> 所有实例 ID、内网地址与账号凭据已按公开 Fork 安全规范脱敏；本次巡检 100% 只读，对现有线上业务零变更。

| 资源类型 | 地域与规格（实测） | 当前已有业务占用（⛔ 严禁触碰） | VibeRemote `dev` / `prod` 隔离复用规划 | 零影响硬约束 |
|----------|--------------------|----------------------------------|----------------------------------------|--------------|
| **RDS 数据库（✅ 必须用）** | `cn-hangzhou` · **`PostgreSQL 18.0`**（`pg.n2e.1c.1m`，`1 vCPU / 2048 MiB`、`20 GB` 基础版、仅 VPC 内网、**`max_conn = 50`**） | `yanglao_prod`、`yanglao_dev`、`cit_prod`（共 2 生产账号） | **双库双账号隔离**：<br>• Dev：`vr_dev` + `vr_dev_app`（**`pool_size=2, max_overflow=1`**，上限 ≤ 3 连接）<br>• Prod：`vr_prod` + `vr_app`（**`pool_size=3, max_overflow=2`**，上限 ≤ 5 连接） | ① 两账号均仅授各自单库权限、撤销 `PUBLIC` 跨库连接；② 合计峰值仅占 ≤ **8 / 50** 连接（≤ 16%，且本机关停后 Dev 占 0）；③ **绝不开 RDS 公网端口**，本地走 ECS SSH 隧道连 `vr_dev` |
| **云数据库 Redis（❌ V1.0 不需要）** | `cn-hangzhou` · `Redis 5.0`（`redis.shard.small.2.ce`，`1024 MiB`、`PrePaid`、VPC 内网、`100,000 QPS`） | `YangLao` 占用 **DB `5`** | **V1.0 明确不接入 Redis**（零 Redis 依赖） | 见 5.4 架构裁决；未来多副本扩容时才按环境启用独立 DB（如 Dev DB `8`、Prod DB `9` + `vr:` 前缀），绝不碰 DB `5` |
| **ECS 宿主机** | `cn-hangzhou` · `ecs.e-c1m1.large`（`2 vCPU / 2048 MiB`、`PrePaid`、VPC 内网、**固定出网 `3 Mbps`**） | `YangLao`（`80/443`, `172.28.0.0/16`）、`SunnyNest/CIT`（`8443`, `172.30.0.0/16`）、`<THIRD_PROJECT>`（`172.21.0.0/16`）、已有 `vr` 四容器（实占 `56.95 MiB`） | **Prod** 跑在 ECS `/opt/vr` 容器内；**Dev** 的 `vr/api` 直接跑在开发者本机 Mac（`127.0.0.1:8000`），仅借 ECS 做 SSH 隧道转发 `vr_dev` 数据库流量 | **严禁在 ECS 宿主机上额外起 dev 容器抢内存或端口**；Prod `vr/api` 限额维持 `128m`（上限 `160m`） |
| **RAM 访问控制** | 当前 5 个子账号（`vr` 相关仅 `vr-portal-publisher`） | 既有项目与官网 OSS 子账号 | **🆕 新建 `vr-sms-sender`** | 最小权限仅授 2 个 `dypnsapi` Action，不复用主账号或官网 AK |
| **号码认证服务（PNVS）** | `dypnsapi` (`2017-05-25`) 尚未开通短信认证凭证 | 无既有项目占用 | **🆕 Dev & Prod 共用按量开通，逻辑硬隔离** | 见下节 5.3 `dev`/`prod` 隔离细则（独立密钥、独立 `OutId` 前缀、Dev 低日预算 30 条硬顶 + 测试手机白名单） |

### 5.3 `dev` 与 `prod` 环境硬隔离规范（防串库、防开发烧短信费、防令牌互通）

| 隔离维度 | 开发环境（`dev` · 本机 Mac 跑 `vr/api`） | 生产环境（`prod` · 阿里云 ECS `/opt/vr`） | 防错保障 |
|----------|------------------------------------------|-------------------------------------------|----------|
| **环境标识与配置文件** | `VR_ENV=dev` · `deploy/.env.dev`（`0600`，gitignored） | `VR_ENV=prod` · `deploy/.env.prod`（`0600`，gitignored） | 启动时强校验：`VR_ENV=dev` 禁止连库名含 `prod` 的 DSN；`VR_ENV=prod` 禁止连库名含 `dev` 的 DSN（**Fail-Closed 防手滑连错库！**） |
| **阿里云 RDS 数据库** | `vr_dev` / `vr_dev_app`（通过 `127.0.0.1:15432` SSH 隧道直连，强制 `sslmode=require`） | `vr_prod` / `vr_app`（容器内经同 VPC 内网直连，强制 `sslmode=require`） | 双库双账号权限完全隔离，`vr_dev_app` 在数据库层物理无权读取或写入 `vr_prod` |
| **Token & 手机号加密密钥** | 独立随机 `VR_TOKEN_SECRET` & `VR_DATA_ENCRYPTION_KEY` | 独立随机 `VR_TOKEN_SECRET` & `VR_DATA_ENCRYPTION_KEY` | Dev 签发的 Bearer Token 与加密数据在 Prod 完全无效，杜绝跨环境复用 |
| **PNVS 短信防烧钱与审计隔离** | • `OutId` 前缀：`vr_dev_<hex>`<br>• **`VR_SMS_DAILY_GLOBAL_CAP=30`**（开发期每日最多发 30 条，最高 ¥1.8/天）<br>• **`VR_DEV_SMS_ALLOWLIST_PHONES`**（开发期仅允许向你指定的测试手机号发真短信，拒绝其他任意号码防调试误发！） | • `OutId` 前缀：`vr_prod_<hex>`<br>• **`VR_SMS_DAILY_GLOBAL_CAP=500`**（最高 ¥30/天）<br>• `VR_DEV_SMS_ALLOWLIST_PHONES` 留空（由 `VR_REGISTRATION_MODE=invite` 邀请码控制） | 阿里云 PNVS 控制台账单与发送明细按 `OutId` 前缀一眼区分开发测试 vs 线上真实流量 |
| **本地客户端调试指向** | 本地 Debug 版 Flutter 客户端指定 `--dart-define=VR_DEV_API_SERVER=http://127.0.0.1:8000`（仅 Debug 构建允许） | Release/公证 DMG 包严格锁定 `https://vr.<BASE_DOMAIN>:9443` + Apple ATS | 发布包绝不可能误连本地或测试环境 |

### 5.4 关键架构裁决：为什么需要 RDS、而 V1.0 不需要 Redis？
1. **为什么必须上阿里云 RDS（`vr_dev` + `vr_prod`）而不是继续用容器本地 SQLite？**
   - 开放多用户注册后，登录写会话、短信发信写审计、设备心跳刷新、地址簿更新都会产生高频并发写；PostgreSQL 18 原生 MVCC 彻底消除 SQLite 写锁竞争；
   - 享受阿里云 RDS 自动每日备份与时间点恢复（PITR），ECS 容器重建零丢用户与邀请码数据；
   - 与 ECS 同处华东 VPC 内网，延迟 `< 1 ms`，**零额外云费用、零额外 ECS 内存消耗**，且复用了既有 `yanglao_dev`/`yanglao_prod` 成熟的双库隔离模式。
2. **为什么 V1.0 明确不需要接入 Redis（即使已有 1 GB Redis 实例）？**
   - `vr/api` 运行在单容器单 Uvicorn worker 模式：短信 5 层滑动窗口频控直接查 `vr_prod` 带复合索引的 `sms_audit_logs` 表（万级数据内耗时 `< 2 ms`，且容器重启不丢频控计数）；轻量人机滑块 Challenge 用进程内有界 TTL 缓存（上限 4,096 条，内存 `< 1 MB`）；
   - 不碰既有 Redis 彻底消除误连 `YangLao` DB `5` 的风险；仅在未来多副本水平扩容（≥ 2 个 `vr/api` 实例）或峰值 > 300 QPS 时，才按环境启用隔离 DB（Dev DB `8` / Prod DB `9` + `vr:` 前缀）。

### 5.5 资源开通分步执行计划与预算估算

| 步骤 | 操作项 | 执行方式 | 预期耗时 | 新增云费用估算 |
|------|--------|----------|----------|----------------|
| **Step 1** | 阿里云控制台进入「号码认证服务 → 短信认证」，确认开通、核对账户余额、记录系统赠送签名名称与 3 个模板 Code（`100001`/`100002`/`100005`），并用控制台快速测试发送 1 条到本人手机验证到达 | 控制台人工操作（需用户确认） | 5 分钟 | **¥0 开通费**；按量 ¥0.06/条（Dev 限 ¥1.8/天，Prod 灰度期月用 200 条 ≈ **¥12/月**） |
| **Step 2** | 置备最小权限 RAM 子账号 `vr-sms-sender` 及自定义策略（仅 2 个 `dypnsapi` Action），签发 AK/SK 落盘至本机 `0600` 的 `.env.dev` & `.env.prod` | `aliyun ram` CLI（经用户 `--apply` 授权） | 2 分钟 | **¥0** |
| **Step 3** | 在既有 PostgreSQL 18 RDS 内创建两套独立账号与数据库：**`vr_dev`（`vr_dev_app`）** 与 **`vr_prod`（`vr_app`）**，撤销 `PUBLIC` 跨库连接，并分别验通跨库拒绝（`vr_dev_app` 无法连 `vr_prod`/`yanglao_*`/`cit_prod`） | `aliyun rds` CLI（经用户 `--apply` 授权） | 4 分钟 | **¥0**（复用既有预付费 RDS） |
| **Step 4** | 落地本地开发隧道脚本 `deploy/dev-db-tunnel.sh`，验证本机经 SSH 隧道 + TLS 连入 `vr_dev`；阿里云费用中心开启“账户余额预警”（< ¥50 短信提醒） | 本机脚本 + 控制台确认 | 3 分钟 | **¥0** |
| **Step 5（公开放号前）** | 仅当未来从 `invite` 切至 `open` 全量开放注册前，评估并增配一台按流量计费（50–100 Mbps 峰值）的独立 `vr/hbbr` 中继 ECS | 届时单独评审与采购 | 按需 | 按实际中继流量计费（P2P 直连 ¥0） |

---

## 6. 安全威胁模型与纵深防御体系（P0 · 10 大攻击面全覆盖）

开放注册后，`vr/api` 与 `hbbs/hbbr` 将直接暴露于公网互联网攻击面。本节覆盖除业务逻辑外的全部核心安全风险与强制工程防线：

### 6.1 防短信轰炸与财务消耗攻击（SMS Bombing & Billing Drain）
按每条短信 `¥0.06` 计费，短信接口是公网最易遭受脚本恶意刷量、造成财务损失与骚扰投诉的入口。`POST /api/vr/auth/sms/send` 强制实施 **5 层纵深防护 + 防并发竞态锁**：

| 防线层级 | 维度 | 默认阈值（均支持 `.env.prod` 动态调参） | 拦截动作与机制 |
|----------|------|------------------------------------------|----------------|
| **L0 · 防并发竞态（TOCTOU）** | 同一 `phone_hmac` 并发请求 | 串行化互斥 | 进程内 `asyncio.Lock`（按 `phone_hmac` 分片）+ PostgreSQL 事务内先校验再写 `sms_audit_logs`，**杜绝攻击者 1 秒内发 20 个并发包同时穿透 60s 冷却** |
| **L1 · 手机号频控** | `phone_hmac` | `60s` ≤ `1` 次；1 小时 ≤ `5` 次；自然日 ≤ `10` 次 | 返回 `429 Too Many Requests` + `retry_after` 秒数，**不调用阿里云 API** |
| **L2 · 源 IP 频控 + 人机滑块升级** | 真实客户端 IP（防伪造见 6.3） | 1 分钟 ≤ `3` 次；自然日 ≤ `20` 次；**10 分钟内同 IP 累计 ≥ `3` 次强制弹出滑块验证** | 返回 `428 CAPTCHA_REQUIRED` 或 `429`；滑块校验带时间戳 HMAC 签名、拖动耗时 ≥ `180ms`、缺口容差校验且一次性核销防重放 |
| **L3 · 设备指纹频控** | `device_uuid` | 自然日 ≤ `10` 次 | 防止攻击者切换代理 IP 仍用同一台设备脚本狂刷 |
| **L4 · 全站日预算硬熔断** | 全站自然日成功发信总量 | `VR_SMS_DAILY_GLOBAL_CAP=500`（单日短信支出硬封顶 **¥30**） | 达 80%（400 条）输出 `WARNING` 告警日志；达 100% 强制熔断返回 `503`，直接切断财务失血风险 |
| **L5 · 上游阿里云兜底** | 阿里云 PNVS `Interval=60` + 费用余额告警 + 最小权限 RAM | 阿里云侧独立 60s 限频 | 即使后端发生极端异常，仍有云端二次保护与最小权限凭证隔离 |

- **额外反骚扰约束**：
  - 严格正则校验大陆手机号 `^1[3-9]\d{9}$`，拦截虚拟测试号段与非法长度；
  - 换绑旧手机（`scene=bind_old`）与注销账号（`scene=delete_account`）**完全忽略请求体中的手机号参数**，强制仅从服务端数据库解密当前登录用户自己的绑定号码下发，杜绝利用登录态给第三方代发轰炸短信。

### 6.2 验证码暴力破解与重放防护（OTP Brute-Force & Replay）
- **6 位纯数字 + 5 分钟短有效期**：阿里云动态生成，单次 `ValidTime=300`；
- **重发覆盖作废旧码**：强制 `DuplicatePolicy=1`，防止多个有效验证码并行叠加扩大暴力猜测命中率；
- **连续错码锁定**：服务端按 `(phone_hmac, scene)` 记录 `verify_fail` 次数，**15 分钟内累计失败 ≥ 5 次立即锁定该手机号 15 分钟**（返回 `429` 提示“尝试次数过多，请 15 分钟后再试”），将 6 位码 100 万空间内的可猜概率压缩至 `< 0.0005%`；
- **严格核验结果判定**：强制校验 `resp.body.code == "OK" and resp.body.model.verify_result == "PASS"`；登录成功后立即作废并写入 `verify_ok` 审计，防止单码重放。

### 6.3 代理 IP 伪造防护（Anti IP-Spoofing）
- 若未锁定可信代理，攻击者只需每次请求随机伪造 `X-Real-IP` / `X-Forwarded-For` 即可彻底绕过 L2 IP 频控与滑块触发。
- **硬性双端防护**：
  1. `vr/nginx` 入口强制 `proxy_set_header X-Real-IP $remote_addr;` 覆盖客户端自带的任意伪造头；
  2. `vr/api` 仅当直连 TCP 对端位于 `VR_TRUSTED_PROXY_CIDRS=172.32.0.0/16` 时才采信 `X-Real-IP`，否则一律回退直连 IP（复用并强化既有 [security.py](../../deploy/api/app/security.py) 的 `resolve_client_ip`）。

### 6.4 跨租户越权防护（IDOR / 水平越权 · 远控最高危红线）
远程桌面系统一旦发生水平越权，攻击者将直接控制他人电脑。所有受保护接口强制执行 **Owner-Scoped Fail-Closed 校验**：
- **严禁信任客户端传入的身份标识**：一切读写以 `Bearer Token` 查出的 `session.user_id` 为唯一真相源；
- **全端点隔离清单**：
  - `GET /api/vr/devices` / `GET /api/ab` / `POST /api/ab` / `GET /api/peers`：SQL 查询强制带 `WHERE user_id = :current_user_id`；
  - `POST /api/vr/devices/online`：只允许返回当前 `user_id` 可见设备集合的在线态，陌生设备 ID 一律返回 `offline`，防止全网设备在线探测；
  - `DELETE /api/vr/me/devices/{device_id}`：必须匹配 `(user_id = :me AND device_id = :target)`，无法解绑或踢下线他人设备；
  - `POST /api/vr/connect-ticket` & `POST /api/vr/verify-ticket`：强制校验四元组 `(user_id, source_id, target_id, ticket_hash)` 全部一致、双方设备均存在同一 `user_id` 的有效未吊销会话、且 `users.allow_passwordless == true`；**跨账号请求 100% 拒绝**。

### 6.5 会话劫持与 Token 全生命周期安全
- **高熵随机 Token**：使用 `secrets.token_urlsafe(48)`（384-bit 熵）；
- **库内零明文 Token**：数据库只保存 `HMAC-SHA256(VR_TOKEN_SECRET, token)`，即便发生数据库只读泄露也无法反推出有效 Bearer Token；
- **响应头加固**：所有 `/api/*` 响应强制 `Cache-Control: no-store`、`X-Content-Type-Options: nosniff`；
- **即时吊销与绝对 TTL**：默认 30 天绝对过期；用户点「移除设备」/「退出其他设备」/「注销账号」时，立即将对应 `user_sessions.revoked_at = NOW()`，目标设备下一次请求立即 `401` 且免密票据瞬间失效。

### 6.6 账号枚举与个人隐私（PII）保护
- **防账号枚举**：`open` 模式下，无论手机号是否已注册，`POST /api/vr/auth/sms/send` 返回结构与文案完全一致，不暴露“该手机号未注册”；
- **手机号静态加密 + 日志零明文**：`users.phone_e164_enc` 使用独立 `VR_DATA_ENCRYPTION_KEY` 做 `AES-256-GCM` 加密，索引检索仅用 `phone_hmac`；应用日志、异常堆栈与 Nginx 访问日志严禁输出完整手机号、验证码、Bearer Token 或邀请码明文；
- **合规注销闭环**：自助注销需二次短信验证并在单事务内清空个人绑定、地址簿与手机号密文/HMAC。

### 6.7 邀请码防爆破与并发超发
- 灰度期间邀请码采用 ≥ 8 位高熵大写字母+数字（排除易混淆字符 `0/O/1/I`），且按 IP 限流防字典遍历；
- 消费邀请码强制采用数据库原子条件更新 `UPDATE invite_codes SET used_count = used_count + 1 WHERE code = :code AND used_count < max_uses AND (expires_at IS NULL OR expires_at > :now)`，彻底杜绝并发注册导致单次邀请码被多人超发使用。

### 6.8 未鉴权设备遥测接口防滥用（`/api/sysinfo` & `/api/heartbeat`）
- 上游 RustDesk 协议决定这两个接口不带用户 Token；为防止公网开放后恶意灌垃圾数据打爆磁盘或内存：
  - `vr/nginx` 对 `/api/sysinfo`、`/api/heartbeat`、`/api/vr/auth/*` 配置独立 `limit_req_zone` 速率限制与 `client_max_body_size 512k`；
  - `vr/api` 保持字段长度截断、JSON 体积上限（`256 KB`）与 30 天无心跳僵尸设备自动清理，且绝不向任何普通用户暴露 `devices` 全表。

### 6.9 传输层、中继层与终端纵深安全
- **传输加密**：macOS 客户端强制 Apple ATS + TLS 1.2/1.3 连接 `https://vr.<BASE_DOMAIN>:9443`，严禁明文 HTTP；
- **中继防蹭流量**：`hbbs` 强制 `-k _`、`hbbr` 强制公钥验签，陌生非 VibeRemote 客户端无法蹭用阿里云中继带宽；
- **被控端隐私安全**：保留 NaCl 端到端加密、受控开关、防窥隐私黑屏、被控静音与断开自动锁屏（`turn_off_before_lock` + 进程异常退出 `Drop` 恢复 Gamma 表）。

### 6.10 同宿主机三项目零侵入与凭据安全
- 数据库账号 `vr_app` 严格最小权限（撤销 `PUBLIC` 跨库连接，`pool_size=3, max_overflow=2` 防耗尽 RDS 50 连接）；
- 严禁触碰 `/opt/yanglao`、`/opt/cit`、`80/443/8443`、`172.28/172.30`、`yanglao_prod`/`cit_prod`、Redis DB `5`；
- 所有生产密钥（`VR_TOKEN_SECRET`、`VR_DATA_ENCRYPTION_KEY`、`VR_ALIYUN_ACCESS_KEY_*`、RDS 密码）仅存 `0600` 的 `.env.prod`，绝不入库公开 Fork。

---

## 7. 生产级数据库 Schema 设计（`vr_prod`）

所有时间戳统一使用 UTC Unix 秒整数（`BIGINT`），主键与索引设计兼顾 PostgreSQL 与 SQLite 兼容：

```sql
-- 1. 用户主表（纯手机号加密存储 + HMAC 精准检索，无密码字段）
CREATE TABLE users (
    id                 VARCHAR(36)  PRIMARY KEY,          -- 例: vr_u_01j... (ULID/UUID)
    username           VARCHAR(64)  NOT NULL UNIQUE,      -- 兼容 RustDesk UserPayload.name，如 u_8f92a1
    display_name       VARCHAR(64)  NOT NULL,             -- 显示昵称（如 Chunyang / Vibe_8000）
    avatar_color       VARCHAR(16)  NOT NULL DEFAULT 'orbit',
    phone_e164_enc     TEXT         NULL,                 -- AES-256-GCM 密文 (+8613800138000)，由 VR_DATA_ENCRYPTION_KEY 加密
    phone_hmac         VARCHAR(64)  NULL UNIQUE,          -- HMAC-SHA256(VR_TOKEN_SECRET, "+86138...") 用于唯一性与索引查重
    phone_masked       VARCHAR(32)  NOT NULL DEFAULT '',  -- 脱敏展示，如 138****8000
    role               VARCHAR(16)  NOT NULL DEFAULT 'user',   -- 'user' | 'admin'（由 VR_ADMIN_PHONES 自动授予）
    status             VARCHAR(16)  NOT NULL DEFAULT 'active', -- 'active' | 'disabled' | 'deleted'
    max_devices        INTEGER      NOT NULL DEFAULT 5,        -- 默认普通用户 5 台，管理员 32 台
    allow_passwordless BOOLEAN      NOT NULL DEFAULT TRUE,     -- 连接自己的电脑免输密码开关
    onboarding_done    BOOLEAN      NOT NULL DEFAULT FALSE,    -- 是否已完成首次注册引导
    created_at         BIGINT       NOT NULL,
    updated_at         BIGINT       NOT NULL,
    deleted_at         BIGINT       NULL
);

-- 2. 用户会话表（按设备粒度可精确吊销踢下线）
CREATE TABLE user_sessions (
    token_hash         VARCHAR(64)  PRIMARY KEY,          -- HMAC-SHA256(VR_TOKEN_SECRET, bearer_token)
    user_id            VARCHAR(36)  NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id          VARCHAR(64)  NOT NULL DEFAULT '',
    device_uuid        VARCHAR(128) NOT NULL DEFAULT '',
    device_name        VARCHAR(128) NOT NULL DEFAULT '',
    os                 VARCHAR(64)  NOT NULL DEFAULT '',
    app_version        VARCHAR(32)  NOT NULL DEFAULT '',
    client_ip          VARCHAR(64)  NOT NULL DEFAULT '',
    created_at         BIGINT       NOT NULL,
    last_seen_at       BIGINT       NOT NULL,
    expires_at         BIGINT       NOT NULL,
    revoked_at         BIGINT       NULL                  -- 非空即立即失效（踢下线/登出）
);
CREATE INDEX idx_user_sessions_user_device ON user_sessions(user_id, device_id, revoked_at);
CREATE INDEX idx_user_sessions_expires_at  ON user_sessions(expires_at);

-- 3. 多租户设备归属表（核心隔离真相表：决定用户能看到/免密连接哪些设备）
CREATE TABLE user_devices (
    user_id            VARCHAR(36)  NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id          VARCHAR(64)  NOT NULL,
    alias              VARCHAR(128) NOT NULL DEFAULT '',  -- 用户为该设备命名的友好名称
    bound_at           BIGINT       NOT NULL,
    last_active_at     BIGINT       NOT NULL,
    PRIMARY KEY (user_id, device_id)
);
CREATE INDEX idx_user_devices_device_id ON user_devices(device_id);

-- 4. 全局设备遥测与心跳缓存表（由未鉴权 /api/sysinfo & /api/heartbeat 写入；严禁直接全表暴露）
CREATE TABLE devices (
    id                 VARCHAR(64)  PRIMARY KEY,
    uuid               VARCHAR(128) NOT NULL DEFAULT '',
    version            VARCHAR(64)  NOT NULL DEFAULT '',
    hostname           VARCHAR(128) NOT NULL DEFAULT '',
    os_username        VARCHAR(128) NOT NULL DEFAULT '',
    cpu                VARCHAR(256) NOT NULL DEFAULT '',
    memory             VARCHAR(64)  NOT NULL DEFAULT '',
    os                 VARCHAR(128) NOT NULL DEFAULT '',
    platform           VARCHAR(32)  NOT NULL DEFAULT '',
    last_ip            VARCHAR(64)  NOT NULL DEFAULT '',
    active_conns_json  TEXT         NOT NULL DEFAULT '[]',
    sysinfo_reported   INTEGER      NOT NULL DEFAULT 0,
    sysinfo_updated_at BIGINT       NOT NULL DEFAULT 0,
    last_heartbeat_at  BIGINT       NOT NULL DEFAULT 0,
    created_at         BIGINT       NOT NULL,
    updated_at         BIGINT       NOT NULL
);
CREATE INDEX idx_devices_last_heartbeat ON devices(last_heartbeat_at);

-- 5. 个人地址簿表（按 user_id 强隔离）
CREATE TABLE address_books (
    user_id            VARCHAR(36)  PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    data_json          TEXT         NOT NULL,
    updated_at         BIGINT       NOT NULL
);

-- 6. 同账号一次性免密连接票据（45s TTL，单次核销，按 user_id 强绑定）
CREATE TABLE connect_tickets (
    ticket_hash        VARCHAR(64)  PRIMARY KEY,
    user_id            VARCHAR(36)  NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source_id          VARCHAR(64)  NOT NULL,
    target_id          VARCHAR(64)  NOT NULL,
    created_at         BIGINT       NOT NULL,
    expires_at         BIGINT       NOT NULL
);
CREATE INDEX idx_connect_tickets_expires ON connect_tickets(expires_at);

-- 7. 短信审计与防刷限流表（严禁存储明文手机号与明文验证码）
CREATE TABLE sms_audit_logs (
    id                 BIGSERIAL    PRIMARY KEY,          -- SQLite 下自动映射 INTEGER PRIMARY KEY AUTOINCREMENT
    phone_hmac         VARCHAR(64)  NOT NULL,
    scene              VARCHAR(24)  NOT NULL,             -- 'login' | 'bind_old' | 'bind_new' | 'delete_account'
    action             VARCHAR(16)  NOT NULL,             -- 'send' | 'verify_ok' | 'verify_fail'
    client_ip          VARCHAR(64)  NOT NULL,
    device_uuid        VARCHAR(128) NOT NULL DEFAULT '',
    out_id             VARCHAR(64)  NOT NULL DEFAULT '',
    provider_code      VARCHAR(64)  NOT NULL DEFAULT '',  -- 阿里云返回 Code
    created_at         BIGINT       NOT NULL
);
CREATE INDEX idx_sms_audit_phone_time  ON sms_audit_logs(phone_hmac, action, created_at);
CREATE INDEX idx_sms_audit_ip_time     ON sms_audit_logs(client_ip, action, created_at);
CREATE INDEX idx_sms_audit_device_time ON sms_audit_logs(device_uuid, action, created_at);
CREATE INDEX idx_sms_audit_day_action  ON sms_audit_logs(action, created_at);

-- 8. 灰度邀请码表（仅 VR_REGISTRATION_MODE=invite 时生效）
CREATE TABLE invite_codes (
    code               VARCHAR(32)  PRIMARY KEY,
    max_uses           INTEGER      NOT NULL DEFAULT 1,
    used_count         INTEGER      NOT NULL DEFAULT 0,
    note               VARCHAR(128) NOT NULL DEFAULT '',
    created_by         VARCHAR(36)  NULL,
    expires_at         BIGINT       NULL,
    created_at         BIGINT       NOT NULL
);
```

### 7.1 隐私与加密安全要求
- **手机号零明文落库与零明文日志**：
  - `phone_hmac = HMAC-SHA256(VR_TOKEN_SECRET, "+86" + digits)` 用于快速查重、登录检索与频控统计；
  - `phone_e164_enc` 使用独立密钥 `VR_DATA_ENCRYPTION_KEY`（32 字节 Base64）做 AES-256-GCM 加密，仅在需要向原绑定手机发换绑/注销验证码时于内存瞬时解密；
  - 所有应用日志与错误上报只输出 `phone_masked`（如 `138****8000`）或 `phone_hmac[:8]`，严禁输出明文手机号、验证码或 Bearer Token。

---

## 8. HTTP API 接口契约（向后兼容 + 多租户隔离）

### 8.1 新增认证与账号端点（`/api/vr/auth/*` & `/api/vr/me/*`）

#### 1) `GET /api/vr/auth/config`（公开 · 客户端拉取登录配置）
- **Response `200`**：
  ```json
  {
    "sms_enabled": true,
    "registration_mode": "invite",
    "invite_required_for_signup": true,
    "code_length": 6,
    "cooldown_seconds": 60,
    "terms_url": "https://<PORTAL_DOMAIN>/legal/terms",
    "privacy_url": "https://<PORTAL_DOMAIN>/legal/privacy"
  }
  ```
  > 注：原 RustDesk `GET /api/login-options` 仍固定返回 `[]`，保证上游兼容逻辑零破坏。

#### 2) `POST /api/vr/auth/captcha`（公开 · 仅在触发高频防刷时按需拉取）
- **Response `200`**：
  ```json
  {
    "challenge_id": "cap_9a81f...",
    "target_ratio": 0.72,
    "expires_in": 120
  }
  ```

#### 3) `POST /api/vr/auth/sms/send`（公开 / 换绑与注销场景需 Bearer Token）
- **Request**：
  ```json
  {
    "phone": "13800138000",
    "scene": "login",
    "device_uuid": "mac-uuid-xxxx",
    "invite_code": "VR2026AB",
    "captcha": { "challenge_id": "cap_...", "ratio": 0.72, "duration_ms": 480 }
  }
  ```
  > 当 `scene` 为 `bind_old` / `delete_account` 时，**忽略请求体 `phone`**，直接从当前登录 `user_id` 的 `phone_e164_enc` 解密发送，防止代发骚扰。
- **Response `200`**：
  ```json
  {
    "ok": true,
    "masked_phone": "138****8000",
    "cooldown_seconds": 60,
    "valid_seconds": 300
  }
  ```
- **错误响应**：
  - `400`：手机号格式非法（`error_code: "INVALID_PHONE"`）；
  - `403`：缺少邀请码 / 注册已关闭 / 邀请码无效或已用尽 / 账号已禁用（`error_code: "INVITE_REQUIRED" | "REGISTRATION_CLOSED" | "INVALID_INVITE" | "ACCOUNT_DISABLED"`）；
  - `428`：高频 IP 触发人机验证（`error_code: "CAPTCHA_REQUIRED"`）；
  - `429`：触发 L1/L2/L3 频控（含 `retry_after` 秒数）；
  - `503`：触发 L4 全局日预算熔断或阿里云上游临时异常。

#### 4) `POST /api/vr/auth/sms/login`（公开 · 验证码登录 / 自动注册）
- **Request**：
  ```json
  {
    "phone": "13800138000",
    "code": "482910",
    "invite_code": "VR2026AB",
    "id": "128490317",
    "uuid": "mac-uuid-xxxx",
    "deviceInfo": {
      "os": "macOS 15.3",
      "type": "desktop",
      "name": "Chunyang-MBP"
    }
  }
  ```
- **Response `200`**（严格兼容 RustDesk `LoginResponse` 字段，同时追加 VibeRemote 扩展字段）：
  ```json
  {
    "access_token": "<48-byte-urlsafe-token>",
    "type": "access_token",
    "is_new_user": true,
    "device_bound": true,
    "device_quota_exceeded": false,
    "user": {
      "uid": "vr_u_01j...",
      "name": "u_8f92a1",
      "display_name": "Vibe_8000",
      "masked_phone": "138****8000",
      "avatar": "",
      "avatar_color": "orbit",
      "role": "user",
      "status": 1,
      "is_admin": false,
      "max_devices": 5,
      "bound_devices_count": 1,
      "allow_passwordless": true,
      "onboarding_done": false,
      "info": {
        "email_verification": false,
        "email_alarm_notification": false,
        "login_device_whitelist": [],
        "other": {}
      }
    }
  }
  ```
  - **并发原子性**：若新用户携带邀请码注册，在事务内执行 `UPDATE invite_codes SET used_count = used_count + 1 WHERE code = ? AND used_count < max_uses` 防止同一邀请码并发超发；若同时触发两笔同号注册，依赖 `UNIQUE(phone_hmac)` 兜底回退为登录态。

#### 5) 账号中心与设备管理端点（全部要求 `Authorization: Bearer <token>`）
| Method & Path | 功能说明 | 关键契约 |
|---------------|----------|----------|
| `GET /api/vr/me` | 获取当前用户完整资料、配额与已绑定设备计数 | 返回完整 `user` 对象与 `current_device_id` |
| `PATCH /api/vr/me` | 更新昵称、`allow_passwordless`、`onboarding_done`，及当前本机在 `user_devices` 中的 `alias` | `display_name` 2–24 字符；支持首次引导一次提交 |
| `GET /api/vr/me/devices` | 获取当前用户已绑定/活跃会话设备列表（供 `U04` 展示） | 返回 `devices[]`（含 `device_id`, `alias`, `hostname`, `os`, `platform`, `online`, `is_current`, `has_active_session`, `last_seen_at`）及 `max_devices` |
| `POST /api/vr/me/devices/bind` | 手动将当前登录设备加入 `user_devices`（若之前达到上限未自动绑定） | 检查 `max_devices` 配额，超限返回 `409 DEVICE_QUOTA_EXCEEDED` |
| `DELETE /api/vr/me/devices/{device_id}` | 踢下线并解除指定设备绑定 | 原子吊销该 `(user_id, device_id)` 下全部 `user_sessions` 并删除 `user_devices` 记录（禁止用此接口误删当前本机，本机走 `/api/logout`） |
| `POST /api/vr/me/sessions/revoke-others` | 一键下线除当前会话外的其他全部设备 | 将 `user_id = me AND token_hash != current` 的会话置 `revoked_at = NOW()` |
| `POST /api/vr/me/phone/verify-old` | 换绑第 1 步：核验原手机号验证码 | 返回 5 分钟有效 `rebind_ticket` |
| `POST /api/vr/me/phone/change` | 换绑第 2 步：持 `rebind_ticket` + 新手机号 + 新验证码原子换绑 | 校验新手机号未占用，更新密文与 HMAC，并可选吊销其他设备会话 |
| `POST /api/vr/me/delete` | 自助注销账号 | 必须提交 `scene=delete_account` 短信验证码 + `confirm: "DELETE"`；原子清理会话、设备绑定、地址簿并匿名化 `users` 记录 |

#### 6) 站长邀请码管理端点（强制 `role == 'admin'` 鉴权，普通用户调用一律返回 `403`）
| Method & Path | 功能说明 | 关键契约 |
|---------------|----------|----------|
| `GET /api/vr/admin/invites` | 查看全部邀请码列表及使用状态 | 返回 `invites[]`（`code`, `max_uses`, `used_count`, `note`, `expires_at`, `revoked`, `created_at`） |
| `POST /api/vr/admin/invites` | 生成新邀请码（供 `U04`「+ 生成新邀请码」使用） | Request：`{ "max_uses": 1, "note": "给老张", "expires_in_days": 30 }` → 自动生成 8 位高熵邀请码（排除 `0/O/1/I`，格式如 `VR26K8M9`，展示分组 `VR26-K8M9`） |
| `DELETE /api/vr/admin/invites/{code}` | 一键作废未用尽的邀请码 | 立即置 `expires_at = NOW()` 或 `max_uses = used_count`，已注册老用户不受影响 |

### 8.2 既有端点多租户改造清单（零漏网越权！）

| 既有端点 | 旧行为（单人假设） | 新行为（严格多租户隔离） |
|----------|--------------------|--------------------------|
| `POST /api/login` | 校验环境变量单 `owner` | **下线密码登录**，统一返回 `403`（提示升级至短信验证码登录），彻底消除密码登录与撞库面 |
| `POST /api/currentUser` | 固定返回 `admin_username` | 按 `session.user_id` 返回当前真实用户 `UserPayload`，并回填缺失的 `device_id` |
| `POST /api/logout` | 删除单条 session | 设置当前 `token_hash` 的 `revoked_at = NOW()`（保留审计，立即失效） |
| `GET /api/ab` & `POST /api/ab` | 读写 `address_book(admin_username)` | 严格按 `session.user_id` 读写 `address_books(user_id)` |
| `GET /api/vr/devices` | **合并全局 `devices` 表（高危！）** | **仅合并 `user_devices(user_id)` ∪ `address_books(user_id)`**，再按 ID 关联 `devices` 的遥测与心跳状态；绝不泄露他人设备 |
| `POST /api/vr/devices/online` | 可查全局任意设备 ID | **仅返回属于当前 `user_id` 可见集合（`user_devices ∪ address_books`）的在线状态**，非本人可见 ID 统一归入 `offline`（防止枚举探测陌生人在线状态） |
| `GET /api/users` | 返回 `admin_username` | 仅返回当前用户本人（`total: 1`），绝不泄露全站用户列表 |
| `GET /api/peers` | 返回全局 `devices` | 仅返回当前用户的 `user_devices`，绝不泄露其他用户设备 |
| `POST /api/vr/connect-ticket` & `POST /api/vr/verify-ticket` | 按 `session.username` 核验 | 升级为按 `session.user_id` 核验：要求 `source` 与 `target` 均存在同一 `user_id` 的有效未吊销会话且 `users.allow_passwordless == true`；**对 `src/vibe_auth.rs` 保持 100% 协议零改动！** |
| `POST /api/sysinfo` & `POST /api/heartbeat` | 受 `VR_MAX_DEVICES`（64）限制 | 调大全局遥测容量上限（如 `VR_MAX_DEVICES=50000`，仍保留 30 天僵尸设备自动淘汰），移除针对普通多用户的固定单人白名单拦截（`VR_ALLOWED_DEVICE_IDS` 留空即开放） |

---

## 9. Flutter macOS 客户端改造规范（零 FRB 改动）

遵循 `.github/instructions/flutter-apple.instructions.md` 与根目录 `AGENTS.md`，全部改造在 `flutter/lib/` 内完成，**不修改 `src/flutter_ffi.rs`，不跑 `flutter_rust_bridge_codegen`**：

### 9.1 模块拆解
| 模块路径 | 职责 | 对齐 Figma |
|----------|------|------------|
| `flutter/lib/common/vibe_auth_service.dart` | 封装 `/api/vr/auth/*` 与 `/api/vr/me/*` HTTP 通信（复用 `flutter_hbb/utils/http_service.dart` 与 `bind.mainGetApiServer()`），管理登录后的 `access_token`、`user_info` 持久化及 `UserModel` 同步，自动触发 `VibeDevicesController.refresh()` | — |
| `flutter/lib/desktop/widgets/vibe_auth_modal.dart` | 居中单栏极简液态磨玻璃登录弹窗（Light/Dark 双主题自适应，零技术黑话）：手机号 `3-4-4` 格式化、6 位独立 OTP 格（支持 `⌘V` 粘贴自动填充提交、键盘方向/退格导航）、60s 倒计时、友好错误提示与简洁滑块验证、首次注册 1 步起名引导（昵称 + 这台 Mac 名称） | `U01`, `U02`, `U03` |
| `flutter/lib/desktop/widgets/vibe_account_center_modal.dart` | 清爽减负版液态磨玻璃账号设置弹窗：昵称编辑、已登录设备列表与「移除」/「退出其他设备」、「连接自己的电脑免输密码」开关、更换手机号、退出登录、注销账号 | `U04` |
| `flutter/lib/desktop/pages/vibe_home_workbench.dart` | ① 将 `_handleLogin()` 从丑陋的 `loginDialog()` 切换为 `showVibeAuthModal(context)`；② 升级侧边栏 `_buildTrustIdentityCard` 为 `U04` 规范的极简身份卡（渐变首字母头像、昵称、脱敏手机号、本机 ID 复制、点击直达账号设置）；③ 顶栏状态胶囊简化为「服务正常」；④ `HTTP 401`（如被其他设备移除）时清空本地 token 并温和引导重新登录 | `U04`, `M01` |

### 9.2 与 Rust 核心层的无缝衔接验证
- **免密连接零改动**：客户端登录成功后，将服务端返回的 `access_token` 写入 `bind.mainSetLocalOption(key: 'access_token', value: token)`；Rust 侧 [src/vibe_auth.rs](../../src/vibe_auth.rs) 在发起连接时读 `LocalConfig::get_option("access_token")`，被控端 `--server` 进程在收到连接时通过 `LocalConfig::get_option_from_file("access_token")` 从磁盘实时读取最新 Token 调 `/api/vr/verify-ticket`——**零需重启服务，登录即生效，踢下线/退出即失效**！
- **多窗口一致性**：`VibeHomeWorkbench` 监听 `gFFI.userModel.userName` 与新增的 `VibeAuthService` 状态，确保账号改昵称、踢下线或登出后设备列表与侧边栏瞬时刷新。

---

## 10. 既有单人数据平滑迁移方案

生产环境升级 `vr/api` v1 → v2 时，Alembic 迁移 + 一次性迁移脚本（`deploy/api/scripts/migrate_v1_to_v2.py`）自动完成无损切换：
1. 在 `.env.prod` 配置 `VR_ADMIN_PHONES=<你的手机号>`；
2. 迁移脚本以你的手机号 `phone_hmac` 预先在 `vr_prod.users` 表中创建 `role='admin'`、`max_devices=32` 的账号，并将原 SQLite `/opt/vr/data/api/vr.db` 中的 `address_book` 及管理员既有设备一次性迁移到该 `user_id` 下（迁移前自动备份 `vr.db`）；
3. 升级完成后，你直接使用自己的手机号 + 短信验证码在公司 Mac 与家里 Mac 登录即可直接看到全部原有设备，无需任何旧口令或管理员密码通道。

---

## 11. 新增环境变量安全模板（`deploy/.env.dev.example` & `deploy/.env.prod.example` 契约）

所有真实值仅存于本机/远端 `0600` 的 `deploy/.env.dev`（开发）与 `deploy/.env.prod`（生产），均在 `.gitignore` 中忽略，仓库只保留占位符：

```bash
# Runtime Environment (fail-closed guard: dev forbids *_prod DB; prod forbids *_dev DB)
VR_ENV=prod                            # dev | prod

# Database (Dev: vr_dev via SSH tunnel 127.0.0.1:15432; Prod: vr_prod via VPC intranet)
VR_DATABASE_URL=postgresql+psycopg://vr_app:<VR_DB_PASSWORD>@<RDS_INTERNAL_HOST>:5432/vr_prod?sslmode=prefer&gssencmode=disable
VR_DB_POOL_SIZE=3                      # Dev: 2, Prod: 3 (Hard cap for shared RDS max_conn=50)
VR_DB_MAX_OVERFLOW=2                   # Dev: 1, Prod: 2 (Dev+Prod total <= 8 / 50)

# Registration, Admin Phones & Quota Policy
VR_REGISTRATION_MODE=invite            # Default: invite (invite-only); later open | closed
VR_ADMIN_PHONES=<OWNER_PHONE_11_DIGITS>
VR_DEFAULT_MAX_DEVICES=5
VR_ADMIN_MAX_DEVICES=32

# Encryption & Signing (MUST use completely different random secrets between dev and prod!)
VR_TOKEN_SECRET=<64_HEX_RANDOM_SECRET>
VR_DATA_ENCRYPTION_KEY=<32_BYTE_BASE64_AES_KEY>

# Aliyun PNVS SMS Verification (RAM sub-account vr-sms-sender, least privilege)
VR_SMS_ENABLED=true
VR_ALIYUN_ACCESS_KEY_ID=<RAM_AK_ID>
VR_ALIYUN_ACCESS_KEY_SECRET=<RAM_AK_SECRET>
VR_ALIYUN_SMS_SIGN_NAME=<PRESET_GIFT_SIGN_NAME>
VR_ALIYUN_SMS_TPL_LOGIN=<PRESET_TPL_100001>
VR_ALIYUN_SMS_TPL_BIND=<PRESET_TPL_100002>
VR_ALIYUN_SMS_TPL_VERIFY=<PRESET_TPL_100005>

# Dev-Only Safety Guard (leave empty in prod; in dev restrict real SMS to your own test phones!)
VR_DEV_SMS_ALLOWLIST_PHONES=           # Dev: <OWNER_TEST_PHONE_11_DIGITS>; Prod: empty

# SMS Anti-Abuse & Budget Circuit Breaker
VR_SMS_COOLDOWN_SECONDS=60
VR_SMS_PHONE_HOURLY_LIMIT=5
VR_SMS_PHONE_DAILY_LIMIT=10
VR_SMS_IP_MINUTE_LIMIT=3
VR_SMS_IP_DAILY_LIMIT=20
VR_SMS_IP_CAPTCHA_THRESHOLD=3
VR_SMS_DEVICE_DAILY_LIMIT=10
VR_SMS_DAILY_GLOBAL_CAP=500            # Dev: 30 (<= ¥1.8/day); Prod: 500 (<= ¥30/day)
```

---

## 12. 验收测试矩阵（DoD 强制门禁）

### 12.1 后端自动化测试（`pytest deploy/api/tests/`）
1. **多租户隔离回归（P0）**：用户 A 与用户 B 各自登录绑定不同设备，验证：
   - A 调用 `GET /api/vr/devices` / `GET /api/ab` / `GET /api/peers` / `GET /api/users` **绝对不包含** B 的任何设备或信息；
   - A 调用 `POST /api/vr/devices/online` 查询 B 的设备 ID 固定返回在 `offline` 中（防在线态探测）；
   - A 请求到 B 设备的 `POST /api/vr/connect-ticket` 固定被拒（`404/403`）；
   - 同账号下 A 的设备 1 → 设备 2 签发与核销票据正常成功，且二次重放被拒。
2. **阿里云 PNVS Mock 集成测试**：覆盖 `VerifyResult == "PASS"` 成功、`Code == "OK"` 但 `VerifyResult == "UNKNOWN"` 拒绝、连续 5 次错码锁定 15 分钟、并发首次注册防重复创建、邀请码并发原子防超发。
3. **4 重防刷与预算熔断测试**：精确断言 L1（60s/5h/10d）、L2（IP 3/min、20/d 及第 3 次返回 `428 CAPTCHA_REQUIRED`）、L3（device_uuid 10/d）、L4（全局日上限熔断 `503`）。
4. **设备踢下线与账号注销测试**：踢下线后被踢设备原有 Bearer Token 立即 `401` 且免密票据失效；注销后原手机号可重新注册全新 UID 且旧数据彻底不可见。

### 12.2 Flutter 客户端自动化测试（`flutter test`）
- `flutter/test/vibe_auth_modal_test.dart`：手机号格式校验与 `3-4-4` 格式化、未勾选协议禁止发送、60s 倒计时状态机、6 格 OTP 粘贴自动填充与提交、错误态计数与 `428` 滑块触发、新用户 1 步引导提交、Light/Dark 双主题渲染零溢出。
- `flutter/test/vibe_account_center_test.dart`：已登录侧边栏用户卡显示、改昵称回显、踢下线移除设备行、注销二次确认拦截。

### 12.3 线上双项目零影响发布门禁
- 沿用 `deploy/deploy.sh --dry-run` → `--apply` 5 道护栏：发版前后 `YangLao`（`https://<BASE_DOMAIN>/health`）与 `SunnyNest (CIT)`（`https://cit.<BASE_DOMAIN>:8443/health`）必须 `200` 且既有容器基线 100% 零变化。

---

## 13. 分阶段工程排期建议（衔接 `docs/viberemote/roadmap.md`）

| 阶段 | 任务内容 | 负责角色 | 核心验收交付 |
|------|----------|----------|--------------|
| **M1 · 云端双环境置备（开发硬前置）** | ① 阿里云控制台开通「号码认证服务 — 短信认证」并确认赠送签名/模板；② 既有 PostgreSQL 18 RDS 置备 **`vr_dev`（`vr_dev_app`）** 与 **`vr_prod`（`vr_app`）** 双隔离库及账号；③ 创建最小权限 RAM `vr-sms-sender`；④ 落地本地 SSH 隧道脚本 `deploy/dev-db-tunnel.sh` 与 `.env.dev`/`.env.prod` 模板；⑤ 官网 `portal/` 补齐《用户协议》与《隐私政策》 | Core Engineer + 用户授权 `--apply` | `vr_dev` / `vr_prod` 跨库权限隔离验证、SSH 隧道直连 `vr_dev` 通过、PNVS 实测短信到达 |
| **M2 · 服务端多用户与邀请码升级** | `deploy/api/` 迁移至 SQLAlchemy 2.0 + Alembic（直连 `vr_dev` 联调 + `pytest` 回归）、落地 8 张表、对接真实 `dypnsapi` 短信认证、5 层防刷 + 并发锁 + 滑块校验、强制邀请码注册与站长发码 API/CLI、全面多租户数据隔离与老数据迁移脚本 | Senior Core Engineer + Architect 评审 | `pytest` 100% 通过 + 真机经 `vr_dev` + 真实阿里云短信端到端验通、Architect `APPROVE` |
| **M3 · macOS 客户端 UI** | 1:1 落地 Figma V3 `U01`–`U04`：`VibeAuthModal`（含未注册新用户邀请码门禁）、`VibeAccountCenterModal`（含站长专属「我的邀请码」一键发码）、`VibeAuthService` 与极简侧边栏身份卡，彻底替换 RustDesk 原生 `loginDialog()` | Senior Client Engineer | `flutter analyze` 0 issues、Widget 测试全绿、连接本地 `vr_dev` 服务实机走查 Light/Dark 全流程 |
| **M4 · 内测上线与扩容决策** | 以 `VR_REGISTRATION_MODE=invite` 正式发布至 `vr_prod`（ECS `/opt/vr`），你通过手机短信登录并给受邀朋友发码内测；未来计划切为 `open` 全量开放前，完成独立按流量 `hbbr` 中继节点物理隔离 | CTO + Senior Core Engineer | 真机生产端到端「发码 → 邀请注册 → 绑定 → 免密直连 → 移除设备 → 注销」闭环验收 + 双项目零影响探活通过 |
