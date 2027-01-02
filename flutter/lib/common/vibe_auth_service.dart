import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/user_model.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;

const String _devApiOverride = String.fromEnvironment('VR_DEV_API_SERVER');

/// Trims whitespace and trailing slashes from an API base URL.
///
/// In non-debug builds (`!isDebugMode`), rejects any URL that does not start
/// with `https://` (case-insensitive) by returning an empty string.
String sanitizeApiBaseUrl(String raw, {bool isDebugMode = kDebugMode}) {
  var cleaned = raw.trim();
  while (cleaned.endsWith('/')) {
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  if (cleaned.isEmpty) return '';
  if (!isDebugMode && !cleaned.toLowerCase().startsWith('https://')) {
    return '';
  }
  return cleaned;
}

/// Strips non-digits and optional leading `86` country prefix from a Mainland
/// China phone string.
String normalizeChinaPhone(String raw) {
  var digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.length == 13 && digits.startsWith('86')) {
    digits = digits.substring(2);
  }
  return digits;
}

/// Returns true iff [raw] normalizes to a valid 11-digit Mainland China mobile
/// number (`^1[3-9]\d{9}$`).
bool isValidChinaPhone(String raw) {
  return RegExp(r'^1[3-9]\d{9}$').hasMatch(normalizeChinaPhone(raw));
}

/// Formats up to 11 digits as `3-4-4` (`138 0013 8000`).
String formatChinaPhone(String raw) {
  final normalized = normalizeChinaPhone(raw);
  final digits =
      normalized.length > 11 ? normalized.substring(0, 11) : normalized;
  if (digits.length <= 3) return digits;
  if (digits.length <= 7) {
    return '${digits.substring(0, 3)} ${digits.substring(3)}';
  }
  return '${digits.substring(0, 3)} ${digits.substring(3, 7)} ${digits.substring(7)}';
}

/// Returns a masked phone string (`138****8000`) suitable for UI & logs.
String maskChinaPhone(String raw) {
  final digits = normalizeChinaPhone(raw);
  if (digits.length < 7) return raw;
  return '${digits.substring(0, 3)}****${digits.substring(digits.length - 4)}';
}

/// Normalizes an invite code to uppercase alphanumeric characters without
/// dashes or whitespace (e.g. `vr26-k8m9` -> `VR26K8M9`).
String normalizeInviteCode(String raw) {
  return raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

/// Formats an 8-character invite code as `XXXX-XXXX` (`VR26-K8M9`).
String formatInviteCode(String raw) {
  final clean = normalizeInviteCode(raw);
  final capped = clean.length > 8 ? clean.substring(0, 8) : clean;
  if (capped.length <= 4) return capped;
  return '${capped.substring(0, 4)}-${capped.substring(4)}';
}

/// Normalizes a VIP access pass code to uppercase ASCII alphanumeric characters
/// without hyphens or whitespace (e.g. `a7k9-m2p4-x8n3-q5w6` -> `A7K9M2P4X8N3Q5W6`).
String normalizeAccessPassCode(String raw) {
  return raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

/// Formats up to 16 normalized access pass characters in groups of 4 joined by
/// hyphens (`XXXX-XXXX-XXXX-XXXX`).
String formatAccessPassCode(String raw) {
  final clean = normalizeAccessPassCode(raw);
  final capped = clean.length > 16 ? clean.substring(0, 16) : clean;
  final buf = StringBuffer();
  for (var i = 0; i < capped.length; i++) {
    if (i > 0 && i % 4 == 0) {
      buf.write('-');
    }
    buf.write(capped[i]);
  }
  return buf.toString();
}

final RegExp _strictPassCodeRe = RegExp(r'^[A-Z0-9]{16}$');
final RegExp _onlyPassInputCharsRe = RegExp(r'^[A-Za-z0-9\-\s]+$');
final RegExp _embeddedUriRe =
    RegExp(r'[a-zA-Z][a-zA-Z0-9+.-]*://[^\s\u4e00-\u9fff]+');
final RegExp _formattedPassInTextRe = RegExp(
  r'(?<![A-Za-z0-9\-])[A-Za-z0-9]{4}\s*-\s*[A-Za-z0-9]{4}\s*-\s*[A-Za-z0-9]{4}\s*-\s*[A-Za-z0-9]{4}(?![A-Za-z0-9\-])',
);
final RegExp _barePassInTextRe =
    RegExp(r'(?<![A-Za-z0-9\-])[A-Za-z0-9]{16}(?![A-Za-z0-9\-])');

String _validateStrictPassCode(String candidate) {
  if (!_onlyPassInputCharsRe.hasMatch(candidate.trim())) {
    return '';
  }
  final normalized = normalizeAccessPassCode(candidate);
  return _strictPassCodeRe.hasMatch(normalized) ? normalized : '';
}

/// Extracts and validates a 16-character ASCII `[A-Z0-9]` VIP access pass code
/// from a raw code, formatted code, `viberemote://activate?code=...` URI, or
/// full pasted share message. Returns `''` if no valid 16-char code is present.
String extractPassCodeFromInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  // 1. Direct code-only input (strictly reject wrong lengths or non-ASCII).
  if (_onlyPassInputCharsRe.hasMatch(trimmed)) {
    return _validateStrictPassCode(trimmed);
  }

  // 2. Embedded or standalone URI containing a `code=` query parameter.
  for (final match in _embeddedUriRe.allMatches(trimmed)) {
    var token = match.group(0) ?? '';
    token = token.replaceAll(RegExp(r'''[.,;:)\]}>'"」】》]+$'''), '');
    final parsed = Uri.tryParse(token);
    if (parsed != null) {
      final rawParam = parsed.queryParameters['code'];
      if (rawParam != null) {
        final validated = _validateStrictPassCode(rawParam);
        if (validated.isNotEmpty) return validated;
      }
    }
  }

  // Also inspect whole string directly as a URI if it wasn't matched above.
  final directUri = Uri.tryParse(trimmed);
  if (directUri != null && directUri.hasQuery) {
    final rawParam = directUri.queryParameters['code'];
    if (rawParam != null) {
      final validated = _validateStrictPassCode(rawParam);
      if (validated.isNotEmpty) return validated;
    }
  }

  // 3. Formatted `XXXX-XXXX-XXXX-XXXX` inside share text.
  for (final match in _formattedPassInTextRe.allMatches(trimmed)) {
    final validated = _validateStrictPassCode(match.group(0) ?? '');
    if (validated.isNotEmpty) return validated;
  }

  // 4. Standalone 16-char alphanumeric token inside share text.
  for (final match in _barePassInTextRe.allMatches(trimmed)) {
    final validated = _validateStrictPassCode(match.group(0) ?? '');
    if (validated.isNotEmpty) return validated;
  }

  return '';
}

const Set<String> _sensitiveUriQueryKeys = {
  'code',
  'password',
  'token',
  'access_token',
};

/// Redacts sensitive query parameters (`code`, `password`, `token`,
/// `access_token`) or any `activate` authority URI before writing to logs.
String redactSensitiveUriForLog(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';

  final parsed = Uri.tryParse(trimmed);
  if (parsed != null && parsed.hasScheme) {
    final isActivate = parsed.authority.toLowerCase() == 'activate';
    final hasSensitiveQuery = parsed.queryParameters.keys
        .any((k) => _sensitiveUriQueryKeys.contains(k.toLowerCase()));
    if (!isActivate && !hasSensitiveQuery) {
      return trimmed;
    }
    final sanitizedParams = <String>[];
    for (final entry in parsed.queryParameters.entries) {
      final keyLower = entry.key.toLowerCase();
      final val = (isActivate || _sensitiveUriQueryKeys.contains(keyLower))
          ? 'REDACTED'
          : Uri.encodeQueryComponent(entry.value);
      sanitizedParams.add('${Uri.encodeQueryComponent(entry.key)}=$val');
    }
    final queryPart =
        sanitizedParams.isEmpty ? '' : '?${sanitizedParams.join('&')}';
    return '${parsed.scheme}://${parsed.authority}${parsed.path}$queryPart';
  }

  final lower = trimmed.toLowerCase();
  if (lower.contains('activate') ||
      lower.contains('code=') ||
      lower.contains('password=') ||
      lower.contains('token=')) {
    return 'REDACTED_URI';
  }
  return trimmed;
}

/// Computes short avatar initials for Chinese and Latin display names
/// (e.g. `"张三"` -> `"张"`, `"Chun Yang"` -> `"CY"`, `"ChunYang"` -> `"CY"`,
/// `"Chunyang"` -> `"CH"`).
String computeAvatarInitials(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'V';
  final firstRune = trimmed.runes.first;
  if (firstRune >= 0x4E00 && firstRune <= 0x9FFF) {
    return String.fromCharCode(firstRune);
  }
  final tokens = trimmed
      .split(RegExp(r'[\s_\-]+'))
      .where((part) => part.isNotEmpty)
      .toList(growable: false);
  if (tokens.length >= 2) {
    final a = String.fromCharCode(tokens[0].runes.first);
    final b = String.fromCharCode(tokens[1].runes.first);
    return '$a$b'.toUpperCase();
  }
  final single = tokens.isNotEmpty ? tokens[0] : trimmed;
  if (single.length == 1) return single.toUpperCase();
  // Support camelCase initials like "ChunYang" -> "CY".
  for (var i = 1; i < single.length; i++) {
    final code = single.codeUnitAt(i);
    if (code >= 65 && code <= 90) {
      return '${single[0].toUpperCase()}${single[i]}';
    }
  }
  return single.substring(0, 2).toUpperCase();
}

/// Input formatter that keeps up to 11 digits and formats them as `3-4-4`.
class ChinaPhoneInputFormatter extends TextInputFormatter {
  const ChinaPhoneInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final normalized = normalizeChinaPhone(newValue.text);
    final digits =
        normalized.length > 11 ? normalized.substring(0, 11) : normalized;
    final formatted = formatChinaPhone(digits);

    // Count how many digits preceded the cursor in the new input.
    final rawCursor = newValue.selection.end.clamp(0, newValue.text.length);
    var digitsBeforeCursor = newValue.text
        .substring(0, rawCursor)
        .replaceAll(RegExp(r'[^0-9]'), '')
        .length;
    if (newValue.text.replaceAll(RegExp(r'[^0-9]'), '').length == 13 &&
        newValue.text.replaceAll(RegExp(r'[^0-9]'), '').startsWith('86')) {
      digitsBeforeCursor = (digitsBeforeCursor - 2).clamp(0, digits.length);
    }
    digitsBeforeCursor = digitsBeforeCursor.clamp(0, digits.length);

    var targetOffset = digitsBeforeCursor;
    if (digitsBeforeCursor > 7) {
      targetOffset += 2;
    } else if (digitsBeforeCursor > 3) {
      targetOffset += 1;
    }
    targetOffset = targetOffset.clamp(0, formatted.length);

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: targetOffset),
    );
  }
}

/// Input formatter for 8-char invite codes formatted as `XXXX-XXXX`.
class InviteCodeInputFormatter extends TextInputFormatter {
  const InviteCodeInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final clean = normalizeInviteCode(newValue.text);
    final capped = clean.length > 8 ? clean.substring(0, 8) : clean;
    final formatted = formatInviteCode(capped);
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

class VibeAuthConfig {
  const VibeAuthConfig({
    this.smsEnabled = true,
    this.registrationMode = 'invite',
    this.inviteRequiredForSignup = true,
    this.codeLength = 6,
    this.cooldownSeconds = 60,
    this.termsUrl = '',
    this.privacyUrl = '',
  });

  final bool smsEnabled;
  final String registrationMode;
  final bool inviteRequiredForSignup;
  final int codeLength;
  final int cooldownSeconds;
  final String termsUrl;
  final String privacyUrl;

  String registrationModeHint([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    switch (registrationMode) {
      case 'open':
        return s.authRegistrationOpenHint;
      case 'closed':
        return s.authRegistrationClosedHint;
      case 'invite':
      default:
        return s.authRegistrationInviteHint;
    }
  }

  String get footerHintText => registrationModeHint();

  factory VibeAuthConfig.fromJson(Map<String, dynamic> json) {
    final mode = (json['registration_mode'] ?? 'invite').toString().trim();
    return VibeAuthConfig(
      smsEnabled: json['sms_enabled'] != false,
      registrationMode: mode.isEmpty ? 'invite' : mode,
      inviteRequiredForSignup: json['invite_required_for_signup'] == true ||
          mode == 'invite',
      codeLength: (json['code_length'] as num?)?.toInt() ?? 6,
      cooldownSeconds: (json['cooldown_seconds'] as num?)?.toInt() ?? 60,
      termsUrl: (json['terms_url'] ?? '').toString().trim(),
      privacyUrl: (json['privacy_url'] ?? '').toString().trim(),
    );
  }
}

class VibeCaptchaChallenge {
  const VibeCaptchaChallenge({
    required this.challengeId,
    required this.targetRatio,
    required this.expiresIn,
  });

  final String challengeId;
  final double targetRatio;
  final int expiresIn;

  factory VibeCaptchaChallenge.fromJson(Map<String, dynamic> json) {
    final rawRatio = (json['target_ratio'] as num?)?.toDouble() ?? 0.72;
    return VibeCaptchaChallenge(
      challengeId: (json['challenge_id'] ?? '').toString(),
      targetRatio: rawRatio.clamp(0.15, 0.95),
      expiresIn: (json['expires_in'] as num?)?.toInt() ?? 120,
    );
  }
}

class VibeCaptchaSubmission {
  const VibeCaptchaSubmission({
    required this.challengeId,
    required this.ratio,
    required this.durationMs,
  });

  final String challengeId;
  final double ratio;
  final int durationMs;

  Map<String, dynamic> toJson() => {
        'challenge_id': challengeId,
        'ratio': double.parse(ratio.toStringAsFixed(4)),
        'duration_ms': durationMs,
      };
}

class VibeSmsSendResult {
  const VibeSmsSendResult({
    required this.ok,
    required this.maskedPhone,
    required this.cooldownSeconds,
    required this.validSeconds,
  });

  final bool ok;
  final String maskedPhone;
  final int cooldownSeconds;
  final int validSeconds;

  factory VibeSmsSendResult.fromJson(Map<String, dynamic> json) {
    return VibeSmsSendResult(
      ok: json['ok'] != false,
      maskedPhone: (json['masked_phone'] ?? '').toString(),
      cooldownSeconds: (json['cooldown_seconds'] as num?)?.toInt() ?? 60,
      validSeconds: (json['valid_seconds'] as num?)?.toInt() ?? 300,
    );
  }
}

class VibeUserProfile {
  const VibeUserProfile({
    required this.uid,
    required this.name,
    required this.displayName,
    required this.maskedPhone,
    this.avatar = '',
    this.avatarColor = 'orbit',
    this.role = 'user',
    this.status = 1,
    this.isAdmin = false,
    this.maxDevices = 5,
    this.boundDevicesCount = 0,
    this.allowPasswordless = true,
    this.onboardingDone = true,
    this.info = const {},
  });

  final String uid;
  final String name;
  final String displayName;
  final String maskedPhone;
  final String avatar;
  final String avatarColor;
  final String role;
  final int status;
  final bool isAdmin;
  final int maxDevices;
  final int boundDevicesCount;
  final bool allowPasswordless;
  final bool onboardingDone;
  final Map<String, dynamic> info;

  bool get hasAdminRole => role == 'admin' || isAdmin;

  String get effectiveDisplayName {
    final d = displayName.trim();
    if (d.isNotEmpty) return d;
    final p = maskedPhone.trim();
    if (p.isNotEmpty) return p;
    return name.trim();
  }

  VibeUserProfile copyWith({
    String? uid,
    String? name,
    String? displayName,
    String? maskedPhone,
    String? avatar,
    String? avatarColor,
    String? role,
    int? status,
    bool? isAdmin,
    int? maxDevices,
    int? boundDevicesCount,
    bool? allowPasswordless,
    bool? onboardingDone,
    Map<String, dynamic>? info,
  }) {
    return VibeUserProfile(
      uid: uid ?? this.uid,
      name: name ?? this.name,
      displayName: displayName ?? this.displayName,
      maskedPhone: maskedPhone ?? this.maskedPhone,
      avatar: avatar ?? this.avatar,
      avatarColor: avatarColor ?? this.avatarColor,
      role: role ?? this.role,
      status: status ?? this.status,
      isAdmin: isAdmin ?? this.isAdmin,
      maxDevices: maxDevices ?? this.maxDevices,
      boundDevicesCount: boundDevicesCount ?? this.boundDevicesCount,
      allowPasswordless: allowPasswordless ?? this.allowPasswordless,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      info: info ?? this.info,
    );
  }

  factory VibeUserProfile.fromJson(Map<String, dynamic> json) {
    final role = (json['role'] ?? 'user').toString().trim();
    final isAdmin = json['is_admin'] == true || role == 'admin';
    final rawInfo = json['info'];
    return VibeUserProfile(
      uid: (json['uid'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      displayName: (json['display_name'] ?? '').toString(),
      maskedPhone: (json['masked_phone'] ?? '').toString(),
      avatar: (json['avatar'] ?? '').toString(),
      avatarColor: (json['avatar_color'] ?? 'orbit').toString(),
      role: role.isEmpty ? (isAdmin ? 'admin' : 'user') : role,
      status: (json['status'] as num?)?.toInt() ?? 1,
      isAdmin: isAdmin,
      maxDevices: (json['max_devices'] as num?)?.toInt() ?? 5,
      boundDevicesCount: (json['bound_devices_count'] as num?)?.toInt() ?? 0,
      allowPasswordless: json['allow_passwordless'] != false,
      onboardingDone: json['onboarding_done'] != false,
      info: rawInfo is Map ? Map<String, dynamic>.from(rawInfo) : const {},
    );
  }

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'name': name,
        'display_name': displayName,
        'masked_phone': maskedPhone,
        'avatar': avatar,
        'avatar_color': avatarColor,
        'role': role,
        'status': status,
        'is_admin': hasAdminRole,
        'max_devices': maxDevices,
        'bound_devices_count': boundDevicesCount,
        'allow_passwordless': allowPasswordless,
        'onboarding_done': onboardingDone,
        'info': info,
      };
}

class VibeLoginResult {
  const VibeLoginResult({
    required this.accessToken,
    required this.isNewUser,
    required this.deviceBound,
    required this.deviceQuotaExceeded,
    required this.user,
  });

  final String accessToken;
  final bool isNewUser;
  final bool deviceBound;
  final bool deviceQuotaExceeded;
  final VibeUserProfile user;

  factory VibeLoginResult.fromJson(Map<String, dynamic> json) {
    final rawUser = json['user'];
    if (rawUser is! Map) {
      throw const VibeAuthException(
        statusCode: 500,
        errorCode: 'INVALID_RESPONSE',
        message: 'Invalid login response format',
      );
    }
    return VibeLoginResult(
      accessToken: (json['access_token'] ?? '').toString(),
      isNewUser: json['is_new_user'] == true,
      deviceBound: json['device_bound'] == true,
      deviceQuotaExceeded: json['device_quota_exceeded'] == true,
      user: VibeUserProfile.fromJson(Map<String, dynamic>.from(rawUser)),
    );
  }
}

class VibeMeResponse {
  const VibeMeResponse({
    required this.user,
    required this.currentDeviceId,
  });

  final VibeUserProfile user;
  final String currentDeviceId;

  factory VibeMeResponse.fromJson(Map<String, dynamic> json) {
    final rawUser = json['user'];
    final userMap = rawUser is Map
        ? Map<String, dynamic>.from(rawUser)
        : Map<String, dynamic>.from(json);
    return VibeMeResponse(
      user: VibeUserProfile.fromJson(userMap),
      currentDeviceId: (json['current_device_id'] ?? '').toString(),
    );
  }
}

class VibeAccountDevice {
  const VibeAccountDevice({
    required this.deviceId,
    this.alias = '',
    this.hostname = '',
    this.os = '',
    this.platform = '',
    this.online = false,
    this.isCurrent = false,
    this.hasActiveSession = false,
    this.bound = true,
    this.lastSeenAt = 0,
    this.lastHeartbeatAt = 0,
  });

  final String deviceId;
  final String alias;
  final String hostname;
  final String os;
  final String platform;
  final bool online;
  final bool isCurrent;
  final bool hasActiveSession;
  final bool bound;
  final int lastSeenAt;
  final int lastHeartbeatAt;

  String get displayTitle {
    if (alias.trim().isNotEmpty) return alias.trim();
    if (hostname.trim().isNotEmpty) return hostname.trim();
    return formatID(deviceId);
  }

  String get platformLabel {
    final raw = platform.trim().isNotEmpty ? platform.trim() : os.trim();
    if (raw.isEmpty) return 'macOS';
    final lower = raw.toLowerCase();
    if (lower.contains('mac') || lower.contains('darwin')) return 'macOS';
    if (lower.contains('android')) return 'Android';
    if (lower.contains('ios') ||
        lower.contains('iphone') ||
        lower.contains('ipad')) {
      return 'iOS';
    }
    return raw;
  }

  VibeDeviceFormFactor get formFactor {
    final combined =
        '${alias.toLowerCase()} ${hostname.toLowerCase()} ${platform.toLowerCase()} ${os.toLowerCase()}';
    if (combined.contains('iphone') ||
        combined.contains('ipad') ||
        combined.contains('ios') ||
        combined.contains('android')) {
      return VibeDeviceFormFactor.mobile;
    }
    if (combined.contains('studio') ||
        combined.contains('mini') ||
        combined.contains('imac') ||
        combined.contains('mac pro')) {
      return VibeDeviceFormFactor.desktop;
    }
    if (combined.contains('macbook') ||
        combined.contains('macos') ||
        combined.contains('mac os') ||
        combined.contains('darwin')) {
      return VibeDeviceFormFactor.laptop;
    }
    return VibeDeviceFormFactor.other;
  }

  /// Natural consumer-facing activity label (never exposes engineering terms).
  String activityLabel(int serverTime, [VibeStrings? l10n]) {
    return formatRelativeActiveTime(
      online: online,
      lastHeartbeatAt: lastHeartbeatAt,
      lastSeenAt: lastSeenAt,
      serverTime: serverTime,
      l10n: l10n,
    );
  }

  factory VibeAccountDevice.fromJson(Map<String, dynamic> json) {
    return VibeAccountDevice(
      deviceId: trimID((json['device_id'] ?? json['id'] ?? '').toString()),
      alias: (json['alias'] ?? '').toString(),
      hostname: (json['hostname'] ?? '').toString(),
      os: (json['os'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      online: json['online'] == true,
      isCurrent: json['is_current'] == true,
      hasActiveSession: json['has_active_session'] == true,
      bound: json['bound'] != false,
      lastSeenAt: (json['last_seen_at'] as num?)?.toInt() ?? 0,
      lastHeartbeatAt: (json['last_heartbeat_at'] as num?)?.toInt() ?? 0,
    );
  }
}

class VibeAccountDevicesResponse {
  const VibeAccountDevicesResponse({
    required this.devices,
    required this.maxDevices,
    required this.boundCount,
    required this.serverTime,
  });

  final List<VibeAccountDevice> devices;
  final int maxDevices;
  final int boundCount;
  final int serverTime;

  factory VibeAccountDevicesResponse.fromJson(Map<String, dynamic> json) {
    final rawList = json['devices'];
    final devices = <VibeAccountDevice>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          final parsed =
              VibeAccountDevice.fromJson(Map<String, dynamic>.from(item));
          if (parsed.deviceId.isNotEmpty) {
            devices.add(parsed);
          }
        }
      }
    }
    return VibeAccountDevicesResponse(
      devices: devices,
      maxDevices: (json['max_devices'] as num?)?.toInt() ?? 5,
      boundCount: (json['bound_count'] as num?)?.toInt() ?? devices.length,
      serverTime: (json['server_time'] as num?)?.toInt() ?? 0,
    );
  }
}

class VibeInviteItem {
  const VibeInviteItem({
    required this.code,
    required this.maxUses,
    required this.usedCount,
    this.note = '',
    this.expiresAt,
    this.revoked = false,
    this.createdAt = 0,
  });

  final String code;
  final int maxUses;
  final int usedCount;
  final String note;
  final int? expiresAt;
  final bool revoked;
  final int createdAt;

  String get formattedCode => formatInviteCode(code);

  bool get isExhausted => usedCount >= maxUses;

  bool get isExpired {
    final exp = expiresAt;
    if (exp == null || exp <= 0) return false;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return nowSec >= exp;
  }

  bool get isActive => !revoked && !isExhausted && !isExpired;

  factory VibeInviteItem.fromJson(Map<String, dynamic> json) {
    return VibeInviteItem(
      code: normalizeInviteCode((json['code'] ?? '').toString()),
      maxUses: (json['max_uses'] as num?)?.toInt() ?? 1,
      usedCount: (json['used_count'] as num?)?.toInt() ?? 0,
      note: (json['note'] ?? '').toString(),
      expiresAt: (json['expires_at'] as num?)?.toInt(),
      revoked: json['revoked'] == true,
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    );
  }
}

class VibeAccessPassItem {
  const VibeAccessPassItem({
    required this.id,
    required this.userId,
    required this.displayName,
    required this.codeHint,
    required this.maxUses,
    required this.usedCount,
    required this.remainingUses,
    required this.maxDevices,
    required this.boundDevicesCount,
    required this.activeSessionsCount,
    required this.userStatus,
    this.note = '',
    this.createdAt = 0,
    this.expiresAt = 0,
    this.revoked = false,
    this.expired = false,
    bool isActive = true,
  }) : _serverIsActive = isActive;

  final String id;
  final String userId;
  final String displayName;
  final String codeHint;
  final int maxUses;
  final int usedCount;
  final int remainingUses;
  final int maxDevices;
  final int boundDevicesCount;
  final int activeSessionsCount;
  final String userStatus;
  final String note;
  final int createdAt;
  final int expiresAt;
  final bool revoked;
  final bool expired;
  final bool _serverIsActive;

  bool get isRevoked => revoked;
  bool get isDisabled => userStatus.toLowerCase() == 'disabled';
  bool get isExhausted => remainingUses <= 0 || usedCount >= maxUses;

  bool get isExpired {
    if (expired) return true;
    if (expiresAt <= 0) return false;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return nowSec >= expiresAt;
  }

  bool get isActive =>
      _serverIsActive && !isRevoked && !isExpired && !isExhausted && !isDisabled;

  factory VibeAccessPassItem.fromJson(Map<String, dynamic> json) {
    final maxUses = (json['max_uses'] as num?)?.toInt() ?? 1;
    final usedCount = (json['used_count'] as num?)?.toInt() ?? 0;
    final remaining = (json['remaining_uses'] as num?)?.toInt() ??
        (maxUses - usedCount).clamp(0, maxUses);
    final revoked = json['revoked'] == true;
    final expired = json['expired'] == true;
    final userStatus = (json['user_status'] ?? 'active').toString();
    final isActive = json.containsKey('is_active')
        ? json['is_active'] == true
        : (!revoked &&
            !expired &&
            remaining > 0 &&
            userStatus.toLowerCase() != 'disabled');
    return VibeAccessPassItem(
      id: (json['id'] ?? '').toString(),
      userId: (json['user_id'] ?? '').toString(),
      displayName: (json['display_name'] ?? '').toString(),
      codeHint: (json['code_hint'] ?? '').toString(),
      maxUses: maxUses,
      usedCount: usedCount,
      remainingUses: remaining,
      maxDevices: (json['max_devices'] as num?)?.toInt() ?? 10,
      boundDevicesCount: (json['bound_devices_count'] as num?)?.toInt() ?? 0,
      activeSessionsCount:
          (json['active_sessions_count'] as num?)?.toInt() ?? 0,
      userStatus: userStatus,
      note: (json['note'] ?? '').toString(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      expiresAt: (json['expires_at'] as num?)?.toInt() ?? 0,
      revoked: revoked,
      expired: expired,
      isActive: isActive,
    );
  }
}

class VibeIssuedAccessPass {
  const VibeIssuedAccessPass({
    required this.pass,
    required this.code,
    required this.formattedCode,
    required this.activateUrl,
  });

  final VibeAccessPassItem pass;
  final String code;
  final String formattedCode;
  final String activateUrl;

  factory VibeIssuedAccessPass.fromJson(Map<String, dynamic> json) {
    final rawPass = json['pass'];
    if (rawPass is! Map) {
      throw const VibeAuthException(
        statusCode: 500,
        errorCode: 'INVALID_RESPONSE',
        message: 'Invalid access pass response format',
      );
    }
    final code = normalizeAccessPassCode((json['code'] ?? '').toString());
    final formatted = (json['formatted_code'] ?? '').toString().trim();
    final activateUrl = (json['activate_url'] ?? '').toString().trim();
    return VibeIssuedAccessPass(
      pass: VibeAccessPassItem.fromJson(Map<String, dynamic>.from(rawPass)),
      code: code,
      formattedCode: formatted.isNotEmpty ? formatted : formatAccessPassCode(code),
      activateUrl: activateUrl,
    );
  }
}

/// Pure in-memory coordinator bridging cold/warm `viberemote://activate?code=`
/// launches into the workbench confirmation dialog.
///
/// Security invariant: NEVER persists the pending pass code to disk and NEVER
/// prints plaintext codes to logs.
class VibePassLinkCoordinator extends ChangeNotifier {
  VibePassLinkCoordinator();

  static final VibePassLinkCoordinator instance = VibePassLinkCoordinator();

  String? _pendingCode;

  bool get hasPendingCode => _pendingCode != null && _pendingCode!.isNotEmpty;

  bool submitRawCode(String raw) {
    final extracted = extractPassCodeFromInput(raw);
    if (extracted.isEmpty) {
      return false;
    }
    _pendingCode = extracted;
    notifyListeners();
    return true;
  }

  bool submitUri(Uri uri) {
    if (uri.authority.toLowerCase() != 'activate') {
      return false;
    }
    final rawCode = uri.queryParameters['code'] ?? '';
    return submitRawCode(rawCode);
  }

  String? peekPendingCode() => _pendingCode;

  String? takePendingCode() {
    final code = _pendingCode;
    _pendingCode = null;
    return code;
  }

  void clearPendingCode() {
    if (_pendingCode != null) {
      _pendingCode = null;
      notifyListeners();
    }
  }
}

/// Formats a device's online / relative activity time dynamically via [VibeL10n].
String formatRelativeActiveTime({
  required bool online,
  required int lastHeartbeatAt,
  int lastSeenAt = 0,
  required int serverTime,
  VibeStrings? l10n,
}) {
  final s = l10n ?? VibeL10n.current;
  if (online) return s.deviceStatusOnline;
  final ts = lastHeartbeatAt > 0 ? lastHeartbeatAt : lastSeenAt;
  if (ts <= 0 || serverTime <= 0) return s.deviceStatusOffline;
  final delta = serverTime - ts;
  if (delta <= 60) return s.deviceActiveJustNow;
  if (delta < 3600) return s.deviceActiveMinutesAgo((delta / 60).floor());
  if (delta < 86400) return s.deviceActiveHoursAgo((delta / 3600).floor());
  return s.deviceActiveDaysAgo((delta / 86400).floor());
}

class VibeAuthException implements Exception {
  const VibeAuthException({
    required this.statusCode,
    required this.errorCode,
    required this.message,
    this.retryAfter,
  });

  final int statusCode;
  final String errorCode;
  final String message;
  final int? retryAfter;

  bool get isUnauthorized => statusCode == 401 || errorCode == 'UNAUTHORIZED';
  bool get isInviteRequired => errorCode == 'INVITE_REQUIRED';
  bool get isCaptchaRequired =>
      statusCode == 428 || errorCode == 'CAPTCHA_REQUIRED';
  bool get isRateLimited => statusCode == 429 || errorCode == 'RATE_LIMITED';

  /// Dynamically localized consumer-friendly error copy mapped strictly from
  /// [errorCode], [statusCode], and [retryAfter] (never leaks raw backend text).
  String localizedMessage([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    switch (errorCode) {
      case 'INVALID_PHONE':
        return s.authErrInvalidPhone;
      case 'INVITE_REQUIRED':
        return s.authErrInviteRequired;
      case 'INVALID_INVITE':
        return s.authErrInvalidInvite;
      case 'INVALID_PASS':
        return s.authErrInvalidPass;
      case 'PASS_EXPIRED':
        return s.authErrPassExpired;
      case 'PASS_EXHAUSTED':
        return s.authErrPassExhausted;
      case 'REGISTRATION_CLOSED':
        return s.authRegistrationClosedHint;
      case 'ACCOUNT_DISABLED':
        return s.authErrAccountDisabled;
      case 'CAPTCHA_REQUIRED':
        return s.authErrCaptchaRequired;
      case 'RATE_LIMITED':
        if (retryAfter != null && retryAfter! > 0 && retryAfter! <= 120) {
          return s.authErrRateLimitedRetry(retryAfter!);
        }
        if (retryAfter != null && retryAfter! > 120) {
          return s.authErrRateLimitedMinutes((retryAfter! / 60).ceil());
        }
        return s.authErrRateLimitedSend;
      case 'SMS_PHONE_HOURLY_LIMIT':
        return s.authErrSmsPhoneHourlyLimit;
      case 'SMS_PHONE_DAILY_LIMIT':
      case 'SMS_IP_DAILY_LIMIT':
      case 'SMS_DEVICE_DAILY_LIMIT':
        return s.authErrSmsDailyLimit;
      case 'SMS_BUDGET_EXCEEDED':
        return s.authErrSmsBudgetExceeded;
      case 'INVALID_OTP':
        return s.authErrInvalidOtp;
      case 'INVALID_CODE':
      case 'CODE_INVALID':
      case 'WRONG_CODE':
      case 'VERIFY_FAILED':
        return s.authErrInvalidCode;
      case 'CODE_EXPIRED':
        return s.authErrCodeExpired;
      case 'OTP_LOCKED':
      case 'CODE_LOCKED':
      case 'TOO_MANY_ATTEMPTS':
        return s.authErrOtpLocked;
      case 'INVALID_REBIND_TICKET':
        return s.authErrInvalidRebindTicket;
      case 'PHONE_ALREADY_BOUND':
      case 'PHONE_EXISTS':
      case 'CONFLICT':
        return s.authErrPhoneAlreadyBound;
      case 'DEVICE_QUOTA_EXCEEDED':
        return s.authErrDeviceQuotaExceeded;
      case 'UNAUTHORIZED':
        return s.workbenchToastSessionExpired;
      case 'NETWORK_ERROR':
        return s.authErrNetwork;
      default:
        if (statusCode == 429) {
          if (retryAfter != null && retryAfter! > 0 && retryAfter! <= 120) {
            return s.authErrRateLimitedRetry(retryAfter!);
          }
          return s.authErrRateLimitedGeneric;
        }
        if (statusCode == 503) {
          return s.authErrServiceBusy;
        }
        if (statusCode == 409) {
          return s.authErrPhoneAlreadyBound;
        }
        if (statusCode == 400 || statusCode == 401) {
          final lowerMsg = message.toLowerCase();
          if (lowerMsg.contains('otp') || lowerMsg.contains('verification code')) {
            return s.authErrInvalidCode;
          }
        }
        return s.authErrGeneric;
    }
  }

  /// Consumer-friendly localized error copy using the active [VibeL10n.current].
  String get friendlyMessage => localizedMessage();

  @override
  String toString() =>
      'VibeAuthException($statusCode, $errorCode, retryAfter: $retryAfter)';
}

/// Abstract HTTP transport for VibeRemote user system APIs.
///
/// Injectable so widget and unit tests run 100% offline with zero native FFI.
abstract class VibeAuthClient {
  Future<VibeAuthConfig> getAuthConfig();

  Future<VibeCaptchaChallenge> createCaptcha();

  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  });

  Future<VibeLoginResult> smsLogin({
    required String phone,
    required String code,
    String? inviteCode,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  });

  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  });

  Future<VibeMeResponse> getMe();

  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  });

  Future<VibeAccountDevicesResponse> getMyDevices();

  Future<void> bindCurrentDevice({String? alias});

  Future<void> removeDevice(String deviceId);

  Future<void> revokeOtherSessions();

  Future<String> verifyOldPhone(String code);

  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  });

  Future<void> deleteAccount({required String code});

  Future<List<VibeInviteItem>> listInvites();

  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  });

  Future<VibeInviteItem?> revokeInvite(String code);

  Future<List<VibeAccessPassItem>> listAccessPasses();

  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  });

  Future<VibeIssuedAccessPass> reissueAccessPass({
    required String passId,
    int? maxUses,
    int? expiresInDays,
    String? note,
    bool revokePrevious = true,
    bool reactivateUser = false,
  });

  Future<int> revokeAccessPass(
    String passId, {
    bool revokeSessions = false,
  });

  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  });
}

/// Abstract local session persistence layer.
abstract class VibeAuthPersistence {
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  });

  Future<void> saveUser(VibeUserProfile user);

  Future<void> clearSession();

  String getAccessToken();

  VibeUserProfile? getLocalUser();

  Future<String> getDeviceId();

  Future<String> getDeviceUuid();

  Future<Map<String, dynamic>> getDeviceInfo();

  Future<void> syncOtherModels();
}

/// Production HTTP client speaking directly to `vr/api` via `http_service.dart`.
///
/// Uses `http.put` (NEVER `PATCH`) for `/api/vr/me` because Rust's
/// `main_http_request` only supports `GET`/`POST`/`PUT`/`DELETE`.
class LiveVibeAuthClient implements VibeAuthClient {
  const LiveVibeAuthClient();

  static Future<String> resolveBaseUrl() async {
    String raw;
    if (kDebugMode && _devApiOverride.trim().isNotEmpty) {
      raw = _devApiOverride;
    } else {
      raw = await bind.mainGetApiServer();
    }
    return sanitizeApiBaseUrl(raw);
  }

  Future<Uri> _uri(String path) async {
    final base = await resolveBaseUrl();
    if (base.isEmpty) {
      throw const VibeAuthException(
        statusCode: 0,
        errorCode: 'NETWORK_ERROR',
        message: 'API server address not configured',
      );
    }
    return Uri.parse('$base$path');
  }

  Map<String, String> _jsonHeaders({bool authenticated = false}) {
    final headers = authenticated
        ? getHttpHeaders()
        : <String, String>{};
    headers['Content-Type'] = 'application/json';
    return headers;
  }

  Map<String, dynamic> _parseOrThrow(http.Response resp) {
    Map<String, dynamic> data = <String, dynamic>{};
    try {
      final decoded = jsonDecode(decode_http_response(resp));
      if (decoded is Map) {
        data = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Non-JSON error body handled below via statusCode.
    }

    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return data;
    }

    final errorCode = (data['error_code'] ??
            (resp.statusCode == 401
                ? 'UNAUTHORIZED'
                : resp.statusCode == 428
                    ? 'CAPTCHA_REQUIRED'
                    : resp.statusCode == 429
                        ? 'RATE_LIMITED'
                        : resp.statusCode == 503
                            ? 'SMS_BUDGET_EXCEEDED'
                            : 'REQUEST_FAILED'))
        .toString();
    final message = (data['error'] ?? data['detail'] ?? '').toString();
    final retryAfter = (data['retry_after'] as num?)?.toInt();
    throw VibeAuthException(
      statusCode: resp.statusCode,
      errorCode: errorCode,
      message: message,
      retryAfter: retryAfter,
    );
  }

  Future<http.Response> _guard(Future<http.Response> Function() fn) async {
    try {
      return await fn();
    } on VibeAuthException {
      rethrow;
    } catch (e) {
      debugPrint('VibeAuth HTTP error: $e');
      throw const VibeAuthException(
        statusCode: 0,
        errorCode: 'NETWORK_ERROR',
        message: 'Network error',
      );
    }
  }

  @override
  Future<VibeAuthConfig> getAuthConfig() async {
    final uri = await _uri('/api/vr/auth/config');
    final resp = await _guard(() => http.get(uri, headers: _jsonHeaders()));
    return VibeAuthConfig.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async {
    final uri = await _uri('/api/vr/auth/captcha');
    final resp = await _guard(
      () => http.post(uri, headers: _jsonHeaders(), body: jsonEncode({})),
    );
    return VibeCaptchaChallenge.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    final needsAuth = scene == 'bind_old' ||
        scene == 'bind_new' ||
        scene == 'delete_account';
    final uri = await _uri('/api/vr/auth/sms/send');
    final payload = <String, dynamic>{
      'phone': normalizeChinaPhone(phone),
      'scene': scene,
      'device_uuid': deviceUuid,
    };
    if (inviteCode != null && normalizeInviteCode(inviteCode).isNotEmpty) {
      payload['invite_code'] = normalizeInviteCode(inviteCode);
    }
    if (captcha != null) {
      payload['captcha'] = captcha.toJson();
    }
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: needsAuth),
        body: jsonEncode(payload),
      ),
    );
    return VibeSmsSendResult.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeLoginResult> smsLogin({
    required String phone,
    required String code,
    String? inviteCode,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    final uri = await _uri('/api/vr/auth/sms/login');
    final payload = <String, dynamic>{
      'phone': normalizeChinaPhone(phone),
      'code': code.trim(),
      'id': trimID(deviceId),
      'uuid': deviceUuid,
      'deviceInfo': deviceInfo,
    };
    if (inviteCode != null && normalizeInviteCode(inviteCode).isNotEmpty) {
      payload['invite_code'] = normalizeInviteCode(inviteCode);
    }
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(),
        body: jsonEncode(payload),
      ),
    );
    return VibeLoginResult.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    final uri = await _uri('/api/vr/auth/pass-login');
    final payload = <String, dynamic>{
      'code': formatAccessPassCode(code),
      'id': trimID(deviceId),
      'uuid': deviceUuid,
      'deviceInfo': deviceInfo,
    };
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(),
        body: jsonEncode(payload),
      ),
    );
    return VibeLoginResult.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeMeResponse> getMe() async {
    final uri = await _uri('/api/vr/me');
    final resp = await _guard(
      () => http.get(uri, headers: _jsonHeaders(authenticated: true)),
    );
    return VibeMeResponse.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) async {
    final uri = await _uri('/api/vr/me');
    final payload = <String, dynamic>{};
    if (displayName != null) payload['display_name'] = displayName;
    if (allowPasswordless != null) {
      payload['allow_passwordless'] = allowPasswordless;
    }
    if (onboardingDone != null) payload['onboarding_done'] = onboardingDone;
    if (deviceAlias != null) payload['device_alias'] = deviceAlias;

    // MUST use PUT (not PATCH): Rust's `main_http_request` only supports
    // GET/POST/PUT/DELETE, and the backend maps both PUT and PATCH /api/vr/me.
    final resp = await _guard(
      () => http.put(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode(payload),
      ),
    );
    return VibeMeResponse.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeAccountDevicesResponse> getMyDevices() async {
    final uri = await _uri('/api/vr/me/devices');
    final resp = await _guard(
      () => http.get(uri, headers: _jsonHeaders(authenticated: true)),
    );
    return VibeAccountDevicesResponse.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<void> bindCurrentDevice({String? alias}) async {
    final uri = await _uri('/api/vr/me/devices/bind');
    final payload = <String, dynamic>{};
    if (alias != null && alias.trim().isNotEmpty) {
      payload['alias'] = alias.trim();
    }
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode(payload),
      ),
    );
    _parseOrThrow(resp);
  }

  @override
  Future<void> removeDevice(String deviceId) async {
    final cleanId = Uri.encodeComponent(trimID(deviceId));
    final uri = await _uri('/api/vr/me/devices/$cleanId');
    final resp = await _guard(
      () => http.delete(uri, headers: _jsonHeaders(authenticated: true)),
    );
    _parseOrThrow(resp);
  }

  @override
  Future<void> revokeOtherSessions() async {
    final uri = await _uri('/api/vr/me/sessions/revoke-others');
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode({}),
      ),
    );
    _parseOrThrow(resp);
  }

  @override
  Future<String> verifyOldPhone(String code) async {
    final uri = await _uri('/api/vr/me/phone/verify-old');
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode({'code': code.trim()}),
      ),
    );
    final data = _parseOrThrow(resp);
    return (data['rebind_ticket'] ?? '').toString();
  }

  @override
  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) async {
    final uri = await _uri('/api/vr/me/phone/change');
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode({
          'rebind_ticket': rebindTicket,
          'new_phone': normalizeChinaPhone(newPhone),
          'code': code.trim(),
          'revoke_others': revokeOthers,
        }),
      ),
    );
    final data = _parseOrThrow(resp);
    final rawUser = data['user'];
    if (rawUser is Map) {
      return VibeUserProfile.fromJson(Map<String, dynamic>.from(rawUser));
    }
    throw const VibeAuthException(
      statusCode: 500,
      errorCode: 'INVALID_RESPONSE',
      message: 'Invalid phone change response format',
    );
  }

  @override
  Future<void> deleteAccount({required String code}) async {
    final uri = await _uri('/api/vr/me/delete');
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode({
          'code': code.trim(),
          'confirm': 'DELETE',
        }),
      ),
    );
    _parseOrThrow(resp);
  }

  @override
  Future<List<VibeInviteItem>> listInvites() async {
    final uri = await _uri('/api/vr/admin/invites');
    final resp = await _guard(
      () => http.get(uri, headers: _jsonHeaders(authenticated: true)),
    );
    final data = _parseOrThrow(resp);
    final rawList = data['invites'];
    final items = <VibeInviteItem>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          items.add(VibeInviteItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return items;
  }

  @override
  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) async {
    final uri = await _uri('/api/vr/admin/invites');
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode({
          'max_uses': maxUses,
          'note': note.trim(),
          'expires_in_days': expiresInDays,
        }),
      ),
    );
    final data = _parseOrThrow(resp);
    final rawInvite = data['invite'];
    if (rawInvite is Map) {
      return VibeInviteItem.fromJson(Map<String, dynamic>.from(rawInvite));
    }
    return VibeInviteItem.fromJson(data);
  }

  @override
  Future<VibeInviteItem?> revokeInvite(String code) async {
    final cleanCode = Uri.encodeComponent(normalizeInviteCode(code));
    final uri = await _uri('/api/vr/admin/invites/$cleanCode');
    final resp = await _guard(
      () => http.delete(uri, headers: _jsonHeaders(authenticated: true)),
    );
    final data = _parseOrThrow(resp);
    final rawInvite = data['invite'];
    if (rawInvite is Map) {
      return VibeInviteItem.fromJson(Map<String, dynamic>.from(rawInvite));
    }
    return null;
  }

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async {
    final uri = await _uri('/api/vr/admin/passes');
    final resp = await _guard(
      () => http.get(uri, headers: _jsonHeaders(authenticated: true)),
    );
    final data = _parseOrThrow(resp);
    final rawList = data['passes'];
    final items = <VibeAccessPassItem>[];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is Map) {
          items.add(
            VibeAccessPassItem.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return items;
  }

  @override
  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) async {
    final uri = await _uri('/api/vr/admin/passes');
    final payload = <String, dynamic>{
      'display_name': displayName.trim(),
      'max_uses': maxUses,
      'expires_in_days': expiresInDays,
      'note': note.trim(),
    };
    if (maxDevices != null) {
      payload['max_devices'] = maxDevices;
    }
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode(payload),
      ),
    );
    return VibeIssuedAccessPass.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<VibeIssuedAccessPass> reissueAccessPass({
    required String passId,
    int? maxUses,
    int? expiresInDays,
    String? note,
    bool revokePrevious = true,
    bool reactivateUser = false,
  }) async {
    final cleanId = Uri.encodeComponent(passId.trim());
    final uri = await _uri('/api/vr/admin/passes/$cleanId/reissue');
    final payload = <String, dynamic>{
      'revoke_previous': revokePrevious,
      'reactivate_user': reactivateUser,
    };
    if (maxUses != null) payload['max_uses'] = maxUses;
    if (expiresInDays != null) payload['expires_in_days'] = expiresInDays;
    if (note != null) payload['note'] = note.trim();
    final resp = await _guard(
      () => http.post(
        uri,
        headers: _jsonHeaders(authenticated: true),
        body: jsonEncode(payload),
      ),
    );
    return VibeIssuedAccessPass.fromJson(_parseOrThrow(resp));
  }

  @override
  Future<int> revokeAccessPass(
    String passId, {
    bool revokeSessions = false,
  }) async {
    final cleanId = Uri.encodeComponent(passId.trim());
    final uri = await _uri(
      '/api/vr/admin/passes/$cleanId?revoke_sessions=${revokeSessions ? 'true' : 'false'}',
    );
    final resp = await _guard(
      () => http.delete(uri, headers: _jsonHeaders(authenticated: true)),
    );
    final data = _parseOrThrow(resp);
    return (data['revoked_sessions'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  }) async {
    try {
      final uri = await _uri('/api/logout');
      await http
          .post(
            uri,
            headers: _jsonHeaders(authenticated: true),
            body: jsonEncode({
              'id': trimID(deviceId),
              'uuid': deviceUuid,
            }),
          )
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Best-effort /api/logout failed: $e');
    }
  }
}

/// Resolves the cached [VibeUserProfile], preferring VibeRemote's dedicated
/// `vibe_user_profile` option key so upstream `UserModel.refreshCurrentUser()`
/// writing its 4-field `UserPayload` to `user_info` never strips VibeRemote
/// extension fields (`masked_phone`, `role`, `is_admin`, `max_devices`, etc.).
VibeUserProfile? parseCachedUserProfile({
  required String vibeProfileJson,
  Map<String, dynamic>? legacyUserInfo,
}) {
  final trimmed = vibeProfileJson.trim();
  if (trimmed.isNotEmpty) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return VibeUserProfile.fromJson(decoded);
      }
      if (decoded is Map) {
        return VibeUserProfile.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
  }
  if (legacyUserInfo != null) {
    try {
      return VibeUserProfile.fromJson(legacyUserInfo);
    } catch (_) {}
  }
  return null;
}

/// Production persistence layer bridging `bind.mainSetLocalOption` and
/// `gFFI.userModel` so Rust `src/vibe_auth.rs` picks up the new token
/// immediately with zero FRB changes.
class LiveVibeAuthPersistence implements VibeAuthPersistence {
  const LiveVibeAuthPersistence();

  static const String profileOptionKey = 'vibe_user_profile';

  @override
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  }) async {
    await bind.mainSetLocalOption(key: 'access_token', value: accessToken);
    await saveUser(user);
  }

  @override
  Future<void> saveUser(VibeUserProfile user) async {
    final encoded = jsonEncode(user.toJson());
    await bind.mainSetLocalOption(key: profileOptionKey, value: encoded);
    await bind.mainSetLocalOption(key: 'user_info', value: encoded);
    gFFI.userModel.userName.value = user.name;
    gFFI.userModel.displayName.value = user.displayName;
    gFFI.userModel.avatar.value = user.avatar;
    gFFI.userModel.isAdmin.value = user.hasAdminRole;
  }

  @override
  Future<void> clearSession() async {
    await bind.mainSetLocalOption(key: profileOptionKey, value: '');
    await gFFI.userModel.reset(resetOther: true);
    gFFI.userModel.isAdmin.value = false;
  }

  @override
  String getAccessToken() {
    try {
      return bind.mainGetLocalOption(key: 'access_token').trim();
    } catch (_) {
      return '';
    }
  }

  @override
  VibeUserProfile? getLocalUser() {
    try {
      final dedicated = bind.mainGetLocalOption(key: profileOptionKey);
      return parseCachedUserProfile(
        vibeProfileJson: dedicated,
        legacyUserInfo: UserModel.getLocalUserInfo(),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> getDeviceId() async {
    try {
      return await bind.mainGetMyId();
    } catch (_) {
      return gFFI.serverModel.serverId.text;
    }
  }

  @override
  Future<String> getDeviceUuid() async {
    try {
      return await bind.mainGetUuid();
    } catch (_) {
      return '';
    }
  }

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async {
    var hostname = isIOS ? 'iPhone' : (isAndroid ? 'Android' : 'Mac');
    var osVersion = isIOS ? 'iOS' : (isAndroid ? 'Android' : 'macOS');
    if (isAndroid) {
      try {
        final rawLoginInfo = bind.mainGetLoginDeviceInfo();
        final decoded = jsonDecode(rawLoginInfo);
        if (decoded is Map) {
          final nativeName = (decoded['name'] ?? '').toString().trim();
          if (nativeName.isNotEmpty &&
              nativeName.toLowerCase() != 'localhost' &&
              nativeName.toLowerCase() != 'flutter') {
            hostname = nativeName;
          }
        }
      } catch (_) {}
    }
    try {
      final localHost = Platform.localHostname.trim();
      if (!isAndroid ||
          (hostname == 'Android' &&
              localHost.isNotEmpty &&
              localHost.toLowerCase() != 'localhost')) {
        hostname = localHost;
      }
      final rawOs = Platform.operatingSystemVersion.trim();
      if (isAndroid) {
        osVersion = rawOs.isEmpty
            ? 'Android'
            : (rawOs.toLowerCase().contains('android')
                ? rawOs
                : 'Android $rawOs');
      } else if (rawOs.isNotEmpty) {
        osVersion = rawOs;
      }
    } catch (_) {}
    return {
      'os': osVersion,
      'type': (isIOS || isAndroid) ? 'mobile' : 'desktop',
      'name': hostname,
    };
  }

  @override
  Future<void> syncOtherModels() async {
    try {
      await UserModel.updateOtherModels();
    } catch (e) {
      debugPrint('Failed to sync other models after auth: $e');
    }
  }
}

/// Central reactive service for VibeRemote SMS authentication, profile
/// management, bound devices, and admin invite management.
class VibeAuthService extends ChangeNotifier {
  VibeAuthService({
    required VibeAuthClient client,
    required VibeAuthPersistence persistence,
    VibeUserProfile? initialUser,
    VibeAuthConfig? initialConfig,
  })  : _client = client,
        _persistence = persistence,
        _currentUser = initialUser,
        _authConfig = initialConfig;

  factory VibeAuthService.live() {
    const persistence = LiveVibeAuthPersistence();
    final token = persistence.getAccessToken();
    final localUser = token.isNotEmpty ? persistence.getLocalUser() : null;
    return VibeAuthService(
      client: const LiveVibeAuthClient(),
      persistence: persistence,
      initialUser: localUser,
    );
  }

  static final VibeAuthService instance = VibeAuthService.live();

  static Future<String> resolveLiveApiBaseUrl() =>
      LiveVibeAuthClient.resolveBaseUrl();

  final VibeAuthClient _client;
  final VibeAuthPersistence _persistence;

  VibeUserProfile? _currentUser;
  VibeAuthConfig? _authConfig;
  String _currentDeviceId = '';
  List<VibeInviteItem> _invites = const [];
  bool _loadingInvites = false;
  List<VibeAccessPassItem> _accessPasses = const [];
  bool _loadingAccessPasses = false;

  VibeUserProfile? get currentUser => _currentUser;
  VibeAuthConfig? get authConfig => _authConfig;
  String get currentDeviceId => _currentDeviceId;
  List<VibeInviteItem> get invites => _invites;
  bool get loadingInvites => _loadingInvites;
  List<VibeAccessPassItem> get accessPasses => _accessPasses;
  bool get loadingAccessPasses => _loadingAccessPasses;

  bool get isLoggedIn =>
      _currentUser != null && _persistence.getAccessToken().isNotEmpty;

  bool get isAdmin => isLoggedIn && (_currentUser?.hasAdminRole == true);

  /// Loads `/api/vr/auth/config` from the server so registration mode and
  /// legal links stay dynamic without client updates.
  Future<VibeAuthConfig> loadAuthConfig({bool force = false}) async {
    if (!force && _authConfig != null) return _authConfig!;
    try {
      final config = await _client.getAuthConfig();
      _authConfig = config;
      notifyListeners();
      return config;
    } catch (e) {
      debugPrint('Failed to load /api/vr/auth/config: $e');
      return _authConfig ?? const VibeAuthConfig();
    }
  }

  Future<VibeCaptchaChallenge> createCaptcha() {
    return _client.createCaptcha();
  }

  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    final uuid = await _persistence.getDeviceUuid();
    try {
      return await _client.sendSms(
        phone: phone,
        scene: scene,
        deviceUuid: uuid,
        inviteCode: inviteCode,
        captcha: captcha,
      );
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<VibeLoginResult> loginWithSms({
    required String phone,
    required String code,
    String? inviteCode,
  }) async {
    final deviceId = await _persistence.getDeviceId();
    final deviceUuid = await _persistence.getDeviceUuid();
    final deviceInfo = await _persistence.getDeviceInfo();

    final result = await _client.smsLogin(
      phone: phone,
      code: code,
      inviteCode: inviteCode,
      deviceId: deviceId,
      deviceUuid: deviceUuid,
      deviceInfo: deviceInfo,
    );

    await _persistence.saveSession(
      accessToken: result.accessToken,
      user: result.user,
    );
    _currentUser = result.user;
    _currentDeviceId = trimID(deviceId);
    notifyListeners();

    // Sync RustDesk address book / group models in the background so login
    // completes snappily without blocking onboarding UI.
    unawaited(_persistence.syncOtherModels());
    return result;
  }

  /// Redeems a 16-character VIP access pass code (or direct link / share text)
  /// without requiring a phone number or SMS OTP.
  Future<VibeLoginResult> loginWithPass({
    required String code,
  }) async {
    final normalized = extractPassCodeFromInput(code);
    if (normalized.isEmpty) {
      throw const VibeAuthException(
        statusCode: 400,
        errorCode: 'INVALID_PASS',
        message: 'Invalid access pass',
      );
    }

    final deviceId = await _persistence.getDeviceId();
    final deviceUuid = await _persistence.getDeviceUuid();
    final deviceInfo = await _persistence.getDeviceInfo();

    final result = await _client.passLogin(
      code: normalized,
      deviceId: deviceId,
      deviceUuid: deviceUuid,
      deviceInfo: deviceInfo,
    );

    await _persistence.saveSession(
      accessToken: result.accessToken,
      user: result.user,
    );
    _currentUser = result.user;
    _currentDeviceId = trimID(deviceId);
    if (!result.user.hasAdminRole) {
      _invites = const [];
      _accessPasses = const [];
    }
    notifyListeners();

    unawaited(_persistence.syncOtherModels());
    return result;
  }

  Future<VibeMeResponse?> refreshProfile({bool quiet = true}) async {
    if (_persistence.getAccessToken().isEmpty) {
      if (_currentUser != null) {
        _currentUser = null;
        _invites = const [];
        _accessPasses = const [];
        notifyListeners();
      }
      return null;
    }
    try {
      final me = await _client.getMe();
      _currentUser = me.user;
      _currentDeviceId = trimID(me.currentDeviceId);
      await _persistence.saveUser(me.user);
      notifyListeners();
      return me;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      if (!quiet) rethrow;
      return null;
    } catch (_) {
      if (!quiet) rethrow;
      return null;
    }
  }

  Future<VibeUserProfile> updateProfile({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) async {
    try {
      final me = await _client.updateMe(
        displayName: displayName,
        allowPasswordless: allowPasswordless,
        onboardingDone: onboardingDone,
        deviceAlias: deviceAlias,
      );
      _currentUser = me.user;
      if (me.currentDeviceId.isNotEmpty) {
        _currentDeviceId = trimID(me.currentDeviceId);
      }
      await _persistence.saveUser(me.user);
      notifyListeners();
      return me.user;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<VibeAccountDevicesResponse> fetchMyDevices() async {
    try {
      return await _client.getMyDevices();
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<void> bindCurrentDevice({String? alias}) async {
    try {
      await _client.bindCurrentDevice(alias: alias);
      await refreshProfile(quiet: true);
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<void> removeDevice(String deviceId) async {
    try {
      await _client.removeDevice(deviceId);
      await refreshProfile(quiet: true);
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<void> revokeOtherSessions() async {
    try {
      await _client.revokeOtherSessions();
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<String> verifyOldPhone(String code) async {
    try {
      return await _client.verifyOldPhone(code);
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) async {
    try {
      final updated = await _client.changePhone(
        rebindTicket: rebindTicket,
        newPhone: newPhone,
        code: code,
        revokeOthers: revokeOthers,
      );
      _currentUser = updated;
      await _persistence.saveUser(updated);
      notifyListeners();
      return updated;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<void> deleteAccount({required String code}) async {
    try {
      await _client.deleteAccount(code: code);
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
    await handleSessionExpired();
  }

  Future<void> logout() async {
    final deviceId = await _persistence.getDeviceId();
    final deviceUuid = await _persistence.getDeviceUuid();
    await _client.logout(deviceId: deviceId, deviceUuid: deviceUuid);
    await handleSessionExpired();
  }

  Future<void> handleSessionExpired() async {
    await _persistence.clearSession();
    _currentUser = null;
    _currentDeviceId = '';
    _invites = const [];
    _accessPasses = const [];
    notifyListeners();
  }

  /// Fetches admin invites. Strictly a no-op for non-admin accounts.
  Future<List<VibeInviteItem>> fetchInvites() async {
    if (!isAdmin) {
      _invites = const [];
      return _invites;
    }
    _loadingInvites = true;
    notifyListeners();
    try {
      final items = await _client.listInvites();
      _invites = List<VibeInviteItem>.unmodifiable(items);
      return _invites;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    } finally {
      _loadingInvites = false;
      notifyListeners();
    }
  }

  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) async {
    if (!isAdmin) {
      throw const VibeAuthException(
        statusCode: 403,
        errorCode: 'FORBIDDEN',
        message: 'Forbidden',
      );
    }
    try {
      final created = await _client.createInvite(
        maxUses: maxUses,
        note: note,
        expiresInDays: expiresInDays,
      );
      _invites = List<VibeInviteItem>.unmodifiable([created, ..._invites]);
      notifyListeners();
      return created;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<void> revokeInvite(String code) async {
    if (!isAdmin) return;
    try {
      final updated = await _client.revokeInvite(code);
      final target = normalizeInviteCode(code);
      _invites = List<VibeInviteItem>.unmodifiable(_invites.map((item) {
        if (item.code != target) return item;
        if (updated != null) return updated;
        return VibeInviteItem(
          code: item.code,
          maxUses: item.maxUses,
          usedCount: item.usedCount,
          note: item.note,
          expiresAt: item.expiresAt,
          revoked: true,
          createdAt: item.createdAt,
        );
      }));
      notifyListeners();
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  /// Fetches admin VIP access passes. Strictly a no-op for non-admin accounts.
  Future<List<VibeAccessPassItem>> fetchAdminPasses() async {
    if (!isAdmin) {
      _accessPasses = const [];
      return _accessPasses;
    }
    _loadingAccessPasses = true;
    notifyListeners();
    try {
      final items = await _client.listAccessPasses();
      _accessPasses = List<VibeAccessPassItem>.unmodifiable(items);
      return _accessPasses;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    } finally {
      _loadingAccessPasses = false;
      notifyListeners();
    }
  }

  Future<VibeIssuedAccessPass> createAdminPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) async {
    if (!isAdmin) {
      throw const VibeAuthException(
        statusCode: 403,
        errorCode: 'FORBIDDEN',
        message: 'Forbidden',
      );
    }
    try {
      final issued = await _client.createAccessPass(
        displayName: displayName,
        maxUses: maxUses,
        expiresInDays: expiresInDays,
        note: note,
        maxDevices: maxDevices,
      );
      _accessPasses =
          List<VibeAccessPassItem>.unmodifiable([issued.pass, ..._accessPasses]);
      notifyListeners();
      return issued;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<VibeIssuedAccessPass> reissueAdminPass({
    required String passId,
    int? maxUses,
    int? expiresInDays,
    String? note,
    bool revokePrevious = true,
    bool reactivateUser = false,
  }) async {
    if (!isAdmin) {
      throw const VibeAuthException(
        statusCode: 403,
        errorCode: 'FORBIDDEN',
        message: 'Forbidden',
      );
    }
    try {
      final issued = await _client.reissueAccessPass(
        passId: passId,
        maxUses: maxUses,
        expiresInDays: expiresInDays,
        note: note,
        revokePrevious: revokePrevious,
        reactivateUser: reactivateUser,
      );
      try {
        final refreshed = await _client.listAccessPasses();
        _accessPasses = List<VibeAccessPassItem>.unmodifiable(refreshed);
      } catch (_) {
        _accessPasses = List<VibeAccessPassItem>.unmodifiable(
          [issued.pass, ..._accessPasses.where((p) => p.id != issued.pass.id)],
        );
      }
      notifyListeners();
      return issued;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }

  Future<int> revokeAdminPass(
    String passId, {
    bool revokeSessions = false,
  }) async {
    if (!isAdmin) {
      throw const VibeAuthException(
        statusCode: 403,
        errorCode: 'FORBIDDEN',
        message: 'Forbidden',
      );
    }
    try {
      final revokedSessions = await _client.revokeAccessPass(
        passId,
        revokeSessions: revokeSessions,
      );
      try {
        final refreshed = await _client.listAccessPasses();
        _accessPasses = List<VibeAccessPassItem>.unmodifiable(refreshed);
      } catch (_) {
        _accessPasses = List<VibeAccessPassItem>.unmodifiable(
          _accessPasses.map((item) {
            if (item.id != passId) return item;
            return VibeAccessPassItem(
              id: item.id,
              userId: item.userId,
              displayName: item.displayName,
              codeHint: item.codeHint,
              maxUses: item.maxUses,
              usedCount: item.usedCount,
              remainingUses: item.remainingUses,
              maxDevices: item.maxDevices,
              boundDevicesCount: item.boundDevicesCount,
              activeSessionsCount:
                  revokeSessions ? 0 : item.activeSessionsCount,
              userStatus: revokeSessions ? 'disabled' : item.userStatus,
              note: item.note,
              createdAt: item.createdAt,
              expiresAt: item.expiresAt,
              revoked: true,
              expired: item.expired,
              isActive: false,
            );
          }),
        );
      }
      notifyListeners();
      return revokedSessions;
    } on VibeAuthException catch (e) {
      if (e.isUnauthorized) {
        await handleSessionExpired();
      }
      rethrow;
    }
  }
}
