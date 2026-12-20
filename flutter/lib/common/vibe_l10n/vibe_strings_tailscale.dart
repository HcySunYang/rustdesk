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
  String get tailscaleStatusTierStandalone;
  String get tailscaleStatusTierUnixSocket;
  String get tailscaleStatusTierCli;
  String get tailscaleStatusTierInterfaceOnly;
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
  String get p2pDiagTailscaleServerCostLabel => '我方服务器消耗';
  @override
  String get p2pDiagTailscaleZeroServerBadge => '零服务端直连 · 阿里云中继 0 B';
  @override
  String get p2pDiagTailscaleServerAssisted => '已协同我方信令 / 中继';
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
  String get tailscalePathShortDirect => 'Direct';
  @override
  String get tailscalePathShortPeerRelay => '节点中继';
  @override
  String get tailscalePathShortDerp => 'DERP';

  @override
  String get tailscaleCardTitle => 'Tailscale 既有隧道复用';
  @override
  String get tailscaleCardSubtitle =>
      '检测到两端已通过 Tailscale 打通直连时，直接复用隧道并绕过我方服务器';
  @override
  String get tailscaleStatusNotRunning => '未检测到运行中的 Tailscale';
  @override
  String get tailscaleStatusNotRunningHint =>
      '在双端 Mac 安装并登录 Tailscale 后，VibeRemote 将自动检测并复用其直连隧道，无需手动配置。';
  @override
  String tailscaleStatusRunningBadge(int directCount) =>
      directCount > 0 ? '已运行 · Direct $directCount 台' : '已运行';
  @override
  String get tailscaleStatusTierStandalone => 'Standalone LocalAPI';
  @override
  String get tailscaleStatusTierUnixSocket => 'tailscaled Socket';
  @override
  String get tailscaleStatusTierCli => 'App Store CLI';
  @override
  String get tailscaleStatusTierInterfaceOnly => '仅网卡特征';
  @override
  String get tailscalePolicyLabel => '复用策略';
  @override
  String get tailscalePolicyAuto => '智能复用(推荐)';
  @override
  String get tailscalePolicyDirectOnly => '仅 Direct 真直连';
  @override
  String get tailscalePolicyStrict => '严格走 Tailscale';
  @override
  String get tailscalePolicyOff => '关闭';
  @override
  String get tailscalePolicyDescAuto =>
      '同局域网优先雷雳 / LAN；跨网优先复用 Tailscale Direct 洞，遇到海外高延迟 DERP 时自动让位给原生穿透，避免画质劣化。';
  @override
  String get tailscalePolicyDescDirectOnly =>
      '严格仅在 Tailscale 已建立真 Direct UDP 直连时零服务端复用；处于 DERP 时完全交由 VibeRemote 原生穿透与中继处理。';
  @override
  String get tailscalePolicyDescStrict =>
      '只要两端在同 Tailnet 在线，将完全跳过我方信令与中继服务器，优先 Direct → Peer Relay → DERP 全程走 Tailscale。';
  @override
  String get tailscalePolicyDescOff =>
      '完全跳过 Tailscale 探测与 utun 候选地址，按 VibeRemote 原生穿透与中继策略连接。';
  @override
  String get tailscalePolicyStrictWarning =>
      '开启后将完全跳过我方信令与中继服务器；若目标 Mac 的 Tailscale 离线，连接会直接报错且不会自动回退至我方中继。';
  @override
  String get tailscaleAdvancedToggle => '高级选项';
  @override
  String get tailscaleListenPortLabel => 'Tailscale 专属监听端口（仅绑定 utun 网卡）';
  @override
  String get tailscaleListenPortSave => '保存';
  @override
  String get tailscaleListenPortInvalid => '端口须为 1024–65535 之间的整数';
  @override
  String get tailscaleAllowPeerRelayTitle => '将低延迟 Peer Relay 视为优先复用路径';
  @override
  String get tailscalePreferIpv6Title =>
      '允许 Tailscale IPv6 (fd7a::/48) 作为备选直连地址';
  @override
  String get tailscaleDiscoveryTitle => '启用同 Tailnet 设备发现';
  @override
  String tailscaleTrustedPeersTitle(int count) =>
      '已信任的 Tailscale 设备缓存（$count 台）';
  @override
  String get tailscaleTrustedPeersEmpty =>
      '暂无已缓存的 Tailscale 设备（成功连接或首次指纹确认后自动记录）';
  @override
  String get tailscaleTrustedSourceVerified => '服务端验签';
  @override
  String get tailscaleTrustedSourceTofu => 'TOFU 信任';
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
  String get tailscaleTofuFingerprintLabel => '设备身份指纹（Ed25519 SHA-256）';
  @override
  String get tailscaleTofuPathLabel => '当前链路形态';
  @override
  String get tailscaleTofuRiskNotice =>
      '此连接将直接通过 Tailscale 建立端到端加密通道，不经过 VibeRemote 服务器。请确认该设备属于你本人或受信任的 Tailnet 成员。';
  @override
  String get tailscaleTofuCancelButton => '取消';
  @override
  String get tailscaleTofuTrustButton => '信任此指纹并连接';
  @override
  String get tailscalePkChangedTitle => '设备安全指纹已变更';
  @override
  String get tailscalePkChangedWarning =>
      '检测到目标设备的 Ed25519 安全指纹与本地钉扎记录不一致！这可能是由于对端重装系统重置了密钥，或存在中间人劫持风险。出于安全考虑，连接已被自动阻断。';
  @override
  String get tailscalePkChangedPeerLabel => '受影响设备';
  @override
  String get tailscalePkChangedExpectedLabel => '本地已钉扎原指纹';
  @override
  String get tailscalePkChangedObservedLabel => '本次收到新指纹';
  @override
  String get tailscalePkChangedCancelButton => '取消连接';
  @override
  String get tailscalePkChangedManageButton => '前往设置管理信任缓存';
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
  String get p2pDiagTailscaleServerCostLabel => 'VibeRemote Server Usage';
  @override
  String get p2pDiagTailscaleZeroServerBadge =>
      'Zero-Server Direct · Cloud Relay 0 B';
  @override
  String get p2pDiagTailscaleServerAssisted => 'Assisted by VibeRemote server';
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
  String get tailscalePathShortPeerRelay => 'PeerRelay';
  @override
  String get tailscalePathShortDerp => 'DERP';

  @override
  String get tailscaleCardTitle => 'Tailscale Tunnel Reuse';
  @override
  String get tailscaleCardSubtitle =>
      'Automatically reuse existing Tailscale direct tunnels and bypass VibeRemote servers';
  @override
  String get tailscaleStatusNotRunning => 'No running Tailscale detected';
  @override
  String get tailscaleStatusNotRunningHint =>
      'Install and sign in to Tailscale on both Macs to automatically detect and reuse direct tunnels with zero configuration.';
  @override
  String tailscaleStatusRunningBadge(int directCount) =>
      directCount > 0 ? 'Running · $directCount Direct' : 'Running';
  @override
  String get tailscaleStatusTierStandalone => 'Standalone LocalAPI';
  @override
  String get tailscaleStatusTierUnixSocket => 'tailscaled Socket';
  @override
  String get tailscaleStatusTierCli => 'App Store CLI';
  @override
  String get tailscaleStatusTierInterfaceOnly => 'Interface Only';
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
      'Prefers Thunderbolt / LAN locally; reuses Tailscale Direct across networks and yields to native P2P if Tailscale falls back to high-latency DERP.';
  @override
  String get tailscalePolicyDescDirectOnly =>
      'Reuses Tailscale strictly when a Direct UDP hole is active; ignores DERP and uses native VibeRemote traversal and relay.';
  @override
  String get tailscalePolicyDescStrict =>
      'Bypasses VibeRemote signaling and relay servers completely whenever both Macs are online on Tailnet (Direct -> Peer Relay -> DERP).';
  @override
  String get tailscalePolicyDescOff =>
      'Disables Tailscale probing and utun candidates; uses standard VibeRemote traversal and relay.';
  @override
  String get tailscalePolicyStrictWarning =>
      'When enabled, VibeRemote servers are completely bypassed; if the target Mac is offline on Tailscale, connection fails without falling back to cloud relay.';
  @override
  String get tailscaleAdvancedToggle => 'Advanced Options';
  @override
  String get tailscaleListenPortLabel => 'Tailscale UDP Listen Port (utun only)';
  @override
  String get tailscaleListenPortSave => 'Save';
  @override
  String get tailscaleListenPortInvalid =>
      'Port must be an integer between 1024 and 65535';
  @override
  String get tailscaleAllowPeerRelayTitle =>
      'Treat low-latency Peer Relay as reusable';
  @override
  String get tailscalePreferIpv6Title =>
      'Allow Tailscale IPv6 (fd7a::/48) fallback';
  @override
  String get tailscaleDiscoveryTitle => 'Enable same-Tailnet device discovery';
  @override
  String tailscaleTrustedPeersTitle(int count) =>
      'Trusted Tailscale Device Cache ($count)';
  @override
  String get tailscaleTrustedPeersEmpty =>
      'No cached Tailscale devices yet (learned automatically after verified sessions)';
  @override
  String get tailscaleTrustedSourceVerified => 'Verified';
  @override
  String get tailscaleTrustedSourceTofu => 'TOFU Trusted';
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
  String get tailscaleTofuFingerprintLabel =>
      'Device Identity Fingerprint (Ed25519 SHA-256)';
  @override
  String get tailscaleTofuPathLabel => 'Observed Tunnel Path';
  @override
  String get tailscaleTofuRiskNotice =>
      'This connection establishes an end-to-end encrypted channel directly over Tailscale without VibeRemote servers. Confirm this Mac belongs to you or a trusted Tailnet member.';
  @override
  String get tailscaleTofuCancelButton => 'Cancel';
  @override
  String get tailscaleTofuTrustButton => 'Trust Fingerprint & Connect';
  @override
  String get tailscalePkChangedTitle => 'Device Security Fingerprint Changed';
  @override
  String get tailscalePkChangedWarning =>
      'The target Mac\'s Ed25519 security fingerprint does not match the locally pinned key. This may indicate a host reinstall or a man-in-the-middle attack. Connection has been blocked automatically.';
  @override
  String get tailscalePkChangedPeerLabel => 'Affected Device';
  @override
  String get tailscalePkChangedExpectedLabel => 'Previously Pinned Fingerprint';
  @override
  String get tailscalePkChangedObservedLabel => 'Observed New Fingerprint';
  @override
  String get tailscalePkChangedCancelButton => 'Cancel Connection';
  @override
  String get tailscalePkChangedManageButton => 'Manage Trusted Cache';
}
