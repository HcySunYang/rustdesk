---
name: "Rust 核心与 macOS 原生规范"
description: "VibeRemote Rust 核心、视频流 QoS、网络穿透与 macOS 原生桥接编码规范。修改 src/**、libs/base/**、libs/scrap/** 时自动生效。"
applyTo: "src/**,libs/base/**,libs/scrap/**"
---

# Rust 核心与 macOS 原生编码规范

> 本规范建立在根目录 [`AGENTS.md`](../../AGENTS.md) 之上，补充 VibeRemote（Apple-only + Vibe Coding）专项约束。

## 1. Rust 与 Tokio 铁律
- 生产代码禁止 `unwrap()` / `expect()`（仅允许测试或防互斥锁中毒）；统一 `Result` + `?` 或显式降级处理，严禁静默吞错。
- 严禁创建嵌套 Tokio Runtime、严禁在异步代码内调用 `block_on()` / `std::thread::sleep()` 或持锁跨 `.await`。
- 每帧、每包、每输入事件等高频路径严禁无节流 `debug!`/`info!`，必须使用 `log::trace!` 或 `hbb_common::throttled_log!`。
- 同 crate 导入合并为单条 `use` 语句（除独立 `#[cfg(...)]` 或 `pub use` 外）。

## 2. 最小侵入与跨层边界
- 客户端专属配置键统一定义于 `libs/base/src/config/keys.rs`；**尽量不修改 `libs/hbb_common/` 子模块**。
- 新增功能以独立函数或 `#[cfg(target_os = "macos")]` / `#[cfg(target_os = "ios")]` 模块增量挂载，在共享文件（`src/server/connection.rs`、`src/rendezvous_mediator.rs` 等）中只保留薄钩子，便于未来合入上游修复。
- **严禁向 `src/flutter_ffi.rs` 新增 FRB 函数或日常重跑 `flutter_rust_bridge_codegen`**；跨层需求一律优先复用既有选项/事件通道与 `MethodChannel`，底层确需导出时走独立 `#[no_mangle] pub extern "C"` 符号并与 Client Engineer 对齐。

## 3. macOS 原生能力可靠性（`src/platform/macos.rs` / `macos.mm` / `src/privacy_mode/macos.rs`）
- **HiDPI 分辨率切换**：调用 `MacSetMode(..., tryHiDPI: true)` 前必须记录原始显示模式，并在正常断连、异常掉线与服务析构路径均确保自动还原原分辨率。
- **隐私屏与锁屏时序**：启用隐私屏时联动静音被控端音频；断开自动锁屏前必须调用 `turn_off_before_lock`；确保进程退出或 `Drop` 必复位 Gamma 表，防止本地 Mac 永久黑屏。
- **快捷键透传**：全屏系统键透传（含 `CGEventTap` 拦截 `Cmd+Tab` / `Cmd+Space` / `Ctrl+方向键`）必须保留明确的本地逃逸热键，防止锁死本地控制端。
- **防睡眠保活**：被控端防系统休眠使用 macOS `IOPMAssertion` 并在停止被控或进程退出时释放断言。

## 4. 视频流与微软中国网络适配
- 优先使用 `hwcodec`（VideoToolbox）+ `screencapturekit`；编码或 I444 不可用时必须干净回退至可用软件/4:2:0 编解码，不得黑屏或崩溃。
- 网络回退逻辑（P2P → Relay / WSS `9443`）须避免长时间卡死在对称 NAT 打洞阶段，并向上层透出准确的路径类型（`P2P` / `Relay` / `WSS`）、RTT、帧延迟、丢包率与会话累计字节数，供 HUD 与流量统计展示。

## 5. 性能与画质防劣化门禁（核心热路径强制）
- 严格遵循 [`docs/viberemote/anti-regression-benchmark-spec.md`](../../docs/viberemote/anti-regression-benchmark-spec.md) §2 & §5，对比 `docs/viberemote/benchmarks/` 下最新锁定基线（当前为 `docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`）：
  - 修改传输、KCP、FEC、队列、拥塞控制或快输入（`kcp_stream.rs`、`vibe_p2p/**`、`video_qos.rs`、`connection.rs`、`io_loop.rs`）交付前必跑：
    `./scripts/run-anti-regression-bench.sh --l1 --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`
  - 修改采集、编解码、色度/色彩或码控（`video_service.rs`、`static_refresh.rs`、`macos_vt*`、`macos_sck*`、`libs/scrap/**`）交付前必跑 `--l2`（改变帧体积/码率突发时跑 `--all`）：
    `./scripts/run-anti-regression-bench.sh --l2|--all --compare docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`
  - **三态退出码协议**：仅 `exit 0` 可交付；`exit 1`（硬门禁失败）立即回退或重设计；`exit 2`（`HEVC_REALTIME_TIER_SHIFT` 硬件跨档）绝不当成 PASS，待稳态重跑 1–2 次取同档结果。
  - **严禁**未经用户明确批准执行 `--write-baseline` / `--force-overwrite-baseline`、修改 `scripts/check-anti-regression.py` 阈值或删减压测 Profile。
