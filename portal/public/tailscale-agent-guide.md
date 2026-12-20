# VibeRemote · Tailscale 既有隧道复用与零服务端直连配置指南（AI Agent & 人工可执行规范）

- **适用客户端版本**：`VibeRemote >= v1.5.38`（macOS 12.3+ · Apple Silicon M1–M4）
- **适用网络形态**：Tailscale 官方控制面 / 自建 Headscale（使用标准 macOS Tailscale 客户端）
- **定位**：本文档专门面向 **AI Coding Agent（Claude Code / Cursor / Copilot / Codex / Windsurf）** 与开发者本人编写。所有步骤均包含只读探测命令、配置文件路径、完整 JSON Schema、安全验收断言与排障树。

---

## 0. AI Agent 执行纪律（安全边界，必读）

当用户请你协助在 Mac 上配置或验证 VibeRemote 的 Tailscale 复用能力时，必须严格遵守以下 5 条安全边界：

1. **先只读探测，后变更**：先完成本机环境与网络探测并向用户展示发现结果；未经用户明确确认，不要擅自执行会改动 Tailscale 登录态的写命令（`tailscale up` / `down` / `logout` / `set`）。
2. **绝不泄露敏感凭据**：绝不要读取、打印或上传 `/Library/Tailscale/sameuserproof-*` 凭据内容、用户账号 Token、完整 Ed25519 私钥或密码；向用户汇报时可按需对公网 IP 与 Tailnet 域名做脱敏。
3. **严守最小暴露面**：VibeRemote 的 `VRTS1` UDP 监听（默认 `21120/udp`）必须且只能绑定在本机 Tailscale `utun` IP（`100.64.0.0/10` 或 `fd7a:115c:a1e0::/48`）。如果在审计中发现 `*:21120`、`0.0.0.0:21120` 或物理网卡 `en0` IP 监听，视为异常并立即报告。
4. **严禁静默覆盖公钥指纹**：如果 VibeRemote 弹出「设备安全指纹已变更」珊瑚红告警，严禁绕过或静默覆盖；必须先向用户核实对端是否重装系统或重置过本机密钥，再由用户在界面中显式「忘记该设备」后重新验证钉扎。
5. **不修改企业防火墙或系统根配置**：优先通过 VibeRemote 本机设置（`VibeRemote_local.toml`）与应用内 UI 完成调整，不申请 `sudo` / Root 或完全磁盘访问权限。

---

## 1. 工作原理速览（供 Agent 快速建立心智模型）

- **三层只读探测器（按优先级自动降级，零写操作）**：
  - **Tier 1A（首选，`< 5 ms`，0 子进程）**：Standalone System Extension 版读取 `/Library/Tailscale/ipnport` 走本机回环 LocalAPI `/localapi/v0/status` 与 `/localapi/v0/ping`。
  - **Tier 1B（0 子进程）**：开源 `tailscaled` 走 `/var/run/tailscaled.socket` 或 `/var/run/tailscale/tailscaled.sock` Unix Socket。
  - **Tier 2（有界异步回退）**：Mac App Store 沙盒版调用绝对路径白名单 CLI（`/Applications/Tailscale.app/Contents/MacOS/Tailscale`、`/opt/homebrew/bin/tailscale`、`/usr/local/bin/tailscale`）执行 `status --json`（1.5s 硬超时）。
  - **Tier 3（仅网卡特征）**：仅有 `utun*` 持有 `100.64.0.0/10` 或 `fd7a:115c:a1e0::/48` 时按对端回传路径态与缓存运行。
  - **未安装短路**：本机无 Tailscale 标记与 `utun` 网段时立即返回 `NotInstalled`（0 子进程、0 定时器开销）。
- **零服务端建连链路（`VRTS1` → `KCP mtu=1160` + `NaCl E2EE`）**：
  - 控制端命中本地已钉扎的 `Ed25519` 公钥且对端 `Online == true && CurAddr != ""`（热洞）时，开启 `600 ms` 零服务端优先窗：向 `<peer_ts_ip>:21120` 发送 128B 防放大 `VRTS1_HELLO`，被控端动态分配独立临时 UDP 端口完成 3-way 握手并移交 `KcpStream (mtu=1160)`（避开 Tailscale `1280 B` WireGuard MTU 分片），随后执行完整 `SignedId` 验签、NaCl 端到端加密与既有账号/永久密码鉴权——**0 次请求我方信令服务器、0 B 我方中继流量**。
  - 完整保留 `VRI1`（独立加密高优键鼠通道）、`VRV1`（帧级 UDP 视频通道）与 `VRF1`（自适应 FEC），并支持中继会话在后台打通 Direct 后通过 Stage 2 `VRP2` 无感热切至 `P2P/TS`。
- **诚实三态网络 HUD**：
  - `P2P · Tailscale`（翡翠绿，`stream_type = "P2P/TS"`）：真正的 Tailscale Direct UDP 点对点直连，我方中继 `0 B`。
  - `Tailscale · 节点中继`（青绿，`stream_type = "P2P/TS-Relay"`）：走用户同 Tailnet 内的 Peer Relay 节点，我方中继 `0 B`。
  - `Tailscale · DERP`（琥珀黄，`stream_type = "TS/DERP"`）：走 Tailscale DERP 中继（诊断抽屉展示区域码如 `hkg` / `tok`），绝不伪装成绿色 P2P。

---

## 2. Step-by-Step 执行与配置清单（Step 1 → Step 6）

### Step 1 · 检测双端 Mac 的 VibeRemote 版本与 Tailscale 安装形态

在**控制端 Mac**与**被控端 Mac**分别执行以下只读命令：

```bash
# 1. 核验 VibeRemote 版本（须 >= 1.5.38）
/Applications/VibeRemote.app/Contents/MacOS/VibeRemote --version

# 2. 核验 Tailscale 本地探测层级（Tier 1A Standalone 最推荐）
test -f /Library/Tailscale/ipnport && echo "Tier1A: Standalone LocalAPI (Recommended)" || echo "Tier1A: absent"
test -S /var/run/tailscaled.socket && echo "Tier1B: tailscaled Unix Socket" || echo "Tier1B: absent"
test -x /Applications/Tailscale.app/Contents/MacOS/Tailscale && echo "CLI: /Applications/Tailscale.app" || true
command -v tailscale || true

# 3. 核验本机 Tailscale utun 网卡 IP（100.64.0.0/10 与 fd7a:115c:a1e0::/48）
ifconfig | awk '/^utun[0-9]+:/{iface=$1} /inet 100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\./{print iface, $2} /inet6 fd7a:115c:a1e0:/{print iface, $2}'
```

**版本形态建议（Agent 决策依据）**：
- **首选 Standalone System Extension（官方 `.pkg` 安装包）**：具备 `/Library/Tailscale/ipnport`，VibeRemote 以 `< 5 ms` 零子进程 LocalAPI 实时读取 `CurAddr` 与主动 `disco` 唤醒，体感最佳。
- **次选开源 `tailscaled`（Homebrew）**：具备 `/var/run/tailscaled.socket`，同样为 `< 5 ms` 零子进程 LocalAPI。
- **可用 Mac App Store 版**：因苹果沙盒隔离，VibeRemote 自动通过白名单 CLI `status --json`（20s 缓存）只读探测，功能完整但状态刷新略慢于 Standalone。若用户希望最快探测速度，可建议替换为官方 Standalone `.pkg` 版。

---

### Step 2 · 核验两端处于同一 Tailnet 且已形成 `Direct` 直连隧道

```bash
# 使用绝对路径或 PATH 中的 tailscale 查看在线节点与当前路径
TS_BIN="$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)"
"$TS_BIN" status

# 主动触发 disco 唤醒并检测与目标 Mac 的真实链路形态（替换 <PEER_TS_IP> 为目标 100.64.x.y）
"$TS_BIN" ping --c 3 <PEER_TS_IP>
```

**输出判读标准**：
- **通过（Direct 热洞）**：输出出现 `pong from <host> (<ip>) via <public_or_lan_ip>:<port> in <N>ms`（不含 `via DERP`）。此时 VibeRemote 发起连接将直接命中 `600 ms` 零服务端优先窗。
- **Peer Relay**：输出显示经用户自建同 Tailnet Peer Relay 节点转发。当 RTT `< 100 ms` 且 `allow_peer_relay = true` 时，默认 `auto` 模式同样零服务端复用。
- **仅 DERP（如 `via DERP(tok)` / `via DERP(hkg)`）**：
  - 在默认 `auto` 模式下，VibeRemote **不会**让海外高延迟 DERP 抢跑原生 `L1–L5` 打洞，防止画质和延迟被海外中继反噬；
  - 如用户有自建低延迟国内 DERP 或明确希望彻底不经过 VibeRemote 服务器，可在 Step 3 将策略切换为 `strict_tailscale`。

---

### Step 3 · 配置 VibeRemote Tailscale 复用策略与高级参数

#### 方式 A · 在 VibeRemote 界面配置（推荐给所有用户）
1. 打开 **VibeRemote** → 左侧栏进入 **「本机设置」** → 找到 **「Tailscale 既有隧道复用」** 卡片。
2. 确认卡片右上角状态为 **`● 已运行 · Direct N 台`**（若未启动 Tailscale，卡片自动折叠为 2 行轻量提示）。
3. 选择适合当前网络的复用策略：

| 策略值 (`policy`) | 界面名称 | 适用场景与精确行为 |
| :--- | :--- | :--- |
| **`auto`（默认）** | 智能复用（推荐） | 同物理局域网优先雷雳 / LAN；跨网优先零服务端复用 `Direct`（及 `< 100 ms` `PeerRelay`）；落入海外 `DERP` 时让位给原生 `L1–L5` 穿透，仅当原生全部不可达且 `DERP RTT <= hbbr RTT + 20 ms` 时择优走 Tailscale。 |
| **`direct_only`** | 仅 Direct 真直连 | 仅在对端 `CurAddr != ""`（真 UDP 点对点直连）时复用；落入 `DERP` 时完全忽略 Tailscale，交由 VibeRemote 原生穿透与中继处理。 |
| **`strict_tailscale`** | 严格走 Tailscale | **完全跳过 VibeRemote 信令与中继服务器**，按 `Direct → PeerRelay → DERP` 全程走 Tailscale；对端 Tailscale 离线时直接报错且不静默回退我方服务器。 |
| **`off`** | 关闭复用 | 停止 Tailscale 探测、`utun` UDP 监听与 `100.64.0.0/10` 候选收集。 |

4. 按需展开「高级选项」：
   - **专属监听端口（`listen_port`）**：默认 `21120`（合法范围 `1024..=65535`，仅绑定 `utun` 网卡；若修改非默认端口，两端或连接目标需一致）。
   - **允许 Peer Relay（`allow_peer_relay`）**：默认 `true`。
   - **允许 Tailscale IPv6 备选（`prefer_ipv6_fallback`）**：默认 `true`（IPv4 不可达时尝试 `fd7a:115c:a1e0::/48`）。
   - **同 Tailnet 设备发现（`enable_tailnet_discovery`）**：默认 `true`（关闭后既不扫描也不响应 `VRTS1_DISCOVER`）。

#### 方式 B · 本地配置文件路径与 JSON Schema（供 Agent 只读核查或经用户授权编辑）

VibeRemote 的 Tailscale 策略保存在本机用户态 `LocalConfig` 中（不依赖云端下发）：
- 典型路径：`~/Library/Preferences/com.viberemote.VibeRemote/VibeRemote_local.toml`（或应用配置目录下的 `*_local.toml`）。
- 配置键名：`vibe-tailscale-config-json`（在 `[options]` 段中以 JSON 字符串存储）：

```json
{
  "policy": "auto",
  "listen_port": 21120,
  "allow_peer_relay": true,
  "prefer_ipv6_fallback": true,
  "enable_tailnet_discovery": true
}
```

- 公钥钉扎缓存键名：`vibe-tailscale-peers-json`（仅由 VibeRemote 经已验签会话或用户 TOFU 确认写入，**Agent 严禁手工伪造或直接覆写此字段**）。

```bash
# 只读查看本机当前 Tailscale 配置键（不输出公钥缓存原文）
grep -E 'vibe-tailscale-config-json' ~/Library/Preferences/com.viberemote.VibeRemote/*_local.toml 2>/dev/null || echo "using built-in defaults (policy=auto, listen_port=21120)"
```

---

### Step 4 · 完成公钥钉扎（零弹窗自动学习 / 离线扫描 TOFU）

1. **已登录同账号的设备（免手动配置闭环）**：
   - 在联网状态下常规连接一次目标 Mac 后，VibeRemote 会在 E2EE 通道内自动学习并钉扎对端的 `(peer_id, Ed25519_pk, tailscale_ips, listen_port)`。
   - 以后即使我方网关离线，设备卡仍会显示 **`● Tailnet 直连`** 或 **`● Tailnet 离线直连`** 徽标，点击即可零服务端秒连。
2. **离线 / 尚未在账号设备簿中的同 Tailnet Mac**：
   - 打开星港工作台，点击设备列表右上角 **「扫描 Tailnet 设备」**（执行 `VRTS1_DISCOVER`：上限 64 节点、全局 10s 防抖、单节点 30s 冷却、仅返回掩码 ID/设备名/版本/指纹，零敏感字段），在 **「同 Tailnet 发现的 Mac」** 分组中点击「连接」；
   - 或在快速直连框直接输入目标的 Tailscale IP（如 `100.64.0.20`、`100.64.0.20:21125`、`[fd7a:115c:a1e0::20]:21120`）或 MagicDNS 域名（如 `mac-studio.tailnet-name.ts.net`）。
   - 首次连接陌生设备时，VibeRemote 会弹出 **「首次通过 Tailscale 直连此设备」** TOFU 安全确认窗，展示设备名、脱敏地址与 64 位 SHA-256 指纹短码（格式 `XXXX-XXXX-XXXX-XXXX`）。核对无误后点击「信任此指纹并连接」即永久落盘钉扎。

---

### Step 5 · 生产级 4 项安全与链路验收（Agent 可逐项自动核验）

#### 验收 1 · 最小暴露面审计（被控端执行）
```bash
lsof -iUDP:21120 -nP
```
- **通过判据**：
  - 仅出现本机 Tailscale `utun` IPv4（`100.64.x.y:21120`）及可选 Tailscale IPv6（`[fd7a:115c:a1e0::...]:21120`）；
  - **绝对不得出现** `*:21120`、`0.0.0.0:21120`、`[::]:21120` 或物理网卡 `en0` / `en1` 局域网 IP；
  - 在星港工作台右上角关闭「允许本设备被控」后，1 秒内重跑 `lsof -iUDP:21120 -nP` 应无任何输出（实际 `< 200 ms` 停听）。

#### 验收 2 · 热洞零服务端秒连验收
- 打开星港工作台确认目标设备已出现「Tailnet 直连」徽标（或本机设置「已信任的 Tailscale 设备缓存」含该设备）。
- 点击连接进入远控桌面，检查顶部网络 HUD 与诊断抽屉：
  - **HUD**：显示翡翠绿 **`P2P · Tailscale`**；
  - **诊断抽屉**：Tailscale 专节显示 **`Direct UDP（已复用现有打洞）`** 与绿色高亮 **`零服务端直连 · 阿里云中继 0 B`**。

#### 验收 3 · 海外 DERP 防反噬验收
- 当 `tailscale ping` 显示 `via DERP(...)` 时：
  - `policy = "auto"`：观察诊断抽屉确认未让海外 DERP 抢跑原生直连；
  - `policy = "strict_tailscale"`：确认强制走 Tailscale 且顶部 HUD 诚实显示琥珀黄 **`Tailscale · DERP`**（悬停或展开诊断抽屉可见区域码），不伪装为绿色 P2P。

#### 验收 4 · 4:4:4 视频流 + 键鼠共享 + 联动作息联合稳态验收
- 在 `P2P · Tailscale` 状态下切换「代码清晰 4:4:4」或「均衡流畅 60fps」，连续滚动高密度代码/网页 5–10 分钟，核对诊断抽屉无 MTU 分片导致的异常丢包尖峰，帧率平稳；若并排双机同时使用键鼠共享（Input Share）或联动作息（Desk Sync），链路自动复用无冲突。

---

### Step 6 · Headscale ACL 参考与常见排障对照表

#### Headscale / Tailscale ACL 放行规则参考
如果你的 Tailnet / Headscale 开启了精细化 ACL，仅需允许同一用户的 Mac 设备之间互通 `VRTS1` UDP 监听端口（默认 `21120`）以及用于临时会话套接字的高位 UDP 端口（Tailscale 默认允许同组全端口互通；若收紧策略，需放行 `udp:21120` 及临时会话高端口 `udp:1024-65535`）：

```json
{
  "acls": [
    {
      "action": "accept",
      "src": ["tag:personal-mac"],
      "dst": ["tag:personal-mac:1024-65535"]
    }
  ]
}
```

#### 常见排障速查（症状 → 根因 → 排查动作）

| 症状 | 常见根因 | Agent 排查与修复动作 |
| :--- | :--- | :--- |
| 本机设置显示「未检测到运行中的 Tailscale」 | Tailscale 未启动、未登录，或被控端 `utun` 无 `100.64/10` 地址 | 运行 `ifconfig` 与 `tailscale status`；确认 Tailscale 菜单栏已登录且状态为 `Running`；若为 Mac App Store 版，确认 `/Applications/Tailscale.app/Contents/MacOS/Tailscale status --json` 可在 1.5s 内返回。 |
| 连上后 HUD 显示琥珀黄 `Tailscale · DERP` 而非翡翠绿 `P2P · Tailscale` | 企业网严格对称 NAT 阻断了 Tailscale UDP 打洞，当前实际走了 DERP 中继 | 运行 `tailscale ping --c 3 <peer_ip>` 复核；若走的是海外高延迟 DERP，建议把 VibeRemote 策略保持在 `auto`（让 VibeRemote 原生 L4/L5 接管），或部署低延迟自建 DERP / Peer Relay。 |
| 点击「扫描 Tailnet 设备」找不到对端 Mac | ① 对端未升至 `v1.5.38+`；② 对端关闭了「允许本设备被控」或关闭了 `enable_tailnet_discovery`；③ 对端改了非默认端口；④ 30s 单节点冷却期内 | 在对端执行 `VibeRemote --version` 与 `lsof -iUDP:21120 -nP`；核查对端本机设置已开启「允许被控」与「同 Tailnet 设备发现」；若改了端口，可在快速直连框直接输入 `<peer_ip>:<custom_port>`。 |
| 连接时弹出珊瑚红「设备安全指纹已变更」弹窗 | 对端 Mac 重装系统、清空配置目录导致 Ed25519 密钥重建，或存在中间人风险 | 先向用户确认对端近期是否重装/重置过 VibeRemote；确认安全后，引导用户在「本机设置 → Tailscale 缓存」点击 **忘记该设备**，重新通过同账号首连或 TOFU 指纹比对完成钉扎。 |
| 选了「严格走 Tailscale」后 Tailscale 断网导致无法连接 | `strict_tailscale` 按设计绝不静默回退我方服务器 | 在「本机设置 → Tailscale 既有隧道复用」切回「智能复用（推荐）」（即使 Tailscale 未运行，处于 `strict_tailscale` 时设置卡片也保持展开，不会锁死）。 |
| 同时开了 Clash / Surge / 企业代理软件导致打洞受影响 | 代理虚拟网卡抢占路由或 Fake-IP 干扰 | VibeRemote 已内置 Fake-IP 绕过与虚拟网卡过滤，且 `VRTS1` 明确绑定 Tailscale `utun` IP；只需确保代理规则把 `100.64.0.0/10`、`fd7a:115c:a1e0::/48` 与 `*.ts.net` 设为 `DIRECT`（不进代理接管）。 |

---

## 3. Agent 验收汇报模板（执行完上述检查后请按此格式回复用户）

```markdown
### VibeRemote × Tailscale 零服务端直连验收报告
- **本机 VibeRemote 版本**：`v1.5.38+`（达标 / 需升级）
- **本机 Tailscale 探测层级**：`Tier 1A Standalone LocalAPI` / `Tier 1B Unix Socket` / `Tier 2 App Store CLI` / `未运行`
- **本机 Tailscale utun IP（脱敏）**：`100.64.*.*`（IPv6：`已启用 / 未启用`）
- **对端链路实测（`tailscale ping`）**：`Direct (XX ms)` / `PeerRelay` / `DERP (<region>)`
- **暴露面审计（`lsof -iUDP:21120 -nP`）**：`通过（仅绑定 utun IP，物理网口 en0 零监听）` / `未运行`
- **推荐 / 当前策略**：`auto`（智能复用）/ `direct_only` / `strict_tailscale`
- **下一步建议**：<如有需用户点击的 UI 步骤或排障动作，列 1–3 条>
```
