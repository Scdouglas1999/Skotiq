// A finished run's notice names the target it was imaging, on every platform.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_core/models.dart';
import 'package:skotiq_mobile/services/foreground_service.dart';
import 'package:skotiq_mobile/services/mobile_sequence_hooks.dart';
import 'package:skotiq_mobile/services/notification_service.dart';
import 'package:skotiq_mobile/services/phone_run_snapshot.dart';
import 'package:skotiq_mobile/services/power_service.dart';

void main() {
  for (final android in [true, false]) {
    test('a finished run is told by its target, not its plan '
        '(${android ? 'Android' : 'iOS'})', () async {
      final run = StateProvider<PhoneRunSnapshot>(
        (ref) => const PhoneRunSnapshot(
          exec: SequenceExecutionState.running,
          planName: 'M74 Plan',
          currentTarget: 'M74',
          framesTotal: 60,
        ),
      );
      final notices = _Notices();
      final container = ProviderContainer(
        overrides: [
          phoneRunSnapshotProvider.overrideWith((ref) => ref.watch(run)),
        ],
      );
      addTearDown(container.dispose);
      final hooks = MobileSequenceHooks(
        _Ref(container),
        foregroundService: _ForegroundService(),
        notificationService: notices,
        powerService: _Power(),
        isAndroid: android,
      );

      await hooks.syncImagingSessionForTesting();
      container.read(run.notifier).state = const PhoneRunSnapshot(
        exec: SequenceExecutionState.completed,
        planName: 'M74 Plan',
        currentTarget: 'M74',
        framesCompleted: 42,
        framesTotal: 60,
      );
      await hooks.syncImagingSessionForTesting();

      expect(notices.completed, [('M74', 42)]);
    });
  }

  test('a plan with no target names the plan', () {
    final notice = sequenceCompleteNotice(
      const PhoneRunSnapshot(
        exec: SequenceExecutionState.completed,
        planName: 'Flats',
      ),
    );
    expect(notice.target, 'Flats');
  });
}

class _Ref extends Fake implements Ref {
  _Ref(this._container);
  final ProviderContainer _container;

  @override
  T read<T>(ProviderListenable<T> provider) => _container.read(provider);
}

class _Notices extends Fake implements MobileNotificationService {
  final completed = <(String, int)>[];

  @override
  Future<void> notifySequenceComplete(String targetName, int exposures) async {
    completed.add((targetName, exposures));
  }
}

class _ForegroundService extends Fake implements ImagingForegroundService {
  bool _running = false;

  @override
  bool get isRunning => _running;

  @override
  Future<bool> startService({
    required String targetName,
    required int totalExposures,
  }) async => _running = true;

  @override
  Future<void> stopService({bool sequenceCompleted = false}) async {
    _running = false;
  }

  @override
  void updateProgress(PhoneRunSnapshot run) {}
}

class _Power extends Fake implements PowerService {
  @override
  Future<void> startImagingSession() async {}

  @override
  Future<void> stopImagingSession() async {}
}
