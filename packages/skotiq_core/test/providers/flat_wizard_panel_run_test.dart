// The Flat Wizard drives a flat panel: it closes the cover, finds each
// filter's brightness at the panel exposure, captures, and then turns the
// light off and opens the cover again, however the run ends. What it found is
// saved to flat history, where Smart Night's panel flats read it.

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/database.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';

import '../mocks/mock_database.dart';
import '../harness/event_wire.dart';
import '../harness/flat_exposure_steps.dart';
import 'package:skotiq_core/src/backend/flat_exposure_steps.dart';

const String _cam = 'native:cam:0';

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _SeededCameraNotifier extends CameraStateNotifier {
  _SeededCameraNotifier(super.ref) {
    state = const CameraStateSnapshot(
      connectionState: DeviceConnectionState.connected,
      deviceId: _cam,
      gain: 100,
      offset: 20,
    );
  }
}

class _SeededFilterWheelNotifier extends FilterWheelStateNotifier {
  _SeededFilterWheelNotifier(super.ref, List<String> names) {
    state = FilterWheelState(
      connectionState: DeviceConnectionState.connected,
      filterNames: names,
    );
  }
}

/// A panel that settles on the next read, with a cover and a light.
class _Panel implements FlatPanel {
  CoverStatus cover = CoverStatus.open;
  CalibratorStatus light = CalibratorStatus.off;
  int brightness = 0;
  final List<String> commands = [];

  /// Called before each read; a test makes the panel stop answering here.
  void Function()? onRead;

  @override
  String get name => 'Sim panel';

  @override
  Future<CoverCalibratorReading> read() async {
    onRead?.call();
    return CoverCalibratorReading(
      connected: true,
      cover: cover,
      calibrator: light,
      brightness: brightness,
      maxBrightness: 255,
    );
  }

  @override
  Future<void> closeCover() async {
    commands.add('close');
    cover = CoverStatus.closed;
  }

  @override
  Future<void> openCover() async {
    commands.add('open');
    cover = CoverStatus.open;
  }

  @override
  Future<void> lightOn(int value) async {
    commands.add('on $value');
    brightness = value;
    light = CalibratorStatus.ready;
  }

  @override
  Future<void> lightOff() async {
    commands.add('off');
    light = CalibratorStatus.off;
  }
}

/// A camera whose flat level follows the panel: a pedestal plus a rate per
/// unit of brightness and second while the light is on and the cover closed.
class _PanelCamera extends Mock implements SkotiqBackend {
  _PanelCamera(this.panel, {this.rate = 180});

  final _Panel panel;
  final double rate;
  final StreamController<SkotiqEvent> _events =
      StreamController<SkotiqEvent>.broadcast();
  final List<double> exposures = [];
  int _seq = 0;
  void Function(int count)? onExposure;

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
    exposures.add(exposureTime);
    onExposure?.call(exposures.length);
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

  double get _level {
    final lit =
        panel.light == CalibratorStatus.ready &&
        panel.cover != CoverStatus.open;
    final exposure = exposures.isEmpty ? 0.0 : exposures.last;
    return (500 + (lit ? rate * panel.brightness * exposure : 0.0)).clamp(
      0.0,
      65535.0,
    );
  }

  @override
  Future<CapturedImageResult?> cameraGetLastImage(
    String deviceId, {
    int? maxWidth,
  }) async {
    final mean = _level;
    return CapturedImageResult(
      width: 4,
      height: 4,
      displayData: List<int>.filled(4 * 4 * 4, 128),
      histogram: List<int>.filled(256, 1),
      stats: ImageStatsResult(
        min: mean * 0.9,
        max: mean * 1.1,
        mean: mean,
        median: mean,
        stdDev: mean * 0.05,
        starCount: 0,
      ),
      exposureTime: exposures.last,
      timestamp: DateTime.now().toUtc().toIso8601String(),
    );
  }

  @override
  Future<String> saveFitsFromLastCapture({
    required String deviceId,
    required String filePath,
    required FitsWriteHeader headerData,
    bool keepCameraFile = false,
  }) async => filePath;
}

void main() {
  late SkotiqDatabase db;
  late Directory tempDir;

  setUpAll(() {
    registerFallbackValue(FrameType.flat);
  });

  setUp(() {
    db = createTestDatabase();
    tempDir = Directory.systemTemp.createTempSync('flatwiz_panel');
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ProviderContainer makeContainer(
    _PanelCamera camera, {
    FlatPanel? panel,
    List<String> filters = const ['L', 'R'],
  }) {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        activeEquipmentProfileProvider.overrideWithValue(null),
        backendProvider.overrideWith(
          (ref) => _FixedBackendNotifier(ref, camera),
        ),
        cameraStateProvider.overrideWith(_SeededCameraNotifier.new),
        filterWheelStateProvider.overrideWith(
          (ref) => _SeededFilterWheelNotifier(ref, filters),
        ),
        flatPanelAvailableProvider.overrideWithValue(panel != null),
        flatPanelProvider.overrideWithValue(panel),
        flatExposureStepsProvider.overrideWithValue(
          const PinnedFlatExposureSteps(),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  Future<(ProviderContainer, FlatWizardNotifier)> prime(
    _PanelCamera camera, {
    FlatPanel? panel,
    List<String> filters = const ['L', 'R'],
    FlatLightSource? lightSource = FlatLightSource.panel,
    bool leaveCoverClosed = false,
  }) async {
    final container = makeContainer(camera, panel: panel, filters: filters);
    final notifier = container.read(flatWizardProvider.notifier);
    await notifier.loadFilters();
    notifier.updateGlobalSettings(
      container
          .read(flatWizardProvider)
          .globalSettings
          .copyWith(
            savePath: tempDir.path,
            createDateSubfolder: false,
            createFilterSubfolders: false,
            frameCount: 2,
            lightSource: lightSource,
            leaveCoverClosed: leaveCoverClosed,
          ),
    );
    notifier.setMode(FlatWizardMode.batch);
    return (container, notifier);
  }

  test('a batch run drives the panel and saves what it found', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(camera, panel: panel);

    await notifier.runCapture();

    final state = container.read(flatWizardProvider);
    expect(state.errorMessage, isNull);
    expect(panel.commands.first, 'close');
    expect(panel.commands.sublist(panel.commands.length - 2), ['off', 'open']);
    expect(panel.cover, CoverStatus.open);
    expect(panel.light, CalibratorStatus.off);
    expect(camera.exposures.toSet(), {1.0}, reason: 'held the panel exposure');
    for (final filter in state.filterSettings) {
      expect(filter.status, FilterCalibrationStatus.complete);
      expect(filter.panelBrightness, inInclusiveRange(170, 190));
      expect(filter.note, startsWith('Brightness '));
    }
    expect(state.panel!.name, 'Sim panel');
    expect(state.panel!.cover, CoverStatus.open);
    expect(state.panel!.light, CalibratorStatus.off);

    final history = await db.flatHistoryDao.getRecentCalibrations(
      filterName: 'L',
    );
    expect(
      history.single.panelBrightness,
      state.filterSettings[0].panelBrightness,
    );
    expect(history.single.exposureTime, 1.0);
    expect(history.single.binning, 1);

    // One store: Smart Night's panel flats read the same row.
    final plan = await SmartNightFlatCoverage.local(db.flatHistoryDao).resolve(
      profile: const EquipmentProfileModel(
        name: 'Rig',
        defaultGain: 100,
        filterNames: ['L'],
      ),
      filters: {'L'},
    );
    expect(
      plan.perFilter['L']!.panelBrightness,
      state.filterSettings[0].panelBrightness,
    );
  });

  test('the next run starts from the learned brightness', () async {
    await db.flatHistoryDao.insertEntry(
      FlatHistoryCompanion.insert(
        filterName: 'L',
        exposureTime: 2.0,
        histogramTarget: 50,
        actualAdu: 32768,
        gain: const Value(100),
        panelBrightness: const Value(90),
      ),
    );
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (_, notifier) = await prime(camera, panel: panel, filters: ['L']);

    await notifier.runCapture();

    expect(panel.commands[1], 'on 180', reason: '90 at 2 s is 180 at 1 s');
  });

  test('leave the cover closed keeps it closed after the run', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (_, notifier) = await prime(
      camera,
      panel: panel,
      leaveCoverClosed: true,
    );

    await notifier.runCapture();

    expect(panel.commands.last, 'off');
    expect(panel.cover, CoverStatus.closed);
  });

  test('a cancel still turns the light off and opens the cover', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(camera, panel: panel);
    camera.onExposure = (count) {
      if (count == 2) notifier.requestCancel();
    };

    await notifier.runCapture();

    expect(
      container.read(flatWizardProvider).statusMessage,
      startsWith('Canceled'),
    );
    expect(panel.light, CalibratorStatus.off);
    expect(panel.cover, CoverStatus.open);
  });

  test('a panel that stops answering stops the run in plain words', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(camera, panel: panel);
    camera.onExposure = (count) {
      if (count == 1) {
        panel.onRead = () => throw StateError('USB gone');
      }
    };

    await notifier.runCapture();

    final state = container.read(flatWizardProvider);
    expect(state.errorMessage, contains('Sim panel stopped answering'));
    expect(state.errorMessage, contains('run stopped'));
    expect(state.isCapturing, isFalse);
    expect(
      panel.commands.where((c) => c == 'open' || c == 'close'),
      ['close', 'open'],
      reason: 'the cover still goes back',
    );
  });

  test('a panel too dim for one filter says so and the run goes on', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel, rate: 0.5);
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(camera, panel: panel);
    notifier.updateGlobalSettings(
      container
          .read(flatWizardProvider)
          .globalSettings
          .copyWith(maxExposure: 5),
    );

    await notifier.runCapture();

    final state = container.read(flatWizardProvider);
    expect(state.filterSettings[0].status, FilterCalibrationStatus.failed);
    expect(state.filterSettings[0].note, contains('The panel is too dim'));
    expect(state.filterSettings[1].status, FilterCalibrationStatus.failed);
    expect(state.warningMessage, contains('Raise the longest exposure'));
    expect(panel.light, CalibratorStatus.off);
    expect(panel.cover, CoverStatus.open);
  });

  test('sky flats never touch the panel', () async {
    final panel = _Panel()
      ..cover = CoverStatus.closed
      ..light = CalibratorStatus.ready
      ..brightness = 180;
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (_, notifier) = await prime(camera, panel: panel);
    notifier.setMode(FlatWizardMode.skyFlats);

    await notifier.runCapture();

    expect(panel.commands, isEmpty);
  });

  test('light already on never touches the panel', () async {
    final panel = _Panel()
      ..cover = CoverStatus.closed
      ..light = CalibratorStatus.ready
      ..brightness = 180;
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (_, notifier) = await prime(
      camera,
      panel: panel,
      lightSource: FlatLightSource.manual,
    );

    await notifier.runCapture();

    expect(panel.commands, isEmpty);
  });

  test('a panel run without a panel refuses before any exposure', () async {
    final camera = _PanelCamera(_Panel());
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(camera);

    await notifier.runCapture();

    expect(
      container.read(flatWizardProvider).errorMessage,
      contains('No flat panel is connected'),
    );
    expect(camera.exposures, isEmpty);
  });

  test('the panel choices survive a restart', () async {
    final camera = _PanelCamera(_Panel());
    addTearDown(camera.dispose);
    final (_, notifier) = await prime(camera, lightSource: null);
    notifier
      ..setLightSource(FlatLightSource.panel)
      ..setPanelExposure(2)
      ..setLeaveCoverClosed(true);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final restarted = makeContainer(camera);
    restarted.read(flatWizardProvider);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final settings = restarted.read(flatWizardProvider).globalSettings;
    expect(settings.lightSource, FlatLightSource.panel);
    expect(settings.panelExposure, 2.0);
    expect(settings.leaveCoverClosed, isTrue);
  });

  test('panel rows do not move the exposure suggestion', () async {
    Future<void> add(double exposure, {int? brightness}) =>
        db.flatHistoryDao.insertEntry(
          FlatHistoryCompanion.insert(
            filterName: 'L',
            exposureTime: exposure,
            histogramTarget: 50,
            actualAdu: 32768,
            panelBrightness: Value(brightness),
          ),
        );
    await add(4.0);
    await add(1.0, brightness: 150);

    expect(await db.flatHistoryDao.getSuggestedExposure(filterName: 'L'), 4.0);
  });

  test('with no choice made, a connected panel is the light source', () async {
    final panel = _Panel();
    final camera = _PanelCamera(panel);
    addTearDown(camera.dispose);
    final (container, notifier) = await prime(
      camera,
      panel: panel,
      lightSource: null,
    );

    expect(container.read(flatLightSourceProvider), FlatLightSource.panel);
    await notifier.runCapture();
    expect(panel.commands.first, 'close');
  });

  group('the Sequencer flat exposure search', () {
    Future<(FlatSearchOutcome, List<FlatResult>)> search(
      ProviderContainer container, {
      required bool usePanel,
      FlatCancelToken? token,
    }) async {
      final results = <FlatResult>[];
      final outcome = await container
          .read(flatWizardProvider.notifier)
          .searchExposures(
            cameraId: _cam,
            filters: const [(filter: 'L', wheelPosition: null)],
            config: const FlatCaptureConfig(maxAdu: 65535),
            targetAdu: 32768,
            tolerance: 10,
            minExposure: 0.001,
            maxExposure: 10,
            cancelToken: token ?? FlatCancelToken(),
            setupUnchanged: () => true,
            onProgress: (_, _) {},
            onResult: results.add,
            usePanel: usePanel,
          );
      return (outcome, results);
    }

    test('drives the panel when asked and puts it back', () async {
      final panel = _Panel();
      final camera = _PanelCamera(panel);
      addTearDown(camera.dispose);
      final (container, _) = await prime(camera, panel: panel);

      final (outcome, results) = await search(container, usePanel: true);

      expect(outcome.stop, FlatSearchStop.finished);
      expect(results.single.success, isTrue);
      expect(results.single.panelBrightness, inInclusiveRange(170, 190));
      expect(camera.exposures.toSet(), {1.0});
      expect(panel.commands.first, 'close');
      expect(panel.commands.sublist(panel.commands.length - 2), [
        'off',
        'open',
      ]);
    });

    test('leaves the panel alone unless asked', () async {
      final panel = _Panel();
      final camera = _PanelCamera(panel);
      addTearDown(camera.dispose);
      final (container, _) = await prime(camera, panel: panel);

      await search(container, usePanel: false);

      expect(panel.commands, isEmpty);
    });

    test('a cancel still turns the light off and opens the cover', () async {
      final panel = _Panel();
      final camera = _PanelCamera(panel);
      addTearDown(camera.dispose);
      final (container, _) = await prime(camera, panel: panel);
      final token = FlatCancelToken();
      camera.onExposure = (_) => token.cancel();

      final (outcome, _) = await search(
        container,
        usePanel: true,
        token: token,
      );

      expect(outcome.stop, FlatSearchStop.canceled);
      expect(panel.commands.sublist(panel.commands.length - 2), [
        'off',
        'open',
      ]);
    });

    test(
      'asking for a panel without one refuses before any exposure',
      () async {
        final camera = _PanelCamera(_Panel());
        addTearDown(camera.dispose);
        final (container, _) = await prime(camera);

        final (outcome, _) = await search(container, usePanel: true);

        expect(outcome.stop, FlatSearchStop.refused);
        expect(outcome.error, contains('No flat panel is connected'));
        expect(camera.exposures, isEmpty);
      },
    );

    test('the added steps light the panel for each filter', () {
      final nodes =
          FlatWizardService(
            _PanelCamera(_Panel()),
            exposureSteps: const PinnedFlatExposureSteps(),
          ).generateFlatSequence(
            calibrations: const [
              FlatResult(
                filter: 'L',
                exposure: 1,
                adu: 32768,
                success: true,
                panelBrightness: 120,
              ),
              FlatResult(
                filter: 'R',
                exposure: 1,
                adu: 32768,
                success: true,
                panelBrightness: 180,
              ),
            ],
            framesPerFilter: 10,
            panel: true,
          );
      expect(nodes.map((n) => n.runtimeType), [
        CloseCoverNode,
        CalibratorOnNode,
        ExposureNode,
        CalibratorOnNode,
        ExposureNode,
        CalibratorOffNode,
        OpenCoverNode,
      ]);
      expect(nodes.whereType<CalibratorOnNode>().map((n) => n.brightness), [
        120,
        180,
      ]);
      expect(
        FlatWizardService(
              _PanelCamera(_Panel()),
              exposureSteps: const PinnedFlatExposureSteps(),
            )
            .generateFlatSequence(
              calibrations: const [
                FlatResult(
                  filter: 'L',
                  exposure: 1,
                  adu: 32768,
                  success: true,
                  panelBrightness: 120,
                ),
              ],
              framesPerFilter: 10,
              panel: true,
              leaveCoverClosed: true,
            )
            .last,
        isA<CalibratorOffNode>(),
      );
    });
  });
}
