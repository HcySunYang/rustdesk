# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Changed
- **iOS TestFlight 构建号与发布留证同步至 `v1.5.50+123`**：同步 `flutter/pubspec.yaml` 至 `1.5.50+123`，并在 `docs/viberemote/infra/deployment-log.md` 留存 `IOS-17` TestFlight 上传记录。
- **iOS 远控缩放阻尼吸附、双模式长按震动拖拽与双指长按全向畅滚引擎（IOS-17）**：
  - **视口缩放底线与松手震动吸附**（`ios_render_texture.dart`、`model.dart`、`vibe_ios_touch_controller.dart`、`vibe_ios_remote_page.dart`）：升级 `resolveVibeMobileScaleBounds` 锁定稳态 `minScale = s_fit` 并暴露 `0.72×s_fit` 阻尼过冲下限；新增 `CanvasModel.updateMobilePinch`、`computeVibeIosRubberBandPinchScale`（帧率无关渐进阻尼）与 `computeVibeIosViewportSnapTarget`（越界缩小触发 `HapticFeedback.mediumImpact()` 并以 `240ms` 可打断缓动动画吸附回 `s_fit` 且与 §3.5 底部面板磁吸紧贴协同，放大态超界平移松手平滑夹紧四边边界，逐帧同帧同步 `_syncIosMetalCanvasNow()`）。
  - **双模式统一 380ms 单指长按震动左键拖拽**（`vibe_ios_touch_controller.dart`、`vibe_ios_remote_page.dart`）：在 `trackpad` 与 `direct` 模式统一实现 `380ms` 单指静止长按震动进入左键按住拖拽（选文字 / 拖窗口），移除旧 `direct` 长按右键冲突分支并统一由双指轻点触发右键；保留双击不放与悬浮左键拖拽，全路径（抬手 / `pointerCancel` / 多指打断 / 切模式 / 切 `viewOnly` / 外接键鼠接管 / 退后台 / `dispose`）成对释放左键防卡键。
  - **UU 纯净零歧义双指状态机与全向畅滚引擎**（`vibe_ios_touch_controller.dart`、`vibe_ios_floating_mouse_overlay.dart`、`vibe_ios_remote_page.dart`、`vibe_strings_ios.dart`）：双指直接捏/拖专职控本地视口缩放与平移，双指轻点右键 / 双击重置，双指静止长按 `260ms` 震动锁定远端上下左右 2D 全向滚动且彻底屏蔽间距变化误缩放；升级 `VibeIosSmoothScrollAccumulator` 接入视口感知补偿、类 Mac 非线性速度加速曲线（`computeVibeIosScrollDelta`）、智能主轴防抖、60Hz/120Hz 同帧多指增量合并与抗尾帧掉速 `70ms` 窗口惯性（`tau = 0.36s`）；全部 `trackpad` JSON 显式携带 `"inverted"` 元数据，显式解耦自然抬手 `onTwoFingerScrollEnd` 与取消/打断 `onTwoFingerScrollCancel` / `onScrollCancel` 并经 `_endActiveTouchScroll` + `shouldStartVibeIosScrollMomentum` 杜绝悬空动量与未闭合滚动 phase；同步更新中英文 `VibeL10n` 手势速查文案。
- **版本与官网同步至 `v1.5.50+122`**：同步 `Cargo.toml` / `Cargo.lock`、`flutter/pubspec.yaml`、`portal/package.json`、`portal/*.html` 至 `v1.5.50` / `1.5.50+122`，并在 `docs/viberemote/infra/deployment-log.md` 留存 macOS `v1.5.50` 公证 DMG 官网发布记录。
- **版本、官网与 TestFlight 构建号同步至 `v1.5.49+121`**：同步 `Cargo.toml` / `Cargo.lock`、`flutter/pubspec.yaml`、`portal/package.json`、`portal/*.html` 至 `v1.5.49` / `1.5.49+121`，并在 `docs/viberemote/infra/deployment-log.md` 留存 `KBD-1` macOS 公证 DMG 官网发布与 iOS TestFlight 上传记录。
- **iOS TestFlight 构建号与发布留证同步至 `v1.5.48+120`**：同步 `flutter/pubspec.yaml` 至 `1.5.48+120`，并在 `docs/viberemote/infra/deployment-log.md` 留存 `IOS-16` TestFlight 上传记录。
- **版本与官网同步至 `v1.5.48+119`**：同步 `Cargo.toml` / `Cargo.lock`、`flutter/pubspec.yaml`、`portal/package.json`、`portal/*.html` 至 `v1.5.48`，并在 `docs/viberemote/infra/deployment-log.md` 留存 macOS `v1.5.48` 公证 DMG 官网发布记录。
- **macOS 进阶模块生产化脱敏与原生 Runner 清零（MAC-2）**：
  - **Tailscale 设置卡**（`vibe_tailscale_settings_card.dart`、`vibe_strings_tailscale.dart`）：移除顶部技术探测层级徽章（`LocalAPI` / `tailscaled` / `CLI` / 仅网卡特征），未检测到运行态时收敛为紧凑单行提示，信任设备列表隐藏裸安全指纹，全面清洗「阿里云 / 我方服务器 / 我方信令 / 我方中继 / `utun` / `TOFU` / 钉扎 / `Ed25519 SHA-256`」等内部术语。
  - **KVM 键鼠共享与 Desk Sync 联动作息**（`vibe_kvm_setup_dialog.dart`、`vibe_home_workbench.dart`、`vibe_strings_kvm.dart`、`vibe_strings_desk_sync.dart`）：移除状态条 `0 视频采集` 徽章，全面清洗 PRD 自夸/自辩与底层网卡术语（`3 秒启用`、`0 额外权限`、`0 权限`、`bridge0`、`绝不锁死`、`绝不弹紫色录屏标`、`零隐私风险`、`运行期即时热生效` 等），并将 KVM 硬逃逸键帽统一为 macOS 原生符号 `⌃ ⌥ ⌘ ⎋`。
  - **端口转发**（`vibe_port_forward_popover.dart`、`vibe_port_forward_controller.dart`、`vibe_strings_remote.dart`）：移除 `' · Mux'` 协议后缀与架构自语，预设标题/标签/路由展示全面接入 `VibeL10n` 双语表，并将远控视频画布之上的 `VibeGlassCard` 替换为零 `BackdropFilter` 高拟真 `VibeGlass` 容器。
  - **文件传输与轻聊天**（`vibe_file_transfer_view.dart`、`vibe_strings_remote.dart`）：将全部 15 处旧 `translate(...)` 迁出至 `VibeL10n`，通道状态胶囊去除 `E2EE` 后缀并收敛为「直连 / 中继 / 连接中…」，新增 `formatVibeTransferError()` 对原始 OS/Rust `job.err` 做友好双语映射，轻聊天副标题收敛为「会话消息 / Session Messages」。
  - **macOS 原生 Runner 与授权提示层**（`Info.plist`、`MainMenu.xib`、`src/platform/privileges_scripts/{install,uninstall}.scpt`）：移除未使用的 `NSMicrophoneUsageDescription` 权限声明，将初始菜单项 `Preferences…` 更新为 `Settings…`，并将后台守护安装/卸载系统授权文案产品化为 `background service`。
- **macOS 核心面生产化 UI 收口（MAC-1）**：
  - 将 `macos / MacOS` 重复系统前缀清洗下沉至 `VibeDeviceItem.metadataLine` 单一真相源（macOS 首页卡片、原生托盘 tooltip 与 iOS 卡片三端共用），并在 `main.dart` 为 macOS 跳过上游 RustDesk `checkUpdate()`。
  - 首页星港工作台顶栏在线态降噪（正常在线不展示冗余「服务正常」胶囊，仅在被控关闭/连接中/连接异常时展示零域名状态提示），清洗权限卡底脚、硬编码底栏及旧 `translate('Copied')` 至 `VibeL10n`，并移除同 Tailnet 发现设备列表中的裸密钥指纹。
  - 本机设置页彻底移除「私有中继网关」卡片（含 ID/Relay/API 域名、`WSS` 徽章与「备选高带宽中继」配置区，保留底层配置键兼容），清除过时 `Phase 1.5` 提示、`LaunchDaemon / LaunchAgent`、`Caffeinate`、`Gamma`、更新弹窗与版本行未本地化 `macOS Apple Silicon` 标签及「内测 / Beta」字样。
  - 远控控制中心彻底移除原生 Metal 逃生开关 / `Bicubic` / `Bilinear` / `CAS` 区块与内部「Flutter 输入源 / Input source 1」修复横幅（开启快捷键透传时静默保证系统抓键），清洗画质预设 / 清晰度缩放 / 120 fps / `CGEventTap` / `38px` / `Phase 1.5` 死文案，并将硬编码英文隐私屏提示迁入 `VibeL10n`。
  - 将 `VibeP2pDiagnosticsCard` 收口为生产态「连接状态」浮窗（仅展示连接方式徽章、网络波动提示、6 项核心指标与快捷操作，100% 保留脱敏故障报告全部工程字段；L3 60 秒防劣化跑分默认隐藏，仅在开发模式 / `-DVIBE_DEV_BENCHMARK=true` / 按住 `Option` 键点击 HUD 时展开）。
- **iOS 生产化 UI 收口（IOS-15）**：
  - 彻底移除首页与本机设置页的 TestFlight 更新提示、`itms-beta://` 跳转、死代码 `isVibeTestFlightUpdateAvailable` 以及 iOS 启动期上游 `checkUpdate()` 调用；「关于」区块精简为产品名称与当前版本号。
  - 移除 iPhone 首页顶栏、iPad 左侧栏与本机设置页的私服网关域名及「私有网关与传输」卡片；正常在线时不展示冗余状态，仅在连接中/离线时展示无域名的简洁状态提示。
  - 移除首页常驻本地网络权限黄色提示横幅，并将本机设置页对应大卡片收敛为紧凑的「系统权限 → 前往设置」入口。
  - 移除远控操作抽屉画质页中的原生 Metal / VideoToolbox / RGBA 故障逃生 / Bicubic / Bilinear / CAS 研发卡片，并替换为面向用户的 iOS 画质预设与 120 fps 提示文案。
  - 将远控诊断抽屉收口为生产态「连接状态」面板（保留连接方式、延迟、帧率、速率、丢包、流量、临时使用中继、重新直连与完整脱敏故障报告复制，隐藏界面上的 NAT / L0–L5 / Metal / FEC 工程遥测）。
  - 清洗全量 iOS PRD 自夸/防御性/架构解释文案及残留占位文案，并规范化 iOS 设备卡片 `macos / MacOS` 重复系统前缀展示。

### Fixed
- **控制端（iOS / macOS）去阻塞隐私模式弹窗与状态同步收口（PM1.2）**：
  - **Rust 客户端移除成功态阻塞模态框**（`src/client/io_loop.rs`）：在 `handle_back_msg_privacy_mode` 中移除 `PrvOnSucceeded`（`"Enter privacy mode"`）与 `PrvOffSucceeded`（`"Exit privacy mode"`）的阻塞式 `msgbox("custom-nocancel", ...)` 调用，改为纯状态同步 `update_privacy_mode`，同时保留 `PrvNotSupported`、`PrvOnFailedDenied`、`PrvOnFailed`、`PrvOnFailedPlugin`、`PrvOffByPeer`、`PrvOffFailed`、`PrvOffUnknown` 与 `PrvOnByOther` 的真实异常上报。
  - **Flutter 侧移除 3s 盲延迟弹窗并区分自动静默 vs 手动 Toast**（`flutter/lib/models/model.dart`、`vibe_strings_remote.dart`、`vibe_ios_remote_page.dart`、`vibe_control_center.dart`、`toolbar.dart`、`shortcut_model.dart`）：彻底移除 `showPrivacyFailedDialog` 与 `3000ms` 硬编码延迟；自动连入与无感重连原子交接同步完全静默更新 `PrivacyModeState` 盾牌与开关；全部 4 处手动开关入口（iOS Action Sheet、macOS Control Center、工具栏与快捷键）在切换前记录 5s 短时效意图，状态同步匹配后弹出 2s 自动消失的非阻塞 `VibeGlass` Toast（8 条中英双语文案收口至 `VibeL10n`），断连/重连/错误/销毁统一清理意图；真实失败/被拒/被控端 `⌃⌥⌘Esc` 退出经会话存活守卫即时弹非阻塞错误/提示 Toast，并对遗留 `Enter/Exit privacy mode` 文本静默忽略作为纵深防御。
- **被控端隐私模式原子所有权交接、服务端对称快速死链回收与 macOS 防锁死逃逸（PM1.1）**：
  - **统一锁序单临界区原子接管与隐私边界严守**（`src/privacy_mode.rs`、`src/privacy_mode/macos.rs`、`src/server/connection.rs`、`src/ipc.rs`）：新增 `PrivacyMode::transfer_owner`、`transfer_privacy_owner` 与统一 `PRIVACY_MODE -> AUTHED_CONNS` 单向锁序原语 `admit_or_transfer_remote_owner`（消除与 `close_other_remote_connections_for_privacy` / 主队列的 AB-BA 死锁，任何移交失败严格 fail-closed）；将隐私模式准入判定从 `LoginRequest` 鉴权前移至鉴权后并覆盖全部 `AuthConnType::Remote`（保留未鉴权 Click-approve / 无有效密码早退保护，并在 `update_options` 切回视频态时追加持有者校验防 `disable_video` 绕过）；同设备（`peer_id` 一致且非 `Click` 鉴权）视频远控重连时直接原子移交 `ACTIVE_CONN_ID`（不反复开关 Gamma / EventTap / `AudioMuteArbiter`），通过新增内部静默逐出信号 `ipc::Data::CloseSuperseded` 无写包终止旧僵尸连接且不退屏不误锁屏，并向新连接同步 `PrvOnSucceeded`。
  - **服务端对称快速死链探测与入口即时退屏**（`src/server/connection.rs`）：在 `test_delay_timer.tick()` 新增 `server_dead_link_timeout_reason`（KCP 对齐 `8s` `peer_silent_for` 门限、TCP/Relay 已认证非端口转发会话未应答 `TestDelay` 且入站静默 `12s` 快速断开，保留 `SEC30` 兜底）；在 `Connection::on_close()` 入口、`lock_screen()` 与 `virtual_display_manager::reset_all` 之前第一时间释放归属自身的隐私模式。
  - **macOS 原生 `⌃⌥⌘Esc` 本地应急逃逸与主队列统一加锁**（`src/platform/macos.mm`、`src/privacy_mode/macos.rs`）：在 `MyEventTapCallback` 吞掉本地物理 HID 事件前捕获 `⌃⌥⌘Esc` 触发 `ScheduleAsyncPrivacyModeShutdown(..., true)` 并向远端同步 `OffByPeer` / `PrvOffByPeer`；将 `MacSetPrivacyMode(true)` 与 `false` 统一收口为非主线程先释放锁再 `dispatch_sync(dispatch_get_main_queue(), ...)`，消除与 `RunBlackoutMonitor` 的潜在 AB-BA 死锁，同时保持 `MacRestorePrivacyModeSilent` 的无日志非阻塞 `try_to_lock` 语义。
- **共享键鼠连接成功瞬间与断开时误触发自动锁屏根治**（`src/server/connection.rs`、`src/client.rs`）：
  - **服务端收紧认证前与会话类型锁屏边界**：`Connection::start_with_kcp` 无条件初始化 `lock_after_session_end = false`，改为在 `send_logon_response_and_keep_alive` 完成鉴权且确认 `AuthConnType::Remote && !disable_video` 后再装载宿主机 `host_auto_lock_on_disconnect()` 策略，并在动态切换 `disable_video` 时同步清零/重载；`should_lock_on_close` 显式要求 `authorized && !disable_video`，新增 `count_other_video_remote_conns` 仅统计活跃视频远控会话，虚拟屏回收同步受 `authorized && is_remote() && !disable_video` 守卫，彻底杜绝多路径 P2P 竞速败者/未鉴权连接关闭或无视频 KVM 会话误锁宿主机与误触虚拟屏。
  - **客户端显式清零 KVM 隐私/锁屏语义并向下兼容旧对端**：`LoginConfigHandler::enable_kvm_headless_mode()` 在内存中清零 `privacy_mode` 与 `lock_after_session_end`（不污染磁盘 `peers/<id>.toml`），并在 `disable_video` 的 `OptionMessage` 中显式发送 `lock_after_session_end = BoolOption::No`，同步补齐服务端与客户端回归单测。
- **全保真硬件级 Mac 键盘与组合键修复（KBD-1）**：
  - **Rust 客户端原生 `KeyboardMode::Map` 派发与会话虚拟修饰键同步**（`src/ui_session_interface.rs`）：面向 macOS 对端且支持 `Map` 模式时，将 `Session::input_key` 统一映射至硬件虚拟键码（`kVK_*`，覆盖全量字母/数字/编程符号/方向导航/`F1–F12`/`CapsLock`/左右修饰键），`press == true` 按真实硬件时序发送 `修饰键 Down → 主键 Down/Up → 修饰键 Up（逆序）`，`press == false` 直发单条 `Map(kVK_*, down)`；新增无锁 `Session::held_virtual_modifiers`（`Arc<AtomicU8>`）并在 `Session::send_mouse` 中合并入 `MouseEvent.modifiers`（在 `close` / `reconnect` / `io_loop` 退出清零），消除 macOS `fix_modifiers` 在点击/拖拽前误释放虚拟修饰键的缺陷。
  - **iOS「电脑键盘」真实修饰键按放与防粘键闭环**（`vibe_ios_virtual_mac_keyboard.dart`、`vibe_ios_remote_page.dart`）：单发模式保持本地预锁（避免取消 `Shift` 误切远端中文输入法），点击画布时经 `runWithOneShotModifiers` 严格串行 `await` 修饰键按下 → 点击 → 抬起；组合键模式实时向远端发送修饰键 `down`/`up` 并经 `liveHeldModifiers` 过滤防提前释放，支持 `Ctrl+←/→` 连按切屏、`⌘+Tab` 常驻切应用与 `⌘/⇧/⌥/⌃+Click/Drag`；在 `dispose()` 与文件传输交接中先 `clearModifiersAndWait()` 完成释放再 `sessionClose`，并订阅 `vibeReconnectState` 在断连重连及关坞/切页/退后台全路径防粘键。
  - **macOS 被控端 `Enigo` & `input_service.rs` 根因修复**（`libs/enigo/src/macos/macos_impl.rs`、`src/server/input_service.rs`、`src/server/connection.rs`）：移除 `F11` 硬编码特判，`Enigo::post_key` 在 `KeyDown` 合并保留 `SecondaryFn`/`NumericPad`/`Help` 固有标志位并在 `KeyUp` 显式清理防粘连，补齐 `Enigo::add_flag` 全修饰键与 `key_sequence` 零标志位发送；macOS `has_hotkey_modifiers` 对 ASCII 键码放行 `Option` 快捷键；`Legacy press` 补齐修饰键按放并清零 `en.flags`，`KeyEvent::Seq` 不覆写 `LAST_KEY_LEGACY_MODE`。
- **iOS 远控底部面板磁吸紧贴与零黑缝防遮挡（IOS-16）**：
  - 升级 `computeVibeIosSoftKeyboardCanvasShift`（`vibe_ios_touch_controller.dart`）为两态统一紧贴模型：竖屏适应态（整屏可容纳于面板上方时）彻底移除将 `canvas.y` 钳死至 `0.0` 留下大片黑空的缺陷，改为按 `max(safeTop, min(baseCanvasY, visibleBottom - scaledContentHeight))` 与面板顶边零缝隙磁吸紧贴；横屏/放大溢出态保持光标 `40%–55%` 黄金带且强制底边不留黑缝；新增 `computeVibeIosBottomOcclusionRestoreY` 处理面板开启期间捏合缩放后的安全收口。
  - 在 `vibe_ios_remote_page.dart` 与 `vibe_ios_action_sheet.dart` 将统一键盘坞（`输入法` / `电脑键盘` / 快捷条）与竖屏「操作」Bottom Sheet（横屏及 iPad 右抽屉零垂直误推）纳入同一套 `RenderBox` 上缘实测 + `SizeChangedLayoutNotifier` 联动管线，消除动画丢帧与原生 `CAMetalLayer` 1 帧滞后；并以 `CanvasModel` 权威几何快照 `(viewStyle, displayScale, devicePixelRatio)` 精确驱动同屏切分辨率/异分辨率切屏重贴合，避免同分辨率切屏或手动捏合平移被误劫持。
- **macOS 原生托盘首帧英文闪现与跨边拖拽取消提示本地化（MAC-2）**：在 `MainFlutterWindow.swift` 中为 `VibeStatusBarController` 与 `VibeKvmDragProgressOverlayController` 增加基于 `Locale.preferredLanguages` 的中/英默认回退文案，消除中文系统启动瞬间托盘菜单英文回退闪现，并使跨边拖拽取消按钮 tooltip 与 VoiceOver 无障碍描述（`setAccessibilityLabel`）完整消费 Flutter 本地化文本。
- **macOS 存量升级原生 Metal 恢复与全链路路由/QoS 一致性（MAC-1）**：
  - 新增幂等 `normalizeLegacyVibeMacOsMetalOptions()` 并在 macOS 主窗与远控子窗启动时执行，将旧测试版遗留的非默认 Metal 开关/缩放/CAS 配置复位为 `Y` / `bicubic` / `0`（默认态或全新安装零写入）。
  - 在 `QualityMonitorModel`、`VibeNetworkHud`、`VibeP2pDiagnosticsCard` 与 `remote_page.dart` 全链路统一接入 `resolveIsDirectRoute()`，彻底修复 `TS/DERP` 与 `P2P/TS-Relay` 在 `direct = true` 下误判为直连、误亮 HUD 珊瑚红 QoS 告警以及从降级直连热切至 Tailscale 中继时残留告警横幅的缺陷。
- **iOS 存量升级原生 Metal 恢复**：在 iOS 启动入口（`runMobileApp`）新增幂等归一化 `normalizeLegacyVibeIosMetalOptions()`，自动恢复旧测试版关闭过原生 Metal 开关或自定义过缩放/CAS 参数的用户至默认零拷贝 Metal 管线。
- **iOS 链路直连/中继判定一致性**：新增单一判定源 `resolveIsDirectRoute()`，统一 `VibeIosDiagnosticsSheet` 与 `VibeIosActionSheet` 的直连/中继判定，修复 Tailscale DERP / PeerRelay 在 `direct = true` 下被误判为绿色直连的问题。

### Added
- 新增 PM1.2 控制端隐私模式无阻塞反馈回归测试：Rust `client::io_loop::privacy_mode_tests`（验证 `PrvOnSucceeded`/`PrvOffSucceeded` 零 `msgbox` 及全量错误态上报）与 Flutter `flutter/test/vibe_privacy_mode_feedback_test.dart`（覆盖自动静默同步、手动 2s 中英双语 Toast、5s TTL 过期与状态不匹配防护、断连重连清意图、遗留 Enter/Exit 忽略及会话存活守卫；Rust `--lib` 768/768 与 Flutter 全量 `+823 ~2` 含双静态守卫全绿）。
- 新增隐私模式生命周期与无阻塞体验规格书 `docs/viberemote/privacy-mode-resilience-spec.md`（同步索引至 `AGENTS.md`、`docs/viberemote/PRD.md` 与 `docs/outline.json` / `docs/outline-archive.json`），并补齐 `privacy_mode` 单临界区原子移交/fail-closed/多线程零死锁压测、`privacy_mode::macos` 与 `server::connection` 回归单测（`base` 25/25、`--lib` 767/767、`--bin service` 与 `--features flutter --lib` 全绿）。
- 在 `docs/viberemote/ios/remote-ux-v2-spec.md` 新增 §3.6「触控手势物理手感与视口缩放协议（`IOS-17`）」，并在 `vibe_ios_input_prompt_test.dart`、`vibe_ios_metal_canvas_test.dart`、`vibe_ios_remote_v2_shell_test.dart` 补齐缩放阻尼过冲、松手震动吸附与 §3.5 底部面板协同、双模式 380ms 长按左键拖拽防卡键、UU 双指状态机与 260ms 锁定全向畅滚、60Hz/120Hz 同帧多指合并、取消/中断禁起动量及 `inverted` 元数据与双语手势速查回归测试（Flutter 全量 `+816 ~2` 与双静态守卫全绿）。
- 新增全保真硬件级 Mac 键盘规格书 `docs/viberemote/keyboard-fidelity-spec.md`（关联至 `docs/viberemote/ios/remote-ux-v2-spec.md`），并补齐 Rust 与 Flutter 回归单测（`base` 25/25、`enigo --lib` 5/5、`--lib` 762/762、Flutter 全量 `+803 ~2` 含双静态守卫全绿）。
- 在 `docs/viberemote/ios/remote-ux-v2-spec.md` 新增 §3.5「底部面板磁吸紧贴与零黑缝防遮挡协议」，并在 `vibe_ios_input_prompt_test.dart`、`vibe_ios_keyboard_v2_test.dart`、`vibe_ios_action_sheet_v2_test.dart` 补齐竖屏磁吸紧贴、溢出态缩矮无黑缝、缩放恢复、`panelKey` 实测与几何变更重贴合判定单测（801 项 Flutter 全量单测全绿）。
- 新增 macOS 全量生产化防回流静态守卫与默认组件不变量单测 `flutter/test/vibe_macos_production_guard_test.dart`（覆盖 17 个 macOS 生产 UI 文件、5 张 `vibe_strings_*.dart` 文案表、`Info.plist`、`MainMenu.xib`、`MainFlutterWindow.swift` 及 `privileges_scripts/*.scpt`），并将 `vibe_port_forward_popover.dart` 纳入 `vibe_legacy_ui_guard_test.dart` 的零 `BackdropFilter` / 零 `VibeGlassCard` 双重守卫（795 项 Flutter 单测与 756 项 Rust 核心单测全绿）。
- 新增 `docs/viberemote/design/macos-production-polish-spec.md` 规格书及 `MAC-1` 回归单测，覆盖 `normalizeLegacyVibeMacOsMetalOptions` 幂等复位、`VibeDeviceItem.metadataLine` 跨端清洗、`QualityMonitorModel` / `VibeNetworkHud` / `VibeP2pDiagnosticsCard` 的 `TS/DERP` & `P2P/TS-Relay` 判定与默认隐藏 L3 跑分及脱敏报告零明文 IPv4（785 项 Flutter 测试与双静态守卫全绿）。
- 新增 iOS 生产界面防回流静态守卫与回归单测，覆盖 TestFlight / `itms-beta://` / 私服域名 / 研发术语零泄露、`TS/DERP` 路由判定及遗留 Metal 配置启动复位（782 项 Flutter 测试全绿）。
