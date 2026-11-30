import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/utils/atomic_file.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('atomic_file'));
  tearDown(() => dir.deleteSync(recursive: true));

  List<String> names() =>
      [for (final e in dir.listSync()) e.uri.pathSegments.last]..sort();

  test('writes a new file and leaves no temporary', () async {
    final target = File('${dir.path}/state.json');
    await writeStringAtomically(target, '{"a":1}');
    expect(target.readAsStringSync(), '{"a":1}');
    expect(names(), ['state.json']);
  });

  test('replaces an existing file', () async {
    final target = File('${dir.path}/image.bin')..writeAsBytesSync([1, 2]);
    await writeBytesAtomically(target, [3, 4, 5]);
    expect(target.readAsBytesSync(), [3, 4, 5]);
    expect(names(), ['image.bin']);
  });

  test('uses the temporary path it is given', () async {
    final target = File('${dir.path}/rig.json');
    String? seen;
    await replaceFileAtomically(target, (temporary) async {
      seen = temporary.path;
      await temporary.writeAsString('x');
    }, temporaryPath: '${target.path}.42.tmp');
    expect(seen, '${target.path}.42.tmp');
    expect(names(), ['rig.json']);
  });

  test('a failed write keeps the previous file and no temporary', () async {
    final target = File('${dir.path}/state.json')..writeAsStringSync('old');
    await expectLater(
      replaceFileAtomically<void>(target, (temporary) async {
        await temporary.writeAsString('half');
        throw const FileSystemException('disk full');
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(target.readAsStringSync(), 'old');
    expect(names(), ['state.json']);
  });
}
