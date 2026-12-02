// The flat exposure search without frames, which the Sequencer's flat
// exposure tool runs: the wheel moves to each filter, the setup is checked,
// and the exposure is searched; nothing is saved.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/backend.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/backend/flat_exposure_steps.dart';

import '../mocks/mock_database.dart';
import '../harness/event_wire.dart';
import '../harness/flat_exposure_steps.dart';

const String _cam = 'native:cam:0';
const String _fw = 'native:fw:0';
const double _target = 32768;

class _FixedBackendNotifier extends BackendNotifier {
  _FixedBackendNotifier(super.ref, SkotiqBackend backend) : super() {
    state = backend;
  }
}

class _CameraNotifier extends CameraStateNotifier {
  _CameraNotifier(super.ref) {
    state = const CameraStateSnapshot(
      connectionState: DeviceConnectionState.connected,
      deviceId: _cam,
    );
  }
}

class _WheelNotifier extends FilterWheelStateNotifier {
  _WheelNotifier(super.ref) {
    state = const FilterWheelState(
      connectionState: DeviceConnectionState.connected,
      deviceId: _fw,
      filterNames: ['L', 'R', 'G'],
      currentPosition: 0,
    );
  }
}

/// A wheel that arrives at once and a camera that reads the target level.
class _Rig extends Mock implements SkotiqBackend {
  _Rig({this.jamAt});

  final int? jamAt;
  final StreamController<SkotiqEvent> _events =
      StreamController<SkotiqEvent>.broadcast();
  final List<String> log = [];
  int _position = 0;
  int _seq = 0;
  void Function()? onExposure;

  @override
  void dispose() {
    if (!_events.isClosed) _events.close();
  }

  @override
  Stream<SkotiqEvent> get eventStream => _events.stream;

  @override
  Stream<Map<String, dynamic>> get polarAlignmentEvents => const Stream.empty();

  @override
  Future<void> filterWheelSetPosition(String deviceId, int position) async {
    if (position == jamAt) throw StateError('wheel jammed');
    log.add('wheel $position');
    _position = position;
  }

  @override
  Future<FilterWheelStatus> getFilterWheelStatus(String deviceId) async =>
      FilterWheelStatus(
        connected: true,
        position: _position,
        moving: false,
        filterCount: 3,
        filterNames: const ['L', 'R', 'G'],
      );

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
    log.add('expose at $_position');
    onExposure?.call();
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
  }) async => CapturedImageResult(
    width: 4,
    height: 4,
    displayData: List<int>.filled(64, 128),
    histogram: List<int>.filled(256, 1),
    stats: const ImageStatsResult(
      min: _target,
      max: _target,
      mean: _target,
      median: _target,
      stdDev: 1,
      starCount: 0,
    ),
    exposureTime: 1,
    timestamp: DateTime.now().toUtc().toIso8601String(),
  );
}

void main() {
  setUpAll(() => registerFallbackValue(FrameType.flat));

  ProviderContainer makeContainer(_Rig rig, {List<Override> extra = const []}) {
    final db = createTestDatabase();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        activeEquipmentProfileProvider.overrideWithValue(null),
        backendProvider.overrideWith((ref) => _FixedBackendNotifier(ref, rig)),
        cameraStateProvider.overrideWith(_CameraNotifier.new),
        filterWheelStateProvider.overrideWith(_WheelNotifier.new),
        flatExposureStepsProvider.overrideWithValue(
          const PinnedFlatExposureSteps(),
        ),
        ...extra,
      ],
    );
    addTearDown(() async {
      container.dispose();
      rig.dispose();
      await db.close();
    });
    return container;
  }

  Future<(FlatSearchOutcome, List<FlatResult>)> search(
    ProviderContainer container, {
    bool Function()? setupUnchanged,
    FlatCancelToken? token,
  }) async {
    final results = <FlatResult>[];
    final outcome = await container
        .read(flatWizardProvider.notifier)
        .searchExposures(
          cameraId: _cam,
          filters: const [
            (filter: 'R', wheelPosition: 1),
            (filter: 'G', wheelPosition: 2),
          ],
          config: const FlatCaptureConfig(maxAdu: 65535),
          targetAdu: _target,
          tolerance: 5,
          minExposure: 0.001,
          maxExposure: 10,
          cancelToken: token ?? FlatCancelToken(),
          setupUnchanged: setupUnchanged ?? () => true,
          onProgress: (_, _) {},
          onResult: results.add,
        );
    return (outcome, results);
  }

  test('each filter is searched after the wheel reaches it', () async {
    final rig = _Rig();
    final (outcome, results) = await search(makeContainer(rig));

    expect(outcome.stop, FlatSearchStop.finished);
    expect(results.map((r) => (r.filter, r.success)), [
      ('R', true),
      ('G', true),
    ]);
    expect(rig.log, ['wheel 1', 'expose at 1', 'wheel 2', 'expose at 2']);
  });

  test('a changed setup stops before the next exposure', () async {
    final rig = _Rig();
    var checks = 0;
    final (outcome, results) = await search(
      makeContainer(rig),
      setupUnchanged: () => ++checks == 1,
    );

    expect(outcome.stop, FlatSearchStop.setupChanged);
    expect(results.map((r) => r.filter), ['R']);
    expect(rig.log, ['wheel 1', 'expose at 1', 'wheel 2']);
  });

  test('a wheel that does not move stops the search at that filter', () async {
    final rig = _Rig(jamAt: 2);
    final (outcome, results) = await search(makeContainer(rig));

    expect(outcome.stop, FlatSearchStop.wheelFailed);
    expect(outcome.filter, 'G');
    expect(outcome.error, contains('wheel jammed'));
    expect(results.map((r) => r.filter), ['R']);
    expect(rig.log.where((e) => e.startsWith('expose')), ['expose at 1']);
  });

  test('a cancel stops the search and reports no result for the filter '
      'in progress', () async {
    final rig = _Rig();
    final token = FlatCancelToken();
    rig.onExposure = token.cancel;
    final (outcome, results) = await search(makeContainer(rig), token: token);

    expect(outcome.stop, FlatSearchStop.canceled);
    expect(results, isEmpty);
    expect(rig.log.where((e) => e.startsWith('wheel')), ['wheel 1']);
  });

  test('a search is refused while something else holds the camera', () async {
    final rig = _Rig();
    final container = makeContainer(
      rig,
      extra: [manualCaptureHoldsProvider.overrideWithValue(true)],
    );
    final (outcome, results) = await search(container);

    expect(outcome.stop, FlatSearchStop.refused);
    expect(outcome.error, isNotNull);
    expect(results, isEmpty);
    expect(rig.log, isEmpty);
  });

  test('the rig reads busy with flats while the search runs, and a flat '
      'wizard cancel stops it', () async {
    final rig = _Rig();
    final container = makeContainer(rig);
    final notifier = container.read(flatWizardProvider.notifier);
    final busy = <bool>[];
    rig.onExposure = () {
      busy.add(notifier.isBusy);
      busy.add(rigHeldBy(container.read) == RigActivity.flats);
      notifier.requestCancel();
    };
    final (outcome, _) = await search(container);

    expect(busy, [true, true]);
    expect(outcome.stop, FlatSearchStop.canceled);
    expect(notifier.isBusy, isFalse);
  });
}
