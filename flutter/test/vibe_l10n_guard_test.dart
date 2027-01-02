import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _cjkPattern = RegExp(r'[\u4e00-\u9fff]');
final RegExp _identCharPattern = RegExp(r'[A-Za-z0-9_$]');

/// Strips `//` line comments and `/* ... */` block comments while preserving
/// string literals (including Dart raw strings `r'...'` / `r"..."`) and line
/// numbers so hardcoded CJK UI literals are caught accurately without false
/// positives on doc comments.
List<(int, String)> _findNonCommentCjkLines(String source) {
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
    // Detect Dart raw string prefix `r` not preceded by an identifier char.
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

  final hits = <(int, String)>[];
  final lines = out.toString().split('\n');
  for (var idx = 0; idx < lines.length; idx++) {
    final line = lines[idx];
    if (_cjkPattern.hasMatch(line)) {
      hits.add((idx + 1, line.trim()));
    }
  }
  return hits;
}

Directory _resolveLibDir() {
  final direct = Directory('lib');
  if (direct.existsSync()) return direct;
  final nested = Directory('flutter/lib');
  if (nested.existsSync()) return nested;
  throw StateError('Could not locate flutter/lib directory from ${Directory.current.path}');
}

void main() {
  group('VibeL10n static anti-regression guard', () {
    test('lexer handles Dart raw strings ending in backslash without quote flip', () {
      const sample = '''
const keys = [r'\\', r"\\"];
// 紧随原始字符串后的中文注释必须被忽略
const leaked = '未翻译字面量';
''';
      final hits = _findNonCommentCjkLines(sample);
      expect(hits.length, 1);
      expect(hits.single.$1, 3);
      expect(hits.single.$2, contains('未翻译字面量'));
    });

    test('no hardcoded CJK literals remain in flutter/lib outside common/vibe_l10n/', () {
      final libDir = _resolveLibDir();
      final violations = <String>[];

      final dartFiles = libDir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      final mobileVibeFiles = dartFiles.where((f) {
        final normalized = f.path.replaceAll('\\', '/');
        final fileName = normalized.split('/').last;
        return normalized.contains('/mobile/') && fileName.startsWith('vibe_');
      }).toList();
      expect(
        mobileVibeFiles.length,
        greaterThanOrEqualTo(20),
        reason:
            'Expected all flutter/lib/mobile/**/vibe_*.dart modules to be covered by CJK guard.',
      );

      for (final file in dartFiles) {
        final normalizedPath = file.path.replaceAll('\\', '/');
        if (normalizedPath.contains('/common/vibe_l10n/')) {
          continue;
        }
        final source = file.readAsStringSync();
        final hits = _findNonCommentCjkLines(source);
        for (final (lineNo, snippet) in hits) {
          violations.add('$normalizedPath:$lineNo -> $snippet');
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Found hardcoded CJK string literal(s) outside lib/common/vibe_l10n/:\n'
            '${violations.join('\n')}',
      );
    });

    test('English string tables contain zero stray CJK characters (except 简体中文 endonym)', () {
      final libDir = _resolveLibDir();
      const allowedEndonymLine = "String get settingsLangZhCn => '简体中文';";
      const tablePaths = [
        'common/vibe_l10n/vibe_strings_workbench.dart',
        'common/vibe_l10n/vibe_strings_remote.dart',
        'common/vibe_l10n/vibe_strings_kvm.dart',
        'common/vibe_l10n/vibe_strings_desk_sync.dart',
        'common/vibe_l10n/vibe_strings_tailscale.dart',
        'common/vibe_l10n/vibe_strings_ios.dart',
        'common/vibe_l10n/vibe_strings_android.dart',
      ];

      final violations = <String>[];
      for (final rel in tablePaths) {
        final file = File('${libDir.path}/$rel');
        expect(file.existsSync(), isTrue, reason: 'Missing $rel');
        final content = file.readAsStringSync();
        expect(
          content.contains('StringsZhCn implements'),
          isTrue,
          reason: 'Missing ZhCn mixin in $rel',
        );
        final enStart = content.indexOf('StringsEn implements');
        expect(enStart, greaterThan(-1), reason: 'Missing En mixin in $rel');

        final enSlice = content.substring(enStart);
        final hits = _findNonCommentCjkLines(enSlice);
        for (final (lineNo, snippet) in hits) {
          if (snippet == allowedEndonymLine) continue;
          violations.add('$rel (En +$lineNo) -> $snippet');
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Found stray CJK characters in English VibeStrings mixins:\n'
            '${violations.join('\n')}',
      );
    });

    test(
        'Android reverse copy guard: zero iOS / iPhone / iPad / Safari / TestFlight / RustDesk leakage',
        () {
      final libDir = _resolveLibDir();
      final forbiddenAndroidCopy = RegExp(
        r'\b(iOS|iPhone|iPad|Safari|TestFlight|RustDesk)\b',
        caseSensitive: false,
      );
      final stringLiteralPattern = RegExp(r"'([^'\\]*(?:\\.[^'\\]*)*)'");
      final violations = <String>[];

      // 1. `vibe_strings_android.dart`: ZERO forbidden tokens anywhere in string literals.
      final androidStringsFile =
          File('${libDir.path}/common/vibe_l10n/vibe_strings_android.dart');
      expect(androidStringsFile.existsSync(), isTrue);
      final androidLines = androidStringsFile.readAsLinesSync();
      for (var i = 0; i < androidLines.length; i++) {
        final line = androidLines[i];
        if (line.trimLeft().startsWith('//')) continue;
        for (final m in stringLiteralPattern.allMatches(line)) {
          final literal = m.group(1) ?? '';
          if (forbiddenAndroidCopy.hasMatch(literal)) {
            violations.add(
              'vibe_strings_android.dart:${i + 1} -> ${line.trim()}',
            );
          }
        }
      }

      // 2. Shared `vibe_strings_ios.dart`: ZERO forbidden tokens in any shared
      //    string literal (only the 2 strictly iOS-16-gated clipboard settings
      //    guide getters are exempt, and their `!isAndroid` gate is verified below).
      final iosStringsFile =
          File('${libDir.path}/common/vibe_l10n/vibe_strings_ios.dart');
      expect(iosStringsFile.existsSync(), isTrue);
      const iosOnlyExemptGetters = <String>{
        'iosCcClipboardSettingsTip',
        'iosCcClipboardOpenSettingsBtn',
      };
      final iosLines = iosStringsFile.readAsLinesSync();
      String? currentGetter;
      final getterDeclPattern = RegExp(r'\bString\s+get\s+([A-Za-z0-9_]+)\b');
      for (var i = 0; i < iosLines.length; i++) {
        final line = iosLines[i];
        if (line.trimLeft().startsWith('//')) continue;
        final declMatch = getterDeclPattern.firstMatch(line);
        if (declMatch != null) {
          currentGetter = declMatch.group(1);
        }
        if (iosOnlyExemptGetters.contains(currentGetter)) continue;
        for (final m in stringLiteralPattern.allMatches(line)) {
          final literal = m.group(1) ?? '';
          if (forbiddenAndroidCopy.hasMatch(literal)) {
            violations.add(
              'vibe_strings_ios.dart:${i + 1} ($currentGetter) -> ${line.trim()}',
            );
          }
        }
      }

      // Verify the 2 exempt iOS-only clipboard settings getters stay strictly
      // hidden on Android inside `vibe_ios_action_sheet.dart`.
      final actionSheetSrc = File(
        '${libDir.path}/mobile/widgets/vibe_ios_action_sheet.dart',
      ).readAsStringSync();
      expect(
        actionSheetSrc,
        contains('widget.showIosClipboardSettingsGuide ?? !isAndroid'),
        reason:
            'iOS-16-only clipboard settings guide must remain hidden on Android.',
      );

      // 3. Android native `res/values/strings.xml`: zero forbidden brand/platform leakage.
      final flutterRoot = libDir.parent;
      final androidStringsXml = File(
        '${flutterRoot.path}/android/app/src/main/res/values/strings.xml',
      );
      expect(androidStringsXml.existsSync(), isTrue);
      final xmlContent = androidStringsXml.readAsStringSync();
      if (forbiddenAndroidCopy.hasMatch(xmlContent)) {
        violations.add(
          'android/app/src/main/res/values/strings.xml contains forbidden platform/brand token',
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Android reverse copy guard detected cross-platform or legacy brand leakage:\n'
            '${violations.join('\n')}',
      );
    });
  });
}
