import 'dart:io';

import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/errors.dart';
import 'package:skotiq_core/models.dart' show FrameFiles;
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart' show DeviceTraits;

import '../utils/snackbar_helper.dart';
import 'path_picker_port.dart';
import '../widgets/remote_directory_picker_dialog.dart';
import '../widgets/remote_host_path_dialog.dart';

/// What a check of a folder found.
sealed class FolderCheck {
  const FolderCheck();
}

/// The folder is there and takes files.
final class FolderUsable extends FolderCheck {
  const FolderUsable([this.path]);

  /// The folder as the imaging host names it (links and `..` resolved), when
  /// the host said.
  final String? path;
}

/// No folder at that path yet.
final class FolderMissing extends FolderCheck {
  const FolderMissing();
}

/// The path cannot hold files; [reason] says why in words an operator can act
/// on.
class FolderRefused extends FolderCheck {
  const FolderRefused(this.reason);

  final String reason;
}

/// Not a full path, so it names no folder at all and cannot be stored even
/// for a drive that is not mounted yet.
final class FolderNotFullPath extends FolderRefused {
  const FolderNotFullPath(super.reason);
}

/// The check could not be made, for [reason] (the host did not answer).
final class FolderUnchecked extends FolderCheck {
  const FolderUnchecked(this.reason);

  final String reason;
}

/// A folder chosen in a picker and what its check found.
typedef PickedFolder = ({String path, FolderCheck verdict});

/// One path a screen asks for on the machine that owns the data, as each side
/// asks for it: this computer's system picker, or the dialog a linked client
/// types a host path into. A frame file on the host is picked with
/// [HostFolders.pickFrameFile] instead, which browses the host.
class HostPathRequest {
  const HostPathRequest({
    required this.hostTitle,
    this.hostHint,
    this.hostSubmitLabel = 'Use path',
    this.hostClearLabel,
    this.folder = false,
    this.typeLabel,
    this.extensions,
    this.confirmLabel,
    this.initialDirectory,
  });

  /// The linked host's dialog: its title, the example path, the submit
  /// label, and the label of the button that clears the path (none when
  /// null).
  final String hostTitle;
  final String? hostHint;
  final String hostSubmitLabel;
  final String? hostClearLabel;

  /// This computer's picker chooses a folder, not a file.
  final bool folder;

  /// The file kind this computer's picker offers, by [typeLabel] and
  /// [extensions] (any file when null).
  final String? typeLabel;
  final List<String>? extensions;

  /// This computer's picker: its confirm button and the folder it opens in.
  final String? confirmLabel;
  final String? initialDirectory;
}

/// The folders the imaging host writes into (captures, flats), for every
/// screen that asks for one: on this computer when it is the host, on the
/// linked host otherwise ([hostFoldersProvider] picks the side). One rule for
/// both: a full path to a folder that exists and takes a file. Screens keep
/// only their titles and what they do with a missing folder.
abstract class HostFolders {
  const HostFolders();

  /// The folder picker of the side these folders are on.
  Future<String?> pick(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  });

  /// One file or folder on the side these folders are on, as [request]
  /// describes it. A linked host's dialog starts from [currentPath] and
  /// answers `''` when its clear button is pressed.
  Future<String?> pickPath(
    BuildContext context,
    HostPathRequest request, {
    String? currentPath,
  });

  /// One frame file (FITS, XISF or camera raw) on the side these folders are
  /// on, as that side names it.
  Future<String?> pickFrameFile(
    BuildContext context, {
    required String title,
    String? initialPath,
  });

  /// Any number of frame files on the side these folders are on, as that
  /// side names them; empty when none were chosen.
  Future<List<String>> pickFrameFiles(
    BuildContext context, {
    required String title,
  });

  /// Whether [path] can take files.
  Future<FolderCheck> check(String path);

  /// [check], after making [path] when it is missing and this side makes
  /// folders on request.
  Future<FolderCheck> prepare(String path);

  /// [pick], with the picked folder's [check].
  Future<PickedFolder?> pickChecked(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  }) async {
    final picked = await pick(
      context,
      title: title,
      initialPath: initialPath,
      confirmLabel: confirmLabel,
    );
    if (picked == null) return null;
    return (path: picked, verdict: await check(picked));
  }

  /// [pickChecked], keeping only a folder that takes files: any other is
  /// refused with its reason shown and null returned.
  Future<String?> pickUsable(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  }) async {
    final picked = await pickChecked(
      context,
      title: title,
      initialPath: initialPath,
      confirmLabel: confirmLabel,
    );
    if (picked == null) return null;
    final (:path, :verdict) = picked;
    if (verdict is FolderUsable) return path;
    if (context.mounted) {
      context.showErrorSnackBar(switch (verdict) {
        FolderRefused(:final reason) ||
        FolderUnchecked(:final reason) =>
          '$path cannot be used. $reason',
        _ => '$path is not there any more.',
      });
    }
    return null;
  }
}

/// Folders on this computer: the system picker, a write probe, and the file
/// manager. Also what [localFoldersProvider] hands to screens whose folder is
/// always this computer's (backups, the app's data and logs, exports).
class LocalFolders extends HostFolders {
  const LocalFolders([this._picker = const PlatformPathPicker()]);

  final PathPicker _picker;

  @override
  Future<String?> pick(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  }) {
    final start = initialPath?.trim();
    return _picker.getDirectoryPath(
      confirmButtonText: confirmLabel,
      initialDirectory: start == null || start.isEmpty ? null : start,
    );
  }

  @override
  Future<String?> pickPath(
    BuildContext context,
    HostPathRequest request, {
    String? currentPath,
  }) async {
    if (request.folder) {
      return _picker.getDirectoryPath(
        initialDirectory: request.initialDirectory,
        confirmButtonText: request.confirmLabel,
      );
    }
    final file = await _picker.openFile(
      acceptedTypeGroups: [
        file_selector.XTypeGroup(
          label: request.typeLabel,
          extensions: request.extensions,
        ),
      ],
      initialDirectory: request.initialDirectory,
      confirmButtonText: request.confirmLabel,
    );
    return file?.path;
  }

  @override
  Future<String?> pickFrameFile(
    BuildContext context, {
    required String title,
    String? initialPath,
  }) async {
    final start = initialPath?.trim();
    final file = await _picker.openFile(
      acceptedTypeGroups: const [
        file_selector.XTypeGroup(
          label: 'FITS, XISF and camera raw frames',
          extensions: FrameFiles.all,
        ),
      ],
      initialDirectory: start == null || start.isEmpty ? null : start,
      confirmButtonText: 'Select',
    );
    return file?.path;
  }

  @override
  Future<List<String>> pickFrameFiles(
    BuildContext context, {
    required String title,
  }) async {
    final files = await _picker.openFiles(
      acceptedTypeGroups: const [
        file_selector.XTypeGroup(
          label: 'FITS, XISF and camera raw frames',
          extensions: FrameFiles.all,
        ),
      ],
    );
    return [for (final file in files) file.path];
  }

  @override
  Future<FolderCheck> check(String path) async {
    final folder = path.trim();
    if (folder.isEmpty) return const FolderRefused('Enter a folder.');
    if (!p.isAbsolute(folder)) {
      return FolderNotFullPath(
        'Enter a full path, such as '
        '${Platform.isWindows ? r'D:\Astro\Lights' : '/home/you/Astro'}.',
      );
    }
    final directory = Directory(folder);
    if (!await directory.exists()) {
      return await File(folder).exists()
          ? const FolderRefused('That is a file, not a folder.')
          : const FolderMissing();
    }
    final probe = File(p.join(folder, '.skotiq_write_probe'));
    try {
      await probe.writeAsString('probe');
      await probe.delete();
      return const FolderUsable();
    } on FileSystemException catch (error) {
      return FolderRefused(notWritableReason(error));
    }
  }

  @override
  Future<FolderCheck> prepare(String path) async {
    final verdict = await check(path);
    if (verdict is! FolderMissing) return verdict;
    try {
      await create(path);
    } on FileSystemException catch (error) {
      return FolderRefused(userFacingError(error));
    }
    return check(path);
  }

  /// Makes a missing folder.
  Future<void> create(String path) =>
      Directory(path.trim()).create(recursive: true);

  /// Opens [path] in the file manager, or copies it where there is none to
  /// open (a phone or tablet). A folder the app writes to may not exist until
  /// its first file, and a file manager cannot open it before then, so it is
  /// made first.
  Future<void> reveal(BuildContext context, String path) async {
    await create(path);
    if (DeviceTraits.current.touchOs) {
      await Clipboard.setData(ClipboardData(text: path));
      if (context.mounted) context.showSuccessSnackBar('Path copied: $path');
      return;
    }
    final opener = Platform.isWindows
        ? 'explorer'
        : Platform.isMacOS
            ? 'open'
            : 'xdg-open';
    await Process.start(opener, [path], runInShell: true);
  }
}

/// Folders on the linked imaging host: its folder browser, and the host's own
/// check of a path.
class LinkedHostFolders extends HostFolders {
  const LinkedHostFolders(this._files);

  final HostFiles _files;

  @override
  Future<String?> pick(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  }) =>
      RemoteDirectoryPickerDialog.show(
        context,
        title: title,
        initialPath: initialPath,
      );

  @override
  Future<String?> pickPath(
    BuildContext context,
    HostPathRequest request, {
    String? currentPath,
  }) =>
      RemoteHostPathDialog.show(
        context,
        title: request.hostTitle,
        initialPath: currentPath,
        hintText: request.hostHint,
        submitLabel: request.hostSubmitLabel,
        clearLabel: request.hostClearLabel,
      );

  @override
  Future<String?> pickFrameFile(
    BuildContext context, {
    required String title,
    String? initialPath,
  }) =>
      RemoteDirectoryPickerDialog.showFrameFile(
        context,
        title: title,
        initialPath: initialPath,
      );

  @override
  Future<List<String>> pickFrameFiles(
    BuildContext context, {
    required String title,
  }) async =>
      await RemoteDirectoryPickerDialog.showFrameFiles(
        context,
        title: title,
      ) ??
      const <String>[];

  /// The host's folder browser checks a folder before it closes.
  @override
  Future<PickedFolder?> pickChecked(
    BuildContext context, {
    required String title,
    String? initialPath,
    String confirmLabel = 'Select',
  }) async {
    final picked = await pick(context, title: title, initialPath: initialPath);
    return picked == null
        ? null
        : (path: picked, verdict: const FolderUsable());
  }

  @override
  Future<FolderCheck> check(String path) async {
    final folder = path.trim();
    if (folder.isEmpty) return const FolderRefused('Enter a folder.');
    final HostDirectoryVerdict result;
    try {
      result = await _files.validateRemoteDirectory(
        folder,
        mustExist: true,
        mustBeWritable: true,
      );
    } catch (error) {
      return FolderUnchecked(
        'Could not ask the imaging host about this folder: '
        '${userFacingError(error)}',
      );
    }
    return folderCheckOf(result);
  }

  /// The host makes a missing folder inside its allowed folders, as the
  /// folder browser's New folder does.
  @override
  Future<FolderCheck> prepare(String path) async {
    final verdict = await check(path);
    if (verdict is! FolderMissing) return verdict;
    try {
      return folderCheckOf(
        await _files.validateRemoteDirectory(
          path.trim(),
          mustExist: true,
          mustBeWritable: true,
          create: true,
        ),
      );
    } catch (error) {
      return FolderUnchecked(
        'Could not ask the imaging host to make this folder: '
        '${userFacingError(error)}',
      );
    }
  }
}

/// What the host's answer about a folder means for the folder pickers.
FolderCheck folderCheckOf(HostDirectoryVerdict verdict) {
  if (verdict.valid) return FolderUsable(verdict.normalizedPath);
  if (!verdict.exists && verdict.error == null) return const FolderMissing();
  return FolderRefused(
    verdict.reason ??
        (verdict.exists
            ? 'The imaging host cannot write to this folder.'
            : 'The imaging host refused this folder.'),
  );
}

/// The one line a failed write probe shows. [FileSystemException.message] is
/// the generic dart:io phrase ("Cannot open file"); the cause an operator can
/// act on ("Permission denied", "Read-only file system") is only in
/// [OSError.message].
String notWritableReason(FileSystemException error) {
  final reason = error.osError?.message.trim() ?? '';
  return reason.isEmpty
      ? 'Not writable: ${error.message}'
      : 'Not writable: $reason';
}

/// Folders on this computer, whichever machine is the imaging host.
final localFoldersProvider = Provider<LocalFolders>(
    (ref) => LocalFolders(ref.watch(pathPickerProvider)));

/// The folders the imaging host writes into. A new value when the host
/// changes, so work started for one host can tell it is stale.
final hostFoldersProvider = hostRoleProvider<HostFolders>(
  here: (ref) => ref.watch(localFoldersProvider),
  linked: (ref, host) => LinkedHostFolders(host.files),
);
