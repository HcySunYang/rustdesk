# VibeRemote · 远程桌面单控独占、会话接管与远程断开规格说明书

> **文档定位**：解决个人多端（macOS + iOS / iPadOS）远程控制同一台 Mac 时的核心阻断痛点——当设备 A 正在远控电脑 B 时，用户使用手机或另一台 Mac 连接电脑 B 直接报「其他用户使用隐私模式，退出」而无法连入（或非隐私模式下多端抢占键鼠与画质）。确立 **「单控独占 + 显式确认接管 + 零闪屏原子交接 + 首页被控态感知与一键断开 + 被接管方防乒乓优雅退场」** 的端到端产品与跨层技术契约。
>
> **关联文档**：[PRD.md](./PRD.md) · [privacy-mode-resilience-spec.md](./privacy-mode-resilience-spec.md)（本文修订其 D2 策略，在保持未鉴权与隐式抢占零放行前提下，引入已鉴权且用户显式确认后的异设备接管）· [user-system-spec.md](./user-system-spec.md) · [docs/outline.json](../outline.json)

---

## 1. 问题定义与硬不变量

### 1.1 痛点根因
1. **异设备连接直接硬报错锁死**：macOS 被控端开启自动防窥或隐私模式后，`PRIVACY_MODE` 全局持有者绑定到首台控制端 `peer_id`。第二台个人设备（如 iPhone）连入时，即便通过同账号票据或密码鉴权，也会被直接拒绝并返回 `"Someone turns on privacy mode, exit"`，用户无法在远端接管电脑 B，只能回到电脑 A 前手动断开。
2. **非隐私模式下多控并发冲突**：未开启隐私模式时，上游 RustDesk 默认允许多个控制端同时操控同一桌面，导致两台设备争抢鼠标焦点、键盘修饰键、剪贴板、编码码率与虚拟屏分辨率，与个人远程工作站心智不符。
3. **首页无法感知「被控中」且无法主动断开**：`vr/api` 与 Flutter 设备模型虽已预留 `active_conns`，但被控端上报的仅是混杂了未鉴权连接、KVM、文件传输、端口转发的原始连接 ID 列表，既缺少控制端名称/会话类型，也未在设备卡片展示状态，亦未打通远程「断开所有远控」动作。

### 1.2 硬不变量（Hard Invariants）
1. **强鉴权与显式意图双门禁（P0 安全红线）**：
   - 任何占用详情下发（含控制端设备名）与会话接管，均必须在**强身份鉴权通过之后**（`SameAccountTicket`、有效永久/临时密码、有效 `recent_session` 或 2FA）执行；未鉴权连接及仅靠本地 `ApproveMode::Click` 的连接**绝不可**获知当前控制者信息，更**绝不可**抢占会话。
   - 异设备抢占必须携带用户显式确认意图（`takeover_active_session == Yes`），服务端默认绝不隐式踢掉当前合法控制者；同设备重连（`peer_id` 一致）继续保持无感静默接管，不弹窗打断。
   - 远程「断开所有远控」API 严格执行多租户归属校验：仅允许登录态下**已绑定目标设备（`UserDevice` 匹配）**的账号发起。
2. **零闪屏、零误锁屏、零卡键原子交接（P0）**：
   - 隐私模式开启期间发生接管，必须沿单一全局锁序 `PRIVACY_MODE -> AUTHED_CONNS` 原子转移所有权（`transfer_owner`），全程**禁止**关闭再重开 Gamma 黑屏与 `AudioMuteArbiter` 静音，确保工位物理屏 0ms 闪亮、零漏音。
   - 新连接必须先登记进 `AUTHED_CONNS` 再逐出旧连接，旧连接以 `lock = false` 退出，**绝不可**触发断开自动锁屏或释放新连接正在使用的隐私屏，并同步释放旧连接残留的键盘修饰键。
   - 若用户触发「断开所有远控」（无人接管），最后一个活跃桌面远控退出时必须完整执行既有安全状态机（先退隐私屏恢复 Gamma/键鼠/音量，再按宿主配置决定是否自动锁屏）。
3. **严格杜绝自动重连乒乓循环（P0）**：
   - 被接管端（旧连接）与被远程「断开所有远控」踢出的连接，收到对应终止信令后**必须立即中止所有自动重连倒计时**（`isVibeTransientDisconnectError` 恒为 `false`），绝不发生设备 A 与手机互相把对方挤掉的死循环。
4. **精确会话边界（不误报、不误伤）**：
   - 仅**活跃桌面视频远控会话**（`AuthConnType::Remote && !disable_video`）计入「被控中」状态并参与单控独占；文件传输（`FileTransfer`）、远程终端（`Terminal`）、端口转发（`PortForward`）与非隐私模式下的跨 Mac 键鼠共享/联动作息（`disable_video == true`）既不显示为「被控中」，也不互相阻断。
   - 隐私模式开启时仍维持既有安全红线：关闭其他全部 `AuthConnType::Remote` 会话，不降低物理与输入防窥隔离等级。
5. **底层与发布红线**：
   - **零新增 FRB 导出**（禁改 `src/flutter_ffi.rs` 导出签名、禁跑 `flutter_rust_bridge_codegen`），跨层通过既有 `session_set_common` 与 `msgbox` 通道复用；
   - **零改动 `libs/hbb_common` 子模块**；Protobuf 增量字段仅添加到项目自有 `libs/base/protos/message.proto`，保持与旧版控制端/被控端双向向后兼容；
   - 严守 Apple-only 范围、Rust 禁 `unwrap()`/`expect()` 与高频无节流日志、Flutter 双静态守卫（`vibe_l10n_guard_test` / `vibe_legacy_ui_guard_test`）及画布零 `BackdropFilter`；
   - 触及 `src/server/connection.rs` 热路径交付前必须通过 `./scripts/run-anti-regression-bench.sh --l1` 且严格 `exit 0`（`ALL GATES PASS`）。

---

## 2. 架构与跨层契约

### 2.1 双层协同模型

系统由**连接前预知与管理（云端心跳通道）**和**连接期权威裁决（P2P 握手通道）**两层组成，互为补充：
- **云端层（体验增强 + 远程断开）**：被控端通过 `/api/heartbeat` 上报活跃桌面远控会话元数据（并在建连/断连瞬间主动唤醒心跳，消除 15s 空闲滞后）；iOS / macOS 首页设备卡片据此实时展示「被控中」状态、当前控制设备名与「断开所有远控」按钮，点击进入桌面时直接预弹「接管设备」确认框。
- **P2P 握手层（权威真相源）**：即便列表尚未刷新、用户手动输入 ID 连接、或走局域网 / Tailscale 直连，被控端在鉴权完成后仍基于本地 `PRIVACY_MODE -> AUTHED_CONNS` 做最终裁决——未确认则返回占用信令触发前端弹窗，已确认则原子接管。

### 2.2 Contract A · Protobuf 与控制端/被控端握手协议（`libs/base` · `src/server/` · `src/client/`）

1. **客户端意图与协议能力协商（`libs/base/protos/message.proto`）**：
   - 在 `OptionMessage` 新增字段：
     - `BoolOption takeover_active_session = 25;`
   - 三态天然兼容语义（无需版本号硬编码）：
     - `NotSet (0)`：旧版控制端（不支持结构化接管协议）。被控端在隐私模式被异设备占用时仍返回经典 `"Someone turns on privacy mode, exit"`；非隐私模式保持旧兼容行为。
     - `No (1)`：新版控制端普通连接（声明支持接管协议，本次尚未确认接管）。若存在异设备活跃桌面远控，被控端拒绝本次登录并返回结构化占用信令。
     - `Yes (2)`：新版控制端已获用户显式确认接管。鉴权通过（非 `Click`）后执行原子接管。
   - **单次消费（One-Shot）**：控制端通过既有 `session_set_common(session_id, "vibe-takeover-active-session", "Y")` 设置仅驻留内存的瞬时标记，发送一次带 `takeover_active_session = Yes` 的 `LoginRequest` 后立即清零，不写入任何持久化配置文件，防止后续普通重连误抢其他新设备会话。

2. **被控端统一独占与接管裁决（`src/server/connection.rs` · `src/privacy_mode.rs` · `src/ipc.rs`）**：
   - 在 `AuthedConn` 记录 `peer_name: String`、`platform: String`、`connected_at: i64`（Unix 秒）。
   - 在 `send_logon_response_and_keep_alive` 身份鉴权完成后，对 `AuthConnType::Remote` 在单一锁序 `PRIVACY_MODE -> AUTHED_CONNS` 临界区内执行统一准入裁决（覆盖隐私模式与非隐私模式）：
     - **同设备重连**：若所有冲突连接（隐私持有者及活跃视频远控）均满足 `peer_id == self.lr.my_id`（且非空），无论 `takeover_active_session` 取值，自动执行原子交接（隐私模式调用 `transfer_owner`）并向旧连接发 `ipc::Data::CloseSuperseded`（静默退出，零闪屏、零锁屏）。
     - **异设备占用且 `takeover == No`**：不登记 `AuthedConnID`，不惊动现有连接，通过 `LoginResponse::error` 返回：
       ```text
       VIBE_REMOTE_OCCUPIED:{"count":1,"controllers":[{"name":"Chunyang's MacBook Air","platform":"macOS"}],"privacy_mode":true}
       ```
       （`controllers` 仅包含当前活跃控制端脱敏显示名与平台，不含 token/IP 等敏感字段，名称截断 ≤ 64 字符）。
     - **异设备占用且 `takeover == Yes`（且 `!self.disable_video && primary_auth != Click`）**：
       1. 先登记新连接的 `AuthedConnID`（保证 `other_video_remote_count > 0`）；
       2. 在 `PRIVACY_MODE -> AUTHED_CONNS` 临界区内：
          - 若当前处于隐私模式，对持有者执行 `transfer_owner(owner_id, my_id)`（失败则 fail-closed 回滚拒绝），并在 `LoginResponse` 下发后向新连接发送 `PrvOnSucceeded`（携带当前 `impl_key`）以同步隐私盾牌状态；
          - 收集待挤掉的旧连接：隐私模式活跃时为所有其他 `AuthConnType::Remote`；非隐私模式时为所有其他 `AuthConnType::Remote && !disable_video`；
       3. 释放双锁后，向每个被挤掉的旧连接发送 `ipc::Data::CloseTakenOver { by_name, by_platform }`；
       4. 旧连接收到 `CloseTakenOver` 后，在有界超时（≤ `500ms`）内发送结构化 `CloseReason`：
          ```text
          VIBE_TAKEN_OVER:{"by_name":"iPhone 16 Pro","by_platform":"iOS"}
          ```
          随即释放残留键盘修饰键（`release_device_modifiers`）并执行 `conn.on_close("taken over by another device", false).await; break;`（`lock = false`，绝不锁屏、绝不误退已转移的隐私屏）。
     - **纵深防御**：`update_options` 中若连接尝试在运行期将 `disable_video` 从 `true` 切为 `false`，同样校验隐私与单控独占约束，未持权时拒绝升级。

3. **远程主动断开信令（`hbbs_rx`）**：
   - 当被控端通过心跳响应 `disconnect` 列表收到断开指令时，向命中连接发送结构化 `CloseReason`：`VIBE_DISCONNECTED_BY_OWNER`（有界短超时），随后执行 `conn.on_close("disconnected remotely by owner", true).await; break;`（`lock = true`，确保所有远控清空时按宿主配置安全退屏并锁屏）。

4. **控制端信令路由（`src/client.rs` · `src/client/io_loop.rs`）**：
   - 复用现有 `interface.msgbox(msgtype, title, text, link)`，零新增 FRB：
     - `LoginResponse::error` 命中 `VIBE_REMOTE_OCCUPIED:<json>` → `msgbox("vibe-remote-occupied", "Remote Occupied", <json>, "")`，返回 `false`；
     - `CloseReason` 命中 `VIBE_TAKEN_OVER:<json>` → `msgbox("vibe-taken-over", "Session Taken Over", <json>, "")`，返回 `false`；
     - `CloseReason` 命中 `VIBE_DISCONNECTED_BY_OWNER` 或 `"Closed manually by web console"` → `msgbox("vibe-disconnected-by-owner", "Disconnected", "", "")`，返回 `false`。

### 2.3 Contract B · 心跳实时同步与 `vr/api` 服务端接口（`src/hbbs_http/sync.rs` · `deploy/api/`）

1. **被控端心跳扩展与即时唤醒（`src/hbbs_http/sync.rs`）**：
   - 心跳 JSON 在保留原有 `conns: [i32]` 基础上新增 `remote_sessions` 数组（仅含 `AuthConnType::Remote && !disable_video`）：
     ```json
     {
       "id": "...",
       "uuid": "...",
       "ver": 10540,
       "conns": [12],
       "remote_sessions": [
         {
           "conn_id": 12,
           "peer_id": "987654321",
           "peer_name": "Chunyang的MacBook Air",
           "platform": "macOS",
           "privacy_mode": true,
           "connected_at": 1767100000
         }
       ],
       "modified_at": 0
     }
     ```
   - **状态变更即时唤醒**：在 `AuthedConnID` 建立与销毁视频远控连接时触发 `hbbs_http::sync::notify_sessions_changed()`（经 `tokio::sync::Notify` 唤醒心跳循环并做 `≥ 500ms` 合并防抖）。当活跃远控从非空变为清空时，**强制发送一次清零心跳**（不受 `idle_heartbeat_due` 15s 间隔阻塞），确保云端在 1 秒内感知连接建立与清空。

2. **数据库与 Alembic 迁移（`deploy/api/app/models.py` · `deploy/api/alembic/versions/0003_device_remote_sessions.py`）**：
   - `devices` 表新增两列（PostgreSQL 18 + SQLite 兼容，向后安全默认值）：
     - `remote_sessions_json: TEXT NOT NULL DEFAULT '[]'`
     - `pending_disconnect_json: TEXT NOT NULL DEFAULT '{}'`
   - `pending_disconnect_json` 结构：`{"disconnect_all": true, "conn_ids": [12], "expires_at": 1767100030}`（TTL 固定 `30s`，过期自动丢弃）。

3. **HTTP 接口契约（`deploy/api/app/main.py` · `deploy/api/app/db.py`）**：
   - **`POST /api/heartbeat`**：
     - 解析并清洗可选 `remote_sessions`（限最多 `16` 条；严格白名单字段校验与长度上限：`peer_id ≤ 64`、`peer_name ≤ 64`、`platform ≤ 32`）；未传 `remote_sessions` 且 `conns` 为空时清空 `remote_sessions_json`。
     - 在同一事务内原子读取并消费 `pending_disconnect_json`：若未过期，合并 `pending.conn_ids` 与当次心跳上报的活跃远控 `conn_id`（当 `disconnect_all == true` 时），去重排序后以 `"disconnect": [...]` 返回给被控端并立即清空 `pending_disconnect_json`。
   - **`GET /api/vr/devices`**：
     - 对已绑定至当前用户（`bound == true`）且 `online == true` 的设备，在设备对象中新增 `"remote_sessions": [...]`；
     - 当 `online == false` 或 `bound == false` 时，强制返回 `"remote_sessions": []`（且离线设备同时返回 `"active_conns": []`），彻底避免展示陈旧「被控中」状态或越权泄露。
   - **`POST /api/vr/devices/{device_id}/disconnect-all`**：
     - 鉴权：必须携带有效用户 Bearer Token，且 `(user.id, device_id)` 存在于 `user_devices` 表，否则返回 `403`（`DEVICE_NOT_BOUND`）；非法 `device_id` 返回 `400`；
     - 行为：若设备在线，写入 `pending_disconnect_json`（`disconnect_all: true` + 当前已知 `remote_sessions` 的 `conn_id` 列表，TTL `30s`），返回 `200 {"ok": true, "queued": true, "online": true, "session_count": N}`；若设备离线，不入队，幂等返回 `200 {"ok": true, "queued": false, "online": false, "session_count": 0}`。

### 2.4 Contract C · Flutter 双端交互与文案契约（iOS & macOS）

1. **防自动重连黑名单（`flutter/lib/common/vibe_reconnect_state.dart`）**：
   - `_kNonRetryableMsgTypes` 必须包含 `'vibe-remote-occupied'`、`'vibe-taken-over'`、`'vibe-disconnected-by-owner'`；
   - `_kNonRetryableDisconnectKeywords` 同步包含对应关键词兜底。

2. **设备卡片「被控中」状态条与「断开所有远控」（iOS `vibe_ios_home_page.dart` · macOS `vibe_home_workbench.dart` · `vibe_devices_controller.dart`）**：
   - `VibeDeviceItem` 新增结构化字段 `List<VibeRemoteSessionInfo> remoteSessions`，提供辅助方法 `otherRemoteSessions(String localDeviceId)` 过滤本机自身会话。
   - 当设备在线且 `remoteSessions.isNotEmpty` 时，在设备卡片内展示 VibeGlass 柔和蓝色状态条：
     - 标题行：图标 + **「被控中」**（EN: `In Use`）+ 右侧次按钮 **「断开所有远控」**（EN: `Disconnect All`）；
     - 详情行：**「当前有 N 台设备正在控制此电脑」**（EN: `N device(s) controlling this Mac`），单台时直接展示或点击展开显示控制端设备名与平台图标；
     - 点击「断开所有远控」：轻量确认后调用 `POST /api/vr/devices/{id}/disconnect-all`，进入「断开中…」状态并在最多 8 秒内短间隔轮询 `/api/vr/devices`（如每 1.5 秒）刷新状态；清空后显示非阻塞 Toast「已断开所有远控」（EN: `All remote sessions disconnected`）。

3. **统一「接管设备」确认框（卡片预知 + 握手兜底）**：
   - **卡片预知**：用户点击进入桌面时，若 `device.otherRemoteSessions(myId)` 非空，直接弹出「接管设备」确认框；确认后携带 `takeoverActiveSession = true` 打开远控会话并在首次连接前通过 `session_set_common(..., "vibe-takeover-active-session", "Y")` 注入单次接管意图。
   - **握手兜底**：若卡片未提前感知（或手输 ID / 直连），收到 `msgtype == 'vibe-remote-occupied'` 时关闭加载遮罩，无缝弹出同一确认框（使用被控端返回的 `controllers` 设备名）：
     - 点击 **「接管设备」**（EN: `Take Over`）：调用 `session_set_common(..., "vibe-takeover-active-session", "Y")` 并立即重连，进入桌面；
     - 点击 **「取消」**（EN: `Cancel`）：关闭会话并返回首页。

4. **被接管方 / 被远程断开退场体验（`flutter/lib/models/model.dart`）**：
   - 收到 `msgtype == 'vibe-taken-over'`：
     - 立即取消所有重连计时器与 `VibeReconnectCapsule`；
     - 展示平静信息态弹窗（非红色报错）：
       - 标题：`连接已断开`（EN: `Session Ended`）
       - 正文（有名称）：`当前电脑已被「{byName}」接管。`（EN: `Control was taken over by "{byName}".`）
       - 正文（无名称）：`当前电脑已被其他设备接管。`（EN: `Control was taken over by another device.`）
       - 主操作：`重新接管`（EN: `Take Back`）→ 注入单次接管标志并重连；
       - 次操作：`关闭`（EN: `Close`）→ 关闭当前远控窗口/页面。
   - 收到 `msgtype == 'vibe-disconnected-by-owner'`：
     - 同样立即禁止自动重连；
     - 展示平静信息态弹窗：`远程连接已断开` / `已从其他设备断开此远程连接。`（EN: `Session Disconnected` / `This remote session was disconnected remotely.`），提供 `重新连接`（EN: `Reconnect`）与 `关闭`（EN: `Close`）。

5. **用户视角文案红线**：
   - 所有新增 UI 字符串 100% 收口于 `flutter/lib/common/vibe_l10n/` 中英双语，严格遵守 `ui-copy-discipline`，严禁出现 `heartbeat`、`AUTHED_CONNS`、`Takeover` 协议码、隐私模式底层实现名或 PRD 解释性文字。

---

## 3. 核心时序与状态矩阵

| 场景 | 触发条件 | 端到端预期行为 |
|---|---|---|
| **异设备接管（隐私模式开启）** | 电脑 A 正在隐私防窥控制电脑 B；手机打开首页看到「被控中」点击连接（或直接输 ID 连接） | 弹出「接管设备」确认框 → 点击「接管设备」→ 电脑 B 强鉴权后原子转移隐私屏所有权至手机（**物理屏 0ms 闪亮、不锁屏、不漏音**）→ 手机亮起隐私盾牌直入桌面；电脑 A 收到 `VIBE_TAKEN_OVER` 停止重连，平静提示「已被 iPhone 接管」并支持「重新接管 / 关闭」 |
| **异设备接管（非隐私模式）** | 电脑 A 未开隐私屏控制电脑 B；手机连接电脑 B | 同样弹出「接管设备」确认框 → 确认后踢掉电脑 A，手机独占控制；电脑 A 停止自动重连并展示平静退场提示 |
| **用户取消接管** | 手机在确认框点击「取消」 | 手机关闭连接页返回首页；电脑 A 的远控会话与画面、隐私屏完全不受干扰 |
| **同设备切后台 / 切网重连** | 手机切后台 3 秒后切回重连电脑 B | 服务端判定 `owner.peer_id == my_peer_id` → 静默原子交接（零弹窗、零闪屏、零锁屏） |
| **首页一键「断开所有远控」** | 电脑 A 正控制电脑 B；用户在手机卡片点击「断开所有远控」并确认 | `vr/api` 入队断开指令 → ≤ 3 秒内电脑 B 收到心跳响应 `disconnect` → 断开电脑 A（发送 `VIBE_DISCONNECTED_BY_OWNER`）、退隐私屏并按宿主设置锁屏 → 电脑 B 立即回传空会话心跳 → 手机卡片恢复空闲态；电脑 A 不自动重连 |
| **被接管方主动「重新接管」** | 电脑 A 被手机挤掉后，用户在电脑 A 点击弹窗中的「重新接管」 | 电脑 A 发送单次 `takeover = Yes` 重新接管电脑 B，手机收到 `VIBE_TAKEN_OVER` 停止重连并优雅退场 |
| **并存的非桌面会话** | 电脑 A 正远控电脑 B；手机打开电脑 B 的文件传输或远程终端 | 正常放行，不触发「接管设备」弹窗，不打断电脑 A 的桌面控制 |
| **旧版控制端兼容** | 未升级的旧版控制端在隐私模式期间连接新版被控端 | `takeover_active_session == NotSet` → 服务端仍返回传统 `"Someone turns on privacy mode, exit"`，不暴露原始协议 JSON |

---

## 4. 验收基线

### 4.1 自动化测试（交付必过）
1. **Rust 核心测试与编译（`TO-1`）**：
   - `cargo test --offline -p base && cargo test --offline --lib` 全绿，覆盖：
     - 同设备重连自动接管 vs 异设备 `No` 返回 `VIBE_REMOTE_OCCUPIED` vs 异设备 `Yes` 原子接管；
     - 隐私模式原子转移（不关闭 Gamma/静音）、非隐私模式单控独占、`ApproveMode::Click` 禁止接管；
     - 旧版控制端 `NotSet` 向后兼容回退；
     - 旧连接 `CloseTakenOver` 不触发 `should_lock_on_close`，远程 `hbbs_rx` 断开最后一个远控正常触发锁屏；
     - `hbbs_http::sync` 活跃远控过滤（排除 `disable_video` / `FileTransfer` / `Terminal` / `PortForward`）与活跃→空闲即时唤醒心跳；
     - 客户端 `VIBE_REMOTE_OCCUPIED` / `VIBE_TAKEN_OVER` / `VIBE_DISCONNECTED_BY_OWNER` 信令路由与 `takeover` 单次消费清零。
   - `cargo check --offline --bin service` 通过；
   - `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json` 严格 **`exit 0`（`ALL GATES PASS`）**。
2. **服务端 API 测试（`TO-2`）**：
   - `pytest deploy/api/tests/` 全绿，覆盖：
     - Alembic `0003` 迁移与 SQLite/PG 模型兼容；
     - `POST /api/heartbeat` 清洗入库 `remote_sessions`、原子消费 `pending_disconnect` 下发 `disconnect`、TTL 过期忽略、旧客户端无 `remote_sessions` 兼容；
     - `GET /api/vr/devices` 返回 `remote_sessions`、离线强制清零、未绑定设备零泄露；
     - `POST /api/vr/devices/{id}/disconnect-all` 未登录 `401`、跨账号未绑定 `403`、在线入队成功与离线幂等返回。
3. **Flutter 双端测试与构建（`TO-3`）**：
   - `(cd flutter && flutter analyze --no-pub && flutter test --no-pub)` 全绿，含新增单测：
     - `VibeReconnectState` 对三种新信令恒判不可重试；
     - `VibeDeviceItem` `remote_sessions` 解析与 `otherRemoteSessions` 过滤；
     - iOS 与 macOS 设备卡片「被控中」状态条渲染、展开控制端列表、点击「断开所有远控」与预知接管弹窗；
     - 握手兜底 `vibe-remote-occupied` 接管/取消流、`vibe-taken-over` 重新接管/关闭流、`vibe-disconnected-by-owner` 退场流；
     - `vibe_l10n_guard_test.dart` 与 `vibe_legacy_ui_guard_test.dart` 全绿；
   - `./scripts/build-macos-dev.sh --release --test` 与 `./scripts/build-ios-dev.sh --check` 通过。

### 4.2 真机端到端验收（Mac A + Mac B + iPhone）
- [ ] Mac A 开启隐私模式控制 Mac B：iPhone 首页设备卡片在 3 秒内显示「被控中 · Mac A」与「断开所有远控」按钮；
- [ ] iPhone 点击连接 Mac B → 弹出「接管设备」确认框 → 点击「接管设备」：Mac B 物理屏全程黑屏无闪烁、未锁屏，iPhone 顺滑进入桌面且隐私盾牌亮起；Mac A 立即弹出「已被 iPhone 接管」且无任何自动重连；
- [ ] 在 Mac A 弹窗点击「重新接管」：Mac A 夺回控制权，iPhone 平静退出且不重连；
- [ ] Mac B 关闭自动隐私模式，重复上述互抢流程：行为 100% 一致，无双端抢鼠标；
- [ ] iPhone 首页直接点击「断开所有远控」：≤ 3 秒内 Mac A 断开、Mac B 恢复亮屏（或按配置锁屏）、iPhone 卡片恢复空闲态；
- [ ] iPhone 首页尚未刷新（或手动输入 Mac B ID）时发起连接：握手期自动弹出同一「接管设备」确认框，点「接管设备」秒入桌面。

---

## 5. 显式非目标（Non-Goals / Out-of-Scope）

- **不做**「观看模式 / 只读多人旁观」功能（个人远程工作站保持简洁克制）；
- **不做**独立的设备二级详情页（保持 VibeRemote 卡片式首页直接操作的高效路径）；
- **不做**被控端缩略图/桌面实时截图预览（避免额外截屏带宽与隐私泄露面）；
- **不做**按单个连接粒度的精细踢人 UI（统一提供「断开所有远控」与「接管设备」）；
- **不做** Windows / Linux / Android 适配，**不新增** FRB 导出，**不改动** `libs/hbb_common` 子模块与上游 `src/lang/*.rs`。

---

## 6. 分阶段交付路线图

详细可执行任务与依赖图统一维护在 [`docs/outline.json`](../outline.json) 的 `session-takeover` Feature 中：
- **`TO-1`**：Rust 核心单控独占、原子接管协议、心跳活跃远控上报与即时唤醒（含单测与 L1 防劣化门禁）；
- **`TO-2`**：`vr/api` 数据库迁移、心跳会话存储/消费与 `POST /api/vr/devices/{device_id}/disconnect-all` 接口（含 `pytest` 全量验证）；
- **`TO-3`**：Flutter iOS & macOS 双端设备卡片「被控中」状态与「断开所有远控」、双重「接管设备」确认框与被接管方防乒乓优雅退场（含双端单测、双静态守卫与联调验收）。

---

## 7. 决策台账（Decision Ledger）

| 编号 | 锁定决策 | 依据与取舍 |
|---|---|---|
| **D1** | **统一单控独占（覆盖隐私与非隐私模式）**：只要存在其他设备的活跃视频桌面远控，新设备连入一律要求确认接管（用户已拍板） | 与个人远程工作站直觉及 UU 远程一致，彻底避免双端抢键鼠、抢码率与分辨率冲突；同时排除文件传输/终端/端口转发/非隐私 KVM，不误伤后台协作通道 |
| **D2** | **强鉴权 + 显式确认后允许异设备接管（修订 `privacy-mode-resilience-spec.md` D2）** | 根治多端切换被隐私模式锁死的线上痛点；未鉴权与 Click-approve 仍严格禁止接管，且默认不隐式抢占，安全边界零降级 |
| **D3** | **双层协同（设备卡片预知 + 断开所有远控 + P2P 握手权威兜底）**（用户已拍板） | 首页即可一眼看清「被控中」并一键远程断开，同时在列表未刷新或手输 ID 直连时由 P2P 握手无缝兜底，100% 闭环 |
| **D4** | **使用 `OptionMessage.takeover_active_session`（`BoolOption` 三态）做零版本硬编码能力协商，且控制端单次内存消费** | `NotSet` 天然识别旧版控制端保持向后兼容，`No/Yes` 精确区分探询与已确认接管；单次消费避免后续普通重连误踢新设备 |
| **D5** | **被接管方立即停止自动重连，弹出平静提示并提供「重新接管」与「关闭」**（用户已拍板） | 彻底消灭两台设备互相自动重连的乒乓死循环，同时允许用户发现点错后一键切回控制权 |
| **D6** | **心跳活跃→空闲跃迁即时唤醒 + `pending_disconnect` 复用现有 `disconnect: Vec<i32>` 协议** | 消除 15 秒空闲心跳滞留问题，无需重构长连接推送栈，兼顾极简架构与 ≤ 3 秒远程断开响应 |
