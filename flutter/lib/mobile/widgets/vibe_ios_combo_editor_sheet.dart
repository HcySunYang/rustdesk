import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const int kVibeIosMaxCustomCombos = 24;
const int kVibeIosMaxComboLabelLength = 16;

/// Supported modifier keys for iOS remote Mac dev shortcut combos.
enum VibeIosComboModifier {
  command('cmd', '⌘'),
  alt('alt', '⌥'),
  ctrl('ctrl', '⌃'),
  shift('shift', '⇧');

  const VibeIosComboModifier(this.wireName, this.symbol);

  final String wireName;
  final String symbol;

  static VibeIosComboModifier? tryParse(String raw) {
    final normalized = raw.trim().toLowerCase();
    for (final m in values) {
      if (m.wireName == normalized) return m;
    }
    if (normalized == 'command' || normalized == 'meta') return command;
    if (normalized == 'opt' || normalized == 'option') return alt;
    if (normalized == 'control') return ctrl;
    return null;
  }
}

/// Canonical order for displaying and deduplicating modifier keys on macOS.
const List<VibeIosComboModifier> kVibeIosModifierCanonicalOrder = [
  VibeIosComboModifier.ctrl,
  VibeIosComboModifier.alt,
  VibeIosComboModifier.shift,
  VibeIosComboModifier.command,
];

/// Primary key definition validated against Rust `KEY_MAP` / single-char
/// `sessionInputKey`.
@immutable
class VibeIosComboPrimaryKeyOption {
  const VibeIosComboPrimaryKeyOption({
    required this.keyCode,
    required this.displayLabel,
  });

  final String keyCode;
  final String displayLabel;
}

final List<VibeIosComboPrimaryKeyOption> kVibeIosAllowedComboKeyOptions =
    List<VibeIosComboPrimaryKeyOption>.unmodifiable([
  for (var code = 97; code <= 122; code++)
    VibeIosComboPrimaryKeyOption(
      keyCode: String.fromCharCode(code),
      displayLabel: String.fromCharCode(code).toUpperCase(),
    ),
  for (var d = 0; d <= 9; d++)
    VibeIosComboPrimaryKeyOption(keyCode: '$d', displayLabel: '$d'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_ESCAPE', displayLabel: 'Esc'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_TAB', displayLabel: '⇥'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_RETURN', displayLabel: '↵'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_SPACE', displayLabel: 'Space'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_BACK', displayLabel: '⌫'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_DELETE', displayLabel: 'Del'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_LEFT', displayLabel: '←'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_UP', displayLabel: '↑'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_DOWN', displayLabel: '↓'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_RIGHT', displayLabel: '→'),
  for (var fn = 1; fn <= 12; fn++)
    VibeIosComboPrimaryKeyOption(keyCode: 'VK_F$fn', displayLabel: 'F$fn'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_SLASH', displayLabel: '/'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_LBRACKET', displayLabel: '['),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_RBRACKET', displayLabel: ']'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_MINUS', displayLabel: '-'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_PLUS', displayLabel: '='),
  const VibeIosComboPrimaryKeyOption(keyCode: '`', displayLabel: '`'),
  const VibeIosComboPrimaryKeyOption(keyCode: '.', displayLabel: '.'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_COMMA', displayLabel: ','),
  const VibeIosComboPrimaryKeyOption(
    keyCode: 'VK_SEMICOLON',
    displayLabel: ';',
  ),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_QUOTE', displayLabel: "'"),
  const VibeIosComboPrimaryKeyOption(
    keyCode: 'VK_BACKSLASH',
    displayLabel: r'\',
  ),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_HOME', displayLabel: 'Home'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_END', displayLabel: 'End'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_PRIOR', displayLabel: 'PgUp'),
  const VibeIosComboPrimaryKeyOption(keyCode: 'VK_NEXT', displayLabel: 'PgDn'),
  const VibeIosComboPrimaryKeyOption(
    keyCode: 'VK_CAPITAL',
    displayLabel: 'Caps',
  ),
]);

final Map<String, VibeIosComboPrimaryKeyOption> _allowedComboKeysByCode = {
  for (final opt in kVibeIosAllowedComboKeyOptions) opt.keyCode: opt,
};

bool isVibeIosAllowedComboKeyCode(String keyCode) =>
    _allowedComboKeysByCode.containsKey(keyCode);

String vibeIosComboKeyDisplayLabel(String keyCode) =>
    _allowedComboKeysByCode[keyCode]?.displayLabel ?? keyCode;

/// Represents a preset or user-defined developer keyboard shortcut for iOS
/// remote Mac sessions.
@immutable
class VibeIosDevCombo {
  const VibeIosDevCombo({
    required this.id,
    required this.label,
    required this.modifiers,
    required this.keyCode,
    this.isCustom = false,
  });

  final String id;
  final String label;
  final List<VibeIosComboModifier> modifiers;
  final String keyCode;
  final bool isCustom;

  int get totalKeyCount => modifiers.length + 1;

  bool get hasCommand => modifiers.contains(VibeIosComboModifier.command);
  bool get hasAlt => modifiers.contains(VibeIosComboModifier.alt);
  bool get hasCtrl => modifiers.contains(VibeIosComboModifier.ctrl);
  bool get hasShift => modifiers.contains(VibeIosComboModifier.shift);

  /// Canonical deduplication key based on sorted modifiers + primary key.
  String get signature {
    final ordered = canonicalizeModifiers(modifiers);
    final modPart = ordered.map((m) => m.wireName).join('+');
    return modPart.isEmpty ? keyCode : '$modPart+$keyCode';
  }

  /// Auto-generated compact display label such as `⌘⇧P` or `⌘⌥I`.
  static String buildAutoLabel(
    Iterable<VibeIosComboModifier> modifiers,
    String keyCode,
  ) {
    final ordered = canonicalizeModifiers(modifiers);
    final prefix = ordered.map((m) => m.symbol).join();
    return '$prefix${vibeIosComboKeyDisplayLabel(keyCode)}';
  }

  static List<VibeIosComboModifier> canonicalizeModifiers(
    Iterable<VibeIosComboModifier> raw,
  ) {
    final unique = raw.toSet();
    return [
      for (final m in kVibeIosModifierCanonicalOrder)
        if (unique.contains(m)) m,
    ];
  }

  /// Custom combos must contain 2–4 total keys (1–3 modifiers + 1 primary key)
  /// with a valid allowlisted keyCode and non-empty label.
  bool get isValidCustomCombo {
    final trimmed = label.trim();
    if (trimmed.isEmpty || trimmed.length > kVibeIosMaxComboLabelLength) {
      return false;
    }
    if (!isVibeIosAllowedComboKeyCode(keyCode)) return false;
    final ordered = canonicalizeModifiers(modifiers);
    final count = ordered.length + 1;
    return count >= 2 && count <= 4;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label.trim(),
        'modifiers': canonicalizeModifiers(modifiers)
            .map((m) => m.wireName)
            .toList(growable: false),
        'keyCode': keyCode,
      };

  static VibeIosDevCombo? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final keyCodeRaw = raw['keyCode']?.toString().trim() ?? '';
    final normalizedKeyCode =
        keyCodeRaw.length == 1 ? keyCodeRaw.toLowerCase() : keyCodeRaw;
    if (!isVibeIosAllowedComboKeyCode(normalizedKeyCode)) return null;

    final rawMods = raw['modifiers'];
    if (rawMods is! List) return null;
    final parsedMods = <VibeIosComboModifier>[];
    for (final item in rawMods) {
      final parsed = VibeIosComboModifier.tryParse(item?.toString() ?? '');
      if (parsed == null) return null;
      if (!parsedMods.contains(parsed)) {
        parsedMods.add(parsed);
      }
    }
    final orderedMods = canonicalizeModifiers(parsedMods);
    final rawLabel = (raw['label']?.toString() ?? '').trim();
    final effectiveLabel = rawLabel.isNotEmpty
        ? (rawLabel.length > kVibeIosMaxComboLabelLength
            ? rawLabel.substring(0, kVibeIosMaxComboLabelLength)
            : rawLabel)
        : buildAutoLabel(orderedMods, normalizedKeyCode);

    final idRaw = (raw['id']?.toString() ?? '').trim();
    final combo = VibeIosDevCombo(
      id: idRaw.isNotEmpty
          ? idRaw
          : 'custom_${orderedMods.map((m) => m.wireName).join('_')}_$normalizedKeyCode',
      label: effectiveLabel,
      modifiers: orderedMods,
      keyCode: normalizedKeyCode,
      isCustom: true,
    );
    return combo.isValidCustomCombo ? combo : null;
  }
}

/// Built-in preset Vibe Coding shortcuts matching Figma `P03` & `outline.md`.
const List<VibeIosDevCombo> kVibeIosDefaultDevCombos = [
  VibeIosDevCombo(
    id: 'preset_esc',
    label: 'Esc',
    modifiers: [],
    keyCode: 'VK_ESCAPE',
  ),
  VibeIosDevCombo(
    id: 'preset_tab',
    label: 'Tab',
    modifiers: [],
    keyCode: 'VK_TAB',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_l',
    label: '⌘L',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'l',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_k',
    label: '⌘K',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'k',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_r',
    label: '⌘R',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'r',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_opt_i',
    label: '⌘⌥I',
    modifiers: [VibeIosComboModifier.alt, VibeIosComboModifier.command],
    keyCode: 'i',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_tab',
    label: '⌘⇥',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'VK_TAB',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_c',
    label: '⌘C',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'c',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_v',
    label: '⌘V',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'v',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_z',
    label: '⌘Z',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 'z',
  ),
  VibeIosDevCombo(
    id: 'preset_cmd_s',
    label: '⌘S',
    modifiers: [VibeIosComboModifier.command],
    keyCode: 's',
  ),
  VibeIosDevCombo(
    id: 'preset_left',
    label: '←',
    modifiers: [],
    keyCode: 'VK_LEFT',
  ),
  VibeIosDevCombo(
    id: 'preset_up',
    label: '↑',
    modifiers: [],
    keyCode: 'VK_UP',
  ),
  VibeIosDevCombo(
    id: 'preset_down',
    label: '↓',
    modifiers: [],
    keyCode: 'VK_DOWN',
  ),
  VibeIosDevCombo(
    id: 'preset_right',
    label: '→',
    modifiers: [],
    keyCode: 'VK_RIGHT',
  ),
];

/// Encodes validated custom combos to compact JSON for
/// `kOptionVibeIosCustomCombosJson`.
String encodeVibeIosCustomCombosJson(List<VibeIosDevCombo> combos) {
  final valid = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final combo in combos) {
    if (!combo.isValidCustomCombo) continue;
    if (!seen.add(combo.signature)) continue;
    valid.add(combo.toJson());
    if (valid.length >= kVibeIosMaxCustomCombos) break;
  }
  if (valid.isEmpty) return '';
  return jsonEncode(valid);
}

/// Decodes custom combos from JSON, silently skipping malformed entries and
/// capping to [kVibeIosMaxCustomCombos].
List<VibeIosDevCombo> decodeVibeIosCustomCombosJson(String rawJson) {
  final trimmed = rawJson.trim();
  if (trimmed.isEmpty) return const <VibeIosDevCombo>[];
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return const <VibeIosDevCombo>[];
    final result = <VibeIosDevCombo>[];
    final seen = <String>{};
    for (final entry in decoded) {
      final parsed = VibeIosDevCombo.tryFromJson(entry);
      if (parsed == null) continue;
      if (!seen.add(parsed.signature)) continue;
      result.add(parsed);
      if (result.length >= kVibeIosMaxCustomCombos) break;
    }
    return List<VibeIosDevCombo>.unmodifiable(result);
  } catch (_) {
    return const <VibeIosDevCombo>[];
  }
}

/// Local storage helper for `vibe-ios-custom-combos-json`.
class VibeIosCustomCombosPreference {
  const VibeIosCustomCombosPreference._();

  static List<VibeIosDevCombo> load({
    String Function(String key)? readLocalOption,
  }) {
    try {
      final raw = readLocalOption != null
          ? readLocalOption(kOptionVibeIosCustomCombosJson)
          : bind.mainGetLocalOption(key: kOptionVibeIosCustomCombosJson);
      return decodeVibeIosCustomCombosJson(raw);
    } catch (_) {
      return const <VibeIosDevCombo>[];
    }
  }

  static Future<void> save(
    List<VibeIosDevCombo> combos, {
    Future<void> Function(String key, String value)? writeLocalOption,
  }) async {
    final encoded = encodeVibeIosCustomCombosJson(combos);
    try {
      if (writeLocalOption != null) {
        await writeLocalOption(kOptionVibeIosCustomCombosJson, encoded);
      } else {
        await bind.mainSetLocalOption(
          key: kOptionVibeIosCustomCombosJson,
          value: encoded,
        );
      }
    } catch (_) {}
  }
}

/// Visual 2–4 key custom developer shortcut editor sheet (zero `BackdropFilter`,
/// 100% `VibeL10n` bilingual, adaptive iPhone Bottom Sheet / iPad right panel).
class VibeIosComboEditorSheet extends StatefulWidget {
  const VibeIosComboEditorSheet({
    super.key,
    required this.customCombos,
    required this.onCombosChanged,
    required this.onClose,
    this.onToast,
  });

  final List<VibeIosDevCombo> customCombos;
  final ValueChanged<List<VibeIosDevCombo>> onCombosChanged;
  final VoidCallback onClose;
  final ValueChanged<String>? onToast;

  static const Key sheetKey = Key('vibe_ios_combo_editor_sheet');
  static const Key closeButtonKey = Key('vibe_ios_combo_editor_close');
  static const Key nameFieldKey = Key('vibe_ios_combo_editor_name');
  static const Key addButtonKey = Key('vibe_ios_combo_editor_add');
  static const Key resetButtonKey = Key('vibe_ios_combo_editor_reset');
  static const Key validationBannerKey =
      Key('vibe_ios_combo_editor_validation');

  static Key modifierChipKey(VibeIosComboModifier mod) =>
      Key('vibe_ios_combo_mod_${mod.wireName}');
  static Key primaryKeyChipKey(String keyCode) =>
      Key('vibe_ios_combo_key_$keyCode');
  static Key deleteCustomKey(String id) => Key('vibe_ios_combo_del_$id');
  static Key moveUpCustomKey(String id) => Key('vibe_ios_combo_up_$id');

  @override
  State<VibeIosComboEditorSheet> createState() =>
      _VibeIosComboEditorSheetState();
}

class _VibeIosComboEditorSheetState extends State<VibeIosComboEditorSheet> {
  final TextEditingController _nameController = TextEditingController();
  final Set<VibeIosComboModifier> _selectedModifiers = {
    VibeIosComboModifier.command,
  };
  String _selectedKeyCode = 'p';
  String? _validationError;
  late List<VibeIosDevCombo> _workingList;

  @override
  void initState() {
    super.initState();
    _workingList = List<VibeIosDevCombo>.of(widget.customCombos);
  }

  @override
  void didUpdateWidget(covariant VibeIosComboEditorSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.customCombos != widget.customCombos) {
      _workingList = List<VibeIosDevCombo>.of(widget.customCombos);
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _toggleModifier(VibeIosComboModifier mod) {
    setState(() {
      _validationError = null;
      if (_selectedModifiers.contains(mod)) {
        _selectedModifiers.remove(mod);
      } else if (_selectedModifiers.length < 3) {
        _selectedModifiers.add(mod);
      }
    });
  }

  void _handleAddCombo(VibeStrings l10n) {
    final orderedMods =
        VibeIosDevCombo.canonicalizeModifiers(_selectedModifiers);
    final totalKeys = orderedMods.length + 1;
    if (totalKeys < 2 || totalKeys > 4) {
      setState(() => _validationError = l10n.iosComboEditorValidationKeyCount);
      return;
    }
    if (_workingList.length >= kVibeIosMaxCustomCombos) {
      setState(() => _validationError = l10n.iosComboEditorValidationLimit);
      return;
    }

    final customName = _nameController.text.trim();
    final effectiveLabel = customName.isNotEmpty
        ? (customName.length > kVibeIosMaxComboLabelLength
            ? customName.substring(0, kVibeIosMaxComboLabelLength)
            : customName)
        : VibeIosDevCombo.buildAutoLabel(orderedMods, _selectedKeyCode);

    final candidate = VibeIosDevCombo(
      id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
      label: effectiveLabel,
      modifiers: orderedMods,
      keyCode: _selectedKeyCode,
      isCustom: true,
    );

    final existingSignatures = <String>{
      for (final c in kVibeIosDefaultDevCombos) c.signature,
      for (final c in _workingList) c.signature,
    };
    if (existingSignatures.contains(candidate.signature)) {
      setState(() => _validationError = l10n.iosComboEditorValidationDuplicate);
      return;
    }

    final updated = List<VibeIosDevCombo>.of(_workingList)..add(candidate);
    setState(() {
      _workingList = updated;
      _validationError = null;
      _nameController.clear();
    });
    widget.onCombosChanged(List<VibeIosDevCombo>.unmodifiable(updated));
    widget.onToast?.call(l10n.iosComboEditorAddedToast(candidate.label));
  }

  void _handleDeleteCombo(String id) {
    final updated = _workingList.where((c) => c.id != id).toList();
    setState(() {
      _workingList = updated;
      _validationError = null;
    });
    widget.onCombosChanged(List<VibeIosDevCombo>.unmodifiable(updated));
  }

  void _handleMoveUp(int index) {
    if (index <= 0 || index >= _workingList.length) return;
    final updated = List<VibeIosDevCombo>.of(_workingList);
    final item = updated.removeAt(index);
    updated.insert(index - 1, item);
    setState(() => _workingList = updated);
    widget.onCombosChanged(List<VibeIosDevCombo>.unmodifiable(updated));
  }

  void _handleResetDefaults(VibeStrings l10n) {
    setState(() {
      _workingList = <VibeIosDevCombo>[];
      _validationError = null;
    });
    widget.onCombosChanged(const <VibeIosDevCombo>[]);
    widget.onToast?.call(l10n.iosComboEditorResetToast);
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final media = MediaQuery.of(context);
    final isIpadLayout = media.size.width >= 700;

    final panelBg = glass.isDark
        ? const Color.fromRGBO(14, 20, 34, 0.96)
        : const Color.fromRGBO(248, 251, 255, 0.97);
    final cardBg = glass.isDark
        ? const Color.fromRGBO(24, 33, 52, 0.92)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final borderColor =
        glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter;

    final previewLabel = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : VibeIosDevCombo.buildAutoLabel(_selectedModifiers, _selectedKeyCode);

    final panel = Material(
      color: Colors.transparent,
      child: Container(
        key: VibeIosComboEditorSheet.sheetKey,
        width: isIpadLayout ? 390 : double.infinity,
        constraints: BoxConstraints(
          maxHeight: isIpadLayout
              ? media.size.height - media.padding.top - media.padding.bottom - 24
              : media.size.height * 0.86,
        ),
        decoration: BoxDecoration(
          color: panelBg,
          borderRadius: isIpadLayout
              ? BorderRadius.circular(22)
              : const BorderRadius.vertical(top: Radius.circular(22)),
          border: Border.all(color: borderColor, width: 1.1),
          boxShadow: [
            BoxShadow(
              color: glass.glassShadow,
              blurRadius: 24,
              offset: const Offset(0, -6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isIpadLayout)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: glass.textMuted.withAlpha(110),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
              child: Row(
                children: [
                  Icon(
                    Icons.keyboard_command_key_rounded,
                    size: 19,
                    color: glass.brandOrbitStart,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.iosComboEditorTitle,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: glass.textPrimary,
                          ),
                        ),
                        Text(
                          l10n.iosComboEditorSubtitle,
                          style: TextStyle(
                            fontSize: 11,
                            color: glass.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    key: VibeIosComboEditorSheet.closeButtonKey,
                    onTap: widget.onClose,
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.close_rounded,
                          size: 19,
                          color: glass.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: glass.divider),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  14,
                  12,
                  14,
                  16 + media.viewInsets.bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: glass.divider),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l10n.iosComboEditorNameLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            key: VibeIosComboEditorSheet.nameFieldKey,
                            controller: _nameController,
                            maxLength: kVibeIosMaxComboLabelLength,
                            onChanged: (_) => setState(() {}),
                            style: TextStyle(
                              fontSize: 13.5,
                              color: glass.textPrimary,
                            ),
                            decoration: InputDecoration(
                              counterText: '',
                              isDense: true,
                              hintText: l10n.iosComboEditorNameHint,
                              hintStyle: TextStyle(
                                fontSize: 13,
                                color: glass.textMuted,
                              ),
                              filled: true,
                              fillColor: glass.isDark
                                  ? const Color.fromRGBO(255, 255, 255, 0.05)
                                  : const Color.fromRGBO(15, 23, 42, 0.04),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: glass.divider),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: glass.divider),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(
                                  color: glass.brandOrbitStart,
                                  width: 1.3,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            l10n.iosComboEditorModifiersLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final mod in kVibeIosModifierCanonicalOrder)
                                _buildSelectableChip(
                                  key: VibeIosComboEditorSheet.modifierChipKey(
                                    mod,
                                  ),
                                  glass: glass,
                                  label:
                                      '${mod.symbol} ${mod.wireName.toUpperCase()}',
                                  selected: _selectedModifiers.contains(mod),
                                  onTap: () => _toggleModifier(mod),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            l10n.iosComboEditorPrimaryKeyLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 116,
                            child: SingleChildScrollView(
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final opt
                                      in kVibeIosAllowedComboKeyOptions)
                                    _buildSelectableChip(
                                      key: VibeIosComboEditorSheet
                                          .primaryKeyChipKey(opt.keyCode),
                                      glass: glass,
                                      label: opt.displayLabel,
                                      selected: _selectedKeyCode == opt.keyCode,
                                      compact: true,
                                      onTap: () => setState(() {
                                        _selectedKeyCode = opt.keyCode;
                                        _validationError = null;
                                      }),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (_validationError != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              _validationError!,
                              key: VibeIosComboEditorSheet.validationBannerKey,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: glass.coral,
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: glass.brandSoft,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color:
                                        glass.brandOrbitStart.withAlpha(110),
                                  ),
                                ),
                                child: Text(
                                  previewLabel,
                                  style: glass.monoStyle(
                                    fontSize: 12.5,
                                    color: glass.brandOrbitStart,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: InkWell(
                                  key: VibeIosComboEditorSheet.addButtonKey,
                                  onTap: () => _handleAddCombo(l10n),
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    height: 44,
                                    decoration: BoxDecoration(
                                      gradient: glass.primaryCtaGradient,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      l10n.iosComboEditorAddBtn,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: glass.primaryCtaFg,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.iosComboEditorSavedSection,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: glass.textSecondary,
                            ),
                          ),
                        ),
                        if (_workingList.isNotEmpty)
                          InkWell(
                            key: VibeIosComboEditorSheet.resetButtonKey,
                            onTap: () => _handleResetDefaults(l10n),
                            borderRadius: BorderRadius.circular(10),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: 44,
                                minWidth: 44,
                              ),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  child: Text(
                                    l10n.iosComboEditorResetBtn,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: glass.coral,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (_workingList.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(color: glass.divider),
                        ),
                        child: Text(
                          l10n.iosComboEditorEmptySaved,
                          style: TextStyle(
                            fontSize: 12,
                            color: glass.textMuted,
                          ),
                        ),
                      )
                    else
                      Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: glass.divider),
                        ),
                        child: Column(
                          children: [
                            for (var i = 0; i < _workingList.length; i++) ...[
                              if (i > 0) Divider(height: 1, color: glass.divider),
                              _buildSavedComboRow(
                                glass: glass,
                                combo: _workingList[i],
                                index: i,
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (isIpadLayout) {
      return SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: panel,
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: panel,
      ),
    );
  }

  Widget _buildSelectableChip({
    required Key key,
    required VibeGlassTheme glass,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool compact = false,
  }) {
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: compact ? 44 : 64,
          minHeight: 44,
        ),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 11),
          decoration: BoxDecoration(
            color: selected
                ? glass.brandSoft
                : (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.05)
                    : const Color.fromRGBO(15, 23, 42, 0.04)),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? glass.brandOrbitStart.withAlpha(160)
                  : glass.divider,
              width: selected ? 1.2 : 1.0,
            ),
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Text(
              label,
              style: glass.monoStyle(
                fontSize: 12,
                color: selected ? glass.brandOrbitStart : glass.textPrimary,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSavedComboRow({
    required VibeGlassTheme glass,
    required VibeIosDevCombo combo,
    required int index,
  }) {
    final autoSig = VibeIosDevCombo.buildAutoLabel(
      combo.modifiers,
      combo.keyCode,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              combo.label,
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              autoSig,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11.5,
                color: glass.textSecondary,
              ),
            ),
          ),
          if (index > 0)
            InkWell(
              key: VibeIosComboEditorSheet.moveUpCustomKey(combo.id),
              onTap: () => _handleMoveUp(index),
              borderRadius: BorderRadius.circular(999),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Icon(
                  Icons.arrow_upward_rounded,
                  size: 17,
                  color: glass.textSecondary,
                ),
              ),
            ),
          InkWell(
            key: VibeIosComboEditorSheet.deleteCustomKey(combo.id),
            onTap: () => _handleDeleteCombo(combo.id),
            borderRadius: BorderRadius.circular(999),
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(
                Icons.delete_outline_rounded,
                size: 18,
                color: glass.coral,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Phase 2B Unified Quick Shortcut Action System (IOS-12 · P13)
// ---------------------------------------------------------------------------

const int kVibeIosMaxQuickActions = 24;
const int kVibeIosMaxQuickActionLabelLength = 12;
const int kVibeIosMaxQuickActionSnippetLength = 64;
const int kVibeIosMinQuickActionRepeat = 1;
const int kVibeIosMaxQuickActionRepeat = 10;
const Duration kVibeIosQuickActionRepeatInterval = Duration(milliseconds: 20);

/// Mode of a unified quick-shortcut action button.
enum VibeIosQuickActionKind {
  combo('combo'),
  snippet('snippet');

  const VibeIosQuickActionKind(this.wireValue);

  final String wireValue;

  static VibeIosQuickActionKind parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'snippet') {
      return VibeIosQuickActionKind.snippet;
    }
    return VibeIosQuickActionKind.combo;
  }
}

/// Optional trailing key sent after a `snippet` quick action.
enum VibeIosSnippetSuffix {
  none('none'),
  enter('enter'),
  shiftEnter('shift_enter');

  const VibeIosSnippetSuffix(this.wireValue);

  final String wireValue;

  static VibeIosSnippetSuffix parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'enter') return VibeIosSnippetSuffix.enter;
    if (normalized == 'shift_enter' || normalized == 'shiftenter') {
      return VibeIosSnippetSuffix.shiftEnter;
    }
    return VibeIosSnippetSuffix.none;
  }
}

/// Unified configurable quick shortcut action supporting both:
/// - `combo`: 0-3 modifiers + 1 allowlisted primary key + `repeatCount` 1..10
/// - `snippet`: 1-64 char Unicode/symbol string + optional `none`/`↵`/`⇧↵`
@immutable
class VibeIosQuickAction {
  const VibeIosQuickAction({
    required this.id,
    required this.label,
    required this.kind,
    this.modifiers = const <VibeIosComboModifier>[],
    this.keyCode = 'VK_RETURN',
    this.repeatCount = 1,
    this.snippetText = '',
    this.suffix = VibeIosSnippetSuffix.none,
    this.enabled = true,
  });

  final String id;
  final String label;
  final VibeIosQuickActionKind kind;
  final List<VibeIosComboModifier> modifiers;
  final String keyCode;
  final int repeatCount;
  final String snippetText;
  final VibeIosSnippetSuffix suffix;
  final bool enabled;

  bool get hasCommand => modifiers.contains(VibeIosComboModifier.command);
  bool get hasAlt => modifiers.contains(VibeIosComboModifier.alt);
  bool get hasCtrl => modifiers.contains(VibeIosComboModifier.ctrl);
  bool get hasShift => modifiers.contains(VibeIosComboModifier.shift);

  /// Compact auto-derived badge text (`⌘C`, `⇧↵`, `3× -`, `↵`, `⇧↵`, or `''`).
  String get subLabel {
    if (kind == VibeIosQuickActionKind.combo) {
      final keyPart = VibeIosDevCombo.buildAutoLabel(modifiers, keyCode);
      if (repeatCount > 1) {
        return '$repeatCount× $keyPart';
      }
      return keyPart;
    }
    switch (suffix) {
      case VibeIosSnippetSuffix.none:
        return '';
      case VibeIosSnippetSuffix.enter:
        return '↵';
      case VibeIosSnippetSuffix.shiftEnter:
        return '⇧↵';
    }
  }

  /// Canonical signature for combo deduplication during v1 migration.
  String? get comboSignature {
    if (kind != VibeIosQuickActionKind.combo) return null;
    final ordered = VibeIosDevCombo.canonicalizeModifiers(modifiers);
    final modPart = ordered.map((m) => m.wireName).join('+');
    final base = modPart.isEmpty ? keyCode : '$modPart+$keyCode';
    return repeatCount > 1 ? '$base#$repeatCount' : base;
  }

  bool get isValid {
    final trimmedLabel = label.trim();
    if (trimmedLabel.isEmpty ||
        trimmedLabel.length > kVibeIosMaxQuickActionLabelLength) {
      return false;
    }
    if (kind == VibeIosQuickActionKind.combo) {
      final ordered = VibeIosDevCombo.canonicalizeModifiers(modifiers);
      return ordered.length <= 3 &&
          isVibeIosAllowedComboKeyCode(keyCode) &&
          repeatCount >= kVibeIosMinQuickActionRepeat &&
          repeatCount <= kVibeIosMaxQuickActionRepeat;
    }
    return snippetText.isNotEmpty &&
        snippetText.length <= kVibeIosMaxQuickActionSnippetLength;
  }

  static String buildAutoLabel({
    required VibeIosQuickActionKind kind,
    Iterable<VibeIosComboModifier> modifiers = const <VibeIosComboModifier>[],
    String keyCode = 'VK_RETURN',
    int repeatCount = 1,
    String snippetText = '',
  }) {
    if (kind == VibeIosQuickActionKind.combo) {
      final base = VibeIosDevCombo.buildAutoLabel(modifiers, keyCode);
      final raw = repeatCount > 1 ? '$repeatCount× $base' : base;
      return raw.length > kVibeIosMaxQuickActionLabelLength
          ? raw.substring(0, kVibeIosMaxQuickActionLabelLength)
          : raw;
    }
    final cleaned = snippetText.replaceAll('\n', ' ').trim();
    final source = cleaned.isNotEmpty ? cleaned : 'Space';
    return source.length > kVibeIosMaxQuickActionLabelLength
        ? source.substring(0, kVibeIosMaxQuickActionLabelLength)
        : source;
  }

  String formatSummary(VibeStrings l10n) {
    if (kind == VibeIosQuickActionKind.combo) {
      final keyPart = VibeIosDevCombo.buildAutoLabel(modifiers, keyCode);
      if (repeatCount > 1) {
        return l10n.iosShortcutSummaryRepeat(repeatCount, keyPart);
      }
      return keyPart;
    }
    final compactSnippet = snippetText.replaceAll('\n', r'\n');
    switch (suffix) {
      case VibeIosSnippetSuffix.none:
        return l10n.iosShortcutSummarySnippet(compactSnippet);
      case VibeIosSnippetSuffix.enter:
        return l10n.iosShortcutSummarySnippetWithSuffix(compactSnippet, '↵');
      case VibeIosSnippetSuffix.shiftEnter:
        return l10n.iosShortcutSummarySnippetWithSuffix(compactSnippet, '⇧↵');
    }
  }

  VibeIosQuickAction copyWith({
    String? id,
    String? label,
    VibeIosQuickActionKind? kind,
    List<VibeIosComboModifier>? modifiers,
    String? keyCode,
    int? repeatCount,
    String? snippetText,
    VibeIosSnippetSuffix? suffix,
    bool? enabled,
  }) {
    return VibeIosQuickAction(
      id: id ?? this.id,
      label: label ?? this.label,
      kind: kind ?? this.kind,
      modifiers: modifiers ?? this.modifiers,
      keyCode: keyCode ?? this.keyCode,
      repeatCount: repeatCount ?? this.repeatCount,
      snippetText: snippetText ?? this.snippetText,
      suffix: suffix ?? this.suffix,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() {
    if (kind == VibeIosQuickActionKind.snippet) {
      return <String, dynamic>{
        'id': id,
        'label': label.trim(),
        'kind': kind.wireValue,
        'snippetText': snippetText,
        'suffix': suffix.wireValue,
        'enabled': enabled,
      };
    }
    return <String, dynamic>{
      'id': id,
      'label': label.trim(),
      'kind': kind.wireValue,
      'modifiers': VibeIosDevCombo.canonicalizeModifiers(modifiers)
          .map((m) => m.wireName)
          .toList(growable: false),
      'keyCode': keyCode,
      'repeatCount': repeatCount.clamp(
        kVibeIosMinQuickActionRepeat,
        kVibeIosMaxQuickActionRepeat,
      ),
      'enabled': enabled,
    };
  }

  static VibeIosQuickAction? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final kind = VibeIosQuickActionKind.parse(raw['kind']?.toString());
    final enabled = raw['enabled'] is bool ? raw['enabled'] as bool : true;
    final rawId = (raw['id']?.toString() ?? '').trim();

    if (kind == VibeIosQuickActionKind.snippet) {
      final snippetText = raw['snippetText']?.toString() ?? '';
      if (snippetText.isEmpty ||
          snippetText.length > kVibeIosMaxQuickActionSnippetLength) {
        return null;
      }
      final suffix = VibeIosSnippetSuffix.parse(raw['suffix']?.toString());
      final rawLabel = (raw['label']?.toString() ?? '').trim();
      final effectiveLabel = rawLabel.isNotEmpty
          ? (rawLabel.length > kVibeIosMaxQuickActionLabelLength
              ? rawLabel.substring(0, kVibeIosMaxQuickActionLabelLength)
              : rawLabel)
          : buildAutoLabel(kind: kind, snippetText: snippetText);
      final action = VibeIosQuickAction(
        id: rawId.isNotEmpty ? rawId : 'qa_snip_${snippetText.hashCode}',
        label: effectiveLabel,
        kind: kind,
        snippetText: snippetText,
        suffix: suffix,
        enabled: enabled,
      );
      return action.isValid ? action : null;
    }

    final keyCodeRaw = (raw['keyCode']?.toString() ?? '').trim();
    final normalizedKeyCode =
        keyCodeRaw.length == 1 ? keyCodeRaw.toLowerCase() : keyCodeRaw;
    if (!isVibeIosAllowedComboKeyCode(normalizedKeyCode)) return null;

    final rawMods = raw['modifiers'];
    final parsedMods = <VibeIosComboModifier>[];
    if (rawMods is List) {
      for (final item in rawMods) {
        final parsed = VibeIosComboModifier.tryParse(item?.toString() ?? '');
        if (parsed == null) return null;
        if (!parsedMods.contains(parsed)) {
          parsedMods.add(parsed);
        }
      }
    }
    final orderedMods = VibeIosDevCombo.canonicalizeModifiers(parsedMods);
    if (orderedMods.length > 3) return null;

    final repeatRaw = raw['repeatCount'];
    final parsedRepeat = repeatRaw is num
        ? repeatRaw.toInt()
        : (int.tryParse(repeatRaw?.toString() ?? '') ?? 1);
    final repeatCount = parsedRepeat.clamp(
      kVibeIosMinQuickActionRepeat,
      kVibeIosMaxQuickActionRepeat,
    );

    final rawLabel = (raw['label']?.toString() ?? '').trim();
    final effectiveLabel = rawLabel.isNotEmpty
        ? (rawLabel.length > kVibeIosMaxQuickActionLabelLength
            ? rawLabel.substring(0, kVibeIosMaxQuickActionLabelLength)
            : rawLabel)
        : buildAutoLabel(
            kind: kind,
            modifiers: orderedMods,
            keyCode: normalizedKeyCode,
            repeatCount: repeatCount,
          );

    final action = VibeIosQuickAction(
      id: rawId.isNotEmpty
          ? rawId
          : 'qa_combo_${orderedMods.map((m) => m.wireName).join('_')}_${normalizedKeyCode}_$repeatCount',
      label: effectiveLabel,
      kind: kind,
      modifiers: orderedMods,
      keyCode: normalizedKeyCode,
      repeatCount: repeatCount,
      enabled: enabled,
    );
    return action.isValid ? action : null;
  }
}

/// Out-of-the-box 8 default quick shortcut actions (`P13` §3.4 B).
List<VibeIosQuickAction> buildDefaultVibeIosQuickActions(VibeStrings l10n) {
  return List<VibeIosQuickAction>.unmodifiable([
    VibeIosQuickAction(
      id: 'default_copy',
      label: l10n.iosShortcutActionCopy,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'c',
    ),
    VibeIosQuickAction(
      id: 'default_paste',
      label: l10n.iosShortcutActionPaste,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'v',
    ),
    VibeIosQuickAction(
      id: 'default_newline',
      label: l10n.iosShortcutActionNewline,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.shift],
      keyCode: 'VK_RETURN',
    ),
    const VibeIosQuickAction(
      id: 'default_divider',
      label: '---',
      kind: VibeIosQuickActionKind.combo,
      modifiers: <VibeIosComboModifier>[],
      keyCode: 'VK_MINUS',
      repeatCount: 3,
    ),
    const VibeIosQuickAction(
      id: 'default_code_fence',
      label: '```',
      kind: VibeIosQuickActionKind.snippet,
      snippetText: '```',
      suffix: VibeIosSnippetSuffix.shiftEnter,
    ),
    VibeIosQuickAction(
      id: 'default_undo',
      label: l10n.iosShortcutActionUndo,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'z',
    ),
    VibeIosQuickAction(
      id: 'default_select_all',
      label: l10n.iosShortcutActionSelectAll,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'a',
    ),
    VibeIosQuickAction(
      id: 'default_save',
      label: l10n.iosShortcutActionSave,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 's',
    ),
  ]);
}

/// 8 one-tap template presets displayed in the management sheet (`P13` §3.4 B).
List<VibeIosQuickAction> buildVibeIosQuickActionTemplates(VibeStrings l10n) {
  return List<VibeIosQuickAction>.unmodifiable([
    VibeIosQuickAction(
      id: 'tpl_ai_chat',
      label: l10n.iosShortcutTemplateAiChat,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'l',
    ),
    VibeIosQuickAction(
      id: 'tpl_inline_ai',
      label: l10n.iosShortcutTemplateInlineAi,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'k',
    ),
    VibeIosQuickAction(
      id: 'tpl_switch_app',
      label: l10n.iosShortcutTemplateSwitchApp,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.command],
      keyCode: 'VK_TAB',
    ),
    VibeIosQuickAction(
      id: 'tpl_term_interrupt',
      label: l10n.iosShortcutTemplateTermInterrupt,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const [VibeIosComboModifier.ctrl],
      keyCode: 'c',
    ),
    VibeIosQuickAction(
      id: 'tpl_del_3x',
      label: l10n.iosShortcutTemplateDelete3x,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const <VibeIosComboModifier>[],
      keyCode: 'VK_BACK',
      repeatCount: 3,
    ),
    VibeIosQuickAction(
      id: 'tpl_todo',
      label: l10n.iosShortcutTemplateTodo,
      kind: VibeIosQuickActionKind.snippet,
      snippetText: '- [ ] ',
      suffix: VibeIosSnippetSuffix.none,
    ),
    VibeIosQuickAction(
      id: 'tpl_esc',
      label: l10n.iosShortcutTemplateEsc,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const <VibeIosComboModifier>[],
      keyCode: 'VK_ESCAPE',
    ),
    VibeIosQuickAction(
      id: 'tpl_tab',
      label: l10n.iosShortcutTemplateTab,
      kind: VibeIosQuickActionKind.combo,
      modifiers: const <VibeIosComboModifier>[],
      keyCode: 'VK_TAB',
    ),
  ]);
}

/// Encodes unified v2 quick actions to `{ "v": 2, "actions": [...] }`.
String encodeVibeIosQuickActionsJson(List<VibeIosQuickAction> actions) {
  final valid = <Map<String, dynamic>>[];
  final seenIds = <String>{};
  for (final action in actions) {
    if (!action.isValid) continue;
    if (!seenIds.add(action.id)) continue;
    valid.add(action.toJson());
    if (valid.length >= kVibeIosMaxQuickActions) break;
  }
  return jsonEncode(<String, dynamic>{
    'v': 2,
    'actions': valid,
  });
}

/// Decodes v2 `{ "v": 2, "actions": [...] }` JSON AND seamlessly migrates
/// legacy v1 `VibeIosDevCombo` JSON arrays by appending valid legacy combos
/// after the 8 built-in defaults (deduplicated and capped at 24).
List<VibeIosQuickAction> decodeVibeIosQuickActionsJson(
  String rawJson, {
  required VibeStrings l10n,
}) {
  final trimmed = rawJson.trim();
  if (trimmed.isEmpty) {
    return buildDefaultVibeIosQuickActions(l10n);
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map && decoded['v'] == 2 && decoded['actions'] is List) {
      final rawList = decoded['actions'] as List;
      final result = <VibeIosQuickAction>[];
      final seenIds = <String>{};
      for (final entry in rawList) {
        final parsed = VibeIosQuickAction.tryFromJson(entry);
        if (parsed == null) continue;
        if (!seenIds.add(parsed.id)) continue;
        result.add(parsed);
        if (result.length >= kVibeIosMaxQuickActions) break;
      }
      return List<VibeIosQuickAction>.unmodifiable(result);
    }

    // Legacy v1 JSON array migration (`List<VibeIosDevCombo>`).
    if (decoded is List) {
      final defaults = buildDefaultVibeIosQuickActions(l10n);
      final migrated = List<VibeIosQuickAction>.of(defaults);
      final seenSigs = <String>{
        for (final a in migrated)
          if (a.comboSignature != null) a.comboSignature!,
      };
      final seenIds = <String>{for (final a in migrated) a.id};

      for (final entry in decoded) {
        final legacy = VibeIosDevCombo.tryFromJson(entry);
        if (legacy == null) continue;
        final trimmedLabel = legacy.label.trim();
        final safeLabel = trimmedLabel.length > kVibeIosMaxQuickActionLabelLength
            ? trimmedLabel.substring(0, kVibeIosMaxQuickActionLabelLength)
            : trimmedLabel;
        final candidate = VibeIosQuickAction(
          id: seenIds.contains(legacy.id)
              ? 'migrated_${legacy.id}_${migrated.length}'
              : legacy.id,
          label: safeLabel,
          kind: VibeIosQuickActionKind.combo,
          modifiers: legacy.modifiers,
          keyCode: legacy.keyCode,
          repeatCount: 1,
          enabled: true,
        );
        final sig = candidate.comboSignature;
        if (!candidate.isValid || (sig != null && !seenSigs.add(sig))) {
          continue;
        }
        seenIds.add(candidate.id);
        migrated.add(candidate);
        if (migrated.length >= kVibeIosMaxQuickActions) break;
      }
      return List<VibeIosQuickAction>.unmodifiable(migrated);
    }
  } catch (_) {}
  return buildDefaultVibeIosQuickActions(l10n);
}

/// Persistent storage helper for unified quick actions on
/// `kOptionVibeIosCustomCombosJson` (v2 JSON with v1 migration).
class VibeIosQuickActionsPreference {
  const VibeIosQuickActionsPreference._();

  static List<VibeIosQuickAction> load({
    required VibeStrings l10n,
    String Function(String key)? readLocalOption,
  }) {
    try {
      final raw = readLocalOption != null
          ? readLocalOption(kOptionVibeIosCustomCombosJson)
          : bind.mainGetLocalOption(key: kOptionVibeIosCustomCombosJson);
      return decodeVibeIosQuickActionsJson(raw, l10n: l10n);
    } catch (_) {
      return buildDefaultVibeIosQuickActions(l10n);
    }
  }

  static Future<void> save(
    List<VibeIosQuickAction> actions, {
    Future<void> Function(String key, String value)? writeLocalOption,
  }) async {
    final encoded = encodeVibeIosQuickActionsJson(actions);
    try {
      if (writeLocalOption != null) {
        await writeLocalOption(kOptionVibeIosCustomCombosJson, encoded);
      } else {
        await bind.mainSetLocalOption(
          key: kOptionVibeIosCustomCombosJson,
          value: encoded,
        );
      }
    } catch (_) {}
  }
}

/// Executes a [VibeIosQuickAction] against the remote Mac session.
///
/// - For `combo`: repeats `repeatCount` times with [repeatInterval] between
///   repeated taps (`20ms` default, injectable for fast deterministic tests).
/// - For `snippet`: splits on `\n` (`VK_RETURN` between lines), emits segments
///   via [sendString], then emits optional trailing `VK_RETURN` or
///   `Shift + VK_RETURN`.
Future<bool> dispatchVibeIosQuickAction({
  required VibeIosQuickAction action,
  required bool viewOnly,
  required bool keyboardPermissionAllowed,
  required Future<void> Function({
    required String name,
    required bool ctrl,
    required bool shift,
    required bool alt,
    required bool command,
  }) sendKey,
  required Future<void> Function(String text) sendString,
  VoidCallback? onDenied,
  Duration repeatInterval = kVibeIosQuickActionRepeatInterval,
}) async {
  if (viewOnly || !keyboardPermissionAllowed) {
    onDenied?.call();
    return false;
  }

  if (action.kind == VibeIosQuickActionKind.combo) {
    final count = action.repeatCount.clamp(
      kVibeIosMinQuickActionRepeat,
      kVibeIosMaxQuickActionRepeat,
    );
    for (var i = 0; i < count; i++) {
      if (i > 0 && repeatInterval > Duration.zero) {
        await Future<void>.delayed(repeatInterval);
      }
      await sendKey(
        name: action.keyCode,
        ctrl: action.hasCtrl,
        shift: action.hasShift,
        alt: action.hasAlt,
        command: action.hasCommand,
      );
    }
    return true;
  }

  final normalized =
      action.snippetText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) {
      await sendKey(
        name: 'VK_RETURN',
        ctrl: false,
        shift: false,
        alt: false,
        command: false,
      );
    }
    if (lines[i].isNotEmpty) {
      await sendString(lines[i]);
    }
  }

  switch (action.suffix) {
    case VibeIosSnippetSuffix.none:
      break;
    case VibeIosSnippetSuffix.enter:
      await sendKey(
        name: 'VK_RETURN',
        ctrl: false,
        shift: false,
        alt: false,
        command: false,
      );
      break;
    case VibeIosSnippetSuffix.shiftEnter:
      await sendKey(
        name: 'VK_RETURN',
        ctrl: false,
        shift: true,
        alt: false,
        command: false,
      );
      break;
  }
  return true;
}

// Locked Pure Liquid Glass darkroom palette tokens for quick shortcut manager & editor sheets.
const Color _kDarkPanel = Color(0xF71A1D24);
const Color _kDarkCard = Color(0xFF232630);
const Color _kDarkCardElevated = Color(0xFF262934);
const Color _kDarkDivider = Color.fromRGBO(255, 255, 255, 0.10);
const Color _kDarkAccent = Color(0xFFFFFFFF);
const Color _kDarkAccentOnColor = Color(0xFF111318);
const Color _kDarkTextPrimary = Color(0xFFF3F5F9);
const Color _kDarkTextSecondary = Color(0xFF9CA3AF);
const Color _kDarkTextMuted = Color(0xFF6B7280);
const Color _kDarkDanger = Color(0xFFFB7185);

/// Darkroom Quick Shortcut Management Sheet (`P13c`):
/// drag-to-reorder `ReorderableListView`, enable switch, edit/delete actions,
/// `+ New`, `Reset Defaults`, and one-tap horizontal template library.
class VibeIosQuickShortcutManagerSheet extends StatefulWidget {
  const VibeIosQuickShortcutManagerSheet({
    super.key,
    required this.actions,
    required this.onActionsChanged,
    required this.onClose,
    this.onTestSend,
    this.onToast,
  });

  final List<VibeIosQuickAction> actions;
  final ValueChanged<List<VibeIosQuickAction>> onActionsChanged;
  final VoidCallback onClose;
  final Future<void> Function(VibeIosQuickAction action)? onTestSend;
  final ValueChanged<String>? onToast;

  static const Key sheetKey = Key('vibe_ios_quick_shortcut_manager_sheet');
  static const Key closeButtonKey = Key('vibe_ios_qsm_close');
  static const Key newButtonKey = Key('vibe_ios_qsm_new');
  static const Key resetButtonKey = Key('vibe_ios_qsm_reset');
  static const Key reorderListKey = Key('vibe_ios_qsm_reorder_list');

  static Key rowKey(String id) => Key('vibe_ios_qsm_row_$id');
  static Key toggleKey(String id) => Key('vibe_ios_qsm_toggle_$id');
  static Key editKey(String id) => Key('vibe_ios_qsm_edit_$id');
  static Key deleteKey(String id) => Key('vibe_ios_qsm_delete_$id');
  static Key templateKey(String id) => Key('vibe_ios_qsm_tpl_$id');

  @override
  State<VibeIosQuickShortcutManagerSheet> createState() =>
      _VibeIosQuickShortcutManagerSheetState();
}

class _VibeIosQuickShortcutManagerSheetState
    extends State<VibeIosQuickShortcutManagerSheet> {
  late List<VibeIosQuickAction> _working;
  bool _editorOpen = false;
  VibeIosQuickAction? _editingAction;

  @override
  void initState() {
    super.initState();
    _working = List<VibeIosQuickAction>.of(widget.actions);
  }

  @override
  void didUpdateWidget(covariant VibeIosQuickShortcutManagerSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actions != widget.actions) {
      _working = List<VibeIosQuickAction>.of(widget.actions);
    }
  }

  void _commit(List<VibeIosQuickAction> next) {
    setState(() => _working = next);
    widget.onActionsChanged(List<VibeIosQuickAction>.unmodifiable(next));
  }

  void _handleReorderItem(int oldIndex, int newIndex) {
    final updated = List<VibeIosQuickAction>.of(_working);
    final item = updated.removeAt(oldIndex);
    updated.insert(newIndex, item);
    _commit(updated);
  }

  void _handleToggleEnabled(String id, bool enabled) {
    final updated = [
      for (final a in _working)
        if (a.id == id) a.copyWith(enabled: enabled) else a,
    ];
    _commit(updated);
  }

  void _handleDelete(VibeIosQuickAction action, VibeStrings l10n) {
    final updated = _working.where((a) => a.id != action.id).toList();
    _commit(updated);
    widget.onToast?.call(l10n.iosShortcutManagerDeletedToast(action.label));
  }

  void _handleResetDefaults(VibeStrings l10n) {
    final defaults = buildDefaultVibeIosQuickActions(l10n);
    _commit(List<VibeIosQuickAction>.of(defaults));
    widget.onToast?.call(l10n.iosShortcutManagerResetToast);
  }

  void _handleAddTemplate(VibeIosQuickAction template, VibeStrings l10n) {
    if (_working.length >= kVibeIosMaxQuickActions) {
      widget.onToast?.call(l10n.iosShortcutManagerLimitToast);
      return;
    }
    final uniqueId =
        '${template.id}_${DateTime.now().microsecondsSinceEpoch}_${_working.length}';
    final added = template.copyWith(id: uniqueId, enabled: true);
    final updated = List<VibeIosQuickAction>.of(_working)..add(added);
    _commit(updated);
    widget.onToast?.call(l10n.iosShortcutManagerAddedToast(added.label));
  }

  void _openCreateEditor(VibeStrings l10n) {
    if (_working.length >= kVibeIosMaxQuickActions) {
      widget.onToast?.call(l10n.iosShortcutManagerLimitToast);
      return;
    }
    setState(() {
      _editingAction = null;
      _editorOpen = true;
    });
  }

  void _openEditEditor(VibeIosQuickAction action) {
    setState(() {
      _editingAction = action;
      _editorOpen = true;
    });
  }

  void _handleSaveFromEditor(VibeIosQuickAction saved, VibeStrings l10n) {
    final isEdit = _editingAction != null;
    if (isEdit) {
      final updated = [
        for (final a in _working)
          if (a.id == saved.id) saved else a,
      ];
      _commit(updated);
      widget.onToast?.call(l10n.iosShortcutManagerUpdatedToast(saved.label));
    } else {
      if (_working.length >= kVibeIosMaxQuickActions) {
        widget.onToast?.call(l10n.iosShortcutManagerLimitToast);
        return;
      }
      final updated = List<VibeIosQuickAction>.of(_working)..add(saved);
      _commit(updated);
      widget.onToast?.call(l10n.iosShortcutManagerAddedToast(saved.label));
    }
    setState(() {
      _editorOpen = false;
      _editingAction = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    if (_editorOpen) {
      return VibeIosQuickShortcutEditorSheet(
        initialAction: _editingAction,
        onSave: (saved) => _handleSaveFromEditor(saved, l10n),
        onTestSend: widget.onTestSend,
        onClose: () => setState(() {
          _editorOpen = false;
          _editingAction = null;
        }),
        onToast: widget.onToast,
      );
    }

    final media = MediaQuery.of(context);
    final isTablet = media.size.width >= 700;
    final templates = buildVibeIosQuickActionTemplates(l10n);

    final panel = Material(
      color: Colors.transparent,
      child: Container(
        key: VibeIosQuickShortcutManagerSheet.sheetKey,
        width: isTablet ? 400 : double.infinity,
        constraints: BoxConstraints(
          maxHeight: isTablet
              ? media.size.height - media.padding.top - media.padding.bottom - 24
              : media.size.height * 0.84,
        ),
        decoration: BoxDecoration(
          color: _kDarkPanel,
          borderRadius: isTablet
              ? BorderRadius.circular(20)
              : const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: _kDarkDivider, width: 0.75),
          boxShadow: const [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.55),
              blurRadius: 24,
              offset: Offset(0, -6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isTablet)
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: _kDarkTextMuted,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.bolt_rounded,
                    size: 19,
                    color: _kDarkAccent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.iosShortcutManagerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: _kDarkTextPrimary,
                          ),
                        ),
                        Text(
                          l10n.iosShortcutManagerSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: _kDarkTextSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    key: VibeIosQuickShortcutManagerSheet.closeButtonKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    child: const SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: _kDarkTextSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Top action bar: + New & Reset Defaults
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      key: VibeIosQuickShortcutManagerSheet.newButtonKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openCreateEditor(l10n),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: _kDarkAccent,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          l10n.iosShortcutManagerNewBtn,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _kDarkAccentOnColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    key: VibeIosQuickShortcutManagerSheet.resetButtonKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _handleResetDefaults(l10n),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: _kDarkCardElevated,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: _kDarkDivider, width: 0.75),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        l10n.iosShortcutManagerResetBtn,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _kDarkTextSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: _kDarkDivider),
            // Reorderable action list
            Expanded(
              child: _working.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          l10n.iosShortcutManagerEmpty,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: _kDarkTextMuted,
                          ),
                        ),
                      ),
                    )
                  : ReorderableListView.builder(
                      key: VibeIosQuickShortcutManagerSheet.reorderListKey,
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      buildDefaultDragHandles: false,
                      itemCount: _working.length,
                      onReorderItem: _handleReorderItem,
                      itemBuilder: (context, index) {
                        final action = _working[index];
                        return _buildActionRow(
                          action: action,
                          index: index,
                          l10n: l10n,
                        );
                      },
                    ),
            ),
            const Divider(height: 1, color: _kDarkDivider),
            // Bottom template library
            Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                8,
                14,
                10 + (isTablet ? 0 : media.padding.bottom),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n.iosShortcutManagerTemplatesTitle,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _kDarkTextSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 44,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: templates.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 8),
                      itemBuilder: (context, index) {
                        final tpl = templates[index];
                        final sub = tpl.subLabel;
                        return GestureDetector(
                          key: VibeIosQuickShortcutManagerSheet.templateKey(
                            tpl.id,
                          ),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _handleAddTemplate(tpl, l10n),
                          child: Center(
                            child: Container(
                              height: 34,
                              constraints: const BoxConstraints(minWidth: 44),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              decoration: BoxDecoration(
                                color: _kDarkCard,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: _kDarkDivider,
                                  width: 0.75,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.add_rounded,
                                    size: 14,
                                    color: _kDarkAccent,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    tpl.label,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: _kDarkTextPrimary,
                                    ),
                                  ),
                                  if (sub.isNotEmpty && sub != tpl.label) ...[
                                    const SizedBox(width: 5),
                                    Text(
                                      sub,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        color: _kDarkTextSecondary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (isTablet) {
      return SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: panel,
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: panel,
    );
  }

  Widget _buildActionRow({
    required VibeIosQuickAction action,
    required int index,
    required VibeStrings l10n,
  }) {
    final sub = action.subLabel;
    return Container(
      key: VibeIosQuickShortcutManagerSheet.rowKey(action.id),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _kDarkCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _kDarkDivider, width: 0.6),
      ),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: const SizedBox(
              width: 34,
              height: 44,
              child: Center(
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 18,
                  color: _kDarkTextMuted,
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: _kDarkCardElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: _kDarkDivider, width: 0.6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            action.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            softWrap: false,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: _kDarkTextPrimary,
                            ),
                          ),
                        ),
                        if (sub.isNotEmpty && sub != action.label) ...[
                          const SizedBox(width: 4),
                          Text(
                            sub,
                            maxLines: 1,
                            softWrap: false,
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: _kDarkAccent,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    action.formatSummary(l10n),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: _kDarkTextSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          Switch.adaptive(
            key: VibeIosQuickShortcutManagerSheet.toggleKey(action.id),
            value: action.enabled,
            activeTrackColor: const Color(0xFFE5E7EB),
            activeThumbColor: _kDarkAccentOnColor,
            onChanged: (v) => _handleToggleEnabled(action.id, v),
          ),
          Tooltip(
            message: l10n.iosShortcutManagerEditTooltip,
            child: GestureDetector(
              key: VibeIosQuickShortcutManagerSheet.editKey(action.id),
              behavior: HitTestBehavior.opaque,
              onTap: () => _openEditEditor(action),
              child: const SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.edit_outlined,
                    size: 17,
                    color: _kDarkTextSecondary,
                  ),
                ),
              ),
            ),
          ),
          Tooltip(
            message: l10n.iosShortcutManagerDeleteTooltip,
            child: GestureDetector(
              key: VibeIosQuickShortcutManagerSheet.deleteKey(action.id),
              behavior: HitTestBehavior.opaque,
              onTap: () => _handleDelete(action, l10n),
              child: const SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.delete_outline_rounded,
                    size: 18,
                    color: _kDarkDanger,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Darkroom Quick Shortcut Create / Edit Sheet (`P13d`):
/// live pill preview, name field, segmented `combo`/`snippet` mode, modifier
/// toggles (0-3), primary key picker, 1-10x repeat stepper, snippet text (1-64)
/// + trailing suffix selector (`none`/`enter`/`shiftEnter`), `Test Send` &
/// `Save` (`#4F7CFF`).
class VibeIosQuickShortcutEditorSheet extends StatefulWidget {
  const VibeIosQuickShortcutEditorSheet({
    super.key,
    this.initialAction,
    required this.onSave,
    required this.onClose,
    this.onTestSend,
    this.onToast,
  });

  final VibeIosQuickAction? initialAction;
  final ValueChanged<VibeIosQuickAction> onSave;
  final VoidCallback onClose;
  final Future<void> Function(VibeIosQuickAction action)? onTestSend;
  final ValueChanged<String>? onToast;

  static const Key sheetKey = Key('vibe_ios_quick_shortcut_editor_sheet');
  static const Key closeButtonKey = Key('vibe_ios_qse_close');
  static const Key previewPillKey = Key('vibe_ios_qse_preview');
  static const Key nameFieldKey = Key('vibe_ios_qse_name');
  static const Key modeComboKey = Key('vibe_ios_qse_mode_combo');
  static const Key modeSnippetKey = Key('vibe_ios_qse_mode_snippet');
  static const Key repeatMinusKey = Key('vibe_ios_qse_repeat_minus');
  static const Key repeatPlusKey = Key('vibe_ios_qse_repeat_plus');
  static const Key repeatValueKey = Key('vibe_ios_qse_repeat_value');
  static const Key snippetFieldKey = Key('vibe_ios_qse_snippet_text');
  static const Key testSendButtonKey = Key('vibe_ios_qse_test_send');
  static const Key saveButtonKey = Key('vibe_ios_qse_save');
  static const Key validationKey = Key('vibe_ios_qse_validation');

  static Key modifierKey(VibeIosComboModifier mod) =>
      Key('vibe_ios_qse_mod_${mod.wireName}');
  static Key primaryKeyChipKey(String keyCode) =>
      Key('vibe_ios_qse_key_$keyCode');
  static Key suffixKey(VibeIosSnippetSuffix suffix) =>
      Key('vibe_ios_qse_suffix_${suffix.wireValue}');

  @override
  State<VibeIosQuickShortcutEditorSheet> createState() =>
      _VibeIosQuickShortcutEditorSheetState();
}

class _VibeIosQuickShortcutEditorSheetState
    extends State<VibeIosQuickShortcutEditorSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _snippetController;
  late VibeIosQuickActionKind _kind;
  late Set<VibeIosComboModifier> _modifiers;
  late String _primaryKeyCode;
  late int _repeatCount;
  late VibeIosSnippetSuffix _suffix;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final init = widget.initialAction;
    _nameController = TextEditingController(text: init?.label ?? '');
    _snippetController = TextEditingController(text: init?.snippetText ?? '');
    _kind = init?.kind ?? VibeIosQuickActionKind.combo;
    _modifiers = init != null
        ? Set<VibeIosComboModifier>.of(init.modifiers)
        : <VibeIosComboModifier>{VibeIosComboModifier.command};
    _primaryKeyCode =
        init != null && isVibeIosAllowedComboKeyCode(init.keyCode)
            ? init.keyCode
            : 'VK_RETURN';
    _repeatCount = (init?.repeatCount ?? 1).clamp(
      kVibeIosMinQuickActionRepeat,
      kVibeIosMaxQuickActionRepeat,
    );
    _suffix = init?.suffix ?? VibeIosSnippetSuffix.none;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _snippetController.dispose();
    super.dispose();
  }

  VibeIosQuickAction _buildCandidate() {
    final orderedMods = VibeIosDevCombo.canonicalizeModifiers(_modifiers);
    final rawName = _nameController.text.trim();
    final effectiveLabel = rawName.isNotEmpty
        ? (rawName.length > kVibeIosMaxQuickActionLabelLength
            ? rawName.substring(0, kVibeIosMaxQuickActionLabelLength)
            : rawName)
        : VibeIosQuickAction.buildAutoLabel(
            kind: _kind,
            modifiers: orderedMods,
            keyCode: _primaryKeyCode,
            repeatCount: _repeatCount,
            snippetText: _snippetController.text,
          );
    return VibeIosQuickAction(
      id: widget.initialAction?.id ??
          'qa_${DateTime.now().microsecondsSinceEpoch}',
      label: effectiveLabel,
      kind: _kind,
      modifiers: orderedMods,
      keyCode: _primaryKeyCode,
      repeatCount: _repeatCount,
      snippetText: _snippetController.text,
      suffix: _suffix,
      enabled: widget.initialAction?.enabled ?? true,
    );
  }

  VibeIosQuickAction? _validateAndBuild(VibeStrings l10n) {
    if (_kind == VibeIosQuickActionKind.snippet) {
      final text = _snippetController.text;
      if (text.isEmpty || text.length > kVibeIosMaxQuickActionSnippetLength) {
        setState(() {
          _validationError = l10n.iosShortcutEditorValidationSnippetEmpty;
        });
        return null;
      }
    } else if (_modifiers.length > 3) {
      setState(() {
        _validationError = l10n.iosShortcutEditorValidationModifiers;
      });
      return null;
    }
    setState(() => _validationError = null);
    return _buildCandidate();
  }

  Future<void> _handleTestSend(VibeStrings l10n) async {
    final candidate = _validateAndBuild(l10n);
    if (candidate == null) return;
    if (widget.onTestSend != null) {
      await widget.onTestSend!(candidate);
      widget.onToast?.call(l10n.iosShortcutEditorTestSentToast);
    }
  }

  void _handleSave(VibeStrings l10n) {
    final candidate = _validateAndBuild(l10n);
    if (candidate == null) return;
    widget.onSave(candidate);
  }

  void _toggleModifier(VibeIosComboModifier mod, VibeStrings l10n) {
    setState(() {
      if (_modifiers.contains(mod)) {
        _modifiers.remove(mod);
        _validationError = null;
      } else if (_modifiers.length >= 3) {
        _validationError = l10n.iosShortcutEditorValidationModifiers;
      } else {
        _modifiers.add(mod);
        _validationError = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final media = MediaQuery.of(context);
    final isTablet = media.size.width >= 700;
    final preview = _buildCandidate();
    final previewSub = preview.subLabel;

    final panel = Material(
      color: Colors.transparent,
      child: Container(
        key: VibeIosQuickShortcutEditorSheet.sheetKey,
        width: isTablet ? 400 : double.infinity,
        constraints: BoxConstraints(
          maxHeight: isTablet
              ? media.size.height - media.padding.top - media.padding.bottom - 24
              : media.size.height * 0.88,
        ),
        decoration: BoxDecoration(
          color: _kDarkPanel,
          borderRadius: isTablet
              ? BorderRadius.circular(20)
              : const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: _kDarkDivider, width: 0.75),
          boxShadow: const [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.55),
              blurRadius: 24,
              offset: Offset(0, -6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.initialAction == null
                          ? l10n.iosShortcutEditorCreateTitle
                          : l10n.iosShortcutEditorEditTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: _kDarkTextPrimary,
                      ),
                    ),
                  ),
                  GestureDetector(
                    key: VibeIosQuickShortcutEditorSheet.closeButtonKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    child: const SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: _kDarkTextSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: _kDarkDivider),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  14,
                  12,
                  14,
                  14 + media.viewInsets.bottom,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Live pill preview
                    Row(
                      children: [
                        Text(
                          l10n.iosShortcutEditorPreviewLabel,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: _kDarkTextSecondary,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          key: VibeIosQuickShortcutEditorSheet.previewPillKey,
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          decoration: BoxDecoration(
                            color: _kDarkCardElevated,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _kDarkAccent.withAlpha(160),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                preview.label,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: _kDarkTextPrimary,
                                ),
                              ),
                              if (previewSub.isNotEmpty &&
                                  previewSub != preview.label) ...[
                                const SizedBox(width: 5),
                                Text(
                                  previewSub,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: _kDarkAccent,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Label input
                    Text(
                      l10n.iosShortcutEditorNameLabel,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: _kDarkTextSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      key: VibeIosQuickShortcutEditorSheet.nameFieldKey,
                      controller: _nameController,
                      maxLength: kVibeIosMaxQuickActionLabelLength,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: _kDarkTextPrimary,
                      ),
                      decoration: _darkInputDecoration(
                        hintText: l10n.iosShortcutEditorNameHint,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Segmented mode switch
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: _kDarkCard,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: _kDarkDivider, width: 0.75),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _buildSegmentBtn(
                              key: VibeIosQuickShortcutEditorSheet.modeComboKey,
                              label: l10n.iosShortcutEditorModeCombo,
                              selected: _kind == VibeIosQuickActionKind.combo,
                              onTap: () => setState(() {
                                _kind = VibeIosQuickActionKind.combo;
                                _validationError = null;
                              }),
                            ),
                          ),
                          Expanded(
                            child: _buildSegmentBtn(
                              key:
                                  VibeIosQuickShortcutEditorSheet.modeSnippetKey,
                              label: l10n.iosShortcutEditorModeSnippet,
                              selected: _kind == VibeIosQuickActionKind.snippet,
                              onTap: () => setState(() {
                                _kind = VibeIosQuickActionKind.snippet;
                                _validationError = null;
                              }),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_kind == VibeIosQuickActionKind.combo)
                      _buildComboFields(l10n)
                    else
                      _buildSnippetFields(l10n),
                    if (_validationError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _validationError!,
                        key: VibeIosQuickShortcutEditorSheet.validationKey,
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: _kDarkDanger,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: _kDarkDivider),
            // Footer: Test Send & Save
            Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                10,
                14,
                10 + (isTablet ? 0 : media.padding.bottom),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      key: VibeIosQuickShortcutEditorSheet.testSendButtonKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _handleTestSend(l10n),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: _kDarkCardElevated,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: _kDarkDivider, width: 0.75),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          l10n.iosShortcutEditorTestSendBtn,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _kDarkTextPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: GestureDetector(
                      key: VibeIosQuickShortcutEditorSheet.saveButtonKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _handleSave(l10n),
                      child: Container(
                        height: 44,
                        decoration: BoxDecoration(
                          color: _kDarkAccent,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          l10n.iosShortcutEditorSaveBtn,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _kDarkAccentOnColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (isTablet) {
      return SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: panel,
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: panel,
    );
  }

  InputDecoration _darkInputDecoration({required String hintText}) {
    return InputDecoration(
      counterText: '',
      isDense: true,
      hintText: hintText,
      hintStyle: const TextStyle(fontSize: 13, color: _kDarkTextMuted),
      filled: true,
      fillColor: _kDarkCard,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _kDarkDivider),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _kDarkDivider),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: _kDarkAccent, width: 1.3),
      ),
    );
  }

  Widget _buildSegmentBtn({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _kDarkAccent : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: selected ? _kDarkAccentOnColor : _kDarkTextSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildComboFields(VibeStrings l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.iosShortcutEditorModifiersLabel,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _kDarkTextSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final mod in kVibeIosModifierCanonicalOrder)
              _buildDarkChip(
                key: VibeIosQuickShortcutEditorSheet.modifierKey(mod),
                label: '${mod.symbol} ${mod.wireName.toUpperCase()}',
                selected: _modifiers.contains(mod),
                onTap: () => _toggleModifier(mod, l10n),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          l10n.iosShortcutEditorPrimaryKeyLabel,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _kDarkTextSecondary,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 120,
          child: SingleChildScrollView(
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final opt in kVibeIosAllowedComboKeyOptions)
                  _buildDarkChip(
                    key: VibeIosQuickShortcutEditorSheet.primaryKeyChipKey(
                      opt.keyCode,
                    ),
                    label: opt.displayLabel,
                    selected: _primaryKeyCode == opt.keyCode,
                    compact: true,
                    onTap: () => setState(() {
                      _primaryKeyCode = opt.keyCode;
                      _validationError = null;
                    }),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.iosShortcutEditorRepeatLabel,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: _kDarkTextSecondary,
                ),
              ),
            ),
            GestureDetector(
              key: VibeIosQuickShortcutEditorSheet.repeatMinusKey,
              behavior: HitTestBehavior.opaque,
              onTap: _repeatCount > kVibeIosMinQuickActionRepeat
                  ? () => setState(() => _repeatCount--)
                  : null,
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _kDarkCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _kDarkDivider),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.remove_rounded,
                  size: 18,
                  color: _repeatCount > kVibeIosMinQuickActionRepeat
                      ? _kDarkTextPrimary
                      : _kDarkTextMuted,
                ),
              ),
            ),
            SizedBox(
              width: 48,
              child: Center(
                child: Text(
                  '$_repeatCount×',
                  key: VibeIosQuickShortcutEditorSheet.repeatValueKey,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: _kDarkTextPrimary,
                  ),
                ),
              ),
            ),
            GestureDetector(
              key: VibeIosQuickShortcutEditorSheet.repeatPlusKey,
              behavior: HitTestBehavior.opaque,
              onTap: _repeatCount < kVibeIosMaxQuickActionRepeat
                  ? () => setState(() => _repeatCount++)
                  : null,
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _kDarkCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _kDarkDivider),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.add_rounded,
                  size: 18,
                  color: _repeatCount < kVibeIosMaxQuickActionRepeat
                      ? _kDarkTextPrimary
                      : _kDarkTextMuted,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSnippetFields(VibeStrings l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.iosShortcutEditorSnippetTextLabel,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _kDarkTextSecondary,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          key: VibeIosQuickShortcutEditorSheet.snippetFieldKey,
          controller: _snippetController,
          maxLength: kVibeIosMaxQuickActionSnippetLength,
          onChanged: (_) => setState(() => _validationError = null),
          style: const TextStyle(fontSize: 13.5, color: _kDarkTextPrimary),
          decoration: _darkInputDecoration(
            hintText: l10n.iosShortcutEditorSnippetTextHint,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          l10n.iosShortcutEditorSuffixLabel,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _kDarkTextSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildSegmentBtn(
                key: VibeIosQuickShortcutEditorSheet.suffixKey(
                  VibeIosSnippetSuffix.none,
                ),
                label: l10n.iosShortcutEditorSuffixNone,
                selected: _suffix == VibeIosSnippetSuffix.none,
                onTap: () => setState(() => _suffix = VibeIosSnippetSuffix.none),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildSegmentBtn(
                key: VibeIosQuickShortcutEditorSheet.suffixKey(
                  VibeIosSnippetSuffix.enter,
                ),
                label: l10n.iosShortcutEditorSuffixEnter,
                selected: _suffix == VibeIosSnippetSuffix.enter,
                onTap: () =>
                    setState(() => _suffix = VibeIosSnippetSuffix.enter),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildSegmentBtn(
                key: VibeIosQuickShortcutEditorSheet.suffixKey(
                  VibeIosSnippetSuffix.shiftEnter,
                ),
                label: l10n.iosShortcutEditorSuffixShiftEnter,
                selected: _suffix == VibeIosSnippetSuffix.shiftEnter,
                onTap: () =>
                    setState(() => _suffix = VibeIosSnippetSuffix.shiftEnter),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDarkChip({
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool compact = false,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: compact ? 44 : 64,
          minHeight: 44,
        ),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 11),
          decoration: BoxDecoration(
            color: selected
                ? const Color.fromRGBO(255, 255, 255, 0.16)
                : _kDarkCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? _kDarkAccent : _kDarkDivider,
              width: selected ? 1.2 : 0.8,
            ),
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? _kDarkAccent : _kDarkTextPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
