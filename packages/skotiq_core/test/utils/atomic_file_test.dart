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

  FileSystemException refused(int code) =>
      FileSystemException('Cannot rename file', 'x', OSError('refused', code));

  group('renameReplacing', () {
    test(
      'on Windows a target held open is renamed onto once it is let go',
      () async {
        var calls = 0;
        await renameReplacing(
          File('${dir.path}/a.tmp'),
          '${dir.path}/a',
          windows: true,
          pause: Duration.zero,
          rename: (_, _) async {
            calls++;
            if (calls == 1) throw refused(5);
            if (calls == 2) throw refused(32);
          },
        );
        expect(calls, 3);
      },
    );

    test(
      'on Windows a target held past the budget reports the refusal',
      () async {
        var calls = 0;
        await expectLater(
          renameReplacing(
            File('${dir.path}/a.tmp'),
            '${dir.path}/a',
            windows: true,
            budget: const Duration(milliseconds: 40),
            pause: const Duration(milliseconds: 10),
            rename: (_, _) async {
              calls++;
              throw refused(32);
            },
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.osError?.errorCode,
              'errorCode',
              32,
            ),
          ),
        );
        expect(calls, greaterThan(1));
      },
    );

    test('other failures, and other platforms, are not tried again', () async {
      for (final (windows, code) in [(true, 2), (false, 5), (false, 32)]) {
        var calls = 0;
        await expectLater(
          renameReplacing(
            File('${dir.path}/a.tmp'),
            '${dir.path}/a',
            windows: windows,
            pause: Duration.zero,
            rename: (_, _) async {
              calls++;
              throw refused(code);
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(calls, 1, reason: 'windows=$windows errno=$code');
      }
    });
  });

  test(
    'replaces a file another process holds open for a moment',
    () async {
      final target = File('${dir.path}\\settings.json')
        ..writeAsStringSync('old');
      final ready = File('${dir.path}\\held.txt');
      final holder = await Process.start('powershell', [
        '-NoProfile',
        '-Command',
        "\$f=[IO.File]::Open('${target.path}','Open','Read','ReadWrite'); "
            "Set-Content -Path '${ready.path}' -Value ok; "
            'Start-Sleep -Milliseconds 500; \$f.Close()',
      ]);
      addTearDown(holder.kill);
      for (var i = 0; i < 300 && !ready.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(ready.existsSync(), isTrue, reason: 'the holder opened the file');

      await writeStringAtomically(target, 'new');

      expect(target.readAsStringSync(), 'new');
      expect(names(), ['held.txt', 'settings.json']);
      await holder.exitCode;
    },
    skip: Platform.isWindows ? false : 'Windows only',
  );
}
