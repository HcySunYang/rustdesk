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
                                      gradient: glass.orbitGradient,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      l10n.iosComboEditorAddBtn,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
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
