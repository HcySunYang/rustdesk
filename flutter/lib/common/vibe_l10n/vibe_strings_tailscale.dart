/// Tailscale tunnel reuse & zero-server direct connect (Phase 1N) bilingual
/// string table.
///
/// Both [VibeTailscaleStringsZhCn] and [VibeTailscaleStringsEn] must implement
/// every member so missing translations fail at compile time.
abstract interface class VibeTailscaleStrings {
  // --- HUD & Hot-Swap Toast ---
  String get hudTailscalePeerRelay;
  String get hudTailscaleUpgradedToast;

  // --- Diagnostics Drawer Tailscale Section ---
  String get p2pDiagTailscaleSection;
  String get p2pDiagTailscaleStatusLabel;
  String get p2pDiagTailscaleStatusDetected;
  String get p2pDiagTailscaleStatusInactive;
  String get p2pDiagTailscalePathLabel;
  String get p2pDiagTailscalePathDirect;
  String get p2pDiagTailscalePathPeerRelay;
  String get p2pDiagTailscalePathDerp;
  String p2pDiagTailscalePathDerpRegion(String region);
  String get p2pDiagTailscalePathOffline;
  String get p2pDiagTailscalePathUnknown;
  String get p2pDiagTailscaleServerCostLabel;
  String get p2pDiagTailscaleZeroServerBadge;
  String get p2pDiagTailscaleServerAssisted;
  String get p2pDiagTailscalePolicyLabel;
  String get p2pDiagTailscaleEditPolicyButton;
  String get p2pReportFieldTailscale;

  // --- Starport Workbench Device Cards & Discovery ---
  String get tailscaleDeviceBadgeDirect;
  String get tailscaleDeviceBadgeOfflineDirect;
  String get tailscaleScanButton;
  String get tailscaleScanningButton;
  String get tailscaleDiscoveredSectionTitle;
  String tailscaleDiscoveredSubtitle(int count);
  String get tailscaleDiscoveredConnectAction;
  String get tailscaleDiscoveredNotAccepting;
  String get tailscalePathShortDirect;
  String get tailscalePathShortPeerRelay;
  String get tailscalePathShortDerp;

  // --- Local Settings Card ---
  String get tailscaleCardTitle;
  String get tailscaleCardSubtitle;
  String get tailscaleStatusNotRunning;
  String get tailscaleStatusNotRunningHint;
  String tailscaleStatusRunningBadge(int directCount);
  String get tailscalePolicyLabel;
  String get tailscalePolicyAuto;
  String get tailscalePolicyDirectOnly;
  String get tailscalePolicyStrict;
  String get tailscalePolicyOff;
  String get tailscalePolicyDescAuto;
  String get tailscalePolicyDescDirectOnly;
  String get tailscalePolicyDescStrict;
  String get tailscalePolicyDescOff;
  String get tailscalePolicyStrictWarning;
  String get tailscaleAdvancedToggle;
  String get tailscaleListenPortLabel;
  String get tailscaleListenPortSave;
  String get tailscaleListenPortInvalid;
  String get tailscaleAllowPeerRelayTitle;
  String get tailscalePreferIpv6Title;
  String get tailscaleDiscoveryTitle;
  String tailscaleTrustedPeersTitle(int count);
  String get tailscaleTrustedPeersEmpty;
  String get tailscaleTrustedSourceVerified;
  String get tailscaleTrustedSourceTofu;
  String get tailscaleForgetPeerButton;
  String get tailscaleClearAllPeersButton;

  // --- Security Dialogs (TOFU & Public Key Changed) ---
  String get tailscaleTofuTitle;
  String get tailscaleTofuDeviceLabel;
  String get tailscaleTofuAddressLabel;
  String get tailscaleTofuFingerprintLabel;
  String get tailscaleTofuPathLabel;
  String get tailscaleTofuRiskNotice;
  String get tailscaleTofuCancelButton;
  String get tailscaleTofuTrustButton;
  String get tailscalePkChangedTitle;
  String get tailscalePkChangedWarning;
  String get tailscalePkChangedPeerLabel;
  String get tailscalePkChangedExpectedLabel;
  String get tailscalePkChangedObservedLabel;
  String get tailscalePkChangedCancelButton;
  String get tailscalePkChangedManageButton;
}

mixin VibeTailscaleStringsZhCn implements VibeTailscaleStrings {
  @override
  String get hudTailscalePeerRelay => 'Tailscale · 节点中继';
  @override
  String get hudTailscaleUpgradedToast => '已无感切换至 Tailscale 直连 · 已脱离中继';

  @override
  String get p2pDiagTailscaleSection => 'Tailscale 隧道与零服务端';
  @override
  String get p2pDiagTailscaleStatusLabel => 'Tailscale 状态';
  @override
  String get p2pDiagTailscaleStatusDetected => '已检测到 Tailscale';
  @override
  String get p2pDiagTailscaleStatusInactive => '未检测到活跃节点';
  @override
  String get p2pDiagTailscalePathLabel => '对端隧道形态';
  @override
  String get p2pDiagTailscalePathDirect => 'Direct UDP（已复用现有打洞）';
  @override
  String get p2pDiagTailscalePathPeerRelay => 'Peer Relay（同 Tailnet 节点中继）';
  @override
  String get p2pDiagTailscalePathDerp => 'DERP 中继';
  @override
  String p2pDiagTailscalePathDerpRegion(String region) => 'DERP ($region)';
  @override
  String get p2pDiagTailscalePathOffline => '离线';
  @override
  String get p2pDiagTailscalePathUnknown => '未知';
  @override
  String get p2pDiagTailscaleServerCostLabel => '云端中继消耗';
  @override
  String get p2pDiagTailscaleZeroServerBadge => '已直连 · 无需云端中继';
  @override
  String get p2pDiagTailscaleServerAssisted => '已协同云端服务';
  @override
  String get p2pDiagTailscalePolicyLabel => '当前策略';
  @override
  String get p2pDiagTailscaleEditPolicyButton => '修改策略';
  @override
  String get p2pReportFieldTailscale => 'Tailscale 复用';

  @override
  String get tailscaleDeviceBadgeDirect => 'Tailnet 直连';
  @override
  String get tailscaleDeviceBadgeOfflineDirect => 'Tailnet 离线直连';
  @override
  String get tailscaleScanButton => '扫描 Tailnet 设备';
  @override
  String get tailscaleScanningButton => '扫描中...';
  @override
  String get tailscaleDiscoveredSectionTitle => '同 Tailnet 发现的 Mac';
  @override
  String tailscaleDiscoveredSubtitle(int count) =>
      '发现 $count 台运行 VibeRemote 的同 Tailnet 设备 · 首次直连将验证设备指纹';
  @override
  String get tailscaleDiscoveredConnectAction => '直连';
  @override
  String get tailscaleDiscoveredNotAccepting => '未开启被控';
  @override
  String get tailscalePathShortDirect => '直连';
  @override
  String get tailscalePathShortPeerRelay => '节点中继';
  @override
  String get tailscalePathShortDerp => '中继';

  @override
  String get tailscaleCardTitle => 'Tailscale 既有隧道复用';
  @override
  String get tailscaleCardSubtitle =>
      '两端已登录 Tailscale 时，自动优先复用现有直连隧道';
  @override
  String get tailscaleStatusNotRunning => '未检测到运行中的 Tailscale';
  @override
  String get tailscaleStatusNotRunningHint =>
      '在双端 Mac 登录 Tailscale 后将自动启用，无需手动配置。';
  @override
  String tailscaleStatusRunningBadge(int directCount) =>
      directCount > 0 ? '已运行 · 直连 $directCount 台' : '已运行';
  @override
  String get tailscalePolicyLabel => '复用策略';
  @override
  String get tailscalePolicyAuto => '智能复用(推荐)';
  @override
  String get tailscalePolicyDirectOnly => '仅直连复用';
  @override
  String get tailscalePolicyStrict => '严格走 Tailscale';
  @override
  String get tailscalePolicyOff => '关闭';
  @override
  String get tailscalePolicyDescAuto =>
      '同局域网优先雷雳 / 局域网；跨网优先复用 Tailscale 直连，高延迟时自动切回默认连接策略。';
  @override
  String get tailscalePolicyDescDirectOnly =>
      '仅在 Tailscale 已建立直连时复用；处于中继时交由默认连接策略处理。';
  @override
  String get tailscalePolicyDescStrict =>
      '只要两端在同 Tailnet 在线，将全程通过 Tailscale 连接，不使用云端中继。';
  @override
  String get tailscalePolicyDescOff =>
      '停用 Tailscale 隧道复用，仅按默认连接策略建立会话。';
  @override
  String get tailscalePolicyStrictWarning =>
      '开启后将不使用云端中继；若目标 Mac 的 Tailscale 离线，连接会直接失败且不会自动回退。';
  @override
  String get tailscaleAdvancedToggle => '高级选项';
  @override
  String get tailscaleListenPortLabel => 'Tailscale 监听端口（仅通过 Tailscale 网络监听）';
  @override
  String get tailscaleListenPortSave => '保存';
  @override
  String get tailscaleListenPortInvalid => '端口须为 1024–65535 之间的整数';
  @override
  String get tailscaleAllowPeerRelayTitle => '允许复用低延迟节点中继';
  @override
  String get tailscalePreferIpv6Title => '允许使用 Tailscale IPv6 作为备选直连地址';
  @override
  String get tailscaleDiscoveryTitle => '启用同 Tailnet 设备发现';
  @override
  String tailscaleTrustedPeersTitle(int count) =>
      '已信任的 Tailscale 设备（$count 台）';
  @override
  String get tailscaleTrustedPeersEmpty =>
      '暂无已信任的 Tailscale 设备（连接确认后自动记录）';
  @override
  String get tailscaleTrustedSourceVerified => '已验证';
  @override
  String get tailscaleTrustedSourceTofu => '首次连接信任';
  @override
  String get tailscaleForgetPeerButton => '忘记';
  @override
  String get tailscaleClearAllPeersButton => '清空全部';

  @override
  String get tailscaleTofuTitle => '首次通过 Tailscale 直连此设备';
  @override
  String get tailscaleTofuDeviceLabel => '目标设备';
  @override
  String get tailscaleTofuAddressLabel => 'Tailscale 地址';
  @override
  String get tailscaleTofuFingerprintLabel => '设备安全指纹';
  @override
  String get tailscaleTofuPathLabel => '当前链路形态';
  @override
  String get tailscaleTofuRiskNotice =>
      '此连接将直接通过 Tailscale 建立安全加密连接，不经过云端服务器。请确认该设备属于你本人或受信任的 Tailnet 成员。';
  @override
  String get tailscaleTofuCancelButton => '取消';
  @override
  String get tailscaleTofuTrustButton => '信任此指纹并连接';
  @override
  String get tailscalePkChangedTitle => '设备安全指纹已变更';
  @override
  String get tailscalePkChangedWarning =>
      '检测到目标设备的安全指纹与本地已记录的安全指纹不一致。这可能是由于对端重装系统重置了密钥，或存在中间人劫持风险。出于安全考虑，连接已被自动阻断。';
  @override
  String get tailscalePkChangedPeerLabel => '受影响设备';
  @override
  String get tailscalePkChangedExpectedLabel => '本地已记录的安全指纹';
  @override
  String get tailscalePkChangedObservedLabel => '本次收到新指纹';
  @override
  String get tailscalePkChangedCancelButton => '取消连接';
  @override
  String get tailscalePkChangedManageButton => '前往设置管理信任设备';
}

mixin VibeTailscaleStringsEn implements VibeTailscaleStrings {
  @override
  String get hudTailscalePeerRelay => 'Tailscale · PeerRelay';
  @override
  String get hudTailscaleUpgradedToast =>
      'Switched seamlessly to Tailscale Direct · Relay bypassed';

  @override
  String get p2pDiagTailscaleSection => 'Tailscale Tunnel & Zero-Server';
  @override
  String get p2pDiagTailscaleStatusLabel => 'Tailscale Status';
  @override
  String get p2pDiagTailscaleStatusDetected => 'Tailscale detected';
  @override
  String get p2pDiagTailscaleStatusInactive => 'No active node detected';
  @override
  String get p2pDiagTailscalePathLabel => 'Peer Tunnel Path';
  @override
  String get p2pDiagTailscalePathDirect => 'Direct UDP (Reused hole)';
  @override
  String get p2pDiagTailscalePathPeerRelay => 'Peer Relay (Tailnet relay)';
  @override
  String get p2pDiagTailscalePathDerp => 'DERP Relay';
  @override
  String p2pDiagTailscalePathDerpRegion(String region) => 'DERP ($region)';
  @override
  String get p2pDiagTailscalePathOffline => 'Offline';
  @override
  String get p2pDiagTailscalePathUnknown => 'Unknown';
  @override
  String get p2pDiagTailscaleServerCostLabel => 'Cloud Relay Usage';
  @override
  String get p2pDiagTailscaleZeroServerBadge =>
      'Direct · Cloud Relay Unused';
  @override
  String get p2pDiagTailscaleServerAssisted => 'Assisted by cloud service';
  @override
  String get p2pDiagTailscalePolicyLabel => 'Active Policy';
  @override
  String get p2pDiagTailscaleEditPolicyButton => 'Edit Policy';
  @override
  String get p2pReportFieldTailscale => 'Tailscale Reuse';

  @override
  String get tailscaleDeviceBadgeDirect => 'Tailnet Direct';
  @override
  String get tailscaleDeviceBadgeOfflineDirect => 'Tailnet Offline Direct';
  @override
  String get tailscaleScanButton => 'Scan Tailnet';
  @override
  String get tailscaleScanningButton => 'Scanning...';
  @override
  String get tailscaleDiscoveredSectionTitle => 'Macs Discovered on Tailnet';
  @override
  String tailscaleDiscoveredSubtitle(int count) =>
      'Found $count Tailnet Mac(s) running VibeRemote · First connect verifies fingerprint';
  @override
  String get tailscaleDiscoveredConnectAction => 'Direct Connect';
  @override
  String get tailscaleDiscoveredNotAccepting => 'Incoming disabled';
  @override
  String get tailscalePathShortDirect => 'Direct';
  @override
  String get tailscalePathShortPeerRelay => 'Peer Relay';
  @override
  String get tailscalePathShortDerp => 'Relayed';

  @override
  String get tailscaleCardTitle => 'Tailscale Tunnel Reuse';
  @override
  String get tailscaleCardSubtitle =>
      'Automatically reuse existing Tailscale direct tunnels when available';
  @override
  String get tailscaleStatusNotRunning => 'No running Tailscale detected';
  @override
  String get tailscaleStatusNotRunningHint =>
      'Sign in to Tailscale on both Macs to enable direct tunnel reuse automatically.';
  @override
  String tailscaleStatusRunningBadge(int directCount) =>
      directCount > 0 ? 'Running · $directCount Direct' : 'Running';
  @override
  String get tailscalePolicyLabel => 'Reuse Policy';
  @override
  String get tailscalePolicyAuto => 'Smart Reuse';
  @override
  String get tailscalePolicyDirectOnly => 'Direct Only';
  @override
  String get tailscalePolicyStrict => 'Strict Tailscale';
  @override
  String get tailscalePolicyOff => 'Disabled';
  @override
  String get tailscalePolicyDescAuto =>
      'Prefers Thunderbolt / LAN locally; reuses Tailscale Direct across networks and falls back automatically when latency is high.';
  @override
  String get tailscalePolicyDescDirectOnly =>
      'Reuses Tailscale only when a direct tunnel is active; uses standard connection routing otherwise.';
  @override
  String get tailscalePolicyDescStrict =>
      'Routes connections exclusively over Tailscale whenever both Macs are online on Tailnet, without using cloud relay.';
  @override
  String get tailscalePolicyDescOff =>
      'Disables Tailscale tunnel reuse and uses standard connection routing.';
  @override
  String get tailscalePolicyStrictWarning =>
      'Cloud relay is disabled in this mode; if the target Mac is offline on Tailscale, connection fails without falling back.';
  @override
  String get tailscaleAdvancedToggle => 'Advanced Options';
  @override
  String get tailscaleListenPortLabel =>
      'Tailscale Listen Port (Tailscale network only)';
  @override
  String get tailscaleListenPortSave => 'Save';
  @override
  String get tailscaleListenPortInvalid =>
      'Port must be an integer between 1024 and 65535';
  @override
  String get tailscaleAllowPeerRelayTitle =>
      'Allow low-latency peer relay reuse';
  @override
  String get tailscalePreferIpv6Title =>
      'Allow Tailscale IPv6 as fallback direct address';
  @override
  String get tailscaleDiscoveryTitle => 'Enable same-Tailnet device discovery';
  @override
  String tailscaleTrustedPeersTitle(int count) =>
      'Trusted Tailscale Devices ($count)';
  @override
  String get tailscaleTrustedPeersEmpty =>
      'No trusted Tailscale devices yet (saved automatically after confirmation)';
  @override
  String get tailscaleTrustedSourceVerified => 'Verified';
  @override
  String get tailscaleTrustedSourceTofu => 'Trusted on First Connect';
  @override
  String get tailscaleForgetPeerButton => 'Forget';
  @override
  String get tailscaleClearAllPeersButton => 'Clear All';

  @override
  String get tailscaleTofuTitle => 'First Direct Tailscale Connection';
  @override
  String get tailscaleTofuDeviceLabel => 'Target Device';
  @override
  String get tailscaleTofuAddressLabel => 'Tailscale Address';
  @override
  String get tailscaleTofuFingerprintLabel => 'Device Security Fingerprint';
  @override
  String get tailscaleTofuPathLabel => 'Observed Tunnel Path';
  @override
  String get tailscaleTofuRiskNotice =>
      'This connection links directly over Tailscale without passing through cloud servers. Confirm this Mac belongs to you or a trusted Tailnet member.';
  @override
  String get tailscaleTofuCancelButton => 'Cancel';
  @override
  String get tailscaleTofuTrustButton => 'Trust Fingerprint & Connect';
  @override
  String get tailscalePkChangedTitle => 'Device Security Fingerprint Changed';
  @override
  String get tailscalePkChangedWarning =>
      'The target Mac\'s security fingerprint does not match the locally saved fingerprint. This may happen after a host reinstall or indicate a security risk. The connection was blocked automatically.';
  @override
  String get tailscalePkChangedPeerLabel => 'Affected Device';
  @override
  String get tailscalePkChangedExpectedLabel => 'Saved Security Fingerprint';
  @override
  String get tailscalePkChangedObservedLabel => 'Observed New Fingerprint';
  @override
  String get tailscalePkChangedCancelButton => 'Cancel Connection';
  @override
  String get tailscalePkChangedManageButton => 'Manage Trusted Devices';
}
