// A desktop GUI that dies with devices connected must not leave nothing
// behind — no shutdown record, no safed device, a log whose last line is an
// unrelated warning. An unattended imager must never end that quietly.
//
// These tests pin the death path itself, independently of whatever triggers
// it:
//   * the record is on disk BEFORE any device command is sent, because a safing
//     call that hangs must still leave evidence;
//   * safing runs, is time-bounded, and a failure to park never stops the
//     process from ending;
//   * a repeated stop signal is an escape hatch, not a no-op;
//   * a session that just vanishes leaves a `running` record naming the last
//     error it saw, so the NEXT launch can say so.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_desktop/host/host_session_record.dart';
import 'package:skotiq_desktop/host/host_shutdown.dart';
import 'package:skotiq_desktop/host/host_startup.dart';

void main() {
  late Directory dataRoot;
  late File recordFile;

  setUp(() {
    dataRoot = Directory.systemTemp.createTempSync('sk-last-gasp');
    recordFile = hostSessionRecordFile(dataRoot.path, HostKind.gui);
  });

  tearDown(() {
    if (dataRoot.existsSync()) dataRoot.deleteSync(recursive: true);
  });

  _Gui build({
    required Future<void> Function() safeRig,
    required List<int> exits,
    Duration safingTimeout = const Duration(seconds: 45),
    Duration releaseTimeout = const Duration(seconds: 10),
    Future<void> Function()? releaseDarkroomJobs,
    void Function(String message, {Object? error})? onCritical,
  }) {
    final session = HostSessionLog(
      recordFile: recordFile,
      onCritical: onCritical,
      version: '6.1.0',
      pid: 4242,
    );
    return _Gui(
      session,
      HostShutdown(
        session: session,
        safeRig: safeRig,
        exitProcess: exits.add,
        releaseDarkroomJobs: releaseDarkroomJobs,
        safingTimeout: safingTimeout,
        releaseTimeout: releaseTimeout,
        onCritical: onCritical,
        hardDeadline: null,
      ),
    );
  }

  test('the record is written before the rig is touched', () async {
    final safingStarted = Completer<void>();
    final releaseSafing = Completer<void>();
    final exits = <int>[];
    final lastGasp = build(
      safeRig: () {
        safingStarted.complete();
        return releaseSafing.future;
      },
      exits: exits,
    );

    final pending = lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);
    await safingStarted.future;

    // Safing is still in flight and the process has not exited — but the
    // evidence already survives a kill -9 from here on.
    expect(exits, isEmpty);
    final midFlight = HostSessionRecord.tryParse(
      recordFile.readAsStringSync(),
    )!;
    expect(midFlight.outcome, HostSessionOutcome.fatal);
    expect(midFlight.reason, 'Received SIGTERM');
    expect(
      midFlight.rigSafed,
      isFalse,
      reason:
          'Claiming the rig was safed before safing returned would be '
          'the app stating something untrue about the mount.',
    );

    releaseSafing.complete();
    await pending;

    final settled = HostSessionRecord.tryParse(recordFile.readAsStringSync())!;
    expect(settled.rigSafed, isTrue);
    expect(exits, [70]);
  });

  test('a safing failure is recorded and never blocks the exit', () async {
    final exits = <int>[];
    final lastGasp = build(
      safeRig: () async => throw StateError('mount refused to park'),
      exits: exits,
    );

    await lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);

    final record = HostSessionRecord.tryParse(recordFile.readAsStringSync())!;
    expect(record.rigSafed, isFalse);
    expect(record.safingError, contains('mount refused to park'));
    expect(
      exits,
      [70],
      reason:
          'A rig that will not park must not wedge the '
          'process; the operator gets the record instead.',
    );
  });

  test(
    'a safing call that hangs is bounded and the process still exits',
    () async {
      final exits = <int>[];
      final lastGasp = build(
        safeRig: () => Completer<void>().future, // never completes
        exits: exits,
        safingTimeout: const Duration(milliseconds: 50),
      );

      await lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);

      expect(exits, [70]);
      final record = HostSessionRecord.tryParse(recordFile.readAsStringSync())!;
      expect(record.rigSafed, isFalse);
      expect(record.safingError, contains('TimeoutException'));
    },
  );

  test('a repeated stop signal forces an immediate exit', () async {
    final releaseSafing = Completer<void>();
    final exits = <int>[];
    var safingCalls = 0;
    final lastGasp = build(
      safeRig: () {
        safingCalls += 1;
        return releaseSafing.future;
      },
      exits: exits,
    );

    final first = lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);
    await Future<void>.delayed(Duration.zero);
    await lastGasp.shutdown.stop('Received SIGINT', exitCode: 70);

    expect(
      exits,
      [1],
      reason:
          'A second stop signal is the operator escaping '
          'a wedged teardown; swallowing it leaves SIGKILL as the only way out.',
    );
    expect(safingCalls, 1, reason: 'The safing sequence runs exactly once.');

    releaseSafing.complete();
    await first;
    // The first path completing must not exit a second time.
    expect(exits, [1]);
  });

  test(
    'a session that vanishes leaves a running record naming its last error',
    () {
      final lastGasp = build(safeRig: () async {}, exits: <int>[]);
      lastGasp.session.markRunning();

      expect(
        lastGasp.session.readPreviousSession()!.outcome,
        HostSessionOutcome.running,
      );

      lastGasp.session.noteError(
        'FlutterError: Timed out waiting for OpenGL frame',
      );

      // Nothing else happens — the process is gone. That silent death is
      // diagnosable at the next launch.
      final record = HostSessionRecord.tryParse(recordFile.readAsStringSync())!;
      expect(record.endedWithoutShutdownPath, isTrue);
      expect(record.lastError, contains('OpenGL frame'));
      expect(record.version, '6.1.0');
      expect(record.pid, 4242);
    },
  );

  test('a clean window close is not reported as a silent death', () {
    final lastGasp = build(safeRig: () async {}, exits: <int>[]);
    lastGasp.session.markRunning();
    lastGasp.shutdown.recordCleanExit('Window closed');

    final record = lastGasp.session.readPreviousSession()!;
    expect(record.outcome, HostSessionOutcome.clean);
    expect(
      record.endedWithoutShutdownPath,
      isFalse,
      reason:
          'Crying "the app died" after every normal quit would make the '
          'notice worthless.',
    );
  });

  test('a torn record from a half-written session reads as nothing', () {
    recordFile.parent.createSync(recursive: true);
    recordFile.writeAsStringSync('{"outcome":"run');
    final lastGasp = build(safeRig: () async {}, exits: <int>[]);

    expect(lastGasp.session.readPreviousSession(), isNull);
  });

  test('a torn record is REPORTED, not just read as nothing', () {
    recordFile.parent.createSync(recursive: true);
    recordFile.writeAsStringSync('{"outcome":"run');
    final critical = <String>[];
    final lastGasp = build(
      safeRig: () async {},
      exits: <int>[],
      onCritical: (message, {error}) => critical.add(message),
    );

    expect(lastGasp.session.readPreviousSession(), isNull);
    expect(
      critical,
      hasLength(1),
      reason:
          'A record cut off mid-write is proof the previous process died '
          'without a shutdown path; answering "no record" and saying nothing '
          'hides the exact death this file exists to expose.',
    );
    expect(critical.single, contains(recordFile.path));
  });

  test('a record that cannot be decoded is reported with its error', () {
    recordFile.parent.createSync(recursive: true);
    // A partially-written block on a failing disk: the bytes are there but they
    // are not text, so readAsStringSync throws instead of returning JSON.
    recordFile.writeAsBytesSync(<int>[0xff, 0xfe, 0xfd, 0x00]);
    final critical = <String>[];
    final errors = <Object?>[];
    final lastGasp = build(
      safeRig: () async {},
      exits: <int>[],
      onCritical: (message, {error}) {
        critical.add(message);
        errors.add(error);
      },
    );

    expect(lastGasp.session.readPreviousSession(), isNull);
    expect(critical, hasLength(1));
    expect(errors.single, isNotNull);
  });

  test('a first launch with no record at all says nothing', () {
    final critical = <String>[];
    final lastGasp = build(
      safeRig: () async {},
      exits: <int>[],
      onCritical: (message, {error}) => critical.add(message),
    );

    expect(lastGasp.session.readPreviousSession(), isNull);
    expect(
      critical,
      isEmpty,
      reason:
          'Crying "unreadable record" on every fresh install would make the '
          'notice worthless.',
    );
  });

  // The GUI drains the same dawn queue the daemon does, so it owes the same
  // hand-back: a pass left `running` by an orderly quit is read at the next
  // open as a dead process and charged one of the job's three starts. Three
  // ordinary quits during a dawn pass then fail the night outright.
  group('the Darkroom queue', () {
    test('a running pass is handed back before the rig is safed', () async {
      final order = <String>[];
      final exits = <int>[];
      final lastGasp = build(
        safeRig: () async => order.add('safe'),
        releaseDarkroomJobs: () async => order.add('release'),
        exits: exits,
      );

      await lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);

      expect(order, ['release', 'safe']);
      expect(exits, [70]);
    });

    test('a hand-back that hangs never blocks the exit', () async {
      final exits = <int>[];
      final criticals = <String>[];
      final lastGasp = build(
        safeRig: () async {},
        releaseDarkroomJobs: () => Completer<void>().future,
        releaseTimeout: const Duration(milliseconds: 20),
        onCritical: (message, {error}) => criticals.add(message),
        exits: exits,
      );

      await lastGasp.shutdown.stop('Received SIGTERM', exitCode: 70);

      expect(exits, [70]);
      expect(
        criticals.any((m) => m.contains('could not be handed back')),
        isTrue,
        reason: 'the operator is told the next launch will spend a start',
      );
    });

    test('an operator quit hands the pass back too', () async {
      final released = <int>[];
      final exits = <int>[];
      final lastGasp = build(
        safeRig: () async {},
        releaseDarkroomJobs: () async => released.add(1),
        exits: exits,
      );

      lastGasp.shutdown.recordCleanExit('Window closed');
      await lastGasp.shutdown.handOffDarkroomWork();

      expect(released, hasLength(1), reason: 'once, not once per caller');
    });
  });

  // A companion linked to the imaging host drives no equipment, so its next
  // launch must not tell the operator to check the rig.
  test(
    'the daemon keeps a record apart from a GUI on the same data folder',
    () {
      final daemon = HostSessionLog(
        recordFile: hostSessionRecordFile(dataRoot.path, HostKind.daemon),
      )..markRunning();
      HostSessionLog(recordFile: recordFile, ownsRig: false)
        ..markRunning()
        ..update((r) => r.copyWith(outcome: HostSessionOutcome.clean));

      expect(daemon.readPreviousSession()!.outcome, HostSessionOutcome.running);
      expect(daemon.readPreviousSession()!.ownsRig, isTrue);
    },
  );

  group('a session that vanished', () {
    HostSessionRecord? vanished({required bool ownsRig}) {
      HostSessionLog(recordFile: recordFile, ownsRig: ownsRig).markRunning();
      return HostSessionLog(recordFile: recordFile).readPreviousSession();
    }

    test('is the rig to check when it drove the equipment', () {
      final report = previousSessionShutdownReport(
        vanished(ownsRig: true),
        thisLaunchOwnsRig: true,
      );
      expect(report?.checkTheRig, isTrue);
      expect(report?.message, contains('Check the rig.'));
    });

    test('says nothing about a rig when it was a linked companion', () {
      final previous = vanished(ownsRig: false);
      expect(previous?.ownsRig, isFalse);
      // Whatever this launch is, the record says the companion drove nothing.
      for (final owns in [true, false]) {
        final report = previousSessionShutdownReport(
          previous,
          thisLaunchOwnsRig: owns,
        );
        expect(report?.checkTheRig, isFalse);
        expect(report?.message, isNot(contains('safed')));
        expect(report?.message, isNot(contains('Check the rig')));
      }
    });

    test('an older record without the role is read by this launch', () {
      recordFile.writeAsStringSync(
        '{"outcome":"running","reason":"Session started",'
        '"at":"2026-11-03T19:30:00.000"}',
      );
      final previous = HostSessionLog(
        recordFile: recordFile,
      ).readPreviousSession();
      expect(
        previousSessionShutdownReport(
          previous,
          thisLaunchOwnsRig: false,
        )?.checkTheRig,
        isFalse,
      );
      expect(
        previousSessionShutdownReport(
          previous,
          thisLaunchOwnsRig: true,
        )?.checkTheRig,
        isTrue,
      );
    });

    test('a session that ended on a shutdown path is not reported', () {
      final session = HostSessionLog(recordFile: recordFile, ownsRig: false)
        ..markRunning();
      HostShutdown(
        session: session,
        safeRig: () async {},
        exitProcess: (_) {},
      ).recordCleanExit('Window closed');
      expect(
        previousSessionShutdownReport(
          session.readPreviousSession(),
          thisLaunchOwnsRig: true,
        ),
        isNull,
      );
    });
  });
}

class _Gui {
  _Gui(this.session, this.shutdown);

  final HostSessionLog session;
  final HostShutdown shutdown;
}
