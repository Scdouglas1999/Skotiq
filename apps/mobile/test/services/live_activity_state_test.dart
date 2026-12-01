// The Live Activity's content state is the phone's run snapshot, under the
// field names of the Swift ContentState, with the HFR of the run's latest
// measured frame.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_app/services/night_session/night_session_frames.dart'
    show nightRunLightRowsProvider;
import 'package:skotiq_core/database.dart' show DbCapturedImage;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/providers.dart';
import 'package:skotiq_core/utils.dart' show LoggingService;
import 'package:skotiq_mobile/services/live_activity_lifecycle_provider.dart';
import 'package:skotiq_mobile/services/live_activity_service.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';

void main() {
  test('the content state is the run as the snapshot has it', () {
    final run = PhoneRunSnapshot.of(
      SequenceExecutionState.running,
      const SequenceProgress(
        currentTarget: 'M74',
        completedExposures: 3,
        totalExposures: 75,
        elapsedSecs: 120.2,
        estimatedRemainingSecs: 3000,
        currentFilter: 'L',
        currentNodeName: 'Lights',
      ),
    );
    expect(liveActivityState(run, hfr: 2.41).toArgs(), {
      'framesCompleted': 3,
      'framesTotal': 75,
      'elapsedSeconds': 120,
      'estimatedRemainingSeconds': 3000,
      'currentFilter': 'L',
      'currentHfr': 2.41,
      'currentNodeName': 'Lights',
      'jobState': 'exposing',
    });
  });

  test("the run's HFR is its latest measured light frame's", () {
    final container = ProviderContainer(
      overrides: [
        nightRunLightRowsProvider.overrideWithValue([
          _light(1, hfr: 2.1),
          _light(2, hfr: 1.9),
          _light(3),
        ]),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(phoneRunHfrProvider), 1.9);
  });

  test('a Live Activity starts and updates with the HFR', () async {
    final service = _RecordingLiveActivities();
    final container = ProviderContainer(
      overrides: [
        loggingServiceProvider.overrideWithValue(_QuietLogger()),
        phoneRunHfrProvider.overrideWithValue(2.6),
      ],
    );
    addTearDown(container.dispose);
    container.read(
      Provider(
        (ref) => LiveActivityLifecycleController(
          ref,
          service: service,
          platformIsIos: true,
        )..start(),
      ),
    );
    container
        .read(currentSequenceProvider.notifier)
        .loadSequence(Sequence.create(id: 'plan', name: 'M74 Plan'));
    container
        .read(runRecordProvider.notifier)
        .setLifecycle(SequenceExecutionState.running);
    await Future<void>.delayed(Duration.zero);

    expect(service.states.single.currentHfr, 2.6);
  });
}

DbCapturedImage _light(int id, {double? hfr}) => DbCapturedImage(
  id: id,
  filePath: '/frames/f$id.fits',
  fileName: 'f$id.fits',
  fileFormat: 'fits',
  sessionId: 1,
  frameType: 'light',
  exposureDuration: 120,
  binX: 1,
  binY: 1,
  capturedAt: DateTime.utc(2026, 11, 22, 1, id),
  createdAt: DateTime.utc(2026, 11, 22, 1, id),
  isAccepted: true,
  isPlateSolved: false,
  hfr: hfr,
);

class _RecordingLiveActivities extends LiveActivityService {
  final states = <LiveActivityState>[];

  @override
  Future<String> start({
    required String sequenceId,
    required String targetName,
    required LiveActivityState state,
  }) async {
    states.add(state);
    return 'activity';
  }

  @override
  Future<void> update(String activityId, LiveActivityState state) async =>
      states.add(state);

  @override
  Future<void> end(
    String activityId, {
    DateTime? dismissDate,
    LiveActivityState? state,
  }) async {}
}

class _QuietLogger extends LoggingService {
  @override
  void info(String message, {String? source, Map<String, Object?>? fields}) {}
  @override
  void warning(
    String message, {
    String? source,
    Map<String, Object?>? fields,
  }) {}
  @override
  void error(String message, {String? source, Map<String, Object?>? fields}) {}
}
