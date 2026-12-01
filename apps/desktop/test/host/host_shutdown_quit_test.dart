import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_desktop/host/host_shutdown.dart';
import 'package:skotiq_desktop/host/host_startup.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HostShutdown build({
    required void Function(int code) exitProcess,
    Future<void> Function()? releaseDarkroomJobs,
    Future<void> Function()? safeRig,
    List<HostStop> Function()? stops,
  }) => HostShutdown(
    safeRig: safeRig ?? () async => fail('a window close safed the rig'),
    exitProcess: exitProcess,
    stops: stops,
    releaseDarkroomJobs: releaseDarkroomJobs,
    hardDeadline: null,
  );

  test(
    'quit closes the database before exit and does not destroy the window',
    () async {
      final root = Directory.systemTemp.createTempSync('sk-quit-');
      addTearDown(() => root.deleteSync(recursive: true));
      final file = File('${root.path}/skotiq.sqlite');
      final db = SkotiqDatabase.onFile(file);
      await db.settingsDao.setSetting('quit-probe', 'kept');

      final order = <String>[];
      await build(
        releaseDarkroomJobs: () async => order.add('handoff'),
        exitProcess: (code) => order.add('exit:$code'),
      ).quit(
        flushPlacement: () async => order.add('flush'),
        closeDatabase: () async {
          order.add('close');
          await db.close();
        },
      );

      expect(order, ['flush', 'handoff', 'close', 'exit:0']);

      final again = SkotiqDatabase.onFile(file);
      addTearDown(again.close);
      expect(await again.settingsDao.getSetting('quit-probe'), 'kept');
    },
  );

  test('a database close that throws does not exit', () async {
    var exited = false;
    await expectLater(
      build(exitProcess: (_) => exited = true).quit(
        flushPlacement: () async {},
        closeDatabase: () async => throw StateError('database'),
      ),
      throwsA(isA<StateError>()),
    );
    expect(exited, isFalse);
  });

  test('a second close while the first is running is ignored', () async {
    var exits = 0;
    var closes = 0;
    final shutdown = build(exitProcess: (_) => exits++);
    final gate = Future<void>.delayed(const Duration(milliseconds: 20));
    final first = shutdown.quit(
      flushPlacement: () => gate,
      closeDatabase: () async => closes++,
    );
    await Future<void>.delayed(Duration.zero);
    await shutdown.quit(
      flushPlacement: () async => fail('second flush'),
      closeDatabase: () async => closes++,
    );
    await first;
    expect(exits, 1);
    expect(closes, 1);
  });

  test('a window close withdraws the host before the database closes, and '
      'leaves the stops that can command a device to the exit', () async {
    final order = <String>[];
    await build(
      exitProcess: (code) => order.add('exit:$code'),
      stops: () => [
        HostStop('mDNS advertisement', () async => order.add('mDNS')),
        HostStop(
          'API server',
          () async => order.add('API server'),
          endsRigWork: true,
        ),
        HostStop('auto-save service', () async => order.add('auto-save')),
      ],
    ).quit(
      flushPlacement: () async {},
      closeDatabase: () async => order.add('close'),
    );

    expect(order, ['mDNS', 'auto-save', 'close', 'exit:0']);
  });
}
