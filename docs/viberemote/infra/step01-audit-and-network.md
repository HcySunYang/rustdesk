# VibeRemote · Step 01（Roadmap `0.1`）阿里云宿主机余量只读盘点与网络路由实测留证

> **审计时间**：`2026-12-02`（Asia/Shanghai, UTC+8）
> **执行角色**：`VibeRemote Senior Core Engineer`
> **关联任务**：`docs/viberemote/execution-plan.md` Step 01 · `docs/viberemote/roadmap.md` `0.1`
> **操作范围**：100% 只读巡检与主动出站网络探测（**0 线上资源变更、0 容器/配置修改、0 敏感信息入库**）

---

## 1. 红线合规声明

- **线上零变更**：本次审计全程仅执行只读查询（SSH 只读系统命令、阿里云 CLI `Describe*` 只读接口、HTTP `GET /health`、出站 Ping/TCP/TLS/STUN/UDP 探测），未对阿里云 ECS、安全组、DNS、容器或 `/opt/*` 做任何写操作。
- **既有生产项目零侵入**：宿主机上正在运行的 **`YangLao`**（`/opt/yanglao`、`80/443`、`172.28.0.0/16`）、**`SunnyNest (CIT)`**（`/opt/cit`、`8443`、`172.30.0.0/16`）以及同机发现的 **`<THIRD_PROJECT>`**（仅内网、`172.21.0.0/16`）均保持零触碰、零重启。
- **公开 Fork 零泄密**：本文档已彻底脱敏，不含任何真实公网 IP、阿里云 ECS/RDS/安全组实例 ID、真实主域名（统一以 `<BASE_DOMAIN>`、`cit.<BASE_DOMAIN>`、`vr.<BASE_DOMAIN>` 表示）、SSH 密钥、口令或 API Token。

---

## 2. 阿里云 ECS 宿主机余量只读盘点（脱敏）

### 2.1 实例规格、系统与带宽计费

| 巡检项 | 实测值 | 评估 / 红线比对 |
|--------|--------|-----------------|
| **地域 / 可用区** | `cn-hangzhou` / `cn-hangzhou-j` | 华东杭州节点 |
| **实例规格与计费** | `ecs.e-c1m1.large`（`2 vCPU` / `2048 MiB` 标称，包年包月 `PrePaid`） | 轻量共享实例 |
| **操作系统与内核** | `Alibaba Cloud Linux 4.0.3 (OpenAnolis Edition)` · `Linux 6.6.102 x86_64` | 运行稳定 |
| **公网带宽计费与上限** | **`PayByBandwidth`（固定带宽）· 出网峰值 `3 Mbps`**（入网 `200 Mbps`） | 🔴 **P0 瓶颈**：非按量高带宽（50–100 Mbps），`3 Mbps` 无法承载 HiDPI/4:4:4 视频流中继，且会挤占 `YangLao`/`CIT` 生产带宽 |
| **内存现状（`free -m`）** | Total `1674 MiB` · Used `1215 MiB` · Free `277 MiB` · Buff/Cache `326 MiB` · **Available `458 MiB`** | 🔴 **P0 瓶颈**：可用物理内存仅 `458 MiB`，**低于** `vr` 规划硬上限 `576 MiB`，远未满足“保留 ≥ 1 GB 安全余量”门禁 |
| **Swap 余量** | `/swapfile` `2047 MiB`（已用 `0 MiB`） | 虽有 2 GiB Swap 兜底，但高频视频中继绝不应依赖 Swap |
| **磁盘余量（`df -h`）** | `/` 与 `/opt` 同挂载 `/dev/vda3`：总计 `40G` · 已用 `16G`（`41%`）· **可用 `23G`** | 🟢 充裕 |
| **`/opt/vr` 目录** | `NOT_EXISTS`（不存在） | 🟢 干净，无历史冲突 |

### 2.2 宿主机既有容器、内存分布与隔离现状

宿主机当前稳定运行 **6 个容器（归属 3 个项目）**：

| 容器名 | 镜像 | 状态 | 宿主机端口 | CPU% | 内存实占 / 限额 |
|--------|------|------|------------|-----:|-----------------|
| `yanglao-nginx-1` | `yanglao/nginx:latest` | Up 5 days | `80/tcp`, `443/tcp` | 0.00% | `3.83 MiB` / 未单独限额 |
| `yanglao-backend-1` | `yanglao/backend:latest` | Up 5 days (healthy) | 仅内网 `8000` | 0.08% | `176.0 MiB` / 未单独限额 |
| `cit-nginx-1` | `cit/nginx:latest` | Up 37 hours | `8443/tcp` | 0.00% | `7.97 MiB / 64 MiB` |
| `cit-backend-1` | `cit/backend:latest` | Up 7 hours (healthy) | 仅内网 `8000` | 0.07% | `82.12 MiB / 256 MiB` |
| `<THIRD_PROJECT>-app-1` | `<THIRD_PROJECT>/*` | Up 3 months (healthy) | 仅内网 | 0.06% | `380.5 MiB` / 未单独限额 |
| `<THIRD_PROJECT>-worker-1` | `<THIRD_PROJECT>/*` | Up 3 months (healthy) | 仅内网 | 0.00% | `134.3 MiB` / 未单独限额 |

> **内存去向核对**：上述 6 容器合计占用约 **`785 MiB`**，加上宿主机 `dockerd`（`84.4 MiB`）、`containerd`（`51.1 MiB`）、6× `containerd-shim`（合计约 `135 MiB`，约 `22.5 MiB/容器` 且不计入容器 cgroup `mem_limit`）、`systemd-journal`（`27 MiB`）、`aliyun-service`（`12.2 MiB`）与内核开销，总已用内存达 **`1215 MiB / 1674 MiB`**，物理可用仅剩 **`458 MiB`**。
> **新增隔离注意**：宿主机上除 `YangLao` 与 `SunnyNest (CIT)` 外，还有同机长期运行的第 3 个私有项目 **`<THIRD_PROJECT>`**（2 容器、仅内网、合计占 `~515 MiB`、独立网桥 `172.21.0.0/16`）与共享网桥 `shared-web`（`172.22.0.0/16`），后续若在本机操作同样严禁触碰。

### 2.3 Docker 网桥、监听端口与安全组核验

| 隔离维度 | 当前占用情况 | `vr` 规划资源检查 | 结果 |
|----------|--------------|-------------------|------|
| **Docker 网桥子网** | `bridge` (`172.17.0.0/16`)、`<THIRD_PROJECT>` (`172.21.0.0/16`)、`shared-web` (`172.22.0.0/16`)、`yanglao_web` (`172.28.0.0/16`)、`cit_cit_web` (`172.30.0.0/16`) | `vr_web` (`172.32.0.0/16`) | 🟢 未占用 |
| **宿主机监听端口（`ss -tuln`）** | 已监听：`80/tcp`、`443/tcp`、`8443/tcp`（及 SSH `22/tcp`） | `9443/tcp`、`21115/tcp`、`21116/tcp+udp`、`21117/tcp` | 🟢 全部空闲 |
| **安全组入方向规则** | 既有 6 条规则（含 `22/80/443/8443/ICMP` 等），均未包含 `vr` 端口 | `9443/tcp`、`21115–21117` 均未放行 | 🟢 符合预期（未做变更） |

### 2.4 双生产项目健康基线（只读 `GET /health`）

| 项目 | 探活地址（脱敏） | HTTP 状态码 | 响应体 | TLS 证书状态 |
|------|------------------|-------------|--------|--------------|
| **YangLao** | `https://<BASE_DOMAIN>/health` | **`200`** | `{"status":"healthy"}` | `Let's Encrypt`（有效，未临期） |
| **SunnyNest (CIT)** | `https://cit.<BASE_DOMAIN>:8443/health` | **`200`** | `{"status":"ok"}` | `Let's Encrypt`（有效，未临期） |

---

## 3. 微软中国公司网路由与出站策略实测

### 3.1 本机出口、代理与 TLS 特征

| 检测项 | 实测结果 | 关键工程解读 |
|--------|----------|--------------|
| **环境变量代理（`env`）** | 无 | 无需配置代理环境变量 |
| **系统代理（`scutil --proxy`）** | `HTTPEnable=0`, `HTTPSEnable=0`, `SOCKSEnable=0` | 无本地系统代理 |
| **公网出口归属（`ipinfo.io` 脱敏）** | **日本东京（Tokyo, JP）· `AS8075 Microsoft Corporation`** | 证实公司网经微软内部骨干直出东京 |
| **TLS 中间人检测（`openssl s_client`）** | `443` 与 `8443` 均返回原站 `Let's Encrypt` 证书 | 🟢 **无 SSL MITM 劫持**，Apple ATS 与 WSS TLS 1.3 原生兼容 |
| **`443/tcp` 透明 TCP 代理特征** | 到任意目标的 `443/tcp` `time_connect` 均约 `63–68 ms`（在东京出口处由企业边界代理应答 SYN-ACK），但应用层真实 RTT（`ttfb - tls`）反映真实跨网距离 | ⚠️ 仅看 `443/tcp` 建连时间会低估真实延迟，必须以 `8443/tcp`、ICMP 或 `ttfb - tls` 为准 |

### 3.2 公司网 → 现有阿里云杭州 ECS 路由与延迟

| 探测方式 | 样本数 | 实测结果 | 关键解读 |
|----------|-------:|----------|----------|
| **ICMP Ping** | 20 | 丢包 **`0.0%`** · `min / avg / max / stddev` = **`144.48 / 146.13 / 152.53 / 2.29 ms`** | 链路极稳定，但基线 RTT 约 `146 ms`（超过分支 A `≤ 120 ms` 目标，逼近 `150 ms` 红线） |
| **HTTPS `443/tcp`（YangLao）** | 10 | 10/10 HTTP `200` · `tcp_connect` 均值 `66.6 ms`（东京边界）· `tls` 均值 `304.5 ms` · `ttfb` 均值 `454.5 ms` · **真实单程往返 `ttfb - tls` 均值 `150.0 ms`** | 与 ICMP 吻合 |
| **HTTPS `8443/tcp`（CIT）** | 10 | 10/10 HTTP `200` · **`tcp_connect` 均值 `148.8 ms`**（min `142.1`, max `160.1`）· `tls` 均值 `300.7 ms`（`+151.9 ms`）· `ttfb` 均值 `448.5 ms`（`+147.8 ms`） | 实证非 `443` 端口直达杭州 ECS，端到端真实 TCP RTT ≈ **`148 ms`** |

**Traceroute 路径分段摘要（脱敏，ICMP 数值追踪）**：
- `Hop 1`：企业园区本地网关（`2.1 ms`）
- `Hops 2–6`：微软企业内网骨干专线直达日本东京（`55.5–58.0 ms`）
- `Hops 7–10`：Microsoft `AS8075` 东京公网边界（`55.7–60.7 ms`）
- `Hop 12`：中国联通 `AS4837` 日本东京对接点（`59.3 ms`）
- `Hops 13–17`：联通跨海国际链路回国进入浙江/杭州 → `<ECS_IP>`（**`140.9–148.6 ms`**，跨海回国单段跳增 **`+85 ms`**）

### 3.3 公司网出站防火墙策略与 NAT 类型实测（排除安全组干扰）

| 探测类别 | 测试目标与端口 | 实测结果 | 结论 |
|----------|----------------|----------|------|
| **TCP 出站（`portquiz.net`）** | `443`, `8443`, `9443`, `21115`, `21116`, `21117` | **6/6 全部连通**（`8443/9443/21115–21117` 均为 `212 ms` 稳定建连） | 🟢 公司网**不拦截** `9443` 与 `21115–21117/tcp` |
| **公网 RustDesk TCP 节点** | `rs-ny.rustdesk.com`: `21115`, `21116`, `21117` | `21115/tcp` OK（`281 ms`）、`21116/tcp` OK（`282 ms`）、`21117/tcp` 收到远端 `Connection refused`（非防火墙丢包超时） | 🟢 实证 RustDesk 原生 TCP 端口可正常出站；*注：`rs-sg`/`rs-cn` 当前公共 DNS 无解析记录* |
| **UDP 出站 & NAT 类型（RFC 5389 STUN，同一本机 UDP Socket 连续发往 4 个不同服务器）** | `stun.cloudflare.com:3478`（`62.2 ms`）<br>`stun.l.google.com:19302`（`57.7 ms`）<br>`stun1.l.google.com:19302`（`57.6 ms`）<br>`stun.miwifi.com:3478`（`57.6 ms`） | **4/4 全部返回成功**，且 4 个独立目标观测到的外网映射地址与端口**完全一致**（`EXT_IP_1:48426`） | 🟢 **重大利好**：公司网**放行 UDP 出站**，且为 **Endpoint-Independent Mapping（Cone NAT / 锥型 NAT）**，并非对称 NAT！只要家庭网同为锥型 NAT，**UDP/WebRTC P2P 直连打洞成功率极高** |
| **RustDesk `21116/udp` 双向合法 Protobuf 探测** | 向 `rs-ny.rustdesk.com:21116/udp` 发送合法 13 字节 `RendezvousMessage::RegisterPeer`（hex `320b0a09393939393939393939`） | 第 1 次发送即收到合法 4 字节 **`RegisterPeerResponse`（hex `3a021001`，`request_pk=true`）**，RTT `285.2 ms` | 🟢 **铁证**：公司网**完全放行 `21116/udp` 双向通信**，开源原版 `hbbs` 被控端注册无协议障碍！ |

### 3.4 阿里云各海外 / 国内地域参考延迟（从微软中国公司网实测）

| 参考地域 / 节点 | ICMP Ping (10×) 丢包与 RTT（min/avg/max/stddev） | HTTPS 真实应用 RTT（`ttfb - tls`, 5× 均值） | 对比杭州 ECS 收益 |
|-----------------|---------------------------------------------------|--------------------------------------------|-------------------|
| **阿里云日本东京（`ap-northeast-1`）** | `0.0%` · **`56.8 / 57.0 / 57.6 / 0.23 ms`** | **`62.3 ms`** | **快 `~89 ms`**（直连微软东京出口，几乎零绕路） |
| **阿里云中国香港（`cn-hongkong`）** | `0.0%` · **`101.5 / 101.7 / 102.4 / 0.26 ms`** | **`106.1 ms`** | **快 `~44 ms`**（需配合家庭网→香港延迟综合评判） |
| **阿里云新加坡（`ap-southeast-1`）** | `0.0%` · `125.9 / 126.1 / 126.8 / 0.24 ms` | `129.0 ms` | 快 `~20 ms` |
| **阿里云上海（`cn-shanghai`）** | `0.0%` · `138.3 / 143.3 / 151.6 / 3.54 ms` | `143.1 ms` | 持平 |
| **阿里云杭州（`cn-hangzhou`）** | `0.0%` · `142.2 / 143.9 / 147.8 / 1.99 ms` | `145.7 ms` | 基线（与实测杭州 ECS `146.1 ms` 一致） |
| Cloudflare Anycast（`1.1.1.1`） | `0.0%` · `55.7 / 55.9 / 56.7 / 0.27 ms` | — | 验证东京出口本地跳延迟 ≈ `56 ms` |

---

## 4. 家庭宽带 / 5G 复测区（待用户现场补齐）

### 4.1 复测结果记录表（待填）

| 测试项 | 家庭宽带（Wi-Fi / 有线） | 手机 5G 热点 | 备注 |
|--------|--------------------------|--------------|------|
| 出口运营商 / 城市 / ASN（脱敏） | _待填_ | _待填_ | 如电信/联通/移动 |
| 到杭州 ECS ICMP Ping（avg / loss） | _待填_ | _待填_ | 预期 10–35 ms |
| 到杭州 ECS `8443/tcp` TCP RTT（avg） | _待填_ | _待填_ | 验证非 443 端口直连 |
| 到阿里云东京（`ap-northeast-1`）ICMP / HTTP RTT | _待填_ | _待填_ | **关键：决定选东京还是香港节点** |
| 到阿里云香港（`cn-hongkong`）ICMP / HTTP RTT | _待填_ | _待填_ | **关键：决定选东京还是香港节点** |
| 到阿里云新加坡（`ap-southeast-1`）ICMP / HTTP RTT | _待填_ | _待填_ | 参考 |
| TCP 出站 `9443` / `21115–21117`（`portquiz.net`） | _待填_ | _待填_ | 预期全通 |
| STUN NAT 类型（Cone vs Symmetric） | _待填_ | _待填_ | **关键：若为 Cone NAT，与公司网可望 P2P 直连** |
| `21116/udp` RustDesk Protobuf 回包 | _待填_ | _待填_ | 验证原生注册 |

### 4.2 一键只读复测命令（零硬编码，直接复制执行）

> 回家连上家庭 Wi-Fi 或切换 5G 热点后，在终端按需传入环境变量 `ECS_HOST` 和 `BASE_DOMAIN` 运行即可（脚本 100% 只读，且自动脱敏公网 IP）：

```bash
# 可选：若要顺带测既有杭州 ECS，可先在当前终端导出（不写入任何文件）：
# export ECS_HOST="<你的ECS公网IP>"
# export BASE_DOMAIN="<你的主域名>"
# 仅测阿里云各地域与 NAT/端口时，不设上述两个变量也能直接运行。

python3 - << 'PYEOF'
import json, os, re, socket, struct, subprocess, time, urllib.request

ecs_host = os.environ.get("ECS_HOST", "").strip()
base_domain = os.environ.get("BASE_DOMAIN", "").strip()

print("=== 1. EGRESS ISP / ASN (IP REDACTED) ===")
try:
    with urllib.request.urlopen("https://ipinfo.io/json", timeout=8) as r:
        d = json.loads(r.read().decode())
        print(f"country={d.get('country')} region={d.get('region')} city={d.get('city')} org={d.get('org')}")
except Exception as e:
    print(f"ipinfo failed: {e}")

print("\n=== 2. ALIYUN REGION ICMP PING (10x) & HTTPS APP-RTT ===")
regions = [
    ("Aliyun Hangzhou (cn-hangzhou)", "oss-cn-hangzhou.aliyuncs.com"),
    ("Aliyun Hong Kong (cn-hongkong)", "oss-cn-hongkong.aliyuncs.com"),
    ("Aliyun Tokyo (ap-northeast-1)", "oss-ap-northeast-1.aliyuncs.com"),
    ("Aliyun Singapore (ap-southeast-1)", "oss-ap-southeast-1.aliyuncs.com"),
]
if ecs_host:
    regions.insert(0, ("Existing Hangzhou ECS (<ECS_IP>)", ecs_host))

for label, host in regions:
    p = subprocess.run(["ping", "-c", "10", "-i", "0.2", "-W", "2000", host], capture_output=True, text=True)
    loss = re.search(r"(\d+\.\d+% packet loss)", p.stdout)
    rtt = re.search(r"round-trip min/avg/max/stddev = ([^\n]+)", p.stdout)
    http_note = ""
    if host != ecs_host:
        deltas = []
        for _ in range(3):
            cp = subprocess.run(
                ["curl", "-sS", "-o", "/dev/null", "--max-time", "8",
                 "-w", "%{time_appconnect} %{time_starttransfer}", f"https://{host}/"],
                capture_output=True, text=True
            )
            parts = cp.stdout.strip().split()
            if cp.returncode == 0 and len(parts) == 2:
                deltas.append((float(parts[1]) - float(parts[0])) * 1000.0)
        if deltas:
            http_note = f" | http_rtt={sum(deltas)/len(deltas):.1f}ms"
    print(f"{label:36s} | loss={loss.group(1) if loss else 'N/A':18s} | icmp={rtt.group(1) if rtt else 'NO_REPLY'}{http_note}")

if base_domain:
    print("\n=== 3. EXISTING ECS 443 & 8443 TCP+TLS CHECK ===")
    for name, url in [("YangLao 443", f"https://{base_domain}/health"), ("CIT 8443", f"https://cit.{base_domain}:8443/health")]:
        cp = subprocess.run(
            ["curl", "-sS", "-o", "/dev/null", "--max-time", "10",
             "-w", "code=%{http_code} tcp=%{time_connect} tls=%{time_appconnect} ttfb=%{time_starttransfer}", url],
            capture_output=True, text=True
        )
        print(f"{name:14s} => {cp.stdout.strip() or cp.stderr.strip()}")

print("\n=== 4. OUTBOUND TCP PORT POLICY (portquiz.net) ===")
for port in [443, 8443, 9443, 21115, 21116, 21117]:
    t0 = time.perf_counter()
    try:
        s = socket.create_connection(("portquiz.net", port), timeout=4.0)
        dt = (time.perf_counter() - t0) * 1000.0
        s.close()
        print(f"TCP portquiz.net:{port:<5d} => OK ({dt:.1f}ms)")
    except Exception as e:
        print(f"TCP portquiz.net:{port:<5d} => FAIL ({e})")

print("\n=== 5. UDP STUN NAT TYPE (SINGLE SOCKET) ===")
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(3.5)
sock.bind(("0.0.0.0", 0))
seen_ips, results = {}, []
for h, p in [("stun.miwifi.com", 3478), ("stun.chat.bilibili.com", 3478), ("stun.hitv.com", 3478), ("stun.cloudflare.com", 3478)]:
    txid = os.urandom(12)
    req = struct.pack("!HHI12s", 0x0001, 0x0000, 0x2112A442, txid)
    try:
        ip = socket.gethostbyname(h)
        t0 = time.perf_counter()
        sock.sendto(req, (ip, p))
        data, _ = sock.recvfrom(2048)
        rtt = (time.perf_counter() - t0) * 1000.0
        pos, mip, mport = 20, None, None
        while pos + 4 <= len(data):
            atype, alen = struct.unpack("!HH", data[pos:pos+4])
            aval = data[pos+4:pos+4+alen]
            pos += 4 + ((alen + 3) // 4) * 4
            if atype == 0x0020 and alen >= 8 and aval[1] == 1:
                mport = struct.unpack("!H", aval[2:4])[0] ^ 0x2112
                mip = socket.inet_ntoa(struct.pack("!I", struct.unpack("!I", aval[4:8])[0] ^ 0x2112A442))
            elif atype == 0x0001 and alen >= 8 and aval[1] == 1 and mip is None:
                mport = struct.unpack("!H", aval[2:4])[0]
                mip = socket.inet_ntoa(aval[4:8])
        if mip is None or mport is None:
            raise ValueError("no mapped address in STUN reply")
        seen_ips.setdefault(mip, f"EXT_IP_{len(seen_ips)+1}")
        print(f"STUN {h}:{p} => OK mapped={seen_ips[mip]}:{mport} rtt={rtt:.1f}ms")
        results.append((seen_ips[mip], mport))
    except Exception as e:
        print(f"STUN {h}:{p} => FAIL ({e})")
sock.close()
if len(results) >= 2:
    is_cone = len({r[0] for r in results}) == 1 and len({r[1] for r in results}) == 1
    print("NAT_INFERENCE:", "Cone NAT (Endpoint-Independent, P2P friendly)" if is_cone else f"Symmetric NAT (ports={sorted({r[1] for r in results})})")

print("\n=== 6. RUSTDESK 21116/UDP PROTOBUF PROBE ===")
payload = bytes.fromhex("320b0a09393939393939393939")
usock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
usock.settimeout(3.5)
try:
    ip = socket.gethostbyname("rs-ny.rustdesk.com")
    t0 = time.perf_counter()
    usock.sendto(payload, (ip, 21116))
    resp, _ = usock.recvfrom(2048)
    print(f"UDP rs-ny.rustdesk.com:21116 => REPLY {len(resp)}B hex={resp.hex()} rtt={(time.perf_counter()-t0)*1000:.1f}ms")
except Exception as e:
    print(f"UDP rs-ny.rustdesk.com:21116 => FAIL ({e})")
usock.close()
PYEOF
```

---

## 5. 网络拓扑分支判定与 Step 02 架构建议

### 5.1 分支判定矩阵（基于微软中国公司网 + ECS 实测）

| 维度 | 实测事实 | 对分支判定的直接结论 |
|------|----------|----------------------|
| **协议可达性（分支 A vs B）** | 公司网 **`21116/udp` 双向合法 Protobuf 畅通**、`21115–21117/tcp` 畅通、`9443/tcp` 畅通、无 SSL MITM，且为 **Cone NAT（锥型 NAT）** | ✅ **彻底排除分支 B！** 原版开源 `hbbs` 的 `21116/udp` 被控端注册开箱即用，**无需**高成本魔改开源 `hbbs` 或购买商业 Pro；且若家庭网同为锥型 NAT，两端可直接 UDP/WebRTC P2P 打洞！ |
| **既有杭州 ECS 物理余量** | 内存可用仅 **`458 MiB / 1674 MiB`**（同机已跑 `YangLao` + `SunnyNest/CIT` + `<THIRD_PROJECT>` 6 容器） | 🔴 **触发红线**：无法安全满足 `vr ≤ 576 MiB` 且保留 `≥ 1 GB` 余量门禁，且新增 4 容器的 `containerd-shim` 本身还需额外占用约 `90 MiB` 宿主机内存，存在明显挤占/OOM 风险 |
| **既有杭州 ECS 公网带宽** | **`PayByBandwidth` 固定 `3 Mbps`** 出网 | 🔴 **触发红线**：`3 Mbps` 远低于 Vibe Coding 4:4:4 HiDPI 滚屏瞬时需求（10–50 Mbps），一旦走中继极易打满 3 Mbps 导致画面卡糊并**拖慢 `YangLao` 与 `SunnyNest/CIT`** |
| **公司网 → 杭州 ECS 延迟** | 经东京 `AS8075` 跨海回杭州，实测 **`146.1 ms`**（TCP `8443` `148.8 ms`），超过分支 A `≤ 120 ms` 标准、逼近分支 C `> 150 ms`；加上家庭→杭州中继总 RTT 约 `165–185 ms` | 🟠 **触发分支 C 条件**：对比之下，阿里云**东京仅 `57.0 ms`**、**香港仅 `101.7 ms`**（均 `0%` 丢包、`stddev < 0.3 ms`） |

> **综合分支结论**：**协议层属分支 A（全端口通 + Cone NAT，零改造开源 `hbbs`），但基础设施与路由层触发分支 C（既有杭州 ECS 存在“3 Mbps 固定带宽 + 458 MiB 可用内存 + 146 ms 绕海延迟”三重硬约束，不适合作为主力视频中继宿主机）**。

### 5.2 Step 02 架构选型建议（供 CTO 与用户拍板）

待用户补跑完第 4 节家庭宽带 / 5G 复测后，建议在以下两个清晰方案中拍板（**强推方案一**）：

1. **方案一（✅ 强烈推荐 · 物理零侵入 + 高带宽低延迟 · 符合分支 C）**：
   - 在阿里云新购一台极轻量 **按使用流量计费（`PayByTraffic`，峰值 `50–100 Mbps`）** 专属节点部署全套 `vr`（`hbbs` + `hbbr` + `vr/api` + `vr/nginx`），地域按家庭网复测结果二选一：
     - 若 `家庭 → 东京 RTT` ≤ `80 ms`：优先选 **阿里云东京（`ap-northeast-1`）**（公司仅 `57 ms`，双端中继总 RTT ≈ `115–135 ms`，且同城直连公司出口）；
     - 若家庭宽带赴日绕路高延迟而 `家庭 → 香港 RTT` ≤ `45 ms`：优先选 **阿里云中国香港（`cn-hongkong`）**（公司 `102 ms` + 家庭 `~40 ms` ≈ `142 ms`）。
   - **核心收益**：
     1. **对 `YangLao` / `SunnyNest(CIT)` / `<THIRD_PROJECT>` 达到 100% 物理级零影响**（零内存争抢、零 3 Mbps 带宽争抢）；
     2. **`50–100 Mbps` 峰值带宽**完美匹配“平时静止几乎零流量、滚屏切窗瞬间高清不糊”的 Vibe Coding 流量特征（按流量约 ¥0.8/GB，个人月费极低）；
     3. 专属节点可直接独占 `443/tcp`（或 `9443/tcp`）与 `21115–21117`，彻底免除宿主机 `443` 冲突；
     4. 搭配已验证的微软中国 **Cone NAT**，家庭端如同样为 Cone NAT 则优先 **P2P 直连（0 中继流量费）**，仅在 5G/对称 NAT 场景切至高带宽 `hbbr` 兜底。

2. **方案二（⛔ Architect 不建议豁免 · 仅作极端备选说明）**：
   - 即便仅将既有杭州 ECS 作为“信令 + 极简设备簿 API”轻量化共置并收紧容器限额至 `≤ 192 MiB`，4× `containerd-shim` 仍将额外消耗宿主机 `~90 MiB` 内存（不计入容器 cgroup 限额），使宿主机物理可用内存跌破 `300 MiB`（叠加同机 3 个未设限额的生产容器，存在 OOM 风险）；且 5G CGNAT 回退中继时仍会直接挤占既有 `3 Mbps` 固定带宽。**Architect 明确背书方案一，不建议对方案二给予豁免。**
