// The solves the app makes on its own, as the 2026-12-16 field test found
// them: the background solve and the annotation solve of one frame ran as two
// solves, the annotation one was turned away as "Another plate solve is
// already running", frames with 0 to 3 stars were solved blind every few
// seconds, and a field that never solved was retried on every frame.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/settings.dart';
import 'package:skotiq_core/src/services/capture_preview_loader.dart'
    show imageStatsFromResult;
import 'package:skotiq_core/utils.dart';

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

class _Logs extends LoggingService {
  final lines = <(String, String)>[];

  void _add(String level, String message) => lines.add((level, message));

  @override
  void debug(String message, {String? source, Map<String, Object?>? fields}) =>
      _add('debug', message);
  @override
  void info(String message, {String? source, Map<String, Object?>? fields}) =>
      _add('info', message);
  @override
  void warning(
    String message, {
    String? source,
    Map<String, Object?>? fields,
  }) => _add('warning', message);
  @override
  void error(String message, {String? source, Map<String, Object?>? fields}) =>
      _add('error', message);

  Iterable<String> get warnings =>
      lines.where((l) => l.$1 == 'warning').map((l) => l.$2);
}

class _Mount extends StateNotifier<MountState> implements MountStateNotifier {
  _Mount(super.state);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings extends AppSettingsNotifier {
  _Settings(this.value);
  final AppSettingsState value;

  @override
  Future<AppSettingsState> build() async => value;
}

PlateSolveResult _solved(double ra) => _result(success: true, ra: ra);

PlateSolveResult _noSolution(String error) =>
    _result(success: false, ra: 0, error: error);

PlateSolveResult _result({
  required bool success,
  required double ra,
  String? error,
}) => PlateSolveResult(
  success: success,
  ra: ra,
  dec: success ? -5.45 : 0,
  rotation: success ? -7.4 : 0,
  pixelScale: success ? 0.79 : 0,
  fieldWidth: success ? 1.0 : 0,
  fieldHeight: success ? 0.75 : 0,
  solveTimeSecs: 0,
  error: error,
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

const _onlyOneStar =
    'No solution found for this frame. Tried a blind solve. (Only 1 stars '
    'found in image. Abort)';

void main() {
  late _Backend backend;
  late _Logs logs;
  late ProviderContainer container;

  /// Every solver run, in order: (path, hint RA in degrees).
  final runs = <(String, double?)>[];
  final pending = <String, Completer<PlateSolveResult>>{};

  /// How the solver answers a path; unset paths wait for [pending].
  final answers = <String, PlateSolveResult Function()>{};

  ProviderContainer build({AppSettingsState? settings}) {
    final c = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
        loggingServiceProvider.overrideWithValue(logs),
        if (settings != null)
          appSettingsProvider.overrideWith(() => _Settings(settings)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() {
    runs.clear();
    pending.clear();
    answers.clear();
    logs = _Logs();
    backend = _Backend();
    when(() => backend.detectPlateSolvers()).thenAnswer(
      (_) async => const PlateSolverDetection(
        astapPath: r'C:\Program Files\astap\astap_cli.exe',
        catalogPath: r'C:\Program Files\astap',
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
        searchRadiusDegrees: any(named: 'searchRadiusDegrees'),
        timeoutSeconds: any(named: 'timeoutSeconds'),
      ),
    ).thenAnswer((inv) {
      final path = inv.namedArguments[#imagePath] as String;
      runs.add((path, inv.namedArguments[#ra] as double?));
      final answer = answers[path];
      if (answer != null) return Future.value(answer());
      return (pending[path] = Completer<PlateSolveResult>()).future;
    });
    container = build();
  });

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 50 && !done(); i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  const ha1 = r'C:\Users\scdou\Documents\M42\M42_Ha_2026-12-17_0001.fits';
  const ha4 =
      r'C:\Users\scdou\Documents\M42\Reject\M42_Ha_2026-12-17_0004.fits';
  const liveView =
      r'C:\Users\scdou\AppData\Roaming\Skotiq\Skotiq\scratch_frames\liveview_native_zwo_0.fits';
  final t0 = DateTime.utc(2026, 12, 17, 3, 12, 14);

  group('finding 14: one solve per saved frame', () {
    test('the annotation solve of a frame takes the background solve of the '
        'same frame', () async {
      final service = container.read(plateSolveServiceProvider);
      final background = service.solveInBackground(
        imagePath: ha1,
        isCurrent: () => true,
        frame: t0,
        starCount: 120,
        hintRaHours: 5.6031,
        hintDecDegrees: -5.5435,
      );
      await until(() => pending.containsKey(ha1));
      final annotation = service.solveForAnnotation(
        imagePath: ha1,
        frame: t0,
        isCurrent: () => true,
        starCount: 120,
        hintRaHours: 5.6031,
        hintDecDegrees: -5.5435,
      );
      pending[ha1]!.complete(_solved(83.71));
      expect((await background)!.ra, 83.71);
      expect((await annotation)!.ra, 83.71);
      expect(runs, hasLength(1));
    });

    test('an annotation that asks after the background solve of its frame '
        'ended takes that result', () async {
      final service = container.read(plateSolveServiceProvider);
      answers[ha1] = () => _solved(83.71);
      final background = await service.solveInBackground(
        imagePath: ha1,
        isCurrent: () => true,
        frame: t0,
      );
      final annotation = await service.solveForAnnotation(
        imagePath: ha1,
        frame: t0,
        isCurrent: () => true,
      );
      expect(background!.ra, 83.71);
      expect(annotation!.ra, 83.71);
      expect(runs, hasLength(1));
    });

    test('a looping capture that rewrites one file is still solved once per '
        'frame', () async {
      final service = container.read(plateSolveServiceProvider);
      answers[liveView] = () => _solved(77.74);
      await service.solveInBackground(
        imagePath: liveView,
        isCurrent: () => true,
        frame: t0,
      );
      await service.solveForAnnotation(
        imagePath: liveView,
        frame: t0.add(const Duration(seconds: 9)),
        isCurrent: () => true,
      );
      expect(runs, hasLength(2), reason: 'a new frame at the same path');
    });

    test(
      'annotations of frames 1 to 4 queued behind one background solve: '
      'only the frame on screen is solved, and none is turned away',
      () async {
        // 22:12:15 to 22:12:38: frames 1, 2, 3 and 4 each asked for an
        // annotation while the background solve of frame 1 ran blind for 28 s.
        // When it ended, a stale frame won the slot and frame 4 was told
        // "Another plate solve is already running".
        final service = container.read(plateSolveServiceProvider);
        final paths = [
          ha1,
          r'C:\Users\scdou\Documents\M42\M42_Ha_2026-12-17_0002.fits',
          r'C:\Users\scdou\Documents\M42\M42_Ha_2026-12-17_0003.fits',
          ha4,
        ];
        final frames = [
          for (var i = 0; i < 4; i++) t0.add(Duration(seconds: 8 * i)),
        ];
        var onScreen = 0;
        final background = service.solveInBackground(
          imagePath: paths[0],
          isCurrent: () => onScreen == 0,
          frame: frames[0],
        );
        await until(() => pending.containsKey(ha1));
        final annotations = <Future<PlateSolveResult?>>[];
        for (var i = 0; i < 4; i++) {
          onScreen = i;
          final mine = i;
          annotations.add(
            service.solveForAnnotation(
              imagePath: paths[i],
              frame: frames[i],
              isCurrent: () => onScreen == mine,
            ),
          );
          await until(() => false);
        }
        pending[ha1]!.complete(
          _noSolution('No solution found for this frame.'),
        );
        await background;
        await until(() => pending.containsKey(ha4));
        pending[ha4]!.complete(_solved(83.71));
        final results = await Future.wait(annotations);

        expect(runs.map((r) => r.$1), [ha1, ha4]);
        expect(results[3]!.ra, 83.71);
        for (final r in results.whereType<PlateSolveResult>()) {
          expect(r.error ?? '', isNot(contains('already running')));
        }
      },
    );

    test('a DepthLock solve waiting with an operator solve is not turned '
        'away when a background solve ends', () async {
      final service = container.read(plateSolveServiceProvider);
      final background = service.solveInBackground(
        imagePath: ha1,
        isCurrent: () => true,
        frame: t0,
      );
      await until(() => pending.containsKey(ha1));
      final operator = service.solveWithFallback(imagePath: '/frames/op.fits');
      final anchor = service.solveWhenIdle(
        imagePath: '/frames/anchor.fits',
        isCurrent: () => true,
      );
      await until(() => false);
      pending[ha1]!.complete(_solved(83.71));
      await background;
      await until(() => pending.containsKey('/frames/op.fits'));
      pending['/frames/op.fits']!.complete(_solved(10));
      expect((await operator).success, isTrue);
      await until(() => pending.containsKey('/frames/anchor.fits'));
      pending['/frames/anchor.fits']!.complete(_solved(20));
      final anchored = await anchor;
      expect(anchored!.success, isTrue);
      expect(anchored.ra, 20);
    });

    test('a solve sends its position hint (in degrees) first, Blind solve on '
        'or off', () async {
      // Every app solve of the night ran blind although the mount and target
      // were known; a blind solve is only the backup.
      answers[ha1] = () => _solved(83.71);
      for (final blindSolve in [false, true]) {
        runs.clear();
        final c = build(settings: AppSettingsState(blindSolve: blindSolve));
        await c.read(appSettingsProvider.future);
        await c
            .read(plateSolveServiceProvider)
            .solveInBackground(
              imagePath: ha1,
              isCurrent: () => true,
              frame: t0,
              hintRaHours: 5.6031,
              hintDecDegrees: -5.5435,
            );
        expect(runs.single.$2, closeTo(84.0465, 1e-3), reason: '$blindSolve');
      }
    });
  });

  group('finding 14: a solve with no hint of its own searches around the best '
      'known position first', () {
    const m42 = (5.5881, -5.3911);

    ProviderContainer withRig({
      MountState mount = const MountState(),
      (double, double)? target,
      AppSettingsState settings = const AppSettingsState(blindSolve: true),
    }) {
      final c = ProviderContainer(
        overrides: [
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith((ref) => _BackendNotifier(ref, backend)),
          loggingServiceProvider.overrideWithValue(logs),
          appSettingsProvider.overrideWith(() => _Settings(settings)),
          mountStateProvider.overrideWith((ref) => _Mount(mount)),
        ],
      );
      addTearDown(c.dispose);
      if (target != null) {
        c
            .read(sessionStateProvider.notifier)
            .setTarget(name: 'M42', ra: target.$1, dec: target.$2);
      }
      return c;
    }

    Future<double?> hintSentFor(ProviderContainer c) async {
      await c.read(appSettingsProvider.future);
      answers[ha1] = () => _solved(83.71);
      runs.clear();
      await c.read(plateSolveServiceProvider).solveWithFallback(imagePath: ha1);
      return runs.single.$2;
    }

    test('the connected mount comes first', () async {
      final c = withRig(
        mount: const MountState(
          connectionState: DeviceConnectionState.connected,
          ra: 5.6031,
          dec: -5.5435,
        ),
        target: m42,
      );
      expect(await hintSentFor(c), closeTo(84.0465, 1e-3));
    });

    test(
      'a mount that is not connected is passed over for the target',
      () async {
        final c = withRig(
          mount: const MountState(ra: 1.0, dec: 10.0),
          target: m42,
        );
        expect(await hintSentFor(c), closeTo(m42.$1 * 15, 1e-6));
      },
    );

    test('with neither, the last solve is the hint', () async {
      final c = withRig();
      expect(await hintSentFor(c), isNull, reason: 'nothing known yet');
      // That blind solve placed the field at RA 83.71 degrees.
      expect(await hintSentFor(c), closeTo(83.71, 1e-6));
    });
  });

  group('finding 5: frames with too few stars are not solved', () {
    test('72 live-view frames with 0 to 3 stars run no solve and say so '
        'once', () async {
      final service = container.read(plateSolveServiceProvider);
      // Skotiq's own counts from 21:47 to 21:56, mostly 0.
      const counts = [0, 0, 1, 0, 0, 3, 1, 0];
      for (var i = 0; i < 72; i++) {
        await expectLater(
          service.solveInBackground(
            imagePath: liveView,
            isCurrent: () => true,
            frame: t0.add(Duration(seconds: 6 * i)),
            starCount: counts[i % counts.length],
          ),
          throwsA(
            isA<PlateSolveSkipped>().having(
              (e) => e.reason,
              'reason',
              contains('a solve needs at least 4'),
            ),
          ),
        );
      }
      expect(runs, isEmpty);
      expect(
        logs.warnings.where((w) => w.contains('Background plate solves')),
        hasLength(1),
      );

      // A frame that shows enough stars is solved, and that is said once.
      answers[liveView] = () => _solved(77.74);
      final solved = await service.solveInBackground(
        imagePath: liveView,
        isCurrent: () => true,
        frame: t0.add(const Duration(minutes: 10)),
        starCount: 22,
      );
      expect(solved!.success, isTrue);
      expect(
        logs.lines.where(
          (l) => l.$2.contains('Background plate solves resumed'),
        ),
        hasLength(1),
      );
    });

    test('the annotation of a frame with 1 star is skipped with it', () async {
      final service = container.read(plateSolveServiceProvider);
      await expectLater(
        service.solveForAnnotation(
          imagePath: liveView,
          frame: t0,
          isCurrent: () => true,
          starCount: 1,
        ),
        throwsA(isA<PlateSolveSkipped>()),
      );
      await expectLater(
        service.solveInBackground(
          imagePath: liveView,
          isCurrent: () => true,
          frame: t0,
          starCount: 1,
        ),
        throwsA(isA<PlateSolveSkipped>()),
      );
      expect(runs, isEmpty);
    });

    test('a frame whose stars were not counted is solved', () async {
      answers[ha1] = () => _solved(83.71);
      final result = await container
          .read(plateSolveServiceProvider)
          .solveInBackground(imagePath: ha1, isCurrent: () => true, frame: t0);
      expect(result!.success, isTrue);
    });

    test('a science solve is never skipped', () async {
      answers[ha1] = () => _solved(83.71);
      final result = await container
          .read(plateSolveServiceProvider)
          .solveForScience(imagePath: ha1);
      expect(result!.success, isTrue);
    });

    test('a camera frame keeps a counted 0; a file read leaves it unknown', () {
      const none = ImageStatsResult(
        min: 0,
        max: 1200,
        mean: 400,
        median: 390,
        stdDev: 20,
        starCount: 0,
      );
      expect(imageStatsFromResult(none, starsCounted: true).starCount, 0);
      expect(imageStatsFromResult(none).starCount, isNull);
    });
  });

  group('finding 15: repeated failures back off and are reported once', () {
    test('after 3 failed frames only every few frames is solved, until one '
        'solves', () async {
      final service = container.read(plateSolveServiceProvider);
      var fail = true;
      answers[ha1] = () => fail
          ? _noSolution(
              'No solution found for this frame. Tried a blind solve.',
            )
          : _solved(83.71);
      final solvedFrames = <int>[];
      for (var i = 0; i < 32; i++) {
        if (i == 25) fail = false;
        final before = runs.length;
        try {
          await service.solveInBackground(
            imagePath: ha1,
            isCurrent: () => true,
            frame: t0.add(Duration(seconds: 8 * i)),
            starCount: 25,
          );
        } on PlateSolveSkipped {
          // Skipped while backing off.
        }
        if (runs.length > before) solvedFrames.add(i);
      }
      // Frames 0-2 fail; then tries after 1, 2, 4 and 8 skipped frames. The
      // field solves again from frame 25, which the try on frame 30 finds;
      // from then on every frame is tried.
      expect(solvedFrames, [0, 1, 2, 4, 7, 12, 21, 30, 31]);
      expect(
        logs.warnings.where((w) => w.contains('failed on 3 frames in a row')),
        hasLength(1),
      );
      expect(
        logs.warnings.where((w) => w.contains('Background Plate solve failed')),
        hasLength(3),
        reason: 'later failures are said at debug level',
      );
    });

    test('a frame that is both background-solved and annotated counts once '
        'toward the back-off', () async {
      final service = container.read(plateSolveServiceProvider);
      var fail = true;
      answers[ha1] = () => fail
          ? _noSolution(
              'No solution found for this frame. Tried a blind solve.',
            )
          : _solved(83.71);
      final solvedFrames = <int>[];
      for (var i = 0; i < 32; i++) {
        if (i == 25) fail = false;
        final before = runs.length;
        final frame = t0.add(Duration(seconds: 8 * i));
        for (final solve in [
          () => service.solveInBackground(
            imagePath: ha1,
            isCurrent: () => true,
            frame: frame,
            starCount: 25,
          ),
          () => service.solveForAnnotation(
            imagePath: ha1,
            frame: frame,
            isCurrent: () => true,
            starCount: 25,
          ),
        ]) {
          try {
            await solve();
          } on PlateSolveSkipped {
            // Skipped while backing off.
          }
        }
        if (runs.length > before) solvedFrames.add(i);
      }
      expect(solvedFrames, [0, 1, 2, 4, 7, 12, 21, 30, 31]);
      expect(runs, hasLength(9), reason: 'one run per solved frame');
    });

    test('a success resets the count', () async {
      final service = container.read(plateSolveServiceProvider);
      final outcomes = [false, false, true, false, false, true];
      var i = 0;
      answers[ha1] = () =>
          outcomes[i] ? _solved(83.71) : _noSolution(_onlyOneStar);
      for (; i < outcomes.length; i++) {
        await service.solveInBackground(
          imagePath: ha1,
          isCurrent: () => true,
          frame: t0.add(Duration(seconds: 8 * i)),
        );
      }
      expect(runs, hasLength(6));
    });
  });
}
