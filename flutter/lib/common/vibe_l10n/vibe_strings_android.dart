/// Android-specific user-facing bilingual strings (`VibeL10n`).
///
/// Strictly follows `ui-copy-discipline` and Android reverse copy guard:
/// ZERO mentions of `iOS`, `iPhone`, `iPad`, `Safari`, `TestFlight`, or `RustDesk`,
/// and ZERO internal plumbing/architecture terms.
abstract interface class VibeAndroidStrings {
  // --- Android SAF File Transfer Actions ---
  String get androidFtAppStorageMenu;
  String get androidFtOtherFoldersMenu;
  String get androidFtImportFolderMenu;
  String get androidFtExportLogsMenu;
  String get androidFtSaveAsBtn;
  String get androidFtExportSelectedBtn;

  // --- Android External Peripherals & PC Keyboard ---
  String get androidPointerCaptureTitle;
  String get androidPointerCaptureSubtitle;
  String get androidPcKeyboardSwapTitle;
  String get androidPcKeyboardSwapSubtitle;

  // --- Android Foldable Tabletop Mode ---
  String get androidTabletopModeLabel;
  String get androidTabletopTrackpadTab;
  String get androidTabletopKeyboardTab;

  // --- Android Picture-in-Picture ---
  String get androidPipDismissedToast;
}

mixin VibeAndroidStringsZhCn implements VibeAndroidStrings {
  @override
  String get androidFtAppStorageMenu => '应用目录';
  @override
  String get androidFtOtherFoldersMenu => '选择系统文件夹…';
  @override
  String get androidFtImportFolderMenu => '导入文件夹';
  @override
  String get androidFtExportLogsMenu => '导出日志';
  @override
  String get androidFtSaveAsBtn => '另存为…';
  @override
  String get androidFtExportSelectedBtn => '导出';

  @override
  String get androidPointerCaptureTitle => '外接鼠标原生光标';
  @override
  String get androidPointerCaptureSubtitle => '连接鼠标时隐藏本地箭头，直接传递精准移动';
  @override
  String get androidPcKeyboardSwapTitle => 'PC 键盘模式（Ctrl ↔ ⌘）';
  @override
  String get androidPcKeyboardSwapSubtitle => '外接键盘控制 Mac 时互换 Ctrl 与 ⌘ 快捷键';

  @override
  String get androidTabletopModeLabel => '悬停分屏';
  @override
  String get androidTabletopTrackpadTab => '触控板';
  @override
  String get androidTabletopKeyboardTab => '键盘';

  @override
  String get androidPipDismissedToast => '画中画已关闭，已结束当前连接';
}

mixin VibeAndroidStringsEn implements VibeAndroidStrings {
  @override
  String get androidFtAppStorageMenu => 'App Storage';
  @override
  String get androidFtOtherFoldersMenu => 'Other Folders…';
  @override
  String get androidFtImportFolderMenu => 'Import Folder';
  @override
  String get androidFtExportLogsMenu => 'Export Logs';
  @override
  String get androidFtSaveAsBtn => 'Save As…';
  @override
  String get androidFtExportSelectedBtn => 'Export';

  @override
  String get androidPointerCaptureTitle => 'Native Mouse Pointer';
  @override
  String get androidPointerCaptureSubtitle =>
      'Hide the local pointer and send precise relative motion';
  @override
  String get androidPcKeyboardSwapTitle => 'PC Keyboard Mode (Ctrl ↔ ⌘)';
  @override
  String get androidPcKeyboardSwapSubtitle =>
      'Swap Ctrl and ⌘ when using a standard keyboard with Mac';

  @override
  String get androidTabletopModeLabel => 'Tabletop Mode';
  @override
  String get androidTabletopTrackpadTab => 'Trackpad';
  @override
  String get androidTabletopKeyboardTab => 'Keyboard';

  @override
  String get androidPipDismissedToast =>
      'Picture in Picture closed; session disconnected';
}
