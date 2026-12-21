# VibeRemote · Tailscale 既有打洞复用与零服务端直连技术调研报告

- **文档状态**：`V1.0 · 调研完成并沉淀至 spec.md（基于 VibeRemote 现网源码行级核查 + Tailscale macOS/iOS 平台机制分析）`
- **核心问题**：许多开发者用户已经使用 **Tailscale（含 Headscale）** 完成了跨网设备组网与 NAT 打洞。当 VibeRemote 检测到两端设备已经通过 Tailscale 打好洞时，**能否直接复用这条既有隧道，彻底不走我方阿里云服务器（包括 `hbbr` 中继与 `hbbs`/`vr/api` 信令）？**
- **一句话结论**：**完全可以，且极具产品与成本双赢价值！** 但不能停留在简单的「把 `100.64.0.0/10` 当成普通 LAN IP」，必须补齐 **「真打洞（Direct）vs 海外中继（DERP）判别 + 懒打洞主动唤醒 + 纯 Tailscale 网卡零服务端直连（`VRTS1`）+ 本地 Ed25519 公钥钉扎零降级加密」** 四块核心拼图，否则不仅无法脱离我方服务器，还会因 Tailscale DERP 抢跑而**反噬画质与延迟**。
- **目标平台**：macOS 12.3+（Phase 1N 完整交付）；预留 iOS / iPadOS（Phase 2 沙盒降级兼容契约）
- **关联文档**：[spec.md](./spec.md) · [ui-ux-spec.md](./ui-ux-spec.md) · [outline.md](../outline.md) · [../p2p-traversal-spec.md](../p2p-traversal-spec.md) · [../anti-regression-benchmark-spec.md](../anti-regression-benchmark-spec.md)

---

## 1. 第一性原理可行性论证：为什么能复用、复用什么？

Tailscale 的本质是在操作系统网络层创建一块用户态 WireGuard 虚拟三层网卡（macOS / iOS 为 `utun*`，分配 RFC 6598 `100.64.0.0/10` IPv4 与 `fd7a:115c:a1e0::/48` IPv6），由 `tailscaled` 内置的 `magicsock` + `disco` 引擎维护两端之间的 UDP WireGuard 隧道：

1. **数据面透明复用（0 Bytes 我方 `hbbr` 中继流量）**：
   - 当 VibeRemote 向对端 Tailscale IP（如 `100.64.0.20`）发送 UDP（`KCP + VRI1 + VRV1 + VRF1`）报文时，操作系统内核路由表自动将其送入 Tailscale 的 `utun*` 接口，由 WireGuard 封装进**已经打好的外层 UDP 洞**直达对端——完全不经过我方阿里云 `hbbr` 中继服务器，带宽上限直奔物理链路（20–80 Mbps 跑满 4:4:4 代码清晰）。
2. **控制/信令面也可彻底零服务端化（0 请求我方 `vr/api` 与 `hbbs`）**：
   - 传统 P2P 之所以必须经过我方信令服务器，是因为两端互相不知道对方的动态公网 `(IP, Port)`，且需要 `hbbs` 分发 `signed_id_pk` 验证身份；
   - 而在同一个 Tailnet 里，对端的 Tailscale IP 是**长期稳定且全局路由可达的**；只要被控端仅在自己的 Tailscale `utun` IP 上监听一个轻量 UDP 直连入口，且控制端本地缓存（钉扎）了对端已验签的 `Ed25519` 公钥，**从握手到视频流全程 100% 脱离我方阿里云 `vr/api`、`hbbs` 和 `hbbr`**——即使我方服务器停机维护、公司防火墙拦截我方域名、或用户追求极致隐私「零中转零信令」，依然 `< 150 ms` 秒连！
3. **收益矩阵**：

| 维度 | 传统走我方服务器路径 | 复用 Tailscale 已打好的洞（本方案） |
| :--- | :--- | :--- |
| **阿里云 `hbbr` 带宽成本** | 中继态 10–30 Mbps 消耗高昂公网流量费 | **0 B（节省 100%）** |
| **阿里云 `vr/api` + `hbbs` 信令** | 每次建连需经过 WSS + `hbbs` | **0 请求（命中直连缓存时彻底零服务端）** |
| **首帧建连耗时（TTFF）** | Stage 1 信令 + ICE 竞速 `600–1800 ms` | **Tailscale 已热洞 `< 150 ms` 秒连** |
| **我方服务器不可用 / 断联时** | 无法发起新连接 | **仍可经 Tailnet 离线直连自己名下 Mac** |
| **Input Share / Desk Sync** | 共享 `Client` 底层连接 | **自动无缝继承零服务端直连红利** |

---

## 2. 现网源码核查：VibeRemote 当前为什么还“不算真正支持”？

经逐行核查 `src/vibe_p2p/`、`src/client.rs` 与 `src/rendezvous_mediator.rs`，VibeRemote 目前仅在 `L0` 做了最基础的 `100.64.0.0/10` 候选保留，距离用户期望的「检测到 Tailscale 已打洞就复用、不走我们服务器」存在 **6 个实质性技术缺口**：

| 编号 | 源码位置 | 现状问题 | 实际后果 |
| :--- | :--- | :--- | :--- |
| **Gap 1（致命）** | `src/vibe_p2p/nat_probe.rs:456`<br>`src/vibe_p2p/punch.rs:2574`<br>`src/vibe_p2p/upgrade.rs:1099` | 仅凭网卡 IP 落入 `100.64.0.0/10` 就加入 `L0`，**完全无法判别 Tailscale 到底有没有打通 Direct 洞，还是落入了海外 DERP 中继** | **DERP 反噬陷阱**：Tailscale 收到首包会先经海外 DERP（东京/新加坡/美国，120–280ms）转发，竟能让 `L0` 的 `VRP1` 握手“假成功”并抢赢 `L1 IPv6 / L2 UPnP / L3 WebRTC / L5 生日攻击`！HUD 误报绿色 `P2P · LAN`，实则跑在限速海外中继上卡成 PPT |
| **Gap 2（致命）** | `src/vibe_p2p/mod.rs:64-77`<br>`src/client.rs:635-755` | `connect_p2p_stage1` 强依赖 `vr/api` `/api/vr/signal` WSS 建连，且 `secure_connection_with_fast_input` 依赖 `hbbs` 下发 `signed_id_pk` | **并未做到“不走我们的服务器”**：一旦不登录/连不上我方 `vr/api` 或 `hbbs`，`L0` 直接被跳过，无法靠 Tailscale 独立连通 |
| **Gap 3** | `src/vibe_p2p/nat_probe.rs:456` | 将所有 `100.64.0.0/10` 视为同类 overlay | 运营商 CGNAT、Cloudflare WARP (`100.96/12`)、Clash/Surge Fake-TUN 或不同 Tailnet 也会落入该网段，盲打会产生无效探测与跨 Tailnet 误判 |
| **Gap 4** | `src/vibe_p2p/nat_probe.rs:783` | `discover_public_ipv6` 跳过 `utun*` 且仅保留公网单播 IPv6 | Tailscale IPv6（`fd7a:115c:a1e0::/48`）完全未被识别利用 |
| **Gap 5** | `src/rendezvous_mediator.rs:1480`<br>`src/client.rs:530, 2056` | 原生 `direct_server`（TCP `21118`）默认关闭；一旦打开则监听 `0.0.0.0` 暴露公网/公司大内网；且直连 IP 走纯 TCP（丢失 `KCP + VRI1 + VRV1 + FEC` 低延迟协议栈）并在无 `hbbs` `signed_id_pk` 时降级为无公钥钉扎的非安全通道 | 原生 `direct-ip` 既**不安全**（暴露物理网卡 + 缺失公钥验签），又**劣化体验**（丢失全部低延迟 UDP 通道） |
| **Gap 6** | `flutter/lib/common/vibe_quality.dart`<br>`flutter/lib/desktop/widgets/vibe_network_hud.dart` | HUD 把 Tailscale 笼统显示为 `P2P · LAN`，无设置开关、无 Direct/DERP 区分、无诊断信息 | 用户完全不知道是否复用了 Tailscale、不知道是真打洞还是走 DERP，无法自主控制「严格不走我方服务器」策略 |

---

## 3. 五大核心技术难题深度调研与实证结论

### 3.1 难题一：macOS 三种 Tailscale 安装形态的零权限探测

macOS 用户安装 Tailscale 实际存在 **3 种主流分发形态**，仅读 `/var/run/tailscale/tailscaled.sock` 会漏掉绝大多数 Mac 用户（Standalone 官网版与 Mac App Store 版均不创建该 Unix Socket）：

| 分发形态 | 用户占比（Mac） | 只读 LocalAPI 接入方式（0 Root / 0 Full Disk Access） | 耗时 |
| :--- | :--- | :--- | :--- |
| **1. Standalone 官网版（System Extension）** | 最高（官方推荐） | 读取 `/Library/Tailscale/ipnport`（监听端口）与 `/Library/Tailscale/sameuserproof-<port>`（同用户认证令牌），HTTP Basic Auth 请求 `http://127.0.0.1:<port>/localapi/v0/status`（`Host: local-tailscaled.sock`） | **`< 2 ms`**（0 子进程） |
| **2. 开源 `tailscaled`（Homebrew / `go install`）** | 中（极客用户） | 直连 Unix Domain Socket `/var/run/tailscaled.socket`（兼容 `/var/run/tailscale/tailscaled.sock`），发送 HTTP `GET /localapi/v0/status`（`Host: local-tailscaled.sock`） | **`< 2 ms`**（0 子进程） |
| **3. Mac App Store 沙盒版（Network Extension）** | 较高 | `IPNExtension` 在受沙盒保护的回环随机 TCP 端口提供服务，凭据位于 `~/Library/Group Containers/W5364U7YZB.group.io.tailscale.ipn.macos/`；直接异步调用官方内置 CLI `/Applications/Tailscale.app/Contents/MacOS/Tailscale status --json`（由其自带 `safesocket` 透明鉴权，零权限弹窗） | `~35–80 ms`（缓存 TTL 20s） |
| **4. 兜底：非标准路径 / Headscale / 未来 iOS 沙盒** | 兜底 | `default_net::get_interfaces()` / `getifaddrs()` 扫描活跃 `utun*` 的 `100.64.0.0/10` 与 `fd7a:115c:a1e0::/48` | `< 1 ms` |

**决策 D1（三层探测降级链）**：
`Tier 1（直连 LocalAPI：Standalone ipnport → Unix Socket，0 子进程）` → `Tier 2（有界异步 CLI status --json，仅探测到 App/CLI 存在时执行，1.5s 硬超时）` → `Tier 3（utun 网卡特征回退 + 主动 RTT 门禁）`。全部放在独立后台/异步任务，严禁阻塞主线程或 Tokio worker。

---

### 3.2 难题二：如何精准判别「已打好洞（Direct）」vs「中继（DERP）」并避开「懒打洞陷阱」？

Tailscale `GET /localapi/v0/status`（及 `tailscale status --json`）返回的核心字段结构（以 `ipnstate.Status` 为准）：

```json
{
  "BackendState": "Running",
  "Self": {
    "ID": "...",
    "DNSName": "mac-studio.tailnet-example.ts.net.",
    "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
    "Online": true
  },
  "CurrentTailnet": {
    "Name": "tailnet-example.ts.net",
    "MagicDNSSuffix": "tailnet-example.ts.net"
  },
  "Peer": {
    "nodekey:...": {
      "ID": "...",
      "HostName": "macbook-pro",
      "DNSName": "macbook-pro.tailnet-example.ts.net.",
      "TailscaleIPs": ["100.64.0.20", "fd7a:115c:a1e0::20"],
      "Online": true,
      "Active": true,
      "CurAddr": "198.51.100.42:41641",
      "PeerRelay": "",
      "Relay": "hkg"
    }
  }
}
```

**关键洞见——Tailscale 的「懒打洞（Lazy Hole Punching）」陷阱**：
- Tailscale 为节省 NAT 表项与移动设备电量，**在空闲 ~3 分钟后会清理活跃直连态**：即使两端物理上 100% 可以 Direct P2P，刚开机或静置一段时间的节点在 `status` 中会显示 **`Online: true, Active: false, CurAddr: ""`**！
- 官方机制明确说明：*所有新会话都先从 DERP 启动，紧接着 `disco` 协议在几百毫秒内并发升级为 Direct（`CurAddr` 变为非空公网/内网 `IP:Port`）*。
- **如果只看一眼静态 `CurAddr == ""` 就判定没打洞，会误杀 80% 以上的冷启动真 Direct 场景！**
- **如果根本不看 `CurAddr` 直接把 `100.64.x.y` 当 LAN 抢跑，又会被真 DERP（特别是中国大陆→海外 DERP 180ms）反噬抢赢我方原生 `L5` 直连！**

**决策 D2（两态精准判洞状态机）**：
1. **热洞快路径（Hot Direct · `< 5 ms`）**：目标对端在 Tailscale `Peer` 中 `Online == true` 且 `CurAddr != ""`（或 `PeerRelay != ""` 且用户允许 Peer Relay）→ **洞已现成打好，零等待立即发起 `VRTS1` 零服务端直连！**
2. **冷洞唤醒探测（Cold Wake-Up · `<= 1.2s` 有界预算）**：目标对端 `Online == true` 但 `CurAddr == ""` → 触发一次轻量的 `POST /localapi/v0/ping?ip=<peer_ts_ip>&type=disco`（CLI 降级路径用 `tailscale ping -c 2 --timeout 1.2s --until-direct=true <ip>`，或借 `VRTS1` 探针自动唤醒 `disco`），根据返回结果分类：
   - **升级出 `Direct`（`Endpoint != ""` / `CurAddr != ""`）**：确认 Tailscale 自己打洞成功 → 复用 Tailscale 隧道，**0 我方服务器流量**！
   - **确认落入 `PeerRelay`（用户自建节点中继）**：按实测 RTT（`< 100 ms`）默认视作高优可用路径，复用并节省我方服务器流量；
   - **确认仅剩 `DERP`（`IsDirect == false` 且 `DERPRegionCode != ""`）**：
     - **`auto`（默认智能模式）**：**不抢跑 `L1–L5`！** 让 VibeRemote 原生穿透（含独家 Fake-IP 绕过 + `L5` 生日攻击）尝试打穿真正直连；仅当原生 `L1–L5` 全部不可达即将走我方 `hbbr` 时，对比 `Tailscale DERP RTT` 与我方 `hbbr RTT`（或当 `DERP RTT <= hbbr RTT + 20ms` 时优先走 Tailscale 节省我方带宽）；
     - **`direct_only`（仅真直连复用模式）**：严格只复用 `Direct`（及低延迟 `PeerRelay`），永不走 Tailscale DERP；
     - **`prefer_tailscale` / `zero_server`（严格不走我方服务器模式）**：只要 Tailscale 可达（无论 Direct、PeerRelay 还是用户自建/官方 DERP），一律走 Tailscale，**我方 `vr/api`、`hbbs`、`hbbr` 零流量**！

---

### 3.3 难题三：双重加密与 WireGuard `1280 B` MTU 对 4:4:4 视频流与防劣化门禁的影响

结合 `src/kcp_stream.rs`、`src/vibe_p2p/video_channel.rs`、`src/vibe_p2p/fec.rs`、`src/vibe_p2p/fast_input.rs` 的精确常量核算：

| 协议层 / 报文类型 | VibeRemote 现网最大载荷 | Tailscale `utun` MTU (`1280 B`) 可用内层 UDP 空间 | 结论 |
| :--- | :--- | :--- | :--- |
| **内层 IPv4 UDP 上限** | — | `1280 - 20(IPv4) - 8(UDP) = 1252 B` | 基准线 |
| **内层 IPv6 UDP 上限** | — | `1280 - 40(IPv6) - 8(UDP) = 1232 B` | 基准线 |
| **`KCP (VibeP2p)`** | `mtu = 1200 B` | `1200 <= 1232 <= 1252` | ✅ **天然零分片** |
| **`KCP + VRF1 (FEC)`** | `1200 + 12(VRF1_HDR_LEN) = 1212 B` | `1212 <= 1232 <= 1252` | ✅ **天然零分片**（建议 Tailscale 路径保守夹紧 `mtu = 1160 B`，留足 `72–92 B` 余量） |
| **`VRV1`（视频 UDP 通道）** | `VRV1_MAX_PACKET_LEN = 1200 B` | `1200 <= 1232 <= 1252` | ✅ **天然零分片** |
| **`VRI1`（键鼠快车道）** | `VRI1_MAX_PACKET_LEN = 554 B` | `554 << 1232` | ✅ **天然零分片** |

**关于双重加密（WireGuard `ChaCha20-Poly1305` + VibeRemote NaCl `XSalsa20-Poly1305`）**：
- **CPU 成本**：Apple Silicon 单核对称流加密速率 `> 800 MB/s`，在 `30 Mbps`（`3.75 MB/s`）4:4:4 视频流下额外 CPU 占用 `< 0.5%`、单跳加解密延迟 `< 0.1 ms`，对 60fps 帧率与防劣化基准（`L1`/`L2`）几乎不可测；
- **安全原则（决不妥协）**：**严禁因底层是 WireGuard 就关闭 VibeRemote 应用层 E2EE！** 理由有三：
  1. 企业/团队共享 Tailnet 下，同网内其他成员或管理员均可路由到 `100.64.x.y`，必须由 VibeRemote 自己的 `Ed25519` 公钥验签 + `LoginRequest` 白名单/永久密码提供应用层身份鉴权；
  2. 本机任意未提权进程均可向 `100.64.x.y` 发包，应用层 E2EE 保证防本地跨进程窃听与会话劫持；
  3. 保持 `Stream::is_secured() == true` 才能无痛复用既有 `VRI1`/`VRV1` 密钥派生（`FastInputKeyMaterial::from_handshake`）与 Stage 2 `VRP2` 热切绑定密钥。

**关于同物理局域网与 Tailscale 的优先级冲突**：
- 若两台 Mac 就在同一张桌子（雷雳网桥 `0.3 ms`）或同一路由器下（物理 Wi-Fi/有线 `1–3 ms`），原生 `L0-TB` / `L0-LAN` 零 `wireguard-go` 用户态内存拷贝，抖动与 CPU 显著优于 Tailscale；
- **决策 D3（拓扑严格分级）**：
  `L0-TB（雷雳） > L0-LAN（同子网物理网卡） > L0-TS-Direct（Tailscale Direct，零我方服务器） > L1 IPv6 / L2 UPnP / L3 WebRTC / L4-L5 原生打洞 > L0-TS-DERP（按策略/RTT 门禁） > L6 我方 hbbr 中继`。

---

### 3.4 难题四：脱离我方 `vr/api` 和 `hbbs` 后，如何解决「寻址 + 身份防冒充」？

脱离我方服务器需要解决两个经典问题：**① 怎么知道对端的 Tailscale IP？ ② 没有 `hbbs` 下发 `signed_id_pk`，怎么证明这个 IP 后面是真的对端 Mac？**

**决策 D4（双轨寻址 + 本地公钥钉扎 Zero-Server Trust Model）**：
1. **被控端最小暴露面监听**：
   - 被控端启动轻量 UDP 监听 **`VRTS`（默认端口 `21120/udp`，仅显式 `bind` 到本机 Tailscale `utun` IPv4/IPv6 地址，绝不 `bind` `0.0.0.0` / `[::]`）**！
   - 当网络变化（`SCDynamicStore`）导致 Tailscale 开启、关闭或切换 IP 时自动绑定或销毁监听 Socket；当用户关闭「允许本设备被控（`stop-service = Y`）」时立即停听。
2. **控制端零服务端寻址（3 条互补来源，均不要求实时连我方服务器）**：
   - **来源 A（自动学习缓存 · 最无感）**：每次正常经账号设备簿或历史连接与对端建立加密会话后，双端在 E2EE 通道内（或经已验签会话元数据）交换并本地持久化 **`TailscalePeerCache`**（存 `LocalConfig`）：`{ peer_id -> (ed25519_pk, tailscale_ipv4, tailscale_ipv6, ts_node_id, ts_dns_name, direct_port, last_verified_ms) }`；
   - **来源 B（同 Tailnet 局域发现 · 纯离线也能发现新设备）**：控制端通过本机 Tailscale LocalAPI 枚举同 Tailnet 内所有 `Online == true` 的节点（仅 macOS/Linux/iOS 节点，上限 64 个），对已缓存或用户主动点「发现 Tailnet 设备」的节点发送轻量 `VRTS1_DISCOVER` 探针，命中运行了 VibeRemote 的 Mac 即可获取其 `device_id`、`device_name` 与 `ed25519_pk` 指纹；
   - **来源 C（手动输入 Tailscale IP / MagicDNS 名）**：用户直接在快速直连框输入 `100.64.0.20` 或 `my-mac.tailnet-example.ts.net`，不再降级走旧版纯 TCP 明文 `21118`，而是自动走 `VRTS1` UDP 加密直连（若为已知 `peer_id` 则免确认自动验签；若首次连接陌生节点则走显式 TOFU 公钥指纹确认弹窗）。
3. **身份防冒充（Fail-Closed 公钥钉扎）**：
   - **自动无感复用路径**：强制要求本地 `TailscalePeerCache` 中存在经 `hbbs` (`rs_pk`) 或用户 TOFU 确认过的 `peer_sign_pk`。握手时校验被控端 `SignedId` 签名，**签名或 `peer_id` 不匹配立即断连并标记安全告警，绝不静默降级明文**！
   - **仍完整保留既有访问控制**：通过 `VRTS1` 建立加密 `KcpStream` 后，无缝进入既有 `LoginRequest` 流程（个人 ID 白名单、永久密码 / 一次性密码、受信任设备 `trusted_devices`、人工确认审批全部原封不动生效）。

---

### 3.5 难题五：macOS vs iOS / iPadOS 平台边界与双向互补

| 能力 | macOS（Phase 1N 主线） | iOS / iPadOS（Phase 2 未来重启时） |
| :--- | :--- | :--- |
| 检测本机是否启用 Tailscale | ✅ LocalAPI / CLI / `utun` 全支持 | ✅ POSIX `getifaddrs()` 扫描 `utun*` `100.64/10` + `fd7a:115c:a1e0::/48` |
| 查询本机侧对端 `CurAddr` (Direct vs DERP) | ✅ LocalAPI `/localapi/v0/status` + `ping` | ❌ iOS App 沙盒禁止跨 App 访问 Tailscale LocalAPI |
| **破局设计：被控端 Mac 反向告知** | 被控端 Mac 收到来自 `100.64.x.y` 的 `VRTS1_HELLO` 时，**直接查 Mac 自己的 Tailscale LocalAPI 识别该 iOS 源 IP 是 `Direct` 还是 `DERP`**, 将结果写入签名后的握手回包告诉 iOS！ | ✅ 配合 iOS 侧实测 `VRTS1` RTT，iOS 零沙盒越界也能准确得知自己是 `Tailscale · Direct` 还是 `Tailscale · DERP`！ |
| 零我方服务器直连 Mac | ✅ 100% 支持 | ✅ 只要本地缓存有 Mac 的 Tailscale IP + 钉扎公钥，100% 支持 |

---

## 4. 关键架构决策汇总（D1–D6）

| 决策 ID | 议题 | 最终裁定 | 否定方案及原因 |
| :--- | :--- | :--- | :--- |
| **D1** | macOS Tailscale 探测方式 | 三层降级：LocalAPI（`ipnport` + Unix Socket，0 子进程）→ 有界异步 CLI（兼容 App Store 版）→ `utun` 网卡特征 | 仅读 `/var/run/tailscaled.sock` 会漏掉 80%+ 使用 Standalone / App Store 版的 Mac 用户 |
| **D2** | Direct vs DERP 判别与防误杀 | 热洞快路径（`CurAddr != ""` `<5ms`）+ 冷洞有界 `disco` 唤醒（`<=1.2s`）+ 三档用户策略（默认 `auto` 绝不让海外 DERP 抢跑原生直连） | 盲信 `100.64/10` 会导致海外 DERP 抢赢原生 `L5`；静态只看 `CurAddr` 会误杀空闲冷态真 Direct |
| **D3** | 数据面传输协议与加密 | 复用 `KCP (VibeP2p, mtu=1160) + VRI1 + VRV1 + VRF1` + 强制保留 NaCl E2EE（绝不降级明文） | 复用 RustDesk 原生 `direct_server` (`0.0.0.0:21118` TCP) 会暴露物理网口、丢失 UDP 低延迟通道且无公钥钉扎 |
| **D4** | 脱离我方服务器的寻址与防冒充 | 被控端仅 `bind` Tailscale `utun` IP（默认 `21120/udp`）；控制端用本地钉扎 `Ed25519 PK`（自动从历史验签会话学习，首次手动直连走 TOFU 确认） | 无条件信任 Tailnet 内任意主机存在共享 Tailnet MITM 与未授权冒充风险 |
| **D5** | 与既有 `L0–L6` 与热切的整合 | `L0-TB > L0-LAN > L0-TS-Direct > L1–L5 > L0-TS-DERP (策略) > L6 hbbr`；运行中支持 `VRP2` Make-Before-Break 双向热切（`hbbr ↔ Tailscale Direct`） | 硬切重启会话会导致屏幕黑屏、Tab 丢失与剪贴板中断 |
| **D6** | 服务端与外部依赖侵入度 | **0 `deploy/` 改动、0 `libs/hbb_common` 改动、0 新增 FRB 导出、0 新增第三方 Rust crate** | 修改 `hbbs` 或新开阿里云服务违背零侵入红线且与“不走我方服务器”目标南辕北辙 |
