/// iOS / iPadOS Starport Workbench, Auth, Account, Pass Code & Settings strings.
///
/// Both [VibeIosStringsZhCn] and [VibeIosStringsEn] must implement every member
/// so missing translations fail at compile time.
abstract interface class VibeIosStrings {
  // --- Starport Mobile Workbench ---
  String get iosAccountAvatarTooltip;
  String get iosGatewayConnected;
  String get iosGatewayConnecting;
  String get iosGatewayOffline;
  String iosOnlineDevicesCount(int online, int total);
  String get iosSignInBannerTitle;
  String get iosSignInBannerSubtitle;
  String get iosSignInBannerCta;
  String get iosPassCodeQuickEntry;
  String get iosQuickConnectTitle;
  String get iosQuickConnectPlaceholder;
  String get iosQuickConnectButton;
  String get iosQuickConnectInvalidId;

  // --- iOS Auth / Pass / Account ---
  String get iosAuthDeviceNameDefault;
  String get iosAuthOnboardingSubtitle;
  String get iosAuthOnboardingDeviceLabel;
  String get iosAuthOnboardingDeviceHint;
  String get iosAuthOtpAutoFillHint;
  String iosPassDialogCodeMaskedLabel(String maskedCode);
  String get iosPassDialogPasteBtn;
  String get iosAccountRevokeOthersBtn;
  String get iosAccountRevokeOthersConfirmBody;
  String get iosAccountSignOutConfirmTitle;
  String get iosAccountSignOutConfirmBody;

  // --- iOS Settings Page ---
  String get iosSettingsSubtitle;
  String get iosSettingsAccountSignedOutTitle;
  String get iosSettingsAccountSignedOutSubtitle;
  String get iosSettingsAccountManageBtn;
  String get iosSettingsAccountSignInBtn;
  String get iosSettingsLocalNetworkTitle;
  String get iosSettingsLocalNetworkDesc;
  String get iosSettingsLocalNetworkBtn;
  String get iosSettingsAboutTitle;
  String iosSettingsVersionLabel(String version);

  // --- iOS Remote Virtual Displays (IOS-5 / IOS-13) ---
  String get iosRemoteVirtualSheetTitle;
  String get iosRemoteVirtualSheetSubtitle;

  // --- iOS Star-Core Control Center 5 Groups (IOS-5) ---
  String get iosCcHiDpiAutoBestTag;
  String get iosCcPipUnsupportedBadge;
  String get iosCcPipAutoStartTitle;
  String get iosCcPipAutoStartSubtitle;
  String get iosPipActiveToast;
  String get iosPipRestoredToast;
  String get iosPipUnsupportedToast;
  String get iosPipNotReadyToast;
  String get iosPipFailedToast;
  String get iosPipAutoStartEnabledToast;
  String get iosPipAutoStartDisabledToast;
  String get iosCcOrientationAuto;
  String get iosCcOrientationLandscape;
  String get iosCcOrientationPortrait;
  String get iosQualityPresetBalancedSubtitle;
  String get iosQualityPresetCodeSubtitle;
  String get iosQualityPresetLowSubtitle;
  String get iosQualityFps120Hint;
  String get iosQualityFps120CodeClarityHint;
  String get iosCcAutoClipboardSyncTitle;
  String get iosCcAutoClipboardSyncSubtitle;
  String get iosCcPasteToRemoteBtn;
  String get iosCcPasteToRemoteSubtitle;
  String get iosCcSyncClipboardOnlyBtn;
  String get iosCcClipboardSettingsTip;
  String get iosCcClipboardOpenSettingsBtn;
  String get iosCcAutoClipboardSyncedToast;
  String get iosCcPasteToRemotePastedToast;
  String get iosCcPasteToRemoteSentTextToast;
  String get iosCcPasteToRemoteSentImageToast;
  String get iosCcPasteToRemoteEmptyToast;
  String get iosCcPasteToRemoteFailedToast;
  String get iosCcClipboardDeniedToast;
  String get iosCcClipboardDeniedHintToast;
  String get iosCcClipboardImageTooLargeToast;
  String get iosCcClipboardTextTooLargeToast;
  String get iosCcExternalPeripheralsHintTitle;
  String get iosCcLockScreenNowBtn;
  String get iosCcLockScreenNowToast;
  String get iosCcDiagnosticsTile;
  String get iosCcDiagnosticsSubtitle;
  String get iosDiagSheetTitle;
  String get iosDiagConnectionSection;
  String get iosDiagRouteLabel;
  String get iosDiagRouteDirect;
  String get iosDiagRouteRelay;
  String get iosDiagActionsSection;
  String get iosDiagRetryDirectBtn;
  String get iosDiagForceRelayTitle;
  String get iosDiagForceRelaySubtitle;
  String get iosDiagCopyReportBtn;
  String get iosDiagCopiedReportBtn;

  // --- iOS Touch, External Peripherals, Prompt Direct Bar & Combos (IOS-6) ---
  String get iosExternalInputBadge;
  String get iosExternalKeyboardOnlyBadge;
  String get iosExternalInputStatusBoth;
  String get iosExternalInputStatusKeyboard;
  String get iosExternalInputStatusMouse;
  String get iosExternalInputStatusNone;

  String get iosPromptSendBtn;
  String get iosPromptSendEnterBtn;
  String get iosPromptSentToast;
  String get iosPromptSentEnterToast;
  String get iosPromptSentViaClipboardToast;
  String get iosPromptEmptyToast;
  String get iosPromptViewOnlyToast;
  String get iosPromptFailedToast;
  String iosPromptComboSentToast(String label);
  String get iosTouchZoomResetToast;

  String get iosComboEditorTitle;
  String get iosComboEditorSubtitle;
  String get iosComboEditorNameLabel;
  String get iosComboEditorNameHint;
  String get iosComboEditorModifiersLabel;
  String get iosComboEditorPrimaryKeyLabel;
  String get iosComboEditorAddBtn;
  String get iosComboEditorSavedSection;
  String get iosComboEditorEmptySaved;
  String get iosComboEditorResetBtn;
  String get iosComboEditorValidationKeyCount;
  String get iosComboEditorValidationDuplicate;
  String get iosComboEditorValidationLimit;
  String iosComboEditorAddedToast(String label);
  String get iosComboEditorResetToast;

  // --- iOS DevTools: Port Forward + In-App Safari + File Transfer + Terminal (IOS-7) ---
  String get iosPfSheetTitle;
  String iosPfSheetSubtitle(String deviceTitle);
  String get iosPfOpenInSafariBtn;
  String get iosPfEnableAndPreviewBtn;
  String get iosPfInAppSafariBannerTitle;
  String get iosPfInAppSafariBannerSubtitle;
  String get iosPfSafariBlockedUrlToast;
  String get iosPfSafariOpenFailedToast;
  String get iosPfLoopbackSecurityNote;

  String get iosFtSegmentRemote;
  String get iosFtSegmentLocal;
  String get iosFtUploadFilesBtn;
  String get iosFtUploadPhotosBtn;
  String get iosFtImportFilesBtn;
  String get iosFtImportPhotosBtn;
  String get iosFtDownloadBtn;
  String get iosFtUploadToRemoteBtn;
  String get iosFtShareSaveBtn;
  String get iosFtShareFailedToast;
  String get iosFtPickFailedToast;
  String iosFtQueuedTransferToast(int count);
  String iosFtImportedLocalToast(int count);
  String iosFtSelectedCount(int count);
  String get iosFtEmptyDirTitle;
  String get iosFtEmptyDirSubtitle;
  String get iosFtQueueTitle;
  String iosFtQueueSummaryActive(int active, String speed);
  String iosFtQueueSummaryPaused(int paused);
  String iosFtQueueSummaryDone(int done);
  String get iosFtQueueResumeBtn;
  String get iosFtQueueCancelBtn;
  String get iosFtQueueClearDoneBtn;
  String get iosFtQueueStatusRunning;
  String get iosFtQueueStatusPaused;
  String get iosFtQueueStatusDone;
  String get iosFtQueueStatusError;
  String get iosFtDirectionUpload;
  String get iosFtDirectionDownload;
  String get iosFtNewFolderBtn;
  String get iosFtShowHiddenBtn;
  String get iosFtSortMenuTitle;
  String get iosFtMultiSelectBtn;
  String get iosFtExitSelectBtn;
  String get iosFtDeleteBtn;
  String get iosFtRenameBtn;
  String get iosFtRefreshTooltip;
  String get iosFtParentDirTooltip;
  String get iosFtMoreTooltip;
  String get iosFtBackTooltip;

  String get iosTermHeaderTag;
  String get iosTermBackTooltip;
  String get iosTermPasteTooltip;
  String get iosTermToggleExtraKeysTooltip;
  String get iosTermExpandMoreKeysTooltip;
  String get iosTermCollapseMoreKeysTooltip;
  String get iosTermClipboardPastedToast;
  String get iosTermClipboardEmptyToast;

  // --- iOS Remote UX V2 Darkroom Shell, Signal Badge & Floating Mouse (IOS-11) ---
  String get iosBottomSpaceSwitch;
  String get iosBottomSpacePrevTooltip;
  String get iosBottomSpaceNextTooltip;
  String get iosBottomMissionControl;
  String get iosBottomShowDesktop;
  String get iosBottomKeyboard;
  String get iosBottomActions;
  String get iosBottomCollapseTooltip;
  String get iosBottomExpandTooltip;
  String get iosSignalBadgeTooltip;
  String get iosSignalBadgeGoodLabel;
  String get iosSignalBadgeMediumLabel;
  String get iosSignalBadgePoorLabel;
  String get iosSignalBadgeReconnectingLabel;
  String get iosFloatingMouseLeftLabel;
  String get iosFloatingMouseRightLabel;
  String get iosFloatingMouseMiddleLabel;
  String get iosFloatingScrollRailLabel;
  String get iosFloatingScrollUpLabel;
  String get iosFloatingScrollDownLabel;
  String get iosExitRemoteBtn;
  String get iosDismissKeyboardTooltip;

  // --- iOS Unified Dual-Mode Keyboard Dock & Quick Shortcuts (IOS-12) ---
  String get iosKbTabIme;
  String get iosKbTabVirtual;
  String get iosKbCloseTooltip;
  String get iosKbComboLockLabel;
  String get iosKbModControl;
  String get iosKbModShift;
  String get iosKbModOption;
  String get iosKbModCommand;
  String iosKbPageLabel(int page, int total);

  String get iosShortcutManageTooltip;
  String get iosShortcutPinTooltip;
  String get iosShortcutUnpinTooltip;
  String get iosShortcutPinnedToast;
  String get iosShortcutUnpinnedToast;
  String iosShortcutSentToast(String label);

  String get iosShortcutActionCopy;
  String get iosShortcutActionPaste;
  String get iosShortcutActionNewline;
  String get iosShortcutActionUndo;
  String get iosShortcutActionSelectAll;
  String get iosShortcutActionSave;

  String get iosShortcutTemplateAiChat;
  String get iosShortcutTemplateInlineAi;
  String get iosShortcutTemplateSwitchApp;
  String get iosShortcutTemplateTermInterrupt;
  String get iosShortcutTemplateDelete3x;
  String get iosShortcutTemplateTodo;
  String get iosShortcutTemplateEsc;
  String get iosShortcutTemplateTab;

  String get iosShortcutManagerTitle;
  String get iosShortcutManagerSubtitle;
  String get iosShortcutManagerNewBtn;
  String get iosShortcutManagerResetBtn;
  String get iosShortcutManagerTemplatesTitle;
  String get iosShortcutManagerEmpty;
  String get iosShortcutManagerResetToast;
  String get iosShortcutManagerLimitToast;
  String iosShortcutManagerAddedToast(String label);
  String iosShortcutManagerUpdatedToast(String label);
  String iosShortcutManagerDeletedToast(String label);
  String get iosShortcutManagerEditTooltip;
  String get iosShortcutManagerDeleteTooltip;
  String iosShortcutSummaryRepeat(int count, String key);
  String iosShortcutSummarySnippet(String text);
  String iosShortcutSummarySnippetWithSuffix(String text, String suffix);

  String get iosShortcutEditorCreateTitle;
  String get iosShortcutEditorEditTitle;
  String get iosShortcutEditorPreviewLabel;
  String get iosShortcutEditorNameLabel;
  String get iosShortcutEditorNameHint;
  String get iosShortcutEditorModeCombo;
  String get iosShortcutEditorModeSnippet;
  String get iosShortcutEditorModifiersLabel;
  String get iosShortcutEditorPrimaryKeyLabel;
  String get iosShortcutEditorRepeatLabel;
  String get iosShortcutEditorSnippetTextLabel;
  String get iosShortcutEditorSnippetTextHint;
  String get iosShortcutEditorSuffixLabel;
  String get iosShortcutEditorSuffixNone;
  String get iosShortcutEditorSuffixEnter;
  String get iosShortcutEditorSuffixShiftEnter;
  String get iosShortcutEditorTestSendBtn;
  String get iosShortcutEditorSaveBtn;
  String get iosShortcutEditorValidationSnippetEmpty;
  String get iosShortcutEditorValidationModifiers;
  String get iosShortcutEditorValidationLimit;
  String get iosShortcutEditorTestSentToast;

  // --- iOS Unified Darkroom Action Sheet & Long Prompt Drawer (IOS-13) ---
  String get iosActionBackTooltip;
  String get iosActionCloseTooltip;
  String get iosActionBannerPrivacyOff;
  String get iosActionBannerPrivacyOn;
  String get iosActionTileExit;
  String get iosActionTileRotate;
  String get iosActionTileSound;
  String get iosActionTileViewOnly;
  String get iosActionTilePip;
  String get iosActionTileShortcutStrip;
  String get iosActionTileVirtualDisplay;
  String get iosActionControlsSectionTitle;
  String get iosActionTouchDirect;
  String get iosActionTouchPointer;
  String get iosActionShowMouseButtonsTitle;
  String get iosActionShowMouseButtonsSubtitle;
  String get iosActionPointerSensitivityTitle;
  String get iosActionCursorSizeTitle;
  String get iosActionCursorSizeSmall;
  String get iosActionCursorSizeMedium;
  String get iosActionCursorSizeLarge;
  String get iosActionGroupQuality;
  String get iosActionGroupDisplay;
  String get iosActionGroupPeripherals;
  String get iosActionGroupSecurity;
  String get iosActionGroupTools;
  String get iosActionGroupMore;
  String iosActionSummaryDisplayNative(int number, String resolution);
  String iosActionSummaryDisplayNumberOnly(int number);
  String get iosActionSummaryClipboardOn;
  String get iosActionSummaryClipboardOff;
  String get iosActionSummaryPrivacyOn;
  String get iosActionSummaryPrivacyOff;
  String get iosActionSummaryTools;
  String get iosActionDisplayNativeTitle;
  String get iosActionDisplayNativeSubtitle;
  String get iosActionDisplaySwitchSection;
  String get iosActionDisplayLocalScaleSection;
  String get iosActionDisplayResetZoomBtn;
  String get iosActionDisplayAdvancedTitle;
  String get iosActionDisplayAdvancedDisclaimer;
  String get iosActionScrollDirectionTitle;
  String get iosActionScrollNatural;
  String get iosActionScrollTraditional;
  String get iosActionToolsPortForwardSubtitle;
  String get iosActionToolsFileTransferSubtitle;
  String get iosActionToolsTerminalSubtitle;
  String get iosActionToolsShortcutsSubtitle;
  String get iosActionToolsLongPromptTitle;
  String get iosActionToolsLongPromptSubtitle;
  String get iosLongPromptTitle;
  String get iosLongPromptSubtitle;
  String get iosLongPromptHint;
  String get iosLongPromptClearBtn;
  String get iosLongPromptModeType;
  String get iosLongPromptModePaste;
  String get iosActionMoreSignalBadgeTitle;
  String get iosActionMoreSignalBadgeSubtitle;
  String get iosActionMoreShortcutInKbTitle;
  String get iosActionMoreShortcutInKbSubtitle;
  String get iosActionMoreShortcutPinnedTitle;
  String get iosActionMoreShortcutPinnedSubtitle;
  String get iosActionMoreGesturesTitle;
  String get iosActionGestureSingleFinger;
  String get iosActionGestureTwoFingerScroll;
  String get iosActionGesturePinchZoom;
  String get iosActionGestureHoldLeftDrag;
  String get iosActionGestureThreeFingerSwipe;
  String get iosExitRemoteConfirmTitle;
  String get iosExitRemoteConfirmBody;
  String get iosDiagOverviewFps;
  String get iosActionViewOnlyToastOn;
  String get iosActionViewOnlyToastOff;

  // --- Pure Liquid Glass V2.1 iOS / iPadOS Redesign (PG-4) ---
  String get iosNavMe;
  String get iosNavRemoteHelp;
  String get iosHeroEnterBtn;
  String get iosHeroPrimaryMacTag;
  String iosHeaderOnlinePill(int count);
  String get iosHeaderAllOfflinePill;
  String get iosHeroLastUsedSubtitle;
  String get iosHeroPrimarySubtitle;
  String get iosCardTapToEnter;
  String get iosStatusControlledPill;
  String iosCardControlledByShort(String controller);
  String iosCardControlledCountShort(int count);
  String get iosCardDisconnectShort;
  String get iosOtherOnlineDevicesTitle;
  String get iosOfflineDevicesTitle;
  String get iosDetailEnterDesktopBtn;
  String get iosDetailMoreToolsTitle;
  String get iosDetailMoreToolsSubtitle;
  String get iosDetailCopyIdAction;
  String get iosDetailCopiedIdToast;
  String get iosDetailDeviceInfoTitle;
  String get iosDetailBackTooltip;
  String get iosDetailMoreMenuTooltip;
  String get iosRemoteHelpPassCodePill;
  String get iosRemoteHelpModeDesktop;
  String get iosRemoteHelpModeFile;
  String get iosRemoteHelpModeTerminal;
  String get iosRemoteHelpModePort;
  String get iosRemoteHelpSubtitle;
  String get iosRemoteHelpRecentTitle;
  String get iosRemoteHelpRecentEmpty;
  String get iosMeSignedInDevicesCardTitle;
  String iosMeSignedInDevicesCount(int bound, int max);
  String get iosMeSignedInDevicesSignedOut;
  String get iosMePermissionsCardTitle;
  String get iosMePermissionsReady;
  String get iosMeFeedbackTitle;
  String get iosMeFeedbackSubtitle;
}

mixin VibeIosStringsZhCn implements VibeIosStrings {
  @override
  String get iosAccountAvatarTooltip => '账号与登录';
  @override
  String get iosGatewayConnected => '已连接';
  @override
  String get iosGatewayConnecting => '连接中';
  @override
  String get iosGatewayOffline => '网络未连接';
  @override
  String iosOnlineDevicesCount(int online, int total) =>
      '$online 台在线 · 共 $total 台';
  @override
  String get iosSignInBannerTitle => '登录同步你的全部 Mac';
  @override
  String get iosSignInBannerSubtitle => '支持手机号验证码或专属通行码一键免密接入';
  @override
  String get iosSignInBannerCta => '立即登录';
  @override
  String get iosPassCodeQuickEntry => '通行码激活';
  @override
  String get iosQuickConnectTitle => '远程帮助';
  @override
  String get iosQuickConnectPlaceholder => '输入 9 位设备 ID，如 123 456 789';
  @override
  String get iosQuickConnectButton => '直连';
  @override
  String get iosQuickConnectInvalidId => '请输入有效的设备 ID';

  @override
  String get iosAuthDeviceNameDefault => '我的 iPhone';
  @override
  String get iosAuthOnboardingSubtitle => '给账号和这台设备起个好记的名字';
  @override
  String get iosAuthOnboardingDeviceLabel => '这台设备的名称';
  @override
  String get iosAuthOnboardingDeviceHint => '如：随身 iPhone / iPad Pro';
  @override
  String get iosAuthOtpAutoFillHint => '支持 iOS 短信验证码自动填充';
  @override
  String iosPassDialogCodeMaskedLabel(String maskedCode) => '通行码 $maskedCode';
  @override
  String get iosPassDialogPasteBtn => '粘贴';
  @override
  String get iosAccountRevokeOthersBtn => '退出其他设备';
  @override
  String get iosAccountRevokeOthersConfirmBody =>
      '除当前这台设备外，其他已登录设备将立即退出登录，是否继续？';
  @override
  String get iosAccountSignOutConfirmTitle => '退出当前账号';
  @override
  String get iosAccountSignOutConfirmBody => '退出后将暂停同步「我的设备」列表，可随时重新登录。';

  @override
  String get iosSettingsSubtitle => '外观、语言与账号偏好';
  @override
  String get iosSettingsAccountSignedOutTitle => '未登录 VibeRemote 账号';
  @override
  String get iosSettingsAccountSignedOutSubtitle => '登录后可跨设备同步 Mac 列表并免密连接';
  @override
  String get iosSettingsAccountManageBtn => '管理账号';
  @override
  String get iosSettingsAccountSignInBtn => '登录 / 通行码';
  @override
  String get iosSettingsLocalNetworkTitle => '系统权限';
  @override
  String get iosSettingsLocalNetworkDesc => '在 iOS 设置中管理本地网络等权限';
  @override
  String get iosSettingsLocalNetworkBtn => '前往设置';
  @override
  String get iosSettingsAboutTitle => '关于 VibeRemote';
  @override
  String iosSettingsVersionLabel(String version) => '版本 $version';

  @override
  String get iosRemoteVirtualSheetTitle => 'Mac 虚拟扩展屏';
  @override
  String get iosRemoteVirtualSheetSubtitle =>
      '远程触发被控 Mac 创建 HiDPI 虚拟屏，断开后自动回收';

  @override
  String get iosCcHiDpiAutoBestTag => '自动最优';
  @override
  String get iosCcPipUnsupportedBadge => '不支持';
  @override
  String get iosCcPipAutoStartTitle => '切后台自动画中画';
  @override
  String get iosCcPipAutoStartSubtitle => '会话内切回桌面时自动浮窗，随时盯远程 AI 进度';
  @override
  String get iosPipActiveToast => '已开启系统画中画，切至后台可继续观看';
  @override
  String get iosPipRestoredToast => '已从画中画回到远程桌面';
  @override
  String get iosPipUnsupportedToast => '当前设备或系统设置不支持画中画，请在 iOS 设置中开启';
  @override
  String get iosPipNotReadyToast => '画中画尚未就绪，请等待远程画面出现后重试';
  @override
  String get iosPipFailedToast => '启动画中画失败，请稍后重试';
  @override
  String get iosPipAutoStartEnabledToast => '已开启切后台自动画中画';
  @override
  String get iosPipAutoStartDisabledToast => '已关闭切后台自动画中画';
  @override
  String get iosCcOrientationAuto => '自动';
  @override
  String get iosCcOrientationLandscape => '横屏';
  @override
  String get iosCcOrientationPortrait => '竖屏';
  @override
  String get iosQualityPresetBalancedSubtitle => '兼顾画面清晰与操作顺滑，适合日常使用';
  @override
  String get iosQualityPresetCodeSubtitle => '文字与代码边缘更锐利，适合精细阅读';
  @override
  String get iosQualityPresetLowSubtitle => '大幅节省流量，适合移动网络或弱网环境';
  @override
  String get iosQualityFps120Hint => '高刷新率设备在网络良好时自动启用，网络波动时自动回落 60 fps';
  @override
  String get iosQualityFps120CodeClarityHint =>
      '当前画质模式暂不支持 120 fps，切至「均衡流畅」即可启用';
  @override
  String get iosCcAutoClipboardSyncTitle => '切回自动同步';
  @override
  String get iosCcAutoClipboardSyncSubtitle => '切回应用时自动同步手机复制的文本或截图';
  @override
  String get iosCcPasteToRemoteBtn => '粘贴手机剪贴板到 Mac';
  @override
  String get iosCcPasteToRemoteSubtitle => '同步手机剪贴板并在 Mac 当前光标处立即粘贴';
  @override
  String get iosCcSyncClipboardOnlyBtn => '仅同步到 Mac 剪贴板';
  @override
  String get iosCcClipboardSettingsTip =>
      '提示：在系统设置中将「从其他 App 粘贴」设为「允许」，切回时即可免弹窗自动同步。';
  @override
  String get iosCcClipboardOpenSettingsBtn => '前往系统设置';
  @override
  String get iosCcAutoClipboardSyncedToast => '已同步剪贴板到 Mac';
  @override
  String get iosCcPasteToRemotePastedToast => '已粘贴到远程 Mac';
  @override
  String get iosCcPasteToRemoteSentTextToast => '已将剪贴板文本同步到 Mac';
  @override
  String get iosCcPasteToRemoteSentImageToast => '已将剪贴板图片同步到 Mac';
  @override
  String get iosCcPasteToRemoteEmptyToast => '本机剪贴板为空';
  @override
  String get iosCcPasteToRemoteFailedToast => '发送剪贴板失败，请稍后重试';
  @override
  String get iosCcClipboardDeniedToast => '未获得粘贴权限，可在系统设置中允许从其他 App 粘贴';
  @override
  String get iosCcClipboardDeniedHintToast => '未读取手机剪贴板，可在系统设置中允许粘贴';
  @override
  String get iosCcClipboardImageTooLargeToast => '图片过大，请通过文件传输发送';
  @override
  String get iosCcClipboardTextTooLargeToast => '剪贴板文本过大，超出传输上限';
  @override
  String get iosCcExternalPeripheralsHintTitle => '外接键鼠';
  @override
  String get iosCcLockScreenNowBtn => '立即锁屏';
  @override
  String get iosCcLockScreenNowToast => '已向远程 Mac 发送锁屏指令';
  @override
  String get iosCcDiagnosticsTile => '连接状态';
  @override
  String get iosCcDiagnosticsSubtitle => '查看实时延迟、帧率与连接方式';
  @override
  String get iosDiagSheetTitle => '连接状态';
  @override
  String get iosDiagConnectionSection => '当前连接';
  @override
  String get iosDiagRouteLabel => '连接方式';
  @override
  String get iosDiagRouteDirect => '直连';
  @override
  String get iosDiagRouteRelay => '中继';
  @override
  String get iosDiagActionsSection => '连接操作';
  @override
  String get iosDiagRetryDirectBtn => '重新尝试直连';
  @override
  String get iosDiagForceRelayTitle => '临时使用中继';
  @override
  String get iosDiagForceRelaySubtitle => '直连波动时可临时切换中继线路，仅对本次会话生效';
  @override
  String get iosDiagCopyReportBtn => '复制故障报告';
  @override
  String get iosDiagCopiedReportBtn => '已复制故障报告';

  @override
  String get iosExternalInputBadge => '外接键鼠直通中';
  @override
  String get iosExternalKeyboardOnlyBadge => '外接键盘直通';
  @override
  String get iosExternalInputStatusBoth => '已连接外接键盘与鼠标，自动屏蔽冲突触控拦截';
  @override
  String get iosExternalInputStatusKeyboard => '已连接外接键盘，修饰键直通并自动收起虚拟组合键条';
  @override
  String get iosExternalInputStatusMouse => '已连接外接鼠标/触控板，指针与滚轮直通';
  @override
  String get iosExternalInputStatusNone => '未检测到外接蓝牙键鼠 / 妙控键盘，当前使用屏幕触控';

  @override
  String get iosPromptSendBtn => '发送';
  @override
  String get iosPromptSendEnterBtn => '发送↵';
  @override
  String get iosPromptSentToast => '已发送到远程输入框';
  @override
  String get iosPromptSentEnterToast => '已发送并回车';
  @override
  String get iosPromptSentViaClipboardToast => '已通过剪贴板粘贴发送到远程';
  @override
  String get iosPromptEmptyToast => '请输入要发送的内容';
  @override
  String get iosPromptViewOnlyToast => '当前为只读模式，无法发送输入';
  @override
  String get iosPromptFailedToast => '发送失败，请检查键盘/剪贴板权限后重试';
  @override
  String iosPromptComboSentToast(String label) => '已触发 $label';
  @override
  String get iosTouchZoomResetToast => '已复位画面缩放';

  @override
  String get iosComboEditorTitle => '自定义开发组合键';
  @override
  String get iosComboEditorSubtitle => '组合 2–4 个按键（1–3 枚修饰键 + 1 枚主键），即时同步至底部组合键条';
  @override
  String get iosComboEditorNameLabel => '显示名称（可选，默认自动生成）';
  @override
  String get iosComboEditorNameHint => '如：命令面板 / 运行测试';
  @override
  String get iosComboEditorModifiersLabel => '修饰键（至少 1 枚，最多 3 枚）';
  @override
  String get iosComboEditorPrimaryKeyLabel => '主键（1 枚）';
  @override
  String get iosComboEditorAddBtn => '添加组合键';
  @override
  String get iosComboEditorSavedSection => '已保存的自定义组合键';
  @override
  String get iosComboEditorEmptySaved => '暂无自定义组合键，在上方组合 2–4 键即可添加';
  @override
  String get iosComboEditorResetBtn => '恢复默认';
  @override
  String get iosComboEditorValidationKeyCount => '请选择 1–3 枚修饰键与 1 枚主键（共 2–4 键）';
  @override
  String get iosComboEditorValidationDuplicate => '已存在相同组合键';
  @override
  String get iosComboEditorValidationLimit => '最多可保存 24 个自定义组合键';
  @override
  String iosComboEditorAddedToast(String label) => '已添加组合键 $label';
  @override
  String get iosComboEditorResetToast => '已恢复默认组合键';

  @override
  String get iosPfSheetTitle => '一键端口转发';
  @override
  String iosPfSheetSubtitle(String deviceTitle) => '$deviceTitle · 应用内 Safari 测 H5';
  @override
  String get iosPfOpenInSafariBtn => '应用内预览';
  @override
  String get iosPfEnableAndPreviewBtn => '开启并预览';
  @override
  String get iosPfInAppSafariBannerTitle => '应用内浏览器预览';
  @override
  String get iosPfInAppSafariBannerSubtitle =>
      '直接在应用内预览本地 127.0.0.1 服务，保持连接稳定';
  @override
  String get iosPfSafariBlockedUrlToast => '仅允许预览本机 127.0.0.1 端口或 HTTPS 链接';
  @override
  String get iosPfSafariOpenFailedToast => '打开应用内预览失败，请重试';
  @override
  String get iosPfLoopbackSecurityNote =>
      '仅在本机 127.0.0.1 监听，安全且独立运行';

  @override
  String get iosFtSegmentRemote => '远端 Mac';
  @override
  String get iosFtSegmentLocal => '本机文件';
  @override
  String get iosFtUploadFilesBtn => '传文件';
  @override
  String get iosFtUploadPhotosBtn => '传相册';
  @override
  String get iosFtImportFilesBtn => '导入文件';
  @override
  String get iosFtImportPhotosBtn => '导入相册';
  @override
  String get iosFtDownloadBtn => '下载到本机';
  @override
  String get iosFtUploadToRemoteBtn => '上传到远端';
  @override
  String get iosFtShareSaveBtn => '分享 / 保存';
  @override
  String get iosFtShareFailedToast => '无法拉起系统分享，请确认文件存在';
  @override
  String get iosFtPickFailedToast => '读取所选文件失败，请重试';
  @override
  String iosFtQueuedTransferToast(int count) => '已加入传输队列（$count 项）';
  @override
  String iosFtImportedLocalToast(int count) => '已导入至本机目录（$count 项）';
  @override
  String iosFtSelectedCount(int count) => '已选 $count 项';
  @override
  String get iosFtEmptyDirTitle => '当前目录为空';
  @override
  String get iosFtEmptyDirSubtitle => '可从上方导入 iOS 文件/相册或新建文件夹';
  @override
  String get iosFtQueueTitle => '传输与断点续传队列';
  @override
  String iosFtQueueSummaryActive(int active, String speed) =>
      '$active 项传输中 · $speed';
  @override
  String iosFtQueueSummaryPaused(int paused) => '$paused 项可断点续传';
  @override
  String iosFtQueueSummaryDone(int done) => '已完成 $done 项传输';
  @override
  String get iosFtQueueResumeBtn => '续传';
  @override
  String get iosFtQueueCancelBtn => '取消';
  @override
  String get iosFtQueueClearDoneBtn => '清理已完成';
  @override
  String get iosFtQueueStatusRunning => '传输中';
  @override
  String get iosFtQueueStatusPaused => '已暂停 · 可续传';
  @override
  String get iosFtQueueStatusDone => '已完成';
  @override
  String get iosFtQueueStatusError => '传输失败';
  @override
  String get iosFtDirectionUpload => '上传';
  @override
  String get iosFtDirectionDownload => '下载';
  @override
  String get iosFtNewFolderBtn => '新建文件夹';
  @override
  String get iosFtShowHiddenBtn => '显示隐藏文件';
  @override
  String get iosFtSortMenuTitle => '排序方式';
  @override
  String get iosFtMultiSelectBtn => '批量选择';
  @override
  String get iosFtExitSelectBtn => '完成选择';
  @override
  String get iosFtDeleteBtn => '删除';
  @override
  String get iosFtRenameBtn => '重命名';
  @override
  String get iosFtRefreshTooltip => '刷新当前目录';
  @override
  String get iosFtParentDirTooltip => '返回上级目录';
  @override
  String get iosFtMoreTooltip => '更多操作';
  @override
  String get iosFtBackTooltip => '退出文件传输';

  @override
  String get iosTermHeaderTag => '终端';
  @override
  String get iosTermBackTooltip => '关闭终端';
  @override
  String get iosTermPasteTooltip => '粘贴剪贴板';
  @override
  String get iosTermToggleExtraKeysTooltip => '切换扩展快捷键栏';
  @override
  String get iosTermExpandMoreKeysTooltip => '展开更多终端键';
  @override
  String get iosTermCollapseMoreKeysTooltip => '收起扩展键';
  @override
  String get iosTermClipboardPastedToast => '已粘贴至终端';
  @override
  String get iosTermClipboardEmptyToast => '剪贴板为空';

  @override
  String get iosBottomSpaceSwitch => '切桌面';
  @override
  String get iosBottomSpacePrevTooltip => '左侧桌面';
  @override
  String get iosBottomSpaceNextTooltip => '右侧桌面';
  @override
  String get iosBottomMissionControl => '展开所有窗口';
  @override
  String get iosBottomShowDesktop => '显示桌面';
  @override
  String get iosBottomKeyboard => '键盘';
  @override
  String get iosBottomActions => '操作';
  @override
  String get iosBottomCollapseTooltip => '收起底栏';
  @override
  String get iosBottomExpandTooltip => '展开底栏';
  @override
  String get iosSignalBadgeTooltip => '查看连接状态';
  @override
  String get iosSignalBadgeGoodLabel => '链路优良';
  @override
  String get iosSignalBadgeMediumLabel => '中继或延迟偏高';
  @override
  String get iosSignalBadgePoorLabel => '弱网高延迟';
  @override
  String get iosSignalBadgeReconnectingLabel => '正在重连';
  @override
  String get iosFloatingMouseLeftLabel => '鼠标左键（按住可拖动）';
  @override
  String get iosFloatingMouseRightLabel => '鼠标右键';
  @override
  String get iosFloatingMouseMiddleLabel => '鼠标中键';
  @override
  String get iosFloatingScrollRailLabel => '竖向滚轮条';
  @override
  String get iosFloatingScrollUpLabel => '向上滚动';
  @override
  String get iosFloatingScrollDownLabel => '向下滚动';
  @override
  String get iosExitRemoteBtn => '退出远控';
  @override
  String get iosDismissKeyboardTooltip => '收起键盘';

  @override
  String get iosKbTabIme => '输入法';
  @override
  String get iosKbTabVirtual => '电脑键盘';
  @override
  String get iosKbCloseTooltip => '收起键盘';
  @override
  String get iosKbComboLockLabel => '组合键模式';
  @override
  String get iosKbModControl => 'Control';
  @override
  String get iosKbModShift => 'Shift';
  @override
  String get iosKbModOption => 'Option';
  @override
  String get iosKbModCommand => '⌘';
  @override
  String iosKbPageLabel(int page, int total) => '第 $page/$total 页';

  @override
  String get iosShortcutManageTooltip => '管理快捷按钮';
  @override
  String get iosShortcutPinTooltip => '钉选到主视口';
  @override
  String get iosShortcutUnpinTooltip => '取消钉选';
  @override
  String get iosShortcutPinnedToast => '已钉选快捷栏到主视口';
  @override
  String get iosShortcutUnpinnedToast => '已收起主视口快捷栏';
  @override
  String iosShortcutSentToast(String label) => '已发送 $label';

  @override
  String get iosShortcutActionCopy => '复制';
  @override
  String get iosShortcutActionPaste => '粘贴';
  @override
  String get iosShortcutActionNewline => '换行';
  @override
  String get iosShortcutActionUndo => '撤销';
  @override
  String get iosShortcutActionSelectAll => '全选';
  @override
  String get iosShortcutActionSave => '保存';

  @override
  String get iosShortcutTemplateAiChat => 'AI对话';
  @override
  String get iosShortcutTemplateInlineAi => '行内AI';
  @override
  String get iosShortcutTemplateSwitchApp => '切应用';
  @override
  String get iosShortcutTemplateTermInterrupt => '终端中断';
  @override
  String get iosShortcutTemplateDelete3x => '连删';
  @override
  String get iosShortcutTemplateTodo => '待办';
  @override
  String get iosShortcutTemplateEsc => 'Esc';
  @override
  String get iosShortcutTemplateTab => 'Tab';

  @override
  String get iosShortcutManagerTitle => '快捷按钮管理';
  @override
  String get iosShortcutManagerSubtitle => '拖拽排序或开关显示，即时同步至键盘坞与主视口快捷栏';
  @override
  String get iosShortcutManagerNewBtn => '+ 新建';
  @override
  String get iosShortcutManagerResetBtn => '恢复默认';
  @override
  String get iosShortcutManagerTemplatesTitle => '常用模板一键添加';
  @override
  String get iosShortcutManagerEmpty => '暂无快捷按钮，点击「+ 新建」或下方模板添加';
  @override
  String get iosShortcutManagerResetToast => '已恢复默认快捷按钮';
  @override
  String get iosShortcutManagerLimitToast => '最多可保存 24 个快捷按钮';
  @override
  String iosShortcutManagerAddedToast(String label) => '已添加快捷按钮「$label」';
  @override
  String iosShortcutManagerUpdatedToast(String label) => '已更新快捷按钮「$label」';
  @override
  String iosShortcutManagerDeletedToast(String label) => '已删除「$label」';
  @override
  String get iosShortcutManagerEditTooltip => '编辑';
  @override
  String get iosShortcutManagerDeleteTooltip => '删除';
  @override
  String iosShortcutSummaryRepeat(int count, String key) => '连按 $count 次 $key';
  @override
  String iosShortcutSummarySnippet(String text) => '输入 "$text"';
  @override
  String iosShortcutSummarySnippetWithSuffix(String text, String suffix) =>
      '输入 "$text" 后 $suffix';

  @override
  String get iosShortcutEditorCreateTitle => '新建快捷按钮';
  @override
  String get iosShortcutEditorEditTitle => '编辑快捷按钮';
  @override
  String get iosShortcutEditorPreviewLabel => '按钮预览';
  @override
  String get iosShortcutEditorNameLabel => '按钮名称（1–12 字，留空自动命名）';
  @override
  String get iosShortcutEditorNameHint => '如：换行 / 分割线 / 代码块';
  @override
  String get iosShortcutEditorModeCombo => '组合键 / 连按';
  @override
  String get iosShortcutEditorModeSnippet => '文本 / 符号短语';
  @override
  String get iosShortcutEditorModifiersLabel => '修饰键（0–3 枚，可不选）';
  @override
  String get iosShortcutEditorPrimaryKeyLabel => '主键（1 枚）';
  @override
  String get iosShortcutEditorRepeatLabel => '连按次数（1–10 次）';
  @override
  String get iosShortcutEditorSnippetTextLabel => '文本 / 符号内容（1–64 字符）';
  @override
  String get iosShortcutEditorSnippetTextHint => '如：``` 或 - [ ] ';
  @override
  String get iosShortcutEditorSuffixLabel => '发送后附加按键';
  @override
  String get iosShortcutEditorSuffixNone => '无';
  @override
  String get iosShortcutEditorSuffixEnter => '回车 ↵';
  @override
  String get iosShortcutEditorSuffixShiftEnter => '换行 ⇧↵';
  @override
  String get iosShortcutEditorTestSendBtn => '测试发送';
  @override
  String get iosShortcutEditorSaveBtn => '保存按钮';
  @override
  String get iosShortcutEditorValidationSnippetEmpty => '请输入 1–64 个字符的文本或符号';
  @override
  String get iosShortcutEditorValidationModifiers => '最多可同时选择 3 枚修饰键';
  @override
  String get iosShortcutEditorValidationLimit => '最多可保存 24 个快捷按钮';
  @override
  String get iosShortcutEditorTestSentToast => '已测试发送至远程 Mac';

  @override
  String get iosActionBackTooltip => '返回';
  @override
  String get iosActionCloseTooltip => '关闭';
  @override
  String get iosActionBannerPrivacyOff => '隐私防窥未开启 · 点击前往保护工位';
  @override
  String get iosActionBannerPrivacyOn => '工位防窥黑屏保护中';
  @override
  String get iosActionTileExit => '退出远控';
  @override
  String get iosActionTileRotate => '旋转屏幕';
  @override
  String get iosActionTileSound => '声音';
  @override
  String get iosActionTileViewOnly => '仅观看';
  @override
  String get iosActionTilePip => '小窗';
  @override
  String get iosActionTileShortcutStrip => '快捷栏';
  @override
  String get iosActionTileVirtualDisplay => '虚拟屏';
  @override
  String get iosActionControlsSectionTitle => '操作';
  @override
  String get iosActionTouchDirect => '屏幕触控';
  @override
  String get iosActionTouchPointer => '鼠标指针';
  @override
  String get iosActionShowMouseButtonsTitle => '显示鼠标按键';
  @override
  String get iosActionShowMouseButtonsSubtitle => '在画布展示悬浮左右中键与滚轮条';
  @override
  String get iosActionPointerSensitivityTitle => '指针灵敏度';
  @override
  String get iosActionCursorSizeTitle => '指针大小';
  @override
  String get iosActionCursorSizeSmall => '小';
  @override
  String get iosActionCursorSizeMedium => '标准';
  @override
  String get iosActionCursorSizeLarge => '大';
  @override
  String get iosActionGroupQuality => '画质';
  @override
  String get iosActionGroupDisplay => '屏幕';
  @override
  String get iosActionGroupPeripherals => '外设';
  @override
  String get iosActionGroupSecurity => '安全';
  @override
  String get iosActionGroupTools => '工具';
  @override
  String get iosActionGroupMore => '更多';
  @override
  String iosActionSummaryDisplayNative(int number, String resolution) =>
      '屏 $number · 原生 $resolution';
  @override
  String iosActionSummaryDisplayNumberOnly(int number) => '屏 $number · 原生分辨率';
  @override
  String get iosActionSummaryClipboardOn => '剪贴板已开';
  @override
  String get iosActionSummaryClipboardOff => '剪贴板已关';
  @override
  String get iosActionSummaryPrivacyOn => '保护中';
  @override
  String get iosActionSummaryPrivacyOff => '隐私屏关';
  @override
  String get iosActionSummaryTools => '端口 / 文件 / 终端';
  @override
  String get iosActionDisplayNativeTitle => '保持远端原生显示';
  @override
  String get iosActionDisplayNativeSubtitle => '在当前设备自适应缩放画面';
  @override
  String get iosActionDisplaySwitchSection => '多屏切换';
  @override
  String get iosActionDisplayLocalScaleSection => '本地视图缩放';
  @override
  String get iosActionDisplayResetZoomBtn => '重置缩放';
  @override
  String get iosActionDisplayAdvancedTitle => '临时调整远端分辨率';
  @override
  String get iosActionDisplayAdvancedDisclaimer => '点选下方尺寸将临时切换远端屏幕分辨率';
  @override
  String get iosActionScrollDirectionTitle => '滚轮与双指滚动方向';
  @override
  String get iosActionScrollNatural => '自然滚动';
  @override
  String get iosActionScrollTraditional => '传统滚动';
  @override
  String get iosActionToolsPortForwardSubtitle => '映射本机 127.0.0.1 并在应用内预览网页';
  @override
  String get iosActionToolsFileTransferSubtitle => 'Mac 与 iPhone 双向文件与相册传输';
  @override
  String get iosActionToolsTerminalSubtitle => '打开远程命令行终端';
  @override
  String get iosActionToolsShortcutsSubtitle =>
      '自定义 ⌘C / ⌘V / ⇧↵ / --- 等一键快捷按钮';
  @override
  String get iosActionToolsLongPromptTitle => '长文本与语音输入';
  @override
  String get iosActionToolsLongPromptSubtitle => '支持语音听写与多行内容快速发送';
  @override
  String get iosLongPromptTitle => '长文本与语音输入';
  @override
  String get iosLongPromptSubtitle => '支持原生键盘听写与多行编辑，可直输或粘贴发送';
  @override
  String get iosLongPromptHint => '输入或语音听写要发送的内容…';
  @override
  String get iosLongPromptClearBtn => '清空';
  @override
  String get iosLongPromptModeType => '直输';
  @override
  String get iosLongPromptModePaste => '剪贴板 ⌘V';
  @override
  String get iosActionMoreSignalBadgeTitle => '左上角网络信号徽章';
  @override
  String get iosActionMoreSignalBadgeSubtitle => '点击可随时查看实时延迟与连接状态';
  @override
  String get iosActionMoreShortcutInKbTitle => '键盘坞内置快捷按钮条';
  @override
  String get iosActionMoreShortcutInKbSubtitle => '在输入法与电脑键盘上方显示一键快捷按钮';
  @override
  String get iosActionMoreShortcutPinnedTitle => '主视口钉选快捷按钮条';
  @override
  String get iosActionMoreShortcutPinnedSubtitle => '在底部 4 槽位栏上方常驻快捷条，无需打开键盘';
  @override
  String get iosActionMoreGesturesTitle => '触控与浮键手势速查';
  @override
  String get iosActionGestureSingleFinger =>
      '单指滑动 / 轻点：移动光标或点击；单指长按震动后滑动：拖选文字或窗口';
  @override
  String get iosActionGestureTwoFingerScroll =>
      '双指长按震动后滑动：上下左右平滑滚动；双指轻点：右键';
  @override
  String get iosActionGesturePinchZoom =>
      '双指捏合 / 拖动：缩放与平移画面；双指双击：重置缩放';
  @override
  String get iosActionGestureHoldLeftDrag =>
      '按住悬浮左键 + 另一指滑动：轻松拖选代码或窗口；右侧滚轮条可单手滚动';
  @override
  String get iosActionGestureThreeFingerSwipe =>
      '三指左 / 右轻扫：切换桌面空间；上 / 下轻扫：展开或收起横屏底栏';
  @override
  String get iosExitRemoteConfirmTitle => '退出远程控制';
  @override
  String get iosExitRemoteConfirmBody => '确定断开与这台电脑的远程连接并返回设备列表？';
  @override
  String get iosDiagOverviewFps => '帧率';
  @override
  String get iosActionViewOnlyToastOn => '已开启仅观看模式（防误触）';
  @override
  String get iosActionViewOnlyToastOff => '已恢复远程操控';

  @override
  String get iosNavMe => '我的';
  @override
  String get iosNavRemoteHelp => '远程帮助';
  @override
  String get iosHeroEnterBtn => '进入';
  @override
  String get iosHeroPrimaryMacTag => '主力 Mac';
  @override
  String iosHeaderOnlinePill(int count) => '$count 在线';
  @override
  String get iosHeaderAllOfflinePill => '全部离线';
  @override
  String get iosHeroLastUsedSubtitle => '上次使用 · 点击卡片看全部工具';
  @override
  String get iosHeroPrimarySubtitle => '主力设备 · 点击卡片看全部工具';
  @override
  String get iosCardTapToEnter => '点按进入';
  @override
  String get iosStatusControlledPill => '被控中';
  @override
  String iosCardControlledByShort(String controller) => '$controller控制中';
  @override
  String iosCardControlledCountShort(int count) => '$count 台控制中';
  @override
  String get iosCardDisconnectShort => '断开';
  @override
  String get iosOtherOnlineDevicesTitle => '其他在线 Mac';
  @override
  String get iosOfflineDevicesTitle => '离线设备';
  @override
  String get iosDetailEnterDesktopBtn => '进入远程桌面';
  @override
  String get iosDetailMoreToolsTitle => '更多工具';
  @override
  String get iosDetailMoreToolsSubtitle => '常用开发与设备操作';
  @override
  String get iosDetailCopyIdAction => '复制设备 ID';
  @override
  String get iosDetailCopiedIdToast => '已复制设备 ID';
  @override
  String get iosDetailDeviceInfoTitle => '设备信息';
  @override
  String get iosDetailBackTooltip => '返回';
  @override
  String get iosDetailMoreMenuTooltip => '更多选项';
  @override
  String get iosRemoteHelpPassCodePill => '口令码';
  @override
  String get iosRemoteHelpModeDesktop => '远程桌面';
  @override
  String get iosRemoteHelpModeFile => '文件';
  @override
  String get iosRemoteHelpModeTerminal => '终端';
  @override
  String get iosRemoteHelpModePort => '端口';
  @override
  String get iosRemoteHelpSubtitle => '输入对方 9 位设备 ID，选择连接模式发起协助';
  @override
  String get iosRemoteHelpRecentTitle => '最近协助';
  @override
  String get iosRemoteHelpRecentEmpty => '暂无最近协助记录';
  @override
  String get iosMeSignedInDevicesCardTitle => '已登录设备';
  @override
  String iosMeSignedInDevicesCount(int bound, int max) => '$bound/$max 台';
  @override
  String get iosMeSignedInDevicesSignedOut => '未登录';
  @override
  String get iosMePermissionsCardTitle => '系统权限';
  @override
  String get iosMePermissionsReady => '已就绪';
  @override
  String get iosMeFeedbackTitle => '联系与反馈';
  @override
  String get iosMeFeedbackSubtitle => '问题反馈与使用建议';
}

mixin VibeIosStringsEn implements VibeIosStrings {
  @override
  String get iosAccountAvatarTooltip => 'Account & Sign In';
  @override
  String get iosGatewayConnected => 'Connected';
  @override
  String get iosGatewayConnecting => 'Connecting';
  @override
  String get iosGatewayOffline => 'Offline';
  @override
  String iosOnlineDevicesCount(int online, int total) =>
      '$online online · $total total';
  @override
  String get iosSignInBannerTitle => 'Sign in to sync all your Macs';
  @override
  String get iosSignInBannerSubtitle =>
      'Use SMS verification or an exclusive access pass for instant sign-in';
  @override
  String get iosSignInBannerCta => 'Sign In';
  @override
  String get iosPassCodeQuickEntry => 'Access Pass';
  @override
  String get iosQuickConnectTitle => 'Remote Assist';
  @override
  String get iosQuickConnectPlaceholder => 'Enter 9-digit device ID, e.g. 123 456 789';
  @override
  String get iosQuickConnectButton => 'Connect';
  @override
  String get iosQuickConnectInvalidId => 'Please enter a valid device ID';

  @override
  String get iosAuthDeviceNameDefault => 'My iPhone';
  @override
  String get iosAuthOnboardingSubtitle =>
      'Give your account and this device a friendly name';
  @override
  String get iosAuthOnboardingDeviceLabel => 'Device Name';
  @override
  String get iosAuthOnboardingDeviceHint => 'e.g. Personal iPhone / iPad Pro';
  @override
  String get iosAuthOtpAutoFillHint => 'Supports iOS SMS AutoFill';
  @override
  String iosPassDialogCodeMaskedLabel(String maskedCode) => 'Pass $maskedCode';
  @override
  String get iosPassDialogPasteBtn => 'Paste';
  @override
  String get iosAccountRevokeOthersBtn => 'Sign Out Other Devices';
  @override
  String get iosAccountRevokeOthersConfirmBody =>
      'All other signed-in devices will be signed out immediately. Continue?';
  @override
  String get iosAccountSignOutConfirmTitle => 'Sign Out';
  @override
  String get iosAccountSignOutConfirmBody =>
      'Device sync will pause until you sign in again.';

  @override
  String get iosSettingsSubtitle => 'Appearance, language & account preferences';
  @override
  String get iosSettingsAccountSignedOutTitle => 'Not signed in';
  @override
  String get iosSettingsAccountSignedOutSubtitle =>
      'Sign in to sync your Macs and connect without passwords';
  @override
  String get iosSettingsAccountManageBtn => 'Manage';
  @override
  String get iosSettingsAccountSignInBtn => 'Sign In / Pass';
  @override
  String get iosSettingsLocalNetworkTitle => 'System Permissions';
  @override
  String get iosSettingsLocalNetworkDesc =>
      'Manage Local Network and app permissions in iOS Settings';
  @override
  String get iosSettingsLocalNetworkBtn => 'Settings';
  @override
  String get iosSettingsAboutTitle => 'About VibeRemote';
  @override
  String iosSettingsVersionLabel(String version) => 'Version $version';

  @override
  String get iosRemoteVirtualSheetTitle => 'Mac Virtual Displays';
  @override
  String get iosRemoteVirtualSheetSubtitle =>
      'Create HiDPI virtual screens on your remote Mac (auto-cleaned on disconnect)';

  @override
  String get iosCcHiDpiAutoBestTag => 'Auto Best';
  @override
  String get iosCcPipUnsupportedBadge => 'Unavailable';
  @override
  String get iosCcPipAutoStartTitle => 'Auto PiP in Background';
  @override
  String get iosCcPipAutoStartSubtitle =>
      'Automatically enter PiP when switching away during a session';
  @override
  String get iosPipActiveToast =>
      'Picture in Picture active — keep watching in background';
  @override
  String get iosPipRestoredToast =>
      'Returned to remote desktop from Picture in Picture';
  @override
  String get iosPipUnsupportedToast =>
      'Picture in Picture is unavailable on this device or disabled in iOS Settings';
  @override
  String get iosPipNotReadyToast =>
      'Picture in Picture is not ready yet — wait for video and retry';
  @override
  String get iosPipFailedToast =>
      'Failed to start Picture in Picture, please retry';
  @override
  String get iosPipAutoStartEnabledToast => 'Auto Picture in Picture enabled';
  @override
  String get iosPipAutoStartDisabledToast => 'Auto Picture in Picture disabled';
  @override
  String get iosCcOrientationAuto => 'Auto';
  @override
  String get iosCcOrientationLandscape => 'Landscape';
  @override
  String get iosCcOrientationPortrait => 'Portrait';
  @override
  String get iosQualityPresetBalancedSubtitle =>
      'Smooth and clear for everyday work';
  @override
  String get iosQualityPresetCodeSubtitle =>
      'Sharper text and code edges for close reading';
  @override
  String get iosQualityPresetLowSubtitle =>
      'Saves data on cellular or slower networks';
  @override
  String get iosQualityFps120Hint =>
      'Enabled automatically on high-refresh displays under stable networks; falls back to 60 fps when congested';
  @override
  String get iosQualityFps120CodeClarityHint =>
      '120 fps is unavailable in Code Clarity mode; switch to Balanced to enable';
  @override
  String get iosCcAutoClipboardSyncTitle => 'Auto-Sync on Return';
  @override
  String get iosCcAutoClipboardSyncSubtitle =>
      'Automatically sync copied text or screenshots when returning';
  @override
  String get iosCcPasteToRemoteBtn => 'Paste Phone Clipboard to Mac';
  @override
  String get iosCcPasteToRemoteSubtitle =>
      'Sync phone clipboard and paste at the Mac cursor';
  @override
  String get iosCcSyncClipboardOnlyBtn => 'Sync to Mac Clipboard Only';
  @override
  String get iosCcClipboardSettingsTip =>
      'Tip: Set "Paste from Other Apps" to "Allow" in iOS Settings for automatic sync without prompts.';
  @override
  String get iosCcClipboardOpenSettingsBtn => 'Open iOS Settings';
  @override
  String get iosCcAutoClipboardSyncedToast => 'Synced clipboard to Mac';
  @override
  String get iosCcPasteToRemotePastedToast => 'Pasted to remote Mac';
  @override
  String get iosCcPasteToRemoteSentTextToast =>
      'Synced clipboard text to Mac';
  @override
  String get iosCcPasteToRemoteSentImageToast =>
      'Synced clipboard image to Mac';
  @override
  String get iosCcPasteToRemoteEmptyToast => 'Local clipboard is empty';
  @override
  String get iosCcPasteToRemoteFailedToast =>
      'Failed to send clipboard, please retry';
  @override
  String get iosCcClipboardDeniedToast =>
      'Paste access denied. Allow "Paste from Other Apps" in iOS Settings';
  @override
  String get iosCcClipboardDeniedHintToast =>
      'Phone clipboard not read. Allow pasting in iOS Settings';
  @override
  String get iosCcClipboardImageTooLargeToast =>
      'Image is too large. Please send it via File Transfer';
  @override
  String get iosCcClipboardTextTooLargeToast =>
      'Clipboard text exceeds the transfer limit';
  @override
  String get iosCcExternalPeripheralsHintTitle => 'External Peripherals';
  @override
  String get iosCcLockScreenNowBtn => 'Lock Screen Now';
  @override
  String get iosCcLockScreenNowToast => 'Sent lock screen command to remote Mac';
  @override
  String get iosCcDiagnosticsTile => 'Connection Status';
  @override
  String get iosCcDiagnosticsSubtitle => 'View live latency, frame rate & route';
  @override
  String get iosDiagSheetTitle => 'Connection Status';
  @override
  String get iosDiagConnectionSection => 'Current Connection';
  @override
  String get iosDiagRouteLabel => 'Route';
  @override
  String get iosDiagRouteDirect => 'Direct';
  @override
  String get iosDiagRouteRelay => 'Relay';
  @override
  String get iosDiagActionsSection => 'Actions';
  @override
  String get iosDiagRetryDirectBtn => 'Retry Direct';
  @override
  String get iosDiagForceRelayTitle => 'Use Relay for This Session';
  @override
  String get iosDiagForceRelaySubtitle =>
      'Switch to relay temporarily if direct connection fluctuates';
  @override
  String get iosDiagCopyReportBtn => 'Copy Support Report';
  @override
  String get iosDiagCopiedReportBtn => 'Support Report Copied';

  @override
  String get iosExternalInputBadge => 'External Input';
  @override
  String get iosExternalKeyboardOnlyBadge => 'Ext Keyboard';
  @override
  String get iosExternalInputStatusBoth =>
      'External keyboard & mouse active; conflicting touch gestures paused';
  @override
  String get iosExternalInputStatusKeyboard =>
      'External keyboard active; modifiers pass through & virtual bar auto-hidden';
  @override
  String get iosExternalInputStatusMouse =>
      'External mouse/trackpad active; pointer & scroll pass through';
  @override
  String get iosExternalInputStatusNone =>
      'No external Bluetooth/Magic Keyboard detected; using touch controls';

  @override
  String get iosPromptSendBtn => 'Send';
  @override
  String get iosPromptSendEnterBtn => 'Send↵';
  @override
  String get iosPromptSentToast => 'Sent to remote input';
  @override
  String get iosPromptSentEnterToast => 'Sent & pressed Enter';
  @override
  String get iosPromptSentViaClipboardToast =>
      'Pasted prompt to remote via clipboard';
  @override
  String get iosPromptEmptyToast => 'Enter text to send';
  @override
  String get iosPromptViewOnlyToast => 'View-only mode: input disabled';
  @override
  String get iosPromptFailedToast =>
      'Failed to send prompt; check keyboard/clipboard permissions';
  @override
  String iosPromptComboSentToast(String label) => 'Sent $label';
  @override
  String get iosTouchZoomResetToast => 'Zoom reset to fit';

  @override
  String get iosComboEditorTitle => 'Custom Dev Combos';
  @override
  String get iosComboEditorSubtitle =>
      'Combine 2–4 keys (1–3 modifiers + 1 key) for the bottom dev bar';
  @override
  String get iosComboEditorNameLabel => 'Label (optional, auto-generated)';
  @override
  String get iosComboEditorNameHint => 'e.g. Cmd Palette / Run Tests';
  @override
  String get iosComboEditorModifiersLabel => 'Modifiers (pick 1–3)';
  @override
  String get iosComboEditorPrimaryKeyLabel => 'Primary Key (pick 1)';
  @override
  String get iosComboEditorAddBtn => 'Add Combo';
  @override
  String get iosComboEditorSavedSection => 'Saved Custom Combos';
  @override
  String get iosComboEditorEmptySaved =>
      'No custom combos yet. Build a 2–4 key shortcut above.';
  @override
  String get iosComboEditorResetBtn => 'Restore Defaults';
  @override
  String get iosComboEditorValidationKeyCount =>
      'Select 1–3 modifiers and 1 primary key (2–4 keys total)';
  @override
  String get iosComboEditorValidationDuplicate =>
      'This shortcut already exists';
  @override
  String get iosComboEditorValidationLimit =>
      'Up to 24 custom combos allowed';
  @override
  String iosComboEditorAddedToast(String label) => 'Added shortcut $label';
  @override
  String get iosComboEditorResetToast => 'Restored default combos';

  @override
  String get iosPfSheetTitle => 'Port Forwarding';
  @override
  String iosPfSheetSubtitle(String deviceTitle) =>
      '$deviceTitle · In-App Safari H5';
  @override
  String get iosPfOpenInSafariBtn => 'Preview';
  @override
  String get iosPfEnableAndPreviewBtn => 'Start & Open';
  @override
  String get iosPfInAppSafariBannerTitle => 'In-App Browser Preview';
  @override
  String get iosPfInAppSafariBannerSubtitle =>
      'Preview local 127.0.0.1 services without leaving the app';
  @override
  String get iosPfSafariBlockedUrlToast =>
      'Only local 127.0.0.1 ports or HTTPS links are allowed';
  @override
  String get iosPfSafariOpenFailedToast =>
      'Could not open in-app preview';
  @override
  String get iosPfLoopbackSecurityNote =>
      'Bound strictly to local 127.0.0.1 on an independent tunnel';

  @override
  String get iosFtSegmentRemote => 'Remote Mac';
  @override
  String get iosFtSegmentLocal => 'On iPhone';
  @override
  String get iosFtUploadFilesBtn => 'Files';
  @override
  String get iosFtUploadPhotosBtn => 'Photos';
  @override
  String get iosFtImportFilesBtn => 'Import Files';
  @override
  String get iosFtImportPhotosBtn => 'Import Photos';
  @override
  String get iosFtDownloadBtn => 'Download';
  @override
  String get iosFtUploadToRemoteBtn => 'Upload';
  @override
  String get iosFtShareSaveBtn => 'Share / Save';
  @override
  String get iosFtShareFailedToast => 'Could not open system share sheet';
  @override
  String get iosFtPickFailedToast => 'Failed to import selected items';
  @override
  String iosFtQueuedTransferToast(int count) =>
      'Queued $count item(s) for transfer';
  @override
  String iosFtImportedLocalToast(int count) =>
      'Imported $count item(s) to local folder';
  @override
  String iosFtSelectedCount(int count) => '$count selected';
  @override
  String get iosFtEmptyDirTitle => 'Empty Folder';
  @override
  String get iosFtEmptyDirSubtitle =>
      'Import from iOS Files / Photos or create a new folder above';
  @override
  String get iosFtQueueTitle => 'Transfer & Resume Queue';
  @override
  String iosFtQueueSummaryActive(int active, String speed) =>
      '$active active · $speed';
  @override
  String iosFtQueueSummaryPaused(int paused) => '$paused resumable';
  @override
  String iosFtQueueSummaryDone(int done) => '$done transfer(s) complete';
  @override
  String get iosFtQueueResumeBtn => 'Resume';
  @override
  String get iosFtQueueCancelBtn => 'Cancel';
  @override
  String get iosFtQueueClearDoneBtn => 'Clear Done';
  @override
  String get iosFtQueueStatusRunning => 'Transferring';
  @override
  String get iosFtQueueStatusPaused => 'Paused · Resumable';
  @override
  String get iosFtQueueStatusDone => 'Completed';
  @override
  String get iosFtQueueStatusError => 'Failed';
  @override
  String get iosFtDirectionUpload => 'Upload';
  @override
  String get iosFtDirectionDownload => 'Download';
  @override
  String get iosFtNewFolderBtn => 'New Folder';
  @override
  String get iosFtShowHiddenBtn => 'Show Hidden Files';
  @override
  String get iosFtSortMenuTitle => 'Sort By';
  @override
  String get iosFtMultiSelectBtn => 'Multi Select';
  @override
  String get iosFtExitSelectBtn => 'Done';
  @override
  String get iosFtDeleteBtn => 'Delete';
  @override
  String get iosFtRenameBtn => 'Rename';
  @override
  String get iosFtRefreshTooltip => 'Refresh directory';
  @override
  String get iosFtParentDirTooltip => 'Parent directory';
  @override
  String get iosFtMoreTooltip => 'More actions';
  @override
  String get iosFtBackTooltip => 'Close file transfer';

  @override
  String get iosTermHeaderTag => 'Terminal';
  @override
  String get iosTermBackTooltip => 'Close terminal';
  @override
  String get iosTermPasteTooltip => 'Paste clipboard';
  @override
  String get iosTermToggleExtraKeysTooltip => 'Toggle extra keys bar';
  @override
  String get iosTermExpandMoreKeysTooltip => 'Expand extra keys';
  @override
  String get iosTermCollapseMoreKeysTooltip => 'Collapse extra keys';
  @override
  String get iosTermClipboardPastedToast => 'Pasted to terminal';
  @override
  String get iosTermClipboardEmptyToast => 'Clipboard is empty';

  @override
  String get iosBottomSpaceSwitch => 'Spaces';
  @override
  String get iosBottomSpacePrevTooltip => 'Previous Space';
  @override
  String get iosBottomSpaceNextTooltip => 'Next Space';
  @override
  String get iosBottomMissionControl => 'Windows';
  @override
  String get iosBottomShowDesktop => 'Desktop';
  @override
  String get iosBottomKeyboard => 'Keyboard';
  @override
  String get iosBottomActions => 'Actions';
  @override
  String get iosBottomCollapseTooltip => 'Hide toolbar';
  @override
  String get iosBottomExpandTooltip => 'Show toolbar';
  @override
  String get iosSignalBadgeTooltip => 'View connection status';
  @override
  String get iosSignalBadgeGoodLabel => 'Link excellent';
  @override
  String get iosSignalBadgeMediumLabel => 'Relay or elevated latency';
  @override
  String get iosSignalBadgePoorLabel => 'High latency link';
  @override
  String get iosSignalBadgeReconnectingLabel => 'Reconnecting';
  @override
  String get iosFloatingMouseLeftLabel => 'Left mouse button (hold to drag)';
  @override
  String get iosFloatingMouseRightLabel => 'Right mouse button';
  @override
  String get iosFloatingMouseMiddleLabel => 'Middle mouse button';
  @override
  String get iosFloatingScrollRailLabel => 'Vertical scroll rail';
  @override
  String get iosFloatingScrollUpLabel => 'Scroll up';
  @override
  String get iosFloatingScrollDownLabel => 'Scroll down';
  @override
  String get iosExitRemoteBtn => 'Exit Remote';
  @override
  String get iosDismissKeyboardTooltip => 'Hide keyboard';

  @override
  String get iosKbTabIme => 'IME';
  @override
  String get iosKbTabVirtual => 'Mac Keyboard';
  @override
  String get iosKbCloseTooltip => 'Close Keyboard';
  @override
  String get iosKbComboLockLabel => 'Combo Lock';
  @override
  String get iosKbModControl => 'Control';
  @override
  String get iosKbModShift => 'Shift';
  @override
  String get iosKbModOption => 'Option';
  @override
  String get iosKbModCommand => '⌘';
  @override
  String iosKbPageLabel(int page, int total) => 'Page $page/$total';

  @override
  String get iosShortcutManageTooltip => 'Manage Shortcuts';
  @override
  String get iosShortcutPinTooltip => 'Pin to Viewport';
  @override
  String get iosShortcutUnpinTooltip => 'Unpin';
  @override
  String get iosShortcutPinnedToast => 'Quick shortcuts pinned to viewport';
  @override
  String get iosShortcutUnpinnedToast => 'Quick shortcuts unpinned';
  @override
  String iosShortcutSentToast(String label) => 'Sent $label';

  @override
  String get iosShortcutActionCopy => 'Copy';
  @override
  String get iosShortcutActionPaste => 'Paste';
  @override
  String get iosShortcutActionNewline => 'Newline';
  @override
  String get iosShortcutActionUndo => 'Undo';
  @override
  String get iosShortcutActionSelectAll => 'Select All';
  @override
  String get iosShortcutActionSave => 'Save';

  @override
  String get iosShortcutTemplateAiChat => 'AI Chat';
  @override
  String get iosShortcutTemplateInlineAi => 'Inline AI';
  @override
  String get iosShortcutTemplateSwitchApp => 'Switch App';
  @override
  String get iosShortcutTemplateTermInterrupt => 'Interrupt';
  @override
  String get iosShortcutTemplateDelete3x => 'Del 3×';
  @override
  String get iosShortcutTemplateTodo => 'Todo';
  @override
  String get iosShortcutTemplateEsc => 'Esc';
  @override
  String get iosShortcutTemplateTab => 'Tab';

  @override
  String get iosShortcutManagerTitle => 'Manage Quick Shortcuts';
  @override
  String get iosShortcutManagerSubtitle =>
      'Drag to reorder or toggle visibility in keyboard dock & pinned strip';
  @override
  String get iosShortcutManagerNewBtn => '+ New';
  @override
  String get iosShortcutManagerResetBtn => 'Reset Defaults';
  @override
  String get iosShortcutManagerTemplatesTitle => 'Quick Templates';
  @override
  String get iosShortcutManagerEmpty =>
      'No shortcuts yet. Tap "+ New" or a template below.';
  @override
  String get iosShortcutManagerResetToast => 'Restored default shortcuts';
  @override
  String get iosShortcutManagerLimitToast =>
      'Up to 24 quick shortcuts allowed';
  @override
  String iosShortcutManagerAddedToast(String label) =>
      'Added shortcut "$label"';
  @override
  String iosShortcutManagerUpdatedToast(String label) =>
      'Updated shortcut "$label"';
  @override
  String iosShortcutManagerDeletedToast(String label) => 'Deleted "$label"';
  @override
  String get iosShortcutManagerEditTooltip => 'Edit';
  @override
  String get iosShortcutManagerDeleteTooltip => 'Delete';
  @override
  String iosShortcutSummaryRepeat(int count, String key) =>
      'Repeat $count× $key';
  @override
  String iosShortcutSummarySnippet(String text) => 'Type "$text"';
  @override
  String iosShortcutSummarySnippetWithSuffix(String text, String suffix) =>
      'Type "$text" + $suffix';

  @override
  String get iosShortcutEditorCreateTitle => 'New Quick Shortcut';
  @override
  String get iosShortcutEditorEditTitle => 'Edit Quick Shortcut';
  @override
  String get iosShortcutEditorPreviewLabel => 'Preview';
  @override
  String get iosShortcutEditorNameLabel => 'Label (1–12 chars, auto if empty)';
  @override
  String get iosShortcutEditorNameHint => 'e.g. Newline / Divider / Code';
  @override
  String get iosShortcutEditorModeCombo => 'Combo / Repeat';
  @override
  String get iosShortcutEditorModeSnippet => 'Text / Snippet';
  @override
  String get iosShortcutEditorModifiersLabel => 'Modifiers (0–3, optional)';
  @override
  String get iosShortcutEditorPrimaryKeyLabel => 'Primary Key (1)';
  @override
  String get iosShortcutEditorRepeatLabel => 'Repeat Count (1–10×)';
  @override
  String get iosShortcutEditorSnippetTextLabel => 'Text / Symbols (1–64 chars)';
  @override
  String get iosShortcutEditorSnippetTextHint => 'e.g. ``` or - [ ] ';
  @override
  String get iosShortcutEditorSuffixLabel => 'Trailing Key';
  @override
  String get iosShortcutEditorSuffixNone => 'None';
  @override
  String get iosShortcutEditorSuffixEnter => 'Enter ↵';
  @override
  String get iosShortcutEditorSuffixShiftEnter => 'Newline ⇧↵';
  @override
  String get iosShortcutEditorTestSendBtn => 'Test Send';
  @override
  String get iosShortcutEditorSaveBtn => 'Save';
  @override
  String get iosShortcutEditorValidationSnippetEmpty =>
      'Enter 1–64 characters of text or symbols';
  @override
  String get iosShortcutEditorValidationModifiers =>
      'Select at most 3 modifiers';
  @override
  String get iosShortcutEditorValidationLimit =>
      'Up to 24 quick shortcuts allowed';
  @override
  String get iosShortcutEditorTestSentToast => 'Test sent to remote Mac';

  @override
  String get iosActionBackTooltip => 'Back';
  @override
  String get iosActionCloseTooltip => 'Close';
  @override
  String get iosActionBannerPrivacyOff =>
      'Privacy screen off · Tap to protect desk';
  @override
  String get iosActionBannerPrivacyOn => 'Privacy screen shielding desk';
  @override
  String get iosActionTileExit => 'Exit';
  @override
  String get iosActionTileRotate => 'Rotate';
  @override
  String get iosActionTileSound => 'Sound';
  @override
  String get iosActionTileViewOnly => 'View Only';
  @override
  String get iosActionTilePip => 'PiP';
  @override
  String get iosActionTileShortcutStrip => 'Shortcuts';
  @override
  String get iosActionTileVirtualDisplay => 'Virtual';
  @override
  String get iosActionControlsSectionTitle => 'Controls';
  @override
  String get iosActionTouchDirect => 'Touch';
  @override
  String get iosActionTouchPointer => 'Pointer';
  @override
  String get iosActionShowMouseButtonsTitle => 'Show Mouse Buttons';
  @override
  String get iosActionShowMouseButtonsSubtitle =>
      'Show floating left/right/middle keys & scroll rail';
  @override
  String get iosActionPointerSensitivityTitle => 'Pointer Sensitivity';
  @override
  String get iosActionCursorSizeTitle => 'Pointer Size';
  @override
  String get iosActionCursorSizeSmall => 'Small';
  @override
  String get iosActionCursorSizeMedium => 'Standard';
  @override
  String get iosActionCursorSizeLarge => 'Large';
  @override
  String get iosActionGroupQuality => 'Quality';
  @override
  String get iosActionGroupDisplay => 'Display';
  @override
  String get iosActionGroupPeripherals => 'Peripherals';
  @override
  String get iosActionGroupSecurity => 'Security';
  @override
  String get iosActionGroupTools => 'Tools';
  @override
  String get iosActionGroupMore => 'More';
  @override
  String iosActionSummaryDisplayNative(int number, String resolution) =>
      'Screen $number · Native $resolution';
  @override
  String iosActionSummaryDisplayNumberOnly(int number) =>
      'Screen $number · Native';
  @override
  String get iosActionSummaryClipboardOn => 'Clipboard On';
  @override
  String get iosActionSummaryClipboardOff => 'Clipboard Off';
  @override
  String get iosActionSummaryPrivacyOn => 'Shielded';
  @override
  String get iosActionSummaryPrivacyOff => 'Privacy Off';
  @override
  String get iosActionSummaryTools => 'Ports / Files / Term';
  @override
  String get iosActionDisplayNativeTitle => 'Native Remote Resolution';
  @override
  String get iosActionDisplayNativeSubtitle =>
      'Scales smoothly to fit this screen';
  @override
  String get iosActionDisplaySwitchSection => 'Displays';
  @override
  String get iosActionDisplayLocalScaleSection => 'Local View Scale';
  @override
  String get iosActionDisplayResetZoomBtn => 'Reset Zoom';
  @override
  String get iosActionDisplayAdvancedTitle => 'Temporary Remote Resolution';
  @override
  String get iosActionDisplayAdvancedDisclaimer =>
      'Tap a size below to temporarily change the remote screen resolution';
  @override
  String get iosActionScrollDirectionTitle => 'Scroll Direction';
  @override
  String get iosActionScrollNatural => 'Natural';
  @override
  String get iosActionScrollTraditional => 'Classic';
  @override
  String get iosActionToolsPortForwardSubtitle =>
      'Map 127.0.0.1 & preview web pages in-app';
  @override
  String get iosActionToolsFileTransferSubtitle =>
      'Bidirectional files & photos transfer';
  @override
  String get iosActionToolsTerminalSubtitle =>
      'Open remote command-line terminal';
  @override
  String get iosActionToolsShortcutsSubtitle =>
      'Customize ⌘C / ⌘V / ⇧↵ / --- quick buttons';
  @override
  String get iosActionToolsLongPromptTitle => 'Long Text & Dictation';
  @override
  String get iosActionToolsLongPromptSubtitle =>
      'Dictate or edit multi-line text before sending';
  @override
  String get iosLongPromptTitle => 'Long Text & Dictation';
  @override
  String get iosLongPromptSubtitle =>
      'Dictate or edit multi-line text and send to your Mac';
  @override
  String get iosLongPromptHint => 'Dictate or type text to send…';
  @override
  String get iosLongPromptClearBtn => 'Clear';
  @override
  String get iosLongPromptModeType => 'Type';
  @override
  String get iosLongPromptModePaste => 'Clipboard ⌘V';
  @override
  String get iosActionMoreSignalBadgeTitle => 'Top-Left Signal Badge';
  @override
  String get iosActionMoreSignalBadgeSubtitle =>
      'Tap anytime to view live latency & connection status';
  @override
  String get iosActionMoreShortcutInKbTitle => 'Shortcuts Strip in Keyboard';
  @override
  String get iosActionMoreShortcutInKbSubtitle =>
      'Show quick shortcut pills inside keyboard dock';
  @override
  String get iosActionMoreShortcutPinnedTitle => 'Pin Shortcuts to Viewport';
  @override
  String get iosActionMoreShortcutPinnedSubtitle =>
      'Keep shortcut pills docked above bottom bar';
  @override
  String get iosActionMoreGesturesTitle => 'Touch & Mouse Gestures';
  @override
  String get iosActionGestureSingleFinger =>
      '1-finger drag / tap: Move or click; hold until buzz + drag: Select text or move window';
  @override
  String get iosActionGestureTwoFingerScroll =>
      '2-finger hold until buzz + drag: Smooth 2D scroll; 2-finger tap: Right-click';
  @override
  String get iosActionGesturePinchZoom =>
      '2-finger pinch / drag: Zoom & pan view; 2-finger double-tap: Reset zoom';
  @override
  String get iosActionGestureHoldLeftDrag =>
      'Hold floating Left + drag: Select text or drag window; use right rail for 1-hand scroll';
  @override
  String get iosActionGestureThreeFingerSwipe =>
      '3-finger swipe left/right: Switch Spaces; swipe up/down: Toggle landscape bar';
  @override
  String get iosExitRemoteConfirmTitle => 'Exit Remote Session';
  @override
  String get iosExitRemoteConfirmBody =>
      'Disconnect from this remote computer and return to your devices?';
  @override
  String get iosDiagOverviewFps => 'FPS';
  @override
  String get iosActionViewOnlyToastOn => 'View-Only mode enabled';
  @override
  String get iosActionViewOnlyToastOff => 'Interactive control restored';

  @override
  String get iosNavMe => 'Me';
  @override
  String get iosNavRemoteHelp => 'Remote Assist';
  @override
  String get iosHeroEnterBtn => 'Enter';
  @override
  String get iosHeroPrimaryMacTag => 'Primary Mac';
  @override
  String iosHeaderOnlinePill(int count) => '$count Online';
  @override
  String get iosHeaderAllOfflinePill => 'All Offline';
  @override
  String get iosHeroLastUsedSubtitle => 'Last used · Tap for all tools';
  @override
  String get iosHeroPrimarySubtitle => 'Primary Mac · Tap for all tools';
  @override
  String get iosCardTapToEnter => 'Tap to open';
  @override
  String get iosStatusControlledPill => 'In Use';
  @override
  String iosCardControlledByShort(String controller) => 'In use by $controller';
  @override
  String iosCardControlledCountShort(int count) => '$count active';
  @override
  String get iosCardDisconnectShort => 'Disconnect';
  @override
  String get iosOtherOnlineDevicesTitle => 'Other Online Macs';
  @override
  String get iosOfflineDevicesTitle => 'Offline Devices';
  @override
  String get iosDetailEnterDesktopBtn => 'Enter Remote Desktop';
  @override
  String get iosDetailMoreToolsTitle => 'More Tools';
  @override
  String get iosDetailMoreToolsSubtitle => 'Quick tools & device actions';
  @override
  String get iosDetailCopyIdAction => 'Copy Device ID';
  @override
  String get iosDetailCopiedIdToast => 'Device ID copied';
  @override
  String get iosDetailDeviceInfoTitle => 'Device Info';
  @override
  String get iosDetailBackTooltip => 'Back';
  @override
  String get iosDetailMoreMenuTooltip => 'More options';
  @override
  String get iosRemoteHelpPassCodePill => 'Pass Code';
  @override
  String get iosRemoteHelpModeDesktop => 'Desktop';
  @override
  String get iosRemoteHelpModeFile => 'Files';
  @override
  String get iosRemoteHelpModeTerminal => 'Terminal';
  @override
  String get iosRemoteHelpModePort => 'Ports';
  @override
  String get iosRemoteHelpSubtitle =>
      'Enter a 9-digit device ID and choose a session mode';
  @override
  String get iosRemoteHelpRecentTitle => 'Recent Sessions';
  @override
  String get iosRemoteHelpRecentEmpty => 'No recent sessions yet';
  @override
  String get iosMeSignedInDevicesCardTitle => 'Signed-in Devices';
  @override
  String iosMeSignedInDevicesCount(int bound, int max) => '$bound/$max';
  @override
  String get iosMeSignedInDevicesSignedOut => 'Not Signed In';
  @override
  String get iosMePermissionsCardTitle => 'Permissions';
  @override
  String get iosMePermissionsReady => 'Ready';
  @override
  String get iosMeFeedbackTitle => 'Contact & Feedback';
  @override
  String get iosMeFeedbackSubtitle => 'Share feedback or report an issue';
}
