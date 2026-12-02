// A client that is not linked to its imaging host matches no master, reads
// no defect map, shows no plate solvers and counts no Your Sky total from its
// own machine: a `--remote-host` desktop's own libraries are a different
// rig's, and a phone has none. It refuses, or waits for the host to tell.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

class _PinnedBackend extends BackendNotifier {
  _PinnedBackend(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

/// This machine's own solvers, which an unlinked client must not show as the
/// host's.
class _OwnSolvers implements PlateSolveService {
  @override
  Future<PlateSolverDetection> detect() async => const PlateSolverDetection();

  @override
  Future<PlateSolverPreference> getConfig() async =>
      const PlateSolverPreference();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _unlinked(LaunchRole role) {
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      launchRoleProvider.overrideWithValue(role),
      backendProvider.overrideWith(
        (ref) => _PinnedBackend(ref, DisconnectedBackend()),
      ),
      plateSolveServiceProvider.overrideWithValue(_OwnSolvers()),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  for (final role in [LaunchRole.linkedClient, LaunchRole.mobile]) {
    group('a ${role.name} client before its link', () {
      test('matches no dark in its own library', () async {
        final c = _unlinked(role);
        await expectLater(
          c
              .read(calibrationToolsProvider)
              .matchDark(exposureTime: 60, gain: 100),
          throwsA(isA<HostNotLinkedException>()),
        );
      });

      test('reads no First Light detections of its own', () async {
        final c = _unlinked(role);
        await expectLater(
          c.read(
            firstLightHistoryProvider((
              raDeg: 10,
              decDeg: 20,
              radiusDeg: 0.1,
            )).future,
          ),
          throwsA(isA<HostNotLinkedException>()),
        );
      });

      test('reads no defect map of its own', () async {
        final c = _unlinked(role);
        await expectLater(
          c
              .read(defectMapServiceProvider)
              .getStatus(
                cameraId: 'camera',
                width: 100,
                height: 100,
                sensorTemperatureCelsius: -10,
              ),
          throwsA(isA<HostNotLinkedException>()),
        );
      });

      test('shows no plate solvers of its own', () {
        fakeAsync((async) {
          final c = _unlinked(role);
          final sub = c.listen(plateSolverDetectionProvider, (_, _) {});
          addTearDown(sub.close);
          async.elapse(const Duration(seconds: 1));
          expect(sub.read().hasValue, isFalse, reason: '${sub.read()}');
          async.elapse(plateSolverHostWait);
          expect(sub.read().error, isA<PlateSolverSetupNotTold>());
        });
      });
    });
  }

  test('a --remote-host desktop before its link counts no Your Sky total of '
      'its own', () async {
    final c = _unlinked(LaunchRole.linkedClient);
    final sub = c.listen(skyAtlasTotalsProvider, (_, _) {});
    addTearDown(sub.close);
    expect(await c.read(skyAtlasTotalsProvider.future), isNull);
  });
}
