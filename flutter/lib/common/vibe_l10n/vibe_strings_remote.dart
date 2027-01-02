/// Remote Session, Control Center, Display/HiDPI, Quality/HUD, PiP,
/// Port Forward, File Transfer, Connection Manager & Subwindow strings.
///
/// Both [VibeRemoteStringsZhCn] and [VibeRemoteStringsEn] must implement
/// every member so missing translations fail at compile time.
abstract interface class VibeRemoteStrings {
  // Common / Shared Remote
  String get commonBack;
  String get remoteClose;
  String get remoteConnectOtherDevice;
  String get subwindowNewSession;
  String get remoteEscapeGrabToast;
  String get remoteSettingKeepAwakeIdle;
  String get remoteSettingPrivacyAutoMute;
  String get shortcutsManagedByControlCenterHint;
  String shortcutsReservedConflictHint(String otherLabel);

  // Display Tab Bar & HiDPI
  String displayTabLabel(int number, {required bool isPrimary});
  String get displayVirtualComingSoonToast;
  String displaySwitchShortcutBoth(String prev, String next);
  String displaySwitchShortcutSingle(String key);
  String get displayPrivacySwitchDisabled;
  String get displayClickOrDragDetach;
  String get displayDetachTooltip;
  String displayDragReleaseDetach(String label);
  String displayDragDownDetach(String label);
  String displayAllTooltip(int count);
  String get displayAllLabel;
  String get displayAddVirtualTooltip;
  String get displayVirtualBadge;
  String get displayVirtualHeadlessBadge;
  String get displayVirtualMenuHeader;
  String displayVirtualMatchLocal(String res);
  String displayVirtualPresetHiDpi(String res);
  String displayVirtualLimitReached(int maxCount);
  String displayVirtualActiveSection(int count, int maxCount);
  String displayVirtualRemoveItem(int slot, String res);
  String get displayVirtualRemoveAll;
  String get displayVirtualRemoveTooltip;
  String get displayVirtualCreatingToast;
  String get displayVirtualRemovingToast;
  String get displayVirtualHeadlessHint;
  String get displayHiDpiTooltip;
  String displayHiDpiMatched(String targetLabel);
  String displayHiDpiMatch(String targetLabel);
  String displayHiDpiRestore(String origLabel);
  String get displayResolutionFallback;
  String get displayEscapedInputTooltip;
  String get displayEscapedInputPill;
  String displayRecallOrbTooltip(String hint);

  // Quality & Bitrate
  String get qualityTitle;
  String get qualityPresetBalancedTitle;
  String get qualityPresetBalancedShort;
  String get qualityPresetBalancedSubtitle;
  String get qualityPresetCodeTitle;
  String get qualityPresetCodeShort;
  String get qualityPresetCodeSubtitle;
  String get qualityPresetLowTitle;
  String get qualityPresetLowShort;
  String get qualityPresetLowSubtitle;
  String get qualityRetinaCaptureTitle;
  String get qualityRetinaModeAutoShort;
  String get qualityRetinaMode1xShort;
  String get qualityRetinaModeRetinaShort;
  String get qualityRetinaModeAutoHint;
  String get qualityRetinaMode1xHint;
  String get qualityRetinaModeRetinaHint;
  String get qualityTargetFpsTitle;
  String get qualityTargetFpsPromotionBadge;
  String get qualityTargetFps30Short;
  String get qualityTargetFps60Short;
  String get qualityTargetFps120Short;
  String get qualityTargetFps120Hint;
  String get qualityTargetFps120CodeClarityHint;
  String get qualityHourlyUnlimited;
  String qualityHourlyMb(int mb);
  String qualityHourlyGb(String gb);
  String get hudRelayUpgrading;
  String get hudRelayBackup;
  String get hudClickForDiagnosticsTooltip;
  String hudP2pUpgradedToast(String transport);

  // P2P Diagnostics & QoS Protection (Phase P3)
  String get p2pQosAlertTitle;
  String get p2pQosAlertSwitchRelay;
  String get p2pQosAlertSwitchBackupRelay;
  String get p2pQosAlertDetails;
  String get p2pQosAlertDismissTooltip;
  String get p2pQosAutoSwitchedBackupToast;
  String get p2pQosReasonHighLoss;
  String get p2pQosReasonFecSaturatedLoss;
  String get p2pQosReasonLowBitrateHighDelay;
  String get p2pQosReasonGeneric;
  String get p2pDiagTitle;
  String get p2pDiagCloseTooltip;
  String get p2pDiagRouteDirect;
  String get p2pDiagRouteRelay;
  String get p2pDiagRouteTailscaleDirect;
  String get p2pDiagRouteTailscaleRelay;
  String get p2pDiagTopologySection;
  String get p2pDiagLocalNode;
  String get p2pDiagRemoteNode;
  String p2pDiagPhysicalEgressIface(String iface);
  String get p2pDiagPathComparisonSection;
  String get p2pDiagCurrentPathLabel;
  String get p2pDiagBackupRelayLabel;
  String p2pDiagPathScore(int score);
  String get p2pDiagBackupProbeProbing;
  String get p2pDiagBackupProbeUnreachable;
  String get p2pDiagBackupProbeTimeout;
  String get p2pDiagBackupProbeIdle;
  String get p2pDiagBackupProbeRefreshTooltip;
  String get p2pDiagSwitchToBackupButton;
  String get p2pDiagPathPreferredBadge;
  String get p2pDiagPathActiveBadge;
  String p2pDiagSwitchCooldownBadge(int seconds);
  String get p2pDiagAttemptsSection;
  String get p2pDiagAttemptsEmpty;
  String get p2pDiagTelemetrySection;
  String get p2pDiagActionsSection;
  String get p2pDiagRetryButton;
  String get p2pDiagRetryingButton;
  String p2pDiagRetryCooldown(int seconds);
  String get p2pDiagRetryTriggeredToast;
  String get p2pDiagTempForceRelayTitle;
  String get p2pDiagTempForceRelaySubtitle;
  String get p2pDiagPolicyRelayLockedSubtitle;
  String get p2pDiagTempForceRelayEnabledToast;
  String get p2pDiagTempForceRelayDisabledToast;
  String get p2pDiagCopyReportButton;
  String get p2pDiagReportCopiedButton;
  String get p2pDiagReportCopiedToast;
  String get p2pDiagUnreachableTitle;
  String p2pDiagEgressMasked(String masked);
  String get p2pDiagMetricSpeed;
  String get p2pDiagMetricRtt;
  String get p2pDiagMetricFps;
  String get p2pDiagMetricFrameDelay;
  String get p2pDiagMetricLoss;
  String get p2pDiagMetricTraffic;
  String get p2pDiagMetricCodec;
  String get p2pDiagMetricRenderPipeline;
  String get p2pDiagMetricDecodeLatency;
  String get p2pDiagFecTitle;
  String get p2pDiagFecBypassBadge;
  String get p2pDiagFecBypassHint;
  String get p2pDiagFecZeroOverhead;
  String p2pDiagFecModeBadge(String mode);
  String p2pDiagLossRawShort(String rawPct);
  String p2pDiagLossDualComparison(String rawPct, String effectivePct);
  String p2pDiagLossTooltip(String rawPct, String effectivePct);
  String p2pDiagFecRecovered(int count);
  String get p2pDiagFastInputBadge;
  String get benchmarkSectionTitle;
  String get benchmarkStartButton;
  String get benchmarkCancelButton;
  String get benchmarkRunAgainButton;
  String get benchmarkCopyButton;
  String get benchmarkCopiedButton;
  String get benchmarkCopiedToast;
  String benchmarkRecordingProgress(int elapsedSec, int totalSec);
  String get benchmarkStageCapShort;
  String get benchmarkStageEncShort;
  String get benchmarkStageTxQShort;
  String get benchmarkStageRttShort;
  String get benchmarkStageDecShort;
  String get benchmarkStageRndShort;
  String get benchmarkMetricFpsAvgLow;
  String get benchmarkMetricMaxFreeze;
  String get benchmarkMetricHitches;
  String get benchmarkCardHeader;
  String get benchmarkCardLinkHeading;
  String get benchmarkCardStagesHeading;
  String get benchmarkCardFluidityHeading;
  String get benchmarkCardStageCol;
  String get p2pStageStage1;
  String get p2pStageStage2;
  String get p2pStageSteady;
  String get p2pStageForceRelay;
  String get p2pStageIdle;
  String get p2pNatEim;
  String p2pNatEdmSeq(int? stride);
  String get p2pNatEdmRand;
  String get p2pNatUdpBlocked;
  String get p2pNatUnknown;
  String get p2pAttemptSucceeded;
  String get p2pAttemptFailed;
  String get p2pAttemptSkipped;
  String get p2pAttemptTimeout;
  String get p2pAttemptCooldown;
  String get p2pAttemptRejectedGate;
  String get p2pAttemptInProgress;
  String get p2pReasonOk;
  String get p2pReasonNoLanMatch;
  String get p2pReasonIpv6NotReady;
  String get p2pReasonNoUpnp;
  String get p2pReasonIceTimeout;
  String get p2pReasonPunchTimeout;
  String get p2pReasonSignalOffline;
  String get p2pReasonSignalTimeout;
  String get p2pReasonSignalRejected;
  String get p2pReasonIceRelayedRejected;
  String get p2pReasonStunProbeFailed;
  String get p2pReasonRemoteNoBirthday;
  String get p2pReasonE2eeHandshakeFailed;
  String get p2pReasonHotSwapAckTimeout;
  String get p2pReasonQualityGateRejected;
  String get p2pReasonBirthdayCooldown;
  String get p2pReasonGateRttHigh;
  String get p2pReasonGateLoss;
  String get p2pReasonGateBackupRelayBetter;
  String get p2pReasonDualEdmRand;
  String get p2pReasonUdpBlocked;
  String get p2pReasonRemoteNoHotSwap;
  String get p2pReasonForceRelayEnabled;
  String get p2pReasonBackupRelay;
  String get p2pReasonBackupRelayFailed;
  String get p2pReasonDefaultRelay;
  String p2pReasonUnknown(String code);
  String get p2pReportHeader;
  String get p2pReportFieldPeer;
  String get p2pReportFieldTransport;
  String get p2pReportFieldStage;
  String get p2pReportFieldRelayMode;
  String get p2pReportFieldLocalNat;
  String get p2pReportFieldRemoteNat;
  String get p2pReportFieldCapabilities;
  String get p2pReportFieldTelemetry;
  String get p2pReportFieldRenderPipeline;
  String get p2pReportFieldProtection;
  String get p2pReportFieldQos;
  String get p2pReportFieldBackupProbe;
  String get p2pReportFieldAttempts;
  String get p2pReportQosHealthy;
  String p2pReportQosDegraded(String reason);
  String get p2pRelayModeBackup;
  String get p2pRelayModeDefault;
  String get p2pRelayModeNone;
  String get qualityBitrateCeiling;
  String get qualitySessionTraffic;
  String get qualityEstMax;
  String get qualityStaticEncodingHint;
  String get qualityNetworkHud;
  String qualityCurrentBoth(String codec, String chroma);
  String qualityCurrentSingle(String value);
  String get qualityCurrentWaiting;

  // Control Center & Hotkeys
  String get hotkeyReservedToggleOrb;
  String get hotkeyReservedTogglePip;
  String get hotkeyReservedEscapeGrab;
  String get hotkeyReservedSwitchPrev;
  String get hotkeyReservedSwitchNext;
  String get hotkeyReservedFileTransfer;
  String get hotkeyReservedToggleHud;
  String get hotkeyShortToggleOrb;
  String get hotkeyShortTogglePip;
  String get hotkeyShortEscapeGrab;
  String get hotkeyShortSwitchPrev;
  String get hotkeyShortSwitchNext;
  String get hotkeyShortFileTransfer;
  String get hotkeyShortToggleHud;
  String hotkeyErrMissingModifier(String label);
  String hotkeyErrUnsupportedKey(String label);
  String hotkeyErrDuplicate(String labelA, String labelB);
  String get hotkeyRecordErrMissingModifier;
  String get hotkeyRecordErrUnsupportedKey;

  String get ccCollapseTooltip;
  String ccOrbTooltip(String keycaps);
  String get ccTitle;
  String ccHideOrbTooltip(String keycaps);
  String get ccGroupWindow;
  String get ccExitFullscreen;
  String get ccFullscreen;
  String get ccViewOriginal;
  String get ccViewFit;
  String get ccMiniWindow;
  String get ccHiDpiTitle;
  String ccHiDpiCurrent(String res);
  String get ccHiDpiRestore;
  String get ccHiDpiMatched;
  String get ccHiDpiMatch;
  String get ccAutoHiDpiTitle;
  String get ccAutoHiDpiSubtitle;
  String get ccFullscreenAutoHideTopBarTitle;
  String get ccFullscreenAutoHideTopBarSubtitle;
  String get ccGroupPeripherals;
  String get ccPassthroughTitle;
  String get ccCapsLockPassthroughTitle;
  String get ccCapsLockPassthroughSubtitle;
  String get ccEscapeHotkeyLabel;
  String get ccInputMonitoringHint;
  String get ccClipboardTitle;
  String get ccClipboardSubtitle;
  String get ccFileCopyPasteTitle;
  String get ccFileCopyPasteSubtitle;
  String get ccCustomHotkeys;
  String get ccGroupSecurity;
  String get ccPrivacyActiveBadge;
  String get ccPrivacyTitle;
  String get ccPrivacySubtitleAvailable;
  String get ccPrivacySubtitleUnavailable;
  String get ccPrivacySwitchToPrimaryFirst;
  String get privacyToastEnabled;
  String get privacyToastDisabled;
  String get privacyToastPeerExited;
  String get privacyToastTurnedOff;
  String get privacyToastDenied;
  String get privacyToastUnsupported;
  String get privacyToastEnableFailed;
  String get privacyToastDisableFailed;
  String get ccMuteRemoteTitle;
  String get ccMuteRemoteOn;
  String get ccMuteRemoteOff;
  String get ccLockAfterEndTitle;
  String get ccLockAfterEndSubtitle;
  String get ccGroupDevTools;
  String get ccPortForward;
  String ccPortForwardCount(int count);
  String get ccFileTransfer;
  String get ccTerminal;
  String get ccHudSubtitle;
  String get ccHotkeyEditorSubtitle;
  String get ccHotkeyOrbTitle;
  String get ccHotkeyOrbSubtitle;
  String get ccHotkeyPipTitle;
  String get ccHotkeyPipSubtitle;
  String get ccHotkeyEscapeTitle;
  String get ccHotkeyEscapeSubtitle;
  String get ccHotkeyFileTransferTitle;
  String get ccHotkeyFileTransferSubtitle;
  String get ccHotkeyHudTitle;
  String get ccHotkeyHudSubtitle;
  String get ccHotkeyResetDefaults;
  String get ccHotkeyMoreShortcuts;
  String get ccHotkeySaveApply;
  String get ccHotkeySwitchDisplaysTitle;
  String get ccHotkeySwitchDisplaysSubtitle;
  String get ccHotkeyRecordingPrompt;
  String get ccHotkeyUnset;
  String get ccHotkeyClearTooltip;
  String get ccHotkeyPassthroughOn;
  String get ccHotkeyPassthroughOff;

  // PiP Overlay
  String get pipPrivacyShieldTooltip;
  String get pipPrevDisplayTooltip;
  String get pipNextDisplayTooltip;
  String pipDisplayBadge(int current, int total);
  String get pipPrivacySwitchDisabled;
  String pipRestoreTooltip(String hint);
  String get pipRestoreButton;
  String pipCanvasRestoreHint(String hint);

  // Port Forwarding
  String get pfWindowTitle;
  String get pfStatusIsolatedTag;
  String get pfStatusStandaloneTag;
  String get pfCustomRulesHeader;
  String get pfFooterNote;
  String get pfPopoverTitle;
  String get pfPopoverSubtitle;
  String get pfOpenStandaloneTooltip;
  String pfBannerActive(int count);
  String pfBannerSaved(int count);
  String get pfBannerEmpty;
  String get pfActivateSaved;
  String get pfTunnelActiveHint;
  String get pfOpenLocalBrowser;
  String get pfSavedPending;
  String get pfDisabled;
  String get pfOpenBrowserShort;
  String get pfRemovePortTooltip;
  String get pfCustomInputHint;
  String get pfCustomAddButton;
  String get pfPresetNextJsTitle;
  String get pfPresetNextJsTag;
  String get pfPresetViteTitle;
  String get pfPresetViteTag;
  String get pfPresetApiTitle;
  String get pfPresetApiTag;
  String pfPresetRoute(int port);
  String get pfErrEmptyInput;
  String get pfErrInvalidPortRange;
  String get pfErrInvalidPairFormat;
  String get pfErrInvalidTriplePortRange;
  String get pfErrInvalidRemoteHost;
  String get pfErrInvalidFormat;
  String pfErrTunnelStream(String detail);
  String pfErrTunnelStartFailed(String detail);
  String get pfErrPasswordRequired;
  String pfErrLocalPortOccupiedByCustom(int port);
  String pfErrEnablePortFailed(int port, String detail);
  String pfErrDisablePortFailed(int port, String detail);
  String pfErrTogglePortFailed(int port, String detail);
  String pfErrDuplicateLocalPort(int port);
  String pfErrAddPortFailed(int port, String detail);
  String pfErrAddPortSimpleFailed(int port, String detail);
  String pfErrRemovePortFailed(int port, String detail);
  String pfErrRemovePortSimpleFailed(int port, String detail);
  String pfErrInvalidPortNumber(int port);
  String pfErrOpenBrowserFailed(String uri);
  String pfErrOpenBrowserFailedDetail(String uri, String detail);

  // Terminal
  String get termWindowTitle;
  String get termNewTabTooltip;

  // File Transfer
  String get ftWindowTitle;
  String get ftKindDiskImage;
  String get ftKindInstaller;
  String get ftKindArchive;
  String get ftKindPng;
  String get ftKindJpeg;
  String get ftKindWebp;
  String get ftKindSvg;
  String get ftKindGif;
  String get ftKindHeic;
  String get ftKindText;
  String get ftKindPdf;
  String get ftKindLog;
  String get ftKindConfig;
  String get ftKindDrive;
  String get ftKindFolder;
  String get ftKindFile;
  String ftEtaSeconds(int secs);
  String ftEtaMinutesSeconds(int mins, int secs);
  String ftEtaMinutes(int mins);
  String ftEtaHoursMinutes(int hours, int mins);
  String ftSelectedWithSize(int count, String size);
  String ftSelectedCount(int count);
  String get ftLocalMacFallback;
  String get ftSessionReady;
  String get ftRouteP2p;
  String get ftRouteRelay;
  String get ftRouteConnecting;
  String get ftOpenDesktop;
  String get ftDropToSendHint;
  String get ftActionCreateFolder;
  String get ftCreateFolderHint;
  String get ftInvalidFolderName;
  String get ftToolbarParentDir;
  String get ftToolbarHomeDir;
  String get ftToolbarRefresh;
  String get ftToolbarMore;
  String get ftMenuShowHiddenFiles;
  String get ftMenuSelectAll;
  String get ftMenuUnselectAll;
  String get ftMenuRename;
  String get ftMenuDelete;
  String get ftErrPermissionDenied;
  String get ftErrNotFound;
  String get ftErrDiskFull;
  String get ftErrAlreadyExists;
  String get ftErrIsDirectory;
  String get ftErrTimeout;
  String get ftErrConnectionLost;
  String get ftErrTransferDisabled;
  String get ftErrGeneric;
  String get ftSend;
  String ftSendCount(int count);
  String get ftReceive;
  String ftReceiveCount(int count);
  String get ftFilterTooltip;
  String get ftFilterHint;
  String ftFilterMatchCount(int count);
  String get ftColName;
  String get ftColModified;
  String get ftColKind;
  String get ftColSize;
  String get ftEmptyNoMatch;
  String get ftEmptyDir;
  String get ftContextSendToRemote;
  String get ftContextReceiveToLocal;
  String ftFooterFiltered(String dir, int filtered, int total);
  String ftFooterSelected(int total, String summary);
  String ftFooterLocalIdle(int total);
  String ftFooterRemoteIdle(int total);
  String get ftExitSearch;
  String get ftDeleteSelected;
  String get ftSelectAll;
  String ftQueueFinished(int count);
  String ftQueuePaused(int count);
  String get ftQueueTitle;
  String ftQueueActiveWithSpeed(int count, String speed);
  String ftQueueActive(int count);
  String get ftQueueIdle;
  String get ftQueueReadyHint;
  String get ftQueueResumeAll;
  String get ftQueueClearCompleted;
  String get ftQueueCancelAll;
  String get ftQueueExpandTooltip;
  String get ftQueueCollapseTooltip;
  String get ftQueueEmptyTitle;
  String get ftQueueEmptyHint;
  String get ftQueueColName;
  String get ftQueueColStatus;
  String get ftQueueColSource;
  String get ftQueueColTarget;
  String get ftQueueColActions;
  String get ftJobResumeTooltip;
  String get ftJobRemoveTooltip;
  String get ftJobCancelTooltip;
  String ftJobTransferring(String pct);
  String get ftJobCanceled;
  String get ftJobSkipped;
  String get ftJobReceived;
  String get ftJobSent;
  String get ftJobCompleted;
  String ftJobPausedPct(String pct);
  String get ftJobPaused;
  String get ftJobPausedHint;
  String get ftJobFailed;
  String get ftJobPending;
  String get ftSideLocal;
  String get ftSideRemote;

  // Connection Manager (--cm)
  String cmKindPortForwardDetail(String detail);
  String get cmKindFile;
  String get cmKindTerminal;
  String get cmKindPortForward;
  String get cmKindCamera;
  String get cmKindRemote;
  String get cmWaiting;
  String get cmStatusDisconnected;
  String cmStatusConnected(String duration);
  String get cmStatusRequesting;
  String get cmPermissionsTitle;
  String get cmPermInput;
  String get cmPermClipboard;
  String get cmPermAudio;
  String get cmPermFiles;
  String get cmPermPrivacy;
  String get cmCloseWindow;
  String get cmDisconnect;
  String get cmAccept;
  String get cmDecline;

  // Global Dialogs & Connection States (L1)
  String get dialogStepChannelReady;
  String get dialogStepWaitingFrame;
  String get dialogConnectedTitle;
  String get dialogLoadingFallback;

  // Auth, Password & Confirmation Dialogs (L2)
  String get dialogPwdStrengthWeak;
  String get dialogPwdStrengthMedium;
  String get dialogPwdStrengthStrong;
  String get dialogEnterSubmitHint;
  String get dialogChannelKeptHint;
  String get dialogWaitAcceptTitle;
  String get dialogRelayHintTitle;
  String get dialogAuditNoteTitle;

  // File Dialogs, Context Menus & Terminal Notice (L3)
  String get ftDialogRemoveSubtitle;
  String get ftDialogOverwriteTitle;
  String get ftDialogRenameOriginalPrefix;
  String get ftDialogCreateAction;
  String get ftDialogConfirmDeleteAction;
  String get ftMenuSortPrefix;
  String get ftMenuRefresh;
  String get ftMenuDeleteSelected;
  String get termClipboardNoticeTitle;
  String get termClipboardSingleShotTitle;
  String get termClipboardAllow;
  String get termClipboardDecline;
  String get termClipboardCopyOnce;
  String get termClipboardDismiss;

  // Remote Light Chat Popover (L4)
  String get chatDefaultTitle;
  String get chatHeaderSubtitle;
  String get chatCollapseTooltip;
  String get chatExpandTooltip;
  String get chatCloseTooltip;
  String get chatInputHint;
  String get chatSendTooltip;
  String get chatEmptyHint;
  String get chatDeliveredLabel;
  String chatUnreadBadge(int count);
  String get chatCollapsedHint;

  // Clipboard File Paste Failure Toasts (C6)
  String get clipFileTooManyTemp;
  String get clipFilePasteBusy;
  String get clipFilePasteFailed;

  // Remote Canvas Drag & Drop File Upload (C6)
  String canvasDropHeadline(String targetLabel);
  String get canvasDropSubheadline;
  String get canvasDropViewOnlyBlocked;
  String get canvasDropPermissionBlocked;
  String get canvasDropNotReadyBlocked;
  String get canvasDropConnecting;
  String canvasDropUploadingTitle(int completed, int total);
  String canvasDropCompletedTitle(int count, String targetLabel);
  String get canvasDropFailedTitle;
  String get canvasDropConnectTimeout;
  String get canvasDropPasswordRequired;
  String get canvasDropNoValidFiles;
  String canvasDropConflictTitle(String fileName);
  String get canvasDropConflictOverwrite;
  String get canvasDropConflictSkip;
  String get canvasDropConflictCancel;
  String get canvasDropCancelTooltip;
  String get canvasDropDismissTooltip;

  // Non-Blocking Reconnect Capsule (C6)
  String get reconnectConnecting;
  String get reconnectConnectingRelay;
  String get reconnectRelayQueued;
  String get reconnectWakeRecovering;
  String get reconnectNetworkRecovering;
  String reconnectCountdown(int seconds);
  String get reconnectRetryNow;
  String get reconnectSwitchRelay;
  String get reconnectCloseTooltip;

  // Remote Window Close Confirmation
  String get remoteCloseConfirmTitleSingle;
  String get remoteCloseConfirmMessageSingle;
  String remoteCloseConfirmTitleMultiple(int count);
  String get remoteCloseConfirmMessageMultiple;
  String get remoteCloseConfirmCheckbox;
  String get remoteCloseConfirmAction;

  // Session Takeover & Remote Disconnect Dialogs
  String get takeoverConfirmTitle;
  String takeoverConfirmBodyWithName(String controllerName);
  String takeoverConfirmBodyMultiple(int count);
  String get takeoverConfirmBodyGeneric;
  String get takeoverConfirmButton;
  String get takenOverDialogTitle;
  String takenOverDialogBodyWithName(String byName);
  String get takenOverDialogBodyGeneric;
  String get takenOverTakeBackButton;
  String get disconnectedByOwnerDialogTitle;
  String get disconnectedByOwnerDialogBody;
  String get disconnectedByOwnerReconnectButton;

  // PG-3 macOS Native Tab Bar & Cascading Control Center
  String get ccMenuDisplays;
  String get ccMenuSwitchNextDisplay;
  String get ccMenuQuality;
  String get ccMenuWindowPip;
  String get ccMenuAudio;
  String get ccMenuPrivacyShield;
  String get ccMenuPrivacyShieldActive;
  String get ccMenuKeyboardClipboard;
  String get ccMenuDevTools;
  String get ccMenuUseBackupRelay;
  String get ccMenuUseBackupRelayHint;
  String get ccMenuDisconnect;
  String get ccTabPrivacyBadge;
  String get ccTabPrivacyOffTooltip;
  String get ccViewDiagnostics;
  String get ccCopyDiagnostics;
  String get ccResolutionSelectLabel;
}

mixin VibeRemoteStringsZhCn implements VibeRemoteStrings {
  // Common / Shared Remote
  @override
  String get commonBack => '返回';
  @override
  String get remoteClose => '关闭';
  @override
  String get remoteConnectOtherDevice => '连接其他设备';
  @override
  String get subwindowNewSession => '新建会话';
  @override
  String get remoteEscapeGrabToast => '已释放远程键盘抓取，点击画面恢复输入';
  @override
  String get remoteSettingKeepAwakeIdle =>
      '空闲时防止系统休眠（允许屏幕熄灭省电）';
  @override
  String get remoteSettingPrivacyAutoMute => '开启隐私黑屏时自动静音本机扬声器';
  @override
  String get shortcutsManagedByControlCenterHint =>
      '悬浮球、巡航小窗、本地逃逸、切屏、文件传输与网络 HUD 热键由控制中心「自定义功能热键」统一管理。';
  @override
  String shortcutsReservedConflictHint(String otherLabel) =>
      '与 "$otherLabel" 冲突，请先在控制中心修改或清空';

  // Display Tab Bar & HiDPI
  @override
  String displayTabLabel(int number, {required bool isPrimary}) =>
      isPrimary ? '屏幕 $number · 主' : '屏幕 $number';
  @override
  String get displayVirtualComingSoonToast =>
      '当前被控设备暂不支持创建虚拟扩展屏';
  @override
  String displaySwitchShortcutBoth(String prev, String next) =>
      '切屏快捷键：$prev / $next';
  @override
  String displaySwitchShortcutSingle(String key) => '切屏快捷键：$key';
  @override
  String get displayPrivacySwitchDisabled => '当前隐私屏模式下暂不可切换显示器';
  @override
  String get displayClickOrDragDetach => '点击切换 · 点 ↗ 或向下拖出独立窗口';
  @override
  String get displayDetachTooltip => '拖出为独立窗口';
  @override
  String displayDragReleaseDetach(String label) => '松开以在独立窗口打开 · $label';
  @override
  String displayDragDownDetach(String label) => '向下拖出独立窗口 · $label';
  @override
  String displayAllTooltip(int count) => '合并显示全部 $count 块屏幕';
  @override
  String get displayAllLabel => '全部';
  @override
  String get displayAddVirtualTooltip => '新建 / 管理虚拟扩展屏';
  @override
  String get displayVirtualBadge => '虚拟';
  @override
  String get displayVirtualHeadlessBadge => '无头';
  @override
  String get displayVirtualMenuHeader => '扩展虚拟屏';
  @override
  String displayVirtualMatchLocal(String res) => '按本机规格创建 HiDPI ($res)';
  @override
  String displayVirtualPresetHiDpi(String res) => '创建 $res HiDPI 扩展屏';
  @override
  String displayVirtualLimitReached(int maxCount) => '已达上限（最多 $maxCount 块扩展屏）';
  @override
  String displayVirtualActiveSection(int count, int maxCount) =>
      '当前虚拟扩展屏 ($count/$maxCount)';
  @override
  String displayVirtualRemoveItem(int slot, String res) =>
      '移除虚拟屏 $slot ($res)';
  @override
  String get displayVirtualRemoveAll => '移除全部虚拟扩展屏';
  @override
  String get displayVirtualRemoveTooltip => '移除虚拟屏';
  @override
  String get displayVirtualCreatingToast => '正在创建虚拟扩展屏…';
  @override
  String get displayVirtualRemovingToast => '正在移除虚拟扩展屏…';
  @override
  String get displayVirtualHeadlessHint => '当前为合盖/无头自动虚拟屏，断连后自动销毁';
  @override
  String get displayHiDpiTooltip => '分辨率与 HiDPI 匹配（断开自动恢复原分辨率）';
  @override
  String displayHiDpiMatched(String targetLabel) => '已匹配本机 HiDPI ($targetLabel)';
  @override
  String displayHiDpiMatch(String targetLabel) => '匹配本机 HiDPI ($targetLabel)';
  @override
  String displayHiDpiRestore(String origLabel) => '恢复原始分辨率 ($origLabel)';
  @override
  String get displayResolutionFallback => '分辨率';
  @override
  String get displayEscapedInputTooltip => '远程键盘抓取已临时释放，点击此徽章或画面即可恢复';
  @override
  String get displayEscapedInputPill => '键盘已释放 · 点击恢复';
  @override
  String displayRecallOrbTooltip(String hint) => '唤回星核悬浮球 ($hint)';

  // Quality & Bitrate
  @override
  String get qualityTitle => '画面与码率';
  @override
  String get qualityPresetBalancedTitle => '均衡流畅';
  @override
  String get qualityPresetBalancedShort => '均衡流畅';
  @override
  String get qualityPresetBalancedSubtitle => '兼顾清晰与顺滑，适合日常使用';
  @override
  String get qualityPresetCodeTitle => '代码清晰 4:4:4';
  @override
  String get qualityPresetCodeShort => '代码清晰';
  @override
  String get qualityPresetCodeSubtitle => '文字与代码边缘更锐利，适合精细阅读';
  @override
  String get qualityPresetLowTitle => '极速省流';
  @override
  String get qualityPresetLowShort => '极速省流';
  @override
  String get qualityPresetLowSubtitle => '大幅节省流量，适合弱网环境';
  @override
  String get qualityRetinaCaptureTitle => '清晰度缩放';
  @override
  String get qualityRetinaModeAutoShort => '自动';
  @override
  String get qualityRetinaMode1xShort => '标准 1x';
  @override
  String get qualityRetinaModeRetinaShort => '原生 Retina';
  @override
  String get qualityRetinaModeAutoHint =>
      '高分屏在均衡模式下自动优化流畅度，代码清晰模式保留原生细腻度';
  @override
  String get qualityRetinaMode1xHint => '按标准分辨率传输，画面更省流、响应更快';
  @override
  String get qualityRetinaModeRetinaHint => '保留完整 Retina 细节，文字最锐利，网络占用更高';
  @override
  String get qualityTargetFpsTitle => '目标帧率';
  @override
  String get qualityTargetFpsPromotionBadge => 'ProMotion';
  @override
  String get qualityTargetFps30Short => '30 fps';
  @override
  String get qualityTargetFps60Short => '60 fps';
  @override
  String get qualityTargetFps120Short => '120 fps';
  @override
  String get qualityTargetFps120Hint =>
      '高刷新率屏幕在网络良好时自动启用，网络波动时自动回落 60 fps';
  @override
  String get qualityTargetFps120CodeClarityHint =>
      '当前画质模式暂不支持 120 fps，切至「均衡流畅」即可启用';
  @override
  String get qualityHourlyUnlimited => '不限（满载）';
  @override
  String qualityHourlyMb(int mb) => '≤ $mb MB/h（满载）';
  @override
  String qualityHourlyGb(String gb) => '≤ $gb GB/h（满载）';
  @override
  String get hudRelayUpgrading => 'Relay · 升级中';
  @override
  String get hudRelayBackup => 'Relay · 备选';
  @override
  String get hudClickForDiagnosticsTooltip => '点击查看连接状态';
  @override
  String hudP2pUpgradedToast(String transport) => '已无感切换至直连 ($transport)';

  // P2P Diagnostics & QoS Protection (Phase P3)
  @override
  String get p2pQosAlertTitle => '当前网络连接波动，可切换中继提升稳定性';
  @override
  String get p2pQosAlertSwitchRelay => '切换中继';
  @override
  String get p2pQosAlertSwitchBackupRelay => '切换中继';
  @override
  String get p2pQosAlertDetails => '详情';
  @override
  String get p2pQosAlertDismissTooltip => '忽略本次提示';
  @override
  String get p2pQosAutoSwitchedBackupToast => '检测到网络波动，已自动切换至中继';
  @override
  String get p2pQosReasonHighLoss => '持续丢包偏高';
  @override
  String get p2pQosReasonFecSaturatedLoss => '网络丢包严重';
  @override
  String get p2pQosReasonLowBitrateHighDelay => '速率偏低且画面延迟升高';
  @override
  String get p2pQosReasonGeneric => '网络连接波动';
  @override
  String get p2pDiagTitle => '连接状态';
  @override
  String get p2pDiagCloseTooltip => '关闭 (Esc)';
  @override
  String get p2pDiagRouteDirect => '直连';
  @override
  String get p2pDiagRouteRelay => '中继';
  @override
  String get p2pDiagRouteTailscaleDirect => 'Tailscale 直连';
  @override
  String get p2pDiagRouteTailscaleRelay => 'Tailscale 中继';
  @override
  String get p2pDiagTopologySection => '当前通道拓扑';
  @override
  String get p2pDiagLocalNode => '本机';
  @override
  String get p2pDiagRemoteNode => '远端';
  @override
  String p2pDiagPhysicalEgressIface(String iface) => '物理出口 $iface';
  @override
  String get p2pDiagPathComparisonSection => '路径质量对比';
  @override
  String get p2pDiagCurrentPathLabel => '当前通道';
  @override
  String get p2pDiagBackupRelayLabel => '备选中继';
  @override
  String p2pDiagPathScore(int score) => '评分 $score';
  @override
  String get p2pDiagBackupProbeProbing => '探测中…';
  @override
  String get p2pDiagBackupProbeUnreachable => '不可达';
  @override
  String get p2pDiagBackupProbeTimeout => '探测超时';
  @override
  String get p2pDiagBackupProbeIdle => '待探测';
  @override
  String get p2pDiagBackupProbeRefreshTooltip => '重新探测备选中继延迟';
  @override
  String get p2pDiagSwitchToBackupButton => '切换备选中继';
  @override
  String get p2pDiagPathPreferredBadge => '当前更优';
  @override
  String get p2pDiagPathActiveBadge => '当前使用中';
  @override
  String p2pDiagSwitchCooldownBadge(int seconds) => '冷却中 ${seconds}s';
  @override
  String get p2pDiagAttemptsSection => '打洞尝试轨迹';
  @override
  String get p2pDiagAttemptsEmpty => '暂无打洞尝试记录，正在等待网络画像同步';
  @override
  String get p2pDiagTelemetrySection => '连接指标';
  @override
  String get p2pDiagActionsSection => '快捷操作';
  @override
  String get p2pDiagRetryButton => '重新尝试直连';
  @override
  String get p2pDiagRetryingButton => '正在尝试直连…';
  @override
  String p2pDiagRetryCooldown(int seconds) => '请 ${seconds}s 后重试';
  @override
  String get p2pDiagRetryTriggeredToast => '已开始尝试直连';
  @override
  String get p2pDiagTempForceRelayTitle => '临时使用中继';
  @override
  String get p2pDiagTempForceRelaySubtitle => '仅对当前会话生效，网络受限时可提升稳定性';
  @override
  String get p2pDiagPolicyRelayLockedSubtitle => '已由策略锁定为中继模式';
  @override
  String get p2pDiagTempForceRelayEnabledToast => '已切换为中继模式';
  @override
  String get p2pDiagTempForceRelayDisabledToast => '已恢复自动直连';
  @override
  String get p2pDiagCopyReportButton => '复制故障报告';
  @override
  String get p2pDiagReportCopiedButton => '已复制故障报告';
  @override
  String get p2pDiagReportCopiedToast => '故障报告已复制到剪贴板';
  @override
  String get p2pDiagUnreachableTitle => '当前网络环境暂不支持直连 · 已使用中继';
  @override
  String p2pDiagEgressMasked(String masked) => '出口 $masked';
  @override
  String get p2pDiagMetricSpeed => '实时速率';
  @override
  String get p2pDiagMetricRtt => '延迟';
  @override
  String get p2pDiagMetricFps => '帧率';
  @override
  String get p2pDiagMetricFrameDelay => '画面延迟';
  @override
  String get p2pDiagMetricLoss => '丢包率';
  @override
  String get p2pDiagMetricTraffic => '累计流量';
  @override
  String get p2pDiagMetricCodec => '编码 / 采样';
  @override
  String get p2pDiagMetricRenderPipeline => '渲染管线';
  @override
  String get p2pDiagMetricDecodeLatency => '解码耗时';
  @override
  String get p2pDiagFecTitle => 'FEC 抗丢包';
  @override
  String get p2pDiagFecBypassBadge => 'FEC Bypass';
  @override
  String get p2pDiagFecBypassHint => 'Bypass (0% 冗余)';
  @override
  String get p2pDiagFecZeroOverhead => '0% 冗余';
  @override
  String p2pDiagFecModeBadge(String mode) => 'FEC $mode';
  @override
  String p2pDiagLossRawShort(String rawPct) => '原始 $rawPct%';
  @override
  String p2pDiagLossDualComparison(String rawPct, String effectivePct) =>
      '原始 $rawPct% → 残余 $effectivePct%';
  @override
  String p2pDiagLossTooltip(String rawPct, String effectivePct) =>
      '原始 UDP 丢包 $rawPct%，FEC 恢复后残余 $effectivePct%';
  @override
  String p2pDiagFecRecovered(int count) => '已 0-RTT 恢复 $count 包';
  @override
  String get p2pDiagFastInputBadge => '独立输入通道';
  @override
  String get benchmarkSectionTitle => '60 秒防劣化跑分';
  @override
  String get benchmarkStartButton => '开始 60 秒跑分';
  @override
  String get benchmarkCancelButton => '取消采集';
  @override
  String get benchmarkRunAgainButton => '重新跑分';
  @override
  String get benchmarkCopyButton => '复制脱敏跑分卡';
  @override
  String get benchmarkCopiedButton => '已复制跑分卡';
  @override
  String get benchmarkCopiedToast => '脱敏 60 秒跑分卡已复制到剪贴板';
  @override
  String benchmarkRecordingProgress(int elapsedSec, int totalSec) =>
      '采集中 ${elapsedSec}s / ${totalSec}s';
  @override
  String get benchmarkStageCapShort => '采集';
  @override
  String get benchmarkStageEncShort => '编码';
  @override
  String get benchmarkStageTxQShort => '队列';
  @override
  String get benchmarkStageRttShort => '网络';
  @override
  String get benchmarkStageDecShort => '解码';
  @override
  String get benchmarkStageRndShort => '渲染';
  @override
  String get benchmarkMetricFpsAvgLow => '均帧 / 1% Low';
  @override
  String get benchmarkMetricMaxFreeze => '最长冻结';
  @override
  String get benchmarkMetricHitches => '卡顿 >50 / >150ms';
  @override
  String get benchmarkCardHeader => 'VibeRemote L3 60秒防劣化跑分卡（已脱敏）';
  @override
  String get benchmarkCardLinkHeading => '链路快照';
  @override
  String get benchmarkCardStagesHeading => '6 段端到端延迟 (ms)';
  @override
  String get benchmarkCardFluidityHeading => '流畅度指标';
  @override
  String get benchmarkCardStageCol => '阶段';
  @override
  String get p2pStageStage1 => 'Stage 1 快速竞速';
  @override
  String get p2pStageStage2 => 'Stage 2 后台升级';
  @override
  String get p2pStageSteady => '稳态传输';
  @override
  String get p2pStageForceRelay => '临时强制中继';
  @override
  String get p2pStageIdle => '空闲';
  @override
  String get p2pNatEim => 'UDP Cone (EIM)';
  @override
  String p2pNatEdmSeq(int? stride) =>
      stride != null ? '顺序对称 (Δ$stride)' : '顺序对称 NAT';
  @override
  String get p2pNatEdmRand => '随机对称 NAT';
  @override
  String get p2pNatUdpBlocked => 'UDP 受限';
  @override
  String get p2pNatUnknown => '待探测';
  @override
  String get p2pAttemptSucceeded => '成功';
  @override
  String get p2pAttemptFailed => '失败';
  @override
  String get p2pAttemptSkipped => '跳过';
  @override
  String get p2pAttemptTimeout => '超时';
  @override
  String get p2pAttemptCooldown => '冷却中';
  @override
  String get p2pAttemptRejectedGate => '质量未达标';
  @override
  String get p2pAttemptInProgress => '探测中';
  @override
  String get p2pReasonOk => '直连建立成功';
  @override
  String get p2pReasonNoLanMatch => '不在同一局域网/虚拟网段';
  @override
  String get p2pReasonIpv6NotReady => '本机或远端缺少公网 IPv6';
  @override
  String get p2pReasonNoUpnp => '未检测到可用 UPnP/NAT-PMP 映射';
  @override
  String get p2pReasonIceTimeout => 'WebRTC ICE 协商超时';
  @override
  String get p2pReasonPunchTimeout => 'UDP 打洞握手超时';
  @override
  String get p2pReasonSignalOffline => '对端信令未在线';
  @override
  String get p2pReasonSignalTimeout => '信令应答超时';
  @override
  String get p2pReasonSignalRejected => '对端拒绝了本次打洞信令';
  @override
  String get p2pReasonIceRelayedRejected => 'ICE 仅协商出中继路径，已过滤';
  @override
  String get p2pReasonStunProbeFailed => 'STUN 出口探测失败';
  @override
  String get p2pReasonRemoteNoBirthday => '对端暂不支持生日攻击打洞';
  @override
  String get p2pReasonE2eeHandshakeFailed => '直连端到端加密验签失败';
  @override
  String get p2pReasonHotSwapAckTimeout => '无感热切确认超时，已保活原中继';
  @override
  String get p2pReasonQualityGateRejected => 'P2P 探测未通过质量门禁';
  @override
  String get p2pReasonBirthdayCooldown => '生日攻击处于冷却期';
  @override
  String get p2pReasonGateRttHigh => 'P2P 延迟高于中继门禁';
  @override
  String get p2pReasonGateLoss => 'P2P 探测存在丢包';
  @override
  String get p2pReasonGateBackupRelayBetter => '当前备选中继更优，已跳过 P2P 热切';
  @override
  String get p2pReasonDualEdmRand => '双端随机对称 NAT 且无公网 IPv6/UPnP';
  @override
  String get p2pReasonUdpBlocked => '当前网络阻断出站 UDP';
  @override
  String get p2pReasonRemoteNoHotSwap => '对端版本暂不支持后台热切';
  @override
  String get p2pReasonForceRelayEnabled => '已启用强制中继模式';
  @override
  String get p2pReasonBackupRelay => '已使用高带宽备选中继';
  @override
  String get p2pReasonBackupRelayFailed => '备选中继不可达，已回退默认中继';
  @override
  String get p2pReasonDefaultRelay => '已使用默认中继保底';
  @override
  String p2pReasonUnknown(String code) => '状态码: $code';
  @override
  String get p2pReportHeader => 'VibeRemote P2P 链路诊断报告（已脱敏）';
  @override
  String get p2pReportFieldPeer => '对端设备';
  @override
  String get p2pReportFieldTransport => '当前通道';
  @override
  String get p2pReportFieldStage => '连接阶段';
  @override
  String get p2pReportFieldRelayMode => '中继模式';
  @override
  String get p2pReportFieldLocalNat => '本机 NAT';
  @override
  String get p2pReportFieldRemoteNat => '远端 NAT';
  @override
  String get p2pReportFieldCapabilities => '远端能力';
  @override
  String get p2pReportFieldTelemetry => '实时遥测';
  @override
  String get p2pReportFieldRenderPipeline => '渲染管线';
  @override
  String get p2pReportFieldProtection => '传输保护';
  @override
  String get p2pReportFieldQos => 'QoS 状态';
  @override
  String get p2pReportFieldBackupProbe => '备选中继探测';
  @override
  String get p2pReportFieldAttempts => '打洞轨迹';
  @override
  String get p2pReportQosHealthy => '正常';
  @override
  String p2pReportQosDegraded(String reason) => '线路劣化 ($reason)';
  @override
  String get p2pRelayModeBackup => '备选中继';
  @override
  String get p2pRelayModeDefault => '默认中继';
  @override
  String get p2pRelayModeNone => '无中继 (直连)';
  @override
  String get qualityBitrateCeiling => '自定义码率上限';
  @override
  String get qualitySessionTraffic => '本次会话流量';
  @override
  String get qualityEstMax => '预估上限';
  @override
  String get qualityStaticEncodingHint => '静态读代码时自动停编，实际远低于上限';
  @override
  String get qualityNetworkHud => '常驻网络 HUD';
  @override
  String qualityCurrentBoth(String codec, String chroma) =>
      '当前：$codec · $chroma';
  @override
  String qualityCurrentSingle(String value) => '当前：$value';
  @override
  String get qualityCurrentWaiting => '当前：等待画面帧';

  // Control Center & Hotkeys
  @override
  String get hotkeyReservedToggleOrb => '控制中心 · 显隐悬浮球';
  @override
  String get hotkeyReservedTogglePip => '控制中心 · 巡航小窗';
  @override
  String get hotkeyReservedEscapeGrab => '控制中心 · 本地逃逸安全阀';
  @override
  String get hotkeyReservedSwitchPrev => '控制中心 · 切换上一屏';
  @override
  String get hotkeyReservedSwitchNext => '控制中心 · 切换下一屏';
  @override
  String get hotkeyReservedFileTransfer => '控制中心 · 打开双向文件传输';
  @override
  String get hotkeyReservedToggleHud => '控制中心 · 开关常驻网络 HUD';
  @override
  String get hotkeyShortToggleOrb => '显隐悬浮球';
  @override
  String get hotkeyShortTogglePip => '巡航小窗';
  @override
  String get hotkeyShortEscapeGrab => '本地逃逸安全阀';
  @override
  String get hotkeyShortSwitchPrev => '切换上一屏';
  @override
  String get hotkeyShortSwitchNext => '切换下一屏';
  @override
  String get hotkeyShortFileTransfer => '打开双向文件传输';
  @override
  String get hotkeyShortToggleHud => '开关常驻网络 HUD';
  @override
  String hotkeyErrMissingModifier(String label) =>
      '「$label」热键必须包含 ⌃ / ⌥ / ⌘ 修饰键';
  @override
  String hotkeyErrUnsupportedKey(String label) =>
      '「$label」暂不支持该按键，请使用字母、主键盘数字、方向键、常用符号或 F1–F12';
  @override
  String hotkeyErrDuplicate(String labelA, String labelB) =>
      '「$labelA」与「$labelB」热键不能相同';
  @override
  String get hotkeyRecordErrMissingModifier => '请至少按下 ⌃ / ⌥ / ⌘ 修饰键组合';
  @override
  String get hotkeyRecordErrUnsupportedKey =>
      '暂不支持该按键，请使用字母、主键盘数字、方向键、常用符号或 F1–F12';

  @override
  String get ccCollapseTooltip => '收起控制中心';
  @override
  String ccOrbTooltip(String keycaps) => '星核控制中心（拖拽贴边 · $keycaps 显隐）';
  @override
  String get ccTitle => '控制中心';
  @override
  String ccHideOrbTooltip(String keycaps) =>
      '隐藏悬浮球（按 $keycaps 或点顶栏星核图标唤回）';
  @override
  String get ccGroupWindow => '窗口';
  @override
  String get ccExitFullscreen => '退出全屏';
  @override
  String get ccFullscreen => '全屏';
  @override
  String get ccViewOriginal => '原始 1:1';
  @override
  String get ccViewFit => '适应';
  @override
  String get ccMiniWindow => '巡航小窗';
  @override
  String get ccHiDpiTitle => 'HiDPI 匹配本机';
  @override
  String ccHiDpiCurrent(String res) => '当前 $res';
  @override
  String get ccHiDpiRestore => '恢复原始';
  @override
  String get ccHiDpiMatched => '已匹配';
  @override
  String get ccHiDpiMatch => '匹配本机';
  @override
  String get ccAutoHiDpiTitle => '连接时自动匹配 HiDPI';
  @override
  String get ccAutoHiDpiSubtitle => '连接后匹配本机逻辑分辨率，断开自动恢复';
  @override
  String get ccFullscreenAutoHideTopBarTitle => '全屏自动隐藏顶栏';
  @override
  String get ccFullscreenAutoHideTopBarSubtitle =>
      '全屏时腾出完整屏幕空间，鼠标移至顶边浮出';
  @override
  String get ccGroupPeripherals => '外设与快捷键';
  @override
  String get ccPassthroughTitle => '系统快捷键透传';
  @override
  String get ccCapsLockPassthroughTitle => 'CapsLock 中英切换透传';
  @override
  String get ccCapsLockPassthroughSubtitle =>
      'Mac↔Mac 透传切换远程输入法，不翻转本机大小写';
  @override
  String get ccEscapeHotkeyLabel => '逃逸热键';
  @override
  String get ccInputMonitoringHint =>
      '需在系统设置授予「输入监控」权限以透传 Cmd+Tab / Ctrl+方向键';
  @override
  String get ccClipboardTitle => '双向剪贴板';
  @override
  String get ccClipboardSubtitle => '同步文本与 PNG 截图';
  @override
  String get ccFileCopyPasteTitle => '文件复制粘贴';
  @override
  String get ccFileCopyPasteSubtitle => 'Finder ⌘C / ⌘V 跨机传文件';
  @override
  String get ccCustomHotkeys => '自定义功能热键';
  @override
  String get ccGroupSecurity => '工位安全护盾';
  @override
  String get ccPrivacyActiveBadge => '防窥护盾已启用';
  @override
  String get ccPrivacyTitle => '隐私黑屏';
  @override
  String get ccPrivacySubtitleAvailable => '隐藏远程物理屏并自动静音工位扬声器';
  @override
  String get ccPrivacySubtitleUnavailable => '当前会话不支持或无权限';
  @override
  String get ccPrivacySwitchToPrimaryFirst => '请先切换至主显示器（屏幕 1）';
  @override
  String get privacyToastEnabled => '已开启隐私模式';
  @override
  String get privacyToastDisabled => '已关闭隐私模式';
  @override
  String get privacyToastPeerExited => '对方已退出隐私模式';
  @override
  String get privacyToastTurnedOff => '隐私模式已关闭';
  @override
  String get privacyToastDenied => '对方未允许开启隐私模式';
  @override
  String get privacyToastUnsupported => '对方设备不支持隐私模式';
  @override
  String get privacyToastEnableFailed => '开启隐私模式失败';
  @override
  String get privacyToastDisableFailed => '关闭隐私模式失败';
  @override
  String get ccMuteRemoteTitle => '静音远程音频流';
  @override
  String get ccMuteRemoteOn => '已停收远程音频流（不改变工位扬声器）';
  @override
  String get ccMuteRemoteOff => '正在接收远程音频流';
  @override
  String get ccLockAfterEndTitle => '断开自动锁屏';
  @override
  String get ccLockAfterEndSubtitle => '结束会话后自动锁定远程 Mac';
  @override
  String get ccGroupDevTools => '开发快捷工具';
  @override
  String get ccPortForward => '端口转发';
  @override
  String ccPortForwardCount(int count) => '端口转发 · $count';
  @override
  String get ccFileTransfer => '文件传输';
  @override
  String get ccTerminal => '辅助终端';
  @override
  String get ccHudSubtitle => '在顶栏信号旁显示实时延迟';
  @override
  String get ccHotkeyEditorSubtitle => '避开 Cursor / VS Code 常用组合键冲突';
  @override
  String get ccHotkeyOrbTitle => '显隐星核悬浮球';
  @override
  String get ccHotkeyOrbSubtitle => '收起或唤出控制中心';
  @override
  String get ccHotkeyPipTitle => '切换置顶巡航小窗';
  @override
  String get ccHotkeyPipSubtitle => 'PiP 小窗与全尺寸互切';
  @override
  String get ccHotkeyEscapeTitle => '全屏本地逃逸键';
  @override
  String get ccHotkeyEscapeSubtitle => '点击键帽录入新组合（防困全屏）';
  @override
  String get ccHotkeyFileTransferTitle => '打开双向文件传输';
  @override
  String get ccHotkeyFileTransferSubtitle => '直达批量/断点续传窗口';
  @override
  String get ccHotkeyHudTitle => '开关常驻网络 HUD';
  @override
  String get ccHotkeyHudSubtitle => '显示/隐藏延时与码率浮窗';
  @override
  String get ccHotkeyResetDefaults => '恢复默认';
  @override
  String get ccHotkeyMoreShortcuts => '更多快捷键';
  @override
  String get ccHotkeySaveApply => '保存并立即生效';
  @override
  String get ccHotkeySwitchDisplaysTitle => '切换多屏页签';
  @override
  String get ccHotkeySwitchDisplaysSubtitle => '上一屏 / 下一屏快速切换';
  @override
  String get ccHotkeyRecordingPrompt => '请按下组合键...';
  @override
  String get ccHotkeyUnset => '未设置';
  @override
  String get ccHotkeyClearTooltip => '清空热键';
  @override
  String get ccHotkeyPassthroughOn => '系统级快捷键透传（已开启）';
  @override
  String get ccHotkeyPassthroughOff => '系统级快捷键透传（当前已关闭）';

  // PiP Overlay
  @override
  String get pipPrivacyShieldTooltip => '隐私黑屏护盾已启用';
  @override
  String get pipPrevDisplayTooltip => '上一屏幕';
  @override
  String get pipNextDisplayTooltip => '下一屏幕';
  @override
  String pipDisplayBadge(int current, int total) => '屏$current/$total';
  @override
  String get pipPrivacySwitchDisabled => '隐私屏模式下暂不可切屏';
  @override
  String pipRestoreTooltip(String hint) => '还原大窗 ($hint)';
  @override
  String get pipRestoreButton => '还原';
  @override
  String pipCanvasRestoreHint(String hint) => '双击画面或按 $hint 还原大窗';

  // Port Forwarding
  @override
  String get pfWindowTitle => '端口转发';
  @override
  String get pfStatusIsolatedTag => '本机访问';
  @override
  String get pfStatusStandaloneTag => '独立窗口';
  @override
  String get pfCustomRulesHeader => '自定义转发规则';
  @override
  String get pfFooterNote => '仅限本机访问（127.0.0.1），不影响远程桌面会话。';
  @override
  String get pfPopoverTitle => '端口转发';
  @override
  String get pfPopoverSubtitle => '将远程 Mac 本地服务映射至本机浏览器';
  @override
  String get pfOpenStandaloneTooltip => '在独立窗口打开端口转发';
  @override
  String pfBannerActive(int count) => '当前活跃转发：$count 个开发服务';
  @override
  String pfBannerSaved(int count) => '已保存 $count 条规则 · 开关任意端口即启用';
  @override
  String get pfBannerEmpty => '当前无活跃端口转发 · 开关任意端口即启用';
  @override
  String get pfActivateSaved => '全部启用';
  @override
  String get pfTunnelActiveHint => '转发已开启';
  @override
  String get pfOpenLocalBrowser => '本地浏览器打开 ↗';
  @override
  String get pfSavedPending => '已保存 · 待启动';
  @override
  String get pfDisabled => '未启用';
  @override
  String get pfOpenBrowserShort => '浏览器打开 ↗';
  @override
  String get pfRemovePortTooltip => '移除该转发端口';
  @override
  String get pfCustomInputHint => '输入自定义端口号（如 4000 或 3001:3000）...';
  @override
  String get pfCustomAddButton => '+ 添加';
  @override
  String get pfPresetNextJsTitle => 'Next.js Web 应用';
  @override
  String get pfPresetNextJsTag => '前端';
  @override
  String get pfPresetViteTitle => 'Vite 开发服务';
  @override
  String get pfPresetViteTag => '开发服务';
  @override
  String get pfPresetApiTitle => '本地 API 服务';
  @override
  String get pfPresetApiTag => '接口';
  @override
  String pfPresetRoute(int port) => '远端 :$port → 127.0.0.1:$port';
  @override
  String get pfErrEmptyInput => '请输入端口号（如 4000 或 3001:3000）';
  @override
  String get pfErrInvalidPortRange => '端口号必须是 1–65535 的整数';
  @override
  String get pfErrInvalidPairFormat => '端口格式无效，请使用 本地端口:远程端口（范围 1–65535）';
  @override
  String get pfErrInvalidTriplePortRange => '端口格式无效，端口必须在 1–65535 之间';
  @override
  String get pfErrInvalidRemoteHost => '远程主机名无效';
  @override
  String get pfErrInvalidFormat => '格式无效，请输入 端口、本地:远程 或 本地:主机:远程';
  @override
  String pfErrTunnelStream(String detail) => '端口转发连接异常：$detail';
  @override
  String pfErrTunnelStartFailed(String detail) => '启动端口转发失败：$detail';
  @override
  String get pfErrPasswordRequired =>
      '端口转发需要验证设备密码，请打开独立端口窗口或确认信任此设备';
  @override
  String pfErrLocalPortOccupiedByCustom(int port) =>
      '本地端口 :$port 已被自定义转发规则占用';
  @override
  String pfErrEnablePortFailed(int port, String detail) =>
      '开启端口 :$port 转发失败：$detail';
  @override
  String pfErrDisablePortFailed(int port, String detail) =>
      '关闭端口 :$port 转发失败：$detail';
  @override
  String pfErrTogglePortFailed(int port, String detail) =>
      '端口 :$port 操作失败：$detail';
  @override
  String pfErrDuplicateLocalPort(int port) => '本地端口 :$port 已存在转发规则';
  @override
  String pfErrAddPortFailed(int port, String detail) =>
      '添加端口 :$port 转发失败：$detail';
  @override
  String pfErrAddPortSimpleFailed(int port, String detail) =>
      '添加端口 :$port 失败：$detail';
  @override
  String pfErrRemovePortFailed(int port, String detail) =>
      '移除端口 :$port 转发失败：$detail';
  @override
  String pfErrRemovePortSimpleFailed(int port, String detail) =>
      '移除端口 :$port 失败：$detail';
  @override
  String pfErrInvalidPortNumber(int port) => '端口无效：$port';
  @override
  String pfErrOpenBrowserFailed(String uri) => '无法打开本地浏览器：$uri';
  @override
  String pfErrOpenBrowserFailedDetail(String uri, String detail) =>
      '无法打开本地浏览器：$uri ($detail)';

  // Terminal
  @override
  String get termWindowTitle => '远程终端';
  @override
  String get termNewTabTooltip => '新建终端标签';

  // File Transfer
  @override
  String get ftWindowTitle => '文件传输';
  @override
  String get ftKindDiskImage => '磁盘映像';
  @override
  String get ftKindInstaller => '安装包';
  @override
  String get ftKindArchive => '归档';
  @override
  String get ftKindPng => 'PNG 图像';
  @override
  String get ftKindJpeg => 'JPEG 图像';
  @override
  String get ftKindWebp => 'WebP 图像';
  @override
  String get ftKindSvg => 'SVG 矢量';
  @override
  String get ftKindGif => 'GIF 图像';
  @override
  String get ftKindHeic => 'HEIC 图像';
  @override
  String get ftKindText => '文本文档';
  @override
  String get ftKindPdf => 'PDF 文档';
  @override
  String get ftKindLog => '日志';
  @override
  String get ftKindConfig => '配置';
  @override
  String get ftKindDrive => '磁盘';
  @override
  String get ftKindFolder => '文件夹';
  @override
  String get ftKindFile => '文件';
  @override
  String ftEtaSeconds(int secs) => '剩余 ${secs}s';
  @override
  String ftEtaMinutesSeconds(int mins, int secs) => '剩余 ${mins}m ${secs}s';
  @override
  String ftEtaMinutes(int mins) => '剩余 ${mins}m';
  @override
  String ftEtaHoursMinutes(int hours, int mins) => '剩余 ${hours}h ${mins}m';
  @override
  String ftSelectedWithSize(int count, String size) => '已选 $count 项 ($size)';
  @override
  String ftSelectedCount(int count) => '已选 $count 项';
  @override
  String get ftLocalMacFallback => '本机 Mac';
  @override
  String get ftSessionReady => '会话就绪';
  @override
  String get ftRouteP2p => '直连';
  @override
  String get ftRouteRelay => '中继';
  @override
  String get ftRouteConnecting => '连接中…';
  @override
  String get ftOpenDesktop => '进入桌面';
  @override
  String get ftDropToSendHint => '松开以发送到远端当前目录';
  @override
  String get ftActionCreateFolder => '新建文件夹';
  @override
  String get ftCreateFolderHint => '请输入文件夹名称';
  @override
  String get ftInvalidFolderName => '文件夹名称无效';
  @override
  String get ftToolbarParentDir => '上级目录';
  @override
  String get ftToolbarHomeDir => '主目录';
  @override
  String get ftToolbarRefresh => '刷新';
  @override
  String get ftToolbarMore => '更多';
  @override
  String get ftMenuShowHiddenFiles => '显示隐藏文件';
  @override
  String get ftMenuSelectAll => '全选';
  @override
  String get ftMenuUnselectAll => '取消全选';
  @override
  String get ftMenuRename => '重命名';
  @override
  String get ftMenuDelete => '删除';
  @override
  String get ftErrPermissionDenied => '无访问权限，请检查目录权限';
  @override
  String get ftErrNotFound => '找不到指定文件或目录';
  @override
  String get ftErrDiskFull => '目标磁盘空间不足';
  @override
  String get ftErrAlreadyExists => '目标位置已存在同名文件';
  @override
  String get ftErrIsDirectory => '目标路径为文件夹，无法写入';
  @override
  String get ftErrTimeout => '传输超时，请重试';
  @override
  String get ftErrConnectionLost => '连接中断，请重连后重试';
  @override
  String get ftErrTransferDisabled => '对端未开启文件传输权限';
  @override
  String get ftErrGeneric => '传输未能完成，请重试';
  @override
  String get ftSend => '发送';
  @override
  String ftSendCount(int count) => '发送 $count 项';
  @override
  String get ftReceive => '接收';
  @override
  String ftReceiveCount(int count) => '接收 $count 项';
  @override
  String get ftFilterTooltip => '筛选当前目录 (⌘F)';
  @override
  String get ftFilterHint => '筛选当前目录文件...';
  @override
  String ftFilterMatchCount(int count) => '$count 个匹配';
  @override
  String get ftColName => '名称';
  @override
  String get ftColModified => '修改日期';
  @override
  String get ftColKind => '类型';
  @override
  String get ftColSize => '大小';
  @override
  String get ftEmptyNoMatch => '没有匹配的文件';
  @override
  String get ftEmptyDir => '当前目录为空';
  @override
  String get ftContextSendToRemote => '发送到远端';
  @override
  String get ftContextReceiveToLocal => '接收到本机';
  @override
  String ftFooterFiltered(String dir, int filtered, int total) =>
      '筛选自 $dir · 显示 $filtered / $total 项';
  @override
  String ftFooterSelected(int total, String summary) => '共 $total 项 · $summary';
  @override
  String ftFooterLocalIdle(int total) => '共 $total 项 · 双击进入目录';
  @override
  String ftFooterRemoteIdle(int total) => '共 $total 项 · 支持从 Finder 直接拖入发送';
  @override
  String get ftExitSearch => 'ESC 退出搜索';
  @override
  String get ftDeleteSelected => '删除所选';
  @override
  String get ftSelectAll => '⌘A 全选';
  @override
  String ftQueueFinished(int count) => '已完成 $count';
  @override
  String ftQueuePaused(int count) => '已暂停 $count';
  @override
  String get ftQueueTitle => '传输队列';
  @override
  String ftQueueActiveWithSpeed(int count, String speed) =>
      '$count 项进行中 · $speed/s';
  @override
  String ftQueueActive(int count) => '$count 项进行中';
  @override
  String get ftQueueIdle => '空闲就绪';
  @override
  String get ftQueueReadyHint => '可直接拖入文件开始传输';
  @override
  String get ftQueueResumeAll => '全部恢复';
  @override
  String get ftQueueClearCompleted => '清除已完成';
  @override
  String get ftQueueCancelAll => '全部取消';
  @override
  String get ftQueueExpandTooltip => '展开传输队列';
  @override
  String get ftQueueCollapseTooltip => '收起传输队列';
  @override
  String get ftQueueEmptyTitle => '暂无进行中的传输';
  @override
  String get ftQueueEmptyHint =>
      '· 选中文件点击「发送 / 接收」，或直接从 Finder 拖拽文件到远端面板即可开始高速传输';
  @override
  String get ftQueueColName => '文件名称';
  @override
  String get ftQueueColStatus => '状态与进度';
  @override
  String get ftQueueColSource => '来源路径';
  @override
  String get ftQueueColTarget => '目标路径';
  @override
  String get ftQueueColActions => '操作';
  @override
  String get ftJobResumeTooltip => '恢复传输';
  @override
  String get ftJobRemoveTooltip => '移除记录';
  @override
  String get ftJobCancelTooltip => '取消传输';
  @override
  String ftJobTransferring(String pct) => '传输中 · $pct';
  @override
  String get ftJobCanceled => '已取消';
  @override
  String get ftJobSkipped => '已跳过';
  @override
  String get ftJobReceived => '已接收';
  @override
  String get ftJobSent => '已发送';
  @override
  String get ftJobCompleted => '已完成';
  @override
  String ftJobPausedPct(String pct) => '已暂停 · $pct';
  @override
  String get ftJobPaused => '已暂停';
  @override
  String get ftJobPausedHint => '点击右侧恢复断点续传';
  @override
  String get ftJobFailed => '失败';
  @override
  String get ftJobPending => '等待中';
  @override
  String get ftSideLocal => '本机';
  @override
  String get ftSideRemote => '远端';

  // Connection Manager (--cm)
  @override
  String cmKindPortForwardDetail(String detail) => '端口转发 · $detail';
  @override
  String get cmKindFile => '文件传输';
  @override
  String get cmKindTerminal => '远程终端';
  @override
  String get cmKindPortForward => '端口转发';
  @override
  String get cmKindCamera => '远程会话';
  @override
  String get cmKindRemote => '远程桌面';
  @override
  String get cmWaiting => '等待远程会话接入…';
  @override
  String get cmStatusDisconnected => '已断开连接';
  @override
  String cmStatusConnected(String duration) => '已连接 · $duration';
  @override
  String get cmStatusRequesting => '正在请求控制本机…';
  @override
  String get cmPermissionsTitle => '会话权限';
  @override
  String get cmPermInput => '键鼠';
  @override
  String get cmPermClipboard => '剪贴板';
  @override
  String get cmPermAudio => '音频';
  @override
  String get cmPermFiles => '文件';
  @override
  String get cmPermPrivacy => '隐私屏';
  @override
  String get cmCloseWindow => '关闭窗口';
  @override
  String get cmDisconnect => '断开远程连接';
  @override
  String get cmAccept => '允许接入';
  @override
  String get cmDecline => '拒绝';

  // Global Dialogs & Connection States (L1)
  @override
  String get dialogStepChannelReady => '① 已建立通道';
  @override
  String get dialogStepWaitingFrame => '② 等待首帧';
  @override
  String get dialogConnectedTitle => '已连接';
  @override
  String get dialogLoadingFallback => '正在处理…';

  // Auth, Password & Confirmation Dialogs (L2)
  @override
  String get dialogPwdStrengthWeak => '弱';
  @override
  String get dialogPwdStrengthMedium => '中';
  @override
  String get dialogPwdStrengthStrong => '强';
  @override
  String get dialogEnterSubmitHint => '支持 Enter 快速提交 · Esc 取消';
  @override
  String get dialogChannelKeptHint => '通道已保持 · 按 Enter 重新输入密码';
  @override
  String get dialogWaitAcceptTitle => '等待对方接受';
  @override
  String get dialogRelayHintTitle => '直连超时 · 建议走中继';
  @override
  String get dialogAuditNoteTitle => '会话结束审计备注';

  // File Dialogs, Context Menus & Terminal Notice (L3)
  @override
  String get ftDialogRemoveSubtitle => '不可撤销';
  @override
  String get ftDialogOverwriteTitle => '覆盖已存在文件？';
  @override
  String get ftDialogRenameOriginalPrefix => '原名：';
  @override
  String get ftDialogCreateAction => '创建';
  @override
  String get ftDialogConfirmDeleteAction => '确认删除';
  @override
  String get ftMenuSortPrefix => '排序';
  @override
  String get ftMenuRefresh => '刷新当前目录';
  @override
  String get ftMenuDeleteSelected => '删除所选';
  @override
  String get termClipboardNoticeTitle => '终端应用请求写入本机剪贴板';
  @override
  String get termClipboardSingleShotTitle => '终端请求复制文本至剪贴板';
  @override
  String get termClipboardAllow => '允许';
  @override
  String get termClipboardDecline => '拒绝';
  @override
  String get termClipboardCopyOnce => '本次复制';
  @override
  String get termClipboardDismiss => '忽略';

  // Remote Light Chat Popover (L4)
  @override
  String get chatDefaultTitle => '远控消息';
  @override
  String get chatHeaderSubtitle => '会话消息';
  @override
  String get chatCollapseTooltip => '收起为胶囊';
  @override
  String get chatExpandTooltip => '展开聊天窗';
  @override
  String get chatCloseTooltip => '关闭聊天窗';
  @override
  String get chatInputHint => '输入消息，Enter 发送…';
  @override
  String get chatSendTooltip => '发送消息';
  @override
  String get chatEmptyHint => '收到对端消息时会在此展示，按 Esc 归还远控焦点';
  @override
  String get chatDeliveredLabel => '已送达';
  @override
  String chatUnreadBadge(int count) => '$count 条未读';
  @override
  String get chatCollapsedHint => '点击展开';

  // Clipboard File Paste Failure Toasts (C6)
  @override
  String get clipFileTooManyTemp => '剪贴板文件暂存区已满，请先完成粘贴或稍后重试';
  @override
  String get clipFilePasteBusy => '上一个文件粘贴任务尚未完成，请稍候再试';
  @override
  String get clipFilePasteFailed => '跨机文件粘贴失败，可改用拖放上传或文件传输';

  // Remote Canvas Drag & Drop File Upload (C6)
  @override
  String canvasDropHeadline(String targetLabel) =>
      targetLabel == 'Desktop' ? '松手上传至远端桌面' : '松手上传至远端 $targetLabel';
  @override
  String get canvasDropSubheadline => '支持文件与文件夹，不影响当前画面';
  @override
  String get canvasDropViewOnlyBlocked => '当前为只读模式，无法拖放上传文件';
  @override
  String get canvasDropPermissionBlocked => '远端已禁用文件传输权限，无法上传文件';
  @override
  String get canvasDropNotReadyBlocked => '远控会话尚未就绪，请稍后再拖放文件';
  @override
  String get canvasDropConnecting => '正在建立传输通道…';
  @override
  String canvasDropUploadingTitle(int completed, int total) =>
      '正在上传 ($completed/$total)';
  @override
  String canvasDropCompletedTitle(int count, String targetLabel) =>
      '已上传 $count 项至远端 ~/$targetLabel';
  @override
  String get canvasDropFailedTitle => '拖放上传失败';
  @override
  String get canvasDropConnectTimeout => '文件传输通道连接超时，请稍后重试';
  @override
  String get canvasDropPasswordRequired => '文件传输需要验证设备密码，请打开「文件传输」窗口';
  @override
  String get canvasDropNoValidFiles => '未找到可上传的本地文件或文件夹';
  @override
  String canvasDropConflictTitle(String fileName) => '远端已存在「$fileName」';
  @override
  String get canvasDropConflictOverwrite => '覆盖';
  @override
  String get canvasDropConflictSkip => '跳过';
  @override
  String get canvasDropConflictCancel => '取消';
  @override
  String get canvasDropCancelTooltip => '取消上传';
  @override
  String get canvasDropDismissTooltip => '关闭提示';

  // Non-Blocking Reconnect Capsule (C6)
  @override
  String get reconnectConnecting => '正在重连…';
  @override
  String get reconnectConnectingRelay => '正在切换中继重连…';
  @override
  String get reconnectRelayQueued => '本轮拨号结束后将切中继重连…';
  @override
  String get reconnectWakeRecovering => '唤醒恢复连接中…';
  @override
  String get reconnectNetworkRecovering => '检测到网络变化，正在恢复连接…';
  @override
  String reconnectCountdown(int seconds) => '网络波动，$seconds 秒后自动重连…';
  @override
  String get reconnectRetryNow => '立即重试';
  @override
  String get reconnectSwitchRelay => '切中继';
  @override
  String get reconnectCloseTooltip => '断开并关闭';

  // Remote Window Close Confirmation
  @override
  String get remoteCloseConfirmTitleSingle => '断开远程连接？';
  @override
  String get remoteCloseConfirmMessageSingle => '关闭此窗口将断开当前正在连接的远程桌面。';
  @override
  String remoteCloseConfirmTitleMultiple(int count) => '断开全部 $count 个远程连接？';
  @override
  String get remoteCloseConfirmMessageMultiple => '关闭此窗口将断开窗口内全部正在连接的远程会话。';
  @override
  String get remoteCloseConfirmCheckbox => '关闭窗口前再次确认';
  @override
  String get remoteCloseConfirmAction => '断开连接';

  // Session Takeover & Remote Disconnect Dialogs
  @override
  String get takeoverConfirmTitle => '接管设备';
  @override
  String takeoverConfirmBodyWithName(String controllerName) =>
      '「$controllerName」正在控制此电脑。接管后，对方连接将自动断开。';
  @override
  String takeoverConfirmBodyMultiple(int count) =>
      '当前有 $count 台设备正在控制此电脑。接管后，现有远程连接将自动断开。';
  @override
  String get takeoverConfirmBodyGeneric => '当前有其他设备正在控制此电脑。接管后，对方连接将自动断开。';
  @override
  String get takeoverConfirmButton => '接管设备';
  @override
  String get takenOverDialogTitle => '连接已断开';
  @override
  String takenOverDialogBodyWithName(String byName) => '当前电脑已被「$byName」接管。';
  @override
  String get takenOverDialogBodyGeneric => '当前电脑已被其他设备接管。';
  @override
  String get takenOverTakeBackButton => '重新接管';
  @override
  String get disconnectedByOwnerDialogTitle => '远程连接已断开';
  @override
  String get disconnectedByOwnerDialogBody => '已从其他设备断开此远程连接。';
  @override
  String get disconnectedByOwnerReconnectButton => '重新连接';

  // PG-3 macOS Native Tab Bar & Cascading Control Center
  @override
  String get ccMenuDisplays => '显示屏';
  @override
  String get ccMenuSwitchNextDisplay => '切换下一个屏幕';
  @override
  String get ccMenuQuality => '画质';
  @override
  String get ccMenuWindowPip => '窗口与小窗';
  @override
  String get ccMenuAudio => '声音';
  @override
  String get ccMenuPrivacyShield => '工位安全护盾';
  @override
  String get ccMenuPrivacyShieldActive => '工位安全护盾 (防窥中)';
  @override
  String get ccMenuKeyboardClipboard => '键盘与剪贴板';
  @override
  String get ccMenuDevTools => '开发工具';
  @override
  String get ccMenuUseBackupRelay => '使用安全备用中继';
  @override
  String get ccMenuUseBackupRelayHint => '直连卡顿时可临时切换，仅本次会话生效';
  @override
  String get ccMenuDisconnect => '退出远控';
  @override
  String get ccTabPrivacyBadge => '防窥中';
  @override
  String get ccTabPrivacyOffTooltip => '开启防窥模式';
  @override
  String get ccViewDiagnostics => '查看连接诊断';
  @override
  String get ccCopyDiagnostics => '复制诊断摘要';
  @override
  String get ccResolutionSelectLabel => '选择分辨率';
}

mixin VibeRemoteStringsEn implements VibeRemoteStrings {
  // Common / Shared Remote
  @override
  String get commonBack => 'Back';
  @override
  String get remoteClose => 'Close';
  @override
  String get remoteConnectOtherDevice => 'Connect to Another Device';
  @override
  String get subwindowNewSession => 'New Session';
  @override
  String get remoteEscapeGrabToast =>
      'Keyboard grab released — click the canvas to resume';
  @override
  String get remoteSettingKeepAwakeIdle =>
      'Keep Mac awake while idle (display may still dim)';
  @override
  String get remoteSettingPrivacyAutoMute =>
      'Auto-mute speakers in Privacy Screen';
  @override
  String get shortcutsManagedByControlCenterHint =>
      'Floating Orb, Mini Window, Release Keyboard Grab, Display Switch, File Transfer, and Network HUD hotkeys are managed in Control Center › Custom Hotkeys.';
  @override
  String shortcutsReservedConflictHint(String otherLabel) =>
      'Conflicts with "$otherLabel". Change or clear it in Control Center first.';

  // Display Tab Bar & HiDPI
  @override
  String displayTabLabel(int number, {required bool isPrimary}) =>
      isPrimary ? 'Display $number · Main' : 'Display $number';
  @override
  String get displayVirtualComingSoonToast =>
      'Virtual displays are not supported on this remote device';
  @override
  String displaySwitchShortcutBoth(String prev, String next) =>
      'Switch display: $prev / $next';
  @override
  String displaySwitchShortcutSingle(String key) => 'Switch display: $key';
  @override
  String get displayPrivacySwitchDisabled =>
      'Display switching is unavailable while Privacy Screen is active';
  @override
  String get displayClickOrDragDetach =>
      'Click to switch · Click ↗ or drag down to detach';
  @override
  String get displayDetachTooltip => 'Detach into standalone window';
  @override
  String displayDragReleaseDetach(String label) =>
      'Release to open in new window · $label';
  @override
  String displayDragDownDetach(String label) => 'Drag down to detach · $label';
  @override
  String displayAllTooltip(int count) => 'Show all $count displays combined';
  @override
  String get displayAllLabel => 'All';
  @override
  String get displayAddVirtualTooltip => 'Add / manage virtual displays';
  @override
  String get displayVirtualBadge => 'Virtual';
  @override
  String get displayVirtualHeadlessBadge => 'Headless';
  @override
  String get displayVirtualMenuHeader => 'Virtual Extended Displays';
  @override
  String displayVirtualMatchLocal(String res) => 'Add Local HiDPI ($res)';
  @override
  String displayVirtualPresetHiDpi(String res) => 'Add $res HiDPI Display';
  @override
  String displayVirtualLimitReached(int maxCount) =>
      'Limit reached (max $maxCount extended)';
  @override
  String displayVirtualActiveSection(int count, int maxCount) =>
      'Active Extended Displays ($count/$maxCount)';
  @override
  String displayVirtualRemoveItem(int slot, String res) =>
      'Remove Virtual Display $slot ($res)';
  @override
  String get displayVirtualRemoveAll => 'Remove All Extended Displays';
  @override
  String get displayVirtualRemoveTooltip => 'Remove virtual display';
  @override
  String get displayVirtualCreatingToast => 'Creating virtual display…';
  @override
  String get displayVirtualRemovingToast => 'Removing virtual display…';
  @override
  String get displayVirtualHeadlessHint =>
      'Auto headless virtual display · destroyed on disconnect';
  @override
  String get displayHiDpiTooltip =>
      'Resolution & HiDPI match (restores original on disconnect)';
  @override
  String displayHiDpiMatched(String targetLabel) =>
      'Matched HiDPI ($targetLabel)';
  @override
  String displayHiDpiMatch(String targetLabel) => 'Match HiDPI ($targetLabel)';
  @override
  String displayHiDpiRestore(String origLabel) =>
      'Reset Resolution ($origLabel)';
  @override
  String get displayResolutionFallback => 'Display';
  @override
  String get displayEscapedInputTooltip =>
      'Remote keyboard grab paused — click here or the canvas to resume';
  @override
  String get displayEscapedInputPill => 'Input Released · Resume';
  @override
  String displayRecallOrbTooltip(String hint) => 'Show Floating Orb ($hint)';

  // Quality & Bitrate
  @override
  String get qualityTitle => 'Quality & Bitrate';
  @override
  String get qualityPresetBalancedTitle => 'Balanced';
  @override
  String get qualityPresetBalancedShort => 'Balanced';
  @override
  String get qualityPresetBalancedSubtitle =>
      'Sharp and smooth for everyday work';
  @override
  String get qualityPresetCodeTitle => 'Crisp Code 4:4:4';
  @override
  String get qualityPresetCodeShort => 'Crisp Code';
  @override
  String get qualityPresetCodeSubtitle =>
      'Sharper text and code edges for close reading';
  @override
  String get qualityPresetLowTitle => 'Data Saver';
  @override
  String get qualityPresetLowShort => 'Data Saver';
  @override
  String get qualityPresetLowSubtitle => 'Saves bandwidth on slower networks';
  @override
  String get qualityRetinaCaptureTitle => 'Resolution Scaling';
  @override
  String get qualityRetinaModeAutoShort => 'Auto';
  @override
  String get qualityRetinaMode1xShort => 'Standard 1x';
  @override
  String get qualityRetinaModeRetinaShort => 'Native Retina';
  @override
  String get qualityRetinaModeAutoHint =>
      'Optimizes smoothness on 5K/6K displays; keeps full detail in Crisp Code';
  @override
  String get qualityRetinaMode1xHint =>
      'Stream at standard resolution for lower latency and bandwidth';
  @override
  String get qualityRetinaModeRetinaHint =>
      'Preserve full Retina detail for sharpest text with higher bandwidth';
  @override
  String get qualityTargetFpsTitle => 'Target frame rate';
  @override
  String get qualityTargetFpsPromotionBadge => 'ProMotion';
  @override
  String get qualityTargetFps30Short => '30 fps';
  @override
  String get qualityTargetFps60Short => '60 fps';
  @override
  String get qualityTargetFps120Short => '120 fps';
  @override
  String get qualityTargetFps120Hint =>
      'Automatically enabled on high-refresh displays with good network; falls back to 60 fps when needed';
  @override
  String get qualityTargetFps120CodeClarityHint =>
      '120 fps is not available in Crisp Code — switch to Balanced to enable it';
  @override
  String get qualityHourlyUnlimited => 'Unlimited (max)';
  @override
  String qualityHourlyMb(int mb) => '≤ $mb MB/h (max)';
  @override
  String qualityHourlyGb(String gb) => '≤ $gb GB/h (max)';
  @override
  String get hudRelayUpgrading => 'Relay · Upgrading';
  @override
  String get hudRelayBackup => 'Relay · Backup';
  @override
  String get hudClickForDiagnosticsTooltip =>
      'Click to view connection status';
  @override
  String hudP2pUpgradedToast(String transport) =>
      'Switched to direct ($transport)';

  // P2P Diagnostics & QoS Protection (Phase P3)
  @override
  String get p2pQosAlertTitle =>
      'Connection is unstable — switch to Relay for stability';
  @override
  String get p2pQosAlertSwitchRelay => 'Switch to Relay';
  @override
  String get p2pQosAlertSwitchBackupRelay => 'Switch to Relay';
  @override
  String get p2pQosAlertDetails => 'Details';
  @override
  String get p2pQosAlertDismissTooltip => 'Dismiss alert';
  @override
  String get p2pQosAutoSwitchedBackupToast =>
      'Connection unstable — automatically switched to Relay';
  @override
  String get p2pQosReasonHighLoss => 'Sustained packet loss';
  @override
  String get p2pQosReasonFecSaturatedLoss => 'Heavy packet loss';
  @override
  String get p2pQosReasonLowBitrateHighDelay =>
      'Low speed with high frame delay';
  @override
  String get p2pQosReasonGeneric => 'Network instability';
  @override
  String get p2pDiagTitle => 'Connection Status';
  @override
  String get p2pDiagCloseTooltip => 'Close (Esc)';
  @override
  String get p2pDiagRouteDirect => 'Direct';
  @override
  String get p2pDiagRouteRelay => 'Relayed';
  @override
  String get p2pDiagRouteTailscaleDirect => 'Tailscale Direct';
  @override
  String get p2pDiagRouteTailscaleRelay => 'Tailscale Relay';
  @override
  String get p2pDiagTopologySection => 'Active Path Topology';
  @override
  String get p2pDiagLocalNode => 'Local';
  @override
  String get p2pDiagRemoteNode => 'Remote';
  @override
  String p2pDiagPhysicalEgressIface(String iface) => 'NIC $iface';
  @override
  String get p2pDiagPathComparisonSection => 'Path Comparison';
  @override
  String get p2pDiagCurrentPathLabel => 'Current Path';
  @override
  String get p2pDiagBackupRelayLabel => 'Backup Relay';
  @override
  String p2pDiagPathScore(int score) => 'Score $score';
  @override
  String get p2pDiagBackupProbeProbing => 'Probing...';
  @override
  String get p2pDiagBackupProbeUnreachable => 'Unreachable';
  @override
  String get p2pDiagBackupProbeTimeout => 'Timed out';
  @override
  String get p2pDiagBackupProbeIdle => 'Not probed';
  @override
  String get p2pDiagBackupProbeRefreshTooltip => 'Re-probe backup relay RTT';
  @override
  String get p2pDiagSwitchToBackupButton => 'Switch to Backup';
  @override
  String get p2pDiagPathPreferredBadge => 'Preferred';
  @override
  String get p2pDiagPathActiveBadge => 'Active';
  @override
  String p2pDiagSwitchCooldownBadge(int seconds) => 'Cooldown ${seconds}s';
  @override
  String get p2pDiagAttemptsSection => 'Punch Attempt Trajectory';
  @override
  String get p2pDiagAttemptsEmpty =>
      'No punch attempts recorded yet; waiting for network profile';
  @override
  String get p2pDiagTelemetrySection => 'Connection Metrics';
  @override
  String get p2pDiagActionsSection => 'Quick Actions';
  @override
  String get p2pDiagRetryButton => 'Retry Direct Connection';
  @override
  String get p2pDiagRetryingButton => 'Retrying direct…';
  @override
  String p2pDiagRetryCooldown(int seconds) => 'Retry in ${seconds}s';
  @override
  String get p2pDiagRetryTriggeredToast => 'Retrying direct connection';
  @override
  String get p2pDiagTempForceRelayTitle => 'Temporarily Use Relay';
  @override
  String get p2pDiagTempForceRelaySubtitle =>
      'Session-only override for better stability on restricted networks';
  @override
  String get p2pDiagPolicyRelayLockedSubtitle =>
      'Enforced by relay policy';
  @override
  String get p2pDiagTempForceRelayEnabledToast =>
      'Switched to relay mode';
  @override
  String get p2pDiagTempForceRelayDisabledToast =>
      'Automatic direct connection resumed';
  @override
  String get p2pDiagCopyReportButton => 'Copy Support Report';
  @override
  String get p2pDiagReportCopiedButton => 'Support Report Copied';
  @override
  String get p2pDiagReportCopiedToast =>
      'Support report copied to clipboard';
  @override
  String get p2pDiagUnreachableTitle =>
      'Direct connection unavailable on current network · Relay active';
  @override
  String p2pDiagEgressMasked(String masked) => 'Egress $masked';
  @override
  String get p2pDiagMetricSpeed => 'Speed';
  @override
  String get p2pDiagMetricRtt => 'Latency';
  @override
  String get p2pDiagMetricFps => 'Frame Rate';
  @override
  String get p2pDiagMetricFrameDelay => 'Frame Delay';
  @override
  String get p2pDiagMetricLoss => 'Packet Loss';
  @override
  String get p2pDiagMetricTraffic => 'Traffic';
  @override
  String get p2pDiagMetricCodec => 'Codec';
  @override
  String get p2pDiagMetricRenderPipeline => 'Render Pipeline';
  @override
  String get p2pDiagMetricDecodeLatency => 'Decode';
  @override
  String get p2pDiagFecTitle => 'FEC Protection';
  @override
  String get p2pDiagFecBypassBadge => 'FEC Bypass';
  @override
  String get p2pDiagFecBypassHint => 'Bypass (0% overhead)';
  @override
  String get p2pDiagFecZeroOverhead => '0% overhead';
  @override
  String p2pDiagFecModeBadge(String mode) => 'FEC $mode';
  @override
  String p2pDiagLossRawShort(String rawPct) => 'Raw $rawPct%';
  @override
  String p2pDiagLossDualComparison(String rawPct, String effectivePct) =>
      'Raw $rawPct% → Effective $effectivePct%';
  @override
  String p2pDiagLossTooltip(String rawPct, String effectivePct) =>
      'Raw UDP loss $rawPct%, effective loss $effectivePct% after FEC';
  @override
  String p2pDiagFecRecovered(int count) => '$count pkt recovered';
  @override
  String get p2pDiagFastInputBadge => 'Fast Input';
  @override
  String get benchmarkSectionTitle => '60s Anti-Regression Benchmark';
  @override
  String get benchmarkStartButton => 'Start 60s Benchmark';
  @override
  String get benchmarkCancelButton => 'Cancel';
  @override
  String get benchmarkRunAgainButton => 'Run Again';
  @override
  String get benchmarkCopyButton => 'Copy Sanitized Card';
  @override
  String get benchmarkCopiedButton => 'Benchmark Card Copied';
  @override
  String get benchmarkCopiedToast => 'Sanitized 60s benchmark card copied';
  @override
  String benchmarkRecordingProgress(int elapsedSec, int totalSec) =>
      'Recording ${elapsedSec}s / ${totalSec}s';
  @override
  String get benchmarkStageCapShort => 'Cap';
  @override
  String get benchmarkStageEncShort => 'Enc';
  @override
  String get benchmarkStageTxQShort => 'TxQ';
  @override
  String get benchmarkStageRttShort => 'RTT';
  @override
  String get benchmarkStageDecShort => 'Dec';
  @override
  String get benchmarkStageRndShort => 'Rnd';
  @override
  String get benchmarkMetricFpsAvgLow => 'Avg / 1% Low FPS';
  @override
  String get benchmarkMetricMaxFreeze => 'Max Freeze';
  @override
  String get benchmarkMetricHitches => 'Hitches >50 / >150ms';
  @override
  String get benchmarkCardHeader =>
      'VibeRemote L3 60s Anti-Regression Benchmark (Sanitized)';
  @override
  String get benchmarkCardLinkHeading => 'Link Snapshot';
  @override
  String get benchmarkCardStagesHeading => '6-Stage Latency (ms)';
  @override
  String get benchmarkCardFluidityHeading => 'Fluidity';
  @override
  String get benchmarkCardStageCol => 'Stage';
  @override
  String get p2pStageStage1 => 'Stage 1 Fast Race';
  @override
  String get p2pStageStage2 => 'Stage 2 Background Upgrade';
  @override
  String get p2pStageSteady => 'Steady';
  @override
  String get p2pStageForceRelay => 'Temp Force Relay';
  @override
  String get p2pStageIdle => 'Idle';
  @override
  String get p2pNatEim => 'UDP Cone (EIM)';
  @override
  String p2pNatEdmSeq(int? stride) =>
      stride != null ? 'Sequential Sym (Δ$stride)' : 'Sequential Symmetric';
  @override
  String get p2pNatEdmRand => 'Random Symmetric';
  @override
  String get p2pNatUdpBlocked => 'UDP Blocked';
  @override
  String get p2pNatUnknown => 'Unknown';
  @override
  String get p2pAttemptSucceeded => 'Succeeded';
  @override
  String get p2pAttemptFailed => 'Failed';
  @override
  String get p2pAttemptSkipped => 'Skipped';
  @override
  String get p2pAttemptTimeout => 'Timeout';
  @override
  String get p2pAttemptCooldown => 'Cooldown';
  @override
  String get p2pAttemptRejectedGate => 'Gate Rejected';
  @override
  String get p2pAttemptInProgress => 'Probing';
  @override
  String get p2pReasonOk => 'Direct path established';
  @override
  String get p2pReasonNoLanMatch => 'No matching LAN/overlay subnet';
  @override
  String get p2pReasonIpv6NotReady =>
      'Public IPv6 not ready on one or both peers';
  @override
  String get p2pReasonNoUpnp => 'No usable UPnP/NAT-PMP mapping';
  @override
  String get p2pReasonIceTimeout => 'WebRTC ICE negotiation timed out';
  @override
  String get p2pReasonPunchTimeout => 'UDP punch handshake timed out';
  @override
  String get p2pReasonSignalOffline => 'Peer signaling offline';
  @override
  String get p2pReasonSignalTimeout => 'Signaling answer timed out';
  @override
  String get p2pReasonSignalRejected => 'Peer rejected traversal signal';
  @override
  String get p2pReasonIceRelayedRejected =>
      'ICE negotiated relayed pair; skipped';
  @override
  String get p2pReasonStunProbeFailed => 'STUN egress probe failed';
  @override
  String get p2pReasonRemoteNoBirthday =>
      'Remote peer does not support birthday punch';
  @override
  String get p2pReasonE2eeHandshakeFailed => 'Direct E2EE handshake failed';
  @override
  String get p2pReasonHotSwapAckTimeout =>
      'Hot-swap ACK timed out; kept active relay';
  @override
  String get p2pReasonQualityGateRejected => 'P2P failed quality gate';
  @override
  String get p2pReasonBirthdayCooldown => 'Birthday punch in cooldown';
  @override
  String get p2pReasonGateRttHigh => 'P2P RTT exceeded quality gate';
  @override
  String get p2pReasonGateLoss => 'Packet loss detected in quality gate';
  @override
  String get p2pReasonGateBackupRelayBetter =>
      'Healthy backup relay outperformed P2P; skipped hot-swap';
  @override
  String get p2pReasonDualEdmRand =>
      'Both peers random symmetric NAT without IPv6/UPnP';
  @override
  String get p2pReasonUdpBlocked => 'Outbound UDP blocked by network';
  @override
  String get p2pReasonRemoteNoHotSwap =>
      'Remote peer does not support hot-swap';
  @override
  String get p2pReasonForceRelayEnabled => 'Force relay mode active';
  @override
  String get p2pReasonBackupRelay => 'Using high-bandwidth backup relay';
  @override
  String get p2pReasonBackupRelayFailed =>
      'Backup relay unreachable; fell back to default';
  @override
  String get p2pReasonDefaultRelay => 'Using default relay fallback';
  @override
  String p2pReasonUnknown(String code) => 'Code: $code';
  @override
  String get p2pReportHeader =>
      'VibeRemote P2P Diagnostics Report (Sanitized)';
  @override
  String get p2pReportFieldPeer => 'Peer';
  @override
  String get p2pReportFieldTransport => 'Active Transport';
  @override
  String get p2pReportFieldStage => 'Stage';
  @override
  String get p2pReportFieldRelayMode => 'Relay Mode';
  @override
  String get p2pReportFieldLocalNat => 'Local NAT';
  @override
  String get p2pReportFieldRemoteNat => 'Remote NAT';
  @override
  String get p2pReportFieldCapabilities => 'Remote Capabilities';
  @override
  String get p2pReportFieldTelemetry => 'Live Telemetry';
  @override
  String get p2pReportFieldRenderPipeline => 'Render Pipeline';
  @override
  String get p2pReportFieldProtection => 'Transport Protection';
  @override
  String get p2pReportFieldQos => 'QoS Status';
  @override
  String get p2pReportFieldBackupProbe => 'Backup Relay Probe';
  @override
  String get p2pReportFieldAttempts => 'Attempt Trajectory';
  @override
  String get p2pReportQosHealthy => 'Healthy';
  @override
  String p2pReportQosDegraded(String reason) => 'Degraded ($reason)';
  @override
  String get p2pRelayModeBackup => 'Backup Relay';
  @override
  String get p2pRelayModeDefault => 'Default Relay';
  @override
  String get p2pRelayModeNone => 'None (Direct)';
  @override
  String get qualityBitrateCeiling => 'Bitrate Limit';
  @override
  String get qualitySessionTraffic => 'Session Traffic';
  @override
  String get qualityEstMax => 'Est. Max';
  @override
  String get qualityStaticEncodingHint =>
      'Encoding pauses on static screens; actual usage is much lower';
  @override
  String get qualityNetworkHud => 'Network HUD';
  @override
  String qualityCurrentBoth(String codec, String chroma) =>
      'Live: $codec · $chroma';
  @override
  String qualityCurrentSingle(String value) => 'Live: $value';
  @override
  String get qualityCurrentWaiting => 'Live: Waiting';

  // Control Center & Hotkeys
  @override
  String get hotkeyReservedToggleOrb => 'Control Center · Toggle Floating Orb';
  @override
  String get hotkeyReservedTogglePip => 'Control Center · Mini Window';
  @override
  String get hotkeyReservedEscapeGrab =>
      'Control Center · Release Keyboard Grab';
  @override
  String get hotkeyReservedSwitchPrev => 'Control Center · Previous Display';
  @override
  String get hotkeyReservedSwitchNext => 'Control Center · Next Display';
  @override
  String get hotkeyReservedFileTransfer => 'Control Center · File Transfer';
  @override
  String get hotkeyReservedToggleHud => 'Control Center · Network HUD';
  @override
  String get hotkeyShortToggleOrb => 'Toggle Floating Orb';
  @override
  String get hotkeyShortTogglePip => 'Mini Window';
  @override
  String get hotkeyShortEscapeGrab => 'Release Keyboard Grab';
  @override
  String get hotkeyShortSwitchPrev => 'Previous Display';
  @override
  String get hotkeyShortSwitchNext => 'Next Display';
  @override
  String get hotkeyShortFileTransfer => 'File Transfer';
  @override
  String get hotkeyShortToggleHud => 'Network HUD';
  @override
  String hotkeyErrMissingModifier(String label) =>
      '"$label" must include a ⌃ / ⌥ / ⌘ modifier key';
  @override
  String hotkeyErrUnsupportedKey(String label) =>
      '"$label" key is unsupported. Use letters, digits, arrows, common symbols, or F1–F12.';
  @override
  String hotkeyErrDuplicate(String labelA, String labelB) =>
      '"$labelA" and "$labelB" cannot use the same hotkey';
  @override
  String get hotkeyRecordErrMissingModifier =>
      'Include at least one ⌃ / ⌥ / ⌘ modifier key';
  @override
  String get hotkeyRecordErrUnsupportedKey =>
      'Unsupported key. Use letters, digits, arrows, common symbols, or F1–F12.';

  @override
  String get ccCollapseTooltip => 'Collapse Control Center';
  @override
  String ccOrbTooltip(String keycaps) =>
      'Control Center (drag to dock · $keycaps to toggle)';
  @override
  String get ccTitle => 'Control Center';
  @override
  String ccHideOrbTooltip(String keycaps) =>
      'Hide Floating Orb (press $keycaps or click the top bar icon to restore)';
  @override
  String get ccGroupWindow => 'Window';
  @override
  String get ccExitFullscreen => 'Exit Full';
  @override
  String get ccFullscreen => 'Full Screen';
  @override
  String get ccViewOriginal => 'Original 1:1';
  @override
  String get ccViewFit => 'Fit';
  @override
  String get ccMiniWindow => 'Mini Window';
  @override
  String get ccHiDpiTitle => 'Match HiDPI';
  @override
  String ccHiDpiCurrent(String res) => 'Now $res';
  @override
  String get ccHiDpiRestore => 'Reset';
  @override
  String get ccHiDpiMatched => 'Matched';
  @override
  String get ccHiDpiMatch => 'Match';
  @override
  String get ccAutoHiDpiTitle => 'Auto-Match HiDPI on Connect';
  @override
  String get ccAutoHiDpiSubtitle =>
      'Match local HiDPI on connect; auto-restores on disconnect';
  @override
  String get ccFullscreenAutoHideTopBarTitle =>
      'Auto-Hide Top Bar in Fullscreen';
  @override
  String get ccFullscreenAutoHideTopBarSubtitle =>
      'Maximizes screen space in fullscreen; hover top edge to reveal';
  @override
  String get ccGroupPeripherals => 'Peripherals & Shortcuts';
  @override
  String get ccPassthroughTitle => 'System Shortcut Passthrough';
  @override
  String get ccCapsLockPassthroughTitle => 'CapsLock Input Switch Passthrough';
  @override
  String get ccCapsLockPassthroughSubtitle =>
      'Forward CapsLock for remote IME without toggling local CapsLock';
  @override
  String get ccEscapeHotkeyLabel => 'Release Key';
  @override
  String get ccInputMonitoringHint =>
      'Grant Input Monitoring in System Settings to forward Cmd+Tab and Ctrl+Arrows';
  @override
  String get ccClipboardTitle => 'Shared Clipboard';
  @override
  String get ccClipboardSubtitle => 'Sync text and PNG screenshots';
  @override
  String get ccFileCopyPasteTitle => 'File Copy & Paste';
  @override
  String get ccFileCopyPasteSubtitle => 'Copy & paste files via Finder ⌘C / ⌘V';
  @override
  String get ccCustomHotkeys => 'Custom Hotkeys';
  @override
  String get ccGroupSecurity => 'Security & Audio';
  @override
  String get ccPrivacyActiveBadge => 'Privacy On';
  @override
  String get ccPrivacyTitle => 'Privacy Screen';
  @override
  String get ccPrivacySubtitleAvailable =>
      'Blank remote screen & auto-mute host speakers';
  @override
  String get ccPrivacySubtitleUnavailable =>
      'Not supported or unauthorized in this session';
  @override
  String get ccPrivacySwitchToPrimaryFirst => 'Please switch to Display 1 first';
  @override
  String get privacyToastEnabled => 'Privacy mode enabled';
  @override
  String get privacyToastDisabled => 'Privacy mode turned off';
  @override
  String get privacyToastPeerExited => 'Privacy mode turned off on remote device';
  @override
  String get privacyToastTurnedOff => 'Privacy mode was turned off';
  @override
  String get privacyToastDenied => 'Remote device denied privacy mode';
  @override
  String get privacyToastUnsupported =>
      'Privacy mode is not supported on remote device';
  @override
  String get privacyToastEnableFailed => 'Failed to enable privacy mode';
  @override
  String get privacyToastDisableFailed => 'Failed to turn off privacy mode';
  @override
  String get ccMuteRemoteTitle => 'Mute Remote Audio';
  @override
  String get ccMuteRemoteOn => 'Remote audio muted (host speakers unchanged)';
  @override
  String get ccMuteRemoteOff => 'Receiving remote audio stream';
  @override
  String get ccLockAfterEndTitle => 'Lock screen on disconnect';
  @override
  String get ccLockAfterEndSubtitle =>
      'Automatically lock remote Mac when session ends';
  @override
  String get ccGroupDevTools => 'Developer Tools';
  @override
  String get ccPortForward => 'Ports';
  @override
  String ccPortForwardCount(int count) => 'Ports · $count';
  @override
  String get ccFileTransfer => 'File Transfer';
  @override
  String get ccTerminal => 'Terminal';
  @override
  String get ccHudSubtitle =>
      'Show live latency next to top bar signal';
  @override
  String get ccHotkeyEditorSubtitle =>
      'Avoids common Cursor & VS Code shortcut conflicts';
  @override
  String get ccHotkeyOrbTitle => 'Toggle Floating Orb';
  @override
  String get ccHotkeyOrbSubtitle => 'Show or hide the Control Center orb';
  @override
  String get ccHotkeyPipTitle => 'Toggle Mini Window';
  @override
  String get ccHotkeyPipSubtitle => 'Switch between Mini Window and full size';
  @override
  String get ccHotkeyEscapeTitle => 'Release Keyboard Grab';
  @override
  String get ccHotkeyEscapeSubtitle =>
      'Click keycap to record (exit full-screen grab)';
  @override
  String get ccHotkeyFileTransferTitle => 'Open File Transfer';
  @override
  String get ccHotkeyFileTransferSubtitle =>
      'Jump directly to dual-pane File Transfer';
  @override
  String get ccHotkeyHudTitle => 'Toggle Network HUD';
  @override
  String get ccHotkeyHudSubtitle => 'Show or hide live latency & bitrate HUD';
  @override
  String get ccHotkeyResetDefaults => 'Reset Defaults';
  @override
  String get ccHotkeyMoreShortcuts => 'More Shortcuts';
  @override
  String get ccHotkeySaveApply => 'Save & Apply';
  @override
  String get ccHotkeySwitchDisplaysTitle => 'Switch Displays';
  @override
  String get ccHotkeySwitchDisplaysSubtitle =>
      'Cycle previous / next display tab';
  @override
  String get ccHotkeyRecordingPrompt => 'Press keys…';
  @override
  String get ccHotkeyUnset => 'Not Set';
  @override
  String get ccHotkeyClearTooltip => 'Clear hotkey';
  @override
  String get ccHotkeyPassthroughOn => 'System Shortcut Passthrough (On)';
  @override
  String get ccHotkeyPassthroughOff =>
      'System Shortcut Passthrough (currently off)';

  // PiP Overlay
  @override
  String get pipPrivacyShieldTooltip => 'Privacy Screen active';
  @override
  String get pipPrevDisplayTooltip => 'Previous display';
  @override
  String get pipNextDisplayTooltip => 'Next display';
  @override
  String pipDisplayBadge(int current, int total) => 'D$current/$total';
  @override
  String get pipPrivacySwitchDisabled =>
      'Display switching unavailable in Privacy Screen';
  @override
  String pipRestoreTooltip(String hint) => 'Restore window ($hint)';
  @override
  String get pipRestoreButton => 'Restore';
  @override
  String pipCanvasRestoreHint(String hint) =>
      'Double-click or press $hint to restore';

  // Port Forwarding
  @override
  String get pfWindowTitle => 'Port Forwarding';
  @override
  String get pfStatusIsolatedTag => 'Local Only';
  @override
  String get pfStatusStandaloneTag => 'Standalone';
  @override
  String get pfCustomRulesHeader => 'Custom Forwarding Rules';
  @override
  String get pfFooterNote =>
      'Accessible from this Mac only (127.0.0.1) without affecting your remote desktop session.';
  @override
  String get pfPopoverTitle => 'Port Forwarding';
  @override
  String get pfPopoverSubtitle => 'Forward remote Mac localhost ports to this Mac';
  @override
  String get pfOpenStandaloneTooltip => 'Open in standalone window';
  @override
  String pfBannerActive(int count) => count == 1
      ? 'Active: 1 forwarded service'
      : 'Active: $count forwarded services';
  @override
  String pfBannerSaved(int count) => count == 1
      ? '1 saved rule · Toggle any port to start'
      : '$count saved rules · Toggle any port to start';
  @override
  String get pfBannerEmpty => 'No active forwards · Toggle any port to start';
  @override
  String get pfActivateSaved => 'Activate';
  @override
  String get pfTunnelActiveHint => 'Forwarding active';
  @override
  String get pfOpenLocalBrowser => 'Open in Browser ↗';
  @override
  String get pfSavedPending => 'Saved · Idle';
  @override
  String get pfDisabled => 'Off';
  @override
  String get pfOpenBrowserShort => 'Open ↗';
  @override
  String get pfRemovePortTooltip => 'Remove forwarded port';
  @override
  String get pfCustomInputHint => 'Enter port (e.g. 4000 or 3001:3000)…';
  @override
  String get pfCustomAddButton => '+ Add';
  @override
  String get pfPresetNextJsTitle => 'Next.js Web App';
  @override
  String get pfPresetNextJsTag => 'Frontend';
  @override
  String get pfPresetViteTitle => 'Vite Dev Server';
  @override
  String get pfPresetViteTag => 'Dev Server';
  @override
  String get pfPresetApiTitle => 'Local API Server';
  @override
  String get pfPresetApiTag => 'API';
  @override
  String pfPresetRoute(int port) => 'Remote :$port → 127.0.0.1:$port';
  @override
  String get pfErrEmptyInput => 'Enter a port (e.g. 4000 or 3001:3000)';
  @override
  String get pfErrInvalidPortRange =>
      'Port must be an integer between 1 and 65535';
  @override
  String get pfErrInvalidPairFormat =>
      'Invalid format. Use local:remote (1–65535)';
  @override
  String get pfErrInvalidTriplePortRange =>
      'Invalid port range. Ports must be between 1 and 65535';
  @override
  String get pfErrInvalidRemoteHost => 'Invalid remote hostname';
  @override
  String get pfErrInvalidFormat =>
      'Invalid format. Use port, local:remote, or local:host:remote';
  @override
  String pfErrTunnelStream(String detail) => 'Port forwarding error: $detail';
  @override
  String pfErrTunnelStartFailed(String detail) =>
      'Failed to start port forwarding: $detail';
  @override
  String get pfErrPasswordRequired =>
      'Device password required for port forwarding. Open the standalone Ports window or trust this Mac.';
  @override
  String pfErrLocalPortOccupiedByCustom(int port) =>
      'Local port :$port is already used by a custom rule';
  @override
  String pfErrEnablePortFailed(int port, String detail) =>
      'Failed to forward port :$port: $detail';
  @override
  String pfErrDisablePortFailed(int port, String detail) =>
      'Failed to stop forwarding port :$port: $detail';
  @override
  String pfErrTogglePortFailed(int port, String detail) =>
      'Port :$port operation failed: $detail';
  @override
  String pfErrDuplicateLocalPort(int port) =>
      'A rule for local port :$port already exists';
  @override
  String pfErrAddPortFailed(int port, String detail) =>
      'Failed to add port :$port: $detail';
  @override
  String pfErrAddPortSimpleFailed(int port, String detail) =>
      'Failed to add port :$port: $detail';
  @override
  String pfErrRemovePortFailed(int port, String detail) =>
      'Failed to remove port :$port: $detail';
  @override
  String pfErrRemovePortSimpleFailed(int port, String detail) =>
      'Failed to remove port :$port: $detail';
  @override
  String pfErrInvalidPortNumber(int port) => 'Invalid port: $port';
  @override
  String pfErrOpenBrowserFailed(String uri) => 'Could not open browser: $uri';
  @override
  String pfErrOpenBrowserFailedDetail(String uri, String detail) =>
      'Could not open browser: $uri ($detail)';

  // Terminal
  @override
  String get termWindowTitle => 'Terminal';
  @override
  String get termNewTabTooltip => 'New Terminal Tab';

  // File Transfer
  @override
  String get ftWindowTitle => 'File Transfer';
  @override
  String get ftKindDiskImage => 'Disk Image';
  @override
  String get ftKindInstaller => 'Installer';
  @override
  String get ftKindArchive => 'Archive';
  @override
  String get ftKindPng => 'PNG';
  @override
  String get ftKindJpeg => 'JPEG';
  @override
  String get ftKindWebp => 'WebP';
  @override
  String get ftKindSvg => 'SVG';
  @override
  String get ftKindGif => 'GIF';
  @override
  String get ftKindHeic => 'HEIC';
  @override
  String get ftKindText => 'Text';
  @override
  String get ftKindPdf => 'PDF';
  @override
  String get ftKindLog => 'Log';
  @override
  String get ftKindConfig => 'Config';
  @override
  String get ftKindDrive => 'Disk';
  @override
  String get ftKindFolder => 'Folder';
  @override
  String get ftKindFile => 'File';
  @override
  String ftEtaSeconds(int secs) => '${secs}s left';
  @override
  String ftEtaMinutesSeconds(int mins, int secs) => '${mins}m ${secs}s left';
  @override
  String ftEtaMinutes(int mins) => '${mins}m left';
  @override
  String ftEtaHoursMinutes(int hours, int mins) => '${hours}h ${mins}m left';
  @override
  String ftSelectedWithSize(int count, String size) => '$count selected ($size)';
  @override
  String ftSelectedCount(int count) => '$count selected';
  @override
  String get ftLocalMacFallback => 'This Mac';
  @override
  String get ftSessionReady => 'Ready';
  @override
  String get ftRouteP2p => 'Direct';
  @override
  String get ftRouteRelay => 'Relay';
  @override
  String get ftRouteConnecting => 'Connecting…';
  @override
  String get ftOpenDesktop => 'Open Desktop';
  @override
  String get ftDropToSendHint => 'Drop to send to remote folder';
  @override
  String get ftActionCreateFolder => 'New Folder';
  @override
  String get ftCreateFolderHint => 'Enter folder name';
  @override
  String get ftInvalidFolderName => 'Invalid folder name';
  @override
  String get ftToolbarParentDir => 'Parent Folder';
  @override
  String get ftToolbarHomeDir => 'Home';
  @override
  String get ftToolbarRefresh => 'Refresh';
  @override
  String get ftToolbarMore => 'More';
  @override
  String get ftMenuShowHiddenFiles => 'Show Hidden Files';
  @override
  String get ftMenuSelectAll => 'Select All';
  @override
  String get ftMenuUnselectAll => 'Deselect All';
  @override
  String get ftMenuRename => 'Rename';
  @override
  String get ftMenuDelete => 'Delete';
  @override
  String get ftErrPermissionDenied => 'Permission denied. Check folder access.';
  @override
  String get ftErrNotFound => 'File or folder not found';
  @override
  String get ftErrDiskFull => 'Not enough disk space';
  @override
  String get ftErrAlreadyExists => 'A file with the same name already exists';
  @override
  String get ftErrIsDirectory => 'Target path is a folder';
  @override
  String get ftErrTimeout => 'Transfer timed out. Please retry.';
  @override
  String get ftErrConnectionLost => 'Connection interrupted. Please retry.';
  @override
  String get ftErrTransferDisabled =>
      'File transfer is disabled on the remote Mac';
  @override
  String get ftErrGeneric => 'Transfer could not be completed. Please retry.';
  @override
  String get ftSend => 'Send';
  @override
  String ftSendCount(int count) => 'Send $count';
  @override
  String get ftReceive => 'Receive';
  @override
  String ftReceiveCount(int count) => 'Receive $count';
  @override
  String get ftFilterTooltip => 'Filter folder (⌘F)';
  @override
  String get ftFilterHint => 'Filter files in this folder…';
  @override
  String ftFilterMatchCount(int count) =>
      count == 1 ? '1 match' : '$count matches';
  @override
  String get ftColName => 'Name';
  @override
  String get ftColModified => 'Modified';
  @override
  String get ftColKind => 'Kind';
  @override
  String get ftColSize => 'Size';
  @override
  String get ftEmptyNoMatch => 'No matching files';
  @override
  String get ftEmptyDir => 'This folder is empty';
  @override
  String get ftContextSendToRemote => 'Send to Remote';
  @override
  String get ftContextReceiveToLocal => 'Receive to Local';
  @override
  String ftFooterFiltered(String dir, int filtered, int total) =>
      'Filtered in $dir · $filtered of $total';
  @override
  String ftFooterSelected(int total, String summary) =>
      total == 1 ? '1 item · $summary' : '$total items · $summary';
  @override
  String ftFooterLocalIdle(int total) => total == 1
      ? '1 item · Double-click to open'
      : '$total items · Double-click to open';
  @override
  String ftFooterRemoteIdle(int total) => total == 1
      ? '1 item · Drop files from Finder to send'
      : '$total items · Drop files from Finder to send';
  @override
  String get ftExitSearch => 'ESC Exit';
  @override
  String get ftDeleteSelected => 'Delete';
  @override
  String get ftSelectAll => '⌘A Select All';
  @override
  String ftQueueFinished(int count) => '$count Done';
  @override
  String ftQueuePaused(int count) => '$count Paused';
  @override
  String get ftQueueTitle => 'Transfer Queue';
  @override
  String ftQueueActiveWithSpeed(int count, String speed) =>
      '$count active · $speed/s';
  @override
  String ftQueueActive(int count) => '$count active';
  @override
  String get ftQueueIdle => 'Idle';
  @override
  String get ftQueueReadyHint => 'Drop files to start transferring';
  @override
  String get ftQueueResumeAll => 'Resume All';
  @override
  String get ftQueueClearCompleted => 'Clear Done';
  @override
  String get ftQueueCancelAll => 'Cancel All';
  @override
  String get ftQueueExpandTooltip => 'Expand queue';
  @override
  String get ftQueueCollapseTooltip => 'Collapse queue';
  @override
  String get ftQueueEmptyTitle => 'No active transfers';
  @override
  String get ftQueueEmptyHint =>
      '· Select files and click Send / Receive, or drag from Finder into the remote pane';
  @override
  String get ftQueueColName => 'File Name';
  @override
  String get ftQueueColStatus => 'Status & Progress';
  @override
  String get ftQueueColSource => 'Source';
  @override
  String get ftQueueColTarget => 'Destination';
  @override
  String get ftQueueColActions => 'Actions';
  @override
  String get ftJobResumeTooltip => 'Resume transfer';
  @override
  String get ftJobRemoveTooltip => 'Remove record';
  @override
  String get ftJobCancelTooltip => 'Cancel transfer';
  @override
  String ftJobTransferring(String pct) => 'Transferring · $pct';
  @override
  String get ftJobCanceled => 'Canceled';
  @override
  String get ftJobSkipped => 'Skipped';
  @override
  String get ftJobReceived => 'Received';
  @override
  String get ftJobSent => 'Sent';
  @override
  String get ftJobCompleted => 'Done';
  @override
  String ftJobPausedPct(String pct) => 'Paused · $pct';
  @override
  String get ftJobPaused => 'Paused';
  @override
  String get ftJobPausedHint => 'Click resume on the right to continue';
  @override
  String get ftJobFailed => 'Failed';
  @override
  String get ftJobPending => 'Pending';
  @override
  String get ftSideLocal => 'Local';
  @override
  String get ftSideRemote => 'Remote';

  // Connection Manager (--cm)
  @override
  String cmKindPortForwardDetail(String detail) => 'Port Forwarding · $detail';
  @override
  String get cmKindFile => 'File Transfer';
  @override
  String get cmKindTerminal => 'Terminal';
  @override
  String get cmKindPortForward => 'Port Forwarding';
  @override
  String get cmKindCamera => 'Remote Session';
  @override
  String get cmKindRemote => 'Remote Desktop';
  @override
  String get cmWaiting => 'Waiting for incoming session…';
  @override
  String get cmStatusDisconnected => 'Disconnected';
  @override
  String cmStatusConnected(String duration) => 'Connected · $duration';
  @override
  String get cmStatusRequesting => 'Requesting control of this Mac…';
  @override
  String get cmPermissionsTitle => 'Session Permissions';
  @override
  String get cmPermInput => 'Input';
  @override
  String get cmPermClipboard => 'Clipboard';
  @override
  String get cmPermAudio => 'Audio';
  @override
  String get cmPermFiles => 'Files';
  @override
  String get cmPermPrivacy => 'Privacy';
  @override
  String get cmCloseWindow => 'Close Window';
  @override
  String get cmDisconnect => 'Disconnect';
  @override
  String get cmAccept => 'Accept';
  @override
  String get cmDecline => 'Decline';

  // Global Dialogs & Connection States (L1)
  @override
  String get dialogStepChannelReady => '1. Channel Ready';
  @override
  String get dialogStepWaitingFrame => '2. Waiting Frame';
  @override
  String get dialogConnectedTitle => 'Connected';
  @override
  String get dialogLoadingFallback => 'Working…';

  // Auth, Password & Confirmation Dialogs (L2)
  @override
  String get dialogPwdStrengthWeak => 'Weak';
  @override
  String get dialogPwdStrengthMedium => 'Medium';
  @override
  String get dialogPwdStrengthStrong => 'Strong';
  @override
  String get dialogEnterSubmitHint => 'Press Enter to submit · Esc to cancel';
  @override
  String get dialogChannelKeptHint => 'Channel kept · Press Enter to retry';
  @override
  String get dialogWaitAcceptTitle => 'Waiting for acceptance';
  @override
  String get dialogRelayHintTitle => 'Direct connection slow · Relay available';
  @override
  String get dialogAuditNoteTitle => 'Session End Audit Note';

  // File Dialogs, Context Menus & Terminal Notice (L3)
  @override
  String get ftDialogRemoveSubtitle => 'Irreversible action';
  @override
  String get ftDialogOverwriteTitle => 'Overwrite existing file?';
  @override
  String get ftDialogRenameOriginalPrefix => 'Original: ';
  @override
  String get ftDialogCreateAction => 'Create';
  @override
  String get ftDialogConfirmDeleteAction => 'Delete';
  @override
  String get ftMenuSortPrefix => 'Sort';
  @override
  String get ftMenuRefresh => 'Refresh Folder';
  @override
  String get ftMenuDeleteSelected => 'Delete Selected';
  @override
  String get termClipboardNoticeTitle =>
      'Terminal app wants to copy to clipboard';
  @override
  String get termClipboardSingleShotTitle =>
      'Terminal wants to copy text to clipboard';
  @override
  String get termClipboardAllow => 'Allow';
  @override
  String get termClipboardDecline => 'Decline';
  @override
  String get termClipboardCopyOnce => 'Copy Once';
  @override
  String get termClipboardDismiss => 'Dismiss';

  // Remote Light Chat Popover (L4)
  @override
  String get chatDefaultTitle => 'Remote Chat';
  @override
  String get chatHeaderSubtitle => 'Session Messages';
  @override
  String get chatCollapseTooltip => 'Collapse to pill';
  @override
  String get chatExpandTooltip => 'Expand chat';
  @override
  String get chatCloseTooltip => 'Close chat';
  @override
  String get chatInputHint => 'Message… Enter to send';
  @override
  String get chatSendTooltip => 'Send message';
  @override
  String get chatEmptyHint =>
      'Peer messages appear here. Press Esc to return remote focus.';
  @override
  String get chatDeliveredLabel => 'Sent';
  @override
  String chatUnreadBadge(int count) => '$count unread';
  @override
  String get chatCollapsedHint => 'Click to expand';

  // Clipboard File Paste Failure Toasts (C6)
  @override
  String get clipFileTooManyTemp =>
      'File clipboard cache is full. Finish pasting or try again shortly.';
  @override
  String get clipFilePasteBusy =>
      'Previous file paste is still in progress. Please wait.';
  @override
  String get clipFilePasteFailed =>
      'File clipboard paste failed. Try drag-and-drop or File Transfer.';

  // Remote Canvas Drag & Drop File Upload (C6)
  @override
  String canvasDropHeadline(String targetLabel) =>
      'Drop to upload to remote $targetLabel';
  @override
  String get canvasDropSubheadline =>
      'Supports files and folders without interrupting your session';
  @override
  String get canvasDropViewOnlyBlocked =>
      'Cannot upload files while View-Only mode is active';
  @override
  String get canvasDropPermissionBlocked =>
      'File transfer is disabled by the remote host';
  @override
  String get canvasDropNotReadyBlocked =>
      'Remote session is not ready yet. Please try again shortly.';
  @override
  String get canvasDropConnecting => 'Connecting transfer channel…';
  @override
  String canvasDropUploadingTitle(int completed, int total) =>
      'Uploading ($completed/$total)';
  @override
  String canvasDropCompletedTitle(int count, String targetLabel) => count == 1
      ? 'Uploaded 1 item to remote ~/$targetLabel'
      : 'Uploaded $count items to remote ~/$targetLabel';
  @override
  String get canvasDropFailedTitle => 'Drag-and-drop upload failed';
  @override
  String get canvasDropConnectTimeout =>
      'File transfer channel timed out. Please try again.';
  @override
  String get canvasDropPasswordRequired =>
      'File transfer requires the device password. Open the File Transfer window.';
  @override
  String get canvasDropNoValidFiles =>
      'No readable local files or folders were found';
  @override
  String canvasDropConflictTitle(String fileName) =>
      '“$fileName” already exists on remote';
  @override
  String get canvasDropConflictOverwrite => 'Overwrite';
  @override
  String get canvasDropConflictSkip => 'Skip';
  @override
  String get canvasDropConflictCancel => 'Cancel';
  @override
  String get canvasDropCancelTooltip => 'Cancel upload';
  @override
  String get canvasDropDismissTooltip => 'Dismiss';

  // Non-Blocking Reconnect Capsule (C6)
  @override
  String get reconnectConnecting => 'Reconnecting…';
  @override
  String get reconnectConnectingRelay => 'Reconnecting via relay…';
  @override
  String get reconnectRelayQueued =>
      'Will switch to relay after current attempt…';
  @override
  String get reconnectWakeRecovering => 'Resuming connection after wake…';
  @override
  String get reconnectNetworkRecovering =>
      'Network changed, restoring connection…';
  @override
  String reconnectCountdown(int seconds) =>
      'Connection interrupted · reconnecting in ${seconds}s…';
  @override
  String get reconnectRetryNow => 'Retry';
  @override
  String get reconnectSwitchRelay => 'Relay';
  @override
  String get reconnectCloseTooltip => 'Disconnect and close';

  // Remote Window Close Confirmation
  @override
  String get remoteCloseConfirmTitleSingle => 'Disconnect remote session?';
  @override
  String get remoteCloseConfirmMessageSingle =>
      'Closing this window will disconnect your active remote desktop session.';
  @override
  String remoteCloseConfirmTitleMultiple(int count) =>
      'Disconnect all $count remote sessions?';
  @override
  String get remoteCloseConfirmMessageMultiple =>
      'Closing this window will disconnect all active sessions in this window.';
  @override
  String get remoteCloseConfirmCheckbox => 'Confirm before closing window';
  @override
  String get remoteCloseConfirmAction => 'Disconnect';

  // Session Takeover & Remote Disconnect Dialogs
  @override
  String get takeoverConfirmTitle => 'Take Over';
  @override
  String takeoverConfirmBodyWithName(String controllerName) =>
      '"$controllerName" is currently controlling this computer. Taking over will disconnect it.';
  @override
  String takeoverConfirmBodyMultiple(int count) =>
      '$count devices are currently controlling this computer. Taking over will disconnect them.';
  @override
  String get takeoverConfirmBodyGeneric =>
      'Another device is currently controlling this computer. Taking over will disconnect it.';
  @override
  String get takeoverConfirmButton => 'Take Over';
  @override
  String get takenOverDialogTitle => 'Session Ended';
  @override
  String takenOverDialogBodyWithName(String byName) =>
      'Control was taken over by "$byName".';
  @override
  String get takenOverDialogBodyGeneric =>
      'Control was taken over by another device.';
  @override
  String get takenOverTakeBackButton => 'Take Back';
  @override
  String get disconnectedByOwnerDialogTitle => 'Session Disconnected';
  @override
  String get disconnectedByOwnerDialogBody =>
      'This remote session was disconnected remotely.';
  @override
  String get disconnectedByOwnerReconnectButton => 'Reconnect';

  // PG-3 macOS Native Tab Bar & Cascading Control Center
  @override
  String get ccMenuDisplays => 'Displays';
  @override
  String get ccMenuSwitchNextDisplay => 'Next Display';
  @override
  String get ccMenuQuality => 'Quality';
  @override
  String get ccMenuWindowPip => 'Window & Mini Window';
  @override
  String get ccMenuAudio => 'Audio';
  @override
  String get ccMenuPrivacyShield => 'Privacy Shield';
  @override
  String get ccMenuPrivacyShieldActive => 'Privacy Shield (On)';
  @override
  String get ccMenuKeyboardClipboard => 'Keyboard & Clipboard';
  @override
  String get ccMenuDevTools => 'Dev Tools';
  @override
  String get ccMenuUseBackupRelay => 'Use Backup Relay';
  @override
  String get ccMenuUseBackupRelayHint =>
      'Switch temporarily for this session if direct link stutters';
  @override
  String get ccMenuDisconnect => 'Disconnect';
  @override
  String get ccTabPrivacyBadge => 'Shield On';
  @override
  String get ccTabPrivacyOffTooltip => 'Enable Privacy Shield';
  @override
  String get ccViewDiagnostics => 'Connection Diagnostics';
  @override
  String get ccCopyDiagnostics => 'Copy Diagnostics';
  @override
  String get ccResolutionSelectLabel => 'Resolution';
}
