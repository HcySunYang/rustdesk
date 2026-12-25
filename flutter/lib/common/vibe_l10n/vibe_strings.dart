import 'vibe_strings_desk_sync.dart';
import 'vibe_strings_ios.dart';
import 'vibe_strings_kvm.dart';
import 'vibe_strings_remote.dart';
import 'vibe_strings_tailscale.dart';
import 'vibe_strings_workbench.dart';

export 'vibe_strings_desk_sync.dart';
export 'vibe_strings_ios.dart';
export 'vibe_strings_kvm.dart';
export 'vibe_strings_remote.dart';
export 'vibe_strings_tailscale.dart';
export 'vibe_strings_workbench.dart';

/// Unified compile-time-checked string table for VibeRemote.
abstract interface class VibeStrings
    implements
        VibeWorkbenchStrings,
        VibeRemoteStrings,
        VibeKvmStrings,
        VibeDeskSyncStrings,
        VibeTailscaleStrings,
        VibeIosStrings {}

class VibeStringsZhCn
    with
        VibeWorkbenchStringsZhCn,
        VibeRemoteStringsZhCn,
        VibeKvmStringsZhCn,
        VibeDeskSyncStringsZhCn,
        VibeTailscaleStringsZhCn,
        VibeIosStringsZhCn
    implements VibeStrings {
  const VibeStringsZhCn();
}

class VibeStringsEn
    with
        VibeWorkbenchStringsEn,
        VibeRemoteStringsEn,
        VibeKvmStringsEn,
        VibeDeskSyncStringsEn,
        VibeTailscaleStringsEn,
        VibeIosStringsEn
    implements VibeStrings {
  const VibeStringsEn();
}
