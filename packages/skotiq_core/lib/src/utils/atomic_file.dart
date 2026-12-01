import 'dart:io';

import 'package:meta/meta.dart';

/// Windows refuses to rename onto a file another process holds open (an
/// antivirus scan, the search indexer, a backup or sync tool), whatever
/// sharing that process allowed, with access denied (5) or a sharing
/// violation (32). Those holders let go within moments, so the rename is
/// tried again for this long before the refusal is reported.
const windowsHeldFileRenameBudget = Duration(seconds: 2);

const _windowsHeldFileRenamePause = Duration(milliseconds: 50);
const _windowsHeldFileErrors = {5, 32};

/// Replaces [target] whole or not at all.
///
/// [write] fills a temporary sibling of [target] (at [temporaryPath], by
/// default `<target>.tmp`), which is then renamed onto [target]. Rename
/// replaces an existing file in one step on every platform Dart supports, so
/// a crash at any instant leaves either the previous file or the new one.
/// The sibling keeps the rename on one filesystem. On Windows a rename onto a
/// target another process holds open is retried ([renameReplacing]). When
/// [write] or the rename fails, the temporary file is removed and the error
/// rethrown.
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
/// held open is tried again every [pause] until [budget] runs out; then that
/// refusal is thrown. Any other failure is thrown at once.
@visibleForTesting
Future<void> renameReplacing(
  File source,
  String targetPath, {
  bool? windows,
  Duration budget = windowsHeldFileRenameBudget,
  Duration pause = _windowsHeldFileRenamePause,
  Future<void> Function(File source, String targetPath)? rename,
}) async {
  final move = rename ?? (File from, String to) => from.rename(to);
  final retries = windows ?? Platform.isWindows;
  final elapsed = Stopwatch()..start();
  while (true) {
    try {
      await move(source, targetPath);
      return;
    } on FileSystemException catch (error) {
      final held = _windowsHeldFileErrors.contains(error.osError?.errorCode);
      if (!retries || !held || elapsed.elapsed + pause > budget) rethrow;
      await Future<void>.delayed(pause);
    }
  }
}
