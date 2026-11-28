import 'dart:io';

import 'package:path/path.dart' as p;

/// The folder under the data root that holds the copies of live-view frames
/// DepthLock goals are anchored on.
const String kDepthLockReferencesFolder = 'depthlock_references';

/// How old an unnamed copy has to be before a sweep removes it: a copy no goal
/// names yet may belong to a goal editor still open on some client.
const Duration kDepthLockUnnamedCopyAge = Duration(hours: 12);

/// Whether [path] is one of the live-view copies in [folder]. Nothing else in
/// it, and nothing outside it, is ever deleted here.
bool isDepthLockReferenceCopy(String path, Directory folder) =>
    p.equals(p.dirname(path), folder.path) &&
    p.basename(path).startsWith('liveview_');

/// Deletes the copies in [released] that no goal in [stillNamed] names, after
/// a goal was removed or revised onto another frame.
Future<void> releaseDepthLockReferenceCopies({
  required Directory folder,
  required Iterable<String> released,
  required Iterable<String> stillNamed,
}) async {
  for (final path in released) {
    if (!isDepthLockReferenceCopy(path, folder)) continue;
    if (stillNamed.any((named) => p.equals(named, path))) continue;
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}

/// Deletes the copies in [folder] that no goal in [named] names and that are
/// older than [olderThan]: what an abandoned goal editor left behind.
Future<void> sweepDepthLockReferenceCopies({
  required Directory folder,
  required Iterable<String> named,
  required DateTime now,
  Duration olderThan = kDepthLockUnnamedCopyAge,
}) async {
  if (!await folder.exists()) return;
  await for (final entity in folder.list(followLinks: false)) {
    if (entity is! File || !isDepthLockReferenceCopy(entity.path, folder)) {
      continue;
    }
    if (named.any((path) => p.equals(path, entity.path))) continue;
    final DateTime modified = await entity.lastModified();
    if (now.difference(modified) > olderThan) await entity.delete();
  }
}
