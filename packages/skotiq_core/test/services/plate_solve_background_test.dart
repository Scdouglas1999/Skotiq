// A background solve of the frame on screen must never turn an operator's
// solve away, and must not show as the operator's solve.
import 'dart:async';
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

PlateSolveResult _result(double ra) => PlateSolveResult(
  success: true,
  ra: ra,
  dec: 45,
  rotation: 0,
  pixelScale: 1,
  fieldWidth: 2,
  fieldHeight: 1.5,
  solveTimeSecs: 0,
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
  final solves = <String, Completer<PlateSolveResult>>{};

  Future<PlateSolveResult> Function(Invocation) answer() => (inv) {
    final path = inv.namedArguments[#imagePath] as String;
    return (solves[path] = Completer<PlateSolveResult>()).future;
  };

  void whenSolve() => when(
    () => backend.plateSolve(
      imagePath: any(named: 'imagePath'),
      ra: any(named: 'ra'),
      dec: any(named: 'dec'),
      searchRadiusDegrees: any(named: 'searchRadiusDegrees'),
      timeoutSeconds: any(named: 'timeoutSeconds'),
    ),
  ).thenAnswer(answer());

  setUp(() {
    solves.clear();
    backend = _Backend();
    when(() => backend.detectPlateSolvers()).thenAnswer(
      (_) async => const PlateSolverDetection(
        astapPath: '/opt/astap/astap_cli',
        catalogPath: '/opt/astap',
      ),
    );
    when(() => backend.getPlateSolverConfig()).thenAnswer(
      (_) async => const PlateSolverPreference(choice: PlateSolverChoice.astap),
    );
    whenSolve();
    container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
      ],
    );
    addTearDown(container.dispose);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test(
    'an operator solve waits for a background solve instead of failing',
    () async {
      final service = container.read(plateSolveServiceProvider);
      final background = service.solveInBackground(
        imagePath: '/frames/a.fits',
        isCurrent: () => true,
      );
      for (var i = 0; i < 5 && !solves.containsKey('/frames/a.fits'); i++) {
        await settle();
      }
      expect(solves.keys, ['/frames/a.fits']);
      // The background solve is not the operator's: nothing says "solving".
      expect(container.read(plateSolveStateProvider).isSolving, isFalse);

      final operator = service.solveWithFallback(imagePath: '/frames/b.fits');
      await settle();
      expect(solves.keys, ['/frames/a.fits'], reason: 'it waits its turn');

      solves['/frames/a.fits']!.complete(_result(10));
      expect((await background)!.ra, 10);
      for (var i = 0; i < 5 && !solves.containsKey('/frames/b.fits'); i++) {
        await settle();
      }
      solves['/frames/b.fits']!.complete(_result(20));
      final result = await operator;
      expect(result.success, isTrue);
      expect(result.ra, 20);
      expect(container.read(plateSolveStateProvider).lastResult?.ra, 20);
    },
  );

  test(
    'a science solve waits for an operator solve and an operator solve waits '
    'for it, neither turned away',
    () async {
      final service = container.read(plateSolveServiceProvider);
      final operator = service.solveWithFallback(imagePath: '/frames/op.fits');
      for (var i = 0; i < 5 && !solves.containsKey('/frames/op.fits'); i++) {
        await settle();
      }
      final science = service.solveForScience(imagePath: '/frames/sci.fits');
      await settle();
      expect(solves.keys, ['/frames/op.fits'], reason: 'it waits its turn');

      solves['/frames/op.fits']!.complete(_result(10));
      expect((await operator).success, isTrue);
      for (var i = 0; i < 5 && !solves.containsKey('/frames/sci.fits'); i++) {
        await settle();
      }
      expect(container.read(plateSolveStateProvider).isSolving, isFalse);

      final second = service.solveWithFallback(imagePath: '/frames/op2.fits');
      await settle();
      expect(solves.keys, isNot(contains('/frames/op2.fits')));
      solves['/frames/sci.fits']!.complete(_result(20));
      expect((await science)!.ra, 20);
      expect(
        container.read(plateSolveStateProvider).lastResult?.ra,
        10,
        reason: 'a science solve is not the operator\'s',
      );
      for (var i = 0; i < 5 && !solves.containsKey('/frames/op2.fits'); i++) {
        await settle();
      }
      solves['/frames/op2.fits']!.complete(_result(30));
      expect((await second).ra, 30);
    },
  );

  group('one solve per frame', () {
    final calls = <String, List<double?>>{};

    setUp(() {
      calls.clear();
      when(
        () => backend.plateSolve(
          imagePath: any(named: 'imagePath'),
          ra: any(named: 'ra'),
          dec: any(named: 'dec'),
          searchRadiusDegrees: any(named: 'searchRadiusDegrees'),
          timeoutSeconds: any(named: 'timeoutSeconds'),
        ),
      ).thenAnswer((inv) {
        final path = inv.namedArguments[#imagePath] as String;
        (calls[path] ??= []).add(inv.namedArguments[#ra] as double?);
        return (solves[path] = Completer<PlateSolveResult>()).future;
      });
    });

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 20 && !done(); i++) {
        await settle();
      }
    }

    test('a science solve of the frame the background is solving takes that '
        'solve', () async {
      final service = container.read(plateSolveServiceProvider);
      final background = service.solveInBackground(
        imagePath: '/frames/a.fits',
        isCurrent: () => true,
        hintRaHours: 1,
        hintDecDegrees: 45,
      );
      await until(() => solves.containsKey('/frames/a.fits'));
      final science = service.solveForScience(imagePath: '/frames/a.fits');
      await until(() => false);

      solves['/frames/a.fits']!.complete(_result(15));
      expect((await background)!.ra, 15);
      expect((await science)!.ra, 15);
      await until(() => false);
      expect(calls['/frames/a.fits'], [15.0], reason: 'one hinted solve');
    });

    test('a waiting blind science solve takes the hint of a background solve '
        'of the same frame, and the frame is solved once', () async {
      final service = container.read(plateSolveServiceProvider);
      final operator = service.solveWithFallback(imagePath: '/frames/op.fits');
      await until(() => solves.containsKey('/frames/op.fits'));
      final science = service.solveForScience(imagePath: '/frames/a.fits');
      await settle();
      final background = service.solveInBackground(
        imagePath: '/frames/a.fits',
        isCurrent: () => true,
        hintRaHours: 1,
        hintDecDegrees: 45,
      );

      solves['/frames/op.fits']!.complete(_result(10));
      await operator;
      await until(() => solves.containsKey('/frames/a.fits'));
      solves['/frames/a.fits']!.complete(_result(15));
      expect((await science)!.ra, 15);
      expect((await background)!.ra, 15);
      await until(() => false);
      expect(calls['/frames/a.fits'], [15.0], reason: 'one hinted solve');
    });

    test('two background solves of one path still solve twice: the path of a '
        'looping frame is reused', () async {
      final service = container.read(plateSolveServiceProvider);
      final first = service.solveInBackground(
        imagePath: '/frames/loop.fits',
        isCurrent: () => true,
      );
      await until(() => solves.containsKey('/frames/loop.fits'));
      final second = service.solveInBackground(
        imagePath: '/frames/loop.fits',
        isCurrent: () => true,
      );
      solves['/frames/loop.fits']!.complete(_result(10));
      await first;
      await until(() => calls['/frames/loop.fits']!.length == 2);
      solves['/frames/loop.fits']!.complete(_result(20));
      expect((await second)!.ra, 20);
      expect(calls['/frames/loop.fits'], hasLength(2));
    });
  });

  test('a background solve of a replaced frame never starts', () async {
    final service = container.read(plateSolveServiceProvider);
    var current = true;
    final operator = service.solveWithFallback(imagePath: '/frames/op.fits');
    for (var i = 0; i < 5 && !solves.containsKey('/frames/op.fits'); i++) {
      await settle();
    }
    final background = service.solveInBackground(
      imagePath: '/frames/old.fits',
      isCurrent: () => current,
    );
    current = false;
    solves['/frames/op.fits']!.complete(_result(1));
    await operator;
    expect(await background, isNull);
    expect(solves.keys, ['/frames/op.fits']);
  });

  test('no solver set up surfaces as SolverNotAvailableError', () async {
    when(
      () => backend.detectPlateSolvers(),
    ).thenAnswer((_) async => const PlateSolverDetection());
    final service = container.read(plateSolveServiceProvider);
    await expectLater(
      service.solveInBackground(
        imagePath: '/frames/a.fits',
        isCurrent: () => true,
      ),
      throwsA(isA<SolverNotAvailableError>()),
    );
  });
}
