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

  // --- TestFlight Update Banner ---
  String iosTestFlightUpdateTitle(String version);
  String get iosTestFlightUpdateSubtitle;
  String get iosTestFlightOpenBtn;
  String get iosTestFlightOpenFailedToast;

  // --- iOS Local Network Permission Guidance ---
  String get iosLocalNetworkTitle;
  String get iosLocalNetworkSubtitle;
  String get iosLocalNetworkOpenSettingsBtn;
  String get iosLocalNetworkDismissTooltip;

  // --- Port Forward Placeholder Dialog (IOS-7 Mount Point) ---
  String get iosPortForwardNoticeTitle;
  String iosPortForwardNoticeBody(String deviceTitle);
  String get iosPortForwardNoticeAction;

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
  String get iosSettingsGatewaySectionTitle;
  String get iosSettingsGatewayHostLabel;
  String get iosSettingsGatewayStatusLabel;
  String get iosSettingsGatewayEncryptedNote;
  String get iosSettingsLocalNetworkTitle;
  String get iosSettingsLocalNetworkDesc;
  String get iosSettingsLocalNetworkBtn;
  String get iosSettingsAboutTitle;
  String iosSettingsVersionLabel(String version);
  String get iosSettingsTestFlightUpToDate;
  String iosSettingsTestFlightAvailable(String version);
  String get iosSettingsOpenTestFlightBtn;

  // --- iOS Remote Top Bar & Virtual Displays (IOS-5) ---
  String get iosRemoteBackTooltip;
  String get iosRemotePipTooltip;
  String get iosRemoteControlCenterTooltip;
  String get iosRemoteCollapseTopBarTooltip;
  String get iosRemoteExpandTopBarLabel;
  String get iosRemotePipComingSoonToast;
  String get iosRemoteVirtualSheetTitle;
  String get iosRemoteVirtualSheetSubtitle;
  String get iosRemoteVirtualCreateSection;

  // --- iOS Star-Core Control Center 5 Groups (IOS-5) ---
  String get iosCcOrbTooltip;
  String get iosCcGroupViewTouch;
  String get iosCcGroupQualityBitrate;
  String get iosCcGroupInputClipboard;
  String get iosCcGroupSecurityShield;
  String get iosCcGroupDevDiag;
  String get iosCcTouchModeTitle;
  String get iosCcTouchModeTrackpad;
  String get iosCcTouchModeDirect;
  String get iosCcTouchModeTrackpadDesc;
  String get iosCcTouchModeDirectDesc;
  String get iosCcAutoHiDpiTitle;
  String get iosCcAutoHiDpiSubtitle;
  String get iosCcHiDpiAutoBestTag;
  String get iosCcHiDpiQuickPresetsLabel;
  String get iosCcPipButtonTitle;
  String get iosCcPipButtonSubtitle;
  String get iosCcOrientationTitle;
  String get iosCcOrientationAuto;
  String get iosCcOrientationLandscape;
  String get iosCcOrientationPortrait;
  String get iosCcTopBarVisibleTitle;
  String get iosCcTopBarVisibleSubtitle;
  String get iosCcNativeMetalIosTitle;
  String get iosCcNativeMetalIosSubtitleOn;
  String get iosCcNativeMetalIosSubtitleOff;
  String get iosCcPasteToRemoteBtn;
  String get iosCcPasteToRemoteSubtitle;
  String get iosCcPasteToRemoteSentTextToast;
  String get iosCcPasteToRemoteSentImageToast;
  String get iosCcPasteToRemoteEmptyToast;
  String get iosCcPasteToRemoteFailedToast;
  String get iosCcOpenKeyboardBtn;
  String get iosCcExternalPeripheralsHintTitle;
  String get iosCcExternalPeripheralsHintBody;
  String get iosCcLockScreenNowBtn;
  String get iosCcLockScreenNowToast;
  String get iosCcDiagnosticsTile;
  String get iosCcDiagnosticsSubtitle;

  // --- iOS Touch, External Peripherals, Prompt Direct Bar & Combos (IOS-6) ---
  String get iosExternalInputBadge;
  String get iosExternalKeyboardOnlyBadge;
  String get iosExternalInputStatusBoth;
  String get iosExternalInputStatusKeyboard;
  String get iosExternalInputStatusMouse;
  String get iosExternalInputStatusNone;
  String get iosCcPromptBarVisibleTitle;
  String get iosCcPromptBarVisibleSubtitle;
  String get iosCcCustomizeCombosBtn;

  String get iosPromptInputPlaceholder;
  String get iosPromptSendBtn;
  String get iosPromptSendEnterBtn;
  String get iosPromptClipboardModeTooltip;
  String get iosPromptClipboardModeTag;
  String get iosPromptDirectModeTag;
  String get iosPromptCollapseTooltip;
  String get iosPromptExpandLabel;
  String get iosPromptAddCustomComboChip;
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
}

mixin VibeIosStringsZhCn implements VibeIosStrings {
  @override
  String get iosAccountAvatarTooltip => '账号与登录';
  @override
  String get iosGatewayConnected => '网关在线';
  @override
  String get iosGatewayConnecting => '连接中';
  @override
  String get iosGatewayOffline => '未连接';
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
  String get iosQuickConnectTitle => '快速直连设备';
  @override
  String get iosQuickConnectPlaceholder => '输入 9 位设备 ID，如 123 456 789';
  @override
  String get iosQuickConnectButton => '直连';
  @override
  String get iosQuickConnectInvalidId => '请输入有效的设备 ID';

  @override
  String iosTestFlightUpdateTitle(String version) => 'TestFlight 发现新版本 $version';
  @override
  String get iosTestFlightUpdateSubtitle => '前往 TestFlight 一键升级体验最新能力';
  @override
  String get iosTestFlightOpenBtn => '前往更新';
  @override
  String get iosTestFlightOpenFailedToast => '未检测到 TestFlight，请先在 App Store 安装';

  @override
  String get iosLocalNetworkTitle => '本地网络权限提示';
  @override
  String get iosLocalNetworkSubtitle =>
      '开启 iOS「本地网络」权限后，同局域网 Mac 可自动走超低延迟 P2P 直连';
  @override
  String get iosLocalNetworkOpenSettingsBtn => '去设置';
  @override
  String get iosLocalNetworkDismissTooltip => '收起提示';

  @override
  String get iosPortForwardNoticeTitle => '移动端一键端口转发';
  @override
  String iosPortForwardNoticeBody(String deviceTitle) =>
      '已为「$deviceTitle」预留移动端端口转发与应用内 Safari 预览入口（将于下阶段移动开发三件套上线）。';
  @override
  String get iosPortForwardNoticeAction => '知道了';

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
  String get iosSettingsSubtitle => '仅保留 Apple 端高频控制项 · 极简零冗余';
  @override
  String get iosSettingsAccountSignedOutTitle => '未登录 VibeRemote 账号';
  @override
  String get iosSettingsAccountSignedOutSubtitle => '登录后可跨设备同步 Mac 列表并免密连接';
  @override
  String get iosSettingsAccountManageBtn => '管理账号';
  @override
  String get iosSettingsAccountSignInBtn => '登录 / 通行码';
  @override
  String get iosSettingsGatewaySectionTitle => '私有网关与传输';
  @override
  String get iosSettingsGatewayHostLabel => '当前网关';
  @override
  String get iosSettingsGatewayStatusLabel => '连接状态';
  @override
  String get iosSettingsGatewayEncryptedNote => '全程 TLS 加密 · 私有网关与 P2P 通道自动调度';
  @override
  String get iosSettingsLocalNetworkTitle => '本地网络权限';
  @override
  String get iosSettingsLocalNetworkDesc => '用于局域网设备发现与低延迟 P2P 直连，可在系统设置中随时开启';
  @override
  String get iosSettingsLocalNetworkBtn => '前往系统设置';
  @override
  String get iosSettingsAboutTitle => '关于与 TestFlight 版本';
  @override
  String iosSettingsVersionLabel(String version) => '当前版本 $version';
  @override
  String get iosSettingsTestFlightUpToDate => '当前已是最新测试版';
  @override
  String iosSettingsTestFlightAvailable(String version) => '发现新版本 $version';
  @override
  String get iosSettingsOpenTestFlightBtn => '打开 TestFlight';

  @override
  String get iosRemoteBackTooltip => '断开并返回设备列表';
  @override
  String get iosRemotePipTooltip => '系统画中画 (PiP)';
  @override
  String get iosRemoteControlCenterTooltip => '星核控制中心';
  @override
  String get iosRemoteCollapseTopBarTooltip => '收起顶栏';
  @override
  String get iosRemoteExpandTopBarLabel => '展开顶栏';
  @override
  String get iosRemotePipComingSoonToast => '系统画中画 (PiP) 将于下一阶段独立上线';
  @override
  String get iosRemoteVirtualSheetTitle => 'Mac 虚拟扩展屏';
  @override
  String get iosRemoteVirtualSheetSubtitle =>
      '远程触发被控 Mac 创建 HiDPI 虚拟屏，断开后自动回收';
  @override
  String get iosRemoteVirtualCreateSection => '新建 HiDPI 虚拟屏';

  @override
  String get iosCcOrbTooltip => '展开星核控制中心';
  @override
  String get iosCcGroupViewTouch => '视图与触控';
  @override
  String get iosCcGroupQualityBitrate => '画面与码率';
  @override
  String get iosCcGroupInputClipboard => '输入与剪贴板';
  @override
  String get iosCcGroupSecurityShield => '工位安全护盾';
  @override
  String get iosCcGroupDevDiag => '开发工具与链路诊断';
  @override
  String get iosCcTouchModeTitle => '触控交互模式';
  @override
  String get iosCcTouchModeTrackpad => '相对光标触控板';
  @override
  String get iosCcTouchModeDirect => '屏幕直接触控';
  @override
  String get iosCcTouchModeTrackpadDesc => '单指滑移光标、双指右键与滚轮，不遮挡代码';
  @override
  String get iosCcTouchModeDirectDesc => '指哪点哪直触远程界面，适合 iPad 大屏操作';
  @override
  String get iosCcAutoHiDpiTitle => '手机 / iPad HiDPI 自适应';
  @override
  String get iosCcAutoHiDpiSubtitle => '连接时自动协商清晰可读的逻辑分辨率，断开自动还原';
  @override
  String get iosCcHiDpiAutoBestTag => '自动最优';
  @override
  String get iosCcHiDpiQuickPresetsLabel => '快捷分辨率';
  @override
  String get iosCcPipButtonTitle => '画中画小窗 (PiP)';
  @override
  String get iosCcPipButtonSubtitle => '后台悬浮盯远程 AI 构建进度';
  @override
  String get iosCcOrientationTitle => '屏幕方向锁定';
  @override
  String get iosCcOrientationAuto => '自动';
  @override
  String get iosCcOrientationLandscape => '横屏';
  @override
  String get iosCcOrientationPortrait => '竖屏';
  @override
  String get iosCcTopBarVisibleTitle => '显示顶部多屏栏';
  @override
  String get iosCcTopBarVisibleSubtitle => '隐藏后可从顶部轻拉胶囊随时唤回';
  @override
  String get iosCcNativeMetalIosTitle => '原生 Metal Display P3 直渲';
  @override
  String get iosCcNativeMetalIosSubtitleOn => '零拷贝 VideoToolbox + Metal 广色域已开启';
  @override
  String get iosCcNativeMetalIosSubtitleOff => '已回退软件 RGBA 渲染（故障逃生模式）';
  @override
  String get iosCcPasteToRemoteBtn => '立即粘贴到远程';
  @override
  String get iosCcPasteToRemoteSubtitle => '读取本机剪贴板文本或截图直发远程 Mac';
  @override
  String get iosCcPasteToRemoteSentTextToast => '已将剪贴板文本发送到远程 Mac';
  @override
  String get iosCcPasteToRemoteSentImageToast => '已将剪贴板图片发送到远程 Mac';
  @override
  String get iosCcPasteToRemoteEmptyToast => '本机剪贴板为空';
  @override
  String get iosCcPasteToRemoteFailedToast => '发送剪贴板失败，请稍后重试';
  @override
  String get iosCcOpenKeyboardBtn => '唤起软键盘';
  @override
  String get iosCcExternalPeripheralsHintTitle => '外接键鼠与开发组合键';
  @override
  String get iosCcExternalPeripheralsHintBody =>
      '外接蓝牙键鼠 / 妙控键盘直通与自定义开发组合键条已预留挂载点';
  @override
  String get iosCcLockScreenNowBtn => '立即锁屏';
  @override
  String get iosCcLockScreenNowToast => '已向远程 Mac 发送锁屏指令';
  @override
  String get iosCcDiagnosticsTile => '链路与打洞诊断';
  @override
  String get iosCcDiagnosticsSubtitle => 'NAT 拓扑 · L0–L5 轨迹 · Metal 管线与脱敏报告';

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
  String get iosCcPromptBarVisibleTitle => '底部 Prompt 与组合键胶囊栏';
  @override
  String get iosCcPromptBarVisibleSubtitle => '支持语音/中文直发与自定义开发组合键（三指轻扫可切换）';
  @override
  String get iosCcCustomizeCombosBtn => '自定义组合键';

  @override
  String get iosPromptInputPlaceholder => '🎙 语音 / 输入中文 Prompt 直发…';
  @override
  String get iosPromptSendBtn => '发送';
  @override
  String get iosPromptSendEnterBtn => '发送↵';
  @override
  String get iosPromptClipboardModeTooltip => '切换长文本剪贴板粘贴发送（⌘V）';
  @override
  String get iosPromptClipboardModeTag => '剪贴板';
  @override
  String get iosPromptDirectModeTag => '直发';
  @override
  String get iosPromptCollapseTooltip => '收起 Prompt 与组合键栏';
  @override
  String get iosPromptExpandLabel => 'Prompt · ⌘';
  @override
  String get iosPromptAddCustomComboChip => '+ 自定义';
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
}

mixin VibeIosStringsEn implements VibeIosStrings {
  @override
  String get iosAccountAvatarTooltip => 'Account & Sign In';
  @override
  String get iosGatewayConnected => 'Gateway Online';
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
  String get iosQuickConnectTitle => 'Quick Direct Connect';
  @override
  String get iosQuickConnectPlaceholder => 'Enter 9-digit device ID, e.g. 123 456 789';
  @override
  String get iosQuickConnectButton => 'Connect';
  @override
  String get iosQuickConnectInvalidId => 'Please enter a valid device ID';

  @override
  String iosTestFlightUpdateTitle(String version) =>
      'New TestFlight build $version available';
  @override
  String get iosTestFlightUpdateSubtitle =>
      'Open TestFlight to update to the latest release';
  @override
  String get iosTestFlightOpenBtn => 'Update';
  @override
  String get iosTestFlightOpenFailedToast =>
      'TestFlight not found. Install it from the App Store first.';

  @override
  String get iosLocalNetworkTitle => 'Local Network Permission';
  @override
  String get iosLocalNetworkSubtitle =>
      'Enable Local Network access in iOS Settings for ultra-low-latency LAN P2P direct connections';
  @override
  String get iosLocalNetworkOpenSettingsBtn => 'Settings';
  @override
  String get iosLocalNetworkDismissTooltip => 'Dismiss tip';

  @override
  String get iosPortForwardNoticeTitle => 'Mobile Port Forwarding';
  @override
  String iosPortForwardNoticeBody(String deviceTitle) =>
      'Port forwarding and in-app Safari preview for "$deviceTitle" is reserved for the upcoming mobile dev toolkit rollout.';
  @override
  String get iosPortForwardNoticeAction => 'Got It';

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
  String get iosSettingsSubtitle => 'Focused Apple controls · Zero clutter';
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
  String get iosSettingsGatewaySectionTitle => 'Private Gateway & Transport';
  @override
  String get iosSettingsGatewayHostLabel => 'Gateway';
  @override
  String get iosSettingsGatewayStatusLabel => 'Status';
  @override
  String get iosSettingsGatewayEncryptedNote =>
      'End-to-end TLS encrypted · Private relay & P2P routing';
  @override
  String get iosSettingsLocalNetworkTitle => 'Local Network Permission';
  @override
  String get iosSettingsLocalNetworkDesc =>
      'Enables LAN peer discovery and low-latency P2P direct links in iOS Settings';
  @override
  String get iosSettingsLocalNetworkBtn => 'Open Settings';
  @override
  String get iosSettingsAboutTitle => 'About & TestFlight';
  @override
  String iosSettingsVersionLabel(String version) => 'Current version $version';
  @override
  String get iosSettingsTestFlightUpToDate => 'Up to date with latest build';
  @override
  String iosSettingsTestFlightAvailable(String version) =>
      'Update $version available';
  @override
  String get iosSettingsOpenTestFlightBtn => 'Open TestFlight';

  @override
  String get iosRemoteBackTooltip => 'Disconnect and return';
  @override
  String get iosRemotePipTooltip => 'Picture in Picture (PiP)';
  @override
  String get iosRemoteControlCenterTooltip => 'Star-Core Control Center';
  @override
  String get iosRemoteCollapseTopBarTooltip => 'Collapse top bar';
  @override
  String get iosRemoteExpandTopBarLabel => 'Show Bar';
  @override
  String get iosRemotePipComingSoonToast =>
      'System Picture-in-Picture (PiP) arrives in the next milestone';
  @override
  String get iosRemoteVirtualSheetTitle => 'Mac Virtual Displays';
  @override
  String get iosRemoteVirtualSheetSubtitle =>
      'Create HiDPI virtual screens on your remote Mac (auto-cleaned on disconnect)';
  @override
  String get iosRemoteVirtualCreateSection => 'Create HiDPI Virtual Display';

  @override
  String get iosCcOrbTooltip => 'Open Star-Core Control Center';
  @override
  String get iosCcGroupViewTouch => 'View & Touch';
  @override
  String get iosCcGroupQualityBitrate => 'Quality & Bitrate';
  @override
  String get iosCcGroupInputClipboard => 'Input & Clipboard';
  @override
  String get iosCcGroupSecurityShield => 'Desk Security Shield';
  @override
  String get iosCcGroupDevDiag => 'Dev Tools & Diagnostics';
  @override
  String get iosCcTouchModeTitle => 'Touch Mode';
  @override
  String get iosCcTouchModeTrackpad => 'Trackpad';
  @override
  String get iosCcTouchModeDirect => 'Direct Touch';
  @override
  String get iosCcTouchModeTrackpadDesc =>
      'Relative cursor with 2-finger right click & scroll';
  @override
  String get iosCcTouchModeDirectDesc =>
      'Tap directly on remote UI, ideal for iPad';
  @override
  String get iosCcAutoHiDpiTitle => 'Mobile HiDPI Auto-Fit';
  @override
  String get iosCcAutoHiDpiSubtitle =>
      'Negotiates crisp logical resolution on connect and restores on disconnect';
  @override
  String get iosCcHiDpiAutoBestTag => 'Auto Best';
  @override
  String get iosCcHiDpiQuickPresetsLabel => 'Quick Resolutions';
  @override
  String get iosCcPipButtonTitle => 'Picture in Picture (PiP)';
  @override
  String get iosCcPipButtonSubtitle => 'Keep watching remote AI builds in background';
  @override
  String get iosCcOrientationTitle => 'Orientation Lock';
  @override
  String get iosCcOrientationAuto => 'Auto';
  @override
  String get iosCcOrientationLandscape => 'Landscape';
  @override
  String get iosCcOrientationPortrait => 'Portrait';
  @override
  String get iosCcTopBarVisibleTitle => 'Show Top Multi-Display Bar';
  @override
  String get iosCcTopBarVisibleSubtitle =>
      'Pull back anytime from the compact top pill when hidden';
  @override
  String get iosCcNativeMetalIosTitle => 'Native Metal Display P3';
  @override
  String get iosCcNativeMetalIosSubtitleOn =>
      'Zero-copy VideoToolbox + Metal wide color active';
  @override
  String get iosCcNativeMetalIosSubtitleOff =>
      'Software RGBA fallback active (escape mode)';
  @override
  String get iosCcPasteToRemoteBtn => 'Paste to Remote Now';
  @override
  String get iosCcPasteToRemoteSubtitle =>
      'Send local clipboard text or screenshot straight to remote Mac';
  @override
  String get iosCcPasteToRemoteSentTextToast =>
      'Sent clipboard text to remote Mac';
  @override
  String get iosCcPasteToRemoteSentImageToast =>
      'Sent clipboard image to remote Mac';
  @override
  String get iosCcPasteToRemoteEmptyToast => 'Local clipboard is empty';
  @override
  String get iosCcPasteToRemoteFailedToast =>
      'Failed to send clipboard, please retry';
  @override
  String get iosCcOpenKeyboardBtn => 'Show Keyboard';
  @override
  String get iosCcExternalPeripheralsHintTitle =>
      'External Peripherals & Combos';
  @override
  String get iosCcExternalPeripheralsHintBody =>
      'Bluetooth/Magic Keyboard passthrough and custom dev combos slot ready';
  @override
  String get iosCcLockScreenNowBtn => 'Lock Screen Now';
  @override
  String get iosCcLockScreenNowToast => 'Sent lock screen command to remote Mac';
  @override
  String get iosCcDiagnosticsTile => 'Link & Punch Diagnostics';
  @override
  String get iosCcDiagnosticsSubtitle =>
      'NAT topology · L0–L5 trace · Metal pipeline & report';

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
  String get iosCcPromptBarVisibleTitle => 'Prompt & Dev Combos Bar';
  @override
  String get iosCcPromptBarVisibleSubtitle =>
      'Voice/text prompt box & dev shortcuts (3-finger swipe toggles)';
  @override
  String get iosCcCustomizeCombosBtn => 'Edit Combos';

  @override
  String get iosPromptInputPlaceholder => '🎙 Dictate or type prompt…';
  @override
  String get iosPromptSendBtn => 'Send';
  @override
  String get iosPromptSendEnterBtn => 'Send↵';
  @override
  String get iosPromptClipboardModeTooltip =>
      'Toggle clipboard paste mode (⌘V) for long text';
  @override
  String get iosPromptClipboardModeTag => 'Paste';
  @override
  String get iosPromptDirectModeTag => 'Type';
  @override
  String get iosPromptCollapseTooltip => 'Collapse Prompt & Combos bar';
  @override
  String get iosPromptExpandLabel => 'Prompt · ⌘';
  @override
  String get iosPromptAddCustomComboChip => '+ Custom';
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
}
