/// Workbench, Local Settings, Auth, Account Center, Contact & Auto-Update strings.
///
/// Both [VibeWorkbenchStringsZhCn] and [VibeWorkbenchStringsEn] must implement
/// every member so missing translations fail at compile time.
abstract interface class VibeWorkbenchStrings {
  // --- Common / Relative Activity / Gateway ---
  String get commonCancel;
  String get commonSave;
  String get commonCopy;
  String get commonCopied;
  String get commonDone;
  String get commonRetry;
  String get deviceStatusOnline;
  String get deviceStatusOffline;
  String get deviceActiveJustNow;
  String deviceActiveMinutesAgo(int mins);
  String deviceActiveHoursAgo(int hours);
  String deviceActiveDaysAgo(int days);
  String get gatewayNotConfigured;

  // --- Home Workbench ---
  String get workbenchBadgeStarport;
  String get workbenchNavDevices;
  String get workbenchNavSettings;
  String workbenchOnlineCount(int count);
  String get workbenchAllowIncoming;
  String get workbenchSvcIncomingOff;
  String get workbenchSvcReady;
  String get workbenchSvcConnecting;
  String get workbenchSvcError;
  String get workbenchThemeLightTooltip;
  String get workbenchThemeDarkTooltip;
  String get workbenchThemeSystemTooltip;
  String get workbenchContactTitle;
  String get workbenchContactSubtitle;
  String get workbenchIdAssigning;
  String get workbenchDefaultUserName;
  String get workbenchLoginCardTitle;
  String get workbenchLoginCardSubtitle;
  String get workbenchPhoneLoginButton;
  String get workbenchLocalIdLabel;
  String get workbenchAdminInvitesTitle;
  String get workbenchAdminOnlyBadge;
  String get workbenchAdminNoInvites;
  String get workbenchAdminCreateInvite;
  String get workbenchPermissionsTitle;
  String workbenchPermissionsSummary(int readyCount);
  String get workbenchPermScreenRecording;
  String get workbenchPermAccessibility;
  String get workbenchPermInputMonitoring;
  String get workbenchPermAuthorize;
  String get workbenchPermFooterReady;
  String get workbenchPermFooterMissing;
  String get workbenchDevicesSubtitle;
  String get workbenchQuickConnectOpen;
  String get workbenchQuickConnectClose;
  String get workbenchRefreshDevices;
  String get workbenchRefreshingDevices;
  String get workbenchSignInSyncPrompt;
  String get workbenchQuickConnectHint;
  String get workbenchActionDesktop;
  String get workbenchActionFileShort;
  String get workbenchActionTerminalShort;
  String get workbenchActionPortShort;
  String get workbenchActionFileTransfer;
  String get workbenchActionTerminal;
  String get workbenchActionPortForward;
  String workbenchShortcutKeycap(int index);
  String get workbenchEmptyLoading;
  String get workbenchEmptyTitle;
  String get workbenchEmptyDesc;
  String get workbenchEmptyDirectConnect;
  String get workbenchFooterEncrypted;
  String get workbenchFooterBrand;
  String get workbenchBackToDevices;
  String get workbenchDeviceSelfBadge;
  String get workbenchDeviceFromAddressBook;
  String get workbenchDeviceFromFavorites;
  String get workbenchDeviceFromRecent;
  String workbenchDeviceUserLabel(String username);
  String get workbenchDeviceReadyHint;
  String workbenchDeviceActiveConns(int count);
  String get workbenchDeviceTagAddressBook;
  String get workbenchDeviceTagFavorite;
  String get workbenchDeviceTagRecent;
  String get workbenchToastUpdaterUnconfigured;
  String get workbenchToastSessionExpired;
  String get workbenchToastAccountLoadFailed;
  String workbenchToastInviteCopied(String code);

  // --- Device Card Remote Session Status & Remote Disconnect ---
  String get deviceInUseBadge;
  String deviceInUseSummary(int count);
  String get deviceInUseCurrentDeviceTag;
  String get deviceSessionUnknownController;
  String get deviceDisconnectAllButton;
  String get deviceDisconnectingLabel;
  String get deviceDisconnectAllConfirmTitle;
  String deviceDisconnectAllConfirmBody(String deviceTitle, int count);
  String get deviceDisconnectAllSuccessToast;
  String get deviceDisconnectAllQueuedToast;
  String get deviceDisconnectAllOfflineToast;
  String get deviceDisconnectAllFailedToast;

  // --- Local Settings ---
  String get settingsLangFollowSystem;
  String get settingsLangZhCn;
  String get settingsLangEn;
  String get settingsTitle;
  String get settingsSubtitle;
  String get settingsSvcReady;
  String get settingsSvcConnecting;
  String get settingsSvcNotReady;
  String get settingsAllowIncomingSubtitle;
  String get settingsPrivacyAutoMuteTitle;
  String get settingsPrivacyAutoMuteSubtitle;
  String get settingsDefaultPrivacyTitle;
  String get settingsDefaultPrivacySubtitle;
  String get settingsDefaultLockTitle;
  String get settingsDefaultLockSubtitle;
  String get settingsKeepAwakeTitle;
  String get settingsKeepAwakeSubtitle;
  String get settingsDaemonTitle;
  String get settingsDaemonInstalledBadge;
  String get settingsDaemonNotInstalledBadge;
  String get settingsDaemonCoverageDesc;
  String get settingsDaemonFileVaultNote;
  String get settingsDaemonInstallBtn;
  String get settingsDaemonInstallingBtn;
  String get settingsDaemonUninstallBtn;
  String get settingsDaemonUninstallingBtn;
  String get settingsDaemonNeedApplicationsHint;
  String get settingsDaemonEnableIncomingFirstHint;
  String get settingsDaemonInstallPromptToast;
  String get settingsDaemonInstalledToast;
  String get settingsDaemonUninstallConfirmTitle;
  String get settingsDaemonUninstallConfirmBody;
  String get settingsDaemonUninstallConfirmAction;
  String get settingsDaemonUninstallPromptToast;
  String get settingsDaemonUninstalledToast;
  String get settingsClamshellTip;
  String get settingsPermanentPasswordTitle;
  String get settingsPermanentPasswordSet;
  String get settingsPermanentPasswordUnset;
  String get settingsPermanentPasswordSubtitle;
  String get settingsPermanentPasswordEdit;
  String get settingsPermanentPasswordCreate;
  String get settingsAppearanceTitle;
  String get settingsAppearanceLight;
  String get settingsAppearanceDark;
  String get settingsAppearanceSystem;
  String get settingsLanguageTitle;
  String get settingsUpdateChecking;
  String get settingsUpdateUpToDate;
  String get settingsUpdateCheckAgain;
  String settingsUpdateVersionAvailable(String version);
  String get settingsUpdateNewAvailable;
  String get settingsUpdateNow;
  String get settingsUpdateViewProgress;
  String get settingsAboutSubtitle;
  String get settingsUpdateCheck;
  String get settingsGatewayTitle;
  String get settingsGatewayExpand;
  String get settingsGatewayCollapse;
  String get settingsGatewayIdServer;
  String get settingsGatewayRelayServer;
  String get settingsGatewayRelayDefault;
  String get settingsGatewayApiServer;
  String get settingsGatewayUnconfigured;
  String get settingsBackupRelayTitle;
  String get settingsBackupRelaySubtitle;
  String get settingsBackupRelayHint;
  String get settingsBackupRelayClear;
  String get settingsBackupRelaySavedToast;
  String get settingsBackupRelayClearedToast;
  String get settingsAutoRelayOnQosTitle;
  String get settingsAutoRelayOnQosSubtitle;
  String get settingsBackupRelayErrScheme;
  String get settingsBackupRelayErrWhitespace;
  String get settingsBackupRelayErrInvalidChars;
  String get settingsBackupRelayErrTooLong;
  String get settingsBackupRelayErrInvalidPort;
  String get settingsBackupRelayErrInvalidHost;
  String get settingsHotkeysTitle;
  String get settingsHotkeysSubtitle;
  String get settingsAutoHiDpiTitle;
  String get settingsAutoHiDpiSubtitle;
  String get settingsCapsLockPassthroughTitle;
  String get settingsCapsLockPassthroughSubtitle;
  String settingsPermissionsSummary({
    required bool screenRecording,
    required bool accessibility,
    required bool inputMonitoring,
  });
  String get settingsOpenSystemSettings;
  String get settingsContactCardTitle;
  String get settingsContactCardSubtitle;

  // --- Contact Modal ---
  String get contactBarrierLabel;
  String get contactSaveQrDialogTitle;
  String get contactQrSavedNotice;
  String get contactQrSaveFailedNotice;
  String get contactInviteTitle;
  String get contactInviteSubtitle;
  String get contactGeneralSubtitle;
  String get contactChipInvite;
  String get contactChipBusiness;
  String get contactQrSemanticLabel;
  String get contactQrLoadFailed;
  String get contactScanHint;
  String get contactSaveQrButton;
  String get contactSavingQrButton;
  String get contactBackToInviteButton;
  String get contactGotItButton;

  // --- Auth Service & Auth Modal ---
  String get authRegistrationOpenHint;
  String get authRegistrationClosedHint;
  String get authRegistrationInviteHint;
  String get authErrInvalidPhone;
  String get authErrInviteRequired;
  String get authErrInvalidInvite;
  String get authErrAccountDisabled;
  String get authErrCaptchaRequired;
  String authErrRateLimitedRetry(int seconds);
  String get authErrRateLimitedSend;
  String get authErrRateLimitedGeneric;
  String get authErrSmsPhoneHourlyLimit;
  String get authErrSmsDailyLimit;
  String get authErrSmsBudgetExceeded;
  String get authErrInvalidOtp;
  String get authErrInvalidCode;
  String get authErrCodeExpired;
  String get authErrOtpLocked;
  String get authErrInvalidRebindTicket;
  String get authErrPhoneAlreadyBound;
  String get authErrDeviceQuotaExceeded;
  String get authErrNetwork;
  String get authErrServiceBusy;
  String get authErrGeneric;
  String get authBarrierLabel;
  String get authErrAgreeTerms;
  String get authErrCaptchaFailed;
  String get authErrInviteIncomplete;
  String authErrCodeLength(int length);
  String authQuotaExceededNotice(int boundCount, int maxDevices);
  String get authDefaultDeviceName;
  String get authErrNicknameLength;
  String get authSignInTitle;
  String get authSignInSubtitle;
  String get authPhoneHint;
  String get authSmsCodeHint;
  String get authGetCodeButton;
  String get authAgreePrefix;
  String get authAgreeTerms;
  String get authAgreeAnd;
  String get authAgreePrivacy;
  String get authPrimaryCta;
  String get authContactForInviteLink;
  String get authSkipSignIn;
  String get authInviteBadge;
  String get authInviteTitle;
  String get authInviteSubtitle;
  String authInvitePhoneLabel(String maskedPhone);
  String get authInviteHelper;
  String get authInviteSubmit;
  String get authInviteNoCodeQuestion;
  String get authInviteScanAuthor;
  String get authInviteBackToPhone;
  String get authOtpTitle;
  String authOtpSentTo(String maskedPhone);
  String authOtpResendCountdown(int seconds);
  String get authOtpResendButton;
  String get authOtpSubmit;
  String get authChangePhoneButton;
  String get authOnboardingTitle;
  String get authOnboardingSubtitle;
  String get authOnboardingNicknameLabel;
  String get authOnboardingNicknameHint;
  String get authOnboardingDeviceLabel;
  String get authOnboardingDeviceHint;
  String get authOnboardingSubmit;
  String get authCaptchaVerifying;
  String get authCaptchaRelease;
  String get authCaptchaDragHint;

  // --- Account Center Modal ---
  String get accountBarrierLabel;
  String get accountNicknameUpdated;
  String get accountPasswordlessEnabled;
  String get accountPasswordlessDisabled;
  String get accountRemoveDeviceTitle;
  String accountRemoveDeviceConfirmMsg(String deviceTitle);
  String get accountRemoveDeviceConfirmBtn;
  String accountDeviceRemoved(String deviceTitle);
  String get accountCurrentDeviceBound;
  String get accountRevokeOthersTitle;
  String get accountRevokeOthersConfirmMsg;
  String get accountRevokeOthersSuccess;
  String accountInviteCreated(String code);
  String accountInviteRevoked(String code);
  String get accountOldSmsSent;
  String get accountOldPhoneVerified;
  String get accountNewSmsSent;
  String get accountPhoneChanged;
  String get accountDeleteSmsSent;
  String get accountDeleteConfirmRequired;
  String get accountEditNicknameBtn;
  String accountDevicesHeader(int boundCount, int maxDevices);
  String get accountCurrentUnboundNotice;
  String get accountBindCurrentBtn;
  String get accountNoDevices;
  String get accountCurrentDeviceBadge;
  String get accountRemoveBtn;
  String get accountPasswordlessTitle;
  String get accountPasswordlessSubtitle;
  String get accountRebindPhoneTitle;
  String accountRebindPhoneCurrent(String maskedPhone);
  String get accountInviteCollapse;
  String get accountInviteMaxUsesLabel;
  String accountInviteUsesChip(int count);
  String get accountInviteExpiryLabel;
  String accountInviteDaysChip(int days);
  String get accountInviteNoteHint;
  String get accountInviteGenerateBtn;
  String get accountInviteEmptyHint;
  String get accountInviteRevokedBadge;
  String get accountInviteExhaustedBadge;
  String get accountInviteExpiredBadge;
  String accountInviteUsedCount(int used, int max);
  String get accountInviteRevokeBtn;
  String get accountBackToSettings;
  String get accountRebindStep1Title;
  String get accountRebindStep2Title;
  String accountRebindStep1Desc(String maskedPhone);
  String get accountCode6Hint;
  String get accountNextStepBtn;
  String get accountRebindStep2Desc;
  String get accountNewPhoneHint;
  String get accountNewCodeHint;
  String get accountRebindRevokeOthers;
  String get accountRebindConfirmBtn;
  String get accountDeleteTitle;
  String get accountDeleteWarning;
  String accountDeleteSendHint(String maskedPhone);
  String get accountDeleteConfirmCheck;
  String get accountDeleteConfirmBtn;
  String get accountSignOutBtn;

  // --- Auto-Update Controller & Dialog ---
  String get updateBarrierLabel;
  String get updateErrHigherMacOS;
  String get updateErrNetwork;
  String updateErrUnsupportedMacOS(String minMacOS);
  String get updateErrInvalidInstallLocation;
  String get updateErrDebugBuildUnsupported;
  String get updateErrIntegrityFailed;
  String get updateErrPermissionDenied;
  String get updateErrInstallFailed;
  String get updateErrActiveConnections;
  String get updateErrGeneric;
  String get updateConnectingServer;
  String get updateDefaultReleaseNote;
  String get updateVerifyingShort;
  String get updateDownloadingShort;
  String get updateCheckingTitle;
  String get updateCheckingSubtitle;
  String updateCurrentVersion(String version);
  String get updateCheckingVersionFallback;
  String get updateUpToDateTitle;
  String get updateUpToDateBody;
  String get updateAvailableTitle;
  String get updateReleaseNotesTitle;
  String get updateSkipVersion;
  String get updateLater;
  String get updateDownloadAndUpdate;
  String get updateVerifyingTitle;
  String get updateDownloadingTitle;
  String get updateVerifyingDetail;
  String get updateVerifyNotice;
  String get updateCancelDownload;
  String get updateBackgroundDownload;
  String get updateInstallingTitle;
  String get updateReadyTitle;
  String get updateReadyBody;
  String updateActiveConnectionsNotice(int activeCount);
  String get updateInstallLater;
  String get updateInstallingRestartBtn;
  String get updateInstallAndRestartBtn;
  String get updateErrorTitle;
  String updateErrorUnaffected(String runningLabel);
  String get updateOpenPortalBtn;
  String get updateBannerDownloading;
  String get updateBannerVerifying;
  String get updateBannerReady;
  String get updateBannerAvailable;
  String get updateBannerInstallAction;
  String get updateBannerViewAction;
  String workbenchUpdateCheckTooltip(String currentVersion);
  String get workbenchUpdateCheckingTooltip;
  String workbenchUpdateAvailableTooltip(String version);
  String workbenchUpdateDownloadingTooltip(String progress);
  String get workbenchUpdateReadyPill;
  String get workbenchUpdateReadyTooltip;
  String updateNotificationTitle(String version);
  String get updateNotificationFallbackBody;

  // --- C6: Remember Last Display & Native Menu Bar Tray ---
  String get settingsRememberLastDisplayTitle;
  String get settingsRememberLastDisplaySubtitle;
  String get settingsConfirmCloseRemoteTitle;
  String get settingsConfirmCloseRemoteSubtitle;
  String get traySvcReady;
  String get traySvcConnecting;
  String get traySvcNotReady;
  String get traySvcIncomingOff;
  String get trayOnlineDevicesHeader;
  String get trayMoreActions;
  String get trayNoOnlineDevices;
  String get trayAllowIncoming;
  String trayActiveSessions(int count);
  String get trayOpenWorkbench;
  String get trayCheckUpdates;
  String get trayQuit;
  String get trayTooltipBase;
  String trayTooltipActive(int count);

  // --- V1: VIP Access Pass & Direct Access Link ---
  String get authErrInvalidPass;
  String get authErrPassExpired;
  String get authErrPassExhausted;
  String authErrRateLimitedMinutes(int minutes);
  String get accountDirectAccessSubtitle;
  String get authUsePassEntry;
  String get authPassTitle;
  String get authPassSubtitle;
  String get authPassInputHint;
  String authPassDetectedPrefix(String formattedCode);
  String get authPassSubmitBtn;
  String get authPassBackToPhone;
  String get authPassErrIncomplete;
  String get passDialogTitle;
  String get passDialogUnauthDesc;
  String passDialogSwitchWarning(String currentName);
  String get passDialogKeepCurrentBtn;
  String get passDialogSwitchActivateBtn;
  String get passDialogActivateBtn;
  String get passDialogActivatingBtn;
  String passDialogWelcomeToast(String displayName);
  String get workbenchAdminDirectPassBtn;
  String get accountAdminPassesTitle;
  String get accountAdminPassesCreateToggle;
  String get accountAdminPassNameLabel;
  String get accountAdminPassNameHint;
  String get accountAdminPassNameRequired;
  String get accountAdminPassMaxUsesLabel;
  String accountAdminPassDevicesChip(int count);
  String get accountAdminPassExpiryLabel;
  String get accountAdminPassNoteHint;
  String get accountAdminPassGenerateBtn;
  String accountAdminPassIssuedTitle(String displayName);
  String get accountAdminPassIssuedSecurityHint;
  String get accountAdminPassCopyShareBtn;
  String get accountAdminPassCopyLinkBtn;
  String get accountAdminPassCopyCodeBtn;
  String accountAdminPassShareTemplate(
    String displayName,
    String activateUrl,
    String formattedCode,
  );
  String get accountAdminPassCopiedShareToast;
  String get accountAdminPassCopiedLinkToast;
  String get accountAdminPassCopiedCodeToast;
  String get accountAdminPassEmptyHint;
  String get accountAdminPassStatusActive;
  String get accountAdminPassStatusExhausted;
  String get accountAdminPassStatusExpired;
  String get accountAdminPassStatusRevoked;
  String accountAdminPassUsageSummary(int used, int max, int boundDevices);
  String get accountAdminPassReissueBtn;
  String get accountAdminPassDisableBtn;
  String get accountAdminPassRevokeAllBtn;
  String accountAdminPassDisabledToast(String displayName);
  String get accountAdminPassRevokeAllTitle;
  String accountAdminPassRevokeAllConfirmMsg(String displayName);
  String get accountAdminPassRevokeAllConfirmBtn;
  String accountAdminPassRevokedAllToast(String displayName);

  // --- Pure Liquid Glass V2.1 Device Cover, Reorder & Takeover Copy ---
  String get workbenchAllDevicesNav;
  String get deviceCoverChangeAction;
  String get deviceCoverRestoreDefaultAction;
  String get deviceCoverPickDialogTitle;
  String get deviceCoverUpdatedToast;
  String get deviceCoverRestoredToast;
  String get deviceCoverInvalidImageError;
  String get deviceCoverUpdateFailedToast;
  String get deviceCoverRestoreFailedToast;
  String get toolsDragToReorderHint;
  String get takeoverOccupiedBadge;

  // --- PG-3 macOS Pure Liquid Glass V2.1 Workbench & Sequoia Settings ---
  String get workbenchSectionMyMacs;
  String get workbenchSectionContinuity;
  String get workbenchNavKvm;
  String get workbenchNavDeskSync;
  String get workbenchStatusDirectShort;
  String get workbenchStatusInUseShort;
  String get workbenchStatusReadyBadge;
  String get workbenchAllowControlShort;
  String get workbenchMenuPermissions;
  String get workbenchMenuSwitchDarkGlass;
  String get workbenchMenuSwitchLightGlass;
  String get workbenchMenuPreferences;
  String get workbenchMenuContactFeedback;
  String get workbenchMenuCheckUpdates;
  String get workbenchDeviceIdLabel;
  String get workbenchCopyIdButton;
  String get workbenchDeviceOfflineButton;
  String get workbenchRemoteHelpMyIdentityTitle;
  String get workbenchRemoteHelpConnectableBadge;
  String get workbenchRemoteHelpThisDeviceId;
  String get workbenchRemoteHelpFixedPassword;
  String get workbenchRemoteHelpEditShort;
  String get workbenchRemoteHelpCopyIdentity;
  String get workbenchRemoteHelpCopiedIdentityToast;
  String get workbenchRemoteHelpConnectCardTitle;
  String get workbenchRemoteHelpConnectCardSubtitle;
  String get workbenchRemoteHelpIdPlaceholder;
  String get workbenchRemoteHelpConnectNow;
  String get workbenchRemoteHelpRecentTitle;
  String get workbenchRemoteHelpNoRecent;
  String get workbenchQuickToolsTitle;
  String get workbenchQuickToolsEscClose;
  String get workbenchQuickToolsKvmSub;
  String get workbenchQuickToolsFileSub;
  String get workbenchQuickToolsTerminalSub;
  String get workbenchQuickToolsPortSub;
  String get workbenchQuickToolsKvmLayoutTitle;
  String get workbenchQuickToolsKvmLayoutSub;
  String get workbenchQuickToolsDeskSyncTitle;
  String get workbenchQuickToolsDeskSyncSub;
  String get workbenchQuickToolsRestartTitle;
  String get workbenchQuickToolsRestartSub;
  String get workbenchSettingsTabGeneral;
  String get workbenchSettingsTabSecurity;
  String get workbenchSettingsTabShortcuts;
  String get workbenchSettingsTabCrossMac;
  String get workbenchSettingsTabNetwork;
  String get workbenchSettingsGeneralSubtitle;
  String get workbenchSettingsSecuritySubtitle;
  String get workbenchSettingsShortcutsSubtitle;
  String get workbenchSettingsCrossMacSubtitle;
  String get workbenchSettingsNetworkSubtitle;
  String get workbenchSettingsManageBtn;
  String get workbenchSettingsEditBtn;
  String get workbenchSettingsPermissionsDetail;
  String get workbenchSettingsLocalPrivacyEscapeTitle;
  String get workbenchSettingsShortcutControlCenter;
  String get workbenchSettingsShortcutPip;
  String get workbenchSettingsShortcutPrevDisplay;
  String get workbenchSettingsShortcutNextDisplay;
  String get workbenchSettingsPassthroughTitle;
  String get workbenchSettingsPassthroughSubtitle;
  String get workbenchSettingsNetworkStatusTitle;
  String get workbenchSettingsNetworkDirectPriority;
  String get workbenchSettingsNetworkPausedHint;
  String get workbenchSettingsNetworkConnectingHint;
  String get workbenchSettingsNetworkNotReadyHint;
}

mixin VibeWorkbenchStringsZhCn implements VibeWorkbenchStrings {
  // --- Common / Relative Activity / Gateway ---
  @override
  String get commonCancel => '取消';
  @override
  String get commonSave => '保存';
  @override
  String get commonCopy => '复制';
  @override
  String get commonCopied => '已复制';
  @override
  String get commonDone => '完成';
  @override
  String get commonRetry => '重试';
  @override
  String get deviceStatusOnline => '在线';
  @override
  String get deviceStatusOffline => '离线';
  @override
  String get deviceActiveJustNow => '刚刚活跃';
  @override
  String deviceActiveMinutesAgo(int mins) => '$mins 分钟前活跃';
  @override
  String deviceActiveHoursAgo(int hours) => '$hours 小时前活跃';
  @override
  String deviceActiveDaysAgo(int days) => '$days 天前活跃';
  @override
  String get gatewayNotConfigured => '未配置';

  // --- Home Workbench ---
  @override
  String get workbenchBadgeStarport => '星港舱';
  @override
  String get workbenchNavDevices => '我的设备';
  @override
  String get workbenchNavSettings => '本机设置';
  @override
  String workbenchOnlineCount(int count) => '$count 在线';
  @override
  String get workbenchAllowIncoming => '允许本设备被控';
  @override
  String get workbenchSvcIncomingOff => '被控已关闭';
  @override
  String get workbenchSvcReady => '服务正常';
  @override
  String get workbenchSvcConnecting => '连接中...';
  @override
  String get workbenchSvcError => '连接异常';
  @override
  String get workbenchThemeLightTooltip => '外观：浅色极光玻璃（点击切换）';
  @override
  String get workbenchThemeDarkTooltip => '外观：深空液态玻璃（点击切换）';
  @override
  String get workbenchThemeSystemTooltip => '外观：跟随系统（点击切换）';
  @override
  String get workbenchContactTitle => '联系我们';
  @override
  String get workbenchContactSubtitle => '邀请码 · 合作交流';
  @override
  String get workbenchIdAssigning => '正在分配...';
  @override
  String get workbenchDefaultUserName => 'VibeRemote 用户';
  @override
  String get workbenchLoginCardTitle => '登录账号';
  @override
  String get workbenchLoginCardSubtitle => '同步你的全部 Mac';
  @override
  String get workbenchPhoneLoginButton => '手机号登录';
  @override
  String get workbenchLocalIdLabel => '本机 ID';
  @override
  String get workbenchAdminInvitesTitle => '我的邀请码';
  @override
  String get workbenchAdminOnlyBadge => '仅你可见';
  @override
  String get workbenchAdminNoInvites => '暂无邀请码';
  @override
  String get workbenchAdminCreateInvite => '+ 生成新邀请码';
  @override
  String get workbenchPermissionsTitle => '本机权限自检';
  @override
  String workbenchPermissionsSummary(int readyCount) => '$readyCount/3 就绪';
  @override
  String get workbenchPermScreenRecording => '屏幕录制与录音';
  @override
  String get workbenchPermAccessibility => '辅助功能';
  @override
  String get workbenchPermInputMonitoring => '输入监控';
  @override
  String get workbenchPermAuthorize => '去授权';
  @override
  String get workbenchPermFooterReady => '所有系统权限已就绪';
  @override
  String get workbenchPermFooterMissing => '点击缺失项前往系统设置授权';
  @override
  String get workbenchDevicesSubtitle => '点击一键进入高清桌面 · 同步管理你的每一台 Mac';
  @override
  String get workbenchQuickConnectOpen => '远程帮助';
  @override
  String get workbenchQuickConnectClose => '收起';
  @override
  String get workbenchRefreshDevices => '刷新状态';
  @override
  String get workbenchRefreshingDevices => '刷新中...';
  @override
  String get workbenchSignInSyncPrompt => '登录账号后可自动同步你的全部 Mac 与在线状态';
  @override
  String get workbenchQuickConnectHint => '输入目标 Mac 设备 ID（如 123 456 789）直连';
  @override
  String get workbenchActionDesktop => '进入桌面';
  @override
  String get workbenchActionFileShort => '文件';
  @override
  String get workbenchActionTerminalShort => '终端';
  @override
  String get workbenchActionPortShort => '端口';
  @override
  String get workbenchActionFileTransfer => '文件传输';
  @override
  String get workbenchActionTerminal => '辅助终端';
  @override
  String get workbenchActionPortForward => '端口转发';
  @override
  String workbenchShortcutKeycap(int index) => '⌘ $index 秒连';
  @override
  String get workbenchEmptyLoading => '正在同步星港设备...';
  @override
  String get workbenchEmptyTitle => '还没有已发现的 Apple 设备';
  @override
  String get workbenchEmptyDesc => '登录账号同步你的公司 Mac 与家里 Mac，或直接输入设备 ID 发起连接。';
  @override
  String get workbenchEmptyDirectConnect => '输入设备 ID 直连';
  @override
  String get workbenchFooterEncrypted => 'VibeRemote · 全程安全加密连接';
  @override
  String get workbenchFooterBrand => 'VibeRemote · macOS';
  @override
  String get workbenchBackToDevices => '返回我的设备';
  @override
  String get workbenchDeviceSelfBadge => '本机';
  @override
  String get workbenchDeviceFromAddressBook => '来自个人设备簿';
  @override
  String get workbenchDeviceFromFavorites => '来自收藏设备';
  @override
  String get workbenchDeviceFromRecent => '来自最近连接';
  @override
  String workbenchDeviceUserLabel(String username) => '用户 $username';
  @override
  String get workbenchDeviceReadyHint => '已就绪 · 点击下方快捷入口发起连接';
  @override
  String workbenchDeviceActiveConns(int count) => '活跃连接 $count';
  @override
  String get workbenchDeviceTagAddressBook => '已入簿';
  @override
  String get workbenchDeviceTagFavorite => '已收藏';
  @override
  String get workbenchDeviceTagRecent => '最近连接';
  @override
  String get workbenchToastUpdaterUnconfigured => '当前构建未配置更新服务';
  @override
  String get workbenchToastSessionExpired => '登录状态已失效，请重新登录';
  @override
  String get workbenchToastAccountLoadFailed => '暂时无法获取账号信息，请稍后重试';
  @override
  String workbenchToastInviteCopied(String code) => '已复制邀请码 $code';

  // --- Device Card Remote Session Status & Remote Disconnect ---
  @override
  String get deviceInUseBadge => '被控中';
  @override
  String deviceInUseSummary(int count) => '当前有 $count 台设备正在控制此电脑';
  @override
  String get deviceInUseCurrentDeviceTag => '本机';
  @override
  String get deviceSessionUnknownController => '其他设备';
  @override
  String get deviceDisconnectAllButton => '断开所有远控';
  @override
  String get deviceDisconnectingLabel => '断开中…';
  @override
  String get deviceDisconnectAllConfirmTitle => '断开所有远控';
  @override
  String deviceDisconnectAllConfirmBody(String deviceTitle, int count) =>
      count <= 1
          ? '确定要断开「$deviceTitle」当前的远程控制连接吗？'
          : '确定要断开「$deviceTitle」当前的 $count 个远程控制连接吗？';
  @override
  String get deviceDisconnectAllSuccessToast => '已断开所有远控';
  @override
  String get deviceDisconnectAllQueuedToast => '已发送断开请求，正在断开…';
  @override
  String get deviceDisconnectAllOfflineToast => '该设备当前已离线';
  @override
  String get deviceDisconnectAllFailedToast => '断开远控失败，请稍后重试';

  // --- Local Settings ---
  @override
  String get settingsLangFollowSystem => '跟随系统';
  @override
  String get settingsLangZhCn => '简体中文';
  @override
  String get settingsLangEn => 'English';
  @override
  String get settingsTitle => '本机被控与隐私防窥';
  @override
  String get settingsSubtitle => '被控偏好、隐私防窥与外观设置';
  @override
  String get settingsSvcReady => '已就绪';
  @override
  String get settingsSvcConnecting => '连接中';
  @override
  String get settingsSvcNotReady => '未就绪';
  @override
  String get settingsAllowIncomingSubtitle => '仅受信任个人设备免确认接入';
  @override
  String get settingsPrivacyAutoMuteTitle => '开启隐私黑屏时自动静音本机扬声器';
  @override
  String get settingsPrivacyAutoMuteSubtitle => '防工位浏览器音频或系统提示音外放';
  @override
  String get settingsDefaultPrivacyTitle => '默认连入自动开启隐私黑屏';
  @override
  String get settingsDefaultPrivacySubtitle => '连入本机或由本机发起远控时，自动隐藏被控物理屏';
  @override
  String get settingsDefaultLockTitle => '默认断开会话自动锁屏';
  @override
  String get settingsDefaultLockSubtitle => '最后一个远控会话断开后，自动恢复显示并锁定屏幕';
  @override
  String get settingsKeepAwakeTitle => '空闲时防止系统休眠';
  @override
  String get settingsKeepAwakeSubtitle => '空闲待机时防止系统休眠，允许屏幕熄灭省电';
  @override
  String get settingsDaemonTitle => '后台常驻服务';
  @override
  String get settingsDaemonInstalledBadge => '已安装';
  @override
  String get settingsDaemonNotInstalledBadge => '未安装';
  @override
  String get settingsDaemonCoverageDesc =>
      '安装后支持退出应用、锁屏及重启后持续可被远程连接';
  @override
  String get settingsDaemonFileVaultNote =>
      'FileVault 说明：若本机已开启磁盘加密，重启后需先在本地输入一次开机密码解锁磁盘，随后后台服务才会自动启动。';
  @override
  String get settingsDaemonInstallBtn => '安装后台服务';
  @override
  String get settingsDaemonInstallingBtn => '等待系统授权…';
  @override
  String get settingsDaemonUninstallBtn => '卸载服务';
  @override
  String get settingsDaemonUninstallingBtn => '正在卸载…';
  @override
  String get settingsDaemonNeedApplicationsHint =>
      '请先将 VibeRemote 拖入「应用程序」(/Applications) 目录后再安装后台服务';
  @override
  String get settingsDaemonEnableIncomingFirstHint =>
      '请先开启上方「允许本设备被控」后再安装后台服务';
  @override
  String get settingsDaemonInstallPromptToast =>
      '请在弹出的 macOS 系统授权窗口中输入密码完成安装';
  @override
  String get settingsDaemonInstalledToast => '后台服务已安装并生效';
  @override
  String get settingsDaemonUninstallConfirmTitle => '卸载后台常驻服务？';
  @override
  String get settingsDaemonUninstallConfirmBody =>
      '卸载后将移除系统后台服务并停止后台被控，授权完成后应用窗口将自动重启。';
  @override
  String get settingsDaemonUninstallConfirmAction => '确认卸载';
  @override
  String get settingsDaemonUninstallPromptToast =>
      '请在弹出的 macOS 系统授权窗口中确认卸载后台服务';
  @override
  String get settingsDaemonUninstalledToast => '后台服务已卸载';
  @override
  String get settingsClamshellTip =>
      '合盖使用建议：可在远控顶栏点击 + 创建虚拟扩展屏，或搭配外接显示适配器';
  @override
  String get settingsPermanentPasswordTitle => '固定访问密码';
  @override
  String get settingsPermanentPasswordSet => '已设置';
  @override
  String get settingsPermanentPasswordUnset => '未设置';
  @override
  String get settingsPermanentPasswordSubtitle => '同账号设备已免密直连；此处可配置临时跨账号接入密码';
  @override
  String get settingsPermanentPasswordEdit => '修改密码';
  @override
  String get settingsPermanentPasswordCreate => '设置密码';
  @override
  String get settingsAppearanceTitle => '外观主题';
  @override
  String get settingsAppearanceLight => '浅色';
  @override
  String get settingsAppearanceDark => '深色';
  @override
  String get settingsAppearanceSystem => '跟随系统';
  @override
  String get settingsLanguageTitle => '界面语言';
  @override
  String get settingsUpdateChecking => '检查中…';
  @override
  String get settingsUpdateUpToDate => '已是最新版本';
  @override
  String get settingsUpdateCheckAgain => '重新检查';
  @override
  String settingsUpdateVersionAvailable(String version) => '新版本 $version 可用';
  @override
  String get settingsUpdateNewAvailable => '发现新版本可用';
  @override
  String get settingsUpdateNow => '立即更新';
  @override
  String get settingsUpdateViewProgress => '查看进度';
  @override
  String get settingsAboutSubtitle => '专注远程办公';
  @override
  String get settingsUpdateCheck => '检查更新';
  @override
  String get settingsGatewayTitle => '网络中继服务';
  @override
  String get settingsGatewayExpand => '展开网络详情';
  @override
  String get settingsGatewayCollapse => '收起网络详情';
  @override
  String get settingsGatewayIdServer => '信令服务器 (ID)';
  @override
  String get settingsGatewayRelayServer => '中继服务器 (Relay)';
  @override
  String get settingsGatewayRelayDefault => '跟随信令默认节点';
  @override
  String get settingsGatewayApiServer => '设备簿 API';
  @override
  String get settingsGatewayUnconfigured => '未配置';
  @override
  String get settingsBackupRelayTitle => '备选高带宽中继（可选）';
  @override
  String get settingsBackupRelaySubtitle =>
      '留空使用默认中继；支持 host 或 host:port（如东京/香港自建节点）';
  @override
  String get settingsBackupRelayHint => 'relay-tokyo.example.com:21117';
  @override
  String get settingsBackupRelayClear => '清除';
  @override
  String get settingsBackupRelaySavedToast => '备选中继配置已保存';
  @override
  String get settingsBackupRelayClearedToast => '已恢复默认中继';
  @override
  String get settingsAutoRelayOnQosTitle => '直连 UDP 劣化时自动切换中继';
  @override
  String get settingsAutoRelayOnQosSubtitle =>
      '已配置备选中继且直连 UDP 持续丢包或高延迟时自动切至中继';
  @override
  String get settingsBackupRelayErrScheme => '请勿包含协议前缀（如 http:// 或 https://）';
  @override
  String get settingsBackupRelayErrWhitespace => '地址中不能包含空格';
  @override
  String get settingsBackupRelayErrInvalidChars => '包含非法字符（不允许 / ? # @）';
  @override
  String get settingsBackupRelayErrTooLong => '地址长度不能超过 253 个字符';
  @override
  String get settingsBackupRelayErrInvalidPort => '端口号必须为 1–65535 之间的整数';
  @override
  String get settingsBackupRelayErrInvalidHost => '请输入有效的域名、IPv4 或 [IPv6] 地址';
  @override
  String get settingsHotkeysTitle => '自定义功能热键';
  @override
  String get settingsHotkeysSubtitle => '切屏、悬浮球、巡航小窗、逃逸键、文件传输与网络 HUD';
  @override
  String get settingsAutoHiDpiTitle => '连接时自动匹配 HiDPI';
  @override
  String get settingsAutoHiDpiSubtitle =>
      '连接 macOS 主机后自动匹配本机 HiDPI 逻辑分辨率，断开自动恢复';
  @override
  String get settingsCapsLockPassthroughTitle => 'CapsLock 中英切换透传';
  @override
  String get settingsCapsLockPassthroughSubtitle =>
      'Mac↔Mac 远控时透传 CapsLock 切换远程输入法，不翻转本机大小写';
  @override
  String settingsPermissionsSummary({
    required bool screenRecording,
    required bool accessibility,
    required bool inputMonitoring,
  }) =>
      '录屏 ${screenRecording ? "✓" : "✗"} · 辅助功能 ${accessibility ? "✓" : "✗"} · 输入监控 ${inputMonitoring ? "✓" : "✗"}';
  @override
  String get settingsOpenSystemSettings => '系统设置 ↗';
  @override
  String get settingsContactCardTitle => '联系我们与支持';
  @override
  String get settingsContactCardSubtitle => '商务合作、产品反馈或获取邀请码，欢迎添加微信交流';

  // --- Contact Modal ---
  @override
  String get contactBarrierLabel => '关闭联系我们弹窗';
  @override
  String get contactSaveQrDialogTitle => '保存微信二维码图片';
  @override
  String get contactQrSavedNotice => '二维码已保存，打开微信「扫一扫」即可添加';
  @override
  String get contactQrSaveFailedNotice => '保存失败，请稍后重试或直接用手机微信扫码';
  @override
  String get contactInviteTitle => '获取邀请码';
  @override
  String get contactInviteSubtitle => '微信扫码添加作者，备注「邀请码」即可领取体验资格';
  @override
  String get contactGeneralSubtitle => '欢迎商务合作、产品交流，或扫码获取邀请码';
  @override
  String get contactChipInvite => '申请邀请码';
  @override
  String get contactChipBusiness => '商务合作 · 反馈交流';
  @override
  String get contactQrSemanticLabel => 'VibeRemote 作者微信二维码';
  @override
  String get contactQrLoadFailed => '二维码加载失败';
  @override
  String get contactScanHint => '打开微信「扫一扫」，备注「邀请码」或「合作」';
  @override
  String get contactSaveQrButton => '保存二维码图片';
  @override
  String get contactSavingQrButton => '正在保存...';
  @override
  String get contactBackToInviteButton => '返回填写邀请码';
  @override
  String get contactGotItButton => '我知道了';

  // --- Auth Service & Auth Modal ---
  @override
  String get authRegistrationOpenHint => '未注册的手机号验证后将自动创建账号';
  @override
  String get authRegistrationClosedHint => '当前暂未开放新用户注册';
  @override
  String get authRegistrationInviteHint => '当前仅对受邀用户开放注册 · 新用户需填写邀请码';
  @override
  String get authErrInvalidPhone => '请输入正确的 11 位中国大陆手机号';
  @override
  String get authErrInviteRequired => '当前仅对受邀用户开放注册，请填写邀请码';
  @override
  String get authErrInvalidInvite => '邀请码无效或已用完，请核对后重试';
  @override
  String get authErrAccountDisabled => '该账号暂不可用，请稍后再试';
  @override
  String get authErrCaptchaRequired => '需要重新发送？先完成简单验证';
  @override
  String authErrRateLimitedRetry(int seconds) => '操作过于频繁，请 ${seconds}s 后再试';
  @override
  String get authErrRateLimitedSend => '发送过于频繁，请稍后再试';
  @override
  String get authErrRateLimitedGeneric => '操作过于频繁，请稍后再试';
  @override
  String get authErrSmsPhoneHourlyLimit => '当前手机号获取验证码过于频繁，请稍后再试';
  @override
  String get authErrSmsDailyLimit => '今日获取验证码次数已达上限，请明日再试';
  @override
  String get authErrSmsBudgetExceeded => '短信服务暂时繁忙，请稍后再试';
  @override
  String get authErrInvalidOtp => '验证码不正确或已过期，请检查短信内容后重新输入';
  @override
  String get authErrInvalidCode => '验证码不正确，请检查短信内容后重新输入';
  @override
  String get authErrCodeExpired => '验证码已过期，请重新获取';
  @override
  String get authErrOtpLocked => '验证码错误次数过多，请 15 分钟后再试';
  @override
  String get authErrInvalidRebindTicket => '原手机号验证已过期，请返回重新验证';
  @override
  String get authErrPhoneAlreadyBound => '该手机号已绑定其他账号';
  @override
  String get authErrDeviceQuotaExceeded => '已达设备绑定上限，请先移除不常用的设备';
  @override
  String get authErrNetwork => '网络连接异常，请检查网络后重试';
  @override
  String get authErrServiceBusy => '服务暂时繁忙，请稍后再试';
  @override
  String get authErrGeneric => '操作未能完成，请稍后重试';
  @override
  String get authBarrierLabel => '关闭登录弹窗';
  @override
  String get authErrAgreeTerms => '请先阅读并同意《用户协议》和《隐私政策》';
  @override
  String get authErrCaptchaFailed => '未对齐目标框或拖动过快，请重新拖动';
  @override
  String get authErrInviteIncomplete => '请输入完整的邀请码';
  @override
  String authErrCodeLength(int length) => '请输入 $length 位短信验证码';
  @override
  String authQuotaExceededNotice(int boundCount, int maxDevices) =>
      '已达设备绑定上限（$boundCount/$maxDevices），请先在账号设置中移除旧设备';
  @override
  String get authDefaultDeviceName => '我的 Mac';
  @override
  String get authErrNicknameLength => '昵称长度需在 2 到 24 个字符之间';
  @override
  String get authSignInTitle => '登录 VibeRemote';
  @override
  String get authSignInSubtitle => '连接并同步你的每一台 Mac';
  @override
  String get authPhoneHint => '输入 11 位手机号';
  @override
  String get authSmsCodeHint => '输入短信验证码';
  @override
  String get authGetCodeButton => '获取验证码';
  @override
  String get authAgreePrefix => '我已阅读并同意';
  @override
  String get authAgreeTerms => '《用户协议》';
  @override
  String get authAgreeAnd => '和';
  @override
  String get authAgreePrivacy => '《隐私政策》';
  @override
  String get authPrimaryCta => '登录 / 注册';
  @override
  String get authContactForInviteLink => '联系获取 →';
  @override
  String get authSkipSignIn => '暂不登录';
  @override
  String get authInviteBadge => '受邀注册';
  @override
  String get authInviteTitle => '输入邀请码';
  @override
  String get authInviteSubtitle => '当前仅对受邀用户开放注册';
  @override
  String authInvitePhoneLabel(String maskedPhone) => '注册手机号：+86 $maskedPhone';
  @override
  String get authInviteHelper => '填写邀请码后将向该手机号发送验证码';
  @override
  String get authInviteSubmit => '验证邀请码并获取短信';
  @override
  String get authInviteNoCodeQuestion => '还没有邀请码？';
  @override
  String get authInviteScanAuthor => '扫码联系作者获取 →';
  @override
  String get authInviteBackToPhone => '返回修改手机号';
  @override
  String get authOtpTitle => '输入短信验证码';
  @override
  String authOtpSentTo(String maskedPhone) => '已发送至 +86 $maskedPhone';
  @override
  String authOtpResendCountdown(int seconds) => '${seconds}s 后重新获取';
  @override
  String get authOtpResendButton => '重新获取验证码';
  @override
  String get authOtpSubmit => '验证并登录';
  @override
  String get authChangePhoneButton => '修改手机号';
  @override
  String get authOnboardingTitle => '欢迎使用 VibeRemote';
  @override
  String get authOnboardingSubtitle => '给账号和这台 Mac 起个好记的名字';
  @override
  String get authOnboardingNicknameLabel => '你的昵称';
  @override
  String get authOnboardingNicknameHint => '输入你的昵称';
  @override
  String get authOnboardingDeviceLabel => '这台 Mac 的名称';
  @override
  String get authOnboardingDeviceHint => '如：公司 MacBook Pro';
  @override
  String get authOnboardingSubmit => '开始使用';
  @override
  String get authCaptchaVerifying => '验证中...';
  @override
  String get authCaptchaRelease => '松开完成验证';
  @override
  String get authCaptchaDragHint => '拖动滑块对齐目标框';

  // --- Account Center Modal ---
  @override
  String get accountBarrierLabel => '关闭账号设置';
  @override
  String get accountNicknameUpdated => '昵称已更新';
  @override
  String get accountPasswordlessEnabled => '已开启免密直连自己的电脑';
  @override
  String get accountPasswordlessDisabled => '已关闭免密直连，连接时需验证密码';
  @override
  String get accountRemoveDeviceTitle => '移除设备';
  @override
  String accountRemoveDeviceConfirmMsg(String deviceTitle) =>
      '移除「$deviceTitle」后，该设备将退出登录且无法免密连接，是否继续？';
  @override
  String get accountRemoveDeviceConfirmBtn => '确认移除';
  @override
  String accountDeviceRemoved(String deviceTitle) => '已移除「$deviceTitle」';
  @override
  String get accountCurrentDeviceBound => '已将当前设备加入账号';
  @override
  String get accountRevokeOthersTitle => '退出其他设备';
  @override
  String get accountRevokeOthersConfirmMsg => '除当前这台 Mac 外，其他已登录设备将立即退出登录，是否继续？';
  @override
  String get accountRevokeOthersSuccess => '已退出其他设备的登录状态';
  @override
  String accountInviteCreated(String code) => '已生成新邀请码 $code';
  @override
  String accountInviteRevoked(String code) => '邀请码 $code 已作废';
  @override
  String get accountOldSmsSent => '验证码已发送至原绑定手机号';
  @override
  String get accountOldPhoneVerified => '原手机号验证通过，请绑定新手机号';
  @override
  String get accountNewSmsSent => '验证码已发送至新手机号';
  @override
  String get accountPhoneChanged => '手机号已更换成功';
  @override
  String get accountDeleteSmsSent => '注销验证码已发送至当前绑定手机号';
  @override
  String get accountDeleteConfirmRequired => '请先勾选确认注销条款';
  @override
  String get accountEditNicknameBtn => '改昵称';
  @override
  String accountDevicesHeader(int boundCount, int maxDevices) =>
      '已登录设备 ($boundCount / $maxDevices)';
  @override
  String get accountCurrentUnboundNotice => '当前设备尚未加入绑定列表，请移除旧设备后重新绑定';
  @override
  String get accountBindCurrentBtn => '绑定当前设备';
  @override
  String get accountNoDevices => '暂无已绑定的设备';
  @override
  String get accountCurrentDeviceBadge => '当前设备';
  @override
  String get accountRemoveBtn => '移除';
  @override
  String get accountPasswordlessTitle => '连接自己的电脑免输密码';
  @override
  String get accountPasswordlessSubtitle => '登录同一账号的 Mac 点一下直接连';
  @override
  String get accountRebindPhoneTitle => '更换手机号';
  @override
  String accountRebindPhoneCurrent(String maskedPhone) => '当前绑定 $maskedPhone';
  @override
  String get accountInviteCollapse => '收起';
  @override
  String get accountInviteMaxUsesLabel => '可用次数';
  @override
  String accountInviteUsesChip(int count) => '$count 次';
  @override
  String get accountInviteExpiryLabel => '有效期';
  @override
  String accountInviteDaysChip(int days) => '$days 天';
  @override
  String get accountInviteNoteHint => '备注（如：给朋友试用）';
  @override
  String get accountInviteGenerateBtn => '立即生成';
  @override
  String get accountInviteEmptyHint => '还没有生成邀请码，点击右上角即可创建';
  @override
  String get accountInviteRevokedBadge => '已作废';
  @override
  String get accountInviteExhaustedBadge => '已用完';
  @override
  String get accountInviteExpiredBadge => '已过期';
  @override
  String accountInviteUsedCount(int used, int max) => '$used/$max 已用';
  @override
  String get accountInviteRevokeBtn => '作废';
  @override
  String get accountBackToSettings => '返回账号设置';
  @override
  String get accountRebindStep1Title => '更换手机号 · 第 1 步：验证原手机';
  @override
  String get accountRebindStep2Title => '更换手机号 · 第 2 步：绑定新手机';
  @override
  String accountRebindStep1Desc(String maskedPhone) =>
      '先验证当前绑定手机号 +86 $maskedPhone';
  @override
  String get accountCode6Hint => '输入 6 位短信验证码';
  @override
  String get accountNextStepBtn => '下一步';
  @override
  String get accountRebindStep2Desc => '请输入需要绑定的新手机号并完成短信验证';
  @override
  String get accountNewPhoneHint => '输入 11 位新手机号';
  @override
  String get accountNewCodeHint => '输入 6 位新手机验证码';
  @override
  String get accountRebindRevokeOthers => '换绑后同时退出其他设备';
  @override
  String get accountRebindConfirmBtn => '确认更换手机号';
  @override
  String get accountDeleteTitle => '注销账号';
  @override
  String get accountDeleteWarning =>
      '注销账号后，将立即退出所有设备登录状态并永久清除已绑定的设备列表与个人设置，此操作不可恢复。';
  @override
  String accountDeleteSendHint(String maskedPhone) =>
      '向当前绑定手机号 +86 $maskedPhone 发送注销验证码';
  @override
  String get accountDeleteConfirmCheck => '我已知晓后果，确认永久注销当前账号';
  @override
  String get accountDeleteConfirmBtn => '确认注销账号';
  @override
  String get accountSignOutBtn => '退出登录';

  // --- Auto-Update Controller & Dialog ---
  @override
  String get updateBarrierLabel => '关闭更新弹窗';
  @override
  String get updateErrHigherMacOS => '更高版本 macOS';
  @override
  String get updateErrNetwork => '暂时无法连接更新服务，请检查网络后重试';
  @override
  String updateErrUnsupportedMacOS(String minMacOS) =>
      '新版本需要 $minMacOS 及以上系统，当前系统暂不支持自动升级';
  @override
  String get updateErrInvalidInstallLocation =>
      '请先将 VibeRemote 拖入「应用程序」文件夹后再使用自动更新';
  @override
  String get updateErrDebugBuildUnsupported => '当前为开发调试版本，暂不支持应用内覆盖更新';
  @override
  String get updateErrIntegrityFailed =>
      '安装包安全校验未通过，为保护设备安全已取消更新，请重试或前往官网下载';
  @override
  String get updateErrPermissionDenied => '已取消系统授权，你可以重新点击安装或前往官网下载';
  @override
  String get updateErrInstallFailed => '更新安装未能完成，已自动恢复原版本，请重试或前往官网下载';
  @override
  String get updateErrActiveConnections => '当前有远程连接进行中，安装更新将短暂断开，并在数秒后自动重启恢复';
  @override
  String get updateErrGeneric => '暂时无法完成自动更新，请稍后重试或前往官网手动下载';
  @override
  String get updateConnectingServer => '正在连接更新服务器…';
  @override
  String get updateDefaultReleaseNote => '包含稳定性改进与体验优化';
  @override
  String get updateVerifyingShort => '验证中…';
  @override
  String get updateDownloadingShort => '下载中…';
  @override
  String get updateCheckingTitle => '正在检查更新…';
  @override
  String get updateCheckingSubtitle => '正在连接更新服务获取最新版本信息';
  @override
  String updateCurrentVersion(String version) => '当前版本 $version';
  @override
  String get updateCheckingVersionFallback => '正在核对版本信息…';
  @override
  String get updateUpToDateTitle => '已是最新版本';
  @override
  String get updateUpToDateBody => '当前运行的 VibeRemote 已是最新版本，你可以继续安心使用。';
  @override
  String get updateAvailableTitle => '发现新版本';
  @override
  String get updateReleaseNotesTitle => '更新内容';
  @override
  String get updateSkipVersion => '跳过此版本';
  @override
  String get updateLater => '稍后再说';
  @override
  String get updateDownloadAndUpdate => '立即下载并更新';
  @override
  String get updateVerifyingTitle => '正在验证安装包安全性…';
  @override
  String get updateDownloadingTitle => '正在下载新版本';
  @override
  String get updateVerifyingDetail => '下载完成，正在核验安装包完整性与签名…';
  @override
  String get updateVerifyNotice => '下载完成后将自动验证安装包完整性与开发者签名';
  @override
  String get updateCancelDownload => '取消下载';
  @override
  String get updateBackgroundDownload => '后台下载';
  @override
  String get updateInstallingTitle => '正在安装更新…';
  @override
  String get updateReadyTitle => '新版本已准备就绪';
  @override
  String get updateReadyBody =>
      '安装包安全校验已通过，重启后立即生效。屏幕录制、辅助功能等系统权限与本机配置均会自动保留。';
  @override
  String updateActiveConnectionsNotice(int activeCount) =>
      '当前有 $activeCount 个远程连接进行中，安装更新将短暂断开，并在数秒后自动重启恢复。';
  @override
  String get updateInstallLater => '稍后安装';
  @override
  String get updateInstallingRestartBtn => '正在安装并重启…';
  @override
  String get updateInstallAndRestartBtn => '立即安装并重启';
  @override
  String get updateErrorTitle => '未能完成自动更新';
  @override
  String updateErrorUnaffected(String runningLabel) =>
      '当前运行的 $runningLabel 未受任何影响，可继续正常使用。';
  @override
  String get updateOpenPortalBtn => '前往官网手动下载';
  @override
  String get updateBannerDownloading => '正在下载新版本';
  @override
  String get updateBannerVerifying => '正在验证新版本';
  @override
  String get updateBannerReady => '新版本已就绪';
  @override
  String get updateBannerAvailable => '发现新版本';
  @override
  String get updateBannerInstallAction => '立即安装';
  @override
  String get updateBannerViewAction => '查看更新';
  @override
  String workbenchUpdateCheckTooltip(String currentVersion) =>
      currentVersion.isNotEmpty ? '检查更新 · 当前 $currentVersion' : '检查更新';
  @override
  String get workbenchUpdateCheckingTooltip => '正在检查更新…';
  @override
  String workbenchUpdateAvailableTooltip(String version) =>
      '发现新版本 $version，点击查看';
  @override
  String workbenchUpdateDownloadingTooltip(String progress) =>
      '正在下载更新 ($progress)';
  @override
  String get workbenchUpdateReadyPill => '重启更新';
  @override
  String get workbenchUpdateReadyTooltip => '新版本已就绪，点击安装并重启';
  @override
  String updateNotificationTitle(String version) => 'VibeRemote $version 已发布';
  @override
  String get updateNotificationFallbackBody => '发现新版本，点击查看更新详情并一键升级';

  // --- C6: Remember Last Display & Native Menu Bar Tray ---
  @override
  String get settingsRememberLastDisplayTitle => '记住每台设备上次查看的屏幕';
  @override
  String get settingsRememberLastDisplaySubtitle =>
      '重连多屏 Mac 时自动切回上次查看的屏幕（独立分屏窗口保持各自屏幕）';
  @override
  String get settingsConfirmCloseRemoteTitle => '关闭远控窗口前确认';
  @override
  String get settingsConfirmCloseRemoteSubtitle =>
      '进入远程桌面后，点击窗口关闭按钮时弹出断开确认提示，防止误关';
  @override
  String get traySvcReady => '服务就绪';
  @override
  String get traySvcConnecting => '正在连接服务…';
  @override
  String get traySvcNotReady => '服务未就绪';
  @override
  String get traySvcIncomingOff => '已暂停被控';
  @override
  String get trayOnlineDevicesHeader => '在线设备（点击直连桌面）';
  @override
  String get trayMoreActions => '文件 / 终端 / 端口转发';
  @override
  String get trayNoOnlineDevices => '暂无其他在线设备';
  @override
  String get trayAllowIncoming => '允许本设备被控';
  @override
  String trayActiveSessions(int count) => '当前活跃连入: $count';
  @override
  String get trayOpenWorkbench => '打开工作台';
  @override
  String get trayCheckUpdates => '检查更新…';
  @override
  String get trayQuit => '退出 VibeRemote';
  @override
  String get trayTooltipBase => 'VibeRemote';
  @override
  String trayTooltipActive(int count) => 'VibeRemote · $count 个活跃连入';

  // --- V1: VIP Access Pass & Direct Access Link ---
  @override
  String get authErrInvalidPass => '通行码无效或已停用，请联系管理员获取新链接';
  @override
  String get authErrPassExpired => '该专属通行码已过有效期，请联系管理员补发新链接';
  @override
  String get authErrPassExhausted => '该专属通行码的可用次数已用完，请联系管理员补发新链接';
  @override
  String authErrRateLimitedMinutes(int minutes) => '尝试过于频繁，请 $minutes 分钟后再试';
  @override
  String get accountDirectAccessSubtitle => '专属通行账号';
  @override
  String get authUsePassEntry => '使用专属通行码';
  @override
  String get authPassTitle => '使用专属通行码激活';
  @override
  String get authPassSubtitle => '粘贴管理员发来的专属通行码、直通链接或整段分享文案即可直接登录';
  @override
  String get authPassInputHint => '粘贴通行码或直通链接（如 XXXX-XXXX-XXXX-XXXX）';
  @override
  String authPassDetectedPrefix(String formattedCode) => '已识别通行码：$formattedCode';
  @override
  String get authPassSubmitBtn => '立即激活';
  @override
  String get authPassBackToPhone => '返回手机号登录';
  @override
  String get authPassErrIncomplete => '请输入或粘贴有效的 16 位专属通行码或直通链接';
  @override
  String get passDialogTitle => '使用专属直通链接激活 VibeRemote';
  @override
  String get passDialogUnauthDesc =>
      '无需手机号或短信验证码，确认后将为你激活专属账号并自动绑定本机 Mac，立享云端设备列表与免密直连。';
  @override
  String passDialogSwitchWarning(String currentName) =>
      '当前已登录「$currentName」，继续激活将退出当前账号并切换为新的专属账号。';
  @override
  String get passDialogKeepCurrentBtn => '保持当前账号';
  @override
  String get passDialogSwitchActivateBtn => '切换并激活';
  @override
  String get passDialogActivateBtn => '立即激活';
  @override
  String get passDialogActivatingBtn => '正在激活…';
  @override
  String passDialogWelcomeToast(String displayName) => '激活成功，欢迎使用 $displayName';
  @override
  String get workbenchAdminDirectPassBtn => '免登录直通链接';
  @override
  String get accountAdminPassesTitle => '免登录直通链接';
  @override
  String get accountAdminPassesCreateToggle => '+ 生成直通链接';
  @override
  String get accountAdminPassNameLabel => '对方称呼';
  @override
  String get accountAdminPassNameHint => '例如：老板 / Alex';
  @override
  String get accountAdminPassNameRequired => '请填写 1–24 字的对方称呼';
  @override
  String get accountAdminPassMaxUsesLabel => '可激活台数';
  @override
  String accountAdminPassDevicesChip(int count) => '$count 台';
  @override
  String get accountAdminPassExpiryLabel => '有效期';
  @override
  String get accountAdminPassNoteHint => '备注（选填，如：家里 MBP + 公司 Mac mini）';
  @override
  String get accountAdminPassGenerateBtn => '生成直通链接';
  @override
  String accountAdminPassIssuedTitle(String displayName) =>
      '已为「$displayName」生成专属直通链接';
  @override
  String get accountAdminPassIssuedSecurityHint =>
      '为保障账号安全，关闭后将不再显示完整链接；后续可随时为对方补发新链接';
  @override
  String get accountAdminPassCopyShareBtn => '复制发送文案';
  @override
  String get accountAdminPassCopyLinkBtn => '复制链接';
  @override
  String get accountAdminPassCopyCodeBtn => '复制通行码';
  @override
  String accountAdminPassShareTemplate(
    String displayName,
    String activateUrl,
    String formattedCode,
  ) =>
      'Hi $displayName，这是你的 VibeRemote 专属直通链接，安装客户端后直接点击链接即可免手机号激活使用：\n$activateUrl\n\n如果聊天软件里无法直接点击链接，也可以打开 VibeRemote，在登录页底部点「使用专属通行码」粘贴下面这串通行码：\n$formattedCode';
  @override
  String get accountAdminPassCopiedShareToast => '已复制发送文案，可直接发给对方';
  @override
  String get accountAdminPassCopiedLinkToast => '已复制直通链接';
  @override
  String get accountAdminPassCopiedCodeToast => '已复制专属通行码';
  @override
  String get accountAdminPassEmptyHint => '还没有生成免登录直通链接，点击右上角即可为指定对象创建独立专属账号';
  @override
  String get accountAdminPassStatusActive => '生效中';
  @override
  String get accountAdminPassStatusExhausted => '已用尽';
  @override
  String get accountAdminPassStatusExpired => '已过期';
  @override
  String get accountAdminPassStatusRevoked => '已停用';
  @override
  String accountAdminPassUsageSummary(int used, int max, int boundDevices) =>
      '已激活 $used/$max · 已绑设备 $boundDevices 台';
  @override
  String get accountAdminPassReissueBtn => '补发';
  @override
  String get accountAdminPassDisableBtn => '停用';
  @override
  String get accountAdminPassRevokeAllBtn => '收回权限';
  @override
  String accountAdminPassDisabledToast(String displayName) =>
      '已停用「$displayName」的直通链接（已激活设备不受影响）';
  @override
  String get accountAdminPassRevokeAllTitle => '收回全部权限';
  @override
  String accountAdminPassRevokeAllConfirmMsg(String displayName) =>
      '收回「$displayName」的全部权限后，将作废所有直通链接并立即退出其全部已登录设备、断开在线连接，是否继续？';
  @override
  String get accountAdminPassRevokeAllConfirmBtn => '确认收回权限';
  @override
  String accountAdminPassRevokedAllToast(String displayName) =>
      '已收回「$displayName」的全部权限并退出其在线设备';

  // --- Pure Liquid Glass V2.1 Device Cover, Reorder & Takeover Copy ---
  @override
  String get workbenchAllDevicesNav => '全部设备';
  @override
  String get deviceCoverChangeAction => '更换设备封面';
  @override
  String get deviceCoverRestoreDefaultAction => '恢复默认封面';
  @override
  String get deviceCoverPickDialogTitle => '选择设备封面图片';
  @override
  String get deviceCoverUpdatedToast => '设备封面已更新';
  @override
  String get deviceCoverRestoredToast => '已恢复默认封面';
  @override
  String get deviceCoverInvalidImageError =>
      '不支持的图片格式，请选择 JPG、PNG 或 WebP 图片';
  @override
  String get deviceCoverUpdateFailedToast => '封面更新失败，请重试';
  @override
  String get deviceCoverRestoreFailedToast => '恢复默认封面失败，请重试';
  @override
  String get toolsDragToReorderHint => '长按右侧把手拖动排序';
  @override
  String get takeoverOccupiedBadge => '设备正在被控制';

  // --- PG-3 macOS Pure Liquid Glass V2.1 Workbench & Sequoia Settings ---
  @override
  String get workbenchSectionMyMacs => '我的 MAC';
  @override
  String get workbenchSectionContinuity => '协同与连接';
  @override
  String get workbenchNavKvm => '键鼠共享';
  @override
  String get workbenchNavDeskSync => '联动作息';
  @override
  String get workbenchStatusDirectShort => '直连';
  @override
  String get workbenchStatusInUseShort => '使用中';
  @override
  String get workbenchStatusReadyBadge => '就绪';
  @override
  String get workbenchAllowControlShort => '允许被控';
  @override
  String get workbenchMenuPermissions => '系统权限状态';
  @override
  String get workbenchMenuSwitchDarkGlass => '切换深色玻璃';
  @override
  String get workbenchMenuSwitchLightGlass => '切换浅色玻璃';
  @override
  String get workbenchMenuPreferences => '偏好设置';
  @override
  String get workbenchMenuContactFeedback => '联系与反馈';
  @override
  String get workbenchMenuCheckUpdates => '检查更新';
  @override
  String get workbenchDeviceIdLabel => '设备 ID';
  @override
  String get workbenchCopyIdButton => '复制 ID';
  @override
  String get workbenchDeviceOfflineButton => '设备离线';
  @override
  String get workbenchRemoteHelpMyIdentityTitle => '本机连接身份';
  @override
  String get workbenchRemoteHelpConnectableBadge => '可被远程连接';
  @override
  String get workbenchRemoteHelpThisDeviceId => '本设备 ID';
  @override
  String get workbenchRemoteHelpFixedPassword => '固定访问密码';
  @override
  String get workbenchRemoteHelpEditShort => '修改';
  @override
  String get workbenchRemoteHelpCopyIdentity => '复制本机连接信息';
  @override
  String get workbenchRemoteHelpCopiedIdentityToast => '已复制本机连接 ID';
  @override
  String get workbenchRemoteHelpConnectCardTitle => '发起远程连接';
  @override
  String get workbenchRemoteHelpConnectCardSubtitle => '输入对方设备 ID，选择桌面或开发工具会话模式';
  @override
  String get workbenchRemoteHelpIdPlaceholder => '输入 9 位设备 ID，如 882 104 391';
  @override
  String get workbenchRemoteHelpConnectNow => '立即连接';
  @override
  String get workbenchRemoteHelpRecentTitle => '最近直连';
  @override
  String get workbenchRemoteHelpNoRecent => '暂无最近连接记录';
  @override
  String get workbenchQuickToolsTitle => '快捷工具';
  @override
  String get workbenchQuickToolsEscClose => 'Esc 关闭';
  @override
  String get workbenchQuickToolsKvmSub => '与本机无缝跨屏控制';
  @override
  String get workbenchQuickToolsFileSub => '双向极速目录与文件传输';
  @override
  String get workbenchQuickToolsTerminalSub => '打开远程 Shell 命令行';
  @override
  String get workbenchQuickToolsPortSub => '映射远程开发端口至本机';
  @override
  String get workbenchQuickToolsKvmLayoutTitle => '键鼠摆位与多屏拓扑';
  @override
  String get workbenchQuickToolsKvmLayoutSub => '调整双机左右位置与边缘触发';
  @override
  String get workbenchQuickToolsDeskSyncTitle => '跨 Mac 联动作息';
  @override
  String get workbenchQuickToolsDeskSyncSub => '一键进入专注模式或同步锁屏';
  @override
  String get workbenchQuickToolsRestartTitle => '断开所有远控';
  @override
  String get workbenchQuickToolsRestartSub => '安全结束该设备当前的远程会话';
  @override
  String get workbenchSettingsTabGeneral => '常规';
  @override
  String get workbenchSettingsTabSecurity => '安全与防窥';
  @override
  String get workbenchSettingsTabShortcuts => '快捷键';
  @override
  String get workbenchSettingsTabCrossMac => '跨 Mac 联动';
  @override
  String get workbenchSettingsTabNetwork => '网络与直连';
  @override
  String get workbenchSettingsGeneralSubtitle => '后台服务、防休眠、画质适配与外观语言';
  @override
  String get workbenchSettingsSecuritySubtitle => '管理远程接入授权、工位黑屏护盾与系统权限';
  @override
  String get workbenchSettingsShortcutsSubtitle => '配置 macOS 系统键透传与本地控制热键';
  @override
  String get workbenchSettingsCrossMacSubtitle => '跨 Mac 键鼠共享与多机作息同步';
  @override
  String get workbenchSettingsNetworkSubtitle => '连接与直连策略、同网发现与备用中继';
  @override
  String get workbenchSettingsManageBtn => '管理';
  @override
  String get workbenchSettingsEditBtn => '编辑';
  @override
  String get workbenchSettingsPermissionsDetail => '权限明细';
  @override
  String get workbenchSettingsLocalPrivacyEscapeTitle => '本机解除隐私黑屏';
  @override
  String get workbenchSettingsShortcutControlCenter => '显隐控制中心';
  @override
  String get workbenchSettingsShortcutPip => '切换置顶巡航小窗';
  @override
  String get workbenchSettingsShortcutPrevDisplay => '切换上一个屏幕';
  @override
  String get workbenchSettingsShortcutNextDisplay => '切换下一个屏幕';
  @override
  String get workbenchSettingsPassthroughTitle => '远控时透传 macOS 系统快捷键';
  @override
  String get workbenchSettingsPassthroughSubtitle => '将 ⌘Space、⌃← / ⌃→ 直接送往远程 Mac';
  @override
  String get workbenchSettingsNetworkStatusTitle => '当前连接状态';
  @override
  String get workbenchSettingsNetworkDirectPriority => '已连上服务，优先建立点对点直连';
  @override
  String get workbenchSettingsNetworkPausedHint => '已暂停接受远程连接，仍可主动连接其他设备';
  @override
  String get workbenchSettingsNetworkConnectingHint => '正在连接服务，就绪后将优先建立点对点直连';
  @override
  String get workbenchSettingsNetworkNotReadyHint => '当前未连上服务，请检查网络或服务地址设置';
}

mixin VibeWorkbenchStringsEn implements VibeWorkbenchStrings {
  // --- Common / Relative Activity / Gateway ---
  @override
  String get commonCancel => 'Cancel';
  @override
  String get commonSave => 'Save';
  @override
  String get commonCopy => 'Copy';
  @override
  String get commonCopied => 'Copied';
  @override
  String get commonDone => 'Done';
  @override
  String get commonRetry => 'Retry';
  @override
  String get deviceStatusOnline => 'Online';
  @override
  String get deviceStatusOffline => 'Offline';
  @override
  String get deviceActiveJustNow => 'Active just now';
  @override
  String deviceActiveMinutesAgo(int mins) => 'Active ${mins}m ago';
  @override
  String deviceActiveHoursAgo(int hours) => 'Active ${hours}h ago';
  @override
  String deviceActiveDaysAgo(int days) => 'Active ${days}d ago';
  @override
  String get gatewayNotConfigured => 'Not configured';

  // --- Home Workbench ---
  @override
  String get workbenchBadgeStarport => 'Starport';
  @override
  String get workbenchNavDevices => 'My Devices';
  @override
  String get workbenchNavSettings => 'Settings';
  @override
  String workbenchOnlineCount(int count) => '$count Online';
  @override
  String get workbenchAllowIncoming => 'Allow Remote Control';
  @override
  String get workbenchSvcIncomingOff => 'Incoming Off';
  @override
  String get workbenchSvcReady => 'Ready';
  @override
  String get workbenchSvcConnecting => 'Connecting…';
  @override
  String get workbenchSvcError => 'Offline';
  @override
  String get workbenchThemeLightTooltip => 'Appearance: Light (click to switch)';
  @override
  String get workbenchThemeDarkTooltip => 'Appearance: Dark (click to switch)';
  @override
  String get workbenchThemeSystemTooltip =>
      'Appearance: System (click to switch)';
  @override
  String get workbenchContactTitle => 'Contact Us';
  @override
  String get workbenchContactSubtitle => 'Invites & Feedback';
  @override
  String get workbenchIdAssigning => 'Assigning…';
  @override
  String get workbenchDefaultUserName => 'VibeRemote User';
  @override
  String get workbenchLoginCardTitle => 'Sign In';
  @override
  String get workbenchLoginCardSubtitle => 'Sync all your Macs';
  @override
  String get workbenchPhoneLoginButton => 'Sign In with Phone';
  @override
  String get workbenchLocalIdLabel => 'ID';
  @override
  String get workbenchAdminInvitesTitle => 'Invite Codes';
  @override
  String get workbenchAdminOnlyBadge => 'Admin Only';
  @override
  String get workbenchAdminNoInvites => 'No invite codes yet';
  @override
  String get workbenchAdminCreateInvite => '+ New Invite Code';
  @override
  String get workbenchPermissionsTitle => 'macOS Permissions';
  @override
  String workbenchPermissionsSummary(int readyCount) => '$readyCount/3 Ready';
  @override
  String get workbenchPermScreenRecording => 'Screen Recording';
  @override
  String get workbenchPermAccessibility => 'Accessibility';
  @override
  String get workbenchPermInputMonitoring => 'Input Monitoring';
  @override
  String get workbenchPermAuthorize => 'Grant';
  @override
  String get workbenchPermFooterReady => 'All macOS permissions are ready';
  @override
  String get workbenchPermFooterMissing =>
      'Click missing items to open System Settings';
  @override
  String get workbenchDevicesSubtitle =>
      'One-click HD desktop · Manage all your Macs';
  @override
  String get workbenchQuickConnectOpen => 'Remote Assist';
  @override
  String get workbenchQuickConnectClose => 'Hide';
  @override
  String get workbenchRefreshDevices => 'Refresh';
  @override
  String get workbenchRefreshingDevices => 'Refreshing…';
  @override
  String get workbenchSignInSyncPrompt =>
      'Sign in to sync all your Macs and online status';
  @override
  String get workbenchQuickConnectHint =>
      'Enter Mac ID (e.g. 123 456 789) to connect';
  @override
  String get workbenchActionDesktop => 'Desktop';
  @override
  String get workbenchActionFileShort => 'Files';
  @override
  String get workbenchActionTerminalShort => 'Terminal';
  @override
  String get workbenchActionPortShort => 'Ports';
  @override
  String get workbenchActionFileTransfer => 'File Transfer';
  @override
  String get workbenchActionTerminal => 'Terminal';
  @override
  String get workbenchActionPortForward => 'Port Forwarding';
  @override
  String workbenchShortcutKeycap(int index) => '⌘$index';
  @override
  String get workbenchEmptyLoading => 'Syncing devices…';
  @override
  String get workbenchEmptyTitle => 'No Apple Devices Yet';
  @override
  String get workbenchEmptyDesc =>
      'Sign in to sync your work and home Macs, or enter a Device ID to connect.';
  @override
  String get workbenchEmptyDirectConnect => 'Connect by ID';
  @override
  String get workbenchFooterEncrypted => 'VibeRemote · End-to-End Encrypted';
  @override
  String get workbenchFooterBrand => 'VibeRemote for macOS';
  @override
  String get workbenchBackToDevices => 'My Devices';
  @override
  String get workbenchDeviceSelfBadge => 'This Mac';
  @override
  String get workbenchDeviceFromAddressBook => 'Address Book';
  @override
  String get workbenchDeviceFromFavorites => 'Favorites';
  @override
  String get workbenchDeviceFromRecent => 'Recent';
  @override
  String workbenchDeviceUserLabel(String username) => 'User $username';
  @override
  String get workbenchDeviceReadyHint => 'Ready · Choose an action to connect';
  @override
  String workbenchDeviceActiveConns(int count) =>
      count == 1 ? '1 active session' : '$count active sessions';
  @override
  String get workbenchDeviceTagAddressBook => 'Saved';
  @override
  String get workbenchDeviceTagFavorite => 'Favorite';
  @override
  String get workbenchDeviceTagRecent => 'Recent';
  @override
  String get workbenchToastUpdaterUnconfigured =>
      'Update service is not configured in this build';
  @override
  String get workbenchToastSessionExpired =>
      'Session expired. Please sign in again.';
  @override
  String get workbenchToastAccountLoadFailed =>
      'Unable to load account info. Please try again.';
  @override
  String workbenchToastInviteCopied(String code) => 'Copied invite code $code';

  // --- Device Card Remote Session Status & Remote Disconnect ---
  @override
  String get deviceInUseBadge => 'In Use';
  @override
  String deviceInUseSummary(int count) => count == 1
      ? '1 device controlling this Mac'
      : '$count devices controlling this Mac';
  @override
  String get deviceInUseCurrentDeviceTag => 'This device';
  @override
  String get deviceSessionUnknownController => 'Another device';
  @override
  String get deviceDisconnectAllButton => 'Disconnect All';
  @override
  String get deviceDisconnectingLabel => 'Disconnecting…';
  @override
  String get deviceDisconnectAllConfirmTitle => 'Disconnect All Sessions';
  @override
  String deviceDisconnectAllConfirmBody(String deviceTitle, int count) =>
      count <= 1
          ? 'Disconnect the active remote session on "$deviceTitle"?'
          : 'Disconnect all $count active remote sessions on "$deviceTitle"?';
  @override
  String get deviceDisconnectAllSuccessToast =>
      'All remote sessions disconnected';
  @override
  String get deviceDisconnectAllQueuedToast =>
      'Disconnect requested, closing sessions…';
  @override
  String get deviceDisconnectAllOfflineToast =>
      'This device is currently offline';
  @override
  String get deviceDisconnectAllFailedToast =>
      'Failed to disconnect remote sessions. Please try again.';

  // --- Local Settings ---
  @override
  String get settingsLangFollowSystem => 'System';
  @override
  String get settingsLangZhCn => '简体中文';
  @override
  String get settingsLangEn => 'English';
  @override
  String get settingsTitle => 'Host & Privacy Settings';
  @override
  String get settingsSubtitle =>
      'Host preferences, privacy screen & appearance';
  @override
  String get settingsSvcReady => 'Ready';
  @override
  String get settingsSvcConnecting => 'Connecting';
  @override
  String get settingsSvcNotReady => 'Offline';
  @override
  String get settingsAllowIncomingSubtitle =>
      'Trusted personal devices connect without confirmation';
  @override
  String get settingsPrivacyAutoMuteTitle =>
      'Auto-mute speakers in Privacy Screen';
  @override
  String get settingsPrivacyAutoMuteSubtitle =>
      'Prevent browser audio or system alerts from playing aloud';
  @override
  String get settingsDefaultPrivacyTitle =>
      'Auto-enable Privacy Screen on connect';
  @override
  String get settingsDefaultPrivacySubtitle =>
      'Automatically blank the controlled physical display on incoming or outgoing sessions';
  @override
  String get settingsDefaultLockTitle => 'Lock screen on disconnect';
  @override
  String get settingsDefaultLockSubtitle =>
      'Automatically restores display and locks after the last remote session ends';
  @override
  String get settingsKeepAwakeTitle => 'Keep Mac Awake While Idle';
  @override
  String get settingsKeepAwakeSubtitle =>
      'Prevents system sleep while idle; display can still dim';
  @override
  String get settingsDaemonTitle => 'Background Service';
  @override
  String get settingsDaemonInstalledBadge => 'Installed';
  @override
  String get settingsDaemonNotInstalledBadge => 'Not Installed';
  @override
  String get settingsDaemonCoverageDesc =>
      'Keeps this Mac reachable after quitting the app, locking the screen, or rebooting';
  @override
  String get settingsDaemonFileVaultNote =>
      'FileVault note: On Macs with FileVault enabled, macOS requires one local password unlock after reboot before the background service can start.';
  @override
  String get settingsDaemonInstallBtn => 'Install Service';
  @override
  String get settingsDaemonInstallingBtn => 'Authorizing…';
  @override
  String get settingsDaemonUninstallBtn => 'Uninstall';
  @override
  String get settingsDaemonUninstallingBtn => 'Uninstalling…';
  @override
  String get settingsDaemonNeedApplicationsHint =>
      'Move VibeRemote into /Applications before installing the background service';
  @override
  String get settingsDaemonEnableIncomingFirstHint =>
      'Enable "Allow Remote Control" above before installing the background service';
  @override
  String get settingsDaemonInstallPromptToast =>
      'Approve the macOS administrator prompt to finish installing the background service';
  @override
  String get settingsDaemonInstalledToast =>
      'Background service installed and active';
  @override
  String get settingsDaemonUninstallConfirmTitle =>
      'Uninstall background service?';
  @override
  String get settingsDaemonUninstallConfirmBody =>
      'This removes the system background service, stops background incoming access, and restarts the app window after administrator approval.';
  @override
  String get settingsDaemonUninstallConfirmAction => 'Uninstall';
  @override
  String get settingsDaemonUninstallPromptToast =>
      'Approve the macOS administrator prompt to uninstall the background service';
  @override
  String get settingsDaemonUninstalledToast =>
      'Background service uninstalled';
  @override
  String get settingsClamshellTip =>
      'Clamshell tip: Click + in the remote top bar to create a virtual display, or use an external display adapter';
  @override
  String get settingsPermanentPasswordTitle => 'Permanent Password';
  @override
  String get settingsPermanentPasswordSet => 'Set';
  @override
  String get settingsPermanentPasswordUnset => 'Not Set';
  @override
  String get settingsPermanentPasswordSubtitle =>
      'Same-account Macs connect passwordlessly; set one for cross-account access';
  @override
  String get settingsPermanentPasswordEdit => 'Change';
  @override
  String get settingsPermanentPasswordCreate => 'Set Password';
  @override
  String get settingsAppearanceTitle => 'Appearance';
  @override
  String get settingsAppearanceLight => 'Light';
  @override
  String get settingsAppearanceDark => 'Dark';
  @override
  String get settingsAppearanceSystem => 'System';
  @override
  String get settingsLanguageTitle => 'Language';
  @override
  String get settingsUpdateChecking => 'Checking…';
  @override
  String get settingsUpdateUpToDate => 'Up to Date';
  @override
  String get settingsUpdateCheckAgain => 'Check Again';
  @override
  String settingsUpdateVersionAvailable(String version) => '$version available';
  @override
  String get settingsUpdateNewAvailable => 'Update available';
  @override
  String get settingsUpdateNow => 'Update Now';
  @override
  String get settingsUpdateViewProgress => 'View Progress';
  @override
  String get settingsAboutSubtitle => 'Remote Desktop for Mac';
  @override
  String get settingsUpdateCheck => 'Check for Updates';
  @override
  String get settingsGatewayTitle => 'Relay Service';
  @override
  String get settingsGatewayExpand => 'Details';
  @override
  String get settingsGatewayCollapse => 'Hide Details';
  @override
  String get settingsGatewayIdServer => 'ID Server';
  @override
  String get settingsGatewayRelayServer => 'Relay Server';
  @override
  String get settingsGatewayRelayDefault => 'Follow ID Server';
  @override
  String get settingsGatewayApiServer => 'Directory API';
  @override
  String get settingsGatewayUnconfigured => 'Not configured';
  @override
  String get settingsBackupRelayTitle => 'Backup High-Bandwidth Relay (Optional)';
  @override
  String get settingsBackupRelaySubtitle =>
      'Leave empty for default relay; supports host or host:port';
  @override
  String get settingsBackupRelayHint => 'relay-tokyo.example.com:21117';
  @override
  String get settingsBackupRelayClear => 'Clear';
  @override
  String get settingsBackupRelaySavedToast => 'Backup relay saved';
  @override
  String get settingsBackupRelayClearedToast =>
      'Backup relay cleared; using default';
  @override
  String get settingsAutoRelayOnQosTitle =>
      'Auto-switch to Relay on UDP degradation';
  @override
  String get settingsAutoRelayOnQosSubtitle =>
      'Automatically switch to backup relay when direct UDP sustains heavy loss or high delay';
  @override
  String get settingsBackupRelayErrScheme =>
      'Do not include a protocol scheme (e.g. http://)';
  @override
  String get settingsBackupRelayErrWhitespace =>
      'Address must not contain spaces';
  @override
  String get settingsBackupRelayErrInvalidChars =>
      'Contains invalid characters (/ ? # @ not allowed)';
  @override
  String get settingsBackupRelayErrTooLong =>
      'Address must be 253 characters or fewer';
  @override
  String get settingsBackupRelayErrInvalidPort =>
      'Port must be an integer between 1 and 65535';
  @override
  String get settingsBackupRelayErrInvalidHost =>
      'Enter a valid hostname, IPv4, or [IPv6] address';
  @override
  String get settingsHotkeysTitle => 'Custom Hotkeys';
  @override
  String get settingsHotkeysSubtitle =>
      'Displays, Floating Orb, Mini Window, release key, files & HUD';
  @override
  String get settingsAutoHiDpiTitle => 'Auto-Match HiDPI on Connect';
  @override
  String get settingsAutoHiDpiSubtitle =>
      'Match local HiDPI logical resolution on connect and restore on disconnect';
  @override
  String get settingsCapsLockPassthroughTitle =>
      'CapsLock Input Switch Passthrough';
  @override
  String get settingsCapsLockPassthroughSubtitle =>
      'Forward CapsLock to switch remote IME on Mac-to-Mac sessions without toggling local CapsLock';
  @override
  String settingsPermissionsSummary({
    required bool screenRecording,
    required bool accessibility,
    required bool inputMonitoring,
  }) =>
      'Screen ${screenRecording ? "✓" : "✗"} · Accessibility ${accessibility ? "✓" : "✗"} · Input ${inputMonitoring ? "✓" : "✗"}';
  @override
  String get settingsOpenSystemSettings => 'System Settings ↗';
  @override
  String get settingsContactCardTitle => 'Contact & Support';
  @override
  String get settingsContactCardSubtitle =>
      'Partnerships, product feedback, or invite codes via WeChat';

  // --- Contact Modal ---
  @override
  String get contactBarrierLabel => 'Close Contact Dialog';
  @override
  String get contactSaveQrDialogTitle => 'Save WeChat QR Code';
  @override
  String get contactQrSavedNotice =>
      'QR code saved. Scan it in WeChat to connect.';
  @override
  String get contactQrSaveFailedNotice =>
      'Failed to save. Please try again or scan directly with WeChat.';
  @override
  String get contactInviteTitle => 'Get an Invite Code';
  @override
  String get contactInviteSubtitle =>
      'Scan with WeChat and note "Invite Code" to request access';
  @override
  String get contactGeneralSubtitle =>
      'Reach out for partnerships, feedback, or invite codes';
  @override
  String get contactChipInvite => 'Request Invite Code';
  @override
  String get contactChipBusiness => 'Feedback & Partnerships';
  @override
  String get contactQrSemanticLabel => 'VibeRemote WeChat QR Code';
  @override
  String get contactQrLoadFailed => 'Failed to load QR code';
  @override
  String get contactScanHint =>
      'Scan in WeChat and note "Invite Code" or "Feedback"';
  @override
  String get contactSaveQrButton => 'Save QR Code';
  @override
  String get contactSavingQrButton => 'Saving…';
  @override
  String get contactBackToInviteButton => 'Back to Invite';
  @override
  String get contactGotItButton => 'Got It';

  // --- Auth Service & Auth Modal ---
  @override
  String get authRegistrationOpenHint =>
      'New phone numbers create an account automatically';
  @override
  String get authRegistrationClosedHint =>
      'New registrations are currently closed';
  @override
  String get authRegistrationInviteHint =>
      'Invite-only registration · New accounts require an invite code';
  @override
  String get authErrInvalidPhone =>
      'Enter a valid 11-digit Mainland China phone number';
  @override
  String get authErrInviteRequired =>
      'Registration is invite-only. Please enter an invite code.';
  @override
  String get authErrInvalidInvite =>
      'Invalid or exhausted invite code. Please check and try again.';
  @override
  String get authErrAccountDisabled =>
      'This account is currently unavailable. Please try again later.';
  @override
  String get authErrCaptchaRequired =>
      'Complete a quick verification before resending';
  @override
  String authErrRateLimitedRetry(int seconds) =>
      'Too many requests. Try again in ${seconds}s.';
  @override
  String get authErrRateLimitedSend =>
      'Sending too frequently. Please try again later.';
  @override
  String get authErrRateLimitedGeneric =>
      'Too many requests. Please try again later.';
  @override
  String get authErrSmsPhoneHourlyLimit =>
      'Too many codes requested for this number. Please try again later.';
  @override
  String get authErrSmsDailyLimit =>
      'Daily verification code limit reached. Please try again tomorrow.';
  @override
  String get authErrSmsBudgetExceeded =>
      'SMS service is busy. Please try again later.';
  @override
  String get authErrInvalidOtp =>
      'Invalid or expired verification code. Please check your SMS and retry.';
  @override
  String get authErrInvalidCode =>
      'Incorrect verification code. Please check your SMS and retry.';
  @override
  String get authErrCodeExpired =>
      'Verification code expired. Please request a new one.';
  @override
  String get authErrOtpLocked =>
      'Too many failed attempts. Please try again in 15 minutes.';
  @override
  String get authErrInvalidRebindTicket =>
      'Previous phone verification expired. Please verify again.';
  @override
  String get authErrPhoneAlreadyBound =>
      'This phone number is already linked to another account.';
  @override
  String get authErrDeviceQuotaExceeded =>
      'Device limit reached. Please remove an unused device first.';
  @override
  String get authErrNetwork =>
      'Network connection error. Check your network and try again.';
  @override
  String get authErrServiceBusy =>
      'Service is temporarily busy. Please try again later.';
  @override
  String get authErrGeneric =>
      'Action could not be completed. Please try again.';
  @override
  String get authBarrierLabel => 'Close Sign In Dialog';
  @override
  String get authErrAgreeTerms =>
      'Please read and agree to the Terms of Service and Privacy Policy';
  @override
  String get authErrCaptchaFailed =>
      'Not aligned or dragged too fast. Please try again.';
  @override
  String get authErrInviteIncomplete => 'Please enter the full invite code';
  @override
  String authErrCodeLength(int length) =>
      'Enter the $length-digit verification code';
  @override
  String authQuotaExceededNotice(int boundCount, int maxDevices) =>
      'Device limit reached ($boundCount/$maxDevices). Remove an older device in Account Settings.';
  @override
  String get authDefaultDeviceName => 'My Mac';
  @override
  String get authErrNicknameLength => 'Display name must be 2–24 characters';
  @override
  String get authSignInTitle => 'Sign In to VibeRemote';
  @override
  String get authSignInSubtitle => 'Connect and sync all your Macs';
  @override
  String get authPhoneHint => '11-digit phone number';
  @override
  String get authSmsCodeHint => 'Verification code';
  @override
  String get authGetCodeButton => 'Get Code';
  @override
  String get authAgreePrefix => 'I agree to the ';
  @override
  String get authAgreeTerms => 'Terms of Service';
  @override
  String get authAgreeAnd => ' and ';
  @override
  String get authAgreePrivacy => 'Privacy Policy';
  @override
  String get authPrimaryCta => 'Sign In / Sign Up';
  @override
  String get authContactForInviteLink => 'Get Invite →';
  @override
  String get authSkipSignIn => 'Not Now';
  @override
  String get authInviteBadge => 'Invite Only';
  @override
  String get authInviteTitle => 'Enter Invite Code';
  @override
  String get authInviteSubtitle => 'Registration is currently invite-only';
  @override
  String authInvitePhoneLabel(String maskedPhone) => 'Phone: +86 $maskedPhone';
  @override
  String get authInviteHelper =>
      'A verification code will be sent after verifying your invite';
  @override
  String get authInviteSubmit => 'Verify & Send Code';
  @override
  String get authInviteNoCodeQuestion => 'Need an invite code?';
  @override
  String get authInviteScanAuthor => 'Scan to Request →';
  @override
  String get authInviteBackToPhone => 'Change Phone Number';
  @override
  String get authOtpTitle => 'Enter Verification Code';
  @override
  String authOtpSentTo(String maskedPhone) => 'Sent to +86 $maskedPhone';
  @override
  String authOtpResendCountdown(int seconds) => 'Resend in ${seconds}s';
  @override
  String get authOtpResendButton => 'Resend Code';
  @override
  String get authOtpSubmit => 'Verify & Sign In';
  @override
  String get authChangePhoneButton => 'Change Phone';
  @override
  String get authOnboardingTitle => 'Welcome to VibeRemote';
  @override
  String get authOnboardingSubtitle => 'Name your account and this Mac';
  @override
  String get authOnboardingNicknameLabel => 'Your Name';
  @override
  String get authOnboardingNicknameHint => 'Enter your display name';
  @override
  String get authOnboardingDeviceLabel => 'This Mac Name';
  @override
  String get authOnboardingDeviceHint => 'e.g. Work MacBook Pro';
  @override
  String get authOnboardingSubmit => 'Get Started';
  @override
  String get authCaptchaVerifying => 'Verifying…';
  @override
  String get authCaptchaRelease => 'Release to verify';
  @override
  String get authCaptchaDragHint => 'Drag slider to align target';

  // --- Account Center Modal ---
  @override
  String get accountBarrierLabel => 'Close Account Settings';
  @override
  String get accountNicknameUpdated => 'Display name updated';
  @override
  String get accountPasswordlessEnabled =>
      'Passwordless access enabled for your Macs';
  @override
  String get accountPasswordlessDisabled =>
      'Passwordless access disabled; password required';
  @override
  String get accountRemoveDeviceTitle => 'Remove Device';
  @override
  String accountRemoveDeviceConfirmMsg(String deviceTitle) =>
      'Removing "$deviceTitle" signs it out and disables passwordless access. Continue?';
  @override
  String get accountRemoveDeviceConfirmBtn => 'Remove';
  @override
  String accountDeviceRemoved(String deviceTitle) => 'Removed "$deviceTitle"';
  @override
  String get accountCurrentDeviceBound =>
      'This Mac is now linked to your account';
  @override
  String get accountRevokeOthersTitle => 'Sign Out Other Devices';
  @override
  String get accountRevokeOthersConfirmMsg =>
      'All other signed-in devices will be signed out immediately. Continue?';
  @override
  String get accountRevokeOthersSuccess => 'Signed out all other devices';
  @override
  String accountInviteCreated(String code) => 'Created invite code $code';
  @override
  String accountInviteRevoked(String code) => 'Revoked invite code $code';
  @override
  String get accountOldSmsSent =>
      'Verification code sent to your current phone';
  @override
  String get accountOldPhoneVerified =>
      'Current phone verified. Enter your new number.';
  @override
  String get accountNewSmsSent => 'Verification code sent to your new phone';
  @override
  String get accountPhoneChanged => 'Phone number updated';
  @override
  String get accountDeleteSmsSent => 'Deletion code sent to your linked phone';
  @override
  String get accountDeleteConfirmRequired =>
      'Please check the confirmation box first';
  @override
  String get accountEditNicknameBtn => 'Edit Name';
  @override
  String accountDevicesHeader(int boundCount, int maxDevices) =>
      'Signed-In Devices ($boundCount / $maxDevices)';
  @override
  String get accountCurrentUnboundNotice =>
      'This Mac is not linked yet. Remove an older device, then link it.';
  @override
  String get accountBindCurrentBtn => 'Link This Mac';
  @override
  String get accountNoDevices => 'No linked devices yet';
  @override
  String get accountCurrentDeviceBadge => 'This Mac';
  @override
  String get accountRemoveBtn => 'Remove';
  @override
  String get accountPasswordlessTitle => 'Passwordless Access';
  @override
  String get accountPasswordlessSubtitle =>
      'One-click connect between Macs on your account';
  @override
  String get accountRebindPhoneTitle => 'Change Phone Number';
  @override
  String accountRebindPhoneCurrent(String maskedPhone) =>
      'Linked: $maskedPhone';
  @override
  String get accountInviteCollapse => 'Collapse';
  @override
  String get accountInviteMaxUsesLabel => 'Max Uses';
  @override
  String accountInviteUsesChip(int count) =>
      count == 1 ? '1 use' : '$count uses';
  @override
  String get accountInviteExpiryLabel => 'Expires';
  @override
  String accountInviteDaysChip(int days) => '${days}d';
  @override
  String get accountInviteNoteHint => 'Note (e.g. For a friend)';
  @override
  String get accountInviteGenerateBtn => 'Create';
  @override
  String get accountInviteEmptyHint =>
      'No invite codes yet. Click above to create one.';
  @override
  String get accountInviteRevokedBadge => 'Revoked';
  @override
  String get accountInviteExhaustedBadge => 'Used Up';
  @override
  String get accountInviteExpiredBadge => 'Expired';
  @override
  String accountInviteUsedCount(int used, int max) => '$used/$max used';
  @override
  String get accountInviteRevokeBtn => 'Revoke';
  @override
  String get accountBackToSettings => 'Account';
  @override
  String get accountRebindStep1Title => 'Change Phone · Step 1: Verify Current';
  @override
  String get accountRebindStep2Title => 'Change Phone · Step 2: Link New';
  @override
  String accountRebindStep1Desc(String maskedPhone) =>
      'Verify your current number +86 $maskedPhone first';
  @override
  String get accountCode6Hint => '6-digit verification code';
  @override
  String get accountNextStepBtn => 'Next';
  @override
  String get accountRebindStep2Desc =>
      'Enter your new phone number and verify via SMS';
  @override
  String get accountNewPhoneHint => 'New 11-digit phone number';
  @override
  String get accountNewCodeHint => '6-digit code for new phone';
  @override
  String get accountRebindRevokeOthers =>
      'Sign out all other devices after changing';
  @override
  String get accountRebindConfirmBtn => 'Confirm Change';
  @override
  String get accountDeleteTitle => 'Delete Account';
  @override
  String get accountDeleteWarning =>
      'Deleting your account immediately signs out all devices and permanently erases your device list and settings. This cannot be undone.';
  @override
  String accountDeleteSendHint(String maskedPhone) =>
      'Send a deletion code to +86 $maskedPhone';
  @override
  String get accountDeleteConfirmCheck =>
      'I understand and confirm permanent account deletion';
  @override
  String get accountDeleteConfirmBtn => 'Delete Permanently';
  @override
  String get accountSignOutBtn => 'Sign Out';

  // --- Auto-Update Controller & Dialog ---
  @override
  String get updateBarrierLabel => 'Close Update Dialog';
  @override
  String get updateErrHigherMacOS => 'a newer macOS';
  @override
  String get updateErrNetwork =>
      'Unable to reach the update server. Check your network and try again.';
  @override
  String updateErrUnsupportedMacOS(String minMacOS) =>
      'This update requires $minMacOS or later and cannot be installed on this macOS version.';
  @override
  String get updateErrInvalidInstallLocation =>
      'Move VibeRemote to your Applications folder before using in-app updates.';
  @override
  String get updateErrDebugBuildUnsupported =>
      'In-app updates are disabled for development debug builds.';
  @override
  String get updateErrIntegrityFailed =>
      'Package integrity verification failed. Update canceled for safety. Retry or download from the website.';
  @override
  String get updateErrPermissionDenied =>
      'System authorization was canceled. Try installing again or download from the website.';
  @override
  String get updateErrInstallFailed =>
      'Update installation failed and your previous version was restored. Retry or download from the website.';
  @override
  String get updateErrActiveConnections =>
      'Active remote sessions will briefly disconnect during installation and recover after restart.';
  @override
  String get updateErrGeneric =>
      'Unable to complete the update right now. Retry later or download manually from the website.';
  @override
  String get updateConnectingServer => 'Connecting to update server…';
  @override
  String get updateDefaultReleaseNote =>
      'Includes stability improvements and refinements';
  @override
  String get updateVerifyingShort => 'Verifying…';
  @override
  String get updateDownloadingShort => 'Downloading…';
  @override
  String get updateCheckingTitle => 'Checking for Updates…';
  @override
  String get updateCheckingSubtitle =>
      'Contacting the update server for the latest release';
  @override
  String updateCurrentVersion(String version) => 'Current version $version';
  @override
  String get updateCheckingVersionFallback => 'Checking version info…';
  @override
  String get updateUpToDateTitle => 'Up to Date';
  @override
  String get updateUpToDateBody =>
      'You are running the latest version of VibeRemote.';
  @override
  String get updateAvailableTitle => 'Update Available';
  @override
  String get updateReleaseNotesTitle => 'What’s New';
  @override
  String get updateSkipVersion => 'Skip Version';
  @override
  String get updateLater => 'Later';
  @override
  String get updateDownloadAndUpdate => 'Download & Update';
  @override
  String get updateVerifyingTitle => 'Verifying Update…';
  @override
  String get updateDownloadingTitle => 'Downloading Update';
  @override
  String get updateVerifyingDetail =>
      'Download complete. Verifying package integrity and signature…';
  @override
  String get updateVerifyNotice =>
      'Package integrity and Developer ID signature are verified automatically';
  @override
  String get updateCancelDownload => 'Cancel';
  @override
  String get updateBackgroundDownload => 'Background';
  @override
  String get updateInstallingTitle => 'Installing Update…';
  @override
  String get updateReadyTitle => 'Ready to Install';
  @override
  String get updateReadyBody =>
      'Verification passed. Restart to apply the update. macOS permissions and local settings are preserved.';
  @override
  String updateActiveConnectionsNotice(int activeCount) => activeCount == 1
      ? '1 active remote session will briefly disconnect and reconnect after restart.'
      : '$activeCount active remote sessions will briefly disconnect and reconnect after restart.';
  @override
  String get updateInstallLater => 'Later';
  @override
  String get updateInstallingRestartBtn => 'Installing…';
  @override
  String get updateInstallAndRestartBtn => 'Install & Restart';
  @override
  String get updateErrorTitle => 'Update Failed';
  @override
  String updateErrorUnaffected(String runningLabel) =>
      'Your current $runningLabel installation is unaffected and ready to use.';
  @override
  String get updateOpenPortalBtn => 'Download Manually';
  @override
  String get updateBannerDownloading => 'Downloading Update';
  @override
  String get updateBannerVerifying => 'Verifying Update';
  @override
  String get updateBannerReady => 'Update Ready';
  @override
  String get updateBannerAvailable => 'Update Available';
  @override
  String get updateBannerInstallAction => 'Install Now';
  @override
  String get updateBannerViewAction => 'View Update';
  @override
  String workbenchUpdateCheckTooltip(String currentVersion) =>
      currentVersion.isNotEmpty
          ? 'Check for Updates · Current $currentVersion'
          : 'Check for Updates';
  @override
  String get workbenchUpdateCheckingTooltip => 'Checking for Updates…';
  @override
  String workbenchUpdateAvailableTooltip(String version) =>
      'Update $version available — click to view';
  @override
  String workbenchUpdateDownloadingTooltip(String progress) =>
      'Downloading update ($progress)';
  @override
  String get workbenchUpdateReadyPill => 'Restart';
  @override
  String get workbenchUpdateReadyTooltip =>
      'Update ready — click to install and restart';
  @override
  String updateNotificationTitle(String version) =>
      'VibeRemote $version Available';
  @override
  String get updateNotificationFallbackBody =>
      'A new version is ready. Click to view release notes and update.';

  // --- C6: Remember Last Display & Native Menu Bar Tray ---
  @override
  String get settingsRememberLastDisplayTitle =>
      'Remember last viewed display per device';
  @override
  String get settingsRememberLastDisplaySubtitle =>
      'Automatically restore your last viewed screen when reconnecting (detached display windows keep their own screen)';
  @override
  String get settingsConfirmCloseRemoteTitle =>
      'Confirm before closing remote window';
  @override
  String get settingsConfirmCloseRemoteSubtitle =>
      'Ask for confirmation when closing an active remote desktop window to prevent accidental disconnects';
  @override
  String get traySvcReady => 'Ready';
  @override
  String get traySvcConnecting => 'Connecting…';
  @override
  String get traySvcNotReady => 'Offline';
  @override
  String get traySvcIncomingOff => 'Incoming Paused';
  @override
  String get trayOnlineDevicesHeader => 'Online Devices (Click for Desktop)';
  @override
  String get trayMoreActions => 'File / Terminal / Port Forward';
  @override
  String get trayNoOnlineDevices => 'No other online devices';
  @override
  String get trayAllowIncoming => 'Allow Incoming Connections';
  @override
  String trayActiveSessions(int count) => 'Active incoming sessions: $count';
  @override
  String get trayOpenWorkbench => 'Open Workbench';
  @override
  String get trayCheckUpdates => 'Check for Updates…';
  @override
  String get trayQuit => 'Quit VibeRemote';
  @override
  String get trayTooltipBase => 'VibeRemote';
  @override
  String trayTooltipActive(int count) => count == 1
      ? 'VibeRemote · 1 active incoming session'
      : 'VibeRemote · $count active incoming sessions';

  // --- V1: VIP Access Pass & Direct Access Link ---
  @override
  String get authErrInvalidPass =>
      'This access pass is invalid or disabled. Ask your admin for a new link.';
  @override
  String get authErrPassExpired =>
      'This access pass has expired. Ask your admin for a fresh link.';
  @override
  String get authErrPassExhausted =>
      'This access pass has reached its activation limit. Ask your admin for a new link.';
  @override
  String authErrRateLimitedMinutes(int minutes) =>
      'Too many attempts. Please try again in $minutes min.';
  @override
  String get accountDirectAccessSubtitle => 'Direct Access';
  @override
  String get authUsePassEntry => 'Use Access Pass';
  @override
  String get authPassTitle => 'Activate with Access Pass';
  @override
  String get authPassSubtitle =>
      'Paste the access pass, direct link, or full invite message from your admin';
  @override
  String get authPassInputHint =>
      'Paste pass code or link (e.g. XXXX-XXXX-XXXX-XXXX)';
  @override
  String authPassDetectedPrefix(String formattedCode) =>
      'Recognized pass: $formattedCode';
  @override
  String get authPassSubmitBtn => 'Activate Now';
  @override
  String get authPassBackToPhone => 'Back to Phone Sign-In';
  @override
  String get authPassErrIncomplete =>
      'Please enter or paste a valid 16-character access pass or direct link';
  @override
  String get passDialogTitle => 'Activate with Direct Access Link';
  @override
  String get passDialogUnauthDesc =>
      'No phone number or SMS code needed. Confirm to activate your account, link this Mac, and sync your devices.';
  @override
  String passDialogSwitchWarning(String currentName) =>
      'Signed in as "$currentName". Continuing will sign out of this account and switch to the new direct-access account.';
  @override
  String get passDialogKeepCurrentBtn => 'Keep Current Account';
  @override
  String get passDialogSwitchActivateBtn => 'Switch & Activate';
  @override
  String get passDialogActivateBtn => 'Activate Now';
  @override
  String get passDialogActivatingBtn => 'Activating…';
  @override
  String passDialogWelcomeToast(String displayName) =>
      'Activated! Welcome, $displayName';
  @override
  String get workbenchAdminDirectPassBtn => 'Direct Access Link';
  @override
  String get accountAdminPassesTitle => 'Direct Access Links';
  @override
  String get accountAdminPassesCreateToggle => '+ New Direct Link';
  @override
  String get accountAdminPassNameLabel => 'Recipient Name';
  @override
  String get accountAdminPassNameHint => 'e.g. Boss / Alex';
  @override
  String get accountAdminPassNameRequired =>
      'Please enter a name (1–24 characters)';
  @override
  String get accountAdminPassMaxUsesLabel => 'Device Activations';
  @override
  String accountAdminPassDevicesChip(int count) =>
      count == 1 ? '1 device' : '$count devices';
  @override
  String get accountAdminPassExpiryLabel => 'Expires';
  @override
  String get accountAdminPassNoteHint =>
      'Note (optional, e.g. Home MBP + Office Mac mini)';
  @override
  String get accountAdminPassGenerateBtn => 'Generate Link';
  @override
  String accountAdminPassIssuedTitle(String displayName) =>
      'Direct access link ready for "$displayName"';
  @override
  String get accountAdminPassIssuedSecurityHint =>
      'For security, the full link is shown only once. You can reissue a new link anytime.';
  @override
  String get accountAdminPassCopyShareBtn => 'Copy Share Message';
  @override
  String get accountAdminPassCopyLinkBtn => 'Copy Link';
  @override
  String get accountAdminPassCopyCodeBtn => 'Copy Pass Code';
  @override
  String accountAdminPassShareTemplate(
    String displayName,
    String activateUrl,
    String formattedCode,
  ) =>
      'Hi $displayName, here is your VibeRemote direct access link. After installing the app, click it to activate without a phone number:\n$activateUrl\n\nIf the link is not clickable, open VibeRemote, choose "Use Access Pass" at the bottom of the sign-in window, and paste this code:\n$formattedCode';
  @override
  String get accountAdminPassCopiedShareToast => 'Share message copied';
  @override
  String get accountAdminPassCopiedLinkToast => 'Direct access link copied';
  @override
  String get accountAdminPassCopiedCodeToast => 'Access pass copied';
  @override
  String get accountAdminPassEmptyHint =>
      'No direct access links yet. Click above to create a dedicated account link.';
  @override
  String get accountAdminPassStatusActive => 'Active';
  @override
  String get accountAdminPassStatusExhausted => 'Used Up';
  @override
  String get accountAdminPassStatusExpired => 'Expired';
  @override
  String get accountAdminPassStatusRevoked => 'Disabled';
  @override
  String accountAdminPassUsageSummary(int used, int max, int boundDevices) =>
      'Activated $used/$max · $boundDevices linked';
  @override
  String get accountAdminPassReissueBtn => 'Reissue';
  @override
  String get accountAdminPassDisableBtn => 'Disable';
  @override
  String get accountAdminPassRevokeAllBtn => 'Revoke Access';
  @override
  String accountAdminPassDisabledToast(String displayName) =>
      'Disabled direct link for "$displayName" (already linked devices remain active)';
  @override
  String get accountAdminPassRevokeAllTitle => 'Revoke All Access';
  @override
  String accountAdminPassRevokeAllConfirmMsg(String displayName) =>
      'Revoking all access for "$displayName" will disable all links and immediately sign out and disconnect every linked device. Continue?';
  @override
  String get accountAdminPassRevokeAllConfirmBtn => 'Revoke All Access';
  @override
  String accountAdminPassRevokedAllToast(String displayName) =>
      'Revoked all access and signed out devices for "$displayName"';

  // --- Pure Liquid Glass V2.1 Device Cover, Reorder & Takeover Copy ---
  @override
  String get workbenchAllDevicesNav => 'All Devices';
  @override
  String get deviceCoverChangeAction => 'Change Cover';
  @override
  String get deviceCoverRestoreDefaultAction => 'Restore Default Cover';
  @override
  String get deviceCoverPickDialogTitle => 'Choose Device Cover';
  @override
  String get deviceCoverUpdatedToast => 'Device cover updated';
  @override
  String get deviceCoverRestoredToast => 'Default cover restored';
  @override
  String get deviceCoverInvalidImageError =>
      'Unsupported image format. Please choose a JPG, PNG, or WebP file.';
  @override
  String get deviceCoverUpdateFailedToast =>
      'Failed to update cover. Please try again.';
  @override
  String get deviceCoverRestoreFailedToast =>
      'Failed to restore default cover. Please try again.';
  @override
  String get toolsDragToReorderHint => 'Press and hold handle to reorder';
  @override
  String get takeoverOccupiedBadge => 'Device In Use';

  // --- PG-3 macOS Pure Liquid Glass V2.1 Workbench & Sequoia Settings ---
  @override
  String get workbenchSectionMyMacs => 'MY MACS';
  @override
  String get workbenchSectionContinuity => 'CONTINUITY & HELP';
  @override
  String get workbenchNavKvm => 'Keyboard & Mouse';
  @override
  String get workbenchNavDeskSync => 'Desk Sync';
  @override
  String get workbenchStatusDirectShort => 'Direct';
  @override
  String get workbenchStatusInUseShort => 'In Use';
  @override
  String get workbenchStatusReadyBadge => 'Ready';
  @override
  String get workbenchAllowControlShort => 'Allow Control';
  @override
  String get workbenchMenuPermissions => 'Permissions';
  @override
  String get workbenchMenuSwitchDarkGlass => 'Switch to Dark Glass';
  @override
  String get workbenchMenuSwitchLightGlass => 'Switch to Light Glass';
  @override
  String get workbenchMenuPreferences => 'Settings';
  @override
  String get workbenchMenuContactFeedback => 'Contact & Feedback';
  @override
  String get workbenchMenuCheckUpdates => 'Check for Updates';
  @override
  String get workbenchDeviceIdLabel => 'Device ID';
  @override
  String get workbenchCopyIdButton => 'Copy ID';
  @override
  String get workbenchDeviceOfflineButton => 'Offline';
  @override
  String get workbenchRemoteHelpMyIdentityTitle => 'This Mac';
  @override
  String get workbenchRemoteHelpConnectableBadge => 'Ready to Connect';
  @override
  String get workbenchRemoteHelpThisDeviceId => 'This Device ID';
  @override
  String get workbenchRemoteHelpFixedPassword => 'Permanent Password';
  @override
  String get workbenchRemoteHelpEditShort => 'Edit';
  @override
  String get workbenchRemoteHelpCopyIdentity => 'Copy Connection Info';
  @override
  String get workbenchRemoteHelpCopiedIdentityToast => 'Connection ID copied';
  @override
  String get workbenchRemoteHelpConnectCardTitle => 'Connect to a Mac';
  @override
  String get workbenchRemoteHelpConnectCardSubtitle =>
      'Enter a 9-digit device ID and choose a session mode';
  @override
  String get workbenchRemoteHelpIdPlaceholder =>
      'Enter 9-digit ID, e.g. 882 104 391';
  @override
  String get workbenchRemoteHelpConnectNow => 'Connect Now';
  @override
  String get workbenchRemoteHelpRecentTitle => 'Recent';
  @override
  String get workbenchRemoteHelpNoRecent => 'No recent direct connections';
  @override
  String get workbenchQuickToolsTitle => 'Quick Tools';
  @override
  String get workbenchQuickToolsEscClose => 'Esc to Close';
  @override
  String get workbenchQuickToolsKvmSub =>
      'Seamless cursor & keyboard sharing across Macs';
  @override
  String get workbenchQuickToolsFileSub => 'Fast two-way folder & file transfer';
  @override
  String get workbenchQuickToolsTerminalSub => 'Open a remote shell session';
  @override
  String get workbenchQuickToolsPortSub => 'Forward remote dev ports locally';
  @override
  String get workbenchQuickToolsKvmLayoutTitle => 'Display Topology & Edges';
  @override
  String get workbenchQuickToolsKvmLayoutSub =>
      'Arrange Mac positions and screen edges';
  @override
  String get workbenchQuickToolsDeskSyncTitle => 'Cross-Mac Desk Sync';
  @override
  String get workbenchQuickToolsDeskSyncSub =>
      'Sync Focus mode and lock screen together';
  @override
  String get workbenchQuickToolsRestartTitle => 'Disconnect All Sessions';
  @override
  String get workbenchQuickToolsRestartSub =>
      'End active remote sessions on this Mac';
  @override
  String get workbenchSettingsTabGeneral => 'General';
  @override
  String get workbenchSettingsTabSecurity => 'Security & Privacy';
  @override
  String get workbenchSettingsTabShortcuts => 'Shortcuts';
  @override
  String get workbenchSettingsTabCrossMac => 'Cross-Mac';
  @override
  String get workbenchSettingsTabNetwork => 'Network & Direct';
  @override
  String get workbenchSettingsGeneralSubtitle =>
      'Background service, keep awake, display & appearance';
  @override
  String get workbenchSettingsSecuritySubtitle =>
      'Remote access control, privacy screen & macOS permissions';
  @override
  String get workbenchSettingsShortcutsSubtitle =>
      'System shortcut passthrough and local hotkeys';
  @override
  String get workbenchSettingsCrossMacSubtitle =>
      'Shared keyboard & mouse and cross-Mac Focus sync';
  @override
  String get workbenchSettingsNetworkSubtitle =>
      'Connection status, direct peering and backup relay';
  @override
  String get workbenchSettingsManageBtn => 'Manage';
  @override
  String get workbenchSettingsEditBtn => 'Edit';
  @override
  String get workbenchSettingsPermissionsDetail => 'Permissions';
  @override
  String get workbenchSettingsLocalPrivacyEscapeTitle =>
      'Local Privacy Screen Escape';
  @override
  String get workbenchSettingsShortcutControlCenter => 'Toggle Control Center';
  @override
  String get workbenchSettingsShortcutPip => 'Toggle Mini Window (PiP)';
  @override
  String get workbenchSettingsShortcutPrevDisplay => 'Previous Display';
  @override
  String get workbenchSettingsShortcutNextDisplay => 'Next Display';
  @override
  String get workbenchSettingsPassthroughTitle =>
      'Forward macOS System Shortcuts';
  @override
  String get workbenchSettingsPassthroughSubtitle =>
      'Send ⌘Space and ⌃← / ⌃→ directly to the remote Mac';
  @override
  String get workbenchSettingsNetworkStatusTitle => 'Connection Status';
  @override
  String get workbenchSettingsNetworkDirectPriority =>
      'Connected · Direct peer-to-peer preferred';
  @override
  String get workbenchSettingsNetworkPausedHint =>
      'Incoming connections paused · Outbound control still available';
  @override
  String get workbenchSettingsNetworkConnectingHint =>
      'Connecting to service · Direct peer-to-peer preferred once ready';
  @override
  String get workbenchSettingsNetworkNotReadyHint =>
      'Not connected · Check your network or service settings';
}
