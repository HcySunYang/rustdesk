import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/file_manager_page.dart';
import 'package:flutter_hbb/desktop/widgets/list_search_action_listener.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

/// Semantic macOS file category used to render colored file badges matching
/// Figma `M06` / `M06-Dark` (`File Transfer Kit`).
enum VibeFileKind {
  folder,
  drive,
  archive,
  code,
  image,
  shell,
  doc,
}

const Set<String> _kArchiveExts = {
  '.zip',
  '.dmg',
  '.pkg',
  '.tar',
  '.gz',
  '.tgz',
  '.bz2',
  '.xz',
  '.7z',
  '.rar',
  '.ipa',
  '.apk',
};

const Set<String> _kCodeExts = {
  '.rs',
  '.dart',
  '.py',
  '.ts',
  '.tsx',
  '.js',
  '.jsx',
  '.swift',
  '.m',
  '.mm',
  '.c',
  '.cc',
  '.cpp',
  '.h',
  '.hpp',
  '.go',
  '.java',
  '.kt',
  '.json',
  '.yaml',
  '.yml',
  '.html',
  '.css',
  '.scss',
  '.sql',
  '.xml',
  '.gradle',
};

const Set<String> _kImageExts = {
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.gif',
  '.svg',
  '.heic',
  '.ico',
  '.icns',
  '.bmp',
  '.tiff',
};

const Set<String> _kShellExts = {
  '.sh',
  '.zsh',
  '.bash',
  '.fish',
  '.command',
};

const Map<String, String> _kStaticExtLabels = {
  '.rs': 'Rust',
  '.dart': 'Dart',
  '.py': 'Python',
  '.ts': 'TypeScript',
  '.tsx': 'TSX',
  '.js': 'JavaScript',
  '.jsx': 'JSX',
  '.swift': 'Swift',
  '.mm': 'Obj-C++',
  '.go': 'Go',
  '.json': 'JSON',
  '.toml': 'TOML',
  '.yaml': 'YAML',
  '.yml': 'YAML',
  '.md': 'Markdown',
  '.sh': 'Shell',
  '.zsh': 'Shell',
  '.bash': 'Shell',
  '.command': 'Shell',
  '.csv': 'CSV',
};

String? _localizedExtLabel(String ext, VibeStrings l10n) {
  return switch (ext) {
    '.dmg' => l10n.ftKindDiskImage,
    '.pkg' => l10n.ftKindInstaller,
    '.zip' || '.tar' || '.gz' || '.tgz' || '.7z' || '.rar' => l10n.ftKindArchive,
    '.png' => l10n.ftKindPng,
    '.jpg' || '.jpeg' => l10n.ftKindJpeg,
    '.webp' => l10n.ftKindWebp,
    '.svg' => l10n.ftKindSvg,
    '.gif' => l10n.ftKindGif,
    '.heic' => l10n.ftKindHeic,
    '.txt' => l10n.ftKindText,
    '.pdf' => l10n.ftKindPdf,
    '.log' => l10n.ftKindLog,
    '.env' => l10n.ftKindConfig,
    _ => _kStaticExtLabels[ext],
  };
}

/// Classifies an [Entry] into a semantic macOS visual badge category.
VibeFileKind classifyVibeFileKind(Entry entry) {
  if (entry.isDrive) return VibeFileKind.drive;
  if (entry.isDirectory) return VibeFileKind.folder;
  return classifyVibeFileName(entry.name);
}

/// Classifies a file name (without requiring an [Entry]) into a [VibeFileKind].
VibeFileKind classifyVibeFileName(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tar.bz2')) {
    return VibeFileKind.archive;
  }
  final ext = p.extension(lower);
  if (_kArchiveExts.contains(ext)) return VibeFileKind.archive;
  if (_kShellExts.contains(ext)) return VibeFileKind.shell;
  if (_kImageExts.contains(ext)) return VibeFileKind.image;
  if (_kCodeExts.contains(ext)) return VibeFileKind.code;
  return VibeFileKind.doc;
}

/// Returns a concise, human-friendly kind label for the Kind column.
String vibeFileKindLabel(Entry entry, [VibeStrings? l10n]) {
  final s = l10n ?? VibeL10n.current;
  if (entry.isDrive) return s.ftKindDrive;
  if (entry.isDirectory) return s.ftKindFolder;
  final lower = entry.name.toLowerCase();
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tar.bz2')) {
    return s.ftKindArchive;
  }
  final ext = p.extension(lower);
  final mapped = _localizedExtLabel(ext, s);
  if (mapped != null) {
    return mapped;
  }
  if (ext.length > 1 && ext.length <= 6) {
    return ext.substring(1).toUpperCase();
  }
  return s.ftKindFile;
}

/// Formats file modification timestamps into clean tabular `YYYY-MM-DD HH:mm`.
String formatVibeFileTimestamp(DateTime dt) {
  String two(int n) => n < 10 ? '0$n' : '$n';
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

/// Replaces a leading [homePath] prefix with `~` for compact breadcrumb / chip display.
String abbreviateHomePath(String fullPath, String homePath) {
  final trimmed = fullPath.trim();
  final home = homePath.trim();
  if (trimmed.isEmpty || home.isEmpty || home == '/') return trimmed;
  final normalizedHome =
      home.endsWith('/') ? home.substring(0, home.length - 1) : home;
  if (trimmed == normalizedHome) return '~';
  if (trimmed.startsWith('$normalizedHome/')) {
    return '~${trimmed.substring(normalizedHome.length)}';
  }
  return trimmed;
}

/// Resolves a friendly macOS display label for a remote device:
/// `alias` > `hostname` > formatted `peerId`.
String resolveFriendlyDeviceName({
  required String peerId,
  String? alias,
  String? hostname,
}) {
  final trimmedAlias = alias?.trim() ?? '';
  if (trimmedAlias.isNotEmpty) return trimmedAlias;
  final trimmedHost = hostname?.trim() ?? '';
  if (trimmedHost.isNotEmpty) {
    return trimmedHost.endsWith('.local')
        ? trimmedHost.substring(0, trimmedHost.length - 6)
        : trimmedHost;
  }
  return peerId.trim();
}

/// Maps raw OS / Rust file-transfer error strings to concise, bilingual
/// end-user messages so internal errors never leak directly onto the queue UI.
String formatVibeTransferError(String rawErr, [VibeStrings? l10n]) {
  final trimmed = rawErr.trim();
  if (trimmed.isEmpty) return '';
  final s = l10n ?? VibeL10n.current;
  final lower = trimmed.toLowerCase();

  if (lower.contains('permission denied') ||
      lower.contains('access denied') ||
      lower.contains('operation not permitted') ||
      lower.contains('eacces') ||
      lower.contains('eperm')) {
    return s.ftErrPermissionDenied;
  }
  if (lower.contains('no such file') ||
      lower.contains('not found') ||
      lower.contains('enoent') ||
      lower.contains('does not exist')) {
    return s.ftErrNotFound;
  }
  if (lower.contains('no space left') ||
      lower.contains('disk full') ||
      lower.contains('enospc') ||
      lower.contains('not enough space')) {
    return s.ftErrDiskFull;
  }
  if (lower.contains('already exists') || lower.contains('eexist')) {
    return s.ftErrAlreadyExists;
  }
  if (lower.contains('is a directory') || lower.contains('eisdir')) {
    return s.ftErrIsDirectory;
  }
  if (lower.contains('timed out') || lower.contains('timeout')) {
    return s.ftErrTimeout;
  }
  if (lower.contains('connection reset') ||
      lower.contains('broken pipe') ||
      lower.contains('disconnected') ||
      lower.contains('connection closed') ||
      lower.contains('unexpected eof') ||
      lower.contains('eof') ||
      lower.contains('network')) {
    return s.ftErrConnectionLost;
  }
  if (lower.contains('disabled') ||
      lower.contains('not allowed') ||
      lower.contains('forbidden')) {
    return s.ftErrTransferDisabled;
  }
  return s.ftErrGeneric;
}

/// Estimates remaining transfer time from byte counters & throughput.
String formatTransferEta({
  required int finishedBytes,
  required int totalBytes,
  required double speedBytesPerSec,
  VibeStrings? l10n,
}) {
  if (totalBytes <= 0 || speedBytesPerSec <= 1.0) return '';
  final remaining = totalBytes - finishedBytes;
  if (remaining <= 0) return '';
  final s = l10n ?? VibeL10n.current;
  final secs = (remaining / speedBytesPerSec).ceil();
  if (secs < 60) return s.ftEtaSeconds(secs);
  final mins = secs ~/ 60;
  final remSecs = secs % 60;
  if (mins < 60) {
    return remSecs > 0
        ? s.ftEtaMinutesSeconds(mins, remSecs)
        : s.ftEtaMinutes(mins);
  }
  final hours = mins ~/ 60;
  final remMins = mins % 60;
  return s.ftEtaHoursMinutes(hours, remMins);
}

/// Builds a concise footer summary for selected entries (count + total bytes).
String formatSelectionSummary(List<Entry> selected, [VibeStrings? l10n]) {
  if (selected.isEmpty) return '';
  final s = l10n ?? VibeL10n.current;
  final totalBytes = selected.fold<int>(
    0,
    (acc, e) => acc + (e.isFile ? max(0, e.size) : 0),
  );
  if (totalBytes > 0) {
    return s.ftSelectedWithSize(
      selected.length,
      readableFileSize(totalBytes.toDouble()),
    );
  }
  return s.ftSelectedCount(selected.length);
}

/// Returns a clean local Mac hostname without `.local` suffix.
String formatLocalMacName([VibeStrings? l10n]) {
  final fallback = (l10n ?? VibeL10n.current).ftLocalMacFallback;
  try {
    final host = Platform.localHostname.trim();
    if (host.isEmpty) return fallback;
    return host.endsWith('.local') ? host.substring(0, host.length - 6) : host;
  } catch (_) {
    return fallback;
  }
}

/// Reads alias & cached hostname for a peer ID safely from RustDesk peer store.
String lookupFriendlyPeerLabel(String peerId) {
  String alias = '';
  String hostname = '';
  try {
    alias = bind.mainGetPeerOptionSync(id: peerId, key: 'alias');
  } catch (_) {}
  try {
    final raw = bind.mainGetPeerSync(id: peerId);
    if (raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['info'] is Map) {
        hostname = (decoded['info']['hostname'] ?? '').toString();
      }
    }
  } catch (_) {}
  if (Get.isRegistered<FFI>(tag: 'ft_$peerId')) {
    final liveHost = Get.find<FFI>(tag: 'ft_$peerId').ffiModel.pi.hostname;
    if (liveHost.trim().isNotEmpty) {
      hostname = liveHost;
    }
  }
  return resolveFriendlyDeviceName(
    peerId: peerId,
    alias: alias,
    hostname: hostname,
  );
}

/// macOS Liquid Glass top titlebar with session pill tabs, live connection
/// route badge, and one-click "进入桌面" jump (matches Figma `M06` / `M06-Dark`).
class VibeFileTransferTitleBar extends StatelessWidget {
  const VibeFileTransferTitleBar({
    super.key,
    required this.tabController,
  });

  final DesktopTabController tabController;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Obx(() {
      final state = tabController.state.value;
      final tabs = state.tabs;
      final selectedIndex =
          tabs.isEmpty ? -1 : state.selected.clamp(0, tabs.length - 1);
      final activeKey = selectedIndex >= 0 ? tabs[selectedIndex].key : '';

      return Container(
        height: 54,
        padding: const EdgeInsets.only(left: 88, right: 16),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(22, 31, 51, 0.78)
              : const Color.fromRGBO(255, 255, 255, 0.72),
          border: Border(
            bottom: BorderSide(color: glass.divider, width: 1),
          ),
        ),
        child: Row(
          children: [
            // Brand + Module Title
            const VibeBotBadge(size: 24),
            const SizedBox(width: 8),
            Text(
              context.vibeL10n.ftWindowTitle,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
                letterSpacing: -0.1,
              ),
            ),
            const SizedBox(width: 14),
            // Session Tabs Strip
            Flexible(
              flex: 4,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < tabs.length; i++) ...[
                      _VibeSessionTabPill(
                        tab: tabs[i],
                        selected: i == selectedIndex,
                        label: lookupFriendlyPeerLabel(tabs[i].key),
                        onTap: () => tabController.jumpTo(i),
                        onClose: () => tabs[i].onTabCloseButton?.call(),
                      ),
                      const SizedBox(width: 6),
                    ],
                    _VibeCircleIconButton(
                      tooltip: context.vibeL10n.remoteConnectOtherDevice,
                      icon: Icons.add_rounded,
                      onPressed: () => rustDeskWinManager.call(
                        WindowType.Main,
                        kWindowMainWindowOnTop,
                        '',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Draggable macOS titlebar spacer
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => startDragging(false),
                onPanEnd: (_) => setMovable(false, false),
                onPanCancel: () => setMovable(false, false),
                onDoubleTap: () => toggleMaximize(false),
                child: const SizedBox.expand(),
              ),
            ),
            if (activeKey.isNotEmpty) ...[
              _VibeRouteStatusPill(peerId: activeKey),
              const SizedBox(width: 10),
              _VibeTitleBarJumpDesktopPill(
                onTap: () => connect(context, activeKey),
              ),
            ],
          ],
        ),
      );
    });
  }
}

class _VibeSessionTabPill extends StatefulWidget {
  const _VibeSessionTabPill({
    required this.tab,
    required this.selected,
    required this.label,
    required this.onTap,
    required this.onClose,
  });

  final TabInfo tab;
  final bool selected;
  final String label;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  State<_VibeSessionTabPill> createState() => _VibeSessionTabPillState();
}

class _VibeSessionTabPillState extends State<_VibeSessionTabPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final selected = widget.selected;
    final bg = selected
        ? (glass.isDark
            ? const Color.fromRGBO(38, 49, 74, 0.92)
            : const Color.fromRGBO(255, 255, 255, 0.94))
        : (glass.isDark
            ? Color.fromRGBO(255, 255, 255, _hovered ? 0.10 : 0.05)
            : Color.fromRGBO(255, 255, 255, _hovered ? 0.68 : 0.45));
    final border = selected
        ? glass.brandOrbitStart.withAlpha(glass.isDark ? 110 : 68)
        : glass.divider;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 32,
          padding: const EdgeInsets.only(left: 12, right: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: Border.all(color: border, width: 1),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: glass.glassShadow,
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: selected ? glass.mint : glass.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 180),
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? glass.textPrimary : glass.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: widget.onClose,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    Icons.close_rounded,
                    size: 13,
                    color: glass.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VibeCircleIconButton extends StatelessWidget {
  const _VibeCircleIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onPressed,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.07)
                : const Color.fromRGBO(255, 255, 255, 0.55),
            shape: BoxShape.circle,
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Icon(icon, size: 15, color: glass.textSecondary),
        ),
      ),
    );
  }
}

class _VibeRouteStatusPill extends StatelessWidget {
  const _VibeRouteStatusPill({required this.peerId});

  final String peerId;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    if (!Get.isRegistered<FFI>(tag: 'ft_$peerId')) {
      return _buildChip(
        glass,
        dot: glass.textMuted,
        bg: glass.glassSurface,
        text: l10n.ftSessionReady,
        textColor: glass.textSecondary,
      );
    }
    final ffiModel = Get.find<FFI>(tag: 'ft_$peerId').ffiModel;
    return AnimatedBuilder(
      animation: ffiModel,
      builder: (context, _) {
        final direct = ffiModel.direct;
        final String label;
        final Color dot;
        final Color bg;
        final Color fg;
        if (direct == true) {
          label = l10n.ftRouteP2p;
          dot = glass.mint;
          bg = glass.mintSoft;
          fg = glass.isDark ? const Color(0xFF6EE7B7) : const Color(0xFF047857);
        } else if (direct == false) {
          label = l10n.ftRouteRelay;
          dot = glass.brandOrbitStart;
          bg = glass.brandSoft;
          fg = glass.isDark ? const Color(0xFFC7D2FE) : const Color(0xFF4338CA);
        } else {
          label = l10n.ftRouteConnecting;
          dot = glass.amber;
          bg = glass.amberSoft;
          fg = glass.isDark ? const Color(0xFFFDE68A) : const Color(0xFFB45309);
        }
        return _buildChip(
          glass,
          dot: dot,
          bg: bg,
          text: label,
          textColor: fg,
        );
      },
    );
  }

  Widget _buildChip(
    VibeGlassTheme glass, {
    required Color dot,
    required Color bg,
    required String text,
    required Color textColor,
  }) {
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: dot.withAlpha(glass.isDark ? 80 : 60),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            text,
            style: glass.monoStyle(
              fontSize: 11.5,
              color: textColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _VibeTitleBarJumpDesktopPill extends StatefulWidget {
  const _VibeTitleBarJumpDesktopPill({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_VibeTitleBarJumpDesktopPill> createState() =>
      _VibeTitleBarJumpDesktopPillState();
}

class _VibeTitleBarJumpDesktopPillState
    extends State<_VibeTitleBarJumpDesktopPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: _hovered
                ? (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.14)
                    : Colors.white)
                : glass.glassElevated,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: Border.all(
              color: glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.16)
                  : const Color.fromRGBO(15, 23, 42, 0.10),
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.desktop_mac_rounded,
                size: 14,
                color: glass.textPrimary,
              ),
              const SizedBox(width: 6),
              Text(
                context.vibeL10n.ftOpenDesktop,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Redesigned macOS Liquid Glass File Transfer workspace (`M06` / `M06-Dark`):
/// Symmetrical 50/50 dual-pane Finder browsers on top + full-width dynamic
/// Transfer Queue glass card on the bottom.
class VibeFileTransferView extends StatefulWidget {
  const VibeFileTransferView({
    super.key,
    required this.peerId,
    required this.ffi,
    required this.model,
    required this.mouseFocusScope,
    required this.onDropFiles,
  });

  final String peerId;
  final FFI ffi;
  final FileModel model;
  final Rx<MouseFocusScope> mouseFocusScope;
  final void Function(DropDoneDetails details, bool isLocal) onDropFiles;

  @override
  State<VibeFileTransferView> createState() => _VibeFileTransferViewState();
}

class _VibeFileTransferViewState extends State<VibeFileTransferView> {
  bool _localDropHover = false;
  bool _remoteDropHover = false;

  JobController get _jobController => widget.model.jobController;

  void _resumeAllPaused() {
    for (final job in _jobController.jobTable.toList(growable: false)) {
      if (job.state == JobState.paused) {
        _jobController.resumeJob(job.id);
      }
    }
  }

  void _clearCompletedJobs() {
    _jobController.jobTable.removeWhere(
      (job) => job.state == JobState.done || job.state == JobState.error,
    );
    _jobController.jobTable.refresh();
  }

  Future<void> _cancelAllActiveJobs() async {
    final active = _jobController.jobTable
        .where((job) =>
            job.state == JobState.inProgress ||
            job.state == JobState.none ||
            job.state == JobState.paused)
        .toList(growable: false);
    for (final job in active) {
      await _jobController.cancelJob(job.id);
      job.state = JobState.done;
      job.err = 'cancel';
      job.recvJobRes = true;
    }
    _jobController.jobTable.refresh();
  }

  Future<void> _cancelSingleJob(JobProgress job) async {
    await _jobController.cancelJob(job.id);
    _jobController.jobTable.remove(job);
    _jobController.jobTable.refresh();
  }

  void _removeSingleJob(JobProgress job) {
    _jobController.jobTable.remove(job);
    _jobController.jobTable.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final remoteName = lookupFriendlyPeerLabel(widget.peerId);
    return VibeAuroraBackdrop(
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            children: [
              // Upper 50/50 Symmetrical Dual-Pane File Browsers
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: DropTarget(
                        onDragDone: (d) {
                          setState(() => _localDropHover = false);
                          widget.onDropFiles(d, true);
                        },
                        onDragEntered: (_) =>
                            setState(() => _localDropHover = true),
                        onDragExited: (_) =>
                            setState(() => _localDropHover = false),
                        child: _VibeFileBrowserPane(
                          controller: widget.model.localController,
                          ffi: widget.ffi,
                          mouseFocusScope: widget.mouseFocusScope,
                          deviceName: formatLocalMacName(context.vibeL10n),
                          isDropHover: _localDropHover,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: DropTarget(
                        onDragDone: (d) {
                          setState(() => _remoteDropHover = false);
                          widget.onDropFiles(d, false);
                        },
                        onDragEntered: (_) =>
                            setState(() => _remoteDropHover = true),
                        onDragExited: (_) =>
                            setState(() => _remoteDropHover = false),
                        child: AnimatedBuilder(
                          animation: widget.ffi.ffiModel,
                          builder: (context, _) {
                            final liveName =
                                lookupFriendlyPeerLabel(widget.peerId);
                            return _VibeFileBrowserPane(
                              controller: widget.model.remoteController,
                              ffi: widget.ffi,
                              mouseFocusScope: widget.mouseFocusScope,
                              deviceName:
                                  liveName.isNotEmpty ? liveName : remoteName,
                              isDropHover: _remoteDropHover,
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              // Lower Full-Width Dynamic Transfer Queue Card
              Obx(() {
                final jobs = _jobController.jobTable.toList(growable: false);
                final localHome =
                    widget.model.localController.options.value.home;
                final remoteHome =
                    widget.model.remoteController.options.value.home;
                return VibeTransferQueueCard(
                  jobs: jobs,
                  localHomePath: localHome,
                  remoteHomePath: remoteHome,
                  onResumeAll: _resumeAllPaused,
                  onClearCompleted: _clearCompletedJobs,
                  onCancelAll: _cancelAllActiveJobs,
                  onResumeJob: (job) => _jobController.resumeJob(job.id),
                  onCancelJob: _cancelSingleJob,
                  onRemoveJob: _removeSingleJob,
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}

class _VibeFileBrowserPane extends StatefulWidget {
  const _VibeFileBrowserPane({
    required this.controller,
    required this.ffi,
    required this.mouseFocusScope,
    required this.deviceName,
    required this.isDropHover,
  });

  final FileController controller;
  final FFI ffi;
  final Rx<MouseFocusScope> mouseFocusScope;
  final String deviceName;
  final bool isDropHover;

  @override
  State<_VibeFileBrowserPane> createState() => _VibeFileBrowserPaneState();
}

class _VibeFileBrowserPaneState extends State<_VibeFileBrowserPane> {
  static const double _kRowHeight = 38.0;

  final _locationStatus = LocationStatus.bread.obs;
  final _locationFocus = FocusNode();
  final _pathEditController = TextEditingController();
  final _searchController = TextEditingController();
  final _searchText = ''.obs;
  final _breadScroller = ScrollController();
  final _listScroller = ScrollController();
  final _keyboardNode = FocusNode();
  final _listSearchBuffer = TimeoutStringBuffer();
  final _locationBarKey = GlobalKey();
  final Rx<Entry?> _rightClickEntry = Rx<Entry?>(null);

  late int _lastClickTime;
  Entry? _lastClickEntry;
  Worker? _dirWorker;

  FileController get controller => widget.controller;
  bool get isLocal => controller.isLocal;
  SelectedItems get selectedItems => controller.selectedItems;

  @override
  void initState() {
    super.initState();
    _lastClickTime =
        DateTime.now().millisecondsSinceEpoch - bind.getDoubleClickTime() - 1000;
    _locationFocus.addListener(_onLocationFocusChanged);
    _dirWorker = ever(controller.directory, (_) => _scrollBreadCrumbToEnd());
  }

  @override
  void dispose() {
    _dirWorker?.dispose();
    _locationFocus.removeListener(_onLocationFocusChanged);
    _locationFocus.dispose();
    _pathEditController.dispose();
    _searchController.dispose();
    _breadScroller.dispose();
    _listScroller.dispose();
    _keyboardNode.dispose();
    super.dispose();
  }

  void _onLocationFocusChanged() {
    if (!_locationFocus.hasFocus &&
        _locationStatus.value == LocationStatus.pathLocation) {
      _locationStatus.value = LocationStatus.bread;
    }
  }

  void _scrollBreadCrumbToEnd() {
    Future.delayed(const Duration(milliseconds: 160), () {
      if (mounted && _breadScroller.hasClients) {
        _breadScroller.animateTo(
          _breadScroller.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _enterPathEdit() {
    _pathEditController.text = controller.directory.value.path;
    _pathEditController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _pathEditController.text.length,
    );
    _locationStatus.value = LocationStatus.pathLocation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _locationFocus.requestFocus();
    });
  }

  void _enterSearchMode() {
    _searchController.text = _searchText.value;
    _locationStatus.value = LocationStatus.fileSearchBar;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _locationFocus.requestFocus();
    });
  }

  void _exitSearchMode() {
    _searchController.clear();
    _searchText.value = '';
    selectedItems.clear();
    _locationStatus.value = LocationStatus.bread;
    _keyboardNode.requestFocus();
  }

  List<Entry> _filteredEntries() {
    final entries = controller.directory.value.entries;
    final q = _searchText.value.trim().toLowerCase();
    if (q.isEmpty) return entries;
    return entries
        .where((e) => e.name.toLowerCase().contains(q))
        .toList(growable: false);
  }

  bool _checkDoubleClick(Entry entry) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final elapsed = now - _lastClickTime;
    _lastClickTime = now;
    if (_lastClickEntry == entry && elapsed < bind.getDoubleClickTime()) {
      return true;
    }
    _lastClickEntry = entry;
    return false;
  }

  void _handleRowTap(Entry entry, List<Entry> entries) {
    _keyboardNode.requestFocus();
    if (_checkDoubleClick(entry)) {
      if (!entry.isFile) {
        controller.openDirectory(entry.path);
        selectedItems.clear();
      }
      return;
    }
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final isMultiModifier = keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight) ||
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight);
    final isShift = keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);

    if (isMultiModifier) {
      if (selectedItems.items.contains(entry)) {
        selectedItems.remove(entry);
      } else {
        selectedItems.add(entry);
      }
    } else if (isShift && selectedItems.items.isNotEmpty) {
      final indices = selectedItems.items
          .map((e) => entries.indexOf(e))
          .where((i) => i >= 0)
          .toList();
      final targetIdx = entries.indexOf(entry);
      if (targetIdx >= 0) {
        indices.add(targetIdx);
        final minIdx = indices.reduce(min);
        final maxIdx = indices.reduce(max);
        selectedItems.clear();
        for (var i = minIdx; i <= maxIdx; i++) {
          selectedItems.add(entries[i]);
        }
      }
    } else {
      selectedItems.clear();
      selectedItems.add(entry);
    }
  }

  void _toggleCheckbox(Entry entry) {
    _keyboardNode.requestFocus();
    if (selectedItems.items.contains(entry)) {
      selectedItems.remove(entry);
    } else {
      selectedItems.add(entry);
    }
  }

  void _sendSelected() {
    if (!SelectedItems.valid(selectedItems.items)) return;
    final otherSideData = controller.getOtherSideDirectoryData();
    controller.sendFiles(selectedItems, otherSideData);
    selectedItems.clear();
  }

  Future<void> _deleteSelected() async {
    if (!SelectedItems.valid(selectedItems.items)) return;
    await controller.removeAction(selectedItems);
    selectedItems.clear();
  }

  void _showCreateFolderDialog() {
    final currentDir = abbreviateHomePath(
      controller.directory.value.path,
      controller.options.value.home,
    );
    widget.ffi.dialogManager.show((setDialogState, close, context) {
      final l10n = context.vibeL10n;
      void cancel() => close(false);
      return VibeGlassFileNameDialog(
        icon: Icons.create_new_folder_rounded,
        title: l10n.ftActionCreateFolder,
        subtitle: currentDir,
        hintText: l10n.ftCreateFolderHint,
        helperText: l10n.dialogEnterSubmitHint,
        cancelLabel: l10n.commonCancel,
        confirmLabel: l10n.ftDialogCreateAction,
        validator: (value) {
          final raw = value.trim();
          if (raw.isEmpty) return '';
          if (!PathUtil.validName(raw, controller.options.value.isWindows)) {
            return l10n.ftInvalidFolderName;
          }
          return null;
        },
        onConfirmed: (value) async {
          final raw = value.trim();
          if (raw.isEmpty) return;
          controller.createDir(PathUtil.join(
            controller.directory.value.path,
            raw,
            controller.options.value.isWindows,
          ));
          close();
        },
        onCancel: cancel,
      );
    });
  }

  KeyEventResult _onFileListKeyEvent(FocusNode node, KeyEvent event) {
    if (!_keyboardNode.hasPrimaryFocus) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _locationStatus.value == LocationStatus.fileSearchBar) {
      _exitSearchMode();
      return KeyEventResult.handled;
    }
    final allLen = controller.directory.value.entries.length;
    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelectionByKey(-1, false),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelectionByKey(1, false),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
          _moveSelectionByKey(-1, true),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () =>
          _moveSelectionByKey(1, true),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () {},
      const SingleActivator(LogicalKeyboardKey.arrowRight): () {},
      const SingleActivator(LogicalKeyboardKey.pageUp): () =>
          _moveSelectionByKey(_computePageDelta(false), false),
      const SingleActivator(LogicalKeyboardKey.pageDown): () =>
          _moveSelectionByKey(_computePageDelta(true), false),
      const SingleActivator(LogicalKeyboardKey.home): () =>
          _moveSelectionByKey(-allLen, false),
      const SingleActivator(LogicalKeyboardKey.end): () =>
          _moveSelectionByKey(allLen, false),
      const SingleActivator(LogicalKeyboardKey.enter): _openSelectedDirectory,
      const SingleActivator(LogicalKeyboardKey.numpadEnter):
          _openSelectedDirectory,
      const SingleActivator(LogicalKeyboardKey.keyA, meta: true): () =>
          selectedItems.selectAll(_filteredEntries()),
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
          _enterSearchMode,
    };
    for (final entry in bindings.entries) {
      if (entry.key.accepts(event, HardwareKeyboard.instance)) {
        entry.value();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _openSelectedDirectory() {
    final items = selectedItems.items;
    if (items.length != 1 || items.first.isFile) return;
    controller.openDirectory(items.first.path);
    selectedItems.clear();
  }

  int _computePageDelta(bool down) {
    final entries = _filteredEntries();
    if (!_listScroller.hasClients) return down ? 8 : -8;
    final pos = _listScroller.position;
    final first = (pos.pixels / _kRowHeight).ceil();
    final last = ((pos.pixels + pos.viewportDimension) / _kRowHeight).floor() - 1;
    final index = selectedItems.items.isEmpty
        ? -1
        : entries.indexOf(selectedItems.items.last);
    return pageDelta(
      index >= 0 ? index : (down ? -1 : entries.length),
      first,
      last,
      down,
    );
  }

  void _moveSelectionByKey(int delta, bool extend) {
    final entries = _filteredEntries();
    final selection =
        navigateSelection(entries, selectedItems.items, delta, extend);
    if (selection.isEmpty) return;
    selectedItems.items.assignAll(selection.where((e) => !e.isDrive));
    if (!_listScroller.hasClients) return;
    final pos = _listScroller.position;
    final top = entries.indexOf(selection.last) * _kRowHeight;
    final bottom = top + _kRowHeight;
    if (top < pos.pixels) {
      _listScroller.jumpTo(top);
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      _listScroller.jumpTo(bottom - pos.viewportDimension);
    }
  }

  void _jumpToEntry(Entry entry) {
    final entries = _filteredEntries();
    final idx = entries.indexOf(entry);
    if (idx < 0) return;
    selectedItems.clear();
    selectedItems.add(entry);
    if (_listScroller.hasClients) {
      final offset = min(
        max(_listScroller.position.minScrollExtent, idx * _kRowHeight),
        _listScroller.position.maxScrollExtent,
      );
      _listScroller.jumpTo(offset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final dropBorderColor =
        widget.isDropHover && !isLocal ? glass.brandOrbitStart : null;

    return VibeGlassCard(
      borderRadius: 18,
      backgroundColor: glass.isDark
          ? const Color.fromRGBO(22, 31, 51, 0.74)
          : const Color.fromRGBO(255, 255, 255, 0.78),
      borderColor: dropBorderColor,
      child: Stack(
        children: [
          Column(
            children: [
              _buildPaneHeader(glass),
              _buildToolbarRow(glass),
              Divider(height: 1, thickness: 1, color: glass.divider),
              _buildTableHeader(glass),
              Divider(height: 1, thickness: 1, color: glass.divider),
              Expanded(
                child: MouseRegion(
                  onEnter: (_) {
                    widget.mouseFocusScope.value = isLocal
                        ? MouseFocusScope.local
                        : MouseFocusScope.remote;
                    if (!_locationFocus.hasFocus) {
                      _keyboardNode.requestFocus();
                    }
                  },
                  onExit: (_) {
                    widget.mouseFocusScope.value = MouseFocusScope.none;
                  },
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _onFileListKeyEvent,
                    child: _buildFileListBody(glass),
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: glass.divider),
              _buildPaneFooter(glass),
            ],
          ),
          if (widget.isDropHover && !isLocal)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    color: glass.brandOrbitStart.withAlpha(24),
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(
                      color: glass.brandOrbitStart.withAlpha(180),
                      width: 1.5,
                    ),
                  ),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: glass.glassElevated,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: glass.brandOrbitStart.withAlpha(110),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.file_upload_rounded,
                            size: 18,
                            color: glass.brandOrbitStart,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              context.vibeL10n.ftDropToSendHint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: glass.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPaneHeader(VibeGlassTheme glass) {
    final identity = Row(
      mainAxisSize: MainAxisSize.min,
      children: isLocal
          ? [
              _VibeDeviceIconChip(isLocal: true),
              const SizedBox(width: 9),
              Flexible(
                child: Text(
                  widget.deviceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _VibeSideBadge(isLocal: true),
            ]
          : [
              _VibeSideBadge(isLocal: false),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.deviceName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              _VibeDeviceIconChip(isLocal: false),
            ],
    );

    final transferCta = Obx(() {
      final l10n = context.vibeL10n;
      final count = selectedItems.items.length;
      final enabled = SelectedItems.valid(selectedItems.items);
      final label = isLocal
          ? (count > 0 ? l10n.ftSendCount(count) : l10n.ftSend)
          : (count > 0 ? l10n.ftReceiveCount(count) : l10n.ftReceive);
      return _VibeDirectionalCta(
        label: label,
        isLocal: isLocal,
        enabled: enabled,
        onPressed: enabled ? _sendSelected : null,
      );
    });

    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: isLocal
            ? [
                Expanded(child: identity),
                const SizedBox(width: 10),
                transferCta,
              ]
            : [
                transferCta,
                const SizedBox(width: 10),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: identity,
                  ),
                ),
              ],
      ),
    );
  }

  Widget _buildToolbarRow(VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    return Container(
      height: 42,
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      child: Row(
        children: [
          _VibeToolbarIconBtn(
            tooltip: l10n.commonBack,
            icon: Icons.chevron_left_rounded,
            onPressed: () {
              selectedItems.clear();
              controller.goBack();
            },
          ),
          const SizedBox(width: 4),
          _VibeToolbarIconBtn(
            tooltip: l10n.ftToolbarParentDir,
            icon: Icons.arrow_upward_rounded,
            iconSize: 15,
            onPressed: () {
              selectedItems.clear();
              controller.goToParentDirectory();
            },
          ),
          const SizedBox(width: 4),
          _VibeToolbarIconBtn(
            tooltip: l10n.ftToolbarHomeDir,
            icon: Icons.home_outlined,
            iconSize: 16,
            onPressed: () {
              selectedItems.clear();
              controller.goToHomeDirectory();
            },
          ),
          const SizedBox(width: 4),
          _VibeToolbarIconBtn(
            tooltip: l10n.ftToolbarRefresh,
            icon: Icons.refresh_rounded,
            iconSize: 15,
            onPressed: () => controller.refresh(),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Obx(() {
              switch (_locationStatus.value) {
                case LocationStatus.bread:
                  return _buildBreadcrumbCapsule(glass);
                case LocationStatus.pathLocation:
                  return _buildPathEditCapsule(glass);
                case LocationStatus.fileSearchBar:
                  return _buildInlineSearchCapsule(glass);
              }
            }),
          ),
          const SizedBox(width: 8),
          _VibeToolbarIconBtn(
            tooltip: l10n.ftActionCreateFolder,
            icon: Icons.create_new_folder_outlined,
            iconSize: 16,
            onPressed: _showCreateFolderDialog,
          ),
          const SizedBox(width: 4),
          _buildMoreMenuButton(glass),
        ],
      ),
    );
  }

  Widget _buildBreadcrumbCapsule(VibeGlassTheme glass) {
    final fullPath = controller.directory.value.path;
    final homePath = controller.options.value.home;
    final isWin = controller.options.value.isWindows;
    final segments = _buildBreadcrumbSegments(fullPath, homePath, isWin);

    return GestureDetector(
      key: _locationBarKey,
      onTap: _enterPathEdit,
      child: Container(
        height: 32,
        padding: const EdgeInsets.only(left: 10, right: 6),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.06)
              : const Color.fromRGBO(15, 23, 42, 0.04),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.10)
                : const Color.fromRGBO(15, 23, 42, 0.07),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            const _VibeFileBadge(kind: VibeFileKind.folder, size: 15),
            const SizedBox(width: 7),
            Expanded(
              child: Listener(
                onPointerSignal: (e) {
                  if (e is PointerScrollEvent && _breadScroller.hasClients) {
                    _breadScroller.jumpTo(
                      (_breadScroller.offset + e.scrollDelta.dy / 3).clamp(
                        _breadScroller.position.minScrollExtent,
                        _breadScroller.position.maxScrollExtent,
                      ),
                    );
                  }
                },
                child: SingleChildScrollView(
                  controller: _breadScroller,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < segments.length; i++) ...[
                        if (i > 0)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              '›',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: glass.textMuted,
                              ),
                            ),
                          ),
                        InkWell(
                          borderRadius: BorderRadius.circular(5),
                          onTap: () {
                            selectedItems.clear();
                            controller.openDirectory(segments[i].targetPath);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 2,
                            ),
                            child: Text(
                              segments[i].label,
                              style: glass.monoStyle(
                                fontSize: 12,
                                fontWeight: i == segments.length - 1
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: i == segments.length - 1
                                    ? glass.textPrimary
                                    : glass.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Tooltip(
              message: context.vibeL10n.ftFilterTooltip,
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _enterSearchMode,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.08)
                        : const Color.fromRGBO(255, 255, 255, 0.70),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.search_rounded,
                    size: 13.5,
                    color: glass.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_CrumbSegment> _buildBreadcrumbSegments(
    String fullPath,
    String homePath,
    bool isWin,
  ) {
    if (fullPath.isEmpty) return const [];
    final abbreviated = abbreviateHomePath(fullPath, homePath);
    if (!isWin && abbreviated.startsWith('~')) {
      final rest = abbreviated.length > 1
          ? abbreviated.substring(2).split('/').where((s) => s.isNotEmpty)
          : const Iterable<String>.empty();
      final result = <_CrumbSegment>[
        _CrumbSegment(label: '~', targetPath: homePath),
      ];
      var acc = homePath;
      for (final seg in rest) {
        acc = PathUtil.join(acc, seg, false);
        result.add(_CrumbSegment(label: seg, targetPath: acc));
      }
      return result;
    }

    final parts = PathUtil.split(fullPath, isWin);
    final result = <_CrumbSegment>[];
    var acc = '';
    for (final seg in parts) {
      acc = acc.isEmpty ? seg : PathUtil.join(acc, seg, isWin);
      result.add(_CrumbSegment(label: seg, targetPath: acc));
    }
    return result;
  }

  Widget _buildPathEditCapsule(VibeGlassTheme glass) {
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: glass.brandSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(140),
          width: 1.25,
        ),
      ),
      child: Row(
        children: [
          const _VibeFileBadge(kind: VibeFileKind.folder, size: 15),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              focusNode: _locationFocus,
              controller: _pathEditController,
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.textPrimary,
                fontWeight: FontWeight.w500,
              ),
              decoration: const InputDecoration(
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onSubmitted: (path) {
                final trimmed = path.trim();
                if (trimmed.isNotEmpty) {
                  selectedItems.clear();
                  controller.openDirectory(trimmed);
                }
                _locationStatus.value = LocationStatus.bread;
              },
            ),
          ),
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => _locationStatus.value = LocationStatus.bread,
            child: Icon(Icons.close_rounded, size: 14, color: glass.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineSearchCapsule(VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final matchCount = _filteredEntries().length;
    return Container(
      height: 32,
      padding: const EdgeInsets.only(left: 10, right: 6),
      decoration: BoxDecoration(
        color: glass.brandSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(150),
          width: 1.25,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 14, color: glass.brandOrbitStart),
          const SizedBox(width: 7),
          Expanded(
            child: TextField(
              focusNode: _locationFocus,
              controller: _searchController,
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.textPrimary,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                hintText: l10n.ftFilterHint,
                hintStyle: TextStyle(fontSize: 12, color: glass.textMuted),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
              onChanged: (v) {
                selectedItems.clear();
                _searchText.value = v;
              },
            ),
          ),
          if (_searchText.value.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: glass.brandOrbitStart.withAlpha(glass.isDark ? 65 : 32),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                l10n.ftFilterMatchCount(matchCount),
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  color: glass.isDark
                      ? const Color(0xFFC7D2FE)
                      : const Color(0xFF4338CA),
                ),
              ),
            ),
            const SizedBox(width: 5),
          ],
          InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: _exitSearchMode,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.12)
                    : const Color.fromRGBO(15, 23, 42, 0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.close_rounded,
                size: 12,
                color: glass.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  SortBy _nextSortBy(SortBy current) {
    return switch (current) {
      SortBy.name => SortBy.modified,
      SortBy.modified => SortBy.size,
      SortBy.size => SortBy.name,
      SortBy.type => SortBy.name,
    };
  }

  String _sortByLabel(SortBy sortBy, VibeStrings l10n) {
    return switch (sortBy) {
      SortBy.name => l10n.ftColName,
      SortBy.modified => l10n.ftColModified,
      SortBy.size => l10n.ftColSize,
      SortBy.type => l10n.ftColKind,
    };
  }

  Widget _buildMoreMenuButton(VibeGlassTheme glass) {
    return Builder(
      builder: (btnCtx) => _VibeToolbarIconBtn(
        tooltip: context.vibeL10n.ftToolbarMore,
        icon: Icons.more_horiz_rounded,
        iconSize: 16,
        onPressed: () {
          final box = btnCtx.findRenderObject() as RenderBox?;
          final anchor = box != null
              ? box.localToGlobal(Offset(box.size.width, box.size.height + 6))
              : Offset.zero;
          final l10n = context.vibeL10n;
          final activeSort = controller.sortBy.value;
          final nextSort = _nextSortBy(activeSort);
          final arrow = controller.sortAscending ? '↑' : '↓';
          final sortLabel =
              '${l10n.ftMenuSortPrefix} · ${_sortByLabel(activeSort, l10n)} $arrow';
          final nextSortHint = '→ ${_sortByLabel(nextSort, l10n)}';
          final hasValidSelection = SelectedItems.valid(selectedItems.items);
          showVibeGlassContextMenu(
            context: context,
            globalPosition: anchor,
            alignRight: true,
            minWidth: 236,
            entries: [
              VibeGlassMenuToggleItem(
                label: l10n.ftMenuShowHiddenFiles,
                icon: Icons.visibility_outlined,
                value: controller.options.value.showHidden,
                style: VibeGlassMenuToggleStyle.checkmark,
                onChanged: (_) => controller.toggleShowHidden(),
              ),
              VibeGlassMenuItem(
                label: sortLabel,
                icon: Icons.swap_vert_rounded,
                trailingLabel: nextSortHint,
                onTap: () => controller.changeSortStyle(
                  nextSort,
                  isLocal: isLocal,
                  ascending: controller.sortAscending,
                ),
              ),
              VibeGlassMenuItem(
                label: l10n.ftMenuRefresh,
                icon: Icons.refresh_rounded,
                onTap: () => controller.refresh(),
              ),
              VibeGlassMenuItem(
                label: l10n.ftMenuSelectAll,
                icon: Icons.check_box_outlined,
                shortcut: '⌘ A',
                onTap: () => selectedItems.selectAll(_filteredEntries()),
              ),
              VibeGlassMenuItem(
                label: l10n.ftMenuUnselectAll,
                icon: Icons.check_box_outline_blank_rounded,
                onTap: () => selectedItems.clear(),
              ),
              const VibeGlassMenuDivider(),
              VibeGlassMenuItem(
                label: l10n.ftMenuDeleteSelected,
                icon: Icons.delete_outline_rounded,
                danger: true,
                enabled: hasValidSelection,
                onTap: () {
                  if (SelectedItems.valid(selectedItems.items)) {
                    _deleteSelected();
                  }
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTableHeader(VibeGlassTheme glass) {
    return Obx(() {
      final entries = _filteredEntries();
      final selectableCount = entries.where((e) => !e.isDrive).length;
      final allSelected =
          selectableCount > 0 && selectedItems.items.length >= selectableCount;
      final activeSort = controller.sortBy.value;
      final ascending = controller.sortAscending;

      Widget sortHeader({
        required String label,
        required SortBy sortBy,
        TextAlign align = TextAlign.left,
      }) {
        final isActive = activeSort == sortBy;
        return InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () {
            final nextAsc = isActive ? !ascending : true;
            controller.changeSortStyle(
              sortBy,
              isLocal: isLocal,
              ascending: nextAsc,
            );
          },
          child: Row(
            mainAxisAlignment: align == TextAlign.right
                ? MainAxisAlignment.end
                : MainAxisAlignment.start,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                    color: isActive ? glass.textPrimary : glass.textMuted,
                  ),
                ),
              ),
              if (isActive) ...[
                const SizedBox(width: 2),
                Icon(
                  ascending
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 14,
                  color: glass.brandOrbitStart,
                ),
              ],
            ],
          ),
        );
      }

      return Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.03)
            : const Color.fromRGBO(15, 23, 42, 0.02),
        child: Row(
          children: [
            _VibeCheckbox(
              checked: allSelected,
              onTap: () {
                if (allSelected) {
                  selectedItems.clear();
                } else {
                  selectedItems.selectAll(entries);
                }
              },
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 42,
              child: sortHeader(
                label: context.vibeL10n.ftColName,
                sortBy: SortBy.name,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 122,
              child: sortHeader(
                label: context.vibeL10n.ftColModified,
                sortBy: SortBy.modified,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 66,
              child: sortHeader(
                label: context.vibeL10n.ftColKind,
                sortBy: SortBy.type,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 74,
              child: sortHeader(
                label: context.vibeL10n.ftColSize,
                sortBy: SortBy.size,
                align: TextAlign.right,
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildFileListBody(VibeGlassTheme glass) {
    return ListSearchActionListener(
      node: _keyboardNode,
      buffer: _listSearchBuffer,
      onNext: (buffer) {
        final entries = _filteredEntries();
        var skipCount = 0;
        if (selectedItems.items.isNotEmpty) {
          final idx = entries.indexOf(selectedItems.items.first);
          if (idx >= 0) skipCount = idx + 1;
        }
        var found = entries
            .skip(skipCount)
            .where((e) => e.name.toLowerCase().startsWith(buffer));
        if (found.isEmpty) {
          found = entries.where((e) => e.name.toLowerCase().startsWith(buffer));
        }
        if (found.isNotEmpty) {
          _jumpToEntry(found.first);
        }
      },
      onSearch: (buffer) {
        final entries = _filteredEntries();
        final found =
            entries.where((e) => e.name.toLowerCase().startsWith(buffer));
        if (found.isNotEmpty) {
          _jumpToEntry(found.first);
        }
      },
      child: Obx(() {
        final entries = _filteredEntries();
        if (entries.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _searchText.value.isNotEmpty
                      ? Icons.search_off_rounded
                      : Icons.folder_open_rounded,
                  size: 32,
                  color: glass.textMuted.withAlpha(140),
                ),
                const SizedBox(height: 8),
                Text(
                  _searchText.value.isNotEmpty
                      ? context.vibeL10n.ftEmptyNoMatch
                      : context.vibeL10n.ftEmptyDir,
                  style: TextStyle(fontSize: 13, color: glass.textMuted),
                ),
              ],
            ),
          );
        }

        return ListView.builder(
          controller: _listScroller,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          itemExtent: _kRowHeight,
          itemCount: entries.length,
          itemBuilder: (context, index) {
            final entry = entries[index];
            return _VibeFileRow(
              entry: entry,
              selectedItems: selectedItems,
              rightClickEntry: _rightClickEntry,
              onTap: () => _handleRowTap(entry, entries),
              onToggleCheckbox: () => _toggleCheckbox(entry),
              onContextMenu: (pos) => _showRowContextMenu(entry, pos),
            );
          },
        );
      }),
    );
  }

  void _showRowContextMenu(Entry entry, Offset globalPos) {
    final canRename =
        !entry.isDrive && versionCmp(widget.ffi.ffiModel.pi.version, '1.3.0') >= 0;
    final entries = <VibeGlassMenuEntry>[
      if (!entry.isDrive)
        VibeGlassMenuItem(
          label: isLocal
              ? context.vibeL10n.ftContextSendToRemote
              : context.vibeL10n.ftContextReceiveToLocal,
          icon: isLocal
              ? Icons.arrow_forward_rounded
              : Icons.arrow_back_rounded,
          accent: true,
          onTap: () {
            if (!selectedItems.items.contains(entry)) {
              selectedItems.clear();
              selectedItems.add(entry);
            }
            _sendSelected();
          },
        ),
      if (canRename)
        VibeGlassMenuItem(
          label: context.vibeL10n.ftMenuRename,
          icon: Icons.drive_file_rename_outline_rounded,
          onTap: () => controller.renameAction(entry, isLocal),
        ),
      if (!entry.isDrive) ...[
        const VibeGlassMenuDivider(),
        VibeGlassMenuItem(
          label: context.vibeL10n.ftMenuDelete,
          icon: Icons.delete_outline_rounded,
          danger: true,
          onTap: () {
            if (!selectedItems.items.contains(entry)) {
              selectedItems.clear();
              selectedItems.add(entry);
            }
            _deleteSelected();
          },
        ),
      ],
    ];
    if (entries.isEmpty) return;
    _rightClickEntry.value = entry;
    showVibeGlassContextMenu(
      context: context,
      globalPosition: globalPos,
      minWidth: 224,
      entries: entries,
    ).whenComplete(() => _rightClickEntry.value = null);
  }

  Widget _buildPaneFooter(VibeGlassTheme glass) {
    return Obx(() {
      final l10n = context.vibeL10n;
      final total = controller.directory.value.entries.length;
      final filtered = _filteredEntries().length;
      final selected = selectedItems.items.toList(growable: false);
      final isSearching = _locationStatus.value == LocationStatus.fileSearchBar;

      final String leftText;
      if (isSearching && _searchText.value.isNotEmpty) {
        final dirLabel = abbreviateHomePath(
          controller.directory.value.path,
          controller.options.value.home,
        );
        leftText = l10n.ftFooterFiltered(dirLabel, filtered, total);
      } else if (selected.isNotEmpty) {
        leftText = l10n.ftFooterSelected(
          total,
          formatSelectionSummary(selected, l10n),
        );
      } else {
        leftText = isLocal
            ? l10n.ftFooterLocalIdle(total)
            : l10n.ftFooterRemoteIdle(total);
      }

      return Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.02)
            : const Color.fromRGBO(15, 23, 42, 0.015),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                leftText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: glass.textMuted),
              ),
            ),
            const SizedBox(width: 8),
            if (isSearching)
              InkWell(
                onTap: _exitSearchMode,
                child: Text(
                  l10n.ftExitSearch,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: glass.textSecondary,
                  ),
                ),
              )
            else if (selected.isNotEmpty)
              InkWell(
                onTap: _deleteSelected,
                child: Text(
                  l10n.ftDeleteSelected,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: glass.coral,
                  ),
                ),
              )
            else
              InkWell(
                onTap: () => selectedItems.selectAll(_filteredEntries()),
                child: Text(
                  l10n.ftSelectAll,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: glass.textMuted,
                  ),
                ),
              ),
          ],
        ),
      );
    });
  }
}

class _CrumbSegment {
  const _CrumbSegment({required this.label, required this.targetPath});
  final String label;
  final String targetPath;
}

class _VibeFileRow extends StatefulWidget {
  const _VibeFileRow({
    required this.entry,
    required this.selectedItems,
    required this.rightClickEntry,
    required this.onTap,
    required this.onToggleCheckbox,
    required this.onContextMenu,
  });

  final Entry entry;
  final SelectedItems selectedItems;
  final Rx<Entry?> rightClickEntry;
  final VoidCallback onTap;
  final VoidCallback onToggleCheckbox;
  final void Function(Offset globalPos) onContextMenu;

  @override
  State<_VibeFileRow> createState() => _VibeFileRowState();
}

class _VibeFileRowState extends State<_VibeFileRow> {
  bool _hovered = false;
  Offset _secondaryPos = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final entry = widget.entry;
    final kind = classifyVibeFileKind(entry);
    final kindLabel = vibeFileKindLabel(entry, context.vibeL10n);
    final sizeText =
        entry.isFile ? readableFileSize(entry.size.toDouble()) : '--';
    final modifiedText = entry.isDrive || entry.modifiedTime == 0
        ? '--'
        : formatVibeFileTimestamp(entry.lastModified());

    return Obx(() {
      final isSelected = widget.selectedItems.items.contains(entry);
      final isContextTarget = widget.rightClickEntry.value == entry;

      final Color bgColor;
      if (isSelected) {
        bgColor = glass.brandOrbitStart.withAlpha(glass.isDark ? 44 : 28);
      } else if (_hovered) {
        bgColor = glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : const Color.fromRGBO(15, 23, 42, 0.035);
      } else {
        bgColor = Colors.transparent;
      }

      final Border? border;
      if (isSelected || isContextTarget) {
        border = Border.all(
          color: glass.brandOrbitStart.withAlpha(glass.isDark ? 105 : 74),
          width: 1,
        );
      } else {
        border = null;
      }

      return MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onSecondaryTapDown: (d) {
            _secondaryPos = d.globalPosition;
          },
          onSecondaryTap: () => widget.onContextMenu(_secondaryPos),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 1),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(10),
              border: border,
            ),
            child: Row(
              children: [
                if (entry.isDrive)
                  const SizedBox(width: 16)
                else
                  _VibeCheckbox(
                    checked: isSelected,
                    onTap: widget.onToggleCheckbox,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 42,
                  child: Row(
                    children: [
                      _VibeFileBadge(kind: kind, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Tooltip(
                          waitDuration: const Duration(milliseconds: 500),
                          message: entry.name,
                          child: Text(
                            entry.name.nonBreaking,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: isSelected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 122,
                  child: Text(
                    modifiedText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: glass.textSecondary,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 66,
                  child: Text(
                    kindLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: glass.textMuted),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 74,
                  child: Text(
                    sizeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: glass.textSecondary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}

/// Full-width bottom Liquid Glass Transfer Queue Card (`M06` / `M06-Dark`).
/// Automatically collapses to a sleek `112px` drop-ready tray when [jobs] is
/// empty, or expands to a full transfer table with live throughput & actions.
class VibeTransferQueueCard extends StatefulWidget {
  const VibeTransferQueueCard({
    super.key,
    required this.jobs,
    required this.localHomePath,
    required this.remoteHomePath,
    this.onResumeAll,
    this.onClearCompleted,
    this.onCancelAll,
    this.onResumeJob,
    this.onCancelJob,
    this.onRemoveJob,
  });

  final List<JobProgress> jobs;
  final String localHomePath;
  final String remoteHomePath;
  final VoidCallback? onResumeAll;
  final VoidCallback? onClearCompleted;
  final VoidCallback? onCancelAll;
  final void Function(JobProgress job)? onResumeJob;
  final void Function(JobProgress job)? onCancelJob;
  final void Function(JobProgress job)? onRemoveJob;

  @override
  State<VibeTransferQueueCard> createState() => _VibeTransferQueueCardState();
}

class _VibeTransferQueueCardState extends State<VibeTransferQueueCard> {
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final jobs = widget.jobs;
    final activeJobs = jobs
        .where((j) =>
            j.state == JobState.inProgress || j.state == JobState.none)
        .toList(growable: false);
    final pausedJobs =
        jobs.where((j) => j.state == JobState.paused).toList(growable: false);
    final finishedJobs = jobs
        .where((j) => j.state == JobState.done || j.state == JobState.error)
        .toList(growable: false);
    final totalSpeed = activeJobs.fold<double>(
      0.0,
      (sum, j) => sum + (j.speed > 0 ? j.speed : 0.0),
    );

    final double targetHeight;
    if (_collapsed) {
      targetHeight = 46;
    } else if (jobs.isEmpty) {
      targetHeight = 112;
    } else {
      targetHeight = 236;
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      height: targetHeight,
      child: VibeGlassCard(
        borderRadius: 18,
        backgroundColor: glass.isDark
            ? const Color.fromRGBO(22, 31, 51, 0.74)
            : const Color.fromRGBO(255, 255, 255, 0.80),
        child: Column(
          children: [
            _buildHeader(
              glass,
              jobs: jobs,
              activeCount: activeJobs.length,
              pausedCount: pausedJobs.length,
              finishedCount: finishedJobs.length,
              totalSpeed: totalSpeed,
            ),
            if (!_collapsed) ...[
              Divider(height: 1, thickness: 1, color: glass.divider),
              if (jobs.isEmpty)
                Expanded(child: _buildEmptyDropStrip(glass))
              else ...[
                _buildQueueTableHeader(glass),
                Divider(height: 1, thickness: 1, color: glass.divider),
                Expanded(
                  child: ListView.separated(
                    padding: EdgeInsets.zero,
                    itemCount: jobs.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, thickness: 1, color: glass.divider),
                    itemBuilder: (context, idx) =>
                        _buildJobRow(glass, jobs[idx]),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass, {
    required List<JobProgress> jobs,
    required int activeCount,
    required int pausedCount,
    required int finishedCount,
    required double totalSpeed,
  }) {
    final l10n = context.vibeL10n;
    final summaryParts = <String>[];
    if (finishedCount > 0) summaryParts.add(l10n.ftQueueFinished(finishedCount));
    if (pausedCount > 0) summaryParts.add(l10n.ftQueuePaused(pausedCount));

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Icon(
                  Icons.swap_horiz_rounded,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.ftQueueTitle,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(width: 10),
                if (activeCount > 0)
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: glass.brandSoft,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                        border: Border.all(
                          color: glass.brandOrbitStart.withAlpha(64),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: glass.brandOrbitStart,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              totalSpeed > 0
                                  ? l10n.ftQueueActiveWithSpeed(
                                      activeCount,
                                      readableFileSize(totalSpeed),
                                    )
                                  : l10n.ftQueueActive(activeCount),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: glass.monoStyle(
                                fontSize: 11.5,
                                color: glass.isDark
                                    ? const Color(0xFFC7D2FE)
                                    : const Color(0xFF4338CA),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else if (jobs.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.07)
                          : const Color.fromRGBO(15, 23, 42, 0.05),
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                    child: Text(
                      l10n.ftQueueIdle,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: glass.textSecondary,
                      ),
                    ),
                  ),
                if (summaryParts.isNotEmpty) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      summaryParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: glass.textMuted),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (jobs.isEmpty)
            Flexible(
              child: Text(
                l10n.ftQueueReadyHint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 11.5, color: glass.textMuted),
              ),
            )
          else ...[
            if (pausedCount > 0 && widget.onResumeAll != null) ...[
              _VibeQueueActionPill(
                label: l10n.ftQueueResumeAll,
                onPressed: widget.onResumeAll!,
              ),
              const SizedBox(width: 6),
            ],
            if (finishedCount > 0 && widget.onClearCompleted != null) ...[
              _VibeQueueActionPill(
                label: l10n.ftQueueClearCompleted,
                onPressed: widget.onClearCompleted!,
              ),
              const SizedBox(width: 6),
            ],
            if ((activeCount > 0 || pausedCount > 0) &&
                widget.onCancelAll != null) ...[
              _VibeQueueActionPill(
                label: l10n.ftQueueCancelAll,
                danger: true,
                onPressed: widget.onCancelAll!,
              ),
              const SizedBox(width: 6),
            ],
          ],
          const SizedBox(width: 4),
          Tooltip(
            message: _collapsed
                ? l10n.ftQueueExpandTooltip
                : l10n.ftQueueCollapseTooltip,
            child: InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: () => setState(() => _collapsed = !_collapsed),
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.06)
                      : const Color.fromRGBO(15, 23, 42, 0.04),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Icon(
                  _collapsed
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyDropStrip(VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: CustomPaint(
        painter: _DashedBorderPainter(
          color: glass.brandOrbitStart.withAlpha(glass.isDark ? 72 : 55),
          radius: 12,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: glass.brandSoft.withAlpha(glass.isDark ? 26 : 16),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.swap_horiz_rounded,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.ftQueueEmptyTitle,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    l10n.ftQueueEmptyHint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: glass.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQueueTableHeader(VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: glass.textMuted,
    );
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      color: glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.025)
          : const Color.fromRGBO(15, 23, 42, 0.02),
      child: Row(
        children: [
          Expanded(
            flex: 24,
            child: Text(
              l10n.ftQueueColName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 26,
            child: Text(
              l10n.ftQueueColStatus,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 108,
            child: Text(
              l10n.ftColSize,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 16,
            child: Text(
              l10n.ftQueueColSource,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 16,
            child: Text(
              l10n.ftQueueColTarget,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 64,
            child: Text(
              l10n.ftQueueColActions,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildJobRow(VibeGlassTheme glass, JobProgress job) {
    final name = job.fileName.isNotEmpty
        ? job.fileName
        : p.basename(job.jobName);
    final isDelete =
        job.type == JobType.deleteFile || job.type == JobType.deleteDir;
    final kind = isDelete
        ? (job.type == JobType.deleteDir
            ? VibeFileKind.folder
            : classifyVibeFileName(name))
        : classifyVibeFileName(name);

    final fromIsLocal = !job.isRemoteToLocal;
    final fromDirRaw = job.jobName.isNotEmpty ? p.dirname(job.jobName) : '';
    final fromPath = abbreviateHomePath(
      fromDirRaw,
      fromIsLocal ? widget.localHomePath : widget.remoteHomePath,
    );
    final toPath = abbreviateHomePath(
      job.to,
      fromIsLocal ? widget.remoteHomePath : widget.localHomePath,
    );

    final String sizeText;
    if (job.totalSize > 0 && job.state == JobState.inProgress && job.finishedSize > 0) {
      sizeText =
          '${readableFileSize(job.finishedSize.toDouble())} / ${readableFileSize(job.totalSize.toDouble())}';
    } else if (job.totalSize > 0) {
      sizeText = readableFileSize(job.totalSize.toDouble());
    } else {
      sizeText = '--';
    }

    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          // Name
          Expanded(
            flex: 24,
            child: Row(
              children: [
                if (isDelete)
                  Icon(Icons.delete_outline_rounded,
                      size: 18, color: glass.coral)
                else
                  _VibeFileBadge(kind: kind, size: 20),
                const SizedBox(width: 9),
                Expanded(
                  child: Tooltip(
                    waitDuration: const Duration(milliseconds: 500),
                    message: job.jobName.isNotEmpty ? job.jobName : name,
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          // Status & Progress
          Expanded(flex: 26, child: _buildJobStatusCell(glass, job)),
          const SizedBox(width: 12),
          // Size
          SizedBox(
            width: 108,
            child: Text(
              sizeText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11.5,
                color: glass.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 12),
          // Source path
          Expanded(
            flex: 16,
            child: _VibePathChip(
              isLocal: fromIsLocal,
              pathText: fromPath.isEmpty ? '--' : fromPath,
            ),
          ),
          const SizedBox(width: 12),
          // Target path
          Expanded(
            flex: 16,
            child: isDelete
                ? Text('--', style: TextStyle(color: glass.textMuted))
                : _VibePathChip(
                    isLocal: !fromIsLocal,
                    pathText: toPath.isEmpty ? '--' : toPath,
                  ),
          ),
          const SizedBox(width: 12),
          // Actions
          SizedBox(
            width: 64,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (job.state == JobState.paused &&
                    widget.onResumeJob != null) ...[
                  _VibeSmallRowIconBtn(
                    tooltip: context.vibeL10n.ftJobResumeTooltip,
                    icon: Icons.refresh_rounded,
                    accent: true,
                    onPressed: () => widget.onResumeJob!(job),
                  ),
                  const SizedBox(width: 4),
                ],
                if (job.state == JobState.done || job.state == JobState.error)
                  _VibeSmallRowIconBtn(
                    tooltip: context.vibeL10n.ftJobRemoveTooltip,
                    icon: Icons.delete_outline_rounded,
                    onPressed: () => widget.onRemoveJob?.call(job),
                  )
                else
                  _VibeSmallRowIconBtn(
                    tooltip: context.vibeL10n.ftJobCancelTooltip,
                    icon: Icons.close_rounded,
                    onPressed: () => widget.onCancelJob?.call(job),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildJobStatusCell(VibeGlassTheme glass, JobProgress job) {
    final l10n = context.vibeL10n;
    if (job.state == JobState.inProgress && job.type == JobType.transfer) {
      final pct = job.percent.clamp(0.0, 1.0);
      final eta = formatTransferEta(
        finishedBytes: job.finishedSize,
        totalBytes: job.totalSize,
        speedBytesPerSec: job.speed,
        l10n: l10n,
      );
      final speedPart = job.recvJobRes && job.speed > 0
          ? '${readableFileSize(job.speed)}/s'
          : '';
      final meta = [speedPart, eta].where((s) => s.isNotEmpty).join(' · ');

      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  l10n.ftJobTransferring(job.percentText),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: glass.brandOrbitStart,
                  ),
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 11,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 6,
              color: glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.10)
                  : const Color.fromRGBO(15, 23, 42, 0.08),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: pct > 0 ? pct : 0.04,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: glass.orbitGradient,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (job.state == JobState.done) {
      if (job.err == 'cancel') {
        return _statusPill(
          glass,
          icon: Icons.cancel_outlined,
          label: l10n.ftJobCanceled,
          bg: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.08)
              : const Color.fromRGBO(15, 23, 42, 0.06),
          fg: glass.textSecondary,
        );
      }
      if (job.err == 'skipped') {
        return _statusPill(
          glass,
          icon: Icons.skip_next_rounded,
          label: l10n.ftJobSkipped,
          bg: glass.amberSoft,
          fg: glass.isDark ? const Color(0xFFFDE68A) : const Color(0xFFB45309),
        );
      }
      final doneLabel = job.type == JobType.transfer
          ? (job.isRemoteToLocal ? l10n.ftJobReceived : l10n.ftJobSent)
          : l10n.ftJobCompleted;
      return _statusPill(
        glass,
        icon: Icons.check_circle_rounded,
        label: doneLabel,
        bg: glass.mintSoft,
        fg: glass.isDark ? const Color(0xFF6EE7B7) : const Color(0xFF047857),
      );
    }

    if (job.state == JobState.paused) {
      return Row(
        children: [
          _statusPill(
            glass,
            icon: Icons.pause_circle_filled_rounded,
            label: job.totalSize > 0
                ? l10n.ftJobPausedPct(job.percentText)
                : l10n.ftJobPaused,
            bg: glass.amberSoft,
            fg: glass.isDark
                ? const Color(0xFFFDE68A)
                : const Color(0xFFB45309),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              l10n.ftJobPausedHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: glass.textMuted),
            ),
          ),
        ],
      );
    }

    if (job.state == JobState.error) {
      final friendlyErr = formatVibeTransferError(job.err, l10n);
      return Row(
        children: [
          _statusPill(
            glass,
            icon: Icons.error_rounded,
            label: l10n.ftJobFailed,
            bg: glass.coralSoft,
            fg: glass.isDark
                ? const Color(0xFFFDA4AF)
                : const Color(0xFFBE123C),
          ),
          if (friendlyErr.isNotEmpty) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: friendlyErr,
                child: Text(
                  friendlyErr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: glass.textMuted),
                ),
              ),
            ),
          ],
        ],
      );
    }

    return _statusPill(
      glass,
      icon: Icons.schedule_rounded,
      label: l10n.ftJobPending,
      bg: glass.brandSoft,
      fg: glass.brandOrbitStart,
    );
  }

  Widget _statusPill(
    VibeGlassTheme glass, {
    required IconData icon,
    required String label,
    required Color bg,
    required Color fg,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(glass.pillRadius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VibeDeviceIconChip extends StatelessWidget {
  const _VibeDeviceIconChip({required this.isLocal});

  final bool isLocal;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final accent = isLocal ? glass.brandOrbitStart : glass.mint;
    final bg = isLocal ? glass.brandSoft : glass.mintSoft;
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: accent.withAlpha(glass.isDark ? 80 : 52),
          width: 1,
        ),
      ),
      child: Icon(
        isLocal ? Icons.desktop_mac_rounded : Icons.laptop_mac_rounded,
        size: 16,
        color: accent,
      ),
    );
  }
}

class _VibeSideBadge extends StatelessWidget {
  const _VibeSideBadge({required this.isLocal});

  final bool isLocal;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bg = isLocal
        ? (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.08)
            : const Color.fromRGBO(15, 23, 42, 0.06))
        : glass.mintSoft;
    final fg = isLocal
        ? glass.textSecondary
        : (glass.isDark ? const Color(0xFF6EE7B7) : const Color(0xFF047857));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: isLocal
            ? null
            : Border.all(
                color: glass.mint.withAlpha(glass.isDark ? 76 : 64),
                width: 1,
              ),
      ),
      child: Text(
        isLocal ? context.vibeL10n.ftSideLocal : context.vibeL10n.ftSideRemote,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _VibeDirectionalCta extends StatefulWidget {
  const _VibeDirectionalCta({
    required this.label,
    required this.isLocal,
    required this.enabled,
    required this.onPressed,
  });

  final String label;
  final bool isLocal;
  final bool enabled;
  final VoidCallback? onPressed;

  @override
  State<_VibeDirectionalCta> createState() => _VibeDirectionalCtaState();
}

class _VibeDirectionalCtaState extends State<_VibeDirectionalCta> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = widget.enabled;
    final fg = enabled ? Colors.white : glass.textMuted;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: enabled ? glass.orbitGradient : null,
            color: enabled
                ? null
                : (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.05)
                    : const Color.fromRGBO(15, 23, 42, 0.04)),
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: enabled
                ? null
                : Border.all(color: glass.divider, width: 1),
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: glass.brandOrbitStart
                          .withAlpha(_hovered ? 105 : 70),
                      blurRadius: _hovered ? 16 : 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: widget.isLocal
                ? [
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight:
                            enabled ? FontWeight.w700 : FontWeight.w500,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Icon(Icons.arrow_forward_rounded, size: 14, color: fg),
                  ]
                : [
                    Icon(Icons.arrow_back_rounded, size: 14, color: fg),
                    const SizedBox(width: 5),
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight:
                            enabled ? FontWeight.w700 : FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ],
          ),
        ),
      ),
    );
  }
}

class _VibeToolbarIconBtn extends StatefulWidget {
  const _VibeToolbarIconBtn({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconSize = 18,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final double iconSize;

  @override
  State<_VibeToolbarIconBtn> createState() => _VibeToolbarIconBtnState();
}

class _VibeToolbarIconBtnState extends State<_VibeToolbarIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: _hovered
                  ? (glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.13)
                      : Colors.white)
                  : (glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.07)
                      : glass.glassElevated),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.11)
                    : const Color.fromRGBO(15, 23, 42, 0.08),
                width: 1,
              ),
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: glass.isDark
                  ? const Color(0xFFCBD5E1)
                  : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _VibeCheckbox extends StatelessWidget {
  const _VibeCheckbox({required this.checked, required this.onTap});

  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 110),
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: checked ? glass.brandOrbitStart : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: checked
                ? glass.brandOrbitStart
                : glass.textMuted.withAlpha(125),
            width: 1.25,
          ),
        ),
        child: checked
            ? const Icon(Icons.check_rounded, size: 12, color: Colors.white)
            : null,
      ),
    );
  }
}

class _VibeFileBadge extends StatelessWidget {
  const _VibeFileBadge({required this.kind, this.size = 20});

  final VibeFileKind kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (kind == VibeFileKind.folder) {
      return Icon(
        Icons.folder_rounded,
        size: size,
        color: const Color(0xFF38BDF8),
      );
    }
    if (kind == VibeFileKind.drive) {
      return Icon(
        Icons.storage_rounded,
        size: size - 1,
        color: const Color(0xFF64748B),
      );
    }

    final Color bg;
    final Color border;
    final Color fg;
    final IconData glyph;
    switch (kind) {
      case VibeFileKind.archive:
        bg = const Color(0xFFFEF3C7);
        border = const Color(0xFFF59E0B);
        fg = const Color(0xFFD97706);
        glyph = Icons.inventory_2_outlined;
        break;
      case VibeFileKind.code:
        bg = const Color(0xFFEEF2FF);
        border = const Color(0xFF6366F1);
        fg = const Color(0xFF4F46E5);
        glyph = Icons.code_rounded;
        break;
      case VibeFileKind.image:
        bg = const Color(0xFFE6FBF3);
        border = const Color(0xFF10B981);
        fg = const Color(0xFF059669);
        glyph = Icons.image_outlined;
        break;
      case VibeFileKind.shell:
        bg = const Color(0xFF0F172A);
        border = const Color(0xFF334155);
        fg = const Color(0xFF38BDF8);
        glyph = Icons.terminal_rounded;
        break;
      case VibeFileKind.doc:
      case VibeFileKind.folder:
      case VibeFileKind.drive:
        bg = const Color(0xFFF1F5F9);
        border = const Color(0xFF94A3B8);
        fg = const Color(0xFF64748B);
        glyph = Icons.description_outlined;
        break;
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: border, width: 1),
      ),
      child: Icon(glyph, size: size * 0.62, color: fg),
    );
  }
}

class _VibePathChip extends StatelessWidget {
  const _VibePathChip({required this.isLocal, required this.pathText});

  final bool isLocal;
  final String pathText;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        _VibeSideBadge(isLocal: isLocal),
        const SizedBox(width: 6),
        Expanded(
          child: Tooltip(
            waitDuration: const Duration(milliseconds: 500),
            message: pathText,
            child: Text(
              pathText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11.5,
                color: glass.textSecondary,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _VibeQueueActionPill extends StatelessWidget {
  const _VibeQueueActionPill({
    required this.label,
    required this.onPressed,
    this.danger = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onPressed,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: danger
              ? glass.coralSoft
              : (glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.07)
                  : const Color.fromRGBO(255, 255, 255, 0.78)),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: danger ? glass.coral.withAlpha(80) : glass.divider,
            width: 1,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: danger
                  ? (glass.isDark
                      ? const Color(0xFFFDA4AF)
                      : const Color(0xFFE11D48))
                  : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _VibeSmallRowIconBtn extends StatelessWidget {
  const _VibeSmallRowIconBtn({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.accent = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onPressed,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: accent
                ? glass.brandSoft
                : (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.06)
                    : const Color.fromRGBO(15, 23, 42, 0.04)),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: accent
                  ? glass.brandOrbitStart.withAlpha(80)
                  : glass.divider,
              width: 1,
            ),
          ),
          child: Icon(
            icon,
            size: 14.5,
            color: accent ? glass.brandOrbitStart : glass.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    const dashWidth = 5.0;
    const dashGap = 5.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = min(distance + dashWidth, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashWidth + dashGap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}
