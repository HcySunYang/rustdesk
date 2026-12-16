/// Input Share (cross-Mac software KVM, Phase 1L) strings.
///
/// Both [VibeKvmStringsZhCn] and [VibeKvmStringsEn] must implement every
/// member so missing translations fail at compile time.
abstract interface class VibeKvmStrings {
  // --- Device Card & Workbench Entry ---
  String get kvmActionShareInput;
  String get kvmActionConfigureTooltip;
  String get kvmActionConnecting;
  String get kvmActionCancelConnect;
  String get kvmActionSharingSwitchFocus;
  String kvmActionSharingSwitchFocusWithHotkey(String hotkey);
  String get kvmActionThunderboltSharing;
  String get kvmActionLayout;
  String get kvmActionPause;
  String get kvmActionResume;
  String get kvmActionDisconnect;
  String get kvmActionRetry;
  String get kvmActionDismiss;

  String get kvmStatusActiveLabel;
  String get kvmStatusPausedLabel;
  String get kvmStatusConnectingLabel;
  String get kvmStatusThunderboltDirect;
  String get kvmStatusZeroVideo;
  String kvmFocusBadge(String deviceName);
  String get kvmLocalDeviceName;
  String kvmRouteThunderbolt(int rttMs);
  String kvmRouteLan(int rttMs);
  String kvmRouteP2p(int rttMs);
  String kvmRouteRelay(int rttMs);
  String get kvmRouteThunderboltNoRtt;
  String get kvmRouteLanNoRtt;
  String get kvmRouteP2pNoRtt;
  String get kvmRouteRelayNoRtt;

  // --- Permission Guide Dialog (Zero Screen Recording) ---
  String get kvmPermDialogTitle;
  String get kvmPermDialogSubtitle;
  String get kvmPermAccessibilityTitle;
  String get kvmPermAccessibilityDesc;
  String get kvmPermInputMonitoringTitle;
  String get kvmPermInputMonitoringDesc;
  String get kvmPermLocalNetworkTitle;
  String get kvmPermLocalNetworkDesc;
  String get kvmPermGrantedBadge;
  String get kvmPermOpenSettings;
  String get kvmPermZeroScreenRecordingNote;
  String get kvmPermRecheckAndContinue;

  // --- Password Prompt ---
  String kvmPasswordDialogTitle(String peerName);
  String get kvmPasswordDialogSubtitle;
  String get kvmPasswordHint;
  String get kvmPasswordRemember;
  String get kvmPasswordSubmit;

  // --- Setup & Topology Dialog (K02) ---
  String kvmSetupDialogTitle(String peerName);
  String kvmSetupDetectedDisplaysBadge(int localCount, int remoteCount);
  String kvmSetupDetectedLocalOnlyBadge(int localCount);
  String kvmSetupLocalGroupTitle(int count);
  String kvmSetupRemoteGroupTitle(String peerName, int count);
  String kvmSetupRemoteGroupPlaceholderTitle(String peerName);
  String kvmSetupDisplayLabel(int index, bool isPrimary);
  String get kvmSetupDisplayPrimaryTag;
  String get kvmSetupDisplaySelectedExitTag;
  String get kvmSetupDisplayEntryReturnTag;
  String get kvmSetupDisplayPlaceholderSubtitle;
  String get kvmSetupInternalSeamNote;
  String kvmSetupCornerDeadzoneNote(int px);
  String get kvmSetupSharedEdgePill;
  String get kvmSetupCanvasHint;
  String get kvmSetupRedetectDisplays;

  String get kvmSetupQuickEdgeLabel;
  String get kvmEdgeLeft;
  String get kvmEdgeRight;
  String get kvmEdgeTop;
  String get kvmEdgeBottom;
  String get kvmEdgeBlockedTooltip;

  String get kvmPrefEdgeSwitchTitle;
  String get kvmPrefEdgeSwitchDesc;
  String kvmPrefCornerDeadzoneTitle(int px);
  String get kvmPrefCornerDeadzoneDesc;
  String get kvmPrefDragDropTitle;
  String get kvmPrefDragDropDesc;
  String get kvmPrefPreferThunderboltTitle;
  String get kvmPrefPreferThunderboltDesc;

  String get kvmHotkeySectionTitle;
  String get kvmHotkeyToggleLabel;
  String get kvmHotkeyToggleHint;
  String get kvmHotkeyNotSet;
  String get kvmHotkeyRecordingPrompt;
  String get kvmHotkeyClearTooltip;
  String get kvmHotkeyForbiddenEscapeError;
  String get kvmHotkeyNeedModifierError;
  String get kvmHotkeyHardEscapeTitle;
  String get kvmHotkeyHardEscapeDesc;

  String get kvmAdvancedSectionTitle;
  String get kvmAdvancedScrollInvert;
  String get kvmAdvancedScrollSpeed;
  String get kvmAdvancedEdgePushPx;
  String get kvmAdvancedDwellMs;
  String get kvmAdvancedCornerDeadzonePx;
  String get kvmAdvancedResetDefaults;

  String get kvmSetupHotApplyHint;
  String get kvmSetupSaveOnly;
  String get kvmSetupSaveAndStart;
  String get kvmSetupApplyLive;

  // --- Menu Bar Status Item (K01) ---
  String kvmTrayHeaderSharing(String peerName);
  String kvmTrayHeaderPaused(String peerName);
  String kvmTrayHeaderConnecting(String peerName);
  String kvmTraySwitchFocusTo(String targetName);
  String get kvmTrayPause;
  String get kvmTrayResume;
  String get kvmTrayOpenSetup;
  String get kvmTrayDisconnect;
  String kvmTrayRelayHighLatency(int rttMs);

  // --- Native Edge Glow & 1.2s Focus Switch Capsule (K03) ---
  String kvmCapsuleSwitchedRemote(String peerName, String routeText);
  String get kvmCapsuleReturnedLocal;
  String get kvmCapsuleHardEscape;
  String kvmCapsuleRelayWarn(int rttMs);
  String get kvmCapsuleDisconnected;
  String get kvmCapsuleHeartbeatTimeout;

  // --- Error & Toast Feedback ---
  String get kvmErrorAccessibilityRequired;
  String get kvmErrorEventTapFailed;
  String get kvmErrorDisconnected;
  String get kvmErrorHeartbeatTimeout;
  String get kvmErrorTapDisabled;
  String get kvmErrorPeerUnsupported;
  String get kvmErrorSessionFailed;
  String get kvmToastLayoutSaved;
  String get kvmToastLayoutApplied;

  // --- Cross-Edge Native File Drag & Drop (K4 / K6) ---
  String get kvmDragPhasePreparing;
  String get kvmDragPhaseTransferring;
  String get kvmDragPhaseDragging;
  String get kvmDragPhaseCompleted;
  String get kvmDragErrorTooManyFiles;
  String get kvmDragErrorSizeExceeded;
  String get kvmDragErrorFolderTooLarge;
  String get kvmDragErrorSymlinkRejected;
  String get kvmDragErrorPermissionDenied;
  String get kvmDragErrorCancelled;
  String get kvmDragErrorFailed;
  String get kvmDragCancelAction;
  String get kvmDragRouteTagThunderbolt;
  String get kvmDragRouteTagLan;
  String get kvmDragRouteTagP2p;
  String get kvmDragRouteTagRelay;
  String kvmDragMultiFileTitle(String primaryName, int count);
  String get kvmDragStatusCompleted;
  String get kvmDragProgressCancelTooltip;
}

mixin VibeKvmStringsZhCn implements VibeKvmStrings {
  @override
  String get kvmActionShareInput => '共享键鼠';
  @override
  String get kvmActionConfigureTooltip => '配置双机多屏摆位与偏好';
  @override
  String get kvmActionConnecting => '连接中…';
  @override
  String get kvmActionCancelConnect => '取消';
  @override
  String get kvmActionSharingSwitchFocus => '共享中 · 切焦点';
  @override
  String kvmActionSharingSwitchFocusWithHotkey(String hotkey) =>
      '共享中 · 切焦点 ($hotkey)';
  @override
  String get kvmActionThunderboltSharing => '雷雳共享中';
  @override
  String get kvmActionLayout => '摆位';
  @override
  String get kvmActionPause => '暂停';
  @override
  String get kvmActionResume => '恢复';
  @override
  String get kvmActionDisconnect => '断开';
  @override
  String get kvmActionRetry => '重试';
  @override
  String get kvmActionDismiss => '关闭';

  @override
  String get kvmStatusActiveLabel => '键鼠共享活跃';
  @override
  String get kvmStatusPausedLabel => '键鼠共享已暂停';
  @override
  String get kvmStatusConnectingLabel => '正在建立无视频轻量会话…';
  @override
  String get kvmStatusThunderboltDirect => '雷雳网桥直连';
  @override
  String get kvmStatusZeroVideo => '0 视频采集';
  @override
  String kvmFocusBadge(String deviceName) => '焦点：$deviceName';
  @override
  String get kvmLocalDeviceName => '本机';
  @override
  String kvmRouteThunderbolt(int rttMs) => '⚡ 雷雳 $rttMs ms';
  @override
  String kvmRouteLan(int rttMs) => 'LAN $rttMs ms';
  @override
  String kvmRouteP2p(int rttMs) => 'P2P $rttMs ms';
  @override
  String kvmRouteRelay(int rttMs) => '中继 $rttMs ms';
  @override
  String get kvmRouteThunderboltNoRtt => '⚡ 雷雳直连';
  @override
  String get kvmRouteLanNoRtt => 'LAN 直连';
  @override
  String get kvmRouteP2pNoRtt => 'P2P 直连';
  @override
  String get kvmRouteRelayNoRtt => '中继链路';

  @override
  String get kvmPermDialogTitle => '键鼠共享系统权限检查';
  @override
  String get kvmPermDialogSubtitle => '请先完成以下 macOS 权限授权，以启用无延迟跨屏键鼠切换：';
  @override
  String get kvmPermAccessibilityTitle => '辅助功能 (Accessibility)';
  @override
  String get kvmPermAccessibilityDesc => '主控与被控端必需，用于跨屏移动光标与注入键鼠事件';
  @override
  String get kvmPermInputMonitoringTitle => '输入监控 (Input Monitoring)';
  @override
  String get kvmPermInputMonitoringDesc => '仅主控端必需，用于捕获全局边缘滑动与快捷键切换';
  @override
  String get kvmPermLocalNetworkTitle => '本地网络 (Local Network)';
  @override
  String get kvmPermLocalNetworkDesc => 'macOS 15+ 内网直连必需，请在首次弹窗或系统设置中允许';
  @override
  String get kvmPermGrantedBadge => '已授权';
  @override
  String get kvmPermOpenSettings => '前往授权 →';
  @override
  String get kvmPermZeroScreenRecordingNote =>
      '零视频轻量会话：无需「录屏与系统录音」权限，绝不弹紫色录屏标';
  @override
  String get kvmPermRecheckAndContinue => '重新检测并继续';

  @override
  String kvmPasswordDialogTitle(String peerName) => '输入「$peerName」访问密码';
  @override
  String get kvmPasswordDialogSubtitle => '该设备需要验证访问密码后才能建立键鼠共享会话。';
  @override
  String get kvmPasswordHint => '输入设备密码';
  @override
  String get kvmPasswordRemember => '记住此设备密码';
  @override
  String get kvmPasswordSubmit => '验证并连接';

  @override
  String kvmSetupDialogTitle(String peerName) => '键鼠共享配置 · $peerName';
  @override
  String kvmSetupDetectedDisplaysBadge(int localCount, int remoteCount) =>
      '已自动探测 $localCount + $remoteCount 块显示器';
  @override
  String kvmSetupDetectedLocalOnlyBadge(int localCount) =>
      '已自动探测本机 $localCount 块显示器';
  @override
  String kvmSetupLocalGroupTitle(int count) => '本机（自动探测 $count 屏）';
  @override
  String kvmSetupRemoteGroupTitle(String peerName, int count) =>
      '对端 · $peerName（自动探测 $count 屏）';
  @override
  String kvmSetupRemoteGroupPlaceholderTitle(String peerName) =>
      '对端 · $peerName（建连后自动同步多屏）';
  @override
  String kvmSetupDisplayLabel(int index, bool isPrimary) =>
      isPrimary ? '屏幕 $index (主屏)' : '屏幕 $index (副屏)';
  @override
  String get kvmSetupDisplayPrimaryTag => '本机主屏';
  @override
  String get kvmSetupDisplaySelectedExitTag => '已选切出屏';
  @override
  String get kvmSetupDisplayEntryReturnTag => '切入/返回边';
  @override
  String get kvmSetupDisplayPlaceholderSubtitle => '连接后自动同步真实分辨率与多屏排列';
  @override
  String get kvmSetupInternalSeamNote => '内缝不误切';
  @override
  String kvmSetupCornerDeadzoneNote(int px) => '两端 ${px}px 四角死区';
  @override
  String get kvmSetupSharedEdgePill => '共享边 · 拖动可贴靠四边';
  @override
  String get kvmSetupCanvasHint =>
      '拖动对端设备块贴靠本机任意屏幕的上 / 下 / 左 / 右开放外边；仅最外侧开放边触发切换。';
  @override
  String get kvmSetupRedetectDisplays => '重新探测显示器';

  @override
  String get kvmSetupQuickEdgeLabel => '快捷指定切出边缘';
  @override
  String get kvmEdgeLeft => '← 左边缘';
  @override
  String get kvmEdgeRight => '右边缘 →';
  @override
  String get kvmEdgeTop => '↑ 上边缘';
  @override
  String get kvmEdgeBottom => '↓ 下边缘';
  @override
  String get kvmEdgeBlockedTooltip => '该边与本机其他屏幕紧邻（内部接缝），不可作为共享外边';

  @override
  String get kvmPrefEdgeSwitchTitle => '屏幕边缘滑动自动切换';
  @override
  String get kvmPrefEdgeSwitchDesc => '关闭后仅保留快捷键切换，演示或专心写代码零误触';
  @override
  String kvmPrefCornerDeadzoneTitle(int px) => '避开屏幕四角防误触死区 ($px px)';
  @override
  String get kvmPrefCornerDeadzoneDesc => '保护系统触发角、右上角通知中心与窗口关闭按钮';
  @override
  String get kvmPrefDragDropTitle => '跨边缘原生拖拽文件进对端 App';
  @override
  String get kvmPrefDragDropDesc => 'Finder 文件拖过边缘直投 Cursor / Chrome AI Chatbox';
  @override
  String get kvmPrefPreferThunderboltTitle => '优先 USB-C / 雷雳线直连 (bridge0)';
  @override
  String get kvmPrefPreferThunderboltDesc => '插线自动命中低延迟直连，不插自动走企业 Wi-Fi';

  @override
  String get kvmHotkeySectionTitle => '快捷键与本地防锁死逃逸';
  @override
  String get kvmHotkeyToggleLabel => '快速切换焦点热键';
  @override
  String get kvmHotkeyToggleHint => '点击键帽可重新录入（禁止覆盖硬逃逸键）';
  @override
  String get kvmHotkeyNotSet => '点击录入热键';
  @override
  String get kvmHotkeyRecordingPrompt => '请按下组合键… (Esc 取消)';
  @override
  String get kvmHotkeyClearTooltip => '清除切换热键';
  @override
  String get kvmHotkeyForbiddenEscapeError =>
      '⌃⌥⌘Esc 与单独 Esc 为本地防锁死硬逃逸键，禁止覆写';
  @override
  String get kvmHotkeyNeedModifierError => '请至少包含一个修饰键（Ctrl / Opt / Cmd / Shift）';
  @override
  String get kvmHotkeyHardEscapeTitle => '本地硬逃逸热键（永久独占）';
  @override
  String get kvmHotkeyHardEscapeDesc =>
      '亦支持 600ms 内连按 3 次 Esc 或断连 1.5s 自动交还本机光标，绝不锁死。';

  @override
  String get kvmAdvancedSectionTitle => '高级手感微调（滚动与边缘阻尼）';
  @override
  String get kvmAdvancedScrollInvert => '反转滚轮方向';
  @override
  String get kvmAdvancedScrollSpeed => '滚动速度';
  @override
  String get kvmAdvancedEdgePushPx => '边缘外推阈值';
  @override
  String get kvmAdvancedDwellMs => '边缘触发停留';
  @override
  String get kvmAdvancedCornerDeadzonePx => '四角死区';
  @override
  String get kvmAdvancedResetDefaults => '恢复默认手感';

  @override
  String get kvmSetupHotApplyHint => '所有摆位与偏好修改均支持运行期即时热生效，无需断线重连。';
  @override
  String get kvmSetupSaveOnly => '仅保存配置';
  @override
  String get kvmSetupSaveAndStart => '保存并开始共享';
  @override
  String get kvmSetupApplyLive => '应用并热生效';

  @override
  String kvmTrayHeaderSharing(String peerName) => '键鼠共享中 · $peerName';
  @override
  String kvmTrayHeaderPaused(String peerName) => '键鼠共享已暂停 · $peerName';
  @override
  String kvmTrayHeaderConnecting(String peerName) => '正在连接键鼠共享 · $peerName';
  @override
  String kvmTraySwitchFocusTo(String targetName) => '切换焦点至 $targetName';
  @override
  String get kvmTrayPause => '暂停键鼠共享';
  @override
  String get kvmTrayResume => '恢复键鼠共享';
  @override
  String get kvmTrayOpenSetup => '调整双机多屏摆位与偏好…';
  @override
  String get kvmTrayDisconnect => '断开键鼠共享';
  @override
  String kvmTrayRelayHighLatency(int rttMs) => '中继 $rttMs ms（延迟偏高）';

  @override
  String kvmCapsuleSwitchedRemote(String peerName, String routeText) =>
      routeText.isEmpty ? '→ $peerName' : '→ $peerName  ·  $routeText';
  @override
  String get kvmCapsuleReturnedLocal => '← 已返回本机';
  @override
  String get kvmCapsuleHardEscape => '已强制交还本机控制权 (⌃⌥⌘Esc)';
  @override
  String kvmCapsuleRelayWarn(int rttMs) =>
      '中继 $rttMs ms · 建议同 Wi-Fi 或插雷雳线';
  @override
  String get kvmCapsuleDisconnected => '连接已中断，控制权已交还本机';
  @override
  String get kvmCapsuleHeartbeatTimeout => '对端心跳超时，已自动交还本机控制权';

  @override
  String get kvmErrorAccessibilityRequired => '缺少 macOS「辅助功能」权限，请授权后重试';
  @override
  String get kvmErrorEventTapFailed =>
      '无法启动 macOS 全局事件监听，请确认「辅助功能」与「输入监控」均已授权';
  @override
  String get kvmErrorDisconnected => '键鼠共享连接已断开，控制权已交还本机';
  @override
  String get kvmErrorHeartbeatTimeout => '对端响应超时（>1.5s），已安全切回本机光标';
  @override
  String get kvmErrorTapDisabled => '系统临时暂停了事件监听，已自动交还本机控制权';
  @override
  String get kvmErrorPeerUnsupported => '对端版本过低，请将两台设备均更新至最新版本';
  @override
  String get kvmErrorSessionFailed => '键鼠共享建连失败，请确认对端在线且版本兼容';
  @override
  String get kvmToastLayoutSaved => '键鼠共享摆位配置已保存';
  @override
  String get kvmToastLayoutApplied => '摆位与偏好已即时热生效';

  @override
  String get kvmDragPhasePreparing => '正在准备拖拽文件…';
  @override
  String get kvmDragPhaseTransferring => '正在跨机传输文件…';
  @override
  String get kvmDragPhaseDragging => '已就绪，移至目标应用松手投递';
  @override
  String get kvmDragPhaseCompleted => '文件拖拽投递完成';
  @override
  String get kvmDragErrorTooManyFiles =>
      '单次拖拽文件数量超出上限（最多 64 项），请改用双向文件传输';
  @override
  String get kvmDragErrorSizeExceeded => '文件超过单次拖拽大小限制，请使用双向文件传输';
  @override
  String get kvmDragErrorFolderTooLarge =>
      '文件夹体积或文件数超出跨边拖拽上限，请使用双向文件传输';
  @override
  String get kvmDragErrorSymlinkRejected => '出于安全限制，跨边拖拽不支持符号链接或非法路径';
  @override
  String get kvmDragErrorPermissionDenied =>
      '无法读取源文件或写入临时目录，请检查磁盘访问权限';
  @override
  String get kvmDragErrorCancelled => '已取消跨边缘文件拖拽';
  @override
  String get kvmDragErrorFailed => '跨边缘文件拖拽失败，请重试或改用双向文件传输';
  @override
  String get kvmDragCancelAction => '取消拖拽';
  @override
  String get kvmDragRouteTagThunderbolt => '⚡ 雷雳';
  @override
  String get kvmDragRouteTagLan => 'LAN';
  @override
  String get kvmDragRouteTagP2p => 'P2P';
  @override
  String get kvmDragRouteTagRelay => '中继';
  @override
  String kvmDragMultiFileTitle(String primaryName, int count) =>
      '$primaryName 等 $count 项';
  @override
  String get kvmDragStatusCompleted => '传输完成';
  @override
  String get kvmDragProgressCancelTooltip => '取消传输';
}

mixin VibeKvmStringsEn implements VibeKvmStrings {
  @override
  String get kvmActionShareInput => 'Share Input';
  @override
  String get kvmActionConfigureTooltip => 'Configure multi-display layout & preferences';
  @override
  String get kvmActionConnecting => 'Connecting…';
  @override
  String get kvmActionCancelConnect => 'Cancel';
  @override
  String get kvmActionSharingSwitchFocus => 'Sharing · Switch Focus';
  @override
  String kvmActionSharingSwitchFocusWithHotkey(String hotkey) =>
      'Sharing · Switch ($hotkey)';
  @override
  String get kvmActionThunderboltSharing => 'Thunderbolt Active';
  @override
  String get kvmActionLayout => 'Layout';
  @override
  String get kvmActionPause => 'Pause';
  @override
  String get kvmActionResume => 'Resume';
  @override
  String get kvmActionDisconnect => 'Disconnect';
  @override
  String get kvmActionRetry => 'Retry';
  @override
  String get kvmActionDismiss => 'Dismiss';

  @override
  String get kvmStatusActiveLabel => 'Input Share Active';
  @override
  String get kvmStatusPausedLabel => 'Input Share Paused';
  @override
  String get kvmStatusConnectingLabel => 'Starting zero-video lightweight session…';
  @override
  String get kvmStatusThunderboltDirect => 'Thunderbolt Direct';
  @override
  String get kvmStatusZeroVideo => '0 Video Capture';
  @override
  String kvmFocusBadge(String deviceName) => 'Focus: $deviceName';
  @override
  String get kvmLocalDeviceName => 'This Mac';
  @override
  String kvmRouteThunderbolt(int rttMs) => '⚡ TB $rttMs ms';
  @override
  String kvmRouteLan(int rttMs) => 'LAN $rttMs ms';
  @override
  String kvmRouteP2p(int rttMs) => 'P2P $rttMs ms';
  @override
  String kvmRouteRelay(int rttMs) => 'Relay $rttMs ms';
  @override
  String get kvmRouteThunderboltNoRtt => '⚡ Thunderbolt';
  @override
  String get kvmRouteLanNoRtt => 'LAN Direct';
  @override
  String get kvmRouteP2pNoRtt => 'P2P Direct';
  @override
  String get kvmRouteRelayNoRtt => 'Relay';

  @override
  String get kvmPermDialogTitle => 'Input Share Permissions Check';
  @override
  String get kvmPermDialogSubtitle =>
      'Grant the following macOS permissions to enable seamless cross-Mac input switching:';
  @override
  String get kvmPermAccessibilityTitle => 'Accessibility';
  @override
  String get kvmPermAccessibilityDesc =>
      'Required on both Macs to move the cursor and inject keyboard/mouse events';
  @override
  String get kvmPermInputMonitoringTitle => 'Input Monitoring';
  @override
  String get kvmPermInputMonitoringDesc =>
      'Required on the controller Mac to capture global edge crossing and hotkeys';
  @override
  String get kvmPermLocalNetworkTitle => 'Local Network';
  @override
  String get kvmPermLocalNetworkDesc =>
      'Required on macOS 15+ for direct LAN / Thunderbolt peer connections';
  @override
  String get kvmPermGrantedBadge => 'Granted';
  @override
  String get kvmPermOpenSettings => 'Authorize →';
  @override
  String get kvmPermZeroScreenRecordingNote =>
      'Zero-video session: Screen Recording permission is NOT required and no purple indicator appears.';
  @override
  String get kvmPermRecheckAndContinue => 'Re-check & Continue';

  @override
  String kvmPasswordDialogTitle(String peerName) => 'Password for "$peerName"';
  @override
  String get kvmPasswordDialogSubtitle =>
      'Enter the access password for this Mac to establish Input Share.';
  @override
  String get kvmPasswordHint => 'Enter device password';
  @override
  String get kvmPasswordRemember => 'Remember password for this device';
  @override
  String get kvmPasswordSubmit => 'Verify & Connect';

  @override
  String kvmSetupDialogTitle(String peerName) => 'Input Share Setup · $peerName';
  @override
  String kvmSetupDetectedDisplaysBadge(int localCount, int remoteCount) =>
      'Detected $localCount + $remoteCount displays';
  @override
  String kvmSetupDetectedLocalOnlyBadge(int localCount) =>
      'Detected $localCount local display(s)';
  @override
  String kvmSetupLocalGroupTitle(int count) => 'This Mac ($count detected)';
  @override
  String kvmSetupRemoteGroupTitle(String peerName, int count) =>
      'Remote · $peerName ($count detected)';
  @override
  String kvmSetupRemoteGroupPlaceholderTitle(String peerName) =>
      'Remote · $peerName (syncs on connect)';
  @override
  String kvmSetupDisplayLabel(int index, bool isPrimary) =>
      isPrimary ? 'Display $index (Main)' : 'Display $index';
  @override
  String get kvmSetupDisplayPrimaryTag => 'Main Display';
  @override
  String get kvmSetupDisplaySelectedExitTag => 'Exit Display';
  @override
  String get kvmSetupDisplayEntryReturnTag => 'Entry / Return';
  @override
  String get kvmSetupDisplayPlaceholderSubtitle =>
      'Real multi-display geometry syncs automatically upon connection';
  @override
  String get kvmSetupInternalSeamNote => 'Internal seam ignored';
  @override
  String kvmSetupCornerDeadzoneNote(int px) => '${px}px corner deadzone';
  @override
  String get kvmSetupSharedEdgePill => 'Shared Edge · Drag to snap';
  @override
  String get kvmSetupCanvasHint =>
      'Drag the remote Mac block onto any open outer edge (top/bottom/left/right) of a local display.';
  @override
  String get kvmSetupRedetectDisplays => 'Re-detect Displays';

  @override
  String get kvmSetupQuickEdgeLabel => 'Quick Exit Edge';
  @override
  String get kvmEdgeLeft => '← Left';
  @override
  String get kvmEdgeRight => 'Right →';
  @override
  String get kvmEdgeTop => '↑ Top';
  @override
  String get kvmEdgeBottom => '↓ Bottom';
  @override
  String get kvmEdgeBlockedTooltip =>
      'This edge borders another local display (internal seam) and cannot be shared';

  @override
  String get kvmPrefEdgeSwitchTitle => 'Auto-switch at screen edge';
  @override
  String get kvmPrefEdgeSwitchDesc =>
      'Turn off to switch via hotkey only — zero accidental triggers while coding';
  @override
  String kvmPrefCornerDeadzoneTitle(int px) =>
      'Avoid screen corners ($px px deadzone)';
  @override
  String get kvmPrefCornerDeadzoneDesc =>
      'Protects macOS Hot Corners, Notification Center, and window close buttons';
  @override
  String get kvmPrefDragDropTitle => 'Cross-edge native file drag & drop';
  @override
  String get kvmPrefDragDropDesc =>
      'Drag Finder files across the edge straight into Cursor / Chrome AI Chatbox';
  @override
  String get kvmPrefPreferThunderboltTitle =>
      'Prefer USB-C / Thunderbolt bridge (bridge0)';
  @override
  String get kvmPrefPreferThunderboltDesc =>
      'Auto-selects direct cable link when plugged in; falls back to Wi-Fi seamlessly';

  @override
  String get kvmHotkeySectionTitle => 'Shortcuts & Anti-Lockout Escape';
  @override
  String get kvmHotkeyToggleLabel => 'Quick focus switch hotkey';
  @override
  String get kvmHotkeyToggleHint =>
      'Click keycaps to record (cannot override hard escape)';
  @override
  String get kvmHotkeyNotSet => 'Click to record';
  @override
  String get kvmHotkeyRecordingPrompt => 'Press shortcut… (Esc cancels)';
  @override
  String get kvmHotkeyClearTooltip => 'Clear toggle hotkey';
  @override
  String get kvmHotkeyForbiddenEscapeError =>
      'Ctrl+Opt+Cmd+Esc and bare Esc are permanently reserved for hard local escape';
  @override
  String get kvmHotkeyNeedModifierError =>
      'Include at least one modifier (Ctrl / Opt / Cmd / Shift)';
  @override
  String get kvmHotkeyHardEscapeTitle => 'Hard Local Escape (Reserved)';
  @override
  String get kvmHotkeyHardEscapeDesc =>
      'Also supports triple-Esc within 600ms or 1.5s disconnect auto-return. Never locks out.';

  @override
  String get kvmAdvancedSectionTitle => 'Advanced Tuning (Scroll & Edge Feel)';
  @override
  String get kvmAdvancedScrollInvert => 'Invert scroll direction';
  @override
  String get kvmAdvancedScrollSpeed => 'Scroll speed';
  @override
  String get kvmAdvancedEdgePushPx => 'Edge Push Threshold';
  @override
  String get kvmAdvancedDwellMs => 'Edge dwell';
  @override
  String get kvmAdvancedCornerDeadzonePx => 'Corner deadzone';
  @override
  String get kvmAdvancedResetDefaults => 'Reset Defaults';

  @override
  String get kvmSetupHotApplyHint =>
      'All layout and preference edits apply live without disconnecting.';
  @override
  String get kvmSetupSaveOnly => 'Save Only';
  @override
  String get kvmSetupSaveAndStart => 'Save & Start Sharing';
  @override
  String get kvmSetupApplyLive => 'Apply Live';

  @override
  String kvmTrayHeaderSharing(String peerName) => 'Input Share · $peerName';
  @override
  String kvmTrayHeaderPaused(String peerName) => 'Input Share Paused · $peerName';
  @override
  String kvmTrayHeaderConnecting(String peerName) => 'Connecting Input Share · $peerName';
  @override
  String kvmTraySwitchFocusTo(String targetName) => 'Switch Focus to $targetName';
  @override
  String get kvmTrayPause => 'Pause Input Share';
  @override
  String get kvmTrayResume => 'Resume Input Share';
  @override
  String get kvmTrayOpenSetup => 'Display Layout & Preferences…';
  @override
  String get kvmTrayDisconnect => 'Disconnect Input Share';
  @override
  String kvmTrayRelayHighLatency(int rttMs) => 'Relay $rttMs ms (High Latency)';

  @override
  String kvmCapsuleSwitchedRemote(String peerName, String routeText) =>
      routeText.isEmpty ? '→ $peerName' : '→ $peerName  ·  $routeText';
  @override
  String get kvmCapsuleReturnedLocal => '← Returned to This Mac';
  @override
  String get kvmCapsuleHardEscape => 'Forced Return to This Mac (⌃⌥⌘Esc)';
  @override
  String kvmCapsuleRelayWarn(int rttMs) =>
      'Relay $rttMs ms · Use same Wi-Fi or Thunderbolt cable';
  @override
  String get kvmCapsuleDisconnected => 'Disconnected · Control returned to This Mac';
  @override
  String get kvmCapsuleHeartbeatTimeout =>
      'Peer heartbeat timed out · Control returned to This Mac';

  @override
  String get kvmErrorAccessibilityRequired =>
      'macOS Accessibility permission is required. Please authorize and retry.';
  @override
  String get kvmErrorEventTapFailed =>
      'Could not start macOS event tap. Verify Accessibility and Input Monitoring permissions.';
  @override
  String get kvmErrorDisconnected =>
      'Input Share disconnected. Cursor control returned to This Mac.';
  @override
  String get kvmErrorHeartbeatTimeout =>
      'Remote peer timed out (>1.5s). Cursor safely returned to This Mac.';
  @override
  String get kvmErrorTapDisabled =>
      'macOS temporarily disabled the event tap. Control returned to This Mac.';
  @override
  String get kvmErrorPeerUnsupported =>
      'The remote Mac is running an older version. Please update VibeRemote on both Macs to the latest version.';
  @override
  String get kvmErrorSessionFailed =>
      'Failed to start Input Share. Ensure the remote Mac is online and up to date.';
  @override
  String get kvmToastLayoutSaved => 'Input Share layout saved';
  @override
  String get kvmToastLayoutApplied => 'Layout & preferences applied live';

  @override
  String get kvmDragPhasePreparing => 'Preparing dragged files…';
  @override
  String get kvmDragPhaseTransferring => 'Transferring files across Macs…';
  @override
  String get kvmDragPhaseDragging => 'Ready — release over target app to drop';
  @override
  String get kvmDragPhaseCompleted => 'File drop completed';
  @override
  String get kvmDragErrorTooManyFiles =>
      'Too many files in one drag (max 64 items). Use File Transfer instead.';
  @override
  String get kvmDragErrorSizeExceeded =>
      'File exceeds single cross-edge drag size limit. Use File Transfer instead.';
  @override
  String get kvmDragErrorFolderTooLarge =>
      'Folder exceeds cross-edge drag limits. Use File Transfer instead.';
  @override
  String get kvmDragErrorSymlinkRejected =>
      'Symbolic links and unsafe paths are blocked during cross-edge drag for security.';
  @override
  String get kvmDragErrorPermissionDenied =>
      'Permission denied reading source file or writing temporary drop cache.';
  @override
  String get kvmDragErrorCancelled => 'Cross-edge file drag cancelled.';
  @override
  String get kvmDragErrorFailed =>
      'Cross-edge file drag failed. Please retry or use File Transfer.';
  @override
  String get kvmDragCancelAction => 'Cancel Drag';
  @override
  String get kvmDragRouteTagThunderbolt => '⚡ TB';
  @override
  String get kvmDragRouteTagLan => 'LAN';
  @override
  String get kvmDragRouteTagP2p => 'P2P';
  @override
  String get kvmDragRouteTagRelay => 'Relay';
  @override
  String kvmDragMultiFileTitle(String primaryName, int count) =>
      '$primaryName + ${count - 1} more';
  @override
  String get kvmDragStatusCompleted => 'Transfer complete';
  @override
  String get kvmDragProgressCancelTooltip => 'Cancel transfer';
}
