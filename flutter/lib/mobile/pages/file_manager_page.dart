import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_breadcrumb/flutter_breadcrumb.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart'
    show VibeIosHostBridge;
import 'package:flutter_hbb/models/file_model.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:toggle_switch/toggle_switch.dart';

import '../../common.dart';
import '../../common/widgets/dialog.dart';
import '../../consts.dart';
import '../../utils/android_documents.dart';

/// Returns whether [path] is a real POSIX app-storage file eligible for
/// `FileProvider` / `UIActivityViewController` native sharing.
///
/// Android SAF virtual paths (`/@rustdesk/...`) cannot be resolved through
/// `FileProvider.getUriForFile()` and must not be routed to `shareLocalFile`.
bool isMobileLocalFileShareable({
  required bool isAndroidPlatform,
  required String path,
}) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return false;
  if (isAndroidPlatform && AndroidDocuments.isPath(trimmed)) return false;
  return true;
}

/// Resolves a real writable POSIX staging directory for mobile file/photo
/// imports (`File.copy()`). Skips Android SAF virtual paths (`/@rustdesk/...`)
/// and falls back to [resolveAndroidWorkspace] on Android or
/// [resolveIosDocsDir] on iOS.
Future<String?> resolveMobileLocalImportDir({
  required bool isAndroidPlatform,
  required String activeLocalPath,
  required String homePath,
  required Future<String?> Function() resolveAndroidWorkspace,
  required Future<String?> Function() resolveIosDocsDir,
}) async {
  bool isWritablePosix(String candidate) {
    if (candidate.isEmpty) return false;
    if (isAndroidPlatform && AndroidDocuments.isPath(candidate)) return false;
    return true;
  }

  final active = activeLocalPath.trim();
  if (isWritablePosix(active)) return active;
  final home = homePath.trim();
  if (isWritablePosix(home)) return home;

  try {
    final fallback = isAndroidPlatform
        ? await resolveAndroidWorkspace()
        : await resolveIosDocsDir();
    final trimmed = fallback?.trim() ?? '';
    return isWritablePosix(trimmed) ? trimmed : null;
  } catch (_) {
    return null;
  }
}

class FileManagerPage extends StatefulWidget {
  FileManagerPage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);
  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<StatefulWidget> createState() => _FileManagerPageState();
}

enum SelectMode { local, remote, none }

extension SelectModeEq on SelectMode {
  bool eq(bool? currentIsLocal) {
    if (currentIsLocal == null) {
      return false;
    }
    if (currentIsLocal) {
      return this == SelectMode.local;
    } else {
      return this == SelectMode.remote;
    }
  }
}

extension SelectModeExt on Rx<SelectMode> {
  void toggle(bool currentIsLocal) {
    switch (value) {
      case SelectMode.local:
        value = SelectMode.none;
        break;
      case SelectMode.remote:
        value = SelectMode.none;
        break;
      case SelectMode.none:
        if (currentIsLocal) {
          value = SelectMode.local;
        } else {
          value = SelectMode.remote;
        }
        break;
    }
  }
}

class _FileManagerPageState extends State<FileManagerPage> {
  final model = gFFI.fileModel;
  final selectMode = SelectMode.none.obs;

  // On iOS & Android, default to Remote view (matching Figma P05 Panel 2).
  var showLocal = !(isIOS || isAndroid);
  bool _iosQueueExpanded = false;
  bool _iosPickingMedia = false;

  FileController get currentFileController =>
      showLocal ? model.localController : model.remoteController;
  FileDirectory get currentDir => currentFileController.directory.value;
  DirectoryOptions get currentOptions => currentFileController.options.value;
  final _uniqueKey = UniqueKey();

  Future<T> _runAndroidDocumentPicker<T>(Future<T> Function() action) async {
    gFFI.ffiModel.beginAndroidDocumentPicker();
    try {
      return await action();
    } finally {
      gFFI.ffiModel.endAndroidDocumentPicker();
    }
  }

  Future<void> _importFiles() async {
    var imported = 0;
    var failed = false;
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final selectedFiles = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<List<dynamic>>(
              AndroidChannel.kPickImportFiles));
      if (selectedFiles == null || selectedFiles.isEmpty) return;

      for (final selected in selectedFiles) {
        final uri = (selected as Map<dynamic, dynamic>)['uri'] as String?;
        final selectedName = selected['name'] as String?;
        final name = selectedName?.replaceAll('\\', '/').split('/').last;
        if (uri == null ||
            name == null ||
            !PathUtil.validName(name, importIsWindows)) {
          failed = true;
          continue;
        }
        final destination =
          PathUtil.join(importDirectory, name, importIsWindows);
        var overwrite = false;
        if (await File(destination).exists()) {
          final overwriteResult = await model.showFileConfirmDialog(
              translate('Overwrite'), destination, false, false);
          if (overwriteResult == false) break;
          if (overwriteResult != true) continue;
          overwrite = true;
        }
        try {
          final success = await gFFI.invokeMethod(
              AndroidChannel.kImportFile,
              {'uri': uri, 'path': destination, 'overwrite': overwrite});
          if (success == true) {
            imported++;
          } else {
            failed = true;
          }
        } catch (e) {
          failed = true;
          debugPrint('Failed to import $name: $e');
        }
      }
    } catch (e) {
      failed = true;
      debugPrint('Failed to select files for import: $e');
    }
    await importController.refresh();
    if (failed) {
      showToast(translate('Failed'));
    } else if (imported > 0) {
      showToast(translate('Successful'));
    }
  }

  Future<void> _changeLocalStorage({required bool workspace}) async {
    try {
      final path = workspace
          ? await AndroidDocuments.workspace()
          : (await AndroidDocuments.selectFolder())?['path'] as String?;
      if (path == null || !mounted) return;
      final previousHome = model.localController.homePath;
      model.localController.homePath = path;
      try {
        if (await model.localController.openDirectory(path, isBack: true)) {
          model.localController.history.clear();
        } else {
          model.localController.homePath = previousHome;
        }
      } catch (_) {
        model.localController.homePath = previousHome;
        rethrow;
      }
    } catch (error) {
      showToast(error.toString());
    }
  }

  Future<void> _exportFile(Entry entry) async {
    try {
      final exported = await _runAndroidDocumentPicker(() => gFFI
          .invokeMethod(AndroidChannel.kExportFile, {'path': entry.path}));
      if (exported == true) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export ${entry.name}: $e');
      showToast(translate('Failed'));
    }
  }

  Future<void> _importFolder() async {
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final picked = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
              AndroidChannel.kPickImportDirectory));
      if (picked == null || picked.isEmpty) return;
      final uri = picked['uri'] as String?;
      final name =
          (picked['name'] as String?)?.replaceAll('\\', '/').split('/').last;
      if (uri == null ||
          name == null ||
          name == '.' ||
          name == '..' ||
          !PathUtil.validName(name, importIsWindows)) {
        showToast(translate('Failed'));
        return;
      }
      final destination = PathUtil.join(importDirectory, name, importIsWindows);
      final destinationType = await FileSystemEntity.type(destination);
      var overwrite = false;
      if (destinationType == FileSystemEntityType.directory) {
        final overwriteResult = await model.showFileConfirmDialog(
            translate('Overwrite'), destination, false, false);
        if (overwriteResult != true) return;
        overwrite = true;
      } else if (destinationType != FileSystemEntityType.notFound) {
        showToast(translate('Failed'));
        return;
      }
      final success = await gFFI.invokeMethod(AndroidChannel.kImportDirectory,
          {'uri': uri, 'path': destination, 'overwrite': overwrite});
      if (success == true) {
        showToast(translate('Successful'));
      } else {
        showToast(translate('Failed'));
      }
    } catch (e) {
      debugPrint('Failed to import folder: $e');
      showToast(translate('Failed'));
    }
    await importController.refresh();
  }

  Future<void> _exportItems(SelectedItems items) async {
    await _exportPaths(items.items.map((e) => e.path));
  }

  Future<void> _exportLogs() async {
    final String home;
    try {
      home = await AndroidDocuments.workspace();
    } catch (error) {
      showToast(error.toString());
      return;
    }
    final appDir = PathUtil.join(home, appName, false);
    final paths = [
      PathUtil.join(appDir, 'Logs', false),
      PathUtil.join(appDir, 'ScreenRecord', false),
    ].where((p) => File(p).existsSync() || Directory(p).existsSync()).toList();
    await _exportPaths(paths, includeDocumentLogs: true);
  }

  Future<void> _exportPaths(Iterable<String> paths,
      {bool includeDocumentLogs = false}) async {
    try {
      final result = await _runAndroidDocumentPicker(() => gFFI
              .invokeMethodWithResult<Map<dynamic, dynamic>>(
                  AndroidChannel.kExportFiles, {
            'paths': paths.toList(),
            if (includeDocumentLogs) 'documentLogs': true,
          }));
      if (result == null) return;
      final exported = result['exported'] as int? ?? 0;
      final failed = result['failed'] as int? ?? 0;
      if (includeDocumentLogs && exported > 0 && failed > 0) {
        showToast('${translate('Successful')}: $exported, '
            '${translate('Failed')}: $failed');
      } else if (failed > 0 || (includeDocumentLogs && exported == 0)) {
        showToast(translate('Failed'));
      } else if (exported > 0) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export paths: $e');
      showToast(translate('Failed'));
    }
  }

  @override
  void initState() {
    super.initState();
    gFFI.start(widget.id,
        isFileTransfer: true,
        loginMethod: widget.loginMethod,
        password: widget.password,
        isSharedPassword: widget.isSharedPassword,
        forceRelay: widget.forceRelay);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    gFFI.ffiModel.updateEventListener(gFFI.sessionId, widget.id);
    WakelockManager.enable(_uniqueKey);
  }

  @override
  void dispose() {
    model.close().whenComplete(() {
      gFFI.close();
      gFFI.dialogManager.dismissAll();
      WakelockManager.disable(_uniqueKey);
    });
    model.jobController.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isIOS || isAndroid) {
      return _buildIosVibeFileManager(context);
    }
    return WillPopScope(
      onWillPop: () async {
        if (selectMode.value != SelectMode.none) {
          selectMode.value = SelectMode.none;
          setState(() {});
        } else {
          currentFileController.goBack();
        }
        return false;
      },
      child: Scaffold(
        // backgroundColor: MyTheme.grayBg,
        appBar: AppBar(
          leading: Row(children: [
            IconButton(
                icon: Icon(Icons.close),
                onPressed: () => clientClose(gFFI.sessionId, gFFI)),
          ]),
          centerTitle: true,
          title: ToggleSwitch(
            initialLabelIndex: showLocal ? 0 : 1,
            activeBgColor: [MyTheme.idColor],
            inactiveBgColor: Theme.of(context).brightness == Brightness.light
                ? MyTheme.grayBg
                : null,
            inactiveFgColor: Theme.of(context).brightness == Brightness.light
                ? Colors.black54
                : null,
            totalSwitches: 2,
            minWidth: 100,
            fontSize: 15,
            iconSize: 18,
            labels: [translate("Local"), translate("Remote")],
            icons: [Icons.phone_android_sharp, Icons.screen_share],
            onToggle: (index) {
              final current = showLocal ? 0 : 1;
              if (index != current) {
                setState(() => showLocal = !showLocal);
              }
            },
          ),
          actions: [
            PopupMenuButton<String>(
                tooltip: "",
                icon: Icon(Icons.more_vert),
                itemBuilder: (context) {
                  return [
                    if (isAndroid && showLocal) ...[
                      PopupMenuItem(
                        value: 'workspace',
                        child: Row(
                          children: [
                            Icon(Icons.storage_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate('RustDesk storage')),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'choose_folder',
                        child: Row(
                          children: [
                            Icon(Icons.folder_open_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text('${translate('Other folders')}…'),
                          ],
                        ),
                      ),
                      const PopupMenuDivider(),
                    ],
                    PopupMenuItem(
                      child: Row(
                        children: [
                          Icon(Icons.refresh,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Refresh File"))
                        ],
                      ),
                      value: "refresh",
                    ),
                    if (isAndroid && !AndroidDocuments.isPath(currentDir.path))
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "import",
                        child: Row(
                          children: [
                            Icon(Icons.add_to_drive,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Add"))
                          ],
                        ),
                      ),
                    if (isAndroid && !AndroidDocuments.isPath(currentDir.path))
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "import_folder",
                        child: Row(
                          children: [
                            Icon(Icons.create_new_folder_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Import Folder"))
                          ],
                        ),
                      ),
                    if (isAndroid)
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "export_logs",
                        child: Row(
                          children: [
                            Icon(Icons.article_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Export Logs"))
                          ],
                        ),
                      ),
                    PopupMenuItem(
                      enabled: currentDir.path != "/",
                      child: Row(
                        children: [
                          Icon(Icons.check,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Multi Select"))
                        ],
                      ),
                      value: "select",
                    ),
                    PopupMenuItem(
                      enabled: currentDir.path != "/",
                      child: Row(
                        children: [
                          Icon(Icons.folder_outlined,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Create Folder"))
                        ],
                      ),
                      value: "folder",
                    ),
                    PopupMenuItem(
                      enabled: currentDir.path != "/",
                      child: Row(
                        children: [
                          Icon(
                              currentOptions.showHidden
                                  ? Icons.check_box_outlined
                                  : Icons.check_box_outline_blank,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Show Hidden Files"))
                        ],
                      ),
                      value: "hidden",
                    )
                  ];
                },
                onSelected: (v) {
                  if (v == 'workspace' || v == 'choose_folder') {
                    _changeLocalStorage(workspace: v == 'workspace');
                  } else if (v == "refresh") {
                    currentFileController.refresh();
                  } else if (v == "import") {
                    _importFiles();
                  } else if (v == "import_folder") {
                    _importFolder();
                  } else if (v == "export_logs") {
                    _exportLogs();
                  } else if (v == "select") {
                    model.localController.selectedItems.clear();
                    model.remoteController.selectedItems.clear();
                    selectMode.toggle(showLocal);
                    setState(() {});
                  } else if (v == "folder") {
                    final name = TextEditingController();
                    String? errorText;
                    gFFI.dialogManager.show((setState, close, context) {
                      name.addListener(() {
                        if (errorText != null) {
                          setState(() {
                            errorText = null;
                          });
                        }
                      });
                      return CustomAlertDialog(
                          title: Text(translate("Create Folder")),
                          content: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextFormField(
                                decoration: InputDecoration(
                                  labelText:
                                      translate("Please enter the folder name"),
                                  errorText: errorText,
                                ),
                                controller: name,
                              ).workaroundFreezeLinuxMint(),
                            ],
                          ),
                          actions: [
                            dialogButton("Cancel",
                                onPressed: () => close(false), isOutline: true),
                            dialogButton("OK", onPressed: () {
                              if (name.value.text.isNotEmpty) {
                                if (!PathUtil.validName(
                                    name.value.text,
                                    currentFileController
                                        .options.value.isWindows)) {
                                  setState(() {
                                    errorText =
                                        translate("Invalid folder name");
                                  });
                                  return;
                                }
                                currentFileController.createDir(PathUtil.join(
                                    currentDir.path,
                                    name.value.text,
                                    currentOptions.isWindows));
                                close();
                              }
                            })
                          ]);
                    });
                  } else if (v == "hidden") {
                    currentFileController.toggleShowHidden();
                  }
                }),
          ],
        ),
        body: showLocal
            ? FileManagerView(
                controller: model.localController,
                selectMode: selectMode,
              )
            : FileManagerView(
                controller: model.remoteController,
                selectMode: selectMode,
              ),
        bottomSheet: bottomSheet(),
      ));
  }

  // ---------------------------------------------------------------------------
  // iOS VibeGlass Bidirectional File Transfer (Figma P05 Panel 2)
  // ---------------------------------------------------------------------------

  Future<String?> _resolveIosLocalImportDir() {
    return resolveMobileLocalImportDir(
      isAndroidPlatform: isAndroid,
      activeLocalPath: model.localController.directory.value.path,
      homePath: model.localController.homePath,
      resolveAndroidWorkspace: AndroidDocuments.workspace,
      resolveIosDocsDir: () async =>
          (await getApplicationDocumentsDirectory()).path,
    );
  }

  Future<void> _iosImportAndMaybeUploadPaths(List<String> sourcePaths) async {
    if (sourcePaths.isEmpty || !mounted) return;
    final l10n = VibeL10n.current;
    final localDir = await _resolveIosLocalImportDir();
    if (localDir == null || localDir.isEmpty) {
      showToast(l10n.iosFtPickFailedToast, tone: VibeToastTone.error);
      return;
    }

    final stagedEntries = <Entry>[];
    var failedCount = 0;

    for (final srcPath in sourcePaths) {
      final srcFile = File(srcPath);
      if (!await srcFile.exists()) {
        failedCount++;
        continue;
      }
      final rawName = p.basename(srcPath).trim();
      final safeName = rawName.isEmpty ? 'file_${DateTime.now().millisecondsSinceEpoch}' : rawName;
      if (!PathUtil.validName(safeName, false)) {
        failedCount++;
        continue;
      }
      try {
        final targetPath = await resolveVibeIosUniqueFilePath(
          directoryPath: localDir,
          fileName: safeName,
        );
        final copied = await srcFile.copy(targetPath);
        final stat = await copied.stat();
        stagedEntries.add(
          Entry()
            ..entryType = 4
            ..name = p.basename(copied.path)
            ..path = copied.path
            ..size = stat.size
            ..modifiedTime = stat.modified.millisecondsSinceEpoch ~/ 1000,
        );
      } catch (e) {
        failedCount++;
        debugPrint('[VibeIosFileTransfer] failed to stage $safeName: $e');
      }
    }

    await model.localController.refresh();

    if (stagedEntries.isEmpty) {
      if (failedCount > 0) {
        showToast(l10n.iosFtPickFailedToast, tone: VibeToastTone.error);
      }
      return;
    }

    if (!showLocal) {
      final uploadItems = SelectedItems(isLocal: true);
      for (final entry in stagedEntries) {
        uploadItems.add(entry);
      }
      unawaited(
        model.localController.sendFiles(
          uploadItems,
          model.remoteController.directoryData(),
        ),
      );
      showToast(
        l10n.iosFtQueuedTransferToast(stagedEntries.length),
        tone: VibeToastTone.success,
      );
    } else {
      showToast(
        l10n.iosFtImportedLocalToast(stagedEntries.length),
        tone: VibeToastTone.success,
      );
    }
  }

  Future<void> _iosPickFromFiles() async {
    if (isAndroid && showLocal && !AndroidDocuments.isPath(currentDir.path)) {
      await _importFiles();
      return;
    }
    if (_iosPickingMedia) return;
    _iosPickingMedia = true;
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (result == null || result.files.isEmpty) return;
      final paths = result.files
          .map((f) => f.path)
          .whereType<String>()
          .where((pStr) => pStr.trim().isNotEmpty)
          .toList(growable: false);
      await _iosImportAndMaybeUploadPaths(paths);
    } catch (e) {
      debugPrint('[VibeIosFileTransfer] FilePicker error: $e');
      showToast(VibeL10n.current.iosFtPickFailedToast, tone: VibeToastTone.error);
    } finally {
      _iosPickingMedia = false;
    }
  }

  Future<void> _iosPickFromPhotos() async {
    if (_iosPickingMedia) return;
    _iosPickingMedia = true;
    try {
      final picker = ImagePicker();
      final images = await picker.pickMultiImage();
      if (images.isEmpty) return;
      final paths = images
          .map((x) => x.path)
          .where((pStr) => pStr.trim().isNotEmpty)
          .toList(growable: false);
      await _iosImportAndMaybeUploadPaths(paths);
    } catch (e) {
      debugPrint('[VibeIosFileTransfer] ImagePicker error: $e');
      showToast(VibeL10n.current.iosFtPickFailedToast, tone: VibeToastTone.error);
    } finally {
      _iosPickingMedia = false;
    }
  }

  Future<void> _iosShareLocalFile(String path) async {
    final ok = await VibeIosHostBridge.shareFile(path);
    if (!ok && mounted) {
      showToast(
        VibeL10n.current.iosFtShareFailedToast,
        tone: VibeToastTone.error,
      );
    }
  }

  void _iosTransferSingleEntry(Entry entry, {required bool isLocalSide}) {
    final items = SelectedItems(isLocal: isLocalSide)..add(entry);
    final source = isLocalSide ? model.localController : model.remoteController;
    final target = isLocalSide ? model.remoteController : model.localController;
    unawaited(source.sendFiles(items, target.directoryData()));
    showToast(
      VibeL10n.current.iosFtQueuedTransferToast(1),
      tone: VibeToastTone.success,
    );
  }

  void _iosTransferSelected(SelectedItems items) {
    if (items.items.isEmpty) return;
    final count = items.items.length;
    final source =
        items.isLocal ? model.localController : model.remoteController;
    final target =
        items.isLocal ? model.remoteController : model.localController;
    unawaited(source.sendFiles(items, target.directoryData()));
    items.clear();
    selectMode.value = SelectMode.none;
    setState(() {});
    showToast(
      VibeL10n.current.iosFtQueuedTransferToast(count),
      tone: VibeToastTone.success,
    );
  }

  void _iosShowCreateFolderDialog() {
    final controller = currentFileController;
    final dirPath = currentDir.path;
    final isWin = currentOptions.isWindows;
    gFFI.dialogManager.show((setState, close, context) {
      final l10n = context.vibeL10n;
      return VibeGlassFileNameDialog(
        icon: Icons.create_new_folder_outlined,
        title: l10n.iosFtNewFolderBtn,
        subtitle: dirPath.isEmpty ? '/' : dirPath,
        initialText: '',
        selectBasename: false,
        isDirectory: true,
        hintText: translate('Please enter the folder name'),
        cancelLabel: translate('Cancel'),
        confirmLabel: translate('OK'),
        validator: (name) {
          final trimmed = name.trim();
          if (trimmed.isEmpty) return translate('Invalid folder name');
          if (!PathUtil.validName(trimmed, isWin)) {
            return translate('Invalid folder name');
          }
          if (controller.directory.value.entries
              .any((e) => e.name == trimmed)) {
            return translate('Already exists');
          }
          return null;
        },
        onConfirmed: (name) async {
          final trimmed = name.trim();
          if (trimmed.isNotEmpty) {
            await controller.createDir(PathUtil.join(dirPath, trimmed, isWin));
          }
          close();
        },
        onCancel: close,
      );
    });
  }

  void _iosShowMoreMenu(Offset anchor) {
    final controller = currentFileController;
    final l10n = context.vibeL10n;
    final canMutateDir = currentDir.path != '/';
    final isSelecting = selectMode.value != SelectMode.none;
    final isAndroidSafLocal = isAndroid && showLocal;
    final canUseAndroidSaf =
        isAndroidSafLocal && !AndroidDocuments.isPath(currentDir.path);
    showVibeGlassContextMenu(
      context: context,
      globalPosition: anchor,
      alignRight: true,
      entries: [
        if (isAndroidSafLocal) ...[
          VibeGlassMenuItem(
            icon: Icons.storage_outlined,
            label: l10n.androidFtAppStorageMenu,
            onTap: () => unawaited(_changeLocalStorage(workspace: true)),
          ),
          VibeGlassMenuItem(
            icon: Icons.folder_open_outlined,
            label: l10n.androidFtOtherFoldersMenu,
            onTap: () => unawaited(_changeLocalStorage(workspace: false)),
          ),
          if (canUseAndroidSaf && currentDir.path.isNotEmpty)
            VibeGlassMenuItem(
              icon: Icons.drive_folder_upload_outlined,
              label: l10n.androidFtImportFolderMenu,
              onTap: () => unawaited(_importFolder()),
            ),
          if (currentDir.path.isNotEmpty)
            VibeGlassMenuItem(
              icon: Icons.article_outlined,
              label: l10n.androidFtExportLogsMenu,
              onTap: () => unawaited(_exportLogs()),
            ),
          const VibeGlassMenuDivider(),
        ],
        VibeGlassMenuItem(
          icon: Icons.create_new_folder_outlined,
          label: l10n.iosFtNewFolderBtn,
          enabled: canMutateDir,
          onTap: _iosShowCreateFolderDialog,
        ),
        VibeGlassMenuItem(
          icon: isSelecting
              ? Icons.check_box_rounded
              : Icons.checklist_rounded,
          label:
              isSelecting ? l10n.iosFtExitSelectBtn : l10n.iosFtMultiSelectBtn,
          enabled: canMutateDir,
          onTap: () {
            model.localController.selectedItems.clear();
            model.remoteController.selectedItems.clear();
            selectMode.toggle(showLocal);
            setState(() {});
          },
        ),
        VibeGlassMenuToggleItem(
          icon: Icons.visibility_outlined,
          label: l10n.iosFtShowHiddenBtn,
          value: currentOptions.showHidden,
          enabled: canMutateDir,
          style: VibeGlassMenuToggleStyle.switchPill,
          onChanged: (_) => controller.toggleShowHidden(),
        ),
        const VibeGlassMenuDivider(),
        for (final sort in SortBy.values)
          VibeGlassMenuToggleItem(
            label: '${l10n.iosFtSortMenuTitle} · ${translate(sort.toString())}',
            value: controller.sortBy.value == sort,
            style: VibeGlassMenuToggleStyle.checkmark,
            onChanged: (_) {
              final nextAsc = controller.sortBy.value == sort
                  ? !controller.sortAscending
                  : true;
              controller.changeSortStyle(sort, ascending: nextAsc);
              setState(() {});
            },
          ),
      ],
    );
  }

  void _iosShowEntryMenu(Entry entry, Offset anchor) {
    final controller = currentFileController;
    final l10n = context.vibeL10n;
    final isLocalSide = showLocal;
    final canRename = !entry.isDrive &&
        versionCmp(gFFI.ffiModel.pi.version, '1.3.0') >= 0;
    showVibeGlassContextMenu(
      context: context,
      globalPosition: anchor,
      alignRight: true,
      entries: [
        if (!entry.isDrive)
          VibeGlassMenuItem(
            icon: isLocalSide
                ? Icons.cloud_upload_outlined
                : Icons.cloud_download_outlined,
            label: isLocalSide
                ? l10n.iosFtUploadToRemoteBtn
                : l10n.iosFtDownloadBtn,
            onTap: () =>
                _iosTransferSingleEntry(entry, isLocalSide: isLocalSide),
          ),
        if (isLocalSide &&
            entry.isFile &&
            isMobileLocalFileShareable(
              isAndroidPlatform: isAndroid,
              path: entry.path,
            ))
          VibeGlassMenuItem(
            icon: isAndroid ? Icons.share_rounded : Icons.ios_share_rounded,
            label: l10n.iosFtShareSaveBtn,
            onTap: () => unawaited(_iosShareLocalFile(entry.path)),
          ),
        if (isAndroid &&
            isLocalSide &&
            entry.isFile &&
            !AndroidDocuments.isPath(currentDir.path))
          VibeGlassMenuItem(
            icon: Icons.save_alt_rounded,
            label: l10n.androidFtSaveAsBtn,
            onTap: () => unawaited(_exportFile(entry)),
          ),
        if (canRename)
          VibeGlassMenuItem(
            icon: Icons.drive_file_rename_outline_rounded,
            label: l10n.iosFtRenameBtn,
            onTap: () =>
                unawaited(controller.renameAction(entry, isLocalSide)),
          ),
        if (!entry.isDrive) ...[
          const VibeGlassMenuDivider(),
          VibeGlassMenuItem(
            icon: Icons.delete_outline_rounded,
            label: l10n.iosFtDeleteBtn,
            danger: true,
            onTap: () {
              final items = SelectedItems(isLocal: isLocalSide)..add(entry);
              unawaited(controller.removeAction(items));
            },
          ),
        ],
      ],
    );
  }

  Widget _buildIosVibeFileManager(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selectMode.value != SelectMode.none) {
          model.localController.selectedItems.clear();
          model.remoteController.selectedItems.clear();
          selectMode.value = SelectMode.none;
          setState(() {});
          return;
        }
        if (currentFileController.history.isNotEmpty) {
          currentFileController.goBack();
          return;
        }
        clientClose(gFFI.sessionId, gFFI);
      },
      child: Obx(() {
        final ctrl = currentFileController;
        final dir = ctrl.directory.value;
        final opts = ctrl.options.value;
        final activeSelected = getActiveSelectedItems();
        final jobs = model.jobController.jobTable.toList(growable: false);
        final isSelecting = selectMode.value != SelectMode.none;
        final segments = PathUtil.split(ctrl.shortPath, opts.isWindows);

        return VibeIosFileTransferSurface(
          peerTitle: gFFI.ffiModel.pi.hostname.isNotEmpty
              ? gFFI.ffiModel.pi.hostname
              : widget.id,
          showLocal: showLocal,
          breadcrumbSegments: segments,
          fullPath: dir.path,
          entries: dir.entries,
          selectionMode: isSelecting && selectMode.value.eq(showLocal),
          selectedEntries: isSelecting && selectMode.value.eq(showLocal)
              ? ctrl.selectedItems.items.toSet()
              : const <Entry>{},
          jobs: jobs,
          queueExpanded: _iosQueueExpanded,
          onToggleQueueExpanded: () =>
              setState(() => _iosQueueExpanded = !_iosQueueExpanded),
          onBack: () => clientClose(gFFI.sessionId, gFFI),
          onSegmentChanged: (nextShowLocal) {
            if (showLocal == nextShowLocal) return;
            model.localController.selectedItems.clear();
            model.remoteController.selectedItems.clear();
            selectMode.value = SelectMode.none;
            setState(() => showLocal = nextShowLocal);
          },
          onRefresh: () => unawaited(ctrl.refresh()),
          onGoHome: ctrl.goToHomeDirectory,
          onGoParent: ctrl.goToParentDirectory,
          onTapBreadcrumbIndex: (idx) {
            final targetSegments = segments.sublist(0, idx + 1);
            var targetPath = '';
            final home = opts.home;
            if (targetSegments.isNotEmpty && home.startsWith(targetSegments[0])) {
              for (final seg in targetSegments) {
                targetPath = PathUtil.join(targetPath, seg, opts.isWindows);
              }
            } else {
              targetPath = home;
              for (final seg in targetSegments) {
                targetPath = PathUtil.join(targetPath, seg, opts.isWindows);
              }
            }
            unawaited(ctrl.openDirectory(targetPath));
          },
          onPickFiles: () => unawaited(_iosPickFromFiles()),
          onPickPhotos: () => unawaited(_iosPickFromPhotos()),
          onOpenMoreMenu: _iosShowMoreMenu,
          onTapEntry: (entry) {
            if (isSelecting && selectMode.value.eq(showLocal)) {
              if (ctrl.selectedItems.items.contains(entry)) {
                ctrl.selectedItems.remove(entry);
              } else {
                ctrl.selectedItems.add(entry);
              }
              setState(() {});
              return;
            }
            if (entry.isDirectory || entry.isDrive) {
              unawaited(ctrl.openDirectory(entry.path));
            } else if (showLocal) {
              if (isMobileLocalFileShareable(
                isAndroidPlatform: isAndroid,
                path: entry.path,
              )) {
                unawaited(_iosShareLocalFile(entry.path));
              } else {
                // External Android SAF files cannot be shared via FileProvider;
                // tapping directly queues upload to the remote peer cleanly.
                _iosTransferSingleEntry(entry, isLocalSide: true);
              }
            } else {
              _iosTransferSingleEntry(entry, isLocalSide: false);
            }
          },
          onLongPressEntry: (entry) {
            if (entry.isDrive) return;
            model.localController.selectedItems.clear();
            model.remoteController.selectedItems.clear();
            selectMode.value =
                showLocal ? SelectMode.local : SelectMode.remote;
            ctrl.selectedItems.add(entry);
            setState(() {});
          },
          onQuickTransferEntry: (entry) =>
              _iosTransferSingleEntry(entry, isLocalSide: showLocal),
          onShareEntry: (showLocal &&
                  isMobileLocalFileShareable(
                    isAndroidPlatform: isAndroid,
                    path: dir.path,
                  ))
              ? (entry) => unawaited(_iosShareLocalFile(entry.path))
              : null,
          onOpenEntryMenu: _iosShowEntryMenu,
          onTransferSelected: activeSelected == null
              ? null
              : () => _iosTransferSelected(activeSelected),
          onExportSelected: (isAndroid &&
                  showLocal &&
                  !AndroidDocuments.isPath(currentDir.path) &&
                  activeSelected != null &&
                  activeSelected.isLocal &&
                  activeSelected.items.isNotEmpty)
              ? () {
                  if (activeSelected.items.length == 1 &&
                      activeSelected.items.single.isFile) {
                    unawaited(_exportFile(activeSelected.items.single));
                  } else {
                    unawaited(_exportItems(activeSelected));
                  }
                }
              : null,
          onDeleteSelected: activeSelected == null
              ? null
              : () async {
                  await ctrl.removeAction(activeSelected);
                  activeSelected.clear();
                  selectMode.value = SelectMode.none;
                  if (mounted) setState(() {});
                },
          onCancelSelection: () {
            model.localController.selectedItems.clear();
            model.remoteController.selectedItems.clear();
            selectMode.value = SelectMode.none;
            setState(() {});
          },
          onResumeJob: (job) => model.jobController.resumeJob(job.id),
          onCancelJob: (job) => unawaited(
            cancelAndRemoveVibeIosTransferJob(
              job: job,
              cancelBackendJob: model.jobController.cancelJob,
              jobTable: model.jobController.jobTable,
              refreshTable: model.jobController.jobTable.refresh,
            ),
          ),
          onShareCompletedJob: (job) {
            final resolvedPath = resolveVibeIosCompletedDownloadFilePath(job);
            if (resolvedPath != null) {
              unawaited(_iosShareLocalFile(resolvedPath));
            } else {
              showToast(
                VibeL10n.current.iosFtShareFailedToast,
                tone: VibeToastTone.error,
              );
            }
          },
          onClearFinishedJobs: () {
            model.jobController.jobTable.removeWhere(
              (j) => j.state == JobState.done || j.state == JobState.error,
            );
          },
        );
      }),
    );
  }

  Widget? bottomSheet() {
    return Obx(() {
      final selectedItems = getActiveSelectedItems();
      final jobTable = model.jobController.jobTable;

      final localLabel = selectedItems?.isLocal == null
          ? ""
          : " [${selectedItems!.isLocal ? translate("Local") : translate("Remote")}]";
      if (!(selectMode.value == SelectMode.none)) {
        final selectedItemsLen =
            "${selectedItems?.items.length ?? 0} ${translate("items")}";
        if (selectedItems == null ||
            selectedItems.items.isEmpty ||
            selectMode.value.eq(showLocal)) {
          return BottomSheetBody(
              leading: Icon(Icons.check),
              title: translate("Selected"),
              text: selectedItemsLen + localLabel,
              onCanceled: () {
                selectedItems?.items.clear();
                selectMode.value = SelectMode.none;
                setState(() {});
              },
              actions: [
                if (isAndroid &&
                    !AndroidDocuments.isPath(currentDir.path) &&
                    selectedItems?.isLocal == true &&
                    selectedItems?.items.isNotEmpty == true) ...[
                  if (selectedItems!.items.length == 1 &&
                      selectedItems!.items.single.isFile)
                    IconButton(
                      tooltip: translate("Save as"),
                      icon: Icon(Icons.save_alt),
                      onPressed: () =>
                          _exportFile(selectedItems!.items.single),
                    )
                  else
                    IconButton(
                      tooltip: translate("Export"),
                      icon: Icon(Icons.drive_folder_upload),
                      onPressed: () => _exportItems(selectedItems!),
                    ),
                ],
                IconButton(
                  icon: Icon(Icons.compare_arrows),
                  onPressed: () => setState(() => showLocal = !showLocal),
                ),
                IconButton(
                  icon: Icon(Icons.delete_forever),
                  onPressed: selectedItems != null
                      ? () async {
                          if (selectedItems.items.isNotEmpty) {
                            await currentFileController
                                .removeAction(selectedItems);
                            selectedItems.items.clear();
                            selectMode.value = SelectMode.none;
                          }
                        }
                      : null,
                )
              ]);
        } else {
          return BottomSheetBody(
              leading: Icon(Icons.input),
              title: translate("Paste here?"),
              text: selectedItemsLen + localLabel,
              onCanceled: () {
                selectedItems.items.clear();
                selectMode.value = SelectMode.none;
                setState(() {});
              },
              actions: [
                IconButton(
                  icon: Icon(Icons.compare_arrows),
                  onPressed: () => setState(() => showLocal = !showLocal),
                ),
                IconButton(
                  icon: Icon(Icons.paste),
                  onPressed: () {
                    selectMode.value = SelectMode.none;
                    final otherSide = showLocal
                        ? model.remoteController
                        : model.localController;
                    final thisSideData =
                        DirectoryData(currentDir, currentOptions);
                    otherSide.sendFiles(selectedItems, thisSideData);
                    selectedItems.items.clear();
                    selectMode.value = SelectMode.none;
                  },
                )
              ]);
        }
      }

      if (jobTable.isEmpty) {
        return Offstage();
      }

      // Find the first job that is in progress (the one actually transferring data)
      // Rust backend processes jobs sequentially, so the first inProgress job is the active one
      final activeJob = jobTable
              .firstWhereOrNull((job) => job.state == JobState.inProgress) ??
          jobTable.last;

      switch (activeJob.state) {
        case JobState.inProgress:
          return BottomSheetBody(
            leading: CircularProgressIndicator(),
            title: translate("Waiting"),
            text: "${readableFileSize(activeJob.speed)}/s",
            onCanceled: () {
              model.jobController.cancelJob(activeJob.id);
              jobTable.clear();
            },
          );
        case JobState.done:
          return BottomSheetBody(
            leading: Icon(Icons.check),
            title: "${translate("Successful")}!",
            text: activeJob.display(),
            onCanceled: () => jobTable.clear(),
          );
        case JobState.error:
          return BottomSheetBody(
            leading: Icon(Icons.error),
            title: "${translate("Error")}!",
            text: "",
            onCanceled: () => jobTable.clear(),
          );
        case JobState.none:
          break;
        case JobState.paused:
          // TODO: Handle this case.
          break;
      }
      return Offstage();
    });
  }

  SelectedItems? getActiveSelectedItems() {
    final localSelectedItems = model.localController.selectedItems;
    final remoteSelectedItems = model.remoteController.selectedItems;

    if (localSelectedItems.items.isNotEmpty &&
        remoteSelectedItems.items.isNotEmpty) {
      // assert unreachable
      debugPrint("Wrong SelectedItems state, reset");
      localSelectedItems.clear();
      remoteSelectedItems.clear();
    }

    if (localSelectedItems.items.isEmpty && remoteSelectedItems.items.isEmpty) {
      return null;
    }

    if (localSelectedItems.items.length > remoteSelectedItems.items.length) {
      return localSelectedItems;
    } else {
      return remoteSelectedItems;
    }
  }
}

class FileManagerView extends StatefulWidget {
  final FileController controller;
  final Rx<SelectMode> selectMode;

  FileManagerView({required this.controller, required this.selectMode});

  @override
  State<StatefulWidget> createState() => _FileManagerViewState();
}

class _FileManagerViewState extends State<FileManagerView> {
  final _listScrollController = ScrollController();
  final _breadCrumbScroller = ScrollController();
  late final ascending = Rx<bool>(controller.sortAscending);

  bool get isLocal => widget.controller.isLocal;
  FileController get controller => widget.controller;
  SelectedItems get _selectedItems => widget.controller.selectedItems;

  @override
  void initState() {
    super.initState();
    controller.directory.listen((e) => breadCrumbScrollToEnd());
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      headTools(),
      Expanded(child: Obx(() {
        final entries = controller.directory.value.entries;
        return ListView.builder(
          controller: _listScrollController,
          itemCount: entries.length + 1,
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return listTail();
            }
            var selected = false;
            if (widget.selectMode.value != SelectMode.none) {
              selected = _selectedItems.items.contains(entries[index]);
            }

            final sizeStr = entries[index].isFile
                ? readableFileSize(entries[index].size.toDouble())
                : "";

            final showCheckBox = () {
              return widget.selectMode.value != SelectMode.none &&
                  widget.selectMode.value.eq(controller.selectedItems.isLocal);
            }();
            return Card(
              child: ListTile(
                leading: entries[index].isDrive
                    ? Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Image(
                            image: iconHardDrive,
                            fit: BoxFit.scaleDown,
                            color: Theme.of(context)
                                .iconTheme
                                .color
                                ?.withOpacity(0.7)))
                    : Icon(
                        entries[index].isFile
                            ? Icons.feed_outlined
                            : Icons.folder,
                        size: 40),
                title: Text(entries[index].name),
                selected: selected,
                subtitle: entries[index].isDrive
                    ? null
                    : Text(
                        "${entries[index].lastModified().toString().replaceAll(".000", "")}   $sizeStr",
                        style: TextStyle(fontSize: 12, color: MyTheme.darkGray),
                      ),
                trailing: entries[index].isDrive
                    ? null
                    : showCheckBox
                        ? Checkbox(
                            value: selected,
                            onChanged: (v) {
                              if (v == null) return;
                              if (v && !selected) {
                                _selectedItems.add(entries[index]);
                              } else if (!v && selected) {
                                _selectedItems.remove(entries[index]);
                              }
                              setState(() {});
                            })
                        : PopupMenuButton<String>(
                            tooltip: "",
                            icon: Icon(Icons.more_vert),
                            itemBuilder: (context) {
                              return [
                                PopupMenuItem(
                                  child: Text(translate("Delete")),
                                  value: "delete",
                                ),
                                PopupMenuItem(
                                  child: Text(translate("Multi Select")),
                                  value: "multi_select",
                                ),
                                PopupMenuItem(
                                  child: Text(translate("Properties")),
                                  value: "properties",
                                  enabled: false,
                                ),
                                if (!entries[index].isDrive &&
                                    versionCmp(gFFI.ffiModel.pi.version,
                                            "1.3.0") >=
                                        0)
                                  PopupMenuItem(
                                    child: Text(translate("Rename")),
                                    value: "rename",
                                  )
                              ];
                            },
                            onSelected: (v) {
                              if (v == "delete") {
                                final items = SelectedItems(isLocal: isLocal);
                                items.add(entries[index]);
                                controller.removeAction(items);
                              } else if (v == "multi_select") {
                                _selectedItems.clear();
                                widget.selectMode.toggle(isLocal);
                                setState(() {});
                              } else if (v == "rename") {
                                controller.renameAction(
                                    entries[index], isLocal);
                              }
                            }),
                onTap: () {
                  if (showCheckBox) {
                    if (selected) {
                      _selectedItems.remove(entries[index]);
                    } else {
                      _selectedItems.add(entries[index]);
                    }
                    setState(() {});
                    return;
                  }
                  if (entries[index].isDirectory || entries[index].isDrive) {
                    controller.openDirectory(entries[index].path);
                  } else {
                    // Perform file-related tasks.
                  }
                },
                onLongPress: entries[index].isDrive
                    ? null
                    : () {
                        _selectedItems.clear();
                        widget.selectMode.toggle(isLocal);
                        if (widget.selectMode.value != SelectMode.none) {
                          _selectedItems.add(entries[index]);
                        }
                        setState(() {});
                      },
              ),
            );
          },
        );
      }))
    ]);
  }

  void breadCrumbScrollToEnd() {
    Future.delayed(Duration(milliseconds: 200), () {
      if (_breadCrumbScroller.hasClients) {
        _breadCrumbScroller.animateTo(
            _breadCrumbScroller.position.maxScrollExtent,
            duration: Duration(milliseconds: 200),
            curve: Curves.fastLinearToSlowEaseIn);
      }
    });
  }

  Widget headTools() => Container(
          child: Row(
        children: [
          Expanded(child: Obx(() {
            final home = controller.options.value.home;
            final isWindows = controller.options.value.isWindows;
            return BreadCrumb(
              items: getPathBreadCrumbItems(controller.shortPath, isWindows,
                  () => controller.goToHomeDirectory(), (list) {
                var path = "";
                if (home.startsWith(list[0])) {
                  // absolute path
                  for (var item in list) {
                    path = PathUtil.join(path, item, isWindows);
                  }
                } else {
                  path += home;
                  for (var item in list) {
                    path = PathUtil.join(path, item, isWindows);
                  }
                }
                controller.openDirectory(path);
              }),
              divider: Icon(Icons.chevron_right),
              overflow: ScrollableOverflow(controller: _breadCrumbScroller),
            );
          })),
          Row(
            children: [
              IconButton(
                icon: Icon(Icons.arrow_back),
                onPressed: controller.goBack,
              ),
              IconButton(
                icon: Icon(Icons.arrow_upward),
                onPressed: controller.goToParentDirectory,
              ),
              PopupMenuButton<SortBy>(
                  tooltip: "",
                  icon: Icon(Icons.sort),
                  itemBuilder: (context) {
                    return SortBy.values
                        .map((e) => PopupMenuItem(
                              child: Text(translate(e.toString())),
                              value: e,
                            ))
                        .toList();
                  },
                  onSelected: (sortBy) {
                    // If selecting the same sort option, flip the order
                    // If selecting a different sort option, use ascending order
                    if (controller.sortBy.value == sortBy) {
                      ascending.value = !controller.sortAscending;
                    } else {
                      ascending.value = true;
                    }
                    controller.changeSortStyle(sortBy,
                        ascending: ascending.value);
                  }),
            ],
          )
        ],
      ));

  Widget listTail() => Obx(() => Container(
        height: 100,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(30, 5, 30, 0),
              child: Text(
                AndroidDocuments.displayPath(controller.directory.value.path),
                style: TextStyle(color: MyTheme.darkGray),
              ),
            ),
            Padding(
              padding: EdgeInsets.all(2),
              child: Text(
                "${translate("Total")}: ${controller.directory.value.entries.length} ${translate("items")}",
                style: TextStyle(color: MyTheme.darkGray),
              ),
            )
          ],
        ),
      ));

  List<BreadCrumbItem> getPathBreadCrumbItems(String shortPath, bool isWindows,
      void Function() onHome, void Function(List<String>) onPressed) {
    final list = PathUtil.split(shortPath, isWindows);
    final breadCrumbList = [
      BreadCrumbItem(
          content: IconButton(
        icon: Icon(Icons.home_filled),
        onPressed: onHome,
      ))
    ];
    breadCrumbList.addAll(list.asMap().entries.map((e) => BreadCrumbItem(
        content: TextButton(
            child: Text(e.value),
            style:
                ButtonStyle(minimumSize: MaterialStateProperty.all(Size(0, 0))),
            onPressed: () => onPressed(list.sublist(0, e.key + 1))))));
    return breadCrumbList;
  }
}

class BottomSheetBody extends StatelessWidget {
  BottomSheetBody(
      {required this.leading,
      required this.title,
      required this.text,
      this.onCanceled,
      this.actions});

  final Widget leading;
  final String title;
  final String text;
  final VoidCallback? onCanceled;
  final List<IconButton>? actions;

  @override
  BottomSheet build(BuildContext context) {
    // ignore: no_leading_underscores_for_local_identifiers
    final _actions = actions ?? [];
    return BottomSheet(
      builder: (BuildContext context) {
        return Container(
            height: 65,
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
                color: MyTheme.accent50,
                borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 15),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      leading,
                      SizedBox(width: 16),
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: TextStyle(fontSize: 18)),
                          Text(text,
                              style: TextStyle(fontSize: 14)) // TODO color
                        ],
                      )
                    ],
                  ),
                  Row(children: () {
                    _actions.add(IconButton(
                      icon: Icon(Icons.cancel_outlined),
                      onPressed: onCanceled,
                    ));
                    return _actions;
                  }())
                ],
              ),
            ));
      },
      onClosing: () {},
      // backgroundColor: MyTheme.grayBg,
      enableDrag: false,
    );
  }
}

/// Semantic file category for iOS `VibeGlass` file badges (zero desktop deps).
enum VibeIosFileCategory { folder, drive, archive, code, image, shell, doc }

const Set<String> _kIosArchiveExts = {
  '.zip', '.dmg', '.pkg', '.tar', '.gz', '.tgz', '.7z', '.rar', '.ipa',
};
const Set<String> _kIosCodeExts = {
  '.rs', '.dart', '.py', '.ts', '.tsx', '.js', '.jsx', '.swift', '.mm',
  '.c', '.cpp', '.h', '.go', '.json', '.yaml', '.yml', '.html', '.css',
  '.toml', '.md', '.sql',
};
const Set<String> _kIosImageExts = {
  '.png', '.jpg', '.jpeg', '.webp', '.gif', '.svg', '.heic', '.bmp',
};
const Set<String> _kIosShellExts = {'.sh', '.zsh', '.bash', '.command'};

VibeIosFileCategory classifyVibeIosFileCategory(Entry entry) {
  if (entry.isDrive) return VibeIosFileCategory.drive;
  if (entry.isDirectory) return VibeIosFileCategory.folder;
  final lower = entry.name.toLowerCase();
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tar.bz2')) {
    return VibeIosFileCategory.archive;
  }
  final ext = p.extension(lower);
  if (_kIosArchiveExts.contains(ext)) return VibeIosFileCategory.archive;
  if (_kIosCodeExts.contains(ext)) return VibeIosFileCategory.code;
  if (_kIosImageExts.contains(ext)) return VibeIosFileCategory.image;
  if (_kIosShellExts.contains(ext)) return VibeIosFileCategory.shell;
  return VibeIosFileCategory.doc;
}

/// Resolves a collision-free local destination path (`name (1).ext`, ...) when
/// staging iOS Files / Photos items into the local app folder.
Future<String> resolveVibeIosUniqueFilePath({
  required String directoryPath,
  required String fileName,
}) async {
  var candidate = p.join(directoryPath, fileName);
  if (!await File(candidate).exists()) return candidate;
  final ext = p.extension(fileName);
  final base = ext.isEmpty
      ? fileName
      : fileName.substring(0, fileName.length - ext.length);
  for (var i = 1; i < 1000; i++) {
    candidate = p.join(directoryPath, '$base ($i)$ext');
    if (!await File(candidate).exists()) return candidate;
  }
  return p.join(
    directoryPath,
    '${base}_${DateTime.now().millisecondsSinceEpoch}$ext',
  );
}

/// Computes normalized `[0.0, 1.0]` transfer progress ratio for a [JobProgress].
double computeVibeIosJobProgressRatio(JobProgress job) {
  if (job.state == JobState.done) return 1.0;
  if (job.totalSize <= 0) return 0.0;
  return (job.finishedSize / job.totalSize).clamp(0.0, 1.0);
}

/// Resolves the shareable local file path for a completed remote-to-local
/// download job:
/// - Handles `loadLastJob` resumed jobs where `job.to` is already the full file
///   path;
/// - Handles regular `FileController.sendFiles` downloads where `job.to` holds
///   the destination directory and `job.fileName` holds the downloaded file name;
/// - Returns `null` for directories or missing files so the iOS share sheet is
///   never invoked on a directory.
String? resolveVibeIosCompletedDownloadFilePath(
  JobProgress job, {
  bool Function(String path)? fileExists,
}) {
  final trimmedTo = job.to.trim();
  if (trimmedTo.isEmpty) return null;
  final exists = fileExists ?? ((path) => File(path).existsSync());
  if (exists(trimmedTo)) return trimmedTo;

  final trimmedName = job.fileName.trim();
  if (trimmedName.isEmpty) return null;
  final joined = p.join(trimmedTo, trimmedName);
  if (exists(joined)) return joined;
  return null;
}

/// Cancels a backend transfer job and deterministically removes it from
/// [jobTable] (Rust `cancel_transfer_job` intentionally emits no `job_done` /
/// `job_error` callback, matching desktop `_cancelSingleJob`).
Future<void> cancelAndRemoveVibeIosTransferJob({
  required JobProgress job,
  required Future<void> Function(int jobId) cancelBackendJob,
  required List<JobProgress> jobTable,
  VoidCallback? refreshTable,
}) async {
  try {
    await cancelBackendJob(job.id);
  } finally {
    jobTable.remove(job);
    refreshTable?.call();
  }
}

/// Pure, testable `VibeGlass` iOS Bidirectional File Transfer surface
/// (`P05` Panel 2 Light & Dark).
///
/// Features: Remote Mac / Local iPhone segmented switch, scrollable path
/// breadcrumbs, iOS Files & Photos upload/import actions, semantic file cards
/// with `>= 44pt` touch targets, multi-select action bar, and collapsible
/// resume-capable transfer queue tray. Zero `BackdropFilter`, 100% [VibeL10n].
class VibeIosFileTransferSurface extends StatelessWidget {
  const VibeIosFileTransferSurface({
    super.key,
    required this.peerTitle,
    required this.showLocal,
    required this.breadcrumbSegments,
    required this.fullPath,
    required this.entries,
    required this.selectionMode,
    required this.selectedEntries,
    required this.jobs,
    required this.queueExpanded,
    required this.onToggleQueueExpanded,
    required this.onBack,
    required this.onSegmentChanged,
    required this.onRefresh,
    required this.onGoHome,
    required this.onGoParent,
    required this.onTapBreadcrumbIndex,
    required this.onPickFiles,
    required this.onPickPhotos,
    required this.onOpenMoreMenu,
    required this.onTapEntry,
    required this.onLongPressEntry,
    required this.onQuickTransferEntry,
    required this.onOpenEntryMenu,
    this.onShareEntry,
    this.onTransferSelected,
    this.onExportSelected,
    this.onDeleteSelected,
    this.onCancelSelection,
    this.onResumeJob,
    this.onCancelJob,
    this.onShareCompletedJob,
    this.resolveCompletedDownloadPath,
    this.onClearFinishedJobs,
  });

  final String peerTitle;
  final bool showLocal;
  final List<String> breadcrumbSegments;
  final String fullPath;
  final List<Entry> entries;
  final bool selectionMode;
  final Set<Entry> selectedEntries;
  final List<JobProgress> jobs;
  final bool queueExpanded;
  final VoidCallback onToggleQueueExpanded;
  final VoidCallback onBack;
  final ValueChanged<bool> onSegmentChanged;
  final VoidCallback onRefresh;
  final VoidCallback onGoHome;
  final VoidCallback onGoParent;
  final ValueChanged<int> onTapBreadcrumbIndex;
  final VoidCallback onPickFiles;
  final VoidCallback onPickPhotos;
  final ValueChanged<Offset> onOpenMoreMenu;
  final ValueChanged<Entry> onTapEntry;
  final ValueChanged<Entry> onLongPressEntry;
  final ValueChanged<Entry> onQuickTransferEntry;
  final void Function(Entry entry, Offset anchor) onOpenEntryMenu;
  final ValueChanged<Entry>? onShareEntry;
  final VoidCallback? onTransferSelected;
  final VoidCallback? onExportSelected;
  final VoidCallback? onDeleteSelected;
  final VoidCallback? onCancelSelection;
  final ValueChanged<JobProgress>? onResumeJob;
  final ValueChanged<JobProgress>? onCancelJob;
  final ValueChanged<JobProgress>? onShareCompletedJob;
  final String? Function(JobProgress job)? resolveCompletedDownloadPath;
  final VoidCallback? onClearFinishedJobs;

  static const Key surfaceKey = Key('vibe_ios_ft_surface');
  static const Key segmentRemoteKey = Key('vibe_ios_ft_seg_remote');
  static const Key segmentLocalKey = Key('vibe_ios_ft_seg_local');
  static const Key pickFilesButtonKey = Key('vibe_ios_ft_pick_files');
  static const Key pickPhotosButtonKey = Key('vibe_ios_ft_pick_photos');
  static const Key queueHeaderKey = Key('vibe_ios_ft_queue_header');
  static const Key queueListKey = Key('vibe_ios_ft_queue_list');
  static const Key selectionBarKey = Key('vibe_ios_ft_selection_bar');

  static Key resumeJobButtonKey(int jobId) => Key('vibe_ios_ft_resume_$jobId');
  static Key cancelJobButtonKey(int jobId) => Key('vibe_ios_ft_cancel_$jobId');
  static Key shareJobButtonKey(int jobId) => Key('vibe_ios_ft_share_job_$jobId');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final pageBg = glass.isDark
        ? const Color(0xFF0A0F1E)
        : const Color(0xFFF3F6FD);

    return Scaffold(
      key: surfaceKey,
      backgroundColor: pageBg,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTopBar(context, glass, l10n),
            _buildSegmentAndQuickActions(glass, l10n),
            _buildBreadcrumbBar(glass, l10n),
            Expanded(
              child: entries.isEmpty
                  ? _buildEmptyState(glass, l10n)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
                      itemCount: entries.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) => _buildEntryCard(
                        context,
                        glass,
                        l10n,
                        entries[index],
                      ),
                    ),
            ),
            if (selectionMode) _buildSelectionActionBar(glass, l10n),
            if (jobs.isNotEmpty) _buildTransferQueueTray(glass, l10n),
            if (!selectionMode && jobs.isEmpty)
              SizedBox(height: MediaQuery.paddingOf(context).bottom),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(16, 23, 41, 0.94)
            : const Color.fromRGBO(255, 255, 255, 0.94),
        border: Border(
          bottom: BorderSide(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.10)
                : const Color.fromRGBO(15, 23, 42, 0.08),
          ),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              onPressed: onBack,
              tooltip: l10n.iosFtBackTooltip,
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 19,
                color: glass.textPrimary,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  peerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                Text(
                  fullPath.isEmpty ? '/' : fullPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              onPressed: onRefresh,
              tooltip: l10n.iosFtRefreshTooltip,
              icon: Icon(
                Icons.refresh_rounded,
                size: 20,
                color: glass.textSecondary,
              ),
            ),
          ),
          Builder(
            builder: (btnCtx) => SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                tooltip: l10n.iosFtMoreTooltip,
                onPressed: () {
                  final box = btnCtx.findRenderObject() as RenderBox?;
                  final pos = box == null
                      ? const Offset(320, 96)
                      : box.localToGlobal(
                          Offset(box.size.width, box.size.height),
                        );
                  onOpenMoreMenu(pos);
                },
                icon: Icon(
                  Icons.more_horiz_rounded,
                  size: 21,
                  color: glass.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentAndQuickActions(
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    final trackBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.07)
        : const Color.fromRGBO(15, 23, 42, 0.06);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 44,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: trackBg,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _VibeIosSegmentButton(
                    key: segmentRemoteKey,
                    selected: !showLocal,
                    icon: Icons.laptop_mac_rounded,
                    label: l10n.iosFtSegmentRemote,
                    onTap: () => onSegmentChanged(false),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _VibeIosSegmentButton(
                    key: segmentLocalKey,
                    selected: showLocal,
                    icon: isAndroid
                        ? Icons.phone_android_rounded
                        : Icons.phone_iphone_rounded,
                    label: l10n.iosFtSegmentLocal,
                    onTap: () => onSegmentChanged(true),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: OutlinedButton.icon(
                    key: pickFilesButtonKey,
                    onPressed: onPickFiles,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.05)
                          : const Color.fromRGBO(255, 255, 255, 0.90),
                      foregroundColor: glass.brandOrbitStart,
                      side: BorderSide(
                        color: glass.brandOrbitStart.withAlpha(90),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.upload_file_rounded, size: 17),
                    label: Text(
                      showLocal
                          ? l10n.iosFtImportFilesBtn
                          : l10n.iosFtUploadFilesBtn,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: OutlinedButton.icon(
                    key: pickPhotosButtonKey,
                    onPressed: onPickPhotos,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.05)
                          : const Color.fromRGBO(255, 255, 255, 0.90),
                      foregroundColor: glass.brandOrbitEnd,
                      side: BorderSide(
                        color: glass.brandOrbitEnd.withAlpha(90),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.photo_library_outlined, size: 17),
                    label: Text(
                      showLocal
                          ? l10n.iosFtImportPhotosBtn
                          : l10n.iosFtUploadPhotosBtn,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBreadcrumbBar(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      height: 44,
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.09)
              : const Color.fromRGBO(15, 23, 42, 0.08),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            height: 40,
            child: IconButton(
              onPressed: onGoHome,
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.home_rounded,
                size: 18,
                color: glass.brandOrbitStart,
              ),
            ),
          ),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: breadcrumbSegments.length,
              separatorBuilder: (_, __) => Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: glass.textMuted,
              ),
              itemBuilder: (context, idx) {
                final isLast = idx == breadcrumbSegments.length - 1;
                return TextButton(
                  onPressed: () => onTapBreadcrumbIndex(idx),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(36, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    foregroundColor:
                        isLast ? glass.textPrimary : glass.textSecondary,
                  ),
                  child: Text(
                    breadcrumbSegments[idx],
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isLast ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            width: 40,
            height: 40,
            child: IconButton(
              onPressed: onGoParent,
              padding: EdgeInsets.zero,
              tooltip: l10n.iosFtParentDirTooltip,
              icon: Icon(
                Icons.arrow_upward_rounded,
                size: 18,
                color: glass.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(VibeGlassTheme glass, VibeStrings l10n) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_open_rounded,
              size: 44,
              color: glass.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              l10n.iosFtEmptyDirTitle,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.iosFtEmptyDirSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: glass.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEntryCard(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Entry entry,
  ) {
    final selected = selectedEntries.contains(entry);
    final category = classifyVibeIosFileCategory(entry);
    final (badgeIcon, badgeColor) = _badgeForCategory(category, glass);
    final sizeText =
        entry.isFile ? readableFileSize(entry.size.toDouble()) : '';
    final dateText = entry.isDrive || entry.modifiedTime <= 0
        ? ''
        : entry.lastModified().toString().replaceAll('.000', '');
    final subtitle = [dateText, sizeText].where((s) => s.isNotEmpty).join(' · ');

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onTapEntry(entry),
        onLongPress: entry.isDrive ? null : () => onLongPressEntry(entry),
        borderRadius: BorderRadius.circular(15),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          decoration: BoxDecoration(
            color: selected
                ? glass.brandOrbitStart.withAlpha(glass.isDark ? 42 : 24)
                : (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.05)
                    : const Color.fromRGBO(255, 255, 255, 0.92)),
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: selected
                  ? glass.brandOrbitStart.withAlpha(140)
                  : (glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.09)
                      : const Color.fromRGBO(15, 23, 42, 0.08)),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: badgeColor.withAlpha(glass.isDark ? 44 : 24),
                  borderRadius: BorderRadius.circular(11),
                ),
                alignment: Alignment.center,
                child: Icon(badgeIcon, size: 20, color: badgeColor),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selectionMode && !entry.isDrive)
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(
                    selected
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 22,
                    color: selected ? glass.brandOrbitStart : glass.textMuted,
                  ),
                )
              else if (!entry.isDrive) ...[
                if (entry.isFile && showLocal && onShareEntry != null)
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      tooltip: l10n.iosFtShareSaveBtn,
                      onPressed: () => onShareEntry!(entry),
                      icon: Icon(
                        isAndroid
                            ? Icons.share_rounded
                            : Icons.ios_share_rounded,
                        size: 19,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                  )
                else if (entry.isFile)
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      tooltip: showLocal
                          ? l10n.iosFtUploadToRemoteBtn
                          : l10n.iosFtDownloadBtn,
                      onPressed: () => onQuickTransferEntry(entry),
                      icon: Icon(
                        showLocal
                            ? Icons.cloud_upload_outlined
                            : Icons.cloud_download_outlined,
                        size: 19,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                  ),
                Builder(
                  builder: (menuCtx) => SizedBox(
                    width: 44,
                    height: 44,
                    child: IconButton(
                      tooltip: l10n.iosFtMoreTooltip,
                      onPressed: () {
                        final box = menuCtx.findRenderObject() as RenderBox?;
                        final pos = box == null
                            ? const Offset(300, 240)
                            : box.localToGlobal(
                                Offset(box.size.width, box.size.height),
                              );
                        onOpenEntryMenu(entry, pos);
                      },
                      icon: Icon(
                        Icons.more_vert_rounded,
                        size: 19,
                        color: glass.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  (IconData, Color) _badgeForCategory(
    VibeIosFileCategory category,
    VibeGlassTheme glass,
  ) {
    return switch (category) {
      VibeIosFileCategory.folder => (
          Icons.folder_rounded,
          glass.textPrimary,
        ),
      VibeIosFileCategory.drive => (
          Icons.storage_rounded,
          glass.brandOrbitStart,
        ),
      VibeIosFileCategory.archive => (
          Icons.inventory_2_outlined,
          glass.amber,
        ),
      VibeIosFileCategory.code => (
          Icons.code_rounded,
          glass.brandOrbitStart,
        ),
      VibeIosFileCategory.image => (
          Icons.image_outlined,
          glass.mint,
        ),
      VibeIosFileCategory.shell => (
          Icons.terminal_rounded,
          glass.textPrimary,
        ),
      VibeIosFileCategory.doc => (
          Icons.description_outlined,
          glass.textSecondary,
        ),
    };
  }

  Widget _buildSelectionActionBar(VibeGlassTheme glass, VibeStrings l10n) {
    final count = selectedEntries.length;
    return Container(
      key: selectionBarKey,
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(22, 31, 54, 0.96)
            : const Color.fromRGBO(255, 255, 255, 0.97),
        border: Border(
          top: BorderSide(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.12)
                : const Color.fromRGBO(15, 23, 42, 0.09),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        bottom: jobs.isEmpty,
        child: Row(
          children: [
            Expanded(
              child: Text(
                l10n.iosFtSelectedCount(count),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
            ),
            if (onExportSelected != null) ...[
              const SizedBox(width: 6),
              SizedBox(
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: count == 0 ? null : onExportSelected,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: glass.textPrimary,
                    side: BorderSide(color: glass.divider),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  icon: const Icon(Icons.save_alt_rounded, size: 17),
                  label: Text(
                    l10n.androidFtExportSelectedBtn,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            SizedBox(
              height: 44,
              child: TextButton.icon(
                onPressed: count == 0 ? null : onTransferSelected,
                style: TextButton.styleFrom(
                  backgroundColor: glass.primaryCtaStart,
                  foregroundColor: glass.primaryCtaFg,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                icon: Icon(
                  showLocal
                      ? Icons.cloud_upload_outlined
                      : Icons.cloud_download_outlined,
                  size: 17,
                ),
                label: Text(
                  showLocal
                      ? l10n.iosFtUploadToRemoteBtn
                      : l10n.iosFtDownloadBtn,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                tooltip: l10n.iosFtDeleteBtn,
                onPressed: count == 0 ? null : onDeleteSelected,
                icon: Icon(Icons.delete_outline_rounded, color: glass.coral),
              ),
            ),
            SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                tooltip: l10n.iosFtExitSelectBtn,
                onPressed: onCancelSelection,
                icon: Icon(Icons.close_rounded, color: glass.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTransferQueueTray(VibeGlassTheme glass, VibeStrings l10n) {
    final activeJobs =
        jobs.where((j) => j.state == JobState.inProgress).toList();
    final pausedJobs = jobs.where((j) => j.state == JobState.paused).toList();
    final doneJobs = jobs.where((j) => j.state == JobState.done).toList();
    final totalSpeed = activeJobs.fold<double>(0.0, (acc, j) => acc + j.speed);

    final summaryText = activeJobs.isNotEmpty
        ? l10n.iosFtQueueSummaryActive(
            activeJobs.length,
            '${readableFileSize(totalSpeed)}/s',
          )
        : (pausedJobs.isNotEmpty
            ? l10n.iosFtQueueSummaryPaused(pausedJobs.length)
            : l10n.iosFtQueueSummaryDone(doneJobs.length));

    final summaryRatio = activeJobs.isNotEmpty
        ? activeJobs
                .map(computeVibeIosJobProgressRatio)
                .fold<double>(0.0, (a, b) => a + b) /
            activeJobs.length
        : (pausedJobs.isNotEmpty ? 0.5 : 1.0);

    return Container(
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(18, 26, 46, 0.96)
            : const Color.fromRGBO(255, 255, 255, 0.97),
        border: Border(
          top: BorderSide(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.14)
                : const Color.fromRGBO(15, 23, 42, 0.10),
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(2, 6, 23, 0.60)
                : const Color.fromRGBO(15, 23, 42, 0.10),
            blurRadius: 18,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              key: queueHeaderKey,
              onTap: onToggleQueueExpanded,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: activeJobs.isNotEmpty
                                ? glass.brandOrbitStart
                                : (pausedJobs.isNotEmpty
                                    ? glass.amber
                                    : glass.mint),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${l10n.iosFtQueueTitle} · $summaryText',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        if (queueExpanded &&
                            (doneJobs.isNotEmpty ||
                                jobs.any((j) => j.state == JobState.error)) &&
                            onClearFinishedJobs != null)
                          TextButton(
                            onPressed: onClearFinishedJobs,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(44, 36),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              foregroundColor: glass.textSecondary,
                            ),
                            child: Text(
                              l10n.iosFtQueueClearDoneBtn,
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                        Icon(
                          queueExpanded
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_up_rounded,
                          size: 22,
                          color: glass.textSecondary,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        minHeight: 3.5,
                        value: summaryRatio,
                        backgroundColor: glass.isDark
                            ? const Color.fromRGBO(255, 255, 255, 0.10)
                            : const Color.fromRGBO(15, 23, 42, 0.08),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          activeJobs.isNotEmpty
                              ? glass.brandOrbitStart
                              : (pausedJobs.isNotEmpty
                                  ? glass.amber
                                  : glass.mint),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (queueExpanded)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ListView.separated(
                  key: queueListKey,
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  itemCount: jobs.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 7),
                  itemBuilder: (context, idx) =>
                      _buildQueueJobRow(glass, l10n, jobs[idx]),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueJobRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    JobProgress job,
  ) {
    final ratio = computeVibeIosJobProgressRatio(job);
    final dirLabel = job.isRemoteToLocal
        ? l10n.iosFtDirectionDownload
        : l10n.iosFtDirectionUpload;
    final statusLabel = switch (job.state) {
      JobState.inProgress =>
        '${l10n.iosFtQueueStatusRunning} · ${readableFileSize(job.speed)}/s',
      JobState.paused => l10n.iosFtQueueStatusPaused,
      JobState.done => l10n.iosFtQueueStatusDone,
      JobState.error =>
        job.err.isNotEmpty ? job.err : l10n.iosFtQueueStatusError,
      JobState.none => l10n.iosFtQueueStatusRunning,
    };
    final statusColor = switch (job.state) {
      JobState.inProgress || JobState.none => glass.brandOrbitStart,
      JobState.paused => glass.amber,
      JobState.done => glass.mint,
      JobState.error => glass.coral,
    };

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : const Color.fromRGBO(243, 246, 253, 0.90),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.09)
              : const Color.fromRGBO(15, 23, 42, 0.07),
        ),
      ),
      child: Row(
        children: [
          Icon(
            job.isRemoteToLocal
                ? Icons.arrow_downward_rounded
                : Icons.arrow_upward_rounded,
            size: 16,
            color: statusColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  job.fileName.isNotEmpty ? job.fileName : job.jobName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$dirLabel · $statusLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(fontSize: 10.5, color: statusColor),
                ),
                if (job.state == JobState.inProgress ||
                    job.state == JobState.paused) ...[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 3,
                      value: ratio,
                      backgroundColor: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.10)
                          : const Color.fromRGBO(15, 23, 42, 0.08),
                      valueColor: AlwaysStoppedAnimation<Color>(statusColor),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (job.state == JobState.paused && onResumeJob != null)
            SizedBox(
              height: 44,
              child: TextButton(
                key: resumeJobButtonKey(job.id),
                onPressed: () => onResumeJob!(job),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  foregroundColor: glass.brandOrbitStart,
                ),
                child: Text(
                  l10n.iosFtQueueResumeBtn,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          if ((job.state == JobState.inProgress ||
                  job.state == JobState.paused) &&
              onCancelJob != null)
            SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                key: cancelJobButtonKey(job.id),
                tooltip: l10n.iosFtQueueCancelBtn,
                onPressed: () => onCancelJob!(job),
                icon: Icon(Icons.close_rounded, size: 18, color: glass.coral),
              ),
            ),
          if (job.state == JobState.done &&
              job.isRemoteToLocal &&
              onShareCompletedJob != null &&
              (resolveCompletedDownloadPath ??
                      resolveVibeIosCompletedDownloadFilePath)(job) !=
                  null)
            SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                key: shareJobButtonKey(job.id),
                tooltip: l10n.iosFtShareSaveBtn,
                onPressed: () => onShareCompletedJob!(job),
                icon: Icon(
                  Icons.ios_share_rounded,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VibeIosSegmentButton extends StatelessWidget {
  const _VibeIosSegmentButton({
    super.key,
    required this.selected,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            color: selected
                ? (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.14)
                    : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
            border: selected
                ? Border.all(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.22)
                        : const Color.fromRGBO(15, 23, 42, 0.08),
                  )
                : null,
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? glass.brandOrbitStart : glass.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? glass.textPrimary : glass.textSecondary,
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
