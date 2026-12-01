import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/src/utils/atomic_file.dart';
import 'package:skotiq_core/src/utils/windows_posix_rename.dart';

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
          replaceHeld: (_, _) async => throw refused(32),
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
            replaceHeld: (_, _) async => throw refused(5),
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
            replaceHeld: (_, _) async => fail('not a held target'),
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(calls, 1, reason: 'windows=$windows errno=$code');
      }
    });

    test(
      'on Windows a target held with delete sharing is replaced at once',
      () async {
        var renames = 0;
        var replaces = 0;
        await renameReplacing(
          File('${dir.path}/a.tmp'),
          '${dir.path}/a',
          windows: true,
          pause: const Duration(seconds: 10),
          rename: (_, _) async {
            renames++;
            throw refused(5);
          },
          replaceHeld: (_, _) async => replaces++,
        );
        expect((renames, replaces), (1, 1));
      },
    );

    test(
      'an unforeseen failure of the replace still waits and reports the rename',
      () async {
        var renames = 0;
        var replaces = 0;
        await expectLater(
          renameReplacing(
            File('${dir.path}/a.tmp'),
            '${dir.path}/a',
            windows: true,
            budget: const Duration(milliseconds: 40),
            pause: const Duration(milliseconds: 10),
            rename: (_, _) async {
              renames++;
              throw refused(32);
            },
            replaceHeld: (_, _) async {
              replaces++;
              throw refused(1117);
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
        expect(renames, greaterThan(1));
        expect(replaces, renames);
      },
    );

    test('an incomplete replace is reported without trying again', () async {
      var renames = 0;
      await expectLater(
        renameReplacing(
          File('${dir.path}/a.tmp'),
          '${dir.path}/a',
          windows: true,
          pause: Duration.zero,
          rename: (_, _) async {
            renames++;
            throw refused(5);
          },
          replaceHeld: (source, target) async =>
              throw ReplaceIncompleteException(
                source.path,
                target,
                const OSError('denied', 5),
              ),
        ),
        throwsA(
          isA<ReplaceIncompleteException>().having(
            (e) => e.temporaryPath,
            'temporaryPath',
            '${dir.path}/a.tmp',
          ),
        ),
      );
      expect(renames, 1);
    });
  });

  test('names Windows paths the way the native API reads them', () {
    expect(
      ntPath(r'C:\data\skotiq\settings.json'),
      r'\??\C:\data\skotiq\settings.json',
    );
    expect(
      ntPath(r'C:\data\.\x\..\settings.json'),
      r'\??\C:\data\settings.json',
    );
    expect(ntPath('C:/data/settings.json'), r'\??\C:\data\settings.json');
    expect(ntPath(r'\\nas\share\backup.zip'), r'\??\UNC\nas\share\backup.zip');
    expect(ntPath(r'\\?\C:\very\long\name'), r'\??\C:\very\long\name');
  });

  group('replaceHeldTarget', () {
    final source = File('/held/a.tmp');

    test('uses the POSIX rename and nothing else when it works', () async {
      final steps = <String>[];
      await replaceHeldTarget(
        source,
        '/held/a',
        posixRename: (from, to) => steps.add('posix $from $to'),
        delete: (path) async => steps.add('delete $path'),
        rename: (_, _) async => steps.add('rename'),
      );
      expect(steps, ['posix /held/a.tmp /held/a']);
    });

    test('a holder without delete sharing is reported untouched', () async {
      final steps = <String>[];
      await expectLater(
        replaceHeldTarget(
          source,
          '/held/a',
          posixRename: (_, _) => throw refused(32),
          delete: (path) async => steps.add('delete'),
          rename: (_, _) async => steps.add('rename'),
        ),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.osError?.errorCode,
            'errorCode',
            32,
          ),
        ),
      );
      expect(steps, isEmpty);
    });

    test(
      'a volume without POSIX rename deletes, then renames once the name is free',
      () async {
        for (final code in [1, 50, 87, 124]) {
          final steps = <String>[];
          var renames = 0;
          await replaceHeldTarget(
            source,
            '/held/a',
            posixRename: (_, _) => throw refused(code),
            delete: (path) async => steps.add('delete $path'),
            rename: (from, to) async {
              steps.add('rename ${from.path} $to');
              if (++renames < 3) throw refused(5);
            },
            pause: Duration.zero,
          );
          expect(steps, [
            'delete /held/a',
            'rename /held/a.tmp /held/a',
            'rename /held/a.tmp /held/a',
            'rename /held/a.tmp /held/a',
          ], reason: 'errno $code');
        }
      },
    );

    test(
      'a name that stays taken keeps the new contents in the temporary file',
      () async {
        await expectLater(
          replaceHeldTarget(
            source,
            '/held/a',
            posixRename: (_, _) => throw refused(87),
            delete: (_) async {},
            rename: (_, _) async => throw refused(5),
            budget: const Duration(milliseconds: 30),
            pause: const Duration(milliseconds: 10),
          ),
          throwsA(
            isA<ReplaceIncompleteException>().having(
              (e) => e.temporaryPath,
              'temporaryPath',
              '/held/a.tmp',
            ),
          ),
        );
      },
    );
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

  group('a target another process keeps open past the wait', () {
    Future<(Process, File)> hold(File target, String share) async {
      final ready = File('${dir.path}\\held.txt');
      final holder = await Process.start('powershell', [
        '-NoProfile',
        '-Command',
        "\$f=[IO.File]::Open('${target.path}','Open','Read','$share'); "
            "Set-Content -Path '${ready.path}' -Value ok; "
            'Start-Sleep -Seconds 5; \$f.Close()',
      ]);
      addTearDown(holder.kill);
      for (var i = 0; i < 300 && !ready.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(ready.existsSync(), isTrue, reason: 'the holder opened the file');
      return (holder, ready);
    }

    for (final share in ['Delete', 'Read, Delete', 'ReadWrite, Delete']) {
      test(
        'is replaced when the holder allows delete sharing ($share)',
        () async {
          final target = File('${dir.path}\\settings.json')
            ..writeAsStringSync('old');
          final (holder, _) = await hold(target, share);
          final took = Stopwatch()..start();

          await writeStringAtomically(target, 'new');

          expect(took.elapsed, lessThan(windowsHeldFileRenameBudget));
          expect(target.readAsStringSync(), 'new');
          expect(names(), ['held.txt', 'settings.json']);
          await holder.exitCode;
          expect(target.readAsStringSync(), 'new');
        },
        skip: Platform.isWindows ? false : 'Windows only',
      );
    }

    test('the POSIX rename replaces it under a delete-sharing holder and is '
        'refused by any other', () async {
      final target = File('${dir.path}\\rig.json')..writeAsStringSync('old');
      final temporary = File('${dir.path}\\rig.json.tmp')
        ..writeAsStringSync('new');
      var (holder, ready) = await hold(target, 'ReadWrite');
      expect(
        () => renameWithPosixSemantics(temporary.path, target.path),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.osError?.errorCode,
            'errorCode',
            anyOf(5, 32),
          ),
        ),
      );
      holder.kill();
      await holder.exitCode;
      ready.deleteSync();
      expect(target.readAsStringSync(), 'old');

      (holder, _) = await hold(target, 'ReadWrite, Delete');
      renameWithPosixSemantics(temporary.path, target.path);
      expect(target.readAsStringSync(), 'new');
      expect(temporary.existsSync(), isFalse);
      holder.kill();
      await holder.exitCode;
    }, skip: Platform.isWindows ? false : 'Windows only');

    for (final share in ['None', 'Read', 'ReadWrite']) {
      test(
        'is kept, and the write refused, when the holder does not ($share)',
        () async {
          final target = File('${dir.path}\\settings.json')
            ..writeAsStringSync('old');
          final (holder, _) = await hold(target, share);

          await expectLater(
            writeStringAtomically(target, 'new'),
            throwsA(
              isA<FileSystemException>()
                  .having(
                    (e) => e.osError?.errorCode,
                    'errorCode',
                    anyOf(5, 32),
                  )
                  .having(
                    (e) => e is ReplaceIncompleteException,
                    'incomplete',
                    isFalse,
                  ),
            ),
          );

          expect(names(), ['held.txt', 'settings.json']);
          await holder.exitCode;
          expect(target.readAsStringSync(), 'old');
        },
        skip: Platform.isWindows ? false : 'Windows only',
      );
    }
  });
}
