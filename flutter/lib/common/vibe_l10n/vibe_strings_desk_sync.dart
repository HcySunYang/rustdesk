/// Cross-Mac Desk Sync (Phase 1M) bilingual string table.
///
/// Both [VibeDeskSyncStringsZhCn] and [VibeDeskSyncStringsEn] must implement
/// every member so missing translations fail at compile time.
abstract interface class VibeDeskSyncStrings {
  // --- Menu Bar & Status Bar ---
  String get deskSyncStatusBarMeeting;
  String deskSyncStatusBarMeetingCountdown(int mins);
  String deskSyncTrayHeaderConnected(String peerName);
  String get deskSyncTrayHeaderStandalone;
  String get deskSyncTrayHeaderDisabled;
  String deskSyncTrayStartMeeting(String hotkeySuffix);
  String deskSyncTrayEndMeeting(String hotkeySuffix);
  String get deskSyncTrayExtendMeeting15m;
  String get deskSyncTrayTimedMeetingMenu;
  String get deskSyncTrayMeetingManual;
  String get deskSyncTrayMeeting30m;
  String get deskSyncTrayMeeting60m;
  String deskSyncTrayLockDesk(String hotkeySuffix);
  String get deskSyncTrayLunchBreak;
  String get deskSyncTrayWakePeer;
  String get deskSyncTrayOpenSettings;
  String deskSyncTrayStandaloneMeeting(String hotkeySuffix);
  String get deskSyncTrayStandaloneHint;

  // --- Top Toast Capsules ---
  String get deskSyncCapsuleLockSendingDual;
  String get deskSyncCapsuleLockSyncedDual;
  String get deskSyncCapsuleLockLocal;
  String get deskSyncCapsuleLunchSendingDual;
  String get deskSyncCapsuleLunchSyncedDual;
  String get deskSyncCapsuleLunchLocal;
  String deskSyncCapsuleWakeSent(String peerName);
  String get deskSyncCapsuleWakeReceived;
  String deskSyncCapsuleWolSent(String peerName);
  String deskSyncCapsuleMeetingOnDual(String durationSuffix);
  String deskSyncCapsuleMeetingOnLocal(String durationSuffix);
  String get deskSyncCapsuleMeetingOnPeerNoDnd;
  String get deskSyncCapsuleMeetingOnLocalNoDnd;
  String get deskSyncCapsuleMeetingOffDual;
  String get deskSyncCapsuleMeetingOffLocal;
  String get deskSyncCapsuleMeetingAutoEnded;
  String get deskSyncCapsuleLegacyPeerLocalOnly;
  String get deskSyncCapsuleFocusOnDual;
  String get deskSyncCapsuleFocusOnLocal;
  String get deskSyncCapsuleFocusOffDual;
  String get deskSyncCapsuleFocusOffLocal;
  String deskSyncDurationMinutes(int mins);
  String deskSyncDurationHours(int hours);

  // --- Settings Card (D02) ---
  String get deskSyncCardTitle;
  String get deskSyncCardSubtitle;
  String get deskSyncStatusEnabled;
  String get deskSyncStatusDisabled;
  String get deskSyncStatusMeetingActive;
  String get deskSyncDirectionLabel;
  String get deskSyncDirectionBidirectional;
  String get deskSyncDirectionSendOnly;
  String get deskSyncDirectionReceiveOnly;

  String get deskSyncSectionLockWake;
  String get deskSyncSyncLockTitle;
  String get deskSyncSyncLockSubtitle;
  String get deskSyncMuteOnLockTitle;
  String get deskSyncTurnOffPrivacyOnLockTitle;
  String get deskSyncSyncWakeTitle;
  String get deskSyncSyncWakeSubtitle;
  String get deskSyncKeepAwakeLockLabel;
  String get deskSyncKeepAwakeLockHint;
  String get deskSyncKeepAwakeLunchLabel;
  String get deskSyncKeepAwakeLunchHint;
  String get deskSyncKeepAwakeOff;
  String get deskSyncWolTitle;
  String get deskSyncWolSubtitle;

  String get deskSyncSectionMeetingDnd;
  String get deskSyncDndStatusLabel;
  String get deskSyncDndStatusReady;
  String get deskSyncDndStatusMissing;
  String get deskSyncDndSetupAction;
  String get deskSyncDndManageAction;
  String get deskSyncMeetingDefaultLabel;
  String get deskSyncMeetingDefaultHint;
  String get deskSyncMeetingManualOption;
  String get deskSyncFollowSystemDndTitle;
  String get deskSyncFollowSystemDndSubtitle;

  String get deskSyncSectionHotkeys;
  String get deskSyncSectionHotkeysNote;
  String get deskSyncHotkeyMeetingTitle;
  String get deskSyncHotkeyMeetingSubtitle;
  String get deskSyncHotkeyLockTitle;
  String get deskSyncHotkeyLockSubtitle;
  String get deskSyncHotkeyNotSet;
  String get deskSyncHotkeyRecordingPrompt;
  String get deskSyncHotkeyClearTooltip;
  String get deskSyncHotkeyErrHardEscape;
  String get deskSyncHotkeyErrSystemLock;
  String get deskSyncHotkeyErrMissingModifier;
  String get deskSyncHotkeyErrDuplicateSlot;

  // --- 3-Second Shortcut Guide Dialog (D02) ---
  String get deskSyncShortcutDialogTitle;
  String get deskSyncShortcutDialogIntro;
  String get deskSyncShortcutOnTitle;
  String get deskSyncShortcutOnSubtitle;
  String get deskSyncShortcutOffTitle;
  String get deskSyncShortcutOffSubtitle;
  String get deskSyncShortcutReadyBadge;
  String get deskSyncShortcutAddAction;
  String get deskSyncShortcutAllReadyBanner;
  String get deskSyncShortcutTipNote;
  String get deskSyncShortcutRecheckAction;
  String get deskSyncShortcutDoneAction;

  // --- KVM Setup Dialog Quick Link ---
  String get deskSyncKvmQuickLinkTitle;
  String get deskSyncKvmQuickLinkSubtitle;
  String get deskSyncKvmQuickLinkAction;
}

mixin VibeDeskSyncStringsZhCn implements VibeDeskSyncStrings {
  @override
  String get deskSyncStatusBarMeeting => ' 🔕 会议中';
  @override
  String deskSyncStatusBarMeetingCountdown(int mins) => ' 🔕 ${mins}m';
  @override
  String deskSyncTrayHeaderConnected(String peerName) =>
      '联动作息 · 已绑定 $peerName';
  @override
  String get deskSyncTrayHeaderStandalone => '联动作息 · 仅本机';
  @override
  String get deskSyncTrayHeaderDisabled => '联动作息 · 已停用';
  @override
  String deskSyncTrayStartMeeting(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? '🔕 开启会议模式（双机静音 + 勿扰）'
      : '🔕 开启会议模式（双机静音 + 勿扰）   $hotkeySuffix';
  @override
  String deskSyncTrayEndMeeting(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? '结束会议模式（恢复声音与通知）'
      : '结束会议模式（恢复声音与通知）   $hotkeySuffix';
  @override
  String get deskSyncTrayExtendMeeting15m => '⏱ 延长会议模式 +15 分钟';
  @override
  String get deskSyncTrayTimedMeetingMenu => '⏱ 定时会议模式';
  @override
  String get deskSyncTrayMeetingManual => '直到手动关闭';
  @override
  String get deskSyncTrayMeeting30m => '30 分钟后自动结束';
  @override
  String get deskSyncTrayMeeting60m => '60 分钟后自动结束';
  @override
  String deskSyncTrayLockDesk(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? '🔒 一键锁全桌（双机锁屏 + 静音）'
      : '🔒 一键锁全桌（双机锁屏 + 静音）   $hotkeySuffix';
  @override
  String get deskSyncTrayLunchBreak => '🌙 同步午休（双机锁屏 + 静音 + 立即熄屏）';
  @override
  String get deskSyncTrayWakePeer => '☀️ 唤醒旁机亮屏';
  @override
  String get deskSyncTrayOpenSettings => '联动作息偏好设置…';
  @override
  String deskSyncTrayStandaloneMeeting(String hotkeySuffix) =>
      hotkeySuffix.isEmpty
          ? '🔕 会议模式（仅本机）'
          : '🔕 会议模式（仅本机）   $hotkeySuffix';
  @override
  String get deskSyncTrayStandaloneHint => '开启键鼠共享后自动联动多台 Mac';

  @override
  String get deskSyncCapsuleLockSendingDual => '🔒 正在联动锁定 2 台 Mac…';
  @override
  String get deskSyncCapsuleLockSyncedDual => '🔒 已联动锁定 2 台 Mac';
  @override
  String get deskSyncCapsuleLockLocal => '🔒 已锁定本机 Mac（仅本机）';
  @override
  String get deskSyncCapsuleLunchSendingDual => '🌙 正在同步午休（2 台 Mac 锁屏熄屏）…';
  @override
  String get deskSyncCapsuleLunchSyncedDual => '🌙 已同步午休 · 2 台 Mac 已锁屏熄屏';
  @override
  String get deskSyncCapsuleLunchLocal => '🌙 本机已进入午休锁屏（仅本机）';
  @override
  String deskSyncCapsuleWakeSent(String peerName) =>
      '☀️ 已唤醒 $peerName 亮屏就绪';
  @override
  String get deskSyncCapsuleWakeReceived => '☀️ 已唤醒本机亮屏就绪';
  @override
  String deskSyncCapsuleWolSent(String peerName) =>
      '☀️ 已发送有线唤醒包 · 等待 $peerName 重连亮屏';
  @override
  String deskSyncCapsuleMeetingOnDual(String durationSuffix) =>
      durationSuffix.isEmpty
          ? '🔕 会议模式已开启 · 双机静音 + 勿扰'
          : '🔕 会议模式已开启 · 双机静音 + 勿扰（$durationSuffix）';
  @override
  String deskSyncCapsuleMeetingOnLocal(String durationSuffix) =>
      durationSuffix.isEmpty
          ? '🔕 会议模式已开启（仅本机 · 静音 + 勿扰）'
          : '🔕 会议模式已开启（仅本机 · $durationSuffix）';
  @override
  String get deskSyncCapsuleMeetingOnPeerNoDnd =>
      '🔇 双机已静音 · 对端未启用勿扰快捷指令';
  @override
  String get deskSyncCapsuleMeetingOnLocalNoDnd =>
      '🔇 已静音 · 请在本机设置 3 秒启用系统勿扰';
  @override
  String get deskSyncCapsuleMeetingOffDual => '🔊 会议模式已结束 · 已恢复原声音与通知';
  @override
  String get deskSyncCapsuleMeetingOffLocal => '🔊 会议模式已结束（仅本机）· 已恢复原声音与通知';
  @override
  String get deskSyncCapsuleMeetingAutoEnded => '🔊 会议模式倒计时结束 · 已自动恢复声音与通知';
  @override
  String get deskSyncCapsuleLegacyPeerLocalOnly =>
      '仅本机已执行 · 请更新对端 VibeRemote 以启用联动作息';
  @override
  String get deskSyncCapsuleFocusOnDual => '🌙 双机已同步开启勿扰模式';
  @override
  String get deskSyncCapsuleFocusOnLocal => '🌙 本机已开启勿扰模式（仅本机）';
  @override
  String get deskSyncCapsuleFocusOffDual => '🔔 双机已同步关闭勿扰模式';
  @override
  String get deskSyncCapsuleFocusOffLocal => '🔔 本机已关闭勿扰模式（仅本机）';
  @override
  String deskSyncDurationMinutes(int mins) => '$mins 分钟';
  @override
  String deskSyncDurationHours(int hours) => '$hours 小时';

  @override
  String get deskSyncCardTitle => '联动作息（Desk Sync）';
  @override
  String get deskSyncCardSubtitle =>
      '通过键鼠共享加密长连接，同步多台 Mac 的锁屏、亮屏、静音与勿扰状态';
  @override
  String get deskSyncStatusEnabled => '已启用';
  @override
  String get deskSyncStatusDisabled => '已停用';
  @override
  String get deskSyncStatusMeetingActive => '会议中';
  @override
  String get deskSyncDirectionLabel => '同步方向';
  @override
  String get deskSyncDirectionBidirectional => '双向同步';
  @override
  String get deskSyncDirectionSendOnly => '仅本机 → 对端';
  @override
  String get deskSyncDirectionReceiveOnly => '仅接收';

  @override
  String get deskSyncSectionLockWake => '锁屏与唤醒联动';
  @override
  String get deskSyncSyncLockTitle => '锁一台 Mac 时，自动锁定桌上另一台 Mac';
  @override
  String get deskSyncSyncLockSubtitle => '支持 ⌃⌘Q、Touch ID、触发角与全局热键联动';
  @override
  String get deskSyncMuteOnLockTitle => '联动时同步静音扬声器（退锁自动恢复）';
  @override
  String get deskSyncTurnOffPrivacyOnLockTitle => '锁屏前自动关闭隐私屏';
  @override
  String get deskSyncSyncWakeTitle => '解锁本机时，自动唤醒旁机亮屏就绪';
  @override
  String get deskSyncSyncWakeSubtitle => '仅点亮屏幕，不绕过系统锁屏密码或 Apple Watch 验证';
  @override
  String get deskSyncKeepAwakeLockLabel => '插电短离保活';
  @override
  String get deskSyncKeepAwakeLockHint => '仅插电生效，允许熄屏，保障接水回来秒亮';
  @override
  String get deskSyncKeepAwakeLunchLabel => '午休插电保活';
  @override
  String get deskSyncKeepAwakeLunchHint => '电池态自动不阻睡，保护续航';
  @override
  String get deskSyncKeepAwakeOff => '关闭';
  @override
  String get deskSyncWolTitle => '有线 Mac 深度休眠时尝试局域网唤醒（WoL）';
  @override
  String get deskSyncWolSubtitle => '仅 Ethernet / 雷雳扩展坞有线连接有效；MAC 地址绝不写入日志';

  @override
  String get deskSyncSectionMeetingDnd => '会议模式与系统勿扰';
  @override
  String get deskSyncDndStatusLabel => '系统勿扰状态';
  @override
  String get deskSyncDndStatusReady => '系统勿扰快捷指令已就绪 · 0 额外权限';
  @override
  String get deskSyncDndStatusMissing => '尚未启用（会议模式当前仅静音）';
  @override
  String get deskSyncDndSetupAction => '3 秒一键启用';
  @override
  String get deskSyncDndManageAction => '查看指引';
  @override
  String get deskSyncMeetingDefaultLabel => '会议模式默认时长';
  @override
  String get deskSyncMeetingDefaultHint => '可选定时自动退出，防止开完会忘关静音与勿扰';
  @override
  String get deskSyncMeetingManualOption => '直到手动关闭';
  @override
  String get deskSyncFollowSystemDndTitle => '尝试跟随系统控制中心手动开关勿扰';
  @override
  String get deskSyncFollowSystemDndSubtitle => '尽力监听系统勿扰通知，不依赖完全磁盘访问权限';

  @override
  String get deskSyncSectionHotkeys => '全局快捷键';
  @override
  String get deskSyncSectionHotkeysNote => '0 权限 · 跨机或单机随时生效，不抢占窗口焦点';
  @override
  String get deskSyncHotkeyMeetingTitle => '一键会议模式（静音 + 勿扰）';
  @override
  String get deskSyncHotkeyMeetingSubtitle => '再按一次即可恢复原声音与通知';
  @override
  String get deskSyncHotkeyLockTitle => '一键锁全桌（双机锁屏 + 静音）';
  @override
  String get deskSyncHotkeyLockSubtitle => '先通知对端再锁定本机，毫秒级同步';
  @override
  String get deskSyncHotkeyNotSet => '未设置';
  @override
  String get deskSyncHotkeyRecordingPrompt => '请按下组合键…';
  @override
  String get deskSyncHotkeyClearTooltip => '清除快捷键';
  @override
  String get deskSyncHotkeyErrHardEscape =>
      '⌃⌥⌘Esc 与单独 Esc 已保留给键鼠共享紧急逃逸，请改用其他组合键';
  @override
  String get deskSyncHotkeyErrSystemLock =>
      '⌃⌘Q 为 macOS 系统锁屏保留快捷键，请改用其他组合键';
  @override
  String get deskSyncHotkeyErrMissingModifier =>
      '请至少包含 Control、Option 或 Command 修饰键';
  @override
  String get deskSyncHotkeyErrDuplicateSlot => '该快捷键已被另一项联动作息占用，请选择不同组合';

  @override
  String get deskSyncShortcutDialogTitle => '3 秒启用 macOS 系统勿扰联动';
  @override
  String get deskSyncShortcutDialogIntro =>
      'macOS 限制第三方应用直接修改勿扰状态。我们采用苹果官方「快捷指令」方案——无需「完全磁盘访问权限」，零隐私风险：';
  @override
  String get deskSyncShortcutOnTitle => '① 开启勿扰指令（VibeRemote Focus On）';
  @override
  String get deskSyncShortcutOnSubtitle => '会议模式开启时自动打开系统勿扰';
  @override
  String get deskSyncShortcutOffTitle => '② 关闭勿扰指令（VibeRemote Focus Off）';
  @override
  String get deskSyncShortcutOffSubtitle => '会议模式结束时自动关闭系统勿扰';
  @override
  String get deskSyncShortcutReadyBadge => '已就绪';
  @override
  String get deskSyncShortcutAddAction => '添加到快捷指令';
  @override
  String get deskSyncShortcutAllReadyBanner =>
      '两项系统勿扰快捷指令均已就绪！会议模式将同时联动系统静音与勿扰。';
  @override
  String get deskSyncShortcutTipNote =>
      '提示：两台 Mac 各自点一次「添加」即可永久生效；暂不添加时，会议模式仍可 100% 联动双机系统静音。';
  @override
  String get deskSyncShortcutRecheckAction => '重新检测';
  @override
  String get deskSyncShortcutDoneAction => '完成';

  @override
  String get deskSyncKvmQuickLinkTitle => '联动作息（Desk Sync）';
  @override
  String get deskSyncKvmQuickLinkSubtitle =>
      '键鼠共享连接后，可同步双机锁屏、唤醒亮屏与一键会议静音/勿扰';
  @override
  String get deskSyncKvmQuickLinkAction => '配置联动作息';
}

mixin VibeDeskSyncStringsEn implements VibeDeskSyncStrings {
  @override
  String get deskSyncStatusBarMeeting => ' 🔕 Meeting';
  @override
  String deskSyncStatusBarMeetingCountdown(int mins) => ' 🔕 ${mins}m';
  @override
  String deskSyncTrayHeaderConnected(String peerName) =>
      'Desk Sync · Linked to $peerName';
  @override
  String get deskSyncTrayHeaderStandalone => 'Desk Sync · This Mac Only';
  @override
  String get deskSyncTrayHeaderDisabled => 'Desk Sync · Disabled';
  @override
  String deskSyncTrayStartMeeting(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? '🔕 Start Meeting Mode (Mute + DND)'
      : '🔕 Start Meeting Mode (Mute + DND)   $hotkeySuffix';
  @override
  String deskSyncTrayEndMeeting(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? 'End Meeting Mode (Restore Audio & DND)'
      : 'End Meeting Mode (Restore Audio & DND)   $hotkeySuffix';
  @override
  String get deskSyncTrayExtendMeeting15m => '⏱ Extend Meeting +15 min';
  @override
  String get deskSyncTrayTimedMeetingMenu => '⏱ Timed Meeting Mode';
  @override
  String get deskSyncTrayMeetingManual => 'Until Turned Off';
  @override
  String get deskSyncTrayMeeting30m => 'Auto-End in 30 min';
  @override
  String get deskSyncTrayMeeting60m => 'Auto-End in 60 min';
  @override
  String deskSyncTrayLockDesk(String hotkeySuffix) => hotkeySuffix.isEmpty
      ? '🔒 Lock Desk (Lock & Mute Both Macs)'
      : '🔒 Lock Desk (Lock & Mute Both Macs)   $hotkeySuffix';
  @override
  String get deskSyncTrayLunchBreak =>
      '🌙 Lunch Break (Lock, Mute & Sleep Displays)';
  @override
  String get deskSyncTrayWakePeer => '☀️ Wake Linked Mac Display';
  @override
  String get deskSyncTrayOpenSettings => 'Desk Sync Preferences…';
  @override
  String deskSyncTrayStandaloneMeeting(String hotkeySuffix) =>
      hotkeySuffix.isEmpty
          ? '🔕 Meeting Mode (This Mac Only)'
          : '🔕 Meeting Mode (This Mac Only)   $hotkeySuffix';
  @override
  String get deskSyncTrayStandaloneHint =>
      'Start Input Share to sync across Macs';

  @override
  String get deskSyncCapsuleLockSendingDual => '🔒 Locking 2 Macs together…';
  @override
  String get deskSyncCapsuleLockSyncedDual => '🔒 Locked 2 Macs together';
  @override
  String get deskSyncCapsuleLockLocal => '🔒 Locked this Mac (local only)';
  @override
  String get deskSyncCapsuleLunchSendingDual =>
      '🌙 Syncing Lunch Break on 2 Macs…';
  @override
  String get deskSyncCapsuleLunchSyncedDual =>
      '🌙 Lunch Break active · 2 Macs locked & displays asleep';
  @override
  String get deskSyncCapsuleLunchLocal =>
      '🌙 Lunch Break locked on this Mac (local only)';
  @override
  String deskSyncCapsuleWakeSent(String peerName) =>
      '☀️ Woke $peerName display';
  @override
  String get deskSyncCapsuleWakeReceived => '☀️ Woke this Mac display';
  @override
  String deskSyncCapsuleWolSent(String peerName) =>
      '☀️ Sent Wake-on-LAN packet · Waiting for $peerName to reconnect';
  @override
  String deskSyncCapsuleMeetingOnDual(String durationSuffix) =>
      durationSuffix.isEmpty
          ? '🔕 Meeting Mode On · Both Macs muted + DND'
          : '🔕 Meeting Mode On · Both Macs muted + DND ($durationSuffix)';
  @override
  String deskSyncCapsuleMeetingOnLocal(String durationSuffix) =>
      durationSuffix.isEmpty
          ? '🔕 Meeting Mode On (This Mac · Mute + DND)'
          : '🔕 Meeting Mode On (This Mac · $durationSuffix)';
  @override
  String get deskSyncCapsuleMeetingOnPeerNoDnd =>
      '🔇 Both Macs muted · Peer DND Shortcut not set up';
  @override
  String get deskSyncCapsuleMeetingOnLocalNoDnd =>
      '🔇 Muted · Set up DND Shortcuts in Settings (3s)';
  @override
  String get deskSyncCapsuleMeetingOffDual =>
      '🔊 Meeting Mode Ended · Audio & notifications restored';
  @override
  String get deskSyncCapsuleMeetingOffLocal =>
      '🔊 Meeting Mode Ended (This Mac) · Audio & notifications restored';
  @override
  String get deskSyncCapsuleMeetingAutoEnded =>
      '🔊 Meeting timer ended · Audio & notifications restored';
  @override
  String get deskSyncCapsuleLegacyPeerLocalOnly =>
      'Applied locally · Update peer VibeRemote for Desk Sync';
  @override
  String get deskSyncCapsuleFocusOnDual => '🌙 Do Not Disturb enabled on both Macs';
  @override
  String get deskSyncCapsuleFocusOnLocal =>
      '🌙 Do Not Disturb enabled (this Mac only)';
  @override
  String get deskSyncCapsuleFocusOffDual =>
      '🔔 Do Not Disturb turned off on both Macs';
  @override
  String get deskSyncCapsuleFocusOffLocal =>
      '🔔 Do Not Disturb turned off (this Mac only)';
  @override
  String deskSyncDurationMinutes(int mins) => '$mins min';
  @override
  String deskSyncDurationHours(int hours) => hours == 1 ? '1 hr' : '$hours hrs';

  @override
  String get deskSyncCardTitle => 'Desk Sync';
  @override
  String get deskSyncCardSubtitle =>
      'Sync lock, display wake, mute, and Do Not Disturb across Macs over Input Share';
  @override
  String get deskSyncStatusEnabled => 'Enabled';
  @override
  String get deskSyncStatusDisabled => 'Disabled';
  @override
  String get deskSyncStatusMeetingActive => 'In Meeting';
  @override
  String get deskSyncDirectionLabel => 'Sync Direction';
  @override
  String get deskSyncDirectionBidirectional => 'Two-Way';
  @override
  String get deskSyncDirectionSendOnly => 'Send Only';
  @override
  String get deskSyncDirectionReceiveOnly => 'Receive Only';

  @override
  String get deskSyncSectionLockWake => 'Lock & Wake Sync';
  @override
  String get deskSyncSyncLockTitle => 'Lock linked Mac when locking this Mac';
  @override
  String get deskSyncSyncLockSubtitle =>
      'Works with ⌃⌘Q, Touch ID, hot corners, and global hotkey';
  @override
  String get deskSyncMuteOnLockTitle =>
      'Mute speakers when locked (auto-restores on unlock)';
  @override
  String get deskSyncTurnOffPrivacyOnLockTitle =>
      'Turn off Privacy Screen before locking';
  @override
  String get deskSyncSyncWakeTitle =>
      'Wake linked Mac display when unlocking this Mac';
  @override
  String get deskSyncSyncWakeSubtitle =>
      'Wakes the screen only; never bypasses macOS login or Apple Watch auth';
  @override
  String get deskSyncKeepAwakeLockLabel => 'AC Keep-Awake (Short Lock)';
  @override
  String get deskSyncKeepAwakeLockHint =>
      'AC power only; allows display sleep while keeping network ready';
  @override
  String get deskSyncKeepAwakeLunchLabel => 'AC Keep-Awake (Lunch Break)';
  @override
  String get deskSyncKeepAwakeLunchHint =>
      'Never prevents sleep on battery to protect battery life';
  @override
  String get deskSyncKeepAwakeOff => 'Off';
  @override
  String get deskSyncWolTitle =>
      'Try Wake-on-LAN (WoL) if wired Mac enters deep sleep';
  @override
  String get deskSyncWolSubtitle =>
      'Wired Ethernet / Thunderbolt docks only; MAC address is never logged';

  @override
  String get deskSyncSectionMeetingDnd => 'Meeting Mode & System DND';
  @override
  String get deskSyncDndStatusLabel => 'System DND Status';
  @override
  String get deskSyncDndStatusReady => 'DND Shortcuts ready · 0 extra permissions';
  @override
  String get deskSyncDndStatusMissing => 'Not set up (Meeting Mode mutes audio only)';
  @override
  String get deskSyncDndSetupAction => '3-Sec Setup';
  @override
  String get deskSyncDndManageAction => 'Setup Guide';
  @override
  String get deskSyncMeetingDefaultLabel => 'Default Meeting Duration';
  @override
  String get deskSyncMeetingDefaultHint =>
      'Optional auto-end timer prevents leaving mute & DND stuck on';
  @override
  String get deskSyncMeetingManualOption => 'Until Turned Off';
  @override
  String get deskSyncFollowSystemDndTitle =>
      'Follow manual Control Center DND toggles';
  @override
  String get deskSyncFollowSystemDndSubtitle =>
      'Best-effort system notification listener; zero Full Disk Access needed';

  @override
  String get deskSyncSectionHotkeys => 'Global Hotkeys';
  @override
  String get deskSyncSectionHotkeysNote =>
      '0 permissions · Works linked or standalone without stealing window focus';
  @override
  String get deskSyncHotkeyMeetingTitle => 'Toggle Meeting Mode (Mute + DND)';
  @override
  String get deskSyncHotkeyMeetingSubtitle =>
      'Press again to restore previous audio & notifications';
  @override
  String get deskSyncHotkeyLockTitle => 'Lock Desk (Lock & Mute Both Macs)';
  @override
  String get deskSyncHotkeyLockSubtitle =>
      'Signals linked Mac first, then locks this Mac';
  @override
  String get deskSyncHotkeyNotSet => 'Not set';
  @override
  String get deskSyncHotkeyRecordingPrompt => 'Press shortcut…';
  @override
  String get deskSyncHotkeyClearTooltip => 'Clear hotkey';
  @override
  String get deskSyncHotkeyErrHardEscape =>
      '⌃⌥⌘Esc and bare Esc are reserved for Input Share hard escape';
  @override
  String get deskSyncHotkeyErrSystemLock =>
      '⌃⌘Q is reserved for macOS system lock screen';
  @override
  String get deskSyncHotkeyErrMissingModifier =>
      'Include at least one Control, Option, or Command modifier';
  @override
  String get deskSyncHotkeyErrDuplicateSlot =>
      'This shortcut is already assigned to the other Desk Sync action';

  @override
  String get deskSyncShortcutDialogTitle => '3-Second macOS DND Setup';
  @override
  String get deskSyncShortcutDialogIntro =>
      'macOS restricts third-party apps from toggling Do Not Disturb directly. We use official Apple Shortcuts — zero Full Disk Access, zero privacy risk:';
  @override
  String get deskSyncShortcutOnTitle => '1. Enable DND (VibeRemote Focus On)';
  @override
  String get deskSyncShortcutOnSubtitle =>
      'Turns on Do Not Disturb when Meeting Mode starts';
  @override
  String get deskSyncShortcutOffTitle => '2. Disable DND (VibeRemote Focus Off)';
  @override
  String get deskSyncShortcutOffSubtitle =>
      'Turns off Do Not Disturb when Meeting Mode ends';
  @override
  String get deskSyncShortcutReadyBadge => 'Ready';
  @override
  String get deskSyncShortcutAddAction => 'Add to Shortcuts';
  @override
  String get deskSyncShortcutAllReadyBanner =>
      'Both DND Shortcuts are ready! Meeting Mode now syncs mute and Do Not Disturb together.';
  @override
  String get deskSyncShortcutTipNote =>
      'Tip: Click "Add to Shortcuts" once on each Mac. Even without Shortcuts, Meeting Mode still syncs system mute 100%.';
  @override
  String get deskSyncShortcutRecheckAction => 'Re-check';
  @override
  String get deskSyncShortcutDoneAction => 'Done';

  @override
  String get deskSyncKvmQuickLinkTitle => 'Desk Sync';
  @override
  String get deskSyncKvmQuickLinkSubtitle =>
      'Sync lock screen, wake display, and Meeting Mode mute/DND over Input Share';
  @override
  String get deskSyncKvmQuickLinkAction => 'Desk Sync Settings';
}
