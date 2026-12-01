// One recovery that gives up pages the phone once: the run's own GaveUp event
// (through the router) and the recovery history (through the recovery push
// bridge) describe the same happening.

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skotiq_bridge/skotiq_bridge.dart' as bridge;
import 'package:skotiq_core/models.dart';
import 'package:skotiq_core/services.dart';
import 'package:skotiq_core/src/database/database.dart';
import 'package:skotiq_core/src/models/sequencer/recovery_status.dart';
import 'package:skotiq_core/src/providers/database_provider.dart';
import 'package:skotiq_core/src/providers/notification_router_provider.dart';
import 'package:skotiq_core/src/providers/recovery_provider.dart';
import 'package:skotiq_core/src/providers/settings_provider.dart';
import 'package:skotiq_core/src/settings/app_settings_state.g.dart';

import '../harness/event_wire.dart';

class _Settings extends AppSettingsNotifier {
  @override
  Future<AppSettingsState> build() async => const AppSettingsState();
}

final _refProvider = Provider<Ref>((ref) => ref);

RecoveryStatus _status() => RecoveryStatus(
  startedAt: DateTime.utc(2026, 11, 30, 2),
  cause: RecoveryCause.deviceDisconnected(),
  lastAttemptAt: DateTime.utc(2026, 11, 30, 2, 5),
  attemptCount: 5,
  maxAttempts: 5,
  retryIntervalSecs: 30,
  maxDurationSecs: 300,
  phase: RecoveryPhase.gaveUp,
  lastError: 'camera gone',
);

SkotiqEvent _gaveUpEvent({required bool abortedByUser}) => ffiWireEvent(
  bridge.EventPayload.sequencer(
    bridge.SequencerEvent.recovery(
      stage: bridge.RecoveryStage.gaveUp(abortedByUser: abortedByUser),
      snapshot: bridge.RecoverySnapshot(
        startedAtIso: '2026-11-30T02:00:00.000Z',
        causeKind: 'DeviceDisconnected',
        lastAttemptAtIso: '2026-11-30T02:05:00.000Z',
        attemptCount: 5,
        maxAttempts: 5,
        retryIntervalSecs: 30,
        maxDurationSecs: 300,
        phase: 'GaveUp',
        lastError: 'camera gone',
      ),
    ),
  ),
  severity: bridge.EventSeverity.critical,
);

Future<List<PushNotification>> _pagesFor({
  required bool abortedByUser,
  List<NotificationTransportKind>? gaveUpRow,
}) async {
  final push = PushNotificationService();
  final pages = <PushNotification>[];
  final sub = push.notifications.listen(pages.add);
  final events = StreamController<SkotiqEvent>();
  final defaults = NotificationRoutingMatrix.defaults();
  final router = NotificationRouter(
    transports: [SystemPushTransport(push)],
    matrix: gaveUpRow == null
        ? defaults
        : defaults.withRule(
            NotificationCategory.recoveryGaveUp,
            defaults
                .ruleFor(NotificationCategory.recoveryGaveUp)
                .copyWith(transports: gaveUpRow),
          ),
  )..attachEventStream(events.stream);
  final db = SkotiqDatabase.forTesting(NativeDatabase.memory());
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      appSettingsProvider.overrideWith(_Settings.new),
      notificationRouterProvider.overrideWithValue(router),
    ],
  );
  try {
    await container.read(appSettingsProvider.future);
    container.read(recoveryPushBridgeProvider);
    final ref = container.read(_refProvider);

    events.add(_gaveUpEvent(abortedByUser: abortedByUser));
    applyRecoveryEventForTest(
      ref,
      RecoveryEventEnvelope(
        kind: RecoveryEventKind.gaveUp,
        context: _status(),
        abortedByUser: abortedByUser,
      ),
    );
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    return pages;
  } finally {
    await sub.cancel();
    container.dispose();
    await events.close();
    await router.dispose();
    await db.close();
  }
}

void main() {
  test('a recovery that gives up pages the phone once', () async {
    final pages = await _pagesFor(abortedByUser: false);
    expect(pages.map((p) => '${p.eventType}: ${p.title} / ${p.body}'), [
      'recoveryGaveUp: Recovery failed - Device disconnected / '
          'Device disconnected -> gave up after 5 attempts; sequence '
          'stopped, mount safe.',
    ]);
    expect(pages.single.priority, PushNotificationPriority.critical);
  });

  test('a recovery the operator aborted pages the phone once', () async {
    final pages = await _pagesFor(abortedByUser: true);
    expect(pages.map((p) => p.title), [
      'Recovery aborted - Device disconnected',
    ]);
  });

  test(
    'with the phone push off on the gave-up row, the recovery bridge pages',
    () async {
      final pages = await _pagesFor(
        abortedByUser: false,
        gaveUpRow: const [NotificationTransportKind.inApp],
      );
      expect(pages.map((p) => p.title), [
        'Recovery failed - Device disconnected',
      ]);
    },
  );
}
