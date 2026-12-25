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
}
