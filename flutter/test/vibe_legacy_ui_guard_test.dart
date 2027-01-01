import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _identCharPattern = RegExp(r'[A-Za-z0-9_$]');

class _ForbiddenLegacyRule {
  const _ForbiddenLegacyRule(this.id, this.pattern, this.guidance);

  final String id;
  final RegExp pattern;
  final String guidance;
}

final List<_ForbiddenLegacyRule> _legacyUiRules = [
  _ForbiddenLegacyRule(
    'AlertDialog',
    RegExp(r'\bAlertDialog\b'),
    'Use VibeGlassDialogShell / VibeGlassConfirmDialog instead of bare AlertDialog.',
  ),
  _ForbiddenLegacyRule(
    'MaterialBanner',
    RegExp(r'\bMaterialBanner\b'),
    'Use VibeGlass floating notice banners instead of Material 2 MaterialBanner.',
  ),
  _ForbiddenLegacyRule(
    'mod_menu',
    RegExp(r'\bmod_menu\b|material_mod_popup_menu\.dart'),
    'Use showVibeGlassContextMenu from vibe_glass_menu.dart instead of mod_menu.',
  ),
  _ForbiddenLegacyRule(
    'MyTheme.accent',
    RegExp(r'\bMyTheme\.accent\b'),
    'Use VibeGlassTheme.of(context).brandOrbitStart / orbitGradient instead of MyTheme.accent.',
  ),
  _ForbiddenLegacyRule(
    'legacy-blue-0071FF',
    RegExp(r'0[xX][0-9a-fA-F]{2}0071[fF]{2}|#0071[fF]{2}|fromRGBO\(\s*0\s*,\s*113\s*,\s*255\b'),
    'Replace hardcoded legacy #0071FF blue with Pure Liquid Glass V2.1 VibeGlassTheme tokens.',
  ),
  _ForbiddenLegacyRule(
    'legacy-purple-6366F1',
    RegExp(r'0[xX][0-9a-fA-F]{2}6366[fF]1|#6366[fF]1|fromRGBO\(\s*99\s*,\s*102\s*,\s*241\b'),
    'Pure Liquid Glass V2.1 forbids legacy #6366F1 purple; use VibeGlassTheme monochrome or semantic tokens.',
  ),
  _ForbiddenLegacyRule(
    'legacy-purple-4F46E5',
    RegExp(r'0[xX][0-9a-fA-F]{2}4[fF]46[eE]5|#4[fF]46[eE]5|fromRGBO\(\s*79\s*,\s*70\s*,\s*229\b'),
    'Pure Liquid Glass V2.1 forbids legacy #4F46E5 indigo; use VibeGlassTheme monochrome or semantic tokens.',
  ),
  _ForbiddenLegacyRule(
    'legacy-purple-818CF8',
    RegExp(r'0[xX][0-9a-fA-F]{2}818[cC][fF]8|#818[cC][fF]8|fromRGBO\(\s*129\s*,\s*140\s*,\s*248\b'),
    'Pure Liquid Glass V2.1 forbids legacy #818CF8 purple; use VibeGlassTheme monochrome or semantic tokens.',
  ),
  _ForbiddenLegacyRule(
    'legacy-blue-4F7CFF',
    RegExp(r'0[xX][0-9a-fA-F]{2}4[fF]7[cC][fF]{2}|#4[fF]7[cC][fF]{2}|fromRGBO\(\s*79\s*,\s*124\s*,\s*255\b'),
    'Pure Liquid Glass V2.1 forbids legacy #4F7CFF blue; use VibeGlassTheme monochrome or semantic tokens.',
  ),
  _ForbiddenLegacyRule(
    'CustomAlertDialog',
    RegExp(r'\bCustomAlertDialog\b'),
    'Use VibeGlassDialogShell from vibe_glass_dialogs.dart instead of CustomAlertDialog.',
  ),
];

final List<_ForbiddenLegacyRule> _zeroPurpleBlueColorRules = _legacyUiRules
    .where((r) =>
        r.id.startsWith('legacy-blue-') || r.id.startsWith('legacy-purple-'))
    .toList(growable: false);

/// Files rendered directly over 60/120fps remote video canvases must never mount
/// per-frame `BackdropFilter` layers (see `legacy-ui-cleanup-spec.md` §1.2 and
/// `docs/viberemote/ios/spec.md` §5).
const Set<String> _zeroBackdropFilterFiles = {
  'lib/common/vibe_glass/vibe_glass_dialogs.dart',
  'lib/common/vibe_glass/vibe_glass_form_dialogs.dart',
  'lib/common/vibe_glass/vibe_glass_menu.dart',
  'lib/common/vibe_glass/vibe_glass_chat_overlay.dart',
  'lib/common/vibe_glass/vibe_takeover_dialogs.dart',
  'lib/desktop/widgets/vibe_network_hud.dart',
  'lib/desktop/widgets/vibe_control_center.dart',
  'lib/desktop/widgets/vibe_p2p_diagnostics_card.dart',
  'lib/desktop/widgets/vibe_display_tab_bar.dart',
  'lib/desktop/widgets/vibe_pip_overlay.dart',
  'lib/desktop/widgets/vibe_update_dialog.dart',
  'lib/desktop/widgets/vibe_canvas_drop_overlay.dart',
  'lib/desktop/widgets/vibe_reconnect_capsule.dart',
  'lib/desktop/widgets/vibe_kvm_setup_dialog.dart',
  'lib/desktop/widgets/vibe_desk_sync_shortcut_dialog.dart',
  'lib/desktop/widgets/vibe_desk_sync_settings_card.dart',
  'lib/desktop/widgets/vibe_port_forward_popover.dart',
  'lib/desktop/widgets/vibe_tailscale_settings_card.dart',
  'lib/desktop/widgets/vibe_tailscale_security_dialogs.dart',
  // iOS / iPadOS remote-video overlays, sheets & devtools surfaces (IOS-3..IOS-14).
  'lib/mobile/pages/vibe_ios_home_page.dart',
  'lib/mobile/pages/vibe_ios_port_forward_sheet.dart',
  'lib/mobile/pages/vibe_ios_remote_page.dart',
  'lib/mobile/pages/vibe_ios_settings_page.dart',
  'lib/mobile/pages/file_manager_page.dart',
  'lib/mobile/pages/terminal_page.dart',
  'lib/mobile/widgets/vibe_ios_account_sheet.dart',
  'lib/mobile/widgets/vibe_ios_action_sheet.dart',
  'lib/mobile/widgets/vibe_ios_auth_sheet.dart',
  'lib/mobile/widgets/vibe_ios_bottom_action_bar.dart',
  'lib/mobile/widgets/vibe_ios_clipboard_coordinator.dart',
  'lib/mobile/widgets/vibe_ios_combo_editor_sheet.dart',
  'lib/mobile/widgets/vibe_ios_cursor_paint.dart',
  'lib/mobile/widgets/vibe_ios_diagnostics_sheet.dart',
  'lib/mobile/widgets/vibe_ios_direct_ime_controller.dart',
  'lib/mobile/widgets/vibe_ios_floating_mouse_overlay.dart',
  'lib/mobile/widgets/vibe_ios_keyboard_dock.dart',
  'lib/mobile/widgets/vibe_ios_pass_dialog.dart',
  'lib/mobile/widgets/vibe_ios_prompt_bar.dart',
  'lib/mobile/widgets/vibe_ios_quick_shortcut_strip.dart',
  'lib/mobile/widgets/vibe_ios_reconnect_capsule.dart',
  'lib/mobile/widgets/vibe_ios_signal_badge.dart',
  'lib/mobile/widgets/vibe_ios_touch_controller.dart',
  'lib/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart',
};

/// Remote-video overlay modules must also avoid mounting `VibeGlassCard`
/// (which applies a `BackdropFilter` by default) over 60/120fps remote frames.
const Set<String> _zeroGlassCardOverlayFiles = {
  'lib/common/vibe_glass/vibe_takeover_dialogs.dart',
  'lib/desktop/widgets/vibe_canvas_drop_overlay.dart',
  'lib/desktop/widgets/vibe_control_center.dart',
  'lib/desktop/widgets/vibe_display_tab_bar.dart',
  'lib/desktop/widgets/vibe_p2p_diagnostics_card.dart',
  'lib/desktop/widgets/vibe_pip_overlay.dart',
  'lib/desktop/widgets/vibe_port_forward_popover.dart',
  'lib/desktop/widgets/vibe_reconnect_capsule.dart',
  'lib/mobile/pages/vibe_ios_remote_page.dart',
  'lib/mobile/pages/vibe_ios_port_forward_sheet.dart',
  'lib/mobile/widgets/vibe_ios_action_sheet.dart',
  'lib/mobile/widgets/vibe_ios_bottom_action_bar.dart',
  'lib/mobile/widgets/vibe_ios_clipboard_coordinator.dart',
  'lib/mobile/widgets/vibe_ios_combo_editor_sheet.dart',
  'lib/mobile/widgets/vibe_ios_cursor_paint.dart',
  'lib/mobile/widgets/vibe_ios_diagnostics_sheet.dart',
  'lib/mobile/widgets/vibe_ios_direct_ime_controller.dart',
  'lib/mobile/widgets/vibe_ios_floating_mouse_overlay.dart',
  'lib/mobile/widgets/vibe_ios_keyboard_dock.dart',
  'lib/mobile/widgets/vibe_ios_prompt_bar.dart',
  'lib/mobile/widgets/vibe_ios_quick_shortcut_strip.dart',
  'lib/mobile/widgets/vibe_ios_reconnect_capsule.dart',
  'lib/mobile/widgets/vibe_ios_signal_badge.dart',
  'lib/mobile/widgets/vibe_ios_touch_controller.dart',
  'lib/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart',
};

/// Minimal explicit allowlist (`relativePath -> Set<ruleId>`).
///
/// `lib/common/vibe_glass/*` and all PG-2 business modals have ZERO allowlisted
/// exceptions. Entries below are strictly scoped to files owned by upcoming
/// Pure Liquid Glass V2.1 tasks PG-3 (macOS file transfer) and PG-4 (iOS
/// remote/sheets) and must be removed as each task lands.
const Map<String, Set<String>> _allowedLegacyUiViolations = {
  // Pending PG-4 (iOS remote darkroom & sheets de-purple/blue refactor)
  'lib/mobile/pages/vibe_ios_port_forward_sheet.dart': {
    'legacy-purple-6366F1',
  },
  'lib/mobile/pages/vibe_ios_remote_page.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_action_sheet.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_bottom_action_bar.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_combo_editor_sheet.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_floating_mouse_overlay.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_keyboard_dock.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_prompt_bar.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_quick_shortcut_strip.dart': {
    'legacy-blue-4F7CFF',
  },
  'lib/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart': {
    'legacy-blue-4F7CFF',
  },
};

/// Strips `//` line comments and `/* ... */` block comments while preserving
/// string literals (including Dart raw strings) and exact line numbers.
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

List<String> _scanLegacyUiViolations(
  String relPath,
  String source,
  List<_ForbiddenLegacyRule> rules,
) {
  final stripped = _stripDartCommentsPreserveLines(source);
  final lines = stripped.split('\n');
  final allowedRules = _allowedLegacyUiViolations[relPath] ?? const <String>{};
  final violations = <String>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.trim().isEmpty) continue;
    for (final rule in rules) {
      if (allowedRules.contains(rule.id)) continue;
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
  if (Directory('${cwd.path}/lib/common/vibe_glass').existsSync()) {
    return cwd;
  }
  final nested = Directory('${cwd.path}/flutter');
  if (Directory('${nested.path}/lib/common/vibe_glass').existsSync()) {
    return nested;
  }
  throw StateError(
    'Unable to locate flutter/ root from ${cwd.path}',
  );
}

List<File> _collectTargetVibeFiles(Directory flutterRoot) {
  final files = <File>[];
  for (final subDirName in const ['desktop', 'mobile']) {
    final dir = Directory('${flutterRoot.path}/lib/$subDirName');
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      final fileName = normalized.split('/').last;
      if (fileName.startsWith('vibe_') && fileName.endsWith('.dart')) {
        files.add(entity);
      }
    }
  }
  final glassDir = Directory('${flutterRoot.path}/lib/common/vibe_glass');
  if (glassDir.existsSync()) {
    for (final entity in glassDir.listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) {
        files.add(entity);
      }
    }
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

void main() {
  test('comment stripper ignores doc comments but catches code violations', () {
    const sample = '''
/// Doc mentioning AlertDialog, MaterialBanner, mod_menu, MyTheme.accent, 0xFF0071FF, CustomAlertDialog
/* Block comment mentioning AlertDialog and Color(0xFF0071FF) */
Widget ok() => const SizedBox();
Widget bad1() => AlertDialog(title: const Text('x'));
const bad2 = Color(0xFF0071FF);
const bad3 = MyTheme.accent;
''';
    final hits = _scanLegacyUiViolations(
      'lib/desktop/widgets/vibe_sample.dart',
      sample,
      _legacyUiRules,
    );
    expect(hits, hasLength(3));
    expect(hits[0], contains('[AlertDialog]'));
    expect(hits[1], contains('[legacy-blue-0071FF]'));
    expect(hits[2], contains('[MyTheme.accent]'));
  });

  test(
      'vibe_* desktop, mobile and vibe_glass files contain zero legacy Material 2 / RustDesk UI patterns',
      () {
    final flutterRoot = _resolveFlutterRoot();
    final rootPrefix = '${flutterRoot.path.replaceAll('\\', '/')}/';
    final targets = _collectTargetVibeFiles(flutterRoot);
    final desktopTargets = targets
        .where((f) => f.path.replaceAll('\\', '/').contains('/lib/desktop/'))
        .toList();
    final mobileTargets = targets
        .where((f) => f.path.replaceAll('\\', '/').contains('/lib/mobile/'))
        .toList();
    expect(desktopTargets.length, greaterThanOrEqualTo(15));
    expect(
      mobileTargets.length,
      greaterThanOrEqualTo(20),
      reason:
          'All lib/mobile/**/vibe_*.dart modules must be covered by the legacy UI guard.',
    );

    final violations = <String>[];
    for (final file in targets) {
      final normalized = file.path.replaceAll('\\', '/');
      final relPath = normalized.startsWith(rootPrefix)
          ? normalized.substring(rootPrefix.length)
          : normalized;
      final source = file.readAsStringSync();
      violations.addAll(_scanLegacyUiViolations(relPath, source, _legacyUiRules));
    }

    expect(
      violations,
      isEmpty,
      reason: 'Zero Legacy UI regression guard failed:\n${violations.join('\n')}',
    );
  });

  test('remote-video overlay and mobile vibe_* modules contain zero per-frame BackdropFilter',
      () {
    final flutterRoot = _resolveFlutterRoot();
    final rootPrefix = '${flutterRoot.path.replaceAll('\\', '/')}/';
    final backdropRule = [
      _ForbiddenLegacyRule(
        'BackdropFilter',
        RegExp(r'\bBackdropFilter\b'),
        'Avoid per-frame BackdropFilter over 60/120fps remote video canvases.',
      ),
    ];

    final checkedRelPaths = <String>{..._zeroBackdropFilterFiles};
    final mobileDir = Directory('${flutterRoot.path}/lib/mobile');
    if (mobileDir.existsSync()) {
      for (final entity in mobileDir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        final fileName = normalized.split('/').last;
        if (fileName.startsWith('vibe_') && fileName.endsWith('.dart')) {
          final relPath = normalized.startsWith(rootPrefix)
              ? normalized.substring(rootPrefix.length)
              : normalized;
          checkedRelPaths.add(relPath);
        }
      }
    }

    final violations = <String>[];
    for (final relPath in checkedRelPaths.toList()..sort()) {
      final file = File('${flutterRoot.path}/$relPath');
      expect(file.existsSync(), isTrue, reason: 'Missing expected file $relPath');
      violations.addAll(
        _scanLegacyUiViolations(relPath, file.readAsStringSync(), backdropRule),
      );
    }

    final glassCardRule = [
      _ForbiddenLegacyRule(
        'VibeGlassCard-over-video',
        RegExp(r'\bVibeGlassCard\b'),
        'Avoid mounting blurred VibeGlassCard directly over 60/120fps remote video.',
      ),
    ];
    for (final relPath in _zeroGlassCardOverlayFiles) {
      final file = File('${flutterRoot.path}/$relPath');
      expect(file.existsSync(), isTrue, reason: 'Missing expected file $relPath');
      violations.addAll(
        _scanLegacyUiViolations(relPath, file.readAsStringSync(), glassCardRule),
      );
    }

    expect(
      violations,
      isEmpty,
      reason: 'BackdropFilter guard failed:\n${violations.join('\n')}',
    );
  });

  test('zero-purple/blue static guard catches hex and RGB literals while ignoring comments', () {
    const sample = '''
/// Doc mentioning 0xFF6366F1, #4F46E5, 0xFF818CF8, 0xFF4F7CFF, #0071FF
const ok1 = Color(0xFF1F2229);
const bad1 = Color(0xFF6366F1);
const bad2 = Color(0xFF4F46E5);
const bad3 = Color(0xFF818CF8);
const bad4 = Color(0xFF4F7CFF);
const bad5 = Color.fromRGBO(99, 102, 241, 0.12);
const bad6 = Color.fromRGBO(129, 140, 248, 0.18);
const bad7 = Color.fromRGBO(79, 124, 255, 0.24);
const bad8 = Color(0x770071FF);
''';
    final hits = _scanLegacyUiViolations(
      'lib/common/vibe_glass/vibe_sample.dart',
      sample,
      _zeroPurpleBlueColorRules,
    );
    expect(hits, hasLength(8));
    expect(hits[0], contains('[legacy-purple-6366F1]'));
    expect(hits[1], contains('[legacy-purple-4F46E5]'));
    expect(hits[2], contains('[legacy-purple-818CF8]'));
    expect(hits[3], contains('[legacy-blue-4F7CFF]'));
    expect(hits[4], contains('[legacy-purple-6366F1]'));
    expect(hits[5], contains('[legacy-purple-818CF8]'));
    expect(hits[6], contains('[legacy-blue-4F7CFF]'));
    expect(hits[7], contains('[legacy-blue-0071FF]'));
  });

  test('lib/common.dart MyTheme contains zero legacy purple/blue hex literals', () {
    final flutterRoot = _resolveFlutterRoot();
    final file = File('${flutterRoot.path}/lib/common.dart');
    expect(file.existsSync(), isTrue);
    final hits = _scanLegacyUiViolations(
      'lib/common.dart',
      file.readAsStringSync(),
      _zeroPurpleBlueColorRules,
    );
    expect(
      hits,
      isEmpty,
      reason: 'lib/common.dart must not contain legacy purple/blue colors:\n${hits.join('\n')}',
    );
  });

  test('DesktopHomePage never wraps macOS VibeHomeWorkbench in remote block overlay',
      () {
    final flutterRoot = _resolveFlutterRoot();
    final file =
        File('${flutterRoot.path}/lib/desktop/pages/desktop_home_page.dart');
    expect(file.existsSync(), isTrue);
    final stripped = _stripDartCommentsPreserveLines(file.readAsStringSync());
    expect(
      RegExp(r'(_buildBlock|buildRemoteBlock)\s*\([^)]*VibeHomeWorkbench')
          .hasMatch(stripped),
      isFalse,
      reason:
          'VibeHomeWorkbench must not be wrapped in _buildBlock/buildRemoteBlock '
          '(causes gray hover overlay that blocks remote/KVM updates & window drag).',
    );
  });
}
