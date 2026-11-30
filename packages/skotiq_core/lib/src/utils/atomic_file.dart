import 'dart:io';

/// Replaces [target] whole or not at all.
///
/// [write] fills a temporary sibling of [target] (at [temporaryPath], by
/// default `<target>.tmp`), which is then renamed onto [target]. Rename
/// replaces an existing file in one step on every platform Dart supports, so
/// a crash at any instant leaves either the previous file or the new one.
/// The sibling keeps the rename on one filesystem. When [write] or the rename
/// fails, the temporary file is removed and the error rethrown.
Future<T> replaceFileAtomically<T>(
  File target,
  Future<T> Function(File temporary) write, {
  String? temporaryPath,
}) async {
  final temporary = File(temporaryPath ?? '${target.path}.tmp');
  try {
    final result = await write(temporary);
    await temporary.rename(target.path);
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
