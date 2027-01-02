import 'package:flutter_hbb/common.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AndroidPermissionManager request/complete state machine', () {
    test('handles synchronous immediate callback without racing _completer',
        () async {
      final result = await AndroidPermissionManager.request(
        'android.permission.POST_NOTIFICATIONS',
        skipPlatformCheck: true,
        invoker: (type) {
          // Simulates native immediately calling on_android_permission_result
          // when the permission is already granted.
          AndroidPermissionManager.complete(type, true);
        },
      );

      expect(result, isTrue);
    });

    test('resolves async granted and denied callbacks cleanly', () async {
      final futureGranted = AndroidPermissionManager.request(
        'android.permission.RECORD_AUDIO',
        skipPlatformCheck: true,
        invoker: (_) {},
      );
      AndroidPermissionManager.complete(
          'android.permission.RECORD_AUDIO', true);
      expect(await futureGranted, isTrue);

      final futureDenied = AndroidPermissionManager.request(
        'android.permission.SYSTEM_ALERT_WINDOW',
        skipPlatformCheck: true,
        invoker: (_) {},
      );
      AndroidPermissionManager.complete(
          'android.permission.SYSTEM_ALERT_WINDOW', false);
      expect(await futureDenied, isFalse);
    });

    test('ignores stale mismatched callbacks and duplicate completions',
        () async {
      final future = AndroidPermissionManager.request(
        'android.permission.SYSTEM_ALERT_WINDOW',
        skipPlatformCheck: true,
        invoker: (_) {},
      );

      // Stale callback for a different permission must not abort the active request.
      AndroidPermissionManager.complete(
          'android.permission.POST_NOTIFICATIONS', false);

      // Matching callback completes the request.
      AndroidPermissionManager.complete(
          'android.permission.SYSTEM_ALERT_WINDOW', true);
      // Duplicate callback must not throw StateError.
      AndroidPermissionManager.complete(
          'android.permission.SYSTEM_ALERT_WINDOW', false);

      expect(await future, isTrue);
    });

    test('superseding request completes prior pending request with false',
        () async {
      final first = AndroidPermissionManager.request(
        'android.permission.RECORD_AUDIO',
        skipPlatformCheck: true,
        invoker: (_) {},
      );
      final second = AndroidPermissionManager.request(
        'android.permission.POST_NOTIFICATIONS',
        skipPlatformCheck: true,
        invoker: (_) {},
      );

      expect(await first, isFalse);
      AndroidPermissionManager.complete(
          'android.permission.POST_NOTIFICATIONS', true);
      expect(await second, isTrue);
    });
  });
}
