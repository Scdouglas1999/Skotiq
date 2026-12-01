import 'dart:io';

import 'package:meta/meta.dart';

import 'windows_posix_rename.dart';

/// Windows refuses a plain rename onto a file another process holds open
/// (an antivirus scan, the search indexer, a backup or sync tool), whatever
/// sharing that process allowed, with access denied (5) or a sharing
/// violation (32). A holder that allowed delete sharing is replaced at once
/// ([renameWithPosixSemantics]); any other holder is waited out for this long
/// before the refusal is reported.
const windowsHeldFileRenameBudget = Duration(seconds: 2);

const _windowsHeldFileRenamePause = Duration(milliseconds: 50);
const _windowsHeldFileErrors = {5, 32};

/// Win32 codes for a volume that cannot rename with POSIX semantics:
/// invalid function, not supported, invalid parameter, invalid level.
const _posixRenameUnsupported = {1, 50, 87, 124};

/// The replace removed the old target but the new contents could not be
/// renamed onto its name in time; they are still in [temporaryPath], which
/// is kept.
class ReplaceIncompleteException extends FileSystemException {
  const ReplaceIncompleteException(
    this.temporaryPath,
    String target,
    OSError? error,
  ) : super(
        'Removed the old file but could not rename the new one onto it; the '
        'new contents are kept in $temporaryPath',
        target,
        error,
      );

  final String temporaryPath;
}

/// Replaces [target] whole or not at all.
///
/// [write] fills a temporary sibling of [target] (at [temporaryPath], by
/// default `<target>.tmp`), which is then renamed onto [target]. Rename
/// replaces an existing file in one step on every platform Dart supports, so
/// a crash at any instant leaves either the previous file or the new one.
/// The sibling keeps the rename on one filesystem. On Windows a target another
/// process holds open is handled by [renameReplacing]. When [write] or the
/// rename fails, the temporary file is removed and the error rethrown, except
/// after a [ReplaceIncompleteException], whose temporary file holds the only
/// copy of the new contents.
Future<T> replaceFileAtomically<T>(
  File target,
  Future<T> Function(File temporary) write, {
  String? temporaryPath,
}) async {
  final temporary = File(temporaryPath ?? '${target.path}.tmp');
  try {
    final result = await write(temporary);
    await renameReplacing(temporary, target.path);
    return result;
  } on ReplaceIncompleteException {
    rethrow;
  } on Object {
    try {
      if (await temporary.exists()) await temporary.delete();
    } on FileSystemException {
      // The write's own failure is the one worth reporting.
    }
    rethrow;
  }
}

/// [replaceFileAtomically] with [contents] as the new text, flushed to disk
/// before the rename.
Future<void> writeStringAtomically(
  File target,
  String contents, {
  String? temporaryPath,
}) => replaceFileAtomically(
  target,
  (temporary) => temporary.writeAsString(contents, flush: true),
  temporaryPath: temporaryPath,
);

/// [replaceFileAtomically] with [bytes] as the new contents, flushed to disk
/// before the rename.
Future<void> writeBytesAtomically(
  File target,
  List<int> bytes, {
  String? temporaryPath,
}) => replaceFileAtomically(
  target,
  (temporary) => temporary.writeAsBytes(bytes, flush: true),
  temporaryPath: temporaryPath,
);

/// Renames [source] onto [targetPath], replacing it. On Windows ([windows],
/// by default the running platform) a rename refused because [targetPath] is
/// held open goes to [replaceHeld] (by default [replaceHeldTarget]), which
/// replaces a target held with delete sharing; while that fails too, both are
/// tried again every [pause] until [budget] runs out, and then the rename's
/// refusal is thrown. Any other rename failure is thrown at once.
@visibleForTesting
Future<void> renameReplacing(
  File source,
  String targetPath, {
  bool? windows,
  Duration budget = windowsHeldFileRenameBudget,
  Duration pause = _windowsHeldFileRenamePause,
  Future<void> Function(File source, String targetPath)? rename,
  Future<void> Function(File source, String targetPath)? replaceHeld,
}) async {
  final move = rename ?? (File from, String to) => from.rename(to);
  final replace = replaceHeld ?? replaceHeldTarget;
  final onWindows = windows ?? Platform.isWindows;
  final elapsed = Stopwatch()..start();
  while (true) {
    try {
      await move(source, targetPath);
      return;
    } on FileSystemException catch (error) {
      if (!onWindows || !_isHeld(error)) rethrow;
      try {
        await replace(source, targetPath);
        return;
      } on ReplaceIncompleteException {
        rethrow;
      } on FileSystemException {
        // Refused, or a volume that answers in a way not foreseen here: the
        // wait below still applies and its end reports the rename's refusal.
      }
      if (elapsed.elapsed + pause > budget) rethrow;
      await Future<void>.delayed(pause);
    }
  }
}

/// Replaces [targetPath], held open by another process, with [source]:
/// a POSIX-semantics rename ([posixRename]) where the volume supports it.
/// Where it does not, the target is deleted (which a holder without delete
/// sharing refuses, leaving it intact) and [source] renamed onto the freed
/// name, tried again every [pause] for up to [budget] while the deleted
/// file's name lingers until its holder lets go. If the name is not free by
/// then, [source] is kept and a [ReplaceIncompleteException] thrown.
@visibleForTesting
Future<void> replaceHeldTarget(
  File source,
  String targetPath, {
  void Function(String sourcePath, String targetPath) posixRename =
      renameWithPosixSemantics,
  Future<void> Function(File source, String targetPath)? rename,
  Future<void> Function(String path)? delete,
  Duration budget = windowsHeldFileRenameBudget,
  Duration pause = _windowsHeldFileRenamePause,
}) async {
  try {
    posixRename(source.path, targetPath);
    return;
  } on FileSystemException catch (error) {
    if (!_posixRenameUnsupported.contains(error.osError?.errorCode)) rethrow;
  }
  final move = rename ?? (File from, String to) => from.rename(to);
  await (delete ?? (String path) => File(path).delete())(targetPath);
  final elapsed = Stopwatch()..start();
  while (true) {
    try {
      await move(source, targetPath);
      return;
    } on FileSystemException catch (error) {
      if (elapsed.elapsed + pause > budget) {
        throw ReplaceIncompleteException(
          source.path,
          targetPath,
          error.osError,
        );
      }
      await Future<void>.delayed(pause);
    }
  }
}

bool _isHeld(FileSystemException error) =>
    _windowsHeldFileErrors.contains(error.osError?.errorCode);
