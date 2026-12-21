---
name: "完成标准 (Definition of Done)"
description: "VibeRemote 全队统一的完成标准与验收门禁。任何任务结项或评审前必须对照检查。"
---

# Definition of Done（全队共享完成标准）

## 1. Spec 与路线图一致性
- [ ] 已先阅读 `docs/viberemote/PRD.md`、`docs/viberemote/roadmap.md` 与（涉及部署/网络时）`docs/viberemote/infra/aliyun-resource-spec.md`。
- [ ] 代码行为与 PRD 保持一致；如经用户确认调整需求口径，已同步更新 `docs/viberemote/PRD.md`。
- [ ] 任务完成后在 `docs/viberemote/roadmap.md` 更新状态与简明结果摘要。

## 2. 最小侵入与代码质量
- [ ] 遵守根目录 `AGENTS.md` 中的 Rust / Tokio / 日志节流 / Flutter-Rust-Bridge（**禁跑 `flutter_rust_bridge_codegen`**）规范。
- [ ] 已完成回归面检查：Rust 核心（`src/`）保持最小侵入与模块化，Flutter UI（`flutter/`）精简清晰、无死代码与调试残留。
- [ ] 严守 Apple-only + Vibe Coding 范围（KISS / YAGNI），无 Windows/Linux/Android 冗余适配或游戏功能膨胀。

## 3. 安全、防泄密与阿里云双项目隔离（P0 红线）
- [ ] 公开 Fork 零敏感信息核验：变更 diff 中无真实公网 IP、云实例 ID、密码、私钥、Token 或 `.p8` 凭据。
- [ ] 任何 `deploy/**` 或服务端改动 100% 遵守 `docs/viberemote/infra/aliyun-resource-spec.md`（不碰 `/opt/yanglao`、`/opt/cit`、`80`/`443`/`8443`、`172.28`、`172.30`、`yanglao_prod`、`cit_prod`，无全局 `docker prune`）。
- [ ] macOS 隐私屏、HiDPI 分辨率切换、全屏快捷键透传均具备异常退出/断连自动恢复与本地逃逸机制。

## 4. 测试与防劣化验证门禁
- [ ] Rust 改动：运行最小覆盖范围的 `cargo check` / `cargo test` 并通过。
- [ ] Flutter 改动：运行 `flutter analyze` 与对应 `flutter test`（测试置于 `flutter/test/*_test.dart`）并通过。
- [ ] **性能与画质防劣化门禁（命中性能敏感面时强制）**：凡触及传输/队列/拥塞控制/FEC、采集/编解码/码控/缩放、视频渲染或高频输入路径，必须按 `docs/viberemote/anti-regression-benchmark-spec.md` §5 执行 `./scripts/run-anti-regression-bench.sh --l1|--l2|--all --compare <最新 baseline-*.json>`（当前锁定 `docs/viberemote/benchmarks/baseline-v1.5.40+108-macos27.3.json`；`L3` 实机改动对照 `vibe-bench-60s.html` + `python3 scripts/check-anti-regression.py --layers l3`）并附 Markdown Diff 表与退出码：仅 **`exit 0`（`ALL GATES PASS`）** 可结项，**`exit 1`** 硬阻断，**`exit 2`（`HEVC_REALTIME_TIER_SHIFT`）** 须待热态平稳后重跑同档对比（绝不视作 PASS）；未经用户明确批准严禁运行 `--write-baseline` 或改动门禁阈值（非性能面改动可豁免）。
- [ ] 清晰汇报实际执行的命令、通过结果、**回归面**、**防劣化跑分 Diff（若适用）**以及**未验证边界**（如微软中国公司网实测、双屏真机、iPhone/iPad TestFlight 真机与 PiP 行为），绝不夸大验证覆盖。

## 5. 评审与操作红线
- [ ] 涉及阿里云隔离部署、安全鉴权、FFI 契约或重大里程碑的改动已过 `VibeRemote Architect` 独立评审且 0 遗留 P0。
- [ ] 未经用户明确要求，不执行 `git add / commit / push`、阿里云 `--apply` 部署或 TestFlight 上传。
