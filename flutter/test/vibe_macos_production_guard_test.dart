import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_kvm_setup_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_p2p_diagnostics_card.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_port_forward_popover.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_tailscale_settings_card.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final RegExp _identCharPattern = RegExp(r'[A-Za-z0-9_$]');

class _ForbiddenProductionRule {
  const _ForbiddenProductionRule(this.id, this.pattern, this.guidance);

  final String id;
  final RegExp pattern;
  final String guidance;
}

/// Complete macOS production UI files audited by the anti-regression guard
/// (`docs/viberemote/design/macos-production-polish-spec.md` §3).
const List<String> _macosProductionUiFiles = [
  'lib/desktop/pages/vibe_home_workbench.dart',
  'lib/desktop/widgets/vibe_local_settings_panel.dart',
  'lib/desktop/widgets/vibe_control_center.dart',
  'lib/desktop/widgets/vibe_quality_panel.dart',
  'lib/desktop/widgets/vibe_p2p_diagnostics_card.dart',
  'lib/desktop/widgets/vibe_network_hud.dart',
  'lib/desktop/widgets/vibe_tailscale_settings_card.dart',
  'lib/desktop/widgets/vibe_tailscale_security_dialogs.dart',
  'lib/desktop/widgets/vibe_desk_sync_settings_card.dart',
  'lib/desktop/widgets/vibe_desk_sync_shortcut_dialog.dart',
  'lib/desktop/widgets/vibe_kvm_setup_dialog.dart',
  'lib/desktop/widgets/vibe_port_forward_popover.dart',
  'lib/desktop/widgets/vibe_file_transfer_view.dart',
  'lib/desktop/widgets/vibe_update_dialog.dart',
  'lib/desktop/widgets/vibe_cm_view.dart',
  'lib/desktop/widgets/vibe_canvas_drop_overlay.dart',
  'lib/common/vibe_glass/vibe_glass_chat_overlay.dart',
];

/// All 5 macOS bilingual `VibeL10n` string tables.
const List<String> _macosStringTableFiles = [
  'lib/common/vibe_l10n/vibe_strings_workbench.dart',
  'lib/common/vibe_l10n/vibe_strings_remote.dart',
  'lib/common/vibe_l10n/vibe_strings_kvm.dart',
  'lib/common/vibe_l10n/vibe_strings_desk_sync.dart',
  'lib/common/vibe_l10n/vibe_strings_tailscale.dart',
];

final List<_ForbiddenProductionRule> _forbiddenCopyRules = [
  // Outdated schedules & low-level OS/driver APIs
  _ForbiddenProductionRule(
    'outdated-phase-schedule',
    RegExp(r'Phase 1'),
    'Never leak internal phase/milestone schedules into production UI copy.',
  ),
  _ForbiddenProductionRule(
    'internal-api-cgvirtualdisplay',
    RegExp(r'CGVirtualDisplay'),
    'Do not leak CGVirtualDisplay implementation details.',
  ),
  _ForbiddenProductionRule(
    'internal-api-cgeventtap',
    RegExp(r'CGEventTap'),
    'Do not leak CGEventTap implementation details.',
  ),
  _ForbiddenProductionRule(
    'internal-input-source-1',
    RegExp(r'Input source 1'),
    'Do not expose internal Flutter/Rust Input source 1 switching text.',
  ),
  _ForbiddenProductionRule(
    'internal-launchdaemon',
    RegExp(r'LaunchDaemon'),
    'Use end-user phrasing ("后台常驻服务" / "Background Service") instead of LaunchDaemon.',
  ),
  _ForbiddenProductionRule(
    'internal-launchagent',
    RegExp(r'LaunchAgent'),
    'Use end-user phrasing instead of LaunchAgent.',
  ),
  _ForbiddenProductionRule(
    'internal-caffeinate',
    RegExp(r'Caffeinate'),
    'Use end-user keep-awake phrasing instead of Caffeinate.',
  ),
  _ForbiddenProductionRule(
    'internal-bridge0',
    RegExp(r'bridge0'),
    'Do not leak bridge0 NIC name to end users.',
  ),
  _ForbiddenProductionRule(
    'internal-utun',
    RegExp(r'\butun\b'),
    'Do not leak utun virtual NIC name to end users.',
  ),
  _ForbiddenProductionRule(
    'internal-localapi',
    RegExp(r'LocalAPI'),
    'Do not expose Tailscale LocalAPI detection tier to end users.',
  ),
  _ForbiddenProductionRule(
    'internal-tailscaled',
    RegExp(r'tailscaled'),
    'Do not expose tailscaled daemon socket internals to end users.',
  ),
  _ForbiddenProductionRule(
    'internal-38px',
    RegExp(r'38px'),
    'Do not leak internal layout pixel heights (38px) in UI copy.',
  ),
  _ForbiddenProductionRule(
    'internal-gamma',
    RegExp(r'\bGamma\b'),
    'Use plain display-restore wording instead of Gamma table internals.',
  ),

  // Render / codec engineering terms
  _ForbiddenProductionRule(
    'render-videotoolbox',
    RegExp(r'VideoToolbox'),
    'Do not expose VideoToolbox codec internals in user-facing copy.',
  ),
  _ForbiddenProductionRule(
    'render-fluttertexture',
    RegExp(r'FlutterTexture'),
    'Do not expose FlutterTexture fallback internals.',
  ),
  _ForbiddenProductionRule(
    'render-32bgra',
    RegExp(r'32BGRA'),
    'Do not expose 32BGRA pixel format internals.',
  ),
  _ForbiddenProductionRule(
    'render-escape-switch-copy',
    RegExp(r'故障逃生'),
    'Remove engineering escape-hatch copy from production UI.',
  ),
  _ForbiddenProductionRule(
    'render-bicubic',
    RegExp(r'\bBicubic\b'),
    'Do not expose Bicubic scaling filter labels in production UI.',
  ),
  _ForbiddenProductionRule(
    'render-bilinear',
    RegExp(r'\bBilinear\b'),
    'Do not expose Bilinear scaling filter labels in production UI.',
  ),

  // Private infra / cloud vendor / protocol leakage
  _ForbiddenProductionRule(
    'infra-private-relay-gateway',
    RegExp(r'私有中继网关|私有网关'),
    'Never expose private relay gateway concepts in production UI.',
  ),
  _ForbiddenProductionRule(
    'infra-aliyun',
    RegExp(r'阿里云'),
    'Never expose cloud vendor names (阿里云) in production UI.',
  ),
  _ForbiddenProductionRule(
    'infra-our-server',
    RegExp(r'我方服务器|我方信令|我方中继'),
    'Never use internal first-person infra wording (我方服务器/信令/中继).',
  ),
  _ForbiddenProductionRule(
    'protocol-mux-suffix',
    RegExp(r'· Mux'),
    'Do not expose internal " · Mux" protocol suffix in Port Forwarding UI.',
  ),

  // Outdated permissions & PRD self-commentary / bragging
  _ForbiddenProductionRule(
    'permission-microphone',
    RegExp(r'NSMicrophoneUsageDescription'),
    'VibeRemote does not support microphone/voice calls.',
  ),
  _ForbiddenProductionRule(
    'prd-3-sec-setup',
    RegExp(r'3 秒一键|3 秒启用|3-Sec Setup|3-Second'),
    'Remove PRD marketing timing claims (3秒启用) from product UI.',
  ),
  _ForbiddenProductionRule(
    'prd-zero-permissions',
    RegExp(r'0 额外权限|0 权限|0 extra permissions|0 permissions'),
    'Remove defensive PRD permission bragging from product UI.',
  ),
  _ForbiddenProductionRule(
    'prd-zero-video-capture',
    RegExp(r'0 视频采集|0 Video Capture'),
    'Remove "0 视频采集" engineering badge from KVM status copy.',
  ),
  _ForbiddenProductionRule(
    'prd-purple-indicator',
    RegExp(r'绝不弹紫色|purple indicator'),
    'Remove defensive PRD copy about macOS purple indicator.',
  ),
  _ForbiddenProductionRule(
    'prd-never-lockout',
    RegExp(r'绝不锁死|Never locks out'),
    'Remove defensive PRD "绝不锁死" marketing copy.',
  ),
  _ForbiddenProductionRule(
    'prd-zero-privacy-risk',
    RegExp(r'零隐私风险|zero privacy risk'),
    'Remove defensive PRD "零隐私风险" self-commentary.',
  ),
  _ForbiddenProductionRule(
    'jargon-tofu',
    RegExp(r'\bTOFU\b'),
    'Use user-friendly first-connect trust phrasing instead of TOFU acronym.',
  ),
  _ForbiddenProductionRule(
    'jargon-pinning',
    RegExp(r'钉扎'),
    'Use user-friendly saved-fingerprint phrasing instead of "钉扎".',
  ),
  _ForbiddenProductionRule(
    'jargon-chat-meta',
    RegExp(r'可拖拽/折叠|Drag or collapse'),
    'Remove UI meta-commentary from light chat subtitle.',
  ),
  _ForbiddenProductionRule(
    'jargon-ft-e2ee',
    RegExp(r'· E2EE'),
    'Remove redundant E2EE suffix from File Transfer route badge.',
  ),
  _ForbiddenProductionRule(
    'protocol-nptv6',
    RegExp(r'\bNPTv6\b', caseSensitive: false),
    'Never expose NPTv6 protocol jargon in production UI or user-facing string tables.',
  ),
  _ForbiddenProductionRule(
    'protocol-nat64',
    RegExp(r'\bNAT64\b', caseSensitive: false),
    'Never expose NAT64 protocol jargon in production UI or user-facing string tables.',
  ),
];

final List<_ForbiddenProductionRule> _forbiddenUiOnlyProtocolRules = [
  _ForbiddenProductionRule(
    'protocol-stun-in-ui',
    RegExp(r'\bSTUN\b', caseSensitive: false),
    'Never expose STUN protocol jargon in user-facing UI cards (keep only in sanitized diagnostic reports).',
  ),
  _ForbiddenProductionRule(
    'protocol-nptv6-in-ui',
    RegExp(r'\bNPTv6\b', caseSensitive: false),
    'Never expose NPTv6 protocol jargon in user-facing UI cards.',
  ),
  _ForbiddenProductionRule(
    'protocol-nat64-in-ui',
    RegExp(r'\bNAT64\b', caseSensitive: false),
    'Never expose NAT64 protocol jargon in user-facing UI cards.',
  ),
];

final List<_ForbiddenProductionRule> _forbiddenCodeStructureRules = [
  _ForbiddenProductionRule(
    'removed-metal-escape-section',
    RegExp(r'\b_buildNativeMetalSection\b'),
    'Production Control Center must not render _buildNativeMetalSection.',
  ),
  _ForbiddenProductionRule(
    'removed-private-gateway-card',
    RegExp(r'\b_buildGatewayCard\b'),
    'Production Local Settings must not render _buildGatewayCard.',
  ),
];

/// Strips `//` and `/* ... */` comments while preserving string literals and
/// exact 1-based line numbers.
String _stripDartCommentsPreserveLines(String source) {
  final out = StringBuffer();
  final n = source.length;
  var i = 0;
  var inSingle = false;
  var inDouble = false;
  var inTripleSingle = false;
  var inTripleDouble = false;
  var isRaw = false;
  var inLineComment = false;
  var inBlockComment = false;

  while (i < n) {
    final ch = source[i];
    final next = i + 1 < n ? source[i + 1] : '';
    final triple = i + 3 <= n ? source.substring(i, i + 3) : '';

    if (inLineComment) {
      if (ch == '\n') {
        inLineComment = false;
        out.write('\n');
      }
      i++;
      continue;
    }
    if (inBlockComment) {
      if (ch == '*' && next == '/') {
        inBlockComment = false;
        i += 2;
      } else {
        if (ch == '\n') out.write('\n');
        i++;
      }
      continue;
    }
    if (inTripleSingle) {
      if (!isRaw && ch == r'\' && i + 1 < n) {
        out.write(ch);
        out.write(next);
        i += 2;
      } else if (triple == "'''") {
        out.write("'''");
        inTripleSingle = false;
        isRaw = false;
        i += 3;
      } else {
        out.write(ch);
        i++;
      }
      continue;
    }
    if (inTripleDouble) {
      if (!isRaw && ch == r'\' && i + 1 < n) {
        out.write(ch);
        out.write(next);
        i += 2;
      } else if (triple == '"""') {
        out.write('"""');
        inTripleDouble = false;
        isRaw = false;
        i += 3;
      } else {
        out.write(ch);
        i++;
      }
      continue;
    }
    if (inSingle) {
      out.write(ch);
      if (!isRaw && ch == r'\' && i + 1 < n) {
        out.write(next);
        i += 2;
      } else {
        if (ch == "'") {
          inSingle = false;
          isRaw = false;
        }
        i++;
      }
      continue;
    }
    if (inDouble) {
      out.write(ch);
      if (!isRaw && ch == r'\' && i + 1 < n) {
        out.write(next);
        i += 2;
      } else {
        if (ch == '"') {
          inDouble = false;
          isRaw = false;
        }
        i++;
      }
      continue;
    }

    if (ch == '/' && next == '/') {
      inLineComment = true;
      i += 2;
      continue;
    }
    if (ch == '/' && next == '*') {
      inBlockComment = true;
      i += 2;
      continue;
    }
    if (ch == 'r' &&
        (next == "'" || next == '"') &&
        (i == 0 || !_identCharPattern.hasMatch(source[i - 1]))) {
      final rawTriple = i + 4 <= n ? source.substring(i + 1, i + 4) : '';
      out.write('r');
      isRaw = true;
      if (rawTriple == "'''") {
        inTripleSingle = true;
        out.write("'''");
        i += 4;
      } else if (rawTriple == '"""') {
        inTripleDouble = true;
        out.write('"""');
        i += 4;
      } else if (next == "'") {
        inSingle = true;
        out.write("'");
        i += 2;
      } else {
        inDouble = true;
        out.write('"');
        i += 2;
      }
      continue;
    }
    if (triple == "'''") {
      inTripleSingle = true;
      out.write("'''");
      i += 3;
      continue;
    }
    if (triple == '"""') {
      inTripleDouble = true;
      out.write('"""');
      i += 3;
      continue;
    }
    if (ch == "'") {
      inSingle = true;
    } else if (ch == '"') {
      inDouble = true;
    }

    out.write(ch);
    i++;
  }
  return out.toString();
}

List<String> _scanViolations(
  String relPath,
  String source,
  List<_ForbiddenProductionRule> rules, {
  bool stripDartComments = true,
}) {
  final effective =
      stripDartComments ? _stripDartCommentsPreserveLines(source) : source;
  final lines = effective.split('\n');
  final violations = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    for (final rule in rules) {
      if (rule.pattern.hasMatch(line)) {
        violations.add(
          '$relPath:${i + 1} [${rule.id}]: ${line.trim()} (${rule.guidance})',
        );
      }
    }
  }
  return violations;
}

Directory _resolveFlutterRoot() {
  final cwd = Directory.current;
  if (Directory('${cwd.path}/lib/common/vibe_l10n').existsSync()) {
    return cwd;
  }
  final nested = Directory('${cwd.path}/flutter');
  if (Directory('${nested.path}/lib/common/vibe_l10n').existsSync()) {
    return nested;
  }
  throw StateError('Unable to locate flutter/ root from ${cwd.path}');
}

Directory _resolveRepoRoot(Directory flutterRoot) {
  final parent = flutterRoot.parent;
  if (Directory('${parent.path}/src/platform/privileges_scripts').existsSync()) {
    return parent;
  }
  throw StateError(
    'Unable to locate repository root containing src/ from ${flutterRoot.path}',
  );
}

final _guardSessionId = UuidValue('00000000-0000-4000-8000-000000000099');

class _GuardFakeFFI implements FFI {
  @override
  UuidValue get sessionId => _guardSessionId;

  @override
  String get id => '123456789';

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GuardFakeTailscaleBridge implements VibeTailscaleBridge {
  @override
  bool get isSupported => true;

  @override
  Future<String> getStatusJson() async => '''
{
  "installed": true,
  "running": true,
  "backend_state": "Running",
  "detection_tier": "localapi_standalone",
  "online_peers_count": 2,
  "direct_peers_count": 1,
  "listening_port": 21120,
  "policy": "auto"
}
''';

  @override
  Future<String> getConfigJson() async => '''
{
  "policy": "auto",
  "listen_port": 21120,
  "allow_peer_relay": true,
  "prefer_ipv6_fallback": true,
  "enable_tailnet_discovery": true
}
''';

  @override
  Future<String> getPeersJson() async => '''
{
  "count": 1,
  "peers": [
    {
      "peer_id": "111222333",
      "device_name": "Studio-Mac",
      "pk_fingerprint": "A3F9-7C12-88B0-4E51",
      "tailscale_ips_masked": ["100.64.*.*"],
      "listen_port": 21120,
      "trust_source": "tofu_user_approved",
      "updated_at_ms": 1700000000000
    }
  ]
}
''';

  @override
  Future<void> setConfigJson(String json) async {}

  @override
  Future<void> triggerScan() async {}

  @override
  Future<void> submitTofuDecisionJson(String json) async {}

  @override
  Future<void> forgetPeer(String peerIdOrStar) async {}

  @override
  void registerEventHandlers({
    required void Function(Map<String, dynamic> evt) onState,
    required void Function(Map<String, dynamic> evt) onTofuConfirm,
    required void Function(Map<String, dynamic> evt) onPkChanged,
  }) {}

  @override
  void unregisterEventHandlers() {}
}

Widget _wrapGuardApp(Widget child, {VibeLocale locale = VibeLocale.zhCn}) {
  final strings = locale == VibeLocale.en ? VibeL10n.en : VibeL10n.zhCn;
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [VibeGlassTheme.light],
    ),
    home: VibeL10nScope(
      locale: locale,
      strings: strings,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('macOS Production Polish Static Anti-Regression Guard', () {
    test('macOS production UI files and 5 string tables contain zero leaked internal terms',
        () {
      final flutterRoot = _resolveFlutterRoot();
      final violations = <String>[];

      for (final relPath in [
        ..._macosProductionUiFiles,
        ..._macosStringTableFiles,
      ]) {
        final file = File('${flutterRoot.path}/$relPath');
        expect(file.existsSync(), isTrue, reason: 'Missing expected file $relPath');
        final source = file.readAsStringSync();
        violations.addAll(_scanViolations(relPath, source, _forbiddenCopyRules));
        violations.addAll(
          _scanViolations(relPath, source, _forbiddenCodeStructureRules),
        );
      }

      for (final relPath in [
        ..._macosProductionUiFiles,
        'lib/mobile/widgets/vibe_ios_diagnostics_sheet.dart',
      ]) {
        final file = File('${flutterRoot.path}/$relPath');
        expect(file.existsSync(), isTrue, reason: 'Missing expected file $relPath');
        final source = file.readAsStringSync();
        violations.addAll(
          _scanViolations(relPath, source, _forbiddenUiOnlyProtocolRules),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'macOS production UI / VibeL10n leaked internal terminology:\n${violations.join('\n')}',
      );
    });

    test('vibe_file_transfer_view.dart uses 100% VibeL10n with zero legacy translate(...) calls',
        () {
      final flutterRoot = _resolveFlutterRoot();
      final file = File(
        '${flutterRoot.path}/lib/desktop/widgets/vibe_file_transfer_view.dart',
      );
      expect(file.existsSync(), isTrue);
      final stripped = _stripDartCommentsPreserveLines(file.readAsStringSync());
      final matches = RegExp(r'\btranslate\s*\(').allMatches(stripped).toList();
      expect(
        matches,
        isEmpty,
        reason:
            'Found ${matches.length} legacy translate(...) call(s) in vibe_file_transfer_view.dart; migrate all copy to VibeL10n.',
      );
    });

    test('macOS native Runner Info.plist, MainMenu.xib & privileges scripts have zero legacy residue',
        () {
      final flutterRoot = _resolveFlutterRoot();
      final repoRoot = _resolveRepoRoot(flutterRoot);

      final infoPlist = File('${flutterRoot.path}/macos/Runner/Info.plist');
      expect(infoPlist.existsSync(), isTrue);
      final plistBody = infoPlist.readAsStringSync();
      expect(
        plistBody,
        isNot(contains('NSMicrophoneUsageDescription')),
        reason: 'Info.plist must not declare unused microphone permission.',
      );

      final mainMenu =
          File('${flutterRoot.path}/macos/Runner/Base.lproj/MainMenu.xib');
      expect(mainMenu.existsSync(), isTrue);
      final menuBody = mainMenu.readAsStringSync();
      expect(
        menuBody,
        isNot(contains('title="Preferences…"')),
        reason: 'MainMenu.xib must use modern macOS "Settings…" instead of "Preferences…".',
      );
      expect(menuBody, contains('title="Settings…"'));

      final installScpt =
          File('${repoRoot.path}/src/platform/privileges_scripts/install.scpt');
      final uninstallScpt = File(
        '${repoRoot.path}/src/platform/privileges_scripts/uninstall.scpt',
      );
      expect(installScpt.existsSync(), isTrue);
      expect(uninstallScpt.existsSync(), isTrue);
      final installBody = installScpt.readAsStringSync();
      final uninstallBody = uninstallScpt.readAsStringSync();
      expect(installBody, isNot(contains('install daemon and agent')));
      expect(installBody, contains('background service'));
      expect(uninstallBody, isNot(contains('unload daemon')));
      expect(uninstallBody, contains('background service'));
    });

    test('MainFlutterWindow.swift localizes tray startup fallbacks & drag cancel accessibility',
        () {
      final flutterRoot = _resolveFlutterRoot();
      final swiftFile =
          File('${flutterRoot.path}/macos/Runner/MainFlutterWindow.swift');
      expect(swiftFile.existsSync(), isTrue);
      final swiftBody = swiftFile.readAsStringSync();
      expect(swiftBody, contains('Locale.preferredLanguages'));
      expect(swiftBody, contains('setAccessibilityLabel(cancelTooltip)'));
    });
  });

  group('macOS Production Default Widget Invariants', () {
    testWidgets('VibeP2pDiagnosticsCard hides L3 benchmarkSectionKey by default',
        (tester) async {
      final ffi = _GuardFakeFFI();
      await tester.pumpWidget(
        _wrapGuardApp(
          VibeP2pDiagnosticsCard(
            snapshot: const VibeP2pDiagnosticsSnapshot(
              activeTransport: 'P2P/LAN',
              stage: 'steady',
            ),
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkSectionKey),
        findsNothing,
      );
    });

    testWidgets(
        'VibeTailscaleSettingsCard hides detection tier badge and trusted list raw fingerprints',
        (tester) async {
      final controller =
          VibeTailscaleController(bridge: _GuardFakeTailscaleBridge());
      addTearDown(controller.dispose);
      await controller.initialize();

      await tester.pumpWidget(
        _wrapGuardApp(
          SingleChildScrollView(
            child: SizedBox(
              width: 680,
              child: VibeTailscaleSettingsCard(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('LocalAPI'), findsNothing);
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.advancedToggleKey));
      await tester.pumpAndSettle();

      expect(find.text('Studio-Mac'), findsOneWidget);
      expect(find.text('A3F9-7C12-88B0-4E51'), findsNothing);
      expect(find.textContaining('TOFU'), findsNothing);
      expect(find.text(VibeL10n.zhCn.tailscaleTrustedSourceTofu), findsOneWidget);
    });

    testWidgets('VibeKvmSetupDialog renders macOS symbol keycaps (⌃⌥⌘⎋) for hard escape',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapGuardApp(
          VibeKvmSetupDialog(
            peerId: '111222333',
            peerName: 'Studio-Mac',
            localDisplays: const [
              VibeKvmDisplay(
                displayId: 1,
                x: 0,
                y: 0,
                width: 2560,
                height: 1440,
                isPrimary: true,
              ),
            ],
            remoteDisplays: const [],
            initialLayout: const VibeKvmLayoutConfig(),
            initialPreferThunderbolt: true,
            initialDragDropEnabled: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final escapeBox = find.byKey(const ValueKey('vibe-kvm-hard-escape-box'));
      expect(escapeBox, findsOneWidget);
      expect(find.descendant(of: escapeBox, matching: find.text('⌃')), findsOneWidget);
      expect(find.descendant(of: escapeBox, matching: find.text('⌥')), findsOneWidget);
      expect(find.descendant(of: escapeBox, matching: find.text('⌘')), findsOneWidget);
      expect(find.descendant(of: escapeBox, matching: find.text('⎋')), findsOneWidget);
      expect(find.descendant(of: escapeBox, matching: find.text('Ctrl')), findsNothing);
      expect(find.descendant(of: escapeBox, matching: find.text('Opt')), findsNothing);
      expect(find.descendant(of: escapeBox, matching: find.text('Cmd')), findsNothing);
      expect(find.descendant(of: escapeBox, matching: find.text('Esc')), findsNothing);
    });

    testWidgets(
        'VibePortForwardCardView renders zero BackdropFilter, zero " · Mux", and bilingual presets',
        (tester) async {
      await tester.pumpWidget(
        _wrapGuardApp(
          SizedBox(
            width: 468,
            child: VibePortForwardCardView(
              entries: const [],
              isTunnelRunning: false,
              muxEnabled: true,
              onTogglePreset: (_, __) {},
              onAddCustomMapping: (_) async => false,
              onRemovePort: (_) {},
              onOpenInBrowser: (_) {},
            ),
          ),
          locale: VibeLocale.zhCn,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.textContaining('Mux'), findsNothing);
      expect(find.text(VibeL10n.zhCn.pfPresetNextJsTitle), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.pfPresetViteTitle), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.pfPresetApiTitle), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.pfPresetRoute(3000)), findsOneWidget);

      await tester.pumpWidget(
        _wrapGuardApp(
          SizedBox(
            width: 468,
            child: VibePortForwardCardView(
              entries: const [],
              isTunnelRunning: false,
              muxEnabled: true,
              onTogglePreset: (_, __) {},
              onAddCustomMapping: (_) async => false,
              onRemovePort: (_) {},
              onOpenInBrowser: (_) {},
            ),
          ),
          locale: VibeLocale.en,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Mux'), findsNothing);
      expect(find.text(VibeL10n.en.pfPresetNextJsTitle), findsOneWidget);
      expect(find.text(VibeL10n.en.pfPresetViteTitle), findsOneWidget);
      expect(find.text(VibeL10n.en.pfPresetApiTitle), findsOneWidget);
      expect(find.text(VibeL10n.en.pfPresetRoute(3000)), findsOneWidget);
    });
  });
}
