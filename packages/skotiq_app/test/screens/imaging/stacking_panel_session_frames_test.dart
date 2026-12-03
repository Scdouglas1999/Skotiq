import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_app/screens/imaging/widgets/session_stack_plan.dart';
import 'package:skotiq_app/screens/imaging/widgets/stacking_panel.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;
import 'package:skotiq_app/services/path_picker_port.dart';
import '../../harness/fake_path_picker.dart';

CapturedImage _light(
  int id, {
  String? target = 'M34',
  String? filter = 'L',
  double? hfr,
  int bin = 1,
  FrameType type = FrameType.light,
}) =>
    CapturedImage(
      id: '$id',
      filePath: '/captures/f$id.fits',
      capturedAt: DateTime.utc(2026, 11, 11, 20, 0, id),
      settings: ExposureSettings(
        exposureTime: 5,
        gain: 100,
        offset: 50,
        binningX: bin,
        binningY: bin,
        filter: filter,
        frameType: type,
      ),
      stats: hfr == null ? null : ImageStats(hfr: hfr),
      targetName: target,
      format: ImageFileFormat.fits,
    );

class _MockNetworkBackend extends Mock implements NetworkBackend {}

class _LinkedBackend extends BackendNotifier {
  _LinkedBackend(super.ref) : super() {
    state = _MockNetworkBackend();
  }
}

class _RecordingStacker extends LiveStackingNotifier {
  _RecordingStacker(super.ref);

  final fromFrames = <(String, List<String>)>[];
  final fromFile = <String>[];
  int armed = 0;

  @override
  Future<void> arm(
      {LiveStackingConfig? config, bool includeEarlierFrames = true}) async {
    armed++;
  }

  @override
  Future<void> startFromFrames(
    String referencePath,
    List<String> framePaths, {
    LiveStackingConfig? config,
  }) async {
    fromFrames.add((referencePath, framePaths));
  }

  @override
  Future<void> startFromFile(
    String referenceImagePath, {
    String? filterKey,
    LiveStackingConfig? config,
    bool throwOnFailure = false,
  }) async {
    fromFile.add(referenceImagePath);
  }
}

void main() {
  group('the frames a stack starts from', () {
    test('none without a light frame', () {
      expect(sessionStackPlanFor(const []), isNull);
      expect(sessionStackPlanFor([_light(1, type: FrameType.flat)]), isNull);
    });

    test('the sharpest kept frame of the newest group is the reference', () {
      final plan = sessionStackPlanFor([
        _light(1, hfr: 2.5),
        _light(2, hfr: 2.1),
        _light(3, hfr: 1.9, type: FrameType.snapshot),
        _light(4, hfr: 2.3),
      ])!;
      expect(plan.referencePath, '/captures/f2.fits');
      expect(plan.referenceHfr, 2.1);
      expect(plan.framePaths, ['/captures/f1.fits', '/captures/f4.fits']);
      expect(plan.frameCount, 3);
      expect(plan.filter, 'L');
    });

    test('other targets, filters and binnings stay out of the stack', () {
      final plan = sessionStackPlanFor([
        _light(1, target: 'M45', hfr: 1.0),
        _light(2, filter: 'Ha', hfr: 1.0),
        _light(3, bin: 2, hfr: 1.0),
        _light(4, hfr: 2.4),
        _light(5, hfr: 2.2),
      ])!;
      expect(plan.referencePath, '/captures/f5.fits');
      expect(plan.framePaths, ['/captures/f4.fits']);
    });

    test('unmeasured frames fall back to the newest as reference', () {
      final plan = sessionStackPlanFor([_light(1), _light(2)])!;
      expect(plan.referencePath, '/captures/f2.fits');
      expect(plan.referenceHfr, isNull);
    });
  });

  testWidgets('framing is selectable before a stack starts', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1400);
    addTearDown(tester.view.reset);
    final container = ProviderContainer(overrides: [
      inMemoryDatabaseOverride(),
      isRemoteModeProvider.overrideWithValue(false),
      connectedCameraIdProvider.overrideWithValue(null),
      recentSessionFramesProvider.overrideWithValue([]),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(
                body: StackingPanel(colors: SkotiqColors.dark)))));
    await tester.pump();
    expect(find.text('Framing'), findsOneWidget);
    await tester.tap(find.text('Intersection'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reference frame').last);
    await tester.pumpAndSettle();
    expect(container.read(liveStackingProvider).config.framing,
        LiveStackFraming.reference);
  });

  testWidgets(
    'Start stacks tonight\'s frames without opening a file dialog',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 1600);
      addTearDown(tester.view.reset);

      late _RecordingStacker stacker;
      var pickerCalls = 0;
      final container = ProviderContainer(
        overrides: [
          inMemoryDatabaseOverride(),
          isRemoteModeProvider.overrideWithValue(false),
          connectedCameraIdProvider.overrideWithValue(null),
          recentSessionFramesProvider.overrideWithValue([
            _light(1, hfr: 2.47),
            _light(2, hfr: 2.42),
            _light(3, hfr: 2.44),
          ]),
          pathPickerProvider.overrideWithValue(
            FakePathPicker(
              onOpenFile: (_) async {
                pickerCalls++;
                return XFile('/picked.fits');
              },
            ),
          ),
          liveStackingProvider.overrideWith((ref) {
            stacker = _RecordingStacker(ref);
            return stacker;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(
              body: StackingPanel(colors: SkotiqColors.dark),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.textContaining('3 L frames from tonight'),
        findsOneWidget,
      );
      await tester.tap(find.text('Stack tonight\'s frames'));
      await tester.pump();
      await tester.pump();

      expect(pickerCalls, 0);
      expect(stacker.fromFrames, hasLength(1));
      expect(stacker.fromFrames.single.$1, '/captures/f2.fits');
      expect(
        stacker.fromFrames.single.$2,
        ['/captures/f1.fits', '/captures/f3.fits'],
      );

      // A reference from disk is still one click away.
      await tester.tap(find.text('Choose a file…'));
      await tester.pump();
      await tester.pump();
      expect(pickerCalls, 1);
      expect(stacker.fromFile, ['/picked.fits']);

      container
          .read(runRecordProvider.notifier)
          .setLifecycle(SequenceExecutionState.running);
      await tester.pump();
      await tester.tap(find.text('Start stacking'));
      await tester.pump();
      expect(stacker.armed, 1);
      expect(stacker.fromFrames, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  // A linked client stacks the host's own frames on the host: the plan holds
  // host paths, which the host's stacker reads.
  testWidgets('a linked client stacks tonight\'s frames on the host',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1600);
    addTearDown(tester.view.reset);

    late _RecordingStacker stacker;
    final container = ProviderContainer(
      overrides: [
        inMemoryDatabaseOverride(),
        backendProvider.overrideWith(_LinkedBackend.new),
        connectedCameraIdProvider.overrideWithValue(null),
        recentSessionFramesProvider.overrideWithValue([
          _light(1, hfr: 2.47),
          _light(2, hfr: 2.42),
        ]),
        liveStackingProvider.overrideWith((ref) {
          stacker = _RecordingStacker(ref);
          return stacker;
        }),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: StackingPanel(colors: SkotiqColors.dark)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Start stacking'), findsOneWidget,
        reason: 'arming the host for new frames stays offered');
    await tester.tap(find.text('Stack tonight\'s frames'));
    await tester.pump();
    await tester.pump();

    expect(stacker.fromFrames.single.$1, '/captures/f2.fits');
    expect(stacker.fromFrames.single.$2, ['/captures/f1.fits']);

    // The linked host's polls run on timers; end them with the container.
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  test('a client with no host has no plan', () {
    final container = ProviderContainer(
      overrides: [
        launchRoleProvider.overrideWithValue(LaunchRole.linkedClient),
        recentSessionFramesProvider.overrideWithValue([_light(1)]),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(sessionStackPlanProvider), isNull);
  });
}
