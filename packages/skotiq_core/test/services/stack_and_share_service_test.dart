import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/src/backend/skotiq_backend.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/database/daos/images_dao.dart';
import 'package:skotiq_core/src/database/daos/integrated_masters_dao.dart';
import 'package:skotiq_core/src/database/daos/sessions_dao.dart';
import 'package:skotiq_core/src/models/calibration/dark_library_match_tolerances.dart';
import 'package:skotiq_core/src/models/imaging/live_stacking_models.dart';
import 'package:skotiq_core/src/models/imaging/stack_and_share_models.dart';
import 'package:skotiq_core/src/providers/backend_provider.dart';
import 'package:skotiq_core/src/providers/dark_library_provider.dart';
import 'package:skotiq_core/src/providers/darkroom_build_service_provider.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/output_locations_provider.dart';
import 'package:skotiq_core/src/providers/stack_and_share_service_provider.dart';
import 'package:skotiq_core/src/providers/stack_light_selector_provider.dart';
import 'package:skotiq_core/src/services/calibration_library_service.dart';
import 'package:skotiq_core/src/services/dark_library_service.dart';
import 'package:skotiq_core/src/services/darkroom_build_service.dart';
import 'package:skotiq_core/src/services/frame_header.dart';
import 'package:skotiq_core/src/services/output_locations.dart';
import 'package:skotiq_core/src/services/stack_and_share_service.dart';
import 'package:skotiq_core/src/services/stack_light_selector.dart';
import 'package:skotiq_core/src/services/stacking_engine_seam.dart';
import 'package:skotiq_core/src/database/daos/flat_library_dao.dart';
import 'package:skotiq_core/src/database/daos/calibration_tags_dao.dart';

import '../harness/args_fixture.dart';

/// The native master build as Stack & Share sees it: it records each request,
/// writes nothing, and answers with the subs it is told to fold or skip.
class _FakeBuild {
  _FakeBuild({this.skip = const {}, this.reason = 'too few stars'});

  /// Light paths the build leaves out, with [reason].
  final Set<String> skip;
  final String reason;

  final requests = <Map<String, dynamic>>[];

  /// When set, the build waits for it, so a test can act mid-build.
  Completer<void>? gate;

  /// Completed when a build has started.
  final started = Completer<void>();

  /// What the build throws instead of answering.
  Object? error;

  Future<Map<String, dynamic>> call(
    DarkroomNativeOp op,
    Map<String, dynamic> request,
  ) async {
    expect(op, DarkroomNativeOp.build);
    requests.add(request);
    expectNativeReadsEveryKeyAtEnd(request, ['master_accumulate_build']);
    if (!started.isCompleted) started.complete();
    await gate?.future;
    if (error case final Object e) throw e;
    final lights = [
      for (final g in request['groups'] as List)
        for (final l in (g as Map)['lights'] as List) (l as Map)['path'],
    ];
    final folded = [
      for (final (i, path) in lights.indexed)
        if (!skip.contains(path))
          {
            'path': path,
            'group': 'g',
            'weight': 1.0,
            'starsMatched': 40 + i,
            'rmsPx': .2 + i * .1,
            'rotationDeg': 0.0,
          },
    ];
    return {
      'masterPath': request['masterFitsPath'],
      'frameCount': folded.length,
      'totalIntegrationSec': folded.length * 60.0,
      'width': 2,
      'height': 2,
      'rejected': 17,
      'rejection': 'winsorized sigma (3.0/3.0)',
      'folded': folded,
      'skipped': [
        for (final path in lights)
          if (skip.contains(path))
            {'path': path, 'stage': 'register', 'reason': reason},
      ],
    };
  }
}

/// Reads the built master back as a 2x2 frame of [channels] planes.
class _FakeEngine implements StackingEngineSeam {
  _FakeEngine({this.channels = 1, this.active = false});

  final int channels;

  /// A live stack holds the live stacker.
  final bool active;

  final reads = <String>[];
  int? stretchChannels;

  @override
  bool isActive() => active;

  @override
  Future<LinearFrameData> readLinearFrame(String filePath) async {
    reads.add(filePath);
    expect(File(filePath).parent.existsSync(), isTrue);
    return LinearFrameData(
      width: 2,
      height: 2,
      linearData: [for (var i = 0; i < 4 * channels; i++) 100.0 * (i + 1)],
    );
  }

  @override
  Uint8List autoStretch({
    required int width,
    required int height,
    required List<int> data,
    int channels = 1,
  }) {
    stretchChannels = channels;
    return Uint8List(width * height * 4);
  }

  @override
  Future<LiveStackingStats> startFromFile({
    required String referenceImagePath,
    required LiveStackingConfig config,
  }) => throw StateError('Stack & Share never starts the live stacker');

  @override
  Future<LiveStackingStats> startFromData({
    required int width,
    required int height,
    required List<int> data,
    required double pedestal,
    required LiveStackingConfig config,
  }) => throw StateError('Stack & Share never starts the live stacker');

  @override
  Future<void> stop() async =>
      throw StateError('Stack & Share never stops the live stacker');
}

class _FakeSelector implements StackLightSelector {
  _FakeSelector(this.summary);

  final StackSelectionSummary summary;

  @override
  Future<StackSelectionSummary> selectForSession({
    required int sessionId,
    required StackAndShareConfig config,
  }) async => summary;

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError(
    '${invocation.memberName} not used in this test',
  );
}

class _ControlledSelector implements StackLightSelector {
  final result = Completer<StackSelectionSummary>();

  @override
  Future<StackSelectionSummary> selectForSession({
    required int sessionId,
    required StackAndShareConfig config,
  }) => result.future;

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError(
    '${invocation.memberName} not used in this test',
  );
}

/// A dark library holding one master dark per exposure in [darks].
class _FakeDarkLibrary implements DarkLibraryService {
  _FakeDarkLibrary(this.darks);

  final Map<double, String> darks;

  @override
  Future<DarkLibraryEntry?> findMatchingDark({
    required double exposureTime,
    required int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    double? temperature,
    DarkLibraryMatchTolerances tolerances = DarkLibraryMatchTolerances.defaults,
    String frameType = 'dark',
  }) async => switch (darks[exposureTime]) {
    final String path => DarkLibraryEntry(
      id: 1,
      filePath: path,
      exposureTime: exposureTime,
      binX: 1,
      binY: 1,
      frameType: 'dark',
      createdAt: DateTime.utc(2026, 7, 1),
    ),
    _ => null,
  };

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError(
    '${invocation.memberName} not used in this test',
  );
}

/// A Darkroom build service in the middle of its own build.
class _RunningDarkroom extends DarkroomBuildService {
  _RunningDarkroom(DarkroomBuildService base)
    : super(
        operation: base.operation,
        library: base.library,
        masters: base.masters,
      );

  @override
  bool get isRunning => true;
}

class _MockBackend extends Mock implements SkotiqBackend {}

class _ReplaceableBackendNotifier extends BackendNotifier {
  _ReplaceableBackendNotifier(super.ref, SkotiqBackend initial) : super() {
    state = initial;
  }

  void replaceWith(SkotiqBackend next) => state = next;
}

/// A selection of a reference and [followerCount] followers: ids 1..N, the
/// reference first, paths `/lights/N.fits`, each a 60 s exposure.
StackSelectionSummary _selection({
  required int followerCount,
  String filter = 'L',
  String targetName = 'M51',
}) {
  final frames = <StackedFrameSelection>[
    for (var i = 1; i <= followerCount + 1; i++)
      StackedFrameSelection(
        imageId: i,
        filePath: '/lights/$i.fits',
        filter: filter,
        isReference: i == 1,
        exposureSecs: 60,
      ),
  ];
  return StackSelectionSummary(
    selected: frames,
    referencePath: '/lights/1.fits',
    perFilterCounts: {filter: frames.length},
    totalIntegrationSecs: frames.length * 60.0,
    targetName: targetName,
  );
}

const _noCalibration = StackAndShareConfig(applyCalibration: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SkotiqDatabase db;
  late int sessionId;
  late Directory work;

  setUp(() async {
    db = SkotiqDatabase.forTesting(NativeDatabase.memory());
    sessionId = await SessionsDao(db).startSession();
    work = await Directory.systemTemp.createTemp('stack_share_work');
  });

  tearDown(() async {
    await db.close();
    if (work.existsSync()) await work.delete(recursive: true);
  });

  DarkroomBuildService darkroom(_FakeBuild build) => DarkroomBuildService(
    operation: build.call,
    library: CalibrationLibraryService(
      db: db,
      flatLibraryDao: FlatLibraryDao(db),
      tagsDao: CalibrationTagsDao(db),
    ),
    masters: IntegratedMastersDao(db),
    readHeader: (_) async => FrameHeader({'NAXIS1': 2, 'NAXIS2': 2}),
    freeSpace: (_) async => 1 << 40,
  );

  ProviderContainer container({
    required StackLightSelector selector,
    required _FakeBuild build,
    DarkroomBuildService? service,
    List<Override> extra = const [],
  }) {
    final c = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        stackLightSelectorProvider.overrideWithValue(selector),
        darkroomBuildServiceProvider.overrideWithValue(
          service ?? darkroom(build),
        ),
        outputLocationsProvider.overrideWith(
          (ref) async =>
              OutputLocations(captureFolder: work.path, documents: work),
        ),
        ...extra,
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  StackAndShareService service(
    ProviderContainer c, {
    StackingEngineSeam? engine,
    StackResultPreviewPersister? persistPreview,
    FrameHeaderReader? readHeader,
    List<String>? cancels,
    Stream<double> Function()? registeredFraction,
  }) => stackAndShareServiceFor(
    c.read(_refProvider),
    engine: engine ?? _FakeEngine(),
    persistPreview: persistPreview,
    readHeader: readHeader ?? (_) async => FrameHeader({}),
    cancelBuild: (runId) async => cancels?.add(runId),
    registeredFraction: registeredFraction ?? () => const Stream.empty(),
  );

  Future<void> seedFrames(List<double> hfrs) async {
    final images = ImagesDao(db);
    for (final (i, hfr) in hfrs.indexed) {
      await images.insertSequenceFrame(
        filePath: '/lights/${i + 1}.fits',
        fileName: '${i + 1}.fits',
        fileFormat: 'fits',
        exposureDuration: 60,
        capturedAt: DateTime.utc(2026, 7, 15),
        isAccepted: true,
        producingNodeId: 'node-1',
        sessionId: sessionId,
        hfr: hfr,
      );
    }
  }

  group('the Darkroom build preset', () {
    test('a run while live stacking is active builds the master instead of '
        'refusing', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
      );

      final result = await stackAndShareServiceFor(
        c.read(_refProvider),
        engine: _FakeEngine(active: true),
      ).run(sessionId: sessionId, config: _noCalibration);

      expect(result.framesStacked, 3);
      expect(build.requests, hasLength(1));
    });

    test('asks for the same integration a Darkroom build asks for, with the '
        "selector's lights and reference", () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
      );

      await service(c).run(sessionId: sessionId, config: _noCalibration);

      final request = build.requests.single;
      final darkroomDefaults = DarkroomBuildService.masterBuildRequest(
        runId: '',
        target: '',
        filter: null,
        gridReference: const {},
        normalizationReference: const {},
        groups: const [],
        minOverlap: darkroomMinOverlap,
        maxEccentricity: darkroomMaxEccentricity,
        processing: const DarkroomProcessingOptions(),
        masterFitsPath: '',
      );
      for (final key in const [
        'settings',
        'rejection',
        'validateFlats',
        'memoryBudgetMb',
        'minOverlap',
        'maxEccentricity',
      ]) {
        expect(request[key], darkroomDefaults[key], reason: key);
      }
      expect(request['rejection'], 'auto');
      expect(request['target'], 'M51');
      expect(request['gridReference'], {
        'path': '/lights/1.fits',
        'calibration': <String, dynamic>{},
      });
      expect(request['groups'], [
        {
          'label': 'Group 1, no dark',
          'calibration': <String, dynamic>{},
          'lights': [
            for (var i = 1; i <= 3; i++)
              {'path': '/lights/$i.fits', 'exposureSec': 60.0},
          ],
        },
      ]);
      expect(request['masterFitsPath'] as String, startsWith(work.path));
    });

    test('reports what the build integrated, joined to the selection by '
        'path', () async {
      await seedFrames(const [2.0, 2.4, 8.75, 2.2]);
      final build = _FakeBuild(skip: {'/lights/3.fits'});
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 3)),
        build: build,
      );

      final result = await service(
        c,
      ).run(sessionId: sessionId, config: _noCalibration);

      expect(result.framesStacked, 3);
      expect(result.framesAttempted, 4);
      expect(result.integrationSecs, 180);
      // Frame 3, the worst sub, is the one left out.
      expect(result.avgHfr, closeTo((2.0 + 2.4 + 2.2) / 3, 1e-9));
      expect(result.avgAlignmentResidual, closeTo((.2 + .3 + .5) / 3, 1e-9));
      expect(result.stats.rejectedAlignmentFailures, 1);
      expect(result.stats.avgMatchedPairs, closeTo((40 + 41 + 43) / 3, 1e-9));
      expect(result.stats.totalSigmaRejectedPixels, 17);
      final saved = await c
          .read(stackedResultsDaoProvider)
          .getResultById(result.id!);
      expect(saved!.framesStacked, 3);
      expect(saved.avgHfr, closeTo((2.0 + 2.4 + 2.2) / 3, 1e-9));
    });

    test(
      'progress follows the share of subs the build has registered',
      () async {
        final build = _FakeBuild()..gate = Completer<void>();
        final fraction = StreamController<double>();
        final c = container(
          selector: _FakeSelector(_selection(followerCount: 3)),
          build: build,
        );
        final seen = <StackAndShareProgress>[];

        final run = service(c, registeredFraction: () => fraction.stream).run(
          sessionId: sessionId,
          config: _noCalibration,
          onProgress: seen.add,
        );
        await build.started.future;
        fraction.add(.5);
        await Future<void>.delayed(Duration.zero);
        expect(seen.last.phase, StackAndSharePhase.stacking);
        expect(seen.last.framesProcessed, 2);
        expect(seen.last.framesTotal, 4);
        build.gate!.complete();
        await run;
        await fraction.close();
        expect(seen.last.phase, StackAndSharePhase.complete);
        expect(seen.last.framesProcessed, 4);
      },
    );

    test(
      'the working folder is removed when the run ends, built or failed',
      () async {
        final build = _FakeBuild();
        final c = container(
          selector: _FakeSelector(_selection(followerCount: 1)),
          build: build,
        );
        await service(c).run(sessionId: sessionId, config: _noCalibration);
        final built = File(build.requests.single['masterFitsPath'] as String);
        expect(built.parent.existsSync(), isFalse);

        build.error = StateError('disk unplugged');
        await expectLater(
          service(c).run(sessionId: sessionId, config: _noCalibration),
          throwsA(isA<StateError>()),
        );
        final failed = File(build.requests.last['masterFitsPath'] as String);
        expect(failed.parent.existsSync(), isFalse);
        expect(
          await c.read(stackedResultsDaoProvider).getRecentResults(),
          hasLength(1),
        );
      },
    );
  });

  group('one build at a time', () {
    test('refuses to start while a Darkroom build runs', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
        service: _RunningDarkroom(darkroom(build)),
      );

      await expectLater(
        service(c).run(sessionId: sessionId, config: _noCalibration),
        throwsA(
          isA<LiveStackBusyException>().having(
            (e) => e.message,
            'message',
            contains('Darkroom master build is running'),
          ),
        ),
      );
      expect(build.requests, isEmpty);
    });

    test('preparation is single-flight and a host switch discards the old '
        'run', () async {
      final selector = _ControlledSelector();
      late _ReplaceableBackendNotifier backendNotifier;
      final build = _FakeBuild();
      final c = container(
        selector: selector,
        build: build,
        extra: [
          backendProvider.overrideWith((ref) {
            backendNotifier = _ReplaceableBackendNotifier(ref, _MockBackend());
            return backendNotifier;
          }),
        ],
      );
      final s = service(c);

      final first = s.run(sessionId: sessionId, config: _noCalibration);
      await Future<void>.delayed(Duration.zero);
      await expectLater(
        s.run(sessionId: sessionId, config: _noCalibration),
        throwsA(isA<LiveStackBusyException>()),
      );

      backendNotifier.replaceWith(_MockBackend());
      selector.result.complete(_selection(followerCount: 0));
      await expectLater(
        first,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('host changed'),
          ),
        ),
      );
      expect(build.requests, isEmpty);
      expect(
        await c.read(stackedResultsDaoProvider).getRecentResults(),
        isEmpty,
      );
    });
  });

  group('cancel and rejection', () {
    test('a cancel stops the build by its run id and saves nothing', () async {
      final build = _FakeBuild()..gate = Completer<void>();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
      );
      final cancels = <String>[];
      var cancelled = false;

      final run =
          stackAndShareServiceFor(
            c.read(_refProvider),
            engine: _FakeEngine(),
            readHeader: (_) async => FrameHeader({}),
            cancelBuild: (runId) async {
              cancels.add(runId);
              build.error = bridge.SkotiqError(
                kind: bridge.ErrorKind.cancelled,
                message: '{"kind":"cancelled","runId":"$runId"}',
                retryable: false,
              );
              build.gate!.complete();
            },
            registeredFraction: () => const Stream.empty(),
          ).run(
            sessionId: sessionId,
            config: _noCalibration,
            cancelled: () => cancelled,
          );
      await build.started.future;
      cancelled = true;

      await expectLater(run, throwsA(isA<StackAndShareCanceledException>()));
      expect(cancels, [build.requests.single['runId']]);
      expect(
        await c.read(stackedResultsDaoProvider).getRecentResults(),
        isEmpty,
      );
    });

    test('a build that integrated no light reads as every frame rejected, '
        'with the most common reason', () async {
      final build = _FakeBuild()
        ..error =
            '{"kind":"noSubsIntegrated","skipped":['
            '{"path":"/lights/1.fits","stage":"register","reason":"too few stars"},'
            '{"path":"/lights/2.fits","stage":"register","reason":"too few stars"},'
            '{"path":"/lights/3.fits","stage":"calibrate","reason":"size differs"}]}';
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
      );

      await expectLater(
        service(c).run(sessionId: sessionId, config: _noCalibration),
        throwsA(
          isA<StackAndShareAllFramesRejectedException>()
              .having((e) => e.framesTotal, 'framesTotal', 3)
              .having((e) => e.dominantReason, 'reason', 'too few stars')
              .having(
                (e) => e.message,
                'message',
                'All 3 selected frames were rejected, so nothing was stacked. '
                    'Most common reason: too few stars.',
              ),
        ),
      );
    });

    test('a master of one sub out of several is not a stack', () async {
      final build = _FakeBuild(
        skip: {'/lights/2.fits', '/lights/3.fits'},
        reason: 'stars too elongated',
      );
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
      );

      await expectLater(
        service(c).run(sessionId: sessionId, config: _noCalibration),
        throwsA(
          isA<StackAndShareAllFramesRejectedException>()
              .having((e) => e.framesRejected, 'framesRejected', 2)
              .having(
                (e) => e.message,
                'message',
                startsWith('Every one of the 2 follower frames was rejected'),
              )
              .having((e) => e.dominantReason, 'reason', 'stars too elongated'),
        ),
      );
      expect(
        await c.read(stackedResultsDaoProvider).getRecentResults(),
        isEmpty,
      );
    });
  });

  group('calibration', () {
    test('each light gets the dark matched to it and the Settings flat and '
        'bias; lights that calibrate alike share a group', () async {
      final images = ImagesDao(db);
      for (final (i, exposure) in const [60.0, 60.0, 120.0].indexed) {
        await images.insertSequenceFrame(
          filePath: '/lights/${i + 1}.fits',
          fileName: '${i + 1}.fits',
          fileFormat: 'fits',
          exposureDuration: exposure,
          capturedAt: DateTime.utc(2026, 7, 15),
          isAccepted: true,
          producingNodeId: 'node-1',
          sessionId: sessionId,
        );
      }
      final flat = File('${work.path}/master_flat.xisf')
        ..writeAsBytesSync('XISF0100'.codeUnits);
      final bias = File('${work.path}/master_bias.xisf')
        ..writeAsBytesSync('XISF0100'.codeUnits);
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 2)),
        build: build,
        extra: [
          allSettingsProvider.overrideWith(
            (ref) => Stream.value({
              'calibration.master_flat_path': flat.path,
              'calibration.master_bias_path': bias.path,
            }),
          ),
          darkLibraryServiceProvider.overrideWithValue(
            _FakeDarkLibrary({60: '/darks/60s.xisf'}),
          ),
        ],
      );
      await c.read(allSettingsProvider.future);
      final phases = <StackAndSharePhase>[];

      await service(c).run(
        sessionId: sessionId,
        config: const StackAndShareConfig(autoStretch: false),
        onProgress: (p) => phases.add(p.phase),
      );

      expect(phases, contains(StackAndSharePhase.calibrating));
      final groups = build.requests.single['groups'] as List;
      expect(groups, [
        {
          'label': 'Group 1, dark 60s.xisf',
          // A dark of the light's exposure holds its bias already.
          'calibration': {
            'dark': '/darks/60s.xisf',
            'darkTemperatureToleranceC':
                DarkLibraryMatchTolerances.defaults.temperatureC,
            'flat': flat.path,
            'cosmeticCorrection': true,
          },
          'lights': [
            {'path': '/lights/1.fits', 'exposureSec': 60.0},
            {'path': '/lights/2.fits', 'exposureSec': 60.0},
          ],
        },
        {
          'label': 'Group 2, no dark',
          'calibration': {
            'flat': flat.path,
            'bias': bias.path,
            'cosmeticCorrection': true,
          },
          'lights': [
            {'path': '/lights/3.fits', 'exposureSec': 60.0},
          ],
        },
      ]);
      expect(
        (build.requests.single['gridReference'] as Map)['calibration'],
        (groups.first as Map)['calibration'],
      );
    });

    test('a missing Settings master flat fails the run before any '
        'build', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
        extra: [
          allSettingsProvider.overrideWith(
            (ref) => Stream.value({
              'calibration.master_flat_path': '${work.path}/gone.xisf',
            }),
          ),
        ],
      );
      await c.read(allSettingsProvider.future);

      await expectLater(
        service(
          c,
        ).run(sessionId: sessionId, config: StackAndShareConfig.defaults),
        throwsA(isA<FileSystemException>()),
      );
      expect(build.requests, isEmpty);
    });
  });

  group('color', () {
    test('a three-plane master is saved as color and stretched in '
        'color', () async {
      final build = _FakeBuild();
      final engine = _FakeEngine(channels: 3);
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
      );

      final s = service(c, engine: engine);
      final result = await s.run(sessionId: sessionId, config: _noCalibration);

      expect(result.isColor, isTrue);
      expect(result.channels, 3);
      expect(result.filter, 'OSC');
      expect(s.lastRawResult!.data, hasLength(12));
      expect(engine.stretchChannels, 3);
    });

    test('a master the build wrote in another layout is refused', () async {
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: _FakeBuild(),
      );

      await expectLater(
        service(
          c,
          engine: _FakeEngine(channels: 2),
        ).run(sessionId: sessionId, config: _noCalibration),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('only a mono or an RGB master'),
          ),
        ),
      );
    });

    for (final (name, config) in [
      (
        'a Bayer pattern override',
        const StackAndShareConfig(bayerPatternOverride: 'RGGB'),
      ),
      (
        'bilinear demosaicing',
        const StackAndShareConfig(demosaicQuality: DebayerAlgorithm.bilinear),
      ),
      (
        'live-stacking settings',
        const StackAndShareConfig(
          stackingConfig: LiveStackingConfig(sigmaClipEnabled: false),
        ),
      ),
    ]) {
      test('$name is refused in words before any work', () async {
        final build = _FakeBuild();
        final c = container(
          selector: _FakeSelector(_selection(followerCount: 1)),
          build: build,
        );

        await expectLater(
          service(c).run(sessionId: sessionId, config: config),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('is not offered'),
            ),
          ),
        );
        expect(build.requests, isEmpty);
      });
    }

    test('OSC on a reference that names no color pattern is refused', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
      );

      await expectLater(
        service(c).run(
          sessionId: sessionId,
          config: const StackAndShareConfig(
            applyCalibration: false,
            sensorMode: SensorMode.osc,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('BAYERPAT'),
          ),
        ),
      );
      expect(build.requests, isEmpty);
    });

    test('mono on a mono reference builds', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
      );

      final result = await service(c).run(
        sessionId: sessionId,
        config: const StackAndShareConfig(
          applyCalibration: false,
          sensorMode: SensorMode.mono,
        ),
      );
      expect(result.isColor, isFalse);
      expect(build.requests, hasLength(1));
    });

    test('mono on a color reference is refused before any build', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
      );

      await expectLater(
        service(
          c,
          readHeader: (_) async => FrameHeader({'BAYERPAT': 'RGGB'}),
        ).run(
          sessionId: sessionId,
          config: const StackAndShareConfig(
            applyCalibration: false,
            sensorMode: SensorMode.mono,
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('from a color sensor (RGGB)'),
          ),
        ),
      );
      expect(build.requests, isEmpty);
    });

    test('OSC on a reference that names its pattern builds', () async {
      final build = _FakeBuild();
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: build,
      );

      await service(
        c,
        engine: _FakeEngine(channels: 3),
        readHeader: (_) async => FrameHeader({'BAYERPAT': 'RGGB'}),
      ).run(
        sessionId: sessionId,
        config: const StackAndShareConfig(
          applyCalibration: false,
          sensorMode: SensorMode.osc,
        ),
      );
      expect(build.requests, hasLength(1));
    });
  });

  group('display and save', () {
    test('auto-stretch off leaves the RGBA buffer unset', () async {
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: _FakeBuild(),
      );
      final s = service(c);

      await s.run(
        sessionId: sessionId,
        config: const StackAndShareConfig(
          applyCalibration: false,
          autoStretch: false,
        ),
      );
      expect(s.lastRgbaResult, isNull);
      expect(s.lastRawResult, isNotNull);
    });

    test('persists a viewer preview before reporting completion', () async {
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: _FakeBuild(),
      );
      final phases = <StackAndSharePhase>[];

      final result =
          await service(
            c,
            persistPreview: ({required result, required rgba}) async {
              phases.add(StackAndSharePhase.exporting);
              return '/previews/${result.id}.png';
            },
          ).run(
            sessionId: sessionId,
            config: _noCalibration,
            onProgress: (p) => phases.add(p.phase),
          );

      expect(result.exportedImagePath, '/previews/${result.id}.png');
      expect(
        phases.indexOf(StackAndSharePhase.exporting),
        lessThan(phases.indexOf(StackAndSharePhase.complete)),
      );
    });

    test('a failed preview removes the saved result', () async {
      final c = container(
        selector: _FakeSelector(_selection(followerCount: 1)),
        build: _FakeBuild(),
      );

      await expectLater(
        service(
          c,
          persistPreview: ({required result, required rgba}) async =>
              throw const FileSystemException('read-only'),
        ).run(sessionId: sessionId, config: _noCalibration),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await c.read(stackedResultsDaoProvider).getRecentResults(),
        isEmpty,
      );
    });
  });
}

/// Exposes the container's [Ref] so the service can be built against the
/// test overrides.
final _refProvider = Provider<Ref>((ref) => ref);
