// A live-view region is anchored on a copy of the frame, kept in
// depthlock_references/. A copy lives as long as a goal names it: removing or
// revising the goal releases it, and copies an abandoned editor left behind
// are swept once they are old enough that no editor can still be open on them.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/utils.dart';

void main() {
  late Directory root;
  late Directory folder;
  final now = DateTime.utc(2026, 11, 28, 18);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('depthlock_copies_');
    folder = Directory('${root.path}/$kDepthLockReferencesFolder')
      ..createSync();
  });
  tearDown(() => root.delete(recursive: true));

  File copy(String name, {Duration age = Duration.zero}) {
    final file = File('${folder.path}/$name')..writeAsStringSync('x');
    file.setLastModifiedSync(now.subtract(age));
    return file;
  }

  group('releasing the copies a goal no longer names', () {
    test('deletes a released copy no other goal names', () async {
      final released = copy('liveview_cam_1.fits');
      final shared = copy('liveview_cam_2.fits');

      await releaseDepthLockReferenceCopies(
        folder: folder,
        released: [released.path, shared.path],
        stillNamed: [shared.path],
      );

      expect(released.existsSync(), isFalse);
      expect(shared.existsSync(), isTrue);
    });

    test('never deletes a frame outside the copies folder', () async {
      final saved = File('${root.path}/liveview_cam_1.fits')
        ..writeAsStringSync('x');
      final snapshot = copy('snapshot_0001.fits');

      await releaseDepthLockReferenceCopies(
        folder: folder,
        released: [saved.path, snapshot.path],
        stillNamed: const [],
      );

      expect(saved.existsSync(), isTrue);
      expect(snapshot.existsSync(), isTrue);
    });
  });

  test('a sweep deletes only old copies no goal names', () async {
    final abandoned = copy('liveview_cam_1.fits', age: const Duration(days: 1));
    final named = copy('liveview_cam_2.fits', age: const Duration(days: 1));
    final open = copy('liveview_cam_3.fits', age: const Duration(minutes: 5));
    final other = copy('notes.fits', age: const Duration(days: 1));

    await sweepDepthLockReferenceCopies(
      folder: folder,
      named: [named.path],
      now: now,
    );

    expect(abandoned.existsSync(), isFalse);
    expect(named.existsSync(), isTrue);
    expect(open.existsSync(), isTrue, reason: 'an editor may still be open');
    expect(other.existsSync(), isTrue);
  });

  test('a sweep of a folder that is not there does nothing', () async {
    await folder.delete();
    await sweepDepthLockReferenceCopies(
      folder: folder,
      named: const [],
      now: now,
    );
    expect(folder.existsSync(), isFalse);
  });
}
