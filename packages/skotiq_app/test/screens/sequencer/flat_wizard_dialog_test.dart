import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_app/screens/sequencer/widgets/flat_wizard_dialog.dart';
import 'package:skotiq_app/widgets/flat_frame_count_input.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_ui/skotiq_ui.dart';
import '../../../../skotiq_core/test/harness/event_wire.dart';
import '../../../../skotiq_core/test/harness/flat_exposure_steps.dart';
import '../../harness/mock_database.dart' show inMemoryDatabaseOverride;

class _ConnectedCameraNotifier extends CameraStateNotifier {
  _ConnectedCameraNotifier(super.ref) {
    state = const CameraStateSnapshot(
      connectionState: DeviceConnectionState.connected,
      deviceId: 'camera-1',
    );
  }
}

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

/// A 16-bit camera whose flats always read [mean] ADU, however long they are.
class _FlatCamera extends Mock implements SkotiqBackend {
  _FlatCamera(this.mean);

  final double mean;
  final StreamController<SkotiqEvent> _events =
      StreamController<SkotiqEvent>.broadcast();
  int exposures = 0;
  int _seq = 0;

  @override
  void dispose() {
    if (!_events.isClosed) _events.close();
  }

  @override
  Stream<SkotiqEvent> get eventStream => _events.stream;

  @override
  Stream<Map<String, dynamic>> get polarAlignmentEvents => const Stream.empty();

  @override
  Future<CameraStatus> getCameraStatus(String deviceId) async =>
      CameraStatus.fromJson({'connected': true, 'maxAdu': 65535});

  @override
  Future<CameraCapabilities?> getCameraCapabilities(String deviceId) async =>
      CameraCapabilities.fromJson({
        'maxWidth': 100,
        'maxHeight': 100,
        'bitDepth': 16,
      });

  @override
  Future<void> cameraStartExposure({
    required String deviceId,
    required double exposureTime,
    required FrameType frameType,
    int? gain,
    int? offset,
    int binX = 1,
    int binY = 1,
    int? x,
    int? y,
    int? width,
    int? height,
  }) async {
    exposures++;
    scheduleMicrotask(() {
      if (_events.isClosed) return;
      _events.add(
        cameraTaggedWireEvent(
          const bridge.EventPayload.imaging(
            bridge.ImagingEvent.exposureCompleted(hfr: 2, starsDetected: 0),
          ),
          deviceId: deviceId,
          timestamp: ++_seq,
        ),
      );
    });
  }

  @override
  Future<CapturedImageResult?> cameraGetLastImage(
    String deviceId, {
    int? maxWidth,
  }) async =>
      CapturedImageResult(
        width: 4,
        height: 4,
        displayData: List<int>.filled(64, 128),
        histogram: List<int>.filled(256, 1),
        stats: ImageStatsResult(
          min: mean,
          max: mean,
          mean: mean,
          median: mean,
          stdDev: 1,
          starCount: 0,
        ),
        exposureTime: 1,
        timestamp: DateTime.now().toUtc().toIso8601String(),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(FrameType.flat));

  testWidgets(
    'uses a percentage target and refuses multi-filter calibration without '
    'a connected wheel',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = ProviderContainer(
        overrides: [
          flatExposureStepsProvider.overrideWithValue(
            const PinnedFlatExposureSteps(),
          ),
          inMemoryDatabaseOverride(),
          cameraStateProvider.overrideWith(_ConnectedCameraNotifier.new),
          profileFiltersProvider.overrideWithValue(
            const ['L', 'R', 'G', 'B'],
          ),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(currentSequenceProvider.notifier)
          .createSequence(name: 'Flat test');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(body: FlatWizardDialog()),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.textContaining('50% · camera range not detected'),
        findsOneWidget,
        reason: 'the UI must not present an absolute 16-bit target as fact',
      );

      await tester.tap(find.widgetWithText(SkotiqChip, 'R'));
      await tester.pump();
      final continueButton =
          find.widgetWithText(SkotiqButton, 'Continue').first;
      await tester.ensureVisible(continueButton);
      await tester.pump();
      await tester.tap(continueButton);
      await tester.pumpAndSettle();
      final calculateButton =
          find.widgetWithText(SkotiqButton, 'Calculate').first;
      await tester.ensureVisible(calculateButton);
      await tester.pump();
      await tester.tap(calculateButton);
      await tester.pump();

      expect(
        find.textContaining('Connect a filter wheel to calibrate multiple'),
        findsOneWidget,
      );
      expect(find.text('Calculating...'), findsNothing);
    },
  );

  testWidgets(
    'uses an editable manual filter name instead of inventing L',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = ProviderContainer(
        overrides: [
          flatExposureStepsProvider.overrideWithValue(
            const PinnedFlatExposureSteps(),
          ),
          inMemoryDatabaseOverride(),
          cameraStateProvider.overrideWith(_ConnectedCameraNotifier.new),
          profileFiltersProvider.overrideWithValue(const []),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(currentSequenceProvider.notifier)
          .createSequence(name: 'Manual flat test');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(body: FlatWizardDialog()),
          ),
        ),
      );
      await tester.pump();

      expect(find.widgetWithText(SkotiqChip, 'L'), findsNothing);
      final manualFilter = find.widgetWithText(
        TextField,
        'Manual filter name',
      );
      expect(manualFilter, findsOneWidget);
      expect(find.text('Unfiltered'), findsOneWidget);

      await tester.enterText(manualFilter, 'Dual narrowband');
      await tester.pump();

      expect(find.text('Dual narrowband'), findsOneWidget);
      expect(find.text('Unfiltered'), findsNothing);
    },
  );

  testWidgets(
    'calibrates to the Flat Wizard tolerance, not a tighter one of its own',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // 8% over the 50% target: inside the wizard's ±10%, outside ±5%.
      final camera = _FlatCamera(32768 * 1.08);
      addTearDown(camera.dispose);

      final container = ProviderContainer(
        overrides: [
          flatExposureStepsProvider.overrideWithValue(
            const PinnedFlatExposureSteps(),
          ),
          inMemoryDatabaseOverride(),
          backendProvider.overrideWith(
            (ref) => _FixedBackendNotifier(ref, camera),
          ),
          cameraStateProvider.overrideWith(_ConnectedCameraNotifier.new),
          profileFiltersProvider.overrideWithValue(const []),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(currentSequenceProvider.notifier)
          .createSequence(name: 'Flat tolerance');
      final wizard = container.read(flatWizardProvider.notifier);
      wizard.updateGlobalSettings(
        container
            .read(flatWizardProvider)
            .globalSettings
            .copyWith(tolerancePercent: 10),
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SkotiqTheme.dark,
            home: const Scaffold(body: FlatWizardDialog()),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('Within ±10%'), findsOneWidget);

      final continueButton =
          find.widgetWithText(SkotiqButton, 'Continue').first;
      await tester.ensureVisible(continueButton);
      await tester.pumpAndSettle();
      await tester.tap(continueButton);
      await tester.pumpAndSettle();
      final calculateButton =
          find.widgetWithText(SkotiqButton, 'Calculate').first;
      await tester.ensureVisible(calculateButton);
      await tester.pumpAndSettle();
      await tester.tap(calculateButton);
      await tester.runAsync(() async {
        for (var i = 0; i < 200; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          if (wizard.isBusy == false && camera.exposures > 0) break;
        }
      });
      await tester.pump();

      expect(camera.exposures, 1);
      expect(find.textContaining('Calibration complete for 1 filter'),
          findsOneWidget);
    },
  );

  testWidgets('the flat panel is used only when picked', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        flatExposureStepsProvider.overrideWithValue(
          const PinnedFlatExposureSteps(),
        ),
        inMemoryDatabaseOverride(),
        cameraStateProvider.overrideWith(_ConnectedCameraNotifier.new),
        profileFiltersProvider.overrideWithValue(const []),
        flatPanelAvailableProvider.overrideWithValue(true),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(currentSequenceProvider.notifier)
        .createSequence(name: 'Panel flats');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: FlatWizardDialog()),
        ),
      ),
    );
    await tester.pump();

    SkotiqChip chip(String label) =>
        tester.widget<SkotiqChip>(find.widgetWithText(SkotiqChip, label));
    expect(chip('Light already on').selected, isTrue);
    expect(chip('Flat panel').selected, isFalse);

    await tester.ensureVisible(find.widgetWithText(SkotiqChip, 'Flat panel'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SkotiqChip, 'Flat panel'));
    await tester.pump();

    expect(chip('Flat panel').selected, isTrue);
    expect(find.textContaining('Closes the cover'), findsOneWidget);
  });

  testWidgets('the dialog takes the Flat Wizard screen\'s ranges',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        flatExposureStepsProvider.overrideWithValue(
          const PinnedFlatExposureSteps(),
        ),
        inMemoryDatabaseOverride(),
        cameraStateProvider.overrideWith(_ConnectedCameraNotifier.new),
        profileFiltersProvider.overrideWithValue(const []),
      ],
    );
    addTearDown(container.dispose);
    container
        .read(currentSequenceProvider.notifier)
        .createSequence(name: 'Ranges');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: SkotiqTheme.dark,
          home: const Scaffold(body: FlatWizardDialog()),
        ),
      ),
    );
    await tester.pump();

    final target = tester.widget<Slider>(find.byType(Slider));
    expect(target.min, FlatWizardLimits.histogramTargetPercent.min);
    expect(target.max, FlatWizardLimits.histogramTargetPercent.max);

    final frames = find.descendant(
      of: find.byKey(const ValueKey('flat-dialog-frames-per-filter')),
      matching: find.byType(EditableText),
    );
    await tester.ensureVisible(frames);
    await tester.enterText(frames, '250');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.text('250'), findsWidgets);

    final field = tester.widget<FlatFrameCountInput>(
      find.byKey(const ValueKey('flat-dialog-frames-per-filter')),
    );
    expect(field.minValue, FlatWizardLimits.minFrameCount);
    expect(field.maxValue, FlatWizardLimits.maxFrameCount);
  });
}
