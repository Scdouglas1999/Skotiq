// Every solve the host makes of a saved frame is kept on the frame's
// `captured_images` row, whoever asked for it: a linked phone's snapshot, a
// framing solve, a DepthLock anchor. Only a success is written.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../harness/in_memory_database.dart';

class _Backend extends Mock implements SkotiqBackend {
  @override
  Stream<SkotiqEvent> get eventStream => const Stream.empty();

  @override
  Stream<Map<String, dynamic>> get polarAlignmentEvents => const Stream.empty();

  @override
  void dispose() {}
}

class _BackendNotifier extends BackendNotifier {
  _BackendNotifier(super.ref, SkotiqBackend backend) {
    state = backend;
  }
}

PlateSolveResult _result({bool success = true}) => PlateSolveResult(
  success: success,
  ra: success ? 83.82 : 0,
  dec: success ? -5.39 : 0,
  rotation: 0,
  pixelScale: success ? 0.72 : 0,
  fieldWidth: 2,
  fieldHeight: 1.5,
  solveTimeSecs: 0,
  error: success ? null : 'no solution',
  cd11: 0,
  cd12: 0,
  cd21: 0,
  cd22: 0,
  sipAOrder: 0,
  sipBOrder: 0,
  sipACoeffs: Float64List(0),
  sipBCoeffs: Float64List(0),
  sipApOrder: 0,
  sipBpOrder: 0,
  sipApCoeffs: Float64List(0),
  sipBpCoeffs: Float64List(0),
);

void main() {
  late _Backend backend;
  late ProviderContainer container;
  late List<String> recorded;
  late PlateSolveResult answer;

  setUp(() {
    backend = _Backend();
    recorded = [];
    answer = _result();
    when(() => backend.detectPlateSolvers()).thenAnswer(
      (_) async => const PlateSolverDetection(
        astapPath: '/opt/astap/astap_cli',
        catalogPath: '/opt/astap',
      ),
    );
    when(() => backend.getPlateSolverConfig()).thenAnswer(
      (_) async => const PlateSolverPreference(choice: PlateSolverChoice.astap),
    );
    when(
      () => backend.plateSolve(
        imagePath: any(named: 'imagePath'),
        ra: any(named: 'ra'),
        dec: any(named: 'dec'),
        fovDegrees: any(named: 'fovDegrees'),
        timeoutSeconds: any(named: 'timeoutSeconds'),
      ),
    ).thenAnswer((_) async => answer);
    container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
        backgroundSolveRecorderProvider.overrideWithValue(
          (path, result) async => recorded.add(path),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  test('a solve asked of the host is kept with the frame it solved', () async {
    final result = await container
        .read(plateSolveServiceProvider)
        .solveWithFallback(imagePath: '/host/PhoneCaptures/snapshot_0001.fits');

    expect(result.success, isTrue);
    // Recorded before the solve returns, so a caller that reads the row next
    // sees it.
    expect(recorded, ['/host/PhoneCaptures/snapshot_0001.fits']);
  });

  test('a failed solve is not kept', () async {
    answer = _result(success: false);
    await container
        .read(plateSolveServiceProvider)
        .solveWithFallback(imagePath: '/host/lights/a.fits');
    expect(recorded, isEmpty);
  });

  test('the background solve leaves the record to the frame queue', () async {
    await container
        .read(plateSolveServiceProvider)
        .solveInBackground(
          imagePath: '/host/lights/b.fits',
          isCurrent: () => true,
        );
    expect(recorded, isEmpty);
  });
}
